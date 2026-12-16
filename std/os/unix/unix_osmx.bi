// unix on OSMX: the same API as unix_unix.bi, so programs
// written for Linux and macOS build for --target osmx, over OSMX's own
// services rather than a C library.
//
// OSMX has no signals, users or process groups as Unix has them:
//   - kill ends a process (PROC_KILL) for SIGKILL, SIGTERM, SIGINT, SIGHUP
//     and SIGQUIT; signal 0 checks that it exists; any other signal is
//     EINVAL. A process group is its leader's pid (killpg kills that one).
//   - every program runs as root (uid and gid 0): userById(0) and
//     userByName("root") are root, home /root, shell /bin/osh.
//   - getrlimit says unlimited, setrlimit accepts what it is given.
//   - statvfs asks init (VFS_STATFS), loadavg reads /proc/loadavg; on an
//     OSMX older than either they fail with ENOSYS. ioctl fails with ENOSYS.
import std.os;
import std.io.fs;
import std.os.osmx;

@cname("__bi_cpu_syscall") unsafe extern c fn osmUnixSyscall(*u64 regs);

const OSM_SYS_CALL = 2;
const OSM_SLOT_PROC = 2;
const OSM_SLOT_VFS = 5;
const OSM_PROC_GETPID = 5;
const OSM_PROC_LIST = 6;
const OSM_PROC_KILL = 7;
const OSM_PROC_MEMINFO = 12;
const OSM_PROC_UPTIME = 17;
const OSM_VFS_IOCTL = 16;
const OSM_VFS_STATFS = 44;
const OSM_TIOC_SET_NONBLOCK = 5;

// errno values: OSMX uses Linux's numbers
const EPERM = 1;
const ENOENT = 2;
const ESRCH = 3;
const EINTR = 4;
const EIO = 5;
const EBADF = 9;
const EAGAIN = 11;
const EACCES = 13;
const EBUSY = 16;
const EEXIST = 17;
const ENODEV = 19;
const EINVAL = 22;
const ERANGE = 34;
const ENOSYS = 38;

// signals, by Linux's numbers
const SIGHUP = 1;
const SIGINT = 2;
const SIGQUIT = 3;
const SIGKILL = 9;
const SIGUSR1 = 10;
const SIGUSR2 = 12;
const SIGPIPE = 13;
const SIGALRM = 14;
const SIGTERM = 15;
const SIGCHLD = 17;
const SIGCONT = 18;
const SIGSTOP = 19;
const SIGTSTP = 20;
const SIGWINCH = 28;

const F_SETFD = 2;
const F_GETFL = 3;
const F_SETFL = 4;
const FD_CLOEXEC = 1;
const O_RDWR = 2;
const O_NONBLOCK = 2048;
const O_CLOEXEC = 524288;
const POLLIN = 1;
const AF_INET = 2;
const SOCK_DGRAM = 2;

const IOC_NONE = 0;
const IOC_WRITE = 1;
const IOC_READ = 2;

// osmCall: one call to an OSMX service (slot), with up to 8 words; the
// reply's first word, or -ENOSYS when the call itself failed
fn osmCall(int slot, int label, view List<int> words, ref [8]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    let n = min(words.len(), 8);
    r[0] = u64.wrap(OSM_SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap((label << 16) | (n & 4095));
    for i in 0..n { r[3 + i] = u64.wrap(words[i]); }
    osmUnixSyscall(mem.addr(r[0]));
    let st = core.bitcast<int>(r[0]);
    for i in 0..8 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    if st != 0 { return -ENOSYS; }
    outMr[0]
}

// SysError is a failed system call: which call, and errno.
struct SysError {
    str call;
    int code;

    fn message(view self) : str {
        match self.code {
            EPERM => "operation not permitted",
            ENOENT => "no such file or directory",
            ESRCH => "no such process",
            EINTR => "interrupted",
            EIO => "input/output error",
            EBADF => "bad file descriptor",
            EAGAIN => "resource temporarily unavailable",
            EACCES => "permission denied",
            EBUSY => "device or resource busy",
            EEXIST => "file exists",
            ENODEV => "no such device",
            EINVAL => "invalid argument",
            ERANGE => "result out of range",
            ENOSYS => "not supported on OSMX",
            _ => "error {self.code}",
        }
    }

    fn isPermission(view self) : bool { self.code == EPERM || self.code == EACCES }

    fn isNotFound(view self) : bool { self.code == ENOENT || self.code == ENODEV }

    fn wouldBlock(view self) : bool { self.code == EAGAIN }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("{self.call}: {self.message()} (errno {self.code})"); }
}

