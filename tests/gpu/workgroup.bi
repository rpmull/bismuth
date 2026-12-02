// Workgroup memory and barriers, run three ways by tests/rt_gpu.bi: on
// the CPU through cpuDispatch (bic run), in the IR interpreter (bic run
// --interp) and on a Vulkan device (bic shader, then vkcompute.c). Each
// run prints the stage's output buffers in vkcompute's format.
//
//     bic run workgroup.bi gemm|reduce

import std.os;

struct Dims {
    i32 m;
    i32 n;
    i32 k;
    i32 pad;
}

const TILE = 8;

// tiledGemm is c = a * b (m x k by k x n, row-major), each workgroup an
// 8x8 tile of c: the tiles of a and b it needs go through workgroup
// memory, loaded once per workgroup instead of once per invocation.
@compute(8, 8)
fn tiledGemm(@localId ivec3 lid, @groupId ivec3 gid, @uniform Dims d, Slice<f32> a, Slice<f32> b, MutSlice<f32> c,
             @workgroup(64) MutSlice<f32> ta, @workgroup(64) MutSlice<f32> tb) {
    let tx = int(lid.x);
    let ty = int(lid.y);
    let row = int(gid.y) * TILE + ty;
    let col = int(gid.x) * TILE + tx;
    let m = int(d.m);
    let n = int(d.n);
    let k = int(d.k);
    var acc = 0.0;
    var t = 0;
    while t < k {
        ta[ty * TILE + tx] = row < m && t + tx < k ? a[row * k + t + tx] : 0.0;
        tb[ty * TILE + tx] = col < n && t + ty < k ? b[(t + ty) * n + col] : 0.0;
        workgroupBarrier();
        for i in 0..TILE { acc = acc + ta[ty * TILE + i] * tb[i * TILE + tx]; }
        workgroupBarrier();
        t += TILE;
    }
    if row < m && col < n { c[row * n + col] = acc; }
}

// wgReduce sums each workgroup's 64 values by halving through workgroup
// memory, and counts the positive ones in a workgroup-shared counter.
@compute(64)
fn wgReduce(@localIndex i32 li, @groupId ivec3 gid, @uniform Dims d, Slice<f32> xs, MutSlice<f32> sums,
            @workgroup(64) MutSlice<f32> part, @workgroup(1) MutSlice<u32> count) {
    let i = int(gid.x) * 64 + int(li);
    let x = i < int(d.m) ? xs[i] : 0.0;
    part[int(li)] = x;
    if li == 0 { count[0] = 0u32; }
    workgroupBarrier();
    if x > 0.0 { count.atomicAdd(0, 1u32); }
    var s = 32;
    while s > 0 {
        if int(li) < s { part[int(li)] = part[int(li)] + part[int(li) + s]; }
        workgroupBarrier();
        s = s / 2;
    }
    if li == 0 {
        sums[int(gid.x) * 2] = part[0];
        sums[int(gid.x) * 2 + 1] = f32(count[0]);
    }
}

// ramp is vkcompute's fill: 32-bit word k of a buffer.
fn ramp(int k) : f32 { f32(k % 17) * 0.25 - 2.0 }

fn zeros(int n) : List<f32> {
    var r = List<f32>();
    for i in 0..n { ref r.push(0.0); }
    r
}

fn printFloats(int binding, view List<f32> xs) {
    print("binding {binding}:");
    for x in xs { print("{x}"); }
}

fn main() {
    let args = os.args();
    let which = args.len() > 1 ? args[1] : "gemm";
    if which == "gemm" {
        // 20 x 28 times 28 x 12: tiles hang over every edge
        let d = Dims { m: 20, n: 12, k: 28, pad: 0 };
        var a = List<f32>();
        for i in 0..20 * 28 { ref a.push(ramp(i)); }
        var b = List<f32>();
        for i in 0..28 * 12 { ref b.push(ramp(i)); }
        var c = zeros(20 * 12);
        var ta = zeros(64);
        var tb = zeros(64);
        let sa = a.asSlice();
        let sb = b.asSlice();
        var sc = c.asMutSlice();
        var sta = ta.asMutSlice();
        var stb = tb.asMutSlice();
        cpuDispatch(ivec3(2, 3, 1), ivec3(8, 8, 1), inv => tiledGemm(inv.localId, inv.groupId, d, sa, sb, sc, sta, stb));
        printFloats(3, c);
    } else {
        let n = 200;
        let d = Dims { m: 200, n: 0, k: 0, pad: 0 };
        var xs = List<f32>();
        for i in 0..n { ref xs.push(ramp(i)); }
        var sums = zeros(8);
        var part = zeros(64);
        var List<u32> count = [0u32, 0u32];     // the CPU's atomicAdd works on 8-byte words
        let sx = xs.asSlice();
        var ss = sums.asMutSlice();
        var sp = part.asMutSlice();
        var scount = count.asMutSlice();
        cpuDispatch(ivec3(4, 1, 1), ivec3(64, 1, 1), inv => wgReduce(inv.localIndex, inv.groupId, d, sx, ss, sp, scount));
        printFloats(2, sums);
    }
}
