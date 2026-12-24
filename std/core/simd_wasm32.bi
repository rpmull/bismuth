// simd on wasm32 (simd.bi): simd128's v128 is the 16-byte types' unit, its
// swizzle u8x16.shuffle. The 32-byte types are pairs of v128s, which gain
// nothing over the 16-byte ones: native() is false.
priv const SIMD_NEON = false;
priv const SIMD_SHUFFLE = true;
