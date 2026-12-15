// fs: files and directories.

// The calls on paths (sysOpen, sysUnlink, sysMkdir, sysRmdir, sysAccess,
// sysChmod, sysRename, sysStat, sysListDir, sysRealPath, sysSetTimes,
// sysChown, sysSyncDir), on descriptors (c_close, c_lseek, sysFsync) and
// the open flags are per OS: fs_unix.bi, fs_linux.bi, fs_darwin.bi and
// fs_windows.bi. On Windows paths go to the wide (UTF-16) calls, so any
// path works, not only those in the code page.

@cname("strerror") extern c fn c_strerror(i32 e) : *u8;

enum IoError {
    NotFound(str path),
    PermissionDenied(str path),
    Exists(str path),
    Other(str message),
}

fn errnoValue() : i32 unsafe { core.errnoPtr()[0] }

fn ioError(str path) : IoError unsafe {
    let e = errnoValue();
    if e == 2 { return IoError.NotFound(path); }
    if e == 1 || e == 13 { return IoError.PermissionDenied(path); }
    if e == 17 { return IoError.Exists(path); }
    let m = c_strerror(e);
    IoError.Other("{path}: {core.strFromBytes(m, core.strlen(m))}")
}

// Mode is how open opens a file: read, write (created or emptied), append
// (created), readWrite (created, kept), or createNew (write a file that
// must not exist yet: Exists otherwise, which makes it a lock or the first
// step of an atomic write).
enum Mode { read, write, append, readWrite, createNew }

// File is an open file descriptor. Close it with close() (or defer).
struct File {
    priv i32 fd;
    priv str path;
}

impl File {
    fn read(ref self, ref List<u8> buf, int max) : int ! IoError unsafe {
        if max <= 0 { return 0; }
        // read straight into the list's room, not through a zeroed local
        // and a push per byte (#301)
        ref buf.reserve(max);
        let d = buf.asSlice().data();
        let n = core.read(self.fd, mem.offset(d, buf.len()), max);
        if n < 0 { return ioError(self.path); }
        mem.write(mem.addr(buf), 0, List<u8>.fromRaw(d, buf.len() + n, buf.capacity()));
        n
    }

    // write writes all of s at the file's position.
    fn write(ref self, view str s) : void ! IoError unsafe { ref self.writeRaw(s.cstr(), s.len) }

    // writeBytes writes all of data at the file's position, without
    // making a str of it first.
    fn writeBytes(ref self, view List<u8> data) : void ! IoError unsafe {
        let d = data.asSlice();
        ref self.writeRaw(d.data(), d.len())
    }

    // writeSlice writes all of the bytes s views (part of a list, say).
    fn writeSlice(ref self, Slice<u8> s) : void ! IoError unsafe { ref self.writeRaw(s.data(), s.len()) }

    // writeRaw writes n bytes at p.
    unsafe fn writeRaw(ref self, *u8 p, int n) : void ! IoError {
        var off = 0;
        while off < n {
            let w = core.write(self.fd, mem.offset(p, off), n - off);
            if w < 0 { return ioError(self.path); }
            off += w;
        }
    }

    fn readAll(ref self) : str ! IoError unsafe {
        var b = StrBuf.new();
        // a heap buffer, not a [65536]u8 local zeroed on every call (#301)
        let tmp = List<u8>.withCapacity(65536);
        let tp = tmp.asSlice().data();
        loop {
            let n = core.read(self.fd, tp, 65536);
            if n < 0 { return ioError(self.path); }
            if n == 0 { break; }
            ref b.writeBytes(tp, n);
        }
        ref b.take()
    }

    // seek moves the file's position to offset bytes from its start (reads
    // and writes go on from there) and returns it.
    fn seek(ref self, int offset) : int ! IoError unsafe {
        let r = c_lseek(self.fd, offset, 0);
        if r < 0 { return ioError(self.path); }
        r
    }

    // position is the file's position, in bytes from its start.
    fn position(ref self) : int ! IoError unsafe {
        let r = c_lseek(self.fd, 0, 1);
        if r < 0 { return ioError(self.path); }
        r
    }

    // sync writes the file's data and metadata through to the disk
    // (fsync; _commit on Windows).
    fn sync(ref self) : void ! IoError unsafe {
        if sysFsync(self.fd) != 0 { return ioError(self.path); }
    }

    fn close(ref self) unsafe {
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
    }
}

// open opens a file; one it creates gets the permission bits perm (less
// the umask; on Windows only whether the owner may write counts).
fn open(str path, Mode mode = .read, int perm = 420) : File ! IoError unsafe {
    let i32 flags = match mode {
        read => O_RDONLY | O_BINARY,
        write => O_WRONLY | O_CREAT | O_TRUNC | O_BINARY,
        append => O_WRONLY | O_CREAT | O_APPEND | O_BINARY,
        readWrite => O_RDWR | O_CREAT | O_BINARY,
        createNew => O_WRONLY | O_CREAT | O_EXCL | O_BINARY,
    };
    let fd = sysOpen(path, flags, i32.wrap(perm));
    if fd < 0 { return ioError(path); }
    File { fd: fd, path: path }
}

