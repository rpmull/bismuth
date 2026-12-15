// webview on OSMX: the page runs in OSMX's browser engine,
// orb started as `orb --webview <shmId> <width> <height> <title>`,
// which opens the desktop window itself. The two talk through one shared
// memory region (PROC_SHM_CREATE here, PROC_SHM_MAP there): a header page,
// then a command ring (host to engine) and an event ring (engine to host).
//
//   0 magic   8 ring size   16 cmd head  24 cmd tail
//   32 ev head  40 ev tail  48 engine state (0 starting, 1 running,
//   2 exited, 3 failed)    56 host heartbeat
//
// A record is a u32 length and a u32 kind, then the bytes, padded to 8;
// positions only grow. Commands: N navigate, H html, E eval, I the init
// script, T title, Q quit. Events: M window.ipc.postMessage(text), L a page
// loaded (its URL), C close requested. The engine is found as
// $OSMX_WEBVIEW_ENGINE, else orb in /disk/osmx/bin, /disk/bin, /bin or
// /tmp/opm-bin (or, on systems from before its rename, chromium there).
// Without it (or if it can't start) the window is a plain desktop window
// painted with the background colour, which shows no page.

import std.io.fs;
import std.os;
import std.os.process;

@cname("__bi_cpu_syscall") unsafe extern c fn osmWvSyscall(*u64 regs);

const OSM_WV_SYS_CALL = 2;
const OSM_WV_SYS_TLS = 13;
const OSM_WV_SLOT_PROC = 2;
const OSM_WV_PROC_LOOKUP = 14;
const OSM_WV_PROC_SHM_CREATE = 19;
const OSM_WV_PROC_SHM_FREE = 21;
const OSM_WV_SLOT_PAGER = 6;
const OSM_WV_PROC_SHM_GRANT = 44;
const OSM_WV_E_NOSYS = 38;
const OSM_WV_IPCBUF_FALLBACK = 549756862464;
const OSM_WV_BYTES_AT = 64;
const OSM_WV_RECV_SLOT_OFF = 3992;
const OSM_WV_DESKTOP_SLOT = 14410;

// abi.wm protocol
const OSM_WM_CREATE = 1;
const OSM_WM_PRESENT = 2;
const OSM_WM_POLL_EVENT = 3;
const OSM_WM_CLOSE = 4;
const OSM_WM_SET_TITLE = 5;
const OSM_WM_WAIT_EVENT = 7;
const OSM_WEV_CLOSE = 4;

// the engine's channel (packages/orb/native/webview.c in OSMX)
const WV_MAGIC = 0x31767765766d736f;
const WV_RING = 524288;
const WV_RINGS_AT = 4096;
const WV_CMD_NAVIGATE = 78;
const WV_CMD_HTML = 72;
const WV_CMD_EVAL = 69;
const WV_CMD_INIT = 73;
const WV_CMD_TITLE = 84;
const WV_CMD_QUIT = 81;
const WV_CMD_FILTER = 70;     // 'F': ask the host before the page's own navigations
const WV_EV_MESSAGE = 77;
const WV_EV_LOADED = 76;
const WV_EV_CLOSE = 67;
const WV_EV_NAVIGATE = 86;    // 'V': the page asked to go to a URL
const WV_RUNNING = 1;
const WV_EXITED = 2;

struct AppSys {
    int desktopEp;
    int quitFlag;
    int tmpPages;               // documents sent through files (too big for the ring)
}

struct WinSys {
    int winId;
    int shmId;
    int shmVa;
    int shmW;
    int shmH;
    str url;
    str title;
    bool visible;
    bool minimized;
    bool maximized;
    int x;
    int y;
    int w;
    int h;
    int chanId;                 // the engine's shared memory, -1 without an engine
    int chan;                   // its address here, 0 without one
    process.Child? engine;
}

fn appSysZero() : AppSys { AppSys { desktopEp: -1, quitFlag: 0, tmpPages: 0 } }

fn winSysZero() : WinSys {
    WinSys {
        winId: -1, shmId: -1, shmVa: 0, shmW: 0, shmH: 0,
        url: "", title: "", visible: false, minimized: false, maximized: false,
        x: 80, y: 60, w: 1024, h: 720,
        chanId: -1, chan: 0, engine: null,
    }
}

