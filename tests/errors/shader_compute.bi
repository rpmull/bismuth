// error: shader frag: @workgroup tile: workgroup memory belongs to compute stages
// error: shader noCount: @workgroup tile: give the element count, @workgroup(256) MutSlice<f32> tile
// error: shader readOnly: @workgroup tile: workgroup memory is a MutSlice<T> (@workgroup(8) MutSlice<f32> tile), not Slice<f32>
// error: shader tooBig: @workgroup b: the stage's workgroup memory is 131072 bytes; GPUs give a workgroup at most 64 KB
// error: shader fragBarrier: workgroupBarrier() works with the other invocations of a workgroup; it is only available in a compute stage, not a fragment stage
// error: @compute: a workgroup has at most 1024 invocations, got 2048
struct Out { @position vec4 pos; vec4 color; }

@fragment
fn frag(Out o, @workgroup(8) MutSlice<f32> tile) : vec4 { o.color }

@compute(8)
fn noCount(@localIndex i32 li, @workgroup MutSlice<f32> tile) { tile[0] = 1.0; }

@compute(8)
fn readOnly(@localIndex i32 li, @workgroup(8) Slice<f32> tile, MutSlice<f32> out) { out[0] = tile[0]; }

@compute(8)
fn tooBig(@localIndex i32 li, @workgroup(16384) MutSlice<f32> a, @workgroup(16384) MutSlice<f32> b) { a[0] = b[0]; }

@fragment
fn fragBarrier(Out o) : vec4 {
    workgroupBarrier();
    o.color
}

@compute(64, 32)
fn tooMany(@localIndex i32 li, MutSlice<f32> out) { out[0] = 1.0; }

fn main() {}
