// error: shader frag: @workgroup tile: workgroup memory belongs to compute stages
// error: shader noCount: @workgroup tile: give the element count, @workgroup(256) MutSlice<f32> tile
// error: shader readOnly: @workgroup tile: workgroup memory is a MutSlice<T> (@workgroup(8) MutSlice<f32> tile), not Slice<f32>
// error: shader tooBig: @workgroup b: the stage's workgroup memory is 131072 bytes; GPUs give a workgroup at most 64 KB
// error: shader fragBarrier: workgroupBarrier() works with the other invocations of a workgroup; it is only available in a compute stage, not a fragment stage
// error: @compute: subgroupSize is a power of two from 4 to 128 (32 and 64 on AMD, 32 on NVIDIA), got 24
// error: @compute: a workgroup has at most 1024 invocations, got 2048
// error: shader badShape: mulAdd: A is 16x16, B 8x16 and the accumulator 16x16; they must be MxK, KxN and MxN
// error: shader badLayout: load: the layout is a constant (CoopLayout.RowMajor or ColMajor)
// error: shader halfUniform: uniform block U: field h: f16 can't be in a uniform block
struct Out { @position vec4 pos; vec4 color; }
struct U { f16 h; u16 pad; u32 x; }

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

@compute(32, subgroupSize: 24)
fn oddSize(@localIndex i32 li, MutSlice<f32> out) { out[0] = 1.0; }

@compute(64, 32)
fn tooMany(@localIndex i32 li, MutSlice<f32> out) { out[0] = 1.0; }

@compute(32)
fn badShape(Slice<f16> a, MutSlice<f32> c) {
    let acc = CoopMatAcc<f32, [16][16]f32>.zero().mulAdd(CoopMatA<f16, [16][16]f16>.load(a, 0, 16, CoopLayout.RowMajor), CoopMatB<f16, [8][16]f16>.load(a, 0, 16, CoopLayout.RowMajor));
    acc.store(c, 0, 16, CoopLayout.RowMajor);
}

@compute(32)
fn badLayout(@localIndex i32 li, Slice<f16> a, MutSlice<f16> c) {
    let l = li > 0 ? CoopLayout.RowMajor : CoopLayout.ColMajor;
    CoopMatA<f16, [16][16]f16>.load(a, 0, 16, l).store(c, 0, 16, CoopLayout.RowMajor);
}

@compute(1)
fn halfUniform(@uniform U u, MutSlice<u32> out) { out[0] = u.x; }

fn main() {}
