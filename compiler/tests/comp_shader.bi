// comp_shader: compiler/shader_test.go, against sbuild and mshader (the
// checker's shader outputs). spirv-val and glslangValidator check the
// outputs when they are on PATH, as in Go.

import tests.t;
import tests.be_help as h;
import tests.comp_help as ch;
import checker;
import mshader.sir;

// Shaders is a program's shader stages (the checker keeps them in
// c.shOuts; names index them).
struct Shaders {
    bool ok;
    checker.Checker c;
}

impl Shaders {
    fn get(view self, view str name) : int {
        var i = 0;
        while i < self.c.shOuts.len() {
            if self.c.shOuts[i].m.name == name { return i; }
            i += 1;
        }
        -1
    }
}

// compileShaders compiles a program and returns its shader stages.
fn compileShaders(ref t.T tt, view str src) : Shaders {
    let dir = h.tempDir(tt);
    let p = "{dir}/main.bi";
    h.writeFile(p, src);
    let res = ch.compileFile(p, "linux", ch.noLint());
    h.cleanup(dir);
    if res.hasErrors() {
        ref tt.errorf("compile errors:\n{res.diags()}");
        return Shaders { ok: false, c: res.c };
    }
    Shaders { ok: true, c: res.c }
}

fn program(view str name) : str {
    if name == "builtins" { return prog_builtins(); }
    if name == "subset" { return prog_subset(); }
    if name == "compute" { return prog_compute(); }
    if name == "precise" { return prog_precise(); }
    prog_instanced()
}

fn stageKeyword(int st) : str {
    if st == sir.VERTEX { return "vertex "; }
    if st == sir.FRAGMENT { return "fragment "; }
    "kernel void "
}

fn stageFlag(int st) : str {
    if st == sir.VERTEX { return "vert"; }
    if st == sir.FRAGMENT { return "frag"; }
    "comp"
}

// countByte is strings.Count of a one-byte string.
fn countByte(view str s, int c) : int {
    var n = 0;
    var i = 0;
    while i < s.len() {
        if int(s.byteAt(i)) == c { n += 1; }
        i += 1;
    }
    n
}

fn strOf(view List<u8> b) : str {
    var sb = StrBuf.new();
    for c in b { ref sb.writeByte(c); }
    sb.str()
}

fn TestShaderOutputsValidate(ref t.T tt) {
    let spirvVal = h.lookPath("spirv-val");
    let glslang = h.lookPath("glslangValidator");
    for name in ["builtins", "instanced", "subset", "compute", "precise"] {
        var st = t.newT("{tt.name}/{name}");
        validate(ref st, name, spirvVal, glslang);
        for e in st.errors { ref tt.errorf("{st.name}: {e}"); }
    }
}

