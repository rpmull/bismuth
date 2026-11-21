// dlls: the DLLs a Windows executable imports that the loader won't find
// (a port of cmd/bic/dlls.go). Windows reports a missing DLL in a dialog
// box, not on stderr, so bic says so first.

import std.io.fs;
import std.os;
import minstall.fpath;
import minstall.osys;

fn u16at(view List<u8> b, int o) : int {
    if o < 0 || o + 2 > b.len() { return 0; }
    int(b[o]) | (int(b[o + 1]) << 8)
}

fn u32at(view List<u8> b, int o) : int {
    if o < 0 || o + 4 > b.len() { return 0; }
    int(b[o]) | (int(b[o + 1]) << 8) | (int(b[o + 2]) << 16) | (int(b[o + 3]) << 24)
}

// rvaOff maps a relative virtual address to a file offset (-1 if no
// section holds it).
fn rvaOff(view List<u8> b, int sects, int nsect, int rva) : int {
    var i = 0;
    while i < nsect {
        let s = sects + i * 40;
        let va = u32at(b, s + 12);
        var size = u32at(b, s + 8);
        let raw = u32at(b, s + 16);
        if size == 0 { size = raw; }
        if rva >= va && rva < va + size { return rva - va + u32at(b, s + 20); }
        i += 1;
    }
    -1
}

fn cstrAt(view List<u8> b, int o) : str {
    var sb = StrBuf.new();
    var i = o;
    while i >= 0 && i < b.len() && b[i] != u8(0) {
        ref sb.writeByte(b[i]);
        i += 1;
    }
    sb.str()
}

// importedDLLs lists the DLL names of a PE executable's import table, in
// order, without repeats (case-insensitively).
fn importedDLLs(view str exe) : List<str> {
    var out = List<str>();
    let r = fs.read(exe);
    if r.isErr() { return out; }
    let b = r.or(List<u8>());
    let pe = u32at(b, 60);
    if u32at(b, pe) != 17744 { return out; }
    let coff = pe + 4;
    let nsect = u16at(b, coff + 2);
    let optSize = u16at(b, coff + 16);
    let opt = coff + 20;
    let magic = u16at(b, opt);
    let dirs = if magic == 523 { opt + 112 } else { opt + 96 };
    let impRVA = u32at(b, dirs + 8);
    let sects = opt + optSize;
    if impRVA == 0 { return out; }
    var d = rvaOff(b, sects, nsect, impRVA);
    if d < 0 { return out; }
    var seen = List<str>();
    while d + 20 <= b.len() {
        let nameRVA = u32at(b, d + 12);
        if nameRVA == 0 && u32at(b, d) == 0 && u32at(b, d + 16) == 0 { break; }
        let name = cstrAt(b, rvaOff(b, sects, nsect, nameRVA));
        let low = name.toLower();
        var dup = false;
        for x in seen {
            if x == low { dup = true; }
        }
        if !dup && name != "" {
            ref seen.push(low);
            ref out.push(name);
        }
        d += 20;
    }
    out
}

fn dirOf(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 {
        let c = p.byteAt(i);
        if c == u8(47) || c == u8(92) {
            if i == 0 { return p.sub(0, 1); }
            return p.sub(0, i);
        }
        i -= 1;
    }
    "."
}

fn baseOf(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 {
        let c = p.byteAt(i);
        if c == u8(47) || c == u8(92) { return p.sub(i + 1, p.len()); }
        i -= 1;
    }
    "{p}"
}

fn isFile(view str p) : bool { fs.exists(p) && fs.listDir(p).isErr() }

// missingDLLs lists the DLLs exe imports that the loader won't find from
// where it starts: beside the executable, in dirs, in the system
// directories, the current directory or on PATH.
fn missingDLLs(view str exe, view List<str> dirs) : List<str> {
    missingDLLsEnv(exe, dirs, os.env("SystemRoot") ?? "", os.env("PATH") ?? "")
}

// missingDLLsEnv is missingDLLs with the environment's SystemRoot and PATH
// given (Go's getenv), joining paths as Go's filepath does on this OS.
fn missingDLLsEnv(view str exe, view List<str> dirs, view str root, view str pathList) : List<str> {
    let libs = importedDLLs(exe);
    var search = List<str>();
    ref search.push(dirOf(exe));
    for d in dirs { ref search.push(d); }
    if root != "" {
        ref search.push(fpath.join(root, "System32"));
        ref search.push(root);
    }
    var werr = "";
    let wd = osys.getwd(ref werr);
    if werr == "" && wd != "" { ref search.push(wd); }
    if pathList != "" {
        for p in pathList.split(if osys.isWindows() { ";" } else { ":" }) { ref search.push(p); }
    }
    var missing = List<str>();
    for lib in libs {
        let low = lib.toLower();
        // API sets resolve inside the loader, with no file of their own
        if low.startsWith("api-ms-") || low.startsWith("ext-ms-") { continue; }
        var found = false;
        for d in search {
            if d == "" { continue; }
            if isFile(fpath.join(d, lib)) {
                found = true;
                break;
            }
        }
        if !found { ref missing.push(lib); }
    }
    missing
}

// dllHelp says how to get each missing DLL: from its C source beside the
// program when there is one, else where to put it.
fn dllHelp(view List<str> missing, view str exe, view str src) : str {
    var b = StrBuf.new();
    let srcDir = dirOf(src);
    for lib in missing {
        var stem = lib;
        let dot = util_lastDot(lib);
        if dot >= 0 { stem = lib.sub(0, dot); }
        let c = "{stem}.c";
        if fs.exists("{srcDir}/{c}") {
            ref b.write("bic: build {lib} from {c} beside {baseOf(src)}, with `cc -shared -o {lib} {c}` (MinGW or clang) or `cl /LD {c}` (Visual Studio), then put it beside {baseOf(exe)}\n");
        } else {
            ref b.write("bic: put {lib} beside {baseOf(exe)}, or in a folder on PATH\n");
        }
    }
    b.str()
}

fn util_lastDot(view str s) : int {
    var i = s.len() - 1;
    while i >= 0 {
        let c = s.byteAt(i);
        if c == u8(46) { return i; }
        if c == u8(47) || c == u8(92) { return -1; }
        i -= 1;
    }
    -1
}
