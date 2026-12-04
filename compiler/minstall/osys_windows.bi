// osys on Windows: the parts of Go's os, os/exec and path/filepath
// (EvalSymlinks) packages that install uses, through kernel32's wide
// (UTF-16) calls, with Go's error texts ("open C:\x: The system cannot
// find the file specified."). An error is a str, "" for none.

import minstall.fpath;
import std.os;
import std.os.process;
import std.io.fs;
import std.crypto;

@link("kernel32") extern c fn CreateFileW(*u16 name, u32 access, u32 share, *u8 attrs, u32 disposition, u32 flags, int template) : int;
@link("kernel32") extern c fn ReadFile(int h, *u8 buf, u32 n, *u32 got, *u8 overlapped) : i32;
@link("kernel32") extern c fn WriteFile(int h, *u8 buf, u32 n, *u32 put, *u8 overlapped) : i32;
@link("kernel32") extern c fn FlushFileBuffers(int h) : i32;
@link("kernel32") extern c fn SetFilePointerEx(int h, i64 dist, *i64 newPos, u32 method) : i32;
@link("kernel32") extern c fn CloseHandle(int h) : i32;
@link("kernel32") extern c fn OpenProcess(u32 access, i32 inherit, u32 pid) : int;
@link("kernel32") extern c fn WaitForSingleObject(int h, u32 ms) : u32;
@link("kernel32") extern c fn GetLastError() : u32;
@link("kernel32") extern c fn GetFileAttributesW(*u16 name) : u32;
@link("kernel32") extern c fn GetFileAttributesExW(*u16 name, i32 level, *u8 data) : i32;
@link("kernel32") extern c fn SetFileAttributesW(*u16 name, u32 attrs) : i32;
@link("kernel32") extern c fn GetFileInformationByHandle(int h, *u8 info) : i32;
@link("kernel32") extern c fn GetFinalPathNameByHandleW(int h, *u16 buf, u32 n, u32 flags) : u32;
@link("kernel32") extern c fn MoveFileExW(*u16 from, *u16 to, u32 flags) : i32;
@link("kernel32") extern c fn DeleteFileW(*u16 name) : i32;
@link("kernel32") extern c fn RemoveDirectoryW(*u16 name) : i32;
@link("kernel32") extern c fn CreateDirectoryW(*u16 name, *u8 attrs) : i32;
@link("kernel32") extern c fn GetCurrentDirectoryW(u32 n, *u16 buf) : u32;
@link("kernel32") extern c fn GetModuleFileNameW(int module, *u16 buf, u32 n) : u32;
@link("kernel32") extern c fn GetTempPathW(u32 n, *u16 buf) : u32;
@link("kernel32") extern c fn GetCurrentProcessId() : u32;
@link("kernel32") extern c fn FormatMessageW(u32 flags, *u8 src, u32 id, u32 lang, *u16 buf, u32 n, *u8 args) : u32;
@link("kernel32") extern c fn MultiByteToWideChar(u32 cp, u32 flags, *u8 src, i32 n, *u16 dst, i32 cap) : i32;
@link("kernel32") extern c fn WideCharToMultiByte(u32 cp, u32 flags, *u16 src, i32 n, *u8 dst, i32 cap, *u8 deflt, *i32 used) : i32;

const CP_UTF8 = 65001;
const GENERIC_READ = 2147483648;
const GENERIC_WRITE = 1073741824;
const FILE_SHARE_ALL = 7;
const CREATE_NEW = 1;
const CREATE_ALWAYS = 2;
const OPEN_EXISTING = 3;
const OPEN_ALWAYS = 4;
const FILE_ATTRIBUTE_READONLY = 1;
const FILE_ATTRIBUTE_DIRECTORY = 16;
const FILE_ATTRIBUTE_NORMAL = 128;
const FILE_FLAG_BACKUP_SEMANTICS = 33554432;
const FILE_FLAG_OPEN_REPARSE_POINT = 2097152;
const INVALID_ATTRS = 4294967295;
const ERROR_FILE_NOT_FOUND = 2;
const ERROR_PATH_NOT_FOUND = 3;
const ERROR_FILE_EXISTS = 80;
const ERROR_ALREADY_EXISTS = 183;

