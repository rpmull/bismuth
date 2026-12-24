// Text areas: textField's editing over many lines, for scripts and notes.
// The text is lines split at "\n"; the caret and selection are byte
// offsets into the whole of it, as a field's are, so selections cross
// lines. Tabs advance to the next stop (four spaces wide). The area
// scrolls (wheel, scrollbar, and to the caret as it moves), and can show
// line numbers in a gutter.
//
// Code areas (codeArea, codeAreaWith) are text areas for source code: the
// caller colours the text (TextSpan, from a highlighter), underlines a
// compiler's diagnostics (TextMark, a squiggle with its message in a
// tooltip), and drives the area from a menu or a language client
// (AreaCommand: cut, copy, paste, select all, undo, redo, go to a line).
// Each keeps its caret, selection and undo history while it is not
// focused, reports them (AreaInfo, with where its caret is drawn to open a
// completion list there with openPopupAt), takes the text when the caller
// changes it, and can leave keys to the program (a completion list's).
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

// ---------------------------------------------------------------- code areas

// TextSpan colours bytes [from, to) of a code area's text. A highlighter
// gives them in order and without overlap; one over a line break colours
// each line's part, and bytes no span covers are in the theme's text
// colour.
struct TextSpan {
    int from;
    int to;
    Rgba8 color;
}

// TextMark underlines bytes [from, to) of a code area's text with a wavy
// line (a squiggle) in its colour, and marks its lines in the gutter: a
// compiler's error or warning. Resting the mouse on it shows message. An
// empty range underlines the character at from.
struct TextMark {
    int from;
    int to;
    Rgba8 color;
    str message = "";
}

// CodeOptions is how a code area shows and edits its text.
struct CodeOptions {
    bool lineNumbers = true;
    List<TextSpan> spans = List<TextSpan>();       // codeArea's colours (codeAreaWith asks its highlighter)
    List<TextMark> marks = List<TextMark>();       // squiggles
    str hoverInfo = "";                            // the program's text for the place the mouse rests on (AreaInfo.hover), Markdown, shown under the marks' messages (hovercard.bi)
    bool undo = true;                              // the area's own undo: ctrl+Z, ctrl+Y or ctrl+shift+Z, AreaCommand.Undo and Redo
    bool readOnly = false;                         // select and copy only
    List<window.Key> passKeys = List<window.Key>(); // keys the area leaves to the program and its popups (a completion list's Up, Down, Enter, Tab, Escape)
}

// AreaCommand is what the program asks a code area to do (areaCommand),
// done when it is next laid out, which then has the keyboard. Lines and
// offsets count from 0; columns and offsets are bytes.
enum AreaCommand {
    Focus,                      // take the keyboard, caret and selection as they were
    Cut,
    Copy,
    Paste,
    SelectAll,
    Undo,
    Redo,
    GoTo(int line, int column), // the caret there (clamped to the text), scrolled into view
    Select(int anchor, int caret),
    Replace(int from, int to, str text), // an edit of its own, the caret after it: an accepted completion, a formatter's result
    Insert(str text),           // in place of the selection, as if pasted
}

// AreaInfo is what a code area reported when it was last laid out.
struct AreaInfo {
    u32 id = 0;
    bool focused = false;
    int caret = 0;              // byte offsets into the text
    int anchor = 0;             // the selection's other end
    int line = 0;               // the caret's line, from 0
    int column = 0;             // its byte offset in that line
    int lines = 1;
    Rect rect = Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 };       // the text's box, inside the gutter
    Rect caretRect = Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 };  // where its caret is (drawn while focused): anchor a completion list here
    int hover = -1;             // the byte of the character under the mouse (-1: none)
    bool hoverStill = false;    // and the mouse has rested there for the theme's hoverDelay
    int hoverMark = -1;         // the index in CodeOptions.marks of the first mark under the mouse (-1: none)
    int firstLine = 0;          // the lines in view, [firstLine, lastLine)
    int lastLine = 0;
    bool canUndo = false;
    bool canRedo = false;
    bool contextClicked = false; // the right button was released over it: open its menu (the caret is at the click unless it was on the selection)
}

// AreaChange is one step of a code area's undo history: at byte at,
// removed became inserted.
priv struct AreaChange {
    int at;
    str removed;
    str inserted;
    int caretBefore;
    int anchorBefore;
    int caretAfter;
    int anchorAfter;
    bool typing = false;
}

