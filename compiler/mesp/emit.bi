// mesp.emit: machine code of a function whose registers are allocated, for
// RV32 and Xtensa.
//
// The frame, from high to low addresses:
//
//	stack arguments of the caller   <- sp at entry
//	RV32: ra, s0..s11 that are used; Xtensa: 32 bytes for the window
//	      registers its callees may push out
//	slots (locals, spills)
//	stack arguments of its calls    <- sp

import util;
import mir.ir;
import mbe.mir;
import mesp.ops as me;
import mesp.asm32;
import mesp.rv32;
import mesp.xtensa as xt;
import mesp.isel;

struct E {
    int r32;
    int frame;
    List<int> saved;
    List<int> labels;
    // symbols a call instruction reaches from this function's section
    fn(str) : bool near;
    str err;
}

struct Base {
    int reg;
    int off;
}

const S1 = 31;
const S2 = 30;

fn up(int x, int a) : int { (x + a - 1) & -a }

fn layoutFrame(ref E e, ref mir.MFunc mf, view List<bool> used) {
    var off = up(mf.outArg, 16);
    for al in [16, 8, 4, 2, 1] {
        for s in 0..mf.slotSize.len() {
            var a = mf.slotAlign[s];
            if a > 16 {
                e.err = "{mf.name}: a local aligned to {a} bytes (at most 16 on an ESP32)";
                a = 16;
            }
            if max(a, 1) != al { continue; }
            off = up(off, al);
            mf.slotOff[s] = off;
            off += mf.slotSize[s];
        }
    }
    if e.r32 == me.R32_XT {
        e.frame = up(off, 16) + 32;
        return;
    }
    if mf.hasCall { ref e.saved.push(me.RV_RA); }
    for r in 8..32 {
        if me.rvSaved(r) && used[r] { ref e.saved.push(r); }
    }
    e.frame = up(up(off, 4) + 4 * e.saved.len(), 16);
}

fn emitFunc(ref asm32.Asm a, ref mir.MFunc mf, view List<bool> used, fn(str) : bool near) : str {
    var e = E { r32: mf.r32, frame: 0, saved: List<int>(), labels: util.ints(mf.bl.len(), -1), near: near, err: "" };
    layoutFrame(ref e, ref mf, used);
    var order = List<int>();
    for h in mf.blocks {
        if mf.bl[h].insts.len() == 0 && mf.bl[h].term.kind == mir.T_JMP && resolve(mf, h) != h { continue; }
        ref order.push(h);
        e.labels[h] = ref a.newLabel();
    }
    prologue(e, ref a);
    let start = resolve(mf, mf.blocks[0]);
    if order.len() == 0 || order[0] != start { ref a.jump(lbl(e, mf, start)); }
    for i, h in order {
        ref a.bind(e.labels[h]);
        for ins in mf.bl[h].insts {
            ref a.line(ins.pos);
            if mf.r32 == me.R32_RV { rvInst(e, ref a, mf, ins); } else { xtInst(e, ref a, mf, ins); }
        }
        term(e, ref a, mf, h, if i + 1 < order.len() { order[i + 1] } else { -1 });
    }
    e.err
}

// resolve is where a jump to block b0 ends up past empty blocks; those of
// an empty loop are all its first one.
fn resolve(view mir.MFunc mf, int b0) : int {
    var b = b0;
    var seen = 0;
    var least = -1;
    while mf.bl[b].insts.len() == 0 && mf.bl[b].term.kind == mir.T_JMP {
        // after as many steps as there are blocks: in a loop, once round
        if seen >= mf.bl.len() {
            if b == least || least < 0 && mf.bl[b].term.succs[0] == b { return b; }
            if seen >= 2 * mf.bl.len() { return least; }
            least = if least < 0 { b } else { min(least, b) };
        }
        b = mf.bl[b].term.succs[0];
        seen += 1;
    }
    b
}

