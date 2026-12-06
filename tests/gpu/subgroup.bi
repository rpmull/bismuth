// Subgroup operations, 8- and 16-bit types, f16 and packed int8 dot
// products, run three ways by tests/rt_gpu.bi: on the CPU through
// cpuDispatch, in the IR interpreter and on a Vulkan device (vkcompute.c,
// also with the stage's plain-integer SPIR-V). The results don't depend
// on the subgroup size, which differs between devices (8 on lavapipe, 32
// or 64 on RDNA): each run prints the stage's output buffers in
// vkcompute's format.
//
//     bic run subgroup.bi scan|small [dir]     (dir: write small's inputs there)

import std.os;
import std.io.fs;

// sgScan checks the subgroup operations against each other in every
// invocation (chk: 1 where they agree) and builds a workgroup's exclusive
// prefix sum from subgroup scans (out), with each workgroup's total and
// positive count (wg).
@compute(64)
fn sgScan(@localIndex i32 li, @groupId ivec3 gid, MutSlice<i32> out, MutSlice<i32> chk, MutSlice<i32> wg,
    @workgroup(64) MutSlice<i32> tot, @workgroup(64) MutSlice<i32> pos) {
    let i = int(gid.x) * 64 + int(li);
    let x = i32((i * 7 + 3) % 13 - 4);
    let sid = int(subgroupId());
    let lane = subgroupInvocationId();
    let incl = subgroupInclusiveAdd(x);
    let excl = subgroupExclusiveAdd(x);
    let sum = subgroupAdd(x);
    // the same sum through a butterfly of shuffles
    var b = x;
    var m = 1;
    while m < int(subgroupSize()) {
        b = b + subgroupShuffleXor(b, i32(m));
        m *= 2;
    }
    let mx = subgroupMax(x);
    let mn = subgroupMin(x);
    let np = subgroupBallotCount(x > 0);
    let ballot = subgroupBallot(x > 0);
    var bits = 0;
    for w in 0..4 {
        var v = ballot[w];
        while v != 0u32 {
            bits += int(v & 1u32);
            v = v >> 1u32;
        }
    }
    let first = subgroupBroadcastFirst(x);
    let lane0 = subgroupShuffle(x, 0);
    let bc = subgroupBroadcast(x, 0);
    let mine = (ballot[int(lane) / 32] >> u32(int(lane) % 32)) & 1u32;
    let orAll = subgroupOr(1u32 << u32(int(lane) % 32));
    var ok = b == sum && incl - excl == x && mx >= x && mn <= x && np == i32(bits) && first == lane0 && bc == lane0;
    ok = ok && (mine == 1u32) == (x > 0) && subgroupAll(x > -5) && !subgroupAny(x > 100) && (orAll & 1u32) == 1u32;
    ok = ok && subgroupXor(x) == subgroupXor(x) && (subgroupAnd(x | 16) & 16) == 16;
    chk[i] = ok ? 1 : 0;
    if subgroupElect() {
        tot[sid] = sum;
        pos[sid] = np;
    }
    workgroupBarrier();
    var before = 0;
    for s in 0..sid { before += int(tot[s]); }
    out[i] = i32(before) + excl;
    if li == 0 {
        var t = 0;
        var p = 0;
        for s in 0..int(numSubgroups()) {
            t += int(tot[s]);
            p += int(pos[s]);
        }
        wg[int(gid.x) * 2] = i32(t);
        wg[int(gid.x) * 2 + 1] = i32(p);
    }
}

// halfMix rounds each f16 operation as the CPU does: drivers may
// reassociate it into one rounding (ANV does) unless it is @precise.
@precise
fn halfMix(f16 h) : f16 { h * f16(1.5) + f16(0.25) - h.max(f16(1.0)) }

// smallTypes works with 8- and 16-bit integers and f16 in storage
// buffers and as values, and with packed int8 dot products.
@compute(16)
fn smallTypes(@globalId ivec3 id, Slice<u32> words, Slice<u8> bytes, Slice<i8> sbytes, Slice<f16> halves,
    MutSlice<i32> dots, MutSlice<f16> hout, MutSlice<i8> bout, MutSlice<u16> sh, MutSlice<f32> fo, MutSlice<u32> pk) {
    let i = int(id.x);
    if i >= N { return; }
    let w = words[i];
    let v = words[(i + 1) % N];
    dots[4 * i] = dot4I8Packed(w, v);
    dots[4 * i + 1] = i32(dot4U8Packed(w, v));
    dots[4 * i + 2] = dot4I8U8Packed(w, v);
    dots[4 * i + 3] = dot4I8PackedSat(w, v, 2147483000i32) - dot4I8PackedSat(w, v, -2147483000i32);
    for k in 0..4 {
        let a = bytes[4 * i + k];
        let s = sbytes[4 * i + k];
        bout[4 * i + k] = s * 3i8 + i8(k) - i8(a >> 6u8);
    }
    sh[2 * i] = u16(bytes[4 * i]) * 257u16 + u16(i);
    sh[2 * i + 1] = (u16(bytes[4 * i + 1]) << 4u16) ^ u16(sbytes[4 * i + 2] & 15i8);
    let h = halves[i];
    hout[i] = halfMix(h);
    fo[i] = h.toF32() * 2.0 + f32(i32(sbytes[4 * i + 3]));
    let p = packHalf2x16(vec2(h.toF32(), -0.5 * h.toF32()));
    pk[i] = p ^ packHalf2x16(unpackHalf2x16(p));
}

