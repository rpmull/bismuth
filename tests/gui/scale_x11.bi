// X11: w.scale() is Xft.dpi / 96 from the root window's RESOURCE_MANAGER
// property, and a Scale event follows a change to it (as xrdb or a
// desktop's settings daemon makes); key events carry the evdev scancode,
// also for a key Key has no name for. XTest (through libX11 and libXtst)
// presses the keys into the window, which covers the screen (no window
// manager: the keyboard follows the pointer). Run under Xvfb by
// tools/ci/check-gui.sh; output in scale_x11.out.
import std.window;
import std.interop.dl;

type XOpenDisplay = extern c fn(*u8) : *u8;
type XFlush = extern c fn(*u8) : i32;
type XDefaultRoot = extern c fn(*u8) : u64;
type XChangeProperty = extern c fn(*u8, u64, u64, u64, i32, i32, *u8, i32) : i32;
type XDisplaySize = extern c fn(*u8, i32) : i32;
type XTestMotion = extern c fn(*u8, i32, i32, i32, u64) : i32;
type XTestKey = extern c fn(*u8, u32, i32, u64) : i32;

struct X {
    *u8 dpy;
    *u8 x11;
    *u8 xtst;
}

fn xopen() : X unsafe {
    let x11 = dl.open("libX11.so.6") ?? panic("no libX11.so.6");
    let xtst = dl.open("libXtst.so.6") ?? panic("no libXtst.so.6");
    let dpy = core.bitcast<XOpenDisplay>(x11.sym("XOpenDisplay"))(mem.null<u8>());
    if mem.isNull(dpy) { panic("cannot open the X display"); }
    X { dpy: dpy, x11: x11.handle, xtst: xtst.handle }
}

impl X {
    fn sym<T>(view self, *u8 lib, str name) : T unsafe { core.bitcast<T>(dl.Lib { handle: lib }.sym(name)) }
    fn flush(view self) unsafe { self.sym<XFlush>(self.x11, "XSync")(self.dpy); }
    fn width(view self) : int unsafe { int(self.sym<XDisplaySize>(self.x11, "XDisplayWidth")(self.dpy, 0)) }
    fn height(view self) : int unsafe { int(self.sym<XDisplaySize>(self.x11, "XDisplayHeight")(self.dpy, 0)) }
    fn move(view self, int x, int y) unsafe {
        self.sym<XTestMotion>(self.xtst, "XTestFakeMotionEvent")(self.dpy, -1, i32.wrap(x), i32.wrap(y), 0);
        self.flush();
    }
    // keys by evdev code: X keycodes are evdev + 8
    fn press(view self, int code, bool down) unsafe {
        self.sym<XTestKey>(self.xtst, "XTestFakeKeyEvent")(self.dpy, u32.wrap(code + 8), down ? 1 : 0, 0);
        self.flush();
    }
    // setResources replaces the root window's RESOURCE_MANAGER (atom 23,
    // of type STRING, 31), as xrdb does
    fn setResources(view self, str text) unsafe {
        let root = self.sym<XDefaultRoot>(self.x11, "XDefaultRootWindow")(self.dpy);
        self.sym<XChangeProperty>(self.x11, "XChangeProperty")(self.dpy, root, 23, 31, 8, 0, text.cstr(), i32.wrap(text.len()));
        self.flush();
    }
}

// pump prints the window's events for a while, but for pointer motion.
fn pump(window.Window w, int ms) {
    var n = 0;
    while n < ms / 5 {
        for e in w {
            match e {
                MouseMove(x, y) => {},
                Focus(f) => {},
                _ => print("{e}"),
            }
        }
        sleep(5.ms);
        n += 1;
    }
}

fn main() unsafe {
    let x = xopen();
    x.setResources("Xft.antialias:\t1\nXft.dpi:\t144\nXft.hinting:\t1\n");
    let w = window.open({ title: "scale", width: x.width(), height: x.height() }).expect("open");
    print("scale {w.scale()}");
    x.move(100, 100);
    pump(w, 200);
    print("focused {w.isFocused()}");
    x.setResources("Xft.dpi:\t192\n");
    pump(w, 300);
    print("scale {w.scale()}");
    x.setResources("Xft.dpi:\t192\nXcursor.size:\t48\n");      // the same scale: no event
    pump(w, 200);
    // the key left of 1 (evdev 41), and the ISO key left of Z (evdev 86,
    // KEY_102ND), which Key has no name for
    for code in [41, 86] {
        x.press(code, true);
        x.press(code, false);
    }
    pump(w, 300);
    x.setResources("");
    pump(w, 300);
    print("scale {w.scale()}");
    w.close();
}
