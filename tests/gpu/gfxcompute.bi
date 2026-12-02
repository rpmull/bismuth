// Compute features through std.gfx on a headless device, for
// tests/rt_gpu.bi: what computeFeatures() reports, and pipelines with
// workgroup memory and barriers, subgroup operations, a requested
// subgroup size, 8- and 16-bit types with packed dot products and
// cooperative matrices, each checked against the same stage run on the
// CPU (cpuDispatch), or refused with a clear error where the device lacks
// what it needs. Each check prints "ok <what>" or "FAIL <what>"; "skip:
// <why>" when no backend opens.
import std.gfx;

struct Count { u32 n; u32 pad0; u32 pad1; u32 pad2; }

// sums: each workgroup's sum through workgroup memory (part) and through
// subgroup sums (part holds one per subgroup).
@compute(64)
fn wgSum(@localIndex i32 li, @groupId ivec3 gid, @uniform Count c, Slice<i32> xs, MutSlice<i32> sums,
         @workgroup(64) MutSlice<i32> part) {
    let i = int(gid.x) * 64 + int(li);
    part[int(li)] = i < int(c.n) ? xs[i] : 0;
    workgroupBarrier();
    var s = 32;
    while s > 0 {
        if int(li) < s { part[int(li)] = part[int(li)] + part[int(li) + s]; }
        workgroupBarrier();
        s = s / 2;
    }
    if li == 0 { sums[int(gid.x)] = part[0]; }
}

@compute(64)
fn sgSum(@localIndex i32 li, @groupId ivec3 gid, @uniform Count c, Slice<i32> xs, MutSlice<i32> sums,
         @workgroup(64) MutSlice<i32> part) {
    let i = int(gid.x) * 64 + int(li);
    let s = subgroupAdd(i < int(c.n) ? xs[i] : 0);
    if subgroupElect() { part[int(subgroupId())] = s; }
    workgroupBarrier();
    if li == 0 {
        var t = 0;
        for k in 0..int(numSubgroups()) { t += int(part[k]); }
        sums[int(gid.x)] = i32(t);
    }
}

// sg32 asks for subgroups of 32 and writes the size it got.
@compute(64, subgroupSize: 32)
fn sg32(@localIndex i32 li, MutSlice<i32> out) {
    let n = subgroupSize();
    if li == 0 { out[0] = n; }
}

// dots: packed int8 dot products of 8-bit storage, and f16 arithmetic.
@compute(64)
fn dots(@globalId ivec3 id, Slice<u32> a, Slice<i8> b, Slice<f16> h, MutSlice<i32> out, MutSlice<f16> hout) {
    let i = int(id.x);
    if i >= 64 { return; }
    let w = u32(i32(b[4 * i]) & 255);
    out[i] = dot4I8Packed(a[i], a[63 - i]) + dot4I8U8Packed(a[i], w | (w << 8)) + i32(b[4 * i + 1]);
    hout[i] = h[i] * h[63 - i] + f16(0.5);
}

// big has 64 KB of workgroup memory: more than many devices give.
@compute(64)
fn big(@localIndex i32 li, MutSlice<f32> out, @workgroup(16384) MutSlice<f32> tile) {
    tile[int(li) * 256] = f32(li);
    workgroupBarrier();
    if li == 0 { out[0] = tile[63 * 256]; }
}

type HalfA = CoopMatA<f16, [16][16]f16>;
type HalfB = CoopMatB<f16, [16][16]f16>;
type FloatAcc = CoopMatAcc<f32, [16][16]f32>;

// coop multiplies two 16x16 f16 matrices into f32.
@compute(32, subgroupSize: 32)
fn coop(Slice<f16> a, Slice<f16> b, MutSlice<f32> c) {
    let acc = FloatAcc.zero().mulAdd(HalfA.load(a, 0, 16, CoopLayout.RowMajor), HalfB.load(b, 0, 16, CoopLayout.RowMajor));
    acc.store(c, 0, 16, CoopLayout.RowMajor);
}

fn check(bool ok, str what) { print(ok ? "ok {what}" : "FAIL {what}"); }

fn i32At(view List<u8> b, int i) : i32 {
    i32.wrap(int(b[4 * i]) | (int(b[4 * i + 1]) << 8) | (int(b[4 * i + 2]) << 16) | (int(b[4 * i + 3]) << 24))
}

