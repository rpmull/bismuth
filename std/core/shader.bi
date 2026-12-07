// Shaders: what shader stages (functions marked @vertex, @fragment or
// @compute; see docs/shaders.md) use beyond scalars, vectors, mat4 and
// structs, with CPU implementations, so the same functions run on the CPU.
// bic maps them to the GPU languages' built-ins.

// ---------------------------------------------------------------- compiled shaders

// ShaderCode is a shader stage compiled by bic: core.shader(fn) makes one
// at compile time. It holds the stage in all three GPU languages and its
// interface, taken from the function's parameter and result types.
struct ShaderCode {
    ShaderStage stage;
    str name;     // the Bismuth function
    str entry;    // the entry point's name in spirv, msl and hlsl
    str spirv;    // SPIR-V 1.3 module (Vulkan 1.1), little-endian words
    str msl;      // Metal Shading Language 2.0 source
    str hlsl;     // HLSL source for shader model 5.0 (vs_5_0, ps_5_0, cs_5_0)
    str dxbc;     // the HLSL compiled to DXBC, when bic ran where d3dcompiler is (Windows); else empty
    str metallib; // the MSL compiled to a Metal library, when bic ran where Xcode is (macOS); else empty
    i32 groupX;   // compute: workgroup size
    i32 groupY;
    i32 groupZ;
    i32 bufferCount;                       // vertex: vertex buffers, one per vertex struct parameter
    [8]ShaderVertexBuffer buffers;
    i32 attrCount;                         // vertex: attributes, one per field
    [16]ShaderVertexAttr attrs;
    i32 bindingCount;                      // uniform blocks, textures, samplers, storage buffers
    [16]ShaderBinding bindings;
    str spirvPlain;      // compute: the SPIR-V with packed int8 dot products as plain integer code, for devices without shaderIntegerDotProduct; "" when the stage has none
    u32 features;        // what the stage needs of the device beyond Vulkan 1.1: ShaderFeature bits (needs())
    i32 subgroupSize;    // compute: the subgroup size it asks for (@compute(.., subgroupSize: n)); 0 for any
    i32 workgroupBytes;  // compute: the bytes of its @workgroup memory
    i32 coopCount;       // compute: the cooperative matrix shapes it multiplies (mulAdd)
    [4]ShaderCoopShape coops;
    str wgsl;     // WGSL source for WebGPU (std.gfx on the web); a stage WGSL can't express gets a stub naming why
}

// ShaderFeature is something a stage needs of the device beyond what
// every Vulkan 1.1 device has (ShaderCode.features, gfx's
// computeFeatures() says what a device has): f16 values, 8- and 16-bit
// integer values, 8- and 16-bit values in storage buffers, subgroup
// operations of each class (basic: size, ids and elect; vote: all, any;
// arithmetic: reductions and scans; ballot: ballot, broadcast; shuffle),
// subgroup operations on f16 and 8- and 16-bit values, packed int8 dot
// products, cooperative matrices and workgroup memory.
enum ShaderFeature {
    Float16, Int8, Int16, Storage8, Storage16, Subgroup, SubgroupVote, SubgroupArithmetic, SubgroupBallot,
    SubgroupShuffle, SubgroupExtendedTypes, IntDot, CoopMatrix, WorkgroupMemory,
}

impl ShaderFeature {
    // bit is the feature's bit in ShaderCode.features.
    fn bit(self) : u32 {
        let n = match self {
            Float16 => 0, Int8 => 1, Int16 => 2, Storage8 => 3, Storage16 => 4, Subgroup => 5, SubgroupVote => 6,
            SubgroupArithmetic => 7, SubgroupBallot => 8, SubgroupShuffle => 9, SubgroupExtendedTypes => 10, IntDot => 11,
            CoopMatrix => 12, WorkgroupMemory => 13,
        };
        1u32 << u32(n)
    }
}

// ShaderScalar is a cooperative matrix's element type.
enum ShaderScalar { F16, F32, I8, U8, I16, U16, I32, U32 }

// ShaderCoopShape is a cooperative matrix multiply a stage does: A is m x
// k elements of a, B k x n of b, the accumulator m x n of c.
struct ShaderCoopShape {
    i32 m;
    i32 n;
    i32 k;
    ShaderScalar a;
    ShaderScalar b;
    ShaderScalar c;
}

enum ShaderStage { Vertex, Fragment, Compute }

// ShaderVertexBuffer is the layout of vertex buffer slot i: the size of
// its struct, and whether it advances per instance (@instance).
struct ShaderVertexBuffer {
    i32 stride;
    bool instance;
}

// ShaderVertexAttr is attribute `location`, read from vertex buffer
// `buffer` at byte `offset`. HLSL reads it as TEXCOORD<location>, Metal as
// [[attribute(location)]].
struct ShaderVertexAttr {
    i32 location;
    i32 buffer;
    i32 offset;
    ShaderVertexFormat format;
}

// ShaderVertexFormat is how an attribute is stored in its vertex buffer
// (gfx.VertexFormat): 32-bit floats, signed or unsigned integers; 8- and
// 16-bit integers read as integers (Uint8x4, Sint16x2, ...) or as floats
// normalized to 0..1 (Unorm) or -1..1 (Snorm); half floats; and four
// unsigned normalized channels of 10, 10, 10 and 2 bits. A stage's own
// attributes are 32-bit, or Unorm8x4 for an Rgba8 field; a pipeline's
// vertex layout (gfx.VertexLayout) may store them in another format of
// their kind: floats (Float*, Unorm*, Snorm*, Half*, Unorm1010102) for
// f32 and vecN fields, Sint* for i32 and ivecN, Uint* for u32. A format
// with fewer components than the field fills the rest with 0, and w with 1.
enum ShaderVertexFormat {
    None, Float, Float2, Float3, Float4, Int, Int2, Int3, Int4, Uint, Uint2, Uint3, Uint4, Unorm8x4,
    Unorm8x2, Snorm8x2, Snorm8x4, Uint8x2, Uint8x4, Sint8x2, Sint8x4,
    Unorm16x2, Unorm16x4, Snorm16x2, Snorm16x4, Uint16x2, Uint16x4, Sint16x2, Sint16x4,
    Half2, Half4, Unorm1010102,
}

impl ShaderVertexFormat {
    // size is the bytes one attribute of the format takes.
    fn size(self) : int {
        match self {
            None => 0,
            Float => 4, Int => 4, Uint => 4,
            Float2 => 8, Int2 => 8, Uint2 => 8,
            Float3 => 12, Int3 => 12, Uint3 => 12,
            Float4 => 16, Int4 => 16, Uint4 => 16,
            Unorm8x2 => 2, Snorm8x2 => 2, Uint8x2 => 2, Sint8x2 => 2,
            Unorm8x4 => 4, Snorm8x4 => 4, Uint8x4 => 4, Sint8x4 => 4, Unorm16x2 => 4, Snorm16x2 => 4, Uint16x2 => 4, Sint16x2 => 4,
            Half2 => 4, Unorm1010102 => 4,
            Unorm16x4 => 8, Snorm16x4 => 8, Uint16x4 => 8, Sint16x4 => 8, Half4 => 8,
        }
    }

    // kind is what shaders read the format as: 0 floats, 1 signed
    // integers, 2 unsigned integers.
    fn kind(self) : int {
        match self {
            Int => 1, Int2 => 1, Int3 => 1, Int4 => 1, Sint8x2 => 1, Sint8x4 => 1, Sint16x2 => 1, Sint16x4 => 1,
            Uint => 2, Uint2 => 2, Uint3 => 2, Uint4 => 2, Uint8x2 => 2, Uint8x4 => 2, Uint16x2 => 2, Uint16x4 => 2,
            _ => 0,
        }
    }
}

// A StorageImage binding is a StorageImage2D<T> parameter: an image a
// compute stage reads and writes. Its slot counts with the textures'
// (images[k] in the bindings).
enum ShaderBindingKind { Uniform, Texture, Sampler, Storage, StorageReadOnly, StorageImage }

// ShaderBinding is where one resource parameter is bound on each backend:
// Vulkan descriptor `set` and `binding`; the Metal buffer, texture or
// sampler table index `metal`; the D3D register `hlsl` of its class (b for
// uniforms, t for textures and read-only storage, s for samplers, u for
// read-write storage and storage images). `slot` numbers the stage's
// bindings of one kind in parameter order (a uniform block's is its
// @uniform(slot: n), when given; textures and storage images count
// together); `size` is a uniform block's size, a storage buffer's element
// stride, a texture's ShaderTextureKind (textureKind()) or a storage
// image's ShaderTexel (texel()).
struct ShaderBinding {
    ShaderBindingKind kind;
    i32 slot;
    i32 size;
    i32 set;
    i32 binding;
    i32 metal;
    i32 hlsl;
}

// ShaderTextureKind is what a texture binding reads: a Texture2D, a
// DepthTexture2D, a TextureCube or a Texture2DArray.
enum ShaderTextureKind { Plain, Depth, Cube, Array }

