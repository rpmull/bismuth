// The std.gfx side of docs/graphics.md §4's benchmarks; bgfxbench.cpp is
// the same scenes through bgfx. Both draw on a headless device into a
// 1280x720 color target with a depth buffer, so they need no window and
// measure what the libraries cost without presentation.
//
//   bic build -O 3 -o gfxbench bench/gfx/gfxbench.bi
//   ./gfxbench --backend vulkan                   # every benchmark
//   ./gfxbench --backend d3d12 drawstress submit  # some of them
//   ./gfxbench --quick                            # 1 s per case, one run
//   ./gfxbench --no-gpu-time                      # no timestamp queries (they cost lavapipe ~11 µs a frame)
//
// Benchmarks (each case runs --runs times: --warmup seconds, then --secs
// seconds of frames; a run's result is the median over its frames, and the
// printed result the median over runs):
//
//   drawstress  bgfx's 17-drawstress: dim³ cubes, each its own draw with
//               its own transform; CPU ms to record and commit them, per
//               10k draws, and the frame time. The CPU times start once
//               the pass is open (beginPass waits for the GPU to free the
//               frame slot); the frame time is the whole interval
//   submit      100k (--draws) one-triangle draws with no state change between
//               them, then a pipeline or a bindings change every 1, 10
//               or 100 draws, recorded in order and in a sorted pass
//               (PassDesc.sort, which bgfx always does): ns per draw to
//               record, and to commit
//   threads     drawstress's 64k draws recorded from 1, 2, 4 and 8
//               threads: record and commit time (commit translates the
//               threads' encoders in parallel where the backend can)
//   frame       a clear-only frame, and a typical frame of 1k sprites
//               over 50 pipelines: CPU frame time (recording and commit,
//               once the pass is open) and the frame interval, median and p99
//   churn       1k buffers (immutable, then dynamic) and 1k 64x64 images
//               made and destroyed a frame: µs per create+destroy, the frame's commit included
//               (bgfx makes and destroys them in frame()); 64 MB of
//               dynamic buffer updates a frame: GB/s of the update calls,
//               and the frame time with the commit
//
// Every case but churn also reports gpu_ms, the GPU's time for a frame
// from timestamp queries (Options.timing), where the backend has them.
//
// Output: one tab-separated line per result:
//   bismuth <backend> <bench> <case> <metric> <value> <unit>

import std.gfx;
import std.os;

const W = 1280;
const H = 720;

struct Opts {
    gfx.Backend backend = gfx.Backend.Auto;
    f64 secs = 10.0;
    f64 warmup = 2.0;
    int runs = 5;
    int dim = 40;
    int draws = 100000;
    bool gpuTime = true;
    List<str> benches = List<str>();
}

fn parseOpts() : Opts {
    var o = Opts {};
    let argv = os.args();
    var i = 1;
    while i < argv.len() {
        let a = argv[i];
        let next = i + 1 < argv.len() ? argv[i + 1] : "";
        if a == "--backend" {
            o.backend = match next {
                "vulkan" => gfx.Backend.Vulkan, "d3d11" => gfx.Backend.D3D11, "d3d12" => gfx.Backend.D3D12,
                "metal" => gfx.Backend.Metal, _ => gfx.Backend.Auto,
            };
            i += 1;
        } else if a == "--secs" { o.secs = next.parseFloat().or(10.0); i += 1; }
        else if a == "--warmup" { o.warmup = next.parseFloat().or(2.0); i += 1; }
        else if a == "--runs" { o.runs = next.parseInt().or(5); i += 1; }
        else if a == "--dim" { o.dim = next.parseInt().or(40); i += 1; }
        else if a == "--draws" { o.draws = next.parseInt().or(100000); i += 1; }
        else if a == "--quick" { o.secs = 1.0; o.warmup = 0.5; o.runs = 1; }
        else if a == "--no-gpu-time" { o.gpuTime = false; }
        else { ref o.benches.push(a); }
        i += 1;
    }
    if o.benches.len() == 0 { o.benches = ["drawstress", "submit", "threads", "frame", "churn"]; }
    o
}

fn now() : int { core.nowNanos() }

// ---------------------------------------------------------------- stats

