// Colour editing, as Dear ImGui's ColorEdit, ColorPicker and ColorButton:
// colours are vec3 or vec4 of 0 to 1 (linear in, as given, out).
//
// colorEdit shows a colour as dragged parts (R, G, B and A from 0 to 255,
// or 0 to 1 with floats) and a swatch; a click on the swatch opens a
// picker in a popup under it. colorPicker is the picker itself: a square
// of saturation (across) and value (down) in the current hue, a hue bar,
// an alpha bar, and the colour's swatch and hex code under them. The hue
// is kept while saturation or value is 0, where the colour alone has none.
// A screen reader sees one ColorWell per colour, valued "#RRGGBB" (or
// "#RRGGBBAA"), and may set it in that form.

// ColorOptions are what a colour editor shows. The defaults show it all.
struct ColorOptions {
    bool noInputs = false;      // no dragged parts: the swatch only
    bool noPicker = false;      // the swatch opens no picker
    bool noLabel = false;
    bool floats = false;        // parts from 0 to 1 ("%.3f") instead of 0 to 255
    bool noAlphaBar = false;    // a picker for a vec4 without its alpha bar
}

// rgbToHsv converts a colour to hue, saturation and value, each 0 to 1.
fn rgbToHsv(vec3 c) : vec3 {
    var r = c.x;
    var g = c.y;
    var b = c.z;
    var f32 k = 0.0;
    if g < b {
        let t = g;
        g = b;
        b = t;
        k = -1.0;
    }
    if r < g {
        let t = r;
        r = g;
        g = t;
        k = -2.0 / 6.0 - k;
    }
    let chroma = r - (g < b ? g : b);
    let h = (k + (g - b) / (6.0 * chroma + 1e-20)).abs();
    let s = chroma / (r + 1e-20);
    vec3(h, s, r)
}

// hsvToRgb converts hue, saturation and value (0 to 1) to a colour.
fn hsvToRgb(vec3 hsv) : vec3 {
    let s = hsv.y;
    let v = hsv.z;
    if s == 0.0 { return vec3(v, v, v); }
    var h = hsv.x - hsv.x.floor();
    h = h * 6.0;
    let i = int(h.floor());
    let f = h - f32(i);
    let p = v * (1.0 - s);
    let q = v * (1.0 - s * f);
    let t = v * (1.0 - s * (1.0 - f));
    match i {
        0 => vec3(v, t, p),
        1 => vec3(q, v, p),
        2 => vec3(p, v, t),
        3 => vec3(p, q, v),
        4 => vec3(t, p, v),
        _ => vec3(v, p, q),
    }
}

priv fn opaque(vec3 c) : vec4 { vec4(c.x, c.y, c.z, 1.0) }

// toRgba8 is a 0-to-1 colour as 8-bit channels.
fn toRgba8(vec4 c) : Rgba8 {
    rgba(int((c.x.clampTo(0.0, 1.0) * 255.0).round()), int((c.y.clampTo(0.0, 1.0) * 255.0).round()),
         int((c.z.clampTo(0.0, 1.0) * 255.0).round()), int((c.w.clampTo(0.0, 1.0) * 255.0).round()))
}

// colorHex writes a colour as "#RRGGBB", or "#RRGGBBAA" with alpha.
fn colorHex(vec4 c, bool alpha) : str {
    let b = toRgba8(c);
    let s = "#{int(b.r):02X}{int(b.g):02X}{int(b.b):02X}";
    alpha ? "{s}{int(b.a):02X}" : s
}

// parseColorHex reads "#RRGGBB" or "#RRGGBBAA" (the # may be left out).
fn parseColorHex(view str text) : vec4? {
    var s = text.trim();
    if s.startsWith("#") { s = s.sub(1, s.len()); }
    if s.len() != 6 && s.len() != 8 { return null; }
    var List<f32> ch = List<f32>();
    var i = 0;
    while i < s.len() {
        var v = 0;
        for k in 0..2 {
            let c = int(s.byteAt(i + k));
            var d = -1;
            if c >= 48 && c <= 57 { d = c - 48; }
            if c >= 65 && c <= 70 { d = c - 55; }
            if c >= 97 && c <= 102 { d = c - 87; }
            if d < 0 { return null; }
            v = v * 16 + d;
        }
        ref ch.push(f32(v) / 255.0);
        i += 2;
    }
    vec4(ch[0], ch[1], ch[2], ch.len() == 4 ? ch[3] : 1.0)
}