fn lbl(view E e, view mir.MFunc mf, int h) : int { e.labels[resolve(mf, h)] }

fn prologue(view E e, ref asm32.Asm a) {
    if e.r32 == me.R32_XT {
        if e.frame <= 32760 {
            ref a.emit(xt.entry(1, e.frame));
            return;
        }
        ref a.emit(xt.entry(1, 32));
        xt.li(ref a, me.XT_SCRATCH, 32 - e.frame);
        ref a.emit(xt.add(me.XT_SCRATCH, 1, me.XT_SCRATCH));
        // the 16 bytes below a frame hold its caller's a0 to a3, if an
        // interrupt has sent them there since entry: they move with it, and
        // no interrupt comes between (movsp would need an exception's help)
        ref a.emit(xt.rsil(9, 3));
        ref a.emit(xt.addi(10, 1, -16));
        ref a.emit(xt.addi(11, me.XT_SCRATCH, -16));
        for i in 0..4 {
            ref a.emit(xt.l32i(12, 10, 4 * i));
            ref a.emit(xt.s32i(12, 11, 4 * i));
        }
        ref a.emit(xt.mov(1, me.XT_SCRATCH));
        ref a.emit(xt.wsrPs(9));
        ref a.emit(xt.RSYNC);
        return;
    }
    if e.frame == 0 { return; }
    // the saves are within reach of sp before the locals are taken
    let n = up(4 * e.saved.len(), 16);
    let one = e.frame <= 2032;
    let first = if one { e.frame } else { n };
    if first > 0 { ref a.emit(rv32.addi(me.RV_SP, me.RV_SP, -first)); }
    for i, r in e.saved { ref a.emit(rv32.sw(r, me.RV_SP, first - 4 - 4 * i)); }
    if !one {
        rv32.li(ref a, S1, n - e.frame);
        ref a.emit(rv32.add(me.RV_SP, me.RV_SP, S1));
    }
}

fn epilogue(view E e, ref asm32.Asm a) {
    if e.r32 == me.R32_XT {
        ref a.emit(xt.RETW);
        return;
    }
    if e.frame > 0 {
        let n = up(4 * e.saved.len(), 16);
        let one = e.frame <= 2032;
        let first = if one { e.frame } else { n };
        if !one {
            rv32.li(ref a, S1, e.frame - n);
            ref a.emit(rv32.add(me.RV_SP, me.RV_SP, S1));
        }
        for i, r in e.saved { ref a.emit(rv32.lw(r, me.RV_SP, first - 4 - 4 * i)); }
        if first > 0 { ref a.emit(rv32.addi(me.RV_SP, me.RV_SP, first)); }
    }
    ref a.emit(rv32.jalr(0, me.RV_RA, 0));
}

// place is memory operand o as a register and offset.
fn place(view E e, view mir.MFunc mf, view mir.Opnd o) : Base {
    if o.frame == mir.F_SLOT { return Base { reg: mf.sp, off: mf.slotOff[o.slot] + o.disp }; }
    if o.frame == mir.F_OUTARG { return Base { reg: mf.sp, off: o.disp }; }
    if o.frame == mir.F_INARG { return Base { reg: mf.sp, off: e.frame + o.disp }; }
    Base { reg: o.base, off: o.disp }
}

