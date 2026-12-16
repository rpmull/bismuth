// Pseudo-terminals on OSMX: speaks directly to SLOT_VFS (VFS_PTY,
// VFS_IOCTL) and SLOT_PROC (PROC_SPAWN, PROC_WAIT, PROC_KILL).

import std.os;
import std.io.fs;

@cname("__bi_cpu_syscall") unsafe extern c fn osmPtySyscall(*u64 regs);

const OSM_PTY_SYS_CALL = 2;
const OSM_PTY_SYS_YIELD = 7;
const OSM_PTY_SYS_TLS = 13;
const OSM_PTY_SLOT_PROC = 2;
const OSM_PTY_SLOT_VFS = 5;
const OSM_PTY_IPCBUF_FALLBACK = 549756862464;
const OSM_PTY_BYTES_AT = 64;
const OSM_PTY_BYTES_MAX = 3776;

const OSM_PTY_PROC_SPAWN = 3;
const OSM_PTY_PROC_WAIT = 4;
const OSM_PTY_PROC_KILL = 7;
const OSM_PTY_PROC_SLEEP = 16;

const OSM_PTY_VFS_CLOSE = 2;
const OSM_PTY_VFS_IOCTL = 16;
const OSM_PTY_VFS_PTY = 18;
const OSM_PTY_TIOC_SET_SIZE = 4;
const OSM_PTY_TIOC_SET_NONBLOCK = 5;

fn osmPtyIpcBuf() : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_PTY_SYS_TLS);
    r[1] = u64(2);
    osmPtySyscall(mem.addr(r[0]));
    let va = core.bitcast<int>(r[0]);
    va != 0 ? va : OSM_PTY_IPCBUF_FALLBACK
}

fn osmPtyCall(int slot, int label, view [8]int w, int nWords, ref [8]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_PTY_SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap((label << 16) | (nWords & 4095));
    for i in 0..8 { r[3 + i] = u64.wrap(w[i]); }
    osmPtySyscall(mem.addr(r[0]));
    for i in 0..8 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    let st = core.bitcast<int>(r[0]);
    st != 0 ? -38 : outMr[0]
}

fn osmPtyPutBytes(*u8 src, int n) : int unsafe {
    let dst = core.bitcast<*u8>(osmPtyIpcBuf() + OSM_PTY_BYTES_AT);
    if n > 0 { core.memcpy(dst, src, n); }
    let words = (n + 7) / 8;
    var i = n;
    while i < words * 8 { dst[i] = u8(0); i += 1; }
    8 + words
}

fn osmPtyCloseFd(int fd) unsafe {
    if fd < 0 { return; }
    core.osmFdTurned(fd);
    var [8]int w = [0; 8];
    w[0] = fd;
    var [8]int mr = [0; 8];
    let _ = osmPtyCall(OSM_PTY_SLOT_VFS, OSM_PTY_VFS_CLOSE, w, 1, ref mr);
}

fn osmPtyIoctl(int fd, int req, int arg) : int unsafe {
    var [8]int w = [0; 8];
    w[0] = fd;
    w[1] = req;
    w[2] = arg;
    var [8]int mr = [0; 8];
    osmPtyCall(OSM_PTY_SLOT_VFS, OSM_PTY_VFS_IOCTL, w, 3, ref mr)
}

fn osmPtyBuildEnv(view Options opts) : List<str> {
    var keys = List<str>();
    var vals = List<str>();
    if !opts.clearEnv {
        for kv in os.envVars() {
            ref keys.push(kv.0);
            ref vals.push(kv.1);
        }
    }
    for ch in opts.env {
        var idx = -1;
        for i in 0..keys.len() { if keys[i] == ch.name { idx = i; break; } }
        let v = ch.value;
        if v == null {
            if idx >= 0 {
                var nk = List<str>();
                var nv = List<str>();
                for i in 0..keys.len() {
                    if i != idx { ref nk.push(keys[i]); ref nv.push(vals[i]); }
                }
                keys = nk;
                vals = nv;
            }
        } else if idx >= 0 {
            vals[idx] = v;
        } else {
            ref keys.push(ch.name);
            ref vals.push(v);
        }
    }
    var out = List<str>();
    for i in 0..keys.len() { ref out.push("{keys[i]}={vals[i]}"); }
    out
}

fn osmPtyFindProg(view str name, view List<str> envList) : str? {
    if name.contains("/") { return fs.exists("{name}") ? "{name}" : null; }
    var pathVal = "/bin:/disk/bin:/disk/osmx/bin";
    for e in envList {
        if e.startsWith("PATH=") { pathVal = e.sub(5, e.len()); break; }
    }
    for dir in pathVal.split(":") {
        if dir == "" { continue; }
        let cand = dir.endsWith("/") ? "{dir}{name}" : "{dir}/{name}";
        if fs.exists(cand) { return cand; }
    }
    null
}

