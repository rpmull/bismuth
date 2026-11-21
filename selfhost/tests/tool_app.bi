// tool_app: cmd/bic/app_test.go — the packaging flags (app.check), macOS
// .app bundles and Windows resources written by drvlib.writeExe.

import tests.t;
import tests.toolutil;
import drvlib;
import app;
import mir.ir;
import minstall.osys;
import std.io.fs;

fn register(ref t.Suite s) {
    ref s.add("TestAppFlagChecks");
    ref s.add("TestAppBundle");
    ref s.add("TestWindowsResourcesFromFlags");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestAppFlagChecks" { TestAppFlagChecks(ref tt); return true; }
    if name == "TestAppBundle" { TestAppBundle(ref tt); return true; }
    if name == "TestWindowsResourcesFromFlags" { TestWindowsResourcesFromFlags(ref tt); return true; }
    false
}

// APP_ICON is install/assets/bismuth-app.png (paths are relative to
// selfhost/, where the tests run).
const APP_ICON = "../install/assets/bismuth-app.png";

fn argList(view str a) : List<str> {
    var out = List<str>();
    for x in a.split("|") {
        if x != "" { ref out.push(x); }
    }
    out
}

// parseApp parses the packaging flags of args, separated by "|".
fn parseApp(ref t.T tt, view str args) : app.AppFlags {
    var err = "";
    let fl = drvlib.parseFlags(argList(args), ref err);
    if err != "" { ref tt.errorf("{args}: {err}"); }
    fl.af
}

// windowModule is examples/window compiled for the target.
fn windowModule(ref t.T tt, view str target, ref bool ok) : ir.Module {
    var diags = "";
    let m = toolutil.compileFile("../examples/window/main.bi", target, ref diags);
    ok = diags == "";
    if !ok { ref tt.errorf(diags); }
    m
}

fn TestAppFlagChecks(ref t.T tt) {
    let cases = [
        ["", "build", "linux", "ok"],
        ["--app", "build", "linux", ""],
        ["--icon|x.png", "build", "linux", ""],
        ["--app", "run", "darwin", ""],
        ["--app|--icon|{APP_ICON}", "build", "darwin", "ok"],
        ["--icon|x.png", "build", "darwin", ""],
        ["--manifest|m.xml", "build", "darwin", ""],
        ["--icon|{APP_ICON}|--app-version|1.2", "build", "windows", "ok"],
        ["--icon|missing.png", "build", "windows", ""],
        ["--app-version|1.x", "build", "windows", ""],
        ["--sign-identity|Developer ID Application: X", "build", "windows", ""],
    ];
    for c in cases {
        let err = app.check(parseApp(ref tt, c[0]), c[1], c[2], osys.hostOS());
        if (err == "") != (c[3] == "ok") {
            ref tt.errorf("[{c[0]}] ({c[1]}, {c[2]}): \"{err}\"");
        }
    }
}

fn TestAppBundle(ref t.T tt) {
    var ok = false;
    var m = windowModule(ref tt, "darwin", ref ok);
    if !ok { return; }
    let af = parseApp(ref tt, "--app|--icon|{APP_ICON}|--app-name|Bismuth Window|--app-version|2.1");
    let cerr = app.check(af, "build", "darwin", osys.hostOS());
    if cerr != "" {
        ref tt.errorf(cerr);
        return;
    }
    let dir = toolutil.tempDir();
    let path = app.bundlePath(af, "{dir}/Window", "main.bi");
    if path != "{dir}/Window.app" {
        ref tt.errorf("bundle path {path}");
        toolutil.removeAll(dir);
        return;
    }
    let prof = drvlib.profileNamed("default");
    var i = 0;
    while i < 2 { // the second build replaces the first
        let e = drvlib.writeExe(ref m, path, prof, "darwin", "amd64", false, af);
        if e != "" {
            ref tt.errorf(e);
            toolutil.removeAll(dir);
            return;
        }
        i += 1;
    }
    for f in ["Info.plist", "MacOS/Bismuth Window", "Resources/AppIcon.icns", "_CodeSignature/CodeResources"] {
        if !toolutil.exists("{path}/Contents/{f}") { ref tt.errorf("stat {path}/Contents/{f}: no such file or directory"); }
    }
    let p = toolutil.perm("{path}/Contents/MacOS/Bismuth Window");
    if p >= 0 && (p & 73) == 0 { ref tt.errorf("the executable is not executable"); }
    var rerr = "";
    let info = toolutil.read("{path}/Contents/Info.plist", ref rerr);
    for want in ["<string>local.bismuth.bismuth-window</string>", "<string>2.1</string>", "<key>NSHighResolutionCapable</key>\n\t<true/>"] {
        if !info.contains(want) { ref tt.errorf("Info.plist lacks \"{want}\""); }
    }
    // something else in the way is not replaced
    let other = "{dir}/Other.app";
    toolutil.write(other, "x");
    if drvlib.writeExe(ref m, other, prof, "darwin", "amd64", false, af) == "" {
        ref tt.errorf("overwrote a file that is not a bundle");
    }
    toolutil.removeAll(dir);
}

