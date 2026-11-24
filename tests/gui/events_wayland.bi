// Wayland: input from a seat must come out of `for e in w` as events
// (wl_pointer, wl_keyboard with evdev codes, xkbcommon text, key repeat,
// scrolling, xdg_toplevel configure and activation). Headless compositors
// have no seat, so tools/ci/check-gui.sh runs this in weston's X11
// backend, nested in Xvfb under the kiosk shell (which makes the window
// fill weston's 640x480 output, so a position on the X screen is one on
// the window), and the test drives the X server with XTest through
// libX11 and libXtst. Output in events_wayland.out.
import std.window;
import std.interop.dl;
import std.os;
import std.time;

type XOpenDisplay = extern c fn(*u8) : *u8;
type XFlush = extern c fn(*u8) : i32;
type XTestMotion = extern c fn(*u8, i32, i32, i32, u64) : i32;
type XTestButton = extern c fn(*u8, u32, i32, u64) : i32;
type XTestKey = extern c fn(*u8, u32, i32, u64) : i32;

struct XTest {
    *u8 dpy;
    XFlush flush;
    XTestMotion motion;
    XTestButton button;
    XTestKey key;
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
        key: core.bitcast<XTestKey>(xtst.sym("XTestFakeKeyEvent")),
    }
}

impl XTest {
    fn move(view self, int x, int y) unsafe { self.motion(self.dpy, -1, i32.wrap(x), i32.wrap(y), 0); self.flush(self.dpy); }
    fn click(view self, int b, bool down) unsafe { self.button(self.dpy, u32.wrap(b), down ? 1 : 0, 0); self.flush(self.dpy); }
    // keys by evdev code: X keycodes are evdev + 8
    fn press(view self, int code, bool down) unsafe { self.key(self.dpy, u32.wrap(code + 8), down ? 1 : 0, 0); self.flush(self.dpy); }
}

// pump prints the window's events for a while; MouseMove only where it
// was sent, and one line for a run of repeats.
fn pump(window.Window w, int millis, ref bool repeated) {
    let start = time.now();
    while start.elapsed().nanos < millis * 1000000 {
        for e in w {
            match e {
                MouseMove(x, y) => if x == 40.0 && y == 25.0 { print("{e}"); },
                KeyDown(k, repeat, _) => if !repeat { print("{e}"); } else if !repeated { repeated = true; print("{e}"); },
                Text(t) => if !repeated || t != "a" { print("{e}"); },
                _ => print("{e}"),
            }
        }
        time.sleep(5.ms);
    }
}

fn main() unsafe {
    let w = window.open({ title: "bismuth events", width: 300, height: 200 }).expect("open");
    print("native {w.native().kind == window.NATIVE_WAYLAND ? "wayland" : "other"}");
    w.textInput(true);
    let x = xtest();
    var repeated = false;
    x.move(200, 200);
    pump(w, 500, ref repeated);       // the configure (kiosk: 640x480), focus, the pointer entering
    x.move(40, 25);
    pump(w, 200, ref repeated);
    x.click(1, true);
    x.click(1, false);
    x.click(3, true);
    x.click(3, false);
    x.click(4, true);                 // wheel up
    x.click(4, false);
    pump(w, 300, ref repeated);
    x.press(30, true);                // A, held for repeats
    pump(w, 900, ref repeated);
    x.press(30, false);
    x.press(42, true);                // Shift+B
    x.press(48, true);
    x.press(48, false);
    x.press(42, false);
    x.press(103, true);               // Up
    x.press(103, false);
    x.press(1, true);                 // Escape
    x.press(1, false);
    pump(w, 500, ref repeated);
    w.close();
}
