// AES (FIPS 197) encryption with 128, 192 and 256-bit keys, bitsliced
// (BearSSL's aes_ct64 design): four blocks at a time in eight 64-bit
// words, the S-box as Boyar and Peralta's 113-gate circuit. There are no
// table lookups, so timing does not depend on the key or the data. Where
// the CPU has AES instructions (AES-NI on x86-64, the cryptographic
// extension on arm64: aeshw.bi) the blocks run on them instead, from the
// same key's plain round keys. Only
// the forward direction is here: GCM and CTR, and with them TLS 1.3 and
// QUIC, never run AES backwards.
//
//   let aes = crypto.Aes.new(key)?;                  // 16, 24 or 32 bytes
//   let out = aes.encryptBlock(block)?;              // one 16-byte block

// aesSbox applies the S-box to every byte of the bitsliced state at q.
@noinline
fn aesSbox(*u64 q) unsafe {
    let x0 = q[7];
    let x1 = q[6];
    let x2 = q[5];
    let x3 = q[4];
    let x4 = q[3];
    let x5 = q[2];
    let x6 = q[1];
    let x7 = q[0];
    // top linear transformation, non-linear section, bottom linear
    // transformation
    let y14 = x3 ^ x5;
    let y13 = x0 ^ x6;
    let y9 = x0 ^ x3;
    let y8 = x0 ^ x5;
    let t0 = x1 ^ x2;
    let y1 = t0 ^ x7;
    let y4 = y1 ^ x3;
    let y12 = y13 ^ y14;
    let y2 = y1 ^ x0;
    let y5 = y1 ^ x6;
    let y3 = y5 ^ y8;
    let t1 = x4 ^ y12;
    let y15 = t1 ^ x5;
    let y20 = t1 ^ x1;
    let y6 = y15 ^ x7;
    let y10 = y15 ^ t0;
    let y11 = y20 ^ y9;
    let y7 = x7 ^ y11;
    let y17 = y10 ^ y11;
    let y19 = y10 ^ y8;
    let y16 = t0 ^ y11;
    let y21 = y13 ^ y16;
    let y18 = x0 ^ y16;
    let t2 = y12 & y15;
    let t3 = y3 & y6;
    let t4 = t3 ^ t2;
    let t5 = y4 & x7;
    let t6 = t5 ^ t2;
    let t7 = y13 & y16;
    let t8 = y5 & y1;
    let t9 = t8 ^ t7;
    let t10 = y2 & y7;
    let t11 = t10 ^ t7;
    let t12 = y9 & y11;
    let t13 = y14 & y17;
    let t14 = t13 ^ t12;
    let t15 = y8 & y10;
    let t16 = t15 ^ t12;
    let t17 = t4 ^ t14;
    let t18 = t6 ^ t16;
    let t19 = t9 ^ t14;
    let t20 = t11 ^ t16;
    let t21 = t17 ^ y20;
    let t22 = t18 ^ y19;
    let t23 = t19 ^ y21;
    let t24 = t20 ^ y18;
    let t25 = t21 ^ t22;
    let t26 = t21 & t23;
    let t27 = t24 ^ t26;
    let t28 = t25 & t27;
    let t29 = t28 ^ t22;
    let t30 = t23 ^ t24;
    let t31 = t22 ^ t26;
    let t32 = t31 & t30;
    let t33 = t32 ^ t24;
    let t34 = t23 ^ t33;
    let t35 = t27 ^ t33;
    let t36 = t24 & t35;
    let t37 = t36 ^ t34;
    let t38 = t27 ^ t36;
    let t39 = t29 & t38;
    let t40 = t25 ^ t39;
    let t41 = t40 ^ t37;
    let t42 = t29 ^ t33;
    let t43 = t29 ^ t40;
    let t44 = t33 ^ t37;
    let t45 = t42 ^ t41;
    let z0 = t44 & y15;
    let z1 = t37 & y6;
    let z2 = t33 & x7;
    let z3 = t43 & y16;
    let z4 = t40 & y1;
    let z5 = t29 & y7;
    let z6 = t42 & y11;
    let z7 = t45 & y17;
    let z8 = t41 & y10;
    let z9 = t44 & y12;
    let z10 = t37 & y3;
    let z11 = t33 & y4;
    let z12 = t43 & y13;
    let z13 = t40 & y5;
    let z14 = t29 & y2;
    let z15 = t42 & y9;
    let z16 = t45 & y14;
    let z17 = t41 & y8;
    let t46 = z15 ^ z16;
    let t47 = z10 ^ z11;
    let t48 = z5 ^ z13;
    let t49 = z9 ^ z10;
    let t50 = z2 ^ z12;
    let t51 = z2 ^ z5;
    let t52 = z7 ^ z8;
    let t53 = z0 ^ z3;
    let t54 = z6 ^ z7;
    let t55 = z16 ^ z17;
    let t56 = z12 ^ t48;
    let t57 = t50 ^ t53;
    let t58 = z4 ^ t46;
    let t59 = z3 ^ t54;
    let t60 = t46 ^ t57;
    let t61 = z14 ^ t57;
    let t62 = t52 ^ t58;
    let t63 = t49 ^ t58;
    let t64 = z4 ^ t59;
    let t65 = t61 ^ t62;
    let t66 = z1 ^ t63;
    let s0 = t59 ^ t63;
    let s6 = t56 ^ ~t62;
    let s7 = t48 ^ ~t60;
    let t67 = t64 ^ t65;
    let s3 = t53 ^ t66;
    let s4 = t51 ^ t66;
    let s5 = t47 ^ t65;
    let s1 = t64 ^ ~s3;
    let s2 = t55 ^ ~t67;
    q[7] = s0;
    q[6] = s1;
    q[5] = s2;
    q[4] = s3;
    q[3] = s4;
    q[2] = s5;
    q[1] = s6;
    q[0] = s7;
}

