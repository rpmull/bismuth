// The SFTP server on Windows: the Universal C Runtime's POSIX-style calls
// in binary mode, FindFirstFile for listings and MoveFileEx to rename
// over a file. There are no owners or symbolic links to report.

@cname("_open") extern c fn sysOpen(*u8 path, i32 flags, i32 mode) : i32;
@cname("_close") extern c fn sysClose(i32 fd) : i32;
@cname("_lseeki64") extern c fn sysLseek(i32 fd, int off, i32 whence) : int;
@cname("_read") extern c fn sysRead(i32 fd, *u8 buf, u32 n) : i32;
@cname("_write") extern c fn sysWrite(i32 fd, *u8 buf, u32 n) : i32;
@cname("_unlink") extern c fn sysUnlink(*u8 path) : i32;
@cname("_mkdir") extern c fn sysMkdir(*u8 path) : i32;
@cname("_rmdir") extern c fn sysRmdir(*u8 path) : i32;
@cname("rename") extern c fn sysRename(*u8 from, *u8 to) : i32;
@cname("_stat64") extern c fn sysStat(*u8 path, *u8 buf) : i32;
@cname("_fstat64") extern c fn sysFstat(i32 fd, *u8 buf) : i32;
@cname("_chmod") extern c fn sysChmod(*u8 path, i32 mode) : i32;
@cname("_utime64") extern c fn sysUtime(*u8 path, *u8 times) : i32;
@cname("_futime64") extern c fn sysFutime(i32 fd, *u8 times) : i32;
@cname("_chsize_s") extern c fn sysChsize(i32 fd, int size) : i32;
@cname("_commit") extern c fn sysCommit(i32 fd) : i32;
@link("kernel32") @cname("MoveFileExA") extern c fn sysMoveFileEx(*u8 from, *u8 to, u32 flags) : i32;
@link("kernel32") @cname("FindFirstFileA") extern c fn sysFindFirst(*u8 pattern, *u8 data) : *u8;
@link("kernel32") @cname("FindNextFileA") extern c fn sysFindNext(*u8 h, *u8 data) : i32;
@link("kernel32") @cname("FindClose") extern c fn sysFindClose(*u8 h) : i32;

const O_WRONLY = 1;
const O_RDWR = 2;
const O_APPEND = 8;
const O_NOINHERIT = 128;
const O_CREAT = 256;
const O_TRUNC = 512;
const O_EXCL = 1024;
const O_BINARY = 32768;

fn osErrno() : int unsafe { int(core.errnoPtr()[0]) }

fn osOpen(view str path, int pflags, int mode) : int unsafe {
    var f = O_BINARY | O_NOINHERIT;
    if (pflags & READ) != 0 && (pflags & WRITE) != 0 {
        f |= O_RDWR;
    } else if (pflags & WRITE) != 0 {
        f |= O_WRONLY;
    }
    if (pflags & APPEND) != 0 { f |= O_APPEND; }
    if (pflags & CREATE) != 0 { f |= O_CREAT; }
    if (pflags & TRUNCATE) != 0 { f |= O_TRUNC; }
    if (pflags & EXCLUSIVE) != 0 { f |= O_EXCL; }
    // _S_IREAD, and _S_IWRITE unless the mode has no write bit
    let pm = (mode & 0x92) != 0 ? 0x180 : 0x100;
    int(sysOpen(path.cstr(), i32.wrap(f), i32.wrap(pm)))
}

fn osClose(int fd) unsafe { sysClose(i32.wrap(fd)); }

// The server handles one request at a time, so a seek and a read stand
// in for pread.
fn osPread(int fd, *u8 p, int n, int off) : int unsafe {
    if sysLseek(i32.wrap(fd), off, 0) < 0 { return -1; }
    var got = 0;
    while got < n {
        let r = sysRead(i32.wrap(fd), mem.offset(p, got), u32.wrap(n - got));
        if r < 0 { return -1; }
        if r == 0 { break; }
        got += int(r);
    }
    got
}

fn osPwrite(int fd, *u8 p, int n, int off) : int unsafe {
    if sysLseek(i32.wrap(fd), off, 0) < 0 { return -1; }
    var put = 0;
    while put < n {
        let r = sysWrite(i32.wrap(fd), mem.offset(p, put), u32.wrap(n - put));
        if r <= 0 { return -1; }
        put += int(r);
    }
    put
}

// osAppend writes n bytes at the end of a file opened with _O_APPEND
// (the C runtime seeks there before each write).
fn osAppend(int fd, *u8 p, int n) : int unsafe {
    var put = 0;
    while put < n {
        let r = sysWrite(i32.wrap(fd), mem.offset(p, put), u32.wrap(n - put));
        if r <= 0 { return -1; }
        put += int(r);
    }
    put
}