// AreaKeep is what a code area keeps between frames.
priv struct AreaKeep {
    u32 id;
    int caret = 0;
    int anchor = 0;
    List<AreaChange> undo = List<AreaChange>();
    List<AreaChange> redo = List<AreaChange>();
    bool hlDone = false;
    str hlText = "";
    List<TextSpan> hlSpans = List<TextSpan>();
}

// AreaOrder is a command waiting for its area.
priv struct AreaOrder {
    u32 id;
    AreaCommand cmd;
    int frame;
}

priv const AREA_HISTORY = 1000;     // undo steps kept per area
priv const AREA_ORDER_FRAMES = 30;  // frames a command waits for its area

priv fn noSpans(view str s) : List<TextSpan> { List<TextSpan>() }

priv fn isCont(u8 b) : bool { (b & 0xC0) == 0x80 }

// areaSnap is offset at clamped into s and moved back to a code point boundary.
priv fn areaSnap(view str s, int at) : int {
    var i = at.clampTo(0, s.len());
    while i > 0 && i < s.len() && isCont(s.byteAt(i)) { i -= 1; }
    i
}

// changedSpan is where a and b differ: bytes [p, ea) of a became [p, eb)
// of b, on code point boundaries.
priv fn changedSpan(view str a, view str b) : (int, int, int) {
    let n = min(a.len(), b.len());
    var p = 0;
    while p < n && a.byteAt(p) == b.byteAt(p) { p += 1; }
    while p > 0 && p < a.len() && isCont(a.byteAt(p)) { p -= 1; }
    var q = 0;
    while q < a.len() - p && q < b.len() - p && a.byteAt(a.len() - 1 - q) == b.byteAt(b.len() - 1 - q) { q += 1; }
    var ea = a.len() - q;
    var eb = b.len() - q;
    while ea < a.len() && isCont(a.byteAt(ea)) {
        ea += 1;
        eb += 1;
    }
    (p, ea, eb)
}

// shiftOffset is where offset c goes when bytes [p, ea) become [p, eb).
priv fn shiftOffset(int c, int p, int ea, int eb) : int {
    if c >= ea { return c - ea + eb; }
    if c > p { return min(c, eb); }
    c
}

// lineColumn is the line (from 0) holding byte at of text, and at's byte
// offset in it.
fn lineColumn(view str text, int at) : (int, int) {
    let c = at.clampTo(0, text.len());
    var line = 0;
    var start = 0;
    for i in 0..c {
        if text.byteAt(i) == 10 {
            line += 1;
            start = i + 1;
        }
    }
    (line, c - start)
}

// lineOffset is the byte offset of column (bytes) on line (from 0) of
// text, clamped to the text and the line, on a code point boundary.
fn lineOffset(view str text, int line, int column) : int {
    var start = 0;
    var k = 0;
    while k < line {
        let nl = lineEnd(text, start);
        if nl >= text.len() { return text.len(); }
        start = nl + 1;
        k += 1;
    }
    let end = lineEnd(text, start);
    areaSnap(text, start + column.clampTo(0, end - start))
}

// markCovers is whether mark m (an empty one: the character at from)
// covers byte at of s.
priv fn markCovers(view str s, view TextMark m, int at) : bool {
    let to = m.to > m.from ? m.to : utf8Next(s, areaSnap(s, m.from));
    at >= m.from && at < to
}

impl State {
    fn areaKeepIndex(ref self, u32 id) : int {
        for k in 0..self.areaKeeps.len() {
            if self.areaKeeps[k].id == id { return k; }
        }
        ref self.areaKeeps.push(AreaKeep { id: id });
        self.areaKeeps.len() - 1
    }

    // areaCommand queues cmd for the code area with id.
    fn areaCommand(ref self, u32 id, AreaCommand cmd) {
        ref self.areaOrders.push(AreaOrder { id: id, cmd: cmd, frame: self.frame });
    }

    // areaMark remembers the text and caret before an edit, for areaCommit.
    fn areaMark(ref self) {
        self.areaBefore = self.edit.text;
        self.areaBeforeCaret = self.edit.caret;
        self.areaBeforeAnchor = self.edit.anchor;
    }