fn validate(ref t.T tt, view str name, view str spirvVal, view str glslang) {
    let outs = compileShaders(ref tt, program(name));
    if !outs.ok { return; }
    if outs.c.shOuts.len() == 0 {
        ref tt.errorf("no shader stages");
        return;
    }
    let dir = h.tempDir(tt);
    for o in outs.c.shOuts {
        let m = o.m;
        if o.spirv.len() < 20 || o.spirv[0] != u8(3) || o.spirv[1] != u8(2) || o.spirv[2] != u8(35) || o.spirv[3] != u8(7) {
            ref tt.errorf("{m.name}: not a SPIR-V module");
        }
        // a stage a backend can't run has a stub there saying why
        let mslStub = o.msl.contains("#error ");
        let hlslStub = o.hlsl.contains("#error ");
        if !mslStub { checkMSL(ref tt, m, o.msl); }
        if !hlslStub && !o.hlsl.contains("{m.entryName()}(") { ref tt.errorf("{m.name}: HLSL has no entry point {m.entryName()}"); }
        let spv = "{dir}/{m.name}.spv";
        h.writeFile(spv, strOf(o.spirv));
        if spirvVal != "" {
            let r = h.runArgv([spirvVal, "--target-env", "vulkan1.1", spv]);
            if !r.ok || r.code != 0 { ref tt.errorf("{m.name}: spirv-val: exit {r.code}\n{r.out}{r.err}"); }
        }
        if o.spirvPlain.len() > 0 && spirvVal != "" {
            let plain = "{dir}/{m.name}.plain.spv";
            h.writeFile(plain, strOf(o.spirvPlain));
            let r = h.runArgv([spirvVal, "--target-env", "vulkan1.1", plain]);
            if !r.ok || r.code != 0 { ref tt.errorf("{m.name}: spirv-val (plain): exit {r.code}\n{r.out}{r.err}"); }
            if strOf(o.spirvPlain).contains("SPV_KHR_integer_dot_product") { ref tt.errorf("{m.name}: the plain SPIR-V uses SPV_KHR_integer_dot_product"); }
        }
        if glslang != "" && !hlslStub {
            let hl = "{dir}/{m.name}.hlsl";
            h.writeFile(hl, o.hlsl);
            let r = h.runArgv([glslang, "-D", "-V", "-S", stageFlag(m.stage), "-e", m.entryName(), "-o", "{dir}/{m.name}.hlsl.spv", hl]);
            if !r.ok || r.code != 0 { ref tt.errorf("{m.name}: glslangValidator (HLSL): exit {r.code}\n{r.out}{r.err}\n{o.hlsl}"); }
        }
    }
    h.cleanup(dir);
}

// checkMSL checks what can be checked without a Metal compiler: the entry
// point, its stage keyword and balanced brackets.
fn checkMSL(ref t.T tt, view sir.Module m, view str src) {
    let kw = stageKeyword(m.stage);
    if !src.contains("#include <metal_stdlib>") || !src.contains(kw) || !src.contains(" {m.entryName()}(") {
        ref tt.errorf("{m.name}: MSL lacks its {kw}entry point {m.entryName()}:\n{src}");
    }
    let List<int> opens = [123, 40, 91];
    let List<int> closes = [125, 41, 93];
    var i = 0;
    while i < 3 {
        if countByte(src, opens[i]) != countByte(src, closes[i]) { ref tt.errorf("{m.name}: MSL has unbalanced brackets ({opens[i]})"); }
        i += 1;
    }
}

fn sameBytes(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    var i = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    true
}

// The emitters are deterministic: the same source gives the same bytes.
fn TestShaderDeterministic(ref t.T tt) {
    let a = compileShaders(ref tt, prog_subset());
    let b = compileShaders(ref tt, prog_subset());
    if !a.ok || !b.ok { return; }
    for o in a.c.shOuts {
        let j = b.get(o.m.name);
        if j < 0 {
            ref tt.errorf("{o.m.name}: missing from the second compilation");
            continue;
        }
        let p = b.c.shOuts[j];
        if !sameBytes(o.spirv, p.spirv) || o.msl != p.msl || o.hlsl != p.hlsl { ref tt.errorf("{o.m.name}: two compilations differ"); }
    }
}

