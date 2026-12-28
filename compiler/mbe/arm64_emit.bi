// arm64_emit: the AArch64 frame layout and machine code emission, and the
// driver that compiles a module to an AArch64 Linux executable (a port of
// compiler/backend/arm64_emit.go and the arm64 path of backend.go).
//
// The frame, from high to low addresses:
//
//	incoming stack arguments          <- CFA (sp at entry)
//	callee-saved X19..X28, D8..D15    (saveArea bytes, at x29+16)
//	x29, x30 (the frame record)       <- x29
//	stack slots (locals, spills)
//	outgoing stack arguments          <- sp
//
// With slots aligned above 16 bytes, the prologue rounds sp down to that
// alignment after reserving the locals; the epilogue restores sp from x29.
// A leaf function without slots or saved registers keeps no frame.

import util;
import mir.ir;
import mir.eval;
import mir.scalarize;
import mir.halve;
import mx86.asm as xasm;
import marm64.arm64;
import marm64.insts;
import marm64.asm;
import marm64.neon;
import melf.elf;
import melf.elf_arm64;
import mdbg.dbg;
import mbe.mir;
import mbe.isel;
import mbe.regalloc;
import mbe.emit;
import mbe.backend;
import mbe.debug;
import mbe.debugvars;
import mbe.slots;
import mbe.dispatch;
import mbe.arm64_mir as am;
import mbe.arm64_isel as ai;
import mbe.arm64_simd;

const IP0 = 16;
const IP1 = 17;

struct E64 {
    bool frame;
    List<int> saved;
    int saveArea;
    int locals;
    int realign;
    List<int> labels;     // by block handle
    bool hasCbz;          // the current block's branch is a cbz/cbnz on cbzReg
    int cbzReg;
    int cbzSz;
    List<int> tabLabel;
    List<List<int>> tabTargets;
    util.IntMap tabOf;    // Term.table -> its label
    util.StrMap galign;   // global name -> alignment
    str err;
    debug.FnDebug dbg;    // debug information (off without)
}

fn newE64(view util.StrMap galign) : E64 {
    E64 {
        frame: false, saved: List<int>(), saveArea: 0, locals: 0, realign: 0, labels: List<int>(), hasCbz: false, cbzReg: 0, cbzSz: 0,
        tabLabel: List<int>(), tabTargets: List<List<int>>(), tabOf: util.IntMap.new(), galign: galign, err: "", dbg: debug.noFnDebug(),
    }
}

fn isFPR(int r) : bool { r >= am.A64_V0 && r < am.A64_ZR }

fn layoutFrame(ref E64 e, ref mir.MFunc mf, view List<bool> used) {
    for x in am.a64CalleeSavedGPR() {
        if used[x] { ref e.saved.push(x); }
    }
    for x in am.a64CalleeSavedFPR() {
        if used[x] { ref e.saved.push(x); }
    }
    e.saveArea = (e.saved.len() * 8 + 15) & -16;
    var off = (mf.outArg + 15) & -16;
    // slots by decreasing alignment (a stable sort)
    var idx = List<int>();
    var i = 0;
    while i < mf.slotSize.len() {
        var j = idx.len();
        ref idx.push(i);
        while j > 0 && mf.slotAlign[idx[j - 1]] < mf.slotAlign[i] {
            idx[j] = idx[j - 1];
            j -= 1;
        }
        idx[j] = i;
        i += 1;
    }
    for s in idx {
        let al = mf.slotAlign[s];
        off = (off + al - 1) & -al;
        mf.slotOff[s] = off;
        off += mf.slotSize[s];
    }
    e.locals = (off + 15) & -16;
    if e.locals >= 16777216 {
        e.err = "arm64 backend: stack frame of {e.locals} bytes is not supported yet";
        return;
    }
    e.frame = mf.hasCall || e.saved.len() > 0 || e.locals > 0 || mf.dynStack;
    if mf.dynStack {
        // the stack pointer moves: from the frame pointer, which the slots
        // and the outgoing arguments are right below
        mf.dynBase = arm64.FP;
        mf.dynOff = -e.locals;
    }
    let a = mf.maxAlign();
    if a > 16 { e.realign = a; }
    if e.realign > 0 && mf.dynStack { panic("backend: {mf.name} takes stack memory at run time (alloca) and has values aligned to {a} bytes, which is not supported together"); }
}

fn gpr(view mir.MFunc mf, int r) : int {
    if r == am.A64_ZR { return arm64.ZR; }
    if r == am.A64_SP { return arm64.SP; }
    if r >= 0 && r < am.A64_SP { return r; }
    panic("backend: {mir.vregString(r)} is not an allocated AArch64 GPR in {mf.name}");
    0
}

fn fpr(view mir.MFunc mf, int r) : int {
    if isFPR(r) { return r - am.A64_V0; }
    panic("backend: {mir.vregString(r)} is not an allocated AArch64 FP register in {mf.name}");
    0
}

// num returns the transfer register number for loads and stores.
fn num(view mir.MFunc mf, int r) : int {
    if isFPR(r) { return insts.vnum(fpr(mf, r)); }
    insts.num(gpr(mf, r))
}

fn chunk(int x, int i) : int { (x >> (16 * i)) & 65535 }

// movImm materializes a 64-bit (or 32-bit) constant with the fewest
// instructions among MOVZ/MOVN + MOVK and a logical immediate.
fn movImm(ref asm.Asm a, int sz, int rd, int x0) {
    var x = x0;
    if sz == 4 { x = x & 0xffffffff; }
    let n = sz / 2;
    var zeros = 0;
    var ones = 0;
    var i = 0;
    while i < n {
        let c = chunk(x, i);
        if c == 0 { zeros += 1; } else if c == 65535 { ones += 1; }
        i += 1;
    }
    if zeros < n - 1 && ones < n - 1 && insts.canLogicImm(x, sz) {
        ref a.emit(insts.logicImm(insts.ORR, sz, rd, arm64.ZR, x));
        return;
    }
    if ones > zeros {
        // MOVN for the first chunk that isn't all ones, MOVK the rest
        var first = true;
        i = 0;
        while i < n {
            let c = chunk(x, i);
            if c != 65535 {
                if first {
                    ref a.emit(insts.moveWide(insts.MOVN, sz, rd, (~c) & 65535, i));
                    first = false;
                } else {
                    ref a.emit(insts.moveWide(insts.MOVK, sz, rd, c, i));
                }
            }
            i += 1;
        }
        if first { ref a.emit(insts.moveWide(insts.MOVN, sz, rd, 0, 0)); }
        return;
    }
    var first = true;
    i = 0;
    while i < n {
        let c = chunk(x, i);
        if c != 0 {
            if first {
                ref a.emit(insts.moveWide(insts.MOVZ, sz, rd, c, i));
                first = false;
            } else {
                ref a.emit(insts.moveWide(insts.MOVK, sz, rd, c, i));
            }
        }
        i += 1;
    }
    if first { ref a.emit(insts.moveWide(insts.MOVZ, sz, rd, 0, 0)); }
}