fn sorted(view List<f64> xs) : List<f64> {
    var s = xs.asSlice().toList();
    // insertion sort is plenty for a few thousand frames
    for i in 1..s.len() {
        let x = s[i];
        var j = i - 1;
        while j >= 0 && s[j] > x {
            s[j + 1] = s[j];
            j -= 1;
        }
        s[j + 1] = x;
    }
    s
}

fn quantile(view List<f64> xs, f64 q) : f64 {
    if xs.len() == 0 { return 0.0; }
    let s = sorted(xs);
    var i = int(q * f64(s.len() - 1) + 0.5);
    if i >= s.len() { i = s.len() - 1; }
    s[i]
}

fn median(view List<f64> xs) : f64 { quantile(xs, 0.5) }

// Samples collects per-frame values of named metrics over a run.
struct Samples {
    List<str> names = List<str>();
    List<List<f64>> values = List<List<f64>>();
}

impl Samples {
    fn add(ref self, str name, f64 v) {
        for i in 0..self.names.len() {
            if self.names[i] == name {
                ref self.values[i].push(v);
                return;
            }
        }
        ref self.names.push(name);
        var l = List<f64>();
        ref l.push(v);
        ref self.values.push(l);
    }
}

struct Result {
    str metric;
    str unit;
    bool p99;       // report the 99th percentile too
}

// Bench is the state every case shares.
struct Bench {
    gfx.Device dev;
    str backend;
    Opts opts;
    gfx.Image color;
    gfx.Image depth;
}

impl Bench {
    // run calls frame until the warm-up and measuring times are over, for
    // opts.runs runs, and prints the median over runs of each metric's
    // per-run median (and p99 where asked).
    fn run(view self, str bench, str label, view List<Result> results, fn(ref Samples) frame) {
        var perRun = List<Samples>();
        for r in 0..self.opts.runs {
            var warm = Samples {};
            let w0 = now();
            while f64(now() - w0) < self.opts.warmup * 1e9 { frame(ref warm); }
            var s = Samples {};
            let t0 = now();
            var frames = 0;
            while f64(now() - t0) < self.opts.secs * 1e9 || frames < 3 {
                frame(ref s);
                frames += 1;
            }
            ref perRun.push(s);
        }
        for res in results {
            var meds = List<f64>();
            var p99s = List<f64>();
            for s in perRun {
                for i in 0..s.names.len() {
                    if s.names[i] == res.metric {
                        ref meds.push(median(s.values[i]));
                        ref p99s.push(quantile(s.values[i], 0.99));
                    }
                }
            }
            if meds.len() == 0 { continue; }     // gpu_ms without timestamps
            print("bismuth\t{self.backend}\t{bench}\t{label}\t{res.metric}\t{median(meds):.4}\t{res.unit}");
            if res.p99 { print("bismuth\t{self.backend}\t{bench}\t{label}\t{res.metric}_p99\t{median(p99s):.4}\t{res.unit}"); }
        }
    }

    fn pass(view self, bool depth, bool sort = false) : bool {
        if depth {
            return self.dev.beginPass({ color: self.color, depth: self.depth, clear: gfx.rgb(0.1, 0.1, 0.12), sort: sort });
        }
        self.dev.beginPass({ color: self.color, clear: gfx.rgb(0.1, 0.1, 0.12), sort: sort })
    }

    // gpu adds the GPU time of the latest frame the GPU finished, where
    // the device has timestamps.
    fn gpu(view self, ref Samples s) {
        let ms = self.dev.stats().gpuMs;
        if ms >= 0.0 { ref s.add("gpu_ms", ms); }
    }
}

fn res(str metric, str unit) : Result { Result { metric: metric, unit: unit, p99: false } }

// ---------------------------------------------------------------- scenes

