// fs on Windows: paths go to the wide (UTF-16) calls, so names outside the
// code page work. Files open with CreateFileW, sharing read, write and
// delete as Rust's File::open does (so a rename or delete over a file
// being read works), and become Universal C Runtime descriptors (binary
// mode) through _open_osfhandle; kernel32 does the rest. Win32 errors
// become errno values (setErrno), which fs.ioError reads.

@cname("_open_osfhandle") extern c fn c_open_osfhandle(int h, i32 flags) : i32;
@cname("_close") extern c fn c_close(i32 fd) : i32;
@cname("_wunlink") extern c fn c_wunlink(*u16 path) : i32;
@cname("_wmkdir") extern c fn c_wmkdir(*u16 path) : i32;
@cname("_wrmdir") extern c fn c_wrmdir(*u16 path) : i32;
@cname("_waccess") extern c fn c_waccess(*u16 path, i32 mode) : i32;
@cname("_wchmod") extern c fn c_wchmod(*u16 path, i32 mode) : i32;
@cname("_lseeki64") extern c fn c_lseek(i32 fd, int off, i32 whence) : int;
@cname("_commit") extern c fn c_commit(i32 fd) : i32;
@cname("_chsize_s") extern c fn c_chsize_s(i32 fd, int n) : i32;

@link("kernel32") extern c fn CreateFileW(*u16 name, u32 access, u32 share, *u8 attrs, u32 disposition, u32 flags, int template) : int;
@link("kernel32") extern c fn CloseHandle(int h) : i32;
@link("kernel32") extern c fn GetFileInformationByHandle(int h, *u8 info) : i32;
@link("kernel32") extern c fn GetFileInformationByHandleEx(int h, i32 class, *u8 info, u32 size) : i32;
@link("kernel32") extern c fn GetFileAttributesW(*u16 name) : u32;
@link("kernel32") extern c fn RemoveDirectoryW(*u16 name) : i32;
@link("kernel32") extern c fn MoveFileExW(*u16 from, *u16 to, u32 flags) : i32;
@link("kernel32") extern c fn SetFileInformationByHandle(int h, i32 class, *u8 info, u32 size) : i32;
@link("kernel32") extern c fn GetFullPathNameW(*u16 name, u32 n, *u16 buf, *u16 part) : u32;
@link("kernel32") extern c fn SetFileTime(int h, *int created, *int accessed, *int written) : i32;
@link("kernel32") extern c fn GetFinalPathNameByHandleW(int h, *u16 buf, u32 n, u32 flags) : u32;
@link("kernel32") extern c fn FindFirstFileW(*u16 pattern, *u8 data) : int;
@link("kernel32") extern c fn FindNextFileW(int h, *u8 data) : i32;
@link("kernel32") extern c fn FindClose(int h) : i32;
@link("kernel32") extern c fn GetLastError() : u32;
@link("kernel32") extern c fn CreateSymbolicLinkW(*u16 link, *u16 target, u32 flags) : u8;
@link("kernel32") extern c fn DeviceIoControl(int h, u32 code, *u8 inBuf, u32 inSize, *u8 outBuf, u32 outSize, *u32 got, *u8 overlapped) : i32;
@link("kernel32") extern c fn MultiByteToWideChar(u32 cp, u32 flags, *u8 src, i32 n, *u16 dst, i32 cap) : i32;
@link("kernel32") extern c fn WideCharToMultiByte(u32 cp, u32 flags, *u16 src, i32 n, *u8 dst, i32 cap, *u8 deflt, *i32 used) : i32;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_APPEND = 8;
const O_CREAT = 256;
const O_TRUNC = 512;
const O_EXCL = 1024;
const O_BINARY = 32768;
const O_NOINHERIT = 128;
const WINDOWS_PATHS = true;

