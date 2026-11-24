// Number fields, as Dear ImGui's DragFloat, DragInt, InputFloat and
// InputInt: a drag field changes its value as the mouse drags across it
// (speed per pixel; Shift ten times faster, Alt ten times slower), kept
// between a minimum and a maximum when they differ; Ctrl+click or a
// double click turns it into a text field to type a number into, applied
// as it is typed (Enter, Tab or a click elsewhere end, Escape puts the
// value back). The 2-, 3- and 4-part forms lay their parts side by side,
// each optionally marked with a colour (an axis's: X red, Y green, Z
// blue); partRects gives where the parts went, to draw more of your own.
// An input field is a text field holding a number, with - and + buttons
// that step it (Ctrl: the fast step).
//
// Values show through a printf-style format: "%.3f" (the default for
// floats), "%d", "%.1f deg", "%%"; a float field keeps its value rounded
// to the format's decimals.

// NumberDrag is the drag being made on a number field.
struct NumberDrag {
    u32 id = 0;
    f64 start = 0.0;        // the value the drag adds to
    f64 accum = 0.0;        // what the mouse added, unrounded
    f32 pressX = 0.0;
    bool moving = false;    // past the threshold: the mouse changes the value
}

// formatNumber writes v through a printf-style format: text around one
// %d, %i, %f, %.Nf, %e or %g (as %.Nf here, 6 decimals when not given),
// and %% for a percent sign.
fn formatNumber(f64 v, view str format) : str {
    var b = StrBuf.new();
    var i = 0;
    let n = format.len();
    var done = false;
    while i < n {
        let c = format.byteAt(i);
        if c != 37 {        // '%'
            ref b.writeByte(c);
            i += 1;
            continue;
        }
        if i + 1 < n && format.byteAt(i + 1) == 37 {
            ref b.writeChar('%');
            i += 2;
            continue;
        }
        // %[flags][width][.precision]kind
        var j = i + 1;
        var decimals = -1;
        while j < n && (format.byteAt(j) == 45 || format.byteAt(j) == 43 || format.byteAt(j) == 32 || format.byteAt(j) == 48 || format.byteAt(j) == 39) { j += 1; }
        while j < n && format.byteAt(j) >= 48 && format.byteAt(j) <= 57 { j += 1; }
        if j < n && format.byteAt(j) == 46 {
            j += 1;
            decimals = 0;
            while j < n && format.byteAt(j) >= 48 && format.byteAt(j) <= 57 {
                decimals = decimals * 10 + int(format.byteAt(j)) - 48;
                j += 1;
            }
        }
        if j >= n || done {
            ref b.write(format.sub(i, min(j + 1, n)));
            i = j + 1;
            continue;
        }
        let kind = format.byteAt(j);
        if kind == 100 || kind == 105 || kind == 117 {       // d i u
            ref b.write("{i64(v.round())}");
        } else {
            ref b.write(fmtFixed64(v, decimals < 0 ? 6 : min(decimals, 12)));
        }
        done = true;
        i = j + 1;
    }
    ref b.take()
}

// formatDecimals is how many decimals a format shows (-1: no %).
fn formatDecimals(view str format) : int {
    var i = 0;
    while i < format.len() {
        if format.byteAt(i) == 37 {
            if i + 1 < format.len() && format.byteAt(i + 1) == 37 {
                i += 2;
                continue;
            }
            var j = i + 1;
            var decimals = -1;
            while j < format.len() && !(format.byteAt(j) >= 97 && format.byteAt(j) <= 122) && format.byteAt(j) != 46 { j += 1; }
            if j < format.len() && format.byteAt(j) == 46 {
                j += 1;
                decimals = 0;
                while j < format.len() && format.byteAt(j) >= 48 && format.byteAt(j) <= 57 {
                    decimals = decimals * 10 + int(format.byteAt(j)) - 48;
                    j += 1;
                }
            }
            if j >= format.len() { return -1; }
            let kind = format.byteAt(j);
            if kind == 100 || kind == 105 || kind == 117 { return 0; }
            return decimals < 0 ? 6 : min(decimals, 12);
        }
        i += 1;
    }
    -1
}

