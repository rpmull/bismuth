// JPEG decoding for Image: stb_image's decoder (v2.30) ported function by
// function, so the pixels equal stbi_load's with four components asked for.
//
//   let img = Image.decodeJpeg(fs.read("photo.jpg")?)?;
//
// Baseline and progressive Huffman, 8-bit samples, 1, 3 or 4 components
// (grey, YCbCr, RGB by component ids or Adobe's transform 0, CMYK and YCCK
// by Adobe APP14), every integer sampling ratio, restart intervals. stb's
// integer IDCT (IJG's "slow" one), its fixed-point YCbCr conversion and its
// bilinear ("fancy") upsampling, in the SIMD forms stb uses on x86-64 and
// arm64 (the same bytes as its scalar code). Arithmetic coding and 12-bit
// samples are refused, as in stb. Blocks a damaged file never reaches are
// zero (stb leaves them uninitialised). EXIF orientation is not applied
// (stb does not either).

priv const int JPEG_FAST_BITS = 9;
priv const int JPEG_MARKER_NONE = 0xff;

// stbi__huffman
priv struct JpegHuffman {
    [512]u8 fast;
    [256]u16 code;
    [256]u8 values;
    [257]u8 size;
    [18]u32 maxcode;
    [17]i32 delta;
}

// stbi__jpeg's img_comp
priv struct JpegComponent {
    int id;
    int h;
    int v;
    int tq;
    int hd;
    int ha;
    i32 dcPred;
    int x;
    int y;
    int w2;
    int h2;
    *u8 data;
    *i16 coeff;
    int coeffW;
    *u8 linebuf;
}

// stbi__jpeg (with stbi__context's memory reader)
priv struct Jpeg {
    *u8 src;
    int pos;
    int len;
    int imgX;
    int imgY;
    int imgN;
    [8]JpegHuffman huff;   // DC tables 0-3, AC tables 4-7
    [256]u16 dequant;      // four tables of 64
    [2048]i16 fastAc;      // four tables of 512
    int hMax;
    int vMax;
    int mcuX;
    int mcuY;
    [4]JpegComponent comp;
    u32 codeBuffer;
    int codeBits;
    int marker;
    bool nomore;
    bool progressive;
    int specStart;
    int specEnd;
    int succHigh;
    int succLow;
    int eobRun;
    bool jfif;
    int app14;
    int rgb;
    int scanN;
    [4]int order;
    int restartInterval;
    int todo;
    int error;              // the first failure, an index into JPEG_ERRORS
}

priv const [31]str JPEG_ERRORS = [
    "corrupt", "0 width", "bad AC huff", "bad APP len", "bad COM len", "bad DC huff", "bad DHT header",
    "bad DNL height", "bad DNL len", "bad DQT table", "bad DQT type", "bad DRI len", "bad H or V", "bad SOF len",
    "bad SOS", "bad SOS component", "bad SOS component count", "bad SOS len", "bad TQ", "bad code lengths",
    "bad component count", "bad delta", "bad huffman code", "can't merge dc and ac", "expected marker", "no SOF",
    "no SOI", "no header height", "only 8-bit", "too large", "unknown marker"];

// stbi__jpeg_dezigzag, with 15 entries past the end for corrupt runs
priv fn jpegDezigzag() : *u8 unsafe {
    let t = mem.cast<u8>(core.static<[80]u8>("jpeg.dezigzag"));
    if t[1] != 0 { return t; }
    let [79]u8 z = [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7,
        14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61,
        54, 47, 55, 62, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63];
    for i in 2..79 { t[i] = z[i]; }
    core.atomicStore(mem.cast<int>(core.static<[1]int>("jpeg.dezigzagFence")), 1);
    t[1] = z[1];
    t
}

// stbi__get8, stbi__get16be, stbi__skip, stbi__at_eof on memory
@inline
priv fn jget8(ref Jpeg z) : int unsafe {
    if z.pos >= z.len { return 0; }
    let v = int(z.src[z.pos]);
    z.pos += 1;
    v
}
priv fn jget16(ref Jpeg z) : int unsafe {
    let hi = jget8(ref z);
    (hi << 8) | jget8(ref z)
}
priv fn jskip(ref Jpeg z, int n) {
    if n < 0 { z.pos = z.len; } else { z.pos += n; }
}

priv fn jfail(ref Jpeg z, str why) : bool {
    if z.error == 0 {
        for i in 1..JPEG_ERRORS.len { if JPEG_ERRORS[i] == why { z.error = i; } }
    }
    false
}

// stbi__build_huffman
priv fn buildHuffman(ref JpegHuffman h, view [16]int count) : bool {
    var k = 0;
    for i in 0..16 {
        for j in 0..count[i] {
            h.size[k] = u8(i + 1);
            k += 1;
            if k >= 257 { return false; }
        }
    }
    h.size[k] = 0;
    var u32 code = 0;
    k = 0;
    for j in 1..=16 {
        h.delta[j] = i32.wrap(k - int(code));
        if int(h.size[k]) == j {
            while int(h.size[k]) == j {
                h.code[k] = u16.wrap(code);
                code += 1;
                k += 1;
            }
            if code - 1 >= (u32(1) << u32(j)) { return false; }
        }
        h.maxcode[j] = code << u32(16 - j);
        code <<= 1;
    }
    h.maxcode[17] = 0xffffffff;
    for i in 0..512 { h.fast[i] = 255; }
    for i in 0..k {
        let s = int(h.size[i]);
        if s <= JPEG_FAST_BITS {
            let c = int(h.code[i]) << (JPEG_FAST_BITS - s);
            let m = 1 << (JPEG_FAST_BITS - s);
            for j in 0..m { h.fast[c + j] = u8(i); }
        }
    }
    true
}

// stbi__build_fast_ac
priv fn buildFastAc(ref Jpeg z, int th) {
    for i in 0..512 {
        let fast = int(z.huff[4 + th].fast[i]);
        var i16 v = 0;
        if fast < 255 {
            let rs = int(z.huff[4 + th].values[fast]);
            let run = (rs >> 4) & 15;
            let magbits = rs & 15;
            let len = int(z.huff[4 + th].size[fast]);
            if magbits != 0 && len + magbits <= JPEG_FAST_BITS {
                var k = ((i << len) & ((1 << JPEG_FAST_BITS) - 1)) >> (JPEG_FAST_BITS - magbits);
                let m = 1 << (magbits - 1);
                if k < m { k += (-1 << magbits) + 1; }
                if k >= -128 && k <= 127 { v = i16(k * 256 + run * 16 + (len + magbits)); }
            }
        }
        z.fastAc[th * 512 + i] = v;
    }
}

