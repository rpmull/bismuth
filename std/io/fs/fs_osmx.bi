// Files and directories on OSMX: speaks directly to SLOT_VFS via the
// microkernel syscall interface (zero C library imports).

@cname("__bi_cpu_syscall") unsafe extern c fn osmFsSyscall(*u64 regs);

const OSM_SYS_CALL = 2;
const OSM_SLOT_VFS = 5;

// the thread's IPC buffer, which std's runtime keeps (no system call)
fn osmDynIpcBuf_OSM_IPCBUF_ADDR() : int unsafe { core.osmIpcBufAddr() }
const OSM_BYTES_AT = 64;
const OSM_BYTES_MAX = 3776;           // (480 - 8) * 8

const OSM_VFS_OPEN = 1;
const OSM_VFS_CLOSE = 2;
const OSM_VFS_SEEK = 5;
const OSM_VFS_STAT = 6;
const OSM_VFS_READDIR = 8;
const OSM_VFS_MKDIR = 9;
const OSM_VFS_UNLINK = 10;
const OSM_VFS_RENAME = 11;
const OSM_VFS_GETCWD = 13;
const OSM_VFS_CHMOD = 19;
const OSM_VFS_TRUNCATE = 17;
const OSM_VFS_FSYNC = 27;
// symbolic links (OSMX's abi/sys.bi): VFS_SYMLINK takes the target's length
// in word 0, then the target and the link's path; VFS_READLINK answers the
// target's length and its bytes; VFS_LSTAT is VFS_STAT of a link itself
const OSM_VFS_SYMLINK = 39;
const OSM_VFS_READLINK = 40;
const OSM_VFS_LSTAT = 41;
const OSM_KIND_LINK = 6;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_CREAT = 64;
const O_EXCL = 128;
const O_TRUNC = 512;
const O_APPEND = 1024;
const O_DIRECTORY = 65536;
const O_BINARY = 0;
const WINDOWS_PATHS = false;

fn osmSetErrno(int e) unsafe {
    core.errnoPtr()[0] = i32.wrap(e);
}

fn osmInfo(int label, int length) : int { (label << 16) | (length & 4095) }

fn osmPutBytes(*u8 src, int n) : int unsafe {
    var k = n;
    if k > OSM_BYTES_MAX { k = OSM_BYTES_MAX; }
    if k < 0 { k = 0; }
    let words = (k + 7) / 8;
    let dst = core.bitcast<*u8>(osmDynIpcBuf_OSM_IPCBUF_ADDR() + OSM_BYTES_AT);
    if k > 0 { core.memcpy(dst, src, k); }
    var i = k;
    while i < words * 8 {
        dst[i] = u8(0);
        i += 1;
    }
    8 + words
}

fn osmVfsCall(int label, int w0, int w1, int w2, int nWords, ref [8]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_SYS_CALL);
    r[1] = u64.wrap(OSM_SLOT_VFS);
    r[2] = u64.wrap(osmInfo(label, nWords));
    r[3] = u64.wrap(w0);
    r[4] = u64.wrap(w1);
    r[5] = u64.wrap(w2);
    osmFsSyscall(mem.addr(r[0]));
    let st = core.bitcast<int>(r[0]);
    for i in 0..8 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    if st != 0 {
        osmSetErrno(38);
        return -1;
    }
    if outMr[0] < 0 {
        osmSetErrno(-outMr[0]);
        return -1;
    }
    outMr[0]
}

fn osmVfsPath(int label, int w0, int w1, view str path, ref [8]int outMr) : int unsafe {
    if path.len() > OSM_BYTES_MAX {
        osmSetErrno(36);
        return -1;
    }
    let len = osmPutBytes(path.cstr(), path.len());
    osmVfsCall(label, w0, w1, 0, len, ref outMr)
}

// ---------------------------------------------------------------- bulk reads
//
// A read through init moves OSM_IO_CHUNK (3584 bytes) a call, two hops each.
// As OSMX's libc does: a file is opened for a direct handle (its server's
// endpoint, minted for us, when the server offers one), and a read of
// OSM_BULK_MIN or more goes through a region this process shares with the
// file's server (VFS_BULK lends it), up to its size a call, straight to the
// server. One region serves every file, one read at a time (osmBulkCells
// [0] is its lock); a read that finds it busy, or a file whose server
// refuses it, goes the usual way.

