// MP3 decoding: MPEG-1, MPEG-2 and MPEG-2.5 Layer III, mono, stereo,
// joint (mid/side and intensity) stereo, free-format bit rates and the
// bit reservoir. It is a port of minimp3's Layer III decoder
// (github.com/lieff/minimp3, CC0) and gives the same samples as minimp3
// built for float output without SIMD. A Xing or Info frame is skipped,
// and its LAME encoder delay and padding are cut, so loops are gapless.
// Layer I and II files are refused.

const MP3_MAX_FREE_FORMAT = 2304;
const MP3_MAX_PAYLOAD = 2304;
const MP3_MAX_RESERVOIR = 511;
const MP3_MAINDATA = 2815;          // MP3_MAX_RESERVOIR + MP3_MAX_PAYLOAD
// zeros past the main data and the file: damaged Huffman data may read on
const MP3_SLACK = 4096;
const MP3_SHORT_BLOCK = 2;
const MP3_STOP_BLOCK = 3;
const MP3_MAX_SCFI = 44;            // (255 - 4 - 210 + 3) & ~3

// Mp3Bits reads big-endian bits from main data or a frame.
struct Mp3Bits {
    *u8 buf;
    int pos;
    int limit;    // in bits
}

impl Mp3Bits {
    fn get(ref self, int n) : int unsafe {
        let s = self.pos & 7;
        var shl = n + s;
        let p = mem.offset(self.buf, self.pos >> 3);
        self.pos += n;
        if self.pos > self.limit { return 0; }
        var next = int(p[0]) & (255 >> s);
        var cache = 0;
        var i = 1;
        loop {
            shl -= 8;
            if shl <= 0 { break; }
            cache = cache | (next << shl);
            next = int(p[i]);
            i += 1;
        }
        cache | (next >> -shl)
    }
}

// Mp3Gr is one granule's side information for one channel.
struct Mp3Gr {
    int sfb;              // its band widths: an index into MP3_SFB
    int part23;
    int bigValues;
    int sfCompress;
    int globalGain;
    int blockType;
    int mixed;
    int nLong;
    int nShort;
    [3]int tableSelect;
    [3]int regionCount;
    [3]int subblockGain;
    int preflag;
    int sfScale;
    int count1Table;
    int scfsi;
}

fn mp3Gr() : Mp3Gr {
    Mp3Gr {
        sfb: 0, part23: 0, bigValues: 0, sfCompress: 0, globalGain: 0, blockType: 0, mixed: 0,
        nLong: 0, nShort: 0, tableSelect: [0, 0, 0], regionCount: [0, 0, 0], subblockGain: [0, 0, 0],
        preflag: 0, sfScale: 0, count1Table: 0, scfsi: 0,
    }
}

// ---------------------------------------------------------------- headers

fn mp3IsMono(*u8 h) : bool unsafe { (int(h[3]) & 192) == 192 }
fn mp3IsMsStereo(*u8 h) : bool unsafe { (int(h[3]) & 224) == 96 }
fn mp3IsFreeFormat(*u8 h) : bool unsafe { (int(h[2]) & 240) == 0 }
fn mp3IsCrc(*u8 h) : bool unsafe { (int(h[1]) & 1) == 0 }
fn mp3IsMpeg1(*u8 h) : bool unsafe { (int(h[1]) & 8) != 0 }
fn mp3IsNotMpeg25(*u8 h) : bool unsafe { (int(h[1]) & 16) != 0 }
fn mp3IsIStereo(*u8 h) : bool unsafe { (int(h[3]) & 16) != 0 }
fn mp3IsMsBit(*u8 h) : bool unsafe { (int(h[3]) & 32) != 0 }
fn mp3Layer(*u8 h) : int unsafe { (int(h[1]) >> 1) & 3 }
fn mp3BitrateIndex(*u8 h) : int unsafe { int(h[2]) >> 4 }
fn mp3RateIndex(*u8 h) : int unsafe { (int(h[2]) >> 2) & 3 }
// mp3MyRate numbers the nine sample rates: 0-2 MPEG-2.5, 3-5 MPEG-2, 6-8 MPEG-1.
fn mp3MyRate(*u8 h) : int unsafe { mp3RateIndex(h) + ((int(h[1]) >> 3) & 1) * 3 + ((int(h[1]) >> 4) & 1) * 3 }

fn mp3HdrValid(*u8 h) : bool unsafe {
    int(h[0]) == 255 && ((int(h[1]) & 240) == 240 || (int(h[1]) & 254) == 226) && mp3Layer(h) != 0 && mp3BitrateIndex(h) != 15 && mp3RateIndex(h) != 3
}

fn mp3HdrCompare(*u8 h1, *u8 h2) : bool unsafe {
    mp3HdrValid(h2) && ((int(h1[1]) ^ int(h2[1])) & 254) == 0 && ((int(h1[2]) ^ int(h2[2])) & 12) == 0 && mp3IsFreeFormat(h1) == mp3IsFreeFormat(h2)
}

const [15]u8 MP3_KBPS_MPEG2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
const [15]u8 MP3_KBPS_MPEG1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 255, 255];

// mp3Kbps is a Layer III frame's bit rate (0 for free format).
fn mp3Kbps(*u8 h) : int unsafe {
    let i = mp3BitrateIndex(h);
    if !mp3IsMpeg1(h) { return int(MP3_KBPS_MPEG2[i]); }
    if i == 13 { return 256; }
    if i == 14 { return 320; }
    int(MP3_KBPS_MPEG1[i])
}

fn mp3Hz(*u8 h) : int unsafe {
    let base = match mp3RateIndex(h) {
        0 => 44100,
        1 => 48000,
        _ => 32000,
    };
    var hz = base;
    if !mp3IsMpeg1(h) { hz = hz >> 1; }
    if !mp3IsNotMpeg25(h) { hz = hz >> 1; }
    hz
}

// mp3FrameSamples is 1152 for MPEG-1 Layer III, 576 for MPEG-2 and 2.5.
fn mp3FrameSamples(*u8 h) : int unsafe { (int(h[1]) & 14) == 2 ? 576 : 1152 }

fn mp3FrameBytes(*u8 h, int freeFormat) : int unsafe {
    let n = mp3FrameSamples(h) * mp3Kbps(h) * 125 / mp3Hz(h);
    n != 0 ? n : freeFormat
}

fn mp3Padding(*u8 h) : int unsafe { (int(h[2]) & 2) != 0 ? 1 : 0 }

fn mp3MatchFrame(*u8 hdr, int bytes, int frameBytes) : bool unsafe {
    var i = 0;
    for n in 0..10 {
        let h = mem.offset(hdr, i);
        i += mp3FrameBytes(h, frameBytes) + mp3Padding(h);
        if i + 4 > bytes { return n > 0; }
        if !mp3HdrCompare(hdr, mem.offset(hdr, i)) { return false; }
    }
    true
}

