// arm64_asm: compiler/arm64/arm64_test.go. The encoders are checked
// against llvm-mc, the LLVM assembler: each case pairs an encoder call with
// the assembly text llvm-mc must encode to the same word. Without llvm-mc
// on PATH the test compares against tests/testdata/llvm-mc.golden, which
// BIC_UPDATE_GOLDEN=1 rewrites from llvm-mc (Go's -update). The random
// logical immediates come from be_help.Rng, not Go's math/rand, so this
// golden file is this test's own.

import tests.t;
import tests.be_help as h;
import util;
import mir.eval;
import mir.gofmt;
import marm64.arm64;
import marm64.insts;
import marm64.neon;
import marm64.asm;
import std.io.fs;
import std.os;

struct EncCases {
    List<str> asm;
    List<int> word;
}

impl EncCases {
    fn add(ref self, str a, int w) {
        ref self.asm.push(a);
        ref self.word.push(w & 4294967295);
    }
}

fn rn(int r, int sz) : str { arm64.regName(r, sz) }
fn vn(int v, int sz) : str { arm64.vregName(v, sz) }
fn cn(int c) : str { arm64.condName(c) }

fn encodingCases() : EncCases {
    var cs = EncCases { asm: List<str>(), word: List<int>() };
    let List<int> regs = [0, 1, 7, 15, 16, 19, 28, 29, 30];
    let List<int> addOps = [insts.ADD, insts.ADDS, insts.SUB, insts.SUBS];
    let List<str> addNames = ["add", "adds", "sub", "subs"];
    let List<int> logOps = [insts.AND, insts.BIC, insts.ORR, insts.ORN, insts.EOR, insts.EON, insts.ANDS, insts.BICS];
    let List<str> logNames = ["and", "bic", "orr", "orn", "eor", "eon", "ands", "bics"];
    let List<int> dp2Ops = [insts.UDIV, insts.SDIV, insts.LSLV, insts.LSRV, insts.ASRV, insts.RORV];
    let List<str> dp2Names = ["udiv", "sdiv", "lsl", "lsr", "asr", "ror"];
    for sz in [4, 8] {
        var i = 0;
        while i < regs.len() {
            let rd = regs[i];
            let rnn = regs[(i + 3) % regs.len()];
            let rm = regs[(i + 5) % regs.len()];
            let ra = regs[(i + 7) % regs.len()];
            let d = rn(rd, sz);
            let n = rn(rnn, sz);
            let m = rn(rm, sz);
            let a = rn(ra, sz);
            var k = 0;
            while k < addOps.len() {
                let o = addOps[k];
                let nm = addNames[k];
                ref cs.add("{nm} {d}, {n}, #{123 + i}", insts.addImm(o, sz, rd, rnn, 123 + i));
                ref cs.add("{nm} {d}, {n}, #{5 + i}, lsl #12", insts.addImm(o, sz, rd, rnn, (5 + i) << 12));
                ref cs.add("{nm} {d}, {n}, {m}", insts.addReg(o, sz, rd, rnn, rm, arm64.LSL, 0));
                ref cs.add("{nm} {d}, {n}, {m}, asr #{i + 1}", insts.addReg(o, sz, rd, rnn, rm, arm64.ASR, i + 1));
                k += 1;
            }
            k = 0;
            while k < logOps.len() {
                let o = logOps[k];
                let nm = logNames[k];
                ref cs.add("{nm} {d}, {n}, {m}", insts.logicReg(o, sz, rd, rnn, rm, arm64.LSL, 0));
                ref cs.add("{nm} {d}, {n}, {m}, lsr #{i + 2}", insts.logicReg(o, sz, rd, rnn, rm, arm64.LSR, i + 2));
                k += 1;
            }
            k = 0;
            while k < dp2Ops.len() {
                ref cs.add("{dp2Names[k]} {d}, {n}, {m}", insts.dp2(dp2Ops[k], sz, rd, rnn, rm));
                k += 1;
            }
            ref cs.add("madd {d}, {n}, {m}, {a}", insts.madd(sz, rd, rnn, rm, ra));
            ref cs.add("msub {d}, {n}, {m}, {a}", insts.msub(sz, rd, rnn, rm, ra));
            ref cs.add("mul {d}, {n}, {m}", insts.mul(sz, rd, rnn, rm));
            ref cs.add("mov {d}, {m}", insts.movReg(sz, rd, rm));
            ref cs.add("lsl {d}, {n}, #{i + 1}", insts.lslImm(sz, rd, rnn, i + 1));
            ref cs.add("lsr {d}, {n}, #{i + 1}", insts.lsrImm(sz, rd, rnn, i + 1));
            ref cs.add("asr {d}, {n}, #{i + 1}", insts.asrImm(sz, rd, rnn, i + 1));
            ref cs.add("sxtb {d}, {rn(rnn, 4)}", insts.sxt(sz, rd, rnn, 1));
            ref cs.add("sxth {d}, {rn(rnn, 4)}", insts.sxt(sz, rd, rnn, 2));
            ref cs.add("sbfx {d}, {n}, #{i}, #3", insts.sbfx(sz, rd, rnn, i, 3));
            ref cs.add("ubfx {d}, {n}, #{i}, #5", insts.ubfx(sz, rd, rnn, i, 5));
            var c = arm64.EQ;
            while c <= arm64.LE {
                if (c + i) % 3 == 0 {
                    ref cs.add("csel {d}, {n}, {m}, {cn(c)}", insts.condSel(insts.CSEL, sz, rd, rnn, rm, c));
                    ref cs.add("csinc {d}, {n}, {m}, {cn(c)}", insts.condSel(insts.CSINC, sz, rd, rnn, rm, c));
                    ref cs.add("csinv {d}, {n}, {m}, {cn(c)}", insts.condSel(insts.CSINV, sz, rd, rnn, rm, c));
                    ref cs.add("csneg {d}, {n}, {m}, {cn(c)}", insts.condSel(insts.CSNEG, sz, rd, rnn, rm, c));
                    ref cs.add("cset {d}, {cn(c)}", insts.cset(sz, rd, c));
                    ref cs.add("csetm {d}, {cn(c)}", insts.csetm(sz, rd, c));
                }
                c += 1;
            }
            ref cs.add("cmp {n}, #{4095 - i}", insts.cmpImm(sz, rnn, 4095 - i));
            ref cs.add("cmn {n}, #{i}", insts.cmnImm(sz, rnn, i));
            ref cs.add("cmp {n}, {m}", insts.cmpReg(sz, rnn, rm));
            ref cs.add("tst {n}, {m}", insts.tstReg(sz, rnn, rm));
            ref cs.add("tst {n}, #0x1", insts.tstImm(sz, rnn, 1));
            ref cs.add("movz {d}, #{48879 - i}, lsl #16", insts.moveWide(insts.MOVZ, sz, rd, 48879 - i, 1));
            ref cs.add("movk {d}, #{4660 + i}", insts.moveWide(insts.MOVK, sz, rd, 4660 + i, 0));
            ref cs.add("movn {d}, #{7 + i}", insts.moveWide(insts.MOVN, sz, rd, 7 + i, 0));
            ref cs.add("cbz {d}, #{4 * (i - 4)}", insts.cbz(sz, rd, 4 * (i - 4)));
            ref cs.add("cbnz {d}, #{4096 * (i + 1)}", insts.cbnz(sz, rd, 4096 * (i + 1)));
            i += 1;
        }
        let spn = rn(arm64.SP, sz);
        ref cs.add("add {spn}, {spn}, #16", insts.addImm(insts.ADD, sz, arm64.SP, arm64.SP, 16));
        ref cs.add("sub {spn}, {spn}, #4, lsl #12", insts.addImm(insts.SUB, sz, arm64.SP, arm64.SP, 4 << 12));
        ref cs.add("add {rn(arm64.X3, sz)}, {spn}, #8", insts.addImm(insts.ADD, sz, arm64.X3, arm64.SP, 8));
        ref cs.add("add {rn(arm64.X3, sz)}, {rn(arm64.X4, sz)}, {rn(arm64.X5, 4)}, uxtb #2", insts.addExt(insts.ADD, sz, arm64.X3, arm64.X4, arm64.X5, arm64.UXTB, 2));
        ref cs.add("orr {rn(9, sz)}, {rn(arm64.ZR, sz)}, #0x{h.hex(255)}", insts.logicImm(insts.ORR, sz, 9, arm64.ZR, 255));
        ref cs.add("and {spn}, {rn(arm64.X2, sz)}, #0x{h.hex(4294967280)}", insts.logicImm(insts.AND, sz, arm64.SP, arm64.X2, 4294967280));
    }
    ref cs.add("sxtw x1, w2", insts.sxt(8, arm64.X1, arm64.X2, 4));
    ref cs.add("uxtb w1, w2", insts.uxt(4, arm64.X1, arm64.X2, 1));
    ref cs.add("uxth w1, w2", insts.uxt(4, arm64.X1, arm64.X2, 2));
    ref cs.add("smulh x1, x2, x3", insts.smulh(arm64.X1, arm64.X2, arm64.X3));
    ref cs.add("umulh x4, x5, x6", insts.umulh(arm64.X4, arm64.X5, arm64.X6));
    ref cs.add("adc x1, x2, x3", insts.adcReg(insts.ADC, 8, arm64.X1, arm64.X2, arm64.X3));
    ref cs.add("adcs x4, x5, xzr", insts.adcReg(insts.ADCS, 8, arm64.X4, arm64.X5, arm64.ZR));
    ref cs.add("sbc w6, w8, w2", insts.adcReg(insts.SBC, 4, arm64.X6, arm64.X8, arm64.X2));
    ref cs.add("sbcs x0, x1, x16", insts.adcReg(insts.SBCS, 8, arm64.X0, arm64.X1, arm64.X16));
    ref cs.add("adcs w3, wzr, w4", insts.adcReg(insts.ADCS, 4, arm64.X3, arm64.ZR, arm64.X4));
    ref cs.add("mov x29, sp", insts.movSP(arm64.FP, arm64.SP));
    ref cs.add("mov sp, x29", insts.movSP(arm64.SP, arm64.FP));

    // loads and stores
    let List<int> mops = [insts.STRB, insts.LDRB, insts.LDRSBX, insts.LDRSBW, insts.STRH, insts.LDRH, insts.LDRSHX, insts.LDRSHW,
        insts.STRW, insts.LDRW, insts.LDRSW, insts.STRX, insts.LDRX];
    var i = 0;
    while i < mops.len() {
        let op = mops[i];
        let rt = regs[i % regs.len()];
        let rb = regs[(i + 2) % regs.len()];
        let rm = regs[(i + 4) % regs.len()];
        let sc = insts.scale(op);
        let off = (i * 3) << sc;
        let nm = insts.memName(op);
        let tr = treg(op, rt);
        let b = rn(rb, 8);
        ref cs.add("{nm} {tr}, [{b}, #{off}]", insts.ldStImm(op, insts.num(rt), rb, off));
        ref cs.add("{nm} {tr}, [sp, #{4095 << sc}]", insts.ldStImm(op, insts.num(rt), arm64.SP, 4095 << sc));
        ref cs.add("{unscaled(nm)} {tr}, [{b}, #{-3 - i}]", insts.ldStUnscaled(op, insts.num(rt), rb, -3 - i));
        ref cs.add("{nm} {tr}, [{b}, {rn(rm, 8)}]", insts.ldStReg(op, insts.num(rt), rb, rm, arm64.UXTX, false));
        if sc > 0 { ref cs.add("{nm} {tr}, [{b}, {rn(rm, 8)}, lsl #{sc}]", insts.ldStReg(op, insts.num(rt), rb, rm, arm64.UXTX, true)); }
        ref cs.add("{nm} {tr}, [{b}, {rn(rm, 4)}, sxtw]", insts.ldStReg(op, insts.num(rt), rb, rm, arm64.SXTW, false));
        i += 1;
    }
    let List<int> vops = [insts.STRS, insts.LDRS, insts.STRD, insts.LDRD, insts.STRQ, insts.LDRQ];
    i = 0;
    while i < vops.len() {
        let op = vops[i];
        let v = 3 + 5 * i;
        let sz = 1 << insts.scale(op);
        let nm = insts.memName(op);
        ref cs.add("{nm} {vn(v, sz)}, [x{i}, #{16 * i}]", insts.ldStImm(op, insts.vnum(v), i, 16 * i));
        ref cs.add("{nm} {vn(v, sz)}, [sp, #{sz * 100}]", insts.ldStImm(op, insts.vnum(v), arm64.SP, sz * 100));
        ref cs.add("{unscaled(nm)} {vn(v, sz)}, [x{i}, #-9]", insts.ldStUnscaled(op, insts.vnum(v), i, -9));
        ref cs.add("{nm} {vn(v, sz)}, [x{i}, x{i + 1}, lsl #{insts.scale(op)}]", insts.ldStReg(op, insts.vnum(v), i, i + 1, arm64.UXTX, true));
        i += 1;
    }
    ref cs.add("stp x29, x30, [sp, #-32]!", insts.ldStPair(false, false, insts.PAIR_PRE, insts.num(arm64.FP), insts.num(arm64.LR), arm64.SP, -32));
    ref cs.add("ldp x29, x30, [sp], #32", insts.ldStPair(true, false, insts.PAIR_POST, insts.num(arm64.FP), insts.num(arm64.LR), arm64.SP, 32));
    ref cs.add("stp x19, x20, [sp, #16]", insts.ldStPair(false, false, insts.PAIR_OFFSET, 19, 20, arm64.SP, 16));
    ref cs.add("ldp x27, x28, [x29, #-504]", insts.ldStPair(true, false, insts.PAIR_OFFSET, 27, 28, arm64.FP, -504));
    ref cs.add("stp d8, d9, [sp, #48]", insts.ldStPair(false, true, insts.PAIR_OFFSET, 8, 9, arm64.SP, 48));
    ref cs.add("ldp d14, d15, [sp, #504]", insts.ldStPair(true, true, insts.PAIR_OFFSET, 14, 15, arm64.SP, 504));
    ref cs.add("stp d8, d9, [sp, #-16]!", insts.ldStPair(false, true, insts.PAIR_PRE, 8, 9, arm64.SP, -16));
    ref cs.add("ldp d8, d9, [sp], #16", insts.ldStPair(true, true, insts.PAIR_POST, 8, 9, arm64.SP, 16));
    for n in [1, 2, 4, 8] {
        let suf = if n == 1 { "b" } else if n == 2 { "h" } else { "" };
        let rs = if n == 8 { 8 } else { 4 };
        ref cs.add("ldaxr{suf} {rn(arm64.X3, rs)}, [x1]", insts.ldaxr(n, arm64.X3, arm64.X1));
        ref cs.add("stlxr{suf} w16, {rn(arm64.X17, rs)}, [x2]", insts.stlxr(n, arm64.X16, arm64.X17, arm64.X2));
        ref cs.add("ldar{suf} {rn(arm64.X5, rs)}, [sp]", insts.ldar(n, arm64.X5, arm64.SP));
        ref cs.add("stlr{suf} {rn(arm64.X6, rs)}, [x9]", insts.stlr(n, arm64.X6, 9));
        ref cs.add("ldaddal{suf} {rn(arm64.X1, rs)}, {rn(arm64.X2, rs)}, [x4]", insts.ldaddal(n, arm64.X1, arm64.X2, arm64.X4));
        ref cs.add("swpal{suf} {rn(arm64.X1, rs)}, {rn(arm64.X2, rs)}, [x4]", insts.swpal(n, arm64.X1, arm64.X2, arm64.X4));
        ref cs.add("casal{suf} {rn(arm64.X1, rs)}, {rn(arm64.X2, rs)}, [x4]", insts.casal(n, arm64.X1, arm64.X2, arm64.X4));
    }
    ref cs.add("dmb ish", insts.DMB_ISH);
    ref cs.add("clrex", insts.CLREX);
    ref cs.add("nop", insts.NOP);
    ref cs.add("brk #0x1", insts.brk(1));
    ref cs.add("ret", insts.ret(arm64.LR));
    ref cs.add("br x16", insts.br(arm64.X16));
    ref cs.add("blr x9", insts.blr(9));
    ref cs.add("b #-8", insts.b(-8));
    ref cs.add("b #134217724", insts.b((1 << 27) - 4));
    ref cs.add("bl #4096", insts.bl(4096));
    ref cs.add("bl #-134217728", insts.bl(-(1 << 27)));
    var c = arm64.EQ;
    while c <= arm64.LE {
        ref cs.add("b.{cn(c)} #{4 * c - 40}", insts.bcond(c, 4 * c - 40));
        c += 1;
    }
    ref cs.add("adr x3, #-1048576", insts.adr(arm64.X3, -(1 << 20)));
    ref cs.add("adr x4, #1048575", insts.adr(arm64.X4, (1 << 20) - 1));
    ref cs.add("adrp x16, #4096", insts.adrp(arm64.X16, 1));
    ref cs.add("adrp x0, #-4294967296", insts.adrp(arm64.X0, -(1 << 20)));

    // floating point
    let List<int> fp1Ops = [insts.FMOV, insts.FABS, insts.FNEG, insts.FSQRT];
    let List<str> fp1Names = ["fmov", "fabs", "fneg", "fsqrt"];
    let List<int> fp2Ops = [insts.FMUL, insts.FDIV, insts.FADD, insts.FSUB, insts.FMAX, insts.FMIN, insts.FMAXNM, insts.FMINNM];
    let List<str> fp2Names = ["fmul", "fdiv", "fadd", "fsub", "fmax", "fmin", "fmaxnm", "fminnm"];
    for fsz in [4, 8] {
        i = 0;
        while i < 4 {
            let d = i * 7;
            let n = i * 5 + 1;
            let m = 31 - i * 3;
            var k = 0;
            while k < fp1Ops.len() {
                ref cs.add("{fp1Names[k]} {vn(d, fsz)}, {vn(n, fsz)}", insts.fp1(fp1Ops[k], fsz, d, n));
                k += 1;
            }
            k = 0;
            while k < fp2Ops.len() {
                ref cs.add("{fp2Names[k]} {vn(d, fsz)}, {vn(n, fsz)}, {vn(m, fsz)}", insts.fp2(fp2Ops[k], fsz, d, n, m));
                k += 1;
            }
            ref cs.add("fcmp {vn(n, fsz)}, {vn(m, fsz)}", insts.fcmp(fsz, n, m));
            ref cs.add("fcmp {vn(n, fsz)}, #0.0", insts.fcmpZero(fsz, n));
            ref cs.add("fcsel {vn(d, fsz)}, {vn(n, fsz)}, {vn(m, fsz)}, {cn(i * 3)}", insts.fcsel(fsz, d, n, m, i * 3));
            for sz in [4, 8] {
                let r = i * 6;
                ref cs.add("scvtf {vn(d, fsz)}, {rn(r, sz)}", insts.scvtf(fsz, sz, d, r));
                ref cs.add("ucvtf {vn(d, fsz)}, {rn(r, sz)}", insts.ucvtf(fsz, sz, d, r));
                ref cs.add("fcvtzs {rn(r, sz)}, {vn(n, fsz)}", insts.fcvtzs(sz, fsz, r, n));
                ref cs.add("fcvtzu {rn(r, sz)}, {vn(n, fsz)}", insts.fcvtzu(sz, fsz, r, n));
            }
            let r = i * 5 + 2;
            ref cs.add("fmov {rn(r, fsz)}, {vn(n, fsz)}", insts.fmovToGPR(fsz, r, n));
            ref cs.add("fmov {vn(d, fsz)}, {rn(r, fsz)}", insts.fmovFromGPR(fsz, d, r));
            i += 1;
        }
        let List<f64> fs = [f64(1.0), f64(-1.0), f64(0.5), f64(2.0), f64(31.0), f64(0.125), f64(-0.1875), f64(1.9375)];
        for f in fs {
            let imm = insts.fpImm8(eval.f64Bits(f));
            if imm < 0 { panic("{f}"); }
            ref cs.add("fmov {vn(5, fsz)}, #{gofmt.formatFloat(eval.f64Bits(f), u8(102), -1)}", insts.fmovImm(fsz, 5, imm));
        }
    }
    ref cs.add("fcvt d1, s2", insts.fcvt(8, 4, 1, 2));
    ref cs.add("fcvt s3, d4", insts.fcvt(4, 8, 3, 4));
    ref cs.add("movi v7.2d, #0000000000000000", insts.moviZero(7));
    neonCases(ref cs);

    // logical immediates: a spread of encodable values at both sizes
    var rng = h.newRng(1);
    let List<int> liOps = [insts.AND, insts.ORR, insts.EOR, insts.ANDS];
    let List<str> liNames = ["and", "orr", "eor", "ands"];
    i = 0;
    while i < 120 {
        let sz = 4 << (i & 1);
        let x = randomBitmask(ref rng, sz);
        ref cs.add("{liNames[i % 4]} {rn(arm64.X3, sz)}, {rn(arm64.X4, sz)}, #0x{h.hex(x)}", insts.logicImm(liOps[i % 4], sz, arm64.X3, arm64.X4, x));
        i += 1;
    }
    cs
}

