// Windows: monitors (EnumDisplayMonitors), the window's position and size,
// and its state: maximize, minimize, restore and borderless fullscreen,
// which covers the monitor and puts back the frame, position, size and
// maximized state after. Exclusive fullscreen refuses a mode the monitor
// lacks. Sizes print relative to the monitor, so the output is the same on
// any machine. Run by tools/ci/check-gui.sh; output in display_windows.out.
import std.window;

// pump prints the window's State events, and the Resize events' sizes
// compared with the monitor's.
fn pump(window.Window w, view window.Monitor m) {
    for i in 0..30 {
        for e in w {
            match e {
                State(st) => print("  {e}"),
                Resize(width, height) => print("  Resize {size(m, width, height)}"),
                _ => {},
            }
        }
        sleep(5.ms);
    }
}

fn size(view window.Monitor m, int width, int height) : str {
    if width == m.width && height == m.height { return "to the monitor"; }
    if width > 500 && height > 350 && width <= m.workWidth + 16 && height <= m.workHeight + 16 { return "to the work area less the frame"; }
    "to {width}x{height}"
}

fn place(window.Window w, view window.Monitor m) : str {
    let p = w.position() ?? (-1, -1);
    let at = p.0 == m.x && p.1 == m.y ? "the monitor's corner" : "{p.0 - m.workX},{p.1 - m.workY} in the work area";
    "at {at}, {size(m, w.width(), w.height())}"
}

fn main() {
    let w = window.open({ title: "display", width: 400, height: 300, x: 50, y: 40 }).expect("open");
    for e in w {}
    let ms = w.monitors();
    let m = w.monitor() ?? ms[0];
    print("monitors: {ms.len() > 0}, primary first {ms[0].primary}, the window's has a name {m.name != ""}, its mode among its modes {m.modes.contains(m.mode)}, work area inside {m.workWidth <= m.width && m.workHeight <= m.height}");
    let p = w.position() ?? (-1, -1);
    print("opened at {p.0},{p.1}, {w.width()}x{w.height()}, {w.state()}");
    w.setPosition(m.workX + 100, m.workY + 80);
    w.setSize(500, 350);
    pump(w, m);
    print("moved and resized: {place(w, m)}");
    print("maximize");
    w.maximize();
    pump(w, m);
    print("restore");
    w.restore();
    pump(w, m);
    print("  {place(w, m)}");
    print("fullscreen (borderless): {w.setFullscreen(window.Fullscreen.Borderless)}");
    pump(w, m);
    print("  {place(w, m)}");
    print("windowed: {w.setFullscreen(window.Fullscreen.Off)}");
    pump(w, m);
    print("  {place(w, m)}");
    print("maximize, then fullscreen and back");
    w.maximize();
    pump(w, m);
    let maxW = w.width();
    let maxH = w.height();
    w.setFullscreen(window.Fullscreen.Borderless);
    pump(w, m);
    w.setFullscreen(window.Fullscreen.Off);
    pump(w, m);
    print("  {w.state()}, the same size as before: {w.width() == maxW && w.height() == maxH}");
    w.restore();
    pump(w, m);
    print("minimize");
    w.minimize();
    pump(w, m);
    print("restore");
    w.restore();
    pump(w, m);
    print("  {place(w, m)}");
    let odd = window.VideoMode { width: 123, height: 45, refresh: 0.0 };
    print("exclusive at a mode the monitor lacks: {w.setFullscreen(window.Fullscreen.Exclusive(odd))}, still {w.state()}");
    w.close();
}