// stbi__grow_buffer_unsafe
priv fn growBuffer(ref Jpeg z) unsafe {
    loop {
        var u32 b = z.nomore ? 0 : u32(jget8(ref z));
        if b == 0xff {
            var c = jget8(ref z);
            while c == 0xff { c = jget8(ref z); }
            if c != 0 {
                z.marker = c;
                z.nomore = true;
                return;
            }
        }
        z.codeBuffer |= b << u32(24 - z.codeBits);
        z.codeBits += 8;
        if z.codeBits > 24 { break; }
    }
}

@inline
priv fn bmask(int n) : u32 { (u32(1) << u32(n)) - 1 }

@inline
priv fn lrot(u32 x, int n) : u32 { (x << u32(n)) | (x >> u32((32 - n) & 31)) }

// stbi__jpeg_huff_decode
// (table t: DC 0-3, AC 4-7)
@inline
priv fn huffDecode(ref Jpeg z, int t) : int unsafe {
    if z.codeBits < 16 { growBuffer(ref z); }
    let h = mem.addr(z.huff[t]);
    let c = int((z.codeBuffer >> u32(32 - JPEG_FAST_BITS)) & u32((1 << JPEG_FAST_BITS) - 1));
    let f = int(h[0].fast[c]);
    if f < 255 {
        let s = int(h[0].size[f]);
        if s > z.codeBits { return -1; }
        z.codeBuffer <<= u32(s);
        z.codeBits -= s;
        return int(h[0].values[f]);
    }
    let temp = z.codeBuffer >> 16;
    var k = JPEG_FAST_BITS + 1;
    while temp >= h[0].maxcode[k] { k += 1; }
    if k == 17 {
        z.codeBits -= 16;
        return -1;
    }
    if k > z.codeBits { return -1; }
    let sym = int((z.codeBuffer >> u32(32 - k)) & bmask(k)) + int(h[0].delta[k]);
    if sym < 0 || sym >= 256 { return -1; }
    z.codeBits -= k;
    z.codeBuffer <<= u32(k);
    int(h[0].values[sym])
}

// stbi__extend_receive
@inline
priv fn extendReceive(ref Jpeg z, int n) : int unsafe {
    if z.codeBits < n { growBuffer(ref z); }
    if z.codeBits < n { return 0; }
    let sgn = int(z.codeBuffer >> 31);
    var k = lrot(z.codeBuffer, n);
    z.codeBuffer = k & ~bmask(n);
    k &= bmask(n);
    z.codeBits -= n;
    // stbi__jbias[n] = (-1 << n) + 1
    int(k) + (((-1 << n) + 1) & (sgn - 1))
}

// stbi__jpeg_get_bits
priv fn getBits(ref Jpeg z, int n) : int unsafe {
    if z.codeBits < n { growBuffer(ref z); }
    if z.codeBits < n { return 0; }
    var k = lrot(z.codeBuffer, n);
    z.codeBuffer = k & ~bmask(n);
    k &= bmask(n);
    z.codeBits -= n;
    int(k)
}

// stbi__jpeg_get_bit
priv fn getBit(ref Jpeg z) : bool unsafe {
    if z.codeBits < 1 { growBuffer(ref z); }
    if z.codeBits < 1 { return false; }
    let k = z.codeBuffer;
    z.codeBuffer <<= 1;
    z.codeBits -= 1;
    (k & 0x80000000) != 0
}

// stbi__addints_valid and stbi__mul2shorts_valid
priv fn addIntsValid(int a, int b) : bool {
    let s = a + b;
    s >= int(i32.min) && s <= int(i32.max)
}
priv fn mul2ShortsValid(int a, int b) : bool {
    let p = a * b;
    p >= int(i16.min) && p <= int(i16.max)
}

// stbi__jpeg_decode_block
priv fn decodeBlock(ref Jpeg z, *i16 data, int b) : bool unsafe {
    let hd = z.comp[b].hd;
    let ha = z.comp[b].ha;
    let dq = int(z.comp[b].tq) * 64;
    let dz = jpegDezigzag();
    if z.codeBits < 16 { growBuffer(ref z); }
    let t = huffDecode(ref z, hd);
    if t < 0 || t > 15 { return jfail(ref z, "bad huffman code"); }
    mem.zero(mem.cast<u8>(data), 128);
    let diff = t != 0 ? extendReceive(ref z, t) : 0;
    let pred = int(z.comp[b].dcPred);
    if !addIntsValid(pred, diff) { return jfail(ref z, "bad delta"); }
    let dc = pred + diff;
    z.comp[b].dcPred = i32(dc);
    if !mul2ShortsValid(dc, int(z.dequant[dq])) { return jfail(ref z, "can't merge dc and ac"); }
    data[0] = i16(dc * int(z.dequant[dq]));
    var k = 1;
    loop {
        if z.codeBits < 16 { growBuffer(ref z); }
        let c = int((z.codeBuffer >> u32(32 - JPEG_FAST_BITS)) & u32((1 << JPEG_FAST_BITS) - 1));
        var r = int(z.fastAc[ha * 512 + c]);
        if r != 0 {
            k += (r >> 4) & 15;
            let s = r & 15;
            if s > z.codeBits { return jfail(ref z, "bad huffman code"); }
            z.codeBuffer <<= u32(s);
            z.codeBits -= s;
            let zig = int(dz[k]);
            k += 1;
            data[zig] = i16.wrap((r >> 8) * int(z.dequant[dq + zig]));
        } else {
            let rs = huffDecode(ref z, 4 + ha);
            if rs < 0 { return jfail(ref z, "bad huffman code"); }
            let s = rs & 15;
            r = rs >> 4;
            if s == 0 {
                if rs != 0xf0 { break; }
                k += 16;
            } else {
                k += r;
                let zig = int(dz[k]);
                k += 1;
                data[zig] = i16.wrap(extendReceive(ref z, s) * int(z.dequant[dq + zig]));
            }
        }
        if k >= 64 { break; }
    }
    true
}

