// window on Linux, Wayland: pointer lock through zwp_pointer_constraints_v1
// (lock_pointer, persistent: the compositor locks it again whenever the
// window has the pointer's focus) and zwp_relative_pointer_v1, whose
// unaccelerated motion is MouseDelta. While locked the cursor is hidden;
// warping is the locked pointer's cursor position hint, where the pointer
// shows when the lock ends (unlocked, Wayland lets no client warp it).

fn wlPointerLock(*State s, bool on) : bool unsafe {
    let w = wlOf(s);
    let m = w[0].marshal;
    if !on {
        wlDestroy(w, w[0].lockedPointer);
        w[0].lockedPointer = mem.null<u8>();
        w[0].locked = false;
        wlCursorShow(s);
        w[0].flush(w[0].display);
        return true;
    }
    if mem.isNull(w[0].constraints) || mem.isNull(w[0].relativeManager) || mem.isNull(w[0].pointer) { return false; }
    let p = w[0].proto;
    let none = mem.null<u8>();
    if mem.isNull(w[0].relativePointer) {
        w[0].relativePointer = m(w[0].relativeManager, 1, p[0].relativePointer, wlV(w, w[0].relativeManager), 0, none, w[0].pointer);
        let l = core.static<[1]*u8>("window.wl.relative");
        l[0][0] = core.fnAddr(bicWlRelativeMotion);
        w[0].addListener(w[0].relativePointer, mem.cast<u8>(l), mem.cast<u8>(s));
    }
    // lock_pointer(id, surface, pointer, region: all of it, lifetime: persistent)
    w[0].lockedPointer = m(w[0].constraints, 1, p[0].lockedPointer, wlV(w, w[0].constraints), 0, none, w[0].surface, w[0].pointer, none, u32(2));
    let l = core.static<[2]*u8>("window.wl.locked");
    l[0][0] = core.fnAddr(bicWlLocked);
    l[0][1] = core.fnAddr(bicWlUnlocked);
    w[0].addListener(w[0].lockedPointer, mem.cast<u8>(l), mem.cast<u8>(s));
    wlCursorShow(s);
    w[0].flush(w[0].display);
    true
}

export c fn bicWlLocked(*u8 data, *u8 lp) unsafe { wlOf(wlState(data))[0].locked = true; }
export c fn bicWlUnlocked(*u8 data, *u8 lp) unsafe { wlOf(wlState(data))[0].locked = false; }

export c fn bicWlRelativeMotion(*u8 data, *u8 rp, u32 hi, u32 lo, i32 dx, i32 dy, i32 rawX, i32 rawY) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    if !s[0].pointerLock || !w[0].locked { return; }
    let k = f32(w[0].bufScale);
    push(s, Event.MouseDelta(wlFixed(rawX) * k, wlFixed(rawY) * k));
}

// wlWarpPointer sets where the pointer shows when the lock ends, only
// while locked.
fn wlWarpPointer(*State s, f32 x, f32 y) : bool unsafe {
    let w = wlOf(s);
    if mem.isNull(w[0].lockedPointer) { return false; }
    let k = f32(w[0].bufScale);
    let lp = w[0].lockedPointer;
    // wl_fixed_t: 24.8 fixed point, in surface coordinates
    w[0].marshal(lp, 1, wlNone(), wlV(w, lp), 0, i32.wrap(int(x / k * 256.0)), i32.wrap(int(y / k * 256.0)));
    w[0].marshal(w[0].surface, 6, wlNone(), wlV(w, w[0].surface), 0);       // the hint applies on commit
    w[0].flush(w[0].display);
    true
}
