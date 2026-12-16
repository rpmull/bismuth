// Static files on OSMX via SLOT_VFS IPC.

import std.io.fs;

@cname("__bi_cpu_syscall") unsafe extern c fn osmSfSyscall(*u64 regs);

const OSM_SF_SYS_CALL = 2;
const OSM_SF_SYS_TLS = 13;
const OSM_SF_SLOT_VFS = 5;
const OSM_SF_VFS_OPEN = 1;
const OSM_SF_VFS_CLOSE = 2;
const OSM_SF_VFS_SEEK = 5;
const OSM_SF_VFS_FSTAT = 7;
const OSM_SF_IPCBUF_FALLBACK = 549756862464;
const OSM_SF_BYTES_AT = 64;

fn osmSfIpcBuf() : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_SF_SYS_TLS);
    r[1] = u64(2);
    osmSfSyscall(mem.addr(r[0]));
    let va = core.bitcast<int>(r[0]);
    va != 0 ? va : OSM_SF_IPCBUF_FALLBACK
}

fn osmSfCall(int label, int w0, int w1, int w2, int nWords, ref [4]int mr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_SF_SYS_CALL);
    r[1] = u64(OSM_SF_SLOT_VFS);
    r[2] = u64.wrap((label << 16) | (nWords & 4095));
    r[3] = u64.wrap(w0);
    r[4] = u64.wrap(w1);
    r[5] = u64.wrap(w2);
    osmSfSyscall(mem.addr(r[0]));
    for i in 0..4 { mr[i] = core.bitcast<int>(r[3 + i]); }
    let st = core.bitcast<int>(r[0]);
    st != 0 ? -38 : mr[0]
}

fn fileOpen(str path) : i32 unsafe {
    let dst = core.bitcast<*u8>(osmSfIpcBuf() + OSM_SF_BYTES_AT);
    let n = path.len();
    if n > 3700 { return i32(-1); }
    if n > 0 { core.memcpy(dst, path.cstr(), n); }
    let words = (n + 7) / 8;
    var i = n;
    while i < words * 8 { dst[i] = u8(0); i += 1; }
    var [4]int mr = [0; 4];
    let fd = osmSfCall(OSM_SF_VFS_OPEN, 0, 0, 0, 8 + words, ref mr);
    fd < 0 ? i32(-1) : i32.wrap(fd)
}

fn fileClose(i32 fd) unsafe {
    core.osmFdTurned(int(fd));
    var [4]int mr = [0; 4];
    let _ = osmSfCall(OSM_SF_VFS_CLOSE, int(fd), 0, 0, 1, ref mr);
}

fn fileSize(i32 fd) : int unsafe {
    var [4]int mr = [0; 4];
    let rc = osmSfCall(OSM_SF_VFS_FSTAT, int(fd), 0, 0, 1, ref mr);
    rc < 0 ? -1 : mr[2]
}

fn fileSeek(i32 fd, int off) : bool unsafe {
    var [4]int mr = [0; 4];
    let rc = osmSfCall(OSM_SF_VFS_SEEK, int(fd), off, 0, 3, ref mr);
    rc >= 0
}

fn isDir(str path) : bool {
    match fs.stat(path) {
        Ok(fi) => fi.isDir(),
        Err(_) => false,
    }
}
