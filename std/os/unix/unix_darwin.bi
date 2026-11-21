// unix numbers and struct layouts for macOS (x86-64; arm64 Macs run it
// through Rosetta 2). macOS has no sysinfo or statvfs worth the name
// (its fsblkcnt_t is 32 bits): sysctl and statfs stand in.

@cname("statfs$INODE64") extern c fn c_statfs(*u8 path, *u8 buf) : i32;
@cname("sysctlbyname") extern c fn c_sysctlbyname(*u8 name, *u8 old, *u64 oldlen, *u8 newp, u64 newlen) : i32;
@cname("proc_listallpids") extern c fn c_proc_listallpids(*u8 buf, i32 size) : i32;
@cname("gettimeofday") extern c fn c_gettimeofday(*i64 tv, *u8 tz) : i32;

const EAGAIN = 35;
const O_NONBLOCK = 4;
const O_CLOEXEC = 16777216;

const SIGUSR1 = 30;
const SIGUSR2 = 31;
const SIGCHLD = 20;
const SIGCONT = 19;
const SIGSTOP = 17;
const SIGTSTP = 18;

// struct utsname: five 256-byte fields
const UTS_LEN = 256;

// struct passwd: pw_name, pw_passwd, pw_uid, pw_gid, pw_change, pw_class,
// pw_gecos, pw_dir, pw_shell, pw_expire
const PW_GECOS = 40;
const PW_DIR = 48;
const PW_SHELL = 56;

// ioctl request encoding (sys/ioccom.h): IOC_VOID, IOC_OUT (the kernel
// writes: _IOR) and IOC_IN (it reads: _IOW) in the top three bits, the
// size in bits 16-28, the group in 8-15 and the number in 0-7. The
// direction constants are shifted down 29 bits so they combine as Linux's do.
const IOC_NONE = 1;     // IOC_VOID
const IOC_READ = 2;     // IOC_OUT
const IOC_WRITE = 4;    // IOC_IN

// ioc is C's _IOC(inout, group, num, len).
fn ioc(int dir, int group, int nr, int size) : u64 {
    u64(((dir & 7) << 29) | ((size & 8191) << 16) | ((group & 255) << 8) | (nr & 255))
}

// iocDir and iocSize take a request code apart again (IOC_NONE for none).
fn iocDir(u64 request) : int {
    let d = int((request >> 29) & 7);
    d == 1 ? IOC_NONE : d & 6
}

fn iocSize(u64 request) : int { int((request >> 16) & 8191) }

fn resourceId(Resource r) : int {
    match r {
        Cpu => 0,
        FileSize => 1,
        Data => 2,
        Stack => 3,
        Core => 4,
        AddressSpace => 5,
        Memlock => 6,
        Nproc => 7,
        Nofile => 8,
    }
}

fn rlimInfinity() : u64 { u64(9223372036854775807) }

// sysctlInt reads an integer sysctl of 4 or 8 bytes, or -1.
fn sysctlInt(str name) : int unsafe {
    var u64 v = 0;
    var u64 len = 8;
    if c_sysctlbyname(name.cstr(), mem.cast<u8>(mem.addr(v)), mem.addr(len), mem.null<u8>(), 0) != 0 { return -1; }
    if len == 4 { return int(v & 4294967295); }
    int(v)
}

// nofileCeiling is kern.maxfilesperproc: setrlimit refuses a soft limit
// on descriptors above it, even when the hard limit is unlimited.
fn nofileCeiling() : int unsafe {
    let n = sysctlInt("kern.maxfilesperproc");
    n > 0 ? n : 10240
}

// struct statfs (64-bit inodes): f_bsize u32, f_iosize i32, f_blocks,
// f_bfree, f_bavail, f_files, f_ffree (u64 each, from 8), ... 2168 bytes.
fn sysStatvfs(str path) : FsStats ! SysError unsafe {
    var [300]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    if c_statfs(path.cstr(), p) != 0 { return lastError("statfs {path}"); }
    let bsize = int(mem.cast<u32>(p)[0]);
    FsStats {
        total: int(raw[1]) * bsize,
        free: int(raw[2]) * bsize,
        available: int(raw[3]) * bsize,
        blockSize: bsize,
        files: int(raw[4]),
        filesFree: int(raw[5]),
    }
}

// sysUptime: now minus kern.boottime (a struct timeval).
fn sysUptime() : int ! SysError unsafe {
    var [2]i64 boot;
    var u64 len = 16;
    if c_sysctlbyname("kern.boottime".cstr(), mem.cast<u8>(mem.addr(boot)), mem.addr(len), mem.null<u8>(), 0) != 0 {
        return lastError("sysctl kern.boottime");
    }
    var [2]i64 now;
    c_gettimeofday(mem.cast<i64>(mem.addr(now)), mem.null<u8>());
    int(now[0] - boot[0])
}

// processCount lists every pid (proc_listallpids sizes its answer with
// room to spare, so the second call gives the count).
fn processCount() : int unsafe {
    let est = int(c_proc_listallpids(mem.null<u8>(), 0));
    if est <= 0 { return 0; }
    let cap = est + 256;
    let buf = core.malloc(cap * 4);
    let n = int(c_proc_listallpids(buf, i32.wrap(cap * 4)));
    core.free(buf);
    n > 0 ? n : 0
}

fn sysSysinfo() : SysInfo ! SysError unsafe {
    let up = sysUptime()?;
    let (l1, l5, l15) = loadavg()?;
    let page = sysctlInt("hw.pagesize");
    let freePages = sysctlInt("vm.page_free_count");
    // struct xsw_usage: xsu_total, xsu_avail, xsu_used (u64), xsu_pagesize, xsu_encrypted
    var [4]u64 swap;
    swap[0] = 0;
    swap[1] = 0;
    var u64 len = 32;
    c_sysctlbyname("vm.swapusage".cstr(), mem.cast<u8>(mem.addr(swap)), mem.addr(len), mem.null<u8>(), 0);
    SysInfo {
        uptime: up,
        load1: l1,
        load5: l5,
        load15: l15,
        totalRam: sysctlInt("hw.memsize"),
        freeRam: page > 0 && freePages > 0 ? page * freePages : 0,
        sharedRam: 0,
        bufferRam: 0,
        totalSwap: int(swap[0]),
        freeSwap: int(swap[1]),
        procs: processCount(),
    }
}
