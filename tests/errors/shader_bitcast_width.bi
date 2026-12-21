// error: core.bitcast<u16> takes a value of 16 bits, not a f32

// The type checker refuses a bitcast between numbers of different widths in
// shader code too, before the shader is built (shader_bitcast.bi: the rest).
@compute(64)
fn narrow(@globalId ivec3 id, Slice<f32> xs, MutSlice<u16> out) {
    out[int(id.x)] = core.bitcast<u16>(xs[int(id.x)]);
}

fn main() {}