// parseNumber reads a number typed into a field shown with format: its
// text around the number may be left in or out.
fn parseNumber(view str text, view str format) : f64? {
    var s = text.trim();
    let at = format.find("%");
    if at != null {
        let prefix = format.sub(0, at).trim();
        var k = at + 1;
        while k < format.len() && !(format.byteAt(k) >= 97 && format.byteAt(k) <= 122) { k += 1; }
        let suffix = k + 1 <= format.len() ? format.sub(min(k + 1, format.len()), format.len()).trim() : "";
        if !prefix.isEmpty() && s.startsWith(prefix) { s = s.sub(prefix.len(), s.len()).trim(); }
        if !suffix.isEmpty() && s.endsWith(suffix) { s = s.sub(0, s.len() - suffix.len()).trim(); }
    }
    if s.isEmpty() { return null; }
    match s.parseFloat() {
        Ok(v) => f64(v),
        Err(e) => null,
    }
}

// fmtFixed64 is fmtFixed for f64.
fn fmtFixed64(f64 v, int decimals) : str {
    var f64 m = 1.0;
    for k in 0..decimals { m *= 10.0; }
    if v != v || v.abs() * m > 9.0e17 { return "{v}"; }
    let n = i64((v.abs() * m).round());
    let sign = v < 0.0 && n != 0 ? "-" : "";
    if decimals == 0 { return "{sign}{n}"; }
    var mi = i64(1);
    for k in 0..decimals { mi *= 10; }
    let frac = "{n % mi}";
    "{sign}{n / mi}.{"0".repeat(decimals - frac.len())}{frac}"
}

// roundTo keeps v to the format's decimals.
fn roundTo(f64 v, int decimals) : f64 {
    if decimals < 0 { return v; }
    var f64 m = 1.0;
    for k in 0..decimals { m *= 10.0; }
    (v * m).round() / m
}

// AXIS_NAMES name the parts of a multi-part field for screen readers.
const AXIS_NAMES = ["X", "Y", "Z", "W"];

impl State {
    // numberFrame places a field of n parts (with its label to the right)
    // and returns the parts' rectangles.
    fn numberFrame(ref self, view str label, int n, f32 extra = 0.0) : List<Rect> {
        let text = shown(label);
        let t = self.theme;
        let tw = text.isEmpty() ? 0.0 : (ref self.textW(text)) + t.spacingX;
        let fw = ref self.itemWidth(tw, 3.0 * t.grab * f32(n));
        let r = ref self.place(fw + tw, self.frameH());
        if !text.isEmpty() && self.visible(r) { ref self.drawText(r.x + fw + t.spacingX, r.y + t.padY, text, t.text); }
        let inner = (t.spacingX * 0.5).floor();
        let room = fw - extra;
        let pw = ((room - inner * f32(n - 1)) / f32(n)).floor();
        var out = List<Rect>();
        var x = r.x;
        for k in 0..n {
            // the last part takes what rounding left
            let w = k == n - 1 ? r.x + room - x : pw;
            ref out.push(Rect.new(x, r.y, max(w, 1.0), r.h));
            x += pw + inner;
        }
        self.lastItem = r;
        out
    }

