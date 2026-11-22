// Shader stages: compiled at compile time by core.shader, and run on the
// CPU as ordinary functions.
import std.gfx;

struct Light {
    vec4 color;
    vec3 dir;
    f32 ambient;
}

struct MeshVertex {
    vec3 pos;
    vec3 normal;
    Rgba8 tint;
}

struct MeshVaryings {
    @position vec4 pos;
    vec3 normal;
    vec4 tint;
    @flat i32 id;
}

@vertex
fn meshVs(MeshVertex v, @uniform gfx.Transform t, @vertexIndex i32 vid) : MeshVaryings {
    MeshVaryings { pos: t.mvp * vec4(v.pos, 1.0), normal: v.normal, tint: v.tint.toVec4(), id: vid }
}

fn lambert(vec3 n, vec3 l) : f32 { n.normalized.dot(l.normalized * -1.0).max(0.0) }

@fragment
fn meshFs(MeshVaryings i, @uniform Light light) : vec4 {
    let d = lambert(i.normal, light.dir);
    let c = i.tint * light.color * (light.ambient + (1.0 - light.ambient) * d);
    vec4(c.xyz, i.id % 2 == 0 ? 1.0 : 0.5)
}

struct ScaleParams {
    f32 factor;
    i32 count;
}

@compute(64, 1, 1)
fn scale(@globalId ivec3 id, @uniform ScaleParams p, MutSlice<f32> data) {
    let i = int(id.x);
    if i < int(p.count) { data[i] = data[i] * p.factor; }
}

fn describe(view ShaderCode c) {
    let magic = core.strData(c.spirv);
    let ok = unsafe { magic[0] == 0x03 && magic[1] == 0x02 && magic[2] == 0x23 && magic[3] == 0x07 };
    print("{c.name}: {c.stage} entry {c.entry}, spirv ok {ok} ({c.spirv.len() % 4 == 0}), msl {c.msl.contains(c.entry)}, hlsl {c.hlsl.contains(c.entry)}");
    for b in 0..int(c.bufferCount) {
        print("  buffer {b}: stride {c.buffers[b].stride} instance {c.buffers[b].instance}");
    }
    for a in 0..int(c.attrCount) {
        let at = c.attrs[a];
        print("  attr {at.location}: buffer {at.buffer} offset {at.offset} {at.format}");
    }
    for k in 0..int(c.bindingCount) {
        let b = c.bindings[k];
        print("  {b.kind} {b.slot}: size {b.size}, vulkan set {b.set} binding {b.binding}, metal {b.metal}, hlsl {b.hlsl}");
    }
    if c.stage == ShaderStage.Compute {
        print("  workgroup {c.groupX}x{c.groupY}x{c.groupZ}");
    }
}

fn main() {
    describe(core.shader(meshVs));
    describe(core.shader(meshFs));
    describe(core.shader(scale));
    describe(core.shader(gfx.uiVs));
    describe(core.shader(gfx.uiFs));
    let ui = core.shader(gfx.uiFs);
    print("uiFs texture 0 at hlsl t{ui.binding(ShaderBindingKind.Texture, 0)?.hlsl ?? -1}");

    // the same stages on the CPU
    let t = gfx.Transform { mvp: mat4.scale(vec3(2.0)) };
    let o = meshVs(MeshVertex { pos: vec3(1.0, 2.0, 3.0), normal: vec3(0.0, 0.0, 1.0), tint: Rgba8.new(255, 51, 0, 255) }, t, 3);
    print("vs: pos {o.pos} tint {o.tint:.2} id {o.id}");
    let light = Light { color: vec4(1.0), dir: vec3(0.0, 0.0, -1.0), ambient: 0.25 };
    print("fs: {meshFs(o, light):.3}");
    var data = List<f32>();
    for k in 0..5 { ref data.push(f32(k)); }
    for k in 0..64 { scale(ivec3(i32(k), 0, 0), ScaleParams { factor: 0.25, count: 5 }, data.asMutSlice()); }
    print("cs: {data}");

    var px = List<vec4>();
    ref px.push(vec4(1.0, 0.0, 0.0, 1.0));
    ref px.push(vec4(0.0, 1.0, 0.0, 1.0));
    ref px.push(vec4(0.0, 0.0, 1.0, 1.0));
    ref px.push(vec4(1.0, 1.0, 1.0, 0.0));
    let atlas = Texture2D.new(2, 2, px.asSlice());
    let u = gfx.UiUniforms.forScreen(640.0, 480.0);
    let uv = gfx.uiVs(gfx.UiVertex { pos: vec2(160.0, 120.0), uv: vec2(0.75, 0.25), color: Rgba8.new(255, 255, 255, 128) }, u);
    print("ui vs: {uv.pos} {uv.uv} {uv.color:.3}");
    print("ui fs nearest: {gfx.uiFs(uv, atlas, Sampler { filter: SamplerFilter.Nearest }):.3}");
    print("ui fs linear center: {atlas.sample(Sampler {}, vec2(0.5, 0.5)):.3}");
    print("ui fs repeat: {atlas.sample(Sampler { filter: SamplerFilter.Nearest, wrap: SamplerWrap.Repeat }, vec2(1.25, -0.25))}");
}
