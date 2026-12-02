// A compute stage lists each cooperative matrix shape it multiplies once,
// however many mulAdd calls multiply it (issue 689): eight calls of one
// shape are one entry of ShaderCode.coops, not eight.
type HA = CoopMatA<f16, [16][16]f16>;
type HB = CoopMatB<f16, [16][16]f16>;
type Acc = CoopMatAcc<f32, [16][16]f32>;

// a 2 x 2 block of accumulators for two weights: eight multiplies
@compute(32, subgroupSize: 32)
fn gemm2x2(Slice<f16> a, Slice<f16> w0, Slice<f16> w1, MutSlice<f32> c) {
    let a0 = HA.load(a, 0, 16, CoopLayout.RowMajor);
    let a1 = HA.load(a, 256, 16, CoopLayout.RowMajor);
    let b0 = HB.load(w0, 0, 16, CoopLayout.ColMajor);
    let b1 = HB.load(w0, 256, 16, CoopLayout.ColMajor);
    let d0 = HB.load(w1, 0, 16, CoopLayout.ColMajor);
    let d1 = HB.load(w1, 256, 16, CoopLayout.ColMajor);
    var c00 = Acc.zero();
    var c01 = Acc.zero();
    var c10 = Acc.zero();
    var c11 = Acc.zero();
    c00 = c00.mulAdd(a0, b0);
    c01 = c01.mulAdd(a0, b1);
    c10 = c10.mulAdd(a1, b0);
    c11 = c11.mulAdd(a1, b1);
    c00 = c00.mulAdd(a0, d0);
    c01 = c01.mulAdd(a0, d1);
    c10 = c10.mulAdd(a1, d0);
    c11 = c11.mulAdd(a1, d1);
    c00.store(c, 0, 16, CoopLayout.RowMajor);
    c01.store(c, 256, 16, CoopLayout.RowMajor);
    c10.store(c, 512, 16, CoopLayout.RowMajor);
    c11.store(c, 768, 16, CoopLayout.RowMajor);
}

fn main() {
    let code = core.shader(gemm2x2);
    print("{code.name}: {code.coopCount} cooperative shape(s), needs coop matrices {code.needs(ShaderFeature.CoopMatrix)}");
    for i in 0..int(code.coopCount) {
        let s = code.coops[i];
        print("  {s.m}x{s.n}x{s.k} {s.a} * {s.b} + {s.c}");
    }
}
