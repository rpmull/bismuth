// emit: frame layout and machine code emission (a port of
// compiler/backend/emit.go). The emitter's functions take the assembler
// and the function's MIR alongside the Emitter state.

import util;
import mir.ir;
import mir.eval;
import mx86.x86;
import mx86.asm;
import mx86.insts;
import mbe.mir;
import mbe.win64;
import mbe.debug;
import mbe.debugvars;

struct Emitter {
    bool fp;
    List<int> saved;
    int frame;
    int realign;
    int npush;
    List<int> labels;
    List<int> tabLabel;
    List<List<int>> tabTargets;
    util.IntMap tabOf; // Term.table -> its label
    bool win;
    int falign;
    List<int> xmmReg;
    List<int> xmmSlot;
    debug.FnDebug dbg;
}

fn newEmitter(bool fp, bool win, int falign) : Emitter {
    Emitter {
        fp: fp, saved: List<int>(), frame: 0, realign: 0, npush: 0, labels: List<int>(), tabLabel: List<int>(), tabTargets: List<List<int>>(), tabOf: util.IntMap.new(),
        win: win, falign: falign, xmmReg: List<int>(), xmmSlot: List<int>(), dbg: debug.noFnDebug(),
    }
}

// layoutFrame assigns slot offsets and computes the frame size.
fn layoutFrame(ref Emitter e, ref mir.MFunc mf, view List<bool> used) {
    for r in mir.calleeSavedGPR() {
        if r == x86.RBP && e.fp { continue; }
        if used[r] { ref e.saved.push(r); }
    }
    if mf.winCallee {
        for r in [x86.RDI, x86.RSI] {
            if used[r] { ref e.saved.push(r); }
        }
        for r in win64.winCalleeSavedXMM() {
            if used[r] {
                ref e.xmmReg.push(r);
                ref e.xmmSlot.push(ref mf.newSlot(16, 16));
            }
        }
    }
    e.npush = e.saved.len();
    if e.fp { e.npush += 1; }
    var off = (mf.outArg + 15) & -16;
    // slots by decreasing alignment (a stable sort)
    let ns = mf.slotSize.len();
    var idx = List<int>();
    var i = 0;
    while i < ns {
        // insertion keeps equal alignments in order
        var j = idx.len();
        ref idx.push(i);
        while j > 0 && mf.slotAlign[idx[j - 1]] < mf.slotAlign[i] {
            idx[j] = idx[j - 1];
            j -= 1;
        }
        idx[j] = i;
        i += 1;
    }
    var needAlign = mf.hasCall;
    for k in idx {
        let al = mf.slotAlign[k];
        off = (off + al - 1) & -al;
        mf.slotOff[k] = off;
        off += mf.slotSize[k];
        if al >= 16 { needAlign = true; }
    }
    var frame = (off + 7) & -8;
    if needAlign || frame > 0 {
        // make rsp 16-byte aligned: (frame + 8*npush + 8) % 16 == 0
        while (frame + 8 * e.npush + 8) % 16 != 0 { frame += 8; }
    }
    e.frame = frame;
    let a = mf.maxAlign();
    if a > 16 { e.realign = a; }
    // slots are found from the frame pointer in a function that moves its
    // stack pointer, and realigning puts them at an unknown distance
    if mf.dynStack {
        // the stack pointer moves: from the frame pointer, which is the
        // saved registers and the frame above the slots
        mf.dynBase = x86.RBP;
        mf.dynOff = -e.frame - 8 * e.saved.len();
    }
    if e.realign > 0 && mf.dynStack { panic("backend: {mf.name} takes stack memory at run time (alloca) and has values aligned to {a} bytes, which is not supported together"); }
}

fn preg(view mir.MFunc mf, int r) : int {
    if r < 0 || r >= mir.FIRST_VIRT { panic("backend: unallocated register {mir.vregString(r)} in {mf.name}"); }
    r
}

