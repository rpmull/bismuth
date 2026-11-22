// be_carry: wide products and carry chains (mbe/isel_carry.bi, issue
// #273). Functions written in the IR shapes core.mulWide, core.addCarry
// and core.subBorrow lower to are checked three ways: the instructions
// selected (one MUL for a Mul and UMulH pair, ADD/ADC and SUB/SBB chains
// on x86-64, ADDS/ADCS and SUBS/SBCS on AArch64, no compares), the exact
// encodings of those instructions, and the compiled code's results
// against the IR interpreter on edge and random inputs.

import tests.t;
import tests.be_help as h;
import tests.opt_helpers as oh;
import util;
import mir.ir;
import mir.parse;
import mir.interp;
import mx86.x86;
import mx86.asm;
import mx86.insts;
import mbe.mir;
import mbe.isel;
import mbe.arm64_mir as am;
import marm64.arm64;
import marm64.insts as ai;

fn register(ref t.Suite s) {
    ref s.add("TestCarryChainSelection");
    ref s.add("TestCarryChainSelectionARM64");
    ref s.add("TestCarryEncodings");
    ref s.add("TestCarryChainsMatchInterpreter");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestCarryChainSelection" {
        TestCarryChainSelection(ref tt);
    } else if name == "TestCarryChainSelectionARM64" {
        TestCarryChainSelectionARM64(ref tt);
    } else if name == "TestCarryEncodings" {
        TestCarryEncodings(ref tt);
    } else if name == "TestCarryChainsMatchInterpreter" {
        TestCarryChainsMatchInterpreter(ref tt);
    } else {
        return false;
    }
    true
}

// SRC holds the functions under test. add4 and sub4 are four-limb
// addCarry and subBorrow chains over loaded operands; mac is
// mulWide(a, b) + t + c with the carries added into the high half; cin
// takes a carry in from a parameter and passes its carry out to a second
// unit; subk1 subtracts a borrow alone; the others use carries in
// branches and selects, across a store, before the chain ends, as
// ugt compares and twice.
const SRC = "func @add4(i64, i64, i64, i64, i64, i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Param [3]
  v4:i64 = Param [4]
  v5:i64 = Param [5]
  v6:i64 = Param [6]
  v7:i64 = Param [7]
  v8:ptr = Alloca [64, 8]
  v9:i64 = Const [8]
  v10:i64 = Const [16]
  v11:i64 = Const [24]
  v12:i64 = Const [32]
  v13:i64 = Const [40]
  v14:i64 = Const [48]
  v15:i64 = Const [56]
  v16:ptr = PtrAdd v8 v9
  v17:ptr = PtrAdd v8 v10
  v18:ptr = PtrAdd v8 v11
  v19:ptr = PtrAdd v8 v12
  v20:ptr = PtrAdd v8 v13
  v21:ptr = PtrAdd v8 v14
  v22:ptr = PtrAdd v8 v15
  v23:void = Store v8 v0
  v24:void = Store v16 v1
  v25:void = Store v17 v2
  v26:void = Store v18 v3
  v27:void = Store v19 v4
  v28:void = Store v20 v5
  v29:void = Store v21 v6
  v30:void = Store v22 v7
  v31:i64 = Load v8
  v32:i64 = Load v19
  v33:i64 = Add v31 v32
  v34:i1 = ICmp [ult] v33 v31
  v35:i64 = ZExt v34
  v36:i64 = Load v16
  v37:i64 = Load v20
  v38:i64 = Add v36 v37
  v39:i1 = ICmp [ult] v38 v36
  v40:i64 = Add v38 v35
  v41:i1 = ICmp [ult] v40 v38
  v42:i64 = ZExt v39
  v43:i64 = ZExt v41
  v44:i64 = Or v42 v43
  v45:i64 = Load v17
  v46:i64 = Load v21
  v47:i64 = Add v45 v46
  v48:i1 = ICmp [ult] v47 v45
  v49:i64 = Add v47 v44
  v50:i1 = ICmp [ult] v49 v47
  v51:i64 = ZExt v48
  v52:i64 = ZExt v50
  v53:i64 = Or v51 v52
  v54:i64 = Load v18
  v55:i64 = Load v22
  v56:i64 = Add v54 v55
  v57:i1 = ICmp [ult] v56 v54
  v58:i64 = Add v56 v53
  v59:i1 = ICmp [ult] v58 v56
  v60:i64 = ZExt v57
  v61:i64 = ZExt v59
  v62:i64 = Or v60 v61
  v63:i64 = Const [3]
  v64:i64 = Const [5]
  v65:i64 = Const [7]
  v66:i64 = Const [32]
  v67:i64 = Mul v40 v63
  v68:i64 = Mul v49 v64
  v69:i64 = Mul v58 v65
  v70:i64 = Shl v62 v66
  v71:i64 = Xor v33 v67
  v72:i64 = Xor v71 v68
  v73:i64 = Xor v72 v69
  v74:i64 = Xor v73 v70
  Ret v74