impl State {
    // drawChecker fills r with a checkerboard (what shows through a
    // see-through colour), squares of cell pixels.
    fn drawChecker(ref self, Rect r, f32 cell) {
        ref self.fillRect(r, rgba(204, 204, 204, 255));
        ref self.pushClip(r);
        var y = r.y;
        var row = 0;
        while y < r.bottom() {
            var x = r.x + (row % 2 == 0 ? cell : 0.0);
            while x < r.right() {
                ref self.drawRect(Rect.new(x, y, cell, cell), rgba(128, 128, 128, 255));
                x += 2.0 * cell;
            }
            y += cell;
            row += 1;
        }
        ref self.popClip();
    }

    // drawSwatch draws a colour: opaque on its left half and over a
    // checkerboard on its right when it is see-through.
    fn drawSwatch(ref self, Rect r, vec4 c) {
        let t = self.theme;
        let opaque = toRgba8(vec4(c.x, c.y, c.z, 1.0));
        if c.w >= 1.0 {
            ref self.fillRect(r, opaque, t.frameRounding);
        } else {
            let half = (r.w * 0.5).floor();
            ref self.fillRect(Rect.new(r.x, r.y, half, r.h), opaque, t.frameRounding, Corners.left());
            let right = Rect.new(r.x + half, r.y, r.w - half, r.h);
            ref self.drawChecker(right, max((r.h * 0.5).floor(), 1.0));
            ref self.fillRect(right, toRgba8(c), t.frameRounding, Corners.right());
        }
        if t.frameBorderSize > 0.0 { ref self.strokeRect(r, t.frameBorder, t.frameRounding, t.frameBorderSize); }
    }

    // colorButton is a swatch at r that reports a click.
    fn colorButton(ref self, u32 id, view str name, Rect r, vec4 c, bool alpha) : bool {
        let i = ref self.behave(id, r);
        let an = ref self.accessItem(id, window.AccessRole.ColorWell, name, r);
        if an >= 0 {
            self.anodes[an].value = colorHex(c, alpha);
            self.anodes[an].actions = [window.AccessAction.Press];
        }
        if self.visible(r) {
            ref self.drawSwatch(r, c);
            if i.hovered { ref self.strokeRect(r, self.theme.navHighlight, self.theme.frameRounding, 1.0); }
        }
        i.clicked
    }

    // askedColor is the colour a screen reader set for id this frame, or null.
    fn askedColor(view self, u32 id) : vec4? {
        let set = self.asked(id, window.AccessAction.SetValue);
        set == null ? null : parseColorHex(set.value)
    }

