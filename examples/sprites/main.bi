// Bouncing sprites: textured, tinted quads from one atlas, in one dynamic
// vertex buffer written each frame and one index buffer, drawn with alpha
// blending. With --threads N the sprites are split into N runs, each
// recorded by its own encoder on its own thread.
//
//   bic run main.bi                         # 2000 sprites, until Esc or close
//   bic run main.bi --count 20000 --threads 4
//   bic run main.bi --frames 120            # stop after 120 frames (CI)
//   bic run main.bi --backend d3d11         # vulkan, d3d12, d3d11 or metal

import std.window;
import std.gfx;
import std.os;
import std.time;
import std.rand;

const CELL = 32;       // atlas cell size in pixels; the atlas is 4 cells wide

struct Args {
    int frames = 0;
    int count = 2000;
    int threads = 1;
    gfx.Backend backend = gfx.Backend.Auto;
    bool vsync = true;
}

fn parseArgs() : Args {
    var a = Args {};
    let argv = os.args();
    var i = 1;
    while i < argv.len() {
        let s = argv[i];
        let next = i + 1 < argv.len() ? argv[i + 1] : "";
        if s == "--frames" { a.frames = next.parseInt().or(0); i += 1; }
        else if s == "--count" { a.count = next.parseInt().or(2000); i += 1; }
        else if s == "--threads" { a.threads = next.parseInt().or(1); i += 1; }
        else if s == "--backend" {
            a.backend = match next {
                "vulkan" => gfx.Backend.Vulkan,
                "d3d11" => gfx.Backend.D3D11,
                "d3d12" => gfx.Backend.D3D12,
                "metal" => gfx.Backend.Metal,
                _ => gfx.Backend.Auto,
            };
            i += 1;
        } else if s == "--no-vsync" { a.vsync = false; }
        i += 1;
    }
    if a.threads < 1 { a.threads = 1; }
    if a.count < 1 { a.count = 1; }
    a
}

// atlas draws four white shapes with soft edges (a disc, a ring, a
// diamond and a rounded square) side by side, as RGBA8 with straight alpha.
fn atlas() : List<u8> {
    let w = CELL * 4;
    var px = List<u8>.withCapacity(w * CELL * 4);
    for y in 0..CELL {
        for x in 0..w {
            let cell = x / CELL;
            let fx = (f32(x % CELL) + 0.5) / f32(CELL) * 2.0 - 1.0;
            let fy = (f32(y) + 0.5) / f32(CELL) * 2.0 - 1.0;
            let r = (fx * fx + fy * fy).sqrt();
            // signed distance in cell units, negative inside
            let d = match cell {
                0 => r - 0.9,
                1 => (r - 0.65).abs() - 0.25,
                2 => fx.abs() + fy.abs() - 0.95,
                _ => {
                    let qx = (fx.abs() - 0.6).max(0.0);
                    let qy = (fy.abs() - 0.6).max(0.0);
                    (qx * qx + qy * qy).sqrt() - 0.3
                },
            };
            let a = (0.5 - d * f32(CELL) * 0.5).clampTo(0.0, 1.0);
            ref px.push(255);
            ref px.push(255);
            ref px.push(255);
            ref px.push(u8(int((a * 255.0 + 0.5).floor())));
        }
    }
    px
}

struct Sprite {
    vec2 pos;
    vec2 vel;
    f32 size;
    int shape;
    vec4 color;
}

fn quadInto(ref List<gfx.SpriteVertex> vs, Sprite s) {
    let h = s.size * 0.5;
    let u0 = f32(s.shape) * 0.25;
    let u1 = u0 + 0.25;
    ref vs.push(gfx.SpriteVertex { pos: vec2(s.pos.x - h, s.pos.y - h), uv: vec2(u0, 0.0), color: s.color });
    ref vs.push(gfx.SpriteVertex { pos: vec2(s.pos.x + h, s.pos.y - h), uv: vec2(u1, 0.0), color: s.color });
    ref vs.push(gfx.SpriteVertex { pos: vec2(s.pos.x + h, s.pos.y + h), uv: vec2(u1, 1.0), color: s.color });
    ref vs.push(gfx.SpriteVertex { pos: vec2(s.pos.x - h, s.pos.y + h), uv: vec2(u0, 1.0), color: s.color });
}

