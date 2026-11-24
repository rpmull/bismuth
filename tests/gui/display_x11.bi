// X11: monitors from RandR, the window's position and size, and its state
// (minimize, maximize, fullscreen) with no window manager, as under Xvfb,
// where the window does them itself: it covers the work area to maximize
// and the monitor to go fullscreen, unmaps to minimize, and goes back to
// where it was. Exclusive fullscreen takes the monitor's current mode and
// refuses one it doesn't have. Run under Xvfb (-screen 0 1024x768x24) by
// tools/ci/check-gui.sh; output in display_x11.out.
import std.window;

// pump prints the window's State and Resize events for a while.
fn pump(window.Window w) {
    for i in 0..40 {
        for e in w {
            match e {
                State(st) => print("  {e}"),
                Resize(width, height) => print("  {e}"),
                _ => {},
            }
        }
        sleep(5.ms);
    }
}

fn place(window.Window w) : str {
    let p = w.position();
    if p == null { return "nowhere"; }
    "{p.0},{p.1} {w.width()}x{w.height()}"
}

fn main() {
    let w = window.open({ title: "display", width: 400, height: 300, x: 50, y: 40 }).expect("open");
    pump(w);
    let ms = w.monitors();
    print("{ms.len()} monitor(s); the first is primary {ms[0].primary}, {ms[0].width}x{ms[0].height} at {ms[0].x},{ms[0].y}, work area {ms[0].workWidth}x{ms[0].workHeight}, mode {ms[0].mode.width}x{ms[0].mode.height}, {ms[0].modes.len()} mode(s)");
    print("the window's monitor is the same: {(w.monitor()?.name ?? "") == ms[0].name}");
    print("opened at {place(w)}, {w.state()}");
    w.setPosition(100, 80);
    w.setSize(500, 350);
    pump(w);
    print("moved and resized: {place(w)}");
    print("maximize");
    w.maximize();
    pump(w);
    print("  {place(w)}");
    print("restore");
    w.restore();
    pump(w);
    print("  {place(w)}");
    print("fullscreen (borderless): {w.setFullscreen(window.Fullscreen.Borderless)}");
    pump(w);
    print("  {place(w)}, {w.fullscreen()}");
    print("windowed: {w.setFullscreen(window.Fullscreen.Off)}");
    pump(w);
    print("  {place(w)}");
    print("maximize, then fullscreen and back");
    w.maximize();
    w.setFullscreen(window.Fullscreen.Borderless);
    w.setFullscreen(window.Fullscreen.Off);
    pump(w);
    print("  {place(w)}, {w.state()}");
    w.restore();
    pump(w);
    print("minimize");
    w.minimize();
    pump(w);
    print("restore");
    w.restore();
    pump(w);
    let mode = ms[0].mode;
    print("exclusive at the current mode: {w.setFullscreen(window.Fullscreen.Exclusive(mode))}");
    pump(w);
    w.setFullscreen(window.Fullscreen.Off);
    pump(w);
    let odd = window.VideoMode { width: 123, height: 45, refresh: 0.0 };
    print("exclusive at a mode the monitor lacks: {w.setFullscreen(window.Fullscreen.Exclusive(odd))}, still {w.state()}");
    print("center: {w.center()}");
    pump(w);
    print("  {place(w)}");
    // (before the first closes: an X server resets when its last client goes)
    let c = window.open({ title: "centered", width: 200, height: 100, center: true }).expect("open");
    pump(c);
    print("opened centered at {place(c)}");
    c.close();
    w.close();
}
