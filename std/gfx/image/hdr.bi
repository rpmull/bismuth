// Radiance HDR (RGBE) decoding: stb_image's stbi__hdr_load ported, to
// float RGB (decodeHdr) and to the 8-bit image stbi_load gives for one
// (stbi__hdr_to_ldr: gamma 1/2.2, scale 1, opaque), so both equal stb's.
// Flat and run-length scanlines; only FORMAT=32-bit_rle_rgbe with a
// "-Y h +X w" layout, as in stb.

// FloatImage is an image of float RGB triples, row by row.
struct FloatImage {
    int w;
    int h;
    List<f32> rgb;
}

// stbi__hdr_test
priv fn isHdr(view List<u8> data) : bool {
    let r = "#?RADIANCE\n".bytes();
    let g = "#?RGBE\n".bytes();
    var a = data.len >= r.len;
    for i in 0..r.len { if a && data[i] != r[i] { a = false; } }
    var b = data.len >= g.len;
    for i in 0..g.len { if b && data[i] != g[i] { b = false; } }
    a || b
}

// stbi__hdr_gettoken: a line, at most 1023 bytes kept
priv fn hdrToken(ref ImageReader r) : str {
    var b = StrBuf.new();
    var c = ref r.get8();
    var len = 0;
    while !r.atEof() && c != 10 {
        ref b.writeByte(u8(c));
        len += 1;
        if len == 1023 {
            while !r.atEof() && ref r.get8() != 10 { }
            break;
        }
        c = ref r.get8();
    }
    ref b.take()
}

// strtol's base-10 prefix of s from at: (value, the index after it)
priv fn hdrInt(str s, int at) : (int, int) {
    var i = at;
    while i < s.len() && (s.byteAt(i) == 32 || (s.byteAt(i) >= 9 && s.byteAt(i) <= 13)) { i += 1; }
    var neg = false;
    if i < s.len() && (s.byteAt(i) == 45 || s.byteAt(i) == 43) {
        neg = s.byteAt(i) == 45;
        i += 1;
    }
    var v = 0;
    while i < s.len() && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 {
        v = min(v * 10 + int(s.byteAt(i) - 48), 1 << 40);
        i += 1;
    }
    (neg ? -v : v, i)
}

// stbi__hdr_convert with req_comp 3
priv fn hdrConvert(*f32 out, *u8 rgbe) unsafe {
    if rgbe[3] == 0 {
        out[0] = 0.0;
        out[1] = 0.0;
        out[2] = 0.0;
        return;
    }
    let f1 = f32(ldexp(1.0, int(rgbe[3]) - 136));
    out[0] = f32(rgbe[0]) * f1;
    out[1] = f32(rgbe[1]) * f1;
    out[2] = f32(rgbe[2]) * f1;
}

// ldexp(x, e) on doubles
priv fn ldexp(f64 x, int e) : f64 { x * f64(2.0).pow(f64(e)) }

// stbi__hdr_load with req_comp 3
priv fn hdrDecode(view List<u8> data) : FloatImage ! ImageError unsafe {
    if !isHdr(data) { return ImageError.Unknown; }
    var r = ImageReader.of(data);
    let head = hdrToken(ref r);
    if head != "#?RADIANCE" && head != "#?RGBE" { return ImageError.Corrupt("HDR: not HDR"); }
    var valid = false;
    loop {
        let t = hdrToken(ref r);
        if t.len() == 0 { break; }
        if t == "FORMAT=32-bit_rle_rgbe" { valid = true; }
    }
    if !valid { return ImageError.Unsupported("HDR: unsupported format"); }
    let t = hdrToken(ref r);
    if !t.startsWith("-Y ") { return ImageError.Unsupported("HDR: unsupported data layout"); }
    let (height, after) = hdrInt(t, 3);
    var at = after;
    while at < t.len() && t.byteAt(at) == 32 { at += 1; }
    if !t.sub(at, t.len()).startsWith("+X ") { return ImageError.Unsupported("HDR: unsupported data layout"); }
    let width = hdrInt(t, at + 3).0;
    if height > IMAGE_MAX_DIMENSION || width > IMAGE_MAX_DIMENSION { return ImageError.TooLarge; }
    if width < 0 || height < 0 || !sizeValid(width, height, 12) { return ImageError.TooLarge; }
    let n = width * height * 3;
    var out = List<f32>.withCapacity(n);
    for i in 0..n { ref out.push(0.0); }
    let o = out.asMutSlice().data();
    var [4]u8 rgbe = [0; 4];
    let px = mem.addr(rgbe[0]);
    // the flat pixels from (j0, i0) on (stb's main_decode_loop)
    var flatFrom = -1;
    if width < 8 || width >= 32768 {
        flatFrom = 0;
    } else {
        var scan = List<u8>.withCapacity(width * 4);
        for i in 0..width * 4 { ref scan.push(0); }
        let sl = scan.asMutSlice().data();
        var j = 0;
        while j < height {
            let c1 = ref r.get8();
            let c2 = ref r.get8();
            var len = ref r.get8();
            if c1 != 2 || c2 != 2 || (len & 0x80) != 0 {
                rgbe[0] = u8(c1);
                rgbe[1] = u8(c2);
                rgbe[2] = u8(len);
                rgbe[3] = u8(ref r.get8());
                hdrConvert(o, px);
                flatFrom = 1;
                break;
            }
            len = (len << 8) | ref r.get8();
            if len != width { return ImageError.Corrupt("HDR: invalid decoded scanline length"); }
            for k in 0..4 {
                var i = 0;
                while width - i > 0 {
                    let nleft = width - i;
                    var count = ref r.get8();
                    if count > 128 {
                        let value = u8(ref r.get8());
                        count -= 128;
                        if count == 0 || count > nleft { return ImageError.Corrupt("HDR: bad RLE data"); }
                        for z in 0..count {
                            sl[i * 4 + k] = value;
                            i += 1;
                        }
                    } else {
                        if count == 0 || count > nleft { return ImageError.Corrupt("HDR: bad RLE data"); }
                        for z in 0..count {
                            sl[i * 4 + k] = u8(ref r.get8());
                            i += 1;
                        }
                    }
                }
            }
            for i in 0..width { hdrConvert(mem.offset(o, (j * width + i) * 3), mem.offset(sl, i * 4)); }
            j += 1;
        }
    }
    if flatFrom >= 0 {
        // stbi__getn of a pixel past the end reads nothing: the previous
        // pixel's bytes are converted again
        for i in flatFrom..width * height {
            ref r.read(px, 4);
            hdrConvert(mem.offset(o, i * 3), px);
        }
    }
    FloatImage { w: width, h: height, rgb: out }
}

// stbi__hdr_to_ldr to RGBA8
priv fn hdrToLdr(view FloatImage f) : Image unsafe {
    let count = f.w * f.h;
    let out = mem.alloc<u8>(count * 4);
    let gamma = f64(1.0f32 / 2.2f32);
    for i in 0..count {
        for k in 0..3 {
            var z = f32(f64(f.rgb[i * 3 + k]).pow(gamma)) * 255.0 + 0.5;
            if z < 0.0 { z = 0.0; }
            if z > 255.0 { z = 255.0; }
            out[i * 4 + k] = u8(int(z));
        }
        out[i * 4 + 3] = 255;
    }
    imageFromRaw(f.w, f.h, out)
}
