// window on Linux, X11: libxcb, loaded at run time so a program that
// imports window still starts (and reports NoDisplay) on a machine without
// X. window_linux.bi picks this or wayland_linux.bi; on a Wayland desktop
// this runs through XWayland (BISMUTH_WINDOW=x11).
//
// Keys: X servers on Linux number keys as evdev code + 8, which is what
// keyFromEvdev takes, so no keymap library is needed for physical keys.

import std.interop.dl;

type XcbConnect = extern c fn(*u8, *i32) : *u8;
type XcbConnErr = extern c fn(*u8) : i32;
type XcbConnFn = extern c fn(*u8);
type XcbGetSetup = extern c fn(*u8) : *u8;
type XcbRootsIter = extern c fn(*u8) : ScreenIter;
type XcbScreenNext = extern c fn(*ScreenIter);
type XcbGenId = extern c fn(*u8) : u32;
type XcbCreateWindow = extern c fn(*u8, u8, u32, u32, i16, i16, u16, u16, u16, u16, u32, u32, *u32) : u32;
type XcbWinFn = extern c fn(*u8, u32) : u32;
type XcbInternAtom = extern c fn(*u8, u8, u16, *u8) : u32;
type XcbInternAtomReply = extern c fn(*u8, u32, *u8) : *u8;
type XcbChangeProperty = extern c fn(*u8, u8, u32, u32, u32, u8, u32, *u8) : u32;
type XcbPoll = extern c fn(*u8) : *u8;
type XcbFlush = extern c fn(*u8) : i32;

// xcb_screen_iterator_t
struct ScreenIter {
    *u8 data;
    i32 rem;
    i32 index;
}

struct X11 {
    *u8 conn;
    u32 win;
    u32 atomProtocols;
    u32 atomDelete;
    u32 atomNetName;
    u32 atomUtf8;
    *u8 pending;            // an event read ahead to spot key auto-repeat
    *u8 lib;
    XcbConnFn disconnect;
    XcbWinFn mapWindow;
    XcbWinFn destroyWindow;
    XcbChangeProperty changeProperty;
    XcbPoll pollForEvent;
    XcbPoll pollForQueuedEvent;
    XcbFlush flush;
    *u8 screen;             // the xcb_screen_t the window is on
    XCur cur;               // cursor_x11_linux.bi
    u32 lastTime;           // the last input event's time, for selection requests
    XClip clip;             // clipboard_x11_linux.bi
    XText text;             // text_x11_linux.bi
    XIbus ibus;             // the input method: ibus_linux.bi
    XDisp disp;             // state, fullscreen, monitors: display_x11_linux.bi
    XPtr ptr;               // pointer lock: pointer_x11_linux.bi
    XBar bar;               // a client-drawn title bar: titlebar_x11_linux.bi
    bool focused;           // no FocusOut since the last FocusIn (true at first)
}

const XCB_CW_EVENT_MASK = 2048;
const XCB_EVENT_MASKS = 6454399; // key press/release, button press/release, pointer motion, exposure, structure notify, focus change, property change
const XCB_EVENT_MASK_PROPERTY_CHANGE = 4194304;
const XCB_ATOM_ATOM = 4;
const XCB_ATOM_RESOURCE_MANAGER = 23;
const XCB_ATOM_STRING = 31;
const XCB_ATOM_WM_NAME = 39;

fn x11Zero() : X11 unsafe {
    let n = mem.null<u8>();
    X11 {
        conn: n, win: 0, atomProtocols: 0, atomDelete: 0, atomNetName: 0, atomUtf8: 0,
        pending: n, lib: n,
        disconnect: core.bitcast<XcbConnFn>(n),
        mapWindow: core.bitcast<XcbWinFn>(n),
        destroyWindow: core.bitcast<XcbWinFn>(n),
        changeProperty: core.bitcast<XcbChangeProperty>(n),
        pollForEvent: core.bitcast<XcbPoll>(n),
        pollForQueuedEvent: core.bitcast<XcbPoll>(n),
        flush: core.bitcast<XcbFlush>(n),
        screen: n,
        cur: xcurZero(),
        lastTime: 0,
        clip: xclipZero(),
        text: xtextZero(),
        ibus: xibusZero(),
        disp: xdispZero(),
        ptr: xptrZero(),
        bar: xbarZero(),
        focused: true,
    }
}

