// BMP and TGA decoding for Image: stb_image's stbi__bmp_load and
// stbi__tga_load ported function by function, so the pixels equal
// stbi_load's with four components asked for.
//
// BMP: 1, 4, 8, 16, 24 and 32 bits a pixel, the 12-, 40-, 56-, 108- and
// 124-byte headers, bit fields, bottom-up and top-down rows, and stb's
// alpha rule (an alpha channel that is all zero is opaque). RLE and
// embedded JPEG or PNG compression are refused, as in stb.
// TGA: colour-mapped, true-colour and grey (types 1, 2, 3), each raw or
// RLE (9, 10, 11), 8, 15, 16, 24 and 32 bits, either row order. 15- and
// 16-bit colour has no alpha (as stb). Palette entries a damaged file
// never sets, and rows it never reaches, are zero (stb leaves them
// uninitialised).

// stbi__bmp_test
priv fn isBmp(view List<u8> data) : bool unsafe {
    var r = ImageReader.of(data);
    if ref r.get8() != 66 || ref r.get8() != 77 { return false; }
    ref r.skip(12);
    let sz = ref r.get32le();
    sz == 12 || sz == 40 || sz == 56 || sz == 108 || sz == 124
}

// stbi__high_bit
priv fn highBit(u32 zIn) : int {
    var z = zIn;
    if z == 0 { return -1; }
    var n = 0;
    if z >= 0x10000 { n += 16; z >>= 16; }
    if z >= 0x00100 { n += 8; z >>= 8; }
    if z >= 0x00010 { n += 4; z >>= 4; }
    if z >= 0x00004 { n += 2; z >>= 2; }
    if z >= 0x00002 { n += 1; }
    n
}

// stbi__bitcount
priv fn bitCount(u32 aIn) : int {
    var a = aIn;
    a = (a & 0x55555555) + ((a >> 1) & 0x55555555);
    a = (a & 0x33333333) + ((a >> 2) & 0x33333333);
    a = (a + (a >> 4)) & 0x0f0f0f0f;
    a = a + (a >> 8);
    a = a + (a >> 16);
    int(a & 0xff)
}

// stbi__shiftsigned: an N-bit field made 8 bits, its bits repeated
priv fn shiftSigned(u32 vIn, int shift, int bits) : u32 {
    let [9]u32 mul = [0, 0xff, 0x55, 0x49, 0x11, 0x21, 0x41, 0x81, 0x01];
    let [9]u32 sh = [0, 0, 0, 1, 0, 2, 4, 6, 0];
    var v = shift < 0 ? vIn << u32(-shift) : vIn >> u32(shift);
    v >>= u32(8 - bits);
    (v * mul[bits]) >> sh[bits]
}

// stbi__bmp_data
priv struct BmpInfo {
    int bpp = 0;
    int offset = 0;
    int hsz = 0;
    u32 mr = 0;
    u32 mg = 0;
    u32 mb = 0;
    u32 ma = 0;
    u32 allA = 255;
    int extraRead = 14;
}

// stbi__bmp_set_mask_defaults
priv fn bmpMaskDefaults(ref BmpInfo info, int compress) {
    if compress == 3 { return; }
    if info.bpp == 16 {
        info.mr = 31 << 10;
        info.mg = 31 << 5;
        info.mb = 31;
    } else if info.bpp == 32 {
        info.mr = 0xff << 16;
        info.mg = 0xff << 8;
        info.mb = 0xff;
        info.ma = 0xff000000;
        info.allA = 0;
    } else {
        info.mr = 0;
        info.mg = 0;
        info.mb = 0;
        info.ma = 0;
    }
}