fn osRemove(view str path) : bool unsafe { sysUnlink(path.cstr()) == 0 }
fn osMkdir(view str path, int mode) : bool unsafe { sysMkdir(path.cstr()) == 0 }
fn osRmdir(view str path) : bool unsafe { sysRmdir(path.cstr()) == 0 }

// osRename: the C runtime's rename refuses an existing target, as SFTP
// version 3 wants; MOVEFILE_REPLACE_EXISTING overwrites.
fn osRename(view str from, view str to, bool overwrite) : bool unsafe {
    if overwrite { return sysMoveFileEx(from.cstr(), to.cstr(), 1) != 0; }
    sysRename(from.cstr(), to.cstr()) == 0
}

fn osReadlink(view str path) : str? {
    unsafe { core.errnoPtr()[0] = 40; }
    null
}

fn osSymlink(view str target, view str link) : bool {
    unsafe { core.errnoPtr()[0] = 40; }
    false
}

fn osFsync(int fd) : bool unsafe { sysCommit(i32.wrap(fd)) == 0 }

fn osSetstat(view str path, int fd, view Attrs a) : bool unsafe {
    if (a.flags & ATTR_SIZE) != 0 {
        var f = fd;
        if f < 0 { f = int(sysOpen(path.cstr(), i32.wrap(O_WRONLY | O_BINARY), 0)); }
        if f < 0 { return false; }
        let r = sysChsize(i32.wrap(f), a.size);
        if fd < 0 { sysClose(i32.wrap(f)); }
        if r != 0 { return false; }
    }
    if (a.flags & ATTR_PERMISSIONS) != 0 && fd < 0 {
        // only the write bit means anything here
        if sysChmod(path.cstr(), i32.wrap((a.permissions & 0x92) != 0 ? 0x180 : 0x100)) != 0 { return false; }
    }
    if (a.flags & ATTR_ACMODTIME) != 0 {
        var [2]int t;   // struct __utimbuf64: actime, modtime
        t[0] = a.atime;
        t[1] = a.mtime;
        let tp = mem.cast<u8>(mem.addr(t));
        let r = fd >= 0 ? sysFutime(i32.wrap(fd), tp) : sysUtime(path.cstr(), tp);
        if r != 0 { return false; }
    }
    true
}

// statAttrs reads struct _stat64: mode (u16) at 6, size at 24, atime at
// 32, mtime at 40.
fn statAttrs(*u8 b, ref Attrs a) unsafe {
    a.flags = ATTR_SIZE | ATTR_PERMISSIONS | ATTR_ACMODTIME;
    a.permissions = int(mem.cast<u16>(mem.offset(b, 6))[0]);
    a.size = mem.cast<int>(mem.offset(b, 24))[0];
    a.atime = mem.cast<int>(mem.offset(b, 32))[0] & 0xffffffff;
    a.mtime = mem.cast<int>(mem.offset(b, 40))[0] & 0xffffffff;
}

fn osStat(view str path, bool follow, ref Attrs a) : bool unsafe {
    var [8]int buf;    // struct _stat64 is 56 bytes
    let b = mem.cast<u8>(mem.addr(buf));
    if sysStat(path.cstr(), b) != 0 { return false; }
    statAttrs(b, ref a);
    true
}

fn osFstat(int fd, ref Attrs a) : bool unsafe {
    var [8]int buf;
    let b = mem.cast<u8>(mem.addr(buf));
    if sysFstat(i32.wrap(fd), b) != 0 { return false; }
    statAttrs(b, ref a);
    true
}

// A listing: [0..8) the find handle, [8] whether data holds an unread
// entry, [16..) WIN32_FIND_DATAA (320 bytes; cFileName at 44).
fn osOpenDir(view str path) : *u8 unsafe {
    let d = core.calloc(1, 16 + 320);
    var pattern = path;
    if !pattern.endsWith("\\") && !pattern.endsWith("/") { pattern = pattern.concat("\\"); }
    pattern = pattern.concat("*");
    let h = sysFindFirst(pattern.cstr(), mem.offset(d, 16));
    if core.bitcast<int>(h) == -1 {
        core.errnoPtr()[0] = 2;
        core.free(d);
        return mem.null<u8>();
    }
    mem.cast<*u8>(d)[0] = h;
    d[8] = 1;
    d
}

fn osReadDir(*u8 d) : str? unsafe {
    if d[8] == 0 {
        if sysFindNext(mem.cast<*u8>(d)[0], mem.offset(d, 16)) == 0 { return null; }
    }
    d[8] = 0;
    let name = mem.offset(d, 16 + 44);
    core.strFromBytes(name, core.strlen(name))
}

fn osCloseDir(*u8 d) unsafe {
    sysFindClose(mem.cast<*u8>(d)[0]);
    core.free(d);
}

fn osErrnoStatus(int e) : int {
    if e == 2 || e == 20 { return NO_SUCH_FILE; }
    if e == 1 || e == 13 || e == 30 { return PERMISSION_DENIED; }
    if e == 40 { return OP_UNSUPPORTED; }
    FAILURE
}
