// The SFTP server on Linux: statx (its layout is the same on every
// architecture, unlike struct stat), the open flags and struct dirent.

@cname("statx") extern c fn sysStatx(i32 dirfd, *u8 path, i32 flags, u32 mask, *u8 buf) : i32;
@cname("opendir") extern c fn sysOpendir(*u8 path) : *u8;
@cname("readdir") extern c fn sysReaddir(*u8 d) : *u8;

const O_WRONLY = 1;
const O_RDWR = 2;
const O_CREAT = 64;
const O_EXCL = 128;
const O_TRUNC = 512;
const O_APPEND = 1024;
const O_CLOEXEC = 524288;
// struct dirent: d_ino u64, d_off i64, d_reclen u16, d_type u8, d_name
const DIRENT_NAME = 19;

const AT_FDCWD = -100;
const AT_SYMLINK_NOFOLLOW = 256;
const AT_EMPTY_PATH = 4096;

// statxAttrs reads struct statx: uid at 20, gid at 24, mode (u16) at
// 28, size at 40, atime at 64 and mtime at 112 (each an i64 second count
// first).
fn statxAttrs(*u8 b, ref Attrs a) unsafe {
    a.flags = ATTR_SIZE | ATTR_UIDGID | ATTR_PERMISSIONS | ATTR_ACMODTIME;
    a.uid = int(mem.cast<u32>(mem.offset(b, 20))[0]);
    a.gid = int(mem.cast<u32>(mem.offset(b, 24))[0]);
    a.permissions = int(mem.cast<u16>(mem.offset(b, 28))[0]);
    a.size = mem.cast<int>(mem.offset(b, 40))[0];
    a.atime = mem.cast<int>(mem.offset(b, 64))[0] & 0xffffffff;
    a.mtime = mem.cast<int>(mem.offset(b, 112))[0] & 0xffffffff;
}

// osStat stats path, following a final symbolic link when follow is set.
fn osStat(view str path, bool follow, ref Attrs a) : bool unsafe {
    var [32]int buf;   // struct statx is 256 bytes
    let b = mem.cast<u8>(mem.addr(buf));
    if sysStatx(i32.wrap(AT_FDCWD), path.cstr(), i32.wrap(follow ? 0 : AT_SYMLINK_NOFOLLOW), 0x7ff, b) != 0 { return false; }
    statxAttrs(b, ref a);
    true
}

fn osFstat(int fd, ref Attrs a) : bool unsafe {
    var [32]int buf;
    let b = mem.cast<u8>(mem.addr(buf));
    if sysStatx(i32.wrap(fd), "".cstr(), i32.wrap(AT_EMPTY_PATH), 0x7ff, b) != 0 { return false; }
    statxAttrs(b, ref a);
    true
}
