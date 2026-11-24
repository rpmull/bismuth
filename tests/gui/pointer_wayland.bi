// Wayland: pointer lock through zwp_pointer_constraints_v1 and
// zwp_relative_pointer_v1. Locked, pointer motion comes out as MouseDelta
// and no MouseMove; a warp is the lock's cursor position hint, and with
// no lock Wayland lets no client warp (false). Run like
// events_wayland.bi: in weston's X11 backend nested in Xvfb under the
// kiosk shell, driven by XTest through libX11 and libXtst. Output in
// pointer_wayland.out.
// (The window is clicked once: weston locks only the pointer of a surface
// that was clicked last.)
import std.window;
import std.interop.dl;

type XOpenDisplay = extern c fn(*u8) : *u8;
type XFlush = extern c fn(*u8) : i32;
type XTestMotion = extern c fn(*u8, i32, i32, i32, u64) : i32;
type XTestButton = extern c fn(*u8, u32, i32, u64) : i32;

struct XTest {
    *u8 dpy;
    XFlush flush;
    XTestMotion motion;
    XTestButton button;
}

fn xtest() : XTest unsafe {
    let x11 = dl.open("libX11.so.6") ?? panic("no libX11.so.6");
    let xtst = dl.open("libXtst.so.6") ?? panic("no libXtst.so.6");
    let dpy = core.bitcast<XOpenDisplay>(x11.sym("XOpenDisplay"))(mem.null<u8>());
    if mem.isNull(dpy) { panic("cannot open the X display"); }
    XTest {
        dpy: dpy,
        flush: core.bitcast<XFlush>(x11.sym("XFlush")),
        motion: core.bitcast<XTestMotion>(xtst.sym("XTestFakeMotionEvent")),
        button: core.bitcast<XTestButton>(xtst.sym("XTestFakeButtonEvent")),
    }
}

impl XTest {
    fn move(view self, int x, int y) unsafe { self.motion(self.dpy, -1, i32.wrap(x), i32.wrap(y), 0); self.flush(self.dpy); }
    fn click(view self) unsafe {
        self.button(self.dpy, 1, 1, 0);
        self.button(self.dpy, 1, 0, 0);
        self.flush(self.dpy);
    }
}

// pump prints the window's MouseDelta events and counts its MouseMoves.
fn pump(window.Window w, ref int moves) {
    for i in 0..60 {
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

fn main() unsafe {
    let w = window.open({ title: "pointer", width: 300, height: 200 }).expect("open");
    let x = xtest();
    var moves = 0;
    x.move(200, 200);
    pump(w, ref moves);
    print("warp unlocked: {w.warpPointer(10.0, 10.0)}");
    print("unlocked: MouseMove {moves > 0}");
    print("lock: {w.setPointerLock(true)}, {w.isPointerLocked()}");
    x.click();          // weston locks the pointer of the surface last clicked
    pump(w, ref moves);
    moves = 0;
    x.move(230, 210);
    pump(w, ref moves);
    x.move(220, 250);
    pump(w, ref moves);
    print("no MouseMove while locked: {moves == 0}");
    print("warp locked: {w.warpPointer(100.0, 100.0)}");
    print("unlock: {w.setPointerLock(false)}, {w.isPointerLocked()}");
    pump(w, ref moves);
    w.close();
}