// mp3FindFrame finds the first frame at or after p[0] that ten more
// frames follow (or the end), as (offset, its size with padding, the
// free-format frame size); size 0 when there is none.
fn mp3FindFrame(*u8 p, int bytes, int freeFormat) : (int, int, int) unsafe {
    var ff = freeFormat;
    var i = 0;
    while i < bytes - 4 {
        let h = mem.offset(p, i);
        if mp3HdrValid(h) {
            var frameBytes = mp3FrameBytes(h, ff);
            var withPad = frameBytes + mp3Padding(h);
            var k = 4;
            while frameBytes == 0 && k < MP3_MAX_FREE_FORMAT && i + 2 * k < bytes - 4 {
                if mp3HdrCompare(h, mem.offset(h, k)) {
                    let fb = k - mp3Padding(h);
                    let nextFb = fb + mp3Padding(mem.offset(h, k));
                    if !(i + k + nextFb + 4 > bytes || !mp3HdrCompare(h, mem.offset(h, k + nextFb))) {
                        withPad = k;
                        frameBytes = fb;
                        ff = fb;
                    }
                }
                k += 1;
            }
            if (frameBytes != 0 && i + withPad <= bytes && mp3MatchFrame(h, bytes - i, frameBytes)) || (i == 0 && withPad == bytes) {
                return (i, withPad, ff);
            }
            ff = 0;
        }
        i += 1;
    }
    (bytes, 0, ff)
}

// ---------------------------------------------------------------- side info and scalefactors

// mp3SideInfo reads the side information of a frame's granules into gr
// and returns main_data_begin, or -1 when it is damaged.
fn mp3SideInfo(ref Mp3Bits bs, *Mp3Gr gr, *u8 hdr) : int unsafe {
    var scfsi = 0;
    var mainDataBegin = 0;
    var part23Sum = 0;
    var srIdx = mp3MyRate(hdr);
    if srIdx != 0 { srIdx -= 1; }
    var grCount = mp3IsMono(hdr) ? 1 : 2;
    let mpeg1 = mp3IsMpeg1(hdr);
    if mpeg1 {
        grCount *= 2;
        mainDataBegin = ref bs.get(9);
        scfsi = ref bs.get(7 + grCount);
    } else {
        mainDataBegin = ref bs.get(8 + grCount) >> grCount;
    }
    var g = 0;
    while g < grCount {
        let r = mem.offset(gr, g);
        if mp3IsMono(hdr) { scfsi = scfsi << 4; }
        r[0].part23 = ref bs.get(12);
        part23Sum += r[0].part23;
        r[0].bigValues = ref bs.get(9);
        if r[0].bigValues > 288 { return -1; }
        r[0].globalGain = ref bs.get(8);
        r[0].sfCompress = ref bs.get(mpeg1 ? 4 : 9);
        r[0].sfb = srIdx * 23;
        r[0].nLong = 22;
        r[0].nShort = 0;
        var tables = 0;
        if ref bs.get(1) != 0 {
            r[0].blockType = ref bs.get(2);
            if r[0].blockType == 0 { return -1; }
            r[0].mixed = ref bs.get(1);
            r[0].regionCount[0] = 7;
            r[0].regionCount[1] = 255;
            if r[0].blockType == MP3_SHORT_BLOCK {
                scfsi = scfsi & 3855;
                if r[0].mixed == 0 {
                    r[0].regionCount[0] = 8;
                    r[0].sfb = 184 + srIdx * 40;
                    r[0].nLong = 0;
                    r[0].nShort = 39;
                } else {
                    r[0].sfb = 504 + srIdx * 40;
                    r[0].nLong = mpeg1 ? 8 : 6;
                    r[0].nShort = 30;
                }
            }
            tables = ref bs.get(10) << 5;
            r[0].subblockGain[0] = ref bs.get(3);
            r[0].subblockGain[1] = ref bs.get(3);
            r[0].subblockGain[2] = ref bs.get(3);
        } else {
            r[0].blockType = 0;
            r[0].mixed = 0;
            tables = ref bs.get(15);
            r[0].regionCount[0] = ref bs.get(4);
            r[0].regionCount[1] = ref bs.get(3);
            r[0].regionCount[2] = 255;
        }
        r[0].tableSelect[0] = tables >> 10;
        r[0].tableSelect[1] = (tables >> 5) & 31;
        r[0].tableSelect[2] = tables & 31;
        r[0].preflag = mpeg1 ? ref bs.get(1) : (r[0].sfCompress >= 500 ? 1 : 0);
        r[0].sfScale = ref bs.get(1);
        r[0].count1Table = ref bs.get(1);
        r[0].scfsi = (scfsi >> 12) & 15;
        scfsi = scfsi << 4;
        g += 1;
    }
    if part23Sum + bs.pos > bs.limit + mainDataBegin * 8 { return -1; }
    mainDataBegin
}

// mp3ReadScalefactors reads the scalefactors of up to four partitions,
// copying a partition's from ist (the last granule's) where scfsi says.
fn mp3ReadScalefactors(*int scf, *u8 ist, *int sizes, int part, ref Mp3Bits bs, int scfsi0) unsafe {
    var s = scf;
    var ip = ist;
    var scfsi = scfsi0;
    var i = 0;
    while i < 4 && MP3_SCF_PARTS[part + i] != 0 {
        let cnt = int(MP3_SCF_PARTS[part + i]);
        if (scfsi & 8) != 0 {
            for k in 0..cnt { s[k] = int(ip[k]); }
        } else {
            let bits = sizes[i];
            if bits == 0 {
                for k in 0..cnt {
                    s[k] = 0;
                    ip[k] = 0;
                }
            } else {
                let maxScf = scfsi < 0 ? (1 << bits) - 1 : -1;
                for k in 0..cnt {
                    let v = ref bs.get(bits);
                    ip[k] = u8.wrap(v == maxScf ? -1 : v);
                    s[k] = v;
                }
            }
        }
        ip = mem.offset(ip, cnt);
        s = mem.offset(s, cnt);
        i += 1;
        scfsi *= 2;
    }
    s[0] = 0;
    s[1] = 0;
    s[2] = 0;
}

// mp3LdexpQ2 is y * 2^(-e/4).
fn mp3LdexpQ2(f32 y0, int e0) : f32 {
    var y = y0;
    var left = e0;
    loop {
        let e = left < 120 ? left : 120;
        y *= MP3_EXPFRAC[e & 3] * f32((1 << 30) >> (e >> 2));
        left -= e;
        if left <= 0 { break; }
    }
    y
}

