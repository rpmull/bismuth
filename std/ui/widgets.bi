// Widgets: each one places itself, asks behave() what the mouse did,
// changes the value it was given by ref, and draws itself into the
// current layer. A label's text after "##" is not shown, only hashed into
// the id, so two buttons can both say "Delete".

// fmtFixed formats v with a fixed number of decimals, in integers, so the
// text is the same on every platform.
fn fmtFixed(f32 v, int decimals) : str {
    var m = 1;
    for k in 0..decimals { m *= 10; }
    let n = int((f64(v.abs()) * f64(m)).round());
    let sign = v < 0.0 && n != 0 ? "-" : "";
    if decimals == 0 { return "{sign}{n}"; }
    let frac = "{n % m}";
    "{sign}{n / m}.{"0".repeat(decimals - frac.len())}{frac}"
}

priv fn isWordByte(u8 b) : bool { b != 32 && b != 9 && b != 10 }

// singleLine is pasted text as a text field takes it: line breaks and tabs
// become spaces ("\r\n" one), other control characters go.
priv fn singleLine(view str s) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let (cp, n) = utf8Decode(s, i);
        if cp == 13 && i + 1 < s.len() && s.byteAt(i + 1) == 10 {
            // CR LF: one space, for the LF
        } else if cp == 10 || cp == 13 || cp == 9 {
            ref b.writeChar(' ');
        } else if cp >= 32 && cp != 127 {
            utf8Write(ref b, cp);
        }
        i += n;
    }
    ref b.take()
}

impl State {
    // ---------------------------------------------------------------- text

    fn label(ref self, view str text) { ref self.labelColored(text, self.theme.text); }

    fn labelColored(ref self, view str text, Rgba8 c, window.AccessRole role = window.AccessRole.Label) {
        let w = ref self.textW(text);
        let r = ref self.place(w, self.frameH());
        ref self.accessItem(0, role, text, r);
        if self.visible(r) { ref self.drawText(r.x, r.y + self.theme.padY, text, c); }
    }

    fn separator(ref self) {
        let r = ref self.place(0.0, 1.0);
        ref self.accessItem(0, window.AccessRole.Separator, "", r);
        ref self.drawRect(r, self.theme.separator);
    }

    fn spacing(ref self) { ref self.place(1.0, self.theme.spacingY); }

    // ---------------------------------------------------------------- buttons

