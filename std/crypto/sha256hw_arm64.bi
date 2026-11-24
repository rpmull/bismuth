// SHA-256 on arm64 (sha256hw.bi): the SHA2 instructions (FEAT_SHA256:
// sha256h, sha256h2, sha256su0, sha256su1) where the CPU has them
// (sha256HwDetect, by OS: sha256hw_linux_arm64.bi, ...).

// sha256BlocksHw is sha256Blocks with the SHA2 instructions: the state in
// two registers (a, b, c, d) and (e, f, g, h), each 16 message words in
// four, sha256su0 and sha256su1 computing the next four, and sha256h and
// sha256h2 four rounds each (sha256h2 reading the abcd from before
// sha256h).
@noinline
fn sha256BlocksHw(*u32 st, *u8 data, int count) unsafe {
    let sp = mem.cast<u8>(st);
    // each word's bytes reversed (big-endian message words): tbl
    let bswap = u8x16.fromArray([3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12]);
    var abcd = u32x4.load(sp);
    var efgh = u32x4.load(mem.offset(sp, 16));
    var p = data;
    var left = count;
    while left > 0 {
        let save0 = abcd;
        let save1 = efgh;
        var w0 = u8x16.load(p).shuffle(bswap).asU32x4();
        var w1 = u8x16.load(mem.offset(p, 16)).shuffle(bswap).asU32x4();
        var w2 = u8x16.load(mem.offset(p, 32)).shuffle(bswap).asU32x4();
        var w3 = u8x16.load(mem.offset(p, 48)).shuffle(bswap).asU32x4();
        let k0 = w0 + u32x4.new(0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5);
        let a0 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k0);
        efgh = core.simdSha256H2(efgh, a0, k0);
        let k1 = w1 + u32x4.new(0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5);
        let a1 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k1);
        efgh = core.simdSha256H2(efgh, a1, k1);
        let k2 = w2 + u32x4.new(0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3);
        let a2 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k2);
        efgh = core.simdSha256H2(efgh, a2, k2);
        let k3 = w3 + u32x4.new(0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174);
        let a3 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k3);
        efgh = core.simdSha256H2(efgh, a3, k3);
        w0 = core.simdSha256Su1(core.simdSha256Su0(w0, w1), w2, w3);
        let k4 = w0 + u32x4.new(0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc);
        let a4 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k4);
        efgh = core.simdSha256H2(efgh, a4, k4);
        w1 = core.simdSha256Su1(core.simdSha256Su0(w1, w2), w3, w0);
        let k5 = w1 + u32x4.new(0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da);
        let a5 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k5);
        efgh = core.simdSha256H2(efgh, a5, k5);
        w2 = core.simdSha256Su1(core.simdSha256Su0(w2, w3), w0, w1);
        let k6 = w2 + u32x4.new(0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7);
        let a6 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k6);
        efgh = core.simdSha256H2(efgh, a6, k6);
        w3 = core.simdSha256Su1(core.simdSha256Su0(w3, w0), w1, w2);
        let k7 = w3 + u32x4.new(0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967);
        let a7 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k7);
        efgh = core.simdSha256H2(efgh, a7, k7);
        w0 = core.simdSha256Su1(core.simdSha256Su0(w0, w1), w2, w3);
        let k8 = w0 + u32x4.new(0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13);
        let a8 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k8);
        efgh = core.simdSha256H2(efgh, a8, k8);
        w1 = core.simdSha256Su1(core.simdSha256Su0(w1, w2), w3, w0);
        let k9 = w1 + u32x4.new(0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85);
        let a9 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k9);
        efgh = core.simdSha256H2(efgh, a9, k9);
        w2 = core.simdSha256Su1(core.simdSha256Su0(w2, w3), w0, w1);
        let k10 = w2 + u32x4.new(0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3);
        let a10 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k10);
        efgh = core.simdSha256H2(efgh, a10, k10);
        w3 = core.simdSha256Su1(core.simdSha256Su0(w3, w0), w1, w2);
        let k11 = w3 + u32x4.new(0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070);
        let a11 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k11);
        efgh = core.simdSha256H2(efgh, a11, k11);
        w0 = core.simdSha256Su1(core.simdSha256Su0(w0, w1), w2, w3);
        let k12 = w0 + u32x4.new(0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5);
        let a12 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k12);
        efgh = core.simdSha256H2(efgh, a12, k12);
        w1 = core.simdSha256Su1(core.simdSha256Su0(w1, w2), w3, w0);
        let k13 = w1 + u32x4.new(0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3);
        let a13 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k13);
        efgh = core.simdSha256H2(efgh, a13, k13);
        w2 = core.simdSha256Su1(core.simdSha256Su0(w2, w3), w0, w1);
        let k14 = w2 + u32x4.new(0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208);
        let a14 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k14);
        efgh = core.simdSha256H2(efgh, a14, k14);
        w3 = core.simdSha256Su1(core.simdSha256Su0(w3, w0), w1, w2);
        let k15 = w3 + u32x4.new(0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2);
        let a15 = abcd;
        abcd = core.simdSha256H(abcd, efgh, k15);
        efgh = core.simdSha256H2(efgh, a15, k15);
        abcd = abcd + save0;
        efgh = efgh + save1;
        p = mem.offset(p, 64);
        left -= 1;
    }
    abcd.store(sp);
    efgh.store(mem.offset(sp, 16));
}
