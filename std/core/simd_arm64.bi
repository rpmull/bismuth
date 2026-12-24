// simd on arm64 (simd.bi): NEON, which every AArch64 CPU has, is the
// 16-byte types' unit, and pairs of its registers the 32-byte types'.
priv const SIMD_NEON = true;
priv const SIMD_SHUFFLE = true;
