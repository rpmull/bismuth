// be_arm64: compiler/backend/arm64_test.go.

import tests.t;
import tests.be_help as h;
import tests.be_basic;
import tests.be_cfg;
import tests.be_misc;
import tests.be_ops;
import tests.be_fold;
import tests.be_div;
import tests.be_fuzz;
import tests.be_abi;
import tests.be_aapcs;
import tests.be_carry;
import mir.ir;
import mir.verify;
import mbe.backend;
import mbe.arm64_emit;
import mbe.arm64_isel;

// TestARM64 runs the backend's program tests against the AArch64 backend:
// natively on arm64 Linux, or under qemu-aarch64 with the cross libc
// (Debian/Ubuntu: qemu-user libc6-arm64-cross). It skips where neither is
// available. BIC_ARCH=arm64 runs every test that way instead.
fn TestARM64(ref t.T tt) {
    let ta = h.testArch();
    if ta != "" {
        ref tt.skip("the whole suite already runs for {ta}");
        return;
    }
    var ok = false;
    h.arm64Command("/bin/true", ref ok);
    if !ok {
        ref tt.skip("no arm64 host or qemu-aarch64 to run arm64 code");
        return;
    }
    let List<str> names = ["ReturnCode", "Hello", "Fib", "LoopPhis", "PhiSwapCycles", "CriticalEdges", "LoadStoreOrdering",
        "CrossBlockValues", "MiscOps", "Switch", "MemoryOps", "GlobalsAndFuncPtrs", "ManyArgs", "Atomics", "RegisterPressure",
        "DlsymExport", "AlignedAllocaAndDebug", "CStructABI", "CStructABIAAPCS", "DivByConst", "ShiftOperands", "IntBinOps",
        "IntCompares", "Conversions", "FloatOps", "SelectForms", "MulHi", "CarryChains", "RandomPrograms"];
    for n in names {
        var st = t.newT("{tt.name}/{n}");
        runARM64(n, ref st);
        for e in st.errors { ref tt.errorf("{st.name}: {e}"); }
    }
}

fn runARM64(view str n, ref t.T st) {
    let a = "arm64";
    match n {
        "ReturnCode" => be_basic.returnCode(ref st, a),
        "Hello" => be_basic.hello(ref st, a),
        "Fib" => be_basic.fib(ref st, a),
        "LoopPhis" => be_basic.loopPhis(ref st, a),
        "PhiSwapCycles" => be_cfg.phiSwapCycles(ref st, a),
        "CriticalEdges" => be_cfg.criticalEdges(ref st, a),
        "LoadStoreOrdering" => be_cfg.loadStoreOrdering(ref st, a),
        "CrossBlockValues" => be_cfg.crossBlockValues(ref st, a),
        "MiscOps" => be_cfg.miscOps(ref st, a),
        "Switch" => be_misc.switchTest(ref st, a),
        "MemoryOps" => be_misc.memoryOps(ref st, a),
        "GlobalsAndFuncPtrs" => be_misc.globalsAndFuncPtrs(ref st, a),
        "ManyArgs" => be_misc.manyArgs(ref st, a),
        "Atomics" => be_misc.atomics(ref st, a),
        "RegisterPressure" => be_misc.registerPressure(ref st, a),
        "DlsymExport" => be_misc.dlsymExport(ref st, a),
        "AlignedAllocaAndDebug" => be_misc.alignedAllocaAndDebug(ref st, a),
        "CStructABI" => be_abi.cStructABI(ref st, a),
        "CStructABIAAPCS" => be_aapcs.cStructABIAAPCS(ref st, a),
        "DivByConst" => be_div.divByConst(ref st, a),
        "ShiftOperands" => be_fold.shiftOperands(ref st, a),
        "IntBinOps" => be_ops.intBinOps(ref st, a),
        "IntCompares" => be_ops.intCompares(ref st, a),
        "Conversions" => be_ops.conversions(ref st, a),
        "FloatOps" => be_ops.floatOps(ref st, a),
        "SelectForms" => be_ops.selectForms(ref st, a),
        "MulHi" => be_ops.mulHi(ref st, a),
        "CarryChains" => be_carry.chainsMatch(ref st, a),
        _ => be_fuzz.randomPrograms(ref st, a, be_fuzz.fuzzN(300), -1),
    }
}

// TestARM64Unsupported checks that output outside what the AArch64
// backend does yet is reported with an unsupported error (which bic
// answers by interpreting) rather than miscompiled.
fn TestARM64Unsupported(ref t.T tt) {
    var m = newHello();
    var o = h.opts();
    o.arch = "arm64";
    o.os = "windows";
    let verr = verify.verifyModule(m);
    if verr != "" {
        ref tt.errorf("invalid IR: {verr}");
        return;
    }
    var err = "";
    arm64_emit.compileARM64(ref m, o, ref err);
    if !arm64_isel.isUnsupported(err) { ref tt.errorf("arm64 PE output: got {h.quote(err)}, want an unsupported error"); }
}

fn newHello() : ir.Module {
    var m = h.newMod();
    let b = ref m.cmain();
    ref m.callPrintf(b, "hi\n", List<int>());
    ref m.ret(b, ref m.ci(b, ir.I32, 0));
    m.m
}