const OSM_SLOT_PROC = 2;
const OSM_PROC_REGION_CREATE = 40;
const OSM_VFS_BULK = 35;
const OSM_VFS_READ_BULK = 36;
const OSM_O_DIRECT_HANDLE = 1099511627776; // 1 << 40
const OSM_BULK_MIN = 32768;
const OSM_BULK_BYTES = 131072;
const OSM_MAX_FD = 1024;

// the region: [0] the lock, [1] its id (0 none yet, -1 none to be had),
// [2] its address, [3] its size
fn osmBulkCells() : *int unsafe { mem.cast<int>(core.static<[4]int>("fs.osmx.bulk")) }
// per descriptor: its direct handle's slot (0 none)
fn osmDirect() : *int unsafe { mem.cast<int>(core.static<[1024]int>("fs.osmx.direct")) }
// per descriptor: 0 the region not offered yet, 1 lent, 2 refused
fn osmLent() : *int unsafe { mem.cast<int>(core.static<[1024]int>("fs.osmx.lent")) }

// osmCall: one call on slot; its status (0 ok), the answer in outMr and the
// answer's length in words in outLen
fn osmCall(int slot, int label, int w0, int w1, int nWords, ref [8]int outMr, ref int outLen) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap(osmInfo(label, nWords));
    r[3] = u64.wrap(w0);
    r[4] = u64.wrap(w1);
    osmFsSyscall(mem.addr(r[0]));
    for i in 0..8 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    outLen = core.bitcast<int>(r[2]) & 4095;
    core.bitcast<int>(r[0])
}

// osmForget: fd is closed (or not a file of ours any more)
fn osmForget(int fd) unsafe {
    core.osmFdTurned(fd);
    if fd >= 0 && fd < OSM_MAX_FD {
        osmDirect()[fd] = 0;
        osmLent()[fd] = 0;
    }
}

// osmBulkBegin: true with the region held and lent to fd's server
fn osmBulkBegin(int fd) : bool unsafe {
    let c = osmBulkCells();
    if fd < 0 || fd >= OSM_MAX_FD || osmDirect()[fd] == 0 || osmLent()[fd] == 2 || c[1] < 0 { return false; }
    if !core.atomicCas(c, 0, 1) { return false; }
    var [8]int mr = [0; 8];
    var n = 0;
    if c[1] == 0 {
        if osmCall(OSM_SLOT_PROC, OSM_PROC_REGION_CREATE, OSM_BULK_BYTES, 0, 1, ref mr, ref n) != 0 || mr[0] != 0 || mr[2] == 0 {
            c[1] = -1;
            core.atomicStore(c, 0);
            return false;
        }
        c[1] = mr[1];
        c[2] = mr[2];
        c[3] = mr[3];
    }
    if osmLent()[fd] == 0 {
        if osmCall(OSM_SLOT_VFS, OSM_VFS_BULK, fd, c[1], 2, ref mr, ref n) != 0 || mr[0] != 0 {
            osmLent()[fd] = 2;
            core.atomicStore(c, 0);
            return false;
        }
        osmLent()[fd] = 1;
    }
    true
}

// sysRead reads up to n bytes of fd into buf: the count, 0 at the end, or
// -1 with errno set
fn sysRead(i32 fd, *u8 buf, int n) : int unsafe {
    let f = int(fd);
    if n < OSM_BULK_MIN || !osmBulkBegin(f) { return core.read(fd, buf, n); }
    let c = osmBulkCells();
    let slot = osmDirect()[f];
    var total = 0;
    var [8]int mr = [0; 8];
    var len = 0;
    while total < n {
        let chunk = min(n - total, c[3]);
        // the server lost the buffer or the handle: the rest the usual way
        if osmCall(slot, OSM_VFS_READ_BULK, f, chunk, 2, ref mr, ref len) != 0 || mr[0] == -9 || mr[0] == -22 || mr[0] == -38 || mr[0] == -1 {
            osmLent()[f] = 2;
            break;
        }
        let r = mr[0];
        if r < 0 {
            core.atomicStore(c, 0);
            if total > 0 { return total; }
            osmSetErrno(-r);
            return -1;
        }
        if r == 0 { break; }
        let k = min(r, chunk);
        core.memcpy(mem.offset(buf, total), core.bitcast<*u8>(c[2]), k);
        total += k;
        if k < chunk {
            core.atomicStore(c, 0);
            return total;
        }
    }
    core.atomicStore(c, 0);
    if total == n || osmLent()[f] != 2 { return total; }
    let more = core.read(fd, mem.offset(buf, total), n - total);
    if more < 0 { return total > 0 ? total : more; }
    total + more
}

