// opt_passes: the tests of compiler/opt/passes_test.go (one pass or a
// short pipeline on a hand-written function, checked for its effect and,
// with the interpreter, for unchanged behaviour).

import tests.t;
import tests.rng;
import tests.opt_helpers as h;
import tests.opt_gen as gen;
import mir.ir;
import mir.parse;
import mir.print as irp;
import mir.verify;
import mir.interp;
import mopt.opt;

const MIN_INT = -9223372036854775807 - 1;

fn TestMem2RegDiamond(ref t.T t) {
    let m = h.runPasses(ref t, MEM2REG_DIAMOND, ["mem2reg"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    if opt.countOps(f, [ir.OP_ALLOCA, ir.OP_LOAD, ir.OP_STORE]) != 0 || opt.countOps(f, [ir.OP_PHI]) != 1 {
        ref t.errorf("not promoted:\n{h.funcText(m, f)}");
        return;
    }
    let before = parse.parseModule(MEM2REG_DIAMOND);
    if !h.sameBehaviour(ref t, before, m, "f", [5]) { return; }
    h.sameBehaviour(ref t, before, m, "f", [-5]);
}

fn TestMem2RegLoop(ref t.T t) {
    let m = h.runPasses(ref t, MEM2REG_LOOP, ["mem2reg"]);
    if t.failed() { return; }
    if opt.countOps(m.funcs[0], [ir.OP_ALLOCA]) != 0 {
        ref t.errorf("not promoted:\n{h.modText(m)}");
        return;
    }
    let before = parse.parseModule(MEM2REG_LOOP);
    for x in [0, 5, 40] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}

fn TestSROAStructCopies(ref t.T t) {
    // two struct locals {i32 a @0, i8 b @4, f64 c @8}; copies between them,
    // partial initialisation through memset, mixed-type access of one slot
    let m = h.runPasses(ref t, SROA_STRUCT_COPIES, ["sroa"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    let n = opt.countOps(f, [ir.OP_ALLOCA, ir.OP_LOAD, ir.OP_STORE, ir.OP_MEMCPY, ir.OP_MEMSET]);
    if n != 0 {
        ref t.errorf("SROA left {n} memory ops:\n{h.funcText(m, f)}");
        return;
    }
    let before = parse.parseModule(SROA_STRUCT_COPIES);
    if !h.sameBehaviour(ref t, before, m, "f", [5, 4611686018427387904]) { return; }
    h.sameBehaviour(ref t, before, m, "f", [4294967295, 0]);
}

// A union of an i64 and i32s, its copy, and a store to the copy's upper
// half: each stays one 8-byte value, its parts taken with a truncation
// and at most one shift, never put together from halves.
fn TestSROAWholeWords(ref t.T t) {
    let m = h.runPasses(ref t, SROA_WHOLE_WORDS, ["sroa", "instcombine", "dce"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    let n = opt.countOps(f, [ir.OP_ALLOCA, ir.OP_LOAD, ir.OP_STORE, ir.OP_MEMCPY]);
    // the store to a part is the only one that joins two values
    let joined = opt.countOps(f, [ir.OP_OR]);
    if n != 0 || joined > 1 {
        ref t.errorf("{n} memory ops, {joined} joined words:\n{h.funcText(m, f)}");
        return;
    }
    let before = parse.parseModule(SROA_WHOLE_WORDS);
    if !h.sameBehaviour(ref t, before, m, "f", [81985529216486895, 7]) { return; }
    h.sameBehaviour(ref t, before, m, "f", [-2, -1]);
}

fn TestSROAEscapingStructKept(ref t.T t) {
    let m = h.runPasses(ref t, SROA_ESCAPING, ["sroa", "mem2reg"]);
    if t.failed() { return; }
    if opt.countOps(h.fnOf(m, "f"), [ir.OP_ALLOCA]) != 1 { ref t.errorf("escaping alloca must stay:\n{h.modText(m)}"); }
}

fn TestSCCPFoldsThroughBranches(ref t.T t) {
    let m = h.runPasses(ref t, SCCP_BRANCHES, ["sccp", "simplifycfg"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    let b = f.blocks[0];
    if f.blocks.len() != 1 || f.bKind[b] != ir.BLOCK_RET || !f.isConstInt(f.control(b), 12) {
        ref t.errorf("expected ret 12:\n{h.funcText(m, f)}");
    }
}

fn TestSCCPLoopInvariantPhi(ref t.T t) {
    // x stays 7 around the loop; SCCP must see through the cycle
    let m = h.runPasses(ref t, SCCP_LOOP_PHI, ["sccp", "simplifycfg", "dce"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    for b in f.blocks {
        if f.bKind[b] == ir.BLOCK_RET && !f.isConstInt(f.control(b), 7) {
            ref t.errorf("expected ret 7:\n{h.funcText(m, f)}");
            return;
        }
    }
}

fn TestInstCombineRules(ref t.T t) {
    let m = h.runPasses(ref t, INSTCOMBINE_RULES, ["instcombine"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    if opt.countOps(f, [ir.OP_MUL, ir.OP_UDIV, ir.OP_UREM, ir.OP_NEG, ir.OP_SUB, ir.OP_XOR, ir.OP_OR]) != 0 {
        ref t.errorf("expected only shifts/ands/adds:\n{h.funcText(m, f)}");
        return;
    }
    let before = parse.parseModule(INSTCOMBINE_RULES);
    if !h.sameBehaviour(ref t, before, m, "f", [3, 9]) { return; }
    if !h.sameBehaviour(ref t, before, m, "f", [-1, MIN_INT]) { return; }
    h.sameBehaviour(ref t, before, m, "f", [12345, 77]);
}

// TestUMulHFolds: UMulH of constants folds, by 0 and 1 is 0, and the
// rest keeps its behaviour (checked in the interpreter).
fn TestUMulHFolds(ref t.T t) {
    let before = parse.parseModule(UMULH_FOLDS);
    let m = h.runPasses(ref t, UMULH_FOLDS, ["instcombine"]);
    if t.failed() { return; }
    if opt.countOps(m.funcs[0], [ir.OP_UMULH]) != 1 {
        ref t.errorf("want one UMulH left:\n{h.funcText(m, m.funcs[0])}");
        return;
    }
    for x in [0, 1, 3, -1, MIN_INT, 81985529216486895] {
        if !h.sameBehaviour(ref t, before, m, "f", [x, -7]) { return; }
    }
}

fn TestInstCombineICmpCanonical(ref t.T t) {
    let before = parse.parseModule(ICMP_CANONICAL);
    let m = h.runPasses(ref t, ICMP_CANONICAL, ["instcombine"]);
    if t.failed() { return; }
    var x = 0;
    while x < 256 {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
        x += 1;
    }
    if opt.countOps(m.funcs[0], [ir.OP_NOT, ir.OP_ADD]) != 0 { ref t.errorf("not canonical:\n{h.modText(m)}"); }
}

// Exhaustive exactness check of the arithmetic folds on i8: random
// expression trees of two i8 parameters, all 65536 inputs, all levels.
// Go runs 20 seeds (4 with -short, here unless BI_TESTLONG is set) of
// math/rand; this draws from tests/rng.bi (the check holds for any tree),
// and interprets the original once per input for all three levels.
fn TestArithExhaustiveI8(ref t.T t) {
    let n = if h.short() { 4 } else { 20 };
    var seed = 0;
    while seed < n {
        var g = gen.newGen(seed, false);
        let fi = ref g.m.newFunc("f", [ir.I8, ir.I8], ir.I8);
        g.m.funcs[fi].linkage = ir.LINK_EXPORT;
        ref g.begin(fi);
        g.b = g.f.entry();
        // expressions over params only (no vars)
        let res = ref g.expr(ir.I8, 5);
        g.f.bKind[g.f.entry()] = ir.BLOCK_RET;
        ref g.f.setControl(g.f.entry(), res);
        ref g.end();
        let before = g.m;
        let e = verify.verifyModule(before);
        if e != "" {
            ref t.errorf(e);
            return;
        }
        var opts = List<ir.Module>();
        var level = 1;
        while level <= 3 {
            var c = opt.newCtx(before, level, false);
            c.verify = true;
            let e2 = opt.optimizeWith(ref c, level);
            if e2 != "" {
                ref t.errorf(e2);
                return;
            }
            ref opts.push(mem.take(c.m));
            level += 1;
        }
        var x = 0;
        while x < 256 {
            var y = 0;
            while y < 256 {
                let r0 = interp.interp(before, "f", [x, y]);
                if r0.err == "" {
                    // (an error is undefined, e.g. FPToSI out of range; div by 0 is not generated)
                    var k = 0;
                    while k < 3 {
                        let r1 = interp.interp(opts[k], "f", [x, y]);
                        if r1.err != "" || r0.r != r1.r {
                            ref t.errorf("seed {seed} level {k + 1} f({x},{y}): {r0.r} vs {r1.r} ({r1.err})\n{h.modText(before)}\n{h.modText(opts[k])}");
                            return;
                        }
                        k += 1;
                    }
                }
                y += 1;
            }
            x += 1;
        }
        seed += 1;
    }
}

fn divSrc(view str op, view str d) : str {
    "func @f(i8) i8 \{
b0:
  v0:i8 = Param [0]
  v1:i8 = Const [{d}]
  v2:i8 = {op} v0 v1
  Ret v2
\}"
}

fn TestSignedDivByPow2(ref t.T t) {
    for op in ["SDiv", "SRem"] {
        for d in ["4", "-8", "64", "1", "-1"] {
            let src = divSrc(op, d);
            let before = parse.parseModule(src);
            let m = h.runPasses(ref t, src, ["instcombine"]);
            if t.failed() { return; }
            if d != "-8" && opt.countOps(m.funcs[0], [ir.OP_SDIV, ir.OP_SREM]) != 0 {
                ref t.errorf("{op} by {d} not strength-reduced:\n{h.modText(m)}");
            }
            var x = 0;
            while x < 256 {
                // overflow is UB
                if !(d == "-1" && x == 128) {
                    if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
                }
                x += 1;
            }
        }
    }
}

fn TestGVNCSEAndLoadForwarding(ref t.T t) {
    let m = h.runPasses(ref t, GVN_CSE, ["gvn"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    // v4 CSE'd; loads of the non-escaping alloca forwarded across the call;
    // second load of v0 forwarded from the first (store to v2 cannot alias
    // a parameter pointer: v2 does not escape)
    if opt.countOps(f, [ir.OP_MUL]) != 1 { ref t.errorf("CSE failed:\n{h.funcText(m, f)}"); }
    let n = opt.countOps(f, [ir.OP_LOAD]);
    if n != 1 { ref t.errorf("want exactly one load (of the param pointer), got {n}:\n{h.funcText(m, f)}"); }
}

fn TestGVNNoForwardAcrossClobber(ref t.T t) {
    let m = h.runPasses(ref t, GVN_CLOBBER, ["gvn"]);
    if t.failed() { return; }
    let n = opt.countOps(h.fnOf(m, "f"), [ir.OP_LOAD]);
    if n != 3 { ref t.errorf("may-alias store / call must block forwarding (got {n} loads):\n{h.modText(m)}"); }
}

fn TestGVNMemcpyForwarding(ref t.T t) {
    // the alloca escapes into @ext, so the load cannot be forwarded past
    // the call; but without the call it reads through to the source
    var m = h.runPasses(ref t, GVN_MEMCPY, ["gvn"]);
    if t.failed() { return; }
    if opt.countOps(h.fnOf(m, "f"), [ir.OP_LOAD]) != 1 {
        ref t.errorf("unexpected:\n{h.modText(m)}");
        return;
    }
    // a non-escaping copy: the field read goes straight to the source and
    // the copy itself dies
    m = h.runPasses(ref t, GVN_MEMCPY2, ["gvn", "dse"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if opt.countOps(f, [ir.OP_MEMCPY, ir.OP_ALLOCA]) != 0 || opt.countOps(f, [ir.OP_LOAD]) != 1 {
        ref t.errorf("copy not forwarded/removed:\n{h.funcText(m, f)}");
        return;
    }
    var it = interp.newInterpreter(m);
    let p = ref it.alloc(24);
    ref it.writeInt(p + 8, 8, 77);
    let r = h.icall(ref it, m, "f", [p]);
    if r.err != "" || r.r != 77 { ref t.errorf("got {r.r} {r.err}"); }
}

fn TestDSE(ref t.T t) {
    let m = h.runPasses(ref t, DSE_SRC, ["dse"]);
    if t.failed() { return; }
    // remaining: store 3 (read by the load), store v1 before the call
    // (read by @ext), final store; the first store is overwritten and the
    // store of the just-loaded value is a no-op
    let n = opt.countOps(h.fnOf(m, "f"), [ir.OP_STORE]);
    if n != 3 {
        ref t.errorf("want 3 stores, got {n}:\n{h.modText(m)}");
        return;
    }
    if opt.countOps(h.fnOf(m, "f"), [ir.OP_ALLOCA]) != 0 { ref t.errorf("dead alloca kept:\n{h.modText(m)}"); }
}

fn TestLICMAndRotate(ref t.T t) {
    let before = parse.parseModule(LOOP_SRC);
    var m = h.runPasses(ref t, LOOP_SRC, ["licm"]);
    if t.failed() { return; }
    var f = m.funcs[0];
    for b in h.loopBlocks(f) {
        for v in f.bValues[b] {
            // the load may not run at all (zero-trip loop) and its
            // pointer is unknown, so it must stay until rotation
            if f.vOp[v] == ir.OP_MUL {
                ref t.errorf("{irp.valueString(m, f, v)} not hoisted:\n{h.funcText(m, f)}");
                return;
            }
        }
    }
    m = h.runPasses(ref t, LOOP_SRC, ["rotate", "licm", "simplifycfg"]);
    if t.failed() { return; }
    f = m.funcs[0];
    let lb = h.loopBlocks(f);
    if lb.len() != 1 || f.bKind[lb[0]] != ir.BLOCK_IF {
        ref t.errorf("expected a single-block rotated loop:\n{h.funcText(m, f)}");
        return;
    }
    for v in f.bValues[lb[0]] {
        if f.vOp[v] == ir.OP_MUL || f.vOp[v] == ir.OP_LOAD {
            ref t.errorf("not hoisted after rotation:\n{h.funcText(m, f)}");
            return;
        }
    }
    var it = interp.newInterpreter(before);
    let p = ref it.alloc(8);
    ref it.writeInt(p, 8, 5);
    let r0 = h.icall(ref it, before, "f", [p, 4, 3]);
    var it2 = interp.newInterpreter(m);
    let p2 = ref it2.alloc(8);
    ref it2.writeInt(p2, 8, 5);
    let r1 = h.icall(ref it2, m, "f", [p2, 4, 3]);
    if r1.err != "" || r0.r != r1.r || r0.r != 56 {
        ref t.errorf("got {r0.r}/{r1.r} {r1.err}");
        return;
    }
    // zero-trip loop with an invalid pointer must not trap after hoisting
    var it3 = interp.newInterpreter(m);
    let r3 = h.icall(ref it3, m, "f", [0, 0, 3]);
    if r3.err != "" || r3.r != 0 { ref t.errorf("zero-trip: {r3.r} {r3.err}"); }
}

fn TestLICMNoHoistAcrossStore(ref t.T t) {
    let m = h.runPasses(ref t, LICM_STORE, ["rotate", "licm"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    var found = false;
    for b in h.loopBlocks(f) {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_LOAD { found = true; }
        }
    }
    if !found { ref t.errorf("load hoisted across a may-alias store:\n{h.modText(m)}"); }
}

fn TestUnrollConstantTrip(ref t.T t) {
    let before = parse.parseModule(UNROLL_CONST);
    let m = h.optimized(ref t, UNROLL_CONST, 3);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if h.loopBlocks(f).len() != 0 {
        ref t.errorf("loop not unrolled:\n{h.funcText(m, f)}");
        return;
    }
    for x in [0, 3, -2] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}

// An Undef inside a loop (the inliner copies a callee's undefs into the
// caller's loops, as `?` on a call in a loop of a `void ! E` function
// does) has no value to simulate: the trip count is unknown, and the
// simulation must not fold it as an op with operands.
fn TestUnrollUndefInLoop(ref t.T t) {
    let m = h.runPasses(ref t, UNROLL_UNDEF, ["unroll"]);
    if t.failed() { return; }
    if h.loopBlocks(h.fnOf(m, "f")).len() == 0 {
        ref t.errorf("unrolled a loop whose trip count depends on an undef:\n{h.modText(m)}");
        return;
    }
    h.optimized(ref t, UNROLL_UNDEF, 2);
    h.optimized(ref t, UNROLL_UNDEF, 3);
}

fn TestTailRecursion(ref t.T t) {
    let before = parse.parseModule(TAILREC_GCD);
    let m = h.optimized(ref t, TAILREC_GCD, 2);
    if t.failed() { return; }
    if opt.countOps(m.funcs[0], [ir.OP_CALL]) != 0 {
        ref t.errorf("tail call remains:\n{h.modText(m)}");
        return;
    }
    if !h.sameBehaviour(ref t, before, m, "gcd", [48, 18]) { return; }
    if !h.sameBehaviour(ref t, before, m, "gcd", [17, 5]) { return; }
    h.sameBehaviour(ref t, before, m, "gcd", [0, 9]);
}

fn TestSwitchFormation(ref t.T t) {
    let before = parse.parseModule(SWITCHFORM);
    let m = h.runPasses(ref t, SWITCHFORM, ["switchform"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    if f.bKind[f.entry()] != ir.BLOCK_SWITCH || f.bSwitchVals[f.entry()].len() != 3 {
        ref t.errorf("no switch formed:\n{h.modText(m)}");
        return;
    }
    for x in [0, 1, 5, 9, 10] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}

// A constant defined in a chained compare block and used by a target
// must survive the chain's removal.
fn TestSwitchFormationKeepsChainConsts(ref t.T t) {
    let before = parse.parseModule(SWITCHFORM_CONSTS);
    let m = h.runPasses(ref t, SWITCHFORM_CONSTS, ["switchform"]);
    if t.failed() { return; }
    if m.funcs[0].bKind[m.funcs[0].entry()] != ir.BLOCK_SWITCH {
        ref t.errorf("no switch formed:\n{h.modText(m)}");
        return;
    }
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf("{e}\n{h.modText(m)}");
        return;
    }
    for x in [0, 1, 5, 9, 10] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}

fn TestIfConvert(ref t.T t) {
    let before = parse.parseModule(IFCONVERT);
    let m = h.runPasses(ref t, IFCONVERT, ["ifconvert", "simplifycfg"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    if f.blocks.len() != 1 || opt.countOps(f, [ir.OP_SELECT]) != 1 {
        ref t.errorf("not converted:\n{h.funcText(m, f)}");
        return;
    }
    if !h.sameBehaviour(ref t, before, m, "max", [1, 2]) { return; }
    if !h.sameBehaviour(ref t, before, m, "max", [5, 2]) { return; }
    h.sameBehaviour(ref t, before, m, "max", [-1, 3]);
}

fn TestSimplifyCFG(ref t.T t) {
    let m = h.runPasses(ref t, SIMPLIFYCFG, ["simplifycfg"]);
    if t.failed() { return; }
    if m.funcs[0].blocks.len() != 1 {
        ref t.errorf("expected one block:\n{h.modText(m)}");
        return;
    }
    h.sameBehaviour(ref t, parse.parseModule(SIMPLIFYCFG), m, "f", [21]);
}

fn TestInlineRespectsNoInlineAndRecursion(ref t.T t) {
    let before = parse.parseModule(INLINE_NOINLINE);
    let m = h.optimized(ref t, INLINE_NOINLINE, 3);
    if t.failed() { return; }
    if !h.hasFn(m, "leaf") || !h.hasFn(m, "fib") {
        ref t.errorf("functions dropped:\n{h.modText(m)}");
        return;
    }
    let f = h.fnOf(m, "fib");
    var calls = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_CALL && f.vSym[v] == "leaf" { calls += 1; }
        }
    }
    if calls == 0 {
        ref t.errorf("noinline function was inlined:\n{h.modText(m)}");
        return;
    }
    if !h.sameBehaviour(ref t, before, m, "main", [10]) { return; }
    h.sameBehaviour(ref t, before, m, "main", [1]);
}

// An @inline callee over the hint budget whose body is a switch on a
// parameter is inlined where the call passes that parameter a constant:
// the switch folds to one arm (#586, u8x16.shlBytes).
fn TestInlineFoldsConstantSwitch(ref t.T t) {
    let before = parse.parseModule(INLINE_CONST_SWITCH);
    let m = h.optimized(ref t, INLINE_CONST_SWITCH, 2);
    if t.failed() { return; }
    let f = h.fnOf(m, "main");
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_CALL && f.vSym[v] == "shift" {
                ref t.errorf("call to the @inline shift kept:\n{h.modText(m)}");
                return;
            }
        }
        if f.bKind[b] == ir.BLOCK_SWITCH {
            ref t.errorf("switch on a constant not folded:\n{h.modText(m)}");
            return;
        }
    }
    if !h.sameBehaviour(ref t, before, m, "main", [3]) { return; }
    h.sameBehaviour(ref t, before, m, "main", [-77]);
}

fn TestPlaceConsts(ref t.T t) {
    let m = h.runPasses(ref t, PLACECONSTS, ["placeconsts"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    for b in f.blocks {
        for v in f.bValues[b] {
            for a in f.vArgs[v] {
                if f.vOp[a] == ir.OP_CONST && f.vBlock[a] != b {
                    ref t.errorf("const v{a} not local to its use in b{b}:\n{h.modText(m)}");
                    return;
                }
            }
        }
    }
    let before = parse.parseModule(PLACECONSTS);
    if !h.sameBehaviour(ref t, before, m, "f", [3]) { return; }
    h.sameBehaviour(ref t, before, m, "f", [9]);
}

fn TestBCEReverseAndMaskedIndex(ref t.T t) {
    // a[(h % n)] and a[x & 7] with n == 8 need no checks; a[i] for
    // i in 0..n with an unsigned loop condition neither.
    let m = h.runPasses(ref t, BCE_MASKED, ["bce", "simplifycfg"]);
    if t.failed() { return; }
    if opt.countOps(h.fnOf(m, "f"), [ir.OP_CALL]) != 0 { ref t.errorf("checks remain:\n{h.modText(m)}"); }
}

fn TestLikelyHints(ref t.T t) {
    let m = h.runPasses(ref t, LIKELY, ["likely"]);
    if t.failed() { return; }
    let f = m.funcs[1];
    if f.bLikely[f.entry()] != -1 { ref t.errorf("panic edge not marked unlikely:\n{h.modText(m)}"); }
}

fn TestPureCalls(ref t.T t) {
    let m = h.runPasses(ref t, PURE_CALLS, ["gvn"]);
    if t.failed() { return; }
    let n = opt.countOps(h.fnOf(m, "f"), [ir.OP_CALL]);
    if n != 1 { ref t.errorf("want 1 call, got {n}:\n{h.modText(m)}"); }
}

// i < n && a[i] == 0 lowered with a phi of conditions: after threading
// the bounds check inside is provably dead.
fn TestJumpThreadingShortCircuit(ref t.T t) {
    let before = parse.parseModule(JUMP_THREADING);
    let m = h.optimized(ref t, JUMP_THREADING, 2);
    if t.failed() { return; }
    if opt.countOps(h.fnOf(m, "f"), [ir.OP_CALL]) != 0 {
        ref t.errorf("check not removed:\n{h.modText(m)}");
        return;
    }
    var bytes = List<u8>();
    for x in [9, 8, 7, 6] { ref bytes.push(u8(x)); }
    var it = interp.newInterpreter(before);
    let p = ref it.alloc(4);
    ref it.writeBytes(p, bytes);
    var it2 = interp.newInterpreter(m);
    let p2 = ref it2.alloc(4);
    ref it2.writeBytes(p2, bytes);
    for i in [0, 3, 4, -1] {
        let r0 = h.icall(ref it, before, "f", [p, i, 4]);
        let r1 = h.icall(ref it2, m, "f", [p2, i, 4]);
        if r0.r != r1.r || (r0.err == "") != (r1.err == "") {
            ref t.errorf("i={i}: {r0.r}/{r0.err} vs {r1.r}/{r1.err}");
            return;
        }
    }
}

fn TestAccumulatorTailRecursion(ref t.T t) {
    let before = parse.parseModule(ACC_TAILREC);
    let m = h.runPasses(ref t, ACC_TAILREC, ["tailrec"]);
    if t.failed() { return; }
    let n = opt.countOps(h.fnOf(m, "fib"), [ir.OP_CALL]);
    if n != 1 {
        ref t.errorf("fib: want 1 call left, got {n}:\n{h.funcText(m, h.fnOf(m, "fib"))}");
        return;
    }
    if opt.countOps(h.fnOf(m, "fact"), [ir.OP_CALL]) != 0 {
        ref t.errorf("fact: call left:\n{h.funcText(m, h.fnOf(m, "fact"))}");
        return;
    }
    for x in [0, 1, 2, 10, 20] {
        if !h.sameBehaviour(ref t, before, m, "fib", [x]) { return; }
    }
    for x in [0, 1, 5, 12, 40, -1] {
        if !h.sameBehaviour(ref t, before, m, "fact", [x]) { return; }
    }
}

// An i64 load of two adjacent f32 fields (left behind by an earlier copy
// expansion) and the i64+i32 store of it into another vec3 temporary.
fn TestSROAMixedWidth(ref t.T t) {
    let before = parse.parseModule(SROA_MIXED_WIDTH);
    let m = h.optimized(ref t, SROA_MIXED_WIDTH, 2);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    let n = opt.countOps(f, [ir.OP_ALLOCA, ir.OP_LOAD, ir.OP_STORE, ir.OP_SHL, ir.OP_LSHR, ir.OP_OR, ir.OP_BITCAST]);
    if n != 0 {
        ref t.errorf("mixed-width slots not promoted cleanly ({n} ops left):\n{h.funcText(m, f)}");
        return;
    }
    var f64 big = -1.0e30;
    if !h.sameBehaviour(ref t, before, m, "f", [ir.float32Bits(1.5), ir.float32Bits(-2.0), ir.float32Bits(3.0)]) { return; }
    h.sameBehaviour(ref t, before, m, "f", [ir.float32Bits(0.0), ir.float32Bits(7.0), ir.float32Bits(big)]);
}

fn tbaaRun(ref t.T t, bool tbaa, bool pun) : ir.Module {
    var c = opt.newCtx(parse.parseModule(TBAA_SRC), 2, false);
    c.verify = true;
    c.typeBasedAlias = tbaa;
    if pun { ref c.punning.put("fscale", 1); }
    let e = opt.optimizeWith(ref c, 2);
    if e != "" { ref t.errorf(e); }
    mem.take(c.m)
}

fn tbaaLoopLoads(view ir.Module m) : int {
    let f = h.fnOf(m, "fscale");
    var n = 0;
    for b in h.loopBlocks(f) {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_LOAD && !ir.isFP(f.vType[v]) { n += 1; }
        }
    }
    n
}

fn TestTypeBasedAlias(ref t.T t) {
    if tbaaLoopLoads(tbaaRun(ref t, false, false)) == 0 {
        ref t.errorf("without TBAA the header loads must stay in the loop");
        return;
    }
    if tbaaLoopLoads(tbaaRun(ref t, true, true)) == 0 {
        ref t.errorf("in a punning function the header loads must stay in the loop");
        return;
    }
    let m = tbaaRun(ref t, true, false);
    if t.failed() { return; }
    if tbaaLoopLoads(m) != 0 {
        ref t.errorf("with TBAA the header loads should be hoisted:\n{h.modText(m)}");
        return;
    }
    // still correct on type-safe memory
    var k = 0;
    while k < 2 {
        let mm = if k == 0 { parse.parseModule(TBAA_SRC) } else { m };
        var it = interp.newInterpreter(mm);
        let data = ref it.alloc(24);
        var i = 0;
        while i < 3 {
            ref it.writeInt(data + 8 * i, 8, core.bitcast<int>(f64(i + 1)));
            i += 1;
        }
        let hdr = ref it.alloc(16);
        ref it.writeInt(hdr, 8, data);
        ref it.writeInt(hdr + 8, 8, 3);
        var f64 two = 2.0;
        let r = h.icall(ref it, mm, "fscale", [hdr, core.bitcast<int>(two)]);
        if r.err != "" {
            ref t.errorf(r.err);
            return;
        }
        let x = core.bitcast<f64>(ref it.readInt(data + 16, 8));
        if x != 6.0 {
            ref t.errorf("got {x}");
            return;
        }
        k += 1;
    }
}

fn TestCallSlot(ref t.T t) {
    let before = parse.parseModule(CALLSLOT);
    let m = h.runPasses(ref t, CALLSLOT, ["callslot"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    let n = opt.countOps(f, [ir.OP_MEMCPY]);
    if n != 1 {
        ref t.errorf("want exactly the capturing call's copy to stay, got {n} memcpys:\n{h.funcText(m, f)}");
        return;
    }
    if !h.sameBehaviour(ref t, before, m, "f", [5]) { return; }
    h.sameBehaviour(ref t, before, m, "f", [-1]);
}

fn TestPromote(ref t.T t) {
    let before = parse.parseModule(PROMOTE);
    let m = h.optimized(ref t, PROMOTE, 2);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    for b in h.loopBlocks(f) {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_LOAD || f.vOp[v] == ir.OP_STORE {
                ref t.errorf("memory access left in loop:\n{h.modText(m)}");
                return;
            }
        }
    }
    for x in [0, 1, 10] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}

fn TestCopyForward(ref t.T t) {
    // a struct returned into a temporary, copied to a local and from the
    // local to two places: both copies read the returned bytes and the
    // local dies
    let before = parse.parseModule(COPY_FORWARD);
    let m = h.runPasses(ref t, COPY_FORWARD, ["callslot", "dse"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if opt.countOps(f, [ir.OP_ALLOCA]) != 2 || opt.countOps(f, [ir.OP_MEMCPY]) != 2 {
        ref t.errorf("copies not forwarded:\n{h.funcText(m, f)}");
        return;
    }
    for x in [5, -3] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}

fn TestVectorLoadFromLanes(ref t.T t) {
    // f32x4 lanes stored one by one to a temporary and loaded whole: the
    // vector is built from them and the temporary dies
    let m = h.runPasses(ref t, VEC_LANES, ["gvn", "dse"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if opt.countOps(f, [ir.OP_ALLOCA]) != 0 || opt.countOps(f, [ir.OP_VBUILD]) != 1 {
        ref t.errorf("vector not built from its lanes:\n{h.funcText(m, f)}");
        return;
    }
    var it = interp.newInterpreter(m);
    let p = ref it.alloc(32);
    ref it.writeInt(p, 4, 0x3fc00000);
    let r = h.icall(ref it, m, "f", [p]);
    var got = List<int>();
    for k in 0..4 { ref got.push(ref it.readInt(p + 16 + 4 * k, 4) & 0xffffffff); }
    if r.err != "" || got[0] != 0x80000000 || got[1] != 0x3fc00000 || got[2] != 0x3fc00000 || got[3] != 0 { ref t.errorf("got {got} {r.err}"); }
}

fn TestIntVectorLoadFromLanes(ref t.T t) {
    // the same with i32x4 (a u32x4 copied field by field into an inlined
    // helper's parameter, #537): built from its lanes, the temporary dies
    let m = h.runPasses(ref t, VEC_LANES_INT, ["gvn", "dse"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if opt.countOps(f, [ir.OP_ALLOCA]) != 0 || opt.countOps(f, [ir.OP_VBUILD]) != 1 {
        ref t.errorf("vector not built from its lanes:\n{h.funcText(m, f)}");
        return;
    }
    var it = interp.newInterpreter(m);
    let p = ref it.alloc(32);
    ref it.writeInt(p, 4, 0x12345678);
    let r = h.icall(ref it, m, "f", [p]);
    var got = List<int>();
    for k in 0..4 { ref got.push(ref it.readInt(p + 16 + 4 * k, 4) & 0xffffffff); }
    if r.err != "" || got[0] != 0x80000000 || got[1] != 0x12345678 || got[2] != 0x12345678 || got[3] != 7 { ref t.errorf("got {got} {r.err}"); }
}

// An integer phi that only carries a float's bits (SROA's lanes of an
// f32x4 copied whole) becomes a float phi, and an integer load read only
// as a float a float load (#536).
fn TestFloatBitsPhiAndLoad(ref t.T t) {
    let before = parse.parseModule(FLOAT_BITS_PHI);
    let m = h.runPasses(ref t, FLOAT_BITS_PHI, ["instcombine", "copyelim", "dce"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if opt.countOps(f, [ir.OP_BITCAST]) != 0 {
        ref t.errorf("bitcasts left:\n{h.funcText(m, f)}");
        return;
    }
    for n in [1, 3, 10] {
        if !h.sameBehaviour(ref t, before, m, "f", [n]) { return; }
    }
    let g = h.fnOf(m, "g");
    if opt.countOps(g, [ir.OP_BITCAST]) != 0 || !h.funcText(m, g).contains("f32 = Load") { ref t.errorf("load not retyped:\n{h.funcText(m, g)}"); }
}

// A || of float compares stays branches: if-conversion leaves it, the
// phi's compare on the edge that decides it becomes a constant, and jump
// threading sees through the inverted first compare (#536).
fn TestFloatShortCircuitBranches(ref t.T t) {
    let before = parse.parseModule(FLOAT_OR);
    let m = h.runPasses(ref t, FLOAT_OR, ["ifconvert", "simplifycfg"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if opt.countOps(f, [ir.OP_SELECT, ir.OP_PHI]) != 0 {
        ref t.errorf("not branches:\n{h.funcText(m, f)}");
        return;
    }
    for xs in [[0, 0], [0, 5], [3, 0], [3, 4]] {
        if !h.sameBehaviour(ref t, before, m, "f", [xs[0], xs[1]]) { return; }
    }
    let k = h.runPasses(ref t, FLOAT_OR_KNOWN, ["instcombine"]);
    if t.failed() { return; }
    let g = h.fnOf(k, "g");
    var consts = 0;
    for b in g.blocks {
        for v in g.bValues[b] {
            if g.vOp[v] == ir.OP_PHI {
                for a in g.vArgs[v] {
                    if g.vOp[a] == ir.OP_CONST { consts += 1; }
                }
            }
        }
    }
    if consts != 1 {
        ref t.errorf("decided compare not a constant:\n{h.funcText(k, g)}");
        return;
    }
    let kb = parse.parseModule(FLOAT_OR_KNOWN);
    for xs in [[0, 0], [0, 5], [3, 0], [-3, 4]] {
        if !h.sameBehaviour(ref t, kb, k, "g", [xs[0], xs[1]]) { return; }
    }
}

// A float compare hoisted out of a loop is copied into the block that
// selects on it, so the backend can blend on cmpss there (#536).
fn TestSinkFloatCompares(ref t.T t) {
    let before = parse.parseModule(SINK_FCMP);
    let m = h.runPasses(ref t, SINK_FCMP, ["placeconsts"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_SELECT && f.vBlock[f.vArgs[v][0]] != b {
                ref t.errorf("select on a compare of another block:\n{h.funcText(m, f)}");
                return;
            }
        }
    }
    for xs in [[0, 4], [-1, 4], [2, 0], [5, 7]] {
        if !h.sameBehaviour(ref t, before, m, "f", [xs[0], xs[1]]) { return; }
    }
}

// A loop around a switch on a state slot: every transition stores a
// constant state, so each one is threaded to its arm and the switch goes.
fn TestStateThreading(ref t.T t) {
    let before = parse.parseModule(STATE_MACHINE);
    let m = h.runPasses(ref t, STATE_MACHINE, ["statethread", "mem2reg", "simplifycfg", "dce"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    for b in f.blocks {
        if f.bKind[b] == ir.BLOCK_SWITCH {
            ref t.errorf("the dispatch switch is still reached:\n{h.funcText(m, f)}");
            return;
        }
    }
    for x in [1, 2, 7, 0, -3] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}

// A transition to a state read at run time keeps the switch; the ones
// to constant states beside it are still threaded.
fn TestStateThreadingKeepsComputedState(ref t.T t) {
    let before = parse.parseModule(STATE_MACHINE_COMPUTED);
    let m = h.runPasses(ref t, STATE_MACHINE_COMPUTED, ["statethread", "mem2reg", "simplifycfg", "dce"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    var switches = 0;
    for b in f.blocks {
        if f.bKind[b] == ir.BLOCK_SWITCH { switches += 1; }
    }
    if switches != 1 {
        ref t.errorf("want 1 switch, got {switches}:\n{h.funcText(m, f)}");
        return;
    }
    for xs in [[2, 3], [2, 5], [7, 2], [2, 0], [3, 1]] {
        if !h.sameBehaviour(ref t, before, m, "f", [xs[0], xs[1]]) { return; }
    }
}

// The next state of a state machine chosen between two constants stays a
// branch: as a select, the choice is only found wrong once the dispatch's
// indirect jump is.
fn TestIfConvertKeepsStateChoice(ref t.T t) {
    let before = parse.parseModule(STATE_CHOICE);
    let m = h.runPasses(ref t, STATE_CHOICE, ["ifconvert", "simplifycfg"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if opt.countOps(f, [ir.OP_SELECT]) != 0 {
        ref t.errorf("the state choice became a select:\n{h.funcText(m, f)}");
        return;
    }
    for x in [0, 1, 2, 7, 10] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}

// A value that is zero-extended once and otherwise only compared: the
// compares (and a wider extension) use the extension, so that the narrow
// value isn't live beside it (an interpreter's opcode across its
// dispatch). A signed compare, or a compare ahead of the extension, keeps
// the narrow value.
fn TestWidenCompares(ref t.T t) {
    let before = parse.parseModule(WIDEN_COMPARES);
    let m = h.runPasses(ref t, WIDEN_COMPARES, ["widencmp", "dce"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if narrowCompares(f) != 0 || byteExtensions(f) != 1 {
        ref t.errorf("f: the byte has a use other than its first extension:\n{h.funcText(m, f)}");
    }
    for name in ["g", "k"] {
        let g = h.fnOf(m, name);
        if narrowCompares(g) != 1 { ref t.errorf("{name}: its compare must stay narrow:\n{h.funcText(m, g)}"); }
    }
    for name in ["f", "g", "k"] {
        for x in [0, 34, 35, 36, 127, 128, 199, 200, 201, 255, 256 + 35, -1] {
            if !h.sameBehaviour(ref t, before, m, name, [x]) { return; }
        }
    }
}

// byteExtensions counts the zero-extensions of an i8 in f.
fn byteExtensions(view ir.Func f) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_ZEXT && f.vType[f.vArgs[v][0]] == ir.I8 { n += 1; }
        }
    }
    n
}

// narrowCompares counts the integer compares of f whose operands are i8.
fn narrowCompares(view ir.Func f) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_ICMP && f.vType[f.vArgs[v][0]] == ir.I8 { n += 1; }
        }
    }
    n
}

// A dispatch loop's back edges are not merged into one latch: that would
// put a phi for every variable of the loop in front of the header's own
// (#855). A loop with a few back edges still gets its single latch.
fn TestLoopSimplifyKeepsManyLatches(ref t.T t) {
    for arms in [3, 12] {
        var b = StrBuf.new();
        ref b.write("func @f(i64) i64 \{\nb0:\n  v0:i64 = Param [0]\n  v1:i64 = Const [0]\n  v2:i64 = Const [1]\n  Plain -> b1\nb1: <- b0");
        for k in 0..arms { ref b.write(" b{k + 2}"); }
        ref b.write("\n  v3:i64 = Phi v1");
        for k in 0..arms { ref b.write(" v{k + 10}"); }
        ref b.write("\n  v4:i64 = Phi v0");
        for k in 0..arms { ref b.write(" v5"); }
        ref b.write("\n  v5:i64 = Sub v4 v2\n  v6:i64 = And v5 v{arms + 10}\n  Switch v6");
        for k in 0..arms { ref b.write(" [{k}]"); }
        ref b.write(" ->");
        for k in 0..arms { ref b.write(" b{k + 2}"); }
        ref b.write(" b{arms + 2}\n");
        for k in 0..arms { ref b.write("b{k + 2}: <- b1\n  v{k + 10}:i64 = Add v3 v5\n  Plain -> b1\n"); }
        // the mask leaves value `arms` and above to the default arm, which
        // leaves the loop
        ref b.write("b{arms + 2}: <- b1\n  v{arms + 10}:i64 = Const [15]\n  Ret v3\n\}");
        let src = b.str();
        let before = parse.parseModule(src);
        let m = h.runPasses(ref t, src, ["loopsimplify"]);
        if t.failed() { return; }
        let f = h.fnOf(m, "f");
        // the header is the block with the phis
        var header = -1;
        for bl in f.blocks {
            if f.numPhis(bl) > 0 && f.bKind[bl] == ir.BLOCK_SWITCH { header = bl; }
        }
        if header < 0 {
            ref t.errorf("{arms} arms: no header:\n{h.funcText(m, f)}");
            return;
        }
        let want = if arms > 8 { arms + 1 } else { 2 };
        if f.bPreds[header].len() != want {
            ref t.errorf("{arms} arms: the header has {f.bPreds[header].len()} predecessors, want {want}:\n{h.funcText(m, f)}");
            return;
        }
        for x in [0, 1, 5, 40] {
            if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
        }
    }
}

// -O1 inlines small functions; a function that takes stack memory at run
// time keeps its self-call a call (as a loop the memory would pile up).
fn TestLevel1InlinesSmallFunctions(ref t.T t) {
    let before = parse.parseModule(LEVEL1_INLINE);
    let m = h.optimized(ref t, LEVEL1_INLINE, 1);
    if t.failed() { return; }
    if opt.countOps(h.fnOf(m, "main"), [ir.OP_CALL]) != 0 {
        ref t.errorf("small callee not inlined at -O1:\n{h.modText(m)}");
        return;
    }
    for x in [0, 3, -9] {
        if !h.sameBehaviour(ref t, before, m, "main", [x]) { return; }
    }
    let m2 = h.runPasses(ref t, STACKALLOC_TAIL, ["tailrec"]);
    if t.failed() { return; }
    if opt.countOps(h.fnOf(m2, "f"), [ir.OP_CALL]) != 1 || opt.countOps(h.fnOf(m2, "f"), [ir.OP_STACKALLOC]) != 1 {
        ref t.errorf("the self-call of a function with StackAlloc must stay a call:\n{h.modText(m2)}");
        return;
    }
    let before2 = parse.parseModule(STACKALLOC_TAIL);
    for x in [0, 1, 6] {
        if !h.sameBehaviour(ref t, before2, m2, "f", [x, 0]) { return; }
    }
}

// In a call cycle of more than MAX_INLINE_CYCLE functions (an interpreter
// and what it calls back into) a member still inlines the small functions
// it calls itself.
fn TestInlineInLargeCycle(ref t.T t) {
    var b = StrBuf.new();
    // step is small and part of the cycle: f0 -> step -> f1 -> ... -> f5 -> f0
    ref b.write("func @step(i64) i64 \{\nb0:\n  v0:i64 = Param [0]\n  v1:i64 = Const [1]\n  v2:i1 = ICmp [sle] v0 v1\n  If v2 -> b1 b2\nb1: <- b0\n  Ret v0\nb2: <- b0\n  v3:i64 = Sub v0 v1\n  v4:i64 = Call @f1 (i64) i64 v3\n  Ret v4\n\}\n");
    for k in 1..6 {
        let next = if k == 5 { 0 } else { k + 1 };
        ref b.write("func @f{k}(i64) i64 noinline \{\nb0:\n  v0:i64 = Param [0]\n  v1:i64 = Const [{k}]\n  v2:i64 = Add v0 v1\n  v3:i64 = Const [3]\n  v4:i64 = AShr v2 v3\n  v5:i64 = Call @f{next} (i64) i64 v4\n  v6:i64 = Add v5 v1\n  Ret v6\n\}\n");
    }
    ref b.write("func @f0(i64) i64 export \{\nb0:\n  v0:i64 = Param [0]\n  v1:i64 = Call @step (i64) i64 v0\n  v2:i64 = Const [7]\n  v3:i64 = Add v1 v2\n  Ret v3\n\}");
    let src = b.str();
    let before = parse.parseModule(src);
    let m = h.runPasses(ref t, src, ["inline"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f0");
    for bl in f.blocks {
        for v in f.bValues[bl] {
            if f.vOp[v] == ir.OP_CALL && f.vSym[v] == "step" {
                ref t.errorf("step not inlined into f0:\n{h.funcText(m, f)}");
                return;
            }
        }
    }
    for x in [0, 1, 9, 1000, 123456] {
        if !h.sameBehaviour(ref t, before, m, "f0", [x]) { return; }
    }
}

fn register(ref t.Suite s) {
    for n in ["TestMem2RegDiamond", "TestMem2RegLoop", "TestSROAStructCopies", "TestSROAWholeWords", "TestSROAEscapingStructKept",
        "TestSCCPFoldsThroughBranches", "TestSCCPLoopInvariantPhi", "TestInstCombineRules", "TestInstCombineICmpCanonical", "TestUMulHFolds",
        "TestArithExhaustiveI8", "TestSignedDivByPow2", "TestGVNCSEAndLoadForwarding", "TestGVNNoForwardAcrossClobber",
        "TestGVNMemcpyForwarding", "TestDSE", "TestLICMAndRotate", "TestLICMNoHoistAcrossStore", "TestUnrollConstantTrip",
        "TestUnrollUndefInLoop", "TestTailRecursion", "TestSwitchFormation", "TestSwitchFormationKeepsChainConsts",
        "TestIfConvert", "TestIfConvertKeepsStateChoice", "TestWidenCompares", "TestSimplifyCFG", "TestInlineRespectsNoInlineAndRecursion", "TestInlineFoldsConstantSwitch", "TestPlaceConsts",
        "TestBCEReverseAndMaskedIndex", "TestLikelyHints", "TestPureCalls", "TestJumpThreadingShortCircuit",
        "TestAccumulatorTailRecursion", "TestSROAMixedWidth", "TestTypeBasedAlias", "TestCallSlot", "TestPromote",
        "TestCopyForward", "TestVectorLoadFromLanes", "TestIntVectorLoadFromLanes", "TestFloatBitsPhiAndLoad",
        "TestFloatShortCircuitBranches", "TestSinkFloatCompares", "TestStateThreading",
        "TestStateThreadingKeepsComputedState", "TestLoopSimplifyKeepsManyLatches", "TestLevel1InlinesSmallFunctions",
        "TestInlineInLargeCycle", "TestCompareBytes", "TestUndefPadding"] {
        ref s.add(n);
    }
}

fn run(str name, ref t.T tt) : bool {
    match name {
        "TestMem2RegDiamond" => TestMem2RegDiamond(ref tt),
        "TestMem2RegLoop" => TestMem2RegLoop(ref tt),
        "TestSROAStructCopies" => TestSROAStructCopies(ref tt),
        "TestSROAWholeWords" => TestSROAWholeWords(ref tt),
        "TestSROAEscapingStructKept" => TestSROAEscapingStructKept(ref tt),
        "TestSCCPFoldsThroughBranches" => TestSCCPFoldsThroughBranches(ref tt),
        "TestSCCPLoopInvariantPhi" => TestSCCPLoopInvariantPhi(ref tt),
        "TestInstCombineRules" => TestInstCombineRules(ref tt),
        "TestInstCombineICmpCanonical" => TestInstCombineICmpCanonical(ref tt),
        "TestUMulHFolds" => TestUMulHFolds(ref tt),
        "TestArithExhaustiveI8" => TestArithExhaustiveI8(ref tt),
        "TestSignedDivByPow2" => TestSignedDivByPow2(ref tt),
        "TestGVNCSEAndLoadForwarding" => TestGVNCSEAndLoadForwarding(ref tt),
        "TestGVNNoForwardAcrossClobber" => TestGVNNoForwardAcrossClobber(ref tt),
        "TestGVNMemcpyForwarding" => TestGVNMemcpyForwarding(ref tt),
        "TestDSE" => TestDSE(ref tt),
        "TestLICMAndRotate" => TestLICMAndRotate(ref tt),
        "TestLICMNoHoistAcrossStore" => TestLICMNoHoistAcrossStore(ref tt),
        "TestUnrollConstantTrip" => TestUnrollConstantTrip(ref tt),
        "TestUnrollUndefInLoop" => TestUnrollUndefInLoop(ref tt),
        "TestTailRecursion" => TestTailRecursion(ref tt),
        "TestSwitchFormation" => TestSwitchFormation(ref tt),
        "TestSwitchFormationKeepsChainConsts" => TestSwitchFormationKeepsChainConsts(ref tt),
        "TestIfConvert" => TestIfConvert(ref tt),
        "TestIfConvertKeepsStateChoice" => TestIfConvertKeepsStateChoice(ref tt),
        "TestWidenCompares" => TestWidenCompares(ref tt),
        "TestSimplifyCFG" => TestSimplifyCFG(ref tt),
        "TestInlineRespectsNoInlineAndRecursion" => TestInlineRespectsNoInlineAndRecursion(ref tt),
        "TestInlineFoldsConstantSwitch" => TestInlineFoldsConstantSwitch(ref tt),
        "TestPlaceConsts" => TestPlaceConsts(ref tt),
        "TestBCEReverseAndMaskedIndex" => TestBCEReverseAndMaskedIndex(ref tt),
        "TestLikelyHints" => TestLikelyHints(ref tt),
        "TestPureCalls" => TestPureCalls(ref tt),
        "TestJumpThreadingShortCircuit" => TestJumpThreadingShortCircuit(ref tt),
        "TestStateThreading" => TestStateThreading(ref tt),
        "TestStateThreadingKeepsComputedState" => TestStateThreadingKeepsComputedState(ref tt),
        "TestLoopSimplifyKeepsManyLatches" => TestLoopSimplifyKeepsManyLatches(ref tt),
        "TestLevel1InlinesSmallFunctions" => TestLevel1InlinesSmallFunctions(ref tt),
        "TestInlineInLargeCycle" => TestInlineInLargeCycle(ref tt),
        "TestCompareBytes" => TestCompareBytes(ref tt),
        "TestUndefPadding" => TestUndefPadding(ref tt),
        "TestAccumulatorTailRecursion" => TestAccumulatorTailRecursion(ref tt),
        "TestSROAMixedWidth" => TestSROAMixedWidth(ref tt),
        "TestTypeBasedAlias" => TestTypeBasedAlias(ref tt),
        "TestCallSlot" => TestCallSlot(ref tt),
        "TestPromote" => TestPromote(ref tt),
        "TestCopyForward" => TestCopyForward(ref tt),
        "TestVectorLoadFromLanes" => TestVectorLoadFromLanes(ref tt),
        "TestIntVectorLoadFromLanes" => TestIntVectorLoadFromLanes(ref tt),
        "TestFloatBitsPhiAndLoad" => TestFloatBitsPhiAndLoad(ref tt),
        "TestFloatShortCircuitBranches" => TestFloatShortCircuitBranches(ref tt),
        "TestSinkFloatCompares" => TestSinkFloatCompares(ref tt),
        _ => { return false; },
    }
    true
}

// ---------------------------------------------------------------- sources

const MEM2REG_DIAMOND = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [8, 8]
  v2:i64 = Const [10]
  v3:void = Store v1 v2
  v4:i64 = Const [0]
  v5:i1 = ICmp [slt] v0 v4
  If v5 -> b1 b2
b1: <- b0
  v6:i64 = Neg v0
  v7:void = Store v1 v6
  Plain -> b2
b2: <- b0 b1
  v8:i64 = Load v1
  Ret v8
\}";

const MEM2REG_LOOP = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [8, 8]
  v2:ptr = Alloca [4, 4]
  v3:i64 = Const [0]
  v4:void = Store v1 v3
  v5:i32 = Const [1]
  v6:void = Store v2 v5
  Plain -> b1
b1: <- b0 b2
  v7:i64 = Load v1
  v8:i1 = ICmp [slt] v7 v0
  If v8 -> b2 b3
b2: <- b1
  v9:i32 = Load v2
  v10:i32 = Mul v9 v5
  v11:i32 = Add v9 v9
  v12:void = Store v2 v11
  v13:i64 = Const [1]
  v14:i64 = Add v7 v13
  v15:void = Store v1 v14
  Plain -> b1
b3: <- b1
  v16:i32 = Load v2
  v17:i64 = SExt v16
  Ret v17
\}";

const SROA_STRUCT_COPIES = "func @f(i32, f64) i64 \{
b0:
  v0:i32 = Param [0]
  v1:f64 = Param [1]
  v2:ptr = Alloca [16, 8]
  v3:ptr = Alloca [16, 8]
  v4:i8 = Const [0]
  v5:i64 = Const [16]
  v6:void = Memset v2 v4 v5
  v7:void = Store v2 v0
  v8:i64 = Const [8]
  v9:ptr = PtrAdd v2 v8
  v10:void = Store v9 v1
  v11:void = Memcpy v3 v2 v5
  v12:i64 = Const [4]
  v13:ptr = PtrAdd v3 v12
  v14:i8 = Const [7]
  v15:void = Store v13 v14
  v16:ptr = PtrAdd v3 v8
  v17:i64 = Load v16
  v18:i32 = Load v3
  v19:i8 = Load v13
  v20:i64 = SExt v18
  v21:i64 = ZExt v19
  v22:i64 = Add v17 v20
  v23:i64 = Add v22 v21
  Ret v23
\}";

const SROA_WHOLE_WORDS = "func @f(i64, i32) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i32 = Param [1]
  v2:ptr = Alloca [8, 8]
  v3:ptr = Alloca [8, 8]
  v4:i64 = Const [4]
  v5:i64 = Const [8]
  v6:void = Store v2 v0
  v7:i32 = Load v2
  v8:ptr = PtrAdd v2 v4
  v9:i32 = Load v8
  v10:void = Memcpy v3 v2 v5
  v11:ptr = PtrAdd v3 v4
  v12:void = Store v11 v1
  v13:i64 = Load v3
  v14:i32 = Mul v7 v9
  v15:i64 = ZExt v14
  v16:i64 = Add v13 v15
  Ret v16
\}";

const SROA_ESCAPING = "import func @use(ptr) void
func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:void = Store v1 v0
  v3:void = Call @use (ptr) void v1
  v4:i64 = Load v1
  Ret v4
\}";

const SCCP_BRANCHES = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [4]
  v2:i64 = Const [3]
  v3:i1 = ICmp [sgt] v1 v2
  If v3 -> b1 b2
b1: <- b0
  v4:i64 = Mul v1 v2
  Plain -> b3
b2: <- b0
  v5:i64 = Add v0 v1
  Plain -> b3
b3: <- b1 b2
  v6:i64 = Phi v4 v5
  v7:i64 = Const [12]
  v8:i1 = ICmp [eq] v6 v7
  If v8 -> b4 b5
b4: <- b3
  Ret v6
b5: <- b3
  Ret v0
\}";

const SCCP_LOOP_PHI = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [7]
  v2:i64 = Const [0]
  Plain -> b1
b1: <- b0 b2
  v3:i64 = Phi v1 v6
  v4:i64 = Phi v2 v7
  v5:i1 = ICmp [slt] v4 v0
  If v5 -> b2 b3
b2: <- b1
  v6:i64 = Or v3 v1
  v8:i64 = Const [1]
  v7:i64 = Add v4 v8
  Plain -> b1
b3: <- b1
  Ret v3
\}";

// f(x, y) = umulh(-1, -1) + umulh(x, 0) + umulh(1, x) + umulh(x, y)
const UMULH_FOLDS = "func @f(i64, i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [-1]
  v3:i64 = Const [0]
  v4:i64 = Const [1]
  v5:i64 = UMulH v2 v2
  v6:i64 = UMulH v0 v3
  v7:i64 = UMulH v4 v0
  v8:i64 = UMulH v0 v1
  v9:i64 = Add v5 v6
  v10:i64 = Add v9 v7
  v11:i64 = Add v10 v8
  Ret v11
\}";

const INSTCOMBINE_RULES = "func @f(i64, i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [0]
  v3:i64 = Const [1]
  v4:i64 = Const [8]
  v5:i64 = Add v0 v2
  v6:i64 = Mul v5 v3
  v7:i64 = Mul v6 v4
  v8:i64 = Sub v7 v7
  v9:i64 = Or v7 v8
  v10:i64 = Const [5]
  v11:i64 = Sub v9 v10
  v12:i64 = Const [3]
  v13:i64 = Add v11 v12
  v14:i64 = Xor v13 v13
  v15:i64 = Add v13 v14
  v16:i64 = Neg v15
  v17:i64 = Neg v16
  v18:i64 = UDiv v17 v4
  v19:i64 = URem v1 v4
  v20:i64 = Add v18 v19
  Ret v20
\}";

const ICMP_CANONICAL = "func @f(i8) i1 \{
b0:
  v0:i8 = Param [0]
  v1:i8 = Const [5]
  v2:i1 = ICmp [sge] v1 v0
  v3:i1 = Not v2
  v4:i8 = Const [-3]
  v5:i8 = Add v0 v4
  v6:i8 = Const [2]
  v7:i1 = ICmp [eq] v5 v6
  v8:i1 = Or v3 v7
  Ret v8
\}";

const GVN_CSE = "import func @ext(ptr) void
func @f(ptr, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:ptr = Alloca [16, 8]
  v3:i64 = Mul v1 v1
  v4:i64 = Mul v1 v1
  v5:void = Store v2 v3
  v6:i64 = Const [8]
  v7:ptr = PtrAdd v2 v6
  v8:void = Store v7 v4
  v9:void = Call @ext (ptr) void v0
  v10:i64 = Load v2
  v11:ptr = PtrAdd v2 v6
  v12:i64 = Load v11
  v13:i64 = Load v0
  v14:void = Store v2 v13
  v15:i64 = Load v0
  v16:i64 = Add v10 v12
  v17:i64 = Add v16 v15
  v18:i64 = Load v2
  v19:i64 = Add v17 v18
  Ret v19
\}";

const GVN_CLOBBER = "import func @ext(ptr) void
func @f(ptr, ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Load v0
  v3:i64 = Const [1]
  v4:void = Store v1 v3
  v5:i64 = Load v0
  v6:void = Call @ext (ptr) void v0
  v7:i64 = Load v0
  v8:i64 = Add v2 v5
  v9:i64 = Add v8 v7
  Ret v9
\}";

const GVN_MEMCPY = "import func @ext(ptr) void
func @f(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Alloca [24, 8]
  v2:i64 = Const [24]
  v3:void = Memcpy v1 v0 v2
  v4:void = Call @ext (ptr) void v1
  v5:i64 = Const [8]
  v6:ptr = PtrAdd v1 v5
  v7:i64 = Load v6
  Ret v7
\}";

const GVN_MEMCPY2 = "func @f(ptr) i64 \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Alloca [24, 8]
  v2:i64 = Const [24]
  v3:void = Memcpy v1 v0 v2
  v5:i64 = Const [8]
  v6:ptr = PtrAdd v1 v5
  v7:i64 = Load v6
  Ret v7
\}";

const DSE_SRC = "import func @ext(ptr) void
func @f(ptr, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:void = Store v0 v1
  v3:i64 = Const [3]
  v4:void = Store v0 v3
  v5:ptr = Alloca [8, 8]
  v6:void = Store v5 v1
  v7:i64 = Load v0
  v8:void = Store v0 v7
  v9:void = Store v0 v1
  v10:void = Call @ext (ptr) void v0
  v11:void = Store v0 v3
  Ret v1
\}";

const LOOP_SRC = "func @f(ptr, i64, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  v4:i64 = Const [1]
  Plain -> b1
b1: <- b0 b2
  v5:i64 = Phi v3 v11
  v6:i64 = Phi v3 v10
  v7:i1 = ICmp [slt] v5 v1
  If v7 -> b2 b3
b2: <- b1
  v8:i64 = Mul v2 v2
  v12:i64 = Load v0
  v13:i64 = Add v8 v12
  v10:i64 = Add v6 v13
  v11:i64 = Add v5 v4
  Plain -> b1
b3: <- b1
  Ret v6
\}";

const LICM_STORE = "func @f(ptr, ptr, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  v4:i64 = Const [1]
  Plain -> b1
b1: <- b0 b2
  v5:i64 = Phi v3 v11
  v6:i64 = Phi v3 v10
  v7:i1 = ICmp [slt] v5 v2
  If v7 -> b2 b3
b2: <- b1
  v12:i64 = Load v0
  v10:i64 = Add v6 v12
  v13:void = Store v1 v10
  v11:i64 = Add v5 v4
  Plain -> b1
b3: <- b1
  Ret v6
\}";

const UNROLL_CONST = "func @f(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i64 = Const [1]
  v3:i64 = Const [4]
  Plain -> b1
b1: <- b0 b2
  v4:i64 = Phi v1 v8
  v5:i64 = Phi v0 v7
  v6:i1 = ICmp [slt] v4 v3
  If v6 -> b2 b3
b2: <- b1
  v9:i64 = Mul v5 v0
  v7:i64 = Add v9 v4
  v8:i64 = Add v4 v2
  Plain -> b1
b3: <- b1
  Ret v5
\}";

const UNROLL_UNDEF = "func @f(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i64 = Const [3]
  Plain -> b1
b1: <- b0 b2
  v3:i64 = Phi v1 v6
  v4:i1 = ICmp [slt] v3 v2
  If v4 -> b2 b3
b2: <- b1
  v5:i64 = Undef
  v7:i64 = Add v5 v0
  v6:i64 = Add v3 v7
  Plain -> b1
b3: <- b1
  Ret v3
\}";

const TAILREC_GCD = "func @gcd(i64, i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [0]
  v3:i1 = ICmp [eq] v1 v2
  If v3 -> b1 b2
b1: <- b0
  Ret v0
b2: <- b0
  v4:i64 = URem v0 v1
  v5:i64 = Call @gcd (i64, i64) i64 v1 v4
  Ret v5
\}";

const SWITCHFORM = "func @f(i32) i32 \{
b0:
  v0:i32 = Param [0]
  v1:i32 = Const [1]
  v2:i1 = ICmp [eq] v0 v1
  If v2 -> b1 b2
b1: <- b0
  v10:i32 = Const [10]
  Ret v10
b2: <- b0
  v3:i32 = Const [5]
  v4:i1 = ICmp [eq] v0 v3
  If v4 -> b3 b4
b3: <- b2
  v11:i32 = Const [50]
  Ret v11
b4: <- b2
  v5:i32 = Const [9]
  v6:i1 = ICmp [eq] v0 v5
  If v6 -> b5 b6
b5: <- b4
  v12:i32 = Const [90]
  Ret v12
b6: <- b4
  v13:i32 = Const [-1]
  Ret v13
\}";

const SWITCHFORM_CONSTS = "func @f(i32) i32 \{
b0:
  v0:i32 = Param [0]
  v1:i32 = Const [1]
  v2:i1 = ICmp [eq] v0 v1
  If v2 -> b1 b2
b1: <- b0
  v10:i32 = Const [10]
  Ret v10
b2: <- b0
  v3:i32 = Const [5]
  v4:i1 = ICmp [eq] v0 v3
  If v4 -> b3 b4
b3: <- b2
  v11:i32 = Add v3 v3
  Ret v11
b4: <- b2
  v5:i32 = Const [9]
  v6:i1 = ICmp [eq] v0 v5
  If v6 -> b5 b6
b5: <- b4
  v12:i32 = Add v5 v3
  Ret v12
b6: <- b4
  v13:i32 = Const [-1]
  Ret v13
\}";

const IFCONVERT = "func @max(i64, i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i1 = ICmp [sgt] v0 v1
  If v2 -> b1 b2
b1: <- b0
  Plain -> b3
b2: <- b0
  v3:i64 = Const [1]
  v4:i64 = Add v1 v3
  Plain -> b3
b3: <- b1 b2
  v5:i64 = Phi v0 v4
  Ret v5
\}";

// f: a byte, its i32 extension, an equality and an unsigned compare of
// the byte with constants (200 has the byte's top bit set) and an i64
// extension. g: a signed compare. k: the compare comes before the
// extension.
const WIDEN_COMPARES = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i8 = Trunc v0
  v2:i32 = ZExt v1
  v3:i8 = Const [35]
  v4:i8 = Const [200]
  v5:i1 = ICmp [eq] v1 v3
  If v5 -> b1 b2
b1: <- b0
  v6:i64 = ZExt v1
  v7:i64 = Const [1000]
  v8:i64 = Add v6 v7
  Ret v8
b2: <- b0
  v9:i1 = ICmp [ugt] v1 v4
  v10:i64 = ZExt v9
  v11:i64 = ZExt v2
  v12:i64 = Const [8]
  v13:i64 = Shl v10 v12
  v14:i64 = Add v13 v11
  Ret v14
\}
func @g(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i8 = Trunc v0
  v2:i32 = ZExt v1
  v3:i8 = Const [35]
  v4:i1 = ICmp [slt] v1 v3
  v5:i64 = ZExt v4
  v6:i64 = ZExt v2
  v7:i64 = Const [8]
  v8:i64 = Shl v5 v7
  v9:i64 = Add v8 v6
  Ret v9
\}
func @k(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i8 = Trunc v0
  v3:i8 = Const [35]
  v4:i1 = ICmp [eq] v1 v3
  v2:i32 = ZExt v1
  v5:i64 = ZExt v4
  v6:i64 = ZExt v2
  v7:i64 = Const [8]
  v8:i64 = Shl v5 v7
  v9:i64 = Add v8 v6
  Ret v9
\}";

// state 0 counts down and goes to state 1 (which goes back) or to the
// exit state, by a choice between two constants
const STATE_CHOICE = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i64 = Const [1]
  v3:i64 = Const [2]
  Plain -> b1
b1: <- b0 b5 b6
  v4:i64 = Phi v1 v9 v1
  v5:i64 = Phi v0 v6 v5
  Switch v4 [0] [1] -> b2 b6 b7
b2: <- b1
  v6:i64 = Sub v5 v2
  v7:i64 = And v6 v2
  v8:i1 = ICmp [eq] v7 v1
  If v8 -> b3 b4
b3: <- b2
  Plain -> b5
b4: <- b2
  Plain -> b5
b5: <- b3 b4
  v9:i64 = Phi v2 v3
  Plain -> b1
b6: <- b1
  Plain -> b1
b7: <- b1
  Ret v5
\}";

const SIMPLIFYCFG = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i1 = Const [0]
  If v1 -> b1 b2
b1: <- b0
  Plain -> b4
b2: <- b0
  Plain -> b3
b3: <- b2
  v2:i64 = Const [2]
  v3:i64 = Mul v0 v2
  Plain -> b5
b4: <- b1
  Plain -> b5
b5: <- b3 b4
  v4:i64 = Phi v3 v0
  Ret v4
\}";

const INLINE_NOINLINE = "func @leaf(i64) i64 noinline \{
b0:
  v0:i64 = Param [0]
  Ret v0
\}
func @fib(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [2]
  v2:i1 = ICmp [slt] v0 v1
  If v2 -> b1 b2
b1: <- b0
  Ret v0
b2: <- b0
  v3:i64 = Const [-1]
  v4:i64 = Add v0 v3
  v5:i64 = Call @fib (i64) i64 v4
  v6:i64 = Const [-2]
  v7:i64 = Add v0 v6
  v8:i64 = Call @fib (i64) i64 v7
  v9:i64 = Add v5 v8
  v10:i64 = Call @leaf (i64) i64 v9
  Ret v10
\}
func @main(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Call @fib (i64) i64 v0
  Ret v1
\}";

const INLINE_CONST_SWITCH = "func @shift(i64, i64) i64 inline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  Switch v1 [1] [2] [3] [4] [5] [6] [7] [8] [9] [10] [11] [12] [13] [14] [15] [16] -> b1 b2 b3 b4 b5 b6 b7 b8 b9 b10 b11 b12 b13 b14 b15 b16 b17
b1: <- b0
  v2:i64 = Const [1]
  v3:i64 = Shl v0 v2
  v4:i64 = Xor v3 v0
  v5:i64 = Mul v4 v2
  v6:i64 = Add v5 v0
  v7:i64 = Sub v6 v2
  v8:i64 = Xor v7 v2
  Plain -> b18
b2: <- b0
  v9:i64 = Const [2]
  v10:i64 = Shl v0 v9
  v11:i64 = Xor v10 v0
  v12:i64 = Mul v11 v9
  v13:i64 = Add v12 v0
  v14:i64 = Sub v13 v9
  v15:i64 = Xor v14 v9
  Plain -> b18
b3: <- b0
  v16:i64 = Const [3]
  v17:i64 = Shl v0 v16
  v18:i64 = Xor v17 v0
  v19:i64 = Mul v18 v16
  v20:i64 = Add v19 v0
  v21:i64 = Sub v20 v16
  v22:i64 = Xor v21 v16
  Plain -> b18
b4: <- b0
  v23:i64 = Const [4]
  v24:i64 = Shl v0 v23
  v25:i64 = Xor v24 v0
  v26:i64 = Mul v25 v23
  v27:i64 = Add v26 v0
  v28:i64 = Sub v27 v23
  v29:i64 = Xor v28 v23
  Plain -> b18
b5: <- b0
  v30:i64 = Const [5]
  v31:i64 = Shl v0 v30
  v32:i64 = Xor v31 v0
  v33:i64 = Mul v32 v30
  v34:i64 = Add v33 v0
  v35:i64 = Sub v34 v30
  v36:i64 = Xor v35 v30
  Plain -> b18
b6: <- b0
  v37:i64 = Const [6]
  v38:i64 = Shl v0 v37
  v39:i64 = Xor v38 v0
  v40:i64 = Mul v39 v37
  v41:i64 = Add v40 v0
  v42:i64 = Sub v41 v37
  v43:i64 = Xor v42 v37
  Plain -> b18
b7: <- b0
  v44:i64 = Const [7]
  v45:i64 = Shl v0 v44
  v46:i64 = Xor v45 v0
  v47:i64 = Mul v46 v44
  v48:i64 = Add v47 v0
  v49:i64 = Sub v48 v44
  v50:i64 = Xor v49 v44
  Plain -> b18
b8: <- b0
  v51:i64 = Const [8]
  v52:i64 = Shl v0 v51
  v53:i64 = Xor v52 v0
  v54:i64 = Mul v53 v51
  v55:i64 = Add v54 v0
  v56:i64 = Sub v55 v51
  v57:i64 = Xor v56 v51
  Plain -> b18
b9: <- b0
  v58:i64 = Const [9]
  v59:i64 = Shl v0 v58
  v60:i64 = Xor v59 v0
  v61:i64 = Mul v60 v58
  v62:i64 = Add v61 v0
  v63:i64 = Sub v62 v58
  v64:i64 = Xor v63 v58
  Plain -> b18
b10: <- b0
  v65:i64 = Const [10]
  v66:i64 = Shl v0 v65
  v67:i64 = Xor v66 v0
  v68:i64 = Mul v67 v65
  v69:i64 = Add v68 v0
  v70:i64 = Sub v69 v65
  v71:i64 = Xor v70 v65
  Plain -> b18
b11: <- b0
  v72:i64 = Const [11]
  v73:i64 = Shl v0 v72
  v74:i64 = Xor v73 v0
  v75:i64 = Mul v74 v72
  v76:i64 = Add v75 v0
  v77:i64 = Sub v76 v72
  v78:i64 = Xor v77 v72
  Plain -> b18
b12: <- b0
  v79:i64 = Const [12]
  v80:i64 = Shl v0 v79
  v81:i64 = Xor v80 v0
  v82:i64 = Mul v81 v79
  v83:i64 = Add v82 v0
  v84:i64 = Sub v83 v79
  v85:i64 = Xor v84 v79
  Plain -> b18
b13: <- b0
  v86:i64 = Const [13]
  v87:i64 = Shl v0 v86
  v88:i64 = Xor v87 v0
  v89:i64 = Mul v88 v86
  v90:i64 = Add v89 v0
  v91:i64 = Sub v90 v86
  v92:i64 = Xor v91 v86
  Plain -> b18
b14: <- b0
  v93:i64 = Const [14]
  v94:i64 = Shl v0 v93
  v95:i64 = Xor v94 v0
  v96:i64 = Mul v95 v93
  v97:i64 = Add v96 v0
  v98:i64 = Sub v97 v93
  v99:i64 = Xor v98 v93
  Plain -> b18
b15: <- b0
  v100:i64 = Const [15]
  v101:i64 = Shl v0 v100
  v102:i64 = Xor v101 v0
  v103:i64 = Mul v102 v100
  v104:i64 = Add v103 v0
  v105:i64 = Sub v104 v100
  v106:i64 = Xor v105 v100
  Plain -> b18
b16: <- b0
  v107:i64 = Const [16]
  v108:i64 = Shl v0 v107
  v109:i64 = Xor v108 v0
  v110:i64 = Mul v109 v107
  v111:i64 = Add v110 v0
  v112:i64 = Sub v111 v107
  v113:i64 = Xor v112 v107
  Plain -> b18
b17: <- b0
  Plain -> b18
b18: <- b1 b2 b3 b4 b5 b6 b7 b8 b9 b10 b11 b12 b13 b14 b15 b16 b17
  v114:i64 = Phi v8 v15 v22 v29 v36 v43 v50 v57 v64 v71 v78 v85 v92 v99 v106 v113 v0
  Ret v114
\}
func @main(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [4]
  v2:i64 = Call @shift (i64, i64) i64 v0 v1
  v3:i64 = Const [8]
  v4:i64 = Call @shift (i64, i64) i64 v2 v3
  v5:i64 = Call @shift (i64, i64) i64 v4 v1
  Ret v5
\}";

const PLACECONSTS = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [7]
  v2:i1 = ICmp [slt] v0 v1
  If v2 -> b1 b2
b1: <- b0
  v3:i64 = Add v0 v1
  Ret v3
b2: <- b0
  v4:i64 = Mul v0 v1
  Ret v4
\}";

const BCE_MASKED = "import func @bi_panic_index(i64, i64) void noreturn
func @f(ptr, i64, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [8]
  v4:i64 = URem v2 v1
  v5:i1 = ICmp [uge] v4 v1
  If v5 -> b1 b2
b1: <- b0
  v6:void = Call @bi_panic_index (i64, i64) void v4 v1
  Unreachable
b2: <- b0
  v7:i64 = Const [7]
  v8:i64 = And v2 v7
  v9:i1 = ICmp [uge] v8 v3
  If v9 -> b3 b4
b3: <- b2
  v10:void = Call @bi_panic_index (i64, i64) void v8 v3
  Unreachable
b4: <- b2
  v11:i64 = Add v4 v8
  Ret v11
\}";

const LIKELY = "import func @bi_panic(i64) void noreturn
func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i1 = ICmp [eq] v0 v1
  If v2 -> b1 b2
b1: <- b0
  v3:void = Call @bi_panic (i64) void v0
  Unreachable
b2: <- b0
  Ret v0
\}";

const PURE_CALLS = "func @sq(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Mul v0 v0
  Ret v1
\}
func @f(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Call @sq (i64) i64 v0
  v2:i64 = Call @sq (i64) i64 v0
  v3:i64 = Call @sq (i64) i64 v1
  v4:i64 = Add v1 v2
  Ret v4
\}";

const JUMP_THREADING = "import func @bi_panic_index(i64, i64) void noreturn
func @f(ptr, i64, i64) i64 export \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [0]
  v4:i1 = ICmp [slt] v1 v2
  If v4 -> b1 b2
b1: <- b0
  v5:i1 = ICmp [sge] v1 v3
  Plain -> b2
b2: <- b0 b1
  v6:i1 = Phi v4 v5
  If v6 -> b3 b4
b3: <- b2
  v7:i1 = ICmp [uge] v1 v2
  If v7 -> b5 b6
b5: <- b3
  v8:void = Call @bi_panic_index (i64, i64) void v1 v2
  Unreachable
b6: <- b3
  v9:ptr = PtrAdd v0 v1
  v10:i8 = Load v9
  v11:i64 = ZExt v10
  Ret v11
b4: <- b2
  Ret v3
\}";

const ACC_TAILREC = "func @fib(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [2]
  v2:i1 = ICmp [slt] v0 v1
  If v2 -> b1 b2
b1: <- b0
  Ret v0
b2: <- b0
  v3:i64 = Const [-1]
  v4:i64 = Add v0 v3
  v5:i64 = Call @fib (i64) i64 v4
  v6:i64 = Const [-2]
  v7:i64 = Add v0 v6
  v8:i64 = Call @fib (i64) i64 v7
  v9:i64 = Add v5 v8
  Ret v9
\}
func @fact(i32) i32 export \{
b0:
  v0:i32 = Param [0]
  v1:i32 = Const [1]
  v2:i1 = ICmp [sle] v0 v1
  If v2 -> b1 b2
b1: <- b0
  Ret v1
b2: <- b0
  v3:i32 = Const [-1]
  v4:i32 = Add v0 v3
  v5:i32 = Call @fact (i32) i32 v4
  v6:i32 = Mul v5 v0
  Ret v6
\}";

const SROA_MIXED_WIDTH = "func @f(f32, f32, f32) f32 export \{
b0:
  v0:f32 = Param [0]
  v1:f32 = Param [1]
  v2:f32 = Param [2]
  v3:ptr = Alloca [12, 4]
  v4:ptr = Alloca [12, 4]
  v5:i64 = Const [4]
  v6:i64 = Const [8]
  v7:ptr = PtrAdd v3 v5
  v8:ptr = PtrAdd v3 v6
  v9:void = Store v3 v0
  v10:void = Store v7 v1
  v11:void = Store v8 v2
  v12:i64 = Load v3
  v13:i32 = Bitcast v2
  v14:ptr = PtrAdd v4 v6
  v15:void = Store v4 v12
  v16:void = Store v14 v13
  v17:f32 = Load v4
  v18:ptr = PtrAdd v4 v5
  v19:f32 = Load v18
  v20:f32 = Load v14
  v21:f32 = FMul v17 v19
  v22:f32 = FAdd v21 v20
  Ret v22
\}";

const TBAA_SRC = "func @fscale(ptr, f64) void export \{
b0:
  v0:ptr = Param [0]
  v1:f64 = Param [1]
  v2:i64 = Const [0]
  v3:i64 = Const [1]
  v4:i64 = Const [8]
  v5:i64 = Const [3]
  Plain -> b1
b1: <- b0 b2
  v6:i64 = Phi v2 v15
  v7:ptr = PtrAdd v0 v4
  v8:i64 = Load v7
  v9:i1 = ICmp [slt] v6 v8
  If v9 -> b2 b3
b2: <- b1
  v10:ptr = Load v0
  v11:i64 = Shl v6 v5
  v12:ptr = PtrAdd v10 v11
  v13:f64 = Load v12
  v14:f64 = FMul v13 v1
  v16:void = Store v12 v14
  v15:i64 = Add v6 v3
  Plain -> b1
b3: <- b1
  Ret
\}";