const INVALID_HANDLE = -1;
const SHARE_ALL = 7;                  // FILE_SHARE_READ | WRITE | DELETE
const CREATE_NEW = 1;
const CREATE_ALWAYS = 2;
const OPEN_EXISTING = 3;
const OPEN_ALWAYS = 4;
const TRUNCATE_EXISTING = 5;
const GENERIC_READ = 2147483648;
const GENERIC_WRITE = 1073741824;
const ACCESS_DELETE = 65536;
const ATTR_NORMAL = 128;
const FLAG_BACKUP_SEMANTICS = 33554432;  // needed to open a directory
const FLAG_OPEN_REPARSE_POINT = 2097152; // the link, not its target
const ATTR_READONLY = 1;
const ATTR_DIRECTORY = 16;
const ATTR_REPARSE_POINT = 1024;
// FILETIME counts 100 ns ticks since 1601
const FILETIME_1970 = 116444736000000000;

// wideZ converts UTF-8 to UTF-16 with a NUL after it, in a buffer the
// caller frees.
fn wideZ(view str s) : *u16 unsafe {
    let n = s.len;
    let k = n == 0 ? 0 : int(MultiByteToWideChar(65001, 0, s.cstr(), i32.wrap(n), mem.null<u16>(), 0));
    let w = mem.alloc<u16>(k + 1);
    if k > 0 { MultiByteToWideChar(65001, 0, s.cstr(), i32.wrap(n), w, i32.wrap(k)); }
    w[k] = 0;
    w
}

// narrowZ converts a NUL-terminated UTF-16 string to UTF-8.
fn narrowZ(*u16 w) : str unsafe {
    var n = 0;
    while w[n] != 0 { n += 1; }
    if n == 0 { return ""; }
    let k = int(WideCharToMultiByte(65001, 0, w, i32.wrap(n), mem.null<u8>(), 0, mem.null<u8>(), mem.null<i32>()));
    let tmp = core.malloc(k + 1);
    WideCharToMultiByte(65001, 0, w, i32.wrap(n), tmp, i32.wrap(k), mem.null<u8>(), mem.null<i32>());
    let s = core.strFromBytes(tmp, k);
    core.free(tmp);
    s
}

// setErrno turns the last Win32 error into the errno fs.ioError reads.
fn setErrno() unsafe { setErrnoFrom(GetLastError()); }

fn setErrnoFrom(u32 code) unsafe {
    let e = int(code);
    var v = 5;                                     // EIO
    if e == 2 || e == 3 || e == 15 || e == 53 || e == 67 || e == 161 || e == 206 { v = 2; }   // ENOENT
    if e == 4 { v = 24; }                          // EMFILE
    if e == 87 || e == 123 { v = 22; }             // EINVAL
    if e == 5 || e == 32 || e == 33 { v = 13; }    // EACCES
    if e == 80 || e == 183 { v = 17; }             // EEXIST
    if e == 145 { v = 41; }                        // ENOTEMPTY
    if e == 267 { v = 20; }                        // ENOTDIR
    if e == 17 { v = 18; }                         // EXDEV
    errnoPtr()[0] = i32.wrap(v);
}

// sysOpen opens a file as _wopen would (the same access, creation and
// read-only attribute for flags and mode), but shares delete as well as
// read and write, and the handle is not inherited by child processes.
fn sysOpen(view str path, i32 flags, i32 mode) : i32 unsafe {
    let f = int(flags);
    let rw = f & 3;
    let access = rw == O_RDWR ? GENERIC_READ | GENERIC_WRITE : (rw == O_WRONLY ? GENERIC_WRITE : GENERIC_READ);
    let creat = (f & O_CREAT) != 0;
    let trunc = (f & O_TRUNC) != 0;
    var disposition = OPEN_EXISTING;
    if creat && (f & O_EXCL) != 0 {
        disposition = CREATE_NEW;
    } else if creat && trunc {
        disposition = CREATE_ALWAYS;
    } else if creat {
        disposition = OPEN_ALWAYS;
    } else if trunc {
        disposition = TRUNCATE_EXISTING;
    }
    // a file created without the owner's write bit is read-only
    let attrs = creat && (int(mode) & 128) == 0 ? ATTR_READONLY : ATTR_NORMAL;
    let w = wideZ(path);
    let h = CreateFileW(w, u32.wrap(access), SHARE_ALL, mem.null<u8>(), u32.wrap(disposition), u32.wrap(attrs), 0);
    mem.free(w);
    if h == INVALID_HANDLE {
        setErrno();
        return -1;
    }
    let fd = c_open_osfhandle(h, i32.wrap((f & O_APPEND) | O_BINARY | O_NOINHERIT));
    if fd < 0 { CloseHandle(h); }
    fd
}

