// image: in-memory RGBA images with img[x, y] access, saved as PPM/PGM, and
// PNG in and out (png.bi); JPEG, BMP, TGA, PSD, GIF, PNM and Radiance HDR
// in, as stb_image decodes them (jpeg.bi, ...), with decode() picking the
// format by its contents.

import std.io.fs;

// ImageError is why decode() or a format's decoder gave no image.
enum ImageError {
    from fs.IoError,
    from PngError,
    Unknown,                 // no decoder recognises the data
    Corrupt(str what),       // the format's decoder found the data damaged
    Unsupported(str what),   // a valid file in a variant no decoder reads
    TooLarge,                // more pixels than a decoder takes, or than there is memory for
}

struct Color {
    u8 r;
    u8 g;
    u8 b;
    u8 a = 255;
}

impl Color {
    fn new(u8 r, u8 g, u8 b, u8 a = 255) : Color { Color { r: r, g: g, b: b, a: a } }
    // gray maps 0.0..1.0 to black..white.
    fn gray(f32 v) : Color {
        let c = u8.clamp(v * 255.0);
        Color { r: c, g: c, b: c }
    }
    fn rgbf(f32 r, f32 g, f32 b) : Color { Color { r: u8.clamp(r * 255.0), g: u8.clamp(g * 255.0), b: u8.clamp(b * 255.0) } }
}

struct Image {
    int w;
    int h;
    priv List<Color> pixels;
}

impl Image {
    fn new(int w, int h) : Image {
        var px = List<Color>.withCapacity(w * h);
        for i in 0..w * h { ref px.push(Color { r: 0, g: 0, b: 0 }); }
        Image { w: w, h: h, pixels: px }
    }

    // slot backs img[x, y]
    fn slot(view self, int x, int y) : *Color {
        if x < 0 || x >= self.w || y < 0 || y >= self.h {
            panic("pixel ({x}, {y}) outside {self.w}x{self.h} image");
        }
        self.pixels.slot(y * self.w + x)
    }

    // normalAt is the surface normal of a procedural bumpy height field,
    // handy for lighting demos.
    fn normalAt(view self, int x, int y) : vec3 {
        let fx = f32(x) / f32(self.w) * 12.0;
        let fy = f32(y) / f32(self.h) * 12.0;
        let dx = cos(fx.rad) * 0.6;
        let dy = cos(fy.rad) * 0.6;
        vec3(-dx, -dy, 1.0).normalized
    }

    // savePpm writes the image as binary PPM (P6).
    fn savePpm(view self, str path) : void ! fs.IoError {
        var b = StrBuf.new();
        ref b.write("P6\n{self.w} {self.h}\n255\n");
        for c in self.pixels {
            ref b.writeByte(c.r);
            ref b.writeByte(c.g);
            ref b.writeByte(c.b);
        }
        fs.write(path, ref b.take())
    }

    // checksum is a quick fingerprint of the pixels (for tests).
    fn checksum(view self) : u64 {
        var u64 h = 1469598103934665603;
        for c in self.pixels {
            h = (h ^ u64(c.r)) * 1099511628211;
            h = (h ^ u64(c.g)) * 1099511628211;
            h = (h ^ u64(c.b)) * 1099511628211;
        }
        h
    }

    // decode decodes an image file's bytes, whichever format they are in,
    // trying the decoders in stb_image's order: JPEG, PNG, BMP, GIF, PSD,
    // PNM, Radiance HDR (tone-mapped to 8 bits as stbi_load does), TGA
    // (which has no signature) last.
    fn decode(view List<u8> data) : Image ! ImageError unsafe {
        if data.len >= 8 && data[0] == 137 && data[1] == 80 && data[2] == 78 && data[3] == 71 { return Image.decodePng(data)?; }
        if isBmp(data) { return bmpDecode(data); }
        if isGif(data) { return gifDecode(data); }
        if isPsd(data) { return psdDecode(data); }
        if isJpeg(data) { return jpegDecode(data); }
        if isPnm(data) { return pnmDecode(data); }
        if isHdr(data) { return hdrToLdr(hdrDecode(data)?); }
        if isTga(data) { return tgaDecode(data); }
        ImageError.Unknown
    }

    // load reads an image file and decodes it (decode).
    fn load(str path) : Image ! ImageError {
        let bytes = fs.read(path)?;
        Image.decode(bytes)
    }

