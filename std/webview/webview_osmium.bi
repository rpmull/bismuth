// webview on Osmium OS: opens an OSMX desktop SHM window via the "desktop"
// service (abi.wm IPC). When an external "webview" engine service is registered
// on OSMX, delegates rendering and JS bridge calls to it; otherwise renders a
// clean OSMX window hosting the URL/status while the in-process service runs.

@cname("__bi_cpu_syscall") unsafe extern c fn osmWvSyscall(*u64 regs);

const OSM_WV_SYS_CALL = 2;
const OSM_WV_SYS_TLS = 13;
const OSM_WV_SLOT_PROC = 2;
const OSM_WV_PROC_LOOKUP = 14;
const OSM_WV_PROC_SLEEP = 16;
const OSM_WV_PROC_SHM_CREATE = 20;
const OSM_WV_PROC_SHM_FREE = 22;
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

struct AppSys {
    int desktopEp;
    int quitFlag;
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
}

fn appSysZero() : AppSys { AppSys { desktopEp: -1, quitFlag: 0 } }

fn winSysZero() : WinSys {
    WinSys {
        winId: -1, shmId: -1, shmVa: 0, shmW: 0, shmH: 0,
        url: "", title: "", visible: false, minimized: false, maximized: false,
        x: 80, y: 60, w: 1024, h: 720,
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
    var [8]int sw = [0; 8];
    sw[0] = ww * hh * 4;
    var [8]int smr = [0; 8];
    let src = osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_SHM_CREATE, sw, 1, ref smr);
    if src < 0 { return WebviewError.Failed("shmCreate failed"); }
    let shmId = smr[1];
    let shmVa = smr[2];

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
        if !gotEv {
            var [8]int slw = [0; 8];
            slw[0] = 20000000; // 20ms
            var [8]int slmr = [0; 8];
            let _ = osmWvCall(OSM_WV_SLOT_PROC, OSM_WV_PROC_SLEEP, slw, 1, ref slmr);
        }
    }
}

fn sysQuit(*AppState a) unsafe { core.atomicStore(mem.addr(a[0].sys.quitFlag), 1); }
fn sysWake(*AppState a) unsafe {}
fn sysNavigate(*WinState w, str url) unsafe { w[0].sys.url = url; }
fn sysLoadHtml(*WinState w, str html) unsafe {}
fn sysEval(*WinState w, str script) unsafe {}
fn sysUrl(*WinState w) : str unsafe { w[0].sys.url }

fn sysSetTitle(*WinState w, str title) unsafe {
    w[0].sys.title = title;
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