fn x11Open(*State s, Options o) : void ! WindowError unsafe {
    let maybe = dl.open("libxcb.so.1");
    if maybe == null { return WindowError.NoDisplay("libxcb.so.1 is not installed"); }
    let lib = maybe;
    let ok = lib.has("xcb_connect") && lib.has("xcb_poll_for_queued_event");
    if !ok { return WindowError.NoDisplay("libxcb.so.1 lacks xcb_connect"); }
    let connect = core.bitcast<XcbConnect>(lib.sym("xcb_connect"));
    let connErr = core.bitcast<XcbConnErr>(lib.sym("xcb_connection_has_error"));
    let getSetup = core.bitcast<XcbGetSetup>(lib.sym("xcb_get_setup"));
    let rootsIter = core.bitcast<XcbRootsIter>(lib.sym("xcb_setup_roots_iterator"));
    let screenNext = core.bitcast<XcbScreenNext>(lib.sym("xcb_screen_next"));
    let genId = core.bitcast<XcbGenId>(lib.sym("xcb_generate_id"));
    let createWindow = core.bitcast<XcbCreateWindow>(lib.sym("xcb_create_window"));
    let internAtom = core.bitcast<XcbInternAtom>(lib.sym("xcb_intern_atom"));
    let internReply = core.bitcast<XcbInternAtomReply>(lib.sym("xcb_intern_atom_reply"));

    let xp = mem.addr(s[0].sys.x);
    xp[0].lib = lib.handle;
    xp[0].disconnect = core.bitcast<XcbConnFn>(lib.sym("xcb_disconnect"));
    xp[0].mapWindow = core.bitcast<XcbWinFn>(lib.sym("xcb_map_window"));
    xp[0].destroyWindow = core.bitcast<XcbWinFn>(lib.sym("xcb_destroy_window"));
    xp[0].changeProperty = core.bitcast<XcbChangeProperty>(lib.sym("xcb_change_property"));
    xp[0].pollForEvent = core.bitcast<XcbPoll>(lib.sym("xcb_poll_for_event"));
    xp[0].pollForQueuedEvent = core.bitcast<XcbPoll>(lib.sym("xcb_poll_for_queued_event"));
    xp[0].flush = core.bitcast<XcbFlush>(lib.sym("xcb_flush"));

    var i32 screenNum = 0;
    let conn = connect(mem.null<u8>(), mem.addr(screenNum));
    if connErr(conn) != 0 {
        xp[0].disconnect(conn);
        return WindowError.NoDisplay("cannot connect to the X server (is DISPLAY set?)");
    }
    xp[0].conn = conn;
    var it = rootsIter(getSetup(conn));
    var n = 0;
    while n < int(screenNum) && it.rem > 0 {
        screenNext(mem.addr(it));
        n += 1;
    }
    let scr = it.data;
    xp[0].screen = scr;
    let root = mem.cast<u32>(scr)[0];
    let visual = mem.cast<u32>(scr)[8];

    xp[0].win = genId(conn);
    var u32 events = u32(XCB_EVENT_MASKS);
    // where: as asked, centered on the primary monitor's work area, or 0, 0
    // for the window manager to place
    var px = o.x ?? 0;
    var py = o.y ?? 0;
    let placed = o.x != null || o.y != null || o.center;
    if o.center && o.x == null && o.y == null {
        let m = monitorAt(x11Monitors(s), 0, 0, 1, 1);
        if m != null {
            px = m.workX + (m.workWidth - o.width) / 2;
            py = m.workY + (m.workHeight - o.height) / 2;
        }
    }
    // depth and class copied from the parent, border 0
    createWindow(conn, 0, xp[0].win, root, i16.wrap(px), i16.wrap(py), u16.wrap(o.width), u16.wrap(o.height), 0, 1, visual,
        u32(XCB_CW_EVENT_MASK), mem.addr(events));

    xp[0].atomProtocols = atom(conn, internAtom, internReply, "WM_PROTOCOLS");
    xp[0].atomDelete = atom(conn, internAtom, internReply, "WM_DELETE_WINDOW");
    xp[0].atomNetName = atom(conn, internAtom, internReply, "_NET_WM_NAME");
    xp[0].atomUtf8 = atom(conn, internAtom, internReply, "UTF8_STRING");
    var del = xp[0].atomDelete;
    xp[0].changeProperty(conn, 0, xp[0].win, xp[0].atomProtocols, u32(XCB_ATOM_ATOM), 32, 1, mem.cast<u8>(mem.addr(del)));
    xp[0].disp.fixed = !o.resizable;
    xp[0].disp.placed = placed;
    x11Hints(s, o.width, o.height);
    x11SetTitle(s, o.title);
    x11BarOpen(s, o);
    xp[0].mapWindow(conn, xp[0].win);
    // the root's property changes: RESOURCE_MANAGER's Xft.dpi (the scale)
    var u32 rootEvents = u32(XCB_EVENT_MASK_PROPERTY_CHANGE);
    x11Fn<XcbChangeAttrs>(s, "xcb_change_window_attributes")(conn, root, u32(XCB_CW_EVENT_MASK), mem.addr(rootEvents));
    s[0].scale = x11Dpi(s);
    xp[0].flush(conn);
}