fn u16at(view List<u8> b, int o) : int {
    if o < 0 || o + 2 > b.len() { return 0; }
    int(b[o]) | (int(b[o + 1]) << 8)
}

fn u32at(view List<u8> b, int o) : int {
    if o < 0 || o + 4 > b.len() { return 0; }
    int(b[o]) | (int(b[o + 1]) << 8) | (int(b[o + 2]) << 16) | (int(b[o + 3]) << 24)
}

// peSection is the data of a PE file's section (debug/pe's
// Section(name).Data()); ok is false when there is no such section.
fn peSection(view List<u8> b, view str name, ref bool ok) : List<u8> {
    ok = false;
    var out = List<u8>();
    let pe = u32at(b, 60);
    if u32at(b, pe) != 17744 { return out; }
    let coff = pe + 4;
    let nsect = u16at(b, coff + 2);
    let sects = coff + 20 + u16at(b, coff + 16);
    var i = 0;
    while i < nsect {
        let s = sects + i * 40;
        var sb = StrBuf.new();
        var j = 0;
        while j < 8 && b[s + j] != u8(0) {
            ref sb.writeByte(b[s + j]);
            j += 1;
        }
        if sb.str() == name {
            let size = u32at(b, s + 16);
            let off = u32at(b, s + 20);
            var k = off;
            while k < off + size && k < b.len() {
                ref out.push(b[k]);
                k += 1;
            }
            ok = true;
            return out;
        }
        i += 1;
    }
    out
}

fn u16le(view str s) : List<u8> {
    var b = List<u8>();
    for c in s.bytes() {
        ref b.push(c);
        ref b.push(u8(0));
    }
    b
}

fn TestWindowsResourcesFromFlags(ref t.T tt) {
    var ok = false;
    var m = windowModule(ref tt, "windows", ref ok);
    if !ok { return; }
    let af = parseApp(ref tt, "--icon|{APP_ICON}|--app-version|3.4.5|--company|Example Ltd");
    let dir = toolutil.tempDir();
    let exe = "{dir}/win.exe";
    let e = drvlib.writeExe(ref m, exe, drvlib.profileNamed("default"), "windows", "amd64", true, af);
    if e != "" {
        ref tt.errorf(e);
        toolutil.removeAll(dir);
        return;
    }
    let img = fs.read(exe).or(List<u8>());
    toolutil.removeAll(dir);
    var found = false;
    let data = peSection(img, ".rsrc", ref found);
    if !found {
        ref tt.errorf("no .rsrc section");
        return;
    }
    var png = List<u8>();
    for x in [137, 80, 78, 71] { ref png.push(u8(x)); }
    let wants = [u16le("Example Ltd"), u16le("3.4.5"), u16le("win.exe"), "PerMonitorV2".bytes(), png];
    let names = ["Example Ltd", "3.4.5", "win.exe", "PerMonitorV2", "\\x89PNG"];
    var i = 0;
    while i < 5 {
        if !toolutil.containsBytes(data, wants[i]) { ref tt.errorf(".rsrc lacks \"{names[i]}\""); }
        i += 1;
    }
}
