// window on Linux, X11: monitors and video modes (RandR, through
// libxcb-randr loaded at run time; one monitor, the screen, without it),
// window state (minimize, maximize, fullscreen) and position.
//
// With a window manager (one that sets _NET_SUPPORTING_WM_CHECK on the
// root window) the window asks it through EWMH: _NET_WM_STATE client
// messages for maximized and fullscreen, WM_CHANGE_STATE for minimized,
// and reads its state back from _NET_WM_STATE and WM_STATE as they change.
// With none (a bare X server, Xvfb) nothing would happen, so the window
// does it itself: it unmaps to minimize, covers its monitor's work area to
// maximize and the monitor to go fullscreen, and puts back the geometry it
// had. Exclusive fullscreen sets the monitor's CRTC to the mode with
// RRSetCrtcConfig and back when the window leaves fullscreen or closes.

import std.interop.dl;

type XcbRandrReq = extern c fn(*u8, u32, u32) : u32;
type XcbRandrSetCrtc = extern c fn(*u8, u32, u32, u32, i16, i16, u32, u16, u32, *u32) : u32;
type XcbConfigure = extern c fn(*u8, u32, u16, *u32) : u32;

// XDisp is the display half of an X11 window's state.
struct XDisp {
    bool atomsReady;
    u32 aState;              // _NET_WM_STATE and its values
    u32 aFullscreen;
    u32 aMaxV;
    u32 aMaxH;
    u32 aHidden;
    u32 aWmState;            // WM_STATE (ICCCM: iconic or not)
    u32 aChangeState;        // WM_CHANGE_STATE
    u32 aWmCheck;            // _NET_SUPPORTING_WM_CHECK
    u32 aWorkarea;           // _NET_WORKAREA
    u32 aCurrentDesktop;
    u32 aActive;             // _NET_ACTIVE_WINDOW
    bool fixed;              // not resizable (min = max size)
    bool placed;             // positioned by the program (static gravity)
    // without a window manager: the state the window keeps itself
    bool selfMin;
    bool selfMax;
    bool selfFull;
    bool saved;              // the geometry before maximize or fullscreen
    [4]int geom;
    // RandR
    bool randrTried;
    *u8 randr;               // libxcb-randr's handle, null without it
    u32 modeCrtc;            // exclusive fullscreen: the CRTC changed (0: none)
    u32 oldMode;             // and the mode to put back
    [8]u32 crtcOutputs;
    int crtcOutputCount;
}

fn xdispZero() : XDisp {
    XDisp {
        atomsReady: false, aState: 0, aFullscreen: 0, aMaxV: 0, aMaxH: 0, aHidden: 0, aWmState: 0,
        aChangeState: 0, aWmCheck: 0, aWorkarea: 0, aCurrentDesktop: 0, aActive: 0,
        fixed: false, placed: false, selfMin: false, selfMax: false, selfFull: false,
        saved: false, geom: [0, 0, 0, 0],
        randrTried: false, randr: mem.null<u8>(), modeCrtc: 0, oldMode: 0,
        crtcOutputs: [0, 0, 0, 0, 0, 0, 0, 0], crtcOutputCount: 0,
    }
}

fn xdisp(*State s) : *XDisp unsafe {
    let d = mem.addr(s[0].sys.x.disp);
    if d[0].atomsReady { return d; }
    d[0].aState = x11Atom(s, "_NET_WM_STATE");
    d[0].aFullscreen = x11Atom(s, "_NET_WM_STATE_FULLSCREEN");
    d[0].aMaxV = x11Atom(s, "_NET_WM_STATE_MAXIMIZED_VERT");
    d[0].aMaxH = x11Atom(s, "_NET_WM_STATE_MAXIMIZED_HORZ");
    d[0].aHidden = x11Atom(s, "_NET_WM_STATE_HIDDEN");
    d[0].aWmState = x11Atom(s, "WM_STATE");
    d[0].aChangeState = x11Atom(s, "WM_CHANGE_STATE");
    d[0].aWmCheck = x11Atom(s, "_NET_SUPPORTING_WM_CHECK");
    d[0].aWorkarea = x11Atom(s, "_NET_WORKAREA");
    d[0].aCurrentDesktop = x11Atom(s, "_NET_CURRENT_DESKTOP");
    d[0].aActive = x11Atom(s, "_NET_ACTIVE_WINDOW");
    d[0].atomsReady = true;
    d
}

