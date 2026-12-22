// GIF decoding for Image: the first frame, as stb_image's stbi__gif_load
// gives it to stbi_load (ported function by function), so the pixels
// equal stb's. Transparent pixels are (0, 0, 0, 0); on a first frame that
// leaves pixels unpainted and names a background index above 0, those
// take the background palette entry in stb's stored (blue, green, red)
// order, as stb's do.

// stbi__gif_lzw
priv struct GifLzw {
    i16 prefix;
    u8 first;
    u8 suffix;
}

// stbi__gif, the fields one frame uses
priv struct Gif {
    int w;
    int h;
    *u8 out;
    *u8 history;
    int flags;
    int bgindex;
    int transparent;
    int eflags;
    [1024]u8 pal;
    [1024]u8 lpal;
    [8192]GifLzw codes;
    *u8 colorTable;
    int parse;
    int step;
    int startX;
    int startY;
    int maxX;
    int maxY;
    int curX;
    int curY;
    int lineSize;
}

// stbi__gif_test
priv fn isGif(view List<u8> data) : bool {
    data.len >= 6 && data[0] == 71 && data[1] == 73 && data[2] == 70 && data[3] == 56 && (data[4] == 57 || data[4] == 55) &&
        data[5] == 97
}

// stbi__gif_parse_colortable
priv fn gifColorTable(ref ImageReader r, *u8 pal, int entries, int transp) unsafe {
    for i in 0..entries {
        pal[i * 4 + 2] = u8(ref r.get8());
        pal[i * 4 + 1] = u8(ref r.get8());
        pal[i * 4] = u8(ref r.get8());
        pal[i * 4 + 3] = transp == i ? 0 : 255;
    }
}

// stbi__out_gif_code
priv fn gifOutCode(ref Gif g, int code) unsafe {
    if g.codes[code].prefix >= 0 { gifOutCode(ref g, int(g.codes[code].prefix)); }
    if g.curY >= g.maxY { return; }
    let idx = g.curX + g.curY;
    let p = mem.offset(g.out, idx);
    g.history[idx / 4] = 1;
    let c = mem.offset(g.colorTable, int(g.codes[code].suffix) * 4);
    if c[3] > 128 {
        p[0] = c[2];
        p[1] = c[1];
        p[2] = c[0];
        p[3] = c[3];
    }
    g.curX += 4;
    if g.curX >= g.maxX {
        g.curX = g.startX;
        g.curY += g.step;
        while g.curY >= g.maxY && g.parse > 0 {
            g.step = (1 << g.parse) * g.lineSize;
            g.curY = g.startY + (g.step >> 1);
            g.parse -= 1;
        }
    }
}

// stbi__process_gif_raster
priv fn gifRaster(ref ImageReader r, ref Gif g) : void ! ImageError unsafe {
    let lzwCs = ref r.get8();
    if lzwCs > 12 { return ImageError.Corrupt("GIF: bad LZW code size"); }
    let clear = 1 << lzwCs;
    var first = true;
    var codesize = lzwCs + 1;
    var codemask = (1 << codesize) - 1;
    var bits = 0;
    var validBits = 0;
    for c in 0..clear {
        g.codes[c].prefix = -1;
        g.codes[c].first = u8.wrap(c);
        g.codes[c].suffix = u8.wrap(c);
    }
    var avail = clear + 2;
    var oldcode = -1;
    var len = 0;
    loop {
        if validBits < codesize {
            if len == 0 {
                len = ref r.get8();
                if len == 0 { return; }
            }
            len -= 1;
            bits |= ref r.get8() << validBits;
            validBits += 8;
            continue;
        }
        let code = bits & codemask;
        bits >>= codesize;
        validBits -= codesize;
        if code == clear {
            codesize = lzwCs + 1;
            codemask = (1 << codesize) - 1;
            avail = clear + 2;
            oldcode = -1;
            first = false;
        } else if code == clear + 1 {
            ref r.skip(len);
            loop {
                len = ref r.get8();
                if len <= 0 { break; }
                ref r.skip(len);
            }
            return;
        } else if code <= avail {
            if first { return ImageError.Corrupt("GIF: no clear code"); }
            if oldcode >= 0 {
                let a = avail;
                avail += 1;
                if avail > 8192 { return ImageError.Corrupt("GIF: too many codes"); }
                g.codes[a].prefix = i16(oldcode);
                g.codes[a].first = g.codes[oldcode].first;
                g.codes[a].suffix = code == avail ? g.codes[a].first : g.codes[code].first;
            } else if code == avail {
                return ImageError.Corrupt("GIF: illegal code in raster");
            }
            gifOutCode(ref g, code);
            if (avail & codemask) == 0 && avail <= 0x0FFF {
                codesize += 1;
                codemask = (1 << codesize) - 1;
            }
            oldcode = code;
        } else {
            return ImageError.Corrupt("GIF: illegal code in raster");
        }
    }
}