fn treg(int op, int r) : str {
    if op == insts.LDRSBX || op == insts.LDRSHX || op == insts.LDRSW || insts.memSize(op) == 3 { return rn(r, 8); }
    rn(r, 4)
}

// unscaled is the LDUR/STUR spelling of a load or store mnemonic.
fn unscaled(view str nm) : str {
    if nm.startsWith("ldr") { return "ldur{nm.sub(3, nm.len())}"; }
    if nm.startsWith("str") { return "stur{nm.sub(3, nm.len())}"; }
    nm
}

// randomBitmask makes an encodable logical immediate: a rotated run of
// ones in an element of 2..64 bits, replicated.
fn randomBitmask(ref h.Rng rng, int sz) : int {
    loop {
        let esize = 2 << (ref rng.intn(6));
        if sz == 4 && esize == 64 { continue; }
        let ones = 1 + ref rng.intn(esize - 1);
        let rot = ref rng.intn(esize);
        var mask = -1;
        if esize < 64 { mask = (1 << esize) - 1; }
        var e = (1 << ones) - 1;
        e = (eval.lshr(e, rot) | eval.shl(e, esize - rot)) & mask;
        var x = 0;
        var i = 0;
        while i < 64 {
            x = x | (e << i);
            i += esize;
        }
        if sz == 4 { x = x & 4294967295; }
        return x;
    }
    0
}

