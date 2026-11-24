// poly1305 on arm64 (poly1305.bi): Poly1305 stays in 64-bit limbs. The
// four-way 26-bit code in NEON (a u64x4 a pair of registers, xtn and umull
// for each product) ran 1 MiB messages at 913-927 MB/s on a Cortex-A76
// against the 64-bit limbs' 867-869, and 1 KiB ones slower.
priv const POLY_WIDE = false;
