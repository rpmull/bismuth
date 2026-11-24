// X11, no window manager (Xvfb): a client-drawn title bar
// (Options.clientTitleBar) asks for no decorations, answers the hit test
// with a resize band on every edge while the window is normal and none
// while maximized, and requestClose reports Close; Options.maximized
// covers the work area (the window does it itself with no window manager)
// and restore puts the size asked for back. Run under Xvfb (-screen 0
// 1024x768x24) by tools/ci/check-gui.sh; output in titlebar_x11.out.
import std.window;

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
    print("client title bar {w.hasClientTitleBar()}, {w.width()}x{w.height()}, {w.state()}");
    w.setTitleBar(bar(w.width()));
    print("hits: caption {w.titleBarHit(200.0, 16.0)}, menus {w.titleBarHit(60.0, 16.0)}, buttons {w.titleBarHit(280.0, 16.0)} {w.titleBarHit(330.0, 16.0)} {w.titleBarHit(380.0, 16.0)}");
    print("  edges {w.titleBarHit(200.0, 1.0)} {w.titleBarHit(1.0, 150.0)} {w.titleBarHit(398.0, 150.0)} {w.titleBarHit(200.0, 298.0)} {w.titleBarHit(1.0, 298.0)}, body {w.titleBarHit(200.0, 150.0)}");
    print("requestClose:");
    w.requestClose();
    pump(w);
    w.close();
    let w2 = window.open({ title: "titlebar maximized", width: 400, height: 300, clientTitleBar: true, maximized: true }).expect("open");
    pump(w2);
    w2.setTitleBar(bar(w2.width()));
    print("opened maximized: {w2.state()}, {w2.width()}x{w2.height()}, no resize band {w2.titleBarHit(200.0, 1.0)}");
    w2.restore();
    pump(w2);
    print("  restored: {w2.width()}x{w2.height()}");
    w2.close();
}