// sysUnlink removes a file; a symbolic link or junction to a directory is
// a directory to Windows, so it goes through RemoveDirectoryW.
fn sysUnlink(view str path) : i32 unsafe {
    let w = wideZ(path);
    defer mem.free(w);
    if c_wunlink(w) == 0 { return 0; }
    let a = GetFileAttributesW(w);
    if a != u32.wrap(-1) && (int(a) & ATTR_DIRECTORY) != 0 && (int(a) & ATTR_REPARSE_POINT) != 0 {
        if RemoveDirectoryW(w) != 0 { return 0; }
        setErrno();
    }
    -1
}

fn sysMkdir(view str path, i32 mode) : i32 unsafe {
    let w = wideZ(path);
    let r = c_wmkdir(w);
    mem.free(w);
    r
}

fn sysRmdir(view str path) : i32 unsafe {
    let w = wideZ(path);
    let r = c_wrmdir(w);
    mem.free(w);
    r
}

fn sysAccess(view str path) : i32 unsafe {
    let w = wideZ(path);
    let r = c_waccess(w, 0);
    mem.free(w);
    r
}

// sysChmod: Windows decides what runs by extension (exec does nothing);
// otherwise the owner's write bit sets or clears the read-only attribute.
fn sysChmod(view str path, i32 mode, bool exec) : i32 unsafe {
    if exec { return 0; }
    let w = wideZ(path);
    let r = c_wchmod(w, i32.wrap((int(mode) & 128) != 0 ? 384 : 256));
    mem.free(w);
    r
}

fn sysChown(view str path, int uid, int gid) : i32 unsafe {
    errnoPtr()[0] = 40;   // ENOSYS: Windows has no owner ids
    -1
}

// sysRename renames as Rust's fs::rename does: through a handle to from
// (opened sharing everything, the link itself if it is one) with
// FileRenameInfoEx and FILE_RENAME_FLAG_POSIX_SEMANTICS, so a file another
// process has open (sharing delete) can be replaced; FileRenameInfo where
// the system lacks that (before Windows 10 1607, or the file system), and
// MoveFileExW where renaming by handle can't be done at all (another
// volume, a file system without it).
fn sysRename(view str from, view str to) : i32 unsafe {
    let f = wideZ(from);
    let t = wideZ(to);
    defer {
        mem.free(f);
        mem.free(t);
    }
    let r = renameByHandle(f, to);
    if r == 0 { return 0; }
    // ERROR_NOT_SAME_DEVICE, ERROR_INVALID_PARAMETER, ERROR_NOT_SUPPORTED,
    // ERROR_INVALID_FUNCTION, or no handle to rename by
    if r == 17 || r == 87 || r == 50 || r == 1 || r == -1 {
        // MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED
        if MoveFileExW(f, t, 3) != 0 { return 0; }
        setErrno();
        return -1;
    }
    setErrnoFrom(u32.wrap(r));
    -1
}