const CALLSLOT = "global @keep size=8 align=8
func @mk(ptr, i64) void \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:void = Store v0 v1
  v3:i64 = Const [8]
  v4:ptr = PtrAdd v0 v3
  v5:void = Store v4 v1
  Ret
\}
func @mkcap(ptr, i64) void \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:void = Store v0 v1
  v3:ptr = GlobalAddr @keep
  v4:void = Store v3 v0
  Ret
\}
func @use(ptr) i64 noinline \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Load v0
  Ret v1
\}
func @f(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [16, 8]
  v2:ptr = Alloca [16, 8]
  v3:void = Call @mk (ptr, i64) void v1 v0
  v4:i64 = Const [16]
  v5:void = Memcpy v2 v1 v4
  v6:i64 = Call @use (ptr) i64 v2
  v7:ptr = Alloca [16, 8]
  v8:ptr = Alloca [16, 8]
  v9:void = Call @mkcap (ptr, i64) void v7 v0
  v10:void = Memcpy v8 v7 v4
  v11:i64 = Call @use (ptr) i64 v8
  v12:i64 = Add v6 v11
  Ret v12
\}";

const PROMOTE = "global @acc size=8 align=8
func @f(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:ptr = GlobalAddr @acc
  v2:i64 = Const [0]
  v3:i64 = Const [1]
  Plain -> b1
b1: <- b0 b2
  v4:i64 = Phi v2 v8
  v5:i1 = ICmp [slt] v4 v0
  If v5 -> b2 b3
b2: <- b1
  v6:i64 = Load v1
  v7:i64 = Add v6 v4
  v9:void = Store v1 v7
  v8:i64 = Add v4 v3
  Plain -> b1
b3: <- b1
  v10:i64 = Load v1
  Ret v10
\}";