fn errno() : int unsafe { int(core.errnoPtr()[0]) }

fn lastError(str call) : SysError { SysError { call: call, code: unsafe { errno() } } }

fn sysErr(str call, int code) : SysError { SysError { call: call, code: code } }

// ---------------------------------------------------------------- processes

fn pid() : int unsafe {
    var [8]int mr = [0; 8];
    let r = osmCall(OSM_SLOT_PROC, OSM_PROC_GETPID, List<int>(), ref mr);
    r < 0 ? 1 : r
}

fn ppid() : int unsafe {
    var [8]int mr = [0; 8];
    let r = osmCall(OSM_SLOT_PROC, OSM_PROC_GETPID, List<int>(), ref mr);
    r < 0 ? 0 : mr[1]
}

// sessions and process groups: each process is its own
fn setsid() : int ! SysError unsafe { pid() }

fn getsid(int pid = 0) : int ! SysError unsafe { pid == 0 ? selfPid() : pid }

fn setpgid(int pid, int pgid) : void ! SysError {}

fn getpgid(int pid = 0) : int ! SysError unsafe { pid == 0 ? selfPid() : pid }

fn selfPid() : int unsafe { pid() }

fn kill(int pid, int sig) : void ! SysError unsafe {
    if pid <= 0 { return sysErr("kill", EINVAL); }
    if sig == 0 {
        if !processExists(pid) { return sysErr("kill", ESRCH); }
        return;
    }
    if sig != SIGKILL && sig != SIGTERM && sig != SIGINT && sig != SIGHUP && sig != SIGQUIT {
        return sysErr("kill (signal {sig})", EINVAL);
    }
    var [8]int mr = [0; 8];
    let List<int> w = [pid];
    let r = osmCall(OSM_SLOT_PROC, OSM_PROC_KILL, w, ref mr);
    if r < 0 { return sysErr("kill", -r); }
}

fn killpg(int pgrp, int sig) : void ! SysError { kill(pgrp, sig) }

// processExists: whether pid is among the processes OSMX lists
fn processExists(int pid) : bool unsafe {
    if pid <= 0 { return false; }
    var i = 0;
    loop {
        var [8]int mr = [0; 8];
        let List<int> w = [i];
        let p = osmCall(OSM_SLOT_PROC, OSM_PROC_LIST, w, ref mr);
        if p <= 0 { return false; }
        if p == pid { return true; }
        i += 1;
        if i > 65536 { return false; }
    }
}

// ---------------------------------------------------------------- users

fn uid() : int { 0 }
fn euid() : int { 0 }
fn gid() : int { 0 }
fn egid() : int { 0 }

fn setuid(int uid) : void ! SysError { if uid != 0 { return sysErr("setuid", EPERM); } }

fn setgid(int gid) : void ! SysError { if gid != 0 { return sysErr("setgid", EPERM); } }

struct User {
    str name;
    int uid;
    int gid;
    str gecos;
    str home;
    str shell;
}

fn root() : User { User { name: "root", uid: 0, gid: 0, gecos: "root", home: "/root", shell: "/bin/osh" } }

fn userById(int uid) : User? { uid == 0 ? root() : null }

fn userByName(str name) : User? { name == "root" ? root() : null }