// stbi__jpeg_decode_block_prog_dc
priv fn decodeBlockProgDc(ref Jpeg z, *i16 data, int b) : bool unsafe {
    if z.specEnd != 0 { return jfail(ref z, "can't merge dc and ac"); }
    if z.codeBits < 16 { growBuffer(ref z); }
    if z.succHigh == 0 {
        mem.zero(mem.cast<u8>(data), 128);
        let t = huffDecode(ref z, z.comp[b].hd);
        if t < 0 || t > 15 { return jfail(ref z, "can't merge dc and ac"); }
        let diff = t != 0 ? extendReceive(ref z, t) : 0;
        let pred = int(z.comp[b].dcPred);
        if !addIntsValid(pred, diff) { return jfail(ref z, "bad delta"); }
        let dc = pred + diff;
        z.comp[b].dcPred = i32(dc);
        if !mul2ShortsValid(dc, 1 << z.succLow) { return jfail(ref z, "can't merge dc and ac"); }
        data[0] = i16(dc * (1 << z.succLow));
    } else if getBit(ref z) {
        data[0] = i16.wrap(int(data[0]) + (1 << z.succLow));
    }
    true
}

// the refinement of one nonzero coefficient
priv fn refine(ref Jpeg z, *i16 p, int bit) unsafe {
    let v = int(p[0]);
    if getBit(ref z) && (v & bit) == 0 {
        p[0] = i16.wrap(v > 0 ? v + bit : v - bit);
    }
}

// stbi__jpeg_decode_block_prog_ac
priv fn decodeBlockProgAc(ref Jpeg z, *i16 data, int ha) : bool unsafe {
    if z.specStart == 0 { return jfail(ref z, "can't merge dc and ac"); }
    let dz = jpegDezigzag();
    if z.succHigh == 0 {
        let shift = z.succLow;
        if z.eobRun != 0 {
            z.eobRun -= 1;
            return true;
        }
        var k = z.specStart;
        loop {
            if z.codeBits < 16 { growBuffer(ref z); }
            let c = int((z.codeBuffer >> u32(32 - JPEG_FAST_BITS)) & u32((1 << JPEG_FAST_BITS) - 1));
            var r = int(z.fastAc[ha * 512 + c]);
            if r != 0 {
                k += (r >> 4) & 15;
                let s = r & 15;
                if s > z.codeBits { return jfail(ref z, "bad huffman code"); }
                z.codeBuffer <<= u32(s);
                z.codeBits -= s;
                let zig = int(dz[k]);
                k += 1;
                data[zig] = i16.wrap((r >> 8) * (1 << shift));
            } else {
                let rs = huffDecode(ref z, 4 + ha);
                if rs < 0 { return jfail(ref z, "bad huffman code"); }
                let s = rs & 15;
                r = rs >> 4;
                if s == 0 {
                    if r < 15 {
                        z.eobRun = 1 << r;
                        if r != 0 { z.eobRun += getBits(ref z, r); }
                        z.eobRun -= 1;
                        break;
                    }
                    k += 16;
                } else {
                    k += r;
                    let zig = int(dz[k]);
                    k += 1;
                    data[zig] = i16.wrap(extendReceive(ref z, s) * (1 << shift));
                }
            }
            if k > z.specEnd { break; }
        }
        return true;
    }
    let bit = 1 << z.succLow;
    if z.eobRun != 0 {
        z.eobRun -= 1;
        for k in z.specStart..=z.specEnd {
            let p = mem.offset(data, int(dz[k]));
            if p[0] != 0 { refine(ref z, p, bit); }
        }
        return true;
    }
    var k = z.specStart;
    loop {
        let rs = huffDecode(ref z, 4 + ha);
        if rs < 0 { return jfail(ref z, "bad huffman code"); }
        var s = rs & 15;
        var r = rs >> 4;
        if s == 0 {
            if r < 15 {
                z.eobRun = (1 << r) - 1;
                if r != 0 { z.eobRun += getBits(ref z, r); }
                r = 64;
            }
        } else {
            if s != 1 { return jfail(ref z, "bad huffman code"); }
            s = getBit(ref z) ? bit : -bit;
        }
        while k <= z.specEnd {
            let p = mem.offset(data, int(dz[k]));
            k += 1;
            if p[0] != 0 {
                refine(ref z, p, bit);
            } else {
                if r == 0 {
                    p[0] = i16.wrap(s);
                    break;
                }
                r -= 1;
            }
        }
        if k > z.specEnd { break; }
    }
    true
}

// stbi__clamp
@inline
priv fn clampByte(i32 x) : u8 {
    if x < 0 { return 0; }
    if x > 255 { return 255; }
    u8(x)
}

// stbi__idct_simd (SSE2; NEON's is the same arithmetic): stbi__idct_block's
// integer IDCT, constructed by stb to match it exactly, a whole row of
// eight coefficients per vector. The 32-bit halves of a row of products:
priv struct IdctWide {
    i32x4 l;
    i32x4 h;
}

// dct_rot: the products of interleaved x and y with c's (x, y) pairs
@inline
priv fn idctRot(i16x8 x, i16x8 y, i16x8 c) : IdctWide { IdctWide { l: x.zipLo(y).madd(c), h: x.zipHi(y).madd(c) } }

// dct_widen: v << 12 in 32 bits
@inline
priv fn idctWiden(i16x8 v) : IdctWide {
    let zero = i16x8.splat(0);
    IdctWide { l: zero.zipLo(v).asI32x4().sra(4), h: zero.zipHi(v).asI32x4().sra(4) }
}

@inline
priv fn idctAdd(IdctWide a, IdctWide b) : IdctWide { IdctWide { l: a.l + b.l, h: a.h + b.h } }
@inline
priv fn idctSub(IdctWide a, IdctWide b) : IdctWide { IdctWide { l: a.l - b.l, h: a.h - b.h } }

// dct_bfly32o: a + b and a - b with the bias, shifted down and packed
@inline
priv fn idctSum(IdctWide a, IdctWide b, i32x4 bias, int s) : i16x8 { ((a.l + bias) + b.l).sra(s).pack(((a.h + bias) + b.h).sra(s)) }
@inline
priv fn idctDif(IdctWide a, IdctWide b, i32x4 bias, int s) : i16x8 { ((a.l + bias) - b.l).sra(s).pack(((a.h + bias) - b.h).sra(s)) }

