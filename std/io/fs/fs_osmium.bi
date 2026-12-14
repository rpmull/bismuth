// Files and directories on Osmium OS: speaks directly to SLOT_VFS via the
// microkernel syscall interface (zero C library imports).

@cname("__bi_cpu_syscall") unsafe extern c fn osmFsSyscall(*u64 regs);

const OSM_SYS_CALL = 2;
const OSM_SLOT_VFS = 5;
const OSM_IPCBUF_ADDR = 549756862464; // 0x0000008000100000

fn osmDynIpcBuf_OSM_IPCBUF_ADDR() : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(13);
    r[1] = u64(2);
    osmFsSyscall(mem.addr(r[0]));
    let va = core.bitcast<int>(r[0]);
    va != 0 ? va : OSM_IPCBUF_ADDR
}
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

fn c_close(i32 fd) : i32 unsafe {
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
    i32.wrap(osmVfsPath(OSM_VFS_OPEN, int(flags), int(mode), path, ref mr))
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
    osmSetErrno(38);
    i32(-1)
}

fn sysReadLink(view str path) : str? unsafe {
    osmSetErrno(22);
    null
}

fn sysFsync(i32 fd) : i32 { i32(0) }

fn sysSyncDir(view str path) : i32 { i32(0) }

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
    if osmVfsPath(OSM_VFS_STAT, 0, 0, path, ref mr) < 0 { return false; }
    let k = mr[1];
    fi.kind = if k == 1 { FileKind.file } else if k == 2 { FileKind.dir } else { FileKind.other };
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
    osmVfsCall(OSM_VFS_CLOSE, fd, 0, 0, 1, ref cmr);
    true
}