fn osmWvIpcBuf() : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_WV_SYS_TLS);
    r[1] = u64(2);
    osmWvSyscall(mem.addr(r[0]));
    let va = core.bitcast<int>(r[0]);
    va != 0 ? va : OSM_WV_IPCBUF_FALLBACK
}

fn osmWvPutBytes(*u8 src, int n) : int unsafe {
    let dst = core.bitcast<*u8>(osmWvIpcBuf() + OSM_WV_BYTES_AT);
    if n > 0 { core.memcpy(dst, src, n); }
    let words = (n + 7) / 8;
    var i = n;
    while i < words * 8 { dst[i] = u8(0); i += 1; }
    8 + words
}

fn osmWvCall(int slot, int label, view [8]int w, int nWords, ref [8]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_WV_SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap((label << 16) | (nWords & 4095));
    for i in 0..8 { r[3 + i] = u64.wrap(w[i]); }
    osmWvSyscall(mem.addr(r[0]));
    for i in 0..8 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    let st = core.bitcast<int>(r[0]);
    st != 0 ? -38 : outMr[0]
}

fn sysAppInit(*AppState a) : void ! WebviewError unsafe {
    let buf = osmWvIpcBuf();
    mem.cast<int>(core.bitcast<*u8>(buf + OSM_WV_RECV_SLOT_OFF))[0] = OSM_WV_DESKTOP_SLOT;
    let nm = "desktop";
    let len = osmWvPutBytes(nm.cstr(), nm.len());
    var [8]int w = [0; 8];
    var [8]int mr = [0; 8];
    let rc = osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_LOOKUP, w, len, ref mr);
    mem.cast<int>(core.bitcast<*u8>(buf + OSM_WV_RECV_SLOT_OFF))[0] = 0;
    if rc != 0 {
        return WebviewError.NoRuntime("OSMX desktop service is not running");
    }
    a[0].sys.desktopEp = OSM_WV_DESKTOP_SLOT;
    a[0].sys.quitFlag = 0;
}

// osmWvSleep waits as a task where there is one (the UI loop runs in
// main's): the program's other tasks, its HTTP server say, run meanwhile.
// A raw PROC_SLEEP held the worker, and an in-process server never got to
// answer the engine.
fn osmWvSleep(int ns) unsafe {
    let _ = sleep(Duration { nanos: ns });
}

fn osmWvShmFree(int id) unsafe {
    var [8]int w = [0; 8];
    w[0] = id;
    var [8]int mr = [0; 8];
    let _ = osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_SHM_FREE, w, 1, ref mr);
}

// the channel's header words
fn wvHdr(int chan) : *int unsafe { core.bitcast<*int>(chan) }

fn wvRingIn(int ring, int pos, *u8 src, int n) unsafe {
    let at = pos % WV_RING;
    let first = WV_RING - at;
    if first >= n {
        core.memcpy(core.bitcast<*u8>(ring + at), src, n);
    } else {
        core.memcpy(core.bitcast<*u8>(ring + at), src, first);
        core.memcpy(core.bitcast<*u8>(ring), core.bitcast<*u8>(core.bitcast<int>(src) + first), n - first);
    }
}

fn wvRingOut(int ring, int pos, *u8 dst, int n) unsafe {
    let at = pos % WV_RING;
    let first = WV_RING - at;
    if first >= n {
        core.memcpy(dst, core.bitcast<*u8>(ring + at), n);
    } else {
        core.memcpy(dst, core.bitcast<*u8>(ring + at), first);
        core.memcpy(core.bitcast<*u8>(core.bitcast<int>(dst) + first), core.bitcast<*u8>(ring), n - first);
    }
}

fn wvEngineState(int chan) : int unsafe { core.atomicLoad(mem.addr(wvHdr(chan)[6])) }