// dct_const(x, y): (x, y) in every pair of lanes
@inline
priv fn idctConst(int x, int y) : i16x8 { i32x4.splat(i32.wrap((y << 16) | (x & 0xffff))).asI16x8() }

// the eight rows of a block in flight
priv struct IdctRows {
    i16x8 r0;
    i16x8 r1;
    i16x8 r2;
    i16x8 r3;
    i16x8 r4;
    i16x8 r5;
    i16x8 r6;
    i16x8 r7;
}

// dct_pass
@inline
priv fn idctPass(IdctRows r, i32x4 bias, int shift) : IdctRows {
    // even part
    let t2e = idctRot(r.r2, r.r6, idctConst(2217, -5350));
    let t3e = idctRot(r.r2, r.r6, idctConst(5352, 2217));
    let t0e = idctWiden(r.r0 + r.r4);
    let t1e = idctWiden(r.r0 - r.r4);
    let x0 = idctAdd(t0e, t3e);
    let x3 = idctSub(t0e, t3e);
    let x1 = idctAdd(t1e, t2e);
    let x2 = idctSub(t1e, t2e);
    // odd part
    let y0o = idctRot(r.r7, r.r3, idctConst(-6811, -8034));
    let y2o = idctRot(r.r7, r.r3, idctConst(-8034, 4552));
    let y1o = idctRot(r.r5, r.r1, idctConst(6813, -1597));
    let y3o = idctRot(r.r5, r.r1, idctConst(-1597, 4552));
    let sum17 = r.r1 + r.r7;
    let sum35 = r.r3 + r.r5;
    let y4o = idctRot(sum17, sum35, idctConst(1131, 4816));
    let y5o = idctRot(sum17, sum35, idctConst(4816, -5681));
    let x4 = idctAdd(y0o, y4o);
    let x5 = idctAdd(y1o, y5o);
    let x6 = idctAdd(y2o, y5o);
    let x7 = idctAdd(y3o, y4o);
    IdctRows {
        r0: idctSum(x0, x7, bias, shift), r7: idctDif(x0, x7, bias, shift),
        r1: idctSum(x1, x6, bias, shift), r6: idctDif(x1, x6, bias, shift),
        r2: idctSum(x2, x5, bias, shift), r5: idctDif(x2, x5, bias, shift),
        r3: idctSum(x3, x4, bias, shift), r4: idctDif(x3, x4, bias, shift),
    }
}

// the 16-bit 8x8 transpose (dct_interleave16's three passes)
@inline
priv fn idctTranspose(IdctRows a) : IdctRows {
    let b = IdctRows {
        r0: a.r0.zipLo(a.r4), r4: a.r0.zipHi(a.r4), r1: a.r1.zipLo(a.r5), r5: a.r1.zipHi(a.r5),
        r2: a.r2.zipLo(a.r6), r6: a.r2.zipHi(a.r6), r3: a.r3.zipLo(a.r7), r7: a.r3.zipHi(a.r7),
    };
    let c = IdctRows {
        r0: b.r0.zipLo(b.r2), r2: b.r0.zipHi(b.r2), r1: b.r1.zipLo(b.r3), r3: b.r1.zipHi(b.r3),
        r4: b.r4.zipLo(b.r6), r6: b.r4.zipHi(b.r6), r5: b.r5.zipLo(b.r7), r7: b.r5.zipHi(b.r7),
    };
    IdctRows {
        r0: c.r0.zipLo(c.r1), r1: c.r0.zipHi(c.r1), r2: c.r2.zipLo(c.r3), r3: c.r2.zipHi(c.r3),
        r4: c.r4.zipLo(c.r5), r5: c.r4.zipHi(c.r5), r6: c.r6.zipLo(c.r7), r7: c.r6.zipHi(c.r7),
    }
}

// stbi__idct_simd: column pass, 16-bit transpose, row pass, pack and 8-bit
// transpose into the 8x8 block of bytes at out
priv fn idctBlock(*u8 out, int stride, *i16 d) unsafe {
    let src = mem.cast<u8>(d);
    let rows = IdctRows {
        r0: i16x8.load(src), r1: i16x8.load(mem.offset(src, 16)), r2: i16x8.load(mem.offset(src, 32)),
        r3: i16x8.load(mem.offset(src, 48)), r4: i16x8.load(mem.offset(src, 64)), r5: i16x8.load(mem.offset(src, 80)),
        r6: i16x8.load(mem.offset(src, 96)), r7: i16x8.load(mem.offset(src, 112)),
    };
    let r = idctPass(idctTranspose(idctPass(rows, i32x4.splat(512), 10)), i32x4.splat(65536 + (128 << 17)), 17);
    // dct_interleave8's three passes over the packed rows
    let p0 = r.r0.packU8(r.r1);
    let p1 = r.r2.packU8(r.r3);
    let p2 = r.r4.packU8(r.r5);
    let p3 = r.r6.packU8(r.r7);
    let a0 = p0.zipLo(p2);
    let a2 = p0.zipHi(p2);
    let a1 = p1.zipLo(p3);
    let a3 = p1.zipHi(p3);
    let b0 = a0.zipLo(a1);
    let b1 = a0.zipHi(a1);
    let b2 = a2.zipLo(a3);
    let b3 = a2.zipHi(a3);
    let c0 = b0.zipLo(b2);
    let c2 = b0.zipHi(b2);
    let c1 = b1.zipLo(b3);
    let c3 = b1.zipHi(b3);
    c0.storeLo(out);
    c0.shrBytes(8).storeLo(mem.offset(out, stride));
    c2.storeLo(mem.offset(out, 2 * stride));
    c2.shrBytes(8).storeLo(mem.offset(out, 3 * stride));
    c1.storeLo(mem.offset(out, 4 * stride));
    c1.shrBytes(8).storeLo(mem.offset(out, 5 * stride));
    c3.storeLo(mem.offset(out, 6 * stride));
    c3.shrBytes(8).storeLo(mem.offset(out, 7 * stride));
}

