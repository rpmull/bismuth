// x.fma(y, z) and fma(a, b, c): a * b + c rounded once, the same bits on
// every target (the web has no fused instruction), checked against C's
// fma and fmaf; and a plain a * b + c is never fused (#798).

// f64 cases: random (half with z = -(x * y), the product's rounding
// error), then edge ones
const [33][3]u64 CASES64 = [
    [0x30000018f14a78a3, 0x3018a2489406a492, 0xa028a26efaf2901d],
    [0x334ab3824aa3cd5b, 0x3bd7b1fee76cbc01, 0xb70111d3dc7f4539],
    [0xbde005eb2757d5f3, 0x3b60676713626698, 0x39506d787aa87ae7],
    [0x3f410e1d41a40455, 0x38b4863c6096f91d, 0x315629ae859433af],
    [0xb8d749221bf61008, 0xb9202cc19c14fe28, 0xb2078a44ff15ffdb],
    [0x33ba64d13e7e5dd4, 0x38cf93c660f1546f, 0xb94dc4b760e64d07],
    [0x3cad62d2beae205d, 0x378c33cce2eacb5d, 0xb449e60a0d194f33],
    [0x39ab75224be0698b, 0x334cd69fad6cab98, 0xb2c4a5ab75f194cf],
    [0x379bf34e25aaa426, 0xbe68dc0cf61038ee, 0x3615b6aea7acd287],
    [0xb4b44994aad1e31f, 0xbff3c649c5ad6719, 0xb017a83826b2db97],
    [0x3e95cfc0d6fbbbe0, 0xbba8333cf7eab497, 0x3a507ebd4b1893f9],
    [0xb96076ef6a46a43e, 0x37d303e93c50e6f6, 0xb7f6b5b593b93abb],
    [0x3e98e4c23d9b860e, 0x360bfdb64ac4f282, 0xb4b5c66252ed4418],
    [0xb4a05cfc3ef39be7, 0xb729b6bcc3346510, 0x3532249568bd49da],
    [0xb080409bcf9705c9, 0xb795e5fb0e747982, 0xa8263e683abc79d8],
    [0xb96705b089a4b1f1, 0x343899e65e01a4d2, 0xb24e161f8078d31b],
    [0xbb958b83b3d5847d, 0x36d5d4bbd1369035, 0x327d659255623238],
    [0xba5a59ac999c5055, 0xbad94e6996dbddb5, 0x3a254524c62ba74e],
    [0x3f903d15b6a7e380, 0xb54f7e5250cc4c47, 0x34eff68ea7f3bfd4],
    [0x3676a3cf04c8251f, 0x384a050689411295, 0x3bf6ed0ddda595f0],
    [0x3fb999999999999a, 0x4024000000000000, 0xbff0000000000000],
    [0x7fe1ccf385ebc8a0, 0x4024000000000000, 0xffe1ccf385ebc8a0],
    [0x0010000000000000, 0x3fe0000000000000, 0x0000000000000000],
    [0x8000000000000001, 0x3fe0000000000000, 0x0000000000000000],
    [0x0000000000000001, 0x8000000000000001, 0x0000000000000000],
    [0x3ff0000000000001, 0x3ff0000000000001, 0xbff0000000000002],
    [0x4008000000000000, 0x3fd5555555555555, 0xbff0000000000000],
    [0x7fefffffffffffff, 0x4000000000000000, 0xffefffffffffffff],
    [0x7fefffffffffffff, 0x3ff0000000000001, 0x0000000000000000],
    [0x7ff0000000000000, 0x0000000000000000, 0x3ff0000000000000],
    [0x7ff0000000000000, 0x3ff0000000000000, 0xfff0000000000000],
    [0x3ff0000000000000, 0x3ff0000000000000, 0x7ff0000000000000],
    [0x3ff0000000000000, 0xbff0000000000000, 0x3ff0000000000000],
];

// f32 cases: random, then (1 + 2^-12)^2 +- 2^-60, where rounding the f64
// sum to f32 rounds twice and gets it wrong, and edge ones
const [29][3]u32 CASES32 = [
    [0x3873a2db, 0x38cc935e, 0xb1c2b206],
    [0xb0221df8, 0xb97c27c3, 0xb9074f4c],
    [0xb14b12d2, 0xbaf97077, 0xacc5de85],
    [0xb7507f57, 0xbb19ea69, 0xbc8263fd],
    [0xbbe8387a, 0xb02ab68a, 0xac9adb16],
    [0xb7b80167, 0x3d91c8a5, 0xb2246274],
    [0x3d9637b0, 0xbfc8f7df, 0x3debd9e8],
    [0xbdf171f0, 0x3e2eef13, 0x3891160d],
    [0x34861761, 0xb3f8e30f, 0x29025d95],
    [0x3eb43109, 0xb5723b2b, 0x3c49759d],
    [0x36532036, 0x353d4bf6, 0xac1c1d6d],
    [0xbc790ce1, 0x31eee6b8, 0x34099575],
    [0xba947b1f, 0x3f6e7429, 0x3a8a4dd6],
    [0xbdea8281, 0x3d89d7c4, 0xb169b56b],
    [0xbd495cc1, 0x3f8cde38, 0x3d5d9b08],
    [0xbe6b4984, 0x38bb7e17, 0xb3016d2b],
    [0xb99b4531, 0x31891ffb, 0x2ba656da],
    [0x369a9304, 0xbc37e722, 0x3e2a006c],
    [0x3a63cf6c, 0x346d53f2, 0xaf5331bb],
    [0xb8a535d5, 0xb5bfaafe, 0x3e37aa2b],
    [0x3f800800, 0x3f800800, 0x21800000],
    [0x3f800800, 0x3f800800, 0xa1800000],
    [0x3f800c00, 0x3f800c00, 0x21800000],
    [0x3f800c00, 0x3f800c00, 0xa1800000],
    [0x3dcccccd, 0x41200000, 0xbf800000],
    [0x00800000, 0x3f000000, 0x00000000],
    [0x80000001, 0x3f000000, 0x00000000],
    [0x7f7fffff, 0x40000000, 0xff7fffff],
    [0x7f800000, 0x00000000, 0x3f800000],
];

fn main() {
    for c in CASES64 {
        let x = core.bitcast<f64>(c[0]);
        let r = x.fma(core.bitcast<f64>(c[1]), core.bitcast<f64>(c[2]));
        print("{core.bitcast<u64>(r):x}");
    }
    for c in CASES32 {
        let x = core.bitcast<f32>(c[0]);
        let r = x.fma(core.bitcast<f32>(c[1]), core.bitcast<f32>(c[2]));
        print("{core.bitcast<u32>(r):x}");
    }
    // the generic function, and no contraction: 0.1 * 10 - 1 is 0 when the
    // product is rounded first and 2^-54 + 2^-56 fused
    let f64 a = 0.1;
    let f64 b = 10.0;
    let f64 c = -1.0;
    print("{fma(a, b, c)} {a * b + c}");
    let f32 a3 = 0.1;
    let f32 b3 = 10.0;
    let f32 c3 = -1.0;
    print("{fma(a3, b3, c3)} {a3 * b3 + c3}");
    var List<f64> xs = [0.1, 0.2, 0.3];
    var f64 sum = 0.0;
    for x in xs { sum = x * b + sum; }
    print("{sum}");
}