\}

func @sub4(i64, i64, i64, i64, i64, i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Param [3]
  v4:i64 = Param [4]
  v5:i64 = Param [5]
  v6:i64 = Param [6]
  v7:i64 = Param [7]
  v8:ptr = Alloca [64, 8]
  v9:i64 = Const [8]
  v10:i64 = Const [16]
  v11:i64 = Const [24]
  v12:i64 = Const [32]
  v13:i64 = Const [40]
  v14:i64 = Const [48]
  v15:i64 = Const [56]
  v16:ptr = PtrAdd v8 v9
  v17:ptr = PtrAdd v8 v10
  v18:ptr = PtrAdd v8 v11
  v19:ptr = PtrAdd v8 v12
  v20:ptr = PtrAdd v8 v13
  v21:ptr = PtrAdd v8 v14
  v22:ptr = PtrAdd v8 v15
  v23:void = Store v8 v0
  v24:void = Store v16 v1
  v25:void = Store v17 v2
  v26:void = Store v18 v3
  v27:void = Store v19 v4
  v28:void = Store v20 v5
  v29:void = Store v21 v6
  v30:void = Store v22 v7
  v31:i64 = Load v8
  v32:i64 = Load v19
  v33:i64 = Sub v31 v32
  v34:i1 = ICmp [ult] v31 v32
  v35:i64 = ZExt v34
  v36:i64 = Load v16
  v37:i64 = Load v20
  v38:i64 = Sub v36 v37
  v39:i1 = ICmp [ult] v36 v37
  v40:i64 = Sub v38 v35
  v41:i1 = ICmp [ult] v38 v35
  v42:i64 = ZExt v39
  v43:i64 = ZExt v41
  v44:i64 = Or v42 v43
  v45:i64 = Load v17
  v46:i64 = Load v21
  v47:i64 = Sub v45 v46
  v48:i1 = ICmp [ult] v45 v46
  v49:i64 = Sub v47 v44
  v50:i1 = ICmp [ult] v47 v44
  v51:i64 = ZExt v48
  v52:i64 = ZExt v50
  v53:i64 = Or v51 v52
  v54:i64 = Load v18
  v55:i64 = Load v22
  v56:i64 = Sub v54 v55
  v57:i1 = ICmp [ult] v54 v55
  v58:i64 = Sub v56 v53
  v59:i1 = ICmp [ult] v56 v53
  v60:i64 = ZExt v57
  v61:i64 = ZExt v59
  v62:i64 = Or v60 v61
  v63:i64 = Const [3]
  v64:i64 = Const [5]
  v65:i64 = Const [7]
  v66:i64 = Const [32]
  v67:i64 = Mul v40 v63
  v68:i64 = Mul v49 v64
  v69:i64 = Mul v58 v65
  v70:i64 = Shl v62 v66
  v71:i64 = Xor v33 v67
  v72:i64 = Xor v71 v68
  v73:i64 = Xor v72 v69
  v74:i64 = Xor v73 v70
  Ret v74
\}

func @mac(i64, i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Param [3]
  v4:i64 = Mul v1 v2
  v5:i64 = UMulH v1 v2
  v6:i64 = Add v4 v0
  v7:i1 = ICmp [ult] v6 v4
  v8:i64 = ZExt v7
  v9:i64 = Add v6 v3
  v10:i1 = ICmp [ult] v9 v6
  v11:i64 = ZExt v10
  v12:i64 = Add v5 v8
  v13:i64 = Add v12 v11
  v14:i64 = Const [-7046029254386353131]
  v15:i64 = Mul v13 v14
  v16:i64 = Xor v9 v15
  Ret v16
\}