// Interfaces come from the types: vertex buffers and attributes from the
// vertex structs, bindings from the resource parameters.
fn TestShaderInterface(ref t.T tt) {
    let outs = compileShaders(ref tt, prog_instanced());
    if !outs.ok { return; }
    let vi = outs.get("instVs");
    if vi < 0 {
        ref tt.errorf("no instVs");
        return;
    }
    let vs = outs.c.shOuts[vi];
    if vs.bufStride.len() != 2 || vs.bufStride[0] != 8 || vs.bufInstance[0] || vs.bufStride[1] != 24 || !vs.bufInstance[1] {
        ref tt.errorf("vertex buffers {vs.bufStride} {vs.bufInstance}");
    }
    // location, buffer, offset, format
    let List<int> want = [0, 0, 0, sir.F_FLOAT + 1, 1, 1, 0, sir.F_FLOAT + 3, 2, 1, 16, sir.F_UNORM8X4, 3, 1, 20, sir.F_UINT];
    if vs.attrLocation.len() != 4 {
        ref tt.errorf("attrs {vs.attrLocation}");
        return;
    }
    var i = 0;
    while i < 4 {
        if vs.attrLocation[i] != want[4 * i] || vs.attrBuffer[i] != want[4 * i + 1] || vs.attrOffset[i] != want[4 * i + 2] || vs.attrFormat[i] != want[4 * i + 3] {
            ref tt.errorf("attr {i} = \{{vs.attrLocation[i]} {vs.attrBuffer[i]} {vs.attrOffset[i]} {vs.attrFormat[i]}\}, want \{{want[4 * i]} {want[4 * i + 1]} {want[4 * i + 2]} {want[4 * i + 3]}\}");
        }
        i += 1;
    }
    let sub = compileShaders(ref tt, prog_subset());
    if !sub.ok { return; }
    let si = sub.get("simulate");
    if si < 0 {
        ref tt.errorf("no simulate");
        return;
    }
    let m = sub.c.shOuts[si].m;
    var kinds = List<str>();
    i = 0;
    while i < m.pKind.len() {
        if m.pKind[i] != sir.P_BUILTIN {
            ref kinds.push("{sub.c.sh.vName[m.pVar[i]]}:{m.bKind[i]}:{m.bSet[i]}:{m.bBinding[i]}:{m.bMetal[i]}:{m.bHLSL[i]}:{m.bSize[i]}");
        }
        i += 1;
    }
    var got = "";
    for k in kinds {
        if got != "" { got = "{got} "; }
        got = "{got}{k}";
    }
    let w = "p:0:0:0:0:0:160 ps:3:0:1:1:0:32 weights:4:0:2:2:0:4 out:3:0:3:3:1:4";
    if got != w { ref tt.errorf("bindings {got}, want {w}"); }
    // storage images count with the textures (slot, Metal texture) and
    // take u registers with the read-write buffers; their size is the texel
    let gi = sub.get("grass");
    if gi < 0 {
        ref tt.errorf("no grass");
        return;
    }
    let gm = sub.c.shOuts[gi].m;
    var gk = "";
    i = 0;
    while i < gm.pKind.len() {
        if gm.pKind[i] != sir.P_BUILTIN {
            if gk != "" { gk = "{gk} "; }
            gk = "{gk}{sub.c.sh.vName[gm.pVar[i]]}:{gm.bKind[i]}:{gm.bSlot[i]}:{gm.bBinding[i]}:{gm.bMetal[i]}:{gm.bHLSL[i]}:{gm.bSize[i]}";
        }
        i += 1;
    }
    let gw = "counter:5:0:0:0:0:2 height:1:1:1:1:0:0 depth:5:2:2:2:1:1 slots:3:0:3:0:2:4 outImg:5:3:4:3:3:0 tally:3:1:5:1:4:4";
    if gk != gw { ref tt.errorf("storage image bindings {gk}, want {gw}"); }
    let fi = sub.get("quadFs");
    if fi < 0 {
        ref tt.errorf("no quadFs");
        return;
    }
    let fm = sub.c.shOuts[fi].m;
    if fm.bSet[1] != 1 || fm.bKind[1] != sir.BIND_TEXTURE { ref tt.errorf("fragment texture binding set {fm.bSet[1]} kind {fm.bKind[1]}"); }
}

// spvWords is a SPIR-V module's words.
fn spvWords(view List<u8> b) : List<int> {
    var w = List<int>();
    var i = 0;
    while i + 3 < b.len() {
        ref w.push(int(b[i]) | (int(b[i + 1]) << 8) | (int(b[i + 2]) << 16) | (int(b[i + 3]) << 24));
        i += 4;
    }
    w
}