// llvmMC assembles the lines and returns one word per line; ok false (and
// the test failed) if it could not.
fn llvmMC(ref t.T tt, view List<str> lines, ref bool ok) : List<int> {
    ok = false;
    var words = List<int>();
    let dir = h.tempDir(tt);
    let src = "{dir}/in.s";
    var sb = StrBuf.new();
    for l in lines { ref sb.write("{l}\n"); }
    h.writeFile(src, sb.str());
    let r = h.runArgv(["sh", "-c", "exec llvm-mc -triple=aarch64 -mattr=+lse,+sha2,+aes -show-encoding < \"$0\"", src]);
    h.cleanup(dir);
    if !r.ok || r.code != 0 || r.err != "" {
        ref tt.errorf("llvm-mc: exit {r.code}\n{r.err}");
        return words;
    }
    // encoding: [0xAA,0xBB,0xCC,0xDD]
    let key = "encoding: [";
    var p = 0;
    loop {
        let f = r.out.find(key, p);
        if f == null { break; }
        let s = f + key.len();
        var w = 0;
        var k = 0;
        var good = true;
        while k < 4 {
            let q = s + 5 * k;
            if q + 4 > r.out.len() || r.out.sub(q, q + 2) != "0x" {
                good = false;
                break;
            }
            var hok = false;
            let b = h.parseHex(r.out.sub(q + 2, q + 4), ref hok);
            if !hok { good = false; }
            w = w | (b << (8 * k));
            k += 1;
        }
        if good { ref words.push(w); }
        p = s;
    }
    if words.len() != lines.len() {
        ref tt.errorf("llvm-mc returned {words.len()} encodings for {lines.len()} lines");
        return words;
    }
    ok = true;
    words
}

