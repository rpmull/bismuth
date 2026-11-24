// A spinning triangle: the smallest program that draws with std gfx. One
// pipeline from the built-in color shaders, one vertex buffer, and a
// transform uniform per frame (Vulkan on Linux, Vulkan, Direct3D 12 or
// Direct3D 11 on Windows, Metal on macOS).
//
//   bic run main.bi                       # until the window is closed or Esc
//   bic run main.bi --frames 120          # stop after 120 frames (CI)
//   bic run main.bi --backend d3d12       # vulkan, d3d12, d3d11 or metal
//   bic run main.bi --samples 4           # 4x MSAA, resolved into the window

import std.window;
import std.gfx;
import std.os;
import std.time;

struct Args {
    int frames = 0;
    gfx.Backend backend = gfx.Backend.Auto;
    bool vsync = true;
    int samples = 1;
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
        } else if s == "--samples" && i + 1 < argv.len() {
            a.samples = argv[i + 1].parseInt().or(1);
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
    let w = match window.open({ title: "bismuth: triangle", width: 800, height: 600 }) {
        Ok(w) => w,
        Err(e) => {
            eprint("window: {e}");
            os.exit(1);
        },
    };
    let dev = match gfx.open(w, { backend: args.backend, vsync: args.vsync, samples: args.samples }) {
        Ok(d) => d,
        Err(e) => {
            eprint("gfx: {e}");
            w.close();
            os.exit(1);
        },
    };
    print("backend: {dev.backend()}");
    print("adapter: {dev.adapter()}");

    // the pipeline takes its vertex layout and bindings from the shaders'
    // types, and its sample count from the window's
    let pip = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs) }).expect("pipeline");
    var vertices = List<gfx.ColorVertex>();
    ref vertices.push(gfx.ColorVertex { pos: vec3(0.0, 0.6, 0.0), color: vec4(1.0, 0.3, 0.2, 1.0) });
    ref vertices.push(gfx.ColorVertex { pos: vec3(-0.6, -0.45, 0.0), color: vec4(0.2, 0.9, 0.3, 1.0) });
    ref vertices.push(gfx.ColorVertex { pos: vec3(0.6, -0.45, 0.0), color: vec4(0.2, 0.4, 1.0, 1.0) });
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vertices) }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb] }).expect("bindings");

    var running = true;
    var frames = 0;
    let start = time.now();
    while running {
        for e in w {
            match e {
                Close => { running = false; },
                Resize(width, height) => dev.resize(width, height),
                KeyDown(k, repeat, _) => { if k == window.Key.Escape { running = false; } },
                _ => {},
            }
        }
        let t = f32(start.elapsed().secs());
        // keep the triangle's shape whatever the window's aspect
        let aspect = dev.height() > 0 ? f32(dev.width()) / f32(dev.height()) : 1.0;
        let mvp = mat4.scale(vec3(1.0 / aspect, 1.0, 1.0)) * mat4.rotateZ((t * 60.0).deg);
        if dev.beginPass({ clear: gfx.rgb(0.08, 0.08, 0.1) }) {
            var enc = dev.encoder();
            ref enc.setPipeline(pip);
            ref enc.setBindings(bind);
            ref enc.setUniforms(0, gfx.Transform { mvp: mvp });
            ref enc.draw(0, 3);
            dev.endPass();
        }
        dev.commit();
        frames += 1;
        if args.frames > 0 && frames >= args.frames { running = false; }
    }
    let secs = start.elapsed().secs();
    print("frames: {frames}, {f64(frames) / secs:.0} fps");
    dev.close();
    w.close();
}