fn mp3DecodeScalefactors(*u8 hdr, *u8 ist, ref Mp3Bits bs, *Mp3Gr gr, *f32 scf, int ch, *int iscf) unsafe {
    var part = (gr[0].nShort != 0 ? 1 : 0) + (gr[0].nLong == 0 ? 1 : 0);
    part *= 28;
    var [4]int sizes;
    let scfShift = gr[0].sfScale + 1;
    var scfsi = gr[0].scfsi;
    if mp3IsMpeg1(hdr) {
        let p = int(MP3_SCFC[gr[0].sfCompress]);
        sizes[0] = p >> 2;
        sizes[1] = p >> 2;
        sizes[2] = p & 3;
        sizes[3] = p & 3;
    } else {
        let ist2 = mp3IsIStereo(hdr) && ch != 0 ? 1 : 0;
        var sfc = gr[0].sfCompress >> ist2;
        var k = ist2 * 12;
        while sfc >= 0 {
            var modprod = 1;
            var i = 3;
            while i >= 0 {
                let m = int(MP3_MOD[k + i]);
                sizes[i] = sfc / modprod % m;
                modprod *= m;
                i -= 1;
            }
            sfc -= modprod;
            k += 4;
        }
        part += k;
        scfsi = -16;
    }
    mp3ReadScalefactors(iscf, ist, mem.cast<int>(mem.addr(sizes)), part, ref bs, scfsi);
    if gr[0].nShort != 0 {
        let sh = 3 - scfShift;
        var i = 0;
        while i < gr[0].nShort {
            iscf[gr[0].nLong + i] += gr[0].subblockGain[0] << sh;
            iscf[gr[0].nLong + i + 1] += gr[0].subblockGain[1] << sh;
            iscf[gr[0].nLong + i + 2] += gr[0].subblockGain[2] << sh;
            i += 3;
        }
    } else if gr[0].preflag != 0 {
        for i in 0..10 { iscf[11 + i] += int(MP3_PREAMP[i]); }
    }
    let gainExp = gr[0].globalGain - 4 - 210 - (mp3IsMsStereo(hdr) ? 2 : 0);
    let gain = mp3LdexpQ2(f32(1 << (MP3_MAX_SCFI / 4)), MP3_MAX_SCFI - gainExp);
    for i in 0..(gr[0].nLong + gr[0].nShort) {
        scf[i] = mp3LdexpQ2(gain, iscf[i] << scfShift);
    }
}

fn mp3Pow43(int x0) : f32 {
    var x = x0;
    if x < 129 { return MP3_POW43[16 + x]; }
    var mult = 256.0f32;
    if x < 1024 {
        mult = 16.0;
        x = x << 3;
    }
    let sign = (2 * x) & 64;
    let frac = f32((x & 63) - sign) / f32((x & ~63) + sign);
    MP3_POW43[16 + ((x + sign) >> 6)] * (1.0 + frac * ((4.0 / 3.0) + frac * (2.0 / 9.0))) * mult
}

// ---------------------------------------------------------------- Huffman

// mp3Huffman decodes a granule's spectrum into dst, scaled by its
// scalefactors, and leaves bs at limit.
fn mp3Huffman(*f32 dst0, ref Mp3Bits bs, *Mp3Gr gr, *f32 scf0, int limit) unsafe {
    var dst = dst0;
    var scf = scf0;
    var one = 0.0f32;
    var ireg = 0;
    var bigValCnt = gr[0].bigValues;
    var sfb = gr[0].sfb;
    let buf = bs.buf;
    var ni = bs.pos >> 3;    // the next byte to load
    var u32 cache = ((((u32(buf[ni]) * 256 + u32(buf[ni + 1])) * 256 + u32(buf[ni + 2])) * 256 + u32(buf[ni + 3])) << u32(bs.pos & 7));
    var sh = (bs.pos & 7) - 8;
    ni += 4;
    var np = 0;
    while bigValCnt > 0 {
        let tabNum = gr[0].tableSelect[ireg];
        var sfbCnt = gr[0].regionCount[ireg];
        ireg += 1;
        let cb = int(MP3_HUFF_AT[tabNum]);
        let linbits = int(MP3_LINBITS[tabNum]);
        loop {
            np = int(MP3_SFB[sfb]) / 2;
            sfb += 1;
            var pairs = bigValCnt < np ? bigValCnt : np;
            one = scf[0];
            scf = mem.offset(scf, 1);
            loop {
                var w = 5;
                var leaf = int(MP3_HUFF[cb + int(cache >> u32(32 - w))]);
                while leaf < 0 {
                    cache = cache << u32(w);
                    sh += w;
                    w = leaf & 7;
                    leaf = int(MP3_HUFF[cb + int(cache >> u32(32 - w)) - (leaf >> 3)]);
                }
                cache = cache << u32(leaf >> 8);
                sh += leaf >> 8;
                for j in 0..2 {
                    var lsb = leaf & 15;
                    if linbits != 0 && lsb == 15 {
                        lsb += int(cache >> u32(32 - linbits));
                        cache = cache << u32(linbits);
                        sh += linbits;
                        while sh >= 0 {
                            cache = cache | (u32(buf[ni]) << u32(sh));
                            ni += 1;
                            sh -= 8;
                        }
                        dst[0] = one * mp3Pow43(lsb) * ((cache & 2147483648) != 0 ? -1.0f32 : 1.0f32);
                    } else {
                        dst[0] = MP3_POW43[16 + lsb - 16 * int(cache >> 31)] * one;
                    }
                    if lsb != 0 {
                        cache = cache << 1;
                        sh += 1;
                    }
                    dst = mem.offset(dst, 1);
                    leaf = leaf >> 4;
                }
                while sh >= 0 {
                    cache = cache | (u32(buf[ni]) << u32(sh));
                    ni += 1;
                    sh -= 8;
                }
                pairs -= 1;
                if pairs <= 0 { break; }
            }
            bigValCnt -= np;
            if bigValCnt <= 0 { break; }
            sfbCnt -= 1;
            if sfbCnt < 0 { break; }
        }
    }
    np = 1 - bigValCnt;
    let c1 = gr[0].count1Table != 0;
    loop {
        var leaf = c1 ? int(MP3_COUNT1B[int(cache >> 28)]) : int(MP3_COUNT1A[int(cache >> 28)]);
        if (leaf & 8) == 0 {
            let at = (leaf >> 3) + int((cache << 4) >> u32(32 - (leaf & 3)));
            leaf = c1 ? int(MP3_COUNT1B[at]) : int(MP3_COUNT1A[at]);
        }
        cache = cache << u32(leaf & 7);
        sh += leaf & 7;
        let bspos = ni * 8 - 24 + sh;
        if bspos > limit { break; }
        np -= 1;
        if np == 0 {
            np = int(MP3_SFB[sfb]) / 2;
            sfb += 1;
            if np == 0 { break; }
            one = scf[0];
            scf = mem.offset(scf, 1);
        }
        if (leaf & 128) != 0 {
            dst[0] = (cache & 2147483648) != 0 ? -one : one;
            cache = cache << 1;
            sh += 1;
        }
        if (leaf & 64) != 0 {
            dst[1] = (cache & 2147483648) != 0 ? -one : one;
            cache = cache << 1;
            sh += 1;
        }
        np -= 1;
        if np == 0 {
            np = int(MP3_SFB[sfb]) / 2;
            sfb += 1;
            if np == 0 { break; }
            one = scf[0];
            scf = mem.offset(scf, 1);
        }
        if (leaf & 32) != 0 {
            dst[2] = (cache & 2147483648) != 0 ? -one : one;
            cache = cache << 1;
            sh += 1;
        }
        if (leaf & 16) != 0 {
            dst[3] = (cache & 2147483648) != 0 ? -one : one;
            cache = cache << 1;
            sh += 1;
        }
        while sh >= 0 {
            cache = cache | (u32(buf[ni]) << u32(sh));
            ni += 1;
            sh -= 8;
        }
        dst = mem.offset(dst, 4);
    }
    bs.pos = limit;
}