// stbi__bmp_parse_header
priv fn bmpParseHeader(ref ImageReader r, ref BmpInfo info, ref int w, ref int h) : void ! ImageError unsafe {
    if ref r.get8() != 66 || ref r.get8() != 77 { return ImageError.Corrupt("BMP: not BMP"); }
    ref r.skip(8);
    info.offset = int(i32.wrap(ref r.get32le()));
    info.hsz = int(ref r.get32le());
    let hsz = info.hsz;
    if info.offset < 0 { return ImageError.Corrupt("BMP: bad BMP"); }
    if hsz != 12 && hsz != 40 && hsz != 56 && hsz != 108 && hsz != 124 { return ImageError.Unsupported("BMP: unknown header"); }
    if hsz == 12 {
        w = int(ref r.get16le());
        h = int(ref r.get16le());
    } else {
        w = int(ref r.get32le());
        h = int(i32.wrap(ref r.get32le()));
    }
    if ref r.get16le() != 1 { return ImageError.Corrupt("BMP: bad BMP"); }
    info.bpp = int(ref r.get16le());
    if hsz == 12 { return; }
    let compress = int(ref r.get32le());
    if compress == 1 || compress == 2 { return ImageError.Unsupported("BMP: RLE"); }
    if compress >= 4 { return ImageError.Unsupported("BMP: unsupported compression"); }
    if compress == 3 && info.bpp != 16 && info.bpp != 32 { return ImageError.Corrupt("BMP: bad BMP"); }
    ref r.skip(20);
    if hsz == 40 || hsz == 56 {
        if hsz == 56 { ref r.skip(16); }
        if info.bpp == 16 || info.bpp == 32 {
            if compress == 0 {
                bmpMaskDefaults(ref info, compress);
            } else {
                info.mr = ref r.get32le();
                info.mg = ref r.get32le();
                info.mb = ref r.get32le();
                info.extraRead += 12;
                if info.mr == info.mg && info.mg == info.mb { return ImageError.Corrupt("BMP: bad BMP"); }
            }
        }
        return;
    }
    info.mr = ref r.get32le();
    info.mg = ref r.get32le();
    info.mb = ref r.get32le();
    info.ma = ref r.get32le();
    if compress != 3 { bmpMaskDefaults(ref info, compress); }
    ref r.skip(52);
    if hsz == 124 { ref r.skip(16); }
}

