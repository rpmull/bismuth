// Built-in shaders, written in Bismuth and compiled by bic (see
// docs/shaders.md): core.shader(gfx.spriteVs) gives the SPIR-V, MSL and
// HLSL of a stage and its vertex and binding layouts. Each pair is a
// vertex stage and the fragment stage that reads its varyings:
//
//     colorVs  + colorFs     colored vertices (triangles, debug lines)
//     spriteVs + spriteFs    textured, tinted quads (sprites, images)
//     uiVs     + uiFs        immediate-mode GUI: pixel positions, a texture
//                            atlas (font and icons), 8-bit vertex colors
//
// They are ordinary functions too, so tests run them on the CPU.
//
// Clip space has y up (as in D3D and Metal); texture coordinates start at
// the top-left texel. Bindings, in each stage's parameter order:
//   colorVs/spriteVs: uniform block 0 = Transform;  uiVs: uniform 0 = UiUniforms
//   spriteFs/uiFs: texture 0, sampler 0

// Transform is the uniform block of colorVs and spriteVs.
struct Transform {
    mat4 mvp;
}

struct ColorVertex {
    vec3 pos;
    vec4 color;
}

struct ColorVaryings {
    @position vec4 pos;
    vec4 color;
}

@vertex
fn colorVs(ColorVertex v, @uniform Transform t) : ColorVaryings {
    ColorVaryings { pos: t.mvp * vec4(v.pos, 1.0), color: v.color }
}

@fragment
fn colorFs(ColorVaryings i) : vec4 { i.color }

struct SpriteVertex {
    vec2 pos;
    vec2 uv;
    vec4 color;
}

struct SpriteVaryings {
    @position vec4 pos;
    vec2 uv;
    vec4 color;
}

@vertex
fn spriteVs(SpriteVertex v, @uniform Transform t) : SpriteVaryings {
    SpriteVaryings { pos: t.mvp * vec4(v.pos, 0.0, 1.0), uv: v.uv, color: v.color }
}

@fragment
fn spriteFs(SpriteVaryings i, Texture2D tex, core.Sampler smp) : vec4 {
    tex.sample(smp, i.uv) * i.color
}

// UiVertex is one GUI vertex: 20 bytes, laid out as Dear ImGui's ImDrawVert.
struct UiVertex {
    vec2 pos;      // pixels from the top-left corner
    vec2 uv;       // into the atlas
    Rgba8 color;
}

// UiUniforms maps pixels to clip space: clip = pos * scale + offset.
struct UiUniforms {
    vec2 scale;
    vec2 offset;
}

impl UiUniforms {
    // forScreen maps a width x height pixel area, y down, to clip space.
    fn forScreen(f32 width, f32 height) : UiUniforms {
        UiUniforms { scale: vec2(2.0 / width, -2.0 / height), offset: vec2(-1.0, 1.0) }
    }
}

struct UiVaryings {
    @position vec4 pos;
    vec2 uv;
    vec4 color;
}

@vertex
fn uiVs(UiVertex v, @uniform UiUniforms u) : UiVaryings {
    UiVaryings { pos: vec4(v.pos * u.scale + u.offset, 0.0, 1.0), uv: v.uv, color: v.color.toVec4() }
}

@fragment
fn uiFs(UiVaryings i, Texture2D atlas, core.Sampler smp) : vec4 {
    atlas.sample(smp, i.uv) * i.color
}

// MipVaryings, mipVs and mipFs draw a mip level from the one above it,
// where the API has no blit that filters (Direct3D 12): a triangle
// covering the target, sampling the level above with a linear sampler at
// each pixel's center, which averages its 2x2 texels.
struct MipVaryings {
    @position vec4 pos;
    vec2 uv;
}

@vertex
fn mipVs(@vertexIndex i32 vi) : MipVaryings {
    let xs = [-1.0, 3.0, -1.0];
    let ys = [-1.0, -1.0, 3.0];
    let x = xs[int(vi)];
    let y = ys[int(vi)];
    MipVaryings { pos: vec4(x, y, 0.0, 1.0), uv: vec2(x * 0.5 + 0.5, 0.5 - y * 0.5) }
}

@fragment
fn mipFs(MipVaryings i, Texture2D src, core.Sampler smp) : vec4 {
    src.sampleLevel(smp, i.uv, 0.0)
}

// mipArrayFs is mipFs for a layer of a cube or array image, which the
// renderer views as an array of that one layer.
@fragment
fn mipArrayFs(MipVaryings i, Texture2DArray src, core.Sampler smp) : vec4 {
    src.sampleLevel(smp, i.uv, 0, 0.0)
}