// ---------------------------------------------------------------- stereo

fn mp3MidSide(*f32 left, int n) unsafe {
    let right = mem.offset(left, 576);
    for i in 0..n {
        let a = left[i];
        let b = right[i];
        left[i] = a + b;
        right[i] = a - b;
    }
}

fn mp3IntensityBand(*f32 left, int n, f32 kl, f32 kr) unsafe {
    for i in 0..n {
        left[i + 576] = left[i] * kr;
        left[i] = left[i] * kl;
    }
}

// mp3StereoTopBand finds, per short window (or overall), the last band of
// the right channel that is not silent.
fn mp3StereoTopBand(*f32 right0, int sfb, int nbands, *int maxBand) unsafe {
    var right = right0;
    maxBand[0] = -1;
    maxBand[1] = -1;
    maxBand[2] = -1;
    for i in 0..nbands {
        let w = int(MP3_SFB[sfb + i]);
        var k = 0;
        while k < w {
            if right[k] != 0.0 || right[k + 1] != 0.0 {
                maxBand[i % 3] = i;
                break;
            }
            k += 2;
        }
        right = mem.offset(right, w);
    }
}

fn mp3StereoProcess(*f32 left0, *u8 ist, int sfb, *u8 hdr, *int maxBand, int mpeg2Sh) unsafe {
    var left = left0;
    let maxPos = mp3IsMpeg1(hdr) ? 7 : 64;
    var i = 0;
    while MP3_SFB[sfb + i] != 0 {
        let w = int(MP3_SFB[sfb + i]);
        let ipos = int(ist[i]);
        if i > maxBand[i % 3] && ipos < maxPos {
            let s = mp3IsMsBit(hdr) ? 1.41421356f32 : 1.0f32;
            var kl = 0.0f32;
            var kr = 0.0f32;
            if mp3IsMpeg1(hdr) {
                kl = MP3_PAN[2 * ipos];
                kr = MP3_PAN[2 * ipos + 1];
            } else {
                kl = 1.0;
                kr = mp3LdexpQ2(1.0, ((ipos + 1) >> 1) << mpeg2Sh);
                if (ipos & 1) != 0 {
                    kl = kr;
                    kr = 1.0;
                }
            }
            mp3IntensityBand(left, w, kl * s, kr * s);
        } else if mp3IsMsBit(hdr) {
            mp3MidSide(left, w);
        }
        left = mem.offset(left, w);
        i += 1;
    }
}

fn mp3IntensityStereo(*f32 left, *u8 ist, *Mp3Gr gr, *u8 hdr) unsafe {
    var [3]int maxBand;
    let mb = mem.cast<int>(mem.addr(maxBand));
    let nSfb = gr[0].nLong + gr[0].nShort;
    let maxBlocks = gr[0].nShort != 0 ? 3 : 1;
    mp3StereoTopBand(mem.offset(left, 576), gr[0].sfb, nSfb, mb);
    if gr[0].nLong != 0 {
        let m = max(max(mb[0], mb[1]), mb[2]);
        mb[0] = m;
        mb[1] = m;
        mb[2] = m;
    }
    for i in 0..maxBlocks {
        let defaultPos = mp3IsMpeg1(hdr) ? 3 : 0;
        let itop = nSfb - maxBlocks + i;
        let prev = itop - maxBlocks;
        ist[itop] = mb[i] >= prev ? u8(defaultPos) : ist[prev];
    }
    mp3StereoProcess(left, ist, gr[0].sfb, hdr, mb, gr[1].sfCompress & 1);
}

// ---------------------------------------------------------------- the IMDCT

fn mp3Reorder(*f32 grbuf, *f32 scratch, int sfb0) unsafe {
    var sfb = sfb0;
    var src = grbuf;
    var d = 0;
    loop {
        let len = int(MP3_SFB[sfb]);
        if len == 0 { break; }
        for i in 0..len {
            scratch[d] = src[0];
            scratch[d + 1] = src[len];
            scratch[d + 2] = src[2 * len];
            d += 3;
            src = mem.offset(src, 1);
        }
        sfb += 3;
        src = mem.offset(src, 2 * len);
    }
    for i in 0..d { grbuf[i] = scratch[i]; }
}

fn mp3Antialias(*f32 grbuf0, int nbands0) unsafe {
    var grbuf = grbuf0;
    var nbands = nbands0;
    while nbands > 0 {
        for i in 0..8 {
            let u = grbuf[18 + i];
            let d = grbuf[17 - i];
            grbuf[18 + i] = u * MP3_AA[i] - d * MP3_AA[8 + i];
            grbuf[17 - i] = u * MP3_AA[8 + i] + d * MP3_AA[i];
        }
        nbands -= 1;
        grbuf = mem.offset(grbuf, 18);
    }
}

fn mp3Dct39(*f32 y) unsafe {
    var s0 = y[0];
    var s2 = y[2];
    var s4 = y[4];
    var s6 = y[6];
    var s8 = y[8];
    var t0 = s0 + s6 * 0.5;
    s0 -= s6;
    var t4 = (s4 + s2) * 0.93969262;
    var t2 = (s8 + s2) * 0.76604444;
    s6 = (s4 - s8) * 0.17364818;
    s4 += s8 - s2;

    s2 = s0 - s4 * 0.5;
    y[4] = s4 + s0;
    s8 = t0 - t2 + s6;
    s0 = t0 - t4 + t2;
    s4 = t0 + t4 - s6;

    var s1 = y[1];
    var s3 = y[3];
    var s5 = y[5];
    var s7 = y[7];

    s3 *= 0.86602540;
    t0 = (s5 + s1) * 0.98480775;
    t4 = (s5 - s7) * 0.34202014;
    t2 = (s1 + s7) * 0.64278761;
    s1 = (s1 - s5 - s7) * 0.86602540;

    s5 = t0 - s3 - t2;
    s7 = t4 - s3 - t0;
    s3 = t4 + s3 - t2;

    y[0] = s4 - s7;
    y[1] = s2 + s1;
    y[2] = s0 - s3;
    y[3] = s8 + s5;
    y[5] = s8 - s5;
    y[6] = s0 + s3;
    y[7] = s2 - s1;
    y[8] = s4 + s7;
}