// the cube of 17-drawstress: 8 colored corners, 12 triangles
fn cube(gfx.Device dev) : gfx.Bindings {
    var vs = List<gfx.ColorVertex>();
    let corners = [
        vec3(-1.0, 1.0, 1.0), vec3(1.0, 1.0, 1.0), vec3(-1.0, -1.0, 1.0), vec3(1.0, -1.0, 1.0),
        vec3(-1.0, 1.0, -1.0), vec3(1.0, 1.0, -1.0), vec3(-1.0, -1.0, -1.0), vec3(1.0, -1.0, -1.0),
    ];
    let colors = [
        vec4(0.0, 0.0, 0.0, 1.0), vec4(0.0, 0.0, 1.0, 1.0), vec4(0.0, 1.0, 0.0, 1.0), vec4(0.0, 1.0, 1.0, 1.0),
        vec4(1.0, 0.0, 0.0, 1.0), vec4(1.0, 0.0, 1.0, 1.0), vec4(1.0, 1.0, 0.0, 1.0), vec4(1.0, 1.0, 1.0, 1.0),
    ];
    for i in 0..8 { ref vs.push(gfx.ColorVertex { pos: corners[i], color: colors[i] }); }
    let List<u16> idx = [0, 1, 2, 1, 3, 2, 4, 6, 5, 5, 6, 7, 0, 2, 4, 4, 2, 6, 1, 5, 3, 5, 7, 3, 0, 4, 1, 4, 5, 1, 2, 3, 6, 6, 3, 7];
    let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("cube vertices");
    let ib = dev.buffer({ usage: .Index, data: gfx.bytes(idx) }).expect("cube indices");
    dev.bindings({ vertex: [vb], index: ib }).expect("cube bindings")
}

fn cubePipeline(gfx.Device dev) : gfx.Pipeline {
    dev.pipeline({
        vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), indexType: .U16,
        colorFormat: .Rgba8, depthFormat: .Depth32F, depthCompare: .Less, depthWrite: true, cull: .Back, frontFace: .Cw,
    }).expect("cube pipeline")
}

fn viewProj() : mat4 {
    let proj = mat4.perspective(60.0.deg, f32(W) / f32(H), 0.1, 100.0);
    proj * mat4.translate(vec3(0.0, 0.0, -35.0))
}

// cubes records dim³ cubes [first, first + count) of the x range into enc.
fn cubes(ref gfx.Encoder enc, gfx.Pipeline pip, gfx.Bindings bind, int dim, int x0, int nx, f32 t, mat4 vp) {
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    let step = 0.6;
    let half = step * f32(dim) * 0.5;
    for x in x0..x0 + nx {
        for y in 0..dim {
            for z in 0..dim {
                let rot = mat4.rotateX((t + f32(x) * 0.21).rad) * mat4.rotateY((t + f32(y) * 0.37).rad);
                let model = mat4.translate(vec3(-half + f32(x) * step, -half + f32(y) * step, -half + f32(z) * step)) * rot * mat4.scale(vec3(0.25, 0.25, 0.25));
                ref enc.setUniforms(0, gfx.Transform { mvp: vp * model });
                ref enc.drawIndexed(36);
            }
        }
    }
}

fn drawstress(view Bench b) {
    let pip = cubePipeline(b.dev);
    let bind = cube(b.dev);
    let vp = viewProj();
    let dim = b.opts.dim;
    let draws = dim * dim * dim;
    var last = now();
    var t = 0.0;
    let List<Result> results = [res("record_ms_per_10k", "ms"), res("commit_ms_per_10k", "ms"), res("cpu_ms_per_10k", "ms"), res("frame_ms", "ms"), res("gpu_ms", "ms")];
    b.run("drawstress", "{draws} draws", results, (ref Samples s) => {
        b.pass(true);
        let t0 = now();
        var enc = b.dev.encoder();
        cubes(ref enc, pip, bind, dim, 0, dim, t, vp);
        let t1 = now();
        b.dev.endPass();
        b.dev.commit();
        let t2 = now();
        let per = 10000.0 / f64(draws) / 1e6;
        ref s.add("record_ms_per_10k", f64(t1 - t0) * per);
        ref s.add("commit_ms_per_10k", f64(t2 - t1) * per);
        ref s.add("cpu_ms_per_10k", f64(t2 - t0) * per);
        ref s.add("frame_ms", f64(t2 - last) / 1e6);
        b.gpu(ref s);
        last = t2;
        t += 0.016;
    });
    b.dev.destroyBindings(bind);
    b.dev.destroyPipeline(pip);
}