fn goldenPath() : str { "tests/testdata/llvm-mc.golden" }

// readGolden reads the golden file into parallel lists.
fn readGolden(ref t.T tt, ref List<str> keys, ref List<int> words) : bool {
    let text = match fs.readText(goldenPath()) {
        Ok(s) => s,
        Err(_) => {
            ref tt.errorf("no llvm-mc on PATH and no {goldenPath()}");
            return false;
        },
    };
    for line in text.split("\n") {
        if line == "" || line.startsWith("#") { continue; }
        let i = line.find(" ") ?? -1;
        if i < 0 { continue; }
        var ok = false;
        let w = h.parseHex(line.sub(0, i), ref ok);
        if !ok {
            ref tt.errorf("{goldenPath()}: bad line {h.quote(line)}");
            return false;
        }
        ref keys.push(line.sub(i + 1, line.len()));
        ref words.push(w);
    }
    true
}

fn hex8(int w) : str {
    var s = h.hex(w);
    while s.len() < 8 { s = "0{s}"; }
    s
}

// sortStrs sorts strings by bytes (insertion into a sorted list).
fn sortStrs(view List<str> xs) : List<str> {
    var out = List<str>();
    for x in xs {
        var j = out.len();
        ref out.push(x);
        while j > 0 && less(x, out[j - 1]) {
            out[j] = out[j - 1];
            j -= 1;
        }
        out[j] = x;
    }
    out
}

fn less(view str a, view str b) : bool {
    var i = 0;
    while i < a.len() && i < b.len() {
        if a.byteAt(i) != b.byteAt(i) { return a.byteAt(i) < b.byteAt(i); }
        i += 1;
    }
    a.len() < b.len()
}