// addImm emits rd = rn + x for any x, using IP0 when x doesn't fit.
fn addImm(ref asm.Asm a, int rd, int rn, int x) {
    if x == 0 && rd == rn { return; }
    if insts.canAddImm(x) {
        ref a.emit(insts.addImm(insts.ADD, 8, rd, rn, x));
    } else if insts.canAddImm(-x) {
        ref a.emit(insts.addImm(insts.SUB, 8, rd, rn, -x));
    } else if x > 0 && x < 16777216 {
        ref a.emit(insts.addImm(insts.ADD, 8, rd, rn, x & -4096));
        ref a.emit(insts.addImm(insts.ADD, 8, rd, rd, x & 4095));
    } else if x < 0 && -x < 16777216 {
        ref a.emit(insts.addImm(insts.SUB, 8, rd, rn, (-x) & -4096));
        ref a.emit(insts.addImm(insts.SUB, 8, rd, rd, (-x) & 4095));
    } else {
        movImm(ref a, 8, IP0, x);
        if rn == arm64.SP || rd == arm64.SP {
            ref a.emit(insts.addExt(insts.ADD, 8, rd, rn, IP0, arm64.UXTX, 0));
        } else {
            ref a.emit(insts.addReg(insts.ADD, 8, rd, rn, IP0, arm64.LSL, 0));
        }
    }
}

// symAligned reports whether sym+disp is aligned to n bytes, so that a
// load or store can use the scaled :lo12: form.
fn symAligned(view E64 e, view str sym, int disp, int n) : bool {
    var align = 16;
    if sym != backend.POOL_SYM {
        let g = e.galign.get(sym);
        if g < 0 { return false; }
        align = g;
    }
    align >= n && disp % n == 0
}

// Base is a memory operand resolved to a base register and offset.
struct Base {
    int reg;
    int off;
}

fn base(view E64 e, view mir.MFunc mf, view mir.Opnd o) : Base {
    if o.frame == mir.F_SLOT && mf.dynStack { return Base { reg: mf.dynBase, off: mf.dynOff + mf.slotOff[o.slot] + o.disp }; }
    if o.frame == mir.F_SLOT { return Base { reg: arm64.SP, off: mf.slotOff[o.slot] + o.disp }; }
    if o.frame == mir.F_OUTARG { return Base { reg: arm64.SP, off: o.disp }; }
    if o.frame == mir.F_INARG {
        if !e.frame { return Base { reg: arm64.SP, off: o.disp }; } // a leaf without a frame: sp is the CFA
        return Base { reg: arm64.FP, off: 16 + e.saveArea + o.disp };
    }
    Base { reg: gpr(mf, o.base), off: o.disp }
}

// ldst emits a load or store of transfer register t with memory operand o.
fn ldst(view E64 e, ref asm.Asm a, view mir.MFunc mf, int op, int t, view mir.Opnd o) {
    let n = 1 << insts.scale(op);
    if o.sym != "" {
        if symAligned(e, o.sym, o.disp, n) {
            ref a.loadSym(op, t, IP0, o.sym, o.disp);
            return;
        }
        ref a.addrOf(IP0, o.sym, o.disp);
        ref a.emit(insts.ldStImm(op, t, IP0, 0));
        return;
    }
    let bo = base(e, mf, o);
    var b = bo.reg;
    let off = bo.off;
    if o.index != mir.NOREG {
        let x = gpr(mf, o.index);
        if off != 0 {
            addImm(ref a, IP0, b, off);
            b = IP0;
        }
        if o.scale == 1 {
            ref a.emit(insts.ldStReg(op, t, b, x, arm64.UXTX, false));
        } else if o.scale == n {
            ref a.emit(insts.ldStReg(op, t, b, x, arm64.UXTX, true));
        } else {
            panic("backend: bad index scale");
        }
        return;
    }
    if insts.canLdStImm(op, off) {
        ref a.emit(insts.ldStImm(op, t, b, off));
    } else if insts.canLdStUnscaled(off) {
        ref a.emit(insts.ldStUnscaled(op, t, b, off));
    } else {
        movImm(ref a, 8, IP0, off);
        ref a.emit(insts.ldStReg(op, t, b, IP0, arm64.UXTX, false));
    }
}

fn loadOp(bool fp, int n) : int {
    if fp { return if n == 4 { insts.LDRS } else if n == 16 { insts.LDRQ } else { insts.LDRD }; }
    if n == 1 { return insts.LDRB; }
    if n == 2 { return insts.LDRH; }
    if n == 4 { return insts.LDRW; }
    insts.LDRX
}

fn storeOp(bool fp, int n) : int {
    if fp { return if n == 4 { insts.STRS } else if n == 16 { insts.STRQ } else { insts.STRD }; }
    if n == 1 { return insts.STRB; }
    if n == 2 { return insts.STRH; }
    if n == 4 { return insts.STRW; }
    insts.STRX
}

fn prologue(ref E64 e, ref asm.Asm a, view mir.MFunc mf) {
    if !e.frame { return; }
    ref a.emit(insts.ldStPair(false, false, insts.PAIR_PRE, insts.num(arm64.FP), insts.num(arm64.LR), arm64.SP, -(16 + e.saveArea)));
    ref a.emit(insts.movSP(arm64.FP, arm64.SP));
    saves(e, ref a, mf, false);
    if e.realign > 0 {
        addImm(ref a, IP0, arm64.SP, -e.locals);
        ref a.emit(insts.logicImm(insts.AND, 8, arm64.SP, IP0, -e.realign));
    } else if e.locals > 0 {
        addImm(ref a, arm64.SP, arm64.SP, -e.locals);
    }
}