// aesSwap exchanges the bits of x and y selected by the masks cl and ch,
// s apart: a step of the bit transposition.
fn aesSwap(ref u64 x, ref u64 y, u64 cl, u64 ch, u64 s) {
    let a = x;
    let b = y;
    x = (a & cl) | ((b & cl) << s);
    y = ((a & ch) >> s) | (b & ch);
}

// aesOrtho transposes the 8x8 bit matrices of the state at q, converting
// between bytes and bit planes (its own inverse).
fn aesOrtho(*u64 q) unsafe {
    var q0 = q[0];
    var q1 = q[1];
    var q2 = q[2];
    var q3 = q[3];
    var q4 = q[4];
    var q5 = q[5];
    var q6 = q[6];
    var q7 = q[7];
    aesSwap(ref q0, ref q1, 0x5555555555555555, 0xaaaaaaaaaaaaaaaa, 1);
    aesSwap(ref q2, ref q3, 0x5555555555555555, 0xaaaaaaaaaaaaaaaa, 1);
    aesSwap(ref q4, ref q5, 0x5555555555555555, 0xaaaaaaaaaaaaaaaa, 1);
    aesSwap(ref q6, ref q7, 0x5555555555555555, 0xaaaaaaaaaaaaaaaa, 1);
    aesSwap(ref q0, ref q2, 0x3333333333333333, 0xcccccccccccccccc, 2);
    aesSwap(ref q1, ref q3, 0x3333333333333333, 0xcccccccccccccccc, 2);
    aesSwap(ref q4, ref q6, 0x3333333333333333, 0xcccccccccccccccc, 2);
    aesSwap(ref q5, ref q7, 0x3333333333333333, 0xcccccccccccccccc, 2);
    aesSwap(ref q0, ref q4, 0x0f0f0f0f0f0f0f0f, 0xf0f0f0f0f0f0f0f0, 4);
    aesSwap(ref q1, ref q5, 0x0f0f0f0f0f0f0f0f, 0xf0f0f0f0f0f0f0f0, 4);
    aesSwap(ref q2, ref q6, 0x0f0f0f0f0f0f0f0f, 0xf0f0f0f0f0f0f0f0, 4);
    aesSwap(ref q3, ref q7, 0x0f0f0f0f0f0f0f0f, 0xf0f0f0f0f0f0f0f0, 4);
    q[0] = q0;
    q[1] = q1;
    q[2] = q2;
    q[3] = q3;
    q[4] = q4;
    q[5] = q5;
    q[6] = q6;
    q[7] = q7;
}

// aesSpread spreads the 16 bits of each 32-bit half of w over bytes, for
// interleaving four little-endian words into two state words.
fn aesSpread(u64 w) : u64 {
    var x = w;
    x = (x | (x << 16)) & 0x0000ffff0000ffff;
    (x | (x << 8)) & 0x00ff00ff00ff00ff
}

// aesInterleaveIn puts the block's four little-endian words at w into
// state words q0 and q1.
fn aesInterleaveIn(*u32 w, ref u64 q0, ref u64 q1) unsafe {
    let x0 = aesSpread(u64(w[0]));
    let x1 = aesSpread(u64(w[1]));
    let x2 = aesSpread(u64(w[2]));
    let x3 = aesSpread(u64(w[3]));
    q0 = x0 | (x2 << 8);
    q1 = x1 | (x3 << 8);
}

