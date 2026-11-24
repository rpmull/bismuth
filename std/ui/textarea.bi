// Text areas: textField's editing over many lines, for scripts and notes.
// The text is lines split at "\n"; the caret and selection are byte
// offsets into the whole of it, as a field's are, so selections cross
// lines. Tabs advance to the next stop (four spaces wide). The area
// scrolls (wheel, scrollbar, and to the caret as it moves), and can show
// line numbers in a gutter.
//
// Also here: focus asked for by the program (setKeyboardFocusHere,
// focusItem), which a text field or area takes when it is next laid out,
// with its text selected.

// lineStart is where the line holding byte c of s starts; lineEnd where
// it ends (at its "\n", or the end of s).
fn lineStart(view str s, int c) : int {
    var i = min(c, s.len());
    while i > 0 && s.byteAt(i - 1) != 10 { i -= 1; }
    i
}

fn lineEnd(view str s, int c) : int {
    var i = c;
    while i < s.len() && s.byteAt(i) != 10 { i += 1; }
    i
}

// multiLine is pasted text as a text area takes it: line breaks become
// "\n" ("\r\n" one), tabs stay, other control characters go.
priv fn multiLine(view str s) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let (cp, n) = utf8Decode(s, i);
        if cp == 13 && i + 1 < s.len() && s.byteAt(i + 1) == 10 {
            // CR LF: the LF makes the line break
        } else if cp == 13 || cp == 10 {
            ref b.writeByte(10);
        } else if cp == 9 || (cp >= 32 && cp != 127) {
            utf8Write(ref b, cp);
        }
        i += n;
    }
    ref b.take()
}

// AreaLine is one line of a text area: its bytes in the text, [from, to).
struct AreaLine {
    int from;
    int to;
}

priv fn splitLines(view str s) : List<AreaLine> {
    var out = List<AreaLine>();
    var from = 0;
    for i in 0..s.len() {
        if s.byteAt(i) == 10 {
            ref out.push(AreaLine { from: from, to: i });
            from = i + 1;
        }
    }
    ref out.push(AreaLine { from: from, to: s.len() });
    out
}

// lineOf is the index of the line holding byte c.
priv fn lineOf(view List<AreaLine> lines, int c) : int {
    for k in 0..lines.len() {
        if c <= lines[k].to { return k; }
    }
    lines.len() - 1
}

impl State {
    // ---------------------------------------------------------------- focus from the program

    fn setKeyboardFocusHere(ref self) {
        self.focusNext = true;
        self.focusWantFrame = self.frame + (self.regions.len() > 0 ? 0 : 1);
    }

    fn focusItem(ref self, u32 id) {
        self.focusWant = id;
        self.focusWantFrame = self.frame + (self.regions.len() > 0 ? 0 : 1);
    }

    // takeFocusRequest reports whether text field id is to take the focus
    // now, as setKeyboardFocusHere or focusItem asked.
    fn takeFocusRequest(ref self, u32 id) : bool {
        if self.focusNext {
            self.focusNext = false;
            return true;
        }
        if self.focusWant != 0 && self.focusWant == id {
            self.focusWant = 0;
            return true;
        }
        false
    }

    // ---------------------------------------------------------------- measuring lines

    fn tabW(ref self) : f32 { 4.0 * (ref self.face.glyph(32)).advance }

    // areaX is the pen's x after bytes [from, upto) of s, tabs to their stops.
    fn areaX(ref self, view str s, int from, int upto) : f32 {
        var f32 pen = 0.0;
        let tw = ref self.tabW();
        var i = from;
        while i < upto {
            let (cp, n) = utf8Decode(s, i);
            if cp == 9 {
                pen = ((pen + 0.5) / tw).floor() * tw + tw;
            } else {
                pen += (ref self.face.glyph(cp)).advance;
            }
            i += n;
        }
        pen
    }

    // areaColumn is the byte offset in line [from, to) of s nearest x.
    fn areaColumn(ref self, view str s, int from, int to, f32 x) : int {
        var f32 pen = 0.0;
        let tw = ref self.tabW();
        var i = from;
        while i < to {
            let (cp, n) = utf8Decode(s, i);
            let next = cp == 9 ? ((pen + 0.5) / tw).floor() * tw + tw : pen + (ref self.face.glyph(cp)).advance;
            if x < (pen + next) * 0.5 { return i; }
            pen = next;
            i += n;
        }
        to
    }

    // areaMove is where the caret goes d lines up (negative) or down from
    // c, at the column Up and Down keep.
    fn areaMove(ref self, int c, int d) : int {
        let s = self.edit.text;
        let lines = splitLines(s);
        let k = lineOf(lines, c);
        if self.edit.wantX < 0.0 { self.edit.wantX = ref self.areaX(s, lines[k].from, c); }
        let to = k + d;
        if to < 0 { return 0; }
        if to >= lines.len() { return s.len(); }
        ref self.areaColumn(s, lines[to].from, lines[to].to, self.edit.wantX)
    }