    // dragPart is one part of a drag field, at f: dragged, typed into,
    // drawn with its value centred and an accent bar on the left when
    // accent isn't transparent. It reports whether v changed.
    fn dragPart(ref self, u32 id, Rect f, ref f64 v, f64 speed, f64 lo, f64 hi, view str format, bool isInt, Rgba8 accent, view str name) : bool {
        let t = self.theme;
        let decimals = isInt ? 0 : formatDecimals(format);
        let clampIt = lo < hi;
        var changed = false;
        // typing into it
        if self.numInput == id && self.focus != id { self.numInput = 0; }
        // a screen reader's Focus, or Tab from the field before, types into it
        let tabbed = self.tabPending && self.focus == 0;
        let startTyping = self.asked(id, window.AccessAction.Focus) != null || tabbed;
        if tabbed { self.tabPending = false; }
        if self.numInput == id || startTyping {
            if self.numInput != id {
                self.numInput = id;
                ref self.startEdit(id, formatNumber(v, isInt ? "%d" : "%.{max(decimals, 0)}f"));
                self.edit.anchor = 0;
            }
            var text = self.edit.text;
            if ref self.editField(id, "", f, f, ref text, false) {
                let p = parseNumber(text, format);
                if p != null {
                    var nv = isInt ? p.round() : p;
                    if clampIt { nv = nv.clampTo(lo, hi); }
                    if nv != v {
                        v = nv;
                        changed = true;
                    }
                }
            }
            ref self.accessNumber(id, name, f, formatNumber(v, format), v, lo, hi, isInt ? 1.0 : speed);
            if self.focus != id { self.numInput = 0; }
            return changed;
        }
        let i = ref self.behave(id, f);
        if i.pressed && (self.ctrl || self.cmd || self.doubleClicked) {
            // Ctrl+click or a double click: type a number
            self.numInput = id;
            ref self.startEdit(id, formatNumber(v, isInt ? "%d" : "%.{max(decimals, 0)}f"));
            self.edit.anchor = 0;
            self.focusClaimed = true;
            self.focusSeen = true;
            self.active = 0;
        } else if i.pressed {
            self.numDrag = NumberDrag { id: id, start: v, accum: 0.0, pressX: self.mouse.x };
        }
        if i.held && !i.pressed && self.numDrag.id == id {
            let threshold = t.dragThreshold * 0.5;
            if !self.numDrag.moving && (self.mouse.x - self.numDrag.pressX).abs() > threshold { self.numDrag.moving = true; }
            if self.numDrag.moving {
                var f64 k = 1.0;
                if self.shift { k = 10.0; }
                if self.alt { k = 0.1; }
                self.numDrag.accum += f64(self.mouse.x - self.prevMouse.x) * speed * k;
                var nv = self.numDrag.start + self.numDrag.accum;
                nv = isInt ? nv.round() : roundTo(nv, decimals);
                if clampIt && (nv < lo || nv > hi) {
                    nv = nv.clampTo(lo, hi);
                    // pushed past an end: dragging back moves away from it at once
                    self.numDrag.start = nv - self.numDrag.accum;
                }
                if nv != v {
                    v = nv;
                    changed = true;
                }
            }
        }
        if !i.held && self.numDrag.id == id { self.numDrag = NumberDrag {}; }
        // a screen reader's SetValue, Increment, Decrement
        let step = isInt ? 1.0 : (decimals > 0 ? max(speed, 1.0 / pow10(decimals)) : speed);
        let asked = self.sliderAsked(id, v, step);
        if asked != null {
            var nv = isInt ? asked.round() : roundTo(asked, decimals);
            if clampIt { nv = nv.clampTo(lo, hi); }
            if nv != v {
                v = nv;
                changed = true;
            }
        }
        let shownText = formatNumber(v, format);
        ref self.accessNumber(id, name, f, shownText, v, lo, hi, step);
        if self.visible(f) {
            ref self.drawFrame(f, i.held ? t.frameBgActive : (i.hovered ? t.frameBgHover : t.frameBg));
            if accent.a > 0 {
                let aw = max((2.0 * self.scale).floor(), 1.0);
                ref self.fillRect(Rect.new(f.x, f.y, aw + t.frameRounding, f.h), accent, t.frameRounding, Corners.left());
            }
            let tw = ref self.textW(shownText);
            ref self.drawTextIn(f, f.x + max(((f.w - tw) * 0.5).floor(), t.padX), f.y + t.padY, shownText, t.text);
        }
        changed
    }

    fn accessNumber(ref self, u32 id, view str name, Rect f, str shownValue, f64 v, f64 lo, f64 hi, f64 step) {
        let an = ref self.accessItem(id, window.AccessRole.SpinButton, name, f);
        if an < 0 { return; }
        self.anodes[an].value = shownValue;
        if lo < hi { self.anodes[an].range = window.AccessRange { value: v, min: lo, max: hi, step: step }; }
        self.anodes[an].focusable = true;
        self.anodes[an].actions = [window.AccessAction.Focus, window.AccessAction.SetValue, window.AccessAction.Increment, window.AccessAction.Decrement];
    }

