// error: shader vector: core.bitcast<u32>(vec2): shader code reinterprets a number as another of the same width
@compute(64)
fn vector(@globalId ivec3 id, Slice<vec2> xs, MutSlice<u32> out) {
    out[int(id.x)] = core.bitcast<u32>(xs[int(id.x)]);
}

fn main() {}