    // areaCommit records what changed since areaMark as a step of the code
    // area's undo history; typing goes on the step before it when it goes
    // on where that one stopped.
    fn areaCommit(ref self, bool typing) {
        let k = self.areaAt;
        if k < 0 || !self.areaUndo || self.areaBefore == self.edit.text {
            ref self.areaMark();
            return;
        }
        let a = self.areaBefore;
        let b = self.edit.text;
        let (p, ea, eb) = changedSpan(a, b);
        let ins = b.sub(p, eb);
        let ch = AreaChange {
            at: p, removed: a.sub(p, ea), inserted: ins,
            caretBefore: self.areaBeforeCaret, anchorBefore: self.areaBeforeAnchor,
            caretAfter: self.edit.caret, anchorAfter: self.edit.anchor,
            typing: typing && ea == p && !ins.contains("\n"),
        };
        ref self.areaKeeps[k].redo.clear();
        let n = self.areaKeeps[k].undo.len();
        if ch.typing && n > 0 && self.areaKeeps[k].undo[n - 1].typing
            && self.areaKeeps[k].undo[n - 1].at + self.areaKeeps[k].undo[n - 1].inserted.len() == p {
            let before = self.areaKeeps[k].undo[n - 1].inserted;
            self.areaKeeps[k].undo[n - 1].inserted = "{before}{ins}";
            self.areaKeeps[k].undo[n - 1].caretAfter = ch.caretAfter;
            self.areaKeeps[k].undo[n - 1].anchorAfter = ch.anchorAfter;
        } else {
            ref self.areaKeeps[k].undo.push(ch);
            if self.areaKeeps[k].undo.len() > AREA_HISTORY { ref self.areaKeeps[k].undo.remove(0); }
        }
        ref self.areaMark();
    }

    fn areaPop(ref self, int k, bool redo) : AreaChange? {
        if redo { return ref self.areaKeeps[k].redo.pop(); }
        ref self.areaKeeps[k].undo.pop()
    }

    // areaUndoStep undoes the code area's last step (redo: does the last
    // undone one again), putting the caret and selection back as they were.
    fn areaUndoStep(ref self, bool redo) {
        let k = self.areaAt;
        if k < 0 || !self.areaUndo || self.areaReadOnly { return; }
        ref self.areaCommit(false);
        let got = ref self.areaPop(k, redo);
        if got == null { return; }
        let t = self.edit.text;
        let now = redo ? got.removed : got.inserted;
        let put = redo ? got.inserted : got.removed;
        if got.at + now.len() > t.len() || t.sub(got.at, got.at + now.len()) != now {
            // the text changed under the history: it no longer applies
            ref self.areaKeeps[k].undo.clear();
            ref self.areaKeeps[k].redo.clear();
            return;
        }
        let text = "{t.sub(0, got.at)}{put}{t.sub(got.at + now.len(), t.len())}";
        self.edit.text = text;
        self.edit.caret = areaSnap(text, redo ? got.caretAfter : got.caretBefore);
        self.edit.anchor = areaSnap(text, redo ? got.anchorAfter : got.anchorBefore);
        // a step undone or redone takes no more typing
        var step = got;
        step.typing = false;
        if redo { ref self.areaKeeps[k].undo.push(step); } else { ref self.areaKeeps[k].redo.push(step); }
        self.edit.wantX = -1.0;
        self.edit.moved = true;
        ref self.areaMark();
    }

    // areaApply does command cmd to the code area being edited.
    fn areaApply(ref self, AreaCommand cmd) {
        let s = self.edit.text;
        let lo = min(self.edit.caret, self.edit.anchor);
        let hi = max(self.edit.caret, self.edit.anchor);
        let ro = self.areaReadOnly;
        match cmd {
            Focus => {},
            Cut => if lo != hi {
                ref self.setClipboard(s.sub(lo, hi));
                if !ro { ref self.replaceSelection(""); }
            },
            Copy => if lo != hi { ref self.setClipboard(s.sub(lo, hi)); },
            Paste => if !ro {
                let pasted = ref self.clipboardText();
                let ins = multiLine(pasted);
                if !ins.isEmpty() || lo != hi { ref self.replaceSelection(ins); }
            },
            SelectAll => {
                self.edit.anchor = 0;
                self.edit.caret = s.len();
            },
            Undo => ref self.areaUndoStep(false),
            Redo => ref self.areaUndoStep(true),
            GoTo(line, column) => {
                let at = lineOffset(s, line, column);
                self.edit.caret = at;
                self.edit.anchor = at;
            },
            Select(a, c) => {
                self.edit.anchor = areaSnap(s, a);
                self.edit.caret = areaSnap(s, c);
            },
            Replace(from, to, text) => if !ro {
                let a = areaSnap(s, from);
                self.edit.anchor = a;
                self.edit.caret = max(areaSnap(s, to), a);
                ref self.replaceSelection(multiLine(text));
            },
            Insert(text) => if !ro { ref self.replaceSelection(multiLine(text)); },
        }
        self.edit.wantX = -1.0;
        self.edit.moved = true;
        ref self.areaCommit(false);
    }

