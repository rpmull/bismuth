// poly1305 on arm64 (poly1305.bi): Poly1305 stays in 64-bit limbs, two
// umulh and mul pairs per product, which the four-way 26-bit limbs (whose
// 64-bit lane ops arm64 computes in general registers) do not beat.
priv const POLY_WIDE = false;
