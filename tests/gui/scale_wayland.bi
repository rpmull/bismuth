// Wayland: the window draws at its output's scale (weston --scale=2 gives
// the headless output scale 2): w.scale() is 2 once the surface is on that
// output (a Scale event), and the framebuffer is twice the logical size
// asked for (a Resize). Run by tools/ci/check-gui.sh under a headless
// weston with --scale=2; output in scale_wayland.out.
import std.window;

fn main() {
    let w = window.open({ title: "scale", width: 320, height: 200 }).expect("open");
    var n = 0;
    while n < 200 && w.scale() == 1.0 {
        for e in w {
            match e {
                Scale(k) => print("{e}"),
                Resize(width, height) => print("{e}"),
                _ => {},
            }
        }
        sleep(5.ms);
        n += 1;
    }
    for e in w {
        match e {
            Resize(width, height) => print("{e}"),
            _ => {},
        }
    }
    print("scale {w.scale()}, {w.width()}x{w.height()}");
    w.close();
}