// stbi__get_marker
priv fn getMarker(ref Jpeg z) : int unsafe {
    if z.marker != JPEG_MARKER_NONE {
        let x = z.marker;
        z.marker = JPEG_MARKER_NONE;
        return x;
    }
    var x = jget8(ref z);
    if x != 0xff { return JPEG_MARKER_NONE; }
    while x == 0xff { x = jget8(ref z); }
    x
}

priv fn isRestart(int m) : bool { m >= 0xd0 && m <= 0xd7 }

// stbi__jpeg_reset
priv fn jpegReset(ref Jpeg z) {
    z.codeBits = 0;
    z.codeBuffer = 0;
    z.nomore = false;
    for k in 0..4 { z.comp[k].dcPred = 0; }
    z.marker = JPEG_MARKER_NONE;
    z.todo = z.restartInterval != 0 ? z.restartInterval : 0x7fffffff;
    z.eobRun = 0;
}

// the restart countdown after an MCU: false ends the scan (no restart
// marker where one is due: the rest stays as it is)
priv fn restartDue(ref Jpeg z) : bool unsafe {
    z.todo -= 1;
    if z.todo > 0 { return true; }
    if z.codeBits < 24 { growBuffer(ref z); }
    if !isRestart(z.marker) { return false; }
    jpegReset(ref z);
    true
}

// stbi__parse_entropy_coded_data
priv fn parseEntropyCodedData(ref Jpeg z) : bool unsafe {
    jpegReset(ref z);
    var [64]i16 block = [0; 64];
    let data = mem.addr(block[0]);
    if z.scanN == 1 {
        let n = z.order[0];
        let w = (z.comp[n].x + 7) >> 3;
        let h = (z.comp[n].y + 7) >> 3;
        for j in 0..h {
            for i in 0..w {
                if !z.progressive {
                    if !decodeBlock(ref z, data, n) { return false; }
                    idctBlock(mem.offset(z.comp[n].data, z.comp[n].w2 * j * 8 + i * 8), z.comp[n].w2, data);
                } else {
                    let c = mem.offset(z.comp[n].coeff, 64 * (i + j * z.comp[n].coeffW));
                    let ok = z.specStart == 0 ? decodeBlockProgDc(ref z, c, n) : decodeBlockProgAc(ref z, c, z.comp[n].ha);
                    if !ok { return false; }
                }
                if !restartDue(ref z) { return true; }
            }
        }
        return true;
    }
    for j in 0..z.mcuY {
        for i in 0..z.mcuX {
            for k in 0..z.scanN {
                let n = z.order[k];
                for y in 0..z.comp[n].v {
                    for x in 0..z.comp[n].h {
                        let bx = i * z.comp[n].h + x;
                        let by = j * z.comp[n].v + y;
                        if !z.progressive {
                            if !decodeBlock(ref z, data, n) { return false; }
                            idctBlock(mem.offset(z.comp[n].data, z.comp[n].w2 * by * 8 + bx * 8), z.comp[n].w2, data);
                        } else if !decodeBlockProgDc(ref z, mem.offset(z.comp[n].coeff, 64 * (bx + by * z.comp[n].coeffW)), n) {
                            return false;
                        }
                    }
                }
            }
            if !restartDue(ref z) { return true; }
        }
    }
    true
}

// stbi__jpeg_finish: dequantize and IDCT the progressive coefficients
priv fn jpegFinish(ref Jpeg z) unsafe {
    if !z.progressive { return; }
    for n in 0..z.imgN {
        let w = (z.comp[n].x + 7) >> 3;
        let h = (z.comp[n].y + 7) >> 3;
        let dq = z.comp[n].tq * 64;
        for j in 0..h {
            for i in 0..w {
                let data = mem.offset(z.comp[n].coeff, 64 * (i + j * z.comp[n].coeffW));
                for k in 0..64 { data[k] = i16.wrap(int(data[k]) * int(z.dequant[dq + k])); }
                idctBlock(mem.offset(z.comp[n].data, z.comp[n].w2 * j * 8 + i * 8), z.comp[n].w2, data);
            }
        }
    }
}

// stbi__process_marker
priv fn processMarker(ref Jpeg z, int m) : bool unsafe {
    if m == JPEG_MARKER_NONE { return jfail(ref z, "expected marker"); }
    if m == 0xDD {
        if jget16(ref z) != 4 { return jfail(ref z, "bad DRI len"); }
        z.restartInterval = jget16(ref z);
        return true;
    }
    if m == 0xDB {
        var l = jget16(ref z) - 2;
        let dz = jpegDezigzag();
        while l > 0 {
            let q = jget8(ref z);
            let p = q >> 4;
            let t = q & 15;
            if p != 0 && p != 1 { return jfail(ref z, "bad DQT type"); }
            if t > 3 { return jfail(ref z, "bad DQT table"); }
            for i in 0..64 { z.dequant[t * 64 + int(dz[i])] = u16(p != 0 ? jget16(ref z) : jget8(ref z)); }
            l -= p != 0 ? 129 : 65;
        }
        return l == 0;
    }
    if m == 0xC4 {
        var l = jget16(ref z) - 2;
        while l > 0 {
            var [16]int sizes = [0; 16];
            var n = 0;
            let q = jget8(ref z);
            let tc = q >> 4;
            let th = q & 15;
            if tc > 1 || th > 3 { return jfail(ref z, "bad DHT header"); }
            for i in 0..16 {
                sizes[i] = jget8(ref z);
                n += sizes[i];
            }
            if n > 256 { return jfail(ref z, "bad DHT header"); }
            l -= 17;
            let ok = buildHuffman(ref z.huff[tc * 4 + th], sizes);
            if !ok { return jfail(ref z, "bad code lengths"); }
            for i in 0..n {
                let v = u8(jget8(ref z));
                z.huff[tc * 4 + th].values[i] = v;
            }
            if tc != 0 { buildFastAc(ref z, th); }
            l -= n;
        }
        return l == 0;
    }
    if (m >= 0xE0 && m <= 0xEF) || m == 0xFE {
        var l = jget16(ref z);
        if l < 2 { return jfail(ref z, m == 0xFE ? "bad COM len" : "bad APP len"); }
        l -= 2;
        if m == 0xE0 && l >= 5 {
            var ok = true;
            for c in [74, 70, 73, 70, 0] { if jget8(ref z) != c { ok = false; } }
            l -= 5;
            if ok { z.jfif = true; }
        } else if m == 0xEE && l >= 12 {
            var ok = true;
            for c in [65, 100, 111, 98, 101, 0] { if jget8(ref z) != c { ok = false; } }
            l -= 6;
            if ok {
                jget8(ref z);
                jget16(ref z);
                jget16(ref z);
                z.app14 = jget8(ref z);
                l -= 6;
            }
        }
        jskip(ref z, l);
        return true;
    }
    jfail(ref z, "unknown marker")
}