fn mem(view Emitter e, view mir.MFunc mf, view mir.Opnd o) : x86.Mem {
    var m = x86.Mem { base: x86.NOREG, index: x86.NOREG, scale: o.scale, disp: 0, sym: "", got: false, label: x86.NOLABEL };
    if m.scale == 0 { m.scale = 1; }
    var disp = o.disp;
    if o.sym != "" {
        m.sym = o.sym;
        m.got = o.got;
        m.disp = x86.toI32(disp);
        return m;
    }
    if o.hasLabel {
        m.label = o.label;
        m.disp = x86.toI32(disp);
        return m;
    }
    if o.frame == mir.F_SLOT && mf.dynStack {
        m.base = mf.dynBase;
        disp += mf.dynOff + mf.slotOff[o.slot];
    } else if o.frame == mir.F_SLOT {
        m.base = x86.RSP;
        disp += mf.slotOff[o.slot];
    } else if o.frame == mir.F_OUTARG {
        m.base = x86.RSP;
    } else if o.frame == mir.F_INARG {
        if e.fp {
            m.base = x86.RBP;
            disp += 16;
        } else {
            m.base = x86.RSP;
            disp += e.frame + 8 * e.npush + 8;
        }
    }
    if o.base != mir.NOREG {
        if m.base != x86.NOREG { panic("backend: frame operand with base register"); }
        m.base = preg(mf, o.base);
    }
    if o.index != mir.NOREG { m.index = preg(mf, o.index); }
    if !x86.fitsInt32(disp) { panic("backend: displacement out of range"); }
    m.disp = disp;
    m
}

fn op(view Emitter e, view mir.MFunc mf, view mir.Opnd o) : x86.Operand {
    if o.kind == mir.O_REG { return x86.R(preg(mf, o.reg)); }
    if o.kind == mir.O_IMM { return x86.Imm(o.imm); }
    if o.kind == mir.O_MEM { return x86.M(mem(e, mf, o)); }
    panic("backend: missing operand");
    x86.Imm(0)
}

fn isXMM(view mir.Opnd o) : bool { o.kind == mir.O_REG && o.reg >= 16 && o.reg < 32 }

fn writesFlags(view mir.Inst ins) : bool {
    let o = ins.op;
    if o == mir.M_ALU || o == mir.M_TEST || o == mir.M_IMUL2 || o == mir.M_IMUL3 || o == mir.M_SHIFT || o == mir.M_UNARY || o == mir.M_ZERO || o == mir.M_XADD || o == mir.M_CMPXCHG || o == mir.M_BITSCAN { return true; }
    if o == mir.M_SSE { return ins.sse == insts.UCOMISS || ins.sse == insts.UCOMISD; }
    o == mir.M_CALL
}

fn readsFlags(view mir.Inst ins) : bool {
    ins.op == mir.M_CMOV || ins.op == mir.M_SETCC || (ins.op == mir.M_ALU && (ins.sub == insts.ADC || ins.sub == insts.SBB))
}

// flagsLiveAfter reports whether flags are read after insts[i] before
// being redefined (including by the block terminator).
fn flagsLiveAfter(view mir.MBlock b, int i) : bool {
    var j = i + 1;
    while j < b.insts.len() {
        if readsFlags(b.insts[j]) { return true; }
        if writesFlags(b.insts[j]) { return false; }
        j += 1;
    }
    b.term.kind == mir.T_BR || b.term.kind == mir.T_SWITCH
}