// floatMath counts a SPIR-V module's float arithmetic results (FAdd, FSub,
// FMul, FDiv) and how many of them are decorated NoContraction, and its
// OpBitcasts: [arith, noContraction, bitcasts].
fn floatMath(view List<u8> spv) : List<int> {
    let w = spvWords(spv);
    var noc = List<int>();
    var res = List<int>();
    var casts = 0;
    var i = 5;
    while i < w.len() {
        let n = w[i] >> 16;
        let op = w[i] & 65535;
        if n == 0 { break; }
        if op == 71 && n >= 3 && w[i + 2] == 42 { ref noc.push(w[i + 1]); }
        if op == 129 || op == 131 || op == 133 || op == 136 { ref res.push(w[i + 2]); }
        if op == 124 { casts += 1; }
        i += n;
    }
    var hit = 0;
    for r in res {
        if noc.contains(r) { hit += 1; }
    }
    [res.len(), hit, casts]
}

// @precise (issue 696): its float arithmetic is NoContraction in SPIR-V,
// precise temporaries in HLSL, contraction off in MSL; a @precise helper
// is precise in a plain stage, a @precise stage makes its helpers precise;
// core.bitcast is OpBitcast, asuint/asint/asfloat and as_type.
fn TestShaderPrecise(ref t.T tt) {
    let outs = compileShaders(ref tt, prog_precise());
    if !outs.ok { return; }
    let List<str> names = ["keys", "dist", "plain"];
    for name in names {
        let i = outs.get(name);
        if i < 0 {
            ref tt.errorf("no stage {name}");
            continue;
        }
        let o = outs.c.shOuts[i];
        let f = floatMath(o.spirv);
        if name == "keys" {
            // madBits (precise): a multiply and an add; keys' own scale is not
            if f[0] != 3 || f[1] != 2 { ref tt.errorf("keys: {f[1]} of {f[0]} float results NoContraction, want 2 of 3"); }
            if !o.hlsl.contains("precise float") || !o.hlsl.contains("asuint(") { ref tt.errorf("keys HLSL:\n{o.hlsl}"); }
            if !o.msl.contains("#pragma clang fp contract(off)") || !o.msl.contains("as_type<uint>") { ref tt.errorf("keys MSL:\n{o.msl}"); }
        } else if name == "dist" {
            // a @precise stage: its own arithmetic and its helper's
            if f[0] == 0 || f[1] != f[0] { ref tt.errorf("dist: {f[1]} of {f[0]} float results NoContraction, want all"); }
            if f[2] < 3 { ref tt.errorf("dist: {f[2]} OpBitcasts, want 3 or more"); }
            if !o.hlsl.contains("asfloat(") || !o.hlsl.contains("asint(") { ref tt.errorf("dist HLSL:\n{o.hlsl}"); }
            if countByte(o.msl, 35) < 3 { ref tt.errorf("dist MSL: want the pragma in both functions:\n{o.msl}"); }
        } else {
            if f[0] == 0 || f[1] != 0 { ref tt.errorf("plain: {f[1]} of {f[0]} float results NoContraction, want none"); }
            if o.hlsl.contains("precise") || o.msl.contains("#pragma clang fp") { ref tt.errorf("plain: precise output in a plain stage"); }
        }
    }
}

// Go's Config.Precompile is a callback run for each stage after it
// compiles (a function value, which Bismuth has not); the port runs
// shaderbin.precompile from c.shBinModes instead, which tests/tooltests
// covers.
fn TestShaderPrecompileHook(ref t.T tt) {
    ref tt.skip("Config.Precompile is a Go callback; the port's shaderbin.precompile path is tested in tooltests");
}

// builtins
fn prog_builtins() : str {
    "import std.gfx;
fn main() \{
    let all = [core.shader(gfx.colorVs), core.shader(gfx.colorFs), core.shader(gfx.spriteVs),
               core.shader(gfx.spriteFs), core.shader(gfx.uiVs), core.shader(gfx.uiFs), core.shader(gfx.mipVs),
               core.shader(gfx.mipFs)];
\}"
}