    // areaCharAt is the byte offset of the character at x (from the line's
    // start) in line [from, to) of s, or -1 past its end.
    fn areaCharAt(ref self, view str s, int from, int to, f32 x) : int {
        var f32 pen = 0.0;
        let tw = ref self.tabW();
        var i = from;
        while i < to {
            let (cp, n) = utf8Decode(s, i);
            let next = cp == 9 ? ((pen + 0.5) / tw).floor() * tw + tw : pen + (ref self.face.glyph(cp)).advance;
            if x >= pen && x < next { return i; }
            pen = next;
            i += n;
        }
        -1
    }

    // areaDrawSpans draws bytes [from, to) of s at (x, y) coloured by spans
    // sp from index si on (def where none covers), tabs as gaps; it returns
    // the index to start the next line from.
    fn areaDrawSpans(ref self, f32 x, f32 y, view str s, int from, int to, view List<TextSpan> sp, int si, Rgba8 def) : int {
        let tw = ref self.tabW();
        var f32 pen = 0.0;
        var f32 runX = 0.0;
        var run = from;
        var runC = def;
        var k = si;
        var i = from;
        while i < to {
            while k < sp.len() && sp[k].to <= i { k += 1; }
            let c = k < sp.len() && sp[k].from <= i ? sp[k].color : def;
            let (cp, n) = utf8Decode(s, i);
            if cp == 9 {
                if i > run { ref self.drawText(x + runX, y, s.sub(run, i), runC); }
                pen = ((pen + 0.5) / tw).floor() * tw + tw;
                run = i + n;
                runX = pen;
            } else {
                if i > run && c != runC {
                    ref self.drawText(x + runX, y, s.sub(run, i), runC);
                    run = i;
                    runX = pen;
                }
                if i == run { runC = c; }
                pen += (ref self.face.glyph(cp)).advance;
            }
            i += n;
        }
        if to > run { ref self.drawText(x + runX, y, s.sub(run, to), runC); }
        k
    }

    // drawSquiggle draws a wavy line from x0 to x1 along y.
    fn drawSquiggle(ref self, f32 x0, f32 x1, f32 y, Rgba8 c) {
        let sc = max(self.scale, 1.0);
        let step = 2.0 * sc;
        let amp = 1.5 * sc;
        var pts = List<vec2>();
        var x = x0;
        var up = false;
        while x < x1 {
            ref pts.push(vec2(x, up ? y - amp : y));
            x += step;
            up = !up;
        }
        ref pts.push(vec2(x1, up ? y - amp : y));
        ref self.stroke(pts, c, sc, false);
    }

