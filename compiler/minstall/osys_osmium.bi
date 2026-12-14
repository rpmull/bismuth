// osys on Osmium OS: built directly on std.io.fs, std.os, and std.os.process.

import minstall.ostat;
import minstall.fpath;
import std.os;
import std.os.process;
import std.io.fs;
import std.crypto;

const ENOENT = 2;
const EINTR = 4;
const EEXIST = 17;
const ENOTDIR = 20;

struct FileInfo {
    int mode;
    u64 ino;
    int dev;
    int size;
}

fn newInfo() : FileInfo { FileInfo { mode: 0, ino: 0, dev: 0, size: 0 } }
fn isWindows() : bool { false }
fn hostOS() : str { "osmium" }
// hostArch is the processor this bic was built for: OSMX runs on x86-64
// and on arm64 (the Raspberry Pi 5)
fn hostArch() : str { os.ARCH == "aarch64" ? "arm64" : "amd64" }
fn errno() : int unsafe { int(core.errnoPtr()[0]) }
fn errText() : str { ostat.errText() }
fn getenv(str name) : str { os.env(name) ?? "" }
fn pid() : int { os.pid() }
fn pidAlive(int p) : bool { p > 0 }
fn isNotExist(view str err) : bool { err.endsWith(": no such file or directory") }
fn isDir(view FileInfo fi) : bool { (fi.mode & 61440) == 16384 }
fn isRegular(view FileInfo fi) : bool { (fi.mode & 61440) == 32768 }
fn perm(view FileInfo fi) : int { fi.mode & 511 }
fn sameFile(view FileInfo a, view FileInfo b) : bool { a.dev == b.dev && a.ino == b.ino && a.ino != u64(0) }

fn ioErrStr(view str op, view str p, view fs.IoError e) : str {
    match e {
        NotFound(_) => "{op} {p}: no such file or directory",
        PermissionDenied(_) => "{op} {p}: permission denied",
        Exists(_) => "{op} {p}: file exists",
        Other(m) => "{op} {m}",
    }
}

fn stat(view str p, ref FileInfo fi) : str {
    var mode = 0;
    var u64 ino = 0;
    var dev = 0;
    var size = 0;
    if !ostat.statRaw(p, true, ref mode, ref ino, ref dev, ref size) { return "stat {p}: {errText()}"; }
    fi = FileInfo { mode: mode, ino: ino, dev: dev, size: size };
    ""
}

fn lstat(view str p, ref FileInfo fi) : str { stat(p, ref fi) }

fn exists(view str p) : bool { fs.exists("{p}") }

fn homeDir(ref str err) : str {
    let h = getenv("HOME");
    if h == "" { return "/"; }
    h
}

fn tempDir() : str {
    let d = getenv("TMPDIR");
    if d == "" { return "/tmp"; }
    d
}

fn getwd(ref str err) : str {
    match os.currentDir() {
        Ok(d) => d,
        Err(e) => {
            err = ioErrStr("getwd", ".", e);
            "/"
        },
    }
}

fn executable(ref str err) : str { ostat.executable(ref err) }

fn evalSymlinks(view str p0, ref bool ok) : str {
    if exists(p0) {
        ok = true;
        return fpath.clean(p0);
    }
    ok = false;
    ""
}

fn readlink(view str p, ref bool ok) : str {
    ok = false;
    ""
}

fn readFile(view str p, ref str err) : str {
    match fs.readText("{p}") {
        Ok(s) => s,
        Err(e) => {
            err = ioErrStr("open", p, e);
            ""
        },
    }
}

fn tempName(view str dir, view str pattern) : str {
    let r = crypto.randomU64().or(u64.wrap(core.nowNanos()));
    let n = int(r & u64(4294967295));
    fpath.join(dir, "{pattern}{n}")
}

fn writeTemp(view str dir, view str pattern, view str data, int perm, ref str name) : str {
    var d = dir;
    if d == "" { d = tempDir(); }
    var tries = 0;
    while tries < 1000 {
        let p = tempName(d, pattern);
        if !exists(p) {
            name = p;
            let err = writeFileTrunc(p, data, perm);
            if err != "" { return err; }
            return chmod(p, perm);
        }
        tries += 1;
    }
    "createtemp {fpath.join(d, pattern)}*: file exists"
}

