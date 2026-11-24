// Several faces in one context, as Dear ImGui's font atlas holds them:
// addFont (or addFontFile) adds a TrueType face at a size of its own,
// pushFont draws what follows with it until popFont, and every face bakes
// its glyphs into the one atlas the frame samples, as text first uses
// them. Sizes are at DPI scale 1, as the theme's are; 0 is the theme's
// fontSize. A pixel face (pixel: true) is one drawn on whole pixels: a
// bitmap-style font such as ProggyClean, its squares stored as outlines,
// snapped to the pixel grid (outline, advances and metrics) and scaled by
// whole multiples, so it stays crisp at any DPI scale.
//
//     let mono = gui.addFontFile("fonts/ProggyClean.ttf", 13.0, pixel: true)?;
//     gui.pushFont(mono);
//     gui.textArea("##code", ref source);
//     gui.popFont();
//
// Faces are numbered as added; 0 (DEFAULT_FONT) is the one the context
// was made with.

import std.io.fs;

// DEFAULT_FONT is the face a context was made with.
const DEFAULT_FONT = 0;

// faceSizeFor is a face's size in pixels: size at scale, rounded, or for a
// pixel face size times the scale rounded to a whole multiple (at least 1).
fn faceSizeFor(f32 size, f32 scale, bool pixel) : f32 { pixel ? size * max(scale.round(), 1.0) : (size * scale).round() }

impl State {
    // addFont adds a face from a TrueType file's bytes, size pixels tall
    // at scale 1 (0: the theme's fontSize), and returns its number.
    fn addFont(ref self, List<u8> ttf, f32 size, bool pixel) : int ! FontError {
        let f = Font.parse(ttf)?;
        let px = faceSizeFor(size > 0.0 ? size : self.base.fontSize, self.scale, pixel);
        ref self.fonts.push(Typeface.bare(f, px, pixel, Atlas.blank()));
        ref self.fontSizes.push(size);
        self.fonts.len() - 1
    }

    // addFontFile is addFont with a .ttf file read from path.
    fn addFontFile(ref self, view str path, f32 size, bool pixel) : int ! FontError {
        let r = fs.read(path);
        if r.isErr() { return FontError.BadFont("{path}: {r.err()}"); }
        ref self.addFont(r.or(List<u8>()), size, pixel)
    }

    // useFont makes face k the current one: it takes the shared atlas
    // from the face that was, whose slot gets it back.
    fn useFont(ref self, int k) {
        if k < 0 || k >= self.fonts.len() { panic("ui: no font {k}: addFont numbers them"); }
        let cur = self.fontCur;
        if k == cur { return; }
        swap(ref self.face, ref self.fonts[cur]);
        swap(ref self.face, ref self.fonts[k]);
        swap(ref self.face.atlas, ref self.fonts[cur].atlas);
        self.fontCur = k;
    }

    fn pushFont(ref self, int k) {
        ref self.fontStack.push(self.fontCur);
        ref self.useFont(k);
    }

    fn popFont(ref self) {
        let n = self.fontStack.len();
        if n == 0 { panic("ui: popFont without pushFont"); }
        let k = self.fontStack[n - 1];
        ref self.fontStack.pop();
        ref self.useFont(k);
    }

    // restyle sets the theme and scale, baking the faces again when their
    // pixel sizes change (all of them when the first's does: they share
    // its atlas).
    fn restyle(ref self, Theme t, f32 s) {
        let scaled = t.scaled(s);
        let cur = self.fontCur;
        ref self.useFont(0);
        let size0 = faceSizeFor(self.fontSizes[0] > 0.0 ? self.fontSizes[0] : t.fontSize, s, self.face.pixel);
        let rebuilt = size0 != self.face.size;
        if rebuilt {
            let v = self.face.atlas.version;
            self.face = Typeface.new(self.face.font, size0, self.face.pixel);
            self.face.atlas.version = v + 1;
            ref self.iconBakes.clear();     // icons bake again into the new atlas
        }
        for k in 1..self.fonts.len() {
            let pixel = self.fonts[k].pixel;
            let size = faceSizeFor(self.fontSizes[k] > 0.0 ? self.fontSizes[k] : t.fontSize, s, pixel);
            if rebuilt || size != self.fonts[k].size {
                self.fonts[k] = Typeface.bare(self.fonts[k].font, size, pixel, Atlas.blank());
            }
        }
        self.base = t;
        self.theme = scaled;
        self.scale = s;
        ref self.useFont(cur);
    }
}
