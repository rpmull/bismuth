// window on OSMX (--target osmx): a window on the OSMX desktop, which
// composites shared-memory surfaces (std.os.osmx speaks its protocol). The
// surface is the drawable area: width x height 32-bit pixels, row stride
// width * 4, in the screen's byte order (osmx.screen().bgr: B, G, R, X
// bytes when true). A program draws into it (w.native().display) and shows
// it with w.present(). A resizable window can be maximized, snapped and
// tiled from its title bar: the desktop asks for a size, the window takes a
// new surface there (the old one goes) and a Resize event follows, after
// which native() names the new one. Keys come as PC set-1 scancodes, which
// are the evdev codes for the main block; the E0 keys are mapped. The
// desktop has no clipboard, cursor shapes, pointer lock, focus events,
// minimizing or fullscreen for clients yet: those calls do nothing (the
// clipboard is the program's own).

import std.os.osmx;

struct Sys {
    osmx.DesktopWindow dw;
    int btns;            // the mouse buttons down, as the desktop's last event had them
    str clip;            // the program's own clipboard
}

fn sysZero() : Sys { Sys { dw: osmx.DesktopWindow {}, btns: 0, clip: "" } }

struct AccessSys { int unused; }

fn accessSysZero() : AccessSys { AccessSys { unused: 0 } }
fn accessActive(*State s) : bool { false }
fn accessUpdate(*State s, view AccessIndex old, bool was) {}
fn accessPump(*State s) {}
fn accessClose(*State s) {}

fn sysOpen(*State s, Options o) : void ! WindowError unsafe {
    if osmx.desktop() < 0 { return WindowError.NoDisplay("the OSMX desktop isn't running"); }
    var x = o.x ?? 120;
    var y = o.y ?? 60;
    if o.center && o.x == null && o.y == null {
        let sc = osmx.screen();
        if sc != null {
            x = max(0, (sc.width - o.width) / 2);
            y = max(0, (sc.height - o.height) / 2);
        }
    }
    let dw = osmx.openWindow(o.title, o.width, o.height, x, y);
    if dw == null { return WindowError.Failed("the OSMX desktop refused a {o.width}x{o.height} window"); }
    s[0].sys.dw = dw;
    if o.resizable { let _ = dw.setResizable(); }
}

// osmxKey maps the desktop's key code (set-1, 0x100 for an E0 key) to the
// evdev code std.window reports
fn osmxKey(int sc) : int {
    if sc < 0x100 { return sc & 0xff; }
    match sc & 0xff {
        0x1c => 96,     // keypad Enter
        0x1d => 97,     // right Ctrl
        0x35 => 98,     // keypad /
        0x37 => 99,     // Print Screen
        0x38 => 100,    // right Alt
        0x47 => 102,    // Home
        0x48 => 103,    // Up
        0x49 => 104,    // Page Up
        0x4b => 105,    // Left
        0x4d => 106,    // Right
        0x4f => 107,    // End
        0x50 => 108,    // Down
        0x51 => 109,    // Page Down
        0x52 => 110,    // Insert
        0x53 => 111,    // Delete
        0x5b => 125,    // left Super
        0x5c => 126,    // right Super
        0x5d => 127,    // Menu
        _ => 0,
    }
}

fn osmxButton(*State s, int changed, int now, int bit, MouseButton b) unsafe {
    if (changed & bit) == 0 { return; }
    push(s, (now & bit) != 0 ? Event.MouseDown(b) : Event.MouseUp(b));
}

fn osmxEvent(*State s, view osmx.WmEvent e) unsafe {
    match e.kind {
        osmx.WEV_KEY => {
            let down = e.b != 0;
            pushKey(s, osmxKey(e.a), down);
            let plain = (e.flags & (osmx.MOD_CTRL | osmx.MOD_ALT)) == 0;
            if down && plain && s[0].textInput && e.ch >= 32 && e.ch < 127 {
                pushText(s, "{char(u32(e.ch))}");
            }
        },
        osmx.WEV_MOUSE_MOVE => pushMove(s, f32(e.a), f32(e.b)),
        osmx.WEV_MOUSE_BTN => {
            pushMove(s, f32(e.a), f32(e.b));
            let now = e.c & 0xff;
            let changed = now ^ s[0].sys.btns;
            s[0].sys.btns = now;
            osmxButton(s, changed, now, osmx.BTN_LEFT, MouseButton.Left);
            osmxButton(s, changed, now, osmx.BTN_RIGHT, MouseButton.Right);
            osmxButton(s, changed, now, osmx.BTN_MIDDLE, MouseButton.Middle);
            var wheel = (e.c >> 8) & 0xff;
            if wheel >= 128 { wheel -= 256; }
            if wheel != 0 { push(s, Event.Scroll(0.0, f32(wheel))); }
        },
        osmx.WEV_CLOSE => push(s, Event.Close),
        osmx.WEV_RESIZE => {
            if ref s[0].sys.dw.attach(e.a, e.b) { pushResize(s, e.a, e.b); }
        },
        _ => {},
    }
}