fn aesGather(u64 x) : u32 {
    var y = (x | (x >> 8)) & 0x0000ffff0000ffff;
    u32.wrap(y | (y >> 16))
}

// aesInterleaveOut is aesInterleaveIn's inverse.
fn aesInterleaveOut(*u32 w, u64 q0, u64 q1) unsafe {
    w[0] = aesGather(q0 & 0x00ff00ff00ff00ff);
    w[1] = aesGather(q1 & 0x00ff00ff00ff00ff);
    w[2] = aesGather((q0 >> 8) & 0x00ff00ff00ff00ff);
    w[3] = aesGather((q1 >> 8) & 0x00ff00ff00ff00ff);
}

fn aesShiftRow(u64 x) : u64 {
    (x & 0x000000000000ffff)
        | ((x & 0x00000000fff00000) >> 4)
        | ((x & 0x00000000000f0000) << 12)
        | ((x & 0x0000ff0000000000) >> 8)
        | ((x & 0x000000ff00000000) << 8)
        | ((x & 0xf000000000000000) >> 12)
        | ((x & 0x0fff000000000000) << 4)
}

fn aesRotr32(u64 x) : u64 { (x << 32) | (x >> 32) }

// aesRounds runs the cipher over the bitsliced state at q with the
// expanded keys at sk.
@noinline
fn aesRounds(*u64 q, *u64 sk, int rounds) unsafe {
    for i in 0..8 { q[i] = q[i] ^ sk[i]; }
    for u in 1..rounds {
        aesSbox(q);
        let q0 = aesShiftRow(q[0]);
        let q1 = aesShiftRow(q[1]);
        let q2 = aesShiftRow(q[2]);
        let q3 = aesShiftRow(q[3]);
        let q4 = aesShiftRow(q[4]);
        let q5 = aesShiftRow(q[5]);
        let q6 = aesShiftRow(q[6]);
        let q7 = aesShiftRow(q[7]);
        let r0 = (q0 >> 16) | (q0 << 48);
        let r1 = (q1 >> 16) | (q1 << 48);
        let r2 = (q2 >> 16) | (q2 << 48);
        let r3 = (q3 >> 16) | (q3 << 48);
        let r4 = (q4 >> 16) | (q4 << 48);
        let r5 = (q5 >> 16) | (q5 << 48);
        let r6 = (q6 >> 16) | (q6 << 48);
        let r7 = (q7 >> 16) | (q7 << 48);
        let k = u * 8;
        q[0] = q7 ^ r7 ^ r0 ^ aesRotr32(q0 ^ r0) ^ sk[k];
        q[1] = q0 ^ r0 ^ q7 ^ r7 ^ r1 ^ aesRotr32(q1 ^ r1) ^ sk[k + 1];
        q[2] = q1 ^ r1 ^ r2 ^ aesRotr32(q2 ^ r2) ^ sk[k + 2];
        q[3] = q2 ^ r2 ^ q7 ^ r7 ^ r3 ^ aesRotr32(q3 ^ r3) ^ sk[k + 3];
        q[4] = q3 ^ r3 ^ q7 ^ r7 ^ r4 ^ aesRotr32(q4 ^ r4) ^ sk[k + 4];
        q[5] = q4 ^ r4 ^ r5 ^ aesRotr32(q5 ^ r5) ^ sk[k + 5];
        q[6] = q5 ^ r5 ^ r6 ^ aesRotr32(q6 ^ r6) ^ sk[k + 6];
        q[7] = q6 ^ r6 ^ r7 ^ aesRotr32(q7 ^ r7) ^ sk[k + 7];
    }
    aesSbox(q);
    let k = rounds * 8;
    for i in 0..8 { q[i] = aesShiftRow(q[i]) ^ sk[k + i]; }
}

// aesSubWord applies the S-box to the four bytes of x.
fn aesSubWord(u32 x) : u32 unsafe {
    var [8]u64 st;
    let q = mem.cast<u64>(mem.addr(st));
    for i in 0..8 { q[i] = 0; }
    q[0] = u64(x);
    aesOrtho(q);
    aesSbox(q);
    aesOrtho(q);
    u32.wrap(q[0])
}

// Aes is an expanded AES encryption key.
struct Aes {
    priv [120]u64 sk;   // (rounds + 1) * 8 bitsliced round-key words
    priv [60]u32 rk;    // the round keys in FIPS 197's byte order, for aeshw
    priv int rounds;

    // new expands a 16, 24 or 32-byte key (AES-128, AES-192, AES-256).
    fn new(view List<u8> key) : Aes ! CryptoError unsafe {
        let n = key.len;
        if n != 16 && n != 24 && n != 32 { return CryptoError.Invalid("aes: key is {n} bytes, not 16, 24 or 32"); }
        Aes.newRaw(dataOf(key), n)
    }

