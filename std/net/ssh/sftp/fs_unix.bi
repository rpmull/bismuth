// The SFTP server's file system calls on Linux and macOS: POSIX, with
// stat's layout, the open flags and readdir in fs_linux.bi and
// fs_darwin.bi.

@cname("open") extern c fn sysOpen(*u8 path, i32 flags, ...) : i32;
@cname("close") extern c fn sysClose(i32 fd) : i32;
@cname("pread") extern c fn sysPread(i32 fd, *u8 buf, int n, int off) : int;
@cname("pwrite") extern c fn sysPwrite(i32 fd, *u8 buf, int n, int off) : int;
@cname("write") extern c fn sysWrite(i32 fd, *u8 buf, int n) : int;
@cname("unlink") extern c fn sysUnlink(*u8 path) : i32;
@cname("mkdir") extern c fn sysMkdir(*u8 path, i32 mode) : i32;
@cname("rmdir") extern c fn sysRmdir(*u8 path) : i32;
@cname("rename") extern c fn sysRename(*u8 from, *u8 to) : i32;
@cname("link") extern c fn sysLink(*u8 from, *u8 to) : i32;
@cname("readlink") extern c fn sysReadlink(*u8 path, *u8 buf, int n) : int;
@cname("symlink") extern c fn sysSymlink(*u8 target, *u8 link) : i32;
@cname("chmod") extern c fn sysChmod(*u8 path, i32 mode) : i32;
@cname("fchmod") extern c fn sysFchmod(i32 fd, i32 mode) : i32;
@cname("chown") extern c fn sysChown(*u8 path, u32 uid, u32 gid) : i32;
@cname("fchown") extern c fn sysFchown(i32 fd, u32 uid, u32 gid) : i32;
@cname("truncate") extern c fn sysTruncate(*u8 path, int size) : i32;
@cname("ftruncate") extern c fn sysFtruncate(i32 fd, int size) : i32;
@cname("utimes") extern c fn sysUtimes(*u8 path, *u8 times) : i32;
@cname("futimes") extern c fn sysFutimes(i32 fd, *u8 times) : i32;
@cname("fsync") extern c fn sysFsync(i32 fd) : i32;
@cname("closedir") extern c fn sysClosedir(*u8 d) : i32;

fn osErrno() : int unsafe { int(core.errnoPtr()[0]) }

// osOpen opens path with SFTP pflags; the descriptor, or -1.
fn osOpen(view str path, int pflags, int mode) : int unsafe {
    var f = 0;
    if (pflags & READ) != 0 && (pflags & WRITE) != 0 {
        f = O_RDWR;
    } else if (pflags & WRITE) != 0 {
        f = O_WRONLY;
    }
    if (pflags & APPEND) != 0 { f |= O_APPEND; }
    if (pflags & CREATE) != 0 { f |= O_CREAT; }
    if (pflags & TRUNCATE) != 0 { f |= O_TRUNC; }
    if (pflags & EXCLUSIVE) != 0 { f |= O_EXCL; }
    int(sysOpen(path.cstr(), i32.wrap(f | O_CLOEXEC), i32.wrap(mode)))
}

fn osClose(int fd) unsafe { sysClose(i32.wrap(fd)); }

fn osPread(int fd, *u8 p, int n, int off) : int unsafe { sysPread(i32.wrap(fd), p, n, off) }

fn osPwrite(int fd, *u8 p, int n, int off) : int unsafe { sysPwrite(i32.wrap(fd), p, n, off) }

// osAppend writes n bytes at the end of a file opened with O_APPEND.
fn osAppend(int fd, *u8 p, int n) : int unsafe {
    var put = 0;
    while put < n {
        let r = sysWrite(i32.wrap(fd), mem.offset(p, put), n - put);
        if r <= 0 { return -1; }
        put += r;
    }
    put
}

fn osRemove(view str path) : bool unsafe { sysUnlink(path.cstr()) == 0 }
fn osMkdir(view str path, int mode) : bool unsafe { sysMkdir(path.cstr(), i32.wrap(mode)) == 0 }
fn osRmdir(view str path) : bool unsafe { sysRmdir(path.cstr()) == 0 }

// osRename renames; without overwrite an existing target is an error, as
// SFTP version 3 asks (a hard link and an unlink, as OpenSSH does).
fn osRename(view str from, view str to, bool overwrite) : bool unsafe {
    if overwrite { return sysRename(from.cstr(), to.cstr()) == 0; }
    if sysLink(from.cstr(), to.cstr()) == 0 { return sysUnlink(from.cstr()) == 0; }
    let e = osErrno();
    // file systems without hard links, and directories: check, then rename
    if e == 17 { return false; }
    var a = Attrs {};
    if osStat(to, false, ref a) {
        core.errnoPtr()[0] = 17;
        return false;
    }
    sysRename(from.cstr(), to.cstr()) == 0
}

fn osReadlink(view str path) : str? unsafe {
    var [4096]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    let n = sysReadlink(path.cstr(), p, 4096);
    if n < 0 { return null; }
    core.strFromBytes(p, n)
}

fn osSymlink(view str target, view str link) : bool unsafe { sysSymlink(target.cstr(), link.cstr()) == 0 }

fn osFsync(int fd) : bool unsafe { sysFsync(i32.wrap(fd)) == 0 }

// osSetstat applies the attributes whose flags are set, to a path or (fd
// >= 0) an open file.
fn osSetstat(view str path, int fd, view Attrs a) : bool unsafe {
    if (a.flags & ATTR_SIZE) != 0 {
        let r = fd >= 0 ? sysFtruncate(i32.wrap(fd), a.size) : sysTruncate(path.cstr(), a.size);
        if r != 0 { return false; }
    }
    if (a.flags & ATTR_PERMISSIONS) != 0 {
        let m = i32.wrap(a.permissions & 0xfff);
        let r = fd >= 0 ? sysFchmod(i32.wrap(fd), m) : sysChmod(path.cstr(), m);
        if r != 0 { return false; }
    }
    if (a.flags & ATTR_ACMODTIME) != 0 {
        var [4]int tv;   // two struct timevals
        tv[0] = a.atime;
        tv[1] = 0;
        tv[2] = a.mtime;
        tv[3] = 0;
        let tp = mem.cast<u8>(mem.addr(tv));
        let r = fd >= 0 ? sysFutimes(i32.wrap(fd), tp) : sysUtimes(path.cstr(), tp);
        if r != 0 { return false; }
    }
    if (a.flags & ATTR_UIDGID) != 0 {
        let r = fd >= 0 ? sysFchown(i32.wrap(fd), u32.wrap(a.uid), u32.wrap(a.gid)) : sysChown(path.cstr(), u32.wrap(a.uid), u32.wrap(a.gid));
        if r != 0 { return false; }
    }
    true
}

fn osOpenDir(view str path) : *u8 unsafe { sysOpendir(path.cstr()) }

// osReadDir is the next name in a listing, or null at its end.
fn osReadDir(*u8 d) : str? unsafe {
    let e = sysReaddir(d);
    if mem.isNull(e) { return null; }
    let name = mem.offset(e, DIRENT_NAME);
    core.strFromBytes(name, core.strlen(name))
}

fn osCloseDir(*u8 d) unsafe { sysClosedir(d); }

// osErrnoStatus maps an errno to an SFTP status.
fn osErrnoStatus(int e) : int {
    if e == 2 || e == 20 { return NO_SUCH_FILE; }
    if e == 1 || e == 13 || e == 30 { return PERMISSION_DENIED; }
    FAILURE
}
