// shaderbin: precompiled shader binaries (a port of cmd/bic/shaderbin.go,
// issue #68). Where bic runs on Windows it compiles each shader stage's
// HLSL to DXBC with d3dcompiler_47.dll, and on macOS its MSL to a Metal
// library with Xcode's metal and metallib, so the program creates its D3D
// and Metal shaders from bytecode instead of compiling them when it
// starts. Elsewhere the program falls back to compiling the source at
// load (and D3D caches what it compiled).
//
// Binaries are cached under the user's cache folder (bismuth/shaders),
// keyed by a hash of the compiler, its options and the source, so a
// rebuild compiles only the stages that changed. BIC_SHADER_BINARIES=0
// turns precompiling off. The compilers themselves are in shaderc_<os>.bi.

import mshader.sir;
import minstall.osys;
import minstall.fpath;
import shaderc;
import std.crypto;

const DXBC = 1;
const METAL = 2;

// profile is the D3D target of a stage, as D3DCompile names it.
fn profile(int stage) : str {
    if stage == sir.VERTEX { return "vs_5_0"; }
    if stage == sir.FRAGMENT { return "ps_5_0"; }
    "cs_5_0"
}

// modes says which binaries a build for target (linux, windows or
// darwin) makes on this host, or for every target the host can serve
// when all is set (bic shader): DXBC | METAL, or 0 for none (Go's
// precompileHook returning nil).
fn modes(view str target, bool all) : int {
    if osys.getenv("BIC_SHADER_BINARIES") == "0" { return 0; }
    let h = osys.hostOS();
    var m = 0;
    if h == "windows" && (all || target == "windows") { m = m | DXBC; }
    if h == "darwin" && (all || target == "darwin") { m = m | METAL; }
    m
}

// precompile fills o's DXBC and Metal library as modes asks, and returns
// what failed ("" for nothing; a host without the compiler is not a
// failure). ids caches the compilers' names across the stages of a build.
fn precompile(ref sir.Out o, int modes, ref List<str> ids) : str {
    var errs = List<str>();
    if (modes & DXBC) != 0 {
        let prof = profile(o.m.stage);
        let entry = o.m.entryName();
        let kind = "dxbc";
        let key = cacheKey(kind, compilerID(kind, ref ids), "{prof}\x00{entry}\x00{o.hlsl}");
        var b = cacheGet(key, kind);
        var err = "";
        if b == "" {
            b = shaderc.compileDXBC(o.hlsl, o.m.name, entry, prof, ref err);
            if err == "" { cachePut(key, kind, b); }
        }
        if err == "" {
            o.dxbc = b.bytes();
        } else if err != shaderc.NOCOMP {
            ref errs.push(err);
        }
    }
    if (modes & METAL) != 0 {
        let kind = "metallib";
        let key = cacheKey(kind, compilerID(kind, ref ids), o.msl);
        var b = cacheGet(key, kind);
        var err = "";
        if b == "" {
            b = shaderc.compileMetalLib(o.msl, o.m.name, ref err);
            if err == "" { cachePut(key, kind, b); }
        }
        if err == "" {
            o.metallib = b.bytes();
        } else if err != shaderc.NOCOMP {
            ref errs.push(err);
        }
    }
    var r = StrBuf.new();
    var i = 0;
    while i < errs.len() {
        if i > 0 { ref r.write("\n"); }
        ref r.write(errs[i]);
        i += 1;
    }
    r.str()
}

// compilerID names the compiler of a kind of binary, asked once per build:
// ids holds kind, name pairs.
fn compilerID(view str kind, ref List<str> ids) : str {
    var i = 0;
    while i + 1 < ids.len() {
        if ids[i] == kind { return "{ids[i + 1]}"; }
        i += 2;
    }
    let id = shaderc.compilerID(kind);
    ref ids.push("{kind}");
    ref ids.push(id);
    id
}

// cacheKey is the file name of a binary in the cache: the first 16 bytes
// of the SHA-256 of kind, the compiler and key, in hex.
fn cacheKey(view str kind, view str id, view str key) : str {
    let sum = crypto.sha256("{kind}\x00{id}\x00{key}".bytes());
    let digits = "0123456789abcdef";
    var b = StrBuf.new();
    var i = 0;
    while i < 16 {
        let v = int(sum[i]);
        ref b.write(digits.sub(v >> 4, (v >> 4) + 1));
        ref b.write(digits.sub(v & 15, (v & 15) + 1));
        i += 1;
    }
    b.str()
}

// cacheDir is os.UserCacheDir()/bismuth/shaders, or "".
fn cacheDir() : str {
    var base = "";
    let h = osys.hostOS();
    if h == "windows" {
        base = osys.getenv("LocalAppData");
    } else if h == "darwin" {
        let home = osys.getenv("HOME");
        if home != "" { base = fpath.join(home, "Library/Caches"); }
    } else {
        base = osys.getenv("XDG_CACHE_HOME");
        if base == "" {
            let home = osys.getenv("HOME");
            if home != "" { base = fpath.join(home, ".cache"); }
        }
    }
    if base == "" { return ""; }
    fpath.join(fpath.join(base, "bismuth"), "shaders")
}

// cacheGet returns the binary an earlier build made, or "".
fn cacheGet(view str key, view str kind) : str {
    let dir = cacheDir();
    if dir == "" { return ""; }
    var err = "";
    let b = osys.readFile(fpath.join(dir, "{key}.{kind}"), ref err);
    if err != "" { return ""; }
    b
}

// cachePut keeps a binary for later builds: a file of its own, renamed
// into place, so builds running at once never read half of one.
fn cachePut(view str key, view str kind, view str b) {
    let dir = cacheDir();
    if dir == "" || osys.mkdirAll(dir, 493) != "" { return; }
    var tmp = "";
    if osys.writeTemp(dir, "*.tmp", b, 420, ref tmp) != "" {
        if tmp != "" { osys.remove(tmp); }
        return;
    }
    if osys.rename(tmp, fpath.join(dir, "{key}.{kind}")) != "" { osys.remove(tmp); }
}