fn sysPump(*State s) unsafe {
    // what the desktop has queued, up to a burst's worth a call
    for i in 0..256 {
        let e = s[0].sys.dw.poll();
        if e == null { return; }
        osmxEvent(s, e);
    }
}

// sysWait rests until the desktop has an event for the window, or ms pass.
// The desktop's own wait lasts up to its tick (about a second), so it
// serves long rests; shorter ones poll every few milliseconds.
fn sysWait(*State s, int ms) unsafe {
    if ms >= 1000 && s[0].sys.dw.canWait {
        let e = ref s[0].sys.dw.wait();
        if e != null { osmxEvent(s, e); }
        return;
    }
    var left = ms;
    while left > 0 {
        let e = s[0].sys.dw.poll();
        if e != null {
            osmxEvent(s, e);
            return;
        }
        let step = min(left, 4);
        osmx.sleep(step * 1000000);
        left -= step;
    }
}

fn sysPresent(*State s) unsafe { s[0].sys.dw.present(); }

fn sysSetBorderColor(*State s, BorderColor c) : bool { false }

fn sysSetTitle(*State s, str title) unsafe { s[0].sys.dw.setTitle(title); }

fn sysTitleBarHit(*State s, int x, int y) : TitleBarHit { TitleBarHit.Client }

fn sysNative(*State s) : Native unsafe {
    Native { kind: NATIVE_OSMX, display: core.bitcast<*u8>(s[0].sys.dw.addr), window: mem.null<u8>() }
}

fn sysClose(*State s) unsafe { ref s[0].sys.dw.close(); }

fn sysSetClipboard(*State s, str text) unsafe { s[0].sys.clip = text; }

fn sysClipboard(*State s) : str? unsafe { s[0].sys.clip.len() > 0 ? s[0].sys.clip : null }

fn sysSetCursor(*State s, Cursor c) {}

fn sysTextInput(*State s, bool on) {}
fn sysTextRect(*State s) {}

fn sysMinimize(*State s) {}
fn sysMaximize(*State s) {}
fn sysRestore(*State s) {}

fn osmxScreen(*State s) : (int, int) unsafe {
    let sc = osmx.screen();
    if sc == null { return (s[0].width, s[0].height); }
    (sc.width, sc.height)
}

// sysMonitors: the boot framebuffer, OSMX's one screen
fn sysMonitors(*State s) : List<Monitor> unsafe {
    let (w, h) = osmxScreen(s);
    let mode = VideoMode { width: w, height: h, refresh: 0.0 };
    [Monitor { name: "screen", x: 0, y: 0, width: w, height: h, workX: 0, workY: 0, workWidth: w, workHeight: h,
        scale: 1.0, primary: true, mode: mode, modes: [mode] }]
}

fn sysMonitor(*State s) : Monitor? unsafe { sysMonitors(s)[0] }

fn sysSetFullscreen(*State s, Fullscreen f) : bool { false }

fn sysPosition(*State s) : (int, int)? { null }
fn sysSetPosition(*State s, int x, int y) : bool { false }
fn sysDesktopSize(*State s) : (int, int) unsafe { osmxScreen(s) }

// sysSetSize gives the window a new surface of that size, which the
// desktop takes as its new size
fn sysSetSize(*State s, int w, int h) unsafe {
    if ref s[0].sys.dw.attach(w, h) { pushResize(s, w, h); }
}

fn sysPointerLock(*State s, bool on) : bool { false }
fn sysWarpPointer(*State s, f32 x, f32 y) : bool { false }