// FileInfo is what stat reports: a Go-style mode (permission bits and
// the directory bit), and the volume and file index os.SameFile compares.
struct FileInfo {
    int mode;
    u64 ino;
    int dev;
    int size;
}

fn newInfo() : FileInfo { FileInfo { mode: 0, ino: 0, dev: 0, size: 0 } }

fn isWindows() : bool { true }

fn hostOS() : str { "windows" }

// hostArch is runtime.GOARCH: bic is an x86-64 program on Windows.
fn hostArch() : str { "amd64" }

fn getenv(str name) : str { os.env(name) ?? "" }

fn pid() : int { int(GetCurrentProcessId()) }

// pidAlive reports whether a process with this id is still running
// (OpenProcess with SYNCHRONIZE, then a zero wait: 258 is WAIT_TIMEOUT).
// Access denied means it exists under another user.
fn pidAlive(int p) : bool unsafe {
    if p <= 0 { return false; }
    let h = OpenProcess(u32(1048576), 0, u32.wrap(p));
    if h == 0 { return GetLastError() == u32(5); }
    let r = WaitForSingleObject(h, u32(0));
    CloseHandle(h);
    r == u32(258)
}

fn wide(view str s) : *u16 unsafe {
    let n = s.len();
    let k = n == 0 ? 0 : int(MultiByteToWideChar(CP_UTF8, 0, s.cstr(), i32.wrap(n), mem.null<u16>(), 0));
    let w = mem.alloc<u16>(k + 1);
    if k > 0 { MultiByteToWideChar(CP_UTF8, 0, s.cstr(), i32.wrap(n), w, i32.wrap(k)); }
    w[k] = 0;
    w
}

fn narrow(*u16 w, int n) : str unsafe {
    if n == 0 { return ""; }
    let k = int(WideCharToMultiByte(CP_UTF8, 0, w, i32.wrap(n), mem.null<u8>(), 0, mem.null<u8>(), mem.null<i32>()));
    let tmp = mem.alloc<u8>(k + 1);
    WideCharToMultiByte(CP_UTF8, 0, w, i32.wrap(n), tmp, i32.wrap(k), mem.null<u8>(), mem.null<i32>());
    let s = core.strFromBytes(tmp, k);
    mem.free(tmp);
    s
}

// errnoText is syscall.Errno.Error(): the system's message for code.
fn errnoText(int code) : str unsafe {
    let buf = mem.alloc<u16>(300);
    // FROM_SYSTEM | IGNORE_INSERTS | ARGUMENT_ARRAY, in US English
    var n = int(FormatMessageW(u32(12800), mem.null<u8>(), u32.wrap(code), u32(1033), buf, u32(300), mem.null<u8>()));
    if n == 0 {
        n = int(FormatMessageW(u32(12800), mem.null<u8>(), u32.wrap(code), u32(0), buf, u32(300), mem.null<u8>()));
    }
    if n == 0 {
        mem.free(buf);
        return "winapi error #{code}";
    }
    while n > 0 && (buf[n - 1] == 10 || buf[n - 1] == 13) { n -= 1; }
    let s = narrow(buf, n);
    mem.free(buf);
    s
}

fn lastError() : int unsafe { int(GetLastError()) }

fn errText() : str { errnoText(lastError()) }

// isNotExist is os.IsNotExist for an error text from this module.
fn isNotExist(view str err) : bool {
    err.endsWith(errnoText(ERROR_FILE_NOT_FOUND)) || err.endsWith(errnoText(ERROR_PATH_NOT_FOUND))
}

