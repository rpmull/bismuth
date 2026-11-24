// X11: dead keys and compose sequences, and an input method over IBus.
// XTest (libX11, libXtst) types into the window, which covers the screen
// of the X server it runs on; XChangeKeyboardMapping puts dead_acute and
// Multi_key on two spare keycodes first. With no input method
// (BISMUTH_IM=none), libxkbcommon's compose table makes the text: a dead
// key shows as Preedit and types nothing until the next key, which types
// the composed character; a key that breaks the sequence types nothing.
// Then, when an ibus-daemon serves this display (tools/ci/check-gui.sh
// starts one inside dbus-run-session when ibus is installed), a second
// window's keys go through IBus: its engine composes the same sequence
// and the Preedit and Text come back as its signals; std.ui then shows
// the composition in a field and takes the commit. Output in im_x11.out.
import std.os;
import std.window;
import std.ui;
import std.interop.dl;
import std.time;

type XOpenDisplay = extern c fn(*u8) : *u8;
type XFlush = extern c fn(*u8) : i32;
type XSync = extern c fn(*u8, i32) : i32;
type XTestKey = extern c fn(*u8, u32, i32, u64) : i32;
type XChangeMapping = extern c fn(*u8, i32, i32, *u64, i32) : i32;

const DEAD_KEYCODE = 200;      // X keycodes: evdev + 8
const MULTI_KEYCODE = 201;

struct XTest {
    *u8 dpy;
    XFlush flush;
    XTestKey key;
}

fn xtest() : XTest unsafe {
    let x11 = dl.open("libX11.so.6") ?? panic("no libX11.so.6");
    let xtst = dl.open("libXtst.so.6") ?? panic("no libXtst.so.6");
    let dpy = core.bitcast<XOpenDisplay>(x11.sym("XOpenDisplay"))(mem.null<u8>());
    if mem.isNull(dpy) { panic("cannot open the X display"); }
    // dead_acute and Multi_key on two spare keys
    var [2]u64 syms = [65105, 65312];
    let change = core.bitcast<XChangeMapping>(x11.sym("XChangeKeyboardMapping"));
    change(dpy, i32(DEAD_KEYCODE), 1, mem.addr(syms[0]), 1);
    change(dpy, i32(MULTI_KEYCODE), 1, mem.addr(syms[1]), 1);
    core.bitcast<XSync>(x11.sym("XSync"))(dpy, 0);
    XTest { dpy: dpy, flush: core.bitcast<XFlush>(x11.sym("XFlush")), key: core.bitcast<XTestKey>(xtst.sym("XTestFakeKeyEvent")) }
}

impl XTest {
    fn press(view self, int xcode, bool down) unsafe { self.key(self.dpy, u32.wrap(xcode), down ? 1 : 0, 0); self.flush(self.dpy); }
}

// tap presses and releases X keycodes one after another.
fn tap(view XTest x, List<int> xcodes) unsafe {
    for c in xcodes {
        x.press(c, true);
        x.press(c, false);
    }
}

fn pump(window.Window w, int ms) {
    let start = time.now();
    while start.elapsed().nanos < ms * 1000000 {
        for e in w {
            match e {
                Text(t) => print("  {e}"),
                Preedit(t, c) => print("  {e}"),
                _ => {},
            }
        }
        time.sleep(5.ms);
    }
}

fn main() unsafe {
    let x = xtest();
    let im = os.env("BISMUTH_IM") ?? "";
    os.setEnv("BISMUTH_IM", "none");
    let w = window.open({ title: "bismuth compose", width: 4000, height: 4000 }).expect("open");
    pump(w, 200);
    w.textInput(true);
    print("dead acute, e:");
    tap(x, [DEAD_KEYCODE, 26]);
    pump(w, 200);
    print("dead acute, Shift+a:");
    x.press(50, true);
    tap(x, [DEAD_KEYCODE, 38]);
    x.press(50, false);
    pump(w, 200);
    print("Multi_key, o, c:");
    tap(x, [MULTI_KEYCODE, 32, 54]);
    pump(w, 200);
    print("dead acute, then q (no such sequence), then a:");
    tap(x, [DEAD_KEYCODE, 24, 38]);
    pump(w, 200);
    print("dead acute, then text input off and on, then e:");
    tap(x, [DEAD_KEYCODE]);
    pump(w, 100);
    w.textInput(false);
    w.textInput(true);
    tap(x, [26]);
    pump(w, 200);
    w.close();

    if im == "none" {
        print("ibus: off (BISMUTH_IM=none)");
        return;
    }
    os.setEnv("BISMUTH_IM", "");
    let w2 = window.open({ title: "bismuth ibus", width: 4000, height: 4000 }).expect("open");
    let gui = ui.new();
    gui.bindWindow(w2);
    var name = "";
    var seen = List<str>();
    let start = time.now();
    var step = 0;
    while start.elapsed().nanos < 3000000000 {
        for e in w2 {
            match e {
                Text(t) => ref seen.push("{e}"),
                Preedit(t, c) => ref seen.push("{e}"),
                _ => {},
            }
            gui.feed(e);
        }
        gui.beginFrame(400, 300);
        gui.textField("Name", ref name);
        let f = gui.itemRect();
        gui.endFrame();
        if step == 0 {
            // into the field: text input, and the input context, go on
            gui.mouseMove(f.x + 5.0, f.y + 5.0);
            gui.mouseDown(window.MouseButton.Left);
            gui.mouseUp(window.MouseButton.Left);
        }
        if step == 5 { tap(x, [DEAD_KEYCODE]); }
        if step == 30 { print("ibus composing: {gui.preedit():?}, value {name:?}"); }
        if step == 31 { tap(x, [26]); }
        step += 1;
        time.sleep(10.ms);
    }
    if seen.len() == 0 {
        print("ibus: no input method answered");
    } else {
        print("ibus events: {seen}");
        print("ibus committed: value {name:?}, preedit {gui.preedit():?}");
    }
    w2.close();
}