// renameByHandle answers 0 when it renamed, the Win32 error when the
// rename failed, or -1 when from could not be opened.
fn renameByHandle(*u16 from, view str to) : int unsafe {
    let h = CreateFileW(from, u32.wrap(ACCESS_DELETE), SHARE_ALL, mem.null<u8>(), OPEN_EXISTING, u32.wrap(FLAG_BACKUP_SEMANTICS | FLAG_OPEN_REPARSE_POINT), 0);
    if h == INVALID_HANDLE { return -1; }
    defer CloseHandle(h);
    let target = verbatimPath(to);
    if target == null { return -1; }
    let w = wideZ(target);
    defer mem.free(w);
    var n = 0;
    while w[n] != 0 { n += 1; }
    // FILE_RENAME_INFO: Flags (ReplaceIfExists in its first byte) at 0,
    // RootDirectory at 8, FileNameLength (bytes) at 16, FileName at 20
    let size = max(20 + n * 2 + 2, 24);
    let info = core.malloc(size);
    defer core.free(info);
    mem.copy(mem.offset(info, 20), mem.cast<u8>(w), n * 2 + 2);
    mem.cast<u32>(info)[0] = 3;                    // REPLACE_IF_EXISTS | POSIX_SEMANTICS
    mem.cast<int>(mem.offset(info, 8))[0] = 0;
    mem.cast<u32>(mem.offset(info, 16))[0] = u32.wrap(n * 2);
    if SetFileInformationByHandle(h, 22, info, u32.wrap(size)) != 0 { return 0; }   // FileRenameInfoEx
    var e = int(GetLastError());
    if e == 87 || e == 50 {
        mem.cast<u32>(info)[0] = 1;                // ReplaceIfExists
        if SetFileInformationByHandle(h, 3, info, u32.wrap(size)) != 0 { return 0; }   // FileRenameInfo
        e = int(GetLastError());
    }
    e
}

// verbatimPath makes path absolute with the "\\?\" prefix (UNC paths
// as "\\?\UNC\server\share"): FILE_RENAME_INFO needs a full path.
fn verbatimPath(view str path) : str? unsafe {
    if path.startsWith("\\\\?\\") || path.startsWith("\\\\.\\") { return path; }
    let w = wideZ(path);
    defer mem.free(w);
    var cap = 512;
    loop {
        let buf = mem.alloc<u16>(cap);
        let n = int(GetFullPathNameW(w, u32.wrap(cap), buf, mem.null<u16>()));
        if n == 0 {
            mem.free(buf);
            return null;
        }
        if n < cap {
            let full = narrowZ(buf);
            mem.free(buf);
            if full.startsWith("\\\\?\\") || full.startsWith("\\\\.\\") { return full; }
            if full.startsWith("\\\\") { return "\\\\?\\UNC\\".concat(full.sub(2, full.len)); }
            return "\\\\?\\".concat(full);
        }
        mem.free(buf);
        cap = n + 1;
    }
}

// sysSymlink makes a file or directory link, as target is now;
// SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE lets Developer Mode make one
// without the privilege.
fn sysSymlink(view str target, view str link) : i32 unsafe {
    let t = wideZ(target);
    let l = wideZ(link);
    defer {
        mem.free(t);
        mem.free(l);
    }
    var flags = 2;
    // a relative target is relative to the link's directory
    var at = target;
    if !(target.len > 1 && target.byteAt(1) == 58) && !(target.len > 0 && isSep(target.byteAt(0))) {
        let dir = parentOf(link);
        at = dir.len > 0 ? joinPath(dir, target) : target;
    }
    let aw = wideZ(at);
    let a = GetFileAttributesW(aw);
    mem.free(aw);
    if a != u32.wrap(-1) && (int(a) & ATTR_DIRECTORY) != 0 { flags |= 1; }
    if CreateSymbolicLinkW(l, t, u32.wrap(flags)) != 0 { return 0; }
    setErrno();
    -1
}