fn term(view E e, ref asm32.Asm a, view mir.MFunc mf, int h, int next) {
    let t = mf.bl[h].term;
    ref a.line(t.pos);
    let rv = e.r32 == me.R32_RV;
    if t.kind == mir.T_JMP {
        if resolve(mf, t.succs[0]) != next { ref a.jump(lbl(e, mf, t.succs[0])); }
    } else if t.kind == mir.T_BR {
        let x = resolve(mf, t.succs[0]);
        let y = resolve(mf, t.succs[1]);
        if x == y {
            if x != next { ref a.jump(e.labels[x]); }
            return;
        }
        let o = if t.t1 != mir.NOREG { mir.regOp(t.t1) } else { mir.immOp(t.vals[0]) };
        if t.sz == 1 {
            // an f32 comparison
            let neg = fcmp(ref a, t.cond.c1, t.reg, t.t1);
            if x == next {
                ref a.branch(xt.bbool(neg), e.labels[y]);
            } else {
                ref a.branch(xt.bbool(!neg), e.labels[x]);
                if y != next { ref a.jump(e.labels[y]); }
            }
            return;
        }
        if x == next {
            ref a.branch(brOf(rv, me.invertCC(t.cond.c1), t.reg, o), e.labels[y]);
        } else {
            ref a.branch(brOf(rv, t.cond.c1, t.reg, o), e.labels[x]);
            if y != next { ref a.jump(e.labels[y]); }
        }
    } else if t.kind == mir.T_RET {
        epilogue(e, ref a);
    } else if t.kind == mir.T_SWITCH {
        var tab = List<int>();
        for s in t.succs { ref tab.push(lbl(e, mf, s)); }
        let k = a.tabs.len();
        ref a.tabs.push(tab);
        if rv {
            rv32.la(ref a, t.t1, asm32.TABLE, k);
            ref a.emit(rv32.itype(0x13, 1, t.t2, t.reg, 2));
            ref a.emit(rv32.add(t.t2, t.t2, t.t1));
            ref a.emit(rv32.lw(t.t2, t.t2, 0));
            ref a.emit(rv32.jalr(0, t.t2, 0));
        } else {
            ref a.l32r(t.t1, asm32.TABLE, k);
            ref a.emit(xt.rrr(10, 0, t.t2, t.reg, t.t1));
            ref a.emit(xt.l32i(t.t2, t.t2, 0));
            ref a.emit(0xA0 | (t.t2 << 8));
        }
    }
}

// brOf is the branch on x (cc) o, without its target.
fn brOf(bool rv, int cc, int x, view mir.Opnd o) : int {
    if rv {
        let y = if o.kind == mir.O_REG { o.reg } else { 0 };
        let f = match cc {
            0 => 0,
            1 => 1,
            2 => 4,
            5 => 5,
            6 => 6,
            9 => 7,
            _ => {
                panic("rv32: branch on {cc}");
                0
            },
        };
        return rv32.br(f, x, y);
    }
    if cc == me.CC_BIT || cc == me.CC_NOBIT { return xt.brr((if cc == me.CC_BIT { 14 } else { 6 }) | (o.imm >> 4), x, o.imm & 15); }
    if o.kind == mir.O_REG {
        let r = match cc {
            0 => 1,
            1 => 9,
            2 => 2,
            5 => 10,
            6 => 3,
            9 => 11,
            20 => 8,
            21 => 0,
            _ => {
                panic("xtensa: branch on {cc}");
                0
            },
        };
        return xt.brr(r, x, o.reg);
    }
    if cc == ir.PRED_ULT || cc == ir.PRED_UGE { return xt.briu(if cc == ir.PRED_ULT { 2 } else { 3 }, x, isel.b4constu(o.imm)); }
    let m = match cc {
        0 => 0,
        1 => 1,
        2 => 2,
        _ => 3,
    };
    if o.imm == 0 { return xt.brz(m, x); }
    xt.bri(m, x, isel.b4const(o.imm))
}

fn f(int r) : int { r - me.XT_F0 }

// fcmp sets b0 to the comparison x (cc) y of two f registers, or to its
// opposite when it returns true.
fn fcmp(ref asm32.Asm a, int cc, int x, int y) : bool {
    let swap = cc == ir.PRED_FGT || cc == ir.PRED_FGE;
    let op = match cc {
        10 => 2,
        11 => 2,
        12 => 4,
        14 => 4,
        13 => 6,
        15 => 6,
        _ => 1,
    };
    let s = if swap { f(y) } else { f(x) };
    let t = if swap { f(x) } else { f(y) };
    ref a.emit(xt.rrr(op, 11, 0, s, t));
    cc == ir.PRED_FNE || cc == ir.PRED_FORD
}