fn TestEncodings(ref t.T tt) {
    let cs = encodingCases();
    var keys = List<str>();
    var want = List<int>();
    if h.lookPath("llvm-mc") != "" {
        var ok = false;
        want = llvmMC(ref tt, cs.asm, ref ok);
        if !ok { return; }
        keys = cs.asm.clone();
        if (os.env("BIC_UPDATE_GOLDEN") ?? "") != "" {
            var b = StrBuf.new();
            ref b.write("# llvm-mc -triple=aarch64 -mattr=+lse,+sha2,+aes encodings of arm64_asm.bi's cases (BIC_UPDATE_GOLDEN=1 bic run unittest.bi -run Encodings)\n");
            let sorted = sortStrs(keys);
            var i = 0;
            while i < sorted.len() {
                if i == 0 || sorted[i - 1] != sorted[i] {
                    let k = sorted[i];
                    ref b.write("{hex8(want[lookup(keys, k)])} {k}\n");
                }
                i += 1;
            }
            fs.write(goldenPath(), b.str()).expect("cannot write {goldenPath()}");
        }
    } else if !readGolden(ref tt, ref keys, ref want) {
        return;
    }
    var idx = util.StrMap.new();
    var j = 0;
    while j < keys.len() {
        ref idx.put(keys[j], j);
        j += 1;
    }
    var bad = 0;
    var i = 0;
    while i < cs.asm.len() {
        let k = idx.get(cs.asm[i]);
        if k < 0 {
            ref tt.errorf("{h.quote(cs.asm[i])}: not in {goldenPath()} (run with llvm-mc and BIC_UPDATE_GOLDEN=1)");
        } else if want[k] != cs.word[i] {
            bad += 1;
            if bad <= 40 { ref tt.errorf("{cs.asm[i]} got {hex8(cs.word[i])}, llvm-mc {hex8(want[k])}"); }
        }
        i += 1;
    }
}

