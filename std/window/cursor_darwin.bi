// window on macOS: cursor shapes are NSCursor's. The cursor is set again
// on each mouse move over the window, since AppKit resets it where views
// or the frame have cursor rectangles. The diagonal resize cursors are
// AppKit's private ones where it has them, as SDL and others use; Wait
// has no NSCursor and stays the arrow. Hidden hides the pointer
// ([NSCursor hide]) until another shape is set.

fn macCursor(Cursor c) : *u8 unsafe {
    let cls = objc.cls("NSCursor");
    let name = match c {
        Arrow => "arrowCursor",
        IBeam => "IBeamCursor",
        Hand => "pointingHandCursor",
        Crosshair => "crosshairCursor",
        ResizeEW => "resizeLeftRightCursor",
        ResizeNS => "resizeUpDownCursor",
        ResizeNWSE => "_windowResizeNorthWestSouthEastCursor",
        ResizeNESW => "_windowResizeNorthEastSouthWestCursor",
        ResizeAll => "closedHandCursor",
        NotAllowed => "operationNotAllowedCursor",
        Wait => "arrowCursor",
        Hidden => "arrowCursor",
    };
    let s = objc.sel(name);
    let responds = objc.send<extern c fn(*u8, *u8, *u8) : i8>();
    if responds(cls, objc.sel("respondsToSelector:"), s) == 0 { return objc.call(cls, "arrowCursor"); }
    objc.msg0(cls, s)
}

fn sysSetCursor(*State s, Cursor c) unsafe {
    let pool = objc.poolPush();
    let hide = c == Cursor.Hidden;
    if hide != s[0].sys.cursorHidden {
        objc.call(objc.cls("NSCursor"), hide ? "hide" : "unhide");
        s[0].sys.cursorHidden = hide;
    }
    objc.call(macCursor(c), "set");
    objc.poolPop(pool);
}

// macCursorMoved sets the window's cursor again as the pointer moves over it.
fn macCursorMoved(*State s) unsafe {
    if s[0].cursor != Cursor.Arrow && s[0].cursor != Cursor.Hidden { objc.call(macCursor(s[0].cursor), "set"); }
}