// wvSend puts one command in the ring, waiting (2 s at most) for room.
fn wvSend(int chan, int kind, view str data) : bool unsafe {
    if chan == 0 { return false; }
    let n = data.len();
    let need = 8 + ((n + 7) & ~7);
    if need > WV_RING { return false; }
    let h = wvHdr(chan);
    let head = h[2];
    var tries = 0;
    while WV_RING - (head - core.atomicLoad(mem.addr(h[3]))) < need {
        if tries >= 2000 || wvEngineState(chan) >= WV_EXITED { return false; }
        osmWvSleep(1000000);
        tries += 1;
    }
    let ring = chan + WV_RINGS_AT;
    var [2]u32 rec = [u32(0); 2];
    rec[0] = u32.wrap(n);
    rec[1] = u32.wrap(kind);
    wvRingIn(ring, head, core.bitcast<*u8>(mem.addr(rec[0])), 8);
    if n > 0 { wvRingIn(ring, head + 8, data.cstr(), n); }
    core.atomicStore(mem.addr(h[2]), head + need);
    true
}

fn osmWvEnginePath() : str? {
    let e = os.env("OSMX_WEBVIEW_ENGINE");
    if e != null && e != "" { return e; }
    for name in ["orb", "chromium"] {
        for dir in ["/disk/osmx/bin", "/disk/bin", "/bin", "/tmp/opm-bin"] {
            let p = "{dir}/{name}";
            if fs.exists(p) { return p; }
        }
    }
    null
}

// wvShowHtml sends a document, through a file when it is too big for the ring.
fn wvShowHtml(*WinState w, view str html) unsafe {
    let chan = w[0].sys.chan;
    if html.len() + 64 <= WV_RING / 2 {
        let _ = wvSend(chan, WV_CMD_HTML, html);
        return;
    }
    let a = w[0].app;
    a[0].sys.tmpPages += 1;
    let path = "/tmp/bismuth-webview-{os.pid()}-{a[0].sys.tmpPages}.html";
    match fs.write(path, html) {
        Ok => { let _ = wvSend(chan, WV_CMD_NAVIGATE, "file://{path}"); },
        Err(e) => eprint("webview: the page is too big to send ({html.len()} bytes): {e}"),
    }
}

// osmWvEngineOpen starts the engine for w; false leaves w as it was.
fn osmWvEngineOpen(*WinState w, Options o, int ww, int hh, str title) : bool unsafe {
    let eng = osmWvEnginePath();
    if eng == null { return false; }
    var [8]int sw = [0; 8];
    sw[0] = WV_RINGS_AT + 2 * WV_RING;
    var [8]int smr = [0; 8];
    if osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_SHM_CREATE, sw, 1, ref smr) < 0 { return false; }
    let id = smr[1];
    let chan = smr[2];
    let h = wvHdr(chan);
    for i in 0..8 { h[i] = 0; }
    h[1] = WV_RING;
    core.atomicStore(mem.addr(h[0]), WV_MAGIC);
    // what to show goes first: the engine reads it once it is up
    let _ = wvSend(chan, WV_CMD_INIT, "{ipcScript("__osmxWvPost(s)")}\n{o.initScript}");
    w[0].sys.chan = chan;
    // allowNavigation decides on the page's own navigations (an orb from
    // before ignores this and follows them itself)
    let _ = wvSend(chan, WV_CMD_FILTER, "");
    if !o.url.isEmpty() {
        let _ = wvSend(chan, WV_CMD_NAVIGATE, o.url);
    } else if !o.html.isEmpty() {
        wvShowHtml(w, o.html);
    }
    w[0].sys.chan = 0;
    let List<str> argv = [eng, "--webview", "{id}", "{ww}", "{hh}", title];
    let child = match process.start(argv, process.Options { stdin: .discard }) {
        Ok(c) => c,
        Err(e) => {
            osmWvShmFree(id);
            return false;
        },
    };
    // the engine maps the channel first thing, and retries while it is
    // refused, so the grant may follow the start
    if !osmWvShmGrant(id, child.pid()) {
        let _ = child.kill();
        let _ = child.tryWait();
        osmWvShmFree(id);
        return false;
    }
    // until it has its window (5 s at most)
    var waited = 0;
    while wvEngineState(chan) == 0 && waited < 500 {
        if (child.tryWait().or(null)) != null { break; }
        osmWvSleep(10000000);
        waited += 1;
    }
    if wvEngineState(chan) != WV_RUNNING {
        let _ = child.kill();
        let _ = child.tryWait();
        osmWvShmFree(id);
        return false;
    }
    w[0].sys = WinSys {
        winId: -1, shmId: -1, shmVa: 0, shmW: ww, shmH: hh,
        url: o.url, title: title, visible: true, minimized: false, maximized: false,
        x: 80, y: 48, w: ww, h: hh,
        chanId: id, chan: chan, engine: child,
    };
    true
}