fn f32At(view List<u8> b, int i) : f32 { core.bitcast<f32>(u32.wrap(int(i32At(b, i)) & 4294967295)) }

fn f16At(view List<u8> b, int i) : f16 { f16.fromBits(u16(int(b[2 * i]) | (int(b[2 * i + 1]) << 8))) }

// run dispatches pip over groups workgroups with the storage buffers and
// count, and reads back out.
fn run(gfx.Device dev, gfx.Pipeline pip, view List<gfx.Buffer> storage, int groups, int n, gfx.Buffer out) : List<u8> {
    let bind = dev.bindings({ storage: storage.clone() }).expect("bindings");
    dev.beginCompute();
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, Count { n: u32(n), pad0: 0, pad1: 0, pad2: 0 });
    ref enc.dispatch(groups);
    dev.endPass();
    dev.commit();
    dev.readBuffer(out).expect("readBuffer")
}

fn refused(gfx.Pipeline ! gfx.GfxError r, str what, str needs) : bool {
    match r {
        Ok(p) => { print("  {what}: made, want an error"); false },
        Err(e) => {
            let msg = "{e}";
            print("  {what}: {msg}");
            msg.contains(needs)
        },
    }
}

fn main() {
    var dev = match gfx.headless({}) {
        Ok(d) => d,
        Err(e) => {
            print("skip: {e}");
            return;
        },
    };
    let f = dev.computeFeatures();
    eprint("{dev.adapter()}: {f}");
    check(f.maxWorkgroupBytes >= 16384 && f.maxWorkgroupInvocations >= 256, "computeFeatures: workgroup limits");

    // workgroup memory and barriers
    let n = 1000;
    let groups = (n + 63) / 64;
    var xs = List<i32>();
    for i in 0..n { ref xs.push(i32((i * 13) % 29 - 14)); }
    var want = List<i32>();
    for g in 0..groups { ref want.push(0); }
    var part = List<i32>();
    for k in 0..64 { ref part.push(0); }
    let sx = xs.asSlice();
    var sw = want.asMutSlice();
    var sp = part.asMutSlice();
    cpuDispatch(ivec3(i32(groups), 1, 1), ivec3(64, 1, 1), inv => wgSum(inv.localIndex, inv.groupId, Count { n: u32(n), pad0: 0, pad1: 0, pad2: 0 }, sx, sw, sp));
    let xb = dev.buffer({ usage: .Storage, data: gfx.bytes(xs) }).expect("storage buffer");
    let sb = dev.buffer({ usage: .Storage, size: groups * 4 }).expect("storage buffer");
    let wp = dev.computePipeline({ compute: core.shader(wgSum) }).expect("workgroup pipeline");
    let got = run(dev, wp, [xb, sb], groups, n, sb);
    var ok = true;
    for g in 0..groups { if i32At(got, g) != want[g] { ok = false; } }
    check(ok, "a workgroup reduction through workgroup memory matches the CPU's");

    // subgroups
    let sp2 = dev.computePipeline({ compute: core.shader(sgSum) });
    if f.subgroupArithmetic && f.subgroupBallot {
        let got2 = run(dev, sp2.expect("subgroup pipeline"), [xb, sb], groups, n, sb);
        ok = true;
        for g in 0..groups { if i32At(got2, g) != want[g] { ok = false; } }
        check(ok, "subgroup sums ({f.subgroupSize} lanes) match the workgroup's");
    } else {
        check(refused(sp2, "sgSum", "subgroup"), "a subgroup stage is refused where the device has no subgroup operations");
    }

    // a requested subgroup size
    let p32 = dev.computePipeline({ compute: core.shader(sg32) });
    if f.subgroupSize == 32 || (f.subgroupSizeControl && f.minSubgroupSize <= 32 && f.maxSubgroupSize >= 32) {
        let ob = dev.buffer({ usage: .Storage, size: 4 }).expect("storage buffer");
        let got3 = run(dev, p32.expect("subgroupSize: 32 pipeline"), [ob], 1, 0, ob);
        check(i32At(got3, 0) == 32, "@compute(64, subgroupSize: 32) runs subgroups of 32 (got {i32At(got3, 0)})");
    } else {
        check(refused(p32, "sg32", "subgroups of 32"), "subgroupSize: 32 is refused where the device can't give it");
    }

    // 8-bit storage, f16 and dot products
    var a = List<u32>();
    var b = List<i8>();
    var hs = List<f16>();
    for i in 0..64 {
        ref a.push(u32.wrap(i * 2654435761));
        ref hs.push(f16(f32(i % 9) * 0.75 - 3.0));
    }
    for i in 0..256 { ref b.push(i8.wrap(i * 77)); }
    var dw = List<i32>();
    var hw = List<f16>();
    for i in 0..64 {
        ref dw.push(0);
        ref hw.push(f16(0.0));
    }
    let sa = a.asSlice();
    let sbb = b.asSlice();
    let sh = hs.asSlice();
    var sdw = dw.asMutSlice();
    var shw = hw.asMutSlice();
    cpuDispatch(ivec3(1, 1, 1), ivec3(64, 1, 1), inv => dots(inv.globalId, sa, sbb, sh, sdw, shw));
    let dp = dev.computePipeline({ compute: core.shader(dots) });
    if f.int8 && f.storage8 && f.float16 && f.storage16 {
        let ab = dev.buffer({ usage: .Storage, data: gfx.bytes(a) }).expect("storage buffer");
        let bb = dev.buffer({ usage: .Storage, data: gfx.bytes(b) }).expect("storage buffer");
        let hb = dev.buffer({ usage: .Storage, data: gfx.bytes(hs) }).expect("storage buffer");
        let ob = dev.buffer({ usage: .Storage, size: 256 }).expect("storage buffer");
        let hob = dev.buffer({ usage: .Storage, size: 128 }).expect("storage buffer");
        let got4 = run(dev, dp.expect("dot pipeline"), [ab, bb, hb, ob, hob], 1, 0, ob);
        let goth = dev.readBuffer(hob).expect("readBuffer");
        ok = true;
        for i in 0..64 {
            if i32At(got4, i) != dw[i] || f16At(goth, i).toBits() != hw[i].toBits() { ok = false; }
        }
        let how = f.intDot ? "dot product instructions" : "plain integer code";
        check(ok, "packed int8 dot products ({how}), 8-bit storage and f16 match the CPU's");
    } else {
        check(refused(dp, "dots", "lacks"), "8-bit or f16 stages are refused where the device lacks them");
    }

    // more workgroup memory than the device gives
    let bp = dev.computePipeline({ compute: core.shader(big) });
    if f.maxWorkgroupBytes >= 65536 {
        check(bp.isOk(), "64 KB of workgroup memory where the device gives {f.maxWorkgroupBytes}");
    } else {
        check(refused(bp, "big", "65536 bytes of workgroup memory"), "64 KB of workgroup memory is refused where the device gives {f.maxWorkgroupBytes}");
    }

    // cooperative matrices
    var ca = List<f16>();
    var cb = List<f16>();
    for i in 0..256 {
        ref ca.push(f16(f32(i % 7) - 3.0));
        ref cb.push(f16(f32(i % 5) * 0.5));
    }
    let cp = dev.computePipeline({ compute: core.shader(coop) });
    let shape = ShaderCoopShape { m: 16, n: 16, k: 16, a: ShaderScalar.F16, b: ShaderScalar.F16, c: ShaderScalar.F32 };
    if f.runs(shape) && (f.subgroupSize == 32 || f.subgroupSizeControl) {
        let ab = dev.buffer({ usage: .Storage, data: gfx.bytes(ca) }).expect("storage buffer");
        let bb = dev.buffer({ usage: .Storage, data: gfx.bytes(cb) }).expect("storage buffer");
        let ob = dev.buffer({ usage: .Storage, size: 1024 }).expect("storage buffer");
        let got5 = run(dev, cp.expect("cooperative matrix pipeline"), [ab, bb, ob], 1, 0, ob);
        ok = true;
        for r in 0..16 {
            for c in 0..16 {
                var s = 0.0;
                for k in 0..16 { s += ca[r * 16 + k].toF32() * cb[k * 16 + c].toF32(); }
                // RADV's results differ from the exact sums in the last bits
                if ok && (f32At(got5, r * 16 + c) - s).abs() > 1e-5 * (1.0 + s.abs()) {
                    print("  c[{r}][{c}] = {f32At(got5, r * 16 + c)}, want {s}");
                    ok = false;
                }
            }
        }
        check(ok, "a 16x16x16 f16 cooperative matrix multiply matches the CPU's");
    } else {
        check(refused(cp, "coop", "cooperative matri"), "a cooperative matrix stage is refused where the device has none of that shape");
    }
    dev.close();
}
