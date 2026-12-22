// fs on an ESP32 that runs the program alone: there is no file system, and
// every call fails with "no file system" (ENOSYS). An ESP-IDF project
// (bic build --library) has its own, and std.esp.flash reads and writes
// the flash itself.

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_CREAT = 64;
const O_EXCL = 128;
const O_TRUNC = 512;
const O_APPEND = 1024;
const O_BINARY = 0;
const WINDOWS_PATHS = false;

fn noFiles() : i32 unsafe {
    core.errnoPtr()[0] = i32(38);
    i32(-1)
}

fn c_close(i32 fd) : i32 { noFiles() }
fn c_lseek(i32 fd, int off, i32 whence) : int { int(noFiles()) }
fn sysOpen(view str path, i32 flags, i32 mode) : i32 { noFiles() }
fn sysUnlink(view str path) : i32 { noFiles() }
fn sysMkdir(view str path, i32 mode) : i32 { noFiles() }
fn sysRmdir(view str path) : i32 { noFiles() }
fn sysAccess(view str path) : i32 { noFiles() }
fn sysChmod(view str path, i32 mode, bool exec) : i32 { noFiles() }
fn sysChown(view str path, int uid, int gid) : i32 { noFiles() }
fn sysRename(view str from, view str to) : i32 { noFiles() }
fn sysSymlink(view str target, view str link) : i32 { noFiles() }
fn sysFsync(i32 fd) : i32 { noFiles() }
fn sysFtruncate(i32 fd, int n) : i32 { noFiles() }
fn sysSyncDir(view str path) : i32 { noFiles() }
fn sysSetTimes(view str path, int atime, int mtime) : i32 { noFiles() }
fn sysRead(i32 fd, *u8 buf, int n) : int unsafe { core.read(fd, buf, n) }

fn sysReadLink(view str path) : str? {
    noFiles();
    null
}

fn sysRealPath(view str path) : str? {
    noFiles();
    null
}

fn sysStat(view str path, bool follow, ref FileInfo fi) : bool { noFiles() == i32(0) }
fn sysListDir(view str path, ref List<str> out) : bool { noFiles() == i32(0) }
