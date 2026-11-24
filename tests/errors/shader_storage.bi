// error: shader shadeImg: parameter img: a StorageImage2D is written by compute stages; a fragment stage reads images as textures (Texture2D)
// error: shader readColor: StorageImage2D<vec4>.load is not available: Direct3D's shader model 5.0 loads storage images of single 32-bit texels only
// error: shader countRo: atomicAdd writes the storage buffer counts, which is read-only here
// error: shader signedImg: StorageImage2D<i32>: a storage image's texels are vec4 (Rgba8, Rgba16F or Rgba32F images), f32 (R32F) or u32 (R32U)
struct Out { @position vec4 pos; vec4 color; }

@fragment
fn shadeImg(Out o, StorageImage2D<u32> img) : vec4 { o.color }

@compute(1)
fn readColor(@globalId ivec3 id, StorageImage2D<vec4> img) {
    img.store(id.xy, img.load(id.xy) * 2.0);
}

@compute(1)
fn countRo(@globalId ivec3 id, view MutSlice<u32> counts) {
    counts.atomicAdd(0, 1u32);
}

@compute(1)
fn signedImg(@globalId ivec3 id, StorageImage2D<i32> img) {
    img.store(id.xy, 1i32);
}

fn main() {}
