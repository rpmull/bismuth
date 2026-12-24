// betests: registers and dispatches this area's unit tests (see tests/t.bi):
// the backend, the assemblers, the object file writers, icons and the
// compiler package's own tests, ported from Go (one module per Go test
// file: be_* compiler/backend, x86_*, arm64_*, obj_* elf/pe/macho, icon_*,
// comp_* the compiler package; compiler/fixarrows_test.go is
// tests/tool_fixarrows.bi, in tooltests).

import tests.t;
import tests.be_basic;
import tests.be_cfg;
import tests.be_misc;
import tests.be_ops;
import tests.be_fold;
import tests.be_div;
import tests.be_falsedep;
import tests.be_interp;
import tests.be_slots;
import tests.be_carry;
import tests.be_fuzz;
import tests.be_bench;
import tests.be_optcross;
import tests.be_scale;
import tests.be_abi;
import tests.be_aapcs;
import tests.be_apple;
import tests.be_arm64;
import tests.x86_asm;
import tests.be_simd;
import tests.be_wasm;
import tests.arm64_asm;
import tests.esp_asm;
import tests.obj_elf;
import tests.obj_pe;
import tests.obj_macho;
import tests.icon_icon;
import tests.comp_analysis;
import tests.comp_cinterop;
import tests.comp_shader;
import tests.comp_stdfamily;

fn register(ref t.Suite s) {
    be_wasm.register(ref s);
    ref s.add("TestReturnCode");
    ref s.add("TestPartialWritesBreakDependency");
    ref s.add("TestInterpreterDispatch");
    ref s.add("TestSlotsShareDisjoint");
    ref s.add("TestSlotsLoops");
    ref s.add("TestSlotsKeepOwn");
    ref s.add("TestSlotsPadding");
    ref s.add("TestSlotsCopies");
    ref s.add("TestSpillSlotsShare");
    ref s.add("TestSpillSlotsJoinCopies");
    ref s.add("TestSpillForward");
    ref s.add("TestSpillDeadStores");
    ref s.add("TestSpillRanges");
    ref s.add("TestHello");
    ref s.add("TestFib");
    ref s.add("TestLoopPhis");
    ref s.add("TestPhiSwapCycles");
    ref s.add("TestCriticalEdges");
    ref s.add("TestLoadStoreOrdering");
    ref s.add("TestCrossBlockValues");
    ref s.add("TestMiscOps");
    ref s.add("TestSwitch");
    ref s.add("TestMemoryOps");
    ref s.add("TestGlobalsAndFuncPtrs");
    ref s.add("TestVariadicCallInd");
    ref s.add("TestManyArgs");
    ref s.add("TestAtomics");
    ref s.add("TestRegisterPressure");
    ref s.add("TestAlignedAllocaAndDebug");
    ref s.add("TestDlsymExport");
    ref s.add("TestIntBinOps");
    ref s.add("TestIntCompares");
    ref s.add("TestConversions");
    ref s.add("TestFloatOps");
    ref s.add("TestSelectForms");
    ref s.add("TestUMulHFold");
    ref s.add("TestMulHi");
    ref s.add("TestCarryChainSelection");
    ref s.add("TestCarryChainSelectionARM64");
    ref s.add("TestCarryEncodings");
    ref s.add("TestCarryChainsMatchInterpreter");
    ref s.add("TestShiftOperands");
    ref s.add("TestRotates");
    ref s.add("TestDivByConst");
    ref s.add("TestRandomPrograms");
    ref s.add("TestRandomProgramsSparseLive");
    ref s.add("TestBenchSieve");
    ref s.add("TestBenchNbody");
    ref s.add("TestOptCross");
    ref s.add("TestOptCrossRandom");
    ref s.add("TestLargeFunctionCompileTime");
    ref s.add("TestDeepJoinChain");
    ref s.add("TestCStructABI");
    ref s.add("TestCStructABIAAPCS");
    ref s.add("TestARM64");
    ref s.add("TestARM64Unsupported");
    ref s.add("TestARM64MachO");
    ref s.add("TestAppleArgLayout");
    ref s.add("TestEncodingsAgainstGNUAs");
    ref s.add("TestJumpRelaxation");
    ref s.add("TestSIMDEncodings");
    ref s.add("TestVEXEncodings");
    ref s.add("TestSIMDOps");
    ref s.add("TestSIMDOpsARM64");
    ref s.add("TestScalarize");
    ref s.add("TestSIMDIntOps");
    ref s.add("TestSIMDIntOpsARM64");
    ref s.add("TestScalarizeInt");
    ref s.add("TestSIMDInt8Ops");
    ref s.add("TestSIMDInt8OpsARM64");
    ref s.add("TestHalve");
    ref s.add("TestSIMDCombineLanes");
    ref s.add("TestSIMDVecBitcast");
    ref s.add("TestRIPAndRelocs");
    ref s.add("TestEncodings");
    ref s.add("TestBitmaskRoundTrip");
    ref s.add("TestFPImm8");
    ref s.add("TestAsmLabelsAndRelocs");
    ref s.add("TestEspAsmXtensa");
    ref s.add("TestEspAsmRiscv");
    ref s.add("TestHelloPutsExit");
    ref s.add("TestLibmAndRunpath");
    ref s.add("TestARM64HelloPutsExit");
    ref s.add("TestDefaultManifest");
    ref s.add("TestIconAndVersionResources");
    ref s.add("TestParseICO");
    ref s.add("TestInfoPlist");
    ref s.add("TestBundleSignature");
    ref s.add("TestSignBundleRejects");
    ref s.add("TestBoxResize");
    ref s.add("TestNotSquare");
    ref s.add("TestICOFromPNG");
    ref s.add("TestICOSource");
    ref s.add("TestICNS");
    ref s.add("TestAnalyzeTestPrograms");
    ref s.add("TestAnalyzeErrorPrograms");
    ref s.add("TestMemberCompletions");
    ref s.add("TestCopyHintSpawned");
    ref s.add("TestCopyHintOwned");
    ref s.add("TestNoFollowOnErrors");
    ref s.add("TestCTypeSizesPerTarget");
    ref s.add("TestBindgenTypeSizesPerTarget");
    ref s.add("TestLibFilePerTarget");
    ref s.add("TestLinkNames");
    ref s.add("TestIsGenerated");
    ref s.add("TestGeneratedFilesSkipLint");
    ref s.add("TestPerTargetModuleFiles");
    ref s.add("TestImportCWithoutCC");
    ref s.add("TestStructConsts");
    ref s.add("TestFnAddrCConvention");
    ref s.add("TestStackAllocTargets");
    ref s.add("TestBindgenGolden");
    ref s.add("TestBindgenMacroExpressions");
    ref s.add("TestShaderOutputsValidate");
    ref s.add("TestShaderDeterministic");
    ref s.add("TestShaderInterface");
    ref s.add("TestShaderPrecompileHook");
    ref s.add("TestShaderPrecise");
    ref s.add("TestStdFamilies");
}