// OSMX lets only a shared memory's creator, and the processes it granted,
// map it. osmWvShmGrant grants id to pid (on the pager, which answers even
// while init waits on a file server); osmWvShmGrantDesktop grants it to the
// process that registered the desktop service. An OSMX from before grants
// answers E_NOSYS, and maps there need none: that counts as granted.
fn osmWvShmGrant(int id, int pid) : bool unsafe {
    var [8]int w = [0; 8];
    w[0] = id;
    w[1] = pid;
    var [8]int mr = [0; 8];
    let rc = osmWvCall(OSM_WV_SLOT_PAGER, OSM_WV_PROC_SHM_GRANT, w, 2, ref mr);
    rc >= 0 || rc == -OSM_WV_E_NOSYS
}

fn osmWvShmGrantDesktop(int id) : bool unsafe {
    let name = "desktop";
    let len = osmWvPutBytes(name.cstr(), name.len());
    var [8]int w = [0; 8];
    w[0] = id;
    var [8]int mr = [0; 8];
    let rc = osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_SHM_GRANT, w, len, ref mr);
    rc >= 0 || rc == -OSM_WV_E_NOSYS
}

// osmWvEngineGone frees what the engine left; it has exited or is stopped.
fn osmWvEngineGone(*WinState w) unsafe {
    let c = w[0].sys.engine;
    if c != null {
        if (c.tryWait().or(null)) == null {
            let _ = c.kill();
        }
        let _ = c.tryWait();
    }
    w[0].sys.engine = null;
    if w[0].sys.chanId >= 0 { osmWvShmFree(w[0].sys.chanId); }
    w[0].sys.chanId = -1;
    w[0].sys.chan = 0;
}

// osmWvPump delivers the engine's events; true when there were some.
fn osmWvPump(*WinState w) : bool unsafe {
    var got = false;
    while w[0].sys.chan != 0 && !w[0].closed {
        let chan = w[0].sys.chan;
        let h = wvHdr(chan);
        core.atomicStore(mem.addr(h[7]), h[7] + 1);
        let tail = h[5];
        let head = core.atomicLoad(mem.addr(h[4]));
        if head - tail < 8 {
            if wvEngineState(chan) >= WV_EXITED {
                // the engine is gone (it crashed, or its host stopped answering)
                osmWvEngineGone(w);
                closed(w);
                return true;
            }
            return got;
        }
        var [2]u32 rec = [u32(0); 2];
        wvRingOut(chan + WV_RINGS_AT + WV_RING, tail, core.bitcast<*u8>(mem.addr(rec[0])), 8);
        let n = int(rec[0]);
        let kind = int(rec[1]);
        var text = "";
        if n > 0 {
            let buf = mem.alloc<u8>(n);
            wvRingOut(chan + WV_RINGS_AT + WV_RING, tail + 8, buf, n);
            text = core.strFromBytes(buf, n);
            mem.free(buf);
        }
        core.atomicStore(mem.addr(h[5]), tail + 8 + ((n + 7) & ~7));
        got = true;
        // a handler may destroy the window: nothing of the channel is used after one
        if kind == WV_EV_MESSAGE {
            message(w, text);
        } else if kind == WV_EV_LOADED {
            w[0].sys.url = text;
            loaded(w, text);
        } else if kind == WV_EV_CLOSE {
            closeRequested(w);
        } else if kind == WV_EV_NAVIGATE {
            // the page wants to leave: the window's filter decides, and the
            // page stays where it is when it says no
            if navigationAllowed(w, text) && !w[0].closed {
                let _ = wvSend(chan, WV_CMD_NAVIGATE, text);
            }
        }
    }
    got
}

