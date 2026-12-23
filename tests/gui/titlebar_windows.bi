// Windows: a client-drawn title bar (Options.clientTitleBar). The client
// area is the size asked for with the caption gone, the hit test answers
// WM_NCHITTEST from the program's TitleBar (caption, controls, the three
// buttons as HTMINBUTTON, HTMAXBUTTON and HTCLOSE, the top resize band),
// requestClose reports Close, and maximized the client area starts at the
// work area's top (the frame hangs off the monitor) with no resize band;
// a window opened maximized (Options.maximized) fills the work area;
// setBorderColor's colour is the one DWM reads back, where it can read it
// (earlier builds of Windows 11; it is documented for writing only,
// and build 26300 takes the colour and refuses to read it). Run
// by tools/ci/check-gui.sh in the desktop session; output in
// titlebar_windows.out.
import std.window;

@link("user32") extern c fn SendMessageW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i64;
@link("user32") extern c fn ClientToScreen(*u8 hwnd, *[2]i32 pt) : i32;
@link("dwmapi") extern c fn DwmGetWindowAttribute(*u8 hwnd, u32 attr, *u32 value, u32 size) : i32;

// borderColor is DWMWA_BORDER_COLOR as DWM reads it back, or null where it
// can't.
fn borderColor(window.Window w) : u32? unsafe {
    var u32 v = 0;
    if DwmGetWindowAttribute(w.native().window, 34, mem.addr(v), 4) < 0 { return null; }
    v
}

fn r(int x, int y, int w, int h) : window.HitRect { window.HitRect { x: x, y: y, width: w, height: h } }

fn pump(window.Window w) {
    for i in 0..30 {
        for e in w {
            match e {
                Close => print("  Close"),
                State(st) => print("  {e}"),
                _ => {},
            }
        }
        sleep(5.ms);
    }
}

// the OS's own hit test at a client point
fn nchit(window.Window w, int x, int y) : i64 unsafe {
    let h = w.native().window;
    var [2]i32 p = [i32.wrap(x), i32.wrap(y)];
    ClientToScreen(h, mem.addr(p));
    let lp = i64(u32.wrap(int(p[0])) & 65535) | (i64(u32.wrap(int(p[1])) & 65535) << 16);
    SendMessageW(h, 132, 0, lp)      // WM_NCHITTEST
}

fn bar(int width) : window.TitleBar {
    window.TitleBar {
        caption: r(0, 0, width, 32),
        minimize: r(width - 138, 0, 46, 32),
        maximize: r(width - 92, 0, 46, 32),
        close: r(width - 46, 0, 46, 32),
        exclude: [r(30, 0, 100, 32)],
    }
}

fn main() {
    let w = window.open({ title: "titlebar", width: 400, height: 300, x: 50, y: 40, clientTitleBar: true }).expect("open");
    pump(w);
    print("client title bar {w.hasClientTitleBar()}, client area {w.width()}x{w.height()}, {w.state()}");
    w.setTitleBar(bar(w.width()));
    print("hits: caption {w.titleBarHit(200.0, 16.0)}, menus {w.titleBarHit(60.0, 16.0)}, buttons {w.titleBarHit(280.0, 16.0)} {w.titleBarHit(330.0, 16.0)} {w.titleBarHit(380.0, 16.0)}, top edge {w.titleBarHit(200.0, 0.0)}, body {w.titleBarHit(200.0, 150.0)}");
    print("WM_NCHITTEST: caption {nchit(w, 200, 16)}, menus {nchit(w, 60, 16)}, buttons {nchit(w, 280, 16)} {nchit(w, 330, 16)} {nchit(w, 380, 16)}, top edge {nchit(w, 200, 0)}, body {nchit(w, 200, 150)}");
    let took = w.setBorderColor(window.BorderColor.Rgb(36, 36, 36));
    let back = borderColor(w);
    print("border colour: taken where DWM reads it back {back == null || took == (back == 0x242424)}");
    print("requestClose:");
    w.requestClose();
    pump(w);
    print("maximize:");
    w.maximize();
    pump(w);
    w.setTitleBar(bar(w.width()));
    let m = w.monitor();
    let p = w.position() ?? (-1, -1);
    print("  client top at the work area's top {m != null && p.1 == m.workY}, top edge {nchit(w, 200, 0)}");
    w.close();
    let w2 = window.open({ title: "titlebar maximized", width: 4000, height: 3000, clientTitleBar: true, maximized: true }).expect("open");
    pump(w2);
    let m2 = w2.monitor();
    print("opened maximized: {w2.state()}, fills the work area {m2 != null && w2.width() == m2.workWidth && w2.height() == m2.workHeight}");
    w2.restore();
    pump(w2);
    print("  restored inside the work area {m2 != null && w2.width() <= m2.workWidth && w2.height() <= m2.workHeight}");
    w2.close();
}