// saves stores (or reloads) the callee-saved registers above the frame
// record, in pairs where two of the same file are adjacent.
fn saves(view E64 e, ref asm.Asm a, view mir.MFunc mf, bool load) {
    var i = 0;
    while i < e.saved.len() {
        let x = e.saved[i];
        let off = 16 + 8 * i;
        if i + 1 < e.saved.len() && isFPR(e.saved[i + 1]) == isFPR(x) {
            ref a.emit(insts.ldStPair(load, isFPR(x), insts.PAIR_OFFSET, num(mf, x), num(mf, e.saved[i + 1]), arm64.SP, off));
            i += 2;
            continue;
        }
        var op = insts.STRX;
        if isFPR(x) {
            op = insts.STRD;
            if load { op = insts.LDRD; }
        } else if load {
            op = insts.LDRX;
        }
        ref a.emit(insts.ldStImm(op, num(mf, x), arm64.SP, off));
        i += 1;
    }
}

fn epilogue(view E64 e, ref asm.Asm a, view mir.MFunc mf) {
    if e.frame {
        if e.locals > 0 || mf.dynStack { ref a.emit(insts.movSP(arm64.SP, arm64.FP)); }
        saves(e, ref a, mf, true);
        ref a.emit(insts.ldStPair(true, false, insts.PAIR_POST, insts.num(arm64.FP), insts.num(arm64.LR), arm64.SP, 16 + e.saveArea));
    }
    ref a.emit(insts.ret(arm64.LR));
}

fn lbl(view E64 e, view mir.MFunc mf, int b) : int { e.labels[emit.resolve(mf, b)] }

fn emitFunc(ref E64 e, ref asm.Asm a, ref mir.MFunc mf, view ir.Func f, int funcLabel, view List<bool> used) {
    layoutFrame(ref e, ref mf, used);
    if e.err != "" { return; }
    e.labels = util.ints(mf.bl.len(), -1);
    var emitted = List<int>();
    for h in mf.blocks {
        if mf.bl[h].insts.len() == 0 && mf.bl[h].term.kind == mir.T_JMP && emit.resolve(mf, h) != h { continue; }
        ref emitted.push(h);
        e.labels[h] = ref a.newLabel();
    }
    ref a.align(16);
    ref a.bind(funcLabel);
    prologue(ref e, ref a, mf);
    if e.dbg.on {
        e.dbg.frameSize = 16 + e.saveArea + e.locals;
        debugvars.prologueDone(ref e.dbg, mf, f);
    }
    let start = emit.resolve(mf, mf.blocks[0]);
    if emitted.len() == 0 || emitted[0] != start { ref a.bLabel(lbl(e, mf, start)); }
    var bi = 0;
    while bi < emitted.len() {
        let b = emitted[bi];
        ref a.bind(e.labels[b]);
        debugvars.blockAt(ref e.dbg, ref a.labels, a.len(), b);
        var n = mf.bl[b].insts.len();
        e.hasCbz = false;
        if n > 0 && a64CbzCompare(mf, mf.bl[b].insts[n - 1], mf.bl[b].term) {
            // cmp xN, #0; b.eq / b.ne -> cbz / cbnz xN
            e.hasCbz = true;
            e.cbzReg = gpr(mf, mf.bl[b].insts[n - 1].b.reg);
            e.cbzSz = mf.bl[b].insts[n - 1].sz;
            n -= 1;
        }
        var k = 0;
        while k < n {
            debug.lineAt(ref e.dbg, ref a.labels, a.len(), mf.bl[b].insts[k].pos);
            debugvars.instAt(ref e.dbg, ref a.labels, a.len(), mf.bl[b].insts[k]);
            if k + 1 < n && pair(e, ref a, mf, mf.bl[b].insts[k], mf.bl[b].insts[k + 1]) {
                debugvars.instAt(ref e.dbg, ref a.labels, a.len(), mf.bl[b].insts[k + 1]);
                k += 2;
                continue;
            }
            inst(ref e, ref a, mf, mf.bl[b].insts[k]);
            k += 1;
        }
        var next = -1;
        if bi + 1 < emitted.len() { next = emitted[bi + 1]; }
        debugvars.endBlockAt(ref e.dbg, ref a.labels, a.len(), b);
        term(ref e, ref a, mf, b, next);
        bi += 1;
    }
    var i = 0;
    while i < e.tabLabel.len() {
        ref a.bind(e.tabLabel[i]);
        for tg in e.tabTargets[i] { ref a.labelDiff32(tg, e.tabLabel[i]); }
        i += 1;
    }
    e.tabLabel = List<int>();
    e.tabTargets = List<List<int>>();
}

// Access is a load or store of 8 bytes at a register plus a constant:
// kind 0 for another instruction.
struct Access {
    int kind; // 1 load, 2 store
    int reg;
    Base at;
}

fn access(view E64 e, view mir.MFunc mf, view mir.Inst ins) : Access {
    var acc = Access { kind: 0, reg: 0, at: Base { reg: 0, off: 0 } };
    var load = ins.op == am.MA_LOAD;
    if ins.op == mir.M_MOV {
        load = ins.a.kind == mir.O_REG;
        if ins.sz == 16 { return acc; }
    } else if ins.sz != 8 || (!load && ins.op != am.MA_STORE) {
        return acc;
    }
    let m = if load { ins.b } else { ins.a };
    let r = if load { ins.a } else { ins.b };
    if m.kind != mir.O_MEM || r.kind != mir.O_REG || m.sym != "" || m.index != mir.NOREG { return acc; }
    acc.kind = if load { 1 } else { 2 };
    acc.reg = r.reg;
    acc.at = base(e, mf, m);
    acc
}