    // newRaw expands the n-byte key at key (n is 16, 24 or 32).
    unsafe fn newRaw(*u8 key, int n) : Aes {
        let rounds = n == 16 ? 10 : (n == 24 ? 12 : 14);
        let nk = n / 4;
        let nkf = (rounds + 1) * 4;
        var [60]u32 w;
        let wp = mem.cast<u32>(mem.addr(w));
        for i in 0..nk { wp[i] = le32(key, i * 4); }
        var tmp = wp[nk - 1];
        var u32 rcon = 1;
        var j = 0;
        for i in nk..nkf {
            if j == 0 {
                tmp = aesSubWord((tmp << 24) | (tmp >> 8)) ^ rcon;
                rcon = (rcon << 1) ^ (0x11b & (0 - (rcon >> 7)));
            } else if nk > 6 && j == 4 {
                tmp = aesSubWord(tmp);
            }
            tmp = tmp ^ wp[i - nk];
            wp[i] = tmp;
            j += 1;
            if j == nk { j = 0; }
        }
        var [120]u64 sk;
        let skp = mem.cast<u64>(mem.addr(sk));
        var [8]u64 st;
        let q = mem.cast<u64>(mem.addr(st));
        var i = 0;
        while i < nkf {
            var u64 a = 0;
            var u64 b = 0;
            aesInterleaveIn(mem.offset(wp, i), ref a, ref b);
            for t in 0..4 {
                q[t] = a;
                q[4 + t] = b;
            }
            aesOrtho(q);
            let c0 = (q[0] & 0x1111111111111111) | (q[1] & 0x2222222222222222) | (q[2] & 0x4444444444444444) | (q[3] & 0x8888888888888888);
            let c1 = (q[4] & 0x1111111111111111) | (q[5] & 0x2222222222222222) | (q[6] & 0x4444444444444444) | (q[7] & 0x8888888888888888);
            // expand each compressed word into four
            let at = (i / 4) * 8;
            for half in 0..2 {
                let x = half == 0 ? c0 : c1;
                let x0 = x & 0x1111111111111111;
                let x1 = (x & 0x2222222222222222) >> 1;
                let x2 = (x & 0x4444444444444444) >> 2;
                let x3 = (x & 0x8888888888888888) >> 3;
                skp[at + half * 4] = (x0 << 4) - x0;
                skp[at + half * 4 + 1] = (x1 << 4) - x1;
                skp[at + half * 4 + 2] = (x2 << 4) - x2;
                skp[at + half * 4 + 3] = (x3 << 4) - x3;
            }
            i += 4;
        }
        var [60]u32 rk;
        core.memcpy(mem.cast<u8>(mem.addr(rk)), mem.cast<u8>(wp), nkf * 4);
        wipe(mem.cast<u8>(wp), 240);
        Aes { sk: sk, rk: rk, rounds: rounds }
    }

    // encryptBlock encrypts one 16-byte block.
    fn encryptBlock(view self, view List<u8> block) : List<u8> ! CryptoError unsafe {
        if block.len != 16 { return CryptoError.Invalid("aes: a block is 16 bytes, not {block.len}"); }
        var [64]u8 buf;
        let bp = mem.cast<u8>(mem.addr(buf));
        core.memcpy(bp, dataOf(block), 16);
        ref self.encrypt4(bp, bp);
        bytesOf(bp, 16)
    }

    // encrypt4 encrypts four 16-byte blocks: 64 bytes at src to dst (which
    // may be src).
    unsafe fn encrypt4(view self, *u8 src, *u8 dst) {
        if aesHwOn() {
            aesEncryptHw(mem.cast<u8>(mem.addr(self.rk)), self.rounds, src, dst, 4);
            return;
        }
        var [16]u32 w;
        let wp = mem.cast<u32>(mem.addr(w));
        for i in 0..16 { wp[i] = le32(src, i * 4); }
        var [8]u64 st;
        let q = mem.cast<u64>(mem.addr(st));
        for i in 0..4 {
            var u64 a = 0;
            var u64 b = 0;
            aesInterleaveIn(mem.offset(wp, i * 4), ref a, ref b);
            q[i] = a;
            q[i + 4] = b;
        }
        aesOrtho(q);
        aesRounds(q, mem.cast<u64>(mem.addr(self.sk)), self.rounds);
        aesOrtho(q);
        for i in 0..4 { aesInterleaveOut(mem.offset(wp, i * 4), q[i], q[i + 4]); }
        for i in 0..16 { putLe32(dst, i * 4, wp[i]); }
    }
}