fn mp3Imdct36(*f32 grbuf0, *f32 overlap0, int win, int nbands) unsafe {
    var grbuf = grbuf0;
    var overlap = overlap0;
    var [9]f32 co;
    var [9]f32 si;
    let c = mem.cast<f32>(mem.addr(co));
    let s = mem.cast<f32>(mem.addr(si));
    for j in 0..nbands {
        c[0] = -grbuf[0];
        s[0] = grbuf[17];
        for i in 0..4 {
            s[8 - 2 * i] = grbuf[4 * i + 1] - grbuf[4 * i + 2];
            c[1 + 2 * i] = grbuf[4 * i + 1] + grbuf[4 * i + 2];
            s[7 - 2 * i] = grbuf[4 * i + 4] - grbuf[4 * i + 3];
            c[2 + 2 * i] = -(grbuf[4 * i + 3] + grbuf[4 * i + 4]);
        }
        mp3Dct39(c);
        mp3Dct39(s);
        s[1] = -s[1];
        s[3] = -s[3];
        s[5] = -s[5];
        s[7] = -s[7];
        for i in 0..9 {
            let ovl = overlap[i];
            let sum = c[i] * MP3_TWID9[9 + i] + s[i] * MP3_TWID9[i];
            overlap[i] = c[i] * MP3_TWID9[i] - s[i] * MP3_TWID9[9 + i];
            grbuf[i] = ovl * MP3_MDCT_WIN[win + i] - sum * MP3_MDCT_WIN[win + 9 + i];
            grbuf[17 - i] = ovl * MP3_MDCT_WIN[win + 9 + i] + sum * MP3_MDCT_WIN[win + i];
        }
        grbuf = mem.offset(grbuf, 18);
        overlap = mem.offset(overlap, 9);
    }
}

fn mp3Idct3(f32 x0, f32 x1, f32 x2, *f32 dst) unsafe {
    let m1 = x1 * 0.86602540;
    let a1 = x0 - x2 * 0.5;
    dst[1] = x0 + x2;
    dst[0] = a1 + m1;
    dst[2] = a1 - m1;
}

fn mp3Imdct12(*f32 x, *f32 dst, *f32 overlap) unsafe {
    var [3]f32 co;
    var [3]f32 si;
    let c = mem.cast<f32>(mem.addr(co));
    let s = mem.cast<f32>(mem.addr(si));
    mp3Idct3(-x[0], x[6] + x[3], x[12] + x[9], c);
    mp3Idct3(x[15], x[12] - x[9], x[6] - x[3], s);
    s[1] = -s[1];
    for i in 0..3 {
        let ovl = overlap[i];
        let sum = c[i] * MP3_TWID3[3 + i] + s[i] * MP3_TWID3[i];
        overlap[i] = c[i] * MP3_TWID3[i] - s[i] * MP3_TWID3[3 + i];
        dst[i] = ovl * MP3_TWID3[2 - i] - sum * MP3_TWID3[5 - i];
        dst[5 - i] = ovl * MP3_TWID3[5 - i] + sum * MP3_TWID3[2 - i];
    }
}

fn mp3ImdctShort(*f32 grbuf0, *f32 overlap0, int nbands) unsafe {
    var grbuf = grbuf0;
    var overlap = overlap0;
    var [18]f32 tmp;
    let t = mem.cast<f32>(mem.addr(tmp));
    for b in 0..nbands {
        for i in 0..18 { t[i] = grbuf[i]; }
        for i in 0..6 { grbuf[i] = overlap[i]; }
        mp3Imdct12(t, mem.offset(grbuf, 6), mem.offset(overlap, 6));
        mp3Imdct12(mem.offset(t, 1), mem.offset(grbuf, 12), mem.offset(overlap, 6));
        mp3Imdct12(mem.offset(t, 2), overlap, mem.offset(overlap, 6));
        overlap = mem.offset(overlap, 9);
        grbuf = mem.offset(grbuf, 18);
    }
}

fn mp3ChangeSign(*f32 grbuf) unsafe {
    var g = mem.offset(grbuf, 18);
    var b = 0;
    while b < 32 {
        var i = 1;
        while i < 18 {
            g[i] = -g[i];
            i += 2;
        }
        b += 2;
        g = mem.offset(g, 36);
    }
}

fn mp3ImdctGr(*f32 grbuf0, *f32 overlap0, int blockType, int nLongBands) unsafe {
    var grbuf = grbuf0;
    var overlap = overlap0;
    if nLongBands != 0 {
        mp3Imdct36(grbuf, overlap, 0, nLongBands);
        grbuf = mem.offset(grbuf, 18 * nLongBands);
        overlap = mem.offset(overlap, 9 * nLongBands);
    }
    if blockType == MP3_SHORT_BLOCK {
        mp3ImdctShort(grbuf, overlap, 32 - nLongBands);
    } else {
        mp3Imdct36(grbuf, overlap, blockType == MP3_STOP_BLOCK ? 18 : 0, 32 - nLongBands);
    }
}

// ---------------------------------------------------------------- synthesis

fn mp3Dct2(*f32 grbuf, int n) unsafe {
    var [32]f32 tt;
    let t = mem.cast<f32>(mem.addr(tt));
    for k in 0..n {
        var y = mem.offset(grbuf, k);
        for i in 0..8 {
            let x0 = y[i * 18];
            let x1 = y[(15 - i) * 18];
            let x2 = y[(16 + i) * 18];
            let x3 = y[(31 - i) * 18];
            let t0 = x0 + x3;
            let t1 = x1 + x2;
            let t2 = (x1 - x2) * MP3_SEC[3 * i];
            let t3 = (x0 - x3) * MP3_SEC[3 * i + 1];
            t[i] = t0 + t1;
            t[i + 8] = (t0 - t1) * MP3_SEC[3 * i + 2];
            t[i + 16] = t3 + t2;
            t[i + 24] = (t3 - t2) * MP3_SEC[3 * i + 2];
        }
        for r in 0..4 {
            let x = mem.offset(t, r * 8);
            var x0 = x[0];
            var x1 = x[1];
            var x2 = x[2];
            var x3 = x[3];
            var x4 = x[4];
            var x5 = x[5];
            var x6 = x[6];
            var x7 = x[7];
            var xt = x0 - x7;
            x0 += x7;
            x7 = x1 - x6;
            x1 += x6;
            x6 = x2 - x5;
            x2 += x5;
            x5 = x3 - x4;
            x3 += x4;
            x4 = x0 - x3;
            x0 += x3;
            x3 = x1 - x2;
            x1 += x2;
            x[0] = x0 + x1;
            x[4] = (x0 - x1) * 0.70710677;
            x5 = x5 + x6;
            x6 = (x6 + x7) * 0.70710677;
            x7 = x7 + xt;
            x3 = (x3 + x4) * 0.70710677;
            x5 -= x7 * 0.198912367;   // rotate by PI/8
            x7 += x5 * 0.382683432;
            x5 -= x7 * 0.198912367;
            x0 = xt - x6;
            xt += x6;
            x[1] = (xt + x7) * 0.50979561;
            x[2] = (x4 + x3) * 0.54119611;
            x[3] = (x0 - x5) * 0.60134488;
            x[5] = (x0 + x5) * 0.89997619;
            x[6] = (x4 - x3) * 1.30656302;
            x[7] = (xt - x7) * 2.56291556;
        }
        for i in 0..7 {
            y[0] = t[i];
            y[18] = t[16 + i] + t[24 + i] + t[24 + i + 1];
            y[36] = t[8 + i] + t[8 + i + 1];
            y[54] = t[16 + i + 1] + t[24 + i] + t[24 + i + 1];
            y = mem.offset(y, 72);
        }
        y[0] = t[7];
        y[18] = t[16 + 7] + t[24 + 7];
        y[36] = t[8 + 7];
        y[54] = t[24 + 7];
    }
}