fn emitInst(ref Emitter e, ref asm.Asm a, ref mir.MFunc mf, int h, int i) {
    let ins = mf.bl[h].insts[i];
    debug.line(ref e.dbg, ref a, ins.pos);
    debugvars.inst(ref e.dbg, ref a, ins);
    var sz = ins.sz;
    let o = ins.op;
    if o == mir.M_COPY {
        if isXMM(ins.a) && mf.avx {
            // the whole ymm register, whatever it holds
            ref a.vex(insts.VMOVAPS, 32, preg(mf, ins.a.reg), 0, op(e, mf, ins.b), 0);
        } else if isXMM(ins.a) {
            ref a.movaps(preg(mf, ins.a.reg), op(e, mf, ins.b));
        } else {
            ref a.mov(8, op(e, mf, ins.a), op(e, mf, ins.b));
        }
    } else if o == mir.M_MOV {
        emitMov(e, ref a, mf, ins);
    } else if o == mir.M_ZERO {
        if isXMM(ins.a) && mf.avx {
            // vpxor clears the upper half too
            let d = preg(mf, ins.a.reg);
            ref a.vex(insts.VPXOR, 16, d, d, x86.R(d), 0);
        } else if isXMM(ins.a) {
            ref a.sse(insts.XORPS, preg(mf, ins.a.reg), op(e, mf, ins.a));
        } else {
            ref a.alu(insts.XOR, 4, op(e, mf, ins.a), op(e, mf, ins.a));
        }
    } else if o == mir.M_VEX && ins.sse & insts.VEX_STORE != 0 {
        // ModRM.reg is the source (c), r/m the destination (a)
        ref a.vex(ins.sse, sz, preg(mf, ins.c.reg), 0, x86.R(preg(mf, ins.a.reg)), ins.imm);
    } else if o == mir.M_VEX {
        let s1 = if ins.b.kind == mir.O_REG { preg(mf, ins.b.reg) } else { 0 };
        ref a.vex(ins.sse, sz, preg(mf, ins.a.reg), s1, op(e, mf, ins.c), ins.imm);
    } else if o == mir.M_BITSCAN {
        ref a.bitScan(ins.sub == 1, sz, preg(mf, ins.a.reg), op(e, mf, ins.b));
    } else if o == mir.M_BSWAP {
        ref a.bswap(sz, preg(mf, ins.a.reg));
    } else if o == mir.M_STACKALLOC {
        // round up to 16 bytes, move the stack pointer and answer the
        // address above the outgoing arguments, which stay at its foot
        ref a.alu(insts.ADD, 8, x86.R(x86.RAX), x86.Imm(15));
        ref a.alu(insts.AND, 8, x86.R(x86.RAX), x86.Imm(-16));
        ref a.alu(insts.SUB, 8, x86.R(x86.RSP), x86.R(x86.RAX));
        ref a.lea(8, x86.RAX, x86.baseDisp(x86.RSP, (mf.outArg + 15) & -16));
    } else if o == mir.M_CPUID {
        ref a.cpuid();
    } else if o == mir.M_XGETBV {
        ref a.xgetbv();
    } else if o == mir.M_MOVZX {
        var dsz = sz;
        if dsz < 4 { dsz = 4; }
        ref a.movzx(dsz, preg(mf, ins.a.reg), ins.sz2, op(e, mf, ins.b));
    } else if o == mir.M_MOVSX {
        ref a.movsx(sz, preg(mf, ins.a.reg), ins.sz2, op(e, mf, ins.b));
    } else if o == mir.M_LEA {
        let d = preg(mf, ins.a.reg);
        let m = mem(e, mf, ins.b);
        if !x86.isRIP(m) && !flagsLiveAfter(mf.bl[h], i) {
            if m.base == d && m.index == x86.NOREG {
                if m.disp != 0 { ref a.alu(insts.ADD, sz, x86.R(d), x86.Imm(m.disp)); }
                return;
            }
            if m.base == d && m.index != x86.NOREG && m.scale <= 1 && m.disp == 0 {
                ref a.alu(insts.ADD, sz, x86.R(d), x86.R(m.index));
                return;
            }
            if m.index == d && m.scale <= 1 && m.base != x86.NOREG && m.disp == 0 {
                ref a.alu(insts.ADD, sz, x86.R(d), x86.R(m.base));
                return;
            }
        }
        ref a.lea(sz, d, m);
    } else if o == mir.M_ALU {
        ref a.alu(ins.sub, sz, op(e, mf, ins.a), op(e, mf, ins.b));
    } else if o == mir.M_TEST {
        ref a.test(sz, op(e, mf, ins.a), op(e, mf, ins.b));
    } else if o == mir.M_IMUL2 {
        ref a.imul2(sz, preg(mf, ins.a.reg), op(e, mf, ins.b));
    } else if o == mir.M_IMUL3 {
        ref a.imul3(sz, preg(mf, ins.a.reg), op(e, mf, ins.b), x86.toI32(ins.imm));
    } else if o == mir.M_SHIFT {
        if ins.b.kind == mir.O_IMM { ref a.shiftImm(ins.sub, sz, op(e, mf, ins.a), ins.b.imm & 255); } else { ref a.shiftCL(ins.sub, sz, op(e, mf, ins.a)); }
    } else if o == mir.M_UNARY {
        if ins.sub == insts.NOT || ins.sub == insts.NEG { ref a.unary(ins.sub, sz, op(e, mf, ins.a)); } else { ref a.unary(ins.sub, sz, op(e, mf, ins.b)); }
    } else if o == mir.M_CQO {
        if sz == 8 { ref a.cqo(); } else { ref a.cdq(); }
    } else if o == mir.M_SETCC {
        ref a.setcc(ins.cc, op(e, mf, ins.a));
    } else if o == mir.M_CMOV {
        if sz < 4 { sz = 4; }
        ref a.cmov(ins.cc, sz, preg(mf, ins.a.reg), op(e, mf, ins.b));
    } else if o == mir.M_SSE || o == mir.M_SSEDEF {
        let dst = preg(mf, ins.a.reg);
        if o == mir.M_SSEDEF && partialWrite(ins.sse) && !(ins.b.kind == mir.O_REG && preg(mf, ins.b.reg) == dst) {
            // sqrt and the float conversions write only the low lane: clear
            // the destination first (a zeroing idiom, free at rename) so the
            // instruction doesn't wait for the register's old value
            ref a.sse(insts.XORPS, dst, x86.R(dst));
        }
        ref a.sse(ins.sse, dst, op(e, mf, ins.b));
    } else if o == mir.M_SSEI && insts.isSseShift(ins.sse) {
        ref a.sseShift(ins.sse, preg(mf, ins.a.reg), ins.imm);
    } else if o == mir.M_SSEI || o == mir.M_SSEIDEF {
        ref a.sseImm(ins.sse, preg(mf, ins.a.reg), op(e, mf, ins.b), ins.imm);
    } else if o == mir.M_CMPS {
        ref a.cmps(sz == 8, ins.imm, preg(mf, ins.a.reg), op(e, mf, ins.b));
    } else if o == mir.M_CVTSI2S {
        ref a.cvtsi2s(sz == 8, ins.sz2, preg(mf, ins.a.reg), op(e, mf, ins.b));
    } else if o == mir.M_CVTTS2SI {
        ref a.cvtts2si(ins.sz2 == 8, sz, preg(mf, ins.a.reg), op(e, mf, ins.b));
    } else if o == mir.M_CALL {
        if mf.avx { ref a.vzeroupper(); }
        if ins.callDirect {
            ref a.callLabel(ins.callLabel);
        } else if ins.callSym != "" {
            ref a.callInd(x86.M(x86.gotSym(ins.callSym)));
        } else {
            ref a.callInd(op(e, mf, ins.b));
        }
    } else if o == mir.M_XADD {
        ref a.xadd(true, sz, op(e, mf, ins.a), preg(mf, ins.b.reg));
    } else if o == mir.M_XCHG {
        ref a.xchg(sz, op(e, mf, ins.a), preg(mf, ins.b.reg));
    } else if o == mir.M_CMPXCHG {
        ref a.cmpxchg(true, sz, op(e, mf, ins.a), preg(mf, ins.b.reg));
    } else if o == mir.M_MFENCE {
        ref a.mfence();
    } else if o == mir.M_REPMOVSB {
        ref a.repMovsb();
    } else if o == mir.M_REPSTOSB {
        ref a.repStosb();
    } else if o == mir.M_UD2 {
        ref a.ud2();
    } else {
        panic("backend: cannot emit {mir.instString(ins)}");
    }
}