// ShaderTexel is what a storage image binding's texels are: a
// StorageImage2D<vec4>, <f32> or <u32>.
enum ShaderTexel { Vec4, F32, U32 }

impl ShaderBinding {
    // texel is a storage image binding's texel type.
    fn texel(view self) : ShaderTexel {
        match int(self.size) {
            1 => ShaderTexel.F32,
            2 => ShaderTexel.U32,
            _ => ShaderTexel.Vec4,
        }
    }

    // textureKind is a texture binding's kind.
    fn textureKind(view self) : ShaderTextureKind {
        match int(self.size) {
            1 => ShaderTextureKind.Depth,
            2 => ShaderTextureKind.Cube,
            3 => ShaderTextureKind.Array,
            _ => ShaderTextureKind.Plain,
        }
    }
}

impl ShaderCode {
    // needs says whether the stage needs a feature of the device.
    fn needs(view self, ShaderFeature f) : bool { (self.features & f.bit()) != 0 }

    // binding returns the binding of the kind's slot, or null.
    fn binding(view self, ShaderBindingKind kind, int slot) : ShaderBinding? {
        for i in 0..int(self.bindingCount) {
            let b = self.bindings[i];
            if b.kind == kind && int(b.slot) == slot { return b; }
        }
        null
    }
}

// ---------------------------------------------------------------- resources

// Texture2D is a 2D texture of RGBA texels. On the GPU it is a texture
// binding; on the CPU it reads texels from memory (row-major, top row first).
struct Texture2D {
    priv i32 w;
    priv i32 h;
    priv Slice<vec4> texels;
}

enum SamplerFilter { Nearest, Linear }
enum SamplerWrap { Clamp, Repeat }

// Sampler says how a texture is filtered and wrapped. On the GPU it is a
// sampler binding, configured by the renderer; these fields drive the CPU
// implementation.
struct Sampler {
    SamplerFilter filter = SamplerFilter.Linear;
    SamplerWrap wrap = SamplerWrap.Clamp;
}

impl Texture2D {
    fn new(i32 width, i32 height, Slice<vec4> texels) : Texture2D {
        if int(width) * int(height) > texels.len() {
            panic("Texture2D {width}x{height} needs {int(width) * int(height)} texels, got {texels.len()}");
        }
        Texture2D { w: width, h: height, texels: texels }
    }

    // size is the texture's size in texels.
    fn size(view self) : ivec2 { ivec2(self.w, self.h) }

    // load reads one texel, with no filtering.
    fn load(view self, ivec2 p) : vec4 {
        self.texel(p.x.clampTo(0, self.w - 1), p.y.clampTo(0, self.h - 1))
    }

    // sample filters the texture at uv (0..1 across the texture).
    fn sample(view self, Sampler s, vec2 uv) : vec4 {
        let fx = uv.x * f32(self.w);
        let fy = uv.y * f32(self.h);
        if s.filter == SamplerFilter.Nearest {
            return self.texel(self.wrap(s, i32(fx.floor())), self.wrapY(s, i32(fy.floor())));
        }
        let x = fx - 0.5;
        let y = fy - 0.5;
        let x0 = x.floor();
        let y0 = y.floor();
        let tx = x - x0;
        let ty = y - y0;
        let ix = i32(x0);
        let iy = i32(y0);
        let a = self.texel(self.wrap(s, ix), self.wrapY(s, iy));
        let b = self.texel(self.wrap(s, ix + 1), self.wrapY(s, iy));
        let c = self.texel(self.wrap(s, ix), self.wrapY(s, iy + 1));
        let d = self.texel(self.wrap(s, ix + 1), self.wrapY(s, iy + 1));
        a.lerp(b, tx).lerp(c.lerp(d, tx), ty)
    }

    // sampleLevel samples mip level lod; CPU textures have one level.
    fn sampleLevel(view self, Sampler s, vec2 uv, f32 lod) : vec4 { self.sample(s, uv) }

    fn texel(view self, i32 x, i32 y) : vec4 { self.texels[int(y) * int(self.w) + int(x)] }

    fn wrap(view self, Sampler s, i32 i) : i32 { wrapIndex(s.wrap, i, self.w) }
    fn wrapY(view self, Sampler s, i32 i) : i32 { wrapIndex(s.wrap, i, self.h) }
}

fn wrapIndex(SamplerWrap w, i32 i, i32 n) : i32 {
    if w == SamplerWrap.Repeat { return ((i % n) + n) % n; }
    i.clampTo(0, n - 1)
}

// TextureCube is a cube map: six square faces, sampled by direction. On
// the GPU it is a texture binding (a stage's k-th texture of any type
// reads images[k], an image made with ImageKind.Cube); on the CPU it
// reads the faces from memory, +X, -X, +Y, -Y, +Z, -Z, each row-major,
// top row first, as gfx images take them.
struct TextureCube {
    priv i32 n;
    priv Slice<vec4> texels;
}

impl TextureCube {
    fn new(i32 size, Slice<vec4> texels) : TextureCube {
        if 6 * int(size) * int(size) > texels.len() {
            panic("TextureCube {size}x{size} needs {6 * int(size) * int(size)} texels, got {texels.len()}");
        }
        TextureCube { n: size, texels: texels }
    }

    // size is a face's size in texels.
    fn size(view self) : ivec2 { ivec2(self.n, self.n) }

    // sample filters the face dir points at (dir need not be unit
    // length), clamped at the face's edges.
    fn sample(view self, Sampler s, vec3 dir) : vec4 {
        let f = cubeFace(dir);
        let base = int(f.z) * int(self.n) * int(self.n);
        let face = Texture2D.new(self.n, self.n, self.texels.sub(base, base + int(self.n) * int(self.n)));
        face.sample(Sampler { filter: s.filter, wrap: SamplerWrap.Clamp }, f.xy)
    }

    // sampleLevel samples mip level lod; CPU textures have one level.
    fn sampleLevel(view self, Sampler s, vec3 dir, f32 lod) : vec4 { self.sample(s, dir) }
}

// cubeFace is the face a direction points at (in z) and where on it (in
// x and y, 0..1 from the face's top-left corner), as Vulkan, Direct3D
// and Metal pick them.
fn cubeFace(vec3 d) : vec3 {
    let ax = d.x.abs();
    let ay = d.y.abs();
    let az = d.z.abs();
    var f32 face = 0.0;
    var f32 sc = 0.0;
    var f32 tc = 0.0;
    var f32 ma = 1.0;
    if ax >= ay && ax >= az {
        face = d.x >= 0.0 ? 0.0 : 1.0;
        sc = d.x >= 0.0 ? -d.z : d.z;
        tc = -d.y;
        ma = ax;
    } else if ay >= az {
        face = d.y >= 0.0 ? 2.0 : 3.0;
        sc = d.x;
        tc = d.y >= 0.0 ? d.z : -d.z;
        ma = ay;
    } else {
        face = d.z >= 0.0 ? 4.0 : 5.0;
        sc = d.z >= 0.0 ? d.x : -d.x;
        tc = -d.y;
        ma = az;
    }
    if ma == 0.0 { ma = 1.0; }
    vec3((sc / ma + 1.0) * 0.5, (tc / ma + 1.0) * 0.5, face)
}

// Texture2DArray is an array of same-sized 2D layers, sampled by uv and
// a layer index. On the GPU it is a texture binding (an image made with
// ImageKind.D2Array); on the CPU it reads the layers from memory, one
// after another, each row-major, top row first.
struct Texture2DArray {
    priv i32 w;
    priv i32 h;
    priv i32 n;
    priv Slice<vec4> texels;
}

impl Texture2DArray {
    fn new(i32 width, i32 height, i32 layers, Slice<vec4> texels) : Texture2DArray {
        if int(width) * int(height) * int(layers) > texels.len() {
            panic("Texture2DArray {width}x{height}x{layers} needs {int(width) * int(height) * int(layers)} texels, got {texels.len()}");
        }
        Texture2DArray { w: width, h: height, n: layers, texels: texels }
    }

    // size is a layer's size in texels and the number of layers.
    fn size(view self) : ivec3 { ivec3(self.w, self.h, self.n) }

    // load reads one texel of a layer, with no filtering.
    fn load(view self, ivec2 p, i32 layer) : vec4 { self.layer(layer).load(p) }

    // sample filters a layer at uv (0..1 across it); the layer is clamped
    // to the array.
    fn sample(view self, Sampler s, vec2 uv, i32 layer) : vec4 { self.layer(layer).sample(s, uv) }

    // sampleLevel samples mip level lod; CPU textures have one level.
    fn sampleLevel(view self, Sampler s, vec2 uv, i32 layer, f32 lod) : vec4 { self.sample(s, uv, layer) }

    fn layer(view self, i32 k) : Texture2D {
        let size = int(self.w) * int(self.h);
        let base = int(k.clampTo(0, self.n - 1)) * size;
        Texture2D.new(self.w, self.h, self.texels.sub(base, base + size))
    }
}