// neonCases are the NEON encoders the arm64 backend's vector code uses
// (neon.bi), with low and high registers.
fn neonCases(ref EncCases cs) {
    for rs in [[1, 2, 3], [31, 16, 8]] {
        let d = rs[0];
        let n = rs[1];
        let m = rs[2];
        // three registers of one arrangement
        let List<int> ops3 = [neon.V_ADD, neon.V_SUB, neon.V_MUL, neon.V_SQADD, neon.V_UQADD, neon.V_SQSUB, neon.V_UQSUB, neon.V_CMGT, neon.V_CMHI, neon.V_CMEQ,
            neon.V_SSHL, neon.V_USHL, neon.V_SMAX, neon.V_UMAX, neon.V_SMIN, neon.V_UMIN, neon.V_UABD, neon.V_ADDP, neon.V_ZIP1, neon.V_ZIP2, neon.V_UZP2];
        let List<str> names3 = ["add", "sub", "mul", "sqadd", "uqadd", "sqsub", "uqsub", "cmgt", "cmhi", "cmeq", "sshl", "ushl", "smax", "umax", "smin", "umin", "uabd", "addp", "zip1", "zip2", "uzp2"];
        let List<int> arrs = [neon.ARR_16B, neon.ARR_8H, neon.ARR_4S, neon.ARR_8B, neon.ARR_4H, neon.ARR_2S];
        for i, o in ops3 {
            for arr in arrs {
                let a = neon.arrName(arr);
                ref cs.add("{names3[i]} v{d}.{a}, v{n}.{a}, v{m}.{a}", neon.enc(o, arr, d, n, m, 0));
            }
        }
        for i, o in [neon.V_AND, neon.V_BIC, neon.V_ORR, neon.V_EOR, neon.V_BSL] {
            let nm = ["and", "bic", "orr", "eor", "bsl"][i];
            ref cs.add("{nm} v{d}.16b, v{n}.16b, v{m}.16b", neon.enc(o, neon.ARR_16B, d, n, m, 0));
            ref cs.add("{nm} v{d}.8b, v{n}.8b, v{m}.8b", neon.enc(o, neon.ARR_8B, d, n, m, 0));
        }
        for i, o in [neon.V_FADD, neon.V_FSUB, neon.V_FMUL, neon.V_FDIV, neon.V_FMAXNM, neon.V_FMINNM] {
            let nm = ["fadd", "fsub", "fmul", "fdiv", "fmaxnm", "fminnm"][i];
            for arr in [neon.ARR_2S, neon.ARR_4S, neon.ARR_2D] {
                let a = neon.arrName(arr);
                ref cs.add("{nm} v{d}.{a}, v{n}.{a}, v{m}.{a}", neon.enc(o, arr, d, n, m, 0));
            }
        }
        for i, o in [neon.V_FABS, neon.V_FNEG, neon.V_FSQRT] {
            let nm = ["fabs", "fneg", "fsqrt"][i];
            for arr in [neon.ARR_2S, neon.ARR_4S, neon.ARR_2D] {
                let a = neon.arrName(arr);
                ref cs.add("{nm} v{d}.{a}, v{n}.{a}", neon.enc(o, arr, d, n, -1, 0));
            }
        }
        // two registers
        for arr in [neon.ARR_16B, neon.ARR_8H, neon.ARR_4S] {
            let a = neon.arrName(arr);
            ref cs.add("abs v{d}.{a}, v{n}.{a}", neon.enc(neon.V_ABS, arr, d, n, 0, 0));
            ref cs.add("neg v{d}.{a}, v{n}.{a}", neon.enc(neon.V_NEG, arr, d, n, 0, 0));
            ref cs.add("cmlt v{d}.{a}, v{n}.{a}, #0", neon.enc(neon.V_CMLT0, arr, d, n, 0, 0));
            ref cs.add("cmeq v{d}.{a}, v{n}.{a}, #0", neon.enc(neon.V_CMEQ0, arr, d, n, 0, 0));
        }
        ref cs.add("uaddlp v{d}.8h, v{n}.16b", neon.enc(neon.V_UADDLP, neon.ARR_16B, d, n, 0, 0));
        ref cs.add("uaddlp v{d}.4s, v{n}.8h", neon.enc(neon.V_UADDLP, neon.ARR_8H, d, n, 0, 0));
        ref cs.add("uaddlp v{d}.2d, v{n}.4s", neon.enc(neon.V_UADDLP, neon.ARR_4S, d, n, 0, 0));
        ref cs.add("uadalp v{d}.2d, v{n}.4s", neon.enc(neon.V_UADALP, neon.ARR_4S, d, n, 0, 0));
        ref cs.add("sqxtn v{d}.4h, v{n}.4s", neon.enc(neon.V_SQXTN, neon.ARR_4H, d, n, 0, 0));
        ref cs.add("sqxtn2 v{d}.8h, v{n}.4s", neon.enc(neon.V_SQXTN2, neon.ARR_8H, d, n, 0, 0));
        ref cs.add("sqxtun v{d}.8b, v{n}.8h", neon.enc(neon.V_SQXTUN, neon.ARR_8B, d, n, 0, 0));
        ref cs.add("sqxtun2 v{d}.16b, v{n}.8h", neon.enc(neon.V_SQXTUN2, neon.ARR_16B, d, n, 0, 0));
        ref cs.add("rev32 v{d}.8h, v{n}.8h", neon.enc(neon.V_REV32, neon.ARR_8H, d, n, 0, 0));
        ref cs.add("smull v{d}.4s, v{n}.4h, v{m}.4h", neon.enc(neon.V_SMULL, neon.ARR_4H, d, n, m, 0));
        ref cs.add("smull2 v{d}.4s, v{n}.8h, v{m}.8h", neon.enc(neon.V_SMULL2, neon.ARR_8H, d, n, m, 0));
        ref cs.add("umull v{d}.2d, v{n}.2s, v{m}.2s", neon.enc(neon.V_UMULL, neon.ARR_2S, d, n, m, 0));
        ref cs.add("umull v{d}.4s, v{n}.4h, v{m}.4h", neon.enc(neon.V_UMULL, neon.ARR_4H, d, n, m, 0));
        ref cs.add("xtn v{d}.2s, v{n}.2d", neon.enc(neon.V_XTN, neon.ARR_2S, d, n, 0, 0));
        ref cs.add("xtn v{d}.4h, v{n}.4s", neon.enc(neon.V_XTN, neon.ARR_4H, d, n, 0, 0));
        // the SHA2 extension
        ref cs.add("sha256h q{d}, q{n}, v{m}.4s", neon.enc(neon.V_SHA256H, neon.ARR_4S, d, n, m, 0));
        ref cs.add("sha256h2 q{d}, q{n}, v{m}.4s", neon.enc(neon.V_SHA256H2, neon.ARR_4S, d, n, m, 0));
        ref cs.add("sha256su0 v{d}.4s, v{n}.4s", neon.enc(neon.V_SHA256SU0, neon.ARR_4S, d, n, 0, 0));
        ref cs.add("sha256su1 v{d}.4s, v{n}.4s, v{m}.4s", neon.enc(neon.V_SHA256SU1, neon.ARR_4S, d, n, m, 0));
        ref cs.add("pmull v{d}.1q, v{n}.1d, v{m}.1d", neon.enc(neon.V_PMULL, neon.ARR_2D, d, n, m, 0));
        ref cs.add("pmull2 v{d}.1q, v{n}.2d, v{m}.2d", neon.enc(neon.V_PMULL2, neon.ARR_2D, d, n, m, 0));
        ref cs.add("aese v{d}.16b, v{n}.16b", neon.enc(neon.V_AESE, neon.ARR_16B, d, n, 0, 0));
        ref cs.add("aesmc v{d}.16b, v{n}.16b", neon.enc(neon.V_AESMC, neon.ARR_16B, d, n, 0, 0));
        // 64-bit lanes (u64x2)
        ref cs.add("add v{d}.2d, v{n}.2d, v{m}.2d", neon.enc(neon.V_ADD, neon.ARR_2D, d, n, m, 0));
        ref cs.add("sub v{d}.2d, v{n}.2d, v{m}.2d", neon.enc(neon.V_SUB, neon.ARR_2D, d, n, m, 0));
        ref cs.add("ushl v{d}.2d, v{n}.2d, v{m}.2d", neon.enc(neon.V_USHL, neon.ARR_2D, d, n, m, 0));
        for sh in [1, 26, 63] {
            ref cs.add("shl v{d}.2d, v{n}.2d, #{sh}", neon.enc(neon.V_SHL, neon.ARR_2D, d, n, 0, sh));
            ref cs.add("ushr v{d}.2d, v{n}.2d, #{sh}", neon.enc(neon.V_USHR, neon.ARR_2D, d, n, 0, sh));
        }
        // shifts by an immediate, widening moves
        for sh in [1, 7, 15] {
            ref cs.add("shl v{d}.8h, v{n}.8h, #{sh}", neon.enc(neon.V_SHL, neon.ARR_8H, d, n, 0, sh));
            ref cs.add("sshr v{d}.8h, v{n}.8h, #{sh}", neon.enc(neon.V_SSHR, neon.ARR_8H, d, n, 0, sh));
            ref cs.add("ushr v{d}.8h, v{n}.8h, #{sh}", neon.enc(neon.V_USHR, neon.ARR_8H, d, n, 0, sh));
            ref cs.add("shl v{d}.4s, v{n}.4s, #{2 * sh}", neon.enc(neon.V_SHL, neon.ARR_4S, d, n, 0, 2 * sh));
            ref cs.add("sshr v{d}.4s, v{n}.4s, #{2 * sh}", neon.enc(neon.V_SSHR, neon.ARR_4S, d, n, 0, 2 * sh));
            ref cs.add("ushr v{d}.4s, v{n}.4s, #{2 * sh}", neon.enc(neon.V_USHR, neon.ARR_4S, d, n, 0, 2 * sh));
            ref cs.add("sri v{d}.4s, v{n}.4s, #{2 * sh}", neon.enc(neon.V_SRI, neon.ARR_4S, d, n, 0, 2 * sh));
        }
        ref cs.add("ushr v{d}.4s, v{n}.4s, #32", neon.enc(neon.V_USHR, neon.ARR_4S, d, n, 0, 32));
        ref cs.add("sxtl v{d}.4s, v{n}.4h", neon.enc(neon.V_SXTL, neon.ARR_4H, d, n, 0, 0));
        ref cs.add("sxtl2 v{d}.4s, v{n}.8h", neon.enc(neon.V_SXTL2, neon.ARR_8H, d, n, 0, 0));
        ref cs.add("uxtl v{d}.8h, v{n}.8b", neon.enc(neon.V_UXTL, neon.ARR_8B, d, n, 0, 0));
        ref cs.add("uxtl2 v{d}.8h, v{n}.16b", neon.enc(neon.V_UXTL2, neon.ARR_16B, d, n, 0, 0));
        ref cs.add("uxtl v{d}.4s, v{n}.4h", neon.enc(neon.V_UXTL, neon.ARR_4H, d, n, 0, 0));
        ref cs.add("uxtl2 v{d}.4s, v{n}.8h", neon.enc(neon.V_UXTL2, neon.ARR_8H, d, n, 0, 0));
        // lanes and registers; x30 for the general registers (31 is wzr)
        let g = if d == 31 { 30 } else { d };
        let gn = if n == 16 { 30 } else { n };
        ref cs.add("dup v{d}.4s, w{gn}", neon.enc(neon.V_DUPG, neon.ARR_4S, d, gn, 0, 0));
        ref cs.add("dup v{d}.8h, w{gn}", neon.enc(neon.V_DUPG, neon.ARR_8H, d, gn, 0, 0));
        ref cs.add("dup v{d}.2d, x{gn}", neon.enc(neon.V_DUPG, neon.ARR_2D, d, gn, 0, 0));
        ref cs.add("dup v{d}.2d, xzr", neon.enc(neon.V_DUPG, neon.ARR_2D, d, arm64.ZR, 0, 0));
        ref cs.add("dup v{d}.2s, v{n}.s[1]", neon.enc(neon.V_DUPE, neon.ARR_2S, d, n, 0, 1));
        ref cs.add("dup v{d}.4s, v{n}.s[3]", neon.enc(neon.V_DUPE, neon.ARR_4S, d, n, 0, 3));
        ref cs.add("dup v{d}.2d, v{n}.d[1]", neon.enc(neon.V_DUPE, neon.ARR_2D, d, n, 0, 1));
        ref cs.add("mov v{d}.s[2], w{gn}", neon.enc(neon.V_INSG, neon.ARR_4S, d, gn, 0, 2));
        ref cs.add("mov v{d}.s[1], wzr", neon.enc(neon.V_INSG, neon.ARR_4S, d, arm64.ZR, 0, 1));
        ref cs.add("mov v{d}.s[3], v{n}.s[0]", neon.enc(neon.V_INSE, neon.ARR_4S, d, n, 0, 3));
        ref cs.add("mov v{d}.s[1], v{n}.s[2]", neon.enc(neon.V_INSE, neon.ARR_4S, d, n, 0, (2 << 4) | 1));
        ref cs.add("mov v{d}.d[1], v{n}.d[0]", neon.enc(neon.V_INSE, neon.ARR_2D, d, n, 0, 1));
        ref cs.add("umov w{g}, v{n}.s[0]", neon.enc(neon.V_UMOV, neon.ARR_4S, g, n, 0, 0));
        ref cs.add("umov w{g}, v{n}.s[3]", neon.enc(neon.V_UMOV, neon.ARR_4S, g, n, 0, 3));
        ref cs.add("umov x{g}, v{n}.d[1]", neon.enc(neon.V_UMOV, neon.ARR_2D, g, n, 0, 1));
        ref cs.add("mov s{d}, v{n}.s[2]", neon.enc(neon.V_DUPS, neon.ARR_4S, d, n, 0, 2));
        ref cs.add("mov d{d}, v{n}.d[1]", neon.enc(neon.V_DUPS, neon.ARR_2D, d, n, 0, 1));
        ref cs.add("movi v{d}.16b, #0x8f", neon.enc(neon.V_MOVI, neon.ARR_16B, d, 0, 0, 0x8f));
        ref cs.add("movi v{d}.16b, #0x1", neon.enc(neon.V_MOVI, neon.ARR_16B, d, 0, 0, 1));
        ref cs.add("movi v{d}.2d, #0000000000000000", neon.enc(neon.V_MOVI, neon.ARR_2D, d, 0, 0, 0));
        ref cs.add("tbl v{d}.16b, \{ v{n}.16b \}, v{m}.16b", neon.enc(neon.V_TBL, neon.ARR_16B, d, n, m, 0));
        for k in [1, 8, 15] { ref cs.add("ext v{d}.16b, v{n}.16b, v{m}.16b, #{k}", neon.enc(neon.V_EXT, neon.ARR_16B, d, n, m, k)); }
        ref cs.add("mov v{d}.16b, v{n}.16b", neon.mov(d, n));
    }
}

