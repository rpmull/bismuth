// window on the web (--target web): the page's canvas is the window. The
// runtime (bic's runtime.js) takes the canvas the page names
// (Bismuth.canvas, else #canvas, else one it adds), sizes its drawing
// buffer to its CSS size times devicePixelRatio, and queues its input
// events, which sysPump reads as records of five 32-bit words: kind, two
// integers and two floats. Keys come as KeyboardEvent.code, mapped to
// evdev codes there. A page has one window; it can't be moved, resized or
// minimized by the program, and fullscreen and pointer lock need a click
// or key press first (the browser's rule): before one they do nothing.

extern c fn __bi_win_open(i32 width, i32 height, *u8 title, i32 titleLen, *u8 out) : i32;
extern c fn __bi_win_poll(*u8 buf, i32 cap) : i32;
extern c fn __bi_win_wait(i32 ms);
extern c fn __bi_win_title(*u8 p, i32 n);
extern c fn __bi_win_cursor(i32 k);
extern c fn __bi_win_text(i32 on);
extern c fn __bi_win_lock(i32 on) : i32;
extern c fn __bi_win_fullscreen(i32 on) : i32;
extern c fn __bi_win_set_clipboard(*u8 p, i32 n);
extern c fn __bi_win_clipboard(*u8 buf, i32 cap) : i32;
extern c fn __bi_win_screen(*u8 out);
extern c fn __bi_win_close();

const WEB_EVENTS = 64;   // records read a call

struct Sys {
    *u8 buf;      // WEB_EVENTS records of 20 bytes
}

fn sysZero() : Sys unsafe { Sys { buf: mem.null<u8>() } }

struct AccessSys { int unused; }

fn accessSysZero() : AccessSys { AccessSys { unused: 0 } }
fn accessActive(*State s) : bool { false }
fn accessUpdate(*State s, view AccessIndex old, bool was) {}
fn accessPump(*State s) {}
fn accessClose(*State s) {}

fn sysOpen(*State s, Options o) : void ! WindowError unsafe {
    let out = mem.alloc<i32>(4);
    defer mem.free(out);
    let t = o.title;
    if __bi_win_open(i32(o.width), i32(o.height), t.cstr(), i32(t.len()), mem.cast<u8>(out)) == 0 {
        return WindowError.NoDisplay("no page: std.window needs a browser (this runs under node)");
    }
    s[0].sys.buf = mem.cast<u8>(mem.alloc<i32>(WEB_EVENTS * 5));
    s[0].width = int(out[0]);
    s[0].height = int(out[1]);
    s[0].scale = mem.cast<f32>(out)[2];
}

fn sysPump(*State s) unsafe {
    let w = mem.cast<i32>(s[0].sys.buf);
    let f = mem.cast<f32>(s[0].sys.buf);
    loop {
        let n = int(__bi_win_poll(s[0].sys.buf, i32(WEB_EVENTS)));
        for i in 0..n {
            let r = i * 5;
            let a = int(w[r + 1]);
            let b = int(w[r + 2]);
            let x = f[r + 3];
            let y = f[r + 4];
            match int(w[r]) {
                1 => pushResize(s, a, b),
                2 => pushKey(s, a, true),
                3 => pushKey(s, a, false),
                4 => pushMove(s, x, y),
                5 => push(s, Event.MouseDelta(x, y)),
                6 => push(s, Event.MouseDown(webButton(a))),
                7 => push(s, Event.MouseUp(webButton(a))),
                8 => push(s, Event.Scroll(x, y)),
                9 => pushFocus(s, a != 0),
                10 => if s[0].textInput { pushText(s, "{char(u32(a))}"); },
                11 => pushScale(s, x),
                12 => push(s, Event.Close),
                13 => {
                    if a == 0 { s[0].fullscreen = Fullscreen.Off; }
                    pushState(s, a != 0 ? WindowState.Fullscreen : WindowState.Normal);
                },
                _ => {},
            }
        }
        if n < WEB_EVENTS { break; }
    }
}