// stbi__process_scan_header
priv fn processScanHeader(ref Jpeg z) : bool {
    let ls = jget16(ref z);
    z.scanN = jget8(ref z);
    if z.scanN < 1 || z.scanN > 4 || z.scanN > z.imgN { return jfail(ref z, "bad SOS component count"); }
    if ls != 6 + 2 * z.scanN { return jfail(ref z, "bad SOS len"); }
    for i in 0..z.scanN {
        let id = jget8(ref z);
        let q = jget8(ref z);
        var which = 0;
        while which < z.imgN && z.comp[which].id != id { which += 1; }
        if which == z.imgN { return jfail(ref z, "bad SOS component"); }
        z.comp[which].hd = q >> 4;
        if z.comp[which].hd > 3 { return jfail(ref z, "bad DC huff"); }
        z.comp[which].ha = q & 15;
        if z.comp[which].ha > 3 { return jfail(ref z, "bad AC huff"); }
        z.order[i] = which;
    }
    z.specStart = jget8(ref z);
    z.specEnd = jget8(ref z);
    let aa = jget8(ref z);
    z.succHigh = aa >> 4;
    z.succLow = aa & 15;
    if z.progressive {
        if z.specStart > 63 || z.specEnd > 63 || z.specStart > z.specEnd || z.succHigh > 13 || z.succLow > 13 {
            return jfail(ref z, "bad SOS");
        }
    } else {
        if z.specStart != 0 || z.succHigh != 0 || z.succLow != 0 { return jfail(ref z, "bad SOS"); }
        z.specEnd = 63;
    }
    true
}

// stbi__process_frame_header (STBI__SCAN_load)
priv fn processFrameHeader(ref Jpeg z) : bool unsafe {
    let lf = jget16(ref z);
    if lf < 11 { return jfail(ref z, "bad SOF len"); }
    if jget8(ref z) != 8 { return jfail(ref z, "only 8-bit"); }
    z.imgY = jget16(ref z);
    if z.imgY == 0 { return jfail(ref z, "no header height"); }
    z.imgX = jget16(ref z);
    if z.imgX == 0 { return jfail(ref z, "0 width"); }
    let c = jget8(ref z);
    if c != 3 && c != 1 && c != 4 { return jfail(ref z, "bad component count"); }
    z.imgN = c;
    if lf != 8 + 3 * c { return jfail(ref z, "bad SOF len"); }
    z.rgb = 0;
    for i in 0..c {
        z.comp[i].id = jget8(ref z);
        if c == 3 && z.comp[i].id == [82, 71, 66][i] { z.rgb += 1; }
        let q = jget8(ref z);
        z.comp[i].h = q >> 4;
        if z.comp[i].h == 0 || z.comp[i].h > 4 { return jfail(ref z, "bad H or V"); }
        z.comp[i].v = q & 15;
        if z.comp[i].v == 0 || z.comp[i].v > 4 { return jfail(ref z, "bad H or V"); }
        z.comp[i].tq = jget8(ref z);
        if z.comp[i].tq > 3 { return jfail(ref z, "bad TQ"); }
    }
    if !sizeValid(z.imgX, z.imgY, 4) { return jfail(ref z, "too large"); }
    var hMax = 1;
    var vMax = 1;
    for i in 0..c {
        hMax = max(hMax, z.comp[i].h);
        vMax = max(vMax, z.comp[i].v);
    }
    for i in 0..c {
        if hMax % z.comp[i].h != 0 { return jfail(ref z, "bad H or V"); }
        if vMax % z.comp[i].v != 0 { return jfail(ref z, "bad H or V"); }
    }
    z.hMax = hMax;
    z.vMax = vMax;
    z.mcuX = (z.imgX + hMax * 8 - 1) / (hMax * 8);
    z.mcuY = (z.imgY + vMax * 8 - 1) / (vMax * 8);
    for i in 0..c {
        z.comp[i].x = (z.imgX * z.comp[i].h + hMax - 1) / hMax;
        z.comp[i].y = (z.imgY * z.comp[i].v + vMax - 1) / vMax;
        z.comp[i].w2 = z.mcuX * z.comp[i].h * 8;
        z.comp[i].h2 = z.mcuY * z.comp[i].v * 8;
        z.comp[i].data = mem.allocZeroed<u8>(z.comp[i].w2 * z.comp[i].h2);
        if z.progressive {
            z.comp[i].coeffW = z.comp[i].w2 / 8;
            z.comp[i].coeff = mem.allocZeroed<i16>(z.comp[i].w2 * z.comp[i].h2);
        }
        if mem.isNull(z.comp[i].data) || (z.progressive && mem.isNull(z.comp[i].coeff)) { return jfail(ref z, "too large"); }
    }
    true
}

priv fn isSof(int m) : bool { m == 0xc0 || m == 0xc1 || m == 0xc2 }

// stbi__decode_jpeg_header (STBI__SCAN_load)
priv fn decodeJpegHeader(ref Jpeg z) : bool unsafe {
    z.jfif = false;
    z.app14 = -1;
    z.marker = JPEG_MARKER_NONE;
    var m = getMarker(ref z);
    if m != 0xd8 { return jfail(ref z, "no SOI"); }
    m = getMarker(ref z);
    while !isSof(m) {
        if !processMarker(ref z, m) { return false; }
        m = getMarker(ref z);
        while m == JPEG_MARKER_NONE {
            if z.pos >= z.len { return jfail(ref z, "no SOF"); }
            m = getMarker(ref z);
        }
    }
    z.progressive = m == 0xc2;
    processFrameHeader(ref z)
}

// stbi__skip_jpeg_junk_at_end
priv fn skipJunkAtEnd(ref Jpeg z) : int unsafe {
    while z.pos < z.len {
        var x = jget8(ref z);
        while x == 0xff {
            if z.pos >= z.len { return JPEG_MARKER_NONE; }
            x = jget8(ref z);
            if x != 0x00 && x != 0xff { return x; }
        }
    }
    JPEG_MARKER_NONE
}

