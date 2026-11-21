// unix: the Linux and macOS system calls std.os leaves out, as typed
// wrappers: ioctl and its request codes, sessions and process groups,
// signals, users, resource limits, uname, file system space and system
// load. TUN devices are in tun_*.bi and file watching in watch_*.bi.
// Struct layouts and numbers that differ between the two systems are in
// unix_linux.bi and unix_darwin.bi.
//
//   let n = unix.raiseNofileLimit()?;       // servers: as many sockets as allowed
//   let st = unix.statvfs("/")?;
//   print("{st.available} of {st.total} bytes free");
//
// A failed call is a SysError: the call's name and errno. Descriptors
// (Tun.fd, Watcher.fd, Inotify.fd) are ordinary file descriptors that
// poll(2) can wait on, and so std.io.poll where the program has it;
// setNonBlocking switches them to non-blocking reads.

@cname("strerror") extern c fn c_strerror(i32 e) : *u8;
@cname("getpid") extern c fn c_getpid() : i32;
@cname("getppid") extern c fn c_getppid() : i32;
@cname("setsid") extern c fn c_setsid() : i32;
@cname("getsid") extern c fn c_getsid(i32 pid) : i32;
@cname("setpgid") extern c fn c_setpgid(i32 pid, i32 pgid) : i32;
@cname("getpgid") extern c fn c_getpgid(i32 pid) : i32;
@cname("kill") extern c fn c_kill(i32 pid, i32 sig) : i32;
@cname("killpg") extern c fn c_killpg(i32 pgrp, i32 sig) : i32;
@cname("getuid") extern c fn c_getuid() : u32;
@cname("geteuid") extern c fn c_geteuid() : u32;
@cname("getgid") extern c fn c_getgid() : u32;
@cname("getegid") extern c fn c_getegid() : u32;
@cname("setuid") extern c fn c_setuid(u32 uid) : i32;
@cname("setgid") extern c fn c_setgid(u32 gid) : i32;
@cname("getpwuid_r") extern c fn c_getpwuid_r(u32 uid, *u8 pwd, *u8 buf, int size, **u8 result) : i32;
@cname("getpwnam_r") extern c fn c_getpwnam_r(*u8 name, *u8 pwd, *u8 buf, int size, **u8 result) : i32;
@cname("uname") extern c fn c_uname(*u8 buf) : i32;
@cname("getrlimit") extern c fn c_getrlimit(i32 resource, *u64 rl) : i32;
@cname("setrlimit") extern c fn c_setrlimit(i32 resource, *u64 rl) : i32;
@cname("getloadavg") extern c fn c_getloadavg(*f64 loads, i32 n) : i32;
@cname("ioctl") extern c fn c_ioctl(i32 fd, u64 request, ...) : i32;
@cname("fcntl") extern c fn c_fcntl(i32 fd, i32 cmd, ...) : i32;
@cname("open") extern c fn c_open(*u8 path, i32 flags, ...) : i32;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("read") extern c fn c_read(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn c_write(i32 fd, *u8 buf, int n) : int;
@cname("readv") extern c fn c_readv(i32 fd, *u8 iov, i32 n) : int;
@cname("writev") extern c fn c_writev(i32 fd, *u8 iov, i32 n) : int;
@cname("poll") extern c fn c_poll(*u8 fds, u64 n, i32 timeout) : i32;
@cname("socket") extern c fn c_socket(i32 domain, i32 kind, i32 proto) : i32;

// errno values that Linux and macOS share; EAGAIN differs (unix_linux.bi,
// unix_darwin.bi).
const EPERM = 1;
const ENOENT = 2;
const ESRCH = 3;
const EINTR = 4;
const EIO = 5;
const EBADF = 9;
const EACCES = 13;
const EBUSY = 16;
const EEXIST = 17;
const ENODEV = 19;
const EINVAL = 22;
const ERANGE = 34;

// Signals with the same number on both systems; SIGUSR1, SIGUSR2,
// SIGCHLD, SIGCONT, SIGSTOP and SIGTSTP are per OS.
const SIGHUP = 1;
const SIGINT = 2;
const SIGQUIT = 3;
const SIGKILL = 9;
const SIGPIPE = 13;
const SIGALRM = 14;
const SIGTERM = 15;
const SIGWINCH = 28;

const F_SETFD = 2;
const F_GETFL = 3;
const F_SETFL = 4;
const FD_CLOEXEC = 1;
const O_RDWR = 2;
const POLLIN = 1;
const AF_INET = 2;
const SOCK_DGRAM = 2;

// SysError is a failed system call: which call, and errno.
struct SysError {
    str call;   // "ioctl(TUNSETIFF)", "open /dev/net/tun", ...
    int code;   // errno

    // message is strerror's text for code.
    fn message(view self) : str unsafe {
        let m = c_strerror(i32.wrap(self.code));
        core.strFromBytes(m, core.strlen(m))
    }

    // isPermission: EPERM or EACCES, as for a TUN device without CAP_NET_ADMIN.
    fn isPermission(view self) : bool { self.code == EPERM || self.code == EACCES }

    fn isNotFound(view self) : bool { self.code == ENOENT || self.code == ENODEV }

    // wouldBlock: a non-blocking descriptor had nothing ready (EAGAIN).
    fn wouldBlock(view self) : bool { self.code == EAGAIN }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("{self.call}: {self.message()} (errno {self.code})"); }
}

