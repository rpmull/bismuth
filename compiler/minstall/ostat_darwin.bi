// ostat on macOS: the parts of Go's os package that differ between Linux
// and macOS (open flags, the stat layout, the running executable, the
// machine). osys_unix.bi holds the rest.

// The 64-bit-inode versions, as the SDK headers name them on x86-64.
@cname("stat$INODE64") extern c fn c_stat(*u8 path, *u8 buf) : i32;
@cname("lstat$INODE64") extern c fn c_lstat(*u8 path, *u8 buf) : i32;
@cname("_NSGetExecutablePath") extern c fn c_execPath(*u8 buf, *u32 size) : i32;
@cname("uname") extern c fn c_uname(*u8 buf) : i32;
@cname("strerror") extern c fn c_strerror(i32 e) : *u8;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_CREAT = 512;
const O_EXCL = 2048;
const O_TRUNC = 1024;
const O_APPEND = 8;
const O_CLOEXEC = 16777216;

fn hostOS() : str { "darwin" }

// statRaw fills mode, ino, dev and size from struct stat (st_dev i32 at 0,
// st_mode u16 at 4, st_ino u64 at 8, st_size at 96); it returns false
// with errno set on failure.
fn statRaw(view str p, bool follow, ref int mode, ref int ino, ref int dev, ref int size) : bool unsafe {
    var [24]u64 buf;
    let b = mem.cast<u8>(mem.addr(buf));
    let rc = follow ? c_stat(p.cstr(), b) : c_lstat(p.cstr(), b);
    if rc != 0 { return false; }
    dev = int(mem.cast<i32>(b)[0]);
    mode = int(mem.cast<u16>(mem.offset(b, 4))[0]);
    ino = int(mem.cast<u64>(mem.offset(b, 8))[0]);
    size = int(mem.cast<i64>(mem.offset(b, 96))[0]);
    true
}

// executable is Go's os.Executable: the path the program was started
// with, made absolute.
fn executable(ref str err) : str unsafe {
    var [4096]u8 buf;
    let b = mem.cast<u8>(mem.addr(buf));
    var [1]u32 size;
    size[0] = 4095;
    if c_execPath(b, mem.cast<u32>(mem.addr(size))) != 0 {
        err = "executable path is too long";
        return "";
    }
    core.strFromBytes(b, core.strlen(b))
}

// machine is the uname machine field (utsname: five 256-byte fields).
fn machine() : str unsafe {
    var [160]u64 buf;
    let b = mem.cast<u8>(mem.addr(buf));
    if c_uname(b) != 0 { return ""; }
    let m = mem.offset(b, 1024);
    core.strFromBytes(m, core.strlen(m))
}

fn errText() : str unsafe {
    let e = core.errnoPtr()[0];
    let m = c_strerror(e);
    lowerFirst(core.strFromBytes(m, core.strlen(m)))
}

// lowerFirst turns the C library's "No such file or directory" into Go's
// "no such file or directory".
fn lowerFirst(str s) : str {
    if s.len() == 0 { return s; }
    let c = s.byteAt(0);
    if c >= 65 && c <= 90 {
        var b = StrBuf.new();
        ref b.writeByte(c + 32);
        ref b.write(s.sub(1, s.len()));
        return b.str();
    }
    s
}