// StorageImage2D is a 2D image a compute stage reads and writes, of
// vec4 texels (an Rgba8, Rgba16F or Rgba32F image), f32 (R32F) or u32
// (R32U): bgfx's image2D/uimage2D with read-write access. On the GPU it
// is a storage image binding, counted with the stage's textures (a stage's
// k-th texture or storage image reads images[k], an image made with
// gfx.ImageDesc.storage); on the CPU it reads and writes texels in memory
// (row-major, top row first). A texel outside the image panics on the
// CPU and is undefined on the GPU.
struct StorageImage2D<T> {
    priv i32 w;
    priv i32 h;
    priv MutSlice<T> texels;
}

impl<T> StorageImage2D<T> {
    fn new(i32 width, i32 height, MutSlice<T> texels) : StorageImage2D<T> {
        if int(width) * int(height) > texels.len() {
            panic("StorageImage2D {width}x{height} needs {int(width) * int(height)} texels, got {texels.len()}");
        }
        StorageImage2D<T> { w: width, h: height, texels: texels }
    }

    // size is the image's size in texels.
    fn size(view self) : ivec2 { ivec2(self.w, self.h) }

    // load reads one texel. Shader code loads u32 and f32 images only:
    // Direct3D's shader model 5.0 reads no other storage image.
    fn load(view self, ivec2 p) : T unsafe { mem.read(self.texels.slot(self.at(p)), 0) }

    // store writes one texel.
    fn store(view self, ivec2 p, T v) unsafe { mem.write(self.texels.slot(self.at(p)), 0, v); }

    fn at(view self, ivec2 p) : int {
        if p.x < 0 || p.y < 0 || p.x >= self.w || p.y >= self.h { panic("StorageImage2D texel ({p.x}, {p.y}) outside {self.w}x{self.h}"); }
        int(p.y) * int(self.w) + int(p.x)
    }
}

impl<T: Int> StorageImage2D<T> {
    // atomicAdd adds v to a texel atomically (wrapping) and returns the
    // texel's value before, as imageAtomicAdd and InterlockedAdd do: the
    // way invocations count, or claim slots, together. Shader code adds to
    // u32 images.
    fn atomicAdd(view self, ivec2 p, T v) : T unsafe { atomicAddAt(self.texels.slot(self.at(p)), v) }
}

// DepthTexture2D is a depth texture (a shadow map) read through a
// comparison sampler: sampleCompare compares a reference depth with the
// texels around uv and filters the results (hardware percentage-closer
// filtering). On the GPU it is a texture binding, like Texture2D (a
// stage's k-th texture of either type reads images[k]); on the CPU it
// reads depths from memory (row-major, top row first).
struct DepthTexture2D {
    priv i32 w;
    priv i32 h;
    priv Slice<f32> depths;
}

// SamplerCompare is how a comparison sampler compares: reference <op>
// texel, 1 where it holds and 0 where not.
enum SamplerCompare { Never, Less, Equal, LessEqual, Greater, NotEqual, GreaterEqual, Always }

// SamplerCmp is a comparison sampler. On the GPU it is a sampler binding
// (samplers[k], counted with Sampler parameters) configured by the
// renderer (gfx.SamplerDesc.compare); these fields drive the CPU
// implementation.
struct SamplerCmp {
    SamplerCompare compare = SamplerCompare.LessEqual;
    SamplerFilter filter = SamplerFilter.Linear;
}

impl SamplerCmp {
    fn test(view self, f32 r, f32 d) : f32 {
        let pass = match self.compare {
            Never => false,
            Less => r < d,
            Equal => r == d,
            LessEqual => r <= d,
            Greater => r > d,
            NotEqual => r != d,
            GreaterEqual => r >= d,
            Always => true,
        };
        pass ? 1.0 : 0.0
    }
}

impl DepthTexture2D {
    fn new(i32 width, i32 height, Slice<f32> depths) : DepthTexture2D {
        if int(width) * int(height) > depths.len() {
            panic("DepthTexture2D {width}x{height} needs {int(width) * int(height)} depths, got {depths.len()}");
        }
        DepthTexture2D { w: width, h: height, depths: depths }
    }

    fn size(view self) : ivec2 { ivec2(self.w, self.h) }

    // load reads one depth, with no comparison.
    fn load(view self, ivec2 p) : f32 { self.depth(p.x.clampTo(0, self.w - 1), p.y.clampTo(0, self.h - 1)) }

    // sampleCompare compares r with the texels at uv (clamped to the
    // edge): the nearest one, or the four around uv blended bilinearly.
    fn sampleCompare(view self, SamplerCmp s, vec2 uv, f32 r) : f32 {
        let fx = uv.x * f32(self.w);
        let fy = uv.y * f32(self.h);
        if s.filter == SamplerFilter.Nearest { return s.test(r, self.depth(self.cx(i32(fx.floor())), self.cy(i32(fy.floor())))); }
        let x = fx - 0.5;
        let y = fy - 0.5;
        let x0 = x.floor();
        let y0 = y.floor();
        let tx = x - x0;
        let ty = y - y0;
        let ix = i32(x0);
        let iy = i32(y0);
        let a = s.test(r, self.depth(self.cx(ix), self.cy(iy)));
        let b = s.test(r, self.depth(self.cx(ix + 1), self.cy(iy)));
        let c = s.test(r, self.depth(self.cx(ix), self.cy(iy + 1)));
        let d = s.test(r, self.depth(self.cx(ix + 1), self.cy(iy + 1)));
        mix(mix(a, b, tx), mix(c, d, tx), ty)
    }

    // sampleCompareLevelZero is sampleCompare of mip level 0, for stages
    // other than fragment ones (CPU textures have one level).
    fn sampleCompareLevelZero(view self, SamplerCmp s, vec2 uv, f32 r) : f32 { self.sampleCompare(s, uv, r) }

    fn depth(view self, i32 x, i32 y) : f32 { self.depths[int(y) * int(self.w) + int(x)] }
    fn cx(view self, i32 i) : i32 { i.clampTo(0, self.w - 1) }
    fn cy(view self, i32 i) : i32 { i.clampTo(0, self.h - 1) }
}

// Rgba8 is a color as four bytes. As a field of a vertex struct it is a
// normalized 8-bit attribute (4 bytes in the vertex buffer); shader code
// reads it with toVec4().
struct Rgba8 {
    u8 r;
    u8 g;
    u8 b;
    u8 a;
}

impl Rgba8 {
    fn new(u8 r, u8 g, u8 b, u8 a) : Rgba8 { Rgba8 { r: r, g: g, b: b, a: a } }
    // toVec4 is the color with each channel scaled to 0..1.
    fn toVec4(self) : vec4 {
        vec4(f32(self.r) / 255.0, f32(self.g) / 255.0, f32(self.b) / 255.0, f32(self.a) / 255.0)
    }
}

// discard ends a fragment invocation without writing its outputs. On the
// CPU it panics.
fn discard() : never { panic("fragment discarded") }

// ddx, ddy and fwidth are screen-space derivatives of x (f32 or vec2 to
// vec4) in fragment stages: how much x changes to the next pixel right
// (ddx) and down (ddy), and abs(ddx(x)) + abs(ddy(x)). On the CPU, where
// there are no neighbouring pixels, they are 0.
fn ddx<T>(T x) : T { x - x }
fn ddy<T>(T x) : T { x - x }
fn fwidth<T>(T x) : T { x - x }

// ---------------------------------------------------------------- math

@cname("expf") @link("libm.so.6") extern c fn cexpf(f32 x) : f32;
@cname("exp2f") @link("libm.so.6") extern c fn cexp2f(f32 x) : f32;
@cname("logf") @link("libm.so.6") extern c fn clogf(f32 x) : f32;
@cname("log2f") @link("libm.so.6") extern c fn clog2f(f32 x) : f32;
@cname("truncf") @link("libm.so.6") extern c fn ctruncf(f32 x) : f32;
@cname("atanf") @link("libm.so.6") extern c fn catanf(f32 x) : f32;

