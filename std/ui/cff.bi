// CFF outlines, the glyphs of .otf fonts (Adobe Technical Notes 5176 and
// 5177): the CFF table's indexes and dictionaries, and the Type 2 programs
// that draw each glyph with lines and cubic curves. Hints are skipped.
// Damaged data draws a wrong or empty glyph; it never stops the program.
//
// Not read: CFF2 (variable fonts), the arithmetic operators and accents made
// by endchar, which no font tool writes any more.

// CffIndex is one INDEX of the table: count pieces of data, one after another.
struct CffIndex {
    int count = 0;
    int offSize = 1;
    int offsets = 0;     // where the count + 1 offsets start
    int data = 0;        // what an offset counts from
    int end = 0;         // the first byte after it
}

// CffFont is what glyphs are drawn from.
struct CffFont {
    CffIndex glyphs;
    CffIndex globals;                                // subroutines of all glyphs
    List<CffIndex> locals = List<CffIndex>();       // and of each font dictionary's
    int select = 0;                                  // FDSelect, 0 when there is one dictionary
}

const CFF_DEPTH = 10;          // subroutine calls inside each other
const CFF_STACK = 513;
const CFF_STEPS = 200000;      // operators and numbers one glyph may take

impl Font {
    priv fn cffIndex(view self, int at) : CffIndex {
        let n = self.u16At(at);
        if n == 0 { return CffIndex { end: at + 2 }; }
        let size = self.u8At(at + 2);
        var ix = CffIndex { count: n, offSize: size, offsets: at + 3, data: at + 2 + (n + 1) * size };
        if size < 1 || size > 4 || ix.data >= self.data.len() { return CffIndex { end: at + 2 }; }
        ix.end = self.cffItem(ix, n).0;
        ix
    }

    // cffItem is where an INDEX's piece i starts and ends.
    priv fn cffItem(view self, view CffIndex ix, int i) : (int, int) {
        if i < 0 || i > ix.count { return (0, 0); }
        (ix.data + self.cffOffset(ix, i), ix.data + self.cffOffset(ix, min(i + 1, ix.count)))
    }

    priv fn cffOffset(view self, view CffIndex ix, int i) : int {
        var v = 0;
        for k in 0..ix.offSize { v = (v << 8) | self.u8At(ix.offsets + i * ix.offSize + k); }
        v
    }

    // cffDict is the whole-number operands of one operator (12 x as 1200 + x)
    // in a dictionary, null when it is not there. Reals count as 0.
    priv fn cffDict(view self, int start, int end, int want) : List<int>? {
        var args = List<int>();
        var p = start;
        while p < min(end, self.data.len()) {
            let b = self.u8At(p);
            p += 1;
            if b <= 21 {
                var op = b;
                if b == 12 {
                    op = 1200 + self.u8At(p);
                    p += 1;
                }
                if op == want { return args; }
                ref args.clear();
            } else if b == 28 {
                ref args.push(self.i16At(p));
                p += 2;
            } else if b == 29 {
                let v = self.u32At(p);
                ref args.push(v >= 0x80000000 ? v - 0x100000000 : v);
                p += 4;
            } else if b == 30 {
                while p < end && self.u8At(p) & 15 != 15 && self.u8At(p) >> 4 != 15 { p += 1; }
                p += 1;
                ref args.push(0);
            } else if b >= 32 && b <= 246 {
                ref args.push(b - 139);
            } else if b >= 247 && b <= 250 {
                ref args.push((b - 247) * 256 + self.u8At(p) + 108);
                p += 1;
            } else if b >= 251 && b <= 254 {
                ref args.push(-(b - 251) * 256 - self.u8At(p) - 108);
                p += 1;
            }
        }
        null
    }

    // cffLocals is the subroutines of the Private dictionary that a font
    // dictionary names.
    priv fn cffLocals(view self, int table, int start, int end) : CffIndex {
        let priv_ = self.cffDict(start, end, 18);
        if priv_ == null || priv_.len() < 2 { return CffIndex {}; }
        let at = table + priv_[1];
        let subrs = self.cffDict(at, at + priv_[0], 19);
        if subrs == null || subrs.isEmpty() || subrs[0] <= 0 { return CffIndex {}; }
        self.cffIndex(at + subrs[0])
    }

    // cffParse reads the CFF table at an offset, null when it has no glyphs.
    priv fn cffParse(view self, int table) : CffFont? {
        let names = self.cffIndex(table + self.u8At(table + 2));
        let tops = self.cffIndex(names.end);
        let strings = self.cffIndex(tops.end);
        let (start, end) = self.cffItem(tops, 0);
        let chars = self.cffDict(start, end, 17);
        if tops.count == 0 || chars == null || chars.isEmpty() { return null; }
        var f = CffFont { glyphs: self.cffIndex(table + chars[0]), globals: self.cffIndex(strings.end) };
        if f.glyphs.count == 0 { return null; }
        let dicts = self.cffDict(start, end, 1236);
        let select = self.cffDict(start, end, 1237);
        if dicts == null || dicts.isEmpty() || select == null || select.isEmpty() {
            ref f.locals.push(self.cffLocals(table, start, end));
            return f;
        }
        f.select = table + select[0];
        let ix = self.cffIndex(table + dicts[0]);
        for i in 0..min(ix.count, 256) {
            let (a, b) = self.cffItem(ix, i);
            ref f.locals.push(self.cffLocals(table, a, b));
        }
        f
    }