const COPY_FORWARD = "func @mk(ptr, i64) void \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:void = Store v0 v1
  v3:i64 = Const [8]
  v4:ptr = PtrAdd v0 v3
  v5:i64 = Add v1 v1
  v6:void = Store v4 v5
  v7:i64 = Const [16]
  v8:ptr = PtrAdd v0 v7
  v9:void = Store v8 v1
  v10:i64 = Const [24]
  v11:ptr = PtrAdd v0 v10
  v12:void = Store v11 v5
  Ret
\}
func @f(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [64, 8]
  v2:ptr = Alloca [32, 8]
  v3:ptr = Alloca [32, 8]
  v4:void = Call @mk (ptr, i64) void v2 v0
  v5:i64 = Const [32]
  v6:void = Memcpy v3 v2 v5
  v7:void = Memcpy v1 v3 v5
  v8:ptr = PtrAdd v1 v5
  v9:void = Memcpy v8 v3 v5
  v10:i64 = Const [40]
  v11:ptr = PtrAdd v1 v10
  v12:i64 = Load v11
  v13:i64 = Load v1
  v14:i64 = Add v12 v13
  Ret v14
\}";

const VEC_LANES = "func @f(ptr) void \{
b0:
  v0:ptr = Param [0]
  v1:f32 = Load v0
  v2:ptr = Alloca [16, 4]
  v3:i32 = Const [-2147483648]
  v4:void = Store v2 v3
  v5:i64 = Const [4]
  v6:ptr = PtrAdd v2 v5
  v7:void = Store v6 v1
  v8:i64 = Const [8]
  v9:ptr = PtrAdd v2 v8
  v10:void = Store v9 v1
  v11:i64 = Const [12]
  v12:ptr = PtrAdd v2 v11
  v13:i32 = Const [0]
  v14:void = Store v12 v13
  v15:f32x4 = Load v2
  v16:i64 = Const [16]
  v17:ptr = PtrAdd v0 v16
  v18:void = Store v17 v15
  Ret