// x11HasWm is whether an EWMH window manager runs (its check window is on
// the root window).
fn x11HasWm(*State s) : bool unsafe {
    let d = xdisp(s);
    x11Words(s, x11Root(s), d[0].aWmCheck, 33).len() > 0      // WINDOW
}

fn x11Configure(*State s, u16 mask, List<u32> values) unsafe {
    let x = s[0].sys.x;
    var [7]u32 v = [0, 0, 0, 0, 0, 0, 0];
    for i, n in values { v[i] = n; }
    x11Fn<XcbConfigure>(s, "xcb_configure_window")(x.conn, x.win, mask, mem.addr(v[0]));
    x.flush(x.conn);
}

// x11SetGeometry moves and resizes the window (x, y, width, height) and
// raises it.
fn x11SetGeometry(*State s, int x, int y, int w, int h) unsafe {
    x11Configure(s, 79, [u32.wrap(x), u32.wrap(y), u32.wrap(max(w, 1)), u32.wrap(max(h, 1)), 0]);   // X Y W H, STACK_MODE Above
}

// x11SaveGeometry remembers where the window is, once, to go back to.
fn x11SaveGeometry(*State s) unsafe {
    let d = xdisp(s);
    if d[0].saved { return; }
    let (ox, oy) = x11Origin(s);
    d[0].geom = [ox, oy, s[0].width, s[0].height];
    d[0].saved = true;
}

fn x11PutBack(*State s) unsafe {
    let d = xdisp(s);
    if !d[0].saved { return; }
    d[0].saved = false;
    let g = d[0].geom;
    x11SetGeometry(s, g[0], g[1], g[2], g[3]);
}

// x11WmMessage sends the window manager a client message about the window.
fn x11WmMessage(*State s, u32 kind, u32 a, u32 b, u32 c) unsafe {
    let x = s[0].sys.x;
    // xcb_client_message_event_t: type 33, format 32, sequence, window, type, data
    var [8]u32 ev = [0, 0, 0, 0, 0, 0, 0, 0];
    ev[0] = 33 | (32 << 8);
    ev[1] = x.win;
    ev[2] = kind;
    ev[3] = a;
    ev[4] = b;
    ev[5] = c;
    ev[6] = 1;            // source: an application
    // SubstructureRedirect | SubstructureNotify
    x11Fn<XcbSendEvent>(s, "xcb_send_event")(x.conn, 0, x11Root(s), 1572864, mem.cast<u8>(mem.addr(ev[0])));
    x.flush(x.conn);
}

// x11NetState adds (1) or removes (0) _NET_WM_STATE values.
fn x11NetState(*State s, u32 action, u32 a, u32 b) unsafe { x11WmMessage(s, xdisp(s)[0].aState, action, a, b); }

// x11StateProperty reads the window manager's view of the window again
// when _NET_WM_STATE or WM_STATE changes.
fn x11StateProperty(*State s, u32 prop) unsafe {
    let d = xdisp(s);
    if prop != d[0].aState && prop != d[0].aWmState { return; }
    var full = false;
    var maxV = false;
    var maxH = false;
    var hidden = false;
    for a in x11Words(s, s[0].sys.x.win, d[0].aState, u32(XCB_ATOM_ATOM)) {
        if a == d[0].aFullscreen { full = true; }
        if a == d[0].aMaxV { maxV = true; }
        if a == d[0].aMaxH { maxH = true; }
        if a == d[0].aHidden { hidden = true; }
    }
    let ws = x11Words(s, s[0].sys.x.win, d[0].aWmState, d[0].aWmState);
    if ws.len() > 0 && ws[0] == 3 { hidden = true; }      // IconicState
    if hidden {
        pushState(s, WindowState.Minimized);
    } else if full {
        pushState(s, WindowState.Fullscreen);
    } else if maxV && maxH {
        pushState(s, WindowState.Maximized);
    } else {
        pushState(s, WindowState.Normal);
    }
}

// x11SelfState is the state the window keeps itself with no window manager.
fn x11SelfState(*State s) unsafe {
    let d = xdisp(s);
    if d[0].selfMin {
        pushState(s, WindowState.Minimized);
    } else if d[0].selfFull {
        pushState(s, WindowState.Fullscreen);
    } else if d[0].selfMax {
        pushState(s, WindowState.Maximized);
    } else {
        pushState(s, WindowState.Normal);
    }
}