fn errno() : int unsafe { int(core.errnoPtr()[0]) }

// lastError is the SysError for call, from errno.
fn lastError(str call) : SysError { SysError { call: call, code: unsafe { errno() } } }

fn sysErr(str call, int code) : SysError { SysError { call: call, code: code } }

// ---------------------------------------------------------------- processes

fn pid() : int unsafe { int(c_getpid()) }

// ppid is the parent's process id.
fn ppid() : int unsafe { int(c_getppid()) }

// setsid starts a new session with this process as its leader (and the
// leader of a new process group), detached from any controlling terminal,
// and returns the session id. It fails (EPERM) in a process group leader:
// daemons call it in a child.
fn setsid() : int ! SysError unsafe {
    let r = c_setsid();
    if r < 0 { return lastError("setsid"); }
    int(r)
}

// getsid is the session id of process pid (0: this process).
fn getsid(int pid = 0) : int ! SysError unsafe {
    let r = c_getsid(i32.wrap(pid));
    if r < 0 { return lastError("getsid"); }
    int(r)
}

// setpgid moves process pid (0: this one) into process group pgid (0: a
// new group whose id is pid).
fn setpgid(int pid, int pgid) : void ! SysError unsafe {
    if c_setpgid(i32.wrap(pid), i32.wrap(pgid)) != 0 { return lastError("setpgid"); }
}

// getpgid is the process group of process pid (0: this process).
fn getpgid(int pid = 0) : int ! SysError unsafe {
    let r = c_getpgid(i32.wrap(pid));
    if r < 0 { return lastError("getpgid"); }
    int(r)
}

// kill sends signal sig to process pid (sig 0 only checks that it exists
// and may be signalled).
fn kill(int pid, int sig) : void ! SysError unsafe {
    if c_kill(i32.wrap(pid), i32.wrap(sig)) != 0 { return lastError("kill"); }
}

// killpg sends signal sig to every process in process group pgrp.
fn killpg(int pgrp, int sig) : void ! SysError unsafe {
    if c_killpg(i32.wrap(pgrp), i32.wrap(sig)) != 0 { return lastError("killpg"); }
}

// processExists reports whether process pid is alive (a zombie counts),
// whether or not this process may signal it.
fn processExists(int pid) : bool unsafe {
    if pid <= 0 { return false; }
    c_kill(i32.wrap(pid), 0) == 0 || errno() == EPERM
}

// ---------------------------------------------------------------- users

fn uid() : int unsafe { int(c_getuid()) }
fn euid() : int unsafe { int(c_geteuid()) }
fn gid() : int unsafe { int(c_getgid()) }
fn egid() : int unsafe { int(c_getegid()) }

// setuid and setgid change this process's user and group ids: a server
// started as root drops to its own user with setgid then setuid.
fn setuid(int uid) : void ! SysError unsafe {
    if c_setuid(u32.wrap(uid)) != 0 { return lastError("setuid"); }
}

fn setgid(int gid) : void ! SysError unsafe {
    if c_setgid(u32.wrap(gid)) != 0 { return lastError("setgid"); }
}