// sysReadLink reads a symbolic link's reparse data
// (FSCTL_GET_REPARSE_POINT): the tag at 0, then for a symlink the
// substitute and print names' offsets and lengths at 8..16 and the names
// from 20 (from 16 for a junction).
fn sysReadLink(view str path) : str? unsafe {
    let h = openHandle(path, 0, false);
    if h == INVALID_HANDLE { return null; }
    defer CloseHandle(h);
    let size = 16384;
    let buf = core.malloc(size);
    defer core.free(buf);
    var u32 got = 0;
    if DeviceIoControl(h, 589992, mem.null<u8>(), 0, buf, u32.wrap(size), mem.addr(got), mem.null<u8>()) == 0 {
        setErrno();
        return null;
    }
    let tag = u32At(buf, 0);
    var base = 0;
    if tag == 2684354572 { base = 20; } else if tag == 2684354563 { base = 16; } else {
        errnoPtr()[0] = 22;   // EINVAL: not a link
        return null;
    }
    // the print name, which has no "\??\" prefix; when a tool left it
    // empty, the substitute name without that prefix
    var off = int(mem.cast<u16>(mem.offset(buf, 12))[0]);
    var len = int(mem.cast<u16>(mem.offset(buf, 14))[0]) / 2;
    if len == 0 {
        off = int(mem.cast<u16>(mem.offset(buf, 8))[0]);
        len = int(mem.cast<u16>(mem.offset(buf, 10))[0]) / 2;
        let p = mem.cast<u16>(mem.offset(buf, base + off));
        if len >= 4 && p[0] == 92 && p[1] == 63 && p[2] == 63 && p[3] == 92 {
            off += 8;
            len -= 4;
        }
    }
    let w = mem.alloc<u16>(len + 1);
    let src = mem.cast<u16>(mem.offset(buf, base + off));
    var i = 0;
    while i < len {
        w[i] = src[i];
        i += 1;
    }
    w[len] = 0;
    let s = narrowZ(w);
    mem.free(w);
    s
}

fn sysFsync(i32 fd) : i32 unsafe { c_commit(fd) }

// sysFtruncate sets the size of an open file (_chsize_s also sets errno).
fn sysFtruncate(i32 fd, int n) : i32 unsafe { c_chsize_s(fd, n) == 0 ? i32(0) : i32(-1) }

fn sysSyncDir(view str path) : i32 { 0 }

// openHandle opens path for its attributes (directories too), the link
// itself when follow is unset; INVALID_HANDLE with errno set on failure.
fn openHandle(view str path, u32 access, bool follow) : int unsafe {
    let w = wideZ(path);
    let flags = FLAG_BACKUP_SEMANTICS | (follow ? 0 : FLAG_OPEN_REPARSE_POINT);
    let h = CreateFileW(w, access, SHARE_ALL, mem.null<u8>(), OPEN_EXISTING, u32.wrap(flags), 0);
    mem.free(w);
    if h == INVALID_HANDLE { setErrno(); }
    h
}

fn u32At(*u8 b, int off) : int unsafe { int(mem.cast<u32>(mem.offset(b, off))[0]) }

fn fileTimeNanos(*u8 b, int off) : int unsafe { (((u32At(b, off + 4) << 32) | u32At(b, off)) - FILETIME_1970) * 100 }