fn fract(f32 x) : f32 { x - x.floor() }
fn mix(f32 a, f32 b, f32 t) : f32 { a + (b - a) * t }
fn step(f32 edge, f32 x) : f32 { x < edge ? 0.0 : 1.0 }
fn smoothstep(f32 e0, f32 e1, f32 x) : f32 {
    let t = ((x - e0) / (e1 - e0)).clampTo(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}
fn saturate(f32 x) : f32 { x.clampTo(0.0, 1.0) }
fn exp(f32 x) : f32 { cexpf(x) }
fn exp2(f32 x) : f32 { cexp2f(x) }
fn ln(f32 x) : f32 { clogf(x) }
fn log2(f32 x) : f32 { clog2f(x) }
fn inverseSqrt(f32 x) : f32 { 1.0 / core.fsqrt(x) }
fn atan(f32 x) : Angle { Angle { radians: catanf(x) } }

fn trunc(f32 x) : f32 { x.trunc() }

impl vec2 {
    fn floor(self) : vec2 { vec2(self.x.floor(), self.y.floor()) }
    fn ceil(self) : vec2 { vec2(self.x.ceil(), self.y.ceil()) }
    fn round(self) : vec2 { vec2(self.x.round(), self.y.round()) }
    fn fract(self) : vec2 { self - self.floor() }
    fn sqrt(self) : vec2 { vec2(core.fsqrt(self.x), core.fsqrt(self.y)) }
    fn clamp(self, vec2 lo, vec2 hi) : vec2 { self.max(lo).min(hi) }
    fn saturate(self) : vec2 { self.clamp(vec2(0.0), vec2(1.0)) }
    fn step(self, vec2 x) : vec2 { vec2(step(self.x, x.x), step(self.y, x.y)) }
}

impl vec3 {
    fn floor(self) : vec3 { vec3(self.x.floor(), self.y.floor(), self.z.floor()) }
    fn ceil(self) : vec3 { vec3(self.x.ceil(), self.y.ceil(), self.z.ceil()) }
    fn round(self) : vec3 { vec3(self.x.round(), self.y.round(), self.z.round()) }
    fn fract(self) : vec3 { self - self.floor() }
    fn sqrt(self) : vec3 { vec3(core.fsqrt(self.x), core.fsqrt(self.y), core.fsqrt(self.z)) }
    fn clamp(self, vec3 lo, vec3 hi) : vec3 { self.max(lo).min(hi) }
    fn saturate(self) : vec3 { self.clamp(vec3(0.0), vec3(1.0)) }
    fn step(self, vec3 x) : vec3 { vec3(step(self.x, x.x), step(self.y, x.y), step(self.z, x.z)) }
    fn reflect(self, vec3 n) : vec3 { self - n * (2.0 * n.dot(self)) }
}

impl vec4 {
    fn new(vec2 xy, f32 z, f32 w) : vec4 { vec4 { x: xy.x, y: xy.y, z: z, w: w } }
    fn floor(self) : vec4 { vec4(self.x.floor(), self.y.floor(), self.z.floor(), self.w.floor()) }
    fn ceil(self) : vec4 { vec4(self.x.ceil(), self.y.ceil(), self.z.ceil(), self.w.ceil()) }
    fn round(self) : vec4 { vec4(self.x.round(), self.y.round(), self.z.round(), self.w.round()) }
    fn fract(self) : vec4 { self - self.floor() }
    fn sqrt(self) : vec4 { vec4(core.fsqrt(self.x), core.fsqrt(self.y), core.fsqrt(self.z), core.fsqrt(self.w)) }
    fn clamp(self, vec4 lo, vec4 hi) : vec4 { self.max(lo).min(hi) }
    fn saturate(self) : vec4 { self.clamp(vec4(0.0), vec4(1.0)) }
    fn step(self, vec4 x) : vec4 { vec4(step(self.x, x.x), step(self.y, x.y), step(self.z, x.z), step(self.w, x.w)) }
}

// ---------------------------------------------------------------- f16

// f16 is an IEEE 754 half-precision float: 1 sign bit, 5 exponent bits,
// 10 fraction bits, to about 3 decimal digits from 6e-8 to 65504. Shader
// code reads and writes it in storage buffers (Slice<f16>) and workgroup
// memory and computes with it, on devices with shaderFloat16 (gfx's
// computeFeatures().float16). On the CPU each operation is computed in f32
// and rounded to the nearest f16, which gives the GPU's correctly rounded
// results. Build one with f16(x) from an f32, or f16.fromBits.
struct f16 {
    u16 bits;

    fn new(f32 x) : f16 { f16 { bits: halfBits(x) } }
    fn fromBits(u16 bits) : f16 { f16 { bits: bits } }
    fn toBits(self) : u16 { self.bits }
    fn toF32(self) : f32 { halfValue(self.bits) }
    fn opAdd(self, f16 o) : f16 { f16(self.toF32() + o.toF32()) }
    fn opSub(self, f16 o) : f16 { f16(self.toF32() - o.toF32()) }
    fn opMul(self, f16 o) : f16 { f16(self.toF32() * o.toF32()) }
    fn opDiv(self, f16 o) : f16 { f16(self.toF32() / o.toF32()) }
    fn opNeg(self) : f16 { f16 { bits: self.bits ^ 32768u16 } }
    fn opCmp(self, f16 o) : int {
        let a = self.toF32();
        let b = o.toF32();
        a < b ? -1 : a > b ? 1 : 0
    }
    fn min(self, f16 o) : f16 { o.toF32() < self.toF32() ? o : self }
    fn max(self, f16 o) : f16 { o.toF32() > self.toF32() ? o : self }
    fn abs(self) : f16 { f16 { bits: self.bits & 32767u16 } }

    fn format(view self, ref StrBuf b, str spec) { core.fmt(ref b, self.toF32(), spec); }
}

// halfBits rounds x to the nearest f16 (ties to even): its bits.
fn halfBits(f32 x) : u16 {
    let w = int(core.bitcast<u32>(x));
    let sign = (w >> 16) & 32768;
    let exp = (w >> 23) & 255;
    var mant = w & 8388607;
    if exp == 255 { return u16(sign | 31744 | (mant != 0 ? 512 : 0)); }
    let e = exp - 112;          // rebias 127 -> 15
    if e >= 31 { return u16(sign | 31744); }
    if e <= 0 {
        if e < -10 { return u16(sign); }
        mant = mant | 8388608;
        let shift = 14 - e;
        var h = mant >> shift;
        let rest = mant & ((1 << shift) - 1);
        let half = 1 << (shift - 1);
        if rest > half || (rest == half && (h & 1) != 0) { h += 1; }
        return u16(sign | h);
    }
    var h = (e << 10) | (mant >> 13);
    let rest = mant & 8191;
    if rest > 4096 || (rest == 4096 && (h & 1) != 0) { h += 1; }
    u16(sign | h)
}

// halfValue is the f32 of an f16's bits (exact).
fn halfValue(u16 bits) : f32 {
    let x = int(bits);
    let sign = (x & 32768) << 16;
    let exp = (x >> 10) & 31;
    let mant = x & 1023;
    if exp == 0 {
        let v = f32(mant) * 5.9604645e-8;      // 2^-24
        return sign != 0 ? -v : v;
    }
    if exp == 31 { return core.bitcast<f32>(u32.wrap(sign | 2139095040 | (mant << 13))); }
    core.bitcast<f32>(u32.wrap(sign | ((exp + 112) << 23) | (mant << 13)))
}

// packHalf2x16 packs v's x and y as two f16s, x in the low 16 bits.
fn packHalf2x16(vec2 v) : u32 { u32(halfBits(v.x)) | (u32(halfBits(v.y)) << 16) }

// unpackHalf2x16 is packHalf2x16's inverse.
fn unpackHalf2x16(u32 p) : vec2 { vec2(halfValue(u16(p & 65535u32)), halfValue(u16(p >> 16))) }

// ---------------------------------------------------------------- packed int8 dot products

// dot4I8Packed is the dot product of a and b as four signed 8-bit
// integers each (byte k is bits 8k..8k+7): OpSDotKHR, one instruction on
// GPUs with integerDotProduct4x8BitPackedSignedAccelerated (RDNA3's
// v_dot4_i32_iu8), plain integer code elsewhere.
fn dot4I8Packed(u32 a, u32 b) : i32 {
    var r = 0;
    for k in 0..4 { r += sbyte(a, k) * sbyte(b, k); }
    i32(r)
}

// dot4U8Packed is the dot product of four unsigned bytes each.
fn dot4U8Packed(u32 a, u32 b) : u32 {
    var r = 0;
    for k in 0..4 { r += ubyte(a, k) * ubyte(b, k); }
    u32(r)
}

// dot4I8U8Packed is the dot product of a's four signed bytes and b's
// four unsigned ones.
fn dot4I8U8Packed(u32 a, u32 b) : i32 {
    var r = 0;
    for k in 0..4 { r += sbyte(a, k) * ubyte(b, k); }
    i32(r)
}

// The Sat forms add the dot product to acc, clamped to the result type's
// range (OpSDotAccSatKHR); acc + dot4I8Packed(a, b) wraps instead, and is
// what a GEMM accumulates.
fn dot4I8PackedSat(u32 a, u32 b, i32 acc) : i32 { i32.clamp(int(acc) + int(dot4I8Packed(a, b))) }
fn dot4U8PackedSat(u32 a, u32 b, u32 acc) : u32 { u32.clamp(int(acc) + int(dot4U8Packed(a, b))) }
fn dot4I8U8PackedSat(u32 a, u32 b, i32 acc) : i32 { i32.clamp(int(acc) + int(dot4I8U8Packed(a, b))) }

fn sbyte(u32 x, int k) : int {
    let b = int((x >> u32(8 * k)) & 255u32);
    b >= 128 ? b - 256 : b
}

fn ubyte(u32 x, int k) : int { int((x >> u32(8 * k)) & 255u32) }

// ---------------------------------------------------------------- compute stages on the CPU

// Invocation is one invocation of a compute dispatch on the CPU: what its
// stage's @globalId, @localId, @groupId and @localIndex parameters get.
struct Invocation {
    ivec3 globalId;
    ivec3 localId;
    ivec3 groupId;
    i32 localIndex;
}

// cpuDispatch runs body for every invocation of groups workgroups of size
// invocations each on the CPU, as a GPU dispatch of a @compute stage of
// that workgroup size does, so that the stage's barriers, workgroup
// memory and subgroup operations work there too:
//
//     var tile = List<f32>();                        // a @workgroup(256) MutSlice<f32>
//     for i in 0..256 { ref tile.push(0.0); }
//     cpuDispatch(ivec3(n / 16, n / 16, 1), ivec3(16, 16, 1), inv =>
//         gemm(inv.localId, inv.groupId, p, a.asSlice(), b.asSlice(), c.asMutSlice(), tile.asMutSlice()));
//
// A workgroup's invocations run one at a time, in localIndex order, each
// until it waits: at workgroupBarrier() until every invocation of the
// workgroup that has not returned is there, at a subgroup operation until
// the rest of its subgroup is. Workgroups run one after another, so one
// list serves as a @workgroup buffer for all of them (a GPU gives each
// workgroup its own, uninitialized). Subgroups are subgroupSize
// consecutive invocations by localIndex (32, or the last argument), and subgroup
// operations assume subgroup-uniform control flow: every running
// invocation of the subgroup reaches the same one. Invocations that wait
// for each other in a way no GPU could (some at a barrier, others at a
// subgroup operation) panic. One dispatch runs at a time in a process;
// a second waits for the first. Works natively and in the IR interpreter
// (bic run --interp).
fn cpuDispatch(ivec3 groups, ivec3 size, fn(Invocation) body, int subgroupSize = 32) unsafe {
    if size.x < 1 || size.y < 1 || size.z < 1 { panic("cpuDispatch: workgroup size {size} is not positive"); }
    if subgroupSize < 1 { panic("cpuDispatch: subgroup size {subgroupSize} is not positive"); }
    let n = int(size.x) * int(size.y) * int(size.z);
    let lock = core.static<int>("std.core.cpuDispatchLock");
    while !core.atomicCas(lock, 0, 1) { yieldNow(); }
    defer core.atomicStore(lock, 0);
    let st = mem.alloc<CpuDispatch>(1);
    mem.write(st, 0, CpuDispatch {
        size: size, group: ivec3(0, 0, 0), n: n, sg: subgroupSize, current: 0, state: List<int>(), rounds: List<int>(),
        slots: List<List<u8>>(), took: List<bool>(), tasks: List<Task<void>>(), resume: List<Chan<int>>(), back: Chan<int>(1),
    });
    for i in 0..2 * n {
        ref st[0].slots.push(List<u8>());
        ref st[0].took.push(false);
    }
    core.static<*CpuDispatch>("std.core.cpuDispatch")[0] = st;
    for gz in 0..int(groups.z) {
        for gy in 0..int(groups.y) {
            for gx in 0..int(groups.x) {
                st[0].group = ivec3(i32(gx), i32(gy), i32(gz));
                cpuRunGroup(st, body);
            }
        }
    }
    core.static<*CpuDispatch>("std.core.cpuDispatch")[0] = mem.null<CpuDispatch>();
    let done = mem.read(st, 0);
    mem.free(st);
}

const CPU_READY = 0;
const CPU_BARRIER = 1;
const CPU_SUBGROUP = 2;
const CPU_DONE = 3;

// CpuDispatch is the state of the dispatch cpuDispatch runs.
struct CpuDispatch {
    ivec3 size;
    ivec3 group;
    int n;                       // invocations per workgroup
    int sg;                      // subgroup size
    int current;                 // the invocation running
    List<int> state;             // each invocation's CPU_*
    List<int> rounds;            // each subgroup's operations so far
    List<List<u8>> slots;        // [bank * n + i]: the value invocation i gave its subgroup's operation
    List<bool> took;             // [bank * n + i]: i took part in that operation
    // native coroutines: one task per invocation, resumed through its channel
    List<Task<void>> tasks;
    List<Chan<int>> resume;
    Chan<int> back;
}

// cpuRunGroup runs st's workgroup to its end.
fn cpuRunGroup(*CpuDispatch st, fn(Invocation) body) unsafe {
    let n = st[0].n;
    let sg = st[0].sg;
    let nsg = (n + sg - 1) / sg;
    ref st[0].state.clear();
    ref st[0].rounds.clear();
    for i in 0..n { ref st[0].state.push(CPU_READY); }
    for g in 0..nsg { ref st[0].rounds.push(0); }
    var cos = List<int>();
    for i in 0..n { ref cos.push(cpuCoStart(body, i)); }
    var left = n;
    while left > 0 {
        for i in 0..n {
            if st[0].state[i] != CPU_READY { continue; }
            st[0].current = i;
            if !cpuCoResume(cos[i]) {
                st[0].state[i] = CPU_DONE;
                left -= 1;
            }
        }
        if left == 0 { break; }
        // the subgroups whose running invocations all wait at an operation go on
        var released = false;
        for g in 0..nsg {
            var running = 0;
            var waiting = 0;
            let lo = g * sg;
            let hi = lo + sg < n ? lo + sg : n;
            for i in lo..hi {
                if st[0].state[i] != CPU_DONE { running += 1; }
                if st[0].state[i] == CPU_SUBGROUP { waiting += 1; }
            }
            if running == 0 || waiting != running { continue; }
            let bank = st[0].rounds[g] % 2;
            for i in lo..hi {
                st[0].took[bank * n + i] = st[0].state[i] == CPU_SUBGROUP;
                if st[0].state[i] == CPU_SUBGROUP { st[0].state[i] = CPU_READY; }
            }
            st[0].rounds[g] += 1;
            released = true;
        }
        if released { continue; }
        // the workgroup barrier, once every running invocation is at it
        var all = true;
        for i in 0..n {
            if st[0].state[i] != CPU_DONE && st[0].state[i] != CPU_BARRIER { all = false; }
        }
        if !all {
            panic("cpuDispatch: the invocations of workgroup {st[0].group} wait for each other in a way a GPU can't run: some at a barrier, others at a subgroup operation");
        }
        for i in 0..n {
            if st[0].state[i] == CPU_BARRIER { st[0].state[i] = CPU_READY; }
        }
    }
    cpuCoFinish();
}

// cpuInvocation is invocation i of st's current workgroup.
fn cpuInvocation(*CpuDispatch st, int i) : Invocation unsafe {
    let s = st[0].size;
    let l = ivec3(i32(i % int(s.x)), i32((i / int(s.x)) % int(s.y)), i32(i / (int(s.x) * int(s.y))));
    let g = st[0].group;
    Invocation { globalId: ivec3(g.x * s.x + l.x, g.y * s.y + l.y, g.z * s.z + l.z), localId: l, groupId: g, localIndex: i32(i) }
}

// The coroutines cpuRunGroup runs the invocations as: natively a task
// each, resumed and waited for through channels, so one runs at a time;
// the IR interpreter runs them itself (it has no tasks), in place of
// these functions' bodies.

// cpuCoStart makes the coroutine of invocation i: a handle for cpuCoResume.
@noinline
fn cpuCoStart(fn(Invocation) body, int i) : int unsafe {
    let st = core.static<*CpuDispatch>("std.core.cpuDispatch")[0];
    let ch = Chan<int>(1);
    ref st[0].resume.push(ch);
    ref st[0].tasks.push(spawn cpuCoTask(body, i, ch, st[0].back));
    st[0].tasks.len() - 1
}

fn cpuCoTask(fn(Invocation) body, int i, Chan<int> resume, Chan<int> back) {
    let go = resume.recv();
    cpuCoEntry(body, i);
    back.send(1);
}

// cpuCoEntry runs invocation i (a coroutine's whole run).
@noinline
fn cpuCoEntry(fn(Invocation) body, int i) unsafe {
    let st = core.static<*CpuDispatch>("std.core.cpuDispatch")[0];
    body(cpuInvocation(st, i));
}

// cpuCoResume runs a coroutine until it waits (true) or ends (false).
@noinline
fn cpuCoResume(int co) : bool unsafe {
    let st = core.static<*CpuDispatch>("std.core.cpuDispatch")[0];
    st[0].resume[co].send(1);
    (st[0].back.recv() ?? 1) == 0
}

// cpuCoYield goes back to the coroutine's cpuCoResume.
@noinline
fn cpuCoYield() unsafe {
    let st = core.static<*CpuDispatch>("std.core.cpuDispatch")[0];
    let i = st[0].current;
    let r = st[0].resume[i];
    st[0].back.send(0);
    let go = r.recv();
}

// cpuCoFinish ends a workgroup's coroutines (they have all returned).
@noinline
fn cpuCoFinish() unsafe {
    let st = core.static<*CpuDispatch>("std.core.cpuDispatch")[0];
    for t in st[0].tasks { await t; }
    ref st[0].tasks.clear();
    ref st[0].resume.clear();
}

// cpuCurrent is the running dispatch; name() panics outside one.
fn cpuCurrent(str name) : *CpuDispatch unsafe {
    let st = core.static<*CpuDispatch>("std.core.cpuDispatch")[0];
    if mem.isNull(st) {
        panic("{name}() on the CPU works with the other invocations of a workgroup: run the stage through cpuDispatch");
    }
    st
}

// ---------------------------------------------------------------- barriers

// workgroupBarrier waits until every invocation of the workgroup has
// reached it, and makes their writes to workgroup memory visible to each
// other (GLSL's barrier(), HLSL's GroupMemoryBarrierWithGroupSync, MSL's
// threadgroup_barrier). Every invocation must reach the same barrier
// (uniform control flow): on a GPU anything else hangs or is undefined.
fn workgroupBarrier() unsafe {
    let st = cpuCurrent("workgroupBarrier");
    st[0].state[st[0].current] = CPU_BARRIER;
    cpuCoYield();
}

// storageBarrier is workgroupBarrier that also makes the workgroup's
// writes to storage buffers visible to each other.
fn storageBarrier() { workgroupBarrier(); }

// workgroupMemoryBarrier orders this invocation's workgroup memory
// accesses (GLSL's memoryBarrierShared) without waiting for the others;
// storageMemoryBarrier does for storage buffers too. Metal has no such
// barrier: there both wait as workgroupBarrier does, so call them where
// every invocation does. The CPU runs one invocation at a time, so they
// do nothing there.
fn workgroupMemoryBarrier() {}
fn storageMemoryBarrier() {}

// ---------------------------------------------------------------- subgroups

// A subgroup is the invocations a GPU runs in lockstep (a wave on AMD,
// a warp on NVIDIA, a SIMD-group on Apple): subgroupSize() of them,
// consecutive by localIndex, 32 or 64 on RDNA (@compute(.., subgroupSize:
// n) asks for one), 32 on NVIDIA. Its operations exchange values between
// those invocations without workgroup memory or barriers. Each one must
// be reached by every running invocation of the subgroup (subgroup-uniform
// control flow). Compute stages only; on Vulkan 1.1 with the device's
// subgroupSupportedOperations (gfx's computeFeatures()), on Metal through
// SIMD-group functions, not on Direct3D's shader model 5.0. f16 and 8- and
// 16-bit values need shaderSubgroupExtendedTypes.

// subgroupSize is the invocations in a subgroup.
fn subgroupSize() : i32 unsafe { i32(cpuCurrent("subgroupSize")[0].sg) }

// subgroupInvocationId is this invocation's lane in its subgroup, 0 to subgroupSize() - 1.
fn subgroupInvocationId() : i32 unsafe {
    let st = cpuCurrent("subgroupInvocationId");
    i32(st[0].current % st[0].sg)
}

// subgroupId is this invocation's subgroup in the workgroup.
fn subgroupId() : i32 unsafe {
    let st = cpuCurrent("subgroupId");
    i32(st[0].current / st[0].sg)
}

// numSubgroups is the subgroups in a workgroup.
fn numSubgroups() : i32 unsafe {
    let st = cpuCurrent("numSubgroups");
    i32((st[0].n + st[0].sg - 1) / st[0].sg)
}

// cpuSwap gives x to this invocation's subgroup and waits until every
// running invocation of the subgroup has given its value; then cpuLane
// reads them.
fn cpuSwap<T>(T x, str name) : *CpuDispatch unsafe {
    let st = cpuCurrent(name);
    let i = st[0].current;
    let bank = st[0].rounds[i / st[0].sg] % 2;
    var v = x;
    let p = mem.cast<u8>(mem.addr(v));
    var slot = mem.take(st[0].slots[bank * st[0].n + i]);
    ref slot.clear();
    for k in 0..sizeof(T) { ref slot.push(p[k]); }
    st[0].slots[bank * st[0].n + i] = slot;
    st[0].state[i] = CPU_SUBGROUP;
    cpuCoYield();
    st
}

// cpuLanes is the range of invocations of the running invocation's subgroup.
fn cpuLanes(*CpuDispatch st) : (int, int) unsafe {
    let lo = st[0].current / st[0].sg * st[0].sg;
    let hi = lo + st[0].sg;
    (lo, hi < st[0].n ? hi : st[0].n)
}

// cpuTook says whether invocation j took part in the operation just done.
fn cpuTook(*CpuDispatch st, int j) : bool unsafe {
    let bank = (st[0].rounds[st[0].current / st[0].sg] + 1) % 2;
    st[0].took[bank * st[0].n + j]
}

// cpuLane is the value invocation j gave the operation just done.
fn cpuLane<T>(*CpuDispatch st, int j) : T unsafe {
    let bank = (st[0].rounds[st[0].current / st[0].sg] + 1) % 2;
    var T v;
    let p = mem.cast<u8>(mem.addr(v));
    let slot = st[0].slots[bank * st[0].n + j];
    for k in 0..sizeof(T) { p[k] = slot[k]; }
    v
}

// subgroupAdd is the sum of x over the subgroup's invocations (i32, u32,
// f32, f16, vec2-vec4; the 8- and 16-bit integers). Float sums are added
// in an order of the GPU's own, so their last bits may differ from the
// CPU's, which adds in lane order.
fn subgroupAdd<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupAdd");
    let (lo, hi) = cpuLanes(st);
    var T r;
    var first = true;
    for j in lo..hi {
        if !cpuTook(st, j) { continue; }
        let v = cpuLane<T>(st, j);
        if first { r = v; first = false; } else { r = r + v; }
    }
    r
}

