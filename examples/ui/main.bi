// A GUI in a window: std.ui's widgets drawn on the GPU through std.gfx
// (ui.gpu), over a scene in the same pass. The window's events go to the
// GUI, the interface is code that runs every frame, and the frame it makes
// is uploaded and drawn after the scene (Vulkan on Linux, Vulkan,
// Direct3D 12 or Direct3D 11 on Windows, Metal on macOS).
//
//   bic run main.bi                       # until the window is closed or Esc
//   bic run main.bi --frames 120          # stop after 120 frames (CI)
//   bic run main.bi --backend d3d12       # vulkan, d3d12, d3d11 or metal

import std.window;
import std.gfx;
import std.ui;
import std.os;
import std.time;

struct Args {
    int frames = 0;
    gfx.Backend backend = gfx.Backend.Auto;
}

fn parseArgs() : Args {
    var a = Args {};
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
        }
        i += 1;
    }
    a
}

// Settings is the app's state: the GUI keeps none of it.
struct Settings {
    str name = "player";
    int speed = 60;
    bool spin = true;
    f32 tint = 0.5;
    int resets = 0;
}

// interface runs the GUI for one frame.
fn interface(ui.Ui gui, ref Settings s, int w, int h, f64 fps) : ui.DrawData {
    gui.beginFrame(w, h);
    if gui.beginWindow("Settings", ui.Rect.new(20.0, 20.0, 300.0, 236.0)) {
        gui.textField("Name", ref s.name);
        gui.sliderInt("Speed", ref s.speed, 0, 360);
        gui.sliderFloat("Tint", ref s.tint, 0.0, 1.0);
        gui.checkbox("Spin", ref s.spin);
        if gui.button("Reset") {
            s = Settings { resets: s.resets + 1 };
        }
        gui.label("hello {s.name}, reset {s.resets} times");
        gui.labelColored("{fps:.0} fps", gui.theme().textDim);
        gui.endWindow();
    }
    gui.endFrame()
}

fn main() {
    let args = parseArgs();
    let w = match window.open({ title: "bismuth: ui", width: 960, height: 600 }) {
        Ok(w) => w,
        Err(e) => {
            eprint("window: {e}");
            os.exit(1);
        },
    };
    w.textInput(true);
    let dev = match gfx.open(w, { backend: args.backend }) {
        Ok(d) => d,
        Err(e) => {
            eprint("gfx: {e}");
            w.close();
            os.exit(1);
        },
    };
    print("backend: {dev.backend()}");

    // the scene: one triangle
    let pip = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs) }).expect("pipeline");
    var vertices = List<gfx.ColorVertex>();
    ref vertices.push(gfx.ColorVertex { pos: vec3(0.0, 0.6, 0.0), color: vec4(1.0, 0.3, 0.2, 1.0) });
    ref vertices.push(gfx.ColorVertex { pos: vec3(-0.6, -0.45, 0.0), color: vec4(0.2, 0.9, 0.3, 1.0) });
    ref vertices.push(gfx.ColorVertex { pos: vec3(0.6, -0.45, 0.0), color: vec4(0.2, 0.4, 1.0, 1.0) });
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vertices) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");

    // the GUI: a theme with rounded corners and soft window shadows, and
    // what drawing it on this device needs
    let gui = ui.new(theme: ui.Theme {
        windowRounding: 8.0, frameRounding: 5.0, grabRounding: 4.0,
        windowShadowSize: 16.0, windowShadowY: 4.0, windowShadow: ui.hex(0x000000, 0.5),
    });
    var g = ui.gpu(dev).expect("ui.gpu");
    gui.bindWindow(w);      // the clipboard, text input and the IME, cursor shapes

    var s = Settings {};
    var running = true;
    var frames = 0;
    var f32 angle = 0.0;
    var f64 fps = 0.0;
    let start = time.now();
    var last = time.now();
    while running {
        for e in w {
            match e {
                Close => { running = false; },
                Resize(width, height) => dev.resize(width, height),
                KeyDown(k, repeat, _) => { if k == window.Key.Escape { running = false; } },
                _ => {},
            }
            gui.feed(e);
        }
        let dt = last.elapsed().secs();
        last = time.now();
        if dt > 0.0 { fps = fps * 0.9 + 0.1 / dt; }
        if s.spin { angle += f32(s.speed) * f32(dt); }

        let frame = interface(gui, ref s, dev.width(), dev.height(), fps);
        (ref g.upload(gui, frame)).expect("upload");
        let aspect = dev.height() > 0 ? f32(dev.width()) / f32(dev.height()) : 1.0;
        let mvp = mat4.scale(vec3(1.0 / aspect, 1.0, 1.0)) * mat4.rotateZ(angle.deg);
        if dev.beginPass({ clear: gfx.rgb(0.08 + 0.1 * s.tint, 0.08, 0.1) }) {
            var enc = dev.encoder();
            ref enc.setPipeline(pip);
            ref enc.setBindings(bind);
            ref enc.setUniforms(0, gfx.Transform { mvp: mvp });
            ref enc.draw(0, 3);
            g.draw(ref enc, frame);             // the GUI over the scene
            dev.endPass();
        }
        dev.commit();
        frames += 1;
        if args.frames > 0 && frames >= args.frames { running = false; }
    }
    let secs = start.elapsed().secs();
    print("frames: {frames}, {f64(frames) / secs:.0} fps");
    ref g.destroy();
    dev.close();
    w.close();
}