func @cin(i64, i64, i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Param [3]
  v4:i64 = Param [4]
  v5:i64 = Const [1]
  v6:i64 = And v2 v5
  v7:i64 = Add v0 v1
  v8:i1 = ICmp [ult] v7 v0
  v9:i64 = Add v7 v6
  v10:i1 = ICmp [ult] v9 v7
  v11:i64 = ZExt v8
  v12:i64 = ZExt v10
  v13:i64 = Or v11 v12
  v14:i64 = Add v3 v4
  v15:i1 = ICmp [ult] v14 v3
  v16:i64 = Add v14 v13
  v17:i1 = ICmp [ult] v16 v14
  v18:i64 = ZExt v15
  v19:i64 = ZExt v17
  v20:i64 = Or v18 v19
  v21:i64 = Const [3]
  v22:i64 = Const [40]
  v23:i64 = Mul v16 v21
  v24:i64 = Shl v20 v22
  v25:i64 = Xor v9 v23
  v26:i64 = Xor v25 v24
  Ret v26
\}

func @subk1(i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Sub v0 v1
  v4:i1 = ICmp [ult] v0 v1
  v5:i64 = ZExt v4
  v6:i64 = Sub v2 v5
  v7:i1 = ICmp [ult] v2 v5
  v8:i64 = ZExt v7
  v9:i64 = Const [3]
  v10:i64 = Const [50]
  v11:i64 = Mul v6 v9
  v12:i64 = Shl v8 v10
  v13:i64 = Xor v3 v11
  v14:i64 = Xor v13 v12
  Ret v14
\}

func @branch(i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Add v0 v1
  v3:i1 = ICmp [ult] v2 v0
  If v3 -> b1 b2
b1: <- b0
  v4:i64 = Const [85]
  v5:i64 = Xor v2 v4
  Ret v5
b2: <- b0
  Ret v2
\}

func @select(i64, i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Param [3]
  v4:i64 = Add v0 v1
  v5:i1 = ICmp [ult] v4 v1
  v6:i64 = Select v5 v2 v3
  v7:i64 = Xor v6 v4
  Ret v7
\}

func @storebetween(i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:ptr = Alloca [8, 8]
  v4:void = Store v3 v1
  v5:i64 = Load v3
  v6:i64 = Add v0 v5
  v7:i1 = ICmp [ult] v6 v0
  v8:i64 = ZExt v7
  v9:i64 = Const [7]
  v10:void = Store v3 v9
  v11:i64 = Load v3
  v12:i64 = Add v2 v8
  v13:i64 = Xor v12 v6
  v14:i64 = Xor v13 v11
  Ret v14
\}

func @earlyuse(i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Add v0 v1
  v4:i1 = ICmp [ult] v3 v0
  v5:i64 = ZExt v4
  v6:i64 = Const [3]
  v7:i64 = Mul v3 v6
  v8:i64 = Add v2 v5
  v9:i64 = Xor v8 v7
  Ret v9
\}

func @ugt(i64, i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Add v0 v1
  v4:i1 = ICmp [ugt] v0 v3
  v5:i64 = ZExt v4
  v6:i64 = Add v5 v2
  v7:i64 = Xor v6 v3
  Ret v7
\}

func @twice(i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Add v0 v1
  v3:i1 = ICmp [ult] v2 v1
  v4:i64 = ZExt v3
  v5:i64 = ZExt v3
  v6:i64 = Const [3]
  v7:i64 = Const [5]
  v8:i64 = Shl v4 v6
  v9:i64 = Mul v5 v7
  v10:i64 = Xor v8 v9
  v11:i64 = Xor v10 v2
  Ret v11
\}

func @mulwide(i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = UMulH v0 v1
  v3:i64 = Mul v1 v0
  v4:i64 = Const [7]
  v5:i64 = Mul v2 v4
  v6:i64 = Xor v3 v5
  Ret v6
\}

func @mulmem(i64, i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:ptr = Alloca [8, 8]
  v3:void = Store v2 v1
  v4:i64 = Load v2
  v5:i64 = UMulH v0 v4
  Ret v5
\}
";

// Fn is a function of SRC and its number of parameters.
struct Fn {
    str name;
    int n;
}

fn fns() : List<Fn> {
    let List<str> names = ["add4", "sub4", "mac", "cin", "subk1", "branch", "select", "storebetween", "earlyuse", "ugt", "twice", "mulwide", "mulmem"];
    let List<int> ns = [8, 8, 4, 5, 3, 2, 4, 3, 3, 3, 2, 2, 2];
    var r = List<Fn>();
    var i = 0;
    while i < names.len() {
        ref r.push(Fn { name: names[i], n: ns[i] });
        i += 1;
    }
    r
}