// pair emits x and the instruction after it, y, as one ldp or stp where
// they load or store the two halves of 16 bytes, and reports whether it
// did. An access to a device never gets here with another beside it: a
// barrier is between any two (mmio in the kernels written in Bismuth), an
// atomic access is not one of these.
fn pair(view E64 e, ref asm.Asm a, view mir.MFunc mf, view mir.Inst x, view mir.Inst y) : bool {
    let p = access(e, mf, x);
    if p.kind == 0 { return false; }
    let q = access(e, mf, y);
    if q.kind != p.kind || q.at.reg != p.at.reg || isFPR(q.reg) != isFPR(p.reg) { return false; }
    let fp = isFPR(p.reg);
    let load = p.kind == 1;
    let r0 = num(mf, p.reg);
    let r1 = num(mf, q.reg);
    // the first load changes the second's address, or both write one register
    if load && (r0 == r1 || (!fp && r0 == insts.num(p.at.reg))) { return false; }
    let up = q.at.off == p.at.off + 8;
    if !up && q.at.off != p.at.off - 8 { return false; }
    let off = if up { p.at.off } else { q.at.off };
    if (off & 7) != 0 || off < -512 || off > 504 { return false; }
    ref a.emit(insts.ldStPair(load, fp, insts.PAIR_OFFSET, if up { r0 } else { r1 }, if up { r1 } else { r0 }, p.at.reg, off));
    true
}