// lookup is the index of k in keys (-1 for none).
fn lookup(view List<str> keys, view str k) : int {
    var i = 0;
    while i < keys.len() {
        if keys[i] == k { return i; }
        i += 1;
    }
    -1
}

// decodeBitmask is DecodeBitMasks from the Arm ARM (the wmask result).
fn decodeBitmask(int n, int immr, int imms, int sz, ref bool ok) : int {
    ok = false;
    let v = (n << 6) | ((~imms) & 63);
    if v == 0 { return 0; }
    let l = 31 - leadingZeros32(v);
    let esize = 1 << l;
    let levels = esize - 1;
    let s = imms & levels;
    let r = immr & levels;
    if s == levels { return 0; }
    var welem = eval.shl(1, s + 1) - 1;
    if r > 0 { welem = eval.lshr(welem, r) | eval.shl(welem, esize - r); }
    if esize < 64 { welem = welem & ((1 << esize) - 1); }
    var x = 0;
    var i = 0;
    while i < 64 {
        x = x | (welem << i);
        i += esize;
    }
    if sz == 4 {
        if esize == 64 { return 0; }
        x = x & 4294967295;
    }
    ok = true;
    x
}

fn leadingZeros32(int v) : int {
    var n = 0;
    var i = 31;
    while i >= 0 && (v & (1 << i)) == 0 {
        n += 1;
        i -= 1;
    }
    n
}

// TestBitmaskRoundTrip enumerates every logical immediate encoding and
// checks that encodeBitmask inverts DecodeBitMasks, and that it rejects
// random non-encodable values.
fn TestBitmaskRoundTrip(ref t.T tt) {
    var valid = List<int>();
    for sz in [4, 8] {
        var seen = List<int>();
        var n = 0;
        while n < 2 {
            var immr = 0;
            while immr < 64 {
                var imms = 0;
                while imms < 64 {
                    var ok = false;
                    let x = decodeBitmask(n, immr, imms, sz, ref ok);
                    if ok && !(sz == 4 && (immr > 31 || n == 1)) {
                        ref seen.push(x);
                        if sz == 8 { ref valid.push(x); }
                        let bm = insts.encodeBitmask(x, sz);
                        if !bm.ok {
                            ref tt.errorf("size {sz}: 0x{h.hex(x)} (n={n} immr={immr} imms={imms}) not encoded");
                            return;
                        }
                        var ok2 = false;
                        let y = decodeBitmask(bm.n, bm.immr, bm.imms, sz, ref ok2);
                        if y != x {
                            ref tt.errorf("size {sz}: 0x{h.hex(x)} encodes to n={bm.n} immr={bm.immr} imms={bm.imms} which decodes to 0x{h.hex(y)}");
                            return;
                        }
                    }
                    imms += 1;
                }
                immr += 1;
            }
            n += 1;
        }
        let want = if sz == 4 { 1302 } else { 5334 };
        let count = distinct(seen);
        if count != want { ref tt.errorf("size {sz}: {count} encodable values, want {want}"); }
    }
    let sv = sortInts(valid);
    var rng = h.newRng(2);
    var i = 0;
    while i < 100000 {
        let x = eval.lshr(ref rng.u64(), ref rng.intn(64));
        let ok = insts.encodeBitmask(x, 8).ok;
        let isValid = binSearch(sv, x);
        if ok != isValid {
            ref tt.errorf("0x{h.hex(x)}: encodable={ok}, want {isValid}");
            return;
        }
        i += 1;
    }
}