fn emitMov(view Emitter e, ref asm.Asm a, view mir.MFunc mf, view mir.Inst ins) {
    var sz = ins.sz;
    let da = ins.a;
    let sb = ins.b;
    if sz == 32 {
        // a ymm vector (AVX2): vmovdqu to or from memory, vmovaps between
        // registers
        if da.kind == mir.O_MEM {
            ref a.vex(insts.VMOVDQU_ST, 32, preg(mf, sb.reg), 0, op(e, mf, da), 0);
        } else if sb.kind == mir.O_MEM {
            ref a.vex(insts.VMOVDQU, 32, preg(mf, da.reg), 0, op(e, mf, sb), 0);
        } else {
            ref a.vex(insts.VMOVAPS, 32, preg(mf, da.reg), 0, op(e, mf, sb), 0);
        }
        return;
    }
    if sz == 16 && mf.avx && (isXMM(da) || isXMM(sb)) && (da.kind == mir.O_MEM || sb.kind == mir.O_MEM) {
        // 16 bytes (an inline copy, a spill) in a function with ymm values:
        // VEX, which an SSE instruction after AVX ones there would cost
        if da.kind == mir.O_MEM {
            ref a.vex(insts.VMOVUPS_ST, 16, preg(mf, sb.reg), 0, op(e, mf, da), 0);
        } else {
            ref a.vex(insts.VMOVUPS, 16, preg(mf, da.reg), 0, op(e, mf, sb), 0);
        }
        return;
    }
    if ins.sub == 1 && sz == 8 && (da.kind == mir.O_MEM || sb.kind == mir.O_MEM) {
        // a vector's low 8 bytes (a from64 or to64 VOp's): movq
        ref a.movq(op(e, mf, da), op(e, mf, sb));
        return;
    }
    if da.kind == mir.O_REG && isXMM(da) {
        let x = preg(mf, da.reg);
        if sb.kind == mir.O_MEM {
            if sz == 4 { ref a.movss(x86.R(x), op(e, mf, sb)); } else if sz == 16 { ref a.movups(x86.R(x), op(e, mf, sb)); } else { ref a.movsd(x86.R(x), op(e, mf, sb)); }
        } else if isXMM(sb) {
            ref a.movaps(x, op(e, mf, sb));
        } else {
            // GPR -> XMM
            if sz < 4 { sz = 4; }
            if sz > 8 { sz = 8; }
            ref a.movdToXMM(sz, x, op(e, mf, sb));
        }
    } else if da.kind == mir.O_MEM && isXMM(sb) {
        if sz == 4 { ref a.movss(op(e, mf, da), op(e, mf, sb)); } else if sz == 16 { ref a.movups(op(e, mf, da), op(e, mf, sb)); } else { ref a.movsd(op(e, mf, da), op(e, mf, sb)); }
    } else if da.kind == mir.O_REG && isXMM(sb) {
        // XMM -> GPR
        if sz < 4 { sz = 4; }
        ref a.movdFromXMM(sz, op(e, mf, da), preg(mf, sb.reg));
    } else if da.kind == mir.O_REG && sb.kind == mir.O_REG {
        if sz < 4 { sz = 4; }
        ref a.mov(sz, op(e, mf, da), op(e, mf, sb));
    } else if da.kind == mir.O_REG && sb.kind == mir.O_MEM && sz < 4 {
        ref a.movzx(4, preg(mf, da.reg), sz, op(e, mf, sb));
    } else {
        ref a.mov(sz, op(e, mf, da), op(e, mf, sb));
    }
}