\}";

const VEC_LANES_INT = "func @f(ptr) void \{
b0:
  v0:ptr = Param [0]
  v1:i32 = Load v0
  v2:ptr = Alloca [16, 4]
  v3:i32 = Const [-2147483648]
  v4:void = Store v2 v3
  v5:i64 = Const [4]
  v6:ptr = PtrAdd v2 v5
  v7:void = Store v6 v1
  v8:i64 = Const [8]
  v9:ptr = PtrAdd v2 v8
  v10:void = Store v9 v1
  v11:i64 = Const [12]
  v12:ptr = PtrAdd v2 v11
  v13:i32 = Const [7]
  v14:void = Store v12 v13
  v15:i32x4 = Load v2
  v16:i64 = Const [16]
  v17:ptr = PtrAdd v0 v16
  v18:void = Store v17 v15
  Ret
\}";

// f: a float sum carried in an i32 phi; g: a float read through an i32 load
const FLOAT_BITS_PHI = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i32 = Const [1065353216]
  v2:i64 = Const [0]
  Plain -> b1
b1: <- b0 b1
  v3:i32 = Phi v1 v8
  v4:i64 = Phi v2 v9
  v5:f32 = Bitcast v3
  v6:f32 = Const [0.5]
  v7:f32 = FAdd v5 v6
  v8:i32 = Bitcast v7
  v10:i64 = Const [1]
  v9:i64 = Add v4 v10
  v11:i1 = ICmp [slt] v9 v0
  If v11 -> b1 b2