// sortInts sorts unsigned values (a merge sort).
fn sortInts(view List<int> xs) : List<int> {
    if xs.len() <= 1 { return xs.clone(); }
    let mid = xs.len() / 2;
    var a = List<int>();
    var b = List<int>();
    var i = 0;
    while i < xs.len() {
        if i < mid { ref a.push(xs[i]); } else { ref b.push(xs[i]); }
        i += 1;
    }
    let sa = sortInts(a);
    let sb = sortInts(b);
    var out = List<int>.withCapacity(xs.len());
    var p = 0;
    var q = 0;
    while p < sa.len() || q < sb.len() {
        if q >= sb.len() || (p < sa.len() && eval.ule(sa[p], sb[q])) {
            ref out.push(sa[p]);
            p += 1;
        } else {
            ref out.push(sb[q]);
            q += 1;
        }
    }
    out
}

fn distinct(view List<int> xs) : int {
    let s = sortInts(xs);
    var n = 0;
    var i = 0;
    while i < s.len() {
        if i == 0 || s[i] != s[i - 1] { n += 1; }
        i += 1;
    }
    n
}

fn binSearch(view List<int> s, int x) : bool {
    var lo = 0;
    var hi = s.len();
    while lo < hi {
        let mid = (lo + hi) / 2;
        if s[mid] == x { return true; }
        if eval.ult(s[mid], x) { lo = mid + 1; } else { hi = mid; }
    }
    false
}

// TestFPImm8 checks fpImm8 against the Arm ARM's VFPExpandImm.
fn TestFPImm8(ref t.T tt) {
    var imm = 0;
    while imm < 256 {
        let b6 = (imm >> 6) & 1;
        let exp = ((b6 ^ 1) << 10) | ((b6 * 255) << 2) | ((imm >> 4) & 3);
        let bits = ((imm >> 7) << 63) | (exp << 52) | ((imm & 15) << 48);
        let got = insts.fpImm8(bits);
        if got != imm { ref tt.errorf("{eval.f64From(bits)}: fpImm8 = {got}; want {imm}"); }
        imm += 1;
    }
    let List<int> bad = [0, eval.f64Bits(f64(0.1)), eval.f64Bits(f64(33.0)), eval.f64Bits(f64(0.03125)), 9218868437227405312, 9221120237041090561];
    for b in bad {
        if insts.fpImm8(b) >= 0 { ref tt.errorf("{eval.f64From(b)} encoded"); }
    }
}

fn word(view List<u8> code, int i) : int { int(code[i]) | (int(code[i + 1]) << 8) | (int(code[i + 2]) << 16) | (int(code[i + 3]) << 24) }

// TestAsmLabelsAndRelocs checks branch fixups and symbol relocations.
fn TestAsmLabelsAndRelocs(ref t.T tt) {
    var a = asm.newAsm();
    let top = ref a.newLabel();
    let end = ref a.newLabel();
    ref a.bind(top);
    ref a.cbzLabel(8, arm64.X0, end);
    ref a.emit(insts.addImm(insts.SUB, 8, arm64.X0, arm64.X0, 1));
    ref a.bcondLabel(arm64.NE, top);
    ref a.bLabel(top);
    ref a.bind(end);
    ref a.addrOf(arm64.X1, "data", 8);
    ref a.loadGOT(arm64.X16, "puts");
    ref a.emit(insts.ret(arm64.LR));
    ref a.finish();
    if a.err != "" {
        ref tt.errorf(a.err);
        return;
    }
    var code = a.buf;
    let rel = a.relocs;
    let List<str> want = ["cbz x0, #16", "sub x0, x0, #1", "b.ne #-8", "b #-12", "adrp x1, #0", "add x1, x1, #0", "adrp x16, #0", "ldr x16, [x16]", "ret"];
    if h.lookPath("llvm-mc") != "" {
        var ok = false;
        let words = llvmMC(ref tt, want, ref ok);
        if !ok { return; }
        var i = 0;
        while i < words.len() {
            let got = word(code, 4 * i);
            if got != words[i] { ref tt.errorf("{want[i]}: got {hex8(got)} want {hex8(words[i])}"); }
            i += 1;
        }
    }
    if rel.len() != 4 || rel[0].kind != arm64.REL_ADR_PAGE || rel[1].kind != arm64.REL_ADD_LO12 || rel[2].kind != arm64.REL_GOT_PAGE || rel[3].kind != arm64.REL_GOT_LO12 {
        ref tt.errorf("relocs: {rel.len()}");
        return;
    }
    // Apply: data at 0x12345678, code at 0x400000 + offset; GOT slot at 0x500010.
    let base = 4194304;
    let List<int> targets = [305419896, 305419896, 5242896, 5242896];
    var k = 0;
    while k < 4 {
        let e = arm64.apply(ref code, rel[k], base + rel[k].off, targets[k]);
        if e != "" {
            ref tt.errorf(e);
            return;
        }
        k += 1;
    }
    // adrp x1: pages = (0x12345680>>12) - (0x400010>>12) = 0x12345 - 0x400
    let w0 = word(code, rel[0].off);
    let e0 = insts.adrp(arm64.X1, 74565 - 1024) & 4294967295;
    if w0 != e0 { ref tt.errorf("adrp: {hex8(w0)} want {hex8(e0)}"); }
    let w1 = word(code, rel[1].off);
    let e1 = insts.addImm(insts.ADD, 8, arm64.X1, arm64.X1, 1664) & 4294967295;
    if w1 != e1 { ref tt.errorf("add lo12: {hex8(w1)} want {hex8(e1)}"); }
    let w3 = word(code, rel[3].off);
    let e3 = insts.ldStImm(insts.LDRX, insts.num(arm64.X16), arm64.X16, 16) & 4294967295;
    if w3 != e3 { ref tt.errorf("ldr got lo12: {hex8(w3)} want {hex8(e3)}"); }
}