fn inst(ref E64 e, ref asm.Asm a, view mir.MFunc mf, view mir.Inst ins) {
    let sz = ins.sz;
    let op = ins.op;
    if op == mir.M_COPY {
        let d = ins.a.reg;
        let s = ins.b.reg;
        if isFPR(d) && sz == 16 {
            // a vector: all 128 bits
            ref a.emit(neon.mov(fpr(mf, d), fpr(mf, s)));
            return;
        }
        if isFPR(d) {
            ref a.emit(insts.fp1(insts.FMOV, 8, fpr(mf, d), fpr(mf, s)));
            return;
        }
        if d == am.A64_SP || s == am.A64_SP {
            ref a.emit(insts.movSP(gpr(mf, d), gpr(mf, s)));
            return;
        }
        ref a.emit(insts.movReg(8, gpr(mf, d), gpr(mf, s)));
    } else if op == mir.M_MOV {
        // spill code: moves of 8 bytes (16 for a vector) between
        // registers and stack slots
        let n = if sz == 16 { 16 } else { 8 };
        if ins.a.kind == mir.O_REG {
            ldst(e, ref a, mf, loadOp(isFPR(ins.a.reg), n), num(mf, ins.a.reg), ins.b);
        } else {
            ldst(e, ref a, mf, storeOp(isFPR(ins.b.reg), n), num(mf, ins.b.reg), ins.a);
        }
    } else if op == am.MA_MOVIMM {
        movImm(ref a, sz, gpr(mf, ins.a.reg), ins.imm);
    } else if op == am.MA_ALU {
        alu(ref a, mf, ins);
    } else if op == am.MA_MADD {
        let d = gpr(mf, ins.a.reg);
        let n = gpr(mf, ins.b.reg);
        let m = gpr(mf, ins.c.reg);
        let ad = gpr(mf, ins.d.reg);
        if ins.sub == 1 { ref a.emit(insts.msub(sz, d, n, m, ad)); } else { ref a.emit(insts.madd(sz, d, n, m, ad)); }
    } else if op == am.MA_MULH {
        if ins.sub == 1 {
            ref a.emit(insts.smulh(gpr(mf, ins.a.reg), gpr(mf, ins.b.reg), gpr(mf, ins.c.reg)));
        } else {
            ref a.emit(insts.umulh(gpr(mf, ins.a.reg), gpr(mf, ins.b.reg), gpr(mf, ins.c.reg)));
        }
    } else if op == am.MA_UNARY {
        let d = gpr(mf, ins.a.reg);
        let n = gpr(mf, ins.b.reg);
        if ins.sub == am.A64_NEG {
            ref a.emit(insts.addReg(insts.SUB, sz, d, arm64.ZR, n, arm64.LSL, 0));
        } else if ins.sub == am.A64_CLZ || ins.sub == am.A64_RBIT || ins.sub == am.A64_REV {
            let o = if ins.sub == am.A64_CLZ { insts.CLZ } else if ins.sub == am.A64_RBIT { insts.RBIT } else { insts.REV };
            ref a.emit(insts.dataProc1(o, sz, d, n));
        } else {
            ref a.emit(insts.logicReg(insts.ORN, sz, d, arm64.ZR, n, arm64.LSL, 0));
        }
    } else if op == am.MA_EXT {
        let d = gpr(mf, ins.a.reg);
        let n = gpr(mf, ins.b.reg);
        let bitsN = ins.imm;
        let signed = ins.sub == 1;
        if bitsN == 1 && !signed {
            ref a.emit(insts.logicImm(insts.AND, sz, d, n, 1));
        } else if bitsN == 1 {
            ref a.emit(insts.sbfx(sz, d, n, 0, 1));
        } else if bitsN >= 32 && signed && sz == 8 {
            ref a.emit(insts.sxt(8, d, n, 4));
        } else if bitsN >= 32 {
            ref a.emit(insts.movReg(4, d, n)); // a W write zero-extends
        } else if signed {
            ref a.emit(insts.sxt(sz, d, n, bitsN / 8));
        } else {
            ref a.emit(insts.uxt(4, d, n, bitsN / 8));
        }
    } else if op == am.MA_CMP {
        let n = gpr(mf, ins.b.reg);
        if ins.c.kind == mir.O_IMM {
            if ins.sub == am.A64_TST {
                ref a.emit(insts.tstImm(sz, n, ins.c.imm));
            } else if ins.sub == am.A64_CMN {
                ref a.emit(insts.cmnImm(sz, n, ins.c.imm));
            } else {
                ref a.emit(insts.cmpImm(sz, n, ins.c.imm));
            }
            return;
        }
        let m = gpr(mf, ins.c.reg);
        if ins.sub == am.A64_TST { ref a.emit(insts.tstReg(sz, n, m)); } else { ref a.emit(insts.cmpReg(sz, n, m)); }
    } else if op == am.MA_CSET {
        // sub 1: csetm, all ones (of size sz) where cc holds
        if ins.sub == 1 { ref a.emit(insts.csetm(sz, gpr(mf, ins.a.reg), ins.cc)); } else { ref a.emit(insts.cset(4, gpr(mf, ins.a.reg), ins.cc)); }
    } else if op == am.MA_CSEL {
        if isFPR(ins.a.reg) {
            ref a.emit(insts.fcsel(sz, fpr(mf, ins.a.reg), fpr(mf, ins.b.reg), fpr(mf, ins.c.reg), ins.cc));
        } else {
            ref a.emit(insts.condSel(insts.CSEL, sz, gpr(mf, ins.a.reg), gpr(mf, ins.b.reg), gpr(mf, ins.c.reg), ins.cc));
        }
    } else if op == am.MA_LOAD {
        ldst(e, ref a, mf, loadOp(isFPR(ins.a.reg), sz), num(mf, ins.a.reg), ins.b);
    } else if op == am.MA_STORE {
        ldst(e, ref a, mf, storeOp(isFPR(ins.b.reg), sz), num(mf, ins.b.reg), ins.a);
    } else if op == am.MA_ADDR {
        let d = gpr(mf, ins.a.reg);
        if ins.b.sym != "" {
            ref a.addrOf(d, ins.b.sym, ins.b.disp);
            return;
        }
        let bo = base(e, mf, ins.b);
        if bo.off == 0 {
            if d != bo.reg { ref a.emit(insts.movSP(d, bo.reg)); }
            return;
        }
        addImm(ref a, d, bo.reg, bo.off);
    } else if op == mir.M_STACKALLOC {
        // x0 rounded up to 16 bytes comes off the stack pointer; the answer
        // is above the outgoing arguments, which stay at its foot
        let x0 = arm64.X0;
        addImm(ref a, x0, x0, 15);
        ref a.emit(insts.logicImm(insts.AND, 8, x0, x0, -16));
        ref a.emit(insts.addExt(insts.SUB, 8, arm64.SP, arm64.SP, x0, arm64.UXTX, 0));
        addImm(ref a, x0, arm64.SP, (mf.outArg + 15) & -16);
    } else if op == am.MA_GOT {
        ref a.loadGOT(gpr(mf, ins.a.reg), ins.b.sym);
    } else if op == am.MA_FOP {
        ref a.emit(insts.fp2(ins.sub, sz, fpr(mf, ins.a.reg), fpr(mf, ins.b.reg), fpr(mf, ins.c.reg)));
    } else if op == am.MA_FUN {
        ref a.emit(insts.fp1(ins.sub, sz, fpr(mf, ins.a.reg), fpr(mf, ins.b.reg)));
    } else if op == am.MA_FCVT {
        ref a.emit(insts.fcvt(sz, ins.sz2, fpr(mf, ins.a.reg), fpr(mf, ins.b.reg)));
    } else if op == am.MA_FCMP {
        if ins.c.kind == mir.O_NONE {
            ref a.emit(insts.fcmpZero(sz, fpr(mf, ins.b.reg)));
        } else {
            ref a.emit(insts.fcmp(sz, fpr(mf, ins.b.reg), fpr(mf, ins.c.reg)));
        }
    } else if op == am.MA_ITOF {
        if ins.sub == 1 {
            ref a.emit(insts.scvtf(sz, ins.sz2, fpr(mf, ins.a.reg), gpr(mf, ins.b.reg)));
        } else {
            ref a.emit(insts.ucvtf(sz, ins.sz2, fpr(mf, ins.a.reg), gpr(mf, ins.b.reg)));
        }
    } else if op == am.MA_FTOI {
        if ins.sub == 1 {
            ref a.emit(insts.fcvtzs(sz, ins.sz2, gpr(mf, ins.a.reg), fpr(mf, ins.b.reg)));
        } else {
            ref a.emit(insts.fcvtzu(sz, ins.sz2, gpr(mf, ins.a.reg), fpr(mf, ins.b.reg)));
        }
    } else if op == am.MA_FMOV {
        if isFPR(ins.a.reg) {
            ref a.emit(insts.fmovFromGPR(sz, fpr(mf, ins.a.reg), gpr(mf, ins.b.reg)));
        } else {
            ref a.emit(insts.fmovToGPR(sz, gpr(mf, ins.a.reg), fpr(mf, ins.b.reg)));
        }
    } else if op == am.MA_FCONST {
        ref a.emit(insts.fmovImm(sz, fpr(mf, ins.a.reg), ins.imm));
    } else if op == am.MA_LDAR {
        ref a.emit(insts.ldar(sz, gpr(mf, ins.a.reg), gpr(mf, ins.b.base)));
    } else if op == am.MA_STLR {
        ref a.emit(insts.stlr(sz, gpr(mf, ins.b.reg), gpr(mf, ins.a.base)));
    } else if op == am.MA_ATOMIC {
        atomic(ref a, mf, ins);
    } else if op == am.MA_DMB {
        ref a.emit(insts.DMB_ISH);
    } else if op == am.MA_TRAP {
        ref a.emit(insts.brk(1));
    } else if op == am.MA_VOP {
        let o = ins.sub;
        let d = if neon.gprDst(o) { gpr(mf, ins.a.reg) } else { fpr(mf, ins.a.reg) };
        var n = 0;
        if ins.b.kind == mir.O_REG { n = if neon.gprSrc(o) { gpr(mf, ins.b.reg) } else { fpr(mf, ins.b.reg) }; }
        let m = if ins.c.kind == mir.O_REG { fpr(mf, ins.c.reg) } else { 0 };
        ref a.emit(neon.enc(o, ins.sz2, d, n, m, ins.imm));
    } else if op == mir.M_CALL {
        if ins.callDirect {
            ref a.blLabel(ins.callLabel);
        } else if ins.callGOT {
            ref a.loadGOT(IP0, ins.callSym);
            ref a.emit(insts.blr(IP0));
        } else {
            ref a.emit(insts.blr(gpr(mf, ins.b.reg)));
        }
    } else {
        panic("backend: AArch64 emitter: unexpected {am.a64String(ins)}");
    }
}