b2: <- b1
  v12:f32 = Bitcast v3
  v13:f32 = Const [4]
  v14:f32 = FMul v12 v13
  v15:i64 = FPToSI v14
  Ret v15
\}
func @g(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [4, 4]
  v2:f32 = SIToFP v0
  v3:void = Store v1 v2
  v4:i32 = Load v1
  v5:f32 = Bitcast v4
  v6:f32 = FAdd v5 v5
  v7:i64 = FPToSI v6
  Ret v7
\}";

// f: x != 0 || y != 0 lowered with the first test inverted (if x == 0)
const FLOAT_OR = "func @f(i64, i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:f32 = SIToFP v0
  v3:f32 = SIToFP v1
  v4:f32 = Const [0]
  v5:i1 = FCmp [feq] v2 v4
  v6:i1 = FCmp [fne] v2 v4
  If v5 -> b1 b2
b1: <- b0
  v7:i1 = FCmp [fne] v3 v4
  Plain -> b2
b2: <- b1 b0
  v8:i1 = Phi v7 v6
  If v8 -> b3 b4
b3: <- b2
  v9:i64 = Const [1]
  Ret v9
b4: <- b2
  v10:i64 = Const [2]
  Ret v10
\}";

// g: x < 0 || y > 0, the phi bringing the compare b0 branched on
const FLOAT_OR_KNOWN = "func @g(i64, i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:f32 = SIToFP v0
  v3:f32 = SIToFP v1
  v4:f32 = Const [0]
  v5:i1 = FCmp [flt] v2 v4
  If v5 -> b2 b1