// skipUnless branches to a new label unless c (cc) d.
fn skipUnless(ref asm32.Asm a, bool rv, view mir.Inst i) : int {
    let l = ref a.newLabel();
    ref a.branch(brOf(rv, me.invertCC(i.cc), i.c.reg, i.d), l);
    l
}

// ---------------------------------------------------------------- RV32

// rvReach makes b's offset one a load takes, through x31.
fn rvReach(ref asm32.Asm a, Base b) : Base {
    if b.off >= -2048 && b.off <= 2047 { return b; }
    ref a.emit(rv32.lui(S1, rv32.hi20(b.off)));
    ref a.emit(rv32.add(S1, S1, b.reg));
    Base { reg: S1, off: rv32.lo12(b.off) }
}

fn rvInst(view E e, ref asm32.Asm a, view mir.MFunc mf, view mir.Inst i) {
    let op = i.op;
    let d = i.a.reg;
    if op == mir.M_COPY {
        ref a.emit(rv32.addi(d, i.b.reg, 0));
    } else if op == mir.M_MOV {
        if i.a.kind == mir.O_REG {
            let m = rvReach(ref a, place(e, mf, i.b));
            ref a.emit(rv32.lw(d, m.reg, m.off));
        } else {
            let m = rvReach(ref a, place(e, mf, i.a));
            ref a.emit(rv32.sw(i.b.reg, m.reg, m.off));
        }
    } else if op == me.ME_ALU {
        rvAlu(ref a, i);
    } else if op == me.ME_LI {
        rv32.li(ref a, d, i.imm);
    } else if op == me.ME_LA {
        rv32.la(ref a, d, i.b.sym, i.b.disp);
    } else if op == me.ME_LEA {
        let m = rvReach(ref a, place(e, mf, i.b));
        ref a.emit(rv32.addi(d, m.reg, m.off));
    } else if op == me.ME_LOAD {
        let m = rvReach(ref a, place(e, mf, i.b));
        let f3 = if i.sz == 4 { 2 } else { (if i.sz == 2 { 1 } else { 0 }) + (if i.sub == 1 { 0 } else { 4 }) };
        ref a.emit(rv32.itype(3, f3, d, m.reg, m.off));
    } else if op == me.ME_STORE {
        let m = rvReach(ref a, place(e, mf, i.a));
        ref a.emit(rv32.stype(if i.sz == 4 { 2 } else { i.sz - 1 }, m.reg, i.b.reg, m.off));
    } else if op == me.ME_SELCC {
        let l = skipUnless(ref a, true, i);
        ref a.emit(rv32.addi(d, i.b.reg, 0));
        ref a.bind(l);
    } else if op == me.ME_INCCC {
        let l = skipUnless(ref a, true, i);
        ref a.emit(rv32.addi(d, d, i.imm));
        ref a.bind(l);
    } else if op == me.ME_CAS {
        let top = ref a.newLabel();
        let out = ref a.newLabel();
        ref a.bind(top);
        ref a.emit(rv32.rtype(0x2F, 2, 0xB, d, i.b.reg, 0));
        ref a.branch(rv32.br(1, d, i.c.reg), out);
        ref a.emit(rv32.rtype(0x2F, 2, 0xF, S1, i.b.reg, i.d.reg));
        ref a.branch(rv32.br(1, S1, 0), top);
        ref a.bind(out);
    } else if op == me.ME_FENCE {
        ref a.emit(0x0FF0000F);
    } else if op == me.ME_TRAP {
        ref a.emit(0x100073);
    } else if op == mir.M_CALL {
        if i.callSym != "" {
            if e.near(i.callSym) {
                ref a.reloc(asm32.R_JAL, i.callSym, 0);
                ref a.wide(0x6F | (me.RV_RA << 7));
            } else {
                ref a.reloc(asm32.R_CALL, i.callSym, 0);
                ref a.wide(0x17 | (me.RV_RA << 7));
                ref a.wide(rv32.jalr(me.RV_RA, me.RV_RA, 0));
            }
        } else {
            ref a.emit(rv32.jalr(me.RV_RA, i.b.reg, 0));
        }
    } else {
        panic("rv32: {mf.name}: {me.opString(i)}");
    }
}