// stbi__bmp_load with req_comp 4
priv fn bmpDecode(view List<u8> data) : Image ! ImageError unsafe {
    if !isBmp(data) { return ImageError.Unknown; }
    var r = ImageReader.of(data);
    var info = BmpInfo {};
    var w = 0;
    var h = 0;
    bmpParseHeader(ref r, ref info, ref w, ref h)?;
    let flip = h > 0;
    h = abs(h);
    if h > IMAGE_MAX_DIMENSION || w > IMAGE_MAX_DIMENSION { return ImageError.TooLarge; }
    let mr = info.mr;
    let mg = info.mg;
    let mb = info.mb;
    let ma = info.ma;
    var allA = info.allA;
    var psize = 0;
    if info.hsz == 12 {
        if info.bpp < 24 { psize = (info.offset - info.extraRead - 24) / 3; }
    } else if info.bpp < 16 {
        psize = (info.offset - info.extraRead - info.hsz) >> 2;
    }
    if psize == 0 {
        let soFar = r.pos;
        if soFar <= 0 || soFar > 1024 { return ImageError.Corrupt("BMP: bad header"); }
        if info.offset < soFar || info.offset - soFar > 1024 { return ImageError.Corrupt("BMP: bad offset"); }
        ref r.skip(info.offset - soFar);
    }
    if !sizeValid(w, h, 4) { return ImageError.TooLarge; }
    let out = mem.allocZeroed<u8>(w * h * 4);
    if mem.isNull(out) { return ImageError.TooLarge; }
    var z = 0;
    if info.bpp < 16 {
        if psize == 0 || psize > 256 {
            mem.free(out);
            return ImageError.Corrupt("BMP: invalid palette");
        }
        var [1024]u8 pal = [0; 1024];
        for i in 0..psize {
            pal[i * 4 + 2] = u8(ref r.get8());
            pal[i * 4 + 1] = u8(ref r.get8());
            pal[i * 4] = u8(ref r.get8());
            if info.hsz != 12 { ref r.get8(); }
            pal[i * 4 + 3] = 255;
        }
        ref r.skip(info.offset - info.extraRead - info.hsz - psize * (info.hsz == 12 ? 3 : 4));
        var width = 0;
        if info.bpp == 1 {
            width = (w + 7) >> 3;
        } else if info.bpp == 4 {
            width = (w + 1) >> 1;
        } else if info.bpp == 8 {
            width = w;
        } else {
            mem.free(out);
            return ImageError.Corrupt("BMP: bad bpp");
        }
        let pad = (-width) & 3;
        for j in 0..h {
            if info.bpp == 1 {
                var bitOffset = 7;
                var v = ref r.get8();
                for i in 0..w {
                    let color = (v >> bitOffset) & 1;
                    for c in 0..4 { out[z + c] = pal[color * 4 + c]; }
                    out[z + 3] = 255;
                    z += 4;
                    if i + 1 == w { break; }
                    bitOffset -= 1;
                    if bitOffset < 0 {
                        bitOffset = 7;
                        v = ref r.get8();
                    }
                }
            } else {
                var i = 0;
                while i < w {
                    var v = ref r.get8();
                    var v2 = 0;
                    if info.bpp == 4 {
                        v2 = v & 15;
                        v >>= 4;
                    }
                    for c in 0..3 { out[z + c] = pal[v * 4 + c]; }
                    out[z + 3] = 255;
                    z += 4;
                    if i + 1 == w { break; }
                    v = info.bpp == 8 ? ref r.get8() : v2;
                    for c in 0..3 { out[z + c] = pal[v * 4 + c]; }
                    out[z + 3] = 255;
                    z += 4;
                    i += 2;
                }
            }
            ref r.skip(pad);
        }
    } else {
        ref r.skip(info.offset - info.extraRead - info.hsz);
        let width = info.bpp == 24 ? 3 * w : (info.bpp == 16 ? 2 * w : 0);
        let pad = (-width) & 3;
        var easy = 0;
        if info.bpp == 24 {
            easy = 1;
        } else if info.bpp == 32 && mb == 0xff && mg == 0xff00 && mr == 0x00ff0000 && ma == 0xff000000 {
            easy = 2;
        }
        var rshift = 0;
        var gshift = 0;
        var bshift = 0;
        var ashift = 0;
        var rcount = 0;
        var gcount = 0;
        var bcount = 0;
        var acount = 0;
        if easy == 0 {
            if mr == 0 || mg == 0 || mb == 0 {
                mem.free(out);
                return ImageError.Corrupt("BMP: bad masks");
            }
            rshift = highBit(mr) - 7;
            rcount = bitCount(mr);
            gshift = highBit(mg) - 7;
            gcount = bitCount(mg);
            bshift = highBit(mb) - 7;
            bcount = bitCount(mb);
            ashift = highBit(ma) - 7;
            acount = bitCount(ma);
            if rcount > 8 || gcount > 8 || bcount > 8 || acount > 8 {
                mem.free(out);
                return ImageError.Corrupt("BMP: bad masks");
            }
        }
        for j in 0..h {
            if easy != 0 {
                for i in 0..w {
                    out[z + 2] = u8(ref r.get8());
                    out[z + 1] = u8(ref r.get8());
                    out[z] = u8(ref r.get8());
                    let a = easy == 2 ? u32(ref r.get8()) : 255;
                    allA |= a;
                    out[z + 3] = u8(a);
                    z += 4;
                }
            } else {
                for i in 0..w {
                    let v = info.bpp == 16 ? u32(ref r.get16le()) : ref r.get32le();
                    out[z] = u8.wrap(shiftSigned(v & mr, rshift, rcount));
                    out[z + 1] = u8.wrap(shiftSigned(v & mg, gshift, gcount));
                    out[z + 2] = u8.wrap(shiftSigned(v & mb, bshift, bcount));
                    let a = ma != 0 ? shiftSigned(v & ma, ashift, acount) : 255;
                    allA |= a;
                    out[z + 3] = u8.wrap(a);
                    z += 4;
                }
            }
            ref r.skip(pad);
        }
    }
    if allA == 0 {
        var i = 3;
        while i < w * h * 4 {
            out[i] = 255;
            i += 4;
        }
    }
    if flip { flipRows(out, w * 4, h); }
    imageFromRaw(w, h, out)
}

// stbi__tga_get_comp: components, and whether the pixels are 5-5-5 colour
priv fn tgaComp(int bitsPerPixel, bool isGrey) : (int, bool) {
    match bitsPerPixel {
        8 => (1, false),
        16 => isGrey ? (2, false) : (3, true),
        15 => (3, true),
        24 => (3, false),
        32 => (4, false),
        _ => (0, false),
    }
}

// stbi__tga_test
priv fn isTga(view List<u8> data) : bool unsafe {
    var r = ImageReader.of(data);
    ref r.get8();
    let colorType = ref r.get8();
    if colorType > 1 { return false; }
    let kind = ref r.get8();
    if colorType == 1 {
        if kind != 1 && kind != 9 { return false; }
        ref r.skip(4);
        let sz = ref r.get8();
        if sz != 8 && sz != 15 && sz != 16 && sz != 24 && sz != 32 { return false; }
        ref r.skip(4);
    } else {
        if kind != 2 && kind != 3 && kind != 10 && kind != 11 { return false; }
        ref r.skip(9);
    }
    if ref r.get16le() < 1 || ref r.get16le() < 1 { return false; }
    let bpp = ref r.get8();
    if colorType == 1 && bpp != 8 && bpp != 16 { return false; }
    bpp == 8 || bpp == 15 || bpp == 16 || bpp == 24 || bpp == 32
}