b1: <- b0
  v7:i1 = FCmp [fgt] v3 v4
  Plain -> b2
b2: <- b0 b1
  v8:i1 = Phi v5 v7
  v9:i64 = ZExt v8
  Ret v9
\}";

// f: sum of (x >= 0 ? i : 0.5) for i in 0..n, the compare made before the loop
const SINK_FCMP = "func @f(i64, i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:f32 = SIToFP v0
  v3:f32 = Const [0]
  v4:i1 = FCmp [fge] v2 v3
  v5:i64 = Const [0]
  v6:f32 = Const [0.5]
  v20:i1 = ICmp [slt] v5 v1
  If v20 -> b1 b2
b1: <- b0 b1
  v7:i64 = Phi v5 v12
  v8:f32 = Phi v3 v11
  v9:f32 = SIToFP v7
  v10:f32 = Select v4 v9 v6
  v11:f32 = FAdd v8 v10
  v13:i64 = Const [1]
  v12:i64 = Add v7 v13
  v14:i1 = ICmp [slt] v12 v1
  If v14 -> b1 b2
b2: <- b0 b1
  v15:f32 = Phi v3 v11
  v16:f32 = Const [2]
  v17:f32 = FMul v15 v16
  v18:i64 = FPToSI v17
  Ret v18
