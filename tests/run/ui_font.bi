// std.ui's text: the TrueType parser (metrics, cmap, simple and composite
// outlines), the rasterizer (checksums of glyph bitmaps at a few sizes),
// the glyph atlas and text measurement, and UTF-8.
import std.ui;
import std.io.fs;

fn fnv(view List<u8> b) : u64 {
    var u64 h = 1469598103934665603;
    for x in b { h = (h ^ u64(x)) * 1099511628211; }
    h
}

fn same(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    for i in 0..a.len() {
        if a[i] != b[i] { return false; }
    }
    true
}

fn describe(view ui.Font f, int cp) {
    let g = f.glyphIndex(cp);
    var moves = 0;
    var lines = 0;
    var quads = 0;
    for v in f.outline(g) {
        match v.kind {
            Move => { moves += 1; },
            Line => { lines += 1; },
            Quad | Cubic => { quads += 1; },
        }
    }
    let b = f.box(g);
    let box = b == null ? "empty" : "{b.x0},{b.y0} to {b.x1},{b.y1}";
    print("U+{cp:04X} glyph {g}: advance {f.advance(g)} bearing {f.leftBearing(g)} box {box}, {moves} contours, {lines} lines, {quads} curves");
}

// art prints a glyph bitmap in four shades.
fn art(view ui.GlyphBitmap bm) {
    for y in 0..bm.h {
        var b = StrBuf.new();
        for x in 0..bm.w {
            let c = bm.pixels[y * bm.w + x];
            ref b.write(c == 0 ? "." : (c < 85 ? "-" : (c < 170 ? "+" : "#")));
        }
        print("  {b.str()}");
    }
}