// resolve follows chains of empty jump blocks.
fn resolve(view mir.MFunc mf, int b0) : int {
    var b = b0;
    var seen = 0;
    while mf.bl[b].insts.len() == 0 && mf.bl[b].term.kind == mir.T_JMP && seen < 100 {
        let n = mf.bl[b].term.succs[0];
        if n == b { break; }
        b = n;
        seen += 1;
    }
    b
}

fn lbl(view Emitter e, view mir.MFunc mf, int b) : int { e.labels[resolve(mf, b)] }

fn emitFunc(ref Emitter e, ref asm.Asm a, ref mir.MFunc mf, view ir.Func f, int funcLabel, view List<bool> used) {
    layoutFrame(ref e, ref mf, used);
    a.vexSse = mf.avx;
    defer a.vexSse = false;
    e.labels = util.ints(mf.bl.len(), -1);
    var emitted = List<int>();
    for h in mf.blocks {
        if mf.bl[h].insts.len() == 0 && mf.bl[h].term.kind == mir.T_JMP && resolve(mf, h) != h { continue; }
        ref emitted.push(h);
        e.labels[h] = ref a.newLabel();
    }
    ref a.align(e.falign);
    ref a.bind(funcLabel);
    if e.fp {
        ref a.push(x86.RBP);
        ref a.mov(8, x86.R(x86.RBP), x86.R(x86.RSP));
    }
    for r in e.saved { ref a.push(r); }
    if e.win { win64.probeStack(ref a, e.frame + e.realign); }
    if e.frame > 0 { ref a.alu(insts.SUB, 8, x86.R(x86.RSP), x86.Imm(e.frame)); }
    if e.realign > 0 { ref a.alu(insts.AND, 8, x86.R(x86.RSP), x86.Imm(-e.realign)); }
    var i = 0;
    while i < e.xmmReg.len() {
        ref a.movups(x86.M(mem(e, mf, mir.slotOp(e.xmmSlot[i], 0))), x86.R(e.xmmReg[i]));
        i += 1;
    }
    let start = resolve(mf, mf.blocks[0]);
    if e.dbg.on {
        e.dbg.frameSize = 8 + 8 * e.npush + e.frame;
        debugvars.prologueDone(ref e.dbg, mf, f);
    }
    if emitted.len() == 0 || emitted[0] != start { ref a.jmp(lbl(e, mf, start)); }
    var bi = 0;
    while bi < emitted.len() {
        let b = emitted[bi];
        ref a.bind(e.labels[b]);
        debugvars.block(ref e.dbg, ref a, b);
        var k = 0;
        while k < mf.bl[b].insts.len() {
            emitInst(ref e, ref a, ref mf, b, k);
            k += 1;
        }
        var next = -1;
        if bi + 1 < emitted.len() { next = emitted[bi + 1]; }
        debugvars.endBlock(ref e.dbg, ref a, b);
        emitTerm(ref e, ref a, ref mf, b, next);
        bi += 1;
    }
    i = 0;
    while i < e.tabLabel.len() {
        ref a.align(4);
        ref a.bind(e.tabLabel[i]);
        for tg in e.tabTargets[i] { ref a.labelDiff32(tg, e.tabLabel[i]); }
        i += 1;
    }
    e.tabLabel = List<int>();
    e.tabTargets = List<List<int>>();
}

