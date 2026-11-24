// Windows: pointer lock and warping. Locked, the window takes the mouse's
// raw input, so SendInput's relative motion comes out as MouseDelta (raw
// counts, no acceleration) and no MouseMove, and the cursor is clipped to
// the client area; unlocked, the clip is gone and warpPointer puts the
// cursor at a point of the client area. SendInput needs the desktop:
// tools/ci/check-gui.sh runs this in the logged-in session
// (run-desktop.ps1). Output in pointer_windows.out.
// (bic warns about the Win32 names below: they are the C names.)
import std.window;

@link("user32") extern c fn SendInput(u32 n, *u8 inputs, i32 size) : u32;
@link("user32") extern c fn GetClipCursor(*[4]i32 r) : i32;
@link("user32") extern c fn GetCursorPos(*[2]i32 p) : i32;
@link("user32") extern c fn ClientToScreen(*u8 hwnd, *[2]i32 p) : i32;
@link("user32") extern c fn GetSystemMetrics(i32 index) : i32;
@link("user32") extern c fn GetForegroundWindow() : *u8;

// moveBy sends a relative mouse move (INPUT { type 0, MOUSEINPUT { dx, dy,
// mouseData, dwFlags MOUSEEVENTF_MOVE, time, dwExtraInfo } }, 40 bytes).
fn moveBy(int dx, int dy) unsafe {
    var [5]u64 input = [0, 0, 0, 0, 0];
    let p = mem.cast<i32>(mem.cast<u8>(mem.addr(input[0])));
    p[2] = i32.wrap(dx);
    p[3] = i32.wrap(dy);
    p[5] = 1;
    SendInput(1, mem.cast<u8>(mem.addr(input[0])), 40);
}

// pump prints the window's MouseDelta events and counts its MouseMoves.
fn pump(window.Window w, ref int moves) {
    for i in 0..30 {
        for e in w {
            match e {
                MouseDelta(dx, dy) => print("  {e}"),
                MouseMove(x, y) => { moves += 1; },
                _ => {},
            }
        }
        sleep(5.ms);
    }
}

// clip is the cursor's clip rectangle relative to the client area.
fn clip(window.Window w) : str unsafe {
    var [4]i32 r = [0, 0, 0, 0];
    GetClipCursor(mem.addr(r));
    if r[0] == 0 && r[1] == 0 && r[2] == GetSystemMetrics(78) && r[3] == GetSystemMetrics(79) { return "none"; }
    var [2]i32 o = [0, 0];
    ClientToScreen(w.native().window, mem.addr(o));
    if r[0] == o[0] && r[1] == o[1] && r[2] - r[0] == i32.wrap(w.width()) && r[3] - r[1] == i32.wrap(w.height()) { return "the client area"; }
    "{r[0]},{r[1]},{r[2]},{r[3]}"
}

fn main() unsafe {
    let w = window.open({ title: "pointer", width: 400, height: 300, center: true }).expect("open");
    var moves = 0;
    // raw input goes to the foreground window: wait until it is
    var n = 0;
    while GetForegroundWindow() != w.native().window && n < 400 {
        pump(w, ref moves);
        n += 30;
    }
    pump(w, ref moves);
    w.warpPointer(200.0, 150.0);
    pump(w, ref moves);
    print("lock: {w.setPointerLock(true)}, {w.isPointerLocked()}, clipped to {clip(w)}");
    pump(w, ref moves);
    moves = 0;
    moveBy(10, 5);
    pump(w, ref moves);
    moveBy(-3, 7);
    pump(w, ref moves);
    print("no MouseMove while locked: {moves == 0}");
    print("unlock: {w.setPointerLock(false)}, {w.isPointerLocked()}, clipped to {clip(w)}");
    print("warp: {w.warpPointer(50.0, 60.0)}");
    var [2]i32 c = [0, 0];
    GetCursorPos(mem.addr(c));
    var [2]i32 o = [0, 0];
    ClientToScreen(w.native().window, mem.addr(o));
    print("  at {c[0] - o[0]},{c[1] - o[1]} in the client area");
    w.close();
}