fn alu(ref asm.Asm a, view mir.MFunc mf, view mir.Inst ins) {
    let sz = ins.sz;
    let d = gpr(mf, ins.a.reg);
    let n = gpr(mf, ins.b.reg);
    let s = ins.sub;
    if ins.c.kind == mir.O_IMM {
        let x = ins.c.imm;
        if s == am.A64_ADD {
            ref a.emit(insts.addImm(insts.ADD, sz, d, n, x));
        } else if s == am.A64_SUB {
            ref a.emit(insts.addImm(insts.SUB, sz, d, n, x));
        } else if s == am.A64_AND {
            ref a.emit(insts.logicImm(insts.AND, sz, d, n, x));
        } else if s == am.A64_ORR {
            ref a.emit(insts.logicImm(insts.ORR, sz, d, n, x));
        } else if s == am.A64_EOR {
            ref a.emit(insts.logicImm(insts.EOR, sz, d, n, x));
        } else if s == am.A64_LSL {
            ref a.emit(insts.lslImm(sz, d, n, x));
        } else if s == am.A64_LSR {
            ref a.emit(insts.lsrImm(sz, d, n, x));
        } else if s == am.A64_ASR {
            ref a.emit(insts.asrImm(sz, d, n, x));
        } else if s == am.A64_ADDS {
            ref a.emit(insts.addImm(insts.ADDS, sz, d, n, x));
        } else if s == am.A64_SUBS {
            ref a.emit(insts.addImm(insts.SUBS, sz, d, n, x));
        } else {
            panic("backend: AArch64 ALU immediate");
        }
        return;
    }
    let m = gpr(mf, ins.c.reg);
    let sh = am.shiftKind(ins);
    let amt = am.shiftAmt(ins);
    if s == am.A64_ADD {
        ref a.emit(insts.addReg(insts.ADD, sz, d, n, m, sh, amt));
    } else if s == am.A64_ADDS {
        ref a.emit(insts.addReg(insts.ADDS, sz, d, n, m, sh, amt));
    } else if s == am.A64_SUBS {
        ref a.emit(insts.addReg(insts.SUBS, sz, d, n, m, sh, amt));
    } else if s == am.A64_ADCS {
        ref a.emit(insts.adcReg(insts.ADCS, sz, d, n, m));
    } else if s == am.A64_SBCS {
        ref a.emit(insts.adcReg(insts.SBCS, sz, d, n, m));
    } else if s == am.A64_SUB {
        ref a.emit(insts.addReg(insts.SUB, sz, d, n, m, sh, amt));
    } else if s == am.A64_AND {
        ref a.emit(insts.logicReg(insts.AND, sz, d, n, m, sh, amt));
    } else if s == am.A64_ORR {
        ref a.emit(insts.logicReg(insts.ORR, sz, d, n, m, sh, amt));
    } else if s == am.A64_EOR {
        ref a.emit(insts.logicReg(insts.EOR, sz, d, n, m, sh, amt));
    } else if s == am.A64_LSL {
        ref a.emit(insts.dp2(insts.LSLV, sz, d, n, m));
    } else if s == am.A64_LSR {
        ref a.emit(insts.dp2(insts.LSRV, sz, d, n, m));
    } else if s == am.A64_ASR {
        ref a.emit(insts.dp2(insts.ASRV, sz, d, n, m));
    } else if s == am.A64_MUL {
        ref a.emit(insts.mul(sz, d, n, m));
    } else if s == am.A64_SDIV {
        ref a.emit(insts.dp2(insts.SDIV, sz, d, n, m));
    } else if s == am.A64_UDIV {
        ref a.emit(insts.dp2(insts.UDIV, sz, d, n, m));
    }
}

// atomic emits a load-exclusive / store-exclusive loop. IP0 holds the
// store status, IP1 the new value or the loaded one.
fn atomic(ref asm.Asm a, view mir.MFunc mf, view mir.Inst ins) {
    let n = ins.sz;
    var osz = 4;
    if n == 8 { osz = 8; }
    let d = gpr(mf, ins.a.reg);
    let p = gpr(mf, ins.b.base);
    let loop_ = ref a.newLabel();
    ref a.bind(loop_);
    if ins.sub == am.A64_ATOMIC_ADD {
        ref a.emit(insts.ldaxr(n, d, p));
        ref a.emit(insts.addReg(insts.ADD, osz, IP1, d, gpr(mf, ins.c.reg), arm64.LSL, 0));
        ref a.emit(insts.stlxr(n, IP0, IP1, p));
        ref a.cbnzLabel(4, IP0, loop_);
    } else if ins.sub == am.A64_ATOMIC_XCHG {
        ref a.emit(insts.ldaxr(n, d, p));
        ref a.emit(insts.stlxr(n, IP0, gpr(mf, ins.c.reg), p));
        ref a.cbnzLabel(4, IP0, loop_);
    } else if ins.sub == am.A64_ATOMIC_CAS {
        let fail = ref a.newLabel();
        ref a.emit(insts.ldaxr(n, IP1, p));
        ref a.emit(insts.cmpReg(osz, IP1, gpr(mf, ins.c.reg)));
        ref a.bcondLabel(arm64.NE, fail);
        ref a.emit(insts.stlxr(n, IP0, gpr(mf, ins.d.reg), p));
        ref a.cbnzLabel(4, IP0, loop_);
        ref a.bind(fail);
        ref a.emit(insts.CLREX);
        ref a.emit(insts.cset(4, d, arm64.EQ));
    }
}

fn isNext(view mir.MFunc mf, int next, int s) : bool { next >= 0 && emit.resolve(mf, s) == next }

fn bcond(view E64 e, ref asm.Asm a, int c, int l) {
    if !e.hasCbz {
        ref a.bcondLabel(c, l);
        return;
    }
    if c == arm64.EQ { ref a.cbzLabel(e.cbzSz, e.cbzReg, l); } else { ref a.cbnzLabel(e.cbzSz, e.cbzReg, l); }
}

fn term(ref E64 e, ref asm.Asm a, view mir.MFunc mf, int b, int next) {
    debug.lineAt(ref e.dbg, ref a.labels, a.len(), mf.bl[b].term.pos);
    let t = mf.bl[b].term;
    if t.kind == mir.T_JMP {
        if !isNext(mf, next, t.succs[0]) { ref a.bLabel(lbl(e, mf, t.succs[0])); }
    } else if t.kind == mir.T_BR {
        let tt = t.succs[0];
        let ff = t.succs[1];
        if emit.resolve(mf, tt) == emit.resolve(mf, ff) {
            if !isNext(mf, next, tt) { ref a.bLabel(lbl(e, mf, tt)); }
            return;
        }
        if t.cond.mode != mir.C_SINGLE { panic("backend: AArch64 compound branch condition"); }
        let c = t.cond.c1;
        if isNext(mf, next, tt) {
            bcond(e, ref a, arm64.invert(c), lbl(e, mf, ff));
        } else if isNext(mf, next, ff) {
            bcond(e, ref a, c, lbl(e, mf, tt));
        } else {
            bcond(e, ref a, c, lbl(e, mf, tt));
            ref a.bLabel(lbl(e, mf, ff));
        }
    } else if t.kind == mir.T_RET {
        epilogue(e, ref a, mf);
    } else if t.kind == mir.T_UNREACHABLE {
        ref a.emit(insts.brk(1));
    } else if t.kind == mir.T_SWITCH {
        switchTerm(ref e, ref a, mf, t);
    }
}

