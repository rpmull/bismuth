// X11: Text events from the keyboard mapping. XTest (through libX11 and
// libXtst, as tests/gui/events_wayland.bi drives weston) types keys into
// the window, which covers the screen of the X server it runs on, so it
// has the keyboard (no window manager: focus follows the pointer). Shift,
// Caps Lock and the keypad pick the keysym; Ctrl combinations, Enter and
// keys pressed with text input off type nothing. Then std.ui bound to the
// window turns text input on while its field is edited, and the field
// gets the typed text. Run under Xvfb by
// tools/ci/check-gui.sh; output in text_x11.out.
import std.window;
import std.ui;
import std.interop.dl;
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

fn pump(window.Window w, int ms) {
    let start = time.now();
    while start.elapsed().nanos < ms * 1000000 {
        for e in w {
            match e {
                Text(t) => print("{e}"),
                Preedit(t, c) => print("{e}"),
                _ => {},
            }
        }
        time.sleep(5.ms);
    }
}

// tap presses and releases evdev keys, holding the earlier ones down.
fn tap(view XTest x, List<int> codes) unsafe {
    for c in codes { x.press(c, true); }
    var i = codes.len() - 1;
    while i >= 0 {
        x.press(codes[i], false);
        i -= 1;
    }
}

fn main() unsafe {
    let w = window.open({ title: "bismuth text", width: 4000, height: 4000 }).expect("open");
    let x = xtest();
    x.move(100, 100);
    pump(w, 200);
    w.textInput(true);
    tap(x, [30]);              // a
    tap(x, [42, 30]);          // Shift+a
    tap(x, [2]);               // 1
    tap(x, [42, 2]);           // Shift+1
    tap(x, [57]);              // Space
    tap(x, [29, 30]);          // Ctrl+a: a shortcut
    tap(x, [28]);              // Enter: a key, not text
    tap(x, [58]);              // Caps Lock on
    tap(x, [48]);              // b
    tap(x, [42, 48]);          // Shift+b
    tap(x, [58]);              // Caps Lock off
    tap(x, [69]);              // Num Lock on
    tap(x, [79]);              // keypad 1
    tap(x, [69]);              // Num Lock off
    tap(x, [79]);              // keypad End
    tap(x, [53]);              // /
    pump(w, 300);
    print("text input off");
    w.textInput(false);
    tap(x, [30]);
    pump(w, 200);

    let gui = ui.new();
    gui.bindWindow(w);
    var name = "";
    var f = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    for i in 0..3 {
        for e in w { gui.feed(e); }
        gui.beginFrame(400, 300);
        gui.textField("Name", ref name);
        f = gui.itemRect();
        gui.endFrame();
        if i == 0 {
            // a click into the field (straight into the GUI, as tests do)
            gui.mouseMove(f.x + 5.0, f.y + 5.0);
            gui.mouseDown(window.MouseButton.Left);
            gui.mouseUp(window.MouseButton.Left);
        }
    }
    print("std.ui editing: text input {w.isTextInput()}");
    tap(x, [42, 35]);          // Shift+h
    tap(x, [23]);              // i
    tap(x, [28]);              // Enter ends the editing
    let start = time.now();
    while start.elapsed().nanos < 300000000 {
        for e in w { gui.feed(e); }
        gui.beginFrame(400, 300);
        gui.textField("Name", ref name);
        gui.endFrame();
        time.sleep(5.ms);
    }
    print("std.ui typed {name:?}, then text input {w.isTextInput()}");
    w.close();
}