// subset
fn prog_subset() : str {
    "
struct Particle \{ vec4 pos; vec4 vel; \}
struct Params \{
    f32 dt;
    i32 count;
    @align(16) vec4 gravity;
    mat4 xf;
    [4]vec4 colors;
\}
const STEPS = 4;
enum Mode \{ Plain, Wavy \}
fn wave(f32 x, i32 n) : f32 \{
    var s = 0.0;
    for k in 0..n \{
        if k > 10 \{ break; \}
        if k % 2 == 1 \{ continue; \}
        s += sin((x * f32(k)).rad);
    \}
    s
\}
fn pick(bool c, f32 a, f32 b) : f32 \{ c ? a : b \}
fn rowSum(mat4 m, int row) : f32 \{
    var s = 0.0;
    for c in 0..4 \{ s += m.m[c * 4 + row]; \}
    s
\}
fn modeOf(i32 i) : Mode \{ i > 2 ? Mode.Wavy : Mode.Plain \}
@compute(64)
fn simulate(@globalId ivec3 id, @localIndex i32 li, @uniform view Params p, MutSlice<Particle> ps, view Slice<f32> weights, MutSlice<f32> out) \{
    let i = int(id.x);
    if i >= int(p.count) \{ return; \}
    var q = ps[i];
    q.vel = q.vel + p.gravity * p.dt;
    q.pos += q.vel * p.dt;
    if q.pos.y < 0.0 && wave(q.pos.x, STEPS) > -2.0 \{
        q.pos.y = -q.pos.y;
        q.vel.y *= -0.5;
    \}
    ps[i] = q;
    ps[i].vel.w = 1.0;
    var acc = 0.0;
    var j = 0;
    while j < 3 && pick(j == 1, 2.0, 1.0) > 0.0 \{
        acc += weights[j] * pick(j == 1, 2.0, 1.0);
        j += 1;
    \}
    let m = p.xf.transposed();
    let arr = [1.0, 2.0, 3.0];
    var t = 0.0;
    for x in arr \{ t += x; \}
    for n, x in arr \{ t += x * f32(n); \}
    let w = if modeOf(i32(i)) == Mode.Wavy \{ wave(1.0, 2) \} else \{ 0.5 \};
    let bits = (u32(i) << 2) ^ 0xFFu32 | u32(li) >> 1;
    out[i] = acc + rowSum(m, int(i % 4)) + t + p.colors[2].z + (i > 3 ? wave(1.0, 2) : 0.5) + w + f32(bits & 3);
\}
fn bump(StorageImage2D<u32> c, ivec2 at) : u32 \{ c.atomicAdd(at, 1u32) \}
@compute(8, 8)
fn grass(@globalId ivec3 id, StorageImage2D<u32> counter, Texture2D height, StorageImage2D<f32> depth, MutSlice<u32> slots, StorageImage2D<vec4> outImg, MutSlice<i32> tally) \{
    let size = outImg.size();
    if id.x >= size.x || id.y >= size.y \{ return; \}
    let slot = bump(counter, ivec2(0, 0));
    if slot >= counter.load(ivec2(1, 0)) \{ return; \}
    let h = height.load(id.xy).x + depth.load(id.xy);
    depth.store(id.xy, h * 0.5);
    outImg.store(id.xy, vec4(h, f32(slot), 0.0, 1.0));
    slots[int(slot)] = u32(id.x);
    let before = slots.atomicAdd(0, 1u32);
    tally.atomicAdd(1, -1i32);
    if before > 3u32 && counter.atomicAdd(ivec2(1, 1), 2u32) > 0u32 \{ counter.store(ivec2(2, 0), before); \}
\}
struct VOut \{ @position vec4 pos; vec2 uv; @flat i32 id; ivec2 cell; \}
@vertex
fn quadVs(@vertexIndex i32 vid, @instanceIndex i32 inst, DepthTexture2D sm, SamplerCmp sc, TextureCube sky, Texture2DArray arr, Sampler ss) : VOut \{
    let x = f32(vid & 1);
    let y = f32((vid >> 1) & 1);
    let lift = sky.sample(ss, vec3(x, y, 1.0)).x + arr.sample(ss, vec2(x, y), inst).y;
    VOut \{ pos: vec4(x * 2.0 - 1.0, y * 2.0 - 1.0 + lift, sm.sampleCompare(sc, vec2(x, y), 0.5), 1.0), uv: vec2(x, y), id: inst, cell: ivec2(vid, inst) \}
\}
struct Targets \{ vec4 color; vec4 extra; @depth f32 depth; \}
fn shade(Texture2D t, Sampler s, vec2 uv) : vec4 \{ t.sample(s, uv) * 0.5 \}
fn lit(DepthTexture2D sm, SamplerCmp sc, vec2 uv) : f32 \{ sm.sampleCompare(sc, uv, 0.5) + sm.sampleCompareLevelZero(sc, uv, 0.25) \}
fn layered(Texture2DArray a, Sampler s, vec2 uv, i32 k) : vec4 \{ a.sample(s, uv, k) + a.sampleLevel(s, uv, k + 1, 0.5) + a.load(ivec2(0, 0), 2) \}
fn envLight(TextureCube env, Sampler s, vec3 dir) : vec4 \{ env.sample(s, dir) + env.sampleLevel(s, dir, 1.0) \}
@fragment
fn quadFs(VOut i, Texture2D tex, Sampler smp, @frontFacing bool front, DepthTexture2D shadow, SamplerCmp cmp, TextureCube env, Texture2DArray layers) : Targets \{
    let c = shade(tex, smp, i.uv);
    if c.w < 0.1 \{ discard(); \}
    let size = tex.size();
    let texel = tex.load(ivec2(0, 0));
    var col = vec4(c.xyz.saturate(), 1.0) + envLight(env, smp, vec3(i.uv, 1.0)) * f32(env.size().x) + layered(layers, smp, i.uv, i.id) * f32(layers.size().z);
    if !front \{ col = col.zyxw; \}
    if i.id == 3 && vec2(1.0, 2.0) == i.uv \{ col = texel; \}
    let r = vec3(1.0, 0.0, 0.0).reflect(vec3(0.0, 1.0, 0.0)).cross(vec3(0.0, 0.0, 1.0));
    let m = mat4.rotateZ(90.deg) * mat4.perspective(60.deg, 1.5, 0.1, 100.0);
    Targets \{ color: col + m * vec4(r, 0.0), extra: vec4(f32(size.x), fract(i.uv.x * 4.0), mix(0.0, 1.0, 0.25), smoothstep(0.0, 1.0, i.uv.y) + ddx(i.uv.x) + ddy(i.uv).y + fwidth(i.pos.xyz).z + lit(shadow, cmp, i.uv) + shadow.load(ivec2(0, 0)) + f32(shadow.size().x)), depth: i.pos.z + exp(0.5) + ln(2.0) + atan(1.0).radians \}
\}
fn main() \{\}"
}

