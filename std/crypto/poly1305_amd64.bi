// poly1305 on x86-64 (poly1305.bi): long runs of blocks go four at a time
// through AVX2's ymm registers where CPUID says the CPU has them.
priv const POLY_WIDE = true;
