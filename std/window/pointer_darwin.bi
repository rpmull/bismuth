// window on macOS: pointer lock and warping. A lock hides the cursor,
// parks it in the window's middle and detaches it from the mouse
// (CGAssociateMouseAndMouseCursorPosition(false)), so mouse events'
// deltaX and deltaY are the motion; it lets go while the window isn't key
// and comes back when it is. Warping is CGWarpMouseCursorPosition, in the
// global display space (points from the primary screen's top-left
// corner). Type-checked; not yet run on a Mac.

struct CGPoint { f64 x; f64 y; }

fn cgAssociate(bool on) unsafe {
    let f = cgFn<extern c fn(i32) : i32>("CGAssociateMouseAndMouseCursorPosition");
    if !mem.isNull(core.bitcast<*u8>(f)) { f(on ? 1 : 0); }
}

// cgWarp moves the pointer to a point in the window, in pixels.
fn cgWarp(*State s, f32 x, f32 y) : bool unsafe {
    let f = cgFn<extern c fn(CGPoint) : i32>("CGWarpMouseCursorPosition");
    if mem.isNull(core.bitcast<*u8>(f)) { return false; }
    let c = contentScreenRect(s);
    let k = scale(s);
    let p = CGPoint { x: c.x + f64(x) / k, y: primaryHeight() - (c.y + c.h) + f64(y) / k };
    f(p) == 0
}

// macPointerApply holds the pointer while locked and the window is key,
// and frees it otherwise.
fn macPointerApply(*State s) unsafe {
    let hold = s[0].pointerLock && s[0].focused;
    if hold == s[0].sys.pointerHeld { return; }
    s[0].sys.pointerHeld = hold;
    if hold {
        if !s[0].sys.cursorHidden { objc.call(objc.cls("NSCursor"), "hide"); }
        cgWarp(s, f32(s[0].width / 2), f32(s[0].height / 2));
        cgAssociate(false);
    } else {
        cgAssociate(true);
        if !s[0].sys.cursorHidden { objc.call(objc.cls("NSCursor"), "unhide"); }
    }
}

fn sysPointerLock(*State s, bool on) : bool unsafe {
    if cg() == null { return !on; }
    macPointerApply(s);
    true
}

// macDelta reports a mouse event's motion while the pointer is held.
fn macDelta(*State s, *u8 e) : bool unsafe {
    if !s[0].sys.pointerHeld { return false; }
    let k = scale(s);
    let dx = objc.msgRetF(e, objc.sel("deltaX")) * k;
    let dy = objc.msgRetF(e, objc.sel("deltaY")) * k;
    if dx != 0.0 || dy != 0.0 { push(s, Event.MouseDelta(f32(dx), f32(dy))); }
    true
}

fn sysWarpPointer(*State s, f32 x, f32 y) : bool unsafe {
    let ok = cgWarp(s, x, y);
    // a warp stops the mouse from moving the pointer for a moment, unless
    // it is detached anyway
    if !s[0].sys.pointerHeld { cgAssociate(true); }
    ok
}