fn osmWvPaint(*WinState w, Color bg) unsafe {
    if w[0].sys.shmVa == 0 || w[0].sys.shmW <= 0 || w[0].sys.shmH <= 0 { return; }
    let px = u32(0xff000000) | (u32(bg.r) << u32(16)) | (u32(bg.g) << u32(8)) | u32(bg.b);
    let accent = u32(0xff1e66e8);
    let p = core.bitcast<*u32>(w[0].sys.shmVa);
    let ww = w[0].sys.shmW;
    let hh = w[0].sys.shmH;
    for y in 0..hh {
        let col = y < 4 ? accent : px;
        let row = y * ww;
        for x in 0..ww { p[row + x] = col; }
    }
}

fn sysOpen(*AppState a, *WinState w, Options o) : void ! WebviewError unsafe {
    let ww = o.width > 120 ? o.width : 960;
    let hh = o.height > 80 ? o.height : 640;
    if osmWvEngineOpen(w, o, ww, hh, o.title.len() > 0 ? o.title : "Bismuth") { return; }
    var [8]int sw = [0; 8];
    sw[0] = ww * hh * 4;
    var [8]int smr = [0; 8];
    let src = osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_SHM_CREATE, sw, 1, ref smr);
    if src < 0 { return WebviewError.Failed("shmCreate failed"); }
    let shmId = smr[1];
    let shmVa = smr[2];
    if !osmWvShmGrantDesktop(shmId) {
        osmWvShmFree(shmId);
        return WebviewError.Failed("can't grant the window's memory to the desktop");
    }

    let title = o.title.len() > 0 ? o.title : "Bismuth";
    let len = osmWvPutBytes(title.cstr(), title.len());
    var [8]int cw = [0; 8];
    cw[0] = ww;
    cw[1] = hh;
    cw[2] = shmId;
    cw[3] = 80;
    cw[4] = 48;
    var [8]int cmr = [0; 8];
    let crc = osmWvCall(a[0].sys.desktopEp, OSM_WM_CREATE, cw, len, ref cmr);
    if crc < 0 {
        var [8]int fw = [0; 8];
        fw[0] = shmId;
        var [8]int fmr = [0; 8];
        let _ = osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_SHM_FREE, fw, 1, ref fmr);
        return WebviewError.Failed("WM_CREATE failed");
    }
    w[0].sys = WinSys {
        winId: cmr[1],
        shmId: shmId,
        shmVa: shmVa,
        shmW: ww,
        shmH: hh,
        url: o.url,
        title: title,
        visible: o.visible,
        minimized: false,
        maximized: false,
        x: 80,
        y: 48,
        w: ww,
        h: hh,
        chanId: -1,
        chan: 0,
        engine: null,
    };
    let bg = o.background ?? Color { r: u8(22), g: u8(24), b: u8(30), a: u8(255) };
    osmWvPaint(w, bg);
    var [8]int pw = [0; 8];
    pw[0] = w[0].sys.winId;
    var [8]int pmr = [0; 8];
    let _ = osmWvCall(a[0].sys.desktopEp, OSM_WM_PRESENT, pw, 1, ref pmr);
}

fn sysRun(*AppState a) unsafe {
    let ep = a[0].sys.desktopEp;
    while !a[0].quitting && core.atomicLoad(mem.addr(a[0].sys.quitFlag)) == 0 && openCount(a) > 0 {
        drainPosted(a);
        if a[0].quitting || core.atomicLoad(mem.addr(a[0].sys.quitFlag)) != 0 { break; }
        var gotEv = false;
        for w in a[0].windows {
            if !w[0].closed && w[0].sys.chan != 0 {
                if osmWvPump(w) { gotEv = true; }
                continue;
            }
            if w[0].closed || w[0].sys.winId < 0 { continue; }
            var [8]int ew = [0; 8];
            ew[0] = w[0].sys.winId;
            var [8]int emr = [0; 8];
            let has = osmWvCall(ep, OSM_WM_POLL_EVENT, ew, 1, ref emr);
            if has > 0 {
                gotEv = true;
                if emr[1] == OSM_WEV_CLOSE {
                    deliver(a, Event.CloseRequested(Window { p: w }));
                }
            }
        }
        if !gotEv { osmWvSleep(16000000); }
    }
}