// run runs test name if it is this area's, and reports whether it was.
fn run(str name, ref t.T tt) : bool {
    if be_wasm.run(name, ref tt) { return true; }
    match name {
        "TestReturnCode" => be_basic.TestReturnCode(ref tt),
        "TestHello" => be_basic.TestHello(ref tt),
        "TestFib" => be_basic.TestFib(ref tt),
        "TestLoopPhis" => be_basic.TestLoopPhis(ref tt),
        "TestPhiSwapCycles" => be_cfg.TestPhiSwapCycles(ref tt),
        "TestCriticalEdges" => be_cfg.TestCriticalEdges(ref tt),
        "TestLoadStoreOrdering" => be_cfg.TestLoadStoreOrdering(ref tt),
        "TestCrossBlockValues" => be_cfg.TestCrossBlockValues(ref tt),
        "TestMiscOps" => be_cfg.TestMiscOps(ref tt),
        "TestSwitch" => be_misc.TestSwitch(ref tt),
        "TestMemoryOps" => be_misc.TestMemoryOps(ref tt),
        "TestGlobalsAndFuncPtrs" => be_misc.TestGlobalsAndFuncPtrs(ref tt),
        "TestVariadicCallInd" => be_misc.TestVariadicCallInd(ref tt),
        "TestManyArgs" => be_misc.TestManyArgs(ref tt),
        "TestAtomics" => be_misc.TestAtomics(ref tt),
        "TestRegisterPressure" => be_misc.TestRegisterPressure(ref tt),
        "TestAlignedAllocaAndDebug" => be_misc.TestAlignedAllocaAndDebug(ref tt),
        "TestDlsymExport" => be_misc.TestDlsymExport(ref tt),
        "TestIntBinOps" => be_ops.TestIntBinOps(ref tt),
        "TestIntCompares" => be_ops.TestIntCompares(ref tt),
        "TestConversions" => be_ops.TestConversions(ref tt),
        "TestFloatOps" => be_ops.TestFloatOps(ref tt),
        "TestSelectForms" => be_ops.TestSelectForms(ref tt),
        "TestUMulHFold" => be_ops.TestUMulHFold(ref tt),
        "TestMulHi" => be_ops.TestMulHi(ref tt),
        "TestCarryChainSelection" => be_carry.TestCarryChainSelection(ref tt),
        "TestCarryChainSelectionARM64" => be_carry.TestCarryChainSelectionARM64(ref tt),
        "TestCarryEncodings" => be_carry.TestCarryEncodings(ref tt),
        "TestCarryChainsMatchInterpreter" => be_carry.TestCarryChainsMatchInterpreter(ref tt),
        "TestShiftOperands" => be_fold.TestShiftOperands(ref tt),
        "TestRotates" => be_fold.TestRotates(ref tt),
        "TestDivByConst" => be_div.TestDivByConst(ref tt),
        "TestPartialWritesBreakDependency" => be_falsedep.TestPartialWritesBreakDependency(ref tt),
        "TestInterpreterDispatch" => be_interp.TestInterpreterDispatch(ref tt),
        "TestSlotsShareDisjoint" => be_slots.TestSlotsShareDisjoint(ref tt),
        "TestSlotsLoops" => be_slots.TestSlotsLoops(ref tt),
        "TestSlotsKeepOwn" => be_slots.TestSlotsKeepOwn(ref tt),
        "TestSlotsPadding" => be_slots.TestSlotsPadding(ref tt),
        "TestSlotsCopies" => be_slots.TestSlotsCopies(ref tt),
        "TestSpillSlotsShare" => be_slots.TestSpillSlotsShare(ref tt),
        "TestSpillSlotsJoinCopies" => be_slots.TestSpillSlotsJoinCopies(ref tt),
        "TestSpillForward" => be_slots.TestSpillForward(ref tt),
        "TestSpillDeadStores" => be_slots.TestSpillDeadStores(ref tt),
        "TestSpillRanges" => be_slots.TestSpillRanges(ref tt),
        "TestRandomPrograms" => be_fuzz.TestRandomPrograms(ref tt),
        "TestRandomProgramsSparseLive" => be_fuzz.TestRandomProgramsSparseLive(ref tt),
        "TestBenchSieve" => be_bench.TestBenchSieve(ref tt),
        "TestBenchNbody" => be_bench.TestBenchNbody(ref tt),
        "TestOptCross" => be_optcross.TestOptCross(ref tt),
        "TestOptCrossRandom" => be_optcross.TestOptCrossRandom(ref tt),
        "TestLargeFunctionCompileTime" => be_scale.TestLargeFunctionCompileTime(ref tt),
        "TestDeepJoinChain" => be_scale.TestDeepJoinChain(ref tt),
        "TestCStructABI" => be_abi.TestCStructABI(ref tt),
        "TestCStructABIAAPCS" => be_aapcs.TestCStructABIAAPCS(ref tt),
        "TestARM64" => be_arm64.TestARM64(ref tt),
        "TestARM64Unsupported" => be_arm64.TestARM64Unsupported(ref tt),
        "TestARM64MachO" => be_apple.TestARM64MachO(ref tt),
        "TestAppleArgLayout" => be_apple.TestAppleArgLayout(ref tt),
        "TestEncodingsAgainstGNUAs" => x86_asm.TestEncodingsAgainstGNUAs(ref tt),
        "TestJumpRelaxation" => x86_asm.TestJumpRelaxation(ref tt),
        "TestSIMDEncodings" => x86_asm.TestSIMDEncodings(ref tt),
        "TestVEXEncodings" => x86_asm.TestVEXEncodings(ref tt),
        "TestSIMDOps" => be_simd.TestSIMDOps(ref tt),
        "TestSIMDOpsARM64" => be_simd.TestSIMDOpsARM64(ref tt),
        "TestScalarize" => be_simd.TestScalarize(ref tt),
        "TestSIMDIntOps" => be_simd.TestSIMDIntOps(ref tt),
        "TestSIMDIntOpsARM64" => be_simd.TestSIMDIntOpsARM64(ref tt),
        "TestScalarizeInt" => be_simd.TestScalarizeInt(ref tt),
        "TestSIMDInt8Ops" => be_simd.TestSIMDInt8Ops(ref tt),
        "TestSIMDInt8OpsARM64" => be_simd.TestSIMDInt8OpsARM64(ref tt),
        "TestHalve" => be_simd.TestHalve(ref tt),
        "TestSIMDCombineLanes" => be_simd.TestSIMDCombineLanes(ref tt),
        "TestSIMDVecBitcast" => be_simd.TestSIMDVecBitcast(ref tt),
        "TestRIPAndRelocs" => x86_asm.TestRIPAndRelocs(ref tt),
        "TestEncodings" => arm64_asm.TestEncodings(ref tt),
        "TestBitmaskRoundTrip" => arm64_asm.TestBitmaskRoundTrip(ref tt),
        "TestFPImm8" => arm64_asm.TestFPImm8(ref tt),
        "TestAsmLabelsAndRelocs" => arm64_asm.TestAsmLabelsAndRelocs(ref tt),
        "TestEspAsmXtensa" => esp_asm.TestEspAsmXtensa(ref tt),
        "TestEspAsmRiscv" => esp_asm.TestEspAsmRiscv(ref tt),
        "TestHelloPutsExit" => obj_elf.TestHelloPutsExit(ref tt),
        "TestLibmAndRunpath" => obj_elf.TestLibmAndRunpath(ref tt),
        "TestARM64HelloPutsExit" => obj_elf.TestARM64HelloPutsExit(ref tt),
        "TestDefaultManifest" => obj_pe.TestDefaultManifest(ref tt),
        "TestIconAndVersionResources" => obj_pe.TestIconAndVersionResources(ref tt),
        "TestParseICO" => obj_pe.TestParseICO(ref tt),
        "TestInfoPlist" => obj_macho.TestInfoPlist(ref tt),
        "TestBundleSignature" => obj_macho.TestBundleSignature(ref tt),
        "TestSignBundleRejects" => obj_macho.TestSignBundleRejects(ref tt),
        "TestBoxResize" => icon_icon.TestBoxResize(ref tt),
        "TestNotSquare" => icon_icon.TestNotSquare(ref tt),
        "TestICOFromPNG" => icon_icon.TestICOFromPNG(ref tt),
        "TestICOSource" => icon_icon.TestICOSource(ref tt),
        "TestICNS" => icon_icon.TestICNS(ref tt),
        "TestAnalyzeTestPrograms" => comp_analysis.TestAnalyzeTestPrograms(ref tt),
        "TestAnalyzeErrorPrograms" => comp_analysis.TestAnalyzeErrorPrograms(ref tt),
        "TestMemberCompletions" => comp_analysis.TestMemberCompletions(ref tt),
        "TestCopyHintSpawned" => comp_analysis.TestCopyHintSpawned(ref tt),
        "TestCopyHintOwned" => comp_analysis.TestCopyHintOwned(ref tt),
        "TestNoFollowOnErrors" => comp_analysis.TestNoFollowOnErrors(ref tt),
        "TestCTypeSizesPerTarget" => comp_cinterop.TestCTypeSizesPerTarget(ref tt),
        "TestBindgenTypeSizesPerTarget" => comp_cinterop.TestBindgenTypeSizesPerTarget(ref tt),
        "TestLibFilePerTarget" => comp_cinterop.TestLibFilePerTarget(ref tt),
        "TestLinkNames" => comp_cinterop.TestLinkNames(ref tt),
        "TestIsGenerated" => comp_cinterop.TestIsGenerated(ref tt),
        "TestGeneratedFilesSkipLint" => comp_cinterop.TestGeneratedFilesSkipLint(ref tt),
        "TestPerTargetModuleFiles" => comp_cinterop.TestPerTargetModuleFiles(ref tt),
        "TestImportCWithoutCC" => comp_cinterop.TestImportCWithoutCC(ref tt),
        "TestStructConsts" => comp_cinterop.TestStructConsts(ref tt),
        "TestFnAddrCConvention" => comp_cinterop.TestFnAddrCConvention(ref tt),
        "TestStackAllocTargets" => comp_cinterop.TestStackAllocTargets(ref tt),
        "TestBindgenGolden" => comp_cinterop.TestBindgenGolden(ref tt),
        "TestBindgenMacroExpressions" => comp_cinterop.TestBindgenMacroExpressions(ref tt),
        "TestShaderOutputsValidate" => comp_shader.TestShaderOutputsValidate(ref tt),
        "TestShaderDeterministic" => comp_shader.TestShaderDeterministic(ref tt),
        "TestShaderInterface" => comp_shader.TestShaderInterface(ref tt),
        "TestShaderPrecompileHook" => comp_shader.TestShaderPrecompileHook(ref tt),
        "TestShaderPrecise" => comp_shader.TestShaderPrecise(ref tt),
        "TestStdFamilies" => comp_stdfamily.TestStdFamilies(ref tt),
        _ => { return false; },
    }
    true
}