// subgroupMin and subgroupMax are the smallest and largest x in the subgroup.
fn subgroupMin<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupMin");
    let (lo, hi) = cpuLanes(st);
    var r = x;
    for j in lo..hi {
        if cpuTook(st, j) { r = r.min(cpuLane<T>(st, j)); }
    }
    r
}

fn subgroupMax<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupMax");
    let (lo, hi) = cpuLanes(st);
    var r = x;
    for j in lo..hi {
        if cpuTook(st, j) { r = r.max(cpuLane<T>(st, j)); }
    }
    r
}

// subgroupAnd, subgroupOr and subgroupXor combine an integer's bits over the subgroup.
fn subgroupAnd<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupAnd");
    let (lo, hi) = cpuLanes(st);
    var r = x;
    for j in lo..hi {
        if cpuTook(st, j) { r = r & cpuLane<T>(st, j); }
    }
    r
}

fn subgroupOr<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupOr");
    let (lo, hi) = cpuLanes(st);
    var r = x;
    for j in lo..hi {
        if cpuTook(st, j) { r = r | cpuLane<T>(st, j); }
    }
    r
}

fn subgroupXor<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupXor");
    let (lo, hi) = cpuLanes(st);
    var T r;
    for j in lo..hi {
        if cpuTook(st, j) { r = r ^ cpuLane<T>(st, j); }
    }
    r
}

