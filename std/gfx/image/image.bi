// image: in-memory RGBA images with img[x, y] access, saved as PPM/PGM, and
// PNG in and out (png.bi).

import std.io.fs;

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
}