fn atom(*u8 conn, XcbInternAtom intern, XcbInternAtomReply reply, str name) : u32 unsafe {
    let cookie = intern(conn, 0, u16.wrap(name.len()), name.cstr());
    let r = reply(conn, cookie, mem.null<u8>());
    if mem.isNull(r) { return 0; }
    let a = mem.cast<u32>(r)[2];
    cFree(r);
    a
}

// x11Hints sets WM_NORMAL_HINTS (18 32-bit words): a fixed-size window's
// minimum and maximum size (PMinSize | PMaxSize), and for a placed one
// USPosition | PPosition with static gravity, so the window manager puts
// the drawable area itself, not its frame, at the position.
fn x11Hints(*State s, int w, int h) unsafe {
    let d = s[0].sys.x.disp;
    var [18]u32 hints = [0; 18];
    if d.fixed {
        hints[0] = hints[0] | 48;
        hints[5] = u32.wrap(w);
        hints[6] = u32.wrap(h);
        hints[7] = u32.wrap(w);
        hints[8] = u32.wrap(h);
    }
    if d.placed {
        hints[0] = hints[0] | 517;
        hints[17] = 10;           // StaticGravity
    }
    let x = s[0].sys.x;
    // WM_NORMAL_HINTS is atom 40, of type WM_SIZE_HINTS (41)
    x.changeProperty(x.conn, 0, x.win, 40, 41, 32, 18, mem.cast<u8>(mem.addr(hints)));
}

fn x11SetTitle(*State s, str title) unsafe {
    let x = s[0].sys.x;
    let n = u32.wrap(title.len());
    x.changeProperty(x.conn, 0, x.win, u32(XCB_ATOM_WM_NAME), u32(XCB_ATOM_STRING), 8, n, title.cstr());
    if x.atomNetName != 0 && x.atomUtf8 != 0 {
        x.changeProperty(x.conn, 0, x.win, x.atomNetName, x.atomUtf8, 8, n, title.cstr());
    }
    x.flush(x.conn);
}

fn x11Native(*State s) : Native unsafe {
    let x = s[0].sys.x;
    Native { kind: NATIVE_XCB, display: x.conn, window: core.bitcast<*u8>(int(x.win)) }
}

fn nextXEvent(*State s) : *u8 unsafe {
    let x = s[0].sys.x;
    if !mem.isNull(x.pending) {
        let e = x.pending;
        s[0].sys.x.pending = mem.null<u8>();
        return e;
    }
    x.pollForEvent(x.conn)
}

fn x11Pump(*State s) unsafe {
    while true {
        let e = nextXEvent(s);
        if mem.isNull(e) { break; }
        handleXEvent(s, e);
        cFree(e);
    }
    x11Recenter(s);
    ibusPump(s);
}

// x11Wait: the requests out, then poll on the connection's socket (an
// event xcb already read is waiting at once)
fn x11Wait(*State s, int ms) unsafe {
    let x = s[0].sys.x;
    if !mem.isNull(x.pending) { return; }
    x.flush(x.conn);
    let getFd = dl.Lib { handle: x.lib }.sym("xcb_get_file_descriptor");
    if mem.isNull(getFd) { return; }
    // struct pollfd { int fd; short events (POLLIN); short revents; }
    var u64 pfd = u64.wrap(int(core.bitcast<XcbGetFd>(getFd)(x.conn))) | (u64(1) << 32);
    wlcPoll(mem.addr(pfd), 1, i32(min(ms, 0x7FFFFFFF)));
}