// a64CbzCompare reports whether ins, the last instruction of a block, is a
// compare with zero that only the block's two-way branch on eq or ne
// reads, so that the pair becomes a cbz or cbnz.
fn a64CbzCompare(view mir.MFunc mf, view mir.Inst ins, view mir.Term t) : bool {
    if ins.op != am.MA_CMP || ins.sub != am.A64_CMP || ins.c.kind != mir.O_IMM || ins.c.imm != 0 || ins.b.kind != mir.O_REG { return false; }
    if t.kind != mir.T_BR || t.cond.mode != mir.C_SINGLE || emit.resolve(mf, t.succs[0]) == emit.resolve(mf, t.succs[1]) { return false; }
    let c = t.cond.c1;
    c == arm64.EQ || c == arm64.NE
}

fn cmpImmT(ref asm.Asm a, int t2, int x, int v) {
    if insts.canAddImm(v) {
        ref a.emit(insts.cmpImm(8, x, v));
    } else if v != eval.MIN_INT && insts.canAddImm(-v) {
        ref a.emit(insts.cmnImm(8, x, -v));
    } else {
        movImm(ref a, 8, t2, v);
        ref a.emit(insts.cmpReg(8, x, t2));
    }
}

// bsearch dispatches on cases cv[lo:hi] (labels cl) by binary search.
fn bsearch(ref asm.Asm a, int t1, int t2, view List<int> cv, view List<int> cl, int lo, int hi, int def) {
    if hi - lo <= 4 {
        var i = lo;
        while i < hi {
            cmpImmT(ref a, t2, t1, cv[i]);
            ref a.bcondLabel(arm64.EQ, cl[i]);
            i += 1;
        }
        ref a.bLabel(def);
        return;
    }
    let mid = lo + (hi - lo) / 2;
    let less = ref a.newLabel();
    cmpImmT(ref a, t2, t1, cv[mid]);
    ref a.bcondLabel(arm64.EQ, cl[mid]);
    ref a.bcondLabel(arm64.LT, less);
    bsearch(ref a, t1, t2, cv, cl, mid + 1, hi, def);
    ref a.bind(less);
    bsearch(ref a, t1, t2, cv, cl, lo, mid, def);
}

// switchLow is the smallest case.
fn switchLow(view mir.Term t) : int {
    var lo = t.vals[0];
    for v in t.vals {
        if v < lo { lo = v; }
    }
    lo
}

fn switchTerm(ref E64 e, ref asm.Asm a, view mir.MFunc mf, view mir.Term t) {
    var n = t.vals.len();
    let def = lbl(e, mf, t.succs[n]);
    if n == 0 {
        ref a.bLabel(def);
        return;
    }
    let x = gpr(mf, t.reg);
    var t1 = gpr(mf, t.t1);
    let t2 = gpr(mf, t.t2);
    // the sign-extended value, compared at 64 bits with the normalized cases
    if t.zero < t.sz * 8 {
        // the register is that already (and is not written below)
        if n >= 4 && switchLow(t) != 0 { ref a.emit(insts.movReg(8, t1, x)); } else { t1 = x; }
    } else if t.sz == 1 || t.sz == 2 || t.sz == 4 {
        ref a.emit(insts.sxt(8, t1, x, t.sz));
    } else {
        ref a.emit(insts.movReg(8, t1, x));
    }
    // cases sorted by value (stable), duplicates dropped
    var cv0 = List<int>();
    var cl0 = List<int>();
    var i = 0;
    while i < n {
        let v = t.vals[i];
        let l = lbl(e, mf, t.succs[i]);
        var j = cv0.len();
        ref cv0.push(v);
        ref cl0.push(l);
        while j > 0 && cv0[j - 1] > v {
            cv0[j] = cv0[j - 1];
            cl0[j] = cl0[j - 1];
            j -= 1;
        }
        cv0[j] = v;
        cl0[j] = l;
        i += 1;
    }
    var cv = List<int>();
    var cl = List<int>();
    i = 0;
    while i < cv0.len() {
        if i > 0 && cv0[i] == cv[cv.len() - 1] {
            i += 1;
            continue;
        }
        ref cv.push(cv0[i]);
        ref cl.push(cl0[i]);
        i += 1;
    }
    n = cv.len();
    let lo = cv[0];
    let hi = cv[n - 1];
    let span = hi - lo;
    if n >= 4 && eval.ult(span, 3 * n) && eval.ult(span, 65536) {
        if lo != 0 {
            if insts.canAddImm(lo) || insts.canAddImm(-lo) {
                addImm(ref a, t1, t1, -lo);
            } else {
                movImm(ref a, 8, t2, lo);
                ref a.emit(insts.addReg(insts.SUB, 8, t1, t1, t2, arm64.LSL, 0));
            }
        }
        // a byte whose cases are most of the 256: the table has all of them
        // and no check goes before it (an interpreter's dispatch)
        let full = lo == 0 && t.zero <= 8 && t.sz > 1 && span >= 128 && span < 256;
        if !full {
            cmpImmT(ref a, t2, t1, span);
            ref a.bcondLabel(arm64.HI, def);
        }
        let shared = if t.table >= 0 { e.tabOf.get(t.table) } else { -1 };
        let tl = if shared >= 0 { shared } else { ref a.newLabel() };
        ref a.adrLabel(t2, tl);
        t1 = gpr(mf, t.t1);
        ref a.emit(insts.ldStReg(insts.LDRSW, insts.num(t1), t2, if t.zero < t.sz * 8 && lo == 0 { x } else { t1 }, arm64.UXTX, true));
        ref a.emit(insts.addReg(insts.ADD, 8, t2, t2, t1, arm64.LSL, 0));
        ref a.emit(insts.br(t2));
        if shared >= 0 { return; }
        if t.table >= 0 { ref e.tabOf.put(t.table, tl); }
        var targets = util.ints(if full { 256 } else { span + 1 }, def);
        i = 0;
        while i < n {
            targets[cv[i] - lo] = cl[i];
            i += 1;
        }
        ref e.tabLabel.push(tl);
        ref e.tabTargets.push(targets);
        return;
    }
    bsearch(ref a, t1, t2, cv, cl, 0, n, def);
}

