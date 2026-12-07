# Shaders in Bismuth

Status: implemented (issue #17). Shader stages are Bismuth functions that bic
checks against a subset of the language and compiles to SPIR-V (Vulkan),
MSL (Metal) and HLSL (Direct3D 11 and 12) with no external toolchain. The
same functions stay ordinary functions: CPU code calls them, and `bic run
--interp` runs them in the IR interpreter. This is stage 3 of
[graphics.md §3](graphics.md#3-shaders).

```bismuth
import std.gfx;

struct Vertex { vec2 pos; vec2 uv; Rgba8 color; }          // a vertex buffer: one attribute per field
struct Varyings { @position vec4 pos; vec2 uv; vec4 color; } // the vertex stage's result
struct Globals { mat4 proj; }                              // a uniform block

@vertex
fn spriteVs(Vertex v, @uniform Globals g) : Varyings {
    Varyings { pos: g.proj * vec4(v.pos, 0.0, 1.0), uv: v.uv, color: v.color.toVec4() }
}

@fragment
fn spriteFs(Varyings i, Texture2D tex, Sampler smp) : vec4 {
    tex.sample(smp, i.uv) * i.color
}

let vs = core.shader(spriteVs);   // ShaderCode: SPIR-V, MSL, HLSL and the interface, built at compile time
```

## 1. Stages and their interfaces

A function becomes a shader stage with one attribute:

| Attribute | Stage | Result |
|---|---|---|
| `@vertex` | vertex | a struct with one `@position vec4` field (clip space) and the varyings |
| `@fragment` | fragment | a `vec4` color (target 0), or a struct of `vec4` colors (targets in field order) and an optional `@depth f32` |
| `@compute(x, y, z)` | compute, workgroup size x × y × z (missing sizes are 1; at most 1024 invocations), and `subgroupSize: n` for subgroups of n invocations (§2, Compute) | nothing: results go to storage buffers |

A stage must be a free, non-generic function. Its parameters say where each
input comes from, by type and attribute; there is no separate binding
declaration and no reflection step:

| Parameter | Meaning |
|---|---|
| a struct (vertex stage) | a vertex buffer. Slots in parameter order, one attribute per field, locations numbered across the buffers in order. `@instance` makes it per-instance |
| a struct (fragment stage) | the varyings: the vertex stage's result type. Its `@position` field reads the fragment's window position (`SV_Position`, `[[position]]`, `FragCoord`) |
| `@uniform T`, `@uniform(slot: n) T` | a uniform block holding a struct of your own (`view` is allowed: it only avoids the copy warning). Its slot, which `enc.setUniforms(slot, ...)` fills in every stage of the pipeline that has it, is its place among the stage's blocks, or `n` (0 to 15), so that a fragment stage's block can have a slot of its own beside the vertex stage's; two blocks of a stage can't share one |
| `Texture2D` | a texture binding |
| `DepthTexture2D` | a texture binding of a depth image, read through a comparison sampler (shadow maps) |
| `TextureCube` | a texture binding of a cube image (`gfx.ImageKind.Cube`), sampled by direction |
| `Texture2DArray` | a texture binding of an array image (`gfx.ImageKind.D2Array`), sampled by uv and layer |
| `StorageImage2D<T>` | compute stages only: a storage image binding, an image the stage reads and writes (`gfx.ImageDesc.storage`), of `vec4`, `f32` or `u32` texels; counted with the textures |
| `Sampler` | a sampler binding |
| `SamplerCmp` | a comparison sampler binding (`gfx.SamplerDesc.compare`) |
| `MutSlice<T>` / `Slice<T>` (or `view Slice<T>`) | a read-write / read-only storage buffer of T |
| `@vertexIndex i32`, `@instanceIndex i32` | vertex stage system values |
| `@frontFacing bool` | fragment stage |
| `@globalId ivec3`, `@localId ivec3`, `@groupId ivec3`, `@localIndex i32` | compute stage |
| `@workgroup(n) MutSlice<T>` | compute stages only: n elements of T that the invocations of a workgroup share (§2, Compute); no binding |

Fields of interface structs take `@position`, `@depth` and `@flat` (no
interpolation; integer varyings are flat anyway).

Vertex attribute fields are `f32`, `vec2`–`vec4`, `i32`, `u32`, `ivec2`–`ivec3`
or `Rgba8` (four normalized bytes, read in shader code with `toVec4()`, as
in Dear ImGui's 20-byte `ImDrawVert`). Varyings are the same types except
`Rgba8`. A pipeline can store the attributes otherwise
(`gfx.PipelineDesc.vertexLayout`, [graphics.md](graphics.md)): any
`ShaderVertexFormat` of the field's kind, such as `Snorm16x2`, `Half4` or
`Unorm1010102` for a float vector, or `Sint16x4` for an `ivec`, which the
GPU converts as it reads them.

### Layouts come from the types

The CPU struct is the layout: field offsets, sizes and strides are the ones
`sizeof`/`offsetof` report, and the GPU reads those bytes unchanged.

- **Vertex buffers**: stride = `sizeof(T)`, each attribute at its field's
  offset with a format from its type (`Float2`, `Unorm8x4`, ...).
- **Uniform blocks** are std140 on Vulkan, a cbuffer with `packoffset` on D3D
  and a packed struct with explicit padding on Metal, all at the CPU
  offsets. bic checks that those offsets are valid GPU offsets and says
  what to change when they are not: a `vec3`/`vec4`/`mat4` must start on 16
  bytes (`@align(16)`), arrays hold 16-byte elements (`vec4`, `mat4`), and
  `bool` (1 byte on the CPU, 4 on GPUs) is refused in favor of `u32`.
- **Uniform blocks and storage buffers are read where they are bound**,
  never copied: a stage that reads `u.words[i]` loads that element from the
  block (Vulkan's Uniform buffer, D3D's cbuffer, Metal's `constant`
  struct), and a helper the stage passes the block or a `Slice<T>` to (as
  it is, `helper(u)`) is compiled for that call to read it in place too, so
  `view` and by-value parameters cost the same. A stage that assigns to its
  block (`u.x = 1.0;`, its own copy by Bismuth's rules) gets a copy, as
  before. bic used to copy every block into a local in each invocation,
  and again into each helper; indexing a large array in one at run time was
  then two orders of magnitude slower on Vulkan.
- **Storage buffers** are std430 on Vulkan (structured buffers on D3D,
  device pointers on Metal); the element stride is `sizeof(T)` and bic
  rejects elements whose GPU stride would differ (`Slice<vec3>` is 12 bytes
  a element on the CPU and 16 on GPUs).

### Bindings

Each resource parameter gets one binding per backend, recorded in the
`ShaderCode` (see §3), so a renderer reads them instead of following a
convention:

| Backend | Uniform block | Texture | Sampler | Storage buffer | Storage image | Vertex buffer i |
|---|---|---|---|---|---|---|
| Vulkan | set S, binding k (`UNIFORM_BUFFER`) | set S, binding k (`SAMPLED_IMAGE`) | set S, binding k (`SAMPLER`) | set S, binding k (`STORAGE_BUFFER`) | set S, binding k (`STORAGE_IMAGE`) | binding i |
| Metal | `[[buffer(n)]]` | `[[texture(n)]]` | `[[sampler(n)]]` | `[[buffer(n)]]` | `[[texture(n)]]` | `[[buffer(16 + i)]]` via `[[stage_in]]` |
| D3D | `register(bN)` | `register(tN)` | `register(sN)` | `register(uN)`, read-only: `register(tN)` | `register(uN)` | input slot i, semantic `TEXCOORD<location>` |

S is 0 for vertex and compute stages and 1 for fragment stages, so a
pipeline's two stages never collide; k is the resource's position among
the stage's resource parameters. Metal and D3D number each class from 0 in
parameter order (uniform and storage buffers share Metal's buffer table,
textures and storage images its texture table; read-write storage buffers
and storage images share D3D's u registers). A storage image's slot counts
with the textures': a stage's k-th texture or storage image reads
`images[k]` in std.gfx's bindings.

### Conventions shared by the three outputs

- Clip space has y up and depth 0..1, as in D3D and Metal. The SPIR-V
  vertex stage negates `position.y`, so Vulkan renders the same image with
  a normal (positive-height) viewport. Winding is unaffected: Vulkan's
  front-face test measures area in framebuffer coordinates with y down
  and a sign that makes on-screen counter-clockwise "counter-clockwise",
  so a triangle that is counter-clockwise on screen is counter-clockwise
  to Vulkan, D3D and Metal alike. `std.gfx`'s `frontFace: .Ccw` means
  that on every backend (`tests/gpu/gfxdraw.bi` checks it).
- Texture coordinates start at the top-left texel; fragment positions at
  the top-left pixel (pixel centers at .5).
- Matrices are column-major (`mat4.m[col * 4 + row]`), as uniform data and
  in code; `m * v` is the matrix times a column vector everywhere.
- Every output's entry point is `<function>_main`.

## 2. The shader subset

Shader code is the stage function and every function it calls,
transitively, including std functions (which compile from their Bismuth
bodies unless they map to a GPU built-in). The checker reports anything
outside the subset at the offending expression, prefixed with
`shader <stage>:`.

**In the subset**: `bool`, `i32`, `u32`, `f32`; `i8`, `u8`, `i16`, `u16`
and `f16` (§2, Compute: on devices that have them); `int`/`i64`/`u64` as local
values (computed in 32 bits on the GPU: loop counters and indices);
`vec2`–`vec4`, `ivec2`–`ivec3`, `mat4`; structs of these, generic ones
included; fixed arrays `[N]T`; plain enums; `const`s; `let`/`var`,
assignment and compound assignment; `if`/`else` (as statements and values),
`?:`, `&&`/`||` (lazy), `while`, `for` over ranges and fixed arrays,
`break`, `continue`, `return`; struct and array literals; numeric
conversions (`f32(i)`) and bit reinterpretation (`core.bitcast<u32>(f)`);
`@precise` functions; operator methods (`opAdd`, ...) and ordinary
methods taking `self` or `view self`; calls of other non-stage functions;
`discard()` in fragment stages; `sizeof`/`offsetof`.

**Not in the subset** (each with its own error): `str` and string
interpolation (so `print`), `f64` (Metal has no doubles), `char`, the heap (`new`, `Shared`, `List`, `Map`, arenas),
closures and function values, nullable types, results and `?`, pointers and
`unsafe`, `async`/`await`/`spawn`, `parallel for`, `defer`, `match` (use `if`
for now), tuples, enums with data, ranged types (their checks don't run on
GPUs), recursion, `ref` parameters and `ref self` methods (for now:
return the new value), C functions other than the math ones std uses, and a
storage buffer's `len()` (Metal has no buffer lengths: pass counts in a
uniform block).

**What differs from the CPU**: `int` wraps at 32 bits on the GPU and at
64 on the CPU (32-bit types wrap the same on both); an out-of-range array
or buffer index or a failed conversion panics on the CPU (with checks on)
and is undefined on the GPU; float results differ in the last bits, since
drivers fuse a multiply and an add into one rounding and reorder sums,
unless the function is `@precise` (below), and transcendental functions
differ more, depending on the driver; `discard()`
panics on the CPU; `ddx`, `ddy` and `fwidth` are 0 on the CPU, which has
no neighbouring pixels.

### Built-ins

Shader code uses the same library as CPU code. The prelude's vector and
matrix methods (`+ - * /`, `dot`, `cross`, `length`, `distance`, `lerp`,
`min`, `max`, `abs`, swizzles like `v.xy` and `v.zyx`, `mat4 * vec4`,
`mat4 * mat4`, `transposed`, ...) map to the GPU languages' operators and
built-in functions; the rest compiles from their Bismuth bodies
(`normalized`, `mat4.translate`, `mat4.perspective`, `sin(Angle)` ...). The
prelude's `std/core/shader.bi` adds, with CPU implementations:

- `Texture2D` (`size()`, `load(ivec2)`, `sample(Sampler, vec2)`,
  `sampleLevel(Sampler, vec2, f32)`), built on the CPU from texels
  (`Texture2D.new(w, h, slice)`), and `Sampler` (`filter: Nearest/Linear`,
  `wrap: Clamp/Repeat`, which the CPU implementation follows; on the GPU the
  renderer's sampler object decides).
- `DepthTexture2D` (`size()`, `load(ivec2) : f32`, `sampleCompare(SamplerCmp,
  vec2 uv, f32 ref) : f32`, `sampleCompareLevelZero`), built on the CPU from
  depths (`DepthTexture2D.new(w, h, slice)`), and `SamplerCmp` (`compare`,
  `filter`, for the CPU implementation): `sampleCompare` compares `ref` with
  the texels around uv (`ref <= texel` for `LessEqual`) and blends the
  results bilinearly, the hardware's 2x2 percentage-closer filter. Outside
  fragment stages it samples level 0. SPIR-V: a `Depth` image and
  `OpImageSampleDrefImplicitLod`/`ExplicitLod`; HLSL: `Texture2D<float>`,
  `SamplerComparisonState`, `SampleCmp`/`SampleCmpLevelZero`; MSL:
  `depth2d<float>` and `sample_compare`. A stage's textures of every kind
  count together (`images[k]`), and so do its samplers (`samplers[k]`).
- `TextureCube` (`size() : ivec2`, a face's; `sample(Sampler, vec3 dir)`,
  `sampleLevel(Sampler, vec3 dir, f32)`), built on the CPU from six faces
  of texels (`TextureCube.new(size, slice)`, +X, -X, +Y, -Y, +Z, -Z), which
  the CPU implementation picks as the GPUs do. SPIR-V: a `Cube` image;
  HLSL: `TextureCube<float4>`; MSL: `texturecube<float>`. There is no
  `load`: no API fetches from a cube.
- `Texture2DArray` (`size() : ivec3`, a layer's size and the layer count;
  `load(ivec2, i32 layer)`, `sample(Sampler, vec2 uv, i32 layer)`,
  `sampleLevel(Sampler, vec2, i32 layer, f32)`), built on the CPU from
  layers of texels one after another (`Texture2DArray.new(w, h, layers,
  slice)`). SPIR-V: an arrayed 2D image, the layer a float third
  coordinate; HLSL: `Texture2DArray<float4>`; MSL: `texture2d_array<float>`.
- A texture binding records its kind (`ShaderBinding.textureKind()`, in
  `size`), and std.gfx panics when a draw binds an image of another kind
  to it (a `D2` image to a `TextureCube`, say).
- `StorageImage2D<T>` (`size() : ivec2`, `load(ivec2) : T`, `store(ivec2,
  T)`, and `atomicAdd(ivec2, T) : T` on `u32` images), a 2D image a compute
  stage reads and writes, as bgfx's `IMAGE2D_RW`/`UIMAGE2D_RW` and GLSL's
  `imageLoad`, `imageStore` and `imageAtomicAdd`: built on the CPU from a
  `MutSlice<T>` of texels (`StorageImage2D<T>.new(w, h, slice)`), whose
  `atomicAdd` is atomic there too. Its texels are `vec4` (`Rgba8`,
  `Rgba16F` and `Rgba32F` images), `f32` (`R32F`) or `u32` (`R32U`); a
  binding records which (`ShaderBinding.texel()`, a `ShaderTexel`, in
  `size`), and std.gfx panics when a dispatch binds an image of another
  format or one not made with `ImageDesc.storage`. `load` takes `u32` and
  `f32` images: shader model 5.0 has no typed loads of other formats, so a
  `vec4` image is written, and read back as a `Texture2D` by a later pass.
  `atomicAdd` returns the texel before, so invocations can count and claim
  slots. A texel outside the image panics on the CPU and is undefined on
  the GPU. SPIR-V: an image with `Sampled` 2, format `R32ui` or `R32f`
  (`Unknown` for `vec4`, with `StorageImageWriteWithoutFormat`),
  `OpImageRead`, `OpImageWrite`, `OpImageQuerySize` and `OpAtomicIAdd` on
  an `OpImageTexelPointer`; HLSL: `RWTexture2D<T>`, `[]` and
  `InterlockedAdd`; MSL: `texture2d<T, access::read_write>` (`access::write`
  for `vec4`), `read`, `write` and `atomic_fetch_add`, which takes MSL 3.1
  (macOS 14). A store is not seen by a load in the same invocation on
  Metal without a texture fence: read what a dispatch stored in a later one.
- `MutSlice<T>.atomicAdd(int i, T v) : T` on a stage's `MutSlice<u32>` or
  `MutSlice<i32>` storage buffer: adds atomically and returns the element
  before (`OpAtomicIAdd` on the element, `InterlockedAdd`,
  `atomic_fetch_add_explicit` with relaxed order). A read-only buffer
  (`Slice<T>`, or a `view`) has none. On the CPU it is atomic as well
  (32-bit elements through their 8-byte word).
- `Rgba8` and `toVec4()`; `discard()`.
- `ddx(x)`, `ddy(x)` and `fwidth(x)` for `f32` and `vec2`–`vec4`:
  screen-space derivatives (how much x changes to the next pixel right
  and down, and the sum of their sizes), in fragment stages only (the
  checker reports them elsewhere): `OpDPdx`/`OpDPdy`/`OpFwidth`, HLSL's
  `ddx`/`ddy`/`fwidth` and MSL's `dfdx`/`dfdy`/`fwidth`. Coarse and fine
  variants are not there yet.
- `fract`, `mix`, `step`, `smoothstep`, `saturate`, `exp`, `exp2`, `ln`,
  `log2`, `inverseSqrt`, `trunc`, `atan`; and on `vec2`–`vec4`: `floor`,
  `ceil`, `round`, `fract`, `sqrt`, `clamp`, `saturate`, `step`, and
  `reflect` on `vec3`; `vec4(vec2, f32, f32)`.
- `packHalf2x16(vec2) : u32` and `unpackHalf2x16(u32) : vec2`: two f32s
  as two f16s in a word and back, in every stage and on every backend
  (GLSL.std.450's PackHalf2x16, HLSL's `f32tof16`, MSL's `half2`), for
  halving the bytes of float data without the f16 type.
- `core.bitcast<T>(x)`: x's bits as another number of the same width,
  the same on the CPU and the GPU: `f32` to `u32` or `i32` and back
  (`f16` to `u16` or `i16`, `i8` to `u8`). A float sort key or a hash of
  a float is `core.bitcast<u32>(f)`. SPIR-V: `OpBitcast`; HLSL: `asuint`,
  `asint`, `asfloat`; MSL: `as_type<T>`. Other widths, vectors and `bool`
  are errors in shader code.

### Precise float arithmetic: `@precise`

GPU drivers may fuse `a * b + c` into one fused multiply-add (one
rounding instead of two) and reorder float sums, so a stage's float
results can differ from the CPU's in the last bit. Bismuth's CPU code never
does either: each `+ - * /` on `f32` rounds on its own, in the order
written. A function marked `@precise` gets that on the GPU too, so
results compare bit for bit with the CPU's (for `+ - * /` and the
operators of vectors and `mat4` built from them; transcendental functions
like `sin` and `sqrt` still depend on the driver):

```bismuth
// the bits of v.x * v.y + v.z, each operation rounded: equal on the CPU and the GPU
@precise
fn sortKey(vec4 v) : u32 { core.bitcast<u32>(v.x * v.y + v.z) }

@compute(64)
fn keys(@globalId ivec3 id, Slice<vec4> xs, MutSlice<u32> out) {
    let i = int(id.x);
    out[i] = sortKey(xs[i]);
}
```

`@precise` on a helper makes that function precise in every stage that
calls it; `@precise` on a stage makes the stage and every function it
calls precise. SPIR-V: each float arithmetic result in it is decorated
`NoContraction`; HLSL: each is computed into a `precise` temporary; MSL:
the function starts with `#pragma clang fp contract(off)`, and std.gfx
(and bic's precompiled Metal library) compile a stage containing that
pragma without fast math. On the CPU it changes nothing. It can cost some
speed where the driver would have fused, so mark only the code whose bits
must match.

### Compute: workgroup memory, subgroups, small types, dot products, cooperative matrices

Compute stages have what a GEMM or a reduction needs to run near a GPU's
speed (issues #669, #670 and #671): memory a workgroup shares and barriers,
subgroup operations, 8- and 16-bit types, packed int8 dot products and
cooperative matrices. They are written as the rest of the subset is, and
run on the CPU too, through `cpuDispatch` (below), natively and in the IR
interpreter.

```bismuth
struct Dims { i32 m; i32 n; i32 k; i32 pad; }

// c = a * b, an 8x8 tile of c per workgroup, its rows of a and columns of b
// read once per workgroup through workgroup memory
@compute(8, 8)
fn gemm(@localId ivec3 lid, @groupId ivec3 gid, @uniform Dims d, Slice<f32> a, Slice<f32> b, MutSlice<f32> c,
        @workgroup(64) MutSlice<f32> ta, @workgroup(64) MutSlice<f32> tb) {
    let tx = int(lid.x);
    let ty = int(lid.y);
    let row = int(gid.y) * 8 + ty;
    let col = int(gid.x) * 8 + tx;
    var acc = 0.0;
    var t = 0;
    while t < int(d.k) {
        ta[ty * 8 + tx] = a[row * int(d.k) + t + tx];
        tb[ty * 8 + tx] = b[(t + ty) * int(d.n) + col];
        workgroupBarrier();
        for i in 0..8 { acc = acc + ta[ty * 8 + i] * tb[i * 8 + tx]; }
        workgroupBarrier();
        t += 8;
    }
    c[row * int(d.n) + col] = acc;
}
```

**Workgroup memory** is a parameter, `@workgroup(n) MutSlice<T>`: n
elements of T (numbers, vectors, mat4 or structs of them) that the
invocations of one workgroup share, indexed (`tile[i]`), passed to helpers
as it is, and read by `atomicAdd` and cooperative matrix loads and
stores. It has no binding and no buffer: the GPU makes one per workgroup,
uninitialized. A parameter rather than a module-level variable because
that is how a stage says where everything comes from, and because MSL
wants threadgroup memory declared in the kernel and passed down. SPIR-V:
a `Workgroup` variable of an array type (no explicit layout); HLSL:
`groupshared T name[n]`; MSL: `threadgroup T name[n]` in the kernel,
`threadgroup T*` in its functions. bic refuses more than 64 KB in a stage
(no GPU gives more), and a stage's HLSL over 32 KB is a stub (Direct3D's
limit, below); each device's limit is checked when the pipeline is made:
`gfx.computeFeatures().maxWorkgroupBytes` (32 KB on lavapipe and Metal,
64 KB on RDNA).

**Barriers**, compute stages only, where every invocation of the
workgroup reaches them (uniform control flow; anything else hangs or is
undefined on a GPU):

| Built-in | Waits for the workgroup | Makes visible | SPIR-V | HLSL | MSL |
|---|---|---|---|---|---|
| `workgroupBarrier()` | yes | workgroup memory | `OpControlBarrier` Workgroup, Workgroup, AcquireRelease \| WorkgroupMemory | `GroupMemoryBarrierWithGroupSync` | `threadgroup_barrier(mem_threadgroup)` |
| `storageBarrier()` | yes | storage buffers and workgroup memory | `OpControlBarrier` Workgroup, Device, + UniformMemory | `AllMemoryBarrierWithGroupSync` | `threadgroup_barrier(mem_device \| mem_threadgroup)` |
| `workgroupMemoryBarrier()` | no | workgroup memory | `OpMemoryBarrier` Workgroup | `GroupMemoryBarrier` | as `workgroupBarrier` |
| `storageMemoryBarrier()` | no | storage buffers | `OpMemoryBarrier` Device | `DeviceMemoryBarrier` | as `storageBarrier` |

MSL has no barrier that leaves execution out, so the memory-only ones wait
there too: call them where every invocation does.

**Subgroups** are the invocations a GPU runs in lockstep (a wave on AMD, a
warp on NVIDIA, a SIMD-group on Apple), consecutive by `@localIndex`. Their
built-ins are prelude functions, compute stages only, each reached by every
running invocation of the subgroup (subgroup-uniform control flow):

| Built-in | Is | SPIR-V (capability) |
|---|---|---|
| `subgroupSize()`, `subgroupInvocationId()`, `subgroupId()`, `numSubgroups()` | `i32`: the invocations in a subgroup, this one's lane, this subgroup's index in the workgroup, the workgroup's subgroups | `SubgroupSize`, `SubgroupLocalInvocationId`, `SubgroupId`, `NumSubgroups` (GroupNonUniform) |
| `subgroupAdd(x)`, `subgroupMin(x)`, `subgroupMax(x)` | x over the subgroup: numbers and vectors of numbers | `OpGroupNonUniform{I,F}Add`, `{S,U,F}Min`, `{S,U,F}Max` Reduce (Arithmetic) |
| `subgroupAnd(x)`, `subgroupOr(x)`, `subgroupXor(x)` | integers' bits over the subgroup | `OpGroupNonUniformBitwise*` (Arithmetic) |
| `subgroupInclusiveAdd(x)`, `subgroupExclusiveAdd(x)` | the sum over the lanes up to and with this one, or before it (0 for the first) | InclusiveScan, ExclusiveScan (Arithmetic) |
| `subgroupBroadcast(x, lane)`, `subgroupBroadcastFirst(x)` | that lane's x, the lowest running lane's | `OpGroupNonUniformBroadcast` (a constant lane; any other is a shuffle), `BroadcastFirst` (Ballot) |
| `subgroupShuffle(x, lane)`, `subgroupShuffleXor(x, mask)` | another lane's x, any lane each; lane ^ mask's | `OpGroupNonUniformShuffle`, `ShuffleXor` (Shuffle) |
| `subgroupBallot(b) : [4]u32`, `subgroupBallotCount(b)` | a bit per lane where b (lane k: bit k % 32 of word k / 32), and their count | `OpGroupNonUniformBallot`, `BallotBitCount` (Ballot) |
| `subgroupAll(b)`, `subgroupAny(b)`, `subgroupElect()` | b in every lane, in any; true in the lowest running lane only | `OpGroupNonUniformAll`, `Any` (Vote), `Elect` |

They need Vulkan 1.1 (bic's SPIR-V is 1.3) and the device's
`subgroupSupportedOperations` for compute; MSL's `simd_sum`, `simd_min`,
`simd_prefix_inclusive_sum`, `simd_broadcast`, `simd_shuffle_xor`,
`simd_ballot`, `simd_is_first` and the rest, with `[[threads_per_simdgroup]]`
and its kin passed to every function; f16 and 8- and 16-bit values need
`shaderSubgroupExtendedTypes`. A float sum's last bits depend on the order
the device adds in. `@compute(64, subgroupSize: 32)` asks for subgroups of
32 (a power of two from 4 to 128): Vulkan's required subgroup size
(`VK_EXT_subgroup_size_control`, core in 1.3: RDNA runs compute as wave64
unless asked, and cooperative matrices want wave32), with full subgroups
where the workgroup's width is a multiple of it. A device that can't is
refused at pipeline creation.

**8- and 16-bit types**: `i8`, `u8`, `i16`, `u16` (the language's own) and
`f16` (a prelude struct: `f16(x)` from an f32, `f16.fromBits(u16)`,
`toF32()`, `toBits()`, `+ - * /`, unary `-`, comparisons, `min` `max`
`abs`; on the CPU each operation rounds through f32, which gives the GPU's
correctly rounded results) as values, and in storage buffers
(`Slice<u8>`, `MutSlice<f16>`, structs with them, at the CPU layout),
workgroup memory and cooperative matrices. Arithmetic wraps at the type's
width on both sides; conversions between widths sign- or zero-extend from
the source's type and wrap (the CPU checks them, as everywhere).
SPIR-V: `Int8`, `Int16`, `Float16`, and `StorageBuffer8BitAccess` /
`StorageBuffer16BitAccess` with `SPV_KHR_8bit_storage` /
`SPV_KHR_16bit_storage` for buffers; the device's `shaderInt8`,
`shaderInt16`, `shaderFloat16` and 8- and 16-bit storage features, which
std.gfx turns on where they are. MSL: `char`, `uchar`, `short`, `ushort`,
`half`. Uniform blocks don't take them (few devices read 8-bit uniforms):
pack them into a `u32`.

**Packed int8 dot products**, in every stage, on every backend:

| Built-in | Is | SPIR-V |
|---|---|---|
| `dot4I8Packed(u32 a, u32 b) : i32` | a · b as four signed bytes each (byte k is bits 8k to 8k+7) | `OpSDotKHR` |
| `dot4U8Packed(u32 a, u32 b) : u32` | as four unsigned bytes each | `OpUDotKHR` |
| `dot4I8U8Packed(u32 a, u32 b) : i32` | a's signed bytes by b's unsigned ones | `OpSUDotKHR` |
| `dot4I8PackedSat(a, b, i32 acc)`, `dot4U8PackedSat(a, b, u32 acc)`, `dot4I8U8PackedSat(a, b, i32 acc)` | acc + the product, clamped to the type's range | `OpSDotAccSatKHR`, ... |

With `SPV_KHR_integer_dot_product` (`DotProductKHR`,
`DotProductInput4x8BitPackedKHR`): one instruction where the device has
one (RDNA3's `v_dot4_i32_iu8`: `integerDotProduct4x8BitPackedSignedAccelerated`).
`acc + dot4I8Packed(a, b)`, which wraps, is what a GEMM accumulates; the
Sat forms are the instructions' saturating accumulate. For a device
without `shaderIntegerDotProduct` (mandatory in Vulkan 1.3) bic also
writes the stage with plain integer code, the bytes extracted with
`OpBitFieldSExtract`, multiplied and added (`ShaderCode.spirvPlain`), and
std.gfx takes that one there. HLSL and MSL are that plain code
(`dot4add_i8packed` is shader model 6.4).

**Cooperative matrices** are tiles a subgroup holds and multiplies together
on the GPU's matrix units (RDNA3's WMMA, NVIDIA's tensor cores, Intel's
XMX), `VK_KHR_cooperative_matrix`. Three prelude types, each an element
type E and a shape S = `[rows][columns]E`:

```bismuth
type TileA = CoopMatA<f16, [16][16]f16>;    // the left operand, M x K
type TileB = CoopMatB<f16, [16][16]f16>;    // the right one, K x N
type Acc = CoopMatAcc<f32, [16][16]f32>;    // the accumulator, M x N

@compute(32, subgroupSize: 32)
fn tile(@groupId ivec3 gid, @uniform Dims d, Slice<f16> a, Slice<f16> b, MutSlice<f32> c) {
    let row = int(gid.y) * 16;
    let col = int(gid.x) * 16;
    var acc = Acc.zero();
    var k = 0;
    while k < int(d.k) {
        let ta = TileA.load(a, row * int(d.k) + k, int(d.k), CoopLayout.RowMajor);
        let tb = TileB.load(b, k * int(d.n) + col, int(d.n), CoopLayout.RowMajor);
        acc = acc.mulAdd(ta, tb);                       // ta * tb + acc
        k += 16;
    }
    acc.store(c, row * int(d.n) + col, int(d.n), CoopLayout.RowMajor);
}
```

| Method | Is | SPIR-V |
|---|---|---|
| `T.load(buf, offset, stride, layout)` | the matrix from a storage buffer or a `@workgroup` buffer of E: element (r, c) at offset + r * stride + c (`CoopLayout.RowMajor`) or offset + c * stride + r (`ColMajor`, a constant) | `OpCooperativeMatrixLoadKHR` |
| `m.store(buf, offset, stride, layout)` | writes it back the same way (a `MutSlice`) | `OpCooperativeMatrixStoreKHR` |
| `acc.mulAdd(a, b)` | a * b + acc, a new accumulator: floats (f16, f32) or integers (8- to 32-bit; signed ones read as signed) | `OpCooperativeMatrixMulAddKHR` |
| `T.zero()`, `T.fill(v)` | every element 0, or v | `OpCompositeConstruct` |
| `m + o`, `m - o`, `m * o` (element by element), `-m`, `m.scale(s)` | arithmetic | `OpFAdd`, ..., `OpMatrixTimesScalar` |
| `T.convert(m)` | m's elements converted to E, the same shape and use | `OpFConvert`, `OpSConvert`, ... |
| `m.len()`, `m.get(i)`, `m.with(i, v)` | this invocation's share of the elements, one of them, the matrix with it replaced | `OpCooperativeMatrixLengthKHR`, an access chain |

Which multiplies a device runs is its own:
`gfx.computeFeatures().coopShapes` lists them, and a pipeline whose stage
multiplies another shape or types is refused with the list (RDNA3 under
RADV: 16x16x16 of f16 into f16 or f32, and of i8/u8 into i32/u32; NVIDIA
Ampere: 16x16x16, 16x8x16 and 16x8x8 of f16, but int8 only as 16x16x32
and 16x8x32, so a portable int8 kernel comes in more than one shape). The
element order of `get`/`with` is the device's own too: use them for what
treats every element alike (scaling, an activation, a clamp). A stage
with cooperative matrices is Vulkan only: its HLSL and MSL are stubs
(MSL's `simdgroup_matrix` is 8x8 only: later, if there is a need).

**Backends.** A stage whose features a backend lacks still compiles: that
backend's text is a stub, `#error "shader gemm uses subgroup operations,
which Direct3D's shader model 5.0 lacks ...: it runs on Vulkan, not
Direct3D"`, so loading it there fails saying why (and bic's precompile on
Windows warns), while the others run it. Direct3D (shader model 5.0) has
workgroup memory up to 32 KB, the barriers and the dot products; not 8-
or 16-bit types, f16, subgroups or cooperative matrices. Metal has all
but cooperative matrices. `ShaderCode.features` says what a stage needs
(`code.needs(ShaderFeature.Subgroup)`), with `workgroupBytes`,
`subgroupSize` and `coops` (the distinct shapes it multiplies, each once
however many `mulAdd` calls use it; at most four), and std.gfx's
`computePipeline` compares them with `computeFeatures()`: a device that
lacks something gets `GfxError.Unavailable("compute stage gemm needs
subgroups of 32 (it has 8 to 8), which Vulkan on llvmpipe lacks; pick
another kernel from dev.computeFeatures()")`.

**On the CPU**, `cpuDispatch(groups, size, body, subgroupSize = 32)` runs
a dispatch: groups workgroups of size invocations, `body` called with each
invocation's `Invocation` (its `globalId`, `localId`, `groupId` and
`localIndex`), which passes them to the stage with the other arguments:

```bismuth
var tile = List<f32>();
for i in 0..64 { ref tile.push(0.0); }
var ta = tile.asMutSlice();
cpuDispatch(ivec3(4, 1, 1), ivec3(64, 1, 1), inv => reduce(inv.localIndex, inv.groupId, p, xs, sums, ta));
```

A workgroup's invocations run one at a time, in `localIndex` order, each
until it waits: at a barrier until every invocation that has not returned
is there, at a subgroup operation until the rest of its subgroup is (they
then all read the values given). Natively each invocation is a task,
resumed and waited for through channels; the IR interpreter, which has no
tasks, runs them as coroutines of its own (`std.core.cpuCo*`, whose bodies
it replaces), so both run the same code in the same order and print the
same results. Workgroups run one after another, so one list serves as a
`@workgroup` buffer for all (pass one of at least n elements). Subgroups
are `subgroupSize` consecutive invocations; operations in control flow
only some lanes take (a GPU's partial subgroups) are not modeled.
Cooperative matrices are held whole by each invocation, each owning
`len()` consecutive elements row-major by lane (what `get`, `with` and
`store` touch); `mulAdd` gathers the subgroup's elements first. Barriers,
subgroup operations and cooperative matrices outside `cpuDispatch` panic,
saying so. One dispatch runs at a time in a process.

These differ from the GPU: integer and f16 results are the same; f32
sums (a subgroup's, a matrix multiply's) in the last bits, as the device
adds in an order of its own (RADV's 16x16x16 f16 multiply rounds its f32
sums too); and a race a GPU might run either way runs one way here.

## 3. Getting the code into a program: `core.shader`

`core.shader(f)` is a compile-time intrinsic. Its argument names a stage
function (`core.shader(spriteVs)`, `core.shader(gfx.uiFs)`), and its value
is a `ShaderCode` (prelude, `std/core/shader.bi`) whose strings point at
constant data in the executable: nothing is allocated at run time, and no
tool is needed at build time. Where the platform's shader compiler is on
the build host it also holds that backend's binary (§3.1), so the program
compiles no shader source when it starts.

```bismuth
struct ShaderCode {
    ShaderStage stage;      // Vertex, Fragment, Compute
    str name;               // the Bismuth function
    str entry;              // entry point in all three languages: <name>_main
    str spirv;              // SPIR-V 1.3 module bytes (Vulkan 1.1)
    str msl;                // MSL 2.0 source
    str hlsl;               // HLSL source for vs_5_0/ps_5_0/cs_5_0
    str dxbc;               // the HLSL as DXBC, when bic ran on Windows; else ""
    str metallib;           // the MSL as a Metal library, when bic ran on a Mac with Xcode; else ""
    i32 groupX; i32 groupY; i32 groupZ;            // compute workgroup size
    i32 bufferCount;  [8]ShaderVertexBuffer buffers;   // stride, instance
    i32 attrCount;    [16]ShaderVertexAttr attrs;      // location, buffer, offset, format
    i32 bindingCount; [16]ShaderBinding bindings;      // kind, slot, size, set, binding, metal, hlsl
    str spirvPlain;         // compute: the SPIR-V with dot products as plain integer code; "" without any
    u32 features;           // ShaderFeature bits: what it needs of the device (needs(f))
    i32 subgroupSize;       // compute: the subgroup size it asks for; 0 for any
    i32 workgroupBytes;     // compute: its @workgroup memory
    i32 coopCount; [4]ShaderCoopShape coops;          // the distinct shapes it multiplies: m, n, k and the A, B, C element types
}
```

`code.binding(ShaderBindingKind.Texture, 0)` finds a binding by kind and
slot.

### 3.1 Precompiled binaries

Each backend gets bytecode it can create a shader from without a compiler
when the program has it:

| Backend | Binary | Made by bic where | Without it |
|---|---|---|---|
| Vulkan | `spirv` | everywhere (bic emits SPIR-V itself) | — |
| D3D11, D3D12 | `dxbc` (SM 5.0) | Windows: `D3DCompile` from `d3dcompiler_47.dll`, `/O3`, strict | HLSL compiled at load, then kept in the shader cache |
| Metal | `metallib` | macOS with Xcode: `xcrun metal` (`-mmacosx-version-min=11.0`) and `metallib` | `newLibraryWithSource` at load |

`bic build` and `bic run` precompile for the target when the host can
(a Windows build of a Windows program, a macOS build of a macOS one). A
stage that fails to compile is a warning and loads from source. bic keeps
what it compiled under the user's cache folder (`bismuth/shaders`), keyed
by the compiler, its options and the source, so a rebuild compiles only
the stages that changed. `BIC_SHADER_BINARIES=0` turns it off.

At load, std.gfx takes the binary, else the source:

- **D3D11/D3D12**: `dxbc` when it is a whole DXBC container; else the
  shader cache, `BISMUTH_SHADER_CACHE` (a folder, or `off`) or
  `%LOCALAPPDATA%\bismuth\shader-cache`, whose files hold the compiled
  source as well as the bytecode, so a hash collision is a miss; else
  `D3DCompile` with bic's options, saved to the cache. A cross-compiled
  Windows program compiles its HLSL on its first run only.
- **Metal**: `newLibraryWithData:error:` on `metallib`; if there is none,
  or the device refuses it, `newLibraryWithSource`.
- `BISMUTH_SHADER_BINARIES=0` ignores `dxbc` and `metallib`, to test the
  fallback.

`dev.sourceCompiles()` counts the shaders a device compiled from source;
a build made on Windows and on macOS keeps it at 0 (`tests/gpu/gfxdraw.bi`
checks it on every backend CI runs).

### 3.2 Shader packages: `bic shader`

`bic shader [-o dir] [--entry fn] file.bi` writes each stage as
`<fn>.bishader`, a package with everything `ShaderCode` holds, and as
`<fn>.spv`, `<fn>.metal` and `<fn>.hlsl` (with `<fn>.dxbc` and
`<fn>.metallib` where it made them, and `<fn>.plain.spv`, the SPIR-V
without integer dot product instructions, for a stage that has them), for tools like spirv-val, RenderDoc
or Xcode's shader debugger. It precompiles for every backend the host
can, whatever the target. Like `core.shader`, it refuses a stage a
package can't hold, such as one multiplying more than four distinct
cooperative matrix shapes (`shader gemm has 5 coops; ShaderCode holds 4`).
`gfx.loadShader(path) : ShaderCode ! GfxError`
reads a package (`gfx.parseShader(bytes)` one in memory), for shaders a
program was not compiled with: mods, tools, hot reload.

```bismuth
let vs = gfx.loadShader("shaders/waterVs.bishader")?;
let fs = gfx.loadShader("shaders/waterFs.bishader")?;
let pip = dev.pipeline({ vertex: vs, fragment: fs })?;
```

A package is little-endian: `BISHADER`, version 3 (u32), the stage; the
name, entry, SPIR-V, MSL, HLSL, DXBC and metallib, each a u32 length and
its bytes; the workgroup size; then the vertex buffers (stride, instance),
attributes (location, buffer, offset, format) and bindings (kind, slot,
size, set, binding, metal, hlsl), each a u32 count and i32s, with
`ShaderCode`'s enum values; then (version 2) the plain SPIR-V, the
features, the subgroup size, the workgroup bytes and the cooperative
matrix shapes (a count, then m, n, k, a, b, c); then (version 3) the
WGSL. std.gfx reads versions 1 to 3.

### In the renderer (#16)

A `std.gfx` pipeline takes two `ShaderCode`s and builds everything from
them ([graphics.md §2](graphics.md#the-api-as-built-16)):

```bismuth
let pip = dev.pipeline({ vertex: core.shader(gfx.spriteVs), fragment: core.shader(gfx.spriteFs), blend: .Alpha })?;
```

- **Vulkan**: `vkCreateShaderModule(vs.spirv)`, entry `vs.entry`; vertex
  input bindings from `vs.buffers` (binding i, stride, input rate) and
  attributes from `vs.attrs` (location, binding, format, offset); one
  descriptor set layout per stage (set 0 from `vs.bindings`, set 1 from
  `fs.bindings`, with the stage's visibility), uniform blocks as
  `UNIFORM_BUFFER_DYNAMIC` so draws only change offsets, storage
  buffers as `STORAGE_BUFFER`.
- **D3D11/D3D12**: `vs.dxbc`, or the HLSL compiled (§3.1), once per
  `dev.shader` (pipelines made with `dev.pipelineWith` share it);
  input layout elements `TEXCOORD`, semantic index = location, input
  slot = buffer, per-instance from `buffers[i].instance`; registers from
  `bindings[k].hlsl`. The D3D12 root signature has a root constant buffer
  view per uniform block and a root SRV or UAV per storage buffer, then
  per stage a descriptor table of textures (a range per texture at its t
  register, since read-only storage buffers take t registers too) and one
  of samplers (s0..). Direct3D 11 binds storage buffers as structured
  buffers' views; their stride is `bindings[k].size`.
- **Metal**: `newLibraryWithData(vs.metallib)`, or
  `newLibraryWithSource(vs.msl)` (§3.1), function `vs.entry`;
  `MTLVertexDescriptor` attribute `location` at `bufferIndex 16 + buffer`;
  buffers, textures and samplers at `bindings[k].metal`.
- **Compute** (#63): `dev.computePipeline({ compute: core.shader(f) })`
  takes a `@compute` stage, with its bindings as a vertex stage's (set 0
  on Vulkan); `groupX..Z` is the threadgroup size Metal needs at dispatch
  (Vulkan and D3D compile it into the shader). A stage's storage
  parameters, of either kind in parameter order, read
  `BindingsDesc.storage`; its storage images (`StorageImage2D<T>`) read
  `BindingsDesc.images`, counted with its textures. Its `@workgroup`
  parameters take no binding. `computePipeline` first checks the stage's
  `features`, `workgroupBytes`, `subgroupSize` and `coops` against
  `dev.computeFeatures()` (§2, Compute); on Vulkan it creates the module
  from `spirvPlain` where the device lacks `shaderIntegerDotProduct`, and
  asks for the stage's subgroup size (`VkPipelineShaderStageRequiredSubgroupSizeCreateInfo`,
  with `REQUIRE_FULL_SUBGROUPS` where the workgroup's width allows).
  Opening a Vulkan device turns on the compute features it has: 8- and
  16-bit storage, `shaderFloat16`, `shaderInt8`, `shaderInt16`,
  `shaderSubgroupExtendedTypes`, subgroup size control,
  `shaderIntegerDotProduct` and, with `VK_KHR_cooperative_matrix`,
  `cooperativeMatrix` (the 1.3 ones on Vulkan 1.3 devices).

The built-in shaders are in `std/gfx/shaders.bi`: `colorVs`/`colorFs`
(`ColorVertex` = `vec3 pos; vec4 color`, uniform `Transform { mat4 mvp }`),
`spriteVs`/`spriteFs` (`SpriteVertex` = `vec2 pos; vec2 uv; vec4 color`,
`Transform`, texture and sampler) and `uiVs`/`uiFs` (`UiVertex` = `vec2 pos;
vec2 uv; Rgba8 color`, 20 bytes; `UiUniforms { vec2 scale; vec2 offset }`
with `UiUniforms.forScreen(w, h)`; an atlas texture and sampler) for the
GUI (#21, `std.ui`: see [graphics.md §5](graphics.md#std-ui-the-first-slice)).
`mipVs`/`mipFs` (a triangle over the target, from `@vertexIndex`, and a
`sampleLevel` of the level above) make mip levels on Direct3D 12, which
has no blit that filters.

## 4. How bic compiles them

```
checked AST of the stage and its callees ──builder──▶ shader IR ──▶ SPIR-V (binary)
     (compiler/sbuild.bi)                  (compiler/mshader) ├──▶ MSL (text)
                                                              └──▶ HLSL (text)
```

The stage is checked like any function; after the whole program is
checked, `checkShaders` builds a small typed and structured IR from the
checked AST of each stage and everything it calls, then runs the three
emitters. `core.shader` lowers to a `ShaderCode` constant.

**Why not from bic's SSA IR**, as §3 of graphics.md first proposed: that IR
is the right input for CPUs and the wrong one for GPUs. By the time code
is in it, vectors and matrices are byte offsets into stack slots, struct
fields are `PtrAdd`s, and the optimizer has turned loops and branches into
an arbitrary CFG. SPIR-V for Vulkan needs typed values, typed access
chains and structured control flow (selection and loop merges), and the
text languages need the same structure to print. The shader IR keeps those
(vector, matrix, struct and array values, member and element accesses,
`if`/`loop`/`break`/`continue`), and recovering them from the general IR
would be a decompiler. The CPU side still goes through the SSA IR: the
same functions are compiled by the normal pipeline and run in the IR
interpreter.

**Mapping.** `vecN`/`ivecN`/`mat4` become native vectors and matrices.
Calls of prelude vector and matrix methods become operators and built-ins;
the C math functions std's bodies call (`sinf`, `floorf`, `powf`, ...)
become GLSL.std.450 instructions, `sin`, `floor`... Other functions become
helper functions in the output, callees first. Expression blocks, `if`
values and lazy operands that need statements are spilled into locals. In
SPIR-V, locals are `Function` variables (drivers promote them), `&&`, `||`
and `?:` are selection constructs joined by `OpPhi`, and uniform and
storage data have their own explicitly laid-out types (`Offset`,
`ArrayStride`, `MatrixStride`) converted member by member to the logical
types code uses. The text emitters do the same with `_layout` structs and
conversion functions, `make_T` constructors in HLSL, and statements in
place of HLSL's eager `?:`/`&&` when an operand can have effects.

**Verification.** The compiler's unit tests
(`compiler/tests/comp_shader.bi`) validate every output of a set of shader
programs (and the built-ins) with `spirv-val --target-env vulkan1.1` and
HLSL with `glslangValidator -D` (when installed), and check MSL's shape
(no Metal compiler on Linux; macOS runs come with the renderer); their
`compute` program has every compute feature of §2. A
compute shader runs natively on the CPU, in the IR interpreter and through
Vulkan (lavapipe in CI) from the SPIR-V bic wrote, and the three results
are compared: `tests/gpu/compute.bi`, and with `cpuDispatch`
`workgroup.bi` (a tiled GEMM and a workgroup reduction), `subgroup.bi`
(subgroup operations checked against each other and a workgroup prefix
sum from subgroup scans, whose results don't depend on the subgroup size;
8- and 16-bit types, f16 and dot products, also from `.plain.spv`) and
`coopmat.bi` (f16 and int8 cooperative matrix GEMMs, from workgroup memory
too; skipped without `VK_KHR_cooperative_matrix`), run on lavapipe and on
the Radeon 780M (RADV); `gfxcompute.bi` does the same through std.gfx,
with its feature checks; and std.gfx's color and GUI shaders draw the same triangles
in a software rasterizer that calls them as functions and through Vulkan
into an offscreen image, pixel for pixel (`tests/rt_gpu.bi`, with small
dlopen-based harnesses in `tests/gpu`). On Windows the HLSL is compiled by
D3DCompile when bic builds (§3.1) and drawn through D3D11 and D3D12 by the
same tests (`tools/ci/check-gui.sh`); the MSL is compiled by Xcode's
`metal` on the opt-in macOS run, which has not run yet (#26).

## 5. Later

- `match` on plain enums and integers, `ref` parameters (SPIR-V function
  pointers, HLSL `inout`, MSL references), `ref self` methods.
- Atomics other than `atomicAdd`
  (min, max, exchange, compare-exchange); storage images of other formats
  and kinds (arrays, cubes, 3D). (A depth image is read through a
  `Texture2D`, its depth in `.r`, or through a `DepthTexture2D` with a
  comparison sampler; cube and array images through `TextureCube` and
  `Texture2DArray`; storage images through `StorageImage2D<T>`.)
- Push constants / root constants for small per-draw data.
- DXIL (SM 6) through dxc, when std.gfx needs SM 6 features: wave
  intrinsics, 16-bit types and `dot4add_i8packed` on Direct3D.
- f16 vectors (`f16x2` math, `half4`), MSL's `simdgroup_matrix` for
  cooperative matrices on Metal, and subgroup operations in fragment
  stages.
- Specialization constants (pipeline-time `const`s).