const MP3_SCALE = 0.000030517578125f32;   // 1 / 32768

fn mp3SynthPair(*f32 pcm, int nch, *f32 z0) unsafe {
    var z = z0;
    var a = (z[14 * 64] - z[0]) * 29.0;
    a += (z[64] + z[13 * 64]) * 213.0;
    a += (z[12 * 64] - z[2 * 64]) * 459.0;
    a += (z[3 * 64] + z[11 * 64]) * 2037.0;
    a += (z[10 * 64] - z[4 * 64]) * 5153.0;
    a += (z[5 * 64] + z[9 * 64]) * 6574.0;
    a += (z[8 * 64] - z[6 * 64]) * 37489.0;
    a += z[7 * 64] * 75038.0;
    pcm[0] = a * MP3_SCALE;
    z = mem.offset(z, 2);
    a = z[14 * 64] * 104.0;
    a += z[12 * 64] * 1567.0;
    a += z[10 * 64] * 9727.0;
    a += z[8 * 64] * 64019.0;
    a += z[6 * 64] * -9975.0;
    a += z[4 * 64] * -45.0;
    a += z[2 * 64] * 146.0;
    a += z[0] * -5.0;
    pcm[16 * nch] = a * MP3_SCALE;
}

fn mp3Synth(*f32 xl, *f32 dstl, int nch, *f32 lins) unsafe {
    let xr = mem.offset(xl, 576 * (nch - 1));
    let dstr = mem.offset(dstl, nch - 1);
    let zlin = mem.offset(lins, 15 * 64);
    var w = 0;

    zlin[4 * 15] = xl[18 * 16];
    zlin[4 * 15 + 1] = xr[18 * 16];
    zlin[4 * 15 + 2] = xl[0];
    zlin[4 * 15 + 3] = xr[0];

    zlin[4 * 31] = xl[1 + 18 * 16];
    zlin[4 * 31 + 1] = xr[1 + 18 * 16];
    zlin[4 * 31 + 2] = xl[1];
    zlin[4 * 31 + 3] = xr[1];

    mp3SynthPair(dstr, nch, mem.offset(lins, 4 * 15 + 1));
    mp3SynthPair(mem.offset(dstr, 32 * nch), nch, mem.offset(lins, 4 * 15 + 64 + 1));
    mp3SynthPair(dstl, nch, mem.offset(lins, 4 * 15));
    mp3SynthPair(mem.offset(dstl, 32 * nch), nch, mem.offset(lins, 4 * 15 + 64));

    var [4]f32 aa;
    var [4]f32 bb;
    let a = mem.cast<f32>(mem.addr(aa));
    let b = mem.cast<f32>(mem.addr(bb));
    var i = 14;
    while i >= 0 {
        // zlin is lins + 960, so these negative offsets stay inside lins
        zlin[4 * i] = xl[18 * (31 - i)];
        zlin[4 * i + 1] = xr[18 * (31 - i)];
        zlin[4 * i + 2] = xl[1 + 18 * (31 - i)];
        zlin[4 * i + 3] = xr[1 + 18 * (31 - i)];
        zlin[4 * (i + 16)] = xl[1 + 18 * (1 + i)];
        zlin[4 * (i + 16) + 1] = xr[1 + 18 * (1 + i)];
        mem.offset(zlin, 4 * (i - 16) + 2)[0] = xl[18 * (1 + i)];
        mem.offset(zlin, 4 * (i - 16) + 3)[0] = xr[18 * (1 + i)];

        for k in 0..8 {
            let w0 = MP3_SYNTH_WIN[w];
            let w1 = MP3_SYNTH_WIN[w + 1];
            w += 2;
            let vz = mem.offset(zlin, 4 * i - k * 64);
            let vy = mem.offset(zlin, 4 * i - (15 - k) * 64);
            if k == 0 {
                for j in 0..4 {
                    b[j] = vz[j] * w1 + vy[j] * w0;
                    a[j] = vz[j] * w0 - vy[j] * w1;
                }
            } else if (k & 1) == 1 {
                for j in 0..4 {
                    b[j] += vz[j] * w1 + vy[j] * w0;
                    a[j] += vy[j] * w1 - vz[j] * w0;
                }
            } else {
                for j in 0..4 {
                    b[j] += vz[j] * w1 + vy[j] * w0;
                    a[j] += vz[j] * w0 - vy[j] * w1;
                }
            }
        }

        dstr[(15 - i) * nch] = a[1] * MP3_SCALE;
        dstr[(17 + i) * nch] = b[1] * MP3_SCALE;
        dstl[(15 - i) * nch] = a[0] * MP3_SCALE;
        dstl[(17 + i) * nch] = b[0] * MP3_SCALE;
        dstr[(47 - i) * nch] = a[3] * MP3_SCALE;
        dstr[(49 + i) * nch] = b[3] * MP3_SCALE;
        dstl[(47 - i) * nch] = a[2] * MP3_SCALE;
        dstl[(49 + i) * nch] = b[2] * MP3_SCALE;
        i -= 1;
    }
}

fn mp3SynthGranule(*f32 qmf, *f32 grbuf, int nbands, int nch, *f32 pcm, *f32 lins) unsafe {
    for i in 0..nch { mp3Dct2(mem.offset(grbuf, 576 * i), nbands); }
    for i in 0..(15 * 64) { lins[i] = qmf[i]; }
    var i = 0;
    while i < nbands {
        mp3Synth(mem.offset(grbuf, i), mem.offset(pcm, 32 * nch * i), nch, mem.offset(lins, i * 64));
        i += 2;
    }
    if nch == 1 {
        var k = 0;
        while k < 15 * 64 {
            qmf[k] = lins[nbands * 64 + k];
            k += 2;
        }
    } else {
        for k in 0..(15 * 64) { qmf[k] = lins[nbands * 64 + k]; }
    }
}

// ---------------------------------------------------------------- the decoder

struct Mp3Decoder : Decoder {
    List<u8> data;        // the file, then MP3_SLACK zeros
    int len;
    int first;            // the first frame with audio
    int pos;              // the next frame
    int ff;               // the free-format frame size
    int srcCh;            // the stream's channels
    int delay;            // frames to drop at the start (the encoder's delay)
    int known;            // frames the file holds after the cut, or -1
    int skip;             // frames still to drop
    int given;            // frames given so far
    List<u8> hdr;         // the last frame's header; hdr[0] == 0: none
    List<f32> overlap;    // 2 x 288
    List<f32> qmf;        // 960
    int reserv;
    List<u8> reservBuf;   // 511
    List<u8> maindata;
    List<f32> grbuf;      // 2 x 576
    List<f32> scf;        // 40
    List<int> iscf;       // 40
    List<f32> syn;        // 33 x 64
    List<u8> ist;         // 2 x 39
    List<Mp3Gr> gr;       // 4
    List<f32> pcm;        // 1152 x 2
}

