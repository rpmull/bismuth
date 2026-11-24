// window on Linux, X11: a client-drawn title bar (Options.clientTitleBar).
// The window manager is asked for no decorations (_MOTIF_WM_HINTS, which
// every common window manager reads), so the window has no frame and the
// program's bar is its title bar. A press on the caption that moves more
// than a few pixels hands the move to the window manager
// (_NET_WM_MOVERESIZE, after the press's implicit pointer grab is let go),
// two presses within 400 ms maximize or restore, and a band along each
// edge resizes (the same message with an edge). Presses there are not
// reported to the program; the window buttons and the excluded controls
// are its ordinary clicks. Without a window manager the bar does not move
// the window (nothing would), only the double click works. Over the
// bands the pointer shows the edge's resize cursor (x11BarHover), as a
// window manager's frame does.

type XcbUngrab = extern c fn(*u8, u32) : u32;

// XBar is the client-drawn title bar's half of an X11 window's state.
struct XBar {
    bool pending;       // a caption press waiting to become a drag or a click
    bool eatRelease;    // the release of a double click's second press
    int pressX;         // its root position
    int pressY;
    u32 lastTime;       // the last caption press's time, for a double click
    int lastX;
    int lastY;
    int edge;           // the resize edge the pointer is over (edgeIndex), whose cursor shows; -1 for none
}

fn xbarZero() : XBar { XBar { pending: false, eatRelease: false, pressX: 0, pressY: 0, lastTime: 0, lastX: 0, lastY: 0, edge: -1 } }

// x11BarOpen turns the window manager's decorations off before the window
// is mapped: _MOTIF_WM_HINTS { flags: MWM_HINTS_DECORATIONS, functions,
// decorations: 0, input mode, status }.
fn x11BarOpen(*State s, Options o) unsafe {
    if !o.clientTitleBar { return; }
    let x = s[0].sys.x;
    let a = x11Atom(s, "_MOTIF_WM_HINTS");
    if a == 0 { return; }
    var [5]u32 hints = [2, 0, 0, 0, 0];
    x.changeProperty(x.conn, 0, x.win, a, a, 32, 5, mem.cast<u8>(mem.addr(hints[0])));
    s[0].clientBar = true;
}

// x11BarBand is the resize band's depth: none while maximized, fullscreen
// or not resizable.
fn x11BarBand(*State s) : int unsafe {
    if s[0].state != WindowState.Normal || s[0].sys.x.disp.fixed { return 0; }
    max(4, int((6.0 * s[0].scale).round()))
}

fn sysTitleBarHitX11(*State s, int x, int y) : TitleBarHit unsafe {
    let band = x11BarBand(s);
    hitTitleBar(s[0].titleBar, x, y, s[0].width, s[0].height, band, band * 3, true)
}

// _NET_WM_MOVERESIZE directions
fn x11MoveDirection(TitleBarHit t) : int {
    match t {
        TopLeft => 0, Top => 1, TopRight => 2, Right => 3, BottomRight => 4,
        Bottom => 5, BottomLeft => 6, Left => 7, _ => 8,      // 8: move
    }
}

// x11MoveResize lets go of the press's grab and asks the window manager
// to move (direction 8) or resize the window with button 1 from the root
// position (rx, ry).
fn x11MoveResize(*State s, int rx, int ry, int direction) unsafe {
    let x = s[0].sys.x;
    x11Fn<XcbUngrab>(s, "xcb_ungrab_pointer")(x.conn, 0);     // XCB_CURRENT_TIME
    var [8]u32 ev = [0, 0, 0, 0, 0, 0, 0, 0];
    ev[0] = 33 | (32 << 8);
    ev[1] = x.win;
    ev[2] = x11Atom(s, "_NET_WM_MOVERESIZE");
    ev[3] = u32.wrap(rx);
    ev[4] = u32.wrap(ry);
    ev[5] = u32.wrap(direction);
    ev[6] = 1;            // button 1
    ev[7] = 1;            // source: an application
    // SubstructureRedirect | SubstructureNotify
    x11Fn<XcbSendEvent>(s, "xcb_send_event")(x.conn, 0, x11Root(s), 1572864, mem.cast<u8>(mem.addr(ev[0])));
    x.flush(x.conn);
}

// x11BarPress takes a left button press (xcb_button_press_event_t); true
// when the title bar used it (not reported to the program).
fn x11BarPress(*State s, *u8 e) : bool unsafe {
    if !s[0].clientBar || s[0].pointerLock { return false; }
    let time = u32At(e, 4);
    let rx = i16At(e, 20);
    let ry = i16At(e, 22);
    let hit = sysTitleBarHitX11(s, i16At(e, 24), i16At(e, 26));
    let b = mem.addr(s[0].sys.x.bar);
    match hit {
        Client | Minimize | Maximize | Close => { return false; },
        Caption => {
            let quick = b[0].lastTime != 0 && time - b[0].lastTime < 400 && (rx - b[0].lastX).abs() < 6 && (ry - b[0].lastY).abs() < 6;
            if quick {
                b[0].lastTime = 0;
                b[0].pending = false;
                b[0].eatRelease = true;
                if s[0].state == WindowState.Maximized { sysRestore(s); } else { sysMaximize(s); }
                return true;
            }
            b[0].lastTime = time;
            b[0].lastX = rx;
            b[0].lastY = ry;
            b[0].pending = true;
            b[0].pressX = rx;
            b[0].pressY = ry;
            return true;
        },
        _ => {
            if x11HasWm(s) { x11MoveResize(s, rx, ry, x11MoveDirection(hit)); }
            return true;
        },
    }
}

// x11BarMotion: a pending caption press that has moved is a drag.
fn x11BarMotion(*State s, *u8 e) unsafe {
    let b = mem.addr(s[0].sys.x.bar);
    if !b[0].pending { return; }
    let rx = i16At(e, 20);
    let ry = i16At(e, 22);
    if (rx - b[0].pressX).abs() + (ry - b[0].pressY).abs() < 4 { return; }
    b[0].pending = false;
    b[0].lastTime = 0;
    if x11HasWm(s) { x11MoveResize(s, rx, ry, 8); }
}

// x11BarRelease: true when the release ends a caption press (whose press
// the program never saw).
fn x11BarRelease(*State s) : bool unsafe {
    let b = mem.addr(s[0].sys.x.bar);
    if b[0].eatRelease {
        b[0].eatRelease = false;
        return true;
    }
    if !b[0].pending { return false; }
    b[0].pending = false;
    true
}

// x11BarHover shows a resize edge's cursor while the pointer is over the
// edge's band (at (x, y) in the window), and the program's again when it
// leaves.
fn x11BarHover(*State s, int x, int y) unsafe {
    if !s[0].clientBar { return; }
    let b = mem.addr(s[0].sys.x.bar);
    var edge = -1;
    if !s[0].pointerLock && !b[0].pending { edge = edgeIndex(sysTitleBarHitX11(s, x, y)); }
    if edge == b[0].edge { return; }
    b[0].edge = edge;
    x11ApplyCursor(s);
}
