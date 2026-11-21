// The SFTP server on macOS: the 64-bit-inode stat and readdir (as the SDK
// names them on x86-64), the open flags and struct dirent.

@cname("stat$INODE64") extern c fn sysStat(*u8 path, *u8 buf) : i32;
@cname("lstat$INODE64") extern c fn sysLstat(*u8 path, *u8 buf) : i32;
@cname("fstat$INODE64") extern c fn sysFstat(i32 fd, *u8 buf) : i32;
@cname("opendir$INODE64") extern c fn sysOpendir(*u8 path) : *u8;
@cname("readdir$INODE64") extern c fn sysReaddir(*u8 d) : *u8;

const O_WRONLY = 1;
const O_RDWR = 2;
const O_APPEND = 8;
const O_CREAT = 512;
const O_TRUNC = 1024;
const O_EXCL = 2048;
const O_CLOEXEC = 16777216;
// struct dirent: d_ino u64, d_seekoff u64, d_reclen u16, d_namlen u16, d_type u8, d_name
const DIRENT_NAME = 21;

// statAttrs reads struct stat: mode (u16) at 4, uid at 16, gid at 20,
// atime at 32, mtime at 48, size at 96.
fn statAttrs(*u8 b, ref Attrs a) unsafe {
    a.flags = ATTR_SIZE | ATTR_UIDGID | ATTR_PERMISSIONS | ATTR_ACMODTIME;
    a.permissions = int(mem.cast<u16>(mem.offset(b, 4))[0]);
    a.uid = int(mem.cast<u32>(mem.offset(b, 16))[0]);
    a.gid = int(mem.cast<u32>(mem.offset(b, 20))[0]);
    a.atime = mem.cast<int>(mem.offset(b, 32))[0] & 0xffffffff;
    a.mtime = mem.cast<int>(mem.offset(b, 48))[0] & 0xffffffff;
    a.size = mem.cast<int>(mem.offset(b, 96))[0];
}

fn osStat(view str path, bool follow, ref Attrs a) : bool unsafe {
    var [24]int buf;   // struct stat is 144 bytes
    let b = mem.cast<u8>(mem.addr(buf));
    let r = follow ? sysStat(path.cstr(), b) : sysLstat(path.cstr(), b);
    if r != 0 { return false; }
    statAttrs(b, ref a);
    true
}

fn osFstat(int fd, ref Attrs a) : bool unsafe {
    var [24]int buf;
    let b = mem.cast<u8>(mem.addr(buf));
    if sysFstat(i32.wrap(fd), b) != 0 { return false; }
    statAttrs(b, ref a);
    true
}