// stbi__decode_jpeg_image
priv fn decodeJpegImage(ref Jpeg z) : bool unsafe {
    z.restartInterval = 0;
    if !decodeJpegHeader(ref z) { return false; }
    var m = getMarker(ref z);
    while m != 0xd9 {
        if m == 0xda {
            if !processScanHeader(ref z) { return false; }
            if !parseEntropyCodedData(ref z) { return false; }
            if z.marker == JPEG_MARKER_NONE { z.marker = skipJunkAtEnd(ref z); }
            m = getMarker(ref z);
            if isRestart(m) { m = getMarker(ref z); }
        } else if m == 0xdc {
            let ld = jget16(ref z);
            let nl = jget16(ref z);
            if ld != 4 { return jfail(ref z, "bad DNL len"); }
            if nl != z.imgY { return jfail(ref z, "bad DNL height"); }
            m = getMarker(ref z);
        } else {
            // stb returns here without finishing a progressive image: its
            // blocks stay unset (zero here, uninitialised in stb)
            if !processMarker(ref z, m) { return true; }
            m = getMarker(ref z);
        }
    }
    jpegFinish(ref z);
    true
}

// the resamplers: resample_row_1 (no copy), stbi__resample_row_v_2,
// stbi__resample_row_h_2, stbi__resample_row_hv_2 and
// stbi__resample_row_generic
priv fn resampleRow(*u8 out, *u8 near, *u8 far, int w, int hs, int vs) : *u8 unsafe {
    if hs == 1 && vs == 1 { return near; }
    if hs == 1 && vs == 2 {
        for i in 0..w { out[i] = u8((3 * int(near[i]) + int(far[i]) + 2) >> 2); }
        return out;
    }
    if hs == 2 && vs == 1 {
        if w == 1 {
            out[0] = near[0];
            out[1] = near[0];
            return out;
        }
        out[0] = near[0];
        out[1] = u8((int(near[0]) * 3 + int(near[1]) + 2) >> 2);
        var i = 1;
        while i < w - 1 {
            let n = 3 * int(near[i]) + 2;
            out[i * 2] = u8((n + int(near[i - 1])) >> 2);
            out[i * 2 + 1] = u8((n + int(near[i + 1])) >> 2);
            i += 1;
        }
        out[i * 2] = u8((int(near[w - 2]) * 3 + int(near[w - 1]) + 2) >> 2);
        out[i * 2 + 1] = near[w - 1];
        return out;
    }
    if hs == 2 && vs == 2 { return resampleRowHv2(out, near, far, w); }
    for i in 0..w {
        for j in 0..hs { out[i * hs + j] = near[i]; }
    }
    out
}

// stbi__resample_row_hv_2_simd: eight pixels at a time, the last ones and
// the edges as stbi__resample_row_hv_2 does them (the same bytes)
priv fn resampleRowHv2(*u8 out, *u8 near, *u8 far, int w) : *u8 unsafe {
    if w == 1 {
        let v = u8((3 * int(near[0]) + int(far[0]) + 2) >> 2);
        out[0] = v;
        out[1] = v;
        return out;
    }
    var t1 = 3 * int(near[0]) + int(far[0]);
    var i = 0;
    let zero = u8x16.splat(0);
    let bias = i16x8.splat(8);
    while i < ((w - 1) & ~7) {
        // 3 * near + far as 4 * near + (far - near), then the horizontal
        // pass: even = 4 * cur + (prev - cur), odd = 4 * cur + (next - cur)
        let farw = u8x16.loadLo(mem.offset(far, i)).zipLo(zero).asI16x8();
        let nearw = u8x16.loadLo(mem.offset(near, i)).zipLo(zero).asI16x8();
        let curr = nearw.shl(2) + (farw - nearw);
        let prev = curr.shlBytes(2).or(i16x8.splat(i16.wrap(t1)).shrBytes(14));
        let next = curr.shrBytes(2).or(i16x8.splat(i16.wrap(3 * int(near[i + 8]) + int(far[i + 8]))).shlBytes(14));
        let curb = curr.shl(2) + bias;
        let even = (prev - curr) + curb;
        let odd = (next - curr) + curb;
        even.zipLo(odd).shr(4).packU8(even.zipHi(odd).shr(4)).store(mem.offset(out, i * 2));
        t1 = 3 * int(near[i + 7]) + int(far[i + 7]);
        i += 8;
    }
    var t0 = t1;
    t1 = 3 * int(near[i]) + int(far[i]);
    out[i * 2] = u8((3 * t1 + t0 + 8) >> 4);
    i += 1;
    while i < w {
        t0 = t1;
        t1 = 3 * int(near[i]) + int(far[i]);
        out[i * 2 - 1] = u8((3 * t0 + t1 + 8) >> 4);
        out[i * 2] = u8((3 * t1 + t0 + 8) >> 4);
        i += 1;
    }
    out[w * 2 - 1] = u8((t1 + 2) >> 2);
    out
}

// stbi__YCbCr_to_RGB_simd, four bytes a pixel: eight pixels at a time,
// the rest as stbi__YCbCr_to_RGB_row (the same bytes)
priv fn ycbcrToRgbRow(*u8 out, *u8 y, *u8 pcb, *u8 pcr, int count) unsafe {
    var i = 0;
    let signflip = u8x16.splat(128);
    let zero = u8x16.splat(0);
    let crConst0 = i16x8.splat(5743);
    let crConst1 = i16x8.splat(-2925);
    let cbConst0 = i16x8.splat(-1410);
    let cbConst1 = i16x8.splat(7258);
    let xw = i16x8.splat(255);
    while i + 7 < count {
        let yw = signflip.zipLo(u8x16.loadLo(mem.offset(y, i))).asI16x8();
        let crw = zero.zipLo(u8x16.loadLo(mem.offset(pcr, i)).xor(signflip)).asI16x8();
        let cbw = zero.zipLo(u8x16.loadLo(mem.offset(pcb, i)).xor(signflip)).asI16x8();
        let yws = yw.shr(4);
        let rw = (crConst0.mulHi(crw) + yws).sra(4);
        let gw = ((cbConst0.mulHi(cbw) + yws) + crw.mulHi(crConst1)).sra(4);
        let bw = (yws + cbw.mulHi(cbConst1)).sra(4);
        let brb = rw.packU8(bw);
        let gxb = gw.packU8(xw);
        let t0 = brb.zipLo(gxb).asI16x8();
        let t1 = brb.zipHi(gxb).asI16x8();
        t0.zipLo(t1).store(mem.offset(out, i * 4));
        t0.zipHi(t1).store(mem.offset(out, i * 4 + 16));
        i += 8;
    }
    while i < count {
        let yFixed = (i32(y[i]) << 20) + (1 << 19);
        let cr = i32(pcr[i]) - 128;
        let cb = i32(pcb[i]) - 128;
        let r = (yFixed + cr * 1470208) >> 20;
        let g = (yFixed + cr * -748800 + ((cb * -360960) & -65536)) >> 20;
        let b = (yFixed + cb * 1858048) >> 20;
        let o = mem.offset(out, i * 4);
        o[0] = clampByte(r);
        o[1] = clampByte(g);
        o[2] = clampByte(b);
        o[3] = 255;
        i += 1;
    }
}

