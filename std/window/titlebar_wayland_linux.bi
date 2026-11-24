// window on Linux, Wayland: a client-drawn title bar
// (Options.clientTitleBar). The window asks for no decorations (no
// libdecor frame, no server-side mode from zxdg_decoration_manager_v1), so
// the program's bar is its title bar. A press on the caption that moves
// more than a few pixels is xdg_toplevel.move with the press's serial, two
// presses within 400 ms maximize or restore, a right click opens the
// compositor's window menu (show_window_menu), and a band along each edge
// is xdg_toplevel.resize. Presses there are not reported to the program;
// the window buttons and the excluded controls are its ordinary clicks.
// Over the bands the pointer shows the edge's resize cursor (wlBarHover),
// as libdecor's frame does.

// WlBar is the client-drawn title bar's half of the Wayland state (zeroed
// with it).
struct WlBar {
    f32 ptrX;           // the pointer, in framebuffer pixels
    f32 ptrY;
    bool pending;       // a caption press waiting to become a drag or a click
    bool eatRelease;    // the release of a press the bar used
    u32 serial;         // that press's
    f32 pressX;
    f32 pressY;
    u32 lastTime;       // the last caption press's, for a double click
    f32 lastX;
    f32 lastY;
    int edgeShown;      // the resize edge whose cursor shows: edgeIndex + 1, 0 for none
}

fn wlBarBand(*State s) : int unsafe {
    if s[0].state != WindowState.Normal || wlOf(s)[0].fixed { return 0; }
    max(4, int((6.0 * s[0].scale).round()))
}

fn sysTitleBarHitWl(*State s, int x, int y) : TitleBarHit unsafe {
    let band = wlBarBand(s);
    hitTitleBar(s[0].titleBar, x, y, s[0].width, s[0].height, band, band * 3, true)
}

// xdg_toplevel.resize_edge
fn wlResizeEdge(TitleBarHit t) : u32 {
    match t {
        Top => 1, Bottom => 2, Left => 4, TopLeft => 5, BottomLeft => 6,
        Right => 8, TopRight => 9, BottomRight => 10, _ => 0,
    }
}

// wlBarPress takes a pointer button press; true when the title bar used
// it (not reported to the program).
fn wlBarPress(*State s, u32 serial, u32 time, u32 button) : bool unsafe {
    let w = wlOf(s);
    if !s[0].clientBar || s[0].pointerLock || mem.isNull(w[0].toplevel) || mem.isNull(w[0].seat) { return false; }
    let b = mem.addr(w[0].bar);
    let hit = sysTitleBarHitWl(s, int(b[0].ptrX), int(b[0].ptrY));
    let tv = wlV(w, w[0].toplevel);
    let m = w[0].marshal;
    match hit {
        Client | Minimize | Maximize | Close => { return false; },
        Caption => {
            b[0].eatRelease = true;
            if button == 273 {          // BTN_RIGHT: the window menu, at the pointer in logical pixels
                let k = f32(max(w[0].bufScale, 1));
                m(w[0].toplevel, 4, wlNone(), tv, 0, w[0].seat, serial, i32(int(b[0].ptrX / k)), i32(int(b[0].ptrY / k)));
                return true;
            }
            if button != 272 { return false; }
            let quick = b[0].lastTime != 0 && time - b[0].lastTime < 400 && (b[0].ptrX - b[0].lastX).abs() < 6.0 && (b[0].ptrY - b[0].lastY).abs() < 6.0;
            if quick {
                b[0].lastTime = 0;
                b[0].pending = false;
                if s[0].state == WindowState.Maximized { wlRestore(s); } else { wlMaximize(s); }
                return true;
            }
            b[0].lastTime = time;
            b[0].lastX = b[0].ptrX;
            b[0].lastY = b[0].ptrY;
            b[0].pending = true;
            b[0].serial = serial;
            b[0].pressX = b[0].ptrX;
            b[0].pressY = b[0].ptrY;
            return true;
        },
        _ => {
            if button != 272 { return false; }
            b[0].eatRelease = true;
            m(w[0].toplevel, 6, wlNone(), tv, 0, w[0].seat, serial, wlResizeEdge(hit));
            return true;
        },
    }
}

// wlBarMotion records the pointer and turns a pending caption press that
// has moved into the compositor's move.
fn wlBarMotion(*State s, f32 x, f32 y) unsafe {
    let w = wlOf(s);
    let b = mem.addr(w[0].bar);
    b[0].ptrX = x;
    b[0].ptrY = y;
    if !b[0].pending { return; }
    if (x - b[0].pressX).abs() + (y - b[0].pressY).abs() < 4.0 { return; }
    b[0].pending = false;
    b[0].lastTime = 0;
    w[0].marshal(w[0].toplevel, 5, wlNone(), wlV(w, w[0].toplevel), 0, w[0].seat, b[0].serial);
}

// wlBarRelease: true when the release is of a press the bar used.
fn wlBarRelease(*State s) : bool unsafe {
    let b = mem.addr(wlOf(s)[0].bar);
    b[0].pending = false;
    if !b[0].eatRelease { return false; }
    b[0].eatRelease = false;
    true
}

// wlBarHover shows a resize edge's cursor while the pointer is over the
// edge's band, and the program's again when it leaves.
fn wlBarHover(*State s) unsafe {
    if !s[0].clientBar { return; }
    let b = mem.addr(wlOf(s)[0].bar);
    var edge = -1;
    if !s[0].pointerLock && !b[0].pending { edge = edgeIndex(sysTitleBarHitWl(s, int(b[0].ptrX), int(b[0].ptrY))); }
    if edge + 1 == b[0].edgeShown { return; }
    b[0].edgeShown = edge + 1;
    wlCursorUpdate(s);
}