    // cffDictOf is the font dictionary a glyph belongs to.
    priv fn cffDictOf(view self, view CffFont f, int glyph) : int {
        if f.select == 0 { return 0; }
        let format = self.u8At(f.select);
        if format == 0 { return self.u8At(f.select + 1 + glyph); }
        if format != 3 { return 0; }
        // ranges, by their first glyph: the last one at or before this glyph
        var lo = 0;
        var hi = self.u16At(f.select + 1);
        while hi - lo > 1 {
            let mid = (lo + hi) / 2;
            if self.u16At(f.select + 3 + mid * 3) <= glyph { lo = mid; } else { hi = mid; }
        }
        self.u8At(f.select + 3 + lo * 3 + 2)
    }

    priv fn cffOutline(view self, view CffFont f, int glyph) : List<Vtx> {
        var pen = CffPen {};
        if glyph < 0 || glyph >= f.glyphs.count { return List<Vtx>(); }
        let dict = self.cffDictOf(f, glyph);
        let (start, end) = self.cffItem(f.glyphs, glyph);
        let _ = self.cffRun(ref pen, f, dict < f.locals.len() ? f.locals[dict] : CffIndex {}, start, end, 0);
        ref pen.close();
        pen.out
    }

    // cffRun does one program; false when the glyph has ended.
    priv fn cffRun(view self, ref CffPen pen, view CffFont f, CffIndex locals, int start, int end, int depth) : bool {
        var p = start;
        let stop = min(end, self.data.len());
        while p < stop {
            pen.steps += 1;
            if pen.steps > CFF_STEPS { return false; }
            let b = self.u8At(p);
            p += 1;
            if b >= 32 || b == 28 {
                var f32 v = 0.0;
                if b == 28 {
                    v = f32(self.i16At(p));
                    p += 2;
                } else if b <= 246 {
                    v = f32(b - 139);
                } else if b <= 250 {
                    v = f32((b - 247) * 256 + self.u8At(p) + 108);
                    p += 1;
                } else if b <= 254 {
                    v = f32(-(b - 251) * 256 - self.u8At(p) - 108);
                    p += 1;
                } else {
                    v = f32(self.i16At(p)) + f32(self.u16At(p + 2)) / 65536.0;
                    p += 4;
                }
                if pen.args.len() < CFF_STACK { ref pen.args.push(v); }
                continue;
            }
            match b {
                10 | 29 => {
                    let subrs = b == 10 ? locals : f.globals;
                    let bias = subrs.count < 1240 ? 107 : (subrs.count < 33900 ? 1131 : 32768);
                    let n = int(ref pen.args.pop() ?? 0.0) + bias;
                    if n >= 0 && n < subrs.count && depth < CFF_DEPTH {
                        let (a, e) = self.cffItem(subrs, n);
                        if !self.cffRun(ref pen, f, locals, a, e, depth + 1) { return false; }
                    }
                },
                11 => { return true; },
                14 => { return false; },
                1 | 3 | 18 | 23 => ref pen.hints(),
                19 | 20 => {
                    ref pen.hints();
                    p += (pen.stems + 7) / 8;
                },
                12 => {
                    ref pen.flex(self.u8At(p));
                    p += 1;
                    ref pen.args.clear();
                },
                _ => {
                    ref pen.draw(b);
                    ref pen.args.clear();
                },
            }
        }
        true
    }
}

// CffPen is a glyph being drawn: the operands so far, the point and the outline.
struct CffPen {
    List<Vtx> out = List<Vtx>();
    List<f32> args = List<f32>();
    f32 x = 0.0;
    f32 y = 0.0;
    f32 startX = 0.0;
    f32 startY = 0.0;
    bool open = false;
    int stems = 0;
    int steps = 0;
}

impl CffPen {
    // hints counts the stems of a hint operator. The width a glyph may start
    // with makes their operands odd, and does not count.
    fn hints(ref self) {
        self.stems += self.args.len() / 2;
        ref self.args.clear();
    }

    // arg is operand i, 0 for one that is missing.
    fn arg(view self, int i) : f32 { i >= 0 && i < self.args.len() ? self.args[i] : 0.0 }

    fn close(ref self) {
        if self.open { ref self.out.push(Vtx { kind: VtxKind.Line, x: self.startX, y: self.startY }); }
        self.open = false;
    }

    fn move(ref self, f32 dx, f32 dy) {
        ref self.close();
        self.x += dx;
        self.y += dy;
    }

