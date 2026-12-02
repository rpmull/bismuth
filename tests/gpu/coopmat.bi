// Cooperative matrices, run three ways by tests/rt_gpu.bi: on the CPU
// through cpuDispatch, in the IR interpreter and on a Vulkan device with
// VK_KHR_cooperative_matrix (vkcompute.c; the test skips without one).
// Each run prints the stage's output buffer in vkcompute's format.
//
//     bic run coopmat.bi f16|i8|i8k32 [dir]      (dir: write the inputs there)

import std.os;
import std.io.fs;

struct Dims {
    i32 m;
    i32 n;
    i32 k;
    i32 pad;
}

type HalfA = CoopMatA<f16, [16][16]f16>;
type HalfB = CoopMatB<f16, [16][16]f16>;
type FloatAcc = CoopMatAcc<f32, [16][16]f32>;
type ByteA = CoopMatA<i8, [16][16]i8>;
type ByteB = CoopMatB<i8, [16][16]i8>;
type IntAcc = CoopMatAcc<i32, [16][16]i32>;
type ByteA32 = CoopMatA<i8, [16][32]i8>;
type ByteB32 = CoopMatB<i8, [32][16]i8>;

// gemmF16 is c = 2 * a * b + 1 in f32 from f16 a and b, a 16x16 tile of c
// per workgroup (one subgroup of 32). b's tile goes through workgroup
// memory, column-major, to load from there too.
@compute(32, subgroupSize: 32)
fn gemmF16(@localIndex i32 li, @groupId ivec3 gid, @uniform Dims d, Slice<f16> a, Slice<f16> b, MutSlice<f32> c,
    @workgroup(256) MutSlice<f16> tb) {
    let row = int(gid.y) * 16;
    let col = int(gid.x) * 16;
    let n = int(d.n);
    let kk = int(d.k);
    var acc = FloatAcc.fill(1.0);
    var k = 0;
    while k < kk {
        // the 16x16 tile of b at (k, col), transposed into tb
        for e in 0..8 {
            let f = int(li) * 8 + e;
            let r = f / 16;
            let cc = f % 16;
            tb[cc * 16 + r] = b[(k + r) * n + col + cc];
        }
        workgroupBarrier();
        let ta = HalfA.load(a, row * kk + k, kk, CoopLayout.RowMajor);
        let tm = HalfB.load(tb, 0, 16, CoopLayout.ColMajor);
        acc = acc.mulAdd(ta, tm);
        workgroupBarrier();
        k += 16;
    }
    let two = FloatAcc.fill(2.0);
    let one = FloatAcc.fill(1.0);
    (acc * two - one).store(c, row * n + col, n, CoopLayout.RowMajor);
}

// gemmI8 is c = max(a * b, 0) in i32 from i8 a and b: the clamp goes
// element by element through this invocation's share.
@compute(32, subgroupSize: 32)
fn gemmI8(@groupId ivec3 gid, @uniform Dims d, Slice<i8> a, Slice<i8> b, MutSlice<i32> c) {
    let row = int(gid.y) * 16;
    let col = int(gid.x) * 16;
    let n = int(d.n);
    let kk = int(d.k);
    var acc = IntAcc.zero();
    var k = 0;
    while k < kk {
        acc = acc.mulAdd(ByteA.load(a, row * kk + k, kk, CoopLayout.RowMajor), ByteB.load(b, k * n + col, n, CoopLayout.RowMajor));
        k += 16;
    }
    for e in 0..acc.len() {
        let v = acc.get(e);
        acc = acc.with(e, v > 0 ? v : 0);
    }
    acc.store(c, row * n + col, n, CoopLayout.RowMajor);
}

// gemmI8K32 is gemmI8 in 16x16x32 multiplies: devices differ in the int8
// shapes they run (RDNA3 under RADV 16x16x16 only, NVIDIA 16x16x32 and
// 16x8x32 only), and the test runs each stage where the device has its.
@compute(32, subgroupSize: 32)
fn gemmI8K32(@groupId ivec3 gid, @uniform Dims d, Slice<i8> a, Slice<i8> b, MutSlice<i32> c) {
    let row = int(gid.y) * 16;
    let col = int(gid.x) * 16;
    let n = int(d.n);
    let kk = int(d.k);
    var acc = IntAcc.zero();
    var k = 0;
    while k < kk {
        acc = acc.mulAdd(ByteA32.load(a, row * kk + k, kk, CoopLayout.RowMajor), ByteB32.load(b, k * n + col, n, CoopLayout.RowMajor));
        k += 32;
    }
    for e in 0..acc.len() {
        let v = acc.get(e);
        acc = acc.with(e, v > 0 ? v : 0);
    }
    acc.store(c, row * n + col, n, CoopLayout.RowMajor);
}

const M = 32;
const N = 48;
const K = 64;

fn writeHalves(str path, view List<f16> xs) {
    var b = List<u8>();
    for h in xs {
        ref b.push(u8.wrap(int(h.toBits()) & 255));
        ref b.push(u8.wrap(int(h.toBits()) >> 8));
    }
    fs.writeBytes(path, b).expect(path);
}

fn writeBytes(str path, view List<i8> xs) {
    var b = List<u8>();
    for x in xs { ref b.push(core.bitcast<u8>(x)); }
    fs.writeBytes(path, b).expect(path);
}

fn main() {
    let args = os.args();
    let which = args.len() > 1 ? args[1] : "f16";
    let dir = args.len() > 2 ? args[2] : "";
    let d = Dims { m: i32(M), n: i32(N), k: i32(K), pad: 0 };
    print("binding 3:");
    if which == "f16" {
        var a = List<f16>();
        for i in 0..M * K { ref a.push(f16(f32((i * 7) % 11 - 5) * 0.25)); }
        var b = List<f16>();
        for i in 0..K * N { ref b.push(f16(f32((i * 5) % 13 - 6) * 0.5)); }
        if dir != "" {
            writeHalves("{dir}/a16.bin", a);
            writeHalves("{dir}/b16.bin", b);
        }
        var c = List<f32>();
        for i in 0..M * N { ref c.push(0.0); }
        var tb = List<f16>();
        for i in 0..256 { ref tb.push(f16(0.0)); }
        let sa = a.asSlice();
        let sb = b.asSlice();
        var sc = c.asMutSlice();
        var st = tb.asMutSlice();
        cpuDispatch(ivec3(N / 16, M / 16, 1), ivec3(32, 1, 1), inv => gemmF16(inv.localIndex, inv.groupId, d, sa, sb, sc, st), 32);
        for x in c { print("{x}"); }
    } else {
        var a = List<i8>();
        for i in 0..M * K { ref a.push(i8((i * 37) % 255 - 127)); }
        var b = List<i8>();
        for i in 0..K * N { ref b.push(i8((i * 53) % 251 - 125)); }
        if dir != "" {
            writeBytes("{dir}/a8.bin", a);
            writeBytes("{dir}/b8.bin", b);
        }
        var c = List<i32>();
        for i in 0..M * N { ref c.push(0); }
        let sa = a.asSlice();
        let sb = b.asSlice();
        var sc = c.asMutSlice();
        if which == "i8k32" {
            cpuDispatch(ivec3(N / 16, M / 16, 1), ivec3(32, 1, 1), inv => gemmI8K32(inv.groupId, d, sa, sb, sc), 32);
        } else {
            cpuDispatch(ivec3(N / 16, M / 16, 1), ivec3(32, 1, 1), inv => gemmI8(inv.groupId, d, sa, sb, sc), 32);
        }
        for x in c { print("{x}"); }
    }
}