fn submit(view Bench b) {
    // a one-pixel triangle, so the GPU's share stays small
    var vs = List<gfx.ColorVertex>();
    ref vs.push(gfx.ColorVertex { pos: vec3(-1.0, 1.0, 0.5), color: vec4(1.0, 1.0, 1.0, 1.0) });
    ref vs.push(gfx.ColorVertex { pos: vec3(-0.998, 1.0, 0.5), color: vec4(1.0, 1.0, 1.0, 1.0) });
    ref vs.push(gfx.ColorVertex { pos: vec3(-1.0, 0.996, 0.5), color: vec4(1.0, 1.0, 1.0, 1.0) });
    let vb1 = b.dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertices");
    let vb2 = b.dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertices");
    let bind1 = b.dev.bindings({ vertex: [vb1] }).expect("bindings");
    let bind2 = b.dev.bindings({ vertex: [vb2] }).expect("bindings");
    let pip1 = b.dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, depthFormat: .Depth32F }).expect("pipeline");
    let pip2 = b.dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8, depthFormat: .Depth32F, blend: .Alpha }).expect("pipeline");
    let n = b.opts.draws;
    let xf = gfx.Transform { mvp: mat4.identity() };
    let List<Result> results = [res("record_ns_per_draw", "ns"), res("commit_ns_per_draw", "ns"), res("gpu_ms", "ms")];
    for kind in ["none", "pipeline", "bindings"] {
        for every in [1, 10, 100] {
            for sorted in [false, true] {
                if kind == "none" && (every != 1 || sorted) { continue; }
                let label = kind == "none" ? "no state change" : "{kind} change every {every}{sorted ? ", sorted" : ""}";
                b.run("submit", label, results, (ref Samples s) => {
                    b.pass(true, sorted);
                    let t0 = now();
                    var enc = b.dev.encoder();
                    ref enc.setPipeline(pip1);
                    ref enc.setBindings(bind1);
                    ref enc.setUniforms(0, xf);
                    if kind == "none" {
                        for i in 0..n { ref enc.draw(0, 3); }
                    } else if kind == "pipeline" {
                        for i in 0..n {
                            if i % every == 0 { ref enc.setPipeline((i / every) % 2 == 0 ? pip1 : pip2); }
                            ref enc.draw(0, 3);
                        }
                    } else {
                        for i in 0..n {
                            if i % every == 0 { ref enc.setBindings((i / every) % 2 == 0 ? bind1 : bind2); }
                            ref enc.draw(0, 3);
                        }
                    }
                    let t1 = now();
                    b.dev.endPass();
                    b.dev.commit();
                    let t2 = now();
                    ref s.add("record_ns_per_draw", f64(t1 - t0) / f64(n));
                    ref s.add("commit_ns_per_draw", f64(t2 - t1) / f64(n));
                    b.gpu(ref s);
                });
            }
        }
    }
    b.dev.destroyBindings(bind1);
    b.dev.destroyBindings(bind2);
    b.dev.destroyBuffer(vb1);
    b.dev.destroyBuffer(vb2);
    b.dev.destroyPipeline(pip1);
    b.dev.destroyPipeline(pip2);
}

fn threads(view Bench b) {
    let pip = cubePipeline(b.dev);
    let bind = cube(b.dev);
    let vp = viewProj();
    let dim = b.opts.dim;
    var base = 0.0;
    for nt in [1, 2, 4, 8] {
        var records = List<f64>();
        let List<Result> results = [res("record_ms", "ms"), res("commit_ms", "ms"), res("cpu_ms", "ms"), res("gpu_ms", "ms")];
        b.run("threads", "{nt} threads, {dim * dim * dim} draws", results, (ref Samples s) => {
            b.pass(true);
            let t0 = now();
            var encs = List<gfx.Encoder>();
            for i in 0..nt { ref encs.push(b.dev.encoder()); }
            let per = dim / nt;
            parallel for i in 0..nt {
                var e = encs[i];
                let nx = i == nt - 1 ? dim - per * (nt - 1) : per;
                cubes(ref e, pip, bind, dim, i * per, nx, 0.0, vp);
            }
            let t1 = now();
            b.dev.endPass();
            b.dev.commit();
            let t2 = now();
            ref s.add("record_ms", f64(t1 - t0) / 1e6);
            ref s.add("commit_ms", f64(t2 - t1) / 1e6);
            ref s.add("cpu_ms", f64(t2 - t0) / 1e6);
            b.gpu(ref s);
        });
    }
    b.dev.destroyBindings(bind);
    b.dev.destroyPipeline(pip);
}

