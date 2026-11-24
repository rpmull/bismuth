// window on Windows: cursor shapes are the system's (LoadCursorW with an
// IDC_ number), set from WM_SETCURSOR while the pointer is over the
// client area, and at once when it is there as the shape changes.

@link("user32") extern c fn SetCursor(*u8 cursor) : *u8;
@link("user32") extern c fn GetCursorPos(*[2]i32 p) : i32;
@link("user32") extern c fn WindowFromPoint(i64 p) : *u8;
@link("user32") extern c fn ScreenToClient(*u8 hwnd, *[2]i32 p) : i32;

fn winCursor(Cursor c) : *u8 unsafe {
    let id = match c {
        Arrow => 32512,         // IDC_ARROW
        IBeam => 32513,         // IDC_IBEAM
        Hand => 32649,          // IDC_HAND
        Crosshair => 32515,     // IDC_CROSS
        ResizeEW => 32644,      // IDC_SIZEWE
        ResizeNS => 32645,      // IDC_SIZENS
        ResizeNWSE => 32642,    // IDC_SIZENWSE
        ResizeNESW => 32643,    // IDC_SIZENESW
        ResizeAll => 32646,     // IDC_SIZEALL
        NotAllowed => 32648,    // IDC_NO
        Wait => 32514,          // IDC_WAIT
        Hidden => 0,
    };
    if id == 0 { return mem.null<u8>(); }
    LoadCursorW(mem.null<u8>(), core.bitcast<*u16>(id))
}

fn sysSetCursor(*State s, Cursor c) unsafe {
    // none while the pointer is locked (pointer_windows.bi)
    s[0].sys.cursor = s[0].pointerLock ? mem.null<u8>() : winCursor(c);
    sysSetCursorNow(s);
}

// sysSetCursorNow shows the window's cursor if the pointer is over the
// client area now, without waiting for the next WM_SETCURSOR.
fn sysSetCursorNow(*State s) unsafe {
    var [2]i32 p = [0, 0];
    if GetCursorPos(mem.addr(p)) == 0 { return; }
    // POINT passed by value: x in the low 32 bits, y in the high
    let packed = i64(u32.wrap(int(p[0]))) | (i64(p[1]) << 32);
    if WindowFromPoint(packed) != s[0].sys.hwnd { return; }
    ScreenToClient(s[0].sys.hwnd, mem.addr(p));
    let x = int(p[0]);
    let y = int(p[1]);
    if x >= 0 && y >= 0 && x < s[0].width && y < s[0].height { SetCursor(s[0].sys.cursor); }
}
