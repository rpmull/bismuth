// error: shader noPosition: the vertex stage's result Varyings needs exactly one @position vec4 field
// error: shader badFrag: a @fragment function returns a vec4 color, or a struct of vec4 colors
// error: shader bareParam: parameter scale needs an attribute: @uniform for uniform blocks, or a builtin
// error: shader wrongStage: @globalId is a compute stage input, not a vertex one
// error: shader wrongType: @vertexIndex needs type i32, not u32
// error: shader returns: a @compute function returns nothing; write results to a storage buffer (MutSlice<T>)
// error: shader layout: uniform block Light: field dir (vec3) is at byte offset 4, but the GPU aligns it to 16 bytes; add @align(16) to the field or reorder the fields
// error: shader packed: storage buffer data: the GPU strides vec3 elements to 16 bytes, the CPU to 12
// error: shader colors: Light8.tint: Rgba8 is a vertex attribute format; use vec4 or u32 here
// error: shader twoVaryings: a fragment stage takes one varyings struct
// error: @compute: workgroup sizes are 1 to 1024, got 2048, 1, 1
struct Varyings { vec4 pos; vec4 color; }
struct Good { @position vec4 pos; vec4 color; }
struct Light { f32 power; vec3 dir; }
struct Light8 { vec4 color; Rgba8 tint; }

@vertex
fn noPosition(@vertexIndex i32 vid) : Varyings { Varyings { pos: vec4(0.0), color: vec4(1.0) } }

@fragment
fn badFrag(Good g) : f32 { 1.0 }

@fragment
fn bareParam(Good g, f32 scale) : vec4 { g.color * scale }

@vertex
fn wrongStage(@globalId ivec3 id) : Good { Good { pos: vec4(0.0), color: vec4(1.0) } }

@vertex
fn wrongType(@vertexIndex u32 vid) : Good { Good { pos: vec4(0.0), color: vec4(1.0) } }

@compute(64)
fn returns(@globalId ivec3 id) : i32 { 1 }

@fragment
fn layout(Good g, @uniform Light l) : vec4 { g.color * l.power }

@compute(64)
fn packed(@globalId ivec3 id, MutSlice<vec3> data) { data[int(id.x)] = vec3(1.0); }

@fragment
fn colors(Good g, @uniform Light8 l) : vec4 { l.color }

@fragment
fn twoVaryings(Good a, Good b) : vec4 { a.color + b.color }

@compute(2048)
fn bigGroup(@globalId ivec3 id) {}

fn main() {}