fn appendFile(view str p, view str text, int perm) : str {
    match fs.open("{p}", .append) {
        Ok(f0) => {
            var f = f0;
            let r = ref f.write(text);
            ref f.close();
            match r {
                Ok => "",
                Err(e) => ioErrStr("write", p, e),
            }
        },
        Err(e) => ioErrStr("open", p, e),
    }
}

fn writeFileTrunc(view str p, view str data, int perm) : str {
    match fs.write("{p}", "{data}") {
        Ok => chmod(p, perm),
        Err(e) => ioErrStr("write", p, e),
    }
}

fn chmod(view str p, int perm) : str {
    match fs.chmod("{p}", perm) {
        Ok => "",
        Err(e) => ioErrStr("chmod", p, e),
    }
}

fn rename(view str a, view str b) : str {
    match fs.rename("{a}", "{b}") {
        Ok => "",
        Err(e) => ioErrStr("rename", a, e),
    }
}

fn remove(view str p) : str {
    match fs.remove("{p}") {
        Ok => "",
        Err(e) => ioErrStr("remove", p, e),
    }
}

fn mkdir(view str p, int perm) : str {
    match fs.makeDir("{p}", perm) {
        Ok => "",
        Err(e) => ioErrStr("mkdir", p, e),
    }
}

fn mkdirAll(view str p, int perm) : str {
    match fs.makeDirAll("{p}", perm) {
        Ok => "",
        Err(e) => ioErrStr("mkdir", p, e),
    }
}

fn mkdirTemp(view str dir, view str pattern, ref str name) : str {
    var d = dir;
    if d == "" { d = tempDir(); }
    let ignored = fs.makeDirAll("{d}");
    var tries = 0;
    while tries < 1000 {
        let p = tempName(d, pattern);
        if fs.makeDir(p, 448).isOk() {
            name = p;
            return "";
        }
        tries += 1;
    }
    "mkdirtemp {fpath.join(d, pattern)}*: file exists"
}

fn readDir(view str p, ref List<str> names) : str {
    match fs.listDir("{p}") {
        Ok(ns) => {
            names = ns;
            ""
        },
        Err(e) => ioErrStr("open", p, e),
    }
}

fn removeAll(view str p) : str {
    match fs.removeAll("{p}") {
        Ok => "",
        Err(e) => ioErrStr("remove", p, e),
    }
}

fn lookPath(view str file, ref str err) : str {
    if file.find("/") != null {
        if isExecutable(file) { return "{file}"; }
        err = "exec: \"{file}\": permission denied";
        return "";
    }
    for dir0 in getenv("PATH").split(":") {
        var dir = dir0;
        if dir == "" { dir = "."; }
        let p = fpath.join(dir, file);
        if isExecutable(p) { return p; }
    }
    err = "exec: \"{file}\": executable file not found in $PATH";
    ""
}

fn isExecutable(view str p) : bool {
    var fi = newInfo();
    if stat(p, ref fi) != "" { return false; }
    !isDir(fi) && (fi.mode & 73) != 0
}

fn exitText(view process.ExitStatus st) : str {
    let sig = st.signal;
    if sig != null { return "signal: {sig}"; }
    "exit status {st.code ?? -1}"
}

fn procErrText(view process.ProcessError e, view str prog) : str {
    match e {
        NotFound(_) => "fork/exec {prog}: no such file or directory",
        PermissionDenied(_) => "fork/exec {prog}: permission denied",
        InvalidInput(r) => r,
        NotPiped(s) => "{s} is not piped",
        Io(m) => m,
    }
}

fn runCombined(view List<str> argv, ref str out) : str {
    match process.run(argv) {
        Ok(r) => {
            out = "{r.stdout}{r.stderr}";
            if !r.status.success() { return exitText(r.status); }
            ""
        },
        Err(e) => procErrText(e, argv[0]),
    }
}

fn runToStdout(view List<str> argv) : str {
    var opts = process.Options {};
    opts.stderr = .pipe;
    match process.start(argv, opts) {
        Ok(c) => {
            let errText = c.readStderrText().or("");
            printRaw(errText);
            match c.wait() {
                Ok(st) => st.success() ? "" : exitText(st),
                Err(e) => procErrText(e, argv[0]),
            }
        },
        Err(e) => procErrText(e, argv[0]),
    }
}

fn isSymlink(view str p) : bool { false }