// sysStat reads BY_HANDLE_FILE_INFORMATION: attributes at 0, last access
// 12 and last write 20 (FILETIMEs), volume serial 28, size 32 (high) and
// 36 (low), links 40, file index 44 (high) and 48 (low).
fn sysStat(view str path, bool follow, ref FileInfo fi) : bool unsafe {
    let h = openHandle(path, 128, follow);   // FILE_READ_ATTRIBUTES
    if h == INVALID_HANDLE { return false; }
    defer CloseHandle(h);
    var [7]int info;
    let b = mem.cast<u8>(mem.addr(info));
    if GetFileInformationByHandle(h, b) == 0 {
        setErrno();
        return false;
    }
    let a = u32At(b, 0);
    fi.kind = (a & ATTR_DIRECTORY) != 0 ? FileKind.dir : FileKind.file;
    if !follow && (a & ATTR_REPARSE_POINT) != 0 {
        // FILE_ATTRIBUTE_TAG_INFO: attributes, then the reparse tag
        var [1]int tag;
        if GetFileInformationByHandleEx(h, 9, mem.cast<u8>(mem.addr(tag)), 8) != 0 {
            let t = u32At(mem.cast<u8>(mem.addr(tag)), 4);
            // IO_REPARSE_TAG_SYMLINK, and junctions (mount points)
            if t == 2684354572 || t == 2684354563 { fi.kind = .symlink; }
        }
    }
    fi.mode = (a & ATTR_READONLY) != 0 ? 292 : 438;
    if fi.kind == .dir { fi.mode |= 73; }
    fi.atimeNanos = fileTimeNanos(b, 12);
    fi.mtimeNanos = fileTimeNanos(b, 20);
    fi.device = u32At(b, 28);
    fi.size = (u32At(b, 32) << 32) | u32At(b, 36);
    fi.nlink = u32At(b, 40);
    fi.inode = (u32At(b, 44) << 32) | u32At(b, 48);
    fi.uid = 0;
    fi.gid = 0;
    true
}

fn sysSetTimes(view str path, int atime, int mtime) : i32 unsafe {
    let h = openHandle(path, 256, true);   // FILE_WRITE_ATTRIBUTES
    if h == INVALID_HANDLE { return -1; }
    var int at = atime / 100 + FILETIME_1970;
    var int mt = mtime / 100 + FILETIME_1970;
    let ok = SetFileTime(h, mem.null<int>(), mem.addr(at), mem.addr(mt));
    if ok == 0 { setErrno(); }
    CloseHandle(h);
    ok != 0 ? 0 : -1
}

// sysRealPath asks for the final path of an open handle, and drops the
// "\\?\" prefix ("\\?\UNC\server\share" becomes "\\server\share").
fn sysRealPath(view str path) : str? unsafe {
    let h = openHandle(path, 0, true);
    if h == INVALID_HANDLE { return null; }
    defer CloseHandle(h);
    var cap = 512;
    loop {
        let buf = mem.alloc<u16>(cap);
        let n = int(GetFinalPathNameByHandleW(h, buf, u32.wrap(cap), 0));
        if n == 0 {
            setErrno();
            mem.free(buf);
            return null;
        }
        if n < cap {
            let s = narrowZ(buf);
            mem.free(buf);
            if s.startsWith("\\\\?\\UNC\\") { return "\\\\".concat(s.sub(8, s.len)); }
            if s.startsWith("\\\\?\\") { return s.sub(4, s.len); }
            return s;
        }
        mem.free(buf);
        cap = n + 1;
    }
}

// sysListDir walks FindFirstFileW / FindNextFileW over "path\*":
// WIN32_FIND_DATAW is 592 bytes, cFileName at 44.
fn sysListDir(view str path, ref List<str> out) : bool unsafe {
    var pattern = path;
    if !pattern.endsWith("\\") && !pattern.endsWith("/") { pattern = pattern.concat("\\"); }
    let w = wideZ(pattern.concat("*"));
    var [74]int data;
    let d = mem.cast<u8>(mem.addr(data));
    let h = FindFirstFileW(w, d);
    mem.free(w);
    if h == INVALID_HANDLE {
        setErrno();
        return false;
    }
    loop {
        let s = narrowZ(mem.cast<u16>(mem.offset(d, 44)));
        if s != "." && s != ".." { ref out.push(s); }
        if FindNextFileW(h, d) == 0 { break; }
    }
    FindClose(h);
    true
}

// sysRead reads up to n bytes of fd into buf: the count, 0 at the end, or
// -1 with errno set
fn sysRead(i32 fd, *u8 buf, int n) : int unsafe { core.read(fd, buf, n) }