// subgroupInclusiveAdd is the sum of x over the lanes up to and
// including this one; subgroupExclusiveAdd over the lanes before it (0
// for the first): a prefix sum, for compacting a subgroup's results.
fn subgroupInclusiveAdd<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupInclusiveAdd");
    let (lo, hi) = cpuLanes(st);
    var T r;
    var first = true;
    for j in lo..st[0].current + 1 {
        if !cpuTook(st, j) { continue; }
        let v = cpuLane<T>(st, j);
        if first { r = v; first = false; } else { r = r + v; }
    }
    r
}

fn subgroupExclusiveAdd<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupExclusiveAdd");
    let (lo, hi) = cpuLanes(st);
    var T r;
    var first = true;
    for j in lo..st[0].current {
        if !cpuTook(st, j) { continue; }
        let v = cpuLane<T>(st, j);
        if first { r = v; first = false; } else { r = r + v; }
    }
    r
}

// subgroupBroadcast is lane's x (the same lane in every invocation);
// subgroupBroadcastFirst the lowest running lane's.
fn subgroupBroadcast<T>(T x, i32 lane) : T unsafe {
    let st = cpuSwap(x, "subgroupBroadcast");
    let (lo, hi) = cpuLanes(st);
    let j = lo + int(lane);
    var T r;
    if j < hi && cpuTook(st, j) { r = cpuLane<T>(st, j); }
    r
}

fn subgroupBroadcastFirst<T>(T x) : T unsafe {
    let st = cpuSwap(x, "subgroupBroadcastFirst");
    let (lo, hi) = cpuLanes(st);
    for j in lo..hi {
        if cpuTook(st, j) { return cpuLane<T>(st, j); }
    }
    x
}

