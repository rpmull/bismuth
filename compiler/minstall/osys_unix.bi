// osys on Linux and macOS: the parts of Go's os, os/exec and
// path/filepath (EvalSymlinks) packages that install uses, with Go's error
// texts ("open /x: no such file or directory"). An error is a str, "" for
// none. ostat_linux.bi and ostat_darwin.bi hold what differs between the
// two.

import minstall.ostat;
import minstall.fpath;
import std.os;
import std.os.process;
import std.io.fs;
import std.crypto;

@cname("open") extern c fn c_open(*u8 path, i32 flags, ...) : i32;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("read") extern c fn c_read(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn c_write(i32 fd, *u8 buf, int n) : int;
@cname("fsync") extern c fn c_fsync(i32 fd) : i32;
@cname("rename") extern c fn c_rename(*u8 a, *u8 b) : i32;
@cname("unlink") extern c fn c_unlink(*u8 path) : i32;
@cname("rmdir") extern c fn c_rmdir(*u8 path) : i32;
@cname("mkdir") extern c fn c_mkdir(*u8 path, i32 mode) : i32;
@cname("chmod") extern c fn c_chmod(*u8 path, i32 mode) : i32;
@cname("readlink") extern c fn c_readlink(*u8 path, *u8 buf, int n) : int;
@cname("getcwd") extern c fn c_getcwd(*u8 buf, int n) : *u8;
@cname("getpid") extern c fn c_getpid() : i32;
@cname("kill") extern c fn c_kill(i32 pid, i32 sig) : i32;

const ENOENT = 2;
const EINTR = 4;
const EEXIST = 17;
const ENOTDIR = 20;

// FileInfo is what stat reports.
struct FileInfo {
    int mode;   // st_mode
    u64 ino;    // unsigned: overlay filesystems use the top bit
    int dev;
    int size;
}

fn newInfo() : FileInfo { FileInfo { mode: 0, ino: 0, dev: 0, size: 0 } }

fn isWindows() : bool { false }

fn hostOS() : str { ostat.hostOS() }

// hostArch is runtime.GOARCH for this machine's bic.
fn hostArch() : str {
    let m = ostat.machine();
    if m == "aarch64" || m == "arm64" { return "arm64"; }
    "amd64"
}

fn errno() : int unsafe { int(core.errnoPtr()[0]) }

fn errText() : str { ostat.errText() }

fn getenv(str name) : str { os.env(name) ?? "" }

fn pid() : int { int(c_getpid()) }

// pidAlive reports whether a process with this id exists (signal 0 checks
// without sending; EPERM means it exists under another user).
fn pidAlive(int p) : bool unsafe {
    if p <= 0 { return false; }
    if c_kill(i32.wrap(p), i32(0)) == 0 { return true; }
    errno() == 1
}

// isNotExist is os.IsNotExist for an error text from this module.
fn isNotExist(view str err) : bool { err.endsWith(": no such file or directory") }

fn isDir(view FileInfo fi) : bool { (fi.mode & 61440) == 16384 }

fn isRegular(view FileInfo fi) : bool { (fi.mode & 61440) == 32768 }

fn perm(view FileInfo fi) : int { fi.mode & 511 }

fn sameFile(view FileInfo a, view FileInfo b) : bool { a.dev == b.dev && a.ino == b.ino }

// stat is os.Stat; it returns "" or the error.
fn stat(view str p, ref FileInfo fi) : str {
    var mode = 0;
    var u64 ino = 0;
    var dev = 0;
    var size = 0;
    if !ostat.statRaw(p, true, ref mode, ref ino, ref dev, ref size) { return "stat {p}: {errText()}"; }
    fi = FileInfo { mode: mode, ino: ino, dev: dev, size: size };
    ""
}

// lstat is os.Lstat.
fn lstat(view str p, ref FileInfo fi) : str {
    var mode = 0;
    var u64 ino = 0;
    var dev = 0;
    var size = 0;
    if !ostat.statRaw(p, false, ref mode, ref ino, ref dev, ref size) { return "lstat {p}: {errText()}"; }
    fi = FileInfo { mode: mode, ino: ino, dev: dev, size: size };
    ""
}

fn exists(view str p) : bool {
    var fi = newInfo();
    stat(p, ref fi) == ""
}

// homeDir is os.UserHomeDir.
fn homeDir(ref str err) : str {
    let h = getenv("HOME");
    if h == "" { err = "$HOME is not defined"; }
    h
}

// tempDir is os.TempDir.
fn tempDir() : str {
    let d = getenv("TMPDIR");
    if d == "" { return "/tmp"; }
    d
}

// getwd is os.Getwd: $PWD when it names the current directory.
fn getwd(ref str err) : str unsafe {
    let pwd = getenv("PWD");
    if pwd.len() > 0 && pwd.byteAt(0) == 47 {
        var a = newInfo();
        var b = newInfo();
        if stat(".", ref a) == "" && stat(pwd, ref b) == "" && sameFile(a, b) { return pwd; }
    }
    var [4096]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    if mem.isNull(c_getcwd(p, 4096)) {
        err = "getwd: {errText()}";
        return "";
    }
    core.strFromBytes(p, core.strlen(p))
}

// executable is os.Executable.
fn executable(ref str err) : str {
    let p = ostat.executable(ref err);
    if err != "" { return ""; }
    if p.len() > 0 && p.byteAt(0) != 47 {
        var e = "";
        let wd = getwd(ref e);
        if e == "" { return fpath.join(wd, p); }
    }
    p
}

// evalSymlinks is filepath.EvalSymlinks (Go's walkSymlinks): each
// component resolved in turn, a relative path staying relative; ok is
// false when it fails.
fn evalSymlinks(view str p0, ref bool ok) : str {
    ok = false;
    var path = "{p0}";
    var volLen = 0;
    if path.len() > 0 && path.byteAt(0) == 47 { volLen = 1; }
    var vol = path.sub(0, volLen);
    var dest = vol;
    var links = 0;
    var start = volLen;
    var end = volLen;
    while start < path.len() {
        while start < path.len() && path.byteAt(start) == 47 { start += 1; }
        end = start;
        while end < path.len() && path.byteAt(end) != 47 { end += 1; }
        let comp = path.sub(start, end);
        if end == start { break; }
        if comp == "." {
            start = end;
            continue;
        }
        if comp == ".." {
            var r = dest.len() - 1;
            while r >= volLen && dest.byteAt(r) != 47 { r -= 1; }
            if r < volLen || dest.sub(r + 1, dest.len()) == ".." {
                if dest.len() > volLen { dest = "{dest}/"; }
                dest = "{dest}..";
            } else {
                dest = dest.sub(0, r);
            }
            start = end;
            continue;
        }
        if dest.len() > 0 && dest.byteAt(dest.len() - 1) != 47 { dest = "{dest}/"; }
        dest = "{dest}{comp}";
        var fi = newInfo();
        if lstat(dest, ref fi) != "" { return ""; }
        if (fi.mode & 61440) != 40960 {
            if !isDir(fi) && end < path.len() { return ""; }
            start = end;
            continue;
        }
        links += 1;
        if links > 255 { return ""; }
        var lok = false;
        let link = readlink(dest, ref lok);
        if !lok || link.len() == 0 { return ""; }
        path = "{link}{path.sub(end, path.len())}";
        if link.byteAt(0) == 47 {
            dest = "/";
            end = 1;
            vol = "/";
            volLen = 1;
        } else {
            var r = dest.len() - 1;
            while r >= volLen && dest.byteAt(r) != 47 { r -= 1; }
            if r < volLen { dest = vol; } else { dest = dest.sub(0, r); }
            end = 0;
        }
        start = end;
    }
    ok = true;
    fpath.clean(dest)
}

fn readlink(view str p, ref bool ok) : str unsafe {
    let buf = mem.alloc<u8>(4096);
    let n = c_readlink(p.cstr(), buf, 4096);
    if n < 0 || n >= 4096 {
        mem.free(buf);
        ok = false;
        return "";
    }
    let s = core.strFromBytes(buf, n);
    mem.free(buf);
    ok = true;
    s
}

fn openFd(view str p, int flags, int perm, ref str err) : i32 unsafe {
    loop {
        let fd = c_open(p.cstr(), i32(flags | ostat.O_CLOEXEC), i32(perm));
        if fd >= 0 { return fd; }
        if errno() != EINTR { break; }
    }
    err = "open {p}: {errText()}";
    -1
}

fn writeFd(i32 fd, view str p, view str data) : str unsafe {
    var off = 0;
    let n = data.len();
    let b = data.cstr();
    while off < n {
        let w = c_write(fd, mem.offset(b, off), n - off);
        if w < 0 {
            if errno() == EINTR { continue; }
            return "write {p}: {errText()}";
        }
        off += w;
    }
    ""
}

fn closeFd(i32 fd, view str p) : str unsafe {
    if c_close(fd) != 0 { return "close {p}: {errText()}"; }
    ""
}

// readFile is os.ReadFile.
fn readFile(view str p, ref str err) : str unsafe {
    let fd = openFd(p, ostat.O_RDONLY, 0, ref err);
    if fd < 0 { return ""; }
    var b = StrBuf.new();
    let chunk = mem.alloc<u8>(65536);
    loop {
        let n = c_read(fd, chunk, 65536);
        if n < 0 {
            if errno() == EINTR { continue; }
            err = "read {p}: {errText()}";
            break;
        }
        if n == 0 { break; }
        ref b.writeBytes(chunk, n);
    }
    mem.free(chunk);
    c_close(fd);
    if err != "" { return ""; }
    b.str()
}

// tempName is a name CreateTemp would try: pattern plus a random number.
fn tempName(view str dir, view str pattern) : str {
    let r = crypto.randomU64().or(u64(core.unixNanos()));
    let n = int(r & u64(4294967295));
    fpath.join(dir, "{pattern}{n}")
}

// createTemp is os.CreateTemp(dir, pattern): a new file opened for
// writing, its name in name.
fn createTemp(view str dir, view str pattern, ref str name, ref str err) : i32 unsafe {
    var d = dir;
    if d == "" { d = tempDir(); }
    var tries = 0;
    while tries < 10000 {
        let p = tempName(d, pattern);
        let fd = c_open(p.cstr(), i32(ostat.O_RDWR | ostat.O_CREAT | ostat.O_EXCL | ostat.O_CLOEXEC), i32(384));
        if fd >= 0 {
            name = p;
            return fd;
        }
        let e = errno();
        if e == EINTR { continue; }
        if e != EEXIST {
            err = "open {p}: {errText()}";
            return -1;
        }
        tries += 1;
    }
    err = "createtemp {fpath.join(d, pattern)}*: file exists";
    -1
}

// writeTemp writes data to a new temporary file in dir (CreateTemp,
// Write, Sync, Close, Chmod perm), removing it again on failure. It
// returns "" or the error; name gets the file's name.
fn writeTemp(view str dir, view str pattern, view str data, int perm, ref str name) : str unsafe {
    var err = "";
    let fd = createTemp(dir, pattern, ref name, ref err);
    if fd < 0 { return err; }
    err = writeFd(fd, name, data);
    if err == "" && c_fsync(fd) != 0 { err = "sync {name}: {errText()}"; }
    let cerr = closeFd(fd, name);
    if err == "" { err = cerr; }
    if err == "" { err = chmod(name, perm); }
    if err != "" {
        remove(name);
        return err;
    }
    ""
}

// appendFile appends text to p, creating it (mode perm) if missing.
fn appendFile(view str p, view str text, int perm) : str unsafe {
    var err = "";
    let fd = openFd(p, ostat.O_WRONLY | ostat.O_APPEND | ostat.O_CREAT, perm, ref err);
    if fd < 0 { return err; }
    err = writeFd(fd, p, text);
    let cerr = closeFd(fd, p);
    if err == "" { err = cerr; }
    err
}

// writeFileTrunc is os.OpenFile(p, O_WRONLY|O_CREATE|O_TRUNC, perm) and a
// write of data.
fn writeFileTrunc(view str p, view str data, int perm) : str unsafe {
    var err = "";
    let fd = openFd(p, ostat.O_WRONLY | ostat.O_CREAT | ostat.O_TRUNC, perm, ref err);
    if fd < 0 { return err; }
    err = writeFd(fd, p, data);
    let cerr = closeFd(fd, p);
    if err == "" { err = cerr; }
    err
}

fn chmod(view str p, int perm) : str unsafe {
    if c_chmod(p.cstr(), i32(perm)) != 0 { return "chmod {p}: {errText()}"; }
    ""
}

fn rename(view str a, view str b) : str unsafe {
    if c_rename(a.cstr(), b.cstr()) != 0 { return "rename {a} {b}: {errText()}"; }
    ""
}

// remove is os.Remove: a file, or an empty directory.
fn remove(view str p) : str unsafe {
    if c_unlink(p.cstr()) == 0 { return ""; }
    let e1 = errno();
    let t1 = errText();
    if c_rmdir(p.cstr()) == 0 { return ""; }
    let e2 = errno();
    if e2 != ENOTDIR { return "remove {p}: {errText()}"; }
    core.errnoPtr()[0] = i32(e1);
    "remove {p}: {t1}"
}

fn mkdir(view str p, int perm) : str unsafe {
    if c_mkdir(p.cstr(), i32(perm)) != 0 { return "mkdir {p}: {errText()}"; }
    ""
}

// mkdirAll is os.MkdirAll.
fn mkdirAll(view str p, int perm) : str {
    var fi = newInfo();
    if stat(p, ref fi) == "" {
        if isDir(fi) { return ""; }
        return "mkdir {p}: not a directory";
    }
    // the parent, without trailing separators
    var i = p.len();
    while i > 0 && p.byteAt(i - 1) == 47 { i -= 1; }
    var j = i;
    while j > 0 && p.byteAt(j - 1) != 47 { j -= 1; }
    if j > 1 {
        let err = mkdirAll(p.sub(0, j - 1), perm);
        if err != "" { return err; }
    }
    let err = mkdir(p, perm);
    if err != "" {
        var d = newInfo();
        if lstat(p, ref d) == "" && isDir(d) { return ""; }
        return err;
    }
    ""
}

// mkdirTemp is os.MkdirTemp(dir, pattern).
fn mkdirTemp(view str dir, view str pattern, ref str name) : str unsafe {
    var d = dir;
    if d == "" { d = tempDir(); }
    var tries = 0;
    while tries < 10000 {
        let p = tempName(d, pattern);
        if c_mkdir(p.cstr(), i32(448)) == 0 {
            name = p;
            return "";
        }
        if errno() != EEXIST { return "mkdirtemp {fpath.join(d, pattern)}*: {errText()}"; }
        tries += 1;
    }
    "mkdirtemp {fpath.join(d, pattern)}*: file exists"
}

// readDir lists a directory's names, sorted (os.ReadDir).
fn readDir(view str p, ref List<str> names) : str {
    match fs.listDir(p) {
        Ok(ns) => {
            names = ns;
            ""
        },
        Err(e) => match e {
            NotFound(x) => "open {p}: no such file or directory",
            PermissionDenied(x) => "open {p}: permission denied",
            Exists(x) => "open {p}: file exists",
            Other(m) => "open {m}",
        },
    }
}

// removeAll is os.RemoveAll.
fn removeAll(view str p) : str {
    var fi = newInfo();
    if lstat(p, ref fi) != "" { return ""; }
    if isDir(fi) {
        var names = List<str>();
        readDir(p, ref names);
        for n in names { removeAll(fpath.join(p, n)); }
    }
    let err = remove(p);
    if err != "" && !isNotExist(err) { return err; }
    ""
}

// lookPath is exec.LookPath.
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

// exitText is how Go's exec reports a process that failed.
fn exitText(view process.ExitStatus st) : str {
    let sig = st.signal;
    if sig != null { return "signal: {signalName(sig)}"; }
    "exit status {st.code ?? -1}"
}

fn signalName(int s) : str {
    match s {
        1 => "hangup",
        2 => "interrupt",
        3 => "quit",
        6 => "aborted",
        9 => "killed",
        11 => "segmentation fault",
        13 => "broken pipe",
        15 => "terminated",
        _ => "signal {s}",
    }
}

fn procErrText(view process.ProcessError e, view str prog) : str {
    match e {
        NotFound(p) => "fork/exec {prog}: no such file or directory",
        PermissionDenied(p) => "fork/exec {prog}: permission denied",
        InvalidInput(r) => r,
        NotPiped(s) => "{s} is not piped",
        Io(m) => m,
    }
}

// runCombined is exec.Command(argv...).CombinedOutput(): out gets stdout
// and then stderr.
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

// runToStdout runs argv with this process's stdin and stdout, its
// stderr also going to stdout (Go's c.Stdout, c.Stderr = os.Stdout,
// os.Stdout; the child's stderr is copied once it closes), and waits.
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

// isSymlink reports whether p is a symbolic link (os.Lstat's ModeSymlink).
fn isSymlink(view str p) : bool {
    var fi = newInfo();
    if lstat(p, ref fi) != "" { return false; }
    (fi.mode & 61440) == 40960
}
