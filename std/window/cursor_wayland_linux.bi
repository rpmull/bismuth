// window on Linux, Wayland: cursor shapes from the cursor theme
// libwayland-cursor loads (wlLoadCursor), by name (cursorNames), attached
// to the window's cursor surface and shown with wl_pointer.set_cursor and
// the serial of the pointer's last enter. Hidden, and a locked pointer,
// set no surface. Without
// libwayland-cursor the compositor's cursor stays. While the pointer is
// over a resize edge of a client-drawn title bar window, that edge's
// resize cursor shows instead of the program's (wlBarHover).

// wlCursorAttach puts a shape's first image on the cursor surface; false
// when the theme has neither of its names.
fn wlCursorAttach(*Wl w, Cursor c) : bool unsafe {
    let (name, legacy) = cursorNames(c);
    wlCursorAttachNamed(w, name, legacy)
}

// wlCursorAttachNamed is wlCursorAttach for the theme's cursor called
// name, else legacy.
fn wlCursorAttachNamed(*Wl w, str name, str legacy) : bool unsafe {
    if mem.isNull(w[0].cursorTheme) || mem.isNull(w[0].cursorSurface) { return false; }
    if name == "" { return false; }
    var cursor = w[0].cursorGet(w[0].cursorTheme, name.cstr());
    if mem.isNull(cursor) { cursor = w[0].cursorGet(w[0].cursorTheme, legacy.cstr()); }
    if mem.isNull(cursor) { return false; }
    // struct wl_cursor { unsigned image_count; wl_cursor_image **images; char *name; }
    if mem.cast<u32>(cursor)[0] == 0 { return false; }
    let image = mem.cast<*u8>(mem.cast<*u8>(cursor)[1])[0];
    let buffer = w[0].cursorBuffer(image);
    if mem.isNull(buffer) { return false; }
    // struct wl_cursor_image { width, height, hotspot_x, hotspot_y, delay }
    let im = mem.cast<u32>(image);
    let m = w[0].marshal;
    let cs = w[0].cursorSurface;
    let v = wlV(w, cs);
    m(cs, 1, wlNone(), v, 0, buffer, i32(0), i32(0));                                         // attach
    m(cs, 2, wlNone(), v, 0, i32(0), i32(0), i32.wrap(int(im[0])), i32.wrap(int(im[1])));    // damage
    m(cs, 6, wlNone(), v, 0);                                                                   // commit
    w[0].cursorHotX = int(im[2]);
    w[0].cursorHotY = int(im[3]);
    true
}

// wlCursorShow sets the pointer's cursor to the window's, while the
// pointer is over the window.
fn wlCursorShow(*State s) unsafe {
    let w = wlOf(s);
    let p = w[0].pointer;
    if mem.isNull(p) || !w[0].pointerIn { return; }
    let hidden = s[0].cursor == Cursor.Hidden && w[0].bar.edgeShown == 0;
    if hidden || s[0].pointerLock {
        w[0].marshal(p, 0, wlNone(), wlV(w, p), 0, w[0].pointerSerial, mem.null<u8>(), i32(0), i32(0));
    } else if !mem.isNull(w[0].cursorSurface) {
        // set_cursor(serial, surface, hotspot)
        w[0].marshal(p, 0, wlNone(), wlV(w, p), 0, w[0].pointerSerial, w[0].cursorSurface,
            i32.wrap(w[0].cursorHotX), i32.wrap(w[0].cursorHotY));
    }
}

fn wlSetCursor(*State s, Cursor c) unsafe {
    let w = wlOf(s);
    // over a resize edge the edge's cursor stays until the pointer leaves it
    if w[0].bar.edgeShown != 0 { return; }
    if c != Cursor.Hidden && !wlCursorAttach(w, c) { wlCursorAttach(w, Cursor.Arrow); }
    wlCursorShow(s);
    w[0].flush(w[0].display);
}

// wlCursorUpdate attaches and shows the cursor the window should have: a
// resize edge's while the pointer is over one, else the program's.
fn wlCursorUpdate(*State s) unsafe {
    let w = wlOf(s);
    let edge = w[0].bar.edgeShown - 1;
    if edge >= 0 {
        let (name, legacy) = edgeCursorNames(edge);
        if !wlCursorAttachNamed(w, name, legacy) && !wlCursorAttach(w, edgeCursor(edge)) { wlCursorAttach(w, Cursor.Arrow); }
    } else if s[0].cursor != Cursor.Hidden && !wlCursorAttach(w, s[0].cursor) {
        wlCursorAttach(w, Cursor.Arrow);
    }
    wlCursorShow(s);
    w[0].flush(w[0].display);
}