// pixels maps window pixels (y down) to clip space.
fn pixels(int w, int h) : mat4 {
    var m = mat4.identity();
    m.m[0] = 2.0 / f32(w);
    m.m[5] = -2.0 / f32(h);
    m.m[12] = -1.0;
    m.m[13] = 1.0;
    m
}

fn main() {
    let args = parseArgs();
    let w = match window.open({ title: "bismuth: sprites", width: 1280, height: 720 }) {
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

    let pip = dev.pipeline({
        vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs), blend: .Alpha,
    }).expect("pipeline");
    let pixelsOfAtlas = atlas();
    let tex = dev.image({ width: CELL * 4, height: CELL, data: gfx.bytes(pixelsOfAtlas) }).expect("atlas");
    let smp = dev.sampler({ filter: .Linear }).expect("sampler");
    var indices = List<u32>.withCapacity(args.count * 6);
    for i in 0..args.count {
        let b = u32.wrap(i * 4);
        for k in [0, 1, 2, 0, 2, 3] { ref indices.push(b + u32.wrap(k)); }
    }
    let ib = dev.buffer({ usage: .Index, data: gfx.bytes(indices) }).expect("index buffer");
    let vb = dev.buffer({ usage: .Vertex, size: args.count * 4 * sizeof(gfx.SpriteVertex), dynamic: true }).expect("vertex buffer");
    let bind = dev.bindings({ vertex: [vb], index: ib, images: [tex], samplers: [smp] }).expect("bindings");

    var rng = rand.Rng.new(7);
    var sprites = List<Sprite>.withCapacity(args.count);
    for i in 0..args.count {
        let hue = ref rng.float32();
        ref sprites.push(Sprite {
            pos: vec2(ref rng.float32() * f32(dev.width()), ref rng.float32() * f32(dev.height())),
            vel: vec2(ref rng.float32() * 400.0 - 200.0, ref rng.float32() * 400.0 - 200.0),
            size: 12.0 + ref rng.float32() * 36.0,
            shape: i % 4,
            color: vec4(0.5 + 0.5 * hue, 0.4 + 0.6 * ref rng.float32(), 1.0 - 0.6 * hue, 0.85),
        });
    }
    var vertices = List<gfx.SpriteVertex>.withCapacity(args.count * 4);

    var running = true;
    var frames = 0;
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
        }
        let now = time.now();
        let dt = f32((now - last).secs()).min(0.05);
        last = now;
        let fw = f32(dev.width());
        let fh = f32(dev.height());
        parallel for s in ref sprites {
            s.pos = s.pos + s.vel * dt;
            if s.pos.x < 0.0 && s.vel.x < 0.0 || s.pos.x > fw && s.vel.x > 0.0 { s.vel.x = -s.vel.x; }
            if s.pos.y < 0.0 && s.vel.y < 0.0 || s.pos.y > fh && s.vel.y > 0.0 { s.vel.y = -s.vel.y; }
        }
        ref vertices.clear();
        for s in sprites { quadInto(ref vertices, s); }
        dev.update(vb, gfx.bytes(vertices));

        if dev.beginPass({ clear: gfx.rgb(0.05, 0.06, 0.08) }) {
            let xf = gfx.Transform { mvp: pixels(dev.width(), dev.height()) };
            // one encoder per run of sprites, made in order, recorded in parallel
            let runs = args.threads;
            var encs = List<gfx.Encoder>();
            for r in 0..runs { ref encs.push(dev.encoder()); }
            let per = (args.count + runs - 1) / runs;
            parallel for r in 0..runs {
                var enc = encs[r];
                let first = r * per;
                let n = (args.count - first).min(per);
                if n > 0 {
                    ref enc.setPipeline(pip);
                    ref enc.setBindings(bind);
                    ref enc.setUniforms(0, xf);
                    ref enc.drawIndexed(n * 6, firstIndex: first * 6);
                }
            }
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
