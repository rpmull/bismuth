// error: shader five has 5 coops; ShaderCode holds 4
// ShaderCode lists the distinct cooperative matrix shapes a stage
// multiplies, at most four (issue 689): five distinct shapes are refused.
@compute(32, subgroupSize: 32)
fn five(Slice<f16> h, Slice<i8> s, Slice<u8> u, MutSlice<f32> fo, MutSlice<f16> ho, MutSlice<i32> io) {
    let f = CoopMatAcc<f32, [16][16]f32>.zero().mulAdd(CoopMatA<f16, [16][16]f16>.load(h, 0, 16, CoopLayout.RowMajor), CoopMatB<f16, [16][16]f16>.load(h, 0, 16, CoopLayout.RowMajor));
    f.store(fo, 0, 16, CoopLayout.RowMajor);
    let g = CoopMatAcc<f16, [16][16]f16>.zero().mulAdd(CoopMatA<f16, [16][16]f16>.load(h, 0, 16, CoopLayout.RowMajor), CoopMatB<f16, [16][16]f16>.load(h, 0, 16, CoopLayout.RowMajor));
    g.store(ho, 0, 16, CoopLayout.RowMajor);
    let ss = CoopMatAcc<i32, [16][16]i32>.zero().mulAdd(CoopMatA<i8, [16][16]i8>.load(s, 0, 16, CoopLayout.RowMajor), CoopMatB<i8, [16][16]i8>.load(s, 0, 16, CoopLayout.RowMajor));
    ss.store(io, 0, 16, CoopLayout.RowMajor);
    let uu = CoopMatAcc<i32, [16][16]i32>.zero().mulAdd(CoopMatA<u8, [16][16]u8>.load(u, 0, 16, CoopLayout.RowMajor), CoopMatB<u8, [16][16]u8>.load(u, 0, 16, CoopLayout.RowMajor));
    uu.store(io, 256, 16, CoopLayout.RowMajor);
    let su = CoopMatAcc<i32, [16][16]i32>.zero().mulAdd(CoopMatA<i8, [16][16]i8>.load(s, 0, 16, CoopLayout.RowMajor), CoopMatB<u8, [16][16]u8>.load(u, 0, 16, CoopLayout.RowMajor));
    su.store(io, 512, 16, CoopLayout.RowMajor);
}

fn main() {
    let code = core.shader(five);
    print("{code.coopCount}");
}