fn x11Minimize(*State s) unsafe {
    let x = s[0].sys.x;
    if x11HasWm(s) {
        x11WmMessage(s, xdisp(s)[0].aChangeState, 3, 0, 0);     // IconicState
        return;
    }
    let d = xdisp(s);
    if d[0].selfMin { return; }
    d[0].selfMin = true;
    x11Fn<XcbWinFn>(s, "xcb_unmap_window")(x.conn, x.win);
    x.flush(x.conn);
    x11SelfState(s);
}

fn x11Unminimize(*State s) unsafe {
    let x = s[0].sys.x;
    x.mapWindow(x.conn, x.win);
    x.flush(x.conn);
}

fn x11Maximize(*State s) unsafe {
    let d = xdisp(s);
    if x11HasWm(s) {
        if s[0].state == WindowState.Minimized { x11Unminimize(s); }
        x11NetState(s, 1, d[0].aMaxV, d[0].aMaxH);
        return;
    }
    if d[0].selfMin {
        d[0].selfMin = false;
        x11Unminimize(s);
    }
    if !d[0].selfMax && !d[0].selfFull {
        let m = x11Monitor(s);
        if m != null {
            x11SaveGeometry(s);
            x11SetGeometry(s, m.workX, m.workY, m.workWidth, m.workHeight);
        }
        d[0].selfMax = true;
    }
    x11SelfState(s);
}

fn x11Restore(*State s) unsafe {
    let d = xdisp(s);
    if x11HasWm(s) {
        if s[0].state == WindowState.Minimized {
            x11Unminimize(s);
            x11WmMessage(s, d[0].aActive, 1, 0, 0);
        } else if s[0].state == WindowState.Maximized {
            x11NetState(s, 0, d[0].aMaxV, d[0].aMaxH);
        }
        return;
    }
    if d[0].selfMin {
        d[0].selfMin = false;
        x11Unminimize(s);
    } else if d[0].selfMax {
        d[0].selfMax = false;
        if !d[0].selfFull { x11PutBack(s); }
    }
    x11SelfState(s);
}

fn x11SetFullscreen(*State s, Fullscreen f) : bool unsafe {
    let d = xdisp(s);
    var on = true;
    match f {
        Off => {
            on = false;
            x11RestoreMode(s);
        },
        Borderless => x11RestoreMode(s),
        Exclusive(mode) => if !x11SetMode(s, mode) { return false; },
    }
    if x11HasWm(s) {
        if on && s[0].state == WindowState.Minimized { x11Unminimize(s); }
        x11NetState(s, on ? 1 : 0, d[0].aFullscreen, 0);
        return true;
    }
    if on {
        if d[0].selfMin {
            d[0].selfMin = false;
            x11Unminimize(s);
        }
        let m = x11Monitor(s);
        if m == null { return false; }
        x11SaveGeometry(s);
        x11SetGeometry(s, m.x, m.y, m.width, m.height);
        d[0].selfFull = true;
    } else if d[0].selfFull {
        d[0].selfFull = false;
        if d[0].selfMax {
            let m = x11Monitor(s);
            if m != null { x11SetGeometry(s, m.workX, m.workY, m.workWidth, m.workHeight); }
        } else {
            x11PutBack(s);
        }
    }
    x11SelfState(s);
    true
}

fn x11Position(*State s) : (int, int)? unsafe { x11Origin(s) }

fn x11SetPosition(*State s, int px, int py) : bool unsafe {
    let d = xdisp(s);
    if !d[0].placed {
        d[0].placed = true;
        x11Hints(s, s[0].width, s[0].height);
    }
    x11Configure(s, 3, [u32.wrap(px), u32.wrap(py)]);
    true
}

fn x11SetSize(*State s, int w, int h) unsafe {
    if s[0].state == WindowState.Maximized || s[0].state == WindowState.Fullscreen { return; }
    if xdisp(s)[0].fixed { x11Hints(s, w, h); }
    x11Configure(s, 12, [u32.wrap(w), u32.wrap(h)]);
}

// ---------------------------------------------------------------- monitors