fn sysQuit(*AppState a) unsafe { core.atomicStore(mem.addr(a[0].sys.quitFlag), 1); }
fn sysWake(*AppState a) unsafe {}
fn sysNavigate(*WinState w, str url) unsafe {
    w[0].sys.url = url;
    let _ = wvSend(w[0].sys.chan, WV_CMD_NAVIGATE, url);
}
fn sysLoadHtml(*WinState w, str html) unsafe { if w[0].sys.chan != 0 { wvShowHtml(w, html); } }
fn sysEval(*WinState w, str script) unsafe { let _ = wvSend(w[0].sys.chan, WV_CMD_EVAL, script); }
fn sysUrl(*WinState w) : str unsafe { w[0].sys.url }

fn sysSetTitle(*WinState w, str title) unsafe {
    w[0].sys.title = title;
    if w[0].sys.chan != 0 {
        let _ = wvSend(w[0].sys.chan, WV_CMD_TITLE, title);
        return;
    }
    if w[0].sys.winId < 0 { return; }
    let len = osmWvPutBytes(title.cstr(), title.len());
    var [8]int tw = [0; 8];
    tw[0] = w[0].sys.winId;
    var [8]int tmr = [0; 8];
    let _ = osmWvCall(w[0].app[0].sys.desktopEp, OSM_WM_SET_TITLE, tw, len, ref tmr);
}

fn sysShow(*WinState w) unsafe { w[0].sys.visible = true; }
fn sysHide(*WinState w) unsafe { w[0].sys.visible = false; }
fn sysIsVisible(*WinState w) : bool unsafe { w[0].sys.visible }
fn sysNativeHandle(*WinState w) : NativeHandle unsafe { noHandle() }
fn sysFocus(*WinState w) unsafe {}
fn sysMinimize(*WinState w) unsafe { w[0].sys.minimized = true; }
fn sysIsMinimized(*WinState w) : bool unsafe { w[0].sys.minimized }
fn sysMaximize(*WinState w, bool on) unsafe { w[0].sys.maximized = on; }
fn sysIsMaximized(*WinState w) : bool unsafe { w[0].sys.maximized }
fn sysStartDrag(*WinState w) unsafe {}
fn sysPosition(*WinState w) : (int, int) unsafe { (w[0].sys.x, w[0].sys.y) }
fn sysSize(*WinState w) : (int, int) unsafe { (w[0].sys.w, w[0].sys.h) }
fn sysSetPosition(*WinState w, int x, int y) unsafe { w[0].sys.x = x; w[0].sys.y = y; }
fn sysSetSize(*WinState w, int width, int height) unsafe { w[0].sys.w = width; w[0].sys.h = height; }
fn sysSetMinSize(*WinState w, int width, int height) unsafe {}

fn sysDestroy(*WinState w) unsafe {
    if w[0].sys.chan != 0 {
        // ask it to go, then stop it if it hasn't within a second
        let chan = w[0].sys.chan;
        if wvSend(chan, WV_CMD_QUIT, "") {
            var waited = 0;
            while wvEngineState(chan) < WV_EXITED && waited < 100 {
                osmWvSleep(10000000);
                waited += 1;
            }
        }
        osmWvEngineGone(w);
    }
    if w[0].sys.winId >= 0 {
        var [8]int cw = [0; 8];
        cw[0] = w[0].sys.winId;
        var [8]int cmr = [0; 8];
        let _ = osmWvCall(w[0].app[0].sys.desktopEp, OSM_WM_CLOSE, cw, 1, ref cmr);
        w[0].sys.winId = -1;
    }
    if w[0].sys.shmId >= 0 {
        var [8]int fw = [0; 8];
        fw[0] = w[0].sys.shmId;
        var [8]int fmr = [0; 8];
        let _ = osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_SHM_FREE, fw, 1, ref fmr);
        w[0].sys.shmId = -1;
        w[0].sys.shmVa = 0;
    }
    closed(w);
}