fn webButton(int b) : MouseButton {
    match b {
        0 => MouseButton.Left,
        1 => MouseButton.Right,
        2 => MouseButton.Middle,
        _ => MouseButton.Other,
    }
}

// sysWait rests until the page has an event for the window, or ms pass.
fn sysWait(*State s, int ms) unsafe { __bi_win_wait(i32(ms)); }

fn sysSetBorderColor(*State s, BorderColor c) : bool { false }

fn sysSetTitle(*State s, str title) unsafe { __bi_win_title(title.cstr(), i32(title.len())); }

fn sysTitleBarHit(*State s, int x, int y) : TitleBarHit { TitleBarHit.Client }

fn sysNative(*State s) : Native unsafe { Native { kind: NATIVE_WEB, display: mem.null<u8>(), window: mem.null<u8>() } }

fn sysClose(*State s) unsafe {
    __bi_win_close();
    if !mem.isNull(s[0].sys.buf) { mem.free(mem.cast<i32>(s[0].sys.buf)); }
}

fn sysSetClipboard(*State s, str text) unsafe { __bi_win_set_clipboard(text.cstr(), i32(text.len())); }

fn sysClipboard(*State s) : str? unsafe {
    var cap = 4096;
    loop {
        let buf = mem.alloc<u8>(cap);
        let n = int(__bi_win_clipboard(buf, i32(cap)));
        if n < 0 {
            mem.free(buf);
            return null;
        }
        if n <= cap {
            let t = strFromBytes(buf, n);
            mem.free(buf);
            return t;
        }
        mem.free(buf);
        cap = n;
    }
}

fn sysSetCursor(*State s, Cursor c) unsafe {
    let k = match c {
        Arrow => 0, IBeam => 1, Hand => 2, Crosshair => 3, ResizeEW => 4, ResizeNS => 5,
        ResizeNWSE => 6, ResizeNESW => 7, ResizeAll => 8, NotAllowed => 9, Wait => 10, Hidden => 11,
    };
    __bi_win_cursor(i32(k));
}

fn sysTextInput(*State s, bool on) unsafe { __bi_win_text(on ? 1 : 0); }
fn sysTextRect(*State s) {}

fn sysMinimize(*State s) {}
fn sysMaximize(*State s) {}
fn sysRestore(*State s) unsafe {
    if s[0].fullscreen != Fullscreen.Off { __bi_win_fullscreen(0); }
}

fn webScreen() : (int, int) unsafe {
    let out = mem.alloc<i32>(2);
    defer mem.free(out);
    __bi_win_screen(mem.cast<u8>(out));
    (int(out[0]), int(out[1]))
}

// sysMonitors: the screen the page is on, as the page sees it
fn sysMonitors(*State s) : List<Monitor> unsafe {
    let (w, h) = webScreen();
    let mode = VideoMode { width: w, height: h, refresh: 0.0 };
    [Monitor { name: "screen", x: 0, y: 0, width: w, height: h, workX: 0, workY: 0, workWidth: w, workHeight: h,
        scale: s[0].scale, primary: true, mode: mode, modes: [mode] }]
}

fn sysMonitor(*State s) : Monitor? unsafe { sysMonitors(s)[0] }

fn sysSetFullscreen(*State s, Fullscreen f) : bool unsafe {
    __bi_win_fullscreen(f == Fullscreen.Off ? 0 : 1) != 0
}

fn sysPosition(*State s) : (int, int)? { null }
fn sysSetPosition(*State s, int x, int y) : bool { false }
fn sysDesktopSize(*State s) : (int, int) unsafe { webScreen() }
fn sysSetSize(*State s, int w, int h) {}

fn sysPointerLock(*State s, bool on) : bool unsafe { __bi_win_lock(on ? 1 : 0) != 0 }
fn sysWarpPointer(*State s, f32 x, f32 y) : bool { false }

// present: the window has no surface of its own here (NATIVE_OSMX's)
fn sysPresent(*State s) {}