    fn button(ref self, view str label) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let tw = ref self.textW(text);
        let r = ref self.place(tw + 2.0 * t.padX, self.frameH());
        let i = ref self.behave(id, r);
        let an = ref self.accessItem(id, window.AccessRole.Button, text, r);
        if an >= 0 { self.anodes[an].actions = [window.AccessAction.Press]; }
        if self.visible(r) {
            let bg = i.held && i.hovered ? t.buttonActive : (i.hovered ? t.buttonHover : t.button);
            ref self.drawFrame(r, bg, true);
            ref self.drawText(r.x + ((r.w - tw) * 0.5).floor(), r.y + t.padY, text, t.text);
        }
        i.clicked
    }

    fn checkbox(ref self, view str label, ref bool value) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let fh = self.frameH();
        let tw = text.isEmpty() ? 0.0 : (ref self.textW(text)) + t.padX;
        let r = ref self.place(fh + tw, fh);
        let i = ref self.behave(id, r);
        if i.clicked { value = !value; }
        let an = ref self.accessItem(id, window.AccessRole.CheckBox, text, r);
        if an >= 0 {
            self.anodes[an].checked = value;
            self.anodes[an].actions = [window.AccessAction.Press];
        }
        if self.visible(r) {
            let bx = Rect.new(r.x, r.y, fh, fh);
            ref self.drawFrame(bx, i.held && i.hovered ? t.frameBgActive : (i.hovered ? t.frameBgHover : t.frameBg));
            if value { ref self.fillRect(bx.shrink((fh * 0.25).floor()), t.check, t.frameRounding * 0.5); }
            if !text.isEmpty() { ref self.drawText(r.x + fh + t.padX, r.y + t.padY, text, t.text); }
        }
        i.clicked
    }

    // radioButton is one choice of several (ImGui's RadioButton): a round
    // box, filled while active; true when clicked.
    fn radioButton(ref self, view str label, bool active) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let fh = self.frameH();
        let tw = text.isEmpty() ? 0.0 : (ref self.textW(text)) + t.padX;
        let r = ref self.place(fh + tw, fh);
        let i = ref self.behave(id, r);
        let an = ref self.accessItem(id, window.AccessRole.CheckBox, text, r);
        if an >= 0 {
            self.anodes[an].checked = active;
            self.anodes[an].actions = [window.AccessAction.Press];
        }
        if self.visible(r) {
            let c = vec2(r.x + fh * 0.5, r.y + fh * 0.5);
            let radius = fh * 0.5 - 0.5;
            ref self.fillCircle(c, radius, i.held && i.hovered ? t.frameBgActive : (i.hovered ? t.frameBgHover : t.frameBg));
            if t.frameBorderSize > 0.0 { ref self.strokeCircle(c, radius, t.frameBorder, t.frameBorderSize); }
            if active { ref self.fillCircle(c, max(radius - (fh * 0.25).floor(), 1.0), t.check); }
            if !text.isEmpty() { ref self.drawText(r.x + fh + t.padX, r.y + t.padY, text, t.text); }
        }
        i.clicked
    }

    // ---------------------------------------------------------------- images

    // image places a w x h item showing texture (see drawImage), with a
    // border when its color isn't transparent.
    fn image(ref self, int texture, f32 w, f32 h, vec2 uv0, vec2 uv1, Rgba8 tint, Rgba8 border) {
        let r = ref self.place(w, h);
        ref self.accessItem(0, window.AccessRole.Image, "", r);
        if !self.visible(r) { return; }
        ref self.drawImage(texture, r, uv0, uv1, tint);
        if border.a > 0 { ref self.strokeRect(r, border, 0.0, self.theme.border); }
    }

    // imageButton is a button showing texture inside its frame.
    fn imageButton(ref self, view str label, int texture, f32 w, f32 h, vec2 uv0, vec2 uv1, Rgba8 tint) : bool {
        let id = self.id(label);
        let t = self.theme;
        let r = ref self.place(w + 2.0 * t.padY, h + 2.0 * t.padY);
        let i = ref self.behave(id, r);
        let an = ref self.accessItem(id, window.AccessRole.Button, shown(label), r);
        if an >= 0 { self.anodes[an].actions = [window.AccessAction.Press]; }
        if self.visible(r) {
            let bg = i.held && i.hovered ? t.buttonActive : (i.hovered ? t.buttonHover : t.button);
            ref self.drawFrame(r, bg, true);
            ref self.drawImage(texture, Rect.new(r.x + t.padY, r.y + t.padY, w, h), uv0, uv1, tint);
        }
        i.clicked
    }

    // ---------------------------------------------------------------- sliders

    // sliderFrame places a slider with its label to the right, and returns
    // the frame (the part that slides).
    fn sliderFrame(ref self, view str label) : Rect {
        let text = shown(label);
        let t = self.theme;
        let tw = text.isEmpty() ? 0.0 : (ref self.textW(text)) + t.spacingX;
        let fw = ref self.itemWidth(tw, 3.0 * t.grab);
        let r = ref self.place(fw + tw, self.frameH());
        if !text.isEmpty() && self.visible(r) { ref self.drawText(r.x + fw + t.spacingX, r.y + t.padY, text, t.text); }
        Rect.new(r.x, r.y, fw, r.h)
    }

    // sliderPos is where along the frame the mouse is, 0 to 1.
    fn sliderPos(view self, view Rect f) : f32 {
        let t = self.theme;
        let room = f.w - 2.0 * t.border - t.grab;
        if room <= 0.0 { return 0.0; }
        ((self.mouse.x - f.x - t.border - t.grab * 0.5) / room).clampTo(0.0, 1.0)
    }

    fn drawSlider(ref self, view Rect f, f32 pos, view str value, Interaction i) {
        if !self.visible(f) { return; }
        let t = self.theme;
        ref self.drawFrame(f, i.held ? t.frameBgActive : (i.hovered ? t.frameBgHover : t.frameBg));
        let room = f.w - 2.0 * t.border - t.grab;
        let gx = f.x + t.border + (room * pos.clampTo(0.0, 1.0)).floor();
        ref self.fillRect(Rect.new(gx, f.y + 2.0, t.grab, f.h - 4.0), i.held ? t.grabActive : t.grabColor, t.grabRounding);
        let tw = ref self.textW(value);
        ref self.drawTextIn(f, f.x + ((f.w - tw) * 0.5).floor(), f.y + t.padY, value, t.text);
    }

    fn sliderInt(ref self, view str label, ref int value, int lo, int hi) : bool {
        let id = self.id(label);
        let f = ref self.sliderFrame(label);
        let i = ref self.behave(id, f);
        var changed = false;
        if (i.held || i.clicked) && hi > lo {
            let v = lo + int((f64(self.sliderPos(f)) * f64(hi - lo)).round());
            if v != value {
                value = v;
                changed = true;
            }
        }
        let asked = self.sliderAsked(id, f64(value), 1.0);
        if asked != null && hi > lo {
            let v = int(asked.round()).clampTo(lo, hi);
            if v != value {
                value = v;
                changed = true;
            }
        }
        ref self.accessSlider(id, label, f, "{value}", f64(value), f64(lo), f64(hi), 1.0);
        let pos = hi > lo ? f32(f64(value.clampTo(lo, hi) - lo) / f64(hi - lo)) : 0.0;
        ref self.drawSlider(f, pos, "{value}", i);
        changed
    }

    // sliderFloat keeps the value to the decimals it shows.
    fn sliderFloat(ref self, view str label, ref f32 value, f32 lo, f32 hi, int decimals = 2) : bool {
        let id = self.id(label);
        let f = ref self.sliderFrame(label);
        let i = ref self.behave(id, f);
        var changed = false;
        if (i.held || i.clicked) && hi > lo {
            var f64 m = 1.0;
            for k in 0..decimals { m *= 10.0; }
            let raw = f64(lo) + f64(self.sliderPos(f)) * f64(hi - lo);
            let v = f32((raw * m).round() / m);
            if v != value {
                value = v;
                changed = true;
            }
        }
        var f64 step = 1.0;
        for k in 0..decimals { step /= 10.0; }
        let asked = self.sliderAsked(id, f64(value), step);
        if asked != null && hi > lo {
            let v = f32((asked.clampTo(f64(lo), f64(hi)) / step).round() * step);
            if v != value {
                value = v;
                changed = true;
            }
        }
        ref self.accessSlider(id, label, f, fmtFixed(value, decimals), f64(value), f64(lo), f64(hi), step);
        let pos = hi > lo ? (value - lo) / (hi - lo) : 0.0;
        ref self.drawSlider(f, pos, fmtFixed(value, decimals), i);
        changed
    }

    // sliderAsked is the value a screen reader asked slider id for this
    // frame (SetValue, or a step up or down from now), or null.
    fn sliderAsked(view self, u32 id, f64 now, f64 step) : f64? {
        let set = self.asked(id, window.AccessAction.SetValue);
        if set != null {
            match set.value.trim().parseFloat() {
                Ok(v) => { return f64(v); },
                Err(e) => {},
            }
        }
        if self.asked(id, window.AccessAction.Increment) != null { return now + step; }
        if self.asked(id, window.AccessAction.Decrement) != null { return now - step; }
        null
    }

    fn accessSlider(ref self, u32 id, view str label, Rect f, str shownValue, f64 v, f64 lo, f64 hi, f64 step) {
        let an = ref self.accessItem(id, window.AccessRole.Slider, shown(label), f);
        if an < 0 { return; }
        self.anodes[an].value = shownValue;
        self.anodes[an].range = window.AccessRange { value: v, min: lo, max: hi, step: step };
        self.anodes[an].actions = [window.AccessAction.SetValue, window.AccessAction.Increment, window.AccessAction.Decrement];
    }

    fn progressBar(ref self, f32 fraction, view str overlay = "") {
        let t = self.theme;
        let r = ref self.place(0.0, self.frameH());
        let f = fraction.clampTo(0.0, 1.0);
        let an = ref self.accessItem(0, window.AccessRole.ProgressBar, overlay, r);
        if an >= 0 {
            self.anodes[an].value = "{int((f * 100.0).round())}%";
            self.anodes[an].range = window.AccessRange { value: f64(f), min: 0.0, max: 1.0 };
        }
        if !self.visible(r) { return; }
        ref self.drawFrame(r, t.frameBg);
        let done = Rect.new(r.x, r.y, (r.w * f).floor(), r.h);
        if t.frameRounding < 0.5 {
            ref self.drawRect(done, t.grabColor);
        } else if done.w > 0.0 {
            // the frame's rounded shape, cut off where the bar ends
            ref self.pushClip(done);
            ref self.fillRect(r, t.grabColor, t.frameRounding);
            ref self.popClip();
        }
        let text = overlay.isEmpty() ? "{int((f * 100.0).round())}%" : overlay;
        let tw = ref self.textW(text);
        ref self.drawText(r.x + ((r.w - tw) * 0.5).floor(), r.y + t.padY, text, t.text);
    }

    // ---------------------------------------------------------------- text fields

    fn textField(ref self, view str label, ref str value) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let tw = text.isEmpty() ? 0.0 : (ref self.textW(text)) + t.spacingX;
        let fw = ref self.itemWidth(tw, 4.0 * t.padX);
        let r = ref self.place(fw + tw, self.frameH());
        let f = Rect.new(r.x, r.y, fw, r.h);
        ref self.editField(id, text, r, f, ref value, true)
    }

    // editField is a text field's behaviour and drawing: f is the field,
    // r the field and its label text to the right (text may be empty);
    // access adds its accessibility node. Number fields edit through it.
    fn editField(ref self, u32 id, view str text, Rect r, Rect f, ref str value, bool access) : bool {
        let t = self.theme;
        let i = ref self.behave(id, f);
        var changed = false;
        if i.hovered || (i.held && self.focus == id) { self.cursorWant = window.Cursor.IBeam; }

        if ref self.takeFocusRequest(id) {
            // setKeyboardFocusHere or focusItem: take focus with everything selected
            ref self.startEdit(id, value);
            self.edit.anchor = 0;
        } else if self.tabPending && self.focus == 0 {
            // Tab from the field before: take focus with everything selected
            self.tabPending = false;
            ref self.startEdit(id, value);
            self.edit.anchor = 0;
        }
        // a screen reader's: focus it, or set its text
        if self.asked(id, window.AccessAction.Focus) != null && self.focus != id { ref self.startEdit(id, value); }
        let setTo = self.asked(id, window.AccessAction.SetValue);
        if setTo != null {
            let v = singleLine(setTo.value);
            if v != value {
                value = v;
                changed = true;
            }
            if self.focus == id {
                self.edit.text = v;
                self.edit.caret = v.len();
                self.edit.anchor = v.len();
            }
        }
        if i.pressed {
            self.focusClaimed = true;
            if self.focus != id { ref self.startEdit(id, value); }
            let at = ref self.caretAt(f);
            self.edit.caret = at;
            if !self.shift { self.edit.anchor = at; }
        } else if i.held && self.focus == id {
            self.edit.caret = ref self.caretAt(f);
        }
        if self.focus == id {
            self.focusSeen = true;
            let before = self.edit.text;
            let done = ref self.editKeys(false);
            if self.edit.text != before {
                value = self.edit.text;
                changed = true;
            }
            if done == 2 {
                // Escape: back to the text from before editing
                if value != self.edit.original {
                    value = self.edit.original;
                    changed = true;
                }
            }
            if done != 0 { ref self.unfocus(); }
        }
        let an = access ? ref self.accessItem(id, window.AccessRole.TextField, text, f) : -1;
        if an >= 0 {
            self.anodes[an].value = self.focus == id ? self.edit.text : value;
            self.anodes[an].caret = self.focus == id ? self.edit.caret : -1;
            self.anodes[an].focusable = true;
            self.anodes[an].actions = [window.AccessAction.Focus, window.AccessAction.SetValue];
        }

        if self.visible(r) {
            let editing = self.focus == id;
            ref self.drawFrame(f, editing ? t.frameBgActive : (i.hovered ? t.frameBgHover : t.frameBg));
            if !text.isEmpty() { ref self.drawText(f.right() + t.spacingX, r.y + t.padY, text, t.text); }
            let inner = Rect.new(f.x + t.padX, f.y, f.w - 2.0 * t.padX, f.h);
            if editing {
                ref self.pushClip(inner);
                // an input method's composition shows at the caret,
                // underlined, with its own caret, until it is committed
                let c = self.edit.caret;
                let pre = self.preedit;
                let composing = !pre.isEmpty();
                let s = composing ? "{self.edit.text.sub(0, c)}{pre}{self.edit.text.sub(c, self.edit.text.len())}" : self.edit.text;
                let caret = composing ? c + self.preeditCaret.clampTo(0, pre.len()) : c;
                ref self.scrollToCaret(inner.w, s, caret);
                let x = inner.x - self.edit.scrollX;
                let a = min(c, self.edit.anchor);
                let b = max(c, self.edit.anchor);
                if a != b && !composing {
                    let xa = ref self.face.measure(s.sub(0, a));
                    let xb = ref self.face.measure(s.sub(0, b));
                    ref self.drawRect(Rect.new((x + xa).floor(), f.y + t.padY, (xb - xa).ceil(), self.lineH()), t.selection);
                }
                ref self.drawText(x, f.y + t.padY, s, t.text);
                if composing {
                    let xa = ref self.face.measure(s.sub(0, c));
                    let xb = ref self.face.measure(s.sub(0, c + pre.len()));
                    ref self.drawRect(Rect.new((x + xa).floor(), f.y + t.padY + self.lineH() - 1.0, (xb - xa).ceil(), 1.0), t.text);
                }
                let xc = ref self.face.measure(s.sub(0, caret));
                let cr = Rect.new((x + xc + 0.5).floor(), f.y + t.padY, 1.0, self.lineH());
                ref self.drawRect(cr, t.caret);
                self.caretRect = cr;
                ref self.popClip();
            } else {
                ref self.drawTextIn(inner, inner.x, f.y + t.padY, value, t.text);
            }
        }
        changed
    }

    fn startEdit(ref self, u32 id, view str value) {
        self.focus = id;
        self.focusClaimed = true;
        self.edit = EditState { id: id, text: value, original: value, caret: value.len(), anchor: value.len(), scrollX: 0.0 };
        self.preedit = "";
    }

    // caretAt is the code point boundary nearest the mouse in field f.
    fn caretAt(ref self, view Rect f) : int {
        let s = self.edit.text;
        let x = self.mouse.x - (f.x + self.theme.padX - self.edit.scrollX);
        var f32 pen = 0.0;
        var i = 0;
        while i < s.len() {
            let (cp, n) = utf8Decode(s, i);
            let g = ref self.face.glyph(cp);
            if x < pen + g.advance * 0.5 { return i; }
            pen += g.advance;
            i += n;
        }
        s.len()
    }

    // scrollToCaret keeps the caret (a byte offset in s, the text shown)
    // inside the field.
    fn scrollToCaret(ref self, f32 innerW, view str s, int caret) {
        let xc = ref self.face.measure(s.sub(0, caret));
        let total = ref self.face.measure(s);
        var sx = self.edit.scrollX;
        if xc - sx > innerW - 1.0 { sx = (xc - innerW + 1.0).ceil(); }
        if xc < sx { sx = xc.floor(); }
        sx = min(sx, max((total - innerW + 1.0).ceil(), 0.0));
        self.edit.scrollX = max(sx, 0.0);
    }

    fn hasSelection(view self) : bool { self.edit.caret != self.edit.anchor }

    // replaceSelection puts s in place of the selected text (or at the caret).
    fn replaceSelection(ref self, view str s) {
        let t = self.edit.text;
        let a = min(self.edit.caret, self.edit.anchor);
        let b = max(self.edit.caret, self.edit.anchor);
        self.edit.text = "{t.sub(0, a)}{s}{t.sub(b, t.len())}";
        self.edit.caret = a + s.len();
        self.edit.anchor = self.edit.caret;
    }

    fn wordLeft(view self, int at) : int {
        let s = self.edit.text;
        var i = at;
        while i > 0 && !isWordByte(s.byteAt(i - 1)) { i -= 1; }
        while i > 0 && isWordByte(s.byteAt(i - 1)) { i = utf8Prev(s, i); }
        i
    }

    fn wordRight(view self, int at) : int {
        let s = self.edit.text;
        var i = at;
        while i < s.len() && isWordByte(s.byteAt(i)) { i = utf8Next(s, i); }
        while i < s.len() && !isWordByte(s.byteAt(i)) { i += 1; }
        i
    }

    // editKeys applies this frame's keys and text to the field being
    // edited, in the order they came. It returns 1 when Enter or Tab ends
    // the editing, 2 for Escape, 0 to go on.
    // multi is a text area's: Enter and Tab type, Up, Down, PageUp and
    // PageDown move by lines, Home and End go to the line's ends (with
    // ctrl, the text's), pastes keep their lines, and Escape ends editing
    // keeping the text (1).
    fn editKeys(ref self, bool multi) : int {
        var k = 0;
        while k < self.events.len() {
            let e = self.events[k];
            k += 1;
            match e {
                Text(s) => {
                    // a read-only code area takes no typing
                    if self.areaReadOnly { continue; }
                    // printable text only: control characters arrive as keys
                    self.edit.wantX = -1.0;
                    self.edit.moved = true;
                    var b = StrBuf.new();
                    var i = 0;
                    while i < s.len() {
                        let (cp, n) = utf8Decode(s, i);
                        if cp >= 32 && cp != 127 { utf8Write(ref b, cp); }
                        i += n;
                    }
                    let ins = ref b.take();
                    if !ins.isEmpty() { ref self.replaceSelection(ins); }
                },
                Key(key, shift, ctrl, cmd) => {
                    // keys pressed while an input method composes are its own
                    if !self.preedit.isEmpty() { continue; }
                    let s = self.edit.text;
                    // the clipboard and select-all: Ctrl, or Command on macOS
                    let short = ctrl || cmd;
                    let c = self.edit.caret;
                    let sel = self.hasSelection();
                    let lo = min(c, self.edit.anchor);
                    let hi = max(c, self.edit.anchor);
                    let anchorBefore = self.edit.anchor;
                    var move = -1;
                    var vertical = false;
                    // a code area's undo: ctrl+Z, and ctrl+Y or ctrl+shift+Z
                    if self.areaUndo && short && (key == window.Key.Z || key == window.Key.Y) {
                        ref self.areaUndoStep(key == window.Key.Y || shift);
                        continue;
                    }
                    match key {
                        Left => { move = sel && !shift ? lo : (ctrl ? self.wordLeft(c) : utf8Prev(s, c)); },
                        Right => { move = sel && !shift ? hi : (ctrl ? self.wordRight(c) : utf8Next(s, c)); },
                        Home => { move = multi && !ctrl ? lineStart(s, c) : 0; },
                        End => { move = multi && !ctrl ? lineEnd(s, c) : s.len(); },
                        Up => if multi {
                            move = ref self.areaMove(c, -1);
                            vertical = true;
                        },
                        Down => if multi {
                            move = ref self.areaMove(c, 1);
                            vertical = true;
                        },
                        PageUp => if multi {
                            move = ref self.areaMove(c, -max(self.areaPage, 1));
                            vertical = true;
                        },
                        PageDown => if multi {
                            move = ref self.areaMove(c, max(self.areaPage, 1));
                            vertical = true;
                        },
                        Backspace => {
                            if sel {
                                ref self.replaceSelection("");
                            } else if c > 0 {
                                self.edit.anchor = ctrl ? self.wordLeft(c) : utf8Prev(s, c);
                                ref self.replaceSelection("");
                            }
                        },
                        Delete => {
                            if sel {
                                ref self.replaceSelection("");
                            } else if c < s.len() {
                                self.edit.anchor = ctrl ? self.wordRight(c) : utf8Next(s, c);
                                ref self.replaceSelection("");
                            }
                        },
                        A => {
                            if short {
                                self.edit.anchor = 0;
                                self.edit.caret = s.len();
                            }
                        },
                        C => if short && sel { ref self.setClipboard(s.sub(lo, hi)); },
                        X => {
                            if short && sel {
                                ref self.setClipboard(s.sub(lo, hi));
                                ref self.replaceSelection("");
                            }
                        },
                        V => {
                            if short {
                                let pasted = ref self.clipboardText();
                                let ins = multi ? multiLine(pasted) : singleLine(pasted);
                                if !ins.isEmpty() || sel { ref self.replaceSelection(ins); }
                            }
                        },
                        Enter => {
                            if !multi {
                                ref self.dropEvents(k);
                                return 1;
                            }
                            ref self.replaceSelection("\n");
                        },
                        KpEnter => {
                            if !multi {
                                ref self.dropEvents(k);
                                return 1;
                            }
                            ref self.replaceSelection("\n");
                        },
                        Escape => {
                            // what came after is not this field's
                            ref self.dropEvents(k);
                            return multi ? 1 : 2;
                        },
                        Tab => if multi {
                            ref self.replaceSelection("\t");
                        } else {
                            self.tabPending = true;
                            // the rest of the frame's input goes to the next field
                            ref self.dropEvents(k);
                            return 1;
                        },
                        _ => {},
                    }
                    // a read-only code area keeps its text (a cut copies)
                    if self.areaReadOnly && self.edit.text != s {
                        self.edit.text = s;
                        self.edit.caret = c;
                        self.edit.anchor = anchorBefore;
                    }
                    if move >= 0 {
                        self.edit.caret = move;
                        if !shift { self.edit.anchor = move; }
                    }
                    if !vertical { self.edit.wantX = -1.0; }
                    self.edit.moved = true;
                },
            }
        }
        ref self.events.clear();
        0
    }

    // dropEvents removes the first n queued events.
    fn dropEvents(ref self, int n) {
        var rest = List<InEvent>();
        for k in n..self.events.len() { ref rest.push(self.events[k]); }
        self.events = rest;
    }

    // ---------------------------------------------------------------- trees and headers

    fn isOpen(view self, u32 id, bool defaultOpen) : bool { self.open.get(id) ?? defaultOpen }

    // collapsingHeader is a full-width bar that opens and closes the
    // section under it; it returns whether it is open.
    fn collapsingHeader(ref self, view str label, bool defaultOpen = false) : bool {
        let id = self.id(label);
        let t = self.theme;
        let r = ref self.place(0.0, self.frameH());
        let i = ref self.behave(id, r);
        var open = self.isOpen(id, defaultOpen);
        if i.clicked || self.askedToggle(id, open) {
            open = !open;
            ref self.open.set(id, open);
        }
        ref self.accessExpander(id, window.AccessRole.Button, shown(label), r, open);
        if self.visible(r) {
            ref self.drawFrame(r, i.held && i.hovered ? t.headerActive : (i.hovered ? t.headerHover : t.header), true);
            ref self.drawArrow(r.x + t.padX, r.y + t.padY, open, t.text);
            ref self.drawText(r.x + t.padX + self.lineH(), r.y + t.padY, shown(label), t.text);
        }
        open
    }

    // treeNode is a line with an arrow that opens the indented items
    // under it. When it returns true, end them with treePop.
    fn treeNode(ref self, view str label, bool defaultOpen = false) : bool {
        let id = self.id(label);
        let t = self.theme;
        let r = ref self.place(0.0, self.frameH());
        let i = ref self.behave(id, r);
        var open = self.isOpen(id, defaultOpen);
        if i.clicked || self.askedToggle(id, open) {
            open = !open;
            ref self.open.set(id, open);
        }
        let an = ref self.accessExpander(id, window.AccessRole.TreeItem, shown(label), r, open);
        if self.visible(r) {
            if i.hovered { ref self.fillRect(r, i.held ? t.headerActive : t.headerHover, t.frameRounding); }
            ref self.drawArrow(r.x + t.padX, r.y + t.padY, open, t.text);
            ref self.drawText(r.x + t.padX + self.lineH(), r.y + t.padY, shown(label), t.text);
        }
        if open {
            ref self.ids.push(id);
            let n = self.regions.len() - 1;
            self.regions[n].indent += t.indent;
            ref self.accessOpen(an);
        }
        open
    }

    // askedToggle is whether a screen reader asked item id to open while
    // closed or close while open.
    fn askedToggle(view self, u32 id, bool open) : bool {
        open ? self.asked(id, window.AccessAction.Collapse) != null : self.asked(id, window.AccessAction.Expand) != null
    }

    fn accessExpander(ref self, u32 id, window.AccessRole role, view str name, Rect r, bool open) : int {
        let an = ref self.accessItem(id, role, name, r);
        if an >= 0 {
            self.anodes[an].expanded = open;
            self.anodes[an].actions = [window.AccessAction.Press, open ? window.AccessAction.Collapse : window.AccessAction.Expand];
        }
        an
    }

    fn treePop(ref self) {
        let n = self.regions.len() - 1;
        if self.regions[n].indent < self.theme.indent { panic("ui: treePop without an open treeNode"); }
        self.regions[n].indent -= self.theme.indent;
        ref self.popId();
        ref self.accessClose();
    }

    // ---------------------------------------------------------------- columns and tables

    // columns lays the next items out in n equal columns, filling each row
    // left to right, until endColumns.
    fn columns(ref self, int n) { ref self.beginCells(n, false, 0.0, 0.0); }

    fn endColumns(ref self) {
        let r = ref self.endCells();
        if r.table { panic("ui: endColumns closing a table: use endTable"); }
    }

    // beginTable starts a table with a header row: the next items fill its
    // cells row by row, on alternating backgrounds, until endTable.
    fn beginTable(ref self, view str label, view List<str> headers) {
        let id = self.id(label);
        ref self.ids.push(id);
        let t = self.theme;
        ref self.beginCells(headers.len(), true, t.padX, 2.0);
        let r = self.region();
        let an = ref self.accessItem(id, window.AccessRole.Table, shown(label), Rect.new(r.left + r.indent, r.rowY, r.colW * f32(r.cols), 0.0));
        ref self.accessOpen(an);
        ref self.drawRect(Rect.new(r.left + r.indent, r.rowY, r.colW * f32(r.cols), self.frameH() + 2.0 * r.cellY), t.tableHeaderBg);
        for h in headers { ref self.labelColored(h, t.text, window.AccessRole.ColumnHeader); }
    }

    fn endTable(ref self) {
        // a beginTableWith table (table.bi), unless columns are open in its cell
        if self.region().cols == 0 && self.curTable() >= 0 {
            ref self.endTableWith();
            return;
        }
        let r = ref self.endCells();
        if !r.table { panic("ui: endTable closing columns: use endColumns"); }
        let t = self.theme;
        let x = r.left + r.indent;
        let w = r.colW * f32(r.cols);
        let h = r.rowY - r.tableTop;
        for c in 1..r.cols {
            ref self.drawRect(Rect.new(x + f32(c) * r.colW, r.tableTop, t.border, h), t.tableBorder);
        }
        ref self.drawBorder(Rect.new(x, r.tableTop, w, h), t.tableBorder, t.border);
        // the table's node gets its height now that the rows are done
        let k = self.aopen[self.aopen.len() - 1];
        if self.anodes[k].role == window.AccessRole.Table { self.anodes[k].height = h; }
        ref self.accessClose();
        ref self.popId();
    }

    // stripe shades every other table row: called as a row's first cell is placed.
    fn stripe(ref self, view Region r) {
        if r.table && r.col == 0 && r.row > 0 && r.row % 2 == 0 {
            let h = self.frameH() + 2.0 * r.cellY;
            ref self.drawRect(Rect.new(r.left + r.indent, r.rowY, r.colW * f32(r.cols), h), self.theme.tableRowAlt);
        }
    }
}
