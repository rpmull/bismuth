// fs: files and directories.

// The C calls (c_open, c_close, c_unlink, c_mkdir, c_access, c_chmod, c_lseek), the
// open flags and directory listing (dirOpen, dirNext, dirClose) are per OS:
// fs_unix.bi, fs_linux.bi, fs_darwin.bi and fs_windows.bi.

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
    if e == 13 { return IoError.PermissionDenied(path); }
    if e == 17 { return IoError.Exists(path); }
    let m = c_strerror(e);
    IoError.Other("{path}: {core.strFromBytes(m, core.strlen(m))}")
}

enum Mode { read, write, append, readWrite }

// File is an open file descriptor. Close it with close() (or defer).
struct File {
    priv i32 fd;
    priv str path;
}

impl File {
    fn read(ref self, ref List<u8> buf, int max) : int ! IoError unsafe {
        ref buf.reserve(max);
        var [4096]u8 tmp;
        let want = max < 4096 ? max : 4096;
        let n = core.read(self.fd, mem.cast<u8>(mem.addr(tmp)), want);
        if n < 0 { return ioError(self.path); }
        var i = 0;
        while i < n {
            ref buf.push(tmp[i]);
            i += 1;
        }
        n
    }

    fn write(ref self, view str s) : void ! IoError unsafe {
        var off = 0;
        let n = s.len;
        while off < n {
            let w = core.write(self.fd, mem.offset(s.cstr(), off), n - off);
            if w < 0 { return ioError(self.path); }
            off += w;
        }
    }

    fn readAll(ref self) : str ! IoError unsafe {
        var b = StrBuf.new();
        var [65536]u8 tmp;
        loop {
            let n = core.read(self.fd, mem.cast<u8>(mem.addr(tmp)), 65536);
            if n < 0 { return ioError(self.path); }
            if n == 0 { break; }
            ref b.writeBytes(mem.cast<u8>(mem.addr(tmp)), n);
        }
        ref b.take()
    }

    fn close(ref self) unsafe {
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
    }
}

fn open(str path, Mode mode = .read) : File ! IoError unsafe {
    let i32 flags = match mode {
        read => O_RDONLY | O_BINARY,
        write => O_WRONLY | O_CREAT | O_TRUNC | O_BINARY,
        append => O_WRONLY | O_CREAT | O_APPEND | O_BINARY,
        readWrite => O_RDWR | O_CREAT | O_BINARY,
    };
    let fd = c_open(path.cstr(), flags, 420);
    if fd < 0 { return ioError(path); }
    File { fd: fd, path: path }
}

// read returns a file's bytes.
fn read(str path) : List<u8> ! IoError unsafe {
    let fd = c_open(path.cstr(), O_RDONLY | O_BINARY, 0);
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
    let fd = c_open(path.cstr(), flags, 420);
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

fn exists(str path) : bool unsafe { c_access(path.cstr(), 0) == 0 }

fn remove(str path) : void ! IoError unsafe {
    if c_unlink(path.cstr()) != 0 { return ioError(path); }
}

// setExecutable makes a file readable and executable by everyone and
// writable by its owner (mode 0755). On Windows it does nothing.
fn setExecutable(str path) : void ! IoError unsafe {
    if c_chmod(path.cstr(), 493) != 0 { return ioError(path); }
}

fn makeDir(str path) : void ! IoError unsafe {
    if c_mkdir(path.cstr(), 493) != 0 { return ioError(path); }
}

// listDir returns the names in a directory (without . and ..).
fn listDir(str path) : List<str> ! IoError unsafe {
    let d = dirOpen(path);
    if mem.isNull(d) { return ioError(path); }
    var out = List<str>();
    loop {
        let name = dirNext(d);
        if mem.isNull(name) { break; }
        let s = core.strFromBytes(name, core.strlen(name));
        if s != "." && s != ".." { ref out.push(s); }
    }
    dirClose(d);
    ref out.sort();
    out
}