fn rvAlu(ref asm32.Asm a, view mir.Inst i) {
    let d = i.a.reg;
    let s = i.b.reg;
    // funct3 and funct7 of each operation
    let f3 = [0, 0, 7, 6, 4, 1, 5, 5, 0, 3, 1, 4, 5, 6, 7, 2, 3];
    if i.c.kind == mir.O_IMM {
        let k = i.c.imm;
        if i.sub >= me.A_SHL && i.sub <= me.A_SRA {
            ref a.emit(rv32.itype(0x13, f3[i.sub], d, s, (k & 31) | (if i.sub == me.A_SRA { 0x400 } else { 0 })));
        } else {
            ref a.emit(rv32.itype(0x13, f3[i.sub], d, s, k));
        }
        return;
    }
    let f7 = if i.sub == me.A_SUB || i.sub == me.A_SRA { 32 } else if i.sub >= me.A_MUL && i.sub <= me.A_REMU { 1 } else { 0 };
    ref a.emit(rv32.rtype(0x33, f3[i.sub], f7, d, s, i.c.reg));
}

// ---------------------------------------------------------------- Xtensa

// xtReach makes b's offset one a load or store of sz bytes takes, through
// a8.
fn xtReach(ref asm32.Asm a, Base b, int sz) : Base {
    if b.off >= 0 && b.off <= 255 * sz && b.off % sz == 0 { return b; }
    let s = me.XT_SCRATCH;
    if b.off % sz == 0 && b.off >= -32768 && b.off < 32768 {
        ref a.emit(xt.addmi(s, b.reg, b.off & -256));
        return Base { reg: s, off: b.off & 255 };
    }
    xtAdd(ref a, s, b.reg, b.off);
    Base { reg: s, off: 0 }
}

// xtAdd sets d to s + k.
fn xtAdd(ref asm32.Asm a, int d, int s, int k) {
    if k == 0 {
        if d != s { ref a.emit(xt.mov(d, s)); }
        return;
    }
    if k >= -128 && k <= 127 {
        ref a.emit(xt.addi(d, s, k));
        return;
    }
    let lo = ((k & 255) ^ 128) - 128;
    let hi = k - lo;
    if hi < -32768 || hi > 32512 {
        let t = me.XT_SCRATCH;
        xt.li(ref a, t, k);
        ref a.emit(xt.add(d, s, t));
        return;
    }
    ref a.emit(xt.addmi(d, s, hi));
    if lo != 0 { ref a.emit(xt.addi(d, d, lo)); }
}

fn xtLoad(ref asm32.Asm a, int d, Base b0, int sz, bool sg) {
    let b = xtReach(ref a, b0, sz);
    if d >= me.XT_F0 {
        ref a.emit(xt.rri8(3, 0, b.reg, f(d), b.off >> 2));
        return;
    }
    if sz == 4 { ref a.emit(xt.l32i(d, b.reg, b.off)); } else if sz == 2 { ref a.emit(xt.rri8(2, if sg { 9 } else { 1 }, b.reg, d, b.off >> 1)); } else {
        ref a.emit(xt.rri8(2, 0, b.reg, d, b.off));
        if sg { ref a.emit(xt.rrr(2, 3, d, d, 0)); }
    }
}