fn dupOK(view mir.MBlock h) : bool {
    for ins in h.insts {
        if ins.op == mir.M_CALL { return false; }
    }
    true
}

fn epilogue(ref Emitter e, ref asm.Asm a, view mir.MFunc mf) {
    if mf.avx { ref a.vzeroupper(); }
    var i = 0;
    while i < e.xmmReg.len() {
        ref a.movups(x86.R(e.xmmReg[i]), x86.M(mem(e, mf, mir.slotOp(e.xmmSlot[i], 0))));
        i += 1;
    }
    if e.realign > 0 || mf.dynStack {
        ref a.lea(8, x86.RSP, x86.baseDisp(x86.RBP, -8 * e.saved.len()));
    } else if e.frame > 0 {
        ref a.alu(insts.ADD, 8, x86.R(x86.RSP), x86.Imm(e.frame));
    }
    i = e.saved.len() - 1;
    while i >= 0 {
        ref a.pop(e.saved[i]);
        i -= 1;
    }
    if e.fp { ref a.pop(x86.RBP); }
    ref a.ret();
}

fn isNext(view mir.MFunc mf, int next, int s) : bool { next >= 0 && resolve(mf, s) == next }

fn emitTerm(ref Emitter e, ref asm.Asm a, ref mir.MFunc mf, int b, int next) {
    debug.line(ref e.dbg, ref a, mf.bl[b].term.pos);
    let t = mf.bl[b].term;
    if t.kind == mir.T_JMP {
        if isNext(mf, next, t.succs[0]) { return; }
        // Tail-duplicate a small conditional block instead of jumping to
        // it (this rotates loops: the latch tests the condition itself).
        let h = resolve(mf, t.succs[0]);
        if h != b && mf.bl[h].term.kind == mir.T_BR && mf.bl[h].insts.len() <= 4 && dupOK(mf.bl[h]) {
            var i = 0;
            while i < mf.bl[h].insts.len() {
                emitInst(ref e, ref a, ref mf, h, i);
                i += 1;
            }
            emitTerm(ref e, ref a, ref mf, h, next);
            return;
        }
        ref a.jmp(lbl(e, mf, t.succs[0]));
    } else if t.kind == mir.T_BR {
        let tt = t.succs[0];
        let ff = t.succs[1];
        if resolve(mf, tt) == resolve(mf, ff) {
            if !isNext(mf, next, tt) { ref a.jmp(lbl(e, mf, tt)); }
            return;
        }
        let c = t.cond;
        if c.mode == mir.C_SINGLE {
            if isNext(mf, next, tt) {
                ref a.jcc(x86.invert(c.c1), lbl(e, mf, ff));
            } else if isNext(mf, next, ff) {
                ref a.jcc(c.c1, lbl(e, mf, tt));
            } else {
                ref a.jcc(c.c1, lbl(e, mf, tt));
                ref a.jmp(lbl(e, mf, ff));
            }
        } else if c.mode == mir.C_OR {
            ref a.jcc(c.c1, lbl(e, mf, tt));
            if isNext(mf, next, tt) {
                ref a.jcc(x86.invert(c.c2), lbl(e, mf, ff));
            } else {
                ref a.jcc(c.c2, lbl(e, mf, tt));
                if !isNext(mf, next, ff) { ref a.jmp(lbl(e, mf, ff)); }
            }
        } else {
            ref a.jcc(x86.invert(c.c1), lbl(e, mf, ff));
            if isNext(mf, next, ff) {
                ref a.jcc(c.c2, lbl(e, mf, tt));
            } else {
                ref a.jcc(x86.invert(c.c2), lbl(e, mf, ff));
                if !isNext(mf, next, tt) { ref a.jmp(lbl(e, mf, tt)); }
            }
        }
    } else if t.kind == mir.T_RET {
        epilogue(ref e, ref a, mf);
    } else if t.kind == mir.T_UNREACHABLE {
        ref a.ud2();
    } else {
        switchTerm(ref e, ref a, mf, t);
    }
}