fn funcIndex(view ir.Module m, view str name) : int {
    var i = 0;
    while i < m.funcs.len() {
        if m.funcs[i].name == name { return i; }
        i += 1;
    }
    -1
}

// selected runs instruction selection on function name of SRC.
fn selected(view str name, bool arm64) : mir.MFunc {
    let m = parse.parseModule(SRC);
    var fb = isel.newFB("linux");
    fb.arm64 = arm64;
    let fi = funcIndex(m, name);
    isel.reset(ref fb, m.funcs[fi]);
    isel.build(ref fb, m.funcs[fi]);
    fb.mf
}

// Counts are the instructions of interest in a selected function.
struct Counts {
    int add;
    int adc;
    int sub;
    int sbb;
    int cmp;
    int setcc;
    int mul;
    int imul;
}

fn count(view mir.MFunc mf) : Counts {
    var c = Counts { add: 0, adc: 0, sub: 0, sbb: 0, cmp: 0, setcc: 0, mul: 0, imul: 0 };
    for h in mf.blocks {
        for ins in mf.bl[h].insts {
            if ins.op == mir.M_ALU {
                if ins.sub == insts.ADD { c.add += 1; }
                if ins.sub == insts.ADC { c.adc += 1; }
                if ins.sub == insts.SUB { c.sub += 1; }
                if ins.sub == insts.SBB { c.sbb += 1; }
                if ins.sub == insts.CMP { c.cmp += 1; }
            } else if ins.op == mir.M_SETCC {
                c.setcc += 1;
            } else if ins.op == mir.M_UNARY && ins.sub == insts.MUL {
                c.mul += 1;
            } else if ins.op == mir.M_IMUL2 || ins.op == mir.M_IMUL3 {
                c.imul += 1;
            } else if ins.op == am.MA_ALU {
                if ins.sub == am.A64_ADDS { c.add += 1; }
                if ins.sub == am.A64_ADCS { c.adc += 1; }
                if ins.sub == am.A64_SUBS { c.sub += 1; }
                if ins.sub == am.A64_SBCS { c.sbb += 1; }
            } else if ins.op == am.MA_CMP {
                c.cmp += 1;
            } else if ins.op == am.MA_CSET {
                c.setcc += 1;
            }
        }
    }
    c
}

fn countsString(view Counts c) : str { "add {c.add} adc {c.adc} sub {c.sub} sbb {c.sbb} cmp {c.cmp} setcc {c.setcc} mul {c.mul} imul {c.imul}" }

fn expectCounts(ref t.T tt, view str name, bool arm64, view Counts want) {
    let mf = selected(name, arm64);
    let got = count(mf);
    if countsString(got) != countsString(want) {
        ref tt.errorf("{name}: got {countsString(got)}, want {countsString(want)}\n{mf.toString()}");
    }
}

fn cnt(int add, int adc, int sub, int sbb, int cmp, int setcc, int mul, int imul) : Counts {
    Counts { add: add, adc: adc, sub: sub, sbb: sbb, cmp: cmp, setcc: setcc, mul: mul, imul: imul }
}

// TestCarryChainSelection checks the x86-64 instructions selected for
// the chains: no compares, and SETB only for carries that are values.
fn TestCarryChainSelection(ref t.T tt) {
    // add4: ADD, three ADCs (with the loads as memory operands) and the
    // last carry out (of the multiplies by 3, 5 and 7 only the last is an
    // IMUL, the others LEAs)
    expectCounts(ref tt, "add4", false, cnt(1, 3, 0, 0, 0, 1, 0, 1));
    expectCounts(ref tt, "sub4", false, cnt(0, 0, 1, 3, 0, 1, 0, 1));
    // mac: one MUL for both halves, ADD/ADC twice, no SETB
    expectCounts(ref tt, "mac", false, cnt(2, 2, 0, 0, 0, 0, 1, 1));
    // cin: a carry in that is a value (here a parameter) is added as one,
    // and each add reads its own carry out
    expectCounts(ref tt, "cin", false, cnt(4, 0, 0, 0, 0, 4, 0, 0));
    expectCounts(ref tt, "subk1", false, cnt(0, 0, 1, 1, 0, 1, 0, 0));
    // a carry a branch or a select reads is SETB, then tested
    expectCounts(ref tt, "branch", false, cnt(1, 0, 0, 0, 0, 1, 0, 0));
    expectCounts(ref tt, "select", false, cnt(1, 0, 0, 0, 0, 1, 0, 0));
    expectCounts(ref tt, "storebetween", false, cnt(1, 1, 0, 0, 0, 0, 0, 0));
    // s * 3 reads the sum before h + carry: the chain stops at the add
    expectCounts(ref tt, "earlyuse", false, cnt(1, 0, 0, 0, 0, 1, 0, 0));
    expectCounts(ref tt, "ugt", false, cnt(1, 1, 0, 0, 0, 0, 0, 0));
    expectCounts(ref tt, "twice", false, cnt(1, 0, 0, 0, 0, 2, 0, 0));
    expectCounts(ref tt, "mulwide", false, cnt(0, 0, 0, 0, 0, 0, 1, 1));
    expectCounts(ref tt, "mulmem", false, cnt(0, 0, 0, 0, 0, 0, 1, 0));
}

