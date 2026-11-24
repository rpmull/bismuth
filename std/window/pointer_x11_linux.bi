// window on Linux, X11: pointer lock and warping. A lock is an active
// pointer grab confined to the window with the hidden cursor; motion is
// reported as MouseDelta from the last position, and once a pump the
// pointer is warped back to the window's middle so it never reaches an
// edge (as GLFW does without XInput2's raw motion). The grab lets go when
// the window loses the focus and comes back with it. A warp while locked
// is where the pointer shows when the lock ends, as on Wayland.

type XcbGrabPointer = extern c fn(*u8, u8, u32, u16, u8, u8, u32, u32, u32) : u32;
type XcbWarpPointer = extern c fn(*u8, u32, u32, i16, i16, u16, u16, i16, i16) : u32;

// XPtr is the pointer half of an X11 window's state.
struct XPtr {
    bool grabbed;
    int lastX;          // the last position seen while grabbed
    int lastY;
    bool hint;          // warped while locked: show it there after
    int hintX;
    int hintY;
}

fn xptrZero() : XPtr { XPtr { grabbed: false, lastX: 0, lastY: 0, hint: false, hintX: 0, hintY: 0 } }

fn x11Warp(*State s, int px, int py) unsafe {
    let x = s[0].sys.x;
    x11Fn<XcbWarpPointer>(s, "xcb_warp_pointer")(x.conn, 0, x.win, 0, 0, 0, 0, i16.wrap(px), i16.wrap(py));
    x.flush(x.conn);
}

// x11Grab grabs the pointer for a lock; false when the server refused
// (another client has it, or the window isn't viewable).
fn x11Grab(*State s) : bool unsafe {
    let x = s[0].sys.x;
    let hidden = x11CursorId(s, Cursor.Hidden);
    // owner events, ButtonPress | ButtonRelease | PointerMotion, both
    // modes asynchronous, confined to the window, the hidden cursor
    let c = x11Fn<XcbGrabPointer>(s, "xcb_grab_pointer")(x.conn, 1, x.win, 76, 1, 1, x.win, hidden, 0);
    let r = x11Fn<XcbInternAtomReply>(s, "xcb_grab_pointer_reply")(x.conn, c, mem.null<u8>());
    if mem.isNull(r) { return false; }
    let ok = int(r[1]) == 0;          // GrabSuccess
    cFree(r);
    if !ok { return false; }
    let p = mem.addr(s[0].sys.x.ptr);
    p[0].grabbed = true;
    p[0].lastX = s[0].width / 2;
    p[0].lastY = s[0].height / 2;
    x11Warp(s, p[0].lastX, p[0].lastY);
    true
}

fn x11Ungrab(*State s) unsafe {
    let p = mem.addr(s[0].sys.x.ptr);
    if !p[0].grabbed { return; }
    p[0].grabbed = false;
    let x = s[0].sys.x;
    x11Fn<XcbWinFn>(s, "xcb_ungrab_pointer")(x.conn, 0);
    x.flush(x.conn);
}

fn x11PointerLock(*State s, bool on) : bool unsafe {
    let p = mem.addr(s[0].sys.x.ptr);
    if !on {
        x11Ungrab(s);
        if p[0].hint { x11Warp(s, p[0].hintX, p[0].hintY); }
        p[0].hint = false;
        return true;
    }
    p[0].hint = false;
    // without the focus the lock waits for it (x11PointerFocus)
    if !s[0].sys.x.focused { return true; }
    x11Grab(s)
}

// x11PointerFocus takes and gives back the grab with the focus.
fn x11PointerFocus(*State s, bool focused) unsafe {
    if !s[0].pointerLock { return; }
    if focused {
        if !s[0].sys.x.ptr.grabbed { x11Grab(s); }
    } else {
        x11Ungrab(s);
    }
}

// x11Motion reports pointer motion: a position, or while locked how far
// it moved.
fn x11Motion(*State s, int px, int py) unsafe {
    let p = mem.addr(s[0].sys.x.ptr);
    if !p[0].grabbed {
        pushMove(s, f32(px), f32(py));
        return;
    }
    if px == p[0].lastX && py == p[0].lastY { return; }
    push(s, Event.MouseDelta(f32(px - p[0].lastX), f32(py - p[0].lastY)));
    p[0].lastX = px;
    p[0].lastY = py;
}

// x11Recenter warps a locked pointer back to the window's middle, after
// the pump has read the motion so far.
fn x11Recenter(*State s) unsafe {
    let p = mem.addr(s[0].sys.x.ptr);
    if !p[0].grabbed { return; }
    let cx = s[0].width / 2;
    let cy = s[0].height / 2;
    if p[0].lastX == cx && p[0].lastY == cy { return; }
    p[0].lastX = cx;
    p[0].lastY = cy;
    x11Warp(s, cx, cy);
}

fn x11WarpPointer(*State s, f32 px, f32 py) : bool unsafe {
    if s[0].pointerLock {
        let p = mem.addr(s[0].sys.x.ptr);
        p[0].hint = true;
        p[0].hintX = int(px);
        p[0].hintY = int(py);
        return true;
    }
    x11Warp(s, int(px), int(py));
    true
}