// x11Randr loads libxcb-randr and checks the server has RandR 1.3 or later
// (GetScreenResourcesCurrent, primary outputs), once; null without.
fn x11Randr(*State s) : *u8 unsafe {
    let d = xdisp(s);
    if d[0].randrTried { return d[0].randr; }
    d[0].randrTried = true;
    let maybe = dl.open("libxcb-randr.so.0");
    if maybe == null { return d[0].randr; }
    let lib = maybe;
    let names = ["xcb_randr_query_version", "xcb_randr_query_version_reply", "xcb_randr_get_screen_resources_current",
        "xcb_randr_get_screen_resources_current_reply", "xcb_randr_get_output_info", "xcb_randr_get_output_info_reply",
        "xcb_randr_get_crtc_info", "xcb_randr_get_crtc_info_reply", "xcb_randr_get_output_primary",
        "xcb_randr_get_output_primary_reply", "xcb_randr_set_crtc_config", "xcb_randr_set_crtc_config_reply"];
    for n in names {
        if !lib.has(n) { return d[0].randr; }
    }
    let conn = s[0].sys.x.conn;
    let q = core.bitcast<XcbRandrReq>(lib.sym("xcb_randr_query_version"))(conn, 1, 5);
    let r = core.bitcast<XcbInternAtomReply>(lib.sym("xcb_randr_query_version_reply"))(conn, q, mem.null<u8>());
    if mem.isNull(r) { return d[0].randr; }     // no RandR on the server
    // xcb_randr_query_version_reply_t: major at 8, minor at 12
    let ok = u32At(r, 8) > 1 || (u32At(r, 8) == 1 && u32At(r, 12) >= 3);
    cFree(r);
    if ok { d[0].randr = lib.handle; }
    d[0].randr
}

fn rrFn<T>(*State s, str name) : T unsafe { core.bitcast<T>(dl.Lib { handle: xdisp(s)[0].randr }.sym(name)) }

// rrReply sends a RandR request taking an id and a timestamp and waits for
// its reply (C memory the caller frees; null on an error).
fn rrReply(*State s, str req, u32 id, u32 ts) : *u8 unsafe {
    let conn = s[0].sys.x.conn;
    let c = rrFn<XcbRandrReq>(s, "xcb_randr_{req}")(conn, id, ts);
    rrFn<XcbInternAtomReply>(s, "xcb_randr_{req}_reply")(conn, c, mem.null<u8>())
}

// XOut is a connected output with a CRTC, as RandR describes it.
struct XOut {
    u32 output;
    u32 crtc;
    u32 mode;
    int x;
    int y;
    int width;
    int height;
    u16 rotation;
    str name;
    List<(u32, VideoMode)> modes;
    List<u32> crtcOutputs;      // the outputs the CRTC drives
}

// rrModeOf is a RandR mode info's (xcb_randr_mode_info_t, 32 bytes) size
// and refresh rate: the dot clock over the total pixels a frame.
fn rrModeOf(*u8 m) : VideoMode unsafe {
    let clock = f64(u32At(m, 8));
    var lines = f64(u16At(m, 24));
    let flags = u32At(m, 28);
    if (flags & 32) != 0 { lines *= 2.0; }       // DoubleScan
    if (flags & 16) != 0 { lines /= 2.0; }       // Interlace
    let total = f64(u16At(m, 16)) * lines;
    let hz = total > 0.0 ? clock / total : 0.0;
    VideoMode { width: u16At(m, 4), height: u16At(m, 6), refresh: f32((hz * 100.0).round() / 100.0) }
}