// stbi__blinn_8x8
priv fn blinn(int x, int y) : u8 {
    let t = x * y + 128;
    u8((t + (t >> 8)) >> 8)
}

priv fn freeComponents(ref Jpeg z) unsafe {
    for i in 0..4 {
        if !mem.isNull(z.comp[i].data) { mem.free(z.comp[i].data); }
        if !mem.isNull(z.comp[i].coeff) { mem.free(z.comp[i].coeff); }
        if !mem.isNull(z.comp[i].linebuf) { mem.free(z.comp[i].linebuf); }
    }
}

// load_jpeg_image with req_comp 4, into Image's RGBA8 pixels
priv fn convertJpeg(ref Jpeg z) : Image ! ImageError unsafe {
    let n = z.imgN;
    let w = z.imgX;
    let isRgb = n == 3 && (z.rgb == 3 || (z.app14 == 0 && !z.jfif));
    var [4]int hs = [1; 4];
    var [4]int vs = [1; 4];
    var [4]int ystep = [0; 4];
    var [4]int ypos = [0; 4];
    var [4]int wLores = [0; 4];
    var line0 = [mem.null<u8>(); 4];
    var line1 = [mem.null<u8>(); 4];
    var cout = [mem.null<u8>(); 4];
    for k in 0..n {
        z.comp[k].linebuf = mem.alloc<u8>(w + 3);
        hs[k] = z.hMax / z.comp[k].h;
        vs[k] = z.vMax / z.comp[k].v;
        ystep[k] = vs[k] >> 1;
        wLores[k] = (w + hs[k] - 1) / hs[k];
        line0[k] = z.comp[k].data;
        line1[k] = z.comp[k].data;
    }
    let px = mem.alloc<u8>(w * z.imgY * 4);
    if mem.isNull(px) { return ImageError.TooLarge; }
    for j in 0..z.imgY {
        let out = mem.offset(px, w * j * 4);
        for k in 0..n {
            let yBot = ystep[k] >= (vs[k] >> 1);
            cout[k] = resampleRow(z.comp[k].linebuf, yBot ? line1[k] : line0[k], yBot ? line0[k] : line1[k], wLores[k], hs[k], vs[k]);
            ystep[k] += 1;
            if ystep[k] >= vs[k] {
                ystep[k] = 0;
                line0[k] = line1[k];
                ypos[k] += 1;
                if ypos[k] < z.comp[k].y { line1[k] = mem.offset(line1[k], z.comp[k].w2); }
            }
        }
        let y = cout[0];
        if n == 3 {
            if isRgb {
                for i in 0..w {
                    let o = mem.offset(out, i * 4);
                    o[0] = y[i];
                    o[1] = cout[1][i];
                    o[2] = cout[2][i];
                    o[3] = 255;
                }
            } else {
                ycbcrToRgbRow(out, y, cout[1], cout[2], w);
            }
        } else if n == 4 {
            if z.app14 == 0 {
                for i in 0..w {
                    let m = int(cout[3][i]);
                    let o = mem.offset(out, i * 4);
                    o[0] = blinn(int(cout[0][i]), m);
                    o[1] = blinn(int(cout[1][i]), m);
                    o[2] = blinn(int(cout[2][i]), m);
                    o[3] = 255;
                }
            } else if z.app14 == 2 {
                ycbcrToRgbRow(out, y, cout[1], cout[2], w);
                for i in 0..w {
                    let m = int(cout[3][i]);
                    let o = mem.offset(out, i * 4);
                    o[0] = blinn(255 - int(o[0]), m);
                    o[1] = blinn(255 - int(o[1]), m);
                    o[2] = blinn(255 - int(o[2]), m);
                }
            } else {
                ycbcrToRgbRow(out, y, cout[1], cout[2], w);
            }
        } else {
            for i in 0..w {
                let o = mem.offset(out, i * 4);
                o[0] = y[i];
                o[1] = y[i];
                o[2] = y[i];
                o[3] = 255;
            }
        }
    }
    imageFromRaw(w, z.imgY, px)
}

// stbi__jpeg_test: the data opens with an SOI marker
priv fn isJpeg(view List<u8> data) : bool {
    var i = 0;
    if data.len == 0 || data[0] != 0xff { return false; }
    while i < data.len && data[i] == 0xff { i += 1; }
    i < data.len && data[i] == 0xd8
}

// stbi__jpeg_load
priv fn jpegDecode(view List<u8> data) : Image ! ImageError unsafe {
    if !isJpeg(data) { return ImageError.Unknown; }
    let z = mem.allocZeroed<Jpeg>(1);
    defer {
        freeComponents(ref z[0]);
        mem.free(z);
    }
    z[0].src = data.asSlice().data();
    z[0].len = data.len;
    z[0].marker = JPEG_MARKER_NONE;
    if !decodeJpegImage(ref z[0]) {
        let why = JPEG_ERRORS[z[0].error];
        return why == "too large" ? ImageError.TooLarge : (why == "only 8-bit" ? ImageError.Unsupported("JPEG: 12-bit samples")
                : ImageError.Corrupt("JPEG: {why}"));
    }
    convertJpeg(ref z[0])
}
