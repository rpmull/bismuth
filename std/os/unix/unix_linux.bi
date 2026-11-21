// unix numbers and struct layouts for Linux (glibc; the same on x86-64 and
// arm64, which share the generic ioctl encoding and 64-bit structs).

@cname("statvfs") extern c fn c_statvfs(*u8 path, *u8 buf) : i32;
@cname("sysinfo") extern c fn c_sysinfo(*u8 info) : i32;

const EAGAIN = 11;
const O_NONBLOCK = 2048;
const O_CLOEXEC = 524288;

const SIGUSR1 = 10;
const SIGUSR2 = 12;
const SIGCHLD = 17;
const SIGCONT = 18;
const SIGSTOP = 19;
const SIGTSTP = 20;

// struct utsname: six 65-byte fields (the last is the NIS domain name)
const UTS_LEN = 65;

// struct passwd: pw_name, pw_passwd, pw_uid, pw_gid, pw_gecos, pw_dir, pw_shell
const PW_GECOS = 24;
const PW_DIR = 32;
const PW_SHELL = 40;

// ioctl request encoding (asm-generic/ioctl.h): direction in bits 30-31,
// size in 16-29, type in 8-15, number in 0-7.
const IOC_NONE = 0;
const IOC_WRITE = 1;
const IOC_READ = 2;

// ioc is C's _IOC(dir, group, nr, size).
fn ioc(int dir, int group, int nr, int size) : u64 {
    u64(((dir & 3) << 30) | ((size & 16383) << 16) | ((group & 255) << 8) | (nr & 255))
}

// iocDir and iocSize take a request code apart again.
fn iocDir(u64 request) : int { int((request >> 30) & 3) }
fn iocSize(u64 request) : int { int((request >> 16) & 16383) }

fn resourceId(Resource r) : int {
    match r {
        Cpu => 0,
        FileSize => 1,
        Data => 2,
        Stack => 3,
        Core => 4,
        Nproc => 6,
        Nofile => 7,
        Memlock => 8,
        AddressSpace => 9,
    }
}

fn rlimInfinity() : u64 { u64.wrap(-1) }

// nofileCeiling is fs.nr_open, the most descriptors one process may have.
fn nofileCeiling() : int unsafe {
    let fd = c_open("/proc/sys/fs/nr_open".cstr(), O_CLOEXEC);
    if fd < 0 { return 1048576; }
    var [32]u8 buf;
    let n = readRetry(fd, mem.cast<u8>(mem.addr(buf)), 31);
    c_close(fd);
    var v = 0;
    var i = 0;
    while i < n && buf[i] >= 48 && buf[i] <= 57 {
        v = v * 10 + int(buf[i] - 48);
        i += 1;
    }
    v > 0 ? v : 1048576
}

// struct statvfs: f_bsize, f_frsize, f_blocks, f_bfree, f_bavail, f_files,
// f_ffree, f_favail (8 bytes each), ...
fn sysStatvfs(str path) : FsStats ! SysError unsafe {
    var [32]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    if c_statvfs(path.cstr(), p) != 0 { return lastError("statvfs {path}"); }
    let frsize = int(raw[1]) > 0 ? int(raw[1]) : int(raw[0]);
    FsStats {
        total: int(raw[2]) * frsize,
        free: int(raw[3]) * frsize,
        available: int(raw[4]) * frsize,
        blockSize: int(raw[0]),
        files: int(raw[5]),
        filesFree: int(raw[6]),
    }
}

// struct sysinfo: uptime, loads[3] (fixed point, 16 fraction bits),
// totalram, freeram, sharedram, bufferram, totalswap, freeswap (8 bytes
// each, from 0), procs (u16 at 80), totalhigh, freehigh, mem_unit (u32 at 104).
fn readSysinfo() : *u64 ! SysError unsafe {
    let p = mem.alloc<u64>(16);
    memset(mem.cast<u8>(p), 0, 128);
    if c_sysinfo(mem.cast<u8>(p)) != 0 {
        mem.free(p);
        return lastError("sysinfo");
    }
    p
}

fn sysSysinfo() : SysInfo ! SysError unsafe {
    let s = readSysinfo()?;
    defer mem.free(s);
    let b = mem.cast<u8>(s);
    var unit = int(mem.cast<u32>(mem.offset(b, 104))[0]);
    if unit == 0 { unit = 1; }
    SysInfo {
        uptime: int(s[0]),
        load1: f64(s[1]) / 65536.0,
        load5: f64(s[2]) / 65536.0,
        load15: f64(s[3]) / 65536.0,
        totalRam: int(s[4]) * unit,
        freeRam: int(s[5]) * unit,
        sharedRam: int(s[6]) * unit,
        bufferRam: int(s[7]) * unit,
        totalSwap: int(s[8]) * unit,
        freeSwap: int(s[9]) * unit,
        procs: int(mem.cast<u16>(mem.offset(b, 80))[0]),
    }
}

fn sysUptime() : int ! SysError unsafe {
    let s = readSysinfo()?;
    let up = int(s[0]);
    mem.free(s);
    up
}
