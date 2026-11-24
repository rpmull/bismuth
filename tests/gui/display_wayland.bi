// Wayland: monitors are the compositor's wl_outputs (weston's headless
// one), and maximize, fullscreen, restore and setSize go through
// xdg_toplevel (or libdecor), the state and size coming back in
// configures. A client can't know or choose its position. Run by
// tools/ci/check-gui.sh under a headless weston (desktop shell), with and
// without libdecor; output in display_wayland.out.
import std.window;

// pump prints the window's State and Resize events for a while.
fn pump(window.Window w) {
    for i in 0..60 {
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

fn main() {
    let w = window.open({ title: "display", width: 400, height: 300 }).expect("open");
    pump(w);
    let ms = w.monitors();
    print("{ms.len()} monitor(s): {ms[0].name}, {ms[0].width}x{ms[0].height}, mode {ms[0].mode.width}x{ms[0].mode.height}, scale {ms[0].scale}, primary {ms[0].primary}");
    print("the window's monitor: {w.monitor()?.name ?? "none"}");
    print("position {w.position() == null ? "unknown" : "known"}, setPosition {w.setPosition(10, 10)}, center {w.center()}");
    w.setSize(500, 350);
    pump(w);
    print("maximize");
    w.maximize();
    pump(w);
    print("restore");
    w.restore();
    pump(w);
    print("fullscreen: {w.setFullscreen(window.Fullscreen.Borderless)}");
    pump(w);
    print("windowed: {w.setFullscreen(window.Fullscreen.Off)}");
    pump(w);
    print("exclusive (borderless here): {w.setFullscreen(window.Fullscreen.Exclusive(ms[0].mode))}");
    pump(w);
    w.setFullscreen(window.Fullscreen.Off);
    pump(w);
    print("{w.width()}x{w.height()}, {w.state()}");
    w.close();
}