// read returns a file's bytes.
fn read(str path) : List<u8> ! IoError unsafe {
    let fd = sysOpen(path, O_RDONLY | O_BINARY, 0);
    if fd < 0 { return ioError(path); }
    let size = c_lseek(fd, 0, 2);
    c_lseek(fd, 0, 0);
    var cap = size > 0 ? size : 4096;
    var data = mem.alloc<u8>(cap);
    var n = 0;
    loop {
        if n == cap {
            cap *= 2;
            data = mem.realloc(data, cap);
        }
        let r = core.read(fd, mem.offset(data, n), cap - n);
        if r < 0 {
            c_close(fd);
            mem.free(data);
            return ioError(path);
        }
        if r == 0 { break; }
        n += r;
    }
    c_close(fd);
    List<u8>.fromRaw(data, n, cap)
}

// readText returns a file's contents as a str.
fn readText(str path) : str ! IoError {
    var f = open(path)?;
    defer ref f.close();
    ref f.readAll()
}

fn writeBytesTo(str path, *u8 p, int n, i32 flags) : void ! IoError unsafe {
    let fd = sysOpen(path, flags, 420);
    if fd < 0 { return ioError(path); }
    var off = 0;
    while off < n {
        let w = core.write(fd, mem.offset(p, off), n - off);
        if w < 0 {
            c_close(fd);
            return ioError(path);
        }
        off += w;
    }
    c_close(fd);
}

// write replaces a file's contents with text.
fn write(str path, str text) : void ! IoError { writeBytesTo(path, text.cstr(), text.len, O_WRONLY | O_CREAT | O_TRUNC | O_BINARY) }

fn append(str path, str text) : void ! IoError { writeBytesTo(path, text.cstr(), text.len, O_WRONLY | O_CREAT | O_APPEND | O_BINARY) }

fn writeBytes(str path, view List<u8> data) : void ! IoError unsafe {
    let s = data.asSlice();
    writeBytesTo(path, s.data(), s.len, O_WRONLY | O_CREAT | O_TRUNC | O_BINARY)
}

fn exists(str path) : bool unsafe { sysAccess(path) == 0 }

// remove deletes a file (or a symbolic link, not what it points to).
fn remove(str path) : void ! IoError unsafe {
    if sysUnlink(path) != 0 { return ioError(path); }
}

// setExecutable makes a file readable and executable by everyone and
// writable by its owner (mode 0755). On Windows it does nothing.
fn setExecutable(str path) : void ! IoError unsafe {
    if sysChmod(path, 493, true) != 0 { return ioError(path); }
}

// chmod sets a path's permission bits (0o7777). On Windows only the
// owner's write bit counts: without it the file is read-only.
fn chmod(str path, int mode) : void ! IoError unsafe {
    if sysChmod(path, i32.wrap(mode & 4095), false) != 0 { return ioError(path); }
}

// chown sets a path's owner and group (-1 keeps one); following a final
// symbolic link. Windows has no such ids: an error there.
fn chown(str path, int uid, int gid) : void ! IoError unsafe {
    if sysChown(path, uid, gid) != 0 { return ioError(path); }
}

// makeDir makes a directory with the permission bits perm (less the
// umask; not used on Windows). Its parent must exist.
fn makeDir(str path, int perm = 493) : void ! IoError unsafe {
    if sysMkdir(path, i32.wrap(perm)) != 0 { return ioError(path); }
}

// makeDirAll makes a directory and the parents it lacks; ones that exist
// already are fine, a file in the way is not.
fn makeDirAll(str path, int perm = 493) : void ! IoError unsafe {
    if path.len == 0 { return; }
    if sysMkdir(path, i32.wrap(perm)) == 0 { return; }
    let e = errnoValue();
    if e == 17 {
        if isDirPath(path) { return; }
        return IoError.Exists(path);
    }
    if e != 2 { return ioError(path); }
    let parent = parentOf(path);
    if parent.len == 0 || parent == path { return ioError(path); }
    makeDirAll(parent, perm)?;
    if sysMkdir(path, i32.wrap(perm)) != 0 {
        if errnoValue() == 17 && isDirPath(path) { return; }
        return ioError(path);
    }
}

fn isDirPath(str path) : bool unsafe {
    var fi = FileInfo {};
    sysStat(path, true, ref fi) && fi.kind == .dir
}

// parentOf is path without its last element ("" when there is none);
// separators are "/" and, on Windows, "\" too.
fn parentOf(view str path) : str {
    var end = path.len;
    while end > 1 && isSep(path.byteAt(end - 1)) { end -= 1; }
    while end > 0 && !isSep(path.byteAt(end - 1)) { end -= 1; }
    while end > 1 && isSep(path.byteAt(end - 1)) { end -= 1; }
    path.sub(0, end)
}

fn isSep(u8 c) : bool { c == 47 || (WINDOWS_PATHS && c == 92) }