fn isDir(view FileInfo fi) : bool { (fi.mode & 61440) == 16384 }

fn isRegular(view FileInfo fi) : bool { (fi.mode & 61440) == 32768 }

fn perm(view FileInfo fi) : int { fi.mode & 511 }

fn sameFile(view FileInfo a, view FileInfo b) : bool { a.dev >= 0 && a.dev == b.dev && a.ino == b.ino }

fn le32(*u8 p, int off) : int unsafe { int(mem.cast<u32>(mem.offset(p, off))[0]) }

fn statRaw(view str p, bool follow, ref FileInfo fi) : bool unsafe {
    let w = wide(p);
    var [6]u64 data;
    let d = mem.cast<u8>(mem.addr(data));
    if GetFileAttributesExW(w, 0, d) == 0 {
        mem.free(w);
        return false;
    }
    let attrs = le32(d, 0);
    var mode = 0;
    if (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0 {
        mode = 16384 | 511;
    } else {
        mode = 32768 | ((attrs & FILE_ATTRIBUTE_READONLY) != 0 ? 292 : 438);
    }
    let size = (le32(d, 28) << 32) | le32(d, 32);
    var dev = -1;
    var u64 ino = 0;
    var flags = FILE_FLAG_BACKUP_SEMANTICS;
    if !follow { flags = flags | FILE_FLAG_OPEN_REPARSE_POINT; }
    let h = CreateFileW(w, u32(0), u32(FILE_SHARE_ALL), mem.null<u8>(), u32(OPEN_EXISTING), u32(flags), 0);
    if h != -1 {
        var [7]u64 info;
        let ip = mem.cast<u8>(mem.addr(info));
        if GetFileInformationByHandle(h, ip) != 0 {
            dev = le32(ip, 28);
            ino = (u64.wrap(le32(ip, 44)) << 32) | u64.wrap(le32(ip, 48));
        }
        CloseHandle(h);
    }
    mem.free(w);
    fi = FileInfo { mode: mode, ino: ino, dev: dev, size: size };
    true
}

// stat is os.Stat; it returns "" or the error.
fn stat(view str p, ref FileInfo fi) : str {
    if !statRaw(p, true, ref fi) { return "GetFileAttributesEx {p}: {errText()}"; }
    ""
}

// lstat is os.Lstat.
fn lstat(view str p, ref FileInfo fi) : str {
    if !statRaw(p, false, ref fi) { return "GetFileAttributesEx {p}: {errText()}"; }
    ""
}

fn exists(view str p) : bool {
    var fi = newInfo();
    stat(p, ref fi) == ""
}

// homeDir is os.UserHomeDir.
fn homeDir(ref str err) : str {
    let h = getenv("USERPROFILE");
    if h == "" { err = "%userprofile% is not defined"; }
    h
}

// tempDir is os.TempDir: GetTempPath without its trailing separator.
fn tempDir() : str unsafe {
    let buf = mem.alloc<u16>(1024);
    var n = int(GetTempPathW(u32(1024), buf));
    if n > 3 && buf[n - 1] == 92 && buf[n - 2] != 58 { n -= 1; }
    let s = narrow(buf, n);
    mem.free(buf);
    s
}

// getwd is os.Getwd.
fn getwd(ref str err) : str unsafe {
    let buf = mem.alloc<u16>(32768);
    let n = int(GetCurrentDirectoryW(u32(32768), buf));
    if n == 0 {
        err = "getwd: {errText()}";
        mem.free(buf);
        return "";
    }
    let s = narrow(buf, n);
    mem.free(buf);
    s
}

// executable is os.Executable.
fn executable(ref str err) : str unsafe {
    let buf = mem.alloc<u16>(32768);
    let n = int(GetModuleFileNameW(0, buf, u32(32768)));
    if n == 0 {
        err = "GetModuleFileName: {errText()}";
        mem.free(buf);
        return "";
    }
    let s = narrow(buf, n);
    mem.free(buf);
    s
}

// evalSymlinks is filepath.EvalSymlinks for an existing path (the final
// path of the file it names); ok is false when it fails.
fn evalSymlinks(view str p, ref bool ok) : str unsafe {
    ok = false;
    let w = wide(p);
    let h = CreateFileW(w, u32(0), u32(FILE_SHARE_ALL), mem.null<u8>(), u32(OPEN_EXISTING), u32(FILE_FLAG_BACKUP_SEMANTICS), 0);
    mem.free(w);
    if h == -1 { return ""; }
    let buf = mem.alloc<u16>(32768);
    let n = int(GetFinalPathNameByHandleW(h, buf, u32(32768), u32(0)));
    CloseHandle(h);
    if n == 0 || n >= 32768 {
        mem.free(buf);
        return "";
    }
    var s = narrow(buf, n);
    mem.free(buf);
    if s.startsWith("\\\\?\\UNC\\") {
        s = "\\\\{s.sub(8, s.len())}";
    } else if s.startsWith("\\\\?\\") {
        s = s.sub(4, s.len());
    }
    ok = true;
    s
}

fn openHandle(view str p, int access, int disposition, ref str err) : int unsafe {
    let w = wide(p);
    let h = CreateFileW(w, u32.wrap(access), u32(FILE_SHARE_ALL), mem.null<u8>(), u32.wrap(disposition), u32(FILE_ATTRIBUTE_NORMAL), 0);
    mem.free(w);
    if h == -1 { err = "open {p}: {errText()}"; }
    h
}

fn writeHandle(int h, view str p, view str data) : str unsafe {
    var off = 0;
    let n = data.len();
    let b = data.cstr();
    while off < n {
        var u32 put = 0;
        let chunk = n - off < 1073741824 ? n - off : 1073741824;
        if WriteFile(h, mem.offset(b, off), u32.wrap(chunk), mem.addr(put), mem.null<u8>()) == 0 { return "write {p}: {errText()}"; }
        off += int(put);
    }
    ""
}

fn closeHandle(int h, view str p) : str unsafe {
    if CloseHandle(h) == 0 { return "close {p}: {errText()}"; }
    ""
}

// readFile is os.ReadFile.
fn readFile(view str p, ref str err) : str unsafe {
    let h = openHandle(p, GENERIC_READ, OPEN_EXISTING, ref err);
    if h == -1 { return ""; }
    var b = StrBuf.new();
    let chunk = mem.alloc<u8>(65536);
    loop {
        var u32 got = 0;
        if ReadFile(h, chunk, u32(65536), mem.addr(got), mem.null<u8>()) == 0 {
            err = "read {p}: {errText()}";
            break;
        }
        if got == 0 { break; }
        ref b.writeBytes(chunk, int(got));
    }
    mem.free(chunk);
    CloseHandle(h);
    if err != "" { return ""; }
    b.str()
}

// tempName is a name CreateTemp would try: pattern plus a random number.
fn tempName(view str dir, view str pattern) : str {
    let r = crypto.randomU64().or(u64(core.unixNanos()));
    let n = int(r & u64(4294967295));
    fpath.join(dir, "{pattern}{n}")
}

// writeTemp writes data to a new temporary file in dir (CreateTemp,
// Write, Sync, Close, Chmod perm), removing it again on failure. It
// returns "" or the error; name gets the file's name.
fn writeTemp(view str dir, view str pattern, view str data, int perm, ref str name) : str unsafe {
    var d = dir;
    if d == "" { d = tempDir(); }
    var h = -1;
    var tries = 0;
    while tries < 10000 {
        let p = tempName(d, pattern);
        var err = "";
        h = openHandle(p, GENERIC_READ | GENERIC_WRITE, CREATE_NEW, ref err);
        if h != -1 {
            name = p;
            break;
        }
        let e = lastError();
        if e != ERROR_FILE_EXISTS && e != ERROR_ALREADY_EXISTS { return err; }
        tries += 1;
    }
    if h == -1 { return "createtemp {fpath.join(d, pattern)}*: {errnoText(ERROR_FILE_EXISTS)}"; }
    var err = writeHandle(h, name, data);
    if err == "" && FlushFileBuffers(h) == 0 { err = "sync {name}: {errText()}"; }
    let cerr = closeHandle(h, name);
    if err == "" { err = cerr; }
    if err == "" { err = chmod(name, perm); }
    if err != "" {
        remove(name);
        return err;
    }
    ""
}

// appendFile appends text to p, creating it if missing.
fn appendFile(view str p, view str text, int perm) : str unsafe {
    var err = "";
    let h = openHandle(p, GENERIC_WRITE, OPEN_ALWAYS, ref err);
    if h == -1 { return err; }
    var i64 pos = 0;
    SetFilePointerEx(h, 0, mem.addr(pos), u32(2));
    err = writeHandle(h, p, text);
    let cerr = closeHandle(h, p);
    if err == "" { err = cerr; }
    err
}

// writeFileTrunc is os.OpenFile(p, O_WRONLY|O_CREATE|O_TRUNC, perm) and a
// write of data.
fn writeFileTrunc(view str p, view str data, int perm) : str unsafe {
    var err = "";
    let h = openHandle(p, GENERIC_WRITE, CREATE_ALWAYS, ref err);
    if h == -1 { return err; }
    err = writeHandle(h, p, data);
    let cerr = closeHandle(h, p);
    if err == "" { err = cerr; }
    err
}

// chmod is os.Chmod on Windows: only the owner-write bit means anything
// (the read-only attribute).
fn chmod(view str p, int perm) : str unsafe {
    let w = wide(p);
    let a = GetFileAttributesW(w);
    if int(a) == INVALID_ATTRS {
        mem.free(w);
        return "chmod {p}: {errText()}";
    }
    var na = int(a);
    if (perm & 128) == 0 {
        na = na | FILE_ATTRIBUTE_READONLY;
    } else {
        na = na & ~FILE_ATTRIBUTE_READONLY;
    }
    if na != int(a) && SetFileAttributesW(w, u32.wrap(na)) == 0 {
        mem.free(w);
        return "chmod {p}: {errText()}";
    }
    mem.free(w);
    ""
}

// rename is os.Rename: MoveFileEx, replacing the target.
fn rename(view str a, view str b) : str unsafe {
    let wa = wide(a);
    let wb = wide(b);
    let ok = MoveFileExW(wa, wb, u32(1)) != 0;
    mem.free(wa);
    mem.free(wb);
    if !ok { return "rename {a} {b}: {errText()}"; }
    ""
}

// remove is os.Remove: a file, or an empty directory.
fn remove(view str p) : str unsafe {
    let w = wide(p);
    if DeleteFileW(w) != 0 {
        mem.free(w);
        return "";
    }
    var e = lastError();
    if RemoveDirectoryW(w) != 0 {
        mem.free(w);
        return "";
    }
    let e1 = lastError();
    if e1 != e {
        let a = GetFileAttributesW(w);
        if int(a) == INVALID_ATTRS {
            e = lastError();
        } else if (int(a) & FILE_ATTRIBUTE_DIRECTORY) != 0 {
            e = e1;
        } else if (int(a) & FILE_ATTRIBUTE_READONLY) != 0 {
            if SetFileAttributesW(w, u32.wrap(int(a) & ~FILE_ATTRIBUTE_READONLY)) != 0 {
                if DeleteFileW(w) != 0 {
                    mem.free(w);
                    return "";
                }
                e = lastError();
            }
        }
    }
    mem.free(w);
    "remove {p}: {errnoText(e)}"
}

fn mkdir(view str p, int perm) : str unsafe {
    let w = wide(p);
    let ok = CreateDirectoryW(w, mem.null<u8>()) != 0;
    mem.free(w);
    if !ok { return "mkdir {p}: {errText()}"; }
    ""
}

// mkdirAll is os.MkdirAll.
fn mkdirAll(view str p, int perm) : str {
    var fi = newInfo();
    if stat(p, ref fi) == "" {
        if isDir(fi) { return ""; }
        return "mkdir {p}: {errnoText(267)}";
    }
    var i = p.len() - 1;
    while i >= 0 && fpath.isSep(p.byteAt(i)) { i -= 1; }
    while i >= 0 && !fpath.isSep(p.byteAt(i)) { i -= 1; }
    if i < 0 { i = 0; }
    let parent = p.sub(0, i);
    if parent.len() > fpath.volumeName(p).len() {
        let err = mkdirAll(parent, perm);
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
        let w = wide(p);
        let ok = CreateDirectoryW(w, mem.null<u8>()) != 0;
        mem.free(w);
        if ok {
            name = p;
            return "";
        }
        if lastError() != ERROR_ALREADY_EXISTS { return "mkdirtemp {fpath.join(d, pattern)}*: {errText()}"; }
        tries += 1;
    }
    "mkdirtemp {fpath.join(d, pattern)}*: {errnoText(ERROR_ALREADY_EXISTS)}"
}

// readDir lists a directory's names, sorted (os.ReadDir).
fn readDir(view str p, ref List<str> names) : str {
    match fs.listDir(p) {
        Ok(ns) => {
            names = ns;
            ""
        },
        Err(e) => match e {
            NotFound(x) => "open {p}: {errnoText(ERROR_PATH_NOT_FOUND)}",
            PermissionDenied(x) => "open {p}: {errnoText(5)}",
            Exists(x) => "open {p}: {errnoText(ERROR_ALREADY_EXISTS)}",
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

// lookPath is exec.LookPath: PATH, with the extensions in PATHEXT.
fn lookPath(view str file, ref str err) : str {
    var exts = List<str>();
    let pe = getenv("PATHEXT");
    if pe == "" {
        ref exts.push(".com");
        ref exts.push(".exe");
        ref exts.push(".bat");
        ref exts.push(".cmd");
    } else {
        for e in pe.toLower().split(";") {
            if e != "" { ref exts.push(e.startsWith(".") ? e : ".{e}"); }
        }
    }
    var dirs = List<str>();
    if file.find("/") != null || file.find("\\") != null || file.find(":") != null {
        ref dirs.push("");
    } else {
        ref dirs.push(".");
        for d in getenv("PATH").split(";") {
            if d != "" { ref dirs.push(d); }
        }
    }
    for d in dirs {
        let p = d == "" ? "{file}" : fpath.join(d, file);
        if isFile(p) && hasExt(p, exts) { return p; }
        for e in exts {
            if isFile("{p}{e}") { return "{p}{e}"; }
        }
    }
    err = "exec: \"{file}\": executable file not found in %PATH%";
    ""
}

fn isFile(view str p) : bool {
    var fi = newInfo();
    stat(p, ref fi) == "" && !isDir(fi)
}

fn hasExt(view str p, view List<str> exts) : bool {
    let l = p.toLower();
    for e in exts {
        if l.endsWith(e) { return true; }
    }
    false
}

// exitText is how Go's exec reports a process that failed.
fn exitText(view process.ExitStatus st) : str { "exit status {st.code ?? -1}" }

fn procErrText(view process.ProcessError e, view str prog) : str {
    match e {
        NotFound(p) => "exec: \"{prog}\": file does not exist",
        PermissionDenied(p) => "fork/exec {prog}: Access is denied.",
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

// isExecutable reports whether p is a file, not a directory (exec.LookPath
// on Windows decides by the name's extension, which callers give).
fn isExecutable(view str p) : bool {
    var fi = newInfo();
    if stat(p, ref fi) != "" { return false; }
    !isDir(fi)
}