impl Mp3Decoder {
    fn next(ref self, ref List<f32> out) : bool ! AudioError unsafe {
        loop {
            if self.known >= 0 && self.given >= self.known { return false; }
            if self.pos >= self.len { return false; }
            let (n, nch) = ref self.frame();
            if n < 0 { return false; }
            if n == 0 { continue; }
            var from = 0;
            if self.skip > 0 {
                from = min(self.skip, n);
                self.skip -= from;
            }
            var to = n;
            if self.known >= 0 && self.given + (to - from) > self.known { to = from + (self.known - self.given); }
            if to <= from { continue; }
            let p = mem.cast<f32>(self.pcm.asSlice().data());
            ref out.reserve((to - from) * self.ch);
            for i in from..to {
                if self.ch == 2 {
                    ref out.push(p[i * nch]);
                    ref out.push(p[i * nch + nch - 1]);
                } else if nch == 2 {
                    ref out.push((p[i * 2] + p[i * 2 + 1]) * 0.5);
                } else {
                    ref out.push(p[i]);
                }
            }
            self.given += to - from;
            return true;
        }
    }

    fn restart(ref self) : void ! AudioError unsafe {
        self.pos = self.first;
        self.skip = self.delay;
        self.given = 0;
        self.hdr[0] = 0;
        self.reserv = 0;
        for i in 0..self.overlap.len() { self.overlap[i] = 0.0; }
        for i in 0..self.qmf.len() { self.qmf[i] = 0.0; }
    }

    fn kind(view self) : str { "mp3" }

    // frame decodes the frame at pos into pcm and returns its frame count
    // (0 for a frame that gave nothing, -1 at the end) and channels.
    priv fn frame(ref self) : (int, int) unsafe {
        let base = mem.cast<u8>(self.data.asSlice().data());
        let mp3 = mem.offset(base, self.pos);
        let bytes = self.len - self.pos;
        let prev = mem.cast<u8>(self.hdr.asSlice().data());
        var i = 0;
        var frameSize = 0;
        if bytes > 4 && prev[0] == 255 && mp3HdrCompare(prev, mp3) {
            frameSize = mp3FrameBytes(mp3, self.ff) + mp3Padding(mp3);
            if frameSize != bytes && (frameSize + 4 > bytes || !mp3HdrCompare(mp3, mem.offset(mp3, frameSize))) { frameSize = 0; }
        }
        if frameSize == 0 {
            ref self.reset();
            let (at, size, ff) = mp3FindFrame(mp3, bytes, self.ff);
            self.ff = ff;
            if size == 0 || at + size > bytes {
                self.pos = self.len;
                return (-1, 0);
            }
            i = at;
            frameSize = size;
        }
        let h = mem.offset(mp3, i);
        for k in 0..4 { prev[k] = h[k]; }
        self.pos += i + frameSize;
        if mp3Layer(h) != 1 { return (0, 0); }
        let nch = mp3IsMono(h) ? 1 : 2;
        var bs = Mp3Bits { buf: mem.offset(h, 4), pos: 0, limit: (frameSize - 4) * 8 };
        if mp3IsCrc(h) { ref bs.get(16); }
        let gr = mem.cast<Mp3Gr>(self.gr.asSlice().data());
        let mainDataBegin = mp3SideInfo(ref bs, gr, h);
        if mainDataBegin < 0 || bs.pos > bs.limit {
            prev[0] = 0;
            return (0, 0);
        }
        // the main data: the reservoir's tail, then this frame's
        let md = mem.cast<u8>(self.maindata.asSlice().data());
        let rb = mem.cast<u8>(self.reservBuf.asSlice().data());
        let frameBytes = (bs.limit - bs.pos) / 8;
        let have = min(self.reserv, mainDataBegin);
        let from = max(0, self.reserv - mainDataBegin);
        for k in 0..have { md[k] = rb[from + k]; }
        let fp = mem.offset(bs.buf, bs.pos / 8);
        for k in 0..frameBytes { md[have + k] = fp[k]; }
        var mbs = Mp3Bits { buf: md, pos: 0, limit: (have + frameBytes) * 8 };
        let ok = self.reserv >= mainDataBegin;
        let ngr = mp3IsMpeg1(h) ? 2 : 1;
        let pcm = mem.cast<f32>(self.pcm.asSlice().data());
        if ok {
            let g = mem.cast<f32>(self.grbuf.asSlice().data());
            for igr in 0..ngr {
                for k in 0..1152 { g[k] = 0.0; }
                ref self.decodeGranule(ref mbs, mem.offset(gr, igr * nch), nch, h);
                mp3SynthGranule(mem.cast<f32>(self.qmf.asSlice().data()), g, 18, nch, mem.offset(pcm, 576 * nch * igr), mem.cast<f32>(self.syn.asSlice().data()));
            }
        }
        // keep the tail for the frames that follow
        var keepAt = (mbs.pos + 7) / 8;
        var remains = mbs.limit / 8 - keepAt;
        if remains > MP3_MAX_RESERVOIR {
            keepAt += remains - MP3_MAX_RESERVOIR;
            remains = MP3_MAX_RESERVOIR;
        }
        if remains > 0 {
            for k in 0..remains { rb[k] = md[keepAt + k]; }
        }
        self.reserv = remains > 0 ? remains : 0;
        if !ok { return (0, nch); }
        (mp3FrameSamples(h), nch)
    }

    priv fn decodeGranule(ref self, ref Mp3Bits bs, *Mp3Gr gr, int nch, *u8 hdr) unsafe {
        let g = mem.cast<f32>(self.grbuf.asSlice().data());
        let ist = mem.cast<u8>(self.ist.asSlice().data());
        let scf = mem.cast<f32>(self.scf.asSlice().data());
        let iscf = mem.cast<int>(self.iscf.asSlice().data());
        for ch in 0..nch {
            let limit = bs.pos + mem.offset(gr, ch)[0].part23;
            mp3DecodeScalefactors(hdr, mem.offset(ist, ch * 39), ref bs, mem.offset(gr, ch), scf, ch, iscf);
            mp3Huffman(mem.offset(g, 576 * ch), ref bs, mem.offset(gr, ch), scf, limit);
        }
        if mp3IsIStereo(hdr) {
            mp3IntensityStereo(g, mem.offset(ist, 39), gr, hdr);
        } else if mp3IsMsStereo(hdr) {
            mp3MidSide(g, 576);
        }
        let syn = mem.cast<f32>(self.syn.asSlice().data());
        let ov = mem.cast<f32>(self.overlap.asSlice().data());
        for ch in 0..nch {
            let r = mem.offset(gr, ch);
            var aaBands = 31;
            let nLongBands = (r[0].mixed != 0 ? 2 : 0) << (mp3MyRate(hdr) == 2 ? 1 : 0);
            let cg = mem.offset(g, 576 * ch);
            if r[0].nShort != 0 {
                aaBands = nLongBands - 1;
                mp3Reorder(mem.offset(cg, nLongBands * 18), syn, r[0].sfb + r[0].nLong);
            }
            mp3Antialias(cg, aaBands);
            mp3ImdctGr(cg, mem.offset(ov, 288 * ch), r[0].blockType, nLongBands);
            mp3ChangeSign(cg);
        }
    }