// instanced
fn prog_instanced() : str {
    "
struct Corner \{ vec2 pos; \}
struct Inst \{ vec4 rect; Rgba8 color; u32 flags; \}
struct Out \{ @position vec4 pos; vec4 color; @flat u32 flags; \}
@vertex
fn instVs(Corner c, @instance Inst i) : Out \{
    Out \{ pos: vec4(i.rect.xy + c.pos * i.rect.zw, 0.0, 1.0), color: i.color.toVec4(), flags: i.flags \}
\}
@fragment
fn instFs(Out o) : vec4 \{ (o.flags & 1u32) != 0u32 ? o.color : vec4(o.color.xyz, 1.0) \}
fn main() \{\}"
}

// prog_compute: workgroup memory and barriers (HLSL and MSL too), subgroup
// operations, 8- and 16-bit types, f16, packed dot products (plain SPIR-V
// too) and cooperative matrices.
fn prog_compute() : str {
    "struct P \{ i32 n; u32 pad0; u32 pad1; u32 pad2; \}
struct Pair \{ f16 h; u8 a; i8 b; \}
type HA = CoopMatA<f16, [16][16]f16>;
type HB = CoopMatB<f16, [16][16]f16>;
type Acc = CoopMatAcc<f32, [16][16]f32>;
type IA = CoopMatA<i8, [16][16]i8>;
type IB = CoopMatB<u8, [16][16]u8>;
type IAcc = CoopMatAcc<i32, [16][16]i32>;
fn tileSum(MutSlice<f32> t, i32 i) : f32 \{ t[int(i)] + t[int(i) + 1] \}
@compute(64)
fn shared(@localIndex i32 li, @uniform P p, Slice<f32> xs, MutSlice<f32> out, @workgroup(64) MutSlice<f32> t, @workgroup(4) MutSlice<u32> c, @workgroup(8) MutSlice<vec4> v) \{
    t[int(li)] = int(li) < int(p.n) ? xs[int(li)] : 0.0;
    if li == 0 \{ c[0] = 0u32; v[0] = vec4(1.0); \}
    workgroupBarrier();
    let k = c.atomicAdd(0, 1u32);
    storageBarrier();
    workgroupMemoryBarrier();
    storageMemoryBarrier();
    if li < 63 \{ out[int(li)] = tileSum(t, li) + f32(k) + v[0].x; \}
\}
@compute(64, subgroupSize: 32)
fn waves(@localIndex i32 li, Slice<u32> w, MutSlice<i32> out, MutSlice<f32> fo, MutSlice<u32> bo) \{
    let x = li * 3 - 7;
    let f = f32(li) * 0.5;
    var r = subgroupAdd(x) + subgroupMin(x) + subgroupMax(x) + subgroupInclusiveAdd(x) + subgroupExclusiveAdd(x);
    r = r + subgroupBroadcast(x, 3) + subgroupBroadcast(x, li & 1) + subgroupBroadcastFirst(x) + subgroupShuffle(x, li ^ 5) + subgroupShuffleXor(x, 2);
    r = r + subgroupBallotCount(x > 0) + subgroupSize() + subgroupInvocationId() + subgroupId() + numSubgroups();
    r = r + (subgroupAll(x > -100) ? 1 : 0) + (subgroupAny(x > 100) ? 1 : 0) + (subgroupElect() ? 1 : 0);
    r = r + subgroupAnd(x) + subgroupOr(x) + subgroupXor(x);
    let bal = subgroupBallot(x > 0);
    out[int(li)] = r + i32(bal[0] & 255u32);
    fo[int(li)] = subgroupAdd(f) + subgroupMax(vec2(f, -f)).y;
    bo[int(li)] = dot4U8Packed(w[int(li)], w[0]) + dot4U8PackedSat(w[1], w[2], 7u32);
\}
@compute(16)
fn narrow(@globalId ivec3 id, Slice<u8> a, Slice<i8> b, Slice<u16> c, Slice<i16> d, Slice<f16> e, Slice<Pair> pairs, MutSlice<i32> out, MutSlice<f16> ho, MutSlice<u8> bo, MutSlice<Pair> po, Slice<u32> w) \{
    let i = int(id.x);
    let s = a[i] + u8(2) - (a[i] >> 1u8);
    let t = b[i] * -2i8;
    let q = u16(s) * c[i] + u16(t & 3i8);
    let r = i16(t) - d[i];
    let h = e[i] * f16(0.5) + f16(f32(r)) - pairs[i].h.abs() + f16.fromBits(c[i]);
    out[i] = i32(q) + i32(r) + i32(pairs[i].a) + i32(pairs[i].b) + i32(h.toF32()) + i32(h.toBits()) + dot4I8Packed(w[i], w[i + 1]) + dot4I8U8Packed(w[i], w[0]) + dot4I8PackedSat(w[i], w[0], 5i32);
    ho[i] = h.max(e[0]).min(f16(4.0));
    bo[i] = s ^ u8(i);
    po[i] = Pair \{ h: -h, a: s, b: t \};
    let p = packHalf2x16(vec2(h.toF32(), 1.0));
    out[i + 16] = i32(p) + i32(unpackHalf2x16(p).y);
\}
@compute(8)
fn dots(@globalId ivec3 id, Slice<u32> w, MutSlice<i32> out, MutSlice<u32> uo) \{
    let i = int(id.x);
    out[i] = dot4I8Packed(w[i], w[i + 1]) + dot4I8U8Packed(w[i], w[0]) + dot4I8PackedSat(w[i], w[0], 5i32) + dot4I8U8PackedSat(w[1], w[i], -5i32);
    uo[i] = dot4U8Packed(w[i], w[2]) + dot4U8PackedSat(w[i], w[3], 4000000000u32) + packHalf2x16(unpackHalf2x16(w[i]) * 0.5);
\}
@compute(32, subgroupSize: 32)
fn tiles(@localIndex i32 li, Slice<f16> a, Slice<f16> b, MutSlice<f32> c, Slice<i8> ia, Slice<u8> ib, MutSlice<i32> ic, @workgroup(256) MutSlice<f16> tile, MutSlice<f16> hc) \{
    tile[int(li)] = a[int(li)];
    workgroupBarrier();
    var acc = Acc.fill(1.0);
    acc = acc.mulAdd(HA.load(tile, 0, 16, CoopLayout.RowMajor), HB.load(b, 0, 16, CoopLayout.ColMajor));
    acc = (acc + Acc.zero()) * acc - acc.scale(0.5);
    for e in 0..acc.len() \{ acc = acc.with(e, acc.get(e) * 2.0); \}
    acc.store(c, 0, 16, CoopLayout.RowMajor);
    let ha = CoopMatAcc<f16, [16][16]f16>.convert(acc);
    ha.store(hc, 0, 16, CoopLayout.ColMajor);
    let ii = IAcc.zero().mulAdd(IA.load(ia, 0, 16, CoopLayout.RowMajor), IB.load(ib, 0, 16, CoopLayout.RowMajor));
    ii.store(ic, 0, 16, CoopLayout.RowMajor);
\}
fn main() \{\}"
}