// subgroupShuffle is the x of the given lane (any lane, a different one
// per invocation); subgroupShuffleXor the x of lane (this lane ^ mask),
// the butterfly a reduction by hand or a transpose takes.
fn subgroupShuffle<T>(T x, i32 lane) : T unsafe {
    let st = cpuSwap(x, "subgroupShuffle");
    let (lo, hi) = cpuLanes(st);
    let j = lo + int(lane);
    var T r;
    if j >= lo && j < hi && cpuTook(st, j) { r = cpuLane<T>(st, j); }
    r
}

fn subgroupShuffleXor<T>(T x, i32 mask) : T unsafe {
    let st = cpuSwap(x, "subgroupShuffleXor");
    let (lo, hi) = cpuLanes(st);
    let j = lo + ((st[0].current - lo) ^ int(mask));
    var T r;
    if j >= lo && j < hi && cpuTook(st, j) { r = cpuLane<T>(st, j); }
    r
}

// subgroupBallot is a bit per lane, set where b is true: lane k is bit k
// % 32 of word k / 32. subgroupBallotCount counts those lanes,
// subgroupAll says whether b is true in every lane and subgroupAny in any.
fn subgroupBallot(bool b) : [4]u32 unsafe {
    let st = cpuSwap(b, "subgroupBallot");
    let (lo, hi) = cpuLanes(st);
    var [4]u32 r;
    for j in lo..hi {
        if cpuTook(st, j) && cpuLane<bool>(st, j) {
            let k = j - lo;
            r[k / 32] = r[k / 32] | (1u32 << u32(k % 32));
        }
    }
    r
}

fn subgroupBallotCount(bool b) : i32 unsafe {
    let st = cpuSwap(b, "subgroupBallotCount");
    let (lo, hi) = cpuLanes(st);
    var n = 0;
    for j in lo..hi {
        if cpuTook(st, j) && cpuLane<bool>(st, j) { n += 1; }
    }
    i32(n)
}

fn subgroupAll(bool b) : bool unsafe {
    let st = cpuSwap(b, "subgroupAll");
    let (lo, hi) = cpuLanes(st);
    for j in lo..hi {
        if cpuTook(st, j) && !cpuLane<bool>(st, j) { return false; }
    }
    true
}

fn subgroupAny(bool b) : bool unsafe {
    let st = cpuSwap(b, "subgroupAny");
    let (lo, hi) = cpuLanes(st);
    for j in lo..hi {
        if cpuTook(st, j) && cpuLane<bool>(st, j) { return true; }
    }
    false
}

// subgroupElect is true in exactly one running lane: the lowest.
fn subgroupElect() : bool unsafe {
    let st = cpuSwap(true, "subgroupElect");
    let (lo, hi) = cpuLanes(st);
    for j in lo..hi {
        if cpuTook(st, j) { return j == st[0].current; }
    }
    false
}

// ---------------------------------------------------------------- cooperative matrices

// Cooperative matrices are matrix tiles a subgroup holds and multiplies
// together on the GPU's matrix units (RDNA3's WMMA, NVIDIA's tensor
// cores, Intel's XMX): VK_KHR_cooperative_matrix, Vulkan only. A matrix
// is spread over the subgroup's invocations, so every operation on one
// is done by the whole subgroup together (subgroup-uniform control flow).
//
// CoopMatA<E, S> is the left operand of a multiply (M x K), CoopMatB<E, S>
// the right (K x N), CoopMatAcc<E, S> the accumulator (M x N). E is the
// element type (f16, f32, i8, u8, i16, u16, i32, u32) and S the shape,
// [rows][columns]E:
//
//     type TileA = CoopMatA<f16, [16][16]f16>;
//     type TileB = CoopMatB<f16, [16][16]f16>;
//     type Acc = CoopMatAcc<f32, [16][16]f32>;
//
//     var acc = Acc.zero();
//     for k in 0..kTiles {
//         let a = TileA.load(tileA, k * 16, 256, CoopLayout.RowMajor);   // a @workgroup buffer or a storage buffer
//         let b = TileB.load(weights, k * 16 * n + col, n, CoopLayout.RowMajor);
//         acc = acc.mulAdd(a, b);                                          // a * b + acc
//     }
//     acc.store(out, row * n + col, n, CoopLayout.RowMajor);
//
// Which shapes and types a device multiplies is its own (gfx's
// computeFeatures().coopShapes: 16x16x16 of f16 into f16 or f32 and of
// i8/u8 into i32 on RDNA3); a pipeline that needs another is refused.
// Element access (len, get, with) reaches this invocation's share of
// the elements in an order of the device's own: use it for operations
// that treat every element alike (scaling, an activation, a conversion).
// On the CPU (cpuDispatch) each invocation holds the whole matrix and
// owns len() consecutive elements of it by lane, row-major; mulAdd
// gathers the subgroup's elements first.

enum CoopLayout { RowMajor, ColMajor }

struct CoopMatA<E, S> { S m; }
struct CoopMatB<E, S> { S m; }
struct CoopMatAcc<E, S> { S m; }

impl<E, S> CoopMatA<E, S> {
    // load reads the matrix from buf, element (r, c) at offset + r * stride
    // + c (RowMajor) or offset + c * stride + r (ColMajor).
    fn load(Slice<E> buf, int offset, int stride, CoopLayout layout) : CoopMatA<E, S> {
        var S m;
        coopRead(ref m, buf, offset, stride, layout);
        CoopMatA<E, S> { m: m }
    }
    fn zero() : CoopMatA<E, S> { var S m; CoopMatA<E, S> { m: m } }
    fn fill(E v) : CoopMatA<E, S> {
        var S m;
        coopFill(ref m, v);
        CoopMatA<E, S> { m: m }
    }
    fn store(view self, MutSlice<E> buf, int offset, int stride, CoopLayout layout) { coopWrite(self.m, buf, offset, stride, layout); }
    fn len(view self) : int { coopLen(self.m) }
    fn get(view self, int i) : E { coopGet(self.m, i) }
    fn with(view self, int i, E v) : CoopMatA<E, S> { CoopMatA<E, S> { m: coopWith(self.m, i, v) } }
    fn scale(view self, E s) : CoopMatA<E, S> { CoopMatA<E, S> { m: coopScale(self.m, s) } }
    fn opAdd(self, CoopMatA<E, S> o) : CoopMatA<E, S> { CoopMatA<E, S> { m: coopAdd(self.m, o.m) } }
    fn opSub(self, CoopMatA<E, S> o) : CoopMatA<E, S> { CoopMatA<E, S> { m: coopSub(self.m, o.m) } }
    fn opMul(self, CoopMatA<E, S> o) : CoopMatA<E, S> { CoopMatA<E, S> { m: coopMul(self.m, o.m) } }
    fn opNeg(self) : CoopMatA<E, S> { CoopMatA<E, S> { m: coopNeg(self.m) } }
    // convert is m with each element converted to E (the same shape and use).
    fn convert<F, T>(CoopMatA<F, T> m) : CoopMatA<E, S> {
        var S r;
        coopConvert(ref r, m.m);
        CoopMatA<E, S> { m: r }
    }
}

impl<E, S> CoopMatB<E, S> {
    fn load(Slice<E> buf, int offset, int stride, CoopLayout layout) : CoopMatB<E, S> {
        var S m;
        coopRead(ref m, buf, offset, stride, layout);
        CoopMatB<E, S> { m: m }
    }
    fn zero() : CoopMatB<E, S> { var S m; CoopMatB<E, S> { m: m } }
    fn fill(E v) : CoopMatB<E, S> {
        var S m;
        coopFill(ref m, v);
        CoopMatB<E, S> { m: m }
    }
    fn store(view self, MutSlice<E> buf, int offset, int stride, CoopLayout layout) { coopWrite(self.m, buf, offset, stride, layout); }
    fn len(view self) : int { coopLen(self.m) }
    fn get(view self, int i) : E { coopGet(self.m, i) }
    fn with(view self, int i, E v) : CoopMatB<E, S> { CoopMatB<E, S> { m: coopWith(self.m, i, v) } }
    fn scale(view self, E s) : CoopMatB<E, S> { CoopMatB<E, S> { m: coopScale(self.m, s) } }
    fn opAdd(self, CoopMatB<E, S> o) : CoopMatB<E, S> { CoopMatB<E, S> { m: coopAdd(self.m, o.m) } }
    fn opSub(self, CoopMatB<E, S> o) : CoopMatB<E, S> { CoopMatB<E, S> { m: coopSub(self.m, o.m) } }
    fn opMul(self, CoopMatB<E, S> o) : CoopMatB<E, S> { CoopMatB<E, S> { m: coopMul(self.m, o.m) } }
    fn opNeg(self) : CoopMatB<E, S> { CoopMatB<E, S> { m: coopNeg(self.m) } }
    fn convert<F, T>(CoopMatB<F, T> m) : CoopMatB<E, S> {
        var S r;
        coopConvert(ref r, m.m);
        CoopMatB<E, S> { m: r }
    }
}