    // dragN is a drag field of vs.len() parts (1 to 4), each with id
    // label's id and its index, its own accent colour from colors (if
    // given). It reports whether any part changed.
    fn dragN(ref self, view str label, MutSlice<f64> vs, f64 speed, f64 lo, f64 hi, view str format, bool isInt, view List<Rgba8> colors) : bool {
        let n = vs.len();
        let id = self.id(label);
        let parts = ref self.numberFrame(label, n);
        let whole = self.lastItem;
        let text = shown(label);
        var changed = false;
        ref self.ids.push(id);
        for k in 0..n {
            let pid = n == 1 ? id : self.id("{k}");
            let accent = k < colors.len() ? colors[k] : rgba(0, 0, 0, 0);
            let name = n == 1 ? text : "{text} {AXIS_NAMES[min(k, 3)]}";
            var v = vs[k];
            if ref self.dragPart(pid, parts[k], ref v, speed, lo, hi, format, isInt, accent, name) {
                vs[k] = v;
                changed = true;
            }
        }
        ref self.ids.pop();
        self.parts = parts;
        self.lastItem = whole;
        self.lastId = id;
        changed
    }

    // inputNumber is a text field holding a number, with - and + buttons
    // when step isn't 0 (Ctrl: stepFast). It reports whether v changed.
    fn inputNumber(ref self, view str label, ref f64 v, f64 step, f64 stepFast, view str format, bool isInt) : bool {
        let id = self.id(label);
        let t = self.theme;
        let bw = self.frameH();
        let inner = (t.spacingX * 0.5).floor();
        let buttons = step != 0.0;
        let parts = ref self.numberFrame(label, 1, buttons ? 2.0 * (bw + inner) : 0.0);
        let whole = self.lastItem;
        let f = parts[0];
        var changed = false;
        let decimals = isInt ? 0 : formatDecimals(format);
        // the text: the value as shown while not edited, typed while it is
        var text = self.focus == id ? self.edit.text : formatNumber(v, format);
        if ref self.editField(id, "", f, f, ref text, false) {
            let p = parseNumber(text, format);
            if p != null {
                let nv = isInt ? p.round() : p;
                if nv != v {
                    v = nv;
                    changed = true;
                }
            }
        }
        let asked = self.sliderAsked(id, v, step != 0.0 ? step : 1.0);
        if asked != null && asked != v {
            v = isInt ? asked.round() : asked;
            changed = true;
        }
        ref self.accessNumber(id, shown(label), f, formatNumber(v, format), v, 0.0, 0.0, step);
        if buttons {
            ref self.ids.push(id);
            let by = f.y;
            let minus = Rect.new(f.right() + inner, by, bw, bw);
            let plus = Rect.new(minus.right() + inner, by, bw, bw);
            let fast = self.ctrl || self.cmd;
            let d = fast && stepFast != 0.0 ? stepFast : step;
            if ref self.stepButton("-", minus) {
                v = isInt ? (v - d).round() : roundTo(v - d, decimals);
                changed = true;
            }
            if ref self.stepButton("+", plus) {
                v = isInt ? (v + d).round() : roundTo(v + d, decimals);
                changed = true;
            }
            ref self.ids.pop();
            // a step while typing shows in the field
            if changed && self.focus == id {
                self.edit.text = formatNumber(v, format);
                self.edit.caret = self.edit.text.len();
                self.edit.anchor = self.edit.caret;
            }
        }
        self.lastItem = whole;
        self.lastId = id;
        changed
    }

    // stepButton is a square button with a + or - drawn in it.
    fn stepButton(ref self, view str label, Rect r) : bool {
        let id = self.id(label);
        let t = self.theme;
        let i = ref self.behave(id, r);
        let an = ref self.accessItem(id, window.AccessRole.Button, label == "+" ? "Increase" : "Decrease", r);
        if an >= 0 { self.anodes[an].actions = [window.AccessAction.Press]; }
        if self.visible(r) {
            ref self.drawFrame(r, i.held && i.hovered ? t.buttonActive : (i.hovered ? t.buttonHover : t.button), true);
            let tw = ref self.textW(label);
            ref self.drawText(r.x + ((r.w - tw) * 0.5).floor(), r.y + t.padY, label, t.text);
        }
        i.clicked
    }
}

priv fn pow10(int n) : f64 {
    var f64 m = 1.0;
    for k in 0..n { m *= 10.0; }
    m
}