fn c_close(i32 fd) : i32 unsafe {
    osmForget(int(fd));
    var [8]int mr = [0; 8];
    let r = osmVfsCall(OSM_VFS_CLOSE, int(fd), 0, 0, 1, ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

fn c_lseek(i32 fd, int off, i32 whence) : int unsafe {
    var [8]int mr = [0; 8];
    osmVfsCall(OSM_VFS_SEEK, int(fd), off, int(whence), 3, ref mr)
}

fn sysOpen(view str path, i32 flags, i32 mode) : i32 unsafe {
    var [8]int mr = [0; 8];
    if path.len() > OSM_BYTES_MAX {
        osmSetErrno(36);
        return i32(-1);
    }
    let words = osmPutBytes(path.cstr(), path.len());
    var len = 0;
    let st = osmCall(OSM_SLOT_VFS, OSM_VFS_OPEN, int(flags) | OSM_O_DIRECT_HANDLE, int(mode), words, ref mr, ref len);
    if st != 0 {
        osmSetErrno(38);
        return i32(-1);
    }
    let fd = mr[0];
    if fd < 0 {
        osmSetErrno(-fd);
        return i32(-1);
    }
    // word 1, the direct handle's slot, only when the answer has it
    osmForget(fd);
    if fd < OSM_MAX_FD && len >= 2 && mr[1] > 0 { osmDirect()[fd] = mr[1]; }
    i32.wrap(fd)
}

fn sysUnlink(view str path) : i32 unsafe {
    var [8]int mr = [0; 8];
    let r = osmVfsPath(OSM_VFS_UNLINK, 0, 0, path, ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

fn sysMkdir(view str path, i32 mode) : i32 unsafe {
    var [8]int mr = [0; 8];
    let r = osmVfsPath(OSM_VFS_MKDIR, int(mode), 0, path, ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

fn sysRmdir(view str path) : i32 unsafe {
    var [8]int mr = [0; 8];
    let r = osmVfsPath(OSM_VFS_UNLINK, 0, 0, path, ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

fn sysAccess(view str path) : i32 unsafe {
    var [8]int mr = [0; 8];
    let r = osmVfsPath(OSM_VFS_STAT, 0, 0, path, ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

fn sysChmod(view str path, i32 mode, bool exec) : i32 unsafe {
    var [8]int mr = [0; 8];
    let r = osmVfsPath(OSM_VFS_CHMOD, int(mode), 0, path, ref mr);
    if r < 0 && int(core.errnoPtr()[0]) == 38 { return i32(0); }
    i32.wrap(r < 0 ? -1 : 0)
}

fn sysChown(view str path, int uid, int gid) : i32 { i32(0) }

fn sysRename(view str from, view str to) : i32 unsafe {
    let both = "{from}{to}";
    var [8]int mr = [0; 8];
    let r = osmVfsPath(OSM_VFS_RENAME, from.len(), 0, both, ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

fn sysSymlink(view str target, view str link) : i32 unsafe {
    var [8]int mr = [0; 8];
    let r = osmVfsPath(OSM_VFS_SYMLINK, target.len(), 0, "{target}{link}", ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

fn sysReadLink(view str path) : str? unsafe {
    var [8]int mr = [0; 8];
    let n = osmVfsPath(OSM_VFS_READLINK, 0, 0, path, ref mr);
    if n < 0 { return null; }
    let k = n > OSM_BYTES_MAX ? OSM_BYTES_MAX : n;
    core.strFromBytes(core.bitcast<*u8>(osmDynIpcBuf_OSM_IPCBUF_ADDR() + OSM_BYTES_AT), k)
}

// sysFsync returns once the file's server has the file's data and metadata
// on the disk (VFS_FSYNC: fd). A file init keeps in memory has none to
// write, and is done at once.
fn sysFsync(i32 fd) : i32 unsafe {
    // init takes a descriptor it doesn't know for one of those files
    if fd < 0 {
        osmSetErrno(9);
        return i32(-1);
    }
    var [8]int mr = [0; 8];
    let r = osmVfsCall(OSM_VFS_FSYNC, int(fd), 0, 0, 1, ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

// sysFtruncate sets the size of an open file (VFS_TRUNCATE: fd, size).
fn sysFtruncate(i32 fd, int n) : i32 unsafe {
    var [8]int mr = [0; 8];
    let r = osmVfsCall(OSM_VFS_TRUNCATE, int(fd), n, 0, 2, ref mr);
    i32.wrap(r < 0 ? -1 : 0)
}

fn sysSyncDir(view str path) : i32 unsafe {
    let fd = sysOpen(path, i32(O_RDONLY), i32(0));
    if fd < 0 { return i32(-1); }
    let r = sysFsync(fd);
    let e = core.errnoPtr()[0];
    let _ = c_close(fd);
    core.errnoPtr()[0] = e;
    r
}

fn sysSetTimes(view str path, int atime, int mtime) : i32 { i32(0) }

fn osmGetCwd() : str unsafe {
    var [8]int mr = [0; 8];
    let n = osmVfsCall(OSM_VFS_GETCWD, 0, 0, 0, 0, ref mr);
    if n <= 0 { return "/"; }
    let k = n > OSM_BYTES_MAX ? OSM_BYTES_MAX : n;
    core.strFromBytes(core.bitcast<*u8>(osmDynIpcBuf_OSM_IPCBUF_ADDR() + OSM_BYTES_AT), k)
}

fn osmCleanPath(view str p) : str {
    var parts = List<str>();
    for seg in p.split("/") {
        if seg == "" || seg == "." { continue; }
        if seg == ".." {
            if parts.len() > 0 { ref parts.pop(); }
            continue;
        }
        ref parts.push(seg);
    }
    if parts.len() == 0 { return "/"; }
    var sb = StrBuf.new();
    for s in parts {
        ref sb.write("/");
        ref sb.write(s);
    }
    sb.str()
}

fn sysRealPath(view str path) : str? unsafe {
    var [8]int mr = [0; 8];
    if osmVfsPath(OSM_VFS_STAT, 0, 0, path, ref mr) < 0 { return null; }
    if path.len() > 0 && path.byteAt(0) == u8(47) {
        return osmCleanPath(path);
    }
    let cwd = osmGetCwd();
    if cwd == "/" { return osmCleanPath("/{path}"); }
    osmCleanPath("{cwd}/{path}")
}

fn sysStat(view str path, bool follow, ref FileInfo fi) : bool unsafe {
    var [8]int mr = [0; 8];
    if osmVfsPath(follow ? OSM_VFS_STAT : OSM_VFS_LSTAT, 0, 0, path, ref mr) < 0 { return false; }
    let k = mr[1];
    fi.kind = if k == 1 { FileKind.file } else if k == 2 { FileKind.dir } else if k == OSM_KIND_LINK { FileKind.symlink } else { FileKind.other };
    fi.size = mr[2];
    fi.mode = mr[3];
    fi.mtimeNanos = mr[4];
    fi.atimeNanos = mr[4];
    fi.nlink = mr[5];
    fi.inode = 0;
    fi.device = 0;
    fi.uid = 0;
    fi.gid = 0;
    true
}

fn sysListDir(view str path, ref List<str> out) : bool unsafe {
    var [8]int mr = [0; 8];
    let fd = osmVfsPath(OSM_VFS_OPEN, O_RDONLY | O_DIRECTORY, 0, path, ref mr);
    if fd < 0 { return false; }
    loop {
        let n = osmVfsCall(OSM_VFS_READDIR, fd, 0, 0, 1, ref mr);
        if n < 0 {
            let saved = core.errnoPtr()[0];
            var [8]int cmr = [0; 8];
            osmForget(fd);
            osmVfsCall(OSM_VFS_CLOSE, fd, 0, 0, 1, ref cmr);
            core.errnoPtr()[0] = saved;
            return false;
        }
        if n == 0 { break; }
        let k = n > OSM_BYTES_MAX ? OSM_BYTES_MAX : n;
        let chunk = core.strFromBytes(core.bitcast<*u8>(osmDynIpcBuf_OSM_IPCBUF_ADDR() + OSM_BYTES_AT), k);
        for line in chunk.split("\n") {
            if line.len() == 0 { continue; }
            let a = line.find(" ") ?? -1;
            if a < 0 { continue; }
            let b = line.find(" ", a + 1) ?? -1;
            if b < 0 { continue; }
            let name = line.sub(b + 1, line.len());
            if name != "" && name != "." && name != ".." {
                ref out.push(name);
            }
        }
    }
    var [8]int cmr = [0; 8];
    osmForget(fd);
    osmVfsCall(OSM_VFS_CLOSE, fd, 0, 0, 1, ref cmr);
    true
}
