// Processes on OSMX: speaks directly to SLOT_PROC and SLOT_VFS via
// the microkernel syscall interface (zero C library imports, single-threaded).

import std.os;
import std.io.fs;

@cname("__bi_cpu_syscall") unsafe extern c fn osmProcSyscall(*u64 regs);

const OSM_P_SYS_CALL = 2;
const OSM_P_SLOT_PROC = 2;
const OSM_P_SLOT_VFS = 5;
const OSM_P_IPCBUF_ADDR = 549756862464; // 0x0000008000100000

fn osmDynIpcBuf_OSM_P_IPCBUF_ADDR() : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(13);
    r[1] = u64(2);
    osmProcSyscall(mem.addr(r[0]));
    let va = core.bitcast<int>(r[0]);
    va != 0 ? va : OSM_P_IPCBUF_ADDR
}
const OSM_P_BYTES_AT = 64;
const OSM_P_BYTES_MAX = 3776;

const OSM_P_PROC_SPAWN = 3;
const OSM_P_PROC_WAIT = 4;
const OSM_P_PROC_KILL = 7;

const OSM_P_VFS_OPEN = 1;
const OSM_P_VFS_CLOSE = 2;
const OSM_P_VFS_PIPE = 15;
const OSM_P_VFS_IOCTL = 16;
const OSM_P_TIOC_SET_NONBLOCK = 5;
const OSM_P_VFS_SETFD = 34;
const OSM_P_FD_INHERIT = 1;

fn osmPInfo(int label, int length) : int { (label << 16) | (length & 4095) }

fn osmPRaw(int slot, int label, view [8]int w, int nWords, ref [8]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_P_SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap(osmPInfo(label, nWords));
    for i in 0..8 { r[3 + i] = u64.wrap(w[i]); }
    osmProcSyscall(mem.addr(r[0]));
    let st = core.bitcast<int>(r[0]);
    for i in 0..8 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    if st != 0 { return -38; }
    outMr[0]
}

fn osmPPutBytes(*u8 src, int n) : int unsafe {
    let words = (n + 7) / 8;
    let dst = core.bitcast<*u8>(osmDynIpcBuf_OSM_P_IPCBUF_ADDR() + OSM_P_BYTES_AT);
    if n > 0 { core.memcpy(dst, src, n); }
    var i = n;
    while i < words * 8 {
        dst[i] = u8(0);
        i += 1;
    }
    8 + words
}

fn osmPPipe() : (int, int) ! ProcessError unsafe {
    var [8]int w = [0; 8];
    var [8]int mr = [0; 8];
    let r = osmPRaw(OSM_P_SLOT_VFS, OSM_P_VFS_PIPE, w, 0, ref mr);
    if r < 0 { return ProcessError.Io("pipe failed ({-r})"); }
    (mr[1], mr[2])
}

fn osmPOpenNull(int flags) : int ! ProcessError unsafe {
    let p = "/dev/null";
    let len = osmPPutBytes(p.cstr(), p.len());
    var [8]int w = [0; 8];
    w[0] = flags;
    var [8]int mr = [0; 8];
    let fd = osmPRaw(OSM_P_SLOT_VFS, OSM_P_VFS_OPEN, w, len, ref mr);
    if fd < 0 { return ProcessError.Io("open /dev/null failed ({-fd})"); }
    fd
}

fn osmPSetNonBlock(int fd, bool nb) unsafe {
    if fd < 0 { return; }
    var [8]int w = [0; 8];
    w[0] = fd;
    w[1] = OSM_P_TIOC_SET_NONBLOCK;
    w[2] = nb ? 1 : 0;
    var [8]int mr = [0; 8];
    let ignored = osmPRaw(OSM_P_SLOT_VFS, OSM_P_VFS_IOCTL, w, 3, ref mr);
}

// osmPSetFd sets fd's descriptor flags (OSM_P_FD_INHERIT; -1 only reads
// them) and returns the ones it had, or a negative error
fn osmPSetFd(int fd, int flags) : int unsafe {
    var [8]int w = [0; 8];
    w[0] = fd;
    w[1] = flags;
    var [8]int mr = [0; 8];
    osmPRaw(OSM_P_SLOT_VFS, OSM_P_VFS_SETFD, w, 2, ref mr)
}

