// core.bitcast between f32, i32 and u32 means the same on the CPU and in
// shader stages (OpBitcast, asuint/asint/asfloat, as_type), and @precise
// keeps a stage's float arithmetic from being fused or reassociated
// (issue 696): NoContraction, HLSL precise, MSL contraction off.
struct Count { i32 n; u32 pad0; u32 pad1; u32 pad2; }

// the bits of v.x * v.y + v.z, the multiply and the add each rounded
@precise
fn madBits(vec4 v) : u32 { core.bitcast<u32>(v.x * v.y + v.z) }

@compute(64)
fn sortKeys(@globalId ivec3 id, @uniform Count c, Slice<vec4> xs, MutSlice<u32> keys) {
    let i = int(id.x);
    if i < int(c.n) { keys[i] = madBits(xs[i]); }
}

@compute(64)
@precise
fn flipped(@globalId ivec3 id, Slice<f32> xs, MutSlice<f32> out) {
    let i = int(id.x);
    out[i] = core.bitcast<f32>(core.bitcast<u32>(xs[i] * 2.0 + 1.0) ^ u32(0x80000000));
}

fn main() {
    let u = core.bitcast<u32>(1.0);
    let i = core.bitcast<i32>(-2.0);
    let pi = core.bitcast<f32>(u32(0x40490fdb));
    let x = 0.1;
    print("{u:x} {i} {pi:.4} {core.bitcast<f32>(core.bitcast<u32>(x)) == x}");
    print("madBits {madBits(vec4(1.5, 2.0, 0.25, 0.0)):x}");

    var keys = List<u32>();
    ref keys.push(u32(0));
    let List<vec4> xs = [vec4(1.5, 2.0, 0.25, 0.0)];
    sortKeys(ivec3(0, 0, 0), Count { n: 1, pad0: u32(0), pad1: u32(0), pad2: u32(0) }, xs.asSlice(), keys.asMutSlice());
    print("sortKeys on the CPU {keys[0]:x}");

    let k = core.shader(sortKeys);
    print("{k.name}: hlsl precise {k.hlsl.contains("precise float")} asuint {k.hlsl.contains("asuint(")}, msl contract off {k.msl.contains("#pragma clang fp contract(off)")} as_type {k.msl.contains("as_type<uint>")}");
    let f = core.shader(flipped);
    print("{f.name}: hlsl precise {f.hlsl.contains("precise float")} asfloat {f.hlsl.contains("asfloat(")}, msl contract off {f.msl.contains("#pragma clang fp contract(off)")}");
}