fn frame(view Bench b) {
    let List<Result> p99 = [Result { metric: "cpu_ms", unit: "ms", p99: true }, Result { metric: "frame_ms", unit: "ms", p99: true }, res("gpu_ms", "ms")];
    var last = now();
    b.run("frame", "clear only", p99, (ref Samples s) => {
        b.pass(true);
        let t0 = now();
        b.dev.endPass();
        b.dev.commit();
        let t1 = now();
        ref s.add("cpu_ms", f64(t1 - t0) / 1e6);
        ref s.add("frame_ms", f64(t1 - last) / 1e6);
        b.gpu(ref s);
        last = t1;
    });

    // 1k sprites, 20 each through 50 pipelines (blend, cull, winding and depth variants)
    var pips = List<gfx.Pipeline>();
    let blends = [gfx.Blend.None, gfx.Blend.Alpha, gfx.Blend.Premultiplied, gfx.Blend.Additive];
    let culls = [gfx.Cull.None, gfx.Cull.Back, gfx.Cull.Front];
    let cmps = [gfx.Compare.Always, gfx.Compare.LessEqual, gfx.Compare.Less, gfx.Compare.Greater, gfx.Compare.GreaterEqual];
    var k = 0;
    while pips.len() < 50 {
        ref pips.push(b.dev.pipeline({
            vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs), colorFormat: .Rgba8, depthFormat: .Depth32F,
            blend: blends[k % 4], cull: culls[(k / 4) % 3], depthCompare: cmps[(k / 12) % 5],
        }).expect("sprite pipeline"));
        k += 1;
    }
    var quad = List<gfx.SpriteVertex>();
    let wc = vec4(1.0, 1.0, 1.0, 1.0);
    for p in [vec2(0.0, 0.0), vec2(1.0, 0.0), vec2(1.0, 1.0), vec2(0.0, 0.0), vec2(1.0, 1.0), vec2(0.0, 1.0)] {
        ref quad.push(gfx.SpriteVertex { pos: p, uv: p, color: wc });
    }
    var texels = List<u8>();
    for i in 0..64 * 64 { for c in [200, 120, 40, 255] { ref texels.push(u8(c)); } }
    let vb = b.dev.buffer({ usage: .Vertex, data: gfx.bytes(quad) }).expect("quad");
    let tex = b.dev.image({ width: 64, height: 64, data: gfx.bytes(texels) }).expect("texture");
    let smp = b.dev.sampler({}).expect("sampler");
    let bind = b.dev.bindings({ vertex: [vb], images: [tex], samplers: [smp] }).expect("bindings");
    var t = 0.0;
    last = now();
    b.run("frame", "1k sprites, 50 pipelines", p99, (ref Samples s) => {
        b.pass(true);
        let t0 = now();
        var enc = b.dev.encoder();
        ref enc.setBindings(bind);
        for i in 0..1000 {
            if i % 20 == 0 { ref enc.setPipeline(pips[i / 20]); }
            let x = f32(i % 40) / 20.0 - 1.0 + 0.01 * sin((t + f32(i)).rad);
            let y = f32(i / 40) / 12.5 - 1.0;
            var m = mat4.identity();
            m.m[0] = 0.05;
            m.m[5] = 0.08;
            m.m[12] = x;
            m.m[13] = y;
            ref enc.setUniforms(0, gfx.Transform { mvp: m });
            ref enc.draw(0, 6);
        }
        b.dev.endPass();
        b.dev.commit();
        let t1 = now();
        ref s.add("cpu_ms", f64(t1 - t0) / 1e6);
        ref s.add("frame_ms", f64(t1 - last) / 1e6);
        b.gpu(ref s);
        last = t1;
        t += 1.0;
    });
    b.dev.destroyBindings(bind);
    b.dev.destroyImage(tex);
    b.dev.destroySampler(smp);
    b.dev.destroyBuffer(vb);
    for p in pips { b.dev.destroyPipeline(p); }
}