    // begin starts a contour where the pen is, if none is open.
    fn begin(ref self) {
        if self.open { return; }
        self.open = true;
        self.startX = self.x;
        self.startY = self.y;
        ref self.out.push(Vtx { kind: VtxKind.Move, x: self.x, y: self.y });
    }

    fn line(ref self, f32 dx, f32 dy) {
        ref self.begin();
        self.x += dx;
        self.y += dy;
        ref self.out.push(Vtx { kind: VtxKind.Line, x: self.x, y: self.y });
    }

    fn curve(ref self, f32 dx1, f32 dy1, f32 dx2, f32 dy2, f32 dx3, f32 dy3) {
        ref self.begin();
        let ax = self.x + dx1;
        let ay = self.y + dy1;
        let bx = ax + dx2;
        let by = ay + dy2;
        self.x = bx + dx3;
        self.y = by + dy3;
        ref self.out.push(Vtx { kind: VtxKind.Cubic, x: self.x, y: self.y, cx: ax, cy: ay, cx2: bx, cy2: by });
    }

    // curveAt is curve with the six operands from i on.
    fn curveAt(ref self, int i) {
        ref self.curve(self.arg(i), self.arg(i + 1), self.arg(i + 2), self.arg(i + 3), self.arg(i + 4), self.arg(i + 5));
    }

    // draw does one operator that moves the pen.
    fn draw(ref self, int op) {
        let n = self.args.len();
        var i = 0;
        match op {
            21 => ref self.move(self.arg(n - 2), self.arg(n - 1)),
            22 => ref self.move(self.arg(n - 1), 0.0),
            4 => ref self.move(0.0, self.arg(n - 1)),
            5 => {
                while i + 2 <= n {
                    ref self.line(self.arg(i), self.arg(i + 1));
                    i += 2;
                }
            },
            6 | 7 => {
                while i < n {
                    if (i % 2 == 0) == (op == 6) {
                        ref self.line(self.arg(i), 0.0);
                    } else {
                        ref self.line(0.0, self.arg(i));
                    }
                    i += 1;
                }
            },
            8 | 24 => {
                while i + 6 <= n {
                    ref self.curveAt(i);
                    i += 6;
                }
                if op == 24 && i + 2 <= n { ref self.line(self.arg(i), self.arg(i + 1)); }
            },
            25 => {
                while i + 8 <= n {
                    ref self.line(self.arg(i), self.arg(i + 1));
                    i += 2;
                }
                if i + 6 <= n { ref self.curveAt(i); }
            },
            26 | 27 => {
                // starts and ends along one axis; an odd operand first leaves it
                var f32 off = 0.0;
                if n % 4 == 1 {
                    off = self.arg(0);
                    i = 1;
                }
                while i + 4 <= n {
                    let a = self.arg(i);
                    let d = self.arg(i + 3);
                    if op == 26 {
                        ref self.curve(off, a, self.arg(i + 1), self.arg(i + 2), 0.0, d);
                    } else {
                        ref self.curve(a, off, self.arg(i + 1), self.arg(i + 2), d, 0.0);
                    }
                    off = 0.0;
                    i += 4;
                }
            },
            30 | 31 => {
                // starts along one axis and ends along the other, in turns
                var level = op == 31;
                while i + 4 <= n {
                    let a = self.arg(i);
                    let d = self.arg(i + 3);
                    let last = n - i == 5 ? self.arg(i + 4) : 0.0;
                    if level {
                        ref self.curve(a, 0.0, self.arg(i + 1), self.arg(i + 2), last, d);
                    } else {
                        ref self.curve(0.0, a, self.arg(i + 1), self.arg(i + 2), d, last);
                    }
                    level = !level;
                    i += 4;
                }
            },
            _ => {},
        }
    }

    // flex does the escaped operators that draw two flat curves as one.
    fn flex(ref self, int op) {
        let y0 = self.y;
        let x0 = self.x;
        match op {
            34 => {
                ref self.curve(self.arg(0), 0.0, self.arg(1), self.arg(2), self.arg(3), 0.0);
                ref self.curve(self.arg(4), 0.0, self.arg(5), -self.arg(2), self.arg(6), 0.0);
            },
            35 => {
                ref self.curveAt(0);
                ref self.curveAt(6);
            },
            36 => {
                ref self.curve(self.arg(0), self.arg(1), self.arg(2), self.arg(3), self.arg(4), 0.0);
                let back = y0 - (self.y + self.arg(7));
                ref self.curve(self.arg(5), 0.0, self.arg(6), self.arg(7), self.arg(8), back);
            },
            37 => {
                ref self.curveAt(0);
                let dx = self.x + self.arg(6) + self.arg(8) - x0;
                let dy = self.y + self.arg(7) + self.arg(9) - y0;
                let flat = dx.abs() > dy.abs();
                ref self.curve(self.arg(6), self.arg(7), self.arg(8), self.arg(9), flat ? self.arg(10) : -dx, flat ? -dy : self.arg(10));
            },
            _ => {},
        }
    }
}
