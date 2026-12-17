// fs on Linux and macOS: POSIX file calls. Flags, stat, realpath and the
// dirent layout are in fs_linux.bi and fs_darwin.bi.

@cname("open") extern c fn c_open(*u8 path, i32 flags, ...) : i32;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("unlink") extern c fn c_unlink(*u8 path) : i32;
@cname("mkdir") extern c fn c_mkdir(*u8 path, i32 mode) : i32;
@cname("rmdir") extern c fn c_rmdir(*u8 path) : i32;
@cname("access") extern c fn c_access(*u8 path, i32 mode) : i32;
@cname("chmod") extern c fn c_chmod(*u8 path, i32 mode) : i32;
@cname("chown") extern c fn c_chown(*u8 path, u32 uid, u32 gid) : i32;
@cname("rename") extern c fn c_rename(*u8 from, *u8 to) : i32;
@cname("symlink") extern c fn c_symlink(*u8 target, *u8 link) : i32;
@cname("readlink") extern c fn c_readlink(*u8 path, *u8 buf, int n) : int;
@cname("fsync") extern c fn c_fsync(i32 fd) : i32;
@cname("ftruncate") extern c fn c_ftruncate(i32 fd, int n) : i32;
@cname("utimensat") extern c fn c_utimensat(i32 dirfd, *u8 path, *u8 times, i32 flags) : i32;
@cname("closedir") extern c fn c_closedir(*u8 dir) : i32;
@cname("lseek") extern c fn c_lseek(i32 fd, int off, i32 whence) : int;

const O_BINARY = 0;
const WINDOWS_PATHS = false;

fn sysOpen(view str path, i32 flags, i32 mode) : i32 unsafe { c_open(path.cstr(), flags, mode) }
fn sysUnlink(view str path) : i32 unsafe { c_unlink(path.cstr()) }
fn sysMkdir(view str path, i32 mode) : i32 unsafe { c_mkdir(path.cstr(), mode) }
fn sysRmdir(view str path) : i32 unsafe { c_rmdir(path.cstr()) }
fn sysAccess(view str path) : i32 unsafe { c_access(path.cstr(), 0) }
fn sysChmod(view str path, i32 mode, bool exec) : i32 unsafe { c_chmod(path.cstr(), mode) }
// -1 is (uid_t)-1: leave it as it is
fn sysChown(view str path, int uid, int gid) : i32 unsafe { c_chown(path.cstr(), u32.wrap(uid), u32.wrap(gid)) }
fn sysRename(view str from, view str to) : i32 unsafe { c_rename(from.cstr(), to.cstr()) }
fn sysSymlink(view str target, view str link) : i32 unsafe { c_symlink(target.cstr(), link.cstr()) }

fn sysReadLink(view str path) : str? unsafe {
    var cap = 256;
    loop {
        let buf = core.malloc(cap);
        let n = c_readlink(path.cstr(), buf, cap);
        if n < 0 {
            core.free(buf);
            return null;
        }
        if n < cap {
            let s = core.strFromBytes(buf, n);
            core.free(buf);
            return s;
        }
        core.free(buf);
        cap *= 2;
    }
}

fn sysFsync(i32 fd) : i32 unsafe { c_fsync(fd) }

// sysFtruncate sets the size of an open file: it is cut, or grows with zeros.
fn sysFtruncate(i32 fd, int n) : i32 unsafe { c_ftruncate(fd, n) }

fn sysSyncDir(view str path) : i32 unsafe {
    let fd = c_open(path.cstr(), O_RDONLY, 0);
    if fd < 0 { return -1; }
    let r = c_fsync(fd);
    c_close(fd);
    r
}

// sysSetTimes calls utimensat with two struct timespecs (seconds,
// nanoseconds), atime then mtime.
fn sysSetTimes(view str path, int atime, int mtime) : i32 unsafe {
    var [4]int ts;
    ts[0] = floorDiv(atime, 1000000000);
    ts[1] = atime - ts[0] * 1000000000;
    ts[2] = floorDiv(mtime, 1000000000);
    ts[3] = mtime - ts[2] * 1000000000;
    c_utimensat(i32.wrap(AT_FDCWD), path.cstr(), mem.cast<u8>(mem.addr(ts)), 0)
}

fn floorDiv(int a, int b) : int {
    let q = a / b;
    (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
}

// sysRealPath gives realpath a PATH_MAX buffer: the first glibc realpath,
// which a program without symbol versions binds to, takes no null one.
fn sysRealPath(view str path) : str? unsafe {
    var [4096]u8 buf;
    let p = c_realpath(path.cstr(), mem.cast<u8>(mem.addr(buf)));
    if mem.isNull(p) { return null; }
    core.strFromBytes(p, core.strlen(p))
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

// sysRead reads up to n bytes of fd into buf: the count, 0 at the end, or
// -1 with errno set
fn sysRead(i32 fd, *u8 buf, int n) : int unsafe { core.read(fd, buf, n) }