\}";

// st = 0; acc = 0; loop { match st { 0 => { acc += 1; st = 1 }, 1 => { n -= 1;
// st = n > 0 ? 0 : 2 }, 2 => { st = 9 }, _ => return acc } }
const STATE_MACHINE = "func @f(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:ptr = Alloca [4, 4]
  v2:ptr = Alloca [8, 8]
  v3:ptr = Alloca [8, 8]
  v4:i32 = Const [0]
  v5:void = Store v1 v4
  v6:i64 = Const [0]
  v7:void = Store v2 v6
  v8:void = Store v3 v0
  Plain -> b1
b1: <- b0 b2 b6 b7 b4
  v9:i32 = Load v1
  Switch v9 [0] [1] [2] -> b2 b3 b4 b5
b2: <- b1
  v10:i64 = Load v2
  v11:i64 = Const [1]
  v12:i64 = Add v10 v11
  v13:void = Store v2 v12
  v14:i32 = Const [1]
  v15:void = Store v1 v14
  Plain -> b1
b3: <- b1
  v16:i64 = Load v3
  v17:i64 = Const [1]
  v18:i64 = Sub v16 v17
  v19:void = Store v3 v18
  v20:i64 = Const [0]
  v21:i1 = ICmp [sgt] v18 v20
  If v21 -> b6 b7