// prog_precise: @precise helpers and stages, and core.bitcast.
fn prog_precise() : str {
    "struct P \{ i32 n; f32 k; u32 pad0; u32 pad1; \}
@precise
fn madBits(vec4 v) : u32 \{ core.bitcast<u32>(v.x * v.y + v.z) \}
fn sq(f32 d) : f32 \{ d * d \}
@compute(64)
fn keys(@globalId ivec3 id, @uniform P p, Slice<vec4> xs, MutSlice<u32> out, MutSlice<f32> fo) \{
    let i = int(id.x);
    if i < int(p.n) \{
        out[i] = madBits(xs[i]);
        fo[i] = xs[i].w * p.k;
    \}
\}
@compute(64)
@precise
fn dist(@globalId ivec3 id, Slice<vec4> xs, MutSlice<f32> out, MutSlice<i32> io) \{
    let i = int(id.x);
    let v = xs[i];
    let d = (v.x * v.y + v.z * v.w + v.x) - v.y / 3.0;
    out[i] = core.bitcast<f32>(core.bitcast<u32>(sq(d)) ^ 2147483648u32);
    io[i] = core.bitcast<i32>(d);
\}
@compute(64)
fn plain(@globalId ivec3 id, Slice<vec4> xs, MutSlice<f32> out) \{
    let v = xs[int(id.x)];
    out[int(id.x)] = v.x * v.y + v.z;
\}
fn main() \{\}"
}