fn churn(view Bench b) {
    var data = List<u8>();
    for i in 0..4096 { ref data.push(u8.wrap(i)); }
    var pixels = List<u8>();
    for i in 0..64 * 64 * 4 { ref pixels.push(u8.wrap(i * 7)); }
    var bufs = List<gfx.Buffer>.withCapacity(1000);
    var imgs = List<gfx.Image>.withCapacity(1000);
    b.run("churn", "1k 4 KB buffers a frame", [res("us_per_create_destroy", "us")], (ref Samples s) => {
        ref bufs.clear();
        let t0 = now();
        for i in 0..1000 { ref bufs.push(b.dev.buffer({ usage: .Vertex, data: gfx.bytes(data) }).expect("buffer")); }
        for x in bufs { b.dev.destroyBuffer(x); }
        b.dev.commit();
        let t1 = now();
        ref s.add("us_per_create_destroy", f64(t1 - t0) / 1000.0 / 1000.0);
    });
    b.run("churn", "1k 4 KB dynamic buffers a frame", [res("us_per_create_destroy", "us")], (ref Samples s) => {
        ref bufs.clear();
        let t0 = now();
        for i in 0..1000 { ref bufs.push(b.dev.buffer({ usage: .Vertex, data: gfx.bytes(data), dynamic: true }).expect("dynamic buffer")); }
        for x in bufs { b.dev.destroyBuffer(x); }
        b.dev.commit();
        let t1 = now();
        ref s.add("us_per_create_destroy", f64(t1 - t0) / 1000.0 / 1000.0);
    });
    b.run("churn", "1k 64x64 images a frame", [res("us_per_create_destroy", "us")], (ref Samples s) => {
        ref imgs.clear();
        let t0 = now();
        for i in 0..1000 { ref imgs.push(b.dev.image({ width: 64, height: 64, data: gfx.bytes(pixels) }).expect("image")); }
        for x in imgs { b.dev.destroyImage(x); }
        b.dev.commit();
        let t1 = now();
        ref s.add("us_per_create_destroy", f64(t1 - t0) / 1000.0 / 1000.0);
    });
    // 64 MB of dynamic data a frame: 64 buffers of 1 MB
    var mb = List<u8>.withCapacity(1 << 20);
    for i in 0..(1 << 20) { ref mb.push(u8.wrap(i)); }
    var dyn = List<gfx.Buffer>();
    for i in 0..64 { ref dyn.push(b.dev.buffer({ usage: .Vertex, size: 1 << 20, dynamic: true }).expect("dynamic buffer")); }
    b.run("churn", "64 MB of dynamic updates a frame", [res("upload_gb_per_s", "GB/s"), res("frame_ms", "ms")], (ref Samples s) => {
        let t0 = now();
        for x in dyn { b.dev.update(x, gfx.bytes(mb)); }
        let t1 = now();
        b.pass(false);
        b.dev.endPass();
        b.dev.commit();
        let t2 = now();
        let bytes = 64 << 20;
        ref s.add("upload_gb_per_s", f64(bytes) / f64(t1 - t0));
        ref s.add("frame_ms", f64(t2 - t0) / 1e6);
    });
    for x in dyn { b.dev.destroyBuffer(x); }
}

fn main() {
    let opts = parseOpts();
    let dev = match gfx.headless({ backend: opts.backend, vsync: false, timing: opts.gpuTime }) {
        Ok(d) => d,
        Err(e) => {
            eprint("gfx: {e}");
            os.exit(1);
        },
    };
    let backend = "{dev.backend()}".toLower();
    eprint("bismuth {backend}: {dev.adapter()}");
    let color = dev.image({ width: W, height: H, format: .Rgba8, renderTarget: true }).expect("color target");
    let depth = dev.image({ width: W, height: H, format: .Depth32F, renderTarget: true }).expect("depth target");
    let b = Bench { dev: dev, backend: backend, opts: opts, color: color, depth: depth };
    for name in opts.benches {
        match name {
            "drawstress" => drawstress(b),
            "submit" => submit(b),
            "threads" => threads(b),
            "frame" => frame(b),
            "churn" => churn(b),
            _ => eprint("unknown benchmark {name}"),
        }
    }
    dev.close();
}