// TestCarryChainSelectionARM64 is TestCarryChainSelection for AArch64:
// ADDS/ADCS, SUBS/SBCS and CSET (MUL and UMULH stay two instructions).
fn TestCarryChainSelectionARM64(ref t.T tt) {
    expectCounts(ref tt, "add4", true, cnt(1, 3, 0, 0, 0, 1, 0, 0));
    expectCounts(ref tt, "sub4", true, cnt(0, 0, 1, 3, 0, 1, 0, 0));
    expectCounts(ref tt, "mac", true, cnt(2, 2, 0, 0, 0, 0, 0, 0));
    expectCounts(ref tt, "cin", true, cnt(4, 0, 0, 0, 0, 4, 0, 0));
    expectCounts(ref tt, "subk1", true, cnt(0, 0, 1, 1, 0, 1, 0, 0));
    expectCounts(ref tt, "branch", true, cnt(1, 0, 0, 0, 1, 1, 0, 0));
    expectCounts(ref tt, "earlyuse", true, cnt(1, 0, 0, 0, 0, 1, 0, 0));
    expectCounts(ref tt, "ugt", true, cnt(1, 1, 0, 0, 0, 0, 0, 0));
}

fn bytesEq(view List<u8> got, view List<int> want) : bool {
    if got.len() != want.len() { return false; }
    var i = 0;
    while i < want.len() {
        if int(got[i]) != want[i] { return false; }
        i += 1;
    }
    true
}

fn hexBytes(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.write(" {h.hex(int(x))}"); }
    s.str()
}

// TestCarryEncodings checks the exact bytes of the instructions the
// chains and wide products use.
fn TestCarryEncodings(ref t.T tt) {
    var a = asm.newAsm();
    ref a.alu(insts.ADC, 8, x86.R(x86.RAX), x86.R(x86.RBX));
    if !bytesEq(a.buf, [72, 17, 216]) { ref tt.errorf("adc rax, rbx:{hexBytes(a.buf)}"); }
    a = asm.newAsm();
    ref a.alu(insts.ADC, 8, x86.R(x86.RDX), x86.Imm(0));
    if !bytesEq(a.buf, [72, 131, 210, 0]) { ref tt.errorf("adc rdx, 0:{hexBytes(a.buf)}"); }
    a = asm.newAsm();
    ref a.alu(insts.ADC, 8, x86.R(x86.R9), x86.M(x86.baseDisp(x86.RSI, 8)));
    if !bytesEq(a.buf, [76, 19, 78, 8]) { ref tt.errorf("adc r9, [rsi+8]:{hexBytes(a.buf)}"); }
    a = asm.newAsm();
    ref a.alu(insts.SBB, 8, x86.R(x86.RCX), x86.R(x86.R11));
    if !bytesEq(a.buf, [76, 25, 217]) { ref tt.errorf("sbb rcx, r11:{hexBytes(a.buf)}"); }
    a = asm.newAsm();
    ref a.unary(insts.MUL, 8, x86.R(x86.RCX));
    if !bytesEq(a.buf, [72, 247, 225]) { ref tt.errorf("mul rcx:{hexBytes(a.buf)}"); }
    a = asm.newAsm();
    ref a.unary(insts.MUL, 8, x86.M(x86.baseDisp(x86.RSI, 0)));
    if !bytesEq(a.buf, [72, 247, 38]) { ref tt.errorf("mul [rsi]:{hexBytes(a.buf)}"); }
    // AArch64: adc x1, x2, x3; adcs x4, x5, xzr; sbc w6, w7, w8; sbcs x9, x10, x11
    let List<int> words = [ai.adcReg(ai.ADC, 8, arm64.X1, arm64.X2, arm64.X3), ai.adcReg(ai.ADCS, 8, arm64.X4, arm64.X5, arm64.ZR),
        ai.adcReg(ai.SBC, 4, 6, 7, 8), ai.adcReg(ai.SBCS, 8, 9, 10, 11)];
    let List<int> want = [2583887937, 3122593956, 1510473958, 4195025225];
    var i = 0;
    while i < words.len() {
        if words[i] != want[i] { ref tt.errorf("arm64 case {i}: {h.hex(words[i])}, want {h.hex(want[i])}"); }
        i += 1;
    }
}

