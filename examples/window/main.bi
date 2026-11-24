// A window with a rendered frame: std window for the window and its
// events, std gfx for a device that clears and presents every frame
// (Vulkan on Linux, Vulkan or Direct3D 11 on Windows, Metal on macOS).
//
//   bic run main.bi                       # until the window is closed or Esc
//   bic run main.bi --frames 120          # stop after 120 frames (CI)
//   bic run main.bi --backend d3d11       # vulkan, d3d12, d3d11 or metal
//   bic build --gui main.bi               # Windows: no console window
//
// Space pauses the color cycle; the mouse's x position tints the frame.

import std.window;
import std.gfx;
import std.os;
import std.time;

struct Args {
    int frames;
    gfx.Backend backend;
    bool vsync;
}

fn parseArgs() : Args {
    var a = Args { frames: 0, backend: gfx.Backend.Auto, vsync: true };
    let argv = os.args();
    var i = 1;
    while i < argv.len() {
        let s = argv[i];
        if s == "--frames" && i + 1 < argv.len() {
            a.frames = argv[i + 1].parseInt().or(0);
            i += 1;
        } else if s == "--backend" && i + 1 < argv.len() {
            a.backend = match argv[i + 1] {
                "vulkan" => gfx.Backend.Vulkan,
                "d3d11" => gfx.Backend.D3D11,
                "d3d12" => gfx.Backend.D3D12,
                "metal" => gfx.Backend.Metal,
                _ => gfx.Backend.Auto,
            };
            i += 1;
        } else if s == "--no-vsync" {
            a.vsync = false;
        }
        i += 1;
    }
    a
}

fn main() {
    let args = parseArgs();
    let w = match window.open({ title: "bismuth: window", width: 960, height: 540 }) {
        Ok(w) => w,
        Err(e) => {
            eprint("window: {e}");
            os.exit(1);
        },
    };
    let dev = match gfx.open(w, { backend: args.backend, vsync: args.vsync }) {
        Ok(d) => d,
        Err(e) => {
            eprint("gfx: {e}");
            w.close();
            os.exit(1);
        },
    };
    print("backend: {dev.backend()}");
    print("adapter: {dev.adapter()}");
    print("size: {dev.width()}x{dev.height()}");

    var running = true;
    var paused = false;
    var f32 tint = 0.5;
    var t = 0.0;
    var frames = 0;
    var presented = 0;
    let start = time.now();
    var last = time.now();
    while running {
        for e in w {
            match e {
                Close => { running = false; },
                Resize(width, height) => dev.resize(width, height),
                KeyDown(k, repeat, _) => {
                    if k == window.Key.Escape { running = false; }
                    if k == window.Key.Space && !repeat { paused = !paused; }
                },
                MouseMove(x, y) => { tint = w.width() > 0 ? x / f32(w.width()) : 0.5; },
                _ => {},
            }
        }
        let now = time.now();
        let dt = f32((now - last).secs());
        last = now;
        if !paused { t += dt; }
        let c = gfx.rgb(0.5 + 0.5 * sin(t.rad), 0.5 + 0.5 * sin((t + 2.1).rad), tint);
        if dev.beginPass({ clear: c }) {
            dev.endPass();
            presented += 1;
        }
        dev.commit();
        frames += 1;
        if args.frames > 0 && frames >= args.frames { running = false; }
    }
    let secs = start.elapsed().secs();
    print("frames: {frames}, presented: {presented}, {f64(frames) / secs:.0} fps");
    dev.close();
    w.close();
}