// x11Outputs lists the connected outputs that show something, with the
// config timestamp RRSetCrtcConfig needs, and the primary output.
fn x11Outputs(*State s) : (List<XOut>, u32, u32) unsafe {
    var outs = List<XOut>();
    if mem.isNull(x11Randr(s)) { return (outs, 0, 0); }
    let root = x11Root(s);
    let res = rrReply(s, "get_screen_resources_current", root, 0);
    if mem.isNull(res) { return (outs, 0, 0); }
    // xcb_randr_get_screen_resources_current_reply_t: config_timestamp at
    // 12, num_crtcs, num_outputs, num_modes at 16, 18, 20; then the CRTCs,
    // outputs and mode infos
    let cfg = u32At(res, 12);
    let nc = u16At(res, 16);
    let no = u16At(res, 18);
    let nm = u16At(res, 20);
    let outputIds = mem.offset(res, 32 + 4 * nc);
    let modeInfos = mem.offset(res, 32 + 4 * nc + 4 * no);
    let primary = rrReply(s, "get_output_primary", root, 0);
    var u32 prim = 0;
    if !mem.isNull(primary) {
        prim = u32At(primary, 8);
        cFree(primary);
    }
    for i in 0..no {
        let out = u32At(outputIds, 4 * i);
        let info = rrReply(s, "get_output_info", out, cfg);
        if mem.isNull(info) { continue; }
        // xcb_randr_get_output_info_reply_t: crtc at 12, connection at 24,
        // num_crtcs 26, num_modes 28, num_clones 32, name_len 34; then the
        // CRTCs, modes, clones and name
        let crtc = u32At(info, 12);
        let ncrtc = u16At(info, 26);
        let nmodes = u16At(info, 28);
        let nclones = u16At(info, 32);
        let nameLen = u16At(info, 34);
        if int(info[24]) != 0 || crtc == 0 {
            cFree(info);
            continue;
        }
        var modes = List<(u32, VideoMode)>();
        let ids = mem.offset(info, 36 + 4 * ncrtc);
        for k in 0..nmodes {
            let id = u32At(ids, 4 * k);
            for j in 0..nm {
                let mi = mem.offset(modeInfos, 32 * j);
                if u32At(mi, 0) == id { ref modes.push((id, rrModeOf(mi))); }
            }
        }
        let name = core.strFromBytes(mem.offset(info, 36 + 4 * (ncrtc + nmodes + nclones)), nameLen);
        cFree(info);
        let ci = rrReply(s, "get_crtc_info", crtc, cfg);
        if mem.isNull(ci) { continue; }
        // xcb_randr_get_crtc_info_reply_t: x, y, width, height at 12..18,
        // mode at 20, rotation at 24, num_outputs at 28; the outputs at 32
        var driven = List<u32>();
        for k in 0..u16At(ci, 28) { ref driven.push(u32At(ci, 32 + 4 * k)); }
        let xo = XOut {
            output: out, crtc: crtc, mode: u32At(ci, 20),
            x: i16At(ci, 12), y: i16At(ci, 14), width: u16At(ci, 16), height: u16At(ci, 18),
            rotation: u16.wrap(u16At(ci, 24)), name: name, modes: modes, crtcOutputs: driven,
        };
        cFree(ci);
        if xo.mode != 0 && xo.width > 0 { ref outs.push(xo); }
    }
    cFree(res);
    (outs, cfg, prim)
}

// x11WorkArea is _NET_WORKAREA for the current desktop (x, y, w, h), if a
// window manager sets it.
fn x11WorkArea(*State s) : [4]int? unsafe {
    let d = xdisp(s);
    let root = x11Root(s);
    let wa = x11Words(s, root, d[0].aWorkarea, 6);     // CARDINAL
    if wa.len() < 4 { return null; }
    let cur = x11Words(s, root, d[0].aCurrentDesktop, 6);
    var k = cur.len() > 0 ? int(cur[0]) : 0;
    if k * 4 + 4 > wa.len() { k = 0; }
    let r = [int(wa[k * 4]), int(wa[k * 4 + 1]), int(wa[k * 4 + 2]), int(wa[k * 4 + 3])];
    r
}

fn x11Monitors(*State s) : List<Monitor> unsafe {
    let scale = x11Dpi(s);
    let wa = x11WorkArea(s);
    var ms = List<Monitor>();
    let (outs, cfg, prim) = x11Outputs(s);
    for o in outs {
        var modes = List<VideoMode>();
        var cur = VideoMode { width: o.width, height: o.height, refresh: 0.0 };
        for p in o.modes {
            let (id, m) = p;
            ref modes.push(m);
            if id == o.mode { cur = m; }
        }
        ref ms.push(x11Monitor1(o.name, o.x, o.y, o.width, o.height, wa, scale, o.output == prim, cur, sortModes(modes)));
    }
    if ms.len() == 0 {
        // no RandR: the screen (xcb_screen_t's width and height in pixels
        // at 20 and 22)
        let w = u16At(s[0].sys.x.screen, 20);
        let h = u16At(s[0].sys.x.screen, 22);
        let m = VideoMode { width: w, height: h, refresh: 0.0 };
        ref ms.push(x11Monitor1("screen", 0, 0, w, h, wa, scale, true, m, [m]));
    }
    if !ms.any(m => m.primary) { ms[0].primary = true; }
    ms
}