fn i16At(*u8 e, int off) : int unsafe { int(mem.cast<i16>(mem.offset(e, off))[0]) }
fn u16At(*u8 e, int off) : int unsafe { int(mem.cast<u16>(mem.offset(e, off))[0]) }
fn u32At(*u8 e, int off) : u32 unsafe { mem.cast<u32>(mem.offset(e, off))[0] }

fn xButton(int b) : MouseButton {
    match b {
        1 => MouseButton.Left,
        2 => MouseButton.Middle,
        3 => MouseButton.Right,
        _ => MouseButton.Other,
    }
}

fn handleXEvent(*State s, *u8 e) unsafe {
    let kind = int(e[0]) & 127;
    let detail = int(e[1]);
    if kind >= 2 && kind <= 6 { s[0].sys.x.lastTime = u32At(e, 4); }    // keys, buttons, motion
    match kind {
        2 => x11KeyPress(s, e, false),
        3 => {
            // an auto-repeat is a release and a press with the same time
            // and key; report it as one repeated KeyDown
            let x = s[0].sys.x;
            let nx = x.pollForQueuedEvent(x.conn);
            if !mem.isNull(nx) {
                if (int(nx[0]) & 127) == 2 && int(nx[1]) == detail && u32At(nx, 4) == u32At(e, 4) {
                    x11KeyPress(s, nx, true);
                    cFree(nx);
                    return;
                }
                s[0].sys.x.pending = nx;
            }
            x11KeyRelease(s, e);
            pushKey(s, detail - 8, false);
        },
        4 => {
            if detail == 4 { push(s, Event.Scroll(0.0, 1.0)); }
            else if detail == 5 { push(s, Event.Scroll(0.0, -1.0)); }
            else if detail == 6 { push(s, Event.Scroll(-1.0, 0.0)); }
            else if detail == 7 { push(s, Event.Scroll(1.0, 0.0)); }
            else if detail == 1 && x11BarPress(s, e) {}      // the title bar's (titlebar_x11_linux.bi)
            else { push(s, Event.MouseDown(xButton(detail))); }
        },
        5 => if detail < 4 || detail > 7 {
            if detail != 1 || !x11BarRelease(s) { push(s, Event.MouseUp(xButton(detail))); }
        },
        6 => {
            x11BarMotion(s, e);
            x11BarHover(s, i16At(e, 24), i16At(e, 26));
            x11Motion(s, i16At(e, 24), i16At(e, 26));
        },
        9 => {
            pushFocus(s, true);
            s[0].sys.x.focused = true;
            x11PointerFocus(s, true);
            ibusFocus(s, s[0].textInput);
        },
        10 => {
            pushFocus(s, false);
            s[0].sys.x.focused = false;
            x11PointerFocus(s, false);
            ibusFocus(s, false);
            composeResetState(s, mem.addr(s[0].sys.compose));
        },
        22 => pushResize(s, u16At(e, 20), u16At(e, 22)),
        33 => if u32At(e, 12) == s[0].sys.x.atomDelete { push(s, Event.Close); },
        28 => x11Property(s, u32At(e, 4), u32At(e, 8)),     // PropertyNotify
        29 => x11ClipClear(s, e),           // SelectionClear
        34 => x11KeymapChanged(s),          // MappingNotify
        30 => x11ClipRequest(s, e),         // SelectionRequest
        _ => {},
    }
}

fn x11Close(*State s) unsafe {
    x11RestoreMode(s);
    let x = s[0].sys.x;
    if !mem.isNull(x.pending) { cFree(x.pending); }
    x11CursorClose(s);
    x11TextClose(s);
    ibusClose(s);
    x.destroyWindow(x.conn, x.win);
    x.flush(x.conn);
    x.disconnect(x.conn);
}

type XcbTranslate = extern c fn(*u8, u32, u32, i16, i16) : u32;