    // colorEdit edits c (3 or 4 parts, 0 to 1): dragged parts, a swatch
    // that opens a picker, the label. It reports whether c changed.
    fn colorEdit(ref self, view str label, MutSlice<f32> c, ColorOptions opts) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let n = c.len();
        let alpha = n == 4;
        let sw = self.frameH();
        let inner = (t.spacingX * 0.5).floor();
        let tw = text.isEmpty() || opts.noLabel ? 0.0 : (ref self.textW(text)) + t.spacingX;
        let fw = opts.noInputs ? sw : ref self.itemWidth(tw, sw + 4.0 * t.grab * f32(n));
        let r = ref self.place(fw + tw, sw);
        if tw > 0.0 && self.visible(r) { ref self.drawText(r.x + fw + t.spacingX, r.y + t.padY, text, t.text); }
        var changed = false;
        ref self.ids.push(id);
        var List<f32> col = [c[0], c[1], c[2], alpha ? c[3] : 1.0];
        let asked = self.askedColor(id);
        if asked != null {
            col = [asked.x, asked.y, asked.z, alpha ? asked.w : 1.0];
            changed = true;
        }
        if !opts.noInputs {
            let room = fw - sw - inner;
            let pw = ((room - inner * f32(n - 1)) / f32(n)).floor();
            let names = ["R", "G", "B", "A"];
            var x = r.x;
            for k in 0..n {
                let w = k == n - 1 ? r.x + room - x : pw;
                let part = Rect.new(x, r.y, max(w, 1.0), sw);
                x += pw + inner;
                var v = f64(col[k]);
                if !opts.floats { v = (v * 255.0).round(); }
                let format = opts.floats ? "{names[k]}:%.3f" : "{names[k]}:%d";
                let f64 speed = opts.floats ? 1.0 / 255.0 : 1.0;
                let f64 hi = opts.floats ? 1.0 : 255.0;
                if ref self.dragPart(self.id("{k}"), part, ref v, speed, 0.0, hi, format, !opts.floats, rgba(0, 0, 0, 0), "{text} {names[k]}") {
                    col[k] = opts.floats ? f32(v) : f32(v / 255.0);
                    changed = true;
                }
            }
        }
        let swatch = Rect.new(r.x + fw - sw, r.y, sw, sw);
        let pickerId = self.id("#picker");
        let level = self.popupLevel();
        let shownCol = vec4(col[0], col[1], col[2], col[3]);
        // (a click on the swatch while the picker is open closes it, and doesn't open it again)
        if ref self.colorButton(id, text, swatch, shownCol, alpha) && !opts.noPicker && self.clickClosed != pickerId {
            ref self.openPopupRef(PopupRef { id: pickerId, kind: PopupKind.Combo, anchor: Rect.new(r.x, r.y, r.w, r.h + t.spacingY) });
        }
        if self.popups.len() > level && self.popups[level].id == pickerId {
            self.popups[level].anchor = Rect.new(r.x, r.y, r.w, r.h + t.spacingY);
            ref self.beginPopupId(pickerId, PopupKind.Combo, "{text} picker");
            if ref self.colorPickerAt(self.id("#p"), text, col.asMutSlice().sub(0, n), opts, (t.fontSize * 12.0).floor()) { changed = true; }
            ref self.endFloat();
        }
        ref self.ids.pop();
        if changed {
            for k in 0..n { c[k] = col[k]; }
        }
        self.lastItem = r;
        self.lastId = id;
        changed
    }

    // colorPickerAt is a picker for c (3 or 4 parts), w pixels wide: the
    // saturation-value square, the hue bar and (for 4 parts) the alpha
    // bar, then the colour's swatch and hex code. hues keeps its hue,
    // saturation and value from frame to frame, by id.
    fn colorPickerAt(ref self, u32 id, view str name, MutSlice<f32> c, ColorOptions opts, f32 w) : bool {
        let t = self.theme;
        let n = c.len();
        let alphaBar = n == 4 && !opts.noAlphaBar;
        let barW = self.frameH();
        let inner = (t.spacingX * 0.5).floor();
        let sq = max(barW, (w - (alphaBar ? 2.0 : 1.0) * (barW + inner)).floor());
        let total = sq + (alphaBar ? 2.0 : 1.0) * (barW + inner);
        let r = ref self.place(total, sq);
        ref self.ids.push(id);
        var changed = false;
        var rgb = vec3(c[0], c[1], c[2]);
        var a = n == 4 ? c[3] : 1.0;
        let asked = self.askedColor(id);
        if asked != null {
            rgb = vec3(asked.x, asked.y, asked.z);
            if n == 4 { a = asked.w; }
            changed = true;
        }
        // the hue kept from before while the colour is the same
        var hsv = rgbToHsv(rgb);
        let kept = self.hues.get(id);
        if kept != null {
            let back = hsvToRgb(kept);
            if (back - rgb).length < 0.0005 {
                hsv = kept;
            } else {
                if hsv.y == 0.0 || hsv.z == 0.0 { hsv.x = kept.x; }
                if hsv.z == 0.0 { hsv.y = kept.y; }
            }
        }
        let svR = Rect.new(r.x, r.y, sq, sq);
        let hueR = Rect.new(svR.right() + inner, r.y, barW, sq);
        let alphaR = Rect.new(hueR.right() + inner, r.y, barW, sq);
        let si = ref self.behave(self.id("#sv"), svR);
        if si.held || si.clicked {
            hsv.y = ((self.mouse.x - svR.x) / max(svR.w - 1.0, 1.0)).clampTo(0.0, 1.0);
            hsv.z = 1.0 - ((self.mouse.y - svR.y) / max(svR.h - 1.0, 1.0)).clampTo(0.0, 1.0);
            changed = true;
        }
        let hi = ref self.behave(self.id("#hue"), hueR);
        if hi.held || hi.clicked {
            hsv.x = ((self.mouse.y - hueR.y) / max(hueR.h - 1.0, 1.0)).clampTo(0.0, 0.99999);
            changed = true;
        }
        if alphaBar {
            let ai = ref self.behave(self.id("#alpha"), alphaR);
            if ai.held || ai.clicked {
                a = 1.0 - ((self.mouse.y - alphaR.y) / max(alphaR.h - 1.0, 1.0)).clampTo(0.0, 1.0);
                changed = true;
            }
        }
        if changed && asked == null { rgb = hsvToRgb(hsv); }
        ref self.hues.set(id, hsv);
        let col = vec4(rgb.x, rgb.y, rgb.z, a);
        let an = ref self.accessItem(id, window.AccessRole.ColorWell, name, r);
        if an >= 0 {
            self.anodes[an].value = colorHex(col, n == 4);
            self.anodes[an].actions = [window.AccessAction.SetValue];
        }
        if self.visible(r) {
            // the square: white to the hue across, then black down
            let hueCol = toRgba8(opaque(hsvToRgb(vec3(hsv.x, 1.0, 1.0))));
            ref self.fillRectGradient(svR, rgba(255, 255, 255, 255), hueCol, true, 0.0, Corners {});
            ref self.fillRectGradient(svR, rgba(0, 0, 0, 0), rgba(0, 0, 0, 255), false, 0.0, Corners {});
            let mx = svR.x + (hsv.y * (svR.w - 1.0)).round();
            let my = svR.y + ((1.0 - hsv.z) * (svR.h - 1.0)).round();
            let ring = max((self.lineH() * 0.3).floor(), 3.0);
            ref self.fillCircle(vec2(mx, my), ring, toRgba8(opaque(rgb)));
            ref self.strokeCircle(vec2(mx, my), ring + 1.0, rgba(0, 0, 0, 255), 1.0);
            ref self.strokeCircle(vec2(mx, my), ring, rgba(255, 255, 255, 255), 1.0);
            // the hue bar: six gradients round the colour wheel
            for k in 0..6 {
                let y0 = hueR.y + (hueR.h * f32(k) / 6.0).floor();
                let y1 = hueR.y + (hueR.h * f32(k + 1) / 6.0).floor();
                let c0 = toRgba8(opaque(hsvToRgb(vec3(f32(k) / 6.0, 1.0, 1.0))));
                let c1 = toRgba8(opaque(hsvToRgb(vec3(f32(k + 1) / 6.0, 1.0, 1.0))));
                ref self.fillRectGradient(Rect.new(hueR.x, y0, hueR.w, y1 - y0), c0, c1, false, 0.0, Corners {});
            }
            ref self.barMarker(hueR, hueR.y + (hsv.x * (hueR.h - 1.0)).round());
            if alphaBar {
                ref self.drawChecker(alphaR, (alphaR.w * 0.5).floor());
                let full = toRgba8(opaque(rgb));
                ref self.fillRectGradient(alphaR, full, Rgba8.new(full.r, full.g, full.b, 0), false, 0.0, Corners {});
                ref self.barMarker(alphaR, alphaR.y + ((1.0 - a) * (alphaR.h - 1.0)).round());
            }
        }
        ref self.ids.pop();
        // the colour as it is now, and its code
        let pr = ref self.place(0.0, self.frameH());
        if self.visible(pr) {
            ref self.drawSwatch(Rect.new(pr.x, pr.y, 2.0 * self.frameH(), pr.h), col);
            ref self.drawText(pr.x + 2.0 * self.frameH() + t.spacingX, pr.y + t.padY, colorHex(col, n == 4), t.text);
        }
        if changed {
            c[0] = rgb.x;
            c[1] = rgb.y;
            c[2] = rgb.z;
            if n == 4 { c[3] = a; }
        }
        self.lastItem = r;
        changed
    }

    // barMarker marks a hue or alpha bar's value at y: two arrows on its sides.
    fn barMarker(ref self, Rect bar, f32 y) {
        let s = max((bar.w * 0.25).floor(), 3.0);
        let white = rgba(255, 255, 255, 255);
        ref self.drawRect(Rect.new(bar.x, y, bar.w, 1.0), rgba(0, 0, 0, 160));
        ref self.drawTriangle(vec2(bar.x - 1.0, y - s), vec2(bar.x + s, y + 0.5), vec2(bar.x - 1.0, y + s + 1.0), white);
        ref self.drawTriangle(vec2(bar.right() + 1.0, y - s), vec2(bar.right() + 1.0, y + s + 1.0), vec2(bar.right() - s, y + 0.5), white);
    }

    fn colorPicker(ref self, view str label, MutSlice<f32> c, ColorOptions opts) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let w = self.nextWidth > 0.0 ? self.nextWidth : min(self.avail(), (self.frameH() * 12.0).floor());
        self.nextWidth = 0.0;
        if !opts.noLabel && !text.isEmpty() { ref self.label(text); }
        ref self.colorPickerAt(id, text, c, opts, w)
    }
}