    // reset forgets the stream's state, as after a seek.
    priv fn reset(ref self) {
        self.hdr[0] = 0;
        self.reserv = 0;
        for i in 0..self.overlap.len() { self.overlap[i] = 0.0; }
        for i in 0..self.qmf.len() { self.qmf[i] = 0.0; }
    }
}

// mp3Detect reports whether bytes (after an ID3v2 tag at skip) start with
// MPEG audio frames: a frame header within the first 4 KB that the next
// frames follow. mp3Open refuses Layer I and II.
fn mp3Detect(view List<u8> bytes, int skip) : bool unsafe {
    if skip >= bytes.len() { return false; }
    let p = mem.offset(mem.cast<u8>(bytes.asSlice().data()), skip);
    let n = bytes.len() - skip;
    let (at, size, ff) = mp3FindFrame(p, n < 65536 ? n : 65536, 0);
    size > 0 && at < 4096
}

// mp3TagsEnd is where the frames end: before an ID3v1 tag (and its
// extension) and an APEv2 tag at the end of the file.
fn mp3TagsEnd(view List<u8> b) : int {
    var n = b.len();
    if n > 128 && hasMagic(b, n - 128, "TAG") {
        n -= 128;
        if n > 227 && hasMagic(b, n - 227, "TAG+") { n -= 227; }
    }
    if n > 32 && hasMagic(b, n - 32, "APETAGEX") {
        let size = int(b[n - 20]) | (int(b[n - 19]) << 8) | (int(b[n - 18]) << 16) | (int(b[n - 17]) << 24);
        let header = (b[n - 9] & 128) != 0 ? 32 : 0;
        if size >= 32 && size + header <= n { n -= size + header; } else { n -= 32; }
    }
    n
}

fn mp3IsTag(*u8 t) : bool unsafe {
    let xing = t[0] == 88 && t[1] == 105 && t[2] == 110 && t[3] == 103;
    let info = t[0] == 73 && t[1] == 110 && t[2] == 102 && t[3] == 111;
    xing || info
}

// mp3Open finds an MP3 file's first frame, reads a Xing or Info frame's
// frame count and LAME delay and padding, and makes its decoder.
fn mp3Open(view List<u8> bytes, int skip) : Shared<Mp3Decoder> ! AudioError unsafe {
    var data = List<u8>.withCapacity(bytes.len() + MP3_SLACK);
    for x in bytes { ref data.push(x); }
    for i in 0..MP3_SLACK { ref data.push(0); }
    let len = mp3TagsEnd(bytes);
    let base = mem.cast<u8>(data.asSlice().data());
    if skip >= len { return AudioError.BadData("MP3: no frames"); }
    let (at, size, ff) = mp3FindFrame(mem.offset(base, skip), len - skip, 0);
    if size == 0 { return AudioError.BadData("MP3: no frames"); }
    let first = skip + at;
    let h = mem.offset(base, first);
    let layer = 4 - mp3Layer(h);
    if layer != 3 { return AudioError.Unsupported("MP3: MPEG Layer {layer}"); }
    let ch = mp3IsMono(h) ? 1 : 2;
    let hz = mp3Hz(h);
    var start = first;
    var delay = 0;
    var known = -1;
    // a Xing or Info frame: no audio, perhaps the length and a LAME tag
    var bs = Mp3Bits { buf: mem.offset(h, 4), pos: 0, limit: (size - 4) * 8 };
    if mp3IsCrc(h) { ref bs.get(16); }
    var gr = [mp3Gr(), mp3Gr(), mp3Gr(), mp3Gr()];
    if mp3SideInfo(ref bs, mem.cast<Mp3Gr>(mem.addr(gr)), h) >= 0 {
        var t = 4 + bs.pos / 8;
        // LAME writes the tag where it would be without the CRC
        if mp3IsCrc(h) && !mp3IsTag(mem.offset(h, t)) { t -= 2; }
        let tag = mem.offset(h, t);
        if mp3IsTag(tag) && t + 8 <= size && (int(tag[7]) & 1) != 0 {
            let frames = (int(tag[8]) << 24) | (int(tag[9]) << 16) | (int(tag[10]) << 8) | int(tag[11]);
            var e = 12;
            if (int(tag[7]) & 2) != 0 { e += 4; }
            if (int(tag[7]) & 4) != 0 { e += 100; }
            if (int(tag[7]) & 8) != 0 { e += 4; }
            var padding = 0;
            if t + e < size && tag[e] != 0 && t + e + 21 + 14 < size {
                let l = mem.offset(tag, e + 21);
                delay = ((int(l[0]) << 4) | (int(l[1]) >> 4)) + 529;
                padding = (((int(l[1]) & 15) << 8) | int(l[2])) - 529;
            }
            var total = frames * mp3FrameSamples(h);
            if total >= delay { total -= delay; }
            if padding > 0 && total >= padding { total -= padding; }
            known = total;
            start = first + size;
        }
    }
    new Mp3Decoder {
        ch: ch,
        hz: hz,
        total: known,
        data: data,
        len: len,
        first: start,
        pos: start,
        ff: ff,
        srcCh: ch,
        delay: delay,
        known: known,
        skip: delay,
        given: 0,
        hdr: [0, 0, 0, 0],
        overlap: zerosF32(576, 0.0),
        qmf: zerosF32(960, 0.0),
        reserv: 0,
        reservBuf: zerosU8(MP3_MAX_RESERVOIR, 0),
        maindata: zerosU8(MP3_MAINDATA + MP3_SLACK, 0),
        grbuf: zerosF32(1152, 0.0),
        scf: zerosF32(40, 0.0),
        iscf: zerosInt(40, 0),
        syn: zerosF32(33 * 64, 0.0),
        ist: zerosU8(78, 0),
        gr: [mp3Gr(), mp3Gr(), mp3Gr(), mp3Gr()],
        pcm: zerosF32(2304, 0.0),
    }
}

fn zerosF32(int n, f32 v) : List<f32> {
    var l = List<f32>.withCapacity(n);
    for i in 0..n { ref l.push(v); }
    l
}

fn zerosU8(int n, u8 v) : List<u8> {
    var l = List<u8>.withCapacity(n);
    for i in 0..n { ref l.push(v); }
    l
}

fn zerosInt(int n, int v) : List<int> {
    var l = List<int>.withCapacity(n);
    for i in 0..n { ref l.push(v); }
    l
}

// decodeMp3 decodes an MP3 file's bytes.
fn decodeMp3(view List<u8> bytes) : Sound ! AudioError {
    var d = mp3Open(bytes, id3Size(bytes))?;
    ref d.readAll()
}