// x11Origin is where the window's drawable area's top-left corner is on
// the screen (xcb_translate_coordinates to the root), for accessibility's
// screen coordinates.
fn x11Origin(*State s) : (int, int) unsafe {
    let x = s[0].sys.x;
    let lib = dl.Lib { handle: x.lib };
    let tf = lib.sym("xcb_translate_coordinates");
    let rf = lib.sym("xcb_translate_coordinates_reply");
    if mem.isNull(tf) || mem.isNull(rf) || mem.isNull(x.conn) { return (0, 0); }
    let root = mem.cast<u32>(x.screen)[0];
    let cookie = core.bitcast<XcbTranslate>(tf)(x.conn, x.win, root, 0, 0);
    let r = core.bitcast<XcbInternAtomReply>(rf)(x.conn, cookie, mem.null<u8>());
    if mem.isNull(r) { return (0, 0); }
    let ox = i16At(r, 12);
    let oy = i16At(r, 14);
    cFree(r);
    (ox, oy)
}

// ---------------------------------------------------------------- requests by name, properties, the scale

fn x11Sym(*State s, str name) : *u8 unsafe { dl.Lib { handle: s[0].sys.x.lib }.sym(name) }

fn x11Fn<T>(*State s, str name) : T unsafe { core.bitcast<T>(x11Sym(s, name)) }

fn x11Root(*State s) : u32 unsafe { mem.cast<u32>(s[0].sys.x.screen)[0] }

fn x11Atom(*State s, str name) : u32 unsafe {
    atom(s[0].sys.x.conn, x11Fn<XcbInternAtom>(s, "xcb_intern_atom"), x11Fn<XcbInternAtomReply>(s, "xcb_intern_atom_reply"), name)
}

// XProp is a window property's value: its type, format (8, 16 or 32 bits
// an item) and bytes.
struct XProp {
    u32 kind;
    int format;
    List<u8> bytes;
}

// x11Prop reads a window's property (of any type when kind is 0), or null
// when the window has none.
fn x11Prop(*State s, u32 win, u32 prop, u32 kind) : XProp? unsafe {
    let x = s[0].sys.x;
    let get = x11Fn<XcbGetProperty>(s, "xcb_get_property");
    let reply = x11Fn<XcbInternAtomReply>(s, "xcb_get_property_reply");
    // up to 1 MB (the length is in 32-bit units)
    let r = reply(x.conn, get(x.conn, 0, win, prop, kind, 0, 262144), mem.null<u8>());
    if mem.isNull(r) { return null; }
    let format = int(r[1]);
    let typ = u32At(r, 8);
    let n = int(u32At(r, 16)) * (format / 8);
    var bytes = List<u8>();
    let v = mem.offset(r, 32);       // xcb_get_property_reply_t is 32 bytes; the value follows
    for i in 0..n { ref bytes.push(v[i]); }
    cFree(r);
    if typ == 0 { return null; }
    XProp { kind: typ, format: format, bytes: bytes }
}

// x11Words reads a property of 32-bit items (atoms, cardinals, windows).
fn x11Words(*State s, u32 win, u32 prop, u32 kind) : List<u32> unsafe {
    var out = List<u32>();
    let p = x11Prop(s, win, prop, kind);
    if p == null || p.format != 32 { return out; }
    let b = p.bytes;
    var i = 0;
    while i + 4 <= b.len() {
        ref out.push(u32(b[i]) | (u32(b[i + 1]) << 8) | (u32(b[i + 2]) << 16) | (u32(b[i + 3]) << 24));
        i += 4;
    }
    out
}

// x11Dpi is the scale Xft.dpi in the root window's RESOURCE_MANAGER
// property (the X resources xrdb loads, where desktops put their scale)
// gives: dpi / 96, or 1 without one.
fn x11Dpi(*State s) : f32 unsafe {
    let p = x11Prop(s, x11Root(s), u32(XCB_ATOM_RESOURCE_MANAGER), u32(XCB_ATOM_STRING));
    if p == null || p.bytes.len() == 0 { return 1.0; }
    let text = core.strFromBytes(mem.cast<u8>(p.bytes.asSlice().data()), p.bytes.len());
    for line in text.lines() {
        let l = line.trim();
        if !l.startsWith("Xft.dpi:") { continue; }
        let dpi = l.sub(8, l.len()).trim().parseFloat().or(0.0);
        if dpi > 0.0 { return f32(dpi) / 96.0; }
    }
    1.0
}

// x11Property takes a PropertyNotify: a new scale when the root's
// resources change.
fn x11Property(*State s, u32 win, u32 prop) unsafe {
    if win == x11Root(s) && prop == u32(XCB_ATOM_RESOURCE_MANAGER) { pushScale(s, x11Dpi(s)); }
    if win == s[0].sys.x.win { x11StateProperty(s, prop); }
}