// User is an entry of the user database (/etc/passwd, or a directory
// service through the C library).
struct User {
    str name;
    int uid;
    int gid;
    str gecos;  // the full name, usually
    str home;
    str shell;
}

fn cstrAt(*u8 p) : str unsafe {
    if mem.isNull(p) { return ""; }
    core.strFromBytes(p, core.strlen(p))
}

// lookupPw runs getpwuid_r (byName false) or getpwnam_r, growing the
// string buffer while it is too small.
fn lookupPw(int id, view str name, bool byName) : User? unsafe {
    var [16]int pwd;    // struct passwd: 48 bytes on Linux, 72 on macOS
    let pw = mem.cast<u8>(mem.addr(pwd));
    var size = 1024;
    loop {
        let buf = core.malloc(size);
        var res = mem.null<u8>();
        let r = byName
            ? c_getpwnam_r(name.cstr(), pw, buf, size, mem.addr(res))
            : c_getpwuid_r(u32.wrap(id), pw, buf, size, mem.addr(res));
        if r == ERANGE && size < 1048576 {
            core.free(buf);
            size *= 4;
            continue;
        }
        if r != 0 || mem.isNull(res) {
            core.free(buf);
            return null;
        }
        let u = User {
            name: cstrAt(mem.cast<*u8>(pw)[0]),
            uid: int(mem.cast<u32>(mem.offset(pw, 16))[0]),
            gid: int(mem.cast<u32>(mem.offset(pw, 20))[0]),
            gecos: cstrAt(mem.cast<*u8>(mem.offset(pw, PW_GECOS))[0]),
            home: cstrAt(mem.cast<*u8>(mem.offset(pw, PW_DIR))[0]),
            shell: cstrAt(mem.cast<*u8>(mem.offset(pw, PW_SHELL))[0]),
        };
        core.free(buf);
        return u;
    }
}

// userById looks a user up by id: null when there is none.
fn userById(int uid) : User? { unsafe { lookupPw(uid, "", false) } }

fn userByName(str name) : User? { unsafe { lookupPw(0, name, true) } }

// userName is the name of user uid (getpwuid), or null.
fn userName(int uid) : str? {
    let u = userById(uid);
    if u == null { return null; }
    u.name
}

// ---------------------------------------------------------------- uname

// Uname is uname(2): the kernel and the machine.
struct Uname {
    str sysname;    // "Linux", "Darwin"
    str nodename;   // the host name
    str release;    // the kernel release, "6.8.0-45-generic"
    str version;
    str machine;    // "x86_64", "aarch64", "arm64"
}

fn uname() : Uname ! SysError unsafe {
    var [192]int raw;   // struct utsname: 6 x 65 bytes on Linux, 5 x 256 on macOS
    let p = mem.cast<u8>(mem.addr(raw));
    memset(p, 0, 1536);
    if c_uname(p) != 0 { return lastError("uname"); }
    Uname {
        sysname: cstrAt(p),
        nodename: cstrAt(mem.offset(p, UTS_LEN)),
        release: cstrAt(mem.offset(p, UTS_LEN * 2)),
        version: cstrAt(mem.offset(p, UTS_LEN * 3)),
        machine: cstrAt(mem.offset(p, UTS_LEN * 4)),
    }
}

// ---------------------------------------------------------------- resource limits

// Resource names a limit for getrlimit and setrlimit.
enum Resource {
    Cpu,            // CPU seconds
    FileSize,       // the largest file this process may write, in bytes
    Data,           // the data segment, in bytes
    Stack,          // the main thread's stack, in bytes
    Core,           // core dump size, in bytes
    AddressSpace,   // virtual memory, in bytes
    Memlock,        // memory that may be locked, in bytes
    Nproc,          // processes this user may have
    Nofile,         // open file descriptors, sockets included
}

// Limit is a soft limit (what is enforced) and a hard limit (the ceiling an
// unprivileged process may raise its soft limit to); null is unlimited.
struct Limit {
    int? soft;
    int? hard;
}

fn rlimFrom(u64 v) : int? {
    if v == rlimInfinity() || v > u64(9223372036854775807) { return null; }
    int(v)
}

fn rlimTo(int? v) : u64 {
    if v == null { return rlimInfinity(); }
    v < 0 ? rlimInfinity() : u64(v)
}

