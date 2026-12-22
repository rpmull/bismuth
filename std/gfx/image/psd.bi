// PSD and PNM decoding for Image: stb_image's stbi__psd_load and
// stbi__pnm_load ported, so the pixels equal stbi_load's with four
// components asked for.
//
// PSD: the merged image of an RGB document, 8 or 16 bits a channel, raw or
// PackBits RLE, with stb's removal of Photoshop's white matte from
// translucent pixels. Other colour modes are refused, as in stb.
// PNM: binary PGM and PPM (P5, P6), 8 or 16 bits; a 16-bit sample keeps
// its second byte, as stbi_load's 16-to-8 conversion of the unswapped
// samples gives on a little-endian machine.

// stbi__psd_test
priv fn isPsd(view List<u8> data) : bool { data.len >= 4 && data[0] == 56 && data[1] == 66 && data[2] == 80 && data[3] == 83 }

// stbi__psd_decode_rle into every fourth byte at p
priv fn psdDecodeRle(ref ImageReader r, *u8 p, int pixelCount) : bool unsafe {
    var count = 0;
    var q = p;
    while pixelCount - count > 0 {
        let nleft = pixelCount - count;
        var len = ref r.get8();
        if len == 128 { continue; }
        if len < 128 {
            len += 1;
            if len > nleft { return false; }
            count += len;
            for k in 0..len {
                q[0] = u8(ref r.get8());
                q = mem.offset(q, 4);
            }
        } else {
            len = 257 - len;
            if len > nleft { return false; }
            let v = u8(ref r.get8());
            count += len;
            for k in 0..len {
                q[0] = v;
                q = mem.offset(q, 4);
            }
        }
    }
    true
}

// stbi__psd_load with req_comp 4 (and stbi_load's 8 bits a channel)
priv fn psdDecode(view List<u8> data) : Image ! ImageError unsafe {
    if !isPsd(data) { return ImageError.Unknown; }
    var r = ImageReader.of(data);
    ref r.skip(4);
    if ref r.get16be() != 1 { return ImageError.Unsupported("PSD: wrong version"); }
    ref r.skip(6);
    let channelCount = int(ref r.get16be());
    if channelCount > 16 { return ImageError.Unsupported("PSD: wrong channel count"); }
    let h = int(i32.wrap(ref r.get32be()));
    let w = int(i32.wrap(ref r.get32be()));
    if h > IMAGE_MAX_DIMENSION || w > IMAGE_MAX_DIMENSION { return ImageError.TooLarge; }
    let bitdepth = int(ref r.get16be());
    if bitdepth != 8 && bitdepth != 16 { return ImageError.Unsupported("PSD: bit depth is not 8 or 16"); }
    if ref r.get16be() != 3 { return ImageError.Unsupported("PSD: not in RGB color format"); }
    for k in 0..3 { ref r.skip(int(i32.wrap(ref r.get32be()))); }
    let compression = int(ref r.get16be());
    if compression > 1 { return ImageError.Unsupported("PSD: unknown compression"); }
    if !sizeValid(w, h, 4) { return ImageError.TooLarge; }
    let pixelCount = w * h;
    let out = mem.allocZeroed<u8>(4 * pixelCount);
    if mem.isNull(out) { return ImageError.TooLarge; }
    if compression != 0 {
        ref r.skip(h * channelCount * 2);
        for channel in 0..4 {
            let p = mem.offset(out, channel);
            if channel >= channelCount {
                for i in 0..pixelCount { p[i * 4] = channel == 3 ? 255 : 0; }
            } else if !psdDecodeRle(ref r, p, pixelCount) {
                mem.free(out);
                return ImageError.Corrupt("PSD: bad RLE data");
            }
        }
    } else {
        for channel in 0..4 {
            let p = mem.offset(out, channel);
            if channel >= channelCount {
                for i in 0..pixelCount { p[i * 4] = channel == 3 ? 255 : 0; }
            } else if bitdepth == 16 {
                for i in 0..pixelCount { p[i * 4] = u8(ref r.get16be() >> 8); }
            } else {
                for i in 0..pixelCount { p[i * 4] = u8(ref r.get8()); }
            }
        }
    }
    // remove the white matte from translucent pixels
    if channelCount >= 4 {
        for i in 0..pixelCount {
            let px = mem.offset(out, 4 * i);
            if px[3] != 0 && px[3] != 255 {
                let a = f32(px[3]) / 255.0;
                let ra = 1.0 / a;
                let invA = 255.0 * (1.0 - ra);
                for c in 0..3 { px[c] = u8.wrap(i64(f32(px[c]) * ra + invA)); }
            }
        }
    }
    imageFromRaw(w, h, out)
}

priv fn pnmIsSpace(int c) : bool { c == 32 || c == 9 || c == 10 || c == 11 || c == 12 || c == 13 }

// stbi__pnm_skip_whitespace (c is the current character)
priv fn pnmSkipWhitespace(ref ImageReader r, ref int c) {
    loop {
        while !r.atEof() && pnmIsSpace(c) { c = ref r.get8(); }
        if r.atEof() || c != 35 { break; }
        while !r.atEof() && c != 10 && c != 13 { c = ref r.get8(); }
    }
}

// stbi__pnm_getinteger: -1 when it overflows an i32
priv fn pnmGetInteger(ref ImageReader r, ref int c) : int {
    var value = 0;
    while !r.atEof() && c >= 48 && c <= 57 {
        value = value * 10 + (c - 48);
        c = ref r.get8();
        if value > 214748364 || (value == 214748364 && c > 55) { return -1; }
    }
    value
}

// stbi__pnm_test
priv fn isPnm(view List<u8> data) : bool { data.len >= 2 && data[0] == 80 && (data[1] == 53 || data[1] == 54) }

// stbi__pnm_load with req_comp 4, then stbi_load's 16-to-8 conversion
priv fn pnmDecode(view List<u8> data) : Image ! ImageError unsafe {
    if !isPnm(data) { return ImageError.Unknown; }
    var r = ImageReader.of(data);
    ref r.skip(1);
    let comp = ref r.get8() == 54 ? 3 : 1;
    var c = ref r.get8();
    pnmSkipWhitespace(ref r, ref c);
    let w = pnmGetInteger(ref r, ref c);
    if w <= 0 { return ImageError.Corrupt("PNM: invalid width"); }
    pnmSkipWhitespace(ref r, ref c);
    let h = pnmGetInteger(ref r, ref c);
    if h <= 0 { return ImageError.Corrupt("PNM: invalid height"); }
    pnmSkipWhitespace(ref r, ref c);
    let maxv = pnmGetInteger(ref r, ref c);
    if maxv > 65535 || maxv < 0 { return ImageError.Unsupported("PNM: max value > 65535"); }
    let bytes = maxv > 255 ? 2 : 1;
    if h > IMAGE_MAX_DIMENSION || w > IMAGE_MAX_DIMENSION { return ImageError.TooLarge; }
    if !sizeValid(w * bytes, h, comp) { return ImageError.TooLarge; }
    let n = w * h * comp;
    // no buffer for what the file can't hold
    if n * bytes > r.len - r.pos { return ImageError.Corrupt("PNM: file truncated"); }
    let raw = mem.alloc<u8>(n * bytes);
    if mem.isNull(raw) { return ImageError.TooLarge; }
    defer mem.free(raw);
    if !ref r.read(raw, n * bytes) { return ImageError.Corrupt("PNM: file truncated"); }
    if bytes == 2 {
        for i in 0..n { raw[i] = raw[i * 2 + 1]; }
    }
    toRgba(w, h, raw, comp)
}
