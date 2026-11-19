// std.gfx's built-in color and GUI shaders, drawn by a small software
// rasterizer that calls them on the CPU. tests/gpu_test.go draws the same
// triangles from their SPIR-V through Vulkan (tests/gpu/vkdraw.c) and
// compares the pixels, which pins the conventions the backends share:
// clip space y up, column-major matrices, uv (0, 0) at the top-left
// texel, Rgba8 vertex colors.
import std.gfx;

const W = 8;
const H = 8;

// edge is twice the signed area of (a, b, p).
fn edge(vec2 a, vec2 b, vec2 p) : f32 { (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }

// weights returns pixel (x, y)'s barycentric weights in the triangle with
// these clip-space corners (w = 1), and w = 1 when the pixel is inside.
fn weights(vec4 a, vec4 b, vec4 c, int x, int y) : vec4 {
    let p = vec2((f32(x) + 0.5) / f32(W) * 2.0 - 1.0, 1.0 - (f32(y) + 0.5) / f32(H) * 2.0);
    let area = edge(a.xy, b.xy, c.xy);
    let w0 = edge(b.xy, c.xy, p) / area;
    let w1 = edge(c.xy, a.xy, p) / area;
    let w2 = edge(a.xy, b.xy, p) / area;
    vec4(w0, w1, w2, w0 >= 0.0 && w1 >= 0.0 && w2 >= 0.0 ? 1.0 : 0.0)
}

fn mix3(vec4 a, vec4 b, vec4 c, vec4 w) : vec4 { a * w.x + b * w.y + c * w.z }
fn mix3uv(vec2 a, vec2 b, vec2 c, vec4 w) : vec2 { a * w.x + b * w.y + c * w.z }

// unorm is how an RGBA8 target stores a channel.
fn unorm(f32 c) : int { int((c.clampTo(0.0, 1.0) * 255.0 + 0.5).floor()) }

fn printImage(view List<vec4> img) {
    for y in 0..H {
        for x in 0..W {
            let c = img[y * W + x];
            print("{x} {y} {unorm(c.x)} {unorm(c.y)} {unorm(c.z)} {unorm(c.w)}");
        }
    }
}

fn blank() : List<vec4> {
    var img = List<vec4>();
    for i in 0..W * H { ref img.push(vec4(0.0)); }
    img
}

fn colorPass() {
    var xf = mat4.identity();
    xf.m[12] = 0.05;
    xf.m[13] = -0.05;
    let t = gfx.Transform { mvp: xf };
    let vs = [
        gfx.ColorVertex { pos: vec3(-0.95, 0.9, 0.0), color: vec4(1.0, 0.0, 0.0, 1.0) },
        gfx.ColorVertex { pos: vec3(0.85, 0.95, 0.0), color: vec4(0.0, 1.0, 0.0, 1.0) },
        gfx.ColorVertex { pos: vec3(-0.9, -0.7, 0.0), color: vec4(0.0, 0.0, 1.0, 0.5) },
    ];
    let a = gfx.colorVs(vs[0], t);
    let b = gfx.colorVs(vs[1], t);
    let c = gfx.colorVs(vs[2], t);
    var img = blank();
    for y in 0..H {
        for x in 0..W {
            let w = weights(a.pos, b.pos, c.pos, x, y);
            if w.w > 0.0 {
                let v = gfx.ColorVaryings { pos: vec4(f32(x) + 0.5, f32(y) + 0.5, 0.0, 1.0), color: mix3(a.color, b.color, c.color, w) };
                img[y * W + x] = gfx.colorFs(v);
            }
        }
    }
    print("color:");
    printImage(img);
}

fn uiPass() {
    var px = List<vec4>();
    ref px.push(vec4(1.0, 0.0, 0.0, 1.0));
    ref px.push(vec4(0.0, 1.0, 0.0, 1.0));
    ref px.push(vec4(0.0, 0.0, 1.0, 1.0));
    ref px.push(vec4(1.0, 1.0, 1.0, 128.0 / 255.0));
    let atlas = Texture2D.new(2, 2, px.asSlice());
    let smp = Sampler { filter: SamplerFilter.Nearest };
    let u = gfx.UiUniforms.forScreen(f32(W), f32(H));
    let white = Rgba8.new(255, 255, 255, 255);
    let half = Rgba8.new(255, 255, 255, 128);
    let corners = [
        gfx.UiVertex { pos: vec2(1.0, 1.0), uv: vec2(0.0, 0.0), color: white },
        gfx.UiVertex { pos: vec2(7.0, 1.0), uv: vec2(1.0, 0.0), color: white },
        gfx.UiVertex { pos: vec2(7.0, 7.0), uv: vec2(1.0, 1.0), color: half },
        gfx.UiVertex { pos: vec2(1.0, 7.0), uv: vec2(0.0, 1.0), color: half },
    ];
    let tris = [0, 1, 2, 0, 2, 3];
    var img = blank();
    for t in 0..2 {
        let a = gfx.uiVs(corners[tris[t * 3]], u);
        let b = gfx.uiVs(corners[tris[t * 3 + 1]], u);
        let c = gfx.uiVs(corners[tris[t * 3 + 2]], u);
        for y in 0..H {
            for x in 0..W {
                let w = weights(a.pos, b.pos, c.pos, x, y);
                if w.w > 0.0 {
                    let v = gfx.UiVaryings { pos: vec4(f32(x) + 0.5, f32(y) + 0.5, 0.0, 1.0), uv: mix3uv(a.uv, b.uv, c.uv, w), color: mix3(a.color, b.color, c.color, w) };
                    img[y * W + x] = gfx.uiFs(v, atlas, smp);
                }
            }
        }
    }
    print("ui:");
    printImage(img);
}

fn main() {
    colorPass();
    uiPass();
}