fn xtStore(ref asm32.Asm a, int s, Base b0, int sz) {
    let b = xtReach(ref a, b0, sz);
    if s >= me.XT_F0 {
        ref a.emit(xt.rri8(3, 4, b.reg, f(s), b.off >> 2));
        return;
    }
    if sz == 4 { ref a.emit(xt.s32i(s, b.reg, b.off)); } else if sz == 2 { ref a.emit(xt.rri8(2, 5, b.reg, s, b.off >> 1)); } else {
        ref a.emit(xt.rri8(2, 4, b.reg, s, b.off));
    }
}

fn xtInst(view E e, ref asm32.Asm a, view mir.MFunc mf, view mir.Inst i) {
    let op = i.op;
    let d = i.a.reg;
    if op == mir.M_COPY {
        if d >= me.XT_F0 { ref a.emit(xt.rrr(15, 10, f(d), f(i.b.reg), 0)); } else { ref a.emit(xt.mov(d, i.b.reg)); }
    } else if op == mir.M_MOV {
        if i.a.kind == mir.O_REG { xtLoad(ref a, d, place(e, mf, i.b), 4, false); } else { xtStore(ref a, i.b.reg, place(e, mf, i.a), 4); }
    } else if op == me.ME_ALU {
        xtAlu(ref a, mf, i);
    } else if op == me.ME_LI {
        xt.li(ref a, d, i.imm);
    } else if op == me.ME_LA {
        ref a.l32r(d, i.b.sym, i.b.disp);
    } else if op == me.ME_LEA {
        let b = place(e, mf, i.b);
        xtAdd(ref a, d, b.reg, b.off);
    } else if op == me.ME_LOAD {
        xtLoad(ref a, d, place(e, mf, i.b), i.sz, i.sub == 1);
    } else if op == me.ME_STORE {
        xtStore(ref a, i.b.reg, place(e, mf, i.a), i.sz);
    } else if op == me.ME_SETCC {
        let l = ref a.newLabel();
        ref a.emit(xt.movi(d, 1));
        ref a.branch(brOf(false, i.cc, i.c.reg, i.d), l);
        ref a.emit(xt.movi(d, 0));
        ref a.bind(l);
    } else if op == me.ME_SELCC {
        let zero = i.d.kind == mir.O_IMM && i.d.imm == 0;
        if zero && d < me.XT_F0 && (i.cc <= ir.PRED_SLT || i.cc == ir.PRED_SGE) {
            let m = match i.cc {
                0 => 8,
                1 => 9,
                2 => 10,
                _ => 11,
            };
            ref a.emit(xt.rrr(m, 3, d, i.b.reg, i.c.reg));
            return;
        }
        let l = skipUnless(ref a, false, i);
        if d >= me.XT_F0 { ref a.emit(xt.rrr(15, 10, f(d), f(i.b.reg), 0)); } else { ref a.emit(xt.mov(d, i.b.reg)); }
        ref a.bind(l);
    } else if op == me.ME_INCCC {
        let l = skipUnless(ref a, false, i);
        ref a.emit(xt.addi(d, d, i.imm));
        ref a.bind(l);
    } else if op == me.ME_NSAU {
        ref a.emit(xt.rrr(4, 0, 15, i.b.reg, d));
    } else if op == me.ME_SEXT {
        ref a.emit(xt.rrr(2, 3, d, i.b.reg, 8 * i.sz - 8));
    } else if op == me.ME_EXTUI {
        ref a.emit(xt.extui(d, i.b.reg, i.imm, i.sz2));
    } else if op == me.ME_ADDX {
        ref a.emit(xt.rrr(8 + i.sub, 0, d, i.b.reg, i.c.reg));
    } else if op == me.ME_FALU {
        ref a.emit(xt.rrr(i.sub, 10, f(d), f(i.b.reg), f(i.c.reg)));
    } else if op == me.ME_FUN {
        ref a.emit(xt.rrr(15, 10, f(d), f(i.b.reg), i.sub));
    } else if op == me.ME_RFR {
        ref a.emit(xt.rrr(15, 10, d, f(i.b.reg), 4));
    } else if op == me.ME_WFR {
        ref a.emit(xt.rrr(15, 10, f(d), i.b.reg, 5));
    } else if op == me.ME_FLOAT {
        ref a.emit(xt.rrr(12 + i.sub, 10, f(d), i.b.reg, 0));
    } else if op == me.ME_FTRUNC {
        ref a.emit(xt.rrr(if i.sub == 1 { 14 } else { 9 }, 10, d, f(i.b.reg), 0));
    } else if op == me.ME_FSETCC {
        let neg = fcmp(ref a, i.cc, i.b.reg, i.c.reg);
        let l = ref a.newLabel();
        ref a.emit(xt.movi(d, 1));
        ref a.branch(xt.bbool(!neg), l);
        ref a.emit(xt.movi(d, 0));
        ref a.bind(l);
    } else if op == me.ME_CAS {
        ref a.emit(0x130000 | (12 << 8) | (i.c.reg << 4));
        ref a.emit(xt.mov(d, i.d.reg));
        ref a.emit(xt.MEMW);
        ref a.emit(xt.rri8(2, 14, i.b.reg, d, 0));
        ref a.emit(xt.MEMW);
    } else if op == me.ME_FENCE {
        ref a.emit(xt.MEMW);
    } else if op == me.ME_TRAP {
        // ill
        ref a.wide(0);
    } else if op == mir.M_CALL {
        if i.callSym != "" {
            if e.near(i.callSym) {
                ref a.reloc(asm32.R_CALL8, i.callSym, 0);
                ref a.wide(0x25);
            } else {
                ref a.l32r(me.XT_SCRATCH, i.callSym, 0);
                ref a.emit(xt.callx(2, me.XT_SCRATCH));
            }
        } else {
            ref a.emit(xt.callx(2, i.b.reg));
        }
    } else {
        panic("xtensa: {mf.name}: {me.opString(i)}");
    }
}