// stbi__gif_load_next for the first frame, into g.out
priv fn gifFirstFrame(ref ImageReader r, ref Gif g) : void ! ImageError unsafe {
    ref r.skip(6);
    g.w = int(ref r.get16le());
    g.h = int(ref r.get16le());
    g.flags = ref r.get8();
    g.bgindex = ref r.get8();
    ref r.get8();
    g.transparent = -1;
    if (g.flags & 0x80) != 0 { gifColorTable(ref r, mem.addr(g.pal[0]), 2 << (g.flags & 7), -1); }
    if !sizeValid(g.w, g.h, 4) { return ImageError.TooLarge; }
    let pcount = g.w * g.h;
    g.out = mem.allocZeroed<u8>(4 * pcount);
    g.history = mem.allocZeroed<u8>(pcount);
    if mem.isNull(g.out) || mem.isNull(g.history) { return ImageError.TooLarge; }
    loop {
        let tag = ref r.get8();
        if tag == 0x2C {
            let x = int(ref r.get16le());
            let y = int(ref r.get16le());
            let w = int(ref r.get16le());
            let h = int(ref r.get16le());
            if x + w > g.w || y + h > g.h { return ImageError.Corrupt("GIF: bad Image Descriptor"); }
            g.lineSize = g.w * 4;
            g.startX = x * 4;
            g.startY = y * g.lineSize;
            g.maxX = g.startX + w * 4;
            g.maxY = g.startY + h * g.lineSize;
            g.curX = g.startX;
            g.curY = w == 0 ? g.maxY : g.startY;
            let lflags = ref r.get8();
            if (lflags & 0x40) != 0 {
                g.step = 8 * g.lineSize;
                g.parse = 3;
            } else {
                g.step = g.lineSize;
                g.parse = 0;
            }
            if (lflags & 0x80) != 0 {
                gifColorTable(ref r, mem.addr(g.lpal[0]), 2 << (lflags & 7), (g.eflags & 1) != 0 ? g.transparent : -1);
                g.colorTable = mem.addr(g.lpal[0]);
            } else if (g.flags & 0x80) != 0 {
                g.colorTable = mem.addr(g.pal[0]);
            } else {
                return ImageError.Corrupt("GIF: missing color table");
            }
            gifRaster(ref r, ref g)?;
            if g.bgindex > 0 {
                for pi in 0..pcount {
                    if g.history[pi] == 0 {
                        g.pal[g.bgindex * 4 + 3] = 255;
                        for k in 0..4 { g.out[pi * 4 + k] = g.pal[g.bgindex * 4 + k]; }
                    }
                }
            }
            return;
        } else if tag == 0x21 {
            let ext = ref r.get8();
            var skipBlocks = true;
            if ext == 0xF9 {
                let len = ref r.get8();
                if len == 4 {
                    g.eflags = ref r.get8();
                    ref r.get16le();
                    if g.transparent >= 0 { g.pal[g.transparent * 4 + 3] = 255; }
                    if (g.eflags & 1) != 0 {
                        g.transparent = ref r.get8();
                        g.pal[g.transparent * 4 + 3] = 0;
                    } else {
                        ref r.skip(1);
                        g.transparent = -1;
                    }
                } else {
                    ref r.skip(len);
                    skipBlocks = false;
                }
            }
            if skipBlocks {
                loop {
                    let len = ref r.get8();
                    if len == 0 { break; }
                    ref r.skip(len);
                }
            }
        } else if tag == 0x3B {
            return ImageError.Corrupt("GIF: no image");
        } else {
            return ImageError.Corrupt("GIF: unknown code");
        }
    }
}

// stbi__gif_load
priv fn gifDecode(view List<u8> data) : Image ! ImageError unsafe {
    if !isGif(data) { return ImageError.Unknown; }
    var r = ImageReader.of(data);
    let g = mem.allocZeroed<Gif>(1);
    defer {
        if !mem.isNull(g[0].history) { mem.free(g[0].history); }
        mem.free(g);
    }
    match gifFirstFrame(ref r, ref g[0]) {
        Ok(v) => {},
        Err(e) => {
            if !mem.isNull(g[0].out) { mem.free(g[0].out); }
            return e;
        },
    }
    imageFromRaw(g[0].w, g[0].h, g[0].out)
}