// osmPPass marks opts.passFds to pass to the next child (init gives a
// child its stdin, stdout and stderr and the descriptors marked
// FD_INHERIT, at the same numbers), returning each one's flags before,
// for osmPUnpass; an error when one is not open
fn osmPPass(view Options opts, ref List<(int, int)> had) : void ! ProcessError unsafe {
    for fd in opts.passFds {
        if fd <= 2 { continue; }
        let old = osmPSetFd(fd, -1);
        if old < 0 { return ProcessError.InvalidInput("passFds: descriptor {fd} is not open"); }
        ref had.push((fd, old));
        let _ = osmPSetFd(fd, OSM_P_FD_INHERIT);
    }
}

fn osmPUnpass(view List<(int, int)> had) unsafe {
    for h in had { let _ = osmPSetFd(h.0, h.1); }
}

fn sysClose(int h) unsafe {
    if h < 0 { return; }
    core.osmFdTurned(h);
    var [8]int w = [0; 8];
    w[0] = h;
    var [8]int mr = [0; 8];
    let ignored = osmPRaw(OSM_P_SLOT_VFS, OSM_P_VFS_CLOSE, w, 1, ref mr);
}

fn sysRead(int h, *u8 p, int n) : int unsafe {
    core.read(i32.wrap(h), p, n)
}

fn sysWrite(int h, *u8 p, int n) : int unsafe {
    let w = core.write(i32.wrap(h), p, n);
    if w < 0 && int(core.errnoPtr()[0]) == 32 { return -2; }
    w
}

fn osmFindProg(view str name, view List<str> envList) : str? {
    if name.contains("/") { return fs.exists("{name}") ? "{name}" : null; }
    var pathVal = "/bin";
    for e in envList {
        if e.startsWith("PATH=") {
            pathVal = e.sub(5, e.len());
            break;
        }
    }
    for dir in pathVal.split(":") {
        if dir == "" { continue; }
        let cand = dir.endsWith("/") ? "{dir}{name}" : "{dir}/{name}";
        if fs.exists(cand) { return cand; }
    }
    null
}

fn osmBuildEnv(view Options opts) : List<str> {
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
        for i in 0..keys.len() {
            if keys[i] == ch.name { idx = i; break; }
        }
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
    for i in 0..keys.len() {
        ref out.push("{keys[i]}={vals[i]}");
    }
    out
}

fn sysSpawn(view List<str> argv, view Options opts) : Proc ! ProcessError unsafe {
    let envList = osmBuildEnv(opts);
    let full = osmFindProg(argv[0], envList);
    if full == null { return ProcessError.NotFound(argv[0]); }
    var p = Proc {};
    var childIn = 0;
    var childOut = 1;
    var childErr = 2;
    var closeAfter = List<int>();
    if opts.stdin == .pipe {
        let (r, w) = osmPPipe()?;
        childIn = r;
        p.inH = w;
        ref closeAfter.push(r);
    } else if opts.stdin == .discard {
        let fd = osmPOpenNull(0)?;
        childIn = fd;
        ref closeAfter.push(fd);
    }
    if opts.stdout == .pipe {
        let (r, w) = osmPPipe()?;
        p.outH = r;
        childOut = w;
        ref closeAfter.push(w);
    } else if opts.stdout == .discard {
        let fd = osmPOpenNull(1)?;
        childOut = fd;
        ref closeAfter.push(fd);
    }
    if opts.stderr == .pipe {
        let (r, w) = osmPPipe()?;
        p.errH = r;
        childErr = w;
        ref closeAfter.push(w);
    } else if opts.stderr == .discard {
        let fd = osmPOpenNull(1)?;
        childErr = fd;
        ref closeAfter.push(fd);
    }
    var sb = StrBuf.new();
    ref sb.write(full);
    ref sb.writeByte(u8(0));
    for a in argv {
        ref sb.write(a);
        ref sb.writeByte(u8(0));
    }
    for e in envList {
        ref sb.write(e);
        ref sb.writeByte(u8(0));
    }
    let payload = sb.str();
    if payload.len() > OSM_P_BYTES_MAX {
        for fd in closeAfter { sysClose(fd); }
        sysClose(p.inH);
        sysClose(p.outH);
        sysClose(p.errH);
        return ProcessError.InvalidInput("command line and environment exceed IPC buffer");
    }
    var oldCwd = "";
    let wantCwd = opts.cwd;
    if wantCwd != null {
        match os.currentDir() {
            Ok(d) => { oldCwd = d; },
            Err(_) => { oldCwd = "/"; },
        }
        if os.setCurrentDir(wantCwd).isErr() {
            for fd in closeAfter { sysClose(fd); }
            sysClose(p.inH);
            sysClose(p.outH);
            sysClose(p.errH);
            return ProcessError.NotFound(wantCwd);
        }
    }
    var List<(int, int)> had = [];
    let passed = osmPPass(opts, ref had);
    if passed.isErr() {
        osmPUnpass(had);
        if wantCwd != null && oldCwd != "" { let _ = os.setCurrentDir(oldCwd); }
        for fd in closeAfter { sysClose(fd); }
        sysClose(p.inH);
        sysClose(p.outH);
        sysClose(p.errH);
        passed?;
    }
    let len = osmPPutBytes(payload.cstr(), payload.len());
    var [8]int w = [0; 8];
    w[0] = argv.len();
    w[1] = envList.len();
    w[2] = childIn;
    w[3] = childOut;
    w[4] = childErr;
    var [8]int mr = [0; 8];
    let pid = osmPRaw(OSM_P_SLOT_PROC, OSM_P_PROC_SPAWN, w, len, ref mr);
    osmPUnpass(had);
    if wantCwd != null && oldCwd != "" {
        let ignored = os.setCurrentDir(oldCwd);
    }
    for fd in closeAfter { sysClose(fd); }
    if pid < 0 {
        sysClose(p.inH);
        sysClose(p.outH);
        sysClose(p.errH);
        let e = -pid;
        if e == 2 { return ProcessError.NotFound(argv[0]); }
        if e == 13 || e == 8 { return ProcessError.PermissionDenied(argv[0]); }
        return ProcessError.Io("spawn {argv[0]}: error {e}");
    }
    p.id = pid;
    p
}