fn xtAlu(ref asm32.Asm a, view mir.MFunc mf, view mir.Inst i) {
    let d = i.a.reg;
    let s = i.b.reg;
    if i.c.kind == mir.O_IMM {
        let k = i.c.imm;
        if i.sub == me.A_ADD {
            xtAdd(ref a, d, s, k);
        } else if i.sub == me.A_AND {
            var n = 0;
            while (k >> n) & 1 == 1 { n += 1; }
            ref a.emit(xt.extui(d, s, 0, n));
        } else if k & 31 == 0 {
            if d != s { ref a.emit(xt.mov(d, s)); }
        } else if i.sub == me.A_SHL {
            ref a.emit(xt.slli(d, s, k & 31));
        } else if i.sub == me.A_SRL {
            ref a.emit(xt.srli(d, s, k & 31));
        } else {
            ref a.emit(xt.srai(d, s, k & 31));
        }
        return;
    }
    let c = i.c.reg;
    if i.sub == me.A_SHL {
        ref a.emit(xt.rrr(4, 0, 1, c, 0));
        ref a.emit(xt.rrr(10, 1, d, s, 0));
        return;
    }
    if i.sub == me.A_SRL || i.sub == me.A_SRA {
        ref a.emit(xt.rrr(4, 0, 0, c, 0));
        ref a.emit(xt.rrr(if i.sub == me.A_SRL { 9 } else { 11 }, 1, d, 0, s));
        return;
    }
    // op2 | op1 << 4 of each operation
    let e = [0x08, 0x0C, 0x01, 0x02, 0x03, 0, 0, 0, 0x28, 0x2A, 0x2B, 0x2D, 0x2C, 0x2F, 0x2E];
    if i.sub >= e.len { panic("xtensa: {mf.name}: {me.opString(i)}"); }
    ref a.emit(xt.rrr(e[i.sub] & 15, e[i.sub] >> 4, d, s, c));
}
