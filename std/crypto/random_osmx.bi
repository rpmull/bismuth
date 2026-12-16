// Random bytes on OSMX: reads /dev/urandom via SLOT_VFS, with a
// monotonic-clock-seeded xorshift64* fallback if /dev/urandom is unavailable.

@cname("__bi_cpu_syscall") unsafe extern c fn osmRandSyscall(*u64 regs);

const OSM_R_SYS_CALL = 2;
const OSM_R_SLOT_VFS = 5;
const OSM_R_IPCBUF = 549756862464;
const OSM_R_VFS_OPEN = 1;
const OSM_R_VFS_CLOSE = 2;

// the calling thread's IPC buffer (SYS_TLS 2): a task on a worker thread
// has its own, not the first thread's
fn osmRandIpcBuf() : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(13);
    r[1] = u64(2);
    osmRandSyscall(mem.addr(r[0]));
    let va = core.bitcast<int>(r[0]);
    va != 0 ? va : OSM_R_IPCBUF
}

fn osmRandOpen() : int unsafe {
    let p = "/dev/urandom";
    let dst = core.bitcast<*u8>(osmRandIpcBuf() + 64);
    core.memcpy(dst, p.cstr(), p.len());
    var i = p.len();
    while i < 16 { dst[i] = u8(0); i += 1; }
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_R_SYS_CALL);
    r[1] = u64.wrap(OSM_R_SLOT_VFS);
    r[2] = u64.wrap((OSM_R_VFS_OPEN << 16) | 10);
    r[3] = u64(0);
    r[4] = u64(0);
    osmRandSyscall(mem.addr(r[0]));
    if core.bitcast<int>(r[0]) != 0 { return -1; }
    core.bitcast<int>(r[3])
}

fn osmRandClose(int fd) unsafe {
    core.osmFdTurned(fd);
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_R_SYS_CALL);
    r[1] = u64.wrap(OSM_R_SLOT_VFS);
    r[2] = u64.wrap((OSM_R_VFS_CLOSE << 16) | 1);
    r[3] = u64.wrap(fd);
    osmRandSyscall(mem.addr(r[0]));
}

fn osRandom(*u8 p, int n) : bool unsafe {
    let fd = osmRandOpen();
    if fd >= 0 {
        var at = 0;
        while at < n {
            let got = core.read(i32.wrap(fd), mem.offset(p, at), n - at);
            if got <= 0 { break; }
            at += got;
        }
        osmRandClose(fd);
        if at == n { return true; }
    }
    let st = core.static<u64>("crypto.osmx.rng");
    if st[0] == u64(0) {
        st[0] = u64.wrap(core.nowNanos()) ^ u64(0x9e3779b97f4a7c15);
        if st[0] == u64(0) { st[0] = u64(0x2545f4914f6cdd1d); }
    }
    var x = st[0];
    var i = 0;
    while i < n {
        x = x ^ (x >> u64(12));
        x = x ^ (x << u64(25));
        x = x ^ (x >> u64(27));
        let v = x * u64(2685821657736338717);
        var b = 0;
        while b < 8 && i < n {
            p[i] = u8.wrap(int((v >> u64(b * 8)) & u64(255)));
            b += 1;
            i += 1;
        }
    }
    st[0] = x;
    true
}