// edges are the inputs that make carries: 0, 1, the top bit, all ones.
fn edges() : List<int> {
    let minInt = -9223372036854775807 - 1;
    [0, 1, 2, -1, -2, minInt, minInt - 1, minInt + 1, 4294967295, 4294967296]
}

fn TestCarryChainsMatchInterpreter(ref t.T tt) { chainsMatch(ref tt, h.testArch()); }

// chainsMatch compiles SRC's functions with drivers that print their
// results on edge and random inputs, and compares the output with the
// IR interpreter's results.
fn chainsMatch(ref t.T tt, str arch) {
    let ref0 = parse.parseModule(SRC);
    var it = interp.newInterpreter(ref0);
    var rng = h.newRng(273);
    var calls = List<str>();
    var args = List<List<int>>();
    var want = List<int>();
    let es = edges();
    for f in fns() {
        var k = 0;
        while k < 120 {
            var a = List<int>();
            var j = 0;
            while j < f.n {
                // edge values in some arguments, random ones in the rest
                let pick = ref rng.u64();
                if (pick & 3) != 0 { ref a.push(es[umod(pick >> 2, es.len())]); } else { ref a.push(ref rng.u64()); }
                j += 1;
            }
            let r = oh.icall(ref it, ref0, f.name, a);
            if r.err != "" {
                ref tt.errorf("interpreter: {f.name}: {r.err}");
                return;
            }
            ref calls.push(f.name);
            ref args.push(a);
            ref want.push(r.r);
            k += 1;
        }
    }
    var md = h.Mod { m: parse.parseModule(SRC), nstr: 0, cur: -1 };
    md.m.entry = "main";
    ref md.printf();
    var drivers = List<str>();
    var start = 0;
    while start < calls.len() {
        let end = if start + 150 < calls.len() { start + 150 } else { calls.len() };
        let name = "driver{drivers.len()}";
        ref drivers.push(name);
        ref md.newFunc(name, List<int>(), ir.VOID);
        let b = md.entry();
        var k = start;
        while k < end {
            var cs = List<int>();
            var ps = List<int>();
            for x in args[k] {
                ref cs.push(ref md.ci(b, ir.I64, x));
                ref ps.push(ir.I64);
            }
            let r = ref md.call(b, calls[k], h.sig(ps, ir.I64), cs);
            ref md.callPrintf(b, "%lx\n", [r]);
            k += 1;
        }
        ref md.ret(b, -1);
        start = end;
    }
    let b = ref md.cmain();
    for d in drivers { ref md.call(b, d, h.sig(List<int>(), ir.VOID), List<int>()); }
    ref md.ret(b, ref md.ci(b, ir.I32, 0));
    var o = h.opts();
    o.arch = arch;
    let r = h.run(ref tt, ref md.m, o);
    if !r.ok { return; }
    let lines = h.splitLines(r.out);
    if lines.len() != calls.len() {
        ref tt.errorf("got {lines.len()} lines, want {calls.len()}");
        return;
    }
    var bad = 0;
    var i = 0;
    while i < calls.len() {
        var ok = false;
        let got = h.parseHex(lines[i], ref ok);
        if !ok || got != want[i] {
            bad += 1;
            if bad < 20 {
                var s = "";
                for x in args[i] { s = "{s} {h.hex(x)}"; }
                ref tt.errorf("{calls[i]}({s} ): got {lines[i]}, want {h.hex(want[i])}");
            }
        }
        i += 1;
    }
}

fn umod(int x, int n) : int { ((x % n) + n) % n }