fn sysWait(*Proc c, bool block) : ExitStatus? ! ProcessError unsafe {
    var [8]int w = [0; 8];
    w[0] = c[0].id;
    w[1] = block ? 0 : 1;
    var [8]int mr = [0; 8];
    let r = osmPRaw(OSM_P_SLOT_PROC, OSM_P_PROC_WAIT, w, 2, ref mr);
    if r < 0 { return ProcessError.Io("wait failed ({-r})"); }
    if r == 0 { return null; }
    ExitStatus { code: mr[1], signal: null }
}

fn sysKill(*Proc c) : void ! ProcessError unsafe {
    var [8]int w = [0; 8];
    w[0] = c[0].id;
    var [8]int mr = [0; 8];
    let r = osmPRaw(OSM_P_SLOT_PROC, OSM_P_PROC_KILL, w, 1, ref mr);
    if r < 0 && -r != 3 { return ProcessError.Io("kill failed ({-r})"); }
}

fn sysTerminate(*Proc c) : void ! ProcessError unsafe { sysKill(c) }

fn sysPoll(int h, int ms) : int { h >= 0 ? 1 : -1 }

fn sysRelease(*Proc c) {}

fn sysCollect(*Proc c, view str input) : (str, str) ! ProcessError unsafe {
    if c[0].inH >= 0 {
        if input.len() > 0 {
            let ignored = writeIn(c, input.cstr(), input.len());
        }
        closeIn(c);
    }
    var outS = Sink { data: mem.null<u8>(), len: 0, cap: 0 };
    var errS = Sink { data: mem.null<u8>(), len: 0, cap: 0 };
    var oh = c[0].outH;
    var eh = c[0].errH;
    if oh >= 0 && eh >= 0 {
        osmPSetNonBlock(oh, true);
        osmPSetNonBlock(eh, true);
    }
    while oh >= 0 || eh >= 0 {
        var progress = false;
        if oh >= 0 {
            ref outS.reserve(4096);
            let n = sysRead(oh, mem.offset(outS.data, outS.len), outS.cap - outS.len);
            if n > 0 {
                outS.len += n;
                progress = true;
            } else if n == 0 {
                sysClose(oh);
                c[0].outH = -1;
                oh = -1;
                progress = true;
            } else {
                let e = int(core.errnoPtr()[0]);
                if e != 11 && e != 4 {
                    sysClose(oh);
                    c[0].outH = -1;
                    oh = -1;
                }
            }
        }
        if eh >= 0 {
            ref errS.reserve(4096);
            let n = sysRead(eh, mem.offset(errS.data, errS.len), errS.cap - errS.len);
            if n > 0 {
                errS.len += n;
                progress = true;
            } else if n == 0 {
                sysClose(eh);
                c[0].errH = -1;
                eh = -1;
                progress = true;
            } else {
                let e = int(core.errnoPtr()[0]);
                if e != 11 && e != 4 {
                    sysClose(eh);
                    c[0].errH = -1;
                    eh = -1;
                }
            }
        }
        if !progress && (oh >= 0 || eh >= 0) {
            // the task-aware sleep: the worker runs other tasks meanwhile
            let _ = sleep(1.ms);
        }
    }
    (ref outS.take(), ref errS.take())
}