fn getrlimit(Resource r) : Limit ! SysError unsafe {
    var [2]u64 rl;
    if c_getrlimit(i32.wrap(resourceId(r)), mem.cast<u64>(mem.addr(rl))) != 0 { return lastError("getrlimit"); }
    Limit { soft: rlimFrom(rl[0]), hard: rlimFrom(rl[1]) }
}

fn setrlimit(Resource r, Limit l) : void ! SysError unsafe {
    var [2]u64 rl;
    rl[0] = rlimTo(l.soft);
    rl[1] = rlimTo(l.hard);
    if c_setrlimit(i32.wrap(resourceId(r)), mem.cast<u64>(mem.addr(rl))) != 0 { return lastError("setrlimit"); }
}

// raiseNofileLimit raises the soft limit on open descriptors to the hard
// limit, as servers with many connections do at start, and returns the new
// soft limit. An unlimited hard limit stops at what the kernel allows one
// process (fs.nr_open on Linux, kern.maxfilesperproc on macOS, where
// setrlimit refuses more). A soft limit already that high is left alone.
fn raiseNofileLimit() : int ! SysError {
    let l = getrlimit(.Nofile)?;
    let ceiling = nofileCeiling();
    var target = l.hard ?? ceiling;
    if ceiling > 0 && target > ceiling { target = ceiling; }
    let soft = l.soft;
    if soft == null { return target; }
    if soft >= target { return soft; }
    setrlimit(.Nofile, Limit { soft: target, hard: l.hard })?;
    target
}

// ---------------------------------------------------------------- file systems

// FsStats is the space on the file system holding a path, in bytes.
struct FsStats {
    int total;       // the file system's size
    int free;        // free, counting blocks reserved for root
    int available;   // free for unprivileged users: what df shows
    int blockSize;
    int files;       // inodes
    int filesFree;
}

// statvfs reports the space on the file system that holds path.
fn statvfs(str path) : FsStats ! SysError { sysStatvfs(path) }

// ---------------------------------------------------------------- load

// SysInfo is an overview of the machine: uptime, load and memory.
struct SysInfo {
    int uptime;      // seconds since boot
    f64 load1;       // run queue length averaged over 1, 5 and 15 minutes
    f64 load5;
    f64 load15;
    int totalRam;    // bytes
    int freeRam;     // bytes not used for anything (page cache counts as used)
    int sharedRam;   // Linux only (0 on macOS)
    int bufferRam;   // Linux only (0 on macOS)
    int totalSwap;
    int freeSwap;
    int procs;       // processes (Linux: threads too)
}

fn sysinfo() : SysInfo ! SysError { sysSysinfo() }

// loadavg is the 1, 5 and 15 minute load averages (getloadavg).
fn loadavg() : (f64, f64, f64) ! SysError unsafe {
    var [3]f64 l;
    if c_getloadavg(mem.cast<f64>(mem.addr(l)), 3) != 3 { return sysErr("getloadavg", EIO); }
    (l[0], l[1], l[2])
}

// uptime is the time since boot, in seconds.
fn uptime() : int ! SysError { sysUptime() }

// ---------------------------------------------------------------- descriptors

// setNonBlocking switches O_NONBLOCK on or off for fd.
fn setNonBlocking(i32 fd, bool on) : void ! SysError unsafe {
    let fl = c_fcntl(fd, F_GETFL);
    if fl < 0 { return lastError("fcntl(F_GETFL)"); }
    let want = on ? fl | i32(O_NONBLOCK) : fl & ~i32(O_NONBLOCK);
    if want != fl && c_fcntl(fd, F_SETFL, want) < 0 { return lastError("fcntl(F_SETFL)"); }
}

// setCloseOnExec marks fd close-on-exec, so programs this one starts do
// not inherit it.
fn setCloseOnExec(i32 fd) : void ! SysError unsafe {
    if c_fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 { return lastError("fcntl(F_SETFD)"); }
}