    fn codeArea(ref self, view str label, ref str value, f32 height, view CodeOptions opts, bool useFn, fn(view str) : List<TextSpan> highlight) : bool {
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
        let textPart = Rect.new(f.x, f.y, f.w - bar, f.h);
        let i = ref self.behave(id, textPart);
        var changed = false;
        let ka = ref self.areaKeepIndex(id);
        self.areaAt = ka;
        self.areaUndo = opts.undo;
        self.areaReadOnly = opts.readOnly;

        // the program changed the text while it is edited: take it, the
        // caret and selection kept where they were (one undo step)
        if self.focus == id && self.edit.text != value {
            ref self.areaMark();
            let (p, ea, eb) = changedSpan(self.edit.text, value);
            self.edit.caret = areaSnap(value, shiftOffset(self.edit.caret, p, ea, eb));
            self.edit.anchor = areaSnap(value, shiftOffset(self.edit.anchor, p, ea, eb));
            self.edit.text = value;
            ref self.areaCommit(false);
        }

        let shownText = self.focus == id ? self.edit.text : value;
        let gutter = opts.lineNumbers ? (ref self.textW("{splitLines(shownText).len()}")) + 2.0 * t.padX : 0.0;
        let inner = Rect.new(f.x + gutter + t.padX, f.y + t.padY, max(f.w - gutter - 2.0 * t.padX - bar, 1.0), max(f.h - 2.0 * t.padY, 1.0));
        if i.hovered || (i.held && self.focus == id) { self.cursorWant = window.Cursor.IBeam; }
        if self.pressed[0] && self.focus == id && self.hoverable(f) { self.focusClaimed = true; }

        if ref self.takeFocusRequest(id) {
            ref self.startEdit(id, value);
            self.edit.anchor = 0;
            self.edit.moved = true;
        }
        if self.asked(id, window.AccessAction.Focus) != null && self.focus != id { ref self.startEdit(id, value); }
        let setTo = self.asked(id, window.AccessAction.SetValue);
        if setTo != null && !opts.readOnly {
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
        // the right button: the caret goes to it unless it is on the
        // selection, and the area takes the keyboard, for its menu
        let over = self.hoverable(textPart);
        if self.pressed[1] && over && self.active == 0 {
            if self.focus != id {
                ref self.startEdit(id, value);
                self.edit.caret = areaSnap(value, self.areaKeeps[ka].caret);
                self.edit.anchor = areaSnap(value, self.areaKeeps[ka].anchor);
            }
            let at = ref self.areaCaretAt(inner, scrollY);
            let lo = min(self.edit.caret, self.edit.anchor);
            let hi = max(self.edit.caret, self.edit.anchor);
            if lo == hi || at < lo || at > hi {
                self.edit.caret = at;
                self.edit.anchor = at;
            }
            self.edit.wantX = -1.0;
            self.edit.moved = true;
        }
        let contextClicked = self.released[1] && over;

        // the program's commands, which give the area the keyboard
        var orders = List<AreaCommand>();
        var rest = List<AreaOrder>();
        for o in self.areaOrders {
            if o.id == id {
                ref orders.push(o.cmd);
            } else if o.frame >= self.frame - AREA_ORDER_FRAMES {
                ref rest.push(o);
            }
        }
        self.areaOrders = rest;
        if orders.len() > 0 {
            if self.focus != id {
                ref self.startEdit(id, value);
                self.edit.caret = areaSnap(value, self.areaKeeps[ka].caret);
                self.edit.anchor = areaSnap(value, self.areaKeeps[ka].anchor);
            }
            self.focusClaimed = true;
            ref self.areaMark();
            for cmd in orders { ref self.areaApply(cmd); }
            if self.edit.text != value {
                value = self.edit.text;
                changed = true;
            }
        }

        if self.focus == id {
            self.focusSeen = true;
            self.areaPage = max(int(inner.h / lh) - 1, 1);
            // the keys the program keeps go round the area; ctrl+Space types no space
            var passed = List<InEvent>();
            var mine = List<InEvent>();
            var ctrlSpace = false;
            var typed = false;
            var shortcut = false;
            for e in self.events {
                match e {
                    Key(key, sh, ctrl, cmd) => {
                        if key == window.Key.Space && ctrl { ctrlSpace = true; }
                        if opts.passKeys.contains(key) { ref passed.push(e); } else { ref mine.push(e); }
                        if ctrl || cmd { shortcut = true; }
                    },
                    Text(x) => {
                        ref mine.push(e);
                        typed = true;
                    },
                }
            }
            if ctrlSpace {
                for j in 0..mine.len() {
                    let drop = match mine[j] {
                        Text(x) => x == " ",
                        Key(key, sh, ctrl, cmd) => false,
                    };
                    if drop {
                        ref mine.remove(j);
                        break;
                    }
                }
            }
            self.events = mine;
            ref self.areaMark();
            let done = ref self.editKeys(true);
            ref self.areaCommit(typed && !shortcut);
            for e in passed { ref self.events.push(e); }
            if self.edit.text != value {
                value = self.edit.text;
                changed = true;
            }
            self.areaKeeps[ka].caret = self.edit.caret;
            self.areaKeeps[ka].anchor = self.edit.anchor;
            if done != 0 { ref self.unfocus(); }
        }
        self.areaAt = -1;
        self.areaUndo = false;
        self.areaReadOnly = false;

        let an = ref self.accessItem(id, window.AccessRole.TextField, text, f);
        if an >= 0 {
            self.anodes[an].value = self.focus == id ? self.edit.text : value;
            self.anodes[an].caret = self.focus == id ? self.edit.caret : -1;
            self.anodes[an].focusable = true;
            self.anodes[an].multiline = true;
            self.anodes[an].actions = opts.readOnly ? [window.AccessAction.Focus] : [window.AccessAction.Focus, window.AccessAction.SetValue];
        }

        // what shows: the text, with an input method's composition at the caret
        let editing = self.focus == id;
        let pre = editing ? self.preedit : "";
        let composing = !pre.isEmpty();
        let c = editing ? self.edit.caret : areaSnap(value, self.areaKeeps[ka].caret);
        let anc = editing ? self.edit.anchor : areaSnap(value, self.areaKeeps[ka].anchor);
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
        let first = max(int(scrollY / lh), 0);
        let last = min(int((scrollY + inner.h) / lh) + 1, lines.len());
        let x0 = inner.x - sx;
        let caretX = ref self.areaX(s, lines[ck].from, caret);
        let caretR = Rect.new((x0 + caretX + 0.5).floor(), inner.y + f32(ck) * lh - scrollY, 1.0, lh);

        // the character under the resting mouse, and the marks there
        var hover = -1;
        if over && !self.down[0] && !self.down[1] && !composing {
            let k = int(((self.mouse.y - inner.y + scrollY) / lh).floor());
            if k >= 0 && k < lines.len() && inner.contains(self.mouse) {
                hover = ref self.areaCharAt(s, lines[k].from, lines[k].to, self.mouse.x - x0);
            }
        }
        var hoverMark = -1;
        if hover >= 0 {
            for j, m in opts.marks {
                if hoverMark < 0 && markCovers(s, m, hover) { hoverMark = j; }
            }
        }
        let hoverStill = hover >= 0 && self.time - self.mouseMoved >= f64(t.hoverDelay) - 0.0001;

        if self.visible(r) {
            ref self.drawFrame(f, editing ? t.frameBgActive : (i.hovered ? t.frameBgHover : t.frameBg));
            if !text.isEmpty() { ref self.drawText(f.right() + t.spacingX, r.y + t.padY, text, t.text); }
            if opts.lineNumbers {
                ref self.pushClip(Rect.new(f.x, inner.y, gutter, inner.h));
                // a mark's lines: a bar at the gutter's edge in its colour
                var marked = Map<int, Rgba8>();
                if !composing {
                    for m in opts.marks {
                        let ma = lineOf(lines, areaSnap(s, m.from));
                        let mb = lineOf(lines, areaSnap(s, max(m.to, m.from)));
                        for k in max(ma, first)..min(mb + 1, last) {
                            if !marked.has(k) { ref marked.set(k, m.color); }
                        }
                    }
                }
                for k in first..last {
                    let n = "{k + 1}";
                    let nw = ref self.textW(n);
                    let y = inner.y + f32(k) * lh - scrollY;
                    let mc = marked.get(k);
                    if mc != null { ref self.drawRect(Rect.new(f.x + t.border, y, max(2.0 * self.scale, 1.0).round(), lh), mc); }
                    ref self.drawText(f.x + gutter - t.padX - nw, y, n, k == ck && editing ? t.text : t.textDim);
                }
                ref self.popClip();
                ref self.drawRect(Rect.new(f.x + gutter, f.y, t.border, f.h), t.separator);
            }
            ref self.pushClip(inner);
            let a = min(c, anc);
            let b = max(c, anc);
            // the colours: the highlighter's, asked again when the text changes
            var List<TextSpan> spans = opts.spans;
            if useFn {
                if !self.areaKeeps[ka].hlDone || self.areaKeeps[ka].hlText != s {
                    self.areaKeeps[ka].hlSpans = highlight(s);
                    self.areaKeeps[ka].hlText = s;
                    self.areaKeeps[ka].hlDone = true;
                }
                spans = self.areaKeeps[ka].hlSpans;
            }
            // the first span that reaches the first line in view
            var si = 0;
            if first < last {
                var hi = spans.len();
                let from = lines[first].from;
                while si < hi {
                    let mid = (si + hi) / 2;
                    if spans[mid].to <= from { si = mid + 1; } else { hi = mid; }
                }
            }
            for k in first..last {
                let ln = lines[k];
                let y = inner.y + f32(k) * lh - scrollY;
                if editing && a != b && !composing && a <= ln.to && b >= ln.from {
                    let sa = max(a, ln.from);
                    let sb = min(b, ln.to);
                    let xa = ref self.areaX(s, ln.from, sa);
                    let xb = ref self.areaX(s, ln.from, sb);
                    let extra = b > ln.to ? (ref self.face.glyph(32)).advance : 0.0;
                    ref self.drawRect(Rect.new((x0 + xa).floor(), y, (xb - xa + extra).ceil(), lh), t.selection);
                }
                si = ref self.areaDrawSpans(x0, y, s, ln.from, ln.to, spans, si, t.text);
            }
            // the squiggles
            if !composing {
                let space = (ref self.face.glyph(32)).advance;
                for m in opts.marks {
                    let mf = areaSnap(s, m.from);
                    let mt = m.to > m.from ? areaSnap(s, m.to) : utf8Next(s, mf);
                    let ma = lineOf(lines, mf);
                    let mb = lineOf(lines, mt);
                    for k in max(ma, first)..min(mb + 1, last) {
                        let ln = lines[k];
                        let pa = max(mf, ln.from);
                        let pb = min(mt, ln.to);
                        if pb < pa { continue; }
                        let xa = ref self.areaX(s, ln.from, pa);
                        var xb = ref self.areaX(s, ln.from, pb);
                        if xb - xa < 3.0 { xb = xa + space; }
                        let y = inner.y + f32(k + 1) * lh - scrollY - max(self.scale, 1.0);
                        ref self.drawSquiggle(x0 + xa, x0 + xb, y, m.color);
                    }
                }
            }
            if editing {
                if composing {
                    let pl = lineOf(lines, c);
                    let xa = ref self.areaX(s, lines[pl].from, c);
                    let pe = min(c + pre.len(), lines[pl].to);
                    let xb = ref self.areaX(s, lines[pl].from, pe);
                    let py = inner.y + f32(pl) * lh - scrollY;
                    ref self.drawRect(Rect.new((x0 + xa).floor(), py + lh - 1.0, (xb - xa).ceil(), 1.0), t.text);
                }
                ref self.drawRect(caretR, t.caret);
                self.caretRect = caretR;
            }
            ref self.popClip();
        }

        // the marks' messages and the program's hover text, once the mouse
        // rests: a card under the hovered line (over it near the bottom)
        if hoverStill && (hoverMark >= 0 || !opts.hoverInfo.isEmpty()) {
            var notes = List<HoverNote>();
            for m in opts.marks {
                if markCovers(s, m, hover) { ref notes.push(HoverNote { message: m.message, color: m.color }); }
            }
            let card = ref self.hoverCard(notes, opts.hoverInfo, highlight);
            if card.h > 0.0 {
                let hl = lineOf(lines, hover);
                let hx = ref self.areaX(s, lines[hl].from, hover);
                let hy = inner.y + f32(hl) * lh - scrollY;
                ref self.beginTooltipAt(Rect.new((x0 + hx).floor(), hy, lh, lh));
                ref self.drawCard(card);
                ref self.endTooltip();
            }
        }

        let sc = ref self.scrollbar(hashStr(id, "#scroll"), f, contentH, scrollY, self.hoverable(f), 0.0);
        ref self.scrolls.set(id, ScrollState { scroll: sc, contentH: contentH });
        let cl = lineOf(lines, c);
        ref self.areaInfos.set(id, AreaInfo {
            id: id, focused: editing, caret: c, anchor: anc, line: cl, column: c - lines[cl].from, lines: lines.len(),
            rect: inner, caretRect: caretR, hover: hover, hoverStill: hoverStill, hoverMark: hoverMark,
            firstLine: first, lastLine: last,
            canUndo: self.areaKeeps[ka].undo.len() > 0, canRedo: self.areaKeeps[ka].redo.len() > 0,
            contextClicked: contextClicked,
        });
        self.lastItem = r;
        changed
    }
}