    // The decoders of each format, which decode() picks from: decodeJpeg
    // (jpeg.bi), decodeBmp and decodeTga (bmp.bi), decodePsd and decodePnm
    // (psd.bi), decodeGif (gif.bi, the first frame) and decodeHdr (hdr.bi,
    // float RGB; decode() gives it tone-mapped to 8 bits).
    fn decodeJpeg(view List<u8> data) : Image ! ImageError { jpegDecode(data) }

    fn decodeBmp(view List<u8> data) : Image ! ImageError unsafe { bmpDecode(data) }
    fn decodeTga(view List<u8> data) : Image ! ImageError unsafe { tgaDecode(data) }
    fn decodePsd(view List<u8> data) : Image ! ImageError unsafe { psdDecode(data) }
    fn decodePnm(view List<u8> data) : Image ! ImageError unsafe { pnmDecode(data) }
    fn decodeGif(view List<u8> data) : Image ! ImageError unsafe { gifDecode(data) }
    fn decodeHdr(view List<u8> data) : FloatImage ! ImageError unsafe { hdrDecode(data) }
}

// imageFromRaw takes over a mem.alloc'd buffer of w * h RGBA8 pixels.
priv fn imageFromRaw(int w, int h, *u8 px) : Image unsafe {
    Image { w: w, h: h, pixels: List<Color>.fromRaw(mem.cast<Color>(px), w * h, w * h) }
}

// STBI_MAX_DIMENSIONS
priv const int IMAGE_MAX_DIMENSION = 16777216;

// stbi__mad3sizes_valid(w, h, comp, 0): w * h * comp fits an i32
priv fn sizeValid(int w, int h, int comp) : bool { w >= 0 && h >= 0 && w * h * comp <= int(i32.max) }

// stbi__context over memory: reads past the end give 0, as stb's do.
priv struct ImageReader {
    *u8 p;
    int pos;
    int len;

    fn of(view List<u8> data) : ImageReader unsafe { ImageReader { p: data.asSlice().data(), pos: 0, len: data.len } }

    fn atEof(view self) : bool { self.pos >= self.len }

    fn get8(ref self) : int unsafe {
        if self.pos >= self.len { return 0; }
        let v = int(self.p[self.pos]);
        self.pos += 1;
        v
    }

    fn get16le(ref self) : u32 unsafe {
        let lo = u32(ref self.get8());
        lo | (u32(ref self.get8()) << 8)
    }

    fn get32le(ref self) : u32 unsafe {
        let lo = ref self.get16le();
        lo | (ref self.get16le() << 16)
    }

    fn get16be(ref self) : u32 unsafe {
        let hi = u32(ref self.get8());
        (hi << 8) | u32(ref self.get8())
    }

    fn get32be(ref self) : u32 unsafe {
        let hi = ref self.get16be();
        (hi << 16) | ref self.get16be()
    }

    // stbi__skip: a negative count goes to the end
    fn skip(ref self, int n) {
        if n < 0 { self.pos = self.len; } else { self.pos += n; }
    }

    // stbi__getn: n bytes to out, or false (nothing read) when fewer are left
    fn read(ref self, *u8 out, int n) : bool unsafe {
        if self.pos + n > self.len { return false; }
        mem.copy(out, mem.offset(self.p, self.pos), n);
        self.pos += n;
        true
    }
}

// rows of rowBytes swapped top for bottom
priv fn flipRows(*u8 px, int rowBytes, int h) unsafe {
    for j in 0..h / 2 {
        let a = mem.offset(px, j * rowBytes);
        let b = mem.offset(px, (h - 1 - j) * rowBytes);
        for i in 0..rowBytes {
            let t = a[i];
            a[i] = b[i];
            b[i] = t;
        }
    }
}

// stbi__convert_format to four components: the w x h image of
// comp-component pixels
priv fn toRgba(int w, int h, *u8 src, int comp) : Image ! ImageError unsafe {
    if !sizeValid(w, h, 4) { return ImageError.TooLarge; }
    let count = w * h;
    let out = mem.alloc<u8>(count * 4);
    if mem.isNull(out) { return ImageError.TooLarge; }
    if comp == 4 {
        mem.copy(out, src, count * 4);
        return imageFromRaw(w, h, out);
    }
    for i in 0..count {
        let s = mem.offset(src, i * comp);
        let d = mem.offset(out, i * 4);
        if comp >= 3 {
            d[0] = s[0];
            d[1] = s[1];
            d[2] = s[2];
            d[3] = 255;
        } else {
            d[0] = s[0];
            d[1] = s[0];
            d[2] = s[0];
            d[3] = comp == 2 ? s[1] : 255;
        }
    }
    imageFromRaw(w, h, out)
}
