// X11: pointer lock and warping. While locked the window grabs the
// pointer, hides it and keeps it in its middle: XTest's relative motion
// comes out as MouseDelta and no MouseMove; unlocked, warpPointer moves
// it (a MouseMove); warped while locked, it shows there when unlocked. XTest goes through libX11 and libXtst, the window
// covers the screen. Run under Xvfb (-screen 0 1024x768x24) by
// tools/ci/check-gui.sh; output in pointer_x11.out.
import std.window;
import std.interop.dl;

type XOpenDisplay = extern c fn(*u8) : *u8;
type XFn1 = extern c fn(*u8) : i32;
type XDefaultRoot = extern c fn(*u8) : u64;
type XQueryPointer = extern c fn(*u8, u64, *u64, *u64, *i32, *i32, *i32, *i32, *u32) : i32;
type XTestMotion = extern c fn(*u8, i32, i32, i32, u64) : i32;
type XTestRelative = extern c fn(*u8, i32, i32, u64) : i32;

struct X {
    *u8 dpy;
    *u8 x11;
    *u8 xtst;
}

impl X {
    fn sym<T>(view self, *u8 lib, str name) : T unsafe { core.bitcast<T>(dl.Lib { handle: lib }.sym(name)) }
    fn sync(view self) unsafe { self.sym<XFn1>(self.x11, "XSync")(self.dpy); }
    fn moveTo(view self, int x, int y) unsafe {
        self.sym<XTestMotion>(self.xtst, "XTestFakeMotionEvent")(self.dpy, -1, i32.wrap(x), i32.wrap(y), 0);
        self.sync();
    }
    fn moveBy(view self, int dx, int dy) unsafe {
        self.sym<XTestRelative>(self.xtst, "XTestFakeRelativeMotionEvent")(self.dpy, i32.wrap(dx), i32.wrap(dy), 0);
        self.sync();
    }
    fn pointer(view self) : (int, int) unsafe {
        var u64 r = 0;
        var u64 c = 0;
        var i32 rx = 0;
        var i32 ry = 0;
        var i32 wx = 0;
        var i32 wy = 0;
        var u32 m = 0;
        let root = self.sym<XDefaultRoot>(self.x11, "XDefaultRootWindow")(self.dpy);
        self.sym<XQueryPointer>(self.x11, "XQueryPointer")(self.dpy, root, mem.addr(r), mem.addr(c), mem.addr(rx), mem.addr(ry), mem.addr(wx), mem.addr(wy), mem.addr(m));
        (int(rx), int(ry))
    }
}

fn xopen() : X unsafe {
    let x11 = dl.open("libX11.so.6") ?? panic("no libX11.so.6");
    let xtst = dl.open("libXtst.so.6") ?? panic("no libXtst.so.6");
    let dpy = core.bitcast<XOpenDisplay>(x11.sym("XOpenDisplay"))(mem.null<u8>());
    if mem.isNull(dpy) { panic("cannot open the X display"); }
    X { dpy: dpy, x11: x11.handle, xtst: xtst.handle }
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

fn main() unsafe {
    let x = xopen();
    let w = window.open({ title: "pointer", width: 1024, height: 768 }).expect("open");
    var moves = 0;
    x.moveTo(100, 100);
    pump(w, ref moves);
    print("unlocked: MouseMove {moves > 0}");
    print("lock: {w.setPointerLock(true)}, {w.isPointerLocked()}");
    pump(w, ref moves);
    moves = 0;
    x.moveBy(10, 5);
    pump(w, ref moves);
    x.moveBy(-3, 7);
    pump(w, ref moves);
    let p = x.pointer();
    print("no MouseMove while locked: {moves == 0}; the pointer kept in the middle: {p.0},{p.1}");
    print("warp while locked: {w.warpPointer(300.0, 200.0)}");
    pump(w, ref moves);
    print("unlock: {w.setPointerLock(false)}, {w.isPointerLocked()}");
    pump(w, ref moves);
    let h = x.pointer();
    print("  shown where warped to: {h.0},{h.1}");
    moves = 0;
    print("warp: {w.warpPointer(50.0, 60.0)}");
    pump(w, ref moves);
    let q = x.pointer();
    print("  at {q.0},{q.1}, MouseMove {moves > 0}");
    w.close();
}