fn sysSpawn(*Term t, view List<str> argv, view Options opts, view process.Options po) : void ! PtyError unsafe {
    let envList = osmPtyBuildEnv(opts);
    let full = osmPtyFindProg(argv[0], envList);
    if full == null { return PtyError.NotFound(argv[0]); }
    var [8]int w = [0; 8];
    var [8]int mr = [0; 8];
    let prc = osmPtyCall(OSM_PTY_SLOT_VFS, OSM_PTY_VFS_PTY, w, 0, ref mr);
    if prc < 0 { return PtyError.Io("pty create failed ({-prc})"); }
    let master = mr[1];
    let slave = mr[2];
    let _ = osmPtyIoctl(master, OSM_PTY_TIOC_SET_SIZE, (opts.size.cols << 16) | (opts.size.rows & 0xffff));
    let _ = osmPtyIoctl(master, OSM_PTY_TIOC_SET_NONBLOCK, 1);

    var sb = StrBuf.new();
    ref sb.write(full);
    ref sb.writeByte(u8(0));
    for a in argv { ref sb.write(a); ref sb.writeByte(u8(0)); }
    for e in envList { ref sb.write(e); ref sb.writeByte(u8(0)); }
    let payload = sb.str();
    if payload.len() > OSM_PTY_BYTES_MAX {
        osmPtyCloseFd(master);
        osmPtyCloseFd(slave);
        return PtyError.InvalidInput("command line and environment exceed IPC buffer");
    }
    var oldCwd = "";
    let wantCwd = opts.cwd;
    if wantCwd != null {
        oldCwd = os.currentDir().or("/");
        if os.setCurrentDir(wantCwd).isErr() {
            osmPtyCloseFd(master);
            osmPtyCloseFd(slave);
            return PtyError.NotFound(wantCwd);
        }
    }
    let len = osmPtyPutBytes(payload.cstr(), payload.len());
    var [8]int sw = [0; 8];
    sw[0] = argv.len();
    sw[1] = envList.len();
    sw[2] = slave;
    sw[3] = slave;
    sw[4] = slave;
    var [8]int smr = [0; 8];
    let pid = osmPtyCall(OSM_PTY_SLOT_PROC, OSM_PTY_PROC_SPAWN, sw, len, ref smr);
    if wantCwd != null && oldCwd != "" { let _ = os.setCurrentDir(oldCwd); }
    osmPtyCloseFd(slave);
    if pid < 0 {
        osmPtyCloseFd(master);
        let e = -pid;
        if e == 2 { return PtyError.NotFound(argv[0]); }
        if e == 13 || e == 8 { return PtyError.PermissionDenied(argv[0]); }
        return PtyError.Io("spawn {argv[0]}: error {e}");
    }
    t[0].fd = master;
    t[0].pid = pid;
    t[0].cols = opts.size.cols;
    t[0].rows = opts.size.rows;
}

fn sysResize(*Term t, int cols, int rows) : void ! PtyError unsafe {
    if t[0].fd < 0 { return PtyError.Closed; }
    let rc = osmPtyIoctl(t[0].fd, OSM_PTY_TIOC_SET_SIZE, (cols << 16) | (rows & 0xffff));
    if rc < 0 { return PtyError.Io("pty resize failed ({-rc})"); }
    t[0].cols = cols;
    t[0].rows = rows;
}

fn sysRead(*Term t, ref List<u8> buf, int max) : int ! PtyError unsafe {
    if t[0].fd < 0 { return 0; }
    let want = max > 4096 ? 4096 : max;
    let tmp = mem.alloc<u8>(want);
    defer mem.free(tmp);
    loop {
        if core.taskCancelled() { return PtyError.Cancelled; }
        if (core.atomicLoad(mem.addr(t[0].use)) & 1) != 0 || t[0].fd < 0 { return 0; }
        let n = core.read(i32.wrap(t[0].fd), tmp, want);
        if n > 0 {
            for i in 0..n { ref buf.push(tmp[i]); }
            return n;
        }
        if n == 0 { return 0; }
        let e = int(core.errnoPtr()[0]);
        if e == 11 || e == 4 {
            // Sleep briefly so other fibers run cleanly
            var [8]int sw = [0; 8];
            sw[0] = 5000000; // 5ms
            var [8]int smr = [0; 8];
            let _ = osmPtyCall(OSM_PTY_SLOT_PROC, OSM_PTY_PROC_SLEEP, sw, 1, ref smr);
            continue;
        }
        return 0;
    }
}

fn sysWrite(*Term t, *u8 p, int n) : void ! PtyError unsafe {
    if t[0].fd < 0 { return PtyError.Closed; }
    var off = 0;
    while off < n {
        if core.taskCancelled() { return PtyError.Cancelled; }
        let w = core.write(i32.wrap(t[0].fd), mem.offset(p, off), n - off);
        if w > 0 { off += w; continue; }
        let e = int(core.errnoPtr()[0]);
        if e == 11 || e == 4 {
            var [11]u64 r = [u64(0); 11];
            r[0] = u64(OSM_PTY_SYS_YIELD);
            osmPtySyscall(mem.addr(r[0]));
            continue;
        }
        return PtyError.Closed;
    }
}

fn sysKill(*Term t) : void ! PtyError unsafe {
    if t[0].pid <= 0 { return; }
    var [8]int w = [0; 8];
    w[0] = t[0].pid;
    var [8]int mr = [0; 8];
    let rc = osmPtyCall(OSM_PTY_SLOT_PROC, OSM_PTY_PROC_KILL, w, 1, ref mr);
    if rc < 0 && -rc != 3 { return PtyError.Io("kill failed ({-rc})"); }
}

fn sysWait(*Term t, bool block) : process.ExitStatus? ! PtyError unsafe {
    if t[0].pid <= 0 { return null; }
    var [8]int w = [0; 8];
    w[0] = t[0].pid;
    w[1] = block ? 0 : 1;
    var [8]int mr = [0; 8];
    let r = osmPtyCall(OSM_PTY_SLOT_PROC, OSM_PTY_PROC_WAIT, w, 2, ref mr);
    if r < 0 { return PtyError.Io("wait failed ({-r})"); }
    if r == 0 { return null; }
    process.ExitStatus { code: mr[1], signal: null }
}

fn sysWake(*Term t) unsafe { core.pollClose(t[0].fd); }

fn sysFinish(*Term t) unsafe {
    if t[0].fd >= 0 {
        osmPtyCloseFd(t[0].fd);
        t[0].fd = -1;
    }
}

fn sysRelease(*Term t) unsafe { sysFinish(t); }