fn x11Monitor1(str name, int x, int y, int w, int h, [4]int? wa, f32 scale, bool primary, VideoMode mode, List<VideoMode> modes) : Monitor {
    var m = Monitor {
        name: name, x: x, y: y, width: w, height: h, workX: x, workY: y, workWidth: w, workHeight: h,
        scale: scale, primary: primary, mode: mode, modes: modes,
    };
    if wa != null {
        // the work area is the desktop's; each monitor gets its part
        let ax = max(x, wa[0]);
        let ay = max(y, wa[1]);
        let bx = min(x + w, wa[0] + wa[2]);
        let by = min(y + h, wa[1] + wa[3]);
        if bx > ax && by > ay {
            m.workX = ax;
            m.workY = ay;
            m.workWidth = bx - ax;
            m.workHeight = by - ay;
        }
    }
    m
}

fn x11Monitor(*State s) : Monitor? unsafe {
    let (ox, oy) = x11Origin(s);
    monitorAt(x11Monitors(s), ox, oy, s[0].width, s[0].height)
}

// x11SetMode switches the window's monitor to a video mode it has; true
// when it shows that mode.
fn x11SetMode(*State s, VideoMode want) : bool unsafe {
    let (outs, cfg, prim) = x11Outputs(s);
    if outs.len() == 0 { return false; }
    let (ox, oy) = x11Origin(s);
    var best = -1;
    var most = -1;
    for i, o in outs {
        let n = overlap(ox, oy, max(s[0].width, 1), max(s[0].height, 1), o.x, o.y, o.width, o.height);
        if n > most || (n == most && o.output == prim) {
            most = n;
            best = i;
        }
    }
    let o = outs[best];
    var u32 id = 0;
    for p in o.modes {
        let (mid, m) = p;
        if id == 0 && m.width == want.width && m.height == want.height && (want.refresh <= 0.0 || (m.refresh - want.refresh).abs() < 0.5) { id = mid; }
    }
    if id == 0 { return false; }
    if id == o.mode { return true; }
    let d = xdisp(s);
    if !x11SetCrtc(s, o.crtc, cfg, o.x, o.y, id, o.rotation, o.crtcOutputs) { return false; }
    if d[0].modeCrtc == 0 {
        d[0].modeCrtc = o.crtc;
        d[0].oldMode = o.mode;
        d[0].crtcOutputCount = min(o.crtcOutputs.len(), 8);
        for i in 0..d[0].crtcOutputCount { d[0].crtcOutputs[i] = o.crtcOutputs[i]; }
    }
    true
}

fn x11SetCrtc(*State s, u32 crtc, u32 cfg, int x, int y, u32 mode, u16 rotation, List<u32> outputs) : bool unsafe {
    let conn = s[0].sys.x.conn;
    var [8]u32 outs = [0, 0, 0, 0, 0, 0, 0, 0];
    let n = min(outputs.len(), 8);
    for i in 0..n { outs[i] = outputs[i]; }
    let c = rrFn<XcbRandrSetCrtc>(s, "xcb_randr_set_crtc_config")(conn, crtc, 0, cfg, i16.wrap(x), i16.wrap(y), mode, rotation, u32.wrap(n), mem.addr(outs[0]));
    let r = rrFn<XcbInternAtomReply>(s, "xcb_randr_set_crtc_config_reply")(conn, c, mem.null<u8>());
    if mem.isNull(r) { return false; }
    let ok = int(r[1]) == 0;       // status: Success
    cFree(r);
    ok
}

// x11RestoreMode puts back the mode exclusive fullscreen changed.
fn x11RestoreMode(*State s) unsafe {
    let d = mem.addr(s[0].sys.x.disp);
    if d[0].modeCrtc == 0 { return; }
    let crtc = d[0].modeCrtc;
    d[0].modeCrtc = 0;
    let (outs, cfg, prim) = x11Outputs(s);
    for o in outs {
        if o.crtc == crtc { x11SetCrtc(s, crtc, cfg, o.x, o.y, d[0].oldMode, o.rotation, o.crtcOutputs); }
    }
}