// stbi__tga_read_rgb16
priv fn tgaRgb16(ref ImageReader r, *u8 out) unsafe {
    let px = int(ref r.get16le());
    out[0] = u8(((px >> 10) & 31) * 255 / 31);
    out[1] = u8(((px >> 5) & 31) * 255 / 31);
    out[2] = u8((px & 31) * 255 / 31);
}

// stbi__tga_load with req_comp 4
priv fn tgaDecode(view List<u8> data) : Image ! ImageError unsafe {
    if !isTga(data) { return ImageError.Unknown; }
    var r = ImageReader.of(data);
    let offset = ref r.get8();
    let indexed = ref r.get8() != 0;
    var imageType = ref r.get8();
    let paletteStart = int(ref r.get16le());
    let paletteLen = int(ref r.get16le());
    let paletteBits = ref r.get8();
    ref r.skip(4);
    let w = int(ref r.get16le());
    let h = int(ref r.get16le());
    let bitsPerPixel = ref r.get8();
    let inverted = 1 - ((ref r.get8() >> 5) & 1) != 0;
    var rle = false;
    if imageType >= 8 {
        imageType -= 8;
        rle = true;
    }
    let (comp, rgb16) = indexed ? tgaComp(paletteBits, false) : tgaComp(bitsPerPixel, imageType == 3);
    if comp == 0 { return ImageError.Corrupt("TGA: bad format"); }
    if !sizeValid(w, h, comp) { return ImageError.TooLarge; }
    let n = w * h * comp;
    let px = mem.allocZeroed<u8>(n);
    if mem.isNull(px) { return ImageError.TooLarge; }
    defer mem.free(px);
    ref r.skip(offset);
    if !indexed && !rle && !rgb16 {
        for i in 0..h {
            let row = inverted ? h - i - 1 : i;
            ref r.read(mem.offset(px, row * w * comp), w * comp);
        }
    } else {
        var palette = List<u8>();
        if indexed {
            if paletteLen == 0 { return ImageError.Corrupt("TGA: bad palette"); }
            ref r.skip(paletteStart);
            palette = List<u8>.withCapacity(paletteLen * comp);
            for i in 0..paletteLen * comp { ref palette.push(0); }
            let pp = palette.asMutSlice().data();
            if rgb16 {
                for i in 0..paletteLen { tgaRgb16(ref r, mem.offset(pp, i * comp)); }
            } else if !ref r.read(pp, paletteLen * comp) {
                return ImageError.Corrupt("TGA: bad palette");
            }
        }
        var [4]u8 raw = [0; 4];
        let rawp = mem.addr(raw[0]);
        var rleCount = 0;
        var rleRepeating = false;
        var readNext = true;
        for i in 0..w * h {
            if rle {
                if rleCount == 0 {
                    let cmd = ref r.get8();
                    rleCount = 1 + (cmd & 127);
                    rleRepeating = (cmd >> 7) != 0;
                    readNext = true;
                } else if !rleRepeating {
                    readNext = true;
                }
            } else {
                readNext = true;
            }
            if readNext {
                if indexed {
                    var idx = bitsPerPixel == 8 ? ref r.get8() : int(ref r.get16le());
                    if idx >= paletteLen { idx = 0; }
                    for j in 0..comp { raw[j] = palette[idx * comp + j]; }
                } else if rgb16 {
                    tgaRgb16(ref r, rawp);
                } else {
                    for j in 0..comp { raw[j] = u8(ref r.get8()); }
                }
                readNext = false;
            }
            for j in 0..comp { px[i * comp + j] = raw[j]; }
            rleCount -= 1;
        }
        if inverted { flipRows(px, w * comp, h); }
    }
    if comp >= 3 && !rgb16 {
        for i in 0..w * h {
            let p = mem.offset(px, i * comp);
            let t = p[0];
            p[0] = p[2];
            p[2] = t;
        }
    }
    toRgba(w, h, px, comp)
}