fn main() {
    // the built-in font is the file committed beside its licence
    let data = ui.defaultFontData();
    let file = fs.read("../../std/ui/fonts/InstrumentSans-UI.ttf").expect("the font file");
    print("built-in font: {data.len()} bytes, fnv {fnv(data):x}, same as the file: {same(data, file)}");

    let f = ui.Font.parse(data).expect("parse");
    print("units/em {f.unitsPerEm}, ascent {f.ascent}, descent {f.descent}, gap {f.lineGap}, {f.numGlyphs} glyphs");
    for cp in [65, 103, 32, 0x40, 0xe9, 0xc5, 0x2026, 0x20ac, 0x4e00] { describe(f, cp); }

    // bitmaps
    for size in [13, 16, 24, 48] {
        let scale = f.scaleForPixelHeight(f32(size));
        var b = StrBuf.new();
        for cp in [65, 103, 0xe9, 0x40, 0x20ac] {
            let bm = ui.rasterize(f, f.glyphIndex(cp), scale);
            var ink = 0;
            for p in bm.pixels { ink += int(p); }
            ref b.write(" U+{cp:04X} {bm.w}x{bm.h}@{bm.x0},{bm.y0} ink {ink} {fnv(bm.pixels):x};");
        }
        print("{size}px:{b.str()}");
    }
    print("'a' and '@' at 14px:");
    art(ui.rasterize(f, f.glyphIndex(97), f.scaleForPixelHeight(14.0)));
    art(ui.rasterize(f, f.glyphIndex(64), f.scaleForPixelHeight(14.0)));

    // fitted to the pixel rows: the same letter, sharp at its top and bottom
    for size in [13, 16, 48] { print("fit at {size}px: {f.fit(f.scaleForPixelHeight(f32(size))).knots}"); }
    let small = f.scaleForPixelHeight(17.0);
    art(ui.rasterize(f, f.glyphIndex(101), small));
    print("'e' and 'g' fitted:");
    art(ui.rasterize(f, f.glyphIndex(101), small, fit: f.fit(small)));
    art(ui.rasterize(f, f.glyphIndex(103), small, fit: f.fit(small)));

    // a raster by hand: a square from (1, 1) to (3, 3) covers four pixels
    // fully, and a triangle half of its one pixel
    var r = ui.Raster.new(4, 4);
    ref r.line(1.0, 1.0, 3.0, 1.0);
    ref r.line(3.0, 1.0, 3.0, 3.0);
    ref r.line(3.0, 3.0, 1.0, 3.0);
    ref r.line(1.0, 3.0, 1.0, 1.0);
    print("square: {r.coverage()}");
    var tri = ui.Raster.new(2, 1);
    ref tri.line(0.0, 0.0, 1.0, 1.0);
    ref tri.line(1.0, 1.0, 0.0, 1.0);
    ref tri.line(0.0, 1.0, 0.0, 0.0);
    print("triangle: {tri.coverage()}");

    // a typeface: glyphs baked into the atlas as text needs them
    var face = ui.Typeface.new(f, 16.0);
    print("16px: ascent {face.ascent}, line height {face.lineHeight}, {face.glyphCount()} glyphs baked, atlas {face.atlas.width}x{face.atlas.height} {face.atlas.checksum():x}");
    for s in ["Hello, world", "Save", "Wireframe", "Ünïcødé …", ""] {
        print("  measure \"{s}\" = {int((ref face.measure(s)).ceil())} px");
    }
    print("16px after: {face.glyphCount()} glyphs, atlas {face.atlas.width}x{face.atlas.height} {face.atlas.checksum():x} version {face.atlas.version}");
    let g = ref face.glyph(0xe9);
    print("é in the atlas at {g.ax},{g.ay}, {g.w}x{g.h} at {g.x0},{g.y0}, advance {int((g.advance * 64.0).round())}/64 px");
    var big = ui.Typeface.new(f, 32.0);
    print("32px: ascent {big.ascent}, line height {big.lineHeight}, measure \"Hello, world\" = {int((ref big.measure("Hello, world")).ceil())} px, atlas {big.atlas.width}x{big.atlas.height}");
    var huge = ui.Typeface.new(f, 96.0);
    for cp in 0xa0..0x100 { ref huge.glyph(cp); }
    print("96px: {huge.glyphCount()} glyphs, atlas {huge.atlas.width}x{huge.atlas.height} {huge.atlas.checksum():x}");

    // an .otf font: one letter per drawing operator of its glyph programs
    // (lines, curves, flexes, subroutines, hint masks), checked with FreeType
    let otf = fs.read("testdata/fonts/cff-ops.otf").expect("the .otf font");
    let c = ui.Font.parse(otf).expect("parse the .otf font");
    print("otf: units/em {c.unitsPerEm}, {c.numGlyphs} glyphs");
    for cp in 65..65 + c.numGlyphs - 1 {
        describe(c, cp);
        let bm = ui.rasterize(c, c.glyphIndex(cp), 0.04);
        print("  40px: {bm.w}x{bm.h}@{bm.x0},{bm.y0} {fnv(bm.pixels):x}");
    }
    art(ui.rasterize(c, c.glyphIndex(74), 0.03));
    print("no x and H to fit to: {c.fit(0.03).knots.len()} heights");

    // damaged fonts: cut anywhere, or with one byte changed, they draw
    // something or give an error
    var drawn = 0;
    for source in [data, otf] {
        for k in 0..120 {
            var broken = List<u8>();
            let end = k % 2 == 0 ? source.len() : source.len() * k / 120;
            for i in 0..end { ref broken.push(source[i]); }
            let at = (k * 7919) % max(end, 1);
            if k % 2 == 0 { broken[at] = u8.wrap(int(broken[at]) + 1 + k * 37); }
            match ui.Font.parse(broken) {
                Ok(x) => {
                    for g in 0..min(x.numGlyphs, 40) { drawn += ui.rasterize(x, g, 0.02).pixels.len() > 0 ? 1 : 0; }
                },
                Err(_) => {},
            }
        }
    }
    print("damaged fonts: some glyphs drawn: {drawn > 0}");

    // fonts that can't be read
    var bad = List<u8>();
    print("empty: {ui.Font.parse(bad).err()}");
    for b in [0x4f, 0x54, 0x54, 0x4f, 0, 0, 0, 0, 0, 0, 0, 0] { ref bad.push(u8(b)); }
    print("OTTO: {ui.Font.parse(bad).err()}");
    var cut = List<u8>();
    for i in 0..200 { ref cut.push(data[i]); }
    print("cut short: {ui.Font.parse(cut).err()}");

    // UTF-8
    let s = "aé€😀\xff!";
    var i = 0;
    var b = StrBuf.new();
    while i < s.len() {
        let (cp, n) = ui.utf8Decode(s, i);
        ref b.write(" U+{cp:04X}/{n}");
        i += n;
    }
    print("decode:{b.str()}");
    print("count {ui.utf8Count(s)}, next of 1 is {ui.utf8Next(s, 1)}, prev of 6 is {ui.utf8Prev(s, 6)}, prev of 10 is {ui.utf8Prev(s, 10)}, prev of 11 is {ui.utf8Prev(s, 11)}");
    var w = StrBuf.new();
    for cp in [0x41, 0xe9, 0x20ac, 0x1f600] { ui.utf8Write(ref w, cp); }
    print("encode: {w.str()} ({w.len()} bytes)");
    for t in ["\xc3", "\xe2\x82", "\xc0\xaf", "\xed\xa0\x80"] {
        let (cp, n) = ui.utf8Decode(t, 0);
        print("malformed {t.len()} bytes: U+{cp:04X}/{n}");
    }
}
