// fs in an ESP-IDF project: its C library's files, on whatever file system
// the project mounts (SPIFFS, FAT, LittleFS: paths start with where it is
// mounted). The numbers are newlib's; picolibc, the C library of ESP-IDF 6,
// has the same but for three open flags.

@cname("open") extern c fn c_open(*u8 path, i32 flags, i32 mode) : i32;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("unlink") extern c fn c_unlink(*u8 path) : i32;
@cname("mkdir") extern c fn c_mkdir(*u8 path, i32 mode) : i32;
@cname("rmdir") extern c fn c_rmdir(*u8 path) : i32;
@cname("rename") extern c fn c_rename(*u8 from, *u8 to) : i32;
@cname("fsync") extern c fn c_fsync(i32 fd) : i32;
@cname("ftruncate") extern c fn c_ftruncate(i32 fd, i32 n) : i32;
@cname("lseek") extern c fn c_lseek32(i32 fd, i32 off, i32 whence) : i32;
@cname("stat") extern c fn c_stat(*u8 path, *u8 buf) : i32;
@cname("opendir") extern c fn c_opendir(*u8 path) : *u8;
@cname("readdir") extern c fn c_readdir(*u8 dir) : *u8;
@cname("closedir") extern c fn c_closedir(*u8 dir) : i32;

// ESP-IDF defines creat only when its C library is picolibc
@cname("weak:creat") unsafe extern c fn c_creat(*u8 path, i32 mode) : i32;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_APPEND = 8;
const O_CREAT = 512;
const O_TRUNC = 1024;
const O_EXCL = 2048;
const O_BINARY = 0;
const WINDOWS_PATHS = false;
// struct dirent: d_ino (int), d_type (u8), d_name
const DIRENT_NAME = 5;

fn noFiles() : i32 unsafe {
    core.errnoPtr()[0] = i32(88);
    i32(-1)
}

fn c_lseek(i32 fd, int off, i32 whence) : int unsafe { int(c_lseek32(fd, i32.wrap(off), whence)) }
fn sysOpen(view str path, i32 flags, i32 mode) : i32 unsafe { c_open(path.cstr(), i32(openFlags(int(flags))), mode) }

fn openFlags(int flags) : int unsafe {
    if mem.isNull(core.fnAddr(c_creat)) { return flags; }
    var f = flags & ~(O_APPEND | O_CREAT | O_TRUNC);
    if flags & O_APPEND != 0 { f |= 0x400; }
    if flags & O_CREAT != 0 { f |= 0x40; }
    if flags & O_TRUNC != 0 { f |= 0x200; }
    f
}
fn sysUnlink(view str path) : i32 unsafe { c_unlink(path.cstr()) }
fn sysMkdir(view str path, i32 mode) : i32 unsafe { c_mkdir(path.cstr(), mode) }
fn sysRmdir(view str path) : i32 unsafe { c_rmdir(path.cstr()) }

fn sysAccess(view str path) : i32 unsafe {
    var [16]int buf;
    c_stat(path.cstr(), mem.cast<u8>(mem.addr(buf)))
}

// the file systems there have no owners, modes or links
fn sysChmod(view str path, i32 mode, bool exec) : i32 { sysAccess(path) }
fn sysChown(view str path, int uid, int gid) : i32 { sysAccess(path) }
fn sysRename(view str from, view str to) : i32 unsafe { c_rename(from.cstr(), to.cstr()) }
fn sysSymlink(view str target, view str link) : i32 { noFiles() }
fn sysFsync(i32 fd) : i32 unsafe { c_fsync(fd) }
fn sysFtruncate(i32 fd, int n) : i32 unsafe { c_ftruncate(fd, i32.wrap(n)) }
fn sysSyncDir(view str path) : i32 { i32(0) }
fn sysSetTimes(view str path, int atime, int mtime) : i32 { noFiles() }
fn sysRead(i32 fd, *u8 buf, int n) : int unsafe { core.read(fd, buf, n) }

fn sysReadLink(view str path) : str? {
    noFiles();
    null
}

fn sysRealPath(view str path) : str? {
    if sysAccess(path) != i32(0) { return null; }
    path.startsWith("/") ? path : "/{path}"
}

// sysStat reads newlib's struct stat: dev (i16) 0, ino (u16) 2, mode (u32)
// 4, nlink (u16) 8, uid 10, gid 12, rdev 14, size (i32) 16, atime (i64
// seconds, i32 nanoseconds) 24, mtime 40.
fn sysStat(view str path, bool follow, ref FileInfo fi) : bool unsafe {
    var [16]int buf;
    let b = mem.cast<u8>(mem.addr(buf));
    if c_stat(path.cstr(), b) != 0 { return false; }
    let mode = int(mem.cast<u32>(mem.offset(b, 4))[0]);
    fi.kind = kindOfMode(mode);
    fi.mode = mode & 4095;
    fi.nlink = int(mem.cast<u16>(mem.offset(b, 8))[0]);
    fi.uid = 0;
    fi.gid = 0;
    fi.inode = int(mem.cast<u16>(mem.offset(b, 2))[0]);
    fi.size = int(mem.cast<i32>(mem.offset(b, 16))[0]);
    fi.atimeNanos = mem.cast<int>(mem.offset(b, 24))[0] * 1000000000;
    fi.mtimeNanos = mem.cast<int>(mem.offset(b, 40))[0] * 1000000000;
    fi.device = int(mem.cast<i16>(b)[0]);
    true
}

fn sysListDir(view str path, ref List<str> out) : bool unsafe {
    let d = c_opendir(path.cstr());
    if mem.isNull(d) { return false; }
    loop {
        let e = c_readdir(d);
        if mem.isNull(e) { break; }
        let name = mem.offset(e, DIRENT_NAME);
        let s = core.strFromBytes(name, core.strlen(name));
        if s != "." && s != ".." { ref out.push(s); }
    }
    c_closedir(d);
    true
}
