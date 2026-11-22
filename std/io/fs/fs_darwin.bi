// fs numbers for macOS: open flags, struct dirent and struct stat, with
// the 64-bit-inode calls as the SDK headers name them on x86-64.

@cname("opendir$INODE64") extern c fn c_opendir(*u8 path) : *u8;
@cname("readdir$INODE64") extern c fn c_readdir(*u8 dir) : *u8;
@cname("stat$INODE64") extern c fn c_stat(*u8 path, *u8 buf) : i32;
@cname("lstat$INODE64") extern c fn c_lstat(*u8 path, *u8 buf) : i32;
@cname("realpath$DARWIN_EXTSN") extern c fn c_realpath(*u8 path, *u8 resolved) : *u8;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_APPEND = 8;
const O_CREAT = 512;
const O_TRUNC = 1024;
const O_EXCL = 2048;
const AT_FDCWD = -2;
// struct dirent: d_ino u64, d_seekoff u64, d_reclen u16, d_namlen u16, d_type u8, d_name
const DIRENT_NAME = 21;

// sysStat reads struct stat: dev (i32) at 0, mode (u16) 4, nlink (u16) 6,
// ino 8, uid 16, gid 20, atime 32 and mtime 48 (seconds, nanoseconds),
// size 96.
fn sysStat(view str path, bool follow, ref FileInfo fi) : bool unsafe {
    var [24]int buf;   // struct stat is 144 bytes
    let b = mem.cast<u8>(mem.addr(buf));
    let r = follow ? c_stat(path.cstr(), b) : c_lstat(path.cstr(), b);
    if r != 0 { return false; }
    let mode = int(mem.cast<u16>(mem.offset(b, 4))[0]);
    fi.kind = kindOfMode(mode);
    fi.mode = mode & 4095;
    fi.device = int(mem.cast<u32>(b)[0]);
    fi.nlink = int(mem.cast<u16>(mem.offset(b, 6))[0]);
    fi.inode = mem.cast<int>(mem.offset(b, 8))[0];
    fi.uid = int(mem.cast<u32>(mem.offset(b, 16))[0]);
    fi.gid = int(mem.cast<u32>(mem.offset(b, 20))[0]);
    fi.atimeNanos = mem.cast<int>(mem.offset(b, 32))[0] * 1000000000 + mem.cast<int>(mem.offset(b, 40))[0];
    fi.mtimeNanos = mem.cast<int>(mem.offset(b, 48))[0] * 1000000000 + mem.cast<int>(mem.offset(b, 56))[0];
    fi.size = mem.cast<int>(mem.offset(b, 96))[0];
    true
}
