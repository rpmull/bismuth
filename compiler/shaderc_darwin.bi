// shaderc on macOS: MSL to a Metal library with Xcode's metal and metallib
// (cmd/bic/shaderbin_darwin.go).

import minstall.osys;
import minstall.fpath;

const NOCOMP = "no compiler on this host";

// the oldest macOS the libraries load on
const METAL_MIN_MACOS = "11.0";

fn compilerID(view str kind) : str {
    if kind != "metallib" { return "{kind}"; }
    var out = "";
    osys.runCombined(["xcrun", "-sdk", "macosx", "metal", "--version"], ref out);
    "metal {out.trim()} min {METAL_MIN_MACOS}"
}

fn compileDXBC(view str hlsl, view str name, view str entry, view str prof, ref str err) : str {
    err = NOCOMP;
    ""
}

// compileMetalLib compiles MSL to a Metal library with Xcode's tools.
fn compileMetalLib(view str msl, view str name, ref str err) : str {
    var lerr = "";
    osys.lookPath("xcrun", ref lerr);
    var out = "";
    // Command Line Tools without the Metal toolchain have no metal
    if lerr != "" || osys.runCombined(["xcrun", "-sdk", "macosx", "-f", "metal"], ref out) != "" {
        err = NOCOMP;
        return "";
    }
    var dir = "";
    let terr = osys.mkdirTemp("", "bic-metal", ref dir);
    if terr != "" {
        err = terr;
        return "";
    }
    let src = fpath.join(dir, "{name}.metal");
    let air = fpath.join(dir, "{name}.air");
    let lib = fpath.join(dir, "{name}.metallib");
    var r = "";
    err = osys.writeFileTrunc(src, msl, 420);
    if err == "" {
        var List<str> argv = ["xcrun", "-sdk", "macosx", "metal", "-c", "-mmacosx-version-min={METAL_MIN_MACOS}"];
        // a stage with @precise code (its MSL turns contraction off) compiles without fast math
        if msl.contains("#pragma clang fp contract(off)") { ref argv.push("-fno-fast-math"); }
        ref argv.push("-o");
        ref argv.push(air);
        ref argv.push(src);
        let e = osys.runCombined(argv, ref out);
        if e != "" { err = "metal: {e}: {out}"; }
    }
    if err == "" {
        let e = osys.runCombined(["xcrun", "-sdk", "macosx", "metallib", "-o", lib, air], ref out);
        if e != "" { err = "metallib: {e}: {out}"; }
    }
    if err == "" { r = osys.readFile(lib, ref err); }
    osys.removeAll(dir);
    r
}
