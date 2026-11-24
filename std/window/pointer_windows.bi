// window on Windows: pointer lock through raw input and ClipCursor. While
// locked the window takes the mouse's raw input (RegisterRawInputDevices,
// WM_INPUT: unaccelerated counts, or absolute positions from tablets and
// remote desktops, turned into differences), hides the cursor and clips it
// to the client area, which it lets go while it has no focus. Warping is
// SetCursorPos.

@link("user32") extern c fn RegisterRawInputDevices(*u8 devices, u32 n, u32 size) : i32;
@link("user32") extern c fn GetRawInputData(*u8 raw, u32 command, *u8 data, *u32 size, u32 header) : u32;
@link("user32") extern c fn ClipCursor(*Rect r) : i32;
@link("user32") extern c fn SetCursorPos(i32 x, i32 y) : i32;
@link("user32") extern c fn GetSystemMetrics(i32 index) : i32;

// WinPtr is the pointer half of a window's Win32 state.
struct WinPtr {
    bool clipped;
    bool haveAbs;       // an absolute position came before (to subtract from)
    int absX;
    int absY;
}

fn winPtrZero() : WinPtr { WinPtr { clipped: false, haveAbs: false, absX: 0, absY: 0 } }

// winRawMouse registers (or removes, with RIDEV_REMOVE) the window for the
// mouse's raw input: RAWINPUTDEVICE { usage page 1, usage 2 (mouse), flags,
// target }.
fn winRawMouse(*State s, bool on) : bool unsafe {
    var [2]u64 dev = [0, 0];
    let d = mem.cast<u8>(mem.addr(dev[0]));
    mem.cast<u16>(d)[0] = 1;
    mem.cast<u16>(d)[1] = 2;
    mem.cast<u32>(d)[1] = on ? 0 : 1;         // RIDEV_REMOVE
    dev[1] = on ? core.bitcast<u64>(s[0].sys.hwnd) : 0;
    RegisterRawInputDevices(d, 1, 16) != 0
}

// winClip clips the cursor to the client area while locked and focused,
// and frees it otherwise.
fn winClip(*State s) unsafe {
    let p = mem.addr(s[0].sys.ptr);
    let want = s[0].pointerLock && s[0].focused && s[0].state != WindowState.Minimized;
    if want {
        var cr = Rect { left: 0, top: 0, right: 0, bottom: 0 };
        GetClientRect(s[0].sys.hwnd, mem.addr(cr));
        var [2]i32 a = [0, 0];
        ClientToScreen(s[0].sys.hwnd, mem.addr(a));
        var r = Rect { left: a[0], top: a[1], right: a[0] + cr.right, bottom: a[1] + cr.bottom };
        ClipCursor(mem.addr(r));
        p[0].clipped = true;
    } else if p[0].clipped {
        ClipCursor(mem.null<Rect>());
        p[0].clipped = false;
    }
}

fn sysPointerLock(*State s, bool on) : bool unsafe {
    let p = mem.addr(s[0].sys.ptr);
    p[0].haveAbs = false;
    if on && !winRawMouse(s, true) { return false; }
    if !on { winRawMouse(s, false); }
    // hidden while locked (WM_SETCURSOR shows sys.cursor)
    s[0].sys.cursor = on ? mem.null<u8>() : winCursor(s[0].cursor);
    sysSetCursorNow(s);
    winClip(s);
    true
}

// winRawInput takes WM_INPUT: RAWINPUT's header (24 bytes) and RAWMOUSE
// (usFlags at 24, lLastX and lLastY at 36 and 40).
fn winRawInput(*State s, i64 lp) unsafe {
    if !s[0].pointerLock { return; }
    var [12]u32 buf;
    var u32 size = 48;
    let n = GetRawInputData(core.bitcast<*u8>(lp), 268435459, mem.cast<u8>(mem.addr(buf[0])), mem.addr(size), 24);   // RID_INPUT
    if n == 4294967295 || n < 48 || buf[0] != 0 { return; }      // RIM_TYPEMOUSE
    let flags = int(buf[6]) & 65535;
    let lx = int(i32.wrap(int(buf[9])));
    let ly = int(i32.wrap(int(buf[10])));
    var dx = lx;
    var dy = ly;
    if (flags & 1) != 0 {
        // MOUSE_MOVE_ABSOLUTE: 0..65535 over the screen (or the virtual
        // desktop): a difference from the last one, in pixels
        let virt = (flags & 2) != 0;
        let w = int(GetSystemMetrics(virt ? 78 : 0));    // SM_CXVIRTUALSCREEN, SM_CXSCREEN
        let h = int(GetSystemMetrics(virt ? 79 : 1));
        let ax = lx * w / 65535;
        let ay = ly * h / 65535;
        let p = mem.addr(s[0].sys.ptr);
        dx = p[0].haveAbs ? ax - p[0].absX : 0;
        dy = p[0].haveAbs ? ay - p[0].absY : 0;
        p[0].haveAbs = true;
        p[0].absX = ax;
        p[0].absY = ay;
    }
    if dx != 0 || dy != 0 { push(s, Event.MouseDelta(f32(dx), f32(dy))); }
}

fn sysWarpPointer(*State s, f32 x, f32 y) : bool unsafe {
    var [2]i32 a = [i32.wrap(int(x)), i32.wrap(int(y))];
    ClientToScreen(s[0].sys.hwnd, mem.addr(a));
    SetCursorPos(a[0], a[1]) != 0
}
