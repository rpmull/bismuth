// fs numbers for Linux: open flags, struct dirent, and stat through statx
// (whose layout is the same on every architecture, unlike struct stat).

@cname("opendir") extern c fn c_opendir(*u8 path) : *u8;
@cname("readdir") extern c fn c_readdir(*u8 dir) : *u8;
@cname("realpath") extern c fn c_realpath(*u8 path, *u8 resolved) : *u8;
@cname("statx") extern c fn c_statx(i32 dirfd, *u8 path, i32 flags, u32 mask, *u8 buf) : i32;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_CREAT = 64;
const O_EXCL = 128;
const O_TRUNC = 512;
const O_APPEND = 1024;
const AT_FDCWD = -100;
const AT_SYMLINK_NOFOLLOW = 256;
// struct dirent: d_ino u64, d_off i64, d_reclen u16, d_type u8, d_name
const DIRENT_NAME = 19;

// sysStat reads struct statx: nlink at 16, uid 20, gid 24, mode (u16) 28,
// ino 32, size 40, atime 64 and mtime 112 (i64 seconds, u32
// nanoseconds), dev_major 136 and dev_minor 140.
fn sysStat(view str path, bool follow, ref FileInfo fi) : bool unsafe {
    var [32]int buf;   // struct statx is 256 bytes
    let b = mem.cast<u8>(mem.addr(buf));
    if c_statx(i32.wrap(AT_FDCWD), path.cstr(), i32.wrap(follow ? 0 : AT_SYMLINK_NOFOLLOW), 2047, b) != 0 { return false; }
    let mode = int(mem.cast<u16>(mem.offset(b, 28))[0]);
    fi.kind = kindOfMode(mode);
    fi.mode = mode & 4095;
    fi.nlink = int(mem.cast<u32>(mem.offset(b, 16))[0]);
    fi.uid = int(mem.cast<u32>(mem.offset(b, 20))[0]);
    fi.gid = int(mem.cast<u32>(mem.offset(b, 24))[0]);
    fi.inode = mem.cast<int>(mem.offset(b, 32))[0];
    fi.size = mem.cast<int>(mem.offset(b, 40))[0];
    fi.atimeNanos = mem.cast<int>(mem.offset(b, 64))[0] * 1000000000 + int(mem.cast<u32>(mem.offset(b, 72))[0]);
    fi.mtimeNanos = mem.cast<int>(mem.offset(b, 112))[0] * 1000000000 + int(mem.cast<u32>(mem.offset(b, 120))[0]);
    fi.device = (int(mem.cast<u32>(mem.offset(b, 136))[0]) << 32) | int(mem.cast<u32>(mem.offset(b, 140))[0]);
    true
}