    // areaDrawLine draws bytes [from, to) of s at (x, y), tabs as gaps.
    fn areaDrawLine(ref self, f32 x, f32 y, view str s, int from, int to, Rgba8 c) {
        var seg = from;
        var i = from;
        while i <= to {
            if i == to || s.byteAt(i) == 9 {
                if i > seg {
                    let sx = ref self.areaX(s, from, seg);
                    ref self.drawText(x + sx, y, s.sub(seg, i), c);
                }
                seg = i + 1;
            }
            i += 1;
        }
    }

    // ---------------------------------------------------------------- the widget

    fn textArea(ref self, view str label, ref str value, f32 height, bool lineNumbers) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let lh = self.lineH();
        let tw = text.isEmpty() ? 0.0 : (ref self.textW(text)) + t.spacingX;
        let fw = ref self.itemWidth(tw, 8.0 * t.padX);
        let h = height > 0.0 ? height : (8.0 * lh + 2.0 * t.padY).floor();
        let r = ref self.place(fw + tw, h);
        let f = Rect.new(r.x, r.y, fw, h);
        let st = self.scrolls.get(id) ?? ScrollState { scroll: 0.0, contentH: 0.0 };
        var scrollY = st.scroll;
        let bar = st.contentH > f.h ? t.scrollbar + t.border : 0.0;
        // the text's part: the scrollbar beside it is its own item
        let i = ref self.behave(id, Rect.new(f.x, f.y, f.w - bar, f.h));
        var changed = false;

        let shownText = self.focus == id ? self.edit.text : value;
        let gutter = lineNumbers ? (ref self.textW("{splitLines(shownText).len()}")) + 2.0 * t.padX : 0.0;
        let inner = Rect.new(f.x + gutter + t.padX, f.y + t.padY, max(f.w - gutter - 2.0 * t.padX - bar, 1.0), max(f.h - 2.0 * t.padY, 1.0));
        if i.hovered || (i.held && self.focus == id) { self.cursorWant = window.Cursor.IBeam; }
        // a click on the scrollbar keeps the focus
        if self.pressed[0] && self.focus == id && self.hoverable(f) { self.focusClaimed = true; }

        if ref self.takeFocusRequest(id) {
            ref self.startEdit(id, value);
            self.edit.anchor = 0;
            self.edit.moved = true;
        }
        // a screen reader's: focus it, or set its text
        if self.asked(id, window.AccessAction.Focus) != null && self.focus != id { ref self.startEdit(id, value); }
        let setTo = self.asked(id, window.AccessAction.SetValue);
        if setTo != null {
            let v = multiLine(setTo.value);
            if v != value {
                value = v;
                changed = true;
            }
            if self.focus == id {
                self.edit.text = v;
                self.edit.caret = v.len();
                self.edit.anchor = v.len();
                self.edit.moved = true;
            }
        }
        if i.pressed {
            self.focusClaimed = true;
            if self.focus != id { ref self.startEdit(id, value); }
            let at = ref self.areaCaretAt(inner, scrollY);
            self.edit.caret = at;
            if !self.shift { self.edit.anchor = at; }
            self.edit.wantX = -1.0;
            self.edit.moved = true;
        } else if i.held && self.focus == id && self.active == id {
            self.edit.caret = ref self.areaCaretAt(inner, scrollY);
            self.edit.moved = true;
        }
        if self.focus == id {
            self.focusSeen = true;
            self.areaPage = max(int(inner.h / lh) - 1, 1);
            let before = self.edit.text;
            let done = ref self.editKeys(true);
            if self.edit.text != before {
                value = self.edit.text;
                changed = true;
            }
            if done != 0 { ref self.unfocus(); }
        }
        let an = ref self.accessItem(id, window.AccessRole.TextField, text, f);
        if an >= 0 {
            self.anodes[an].value = self.focus == id ? self.edit.text : value;
            self.anodes[an].caret = self.focus == id ? self.edit.caret : -1;
            self.anodes[an].focusable = true;
            self.anodes[an].multiline = true;
            self.anodes[an].actions = [window.AccessAction.Focus, window.AccessAction.SetValue];
        }

        // what shows: the text, with an input method's composition at the caret
        let editing = self.focus == id;
        let pre = editing ? self.preedit : "";
        let composing = !pre.isEmpty();
        let c = editing ? self.edit.caret : 0;
        let s = composing ? "{self.edit.text.sub(0, c)}{pre}{self.edit.text.sub(c, self.edit.text.len())}" : (editing ? self.edit.text : value);
        let caret = composing ? c + self.preeditCaret.clampTo(0, pre.len()) : c;
        let lines = splitLines(s);
        let contentH = f32(lines.len()) * lh + 2.0 * t.padY;
        let maxScroll = max(contentH - f.h, 0.0);