b4: <- b1
  v26:i32 = Const [9]
  v27:void = Store v1 v26
  Plain -> b1
b5: <- b1
  v28:i64 = Load v2
  Ret v28
b6: <- b3
  v22:i32 = Const [0]
  v23:void = Store v1 v22
  Plain -> b1
b7: <- b3
  v24:i32 = Const [2]
  v25:void = Store v1 v24
  Plain -> b1
\}";

// the same shape, but state 1 moves to a state the caller chose
const STATE_MACHINE_COMPUTED = "func @f(i32, i64) i64 \{
b0:
  v0:i32 = Param [0]
  v1:i64 = Param [1]
  v2:ptr = Alloca [4, 4]
  v3:ptr = Alloca [8, 8]
  v4:ptr = Alloca [8, 8]
  v5:i32 = Const [0]
  v6:void = Store v2 v5
  v7:i64 = Const [0]
  v8:void = Store v3 v7
  v9:void = Store v4 v1
  Plain -> b1
b1: <- b0 b2 b3 b6 b7
  v10:i32 = Load v2
  Switch v10 [0] [1] [2] -> b2 b3 b4 b5
b2: <- b1
  v11:i64 = Load v3
  v12:i64 = Const [1]
  v13:i64 = Add v11 v12
  v14:void = Store v3 v13
  v15:i32 = Const [1]
  v16:void = Store v2 v15
  Plain -> b1
b3: <- b1
  v17:i64 = Load v3
  v18:i64 = Const [10]
  v19:i64 = Add v17 v18
  v20:void = Store v3 v19
  v21:void = Store v2 v0
  Plain -> b1
b4: <- b1
  v22:i64 = Load v4
  v23:i64 = Const [1]
  v24:i64 = Sub v22 v23
  v25:void = Store v4 v24
  v26:i64 = Const [0]
  v27:i1 = ICmp [sgt] v24 v26
  If v27 -> b6 b7
b5: <- b1
  v28:i64 = Load v3
  Ret v28
b6: <- b4
  v29:i32 = Const [0]
  v30:void = Store v2 v29
  Plain -> b1
b7: <- b4
  v31:i32 = Const [3]
  v32:void = Store v2 v31
  Plain -> b1
\}";

const LEVEL1_INLINE = "func @sq(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Mul v0 v0
  v2:i64 = Const [1]
  v3:i64 = Add v1 v2
  Ret v3
\}
func @main(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Call @sq (i64) i64 v0
  v2:i64 = Call @sq (i64) i64 v1
  Ret v2
\}";

// f(n, acc): 16 bytes of stack a call, then the tail call
const STACKALLOC_TAIL = "func @f(i64, i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [16]
  v3:ptr = StackAlloc v2
  v4:void = Store v3 v0
  v5:i64 = Const [0]
  v6:i1 = ICmp [sle] v0 v5
  If v6 -> b1 b2
b1: <- b0
  Ret v1
b2: <- b0
  v7:i64 = Load v3
  v8:i64 = Add v1 v7
  v9:i64 = Const [-1]
  v10:i64 = Add v0 v9
  v11:i64 = Call @f (i64, i64) i64 v10 v8
  Ret v11
\}";

// f(n, x): n is 3 on the path that compares n bytes of two globals
const COMPARE_BYTES = "global @a size=8 align=1 data=\"abcdefgh\"
global @b size=8 align=1 ro data=\"abcxyzzz\"

import func @memcmp(ptr, ptr, i64) i32 cabi

func @f(i64, i8) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i8 = Param [1]
  v2:ptr = GlobalAddr @a
  v3:ptr = GlobalAddr @b
  v4:void = Store v2 v1
  v5:i64 = Const [3]
  v6:i1 = ICmp [ne] v0 v5
  If v6 -> b2 b1
b1: <- b0
  v7:i32 = Call @memcmp (ptr, ptr, i64) i32 cabi v2 v3 v0
  v8:i32 = Const [0]
  v9:void = Store v2 v5
  v10:i1 = ICmp [eq] v7 v8
  v11:i64 = ZExt v10
  Ret v11
b2: <- b0
  Ret v0
\}";

// memcmp(p, q, n) == 0 is a comparison of words where n is a small
// constant or a value the branch before it found equal to one; it reads the
// memory before the stores that follow the call.
fn TestCompareBytes(ref t.T t) {
    let before = parse.parseModule(COMPARE_BYTES);
    let m = h.runPasses(ref t, COMPARE_BYTES, ["gvn", "instcombine", "dce"]);
    if t.failed() { return; }
    if opt.countOps(h.fnOf(m, "f"), [ir.OP_CALL]) != 0 { ref t.errorf("memcmp of 3 bytes stays a call:\n{h.modText(m)}"); }
    for x in [97, 98, 0] {
        for n in [3, 2, 0] {
            if !h.sameBehaviour(ref t, before, m, "f", [n, x]) { return; }
        }
    }
}

// what SROA makes of a T?'s flag set in a value whose other bytes are
// padding: 1, whatever the padding
const UNDEF_PADDING = "func @f(i64) i64 export \{
b0:
  v0:i64 = Param [0]
  v1:i8 = Undef
  v2:i32 = Undef
  v3:i64 = Const [-256]
  v4:i64 = And v0 v3
  v5:i64 = Const [1]
  v6:i64 = Or v4 v5
  v7:i64 = Const [255]
  v8:i64 = And v6 v7
  v9:i64 = ZExt v1
  v10:i64 = Const [8]
  v11:i64 = Shl v9 v10
  v12:i64 = Or v8 v11
  v13:i64 = ZExt v2
  v14:i64 = Const [32]
  v15:i64 = Shl v13 v14
  v16:i64 = Or v12 v15
  v17:i1 = Trunc v16
  v18:i64 = ZExt v17
  Ret v18
\}";

fn TestUndefPadding(ref t.T t) {
    let before = parse.parseModule(UNDEF_PADDING);
    let m = h.runPasses(ref t, UNDEF_PADDING, ["instcombine", "dce"]);
    if t.failed() { return; }
    let f = h.fnOf(m, "f");
    if opt.countOps(f, [ir.OP_AND, ir.OP_OR, ir.OP_SHL, ir.OP_ZEXT, ir.OP_TRUNC]) != 0 { ref t.errorf("the flag is computed:\n{h.modText(m)}"); }
    for x in [0, 1, -1] {
        if !h.sameBehaviour(ref t, before, m, "f", [x]) { return; }
    }
}