// removeDir removes an empty directory.
fn removeDir(str path) : void ! IoError unsafe {
    if sysRmdir(path) != 0 { return ioError(path); }
}

// removeAll removes a file, or a directory with everything in it, without
// following symbolic links. A path that does not exist is NotFound. On
// Windows a read-only file or directory goes too, as git's objects are.
fn removeAll(str path) : void ! IoError unsafe {
    var fi = FileInfo {};
    if !sysStat(path, false, ref fi) { return ioError(path); }
    if fi.kind != .dir {
        if removeEntry(path, fi, false) != 0 { return ioError(path); }
        return;
    }
    for name in listDir(path)? { removeAll(joinPath(path, name))?; }
    if removeEntry(path, fi, true) != 0 { return ioError(path); }
}

// Windows refuses to remove a read-only entry: clear the attribute and try
// again, putting it back (and the first errno) if that fails too
fn removeEntry(str path, view FileInfo fi, bool dir) : i32 unsafe {
    let r = dir ? sysRmdir(path) : sysUnlink(path);
    if r == 0 || !WINDOWS_PATHS || errnoValue() != 13 || (fi.mode & 128) != 0 { return r; }
    let e = errnoValue();
    if sysChmod(path, 438, false) == 0 {
        if (dir ? sysRmdir(path) : sysUnlink(path)) == 0 { return 0; }
        let _ = sysChmod(path, i32.wrap(fi.mode), false);
    }
    core.errnoPtr()[0] = e;
    -1
}

fn joinPath(view str dir, view str name) : str {
    if dir.len > 0 && isSep(dir.byteAt(dir.len - 1)) { return dir.concat(name); }
    "{dir}/{name}"
}

// rename moves a file or directory, replacing a file at to (atomically on
// one file system, as rename(2) and MoveFileEx do).
fn rename(str from, str to) : void ! IoError unsafe {
    if sysRename(from, to) != 0 { return ioError(from); }
}

// symlink makes a symbolic link at link that points to target. On
// Windows that needs Developer Mode or the privilege to make links.
fn symlink(str target, str link) : void ! IoError unsafe {
    if sysSymlink(target, link) != 0 { return ioError(link); }
}

// readLink is the target a symbolic link points to.
fn readLink(str path) : str ! IoError unsafe {
    match sysReadLink(path) {
        null => ioError(path),
        p => p,
    }
}

// realPath is path made absolute, with symbolic links and "." and ".."
// resolved; it must exist.
fn realPath(str path) : str ! IoError unsafe {
    match sysRealPath(path) {
        null => ioError(path),
        p => p,
    }
}

// setTimes sets a path's access and modification times, in nanoseconds
// since 1970 (following a final symbolic link).
fn setTimes(str path, int atimeNanos, int mtimeNanos) : void ! IoError unsafe {
    if sysSetTimes(path, atimeNanos, mtimeNanos) != 0 { return ioError(path); }
}

// syncDir writes a directory's entries through to the disk, so a file
// created or renamed in it survives a crash (fsync on the directory; on
// Windows there is nothing to do).
fn syncDir(str path) : void ! IoError unsafe {
    if sysSyncDir(path) != 0 { return ioError(path); }
}

// FileKind is what a path names.
enum FileKind { file, dir, symlink, other }

// FileInfo is what stat and lstat tell about a path. Times are nanoseconds
// since 1970. On Windows: mode is 0o444 or 0o666 (0o555 or 0o777 for
// directories) by the read-only attribute, inode the file index, device
// the volume serial number, and uid and gid 0.
struct FileInfo {
    FileKind kind = .other;
    int size = 0;
    int mode = 0;
    int mtimeNanos = 0;
    int atimeNanos = 0;
    int inode = 0;
    int device = 0;
    int nlink = 0;
    int uid = 0;
    int gid = 0;
}

impl FileInfo {
    fn isDir(view self) : bool { self.kind == .dir }
    fn isFile(view self) : bool { self.kind == .file }
    fn isSymlink(view self) : bool { self.kind == .symlink }
}

// stat describes path, following symbolic links; lstat describes a
// symbolic link itself.
fn stat(str path) : FileInfo ! IoError unsafe {
    var fi = FileInfo {};
    if !sysStat(path, true, ref fi) { return ioError(path); }
    fi
}

fn lstat(str path) : FileInfo ! IoError unsafe {
    var fi = FileInfo {};
    if !sysStat(path, false, ref fi) { return ioError(path); }
    fi
}

// kindOfMode is the kind in a POSIX st_mode.
fn kindOfMode(int m) : FileKind {
    let t = m & 61440;
    if t == 32768 { return .file; }
    if t == 16384 { return .dir; }
    if t == 40960 { return .symlink; }
    .other
}

// listDir returns the names in a directory (without . and ..), sorted.
fn listDir(str path) : List<str> ! IoError unsafe {
    var out = List<str>();
    if !sysListDir(path, ref out) { return ioError(path); }
    ref out.sort();
    out
}