fn cmpImm(ref asm.Asm a, int sz, int x, int t1, int v) {
    if sz == 8 && !x86.fitsInt32(v) {
        ref a.mov(8, x86.R(t1), x86.Imm(v));
        ref a.alu(insts.CMP, 8, x86.R(x), x86.R(t1));
        return;
    }
    ref a.alu(insts.CMP, sz, x86.R(x), x86.Imm(v));
}

// bsearch emits a binary search over cases lo..hi-1 (Go's bs closure).
fn bsearch(ref asm.Asm a, int sz, int x, int t1, view List<int> cv, view List<int> cl, int lo, int hi, int def) {
    if hi - lo <= 4 {
        var i = lo;
        while i < hi {
            cmpImm(ref a, sz, x, t1, cv[i]);
            ref a.jcc(x86.COND_E, cl[i]);
            i += 1;
        }
        ref a.jmp(def);
        return;
    }
    let mid = lo + (hi - lo) / 2;
    let less = ref a.newLabel();
    cmpImm(ref a, sz, x, t1, cv[mid]);
    ref a.jcc(x86.COND_E, cl[mid]);
    ref a.jcc(x86.COND_L, less);
    bsearch(ref a, sz, x, t1, cv, cl, mid + 1, hi, def);
    ref a.bind(less);
    bsearch(ref a, sz, x, t1, cv, cl, lo, mid, def);
}

fn switchTerm(ref Emitter e, ref asm.Asm a, view mir.MFunc mf, view mir.Term t) {
    var n = t.vals.len();
    let def = lbl(e, mf, t.succs[n]);
    if n == 0 {
        ref a.jmp(def);
        return;
    }
    let x = preg(mf, t.reg);
    let sz = t.sz;
    let t1 = preg(mf, t.t1);
    let t2 = preg(mf, t.t2);
    // cases sorted by value (stable), duplicates dropped (first wins)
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
        // jump table on the sign-extended value, which the register of one
        // zero-extended from fewer bits has already; a byte with most of
        // the 256 cases has all of them in the table, and no check
        let direct = lo == 0 && t.zero < sz * 8;
        let full = direct && t.zero <= 8 && span >= 128 && span < 256;
        if direct {
        } else if sz == 1 || sz == 2 {
            ref a.movsx(8, t1, sz, x86.R(x));
        } else if sz == 4 {
            ref a.movsxd(t1, x86.R(x));
        } else {
            ref a.mov(8, x86.R(t1), x86.R(x));
        }
        if lo != 0 {
            if x86.fitsInt32(lo) {
                ref a.alu(insts.SUB, 8, x86.R(t1), x86.Imm(lo));
            } else {
                ref a.mov(8, x86.R(t2), x86.Imm(lo));
                ref a.alu(insts.SUB, 8, x86.R(t1), x86.R(t2));
            }
        }
        if !full {
            ref a.alu(insts.CMP, 8, x86.R(if direct { x } else { t1 }), x86.Imm(span));
            ref a.jcc(x86.COND_A, def);
        }
        let shared = if t.table >= 0 { e.tabOf.get(t.table) } else { -1 };
        let tl = if shared >= 0 { shared } else { ref a.newLabel() };
        ref a.lea(8, t2, x86.ripLabel(tl, 0));
        ref a.movsxd(t1, x86.M(x86.sib(t2, if direct { x } else { t1 }, 4, 0)));
        ref a.alu(insts.ADD, 8, x86.R(t1), x86.R(t2));
        ref a.jmpInd(x86.R(t1));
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
    bsearch(ref a, sz, x, t1, cv, cl, 0, n, def);
}

// partialWrite reports whether an SSE instruction writes only the low lane
// of its destination, keeping the rest (a false dependency on its old value).
fn partialWrite(int sse) : bool {
    sse == insts.SQRTSS || sse == insts.SQRTSD || sse == insts.CVTSS2SD || sse == insts.CVTSD2SS
}
