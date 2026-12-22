// Fitting glyphs to the pixel rows. At small sizes the baseline, the height
// of an x and the height of an H fall between two rows of pixels, and every
// letter gets a grey edge there. GlyphFit moves those heights to whole pixels
// and the rest of a glyph along with them, up and down only: advances and
// shapes from left to right stay as they are. It is what light hinting does,
// from the letters' own heights in place of a font's instructions.

// GlyphFit is where heights of a font go at one scale; Font.fit makes it.
struct GlyphFit {
    List<vec2> knots = List<vec2>();     // a height in font units, and its pixels, lowest first
}

impl GlyphFit {
    // at is a height in pixels above the baseline, for one in font units.
    fn at(view self, f32 y, f32 scale) : f32 {
        let n = self.knots.len();
        if n == 0 { return y * scale; }
        if y <= self.knots[0].x { return self.knots[0].y + (y - self.knots[0].x) * scale; }
        for i in 1..n {
            let a = self.knots[i - 1];
            let b = self.knots[i];
            if y <= b.x { return a.y + (b.y - a.y) * (y - a.x) / (b.x - a.x); }
        }
        self.knots[n - 1].y + (y - self.knots[n - 1].x) * scale
    }

    // add puts a flat height on a whole pixel, and a round letter's, which
    // reaches a little past it, on the same pixel or whole ones further.
    // up is what rounds a height up: 0.5, or more to favour the higher.
    // Heights in the wrong order or too near to the last are left out.
    priv fn add(ref self, f32 flat, f32 round, f32 scale, f32 up = 0.5) {
        let to = (flat * scale + up).floor();
        let past = to + ((round - flat) * scale).round();
        let lower = round < flat ? vec2(round, past) : vec2(flat, to);
        let upper = round < flat ? vec2(flat, to) : vec2(round, past);
        let n = self.knots.len();
        if n > 0 && (lower.x <= self.knots[n - 1].x || lower.y <= self.knots[n - 1].y) { return; }
        ref self.knots.push(lower);
        if upper.x > lower.x { ref self.knots.push(upper); }
    }
}

impl Font {
    // fit is how to place this font's glyphs on the pixel rows at a scale,
    // for rasterize. It moves nothing in a font without the letters x and H.
    fn fit(view self, f32 scale) : GlyphFit {
        var f = GlyphFit {};
        let small = self.box(self.glyphIndex(120));      // x
        let big = self.box(self.glyphIndex(72));         // H
        if self.glyphIndex(120) == 0 || self.glyphIndex(72) == 0 || small == null || big == null { return f; }
        let round = self.box(self.glyphIndex(111)) ?? small;     // o
        let bigRound = self.box(self.glyphIndex(79)) ?? big;     // O
        let deep = self.box(self.glyphIndex(112));       // p
        let tall = self.box(self.glyphIndex(100));       // d
        if deep != null && self.glyphIndex(112) != 0 { ref f.add(f32(deep.y0), f32(deep.y0), scale); }
        ref f.add(0.0, f32(min(round.y0, 0)), scale);
        // lowercase letters are easier to read a little too high than too low
        ref f.add(f32(small.y1), f32(max(round.y1, small.y1)), scale, 0.625);
        ref f.add(f32(big.y1), f32(max(bigRound.y1, big.y1)), scale);
        if tall != null && self.glyphIndex(100) != 0 { ref f.add(f32(tall.y1), f32(tall.y1), scale); }
        f
    }
}