fn userName(int uid) : str? {
    let u = userById(uid);
    if u == null { return null; }
    u.name
}

// ---------------------------------------------------------------- uname

struct Uname {
    str sysname;
    str nodename;
    str release;
    str version;
    str machine;
}

fn uname() : Uname ! SysError {
    let release = fs.readText("/etc/osmx/version").or(fs.readText("/etc/osmium/version").or("1.0.0")).trim();
    Uname { sysname: "OSMX", nodename: os.hostname(), release: release, version: release, machine: os.ARCH }
}

// ---------------------------------------------------------------- resource limits

enum Resource {
    Cpu,
    FileSize,
    Data,
    Stack,
    Core,
    AddressSpace,
    Memlock,
    Nproc,
    Nofile,
}

struct Limit {
    int? soft;
    int? hard;
}

fn getrlimit(Resource r) : Limit ! SysError { Limit { soft: null, hard: null } }

fn setrlimit(Resource r, Limit l) : void ! SysError {}

fn raiseNofileLimit() : int ! SysError { 1048576 }

// ---------------------------------------------------------------- file systems

struct FsStats {
    int total;
    int free;
    int available;
    int blockSize;
    int files;
    int filesFree;
}

// statvfs: VFS_STATFS with the path (word 0 -1): 0, block size, blocks,
// free, available, files, files free
fn statvfs(str path) : FsStats ! SysError unsafe {
    var [8]int w = [0; 8];
    w[0] = -1;
    let len = osmx.putBytes(path.cstr(), path.len());
    var [8]int mr = [0; 8];
    let r = osmx.call(OSM_SLOT_VFS, OSM_VFS_STATFS, w, len, ref mr);
    if r < 0 { return sysErr("statvfs {path}", -r); }
    let bs = mr[1];
    FsStats { total: mr[2] * bs, free: mr[3] * bs, available: mr[4] * bs, blockSize: bs, files: mr[5], filesFree: mr[6] }
}

// ---------------------------------------------------------------- load

struct SysInfo {
    int uptime;
    f64 load1;
    f64 load5;
    f64 load15;
    int totalRam;
    int freeRam;
    int sharedRam;
    int bufferRam;
    int totalSwap;
    int freeSwap;
    int procs;
}

fn sysinfo() : SysInfo ! SysError unsafe {
    var procs = 0;
    loop {
        var [8]int mr = [0; 8];
        let List<int> w = [procs];
        if osmCall(OSM_SLOT_PROC, OSM_PROC_LIST, w, ref mr) <= 0 { break; }
        procs += 1;
        if procs > 65536 { break; }
    }
    var [8]int mm = [0; 8];
    let List<int> none = [];
    let mok = osmCall(OSM_SLOT_PROC, OSM_PROC_MEMINFO, none, ref mm) >= 0;
    SysInfo {
        uptime: uptime()?, load1: 0.0, load5: 0.0, load15: 0.0,
        totalRam: mok ? mm[1] : 0, freeRam: mok ? mm[2] : 0, sharedRam: 0, bufferRam: 0,
        totalSwap: 0, freeSwap: 0, procs: procs,
    }
}

// loadavg: /proc/loadavg's first three fields
fn loadavg() : (f64, f64, f64) ! SysError {
    let text = fs.readText("/proc/loadavg").or("");
    let f = text.trim().split(" ");
    if f.len() < 3 { return sysErr("getloadavg", ENOSYS); }
    var [3]f64 l = [f64(0.0); 3];
    for i in 0..3 {
        match f[i].parseFloat() {
            Ok(v) => { l[i] = v; },
            Err(_) => { return sysErr("getloadavg", EIO); },
        }
    }
    (l[0], l[1], l[2])
}

fn uptime() : int ! SysError unsafe {
    var [8]int mr = [0; 8];
    let r = osmCall(OSM_SLOT_PROC, OSM_PROC_UPTIME, List<int>(), ref mr);
    if r < 0 { return sysErr("uptime", -r); }
    mr[1] / 1000000000
}