const N = 40;

fn byteOf(int j) : u8 { u8.wrap((j * 37 + 11) % 256) }

fn main() {
    let args = os.args();
    let which = args.len() > 1 ? args[1] : "scan";
    if which == "scan" {
        var out = List<i32>();
        var chk = List<i32>();
        var wg = List<i32>();
        var tot = List<i32>();
        var pos = List<i32>();
        for k in 0..192 {
            ref out.push(0);
            ref chk.push(0);
        }
        for k in 0..6 { ref wg.push(0); }
        for k in 0..64 {
            ref tot.push(0);
            ref pos.push(0);
        }
        var so = out.asMutSlice();
        var sc = chk.asMutSlice();
        var sw = wg.asMutSlice();
        var st = tot.asMutSlice();
        var sp = pos.asMutSlice();
        cpuDispatch(ivec3(3, 1, 1), ivec3(64, 1, 1), inv => sgScan(inv.localIndex, inv.groupId, so, sc, sw, st, sp), 16);
        print("binding 0:");
        for x in out { print("{x}"); }
        print("binding 1:");
        for x in chk { print("{x}"); }
        print("binding 2:");
        for x in wg { print("{x}"); }
        return;
    }
    // small: the inputs
    var bytes = List<u8>();
    var sbytes = List<i8>();
    var words = List<u32>();
    for j in 0..4 * N {
        ref bytes.push(byteOf(j));
        ref sbytes.push(core.bitcast<i8>(byteOf(j)));
    }
    for i in 0..N {
        ref words.push(u32(bytes[4 * i]) | (u32(bytes[4 * i + 1]) << 8) | (u32(bytes[4 * i + 2]) << 16) | (u32(bytes[4 * i + 3]) << 24));
    }
    var halves = List<f16>();
    for i in 0..N { ref halves.push(f16(f32(i % 23 - 11) * 0.37)); }
    if args.len() > 2 {
        // the same inputs as files, for vkcompute
        let dir = args[2];
        var wb = List<u8>();
        for w in words {
            for k in 0..4 { ref wb.push(u8.wrap(int(w >> u32(8 * k)) & 255)); }
        }
        fs.writeBytes("{dir}/words.bin", wb).expect("words.bin");
        fs.writeBytes("{dir}/bytes.bin", bytes).expect("bytes.bin");
        var hb = List<u8>();
        for h in halves {
            ref hb.push(u8.wrap(int(h.toBits()) & 255));
            ref hb.push(u8.wrap(int(h.toBits()) >> 8));
        }
        fs.writeBytes("{dir}/halves.bin", hb).expect("halves.bin");
    }
    var dots = List<i32>();
    for k in 0..4 * N { ref dots.push(0); }
    var hout = List<f16>();
    var fo = List<f32>();
    var pk = List<u32>();
    for k in 0..N {
        ref hout.push(f16(0.0));
        ref fo.push(0.0);
        ref pk.push(0u32);
    }
    var bout = List<i8>();
    for k in 0..4 * N { ref bout.push(0i8); }
    var sh = List<u16>();
    for k in 0..2 * N { ref sh.push(0u16); }
    let sw = words.asSlice();
    let sb = bytes.asSlice();
    let ss = sbytes.asSlice();
    let shv = halves.asSlice();
    var d = dots.asMutSlice();
    var ho = hout.asMutSlice();
    var bo = bout.asMutSlice();
    var so = sh.asMutSlice();
    var f = fo.asMutSlice();
    var p = pk.asMutSlice();
    cpuDispatch(ivec3(3, 1, 1), ivec3(16, 1, 1), inv => smallTypes(inv.globalId, sw, sb, ss, shv, d, ho, bo, so, f, p));
    print("binding 4:");
    for x in dots { print("{x}"); }
    print("binding 5:");
    for x in hout { print("{x.toF32()}"); }
    // vkcompute prints 8- and 16-bit buffers as their 32-bit words
    print("binding 6:");
    for i in 0..N {
        var w = 0;
        for k in 0..4 { w = w | ((int(core.bitcast<u8>(bout[4 * i + k]))) << (8 * k)); }
        print("{w}");
    }
    print("binding 7:");
    for i in 0..N { print("{int(sh[2 * i]) | (int(sh[2 * i + 1]) << 16)}"); }
    print("binding 8:");
    for x in fo { print("{x}"); }
    print("binding 9:");
    for x in pk { print("{x}"); }
}