// ---------------------------------------------------------------------------
// The module driver

// compileARM64 compiles the (verified) module to an AArch64 executable:
// a Linux ELF or an Apple Silicon Mach-O (the arm64 path of Go's
// backend.compile). An error, returned in err with an empty image, is
// either an unsupported error (see arm64_isel.isUnsupported) or the error
// Go returns; internal errors panic, as on x86-64.
fn compileARM64(ref ir.Module m, view backend.Options opts, ref str err) : List<u8> {
    err = "";
    if opts.os != "" && opts.os != "linux" && opts.os != "darwin" && opts.os != "uefi" && opts.os != "osmx" {
        err = "arm64 backend: arm64 code for {opts.os} is not supported yet";
        return List<u8>();
    }
    // NEON: 32-byte vectors are pairs of 16-byte ones; a function with a
    // vector value the selection doesn't cover (arm64_simd.lowerable) is
    // scalarized
    halve.halveModule(ref m);
    var fi0 = 0;
    while fi0 < m.funcs.len() {
        if m.funcs[fi0].linkage != ir.LINK_IMPORT && scalarize.hasVectors(m.funcs[fi0]) && !arm64_simd.lowerable(m.funcs[fi0]) { scalarize.scalarize(ref m.funcs[fi0]); }
        fi0 += 1;
    }
    var ms = backend.ModState { opts: opts, asm: xasm.newAsm(), funcs: util.StrMap.new(), fb: isel.newFB(opts.os), mirDump: List<str>() };
    ms.fb.arm64 = true;
    var a = asm.newAsm();
    var galign = util.StrMap.new();
    for g in m.globals {
        if ms.fb.globalLink.get(g.name) >= 0 {
            err = "backend: duplicate global {g.name}";
            return List<u8>();
        }
        ref ms.fb.globalLink.put(g.name, g.linkage);
        ref galign.put(g.name, g.align);
    }
    var defined = List<int>();
    var i = 0;
    while i < m.funcs.len() {
        let name = m.funcs[i].name;
        ref ms.funcs.put(name, i);
        if m.funcs[i].linkage != ir.LINK_IMPORT {
            if ms.fb.globalLink.get(name) >= 0 {
                err = "backend: {name} is both a function and a global";
                return List<u8>();
            }
            ref ms.fb.funcLabel.put(name, ref a.newLabel());
            ref defined.push(i);
        }
        i += 1;
    }
    var entry = m.entry;
    if entry == "" { entry = "main"; }
    if ms.fb.funcLabel.get(entry) < 0 {
        err = "backend: entry function \"{entry}\" is not defined";
        return List<u8>();
    }
    var extStart = List<int>();
    var extEnd = List<int>();
    var dfs = List<debug.FnDebug>();
    let share = backend.shareSlots(opts);
    let nc = if share { slots.noCapture(m) } else { slots.noNoCapture() };
    for fi in defined {
        isel.reset(ref ms.fb, m.funcs[fi]);
        if share { ms.fb.plan = slots.share(m.funcs[fi], nc, opts.debugInfo); }
        ms.fb.err = "";
        isel.build(ref ms.fb, m.funcs[fi]);
        if ms.fb.err != "" {
            err = ms.fb.err;
            return List<u8>();
        }
        var tracker = debugvars.noTracker();
        if opts.debugInfo {
            tracker = debugvars.trackVars(ms.fb, m.funcs[fi]);
            ms.fb.mf.trackSpills = tracker.on;
        }
        ms.fb.mf.shareSpills = share && !slots.callsReturnsTwice(m.funcs[fi]);
        ms.fb.mf.denseLiveWords = opts.denseLiveWords;
        var colors = List<int>();
        let used = regalloc.allocate(ref ms.fb.mf, true, ref colors);
        if share && !opts.size { dispatch.duplicate(ref ms.fb.mf); }
        if tracker.on { tracker.colors = colors; }
        if opts.dumpMIR { eprint(ms.fb.mf.toString()); }
        var e = newE64(galign);
        let start = ms.fb.funcLabel.get(m.funcs[fi].name);
        if opts.debugInfo {
            e.dbg = debug.newFnDebug(fi, start, tracker);
            e.dbg.typeSize = m.dbgTypes.size;
        }
        emitFunc(ref e, ref a, ref ms.fb.mf, m.funcs[fi], start, used);
        if e.err != "" {
            err = e.err;
            return List<u8>();
        }
        if a.err != "" { panic("backend: {m.funcs[fi].name}: internal error: {a.err}"); }
        ref extStart.push(a.labelOffset(start));
        ref extEnd.push(a.len());
        if e.dbg.on {
            let end = ref a.newLabel();
            ref a.bind(end);
            e.dbg.end = end;
            ref dfs.push(e.dbg);
        }
    }
    ref a.finish();
    if a.err != "" {
        err = a.err;
        return List<u8>();
    }
    var p = elf.newProgram();
    p.arch = elf.ARM64;
    p.text = a.buf;
    for rl in a.relocs { ref p.textRelocs.push(elf_arm64.toX86(rl)); }
    p.entry = entry;
    p.interp = opts.interp;
    p.library = opts.library;
    p.fini = m.fini;
    p.runPath = opts.runPath;
    if opts.debugInfo {
        p.hasDebug = true;
        p.debug = debug.debugInfoAt(dfs, a.labels, dbg.ARM64, m, opts.compDir, opts.name, a.buf.len());
        p.debug.types = m.dbgTypes;
    }
    i = 0;
    while i < defined.len() {
        let f = m.funcs[defined[i]];
        ref p.addSymbol(f.name, elf.TEXT, extStart[i], extEnd[i] - extStart[i], true, f.linkage == ir.LINK_EXPORT);
        i += 1;
    }
    let out = backend.link(ref ms, m, ref p);
    if out.err != "" { err = out.err; }
    out.img
}