        // keep the caret in view after it moved
        let ck = lineOf(lines, caret);
        if editing && self.edit.moved {
            let cy = f32(ck) * lh;
            if cy < scrollY { scrollY = cy; }
            if cy + lh > scrollY + inner.h { scrollY = cy + lh - inner.h; }
            let xc = ref self.areaX(s, lines[ck].from, caret);
            var sx = self.edit.scrollX;
            if xc - sx > inner.w - 1.0 { sx = (xc - inner.w + 1.0).ceil(); }
            if xc < sx { sx = xc.floor(); }
            self.edit.scrollX = max(sx, 0.0);
            self.edit.moved = false;
        }
        scrollY = scrollY.clampTo(0.0, maxScroll).floor();
        let sx = editing ? self.edit.scrollX : 0.0;

        if self.visible(r) {
            ref self.drawFrame(f, editing ? t.frameBgActive : (i.hovered ? t.frameBgHover : t.frameBg));
            if !text.isEmpty() { ref self.drawText(f.right() + t.spacingX, r.y + t.padY, text, t.text); }
            let first = max(int(scrollY / lh), 0);
            let last = min(int((scrollY + inner.h) / lh) + 1, lines.len());
            if lineNumbers {
                ref self.pushClip(Rect.new(f.x, inner.y, gutter, inner.h));
                for k in first..last {
                    let n = "{k + 1}";
                    let nw = ref self.textW(n);
                    let y = inner.y + f32(k) * lh - scrollY;
                    ref self.drawText(f.x + gutter - t.padX - nw, y, n, k == ck && editing ? t.text : t.textDim);
                }
                ref self.popClip();
                ref self.drawRect(Rect.new(f.x + gutter, f.y, t.border, f.h), t.separator);
            }
            ref self.pushClip(inner);
            let x0 = inner.x - sx;
            let a = min(self.edit.caret, self.edit.anchor);
            let b = max(self.edit.caret, self.edit.anchor);
            for k in first..last {
                let ln = lines[k];
                let y = inner.y + f32(k) * lh - scrollY;
                if editing && a != b && !composing && a <= ln.to && b >= ln.from {
                    // the selection's part of this line (and its line break)
                    let sa = max(a, ln.from);
                    let sb = min(b, ln.to);
                    let xa = ref self.areaX(s, ln.from, sa);
                    let xb = ref self.areaX(s, ln.from, sb);
                    let extra = b > ln.to ? (ref self.face.glyph(32)).advance : 0.0;
                    ref self.drawRect(Rect.new((x0 + xa).floor(), y, (xb - xa + extra).ceil(), lh), t.selection);
                }
                ref self.areaDrawLine(x0, y, s, ln.from, ln.to, t.text);
            }
            if editing {
                let cl = lines[ck];
                let cy = inner.y + f32(ck) * lh - scrollY;
                if composing {
                    let pl = lineOf(lines, c);
                    let xa = ref self.areaX(s, lines[pl].from, c);
                    let pe = min(c + pre.len(), lines[pl].to);
                    let xb = ref self.areaX(s, lines[pl].from, pe);
                    let py = inner.y + f32(pl) * lh - scrollY;
                    ref self.drawRect(Rect.new((x0 + xa).floor(), py + lh - 1.0, (xb - xa).ceil(), 1.0), t.text);
                }
                let xc = ref self.areaX(s, cl.from, caret);
                let cr = Rect.new((x0 + xc + 0.5).floor(), cy, 1.0, lh);
                ref self.drawRect(cr, t.caret);
                self.caretRect = cr;
            }
            ref self.popClip();
        }
        // the scrollbar, the wheel over the area, then where it is for next frame
        let sc = ref self.scrollbar(hashStr(id, "#scroll"), f, contentH, scrollY, self.hoverable(f), 0.0);
        ref self.scrolls.set(id, ScrollState { scroll: sc, contentH: contentH });
        self.lastItem = r;
        changed
    }

    // areaCaretAt is the byte offset nearest the mouse in a text area's
    // inner box, scrolled down by scrollY.
    fn areaCaretAt(ref self, view Rect inner, f32 scrollY) : int {
        let s = self.edit.text;
        let lines = splitLines(s);
        let k = int(((self.mouse.y - inner.y + scrollY) / self.lineH()).floor()).clampTo(0, lines.len() - 1);
        ref self.areaColumn(s, lines[k].from, lines[k].to, self.mouse.x - inner.x + self.edit.scrollX)
    }
}