impl<E, S> CoopMatAcc<E, S> {
    fn load(Slice<E> buf, int offset, int stride, CoopLayout layout) : CoopMatAcc<E, S> {
        var S m;
        coopRead(ref m, buf, offset, stride, layout);
        CoopMatAcc<E, S> { m: m }
    }
    fn zero() : CoopMatAcc<E, S> { var S m; CoopMatAcc<E, S> { m: m } }
    fn fill(E v) : CoopMatAcc<E, S> {
        var S m;
        coopFill(ref m, v);
        CoopMatAcc<E, S> { m: m }
    }
    fn store(view self, MutSlice<E> buf, int offset, int stride, CoopLayout layout) { coopWrite(self.m, buf, offset, stride, layout); }
    fn len(view self) : int { coopLen(self.m) }
    fn get(view self, int i) : E { coopGet(self.m, i) }
    fn with(view self, int i, E v) : CoopMatAcc<E, S> { CoopMatAcc<E, S> { m: coopWith(self.m, i, v) } }
    fn scale(view self, E s) : CoopMatAcc<E, S> { CoopMatAcc<E, S> { m: coopScale(self.m, s) } }
    fn opAdd(self, CoopMatAcc<E, S> o) : CoopMatAcc<E, S> { CoopMatAcc<E, S> { m: coopAdd(self.m, o.m) } }
    fn opSub(self, CoopMatAcc<E, S> o) : CoopMatAcc<E, S> { CoopMatAcc<E, S> { m: coopSub(self.m, o.m) } }
    fn opMul(self, CoopMatAcc<E, S> o) : CoopMatAcc<E, S> { CoopMatAcc<E, S> { m: coopMul(self.m, o.m) } }
    fn opNeg(self) : CoopMatAcc<E, S> { CoopMatAcc<E, S> { m: coopNeg(self.m) } }
    fn convert<F, T>(CoopMatAcc<F, T> m) : CoopMatAcc<E, S> {
        var S r;
        coopConvert(ref r, m.m);
        CoopMatAcc<E, S> { m: r }
    }

    // mulAdd is a * b + self: A is M x K, B K x N and the accumulator M x
    // N. Floats (f16 or f32 into f16 or f32) or integers (8- to 32-bit
    // into i32 or u32); signed elements are read as signed.
    fn mulAdd<EA, SA, EB, SB>(view self, CoopMatA<EA, SA> a, CoopMatB<EB, SB> b) : CoopMatAcc<E, S> unsafe {
        // the subgroup's elements: each lane's own share of each matrix
        let st = cpuSwap(CoopTriple<SA, SB, S> { a: a.m, b: b.m, c: self.m }, "mulAdd");
        let (lo, hi) = cpuLanes(st);
        var full = CoopTriple<SA, SB, S> { a: a.m, b: b.m, c: self.m };
        for j in lo..hi {
            if !cpuTook(st, j) { continue; }
            let t = cpuLane<CoopTriple<SA, SB, S>>(st, j);
            coopTake(ref full.a, t.a, j - lo, hi - lo);
            coopTake(ref full.b, t.b, j - lo, hi - lo);
            coopTake(ref full.c, t.c, j - lo, hi - lo);
        }
        var S r;
        let m = r.len;
        let n = r[0].len;
        let kk = full.a[0].len;
        for i in 0..m {
            for j in 0..n {
                var acc = full.c[i][j].coopWide();
                for k in 0..kk { acc = acc + full.a[i][k].coopWide() * full.b[k][j].coopWide(); }
                r[i][j] = r[i][j].coopNarrow(acc);
            }
        }
        CoopMatAcc<E, S> { m: r }
    }
}

struct CoopTriple<A, B, C> {
    A a;
    B b;
    C c;
}

// coopShare is the elements (first, count) a lane of the running
// dispatch owns in a matrix of rows x cols: count consecutive ones,
// row-major, by lane.
fn coopShare(int rows, int cols) : (int, int) unsafe {
    let st = cpuCurrent("cooperative matrix");
    let n = rows * cols;
    if n % st[0].sg != 0 { panic("cooperative matrix: {rows}x{cols} elements don't divide among a subgroup of {st[0].sg}"); }
    let k = n / st[0].sg;
    (st[0].current % st[0].sg * k, k)
}

fn coopTake<S>(ref S m, view S from, int lane, int lanes) {
    let rows = m.len;
    let cols = m[0].len;
    let k = rows * cols / lanes;
    for f in lane * k..(lane + 1) * k { m[f / cols][f % cols] = from[f / cols][f % cols]; }
}

fn coopRead<S, E>(ref S m, Slice<E> buf, int offset, int stride, CoopLayout layout) {
    for r in 0..m.len {
        for c in 0..m[0].len {
            m[r][c] = layout == CoopLayout.RowMajor ? buf[offset + r * stride + c] : buf[offset + c * stride + r];
        }
    }
}

fn coopWrite<S, E>(view S m, MutSlice<E> buf, int offset, int stride, CoopLayout layout) unsafe {
    let cols = m[0].len;
    let (first, k) = coopShare(m.len, cols);
    var b = buf;
    for f in first..first + k {
        let r = f / cols;
        let c = f % cols;
        if layout == CoopLayout.RowMajor { b[offset + r * stride + c] = m[r][c]; } else { b[offset + c * stride + r] = m[r][c]; }
    }
}

fn coopFill<S, E>(ref S m, E v) {
    for r in 0..m.len {
        for c in 0..m[0].len { m[r][c] = v; }
    }
}

fn coopLen<S>(view S m) : int unsafe {
    let (first, k) = coopShare(m.len, m[0].len);
    k
}

fn coopGet<S, E>(view S m, int i) : E unsafe {
    let (first, k) = coopShare(m.len, m[0].len);
    if i < 0 || i >= k { panic("cooperative matrix element {i} of {k}"); }
    let f = first + i;
    m[f / m[0].len][f % m[0].len]
}

fn coopWith<S, E>(S m, int i, E v) : S unsafe {
    let (first, k) = coopShare(m.len, m[0].len);
    if i < 0 || i >= k { panic("cooperative matrix element {i} of {k}"); }
    let f = first + i;
    var r = m;
    r[f / m[0].len][f % m[0].len] = v;
    r
}

fn coopScale<S, E>(S m, E s) : S {
    var r = m;
    for i in 0..m.len {
        for j in 0..m[0].len { r[i][j] = m[i][j] * s; }
    }
    r
}

fn coopAdd<S>(S a, S b) : S {
    var r = a;
    for i in 0..a.len {
        for j in 0..a[0].len { r[i][j] = a[i][j] + b[i][j]; }
    }
    r
}

fn coopSub<S>(S a, S b) : S {
    var r = a;
    for i in 0..a.len {
        for j in 0..a[0].len { r[i][j] = a[i][j] - b[i][j]; }
    }
    r
}

fn coopMul<S>(S a, S b) : S {
    var r = a;
    for i in 0..a.len {
        for j in 0..a[0].len { r[i][j] = a[i][j] * b[i][j]; }
    }
    r
}

fn coopNeg<S>(S a) : S {
    var r = a;
    for i in 0..a.len {
        for j in 0..a[0].len { r[i][j] = -a[i][j]; }
    }
    r
}

fn coopConvert<S, T>(ref S r, view T m) {
    for i in 0..r.len {
        for j in 0..r[0].len { r[i][j] = r[i][j].coopNarrow(m[i][j].coopWide()); }
    }
}

// coopWide widens an element for multiplying and adding (floats to f32,
// integers to int); like.coopNarrow(v) is v as like's type, rounded, or
// wrapped as the GPU's conversions do.
impl f16 {
    priv fn coopWide(self) : f32 { self.toF32() }
    priv fn coopNarrow(self, f32 v) : f16 { f16(v) }
}

impl f32 {
    priv fn coopWide(self) : f32 { self }
    priv fn coopNarrow(self, f32 v) : f32 { v }
}

impl i8 {
    priv fn coopWide(self) : int { int(self) }
    priv fn coopNarrow(self, int v) : i8 { i8.wrap(v) }
}

impl u8 {
    priv fn coopWide(self) : int { int(self) }
    priv fn coopNarrow(self, int v) : u8 { u8.wrap(v) }
}

impl i16 {
    priv fn coopWide(self) : int { int(self) }
    priv fn coopNarrow(self, int v) : i16 { i16.wrap(v) }
}

impl u16 {
    priv fn coopWide(self) : int { int(self) }
    priv fn coopNarrow(self, int v) : u16 { u16.wrap(v) }
}

impl i32 {
    priv fn coopWide(self) : int { int(self) }
    priv fn coopNarrow(self, int v) : i32 { i32.wrap(v) }
}

impl u32 {
    priv fn coopWide(self) : int { int(self) }
    priv fn coopNarrow(self, int v) : u32 { u32.wrap(v) }
}