// ---------------------------------------------------------------- descriptors

fn setNonBlocking(i32 fd, bool on) : void ! SysError unsafe {
    var [8]int mr = [0; 8];
    let List<int> w = [int(fd), OSM_TIOC_SET_NONBLOCK, on ? 1 : 0];
    let r = osmCall(OSM_SLOT_VFS, OSM_VFS_IOCTL, w, ref mr);
    if r < 0 { return sysErr("setNonBlocking", -r); }
}

// every OSMX descriptor is private to its process unless passed on: there
// is nothing to mark
fn setCloseOnExec(i32 fd) : void ! SysError {}

fn waitReadable(i32 fd, int timeoutMs = -1) : bool ! SysError { sysErr("poll", ENOSYS) }

fn readRetry(i32 fd, *u8 p, int n) : int unsafe { core.read(fd, p, n) }

fn fillList(ref List<u8> buf, *u8 p, int n, int cap) unsafe {
    mem.write(mem.addr(buf), 0, List<u8>.fromRaw(p, n, cap));
}

fn spareBytes(ref List<u8> buf, int n) : *u8 unsafe {
    ref buf.clear();
    ref buf.reserve(n);
    buf.asSlice().data()
}

// ---------------------------------------------------------------- ioctl

unsafe fn ioctl(i32 fd, u64 request, *u8 arg) : int ! SysError { sysErr("ioctl({request:hex})", ENOSYS) }

unsafe fn ioctlInt(i32 fd, u64 request, int value) : int ! SysError { sysErr("ioctl({request:hex})", ENOSYS) }

fn ioctlWith<T>(i32 fd, u64 request, ref T arg) : int ! SysError { sysErr("ioctl({request:hex})", ENOSYS) }

fn ioc(int dir, int group, int nr, int size) : u64 {
    u64(((dir & 3) << 30) | ((size & 16383) << 16) | ((group & 255) << 8) | (nr & 255))
}

fn iocDir(u64 request) : int { int((request >> 30) & 3) }
fn iocSize(u64 request) : int { int((request >> 16) & 16383) }

fn io(int group, int nr) : u64 { ioc(IOC_NONE, group, nr, 0) }
fn ior(int group, int nr, int size) : u64 { ioc(IOC_READ, group, nr, size) }
fn iow(int group, int nr, int size) : u64 { ioc(IOC_WRITE, group, nr, size) }
fn iowr(int group, int nr, int size) : u64 { ioc(IOC_READ | IOC_WRITE, group, nr, size) }

// ---------------------------------------------------------------- addresses

fn parseIpv4(view str s) : u32 ! SysError {
    var u32 v = 0;
    var part = 0;
    var digits = 0;
    var parts = 0;
    var i = 0;
    while i <= s.len() {
        let c = i < s.len() ? int(s.byteAt(i)) : 46;
        if c >= 48 && c <= 57 {
            if digits > 0 && part == 0 { return sysErr("bad IPv4 address \"{s}\"", EINVAL); }
            part = part * 10 + (c - 48);
            digits += 1;
            if part > 255 { return sysErr("bad IPv4 address \"{s}\"", EINVAL); }
        } else if c == 46 {
            if digits == 0 || parts == 4 { return sysErr("bad IPv4 address \"{s}\"", EINVAL); }
            v = (v << 8) | u32(part);
            parts += 1;
            part = 0;
            digits = 0;
        } else {
            return sysErr("bad IPv4 address \"{s}\"", EINVAL);
        }
        i += 1;
    }
    if parts != 4 { return sysErr("bad IPv4 address \"{s}\"", EINVAL); }
    v
}

fn prefixMask(int prefix) : u32 {
    if prefix <= 0 { return 0; }
    if prefix >= 32 { return u32(4294967295); }
    u32.wrap((4294967295 << (32 - prefix)) & 4294967295)
}
