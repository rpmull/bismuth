// error: shader narrow: core.bitcast<u16>(f32): shader code reinterprets a number as another of the same width (f32, i32 and u32; f16, i16 and u16; i8 and u8)
// error: shader vector: core.bitcast<u32>(vec2): shader code reinterprets a number as another of the same width
@compute(64)
fn narrow(@globalId ivec3 id, Slice<f32> xs, MutSlice<u16> out) {
    out[int(id.x)] = core.bitcast<u16>(xs[int(id.x)]);
}

@compute(64)
fn vector(@globalId ivec3 id, Slice<vec2> xs, MutSlice<u32> out) {
    out[int(id.x)] = core.bitcast<u32>(xs[int(id.x)]);
}

fn main() {}
