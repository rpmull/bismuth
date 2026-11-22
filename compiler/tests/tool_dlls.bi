// tool_dlls: cmd/bic/dlls_test.go — the DLLs a Windows executable needs
// that aren't where the loader looks (dlls.missingDLLsEnv, dlls.dllHelp).

import tests.t;
import tests.toolutil;
import drvlib;
import dlls;
import app;
import minstall.osys;

fn register(ref t.Suite s) {
    ref s.add("TestMissingDLLsNamesTheLibraryAndItsSource");
    ref s.add("TestMissingSymbolsNamesTheImport");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestMissingDLLsNamesTheLibraryAndItsSource" { TestMissingDLLsNamesTheLibraryAndItsSource(ref tt); return true; }
    if name == "TestMissingSymbolsNamesTheImport" { TestMissingSymbolsNamesTheImport(ref tt); return true; }
    false
}

fn strs(view List<str> xs) : str { "[{xs.join(" ")}]" }

// examples/particles imports gfx.dll: missing until it sits beside the
// executable or the source, with gfx.c named as the way to build it.
fn TestMissingDLLsNamesTheLibraryAndItsSource(ref t.T tt) {
    let src = "../examples/particles/main.bi";
    var diags = "";
    var m = toolutil.compileFile(src, "windows", ref diags);
    if diags != "" {
        ref tt.errorf(diags);
        return;
    }
    let dir = toolutil.tempDir();
    let exe = "{dir}/main.exe";
    let e = drvlib.writeExe(ref m, exe, drvlib.profileNamed("default"), "windows", "amd64", false, app.noAppFlags());
    if e != "" {
        ref tt.errorf(e);
        toolutil.removeAll(dir);
        return;
    }
    // a Windows directory with the system's DLLs in it
    let root = "{dir}/Windows";
    let sys = "{root}/System32";
    osys.mkdirAll(sys, 493);
    for d in ["ucrtbase.dll", "kernel32.dll", "ws2_32.dll", "user32.dll", "bcrypt.dll", "secur32.dll", "crypt32.dll", "ntdll.dll", "advapi32.dll"] {
        toolutil.write("{sys}/{d}", "");
    }
    // the environment: SystemRoot and nothing else
    let miss = dlls.missingDLLsEnv(exe, List<str>(), root, "");
    if miss.len() != 1 || miss[0] != "gfx.dll" {
        ref tt.errorf("missing {strs(miss)}, want [gfx.dll]");
        toolutil.removeAll(dir);
        return;
    }
    let help = dlls.dllHelp(miss, exe, src);
    if !help.contains("gfx.c") || !help.contains("cl /LD gfx.c") {
        ref tt.errorf("help doesn't say how to build gfx.dll: {help}");
    }
    var elsewhere = List<str>();
    ref elsewhere.push("{dir}/elsewhere");
    let miss2 = dlls.missingDLLsEnv(exe, elsewhere, root, "");
    if miss2.len() != 1 { ref tt.errorf("missing {strs(miss2)}"); }
    toolutil.write("{dir}/gfx.dll", "");
    let miss3 = dlls.missingDLLsEnv(exe, List<str>(), root, "");
    if miss3.len() != 0 { ref tt.errorf("gfx.dll beside main.exe, still missing {strs(miss3)}"); }
    toolutil.removeAll(dir);
}

// A C name the C runtime doesn't export (getpid; it has _getpid) is read
// from the import table, and on Windows named against the real DLL (#318).
fn TestMissingSymbolsNamesTheImport(ref t.T tt) {
    let dir = toolutil.tempDir();
    let src = "{dir}/pid.bi";
    toolutil.write(src, "extern c fn getpid() : i32;\nfn main() \{ print(\"\{getpid()\}\"); \}\n");
    var diags = "";
    var m = toolutil.compileFile(src, "windows", ref diags);
    if diags != "" {
        ref tt.errorf(diags);
        toolutil.removeAll(dir);
        return;
    }
    let exe = "{dir}/pid.exe";
    let e = drvlib.writeExe(ref m, exe, drvlib.profileNamed("default"), "windows", "amd64", false, app.noAppFlags());
    if e != "" {
        ref tt.errorf(e);
        toolutil.removeAll(dir);
        return;
    }
    var found = false;
    for imp in dlls.importedNames(exe) {
        let (dll, names) = imp;
        if names.contains("getpid") { found = true; }
    }
    if !found { ref tt.errorf("getpid not among pid.exe's imported names"); }
    if osys.isWindows() {
        let miss = dlls.missingSymbols(exe, List<str>());
        if miss.len() != 1 || !miss[0].startsWith("getpid in ") || !miss[0].contains("_getpid") {
            ref tt.errorf("missing symbols {strs(miss)}, want [getpid in <the C runtime> (it exports _getpid)]");
        }
    }
    toolutil.removeAll(dir);
}