// waitReadable waits until fd has something to read, for at most
// timeoutMs milliseconds (-1: no limit). false on a timeout.
fn waitReadable(i32 fd, int timeoutMs = -1) : bool ! SysError unsafe {
    var u64 pfd = 0;
    let p = mem.cast<u8>(mem.addr(pfd));
    mem.cast<i32>(p)[0] = fd;
    mem.cast<i16>(p)[2] = i16(POLLIN);
    let t = timeoutMs < 0 ? -1 : (timeoutMs > 2147483647 ? 2147483647 : timeoutMs);
    loop {
        let r = c_poll(p, 1, i32.wrap(t));
        if r > 0 { return true; }
        if r == 0 { return false; }
        if errno() != EINTR { return lastError("poll"); }
    }
}

// readRetry is read(2), retried on EINTR.
fn readRetry(i32 fd, *u8 p, int n) : int unsafe {
    loop {
        let r = c_read(fd, p, n);
        if r >= 0 || errno() != EINTR { return r; }
    }
}

// fillList replaces buf's contents with the n bytes the kernel wrote into
// its storage (reserved by the caller), without a copy.
fn fillList(ref List<u8> buf, *u8 p, int n, int cap) unsafe {
    mem.write(mem.addr(buf), 0, List<u8>.fromRaw(p, n, cap));
}

// spareBytes empties buf and makes room for n bytes, returning where they go.
fn spareBytes(ref List<u8> buf, int n) : *u8 unsafe {
    ref buf.clear();
    ref buf.reserve(n);
    buf.asSlice().data()
}

// ---------------------------------------------------------------- ioctl

// ioctl calls ioctl(2) with a pointer argument and returns its result.
// What arg must point to depends on the request, hence unsafe; ioctlWith
// checks the size for requests that encode one.
unsafe fn ioctl(i32 fd, u64 request, *u8 arg) : int ! SysError {
    let r = c_ioctl(fd, request, arg);
    if r < 0 { return lastError("ioctl({request:hex})"); }
    int(r)
}

// ioctlInt passes an integer argument, as some requests (TUNSETPERSIST,
// FIONBIO on Linux) want.
unsafe fn ioctlInt(i32 fd, u64 request, int value) : int ! SysError {
    let r = c_ioctl(fd, request, value);
    if r < 0 { return lastError("ioctl({request:hex})"); }
    int(r)
}

// ioctlWith passes a pointer to arg for a request built with ior, iow or
// iowr: the size the request encodes must be sizeof(T), so the kernel
// reads and writes only arg. Requests that encode no size (most socket
// ones on Linux) are refused with EINVAL: use ioctl.
fn ioctlWith<T>(i32 fd, u64 request, ref T arg) : int ! SysError unsafe {
    if iocDir(request) == IOC_NONE || iocSize(request) != sizeof(T) {
        return sysErr("ioctl({request:hex}): the request does not encode a {sizeof(T)}-byte argument", EINVAL);
    }
    ioctl(fd, request, mem.cast<u8>(mem.addr(arg)))
}

// io, ior, iow and iowr build request codes as C's _IO, _IOR, _IOW and
// _IOWR do: group is the driver's letter (int('T') for TUN), nr the command
// and size the argument's size. ior reads from the kernel, iow writes to it.
fn io(int group, int nr) : u64 { ioc(IOC_NONE, group, nr, 0) }
fn ior(int group, int nr, int size) : u64 { ioc(IOC_READ, group, nr, size) }
fn iow(int group, int nr, int size) : u64 { ioc(IOC_WRITE, group, nr, size) }
fn iowr(int group, int nr, int size) : u64 { ioc(IOC_READ | IOC_WRITE, group, nr, size) }

// ---------------------------------------------------------------- addresses

// parseIpv4 reads dotted-quad text ("10.0.0.1") into its four bytes,
// most significant first.
fn parseIpv4(view str s) : u32 ! SysError {
    var u32 v = 0;
    var part = 0;
    var digits = 0;
    var parts = 0;
    var i = 0;
    while i <= s.len() {
        let c = i < s.len() ? int(s.byteAt(i)) : 46;
        if c >= 48 && c <= 57 {
            if digits > 0 && part == 0 { return sysErr("bad IPv4 address \"{s}\"", EINVAL); } // no leading zeros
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

// prefixMask is the IPv4 netmask of a prefix length (24: 255.255.255.0).
fn prefixMask(int prefix) : u32 {
    if prefix <= 0 { return 0; }
    if prefix >= 32 { return u32(4294967295); }
    u32.wrap((4294967295 << (32 - prefix)) & 4294967295)
}
