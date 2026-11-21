// ostat on Linux: the parts of Go's os package that differ between Linux
// and macOS (open flags, the stat layout, the running executable, the
// machine). osys_unix.bi holds the rest.

@cname("statx") extern c fn c_statx(i32 dirfd, *u8 path, i32 flags, u32 mask, *u8 buf) : i32;
@cname("readlink") extern c fn c_readlink(*u8 path, *u8 buf, int n) : int;
@cname("uname") extern c fn c_uname(*u8 buf) : i32;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_CREAT = 64;
const O_EXCL = 128;
const O_TRUNC = 512;
const O_APPEND = 1024;
const O_CLOEXEC = 524288;

fn hostOS() : str { "linux" }

// statRaw fills mode, ino, dev and size from statx (one layout on every
// Linux architecture); it returns false with errno set on failure.
fn statRaw(view str p, bool follow, ref int mode, ref int ino, ref int dev, ref int size) : bool unsafe {
    var [32]u64 buf;
    let b = mem.cast<u8>(mem.addr(buf));
    let flags = follow ? 0 : 256;  // AT_SYMLINK_NOFOLLOW
    if c_statx(-100, p.cstr(), i32(flags), u32(2047), b) != 0 { return false; }
    mode = int(mem.cast<u16>(mem.offset(b, 28))[0]);
    ino = int(mem.cast<u64>(mem.offset(b, 32))[0]);
    size = int(mem.cast<u64>(mem.offset(b, 40))[0]);
    let major = int(mem.cast<u32>(mem.offset(b, 136))[0]);
    let minor = int(mem.cast<u32>(mem.offset(b, 140))[0]);
    dev = (major << 32) | minor;
    true
}

// executable is Go's os.Executable: the /proc/self/exe link.
fn executable(ref str err) : str unsafe {
    var [4096]u8 buf;
    let b = mem.cast<u8>(mem.addr(buf));
    let n = c_readlink("/proc/self/exe".cstr(), b, 4095);
    if n < 0 {
        err = "readlink /proc/self/exe: {errText()}";
        return "";
    }
    var p = core.strFromBytes(b, n);
    if p.endsWith(" (deleted)") { p = p.sub(0, p.len() - 10); }
    p
}

// machine is the uname machine field (utsname: six 65-byte fields).
fn machine() : str unsafe {
    var [64]u64 buf;
    let b = mem.cast<u8>(mem.addr(buf));
    if c_uname(b) != 0 { return ""; }
    let m = mem.offset(b, 260);
    core.strFromBytes(m, core.strlen(m))
}

fn errText() : str unsafe {
    let e = core.errnoPtr()[0];
    let m = c_strerror(e);
    lowerFirst(core.strFromBytes(m, core.strlen(m)))
}

@cname("strerror") extern c fn c_strerror(i32 e) : *u8;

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
