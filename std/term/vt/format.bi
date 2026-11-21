// Writing the screen as escape sequences: everything needed to redraw it
// on a fresh terminal (contentsFormatted, stateFormatted), and the
// changes since an earlier copy of it (contentsDiff, stateDiff), for
// sending a terminal's state to clients.

// Out writes output for a client terminal and tracks what that terminal
// is doing: where its cursor is and its pen.
struct Out {
    StrBuf b = StrBuf.new();
    int x = 0;              // the client's cursor; x < 0 when unknown
    int y = 0;
    bool pending = false;   // it wrote the last column: its next character wraps
    bool soft = false;      // ... and the wrap continues a wrapped row being drawn
    Pen pen = Pen { };
    int ncols = 80;
    int originTop = -1;     // the top margin while the client is in origin mode
    u8 g0 = 0;              // its character sets
    u8 g1 = 0;
    int gl = 0;

    fn num(ref self, int n) { writeNum(ref self.b, n); }

    fn csi(ref self, int n, u8 fin) {
        ref self.b.write("\x1b[");
        if n != 1 { ref self.num(n); }
        ref self.b.writeByte(fin);
    }

    // charsets designates G0 and G1 and shifts, as far as the client
    // differs.
    fn charsets(ref self, u8 g0, u8 g1, int gl) {
        if g0 != self.g0 { ref self.b.write(g0 == u8(CS_GRAPHICS) ? "\x1b(0" : "\x1b(B"); }
        if g1 != self.g1 { ref self.b.write(g1 == u8(CS_GRAPHICS) ? "\x1b)0" : "\x1b)B"); }
        if gl != self.gl { ref self.b.writeByte(gl == 1 ? u8(14) : u8(15)); }
        self.g0 = g0;
        self.g1 = g1;
        self.gl = gl;
    }

    // saveCursor makes the client save s as its cursor (DECSC, or how
    // seq saves it); lines are the rows of the buffer it belongs to.
    fn saveCursor(ref self, Saved s, int top, view List<Line> lines, str seq) unsafe {
        if s.origin {
            ref self.b.write("\x1b[?6h");
            self.originTop = top;
            ref self.unknown();
        }
        if s.pending && s.x == self.ncols - 1 {
            // a pending wrap is saved too: write the last column again
            let p = lines[s.y].p;
            let c = cellsOf(p);
            var x = s.x;
            if isCont(c, x) { x -= 1; }
            ref self.moveTo(s.y, x);
            ref self.writeCell(s.y, x, p, c[x]);
        } else {
            ref self.moveTo(s.y, s.x);
        }
        ref self.setPen(s.pen);
        ref self.charsets(s.g0, s.g1, s.gl);
        ref self.b.write(seq);
        ref self.charsets(0, self.g1, 0);   // ASCII again for drawing
        if s.origin {
            ref self.b.write("\x1b[?6l");
            self.originTop = -1;
            ref self.unknown();
        }
    }

    fn unknown(ref self) {
        self.x = -1;
        self.pending = false;
        self.soft = false;
    }

    // moveTo moves the client's cursor to row y, column x.
    fn moveTo(ref self, int y, int x) {
        if !self.pending && self.x >= 0 && self.y == y {
            if self.x == x { return; }
            if x > self.x {
                ref self.csi(x - self.x, 67);
            } else if x == 0 {
                ref self.b.writeByte(13);
            } else {
                ref self.csi(self.x - x, 68);
            }
        } else {
            ref self.b.write("\x1b[");
            let row = self.originTop >= 0 ? y - self.originTop + 1 : y + 1;
            ref self.num(row < 1 ? 1 : row);
            if x > 0 {
                ref self.b.writeByte(59);
                ref self.num(x + 1);
            }
            ref self.b.writeByte(72);
        }
        self.x = x;
        self.y = y;
        self.pending = false;
        self.soft = false;
    }

    // prepare gets the cursor to y, x for writing a character there: after
    // the last cell of a wrapped row the client wraps by itself.
    fn prepare(ref self, int y, int x) {
        if self.pending && self.soft && x == 0 && y == self.y + 1 {
            self.x = 0;
            self.y = y;
            self.pending = false;
            self.soft = false;
            return;
        }
        ref self.moveTo(y, x);
    }

    fn setPen(ref self, Pen p) {
        if p == self.pen { return; }
        writeSgr(ref self.b, self.pen, p);
        self.pen = p;
    }

    // writeCell draws cell x of row p (an empty one as a space) at row y.
    fn writeCell(ref self, int y, int x, *LineBox p, RawCell c) unsafe {
        ref self.prepare(y, x);
        if c.ch == 0 {
            ref self.setPen(Pen { bg: c.bg });
            ref self.b.writeByte(32);
        } else {
            ref self.setPen(Pen { fg: c.fg, bg: c.bg, flags: c.flags & u16(F_STYLE) });
            if c.ch < 0x80 {
                ref self.b.writeByte(u8(c.ch));
            } else {
                ref self.b.writeChar(char(c.ch));
            }
            if (c.flags & u16(F_EXT)) != 0 { ref self.b.write(p[0].ext[int(c.ext)]); }
        }
        let adv = (c.flags & u16(F_WIDE)) != 0 ? 2 : 1;
        self.x += adv;
        if self.x >= self.ncols {
            self.x = self.ncols - 1;
            self.pending = true;
            self.soft = false;
        }
    }

    // erase empties n cells at row y, column x with background bg (ECH),
    // leaving the cursor there.
    fn erase(ref self, int y, int x, int n, u32 bg) {
        ref self.moveTo(y, x);
        ref self.setPen(Pen { bg: bg });
        ref self.csi(n, 88);
    }
}

// writeNum writes n (>= 0) in decimal.
fn writeNum(ref StrBuf b, int n) {
    if n >= 10 { writeNum(ref b, n / 10); }
    ref b.writeByte(u8(48 + n % 10));
}

// writeSgr writes the SGR sequence that changes pen a into pen p.
fn writeSgr(ref StrBuf b, Pen a, Pen p) {
    if a == p { return; }
    if p.fg == 0 && p.bg == 0 && p.flags == 0 {
        ref b.write("\x1b[m");
        return;
    }
    var from = a;
    ref b.write("\x1b[");
    var first = true;
    var removed = int(from.flags & ~p.flags) & F_STYLE;
    if bitCount(removed) > 1 {
        // many attributes off: start over
        sgrCode(ref b, ref first, 0);
        from = Pen { };
        removed = 0;
    }
    var added = int(p.flags & ~from.flags) & F_STYLE;
    if (removed & (F_BOLD | F_DIM)) != 0 {
        sgrCode(ref b, ref first, 22);
        added = added | (int(p.flags) & (F_BOLD | F_DIM));
    }
    if (removed & F_ITALIC) != 0 { sgrCode(ref b, ref first, 23); }
    if (removed & F_UNDERLINE) != 0 { sgrCode(ref b, ref first, 24); }
    if (removed & F_BLINK) != 0 { sgrCode(ref b, ref first, 25); }
    if (removed & F_INVERSE) != 0 { sgrCode(ref b, ref first, 27); }
    if (removed & F_INVISIBLE) != 0 { sgrCode(ref b, ref first, 28); }
    if (removed & F_STRIKE) != 0 { sgrCode(ref b, ref first, 29); }
    if (added & F_BOLD) != 0 { sgrCode(ref b, ref first, 1); }
    if (added & F_DIM) != 0 { sgrCode(ref b, ref first, 2); }
    if (added & F_ITALIC) != 0 { sgrCode(ref b, ref first, 3); }
    if (added & F_UNDERLINE) != 0 { sgrCode(ref b, ref first, 4); }
    if (added & F_BLINK) != 0 { sgrCode(ref b, ref first, 5); }
    if (added & F_INVERSE) != 0 { sgrCode(ref b, ref first, 7); }
    if (added & F_INVISIBLE) != 0 { sgrCode(ref b, ref first, 8); }
    if (added & F_STRIKE) != 0 { sgrCode(ref b, ref first, 9); }
    if from.fg != p.fg { sgrColor(ref b, ref first, p.fg, 30); }
    if from.bg != p.bg { sgrColor(ref b, ref first, p.bg, 40); }
    ref b.writeByte(109);
}

fn bitCount(int v) : int {
    var n = 0;
    var x = v;
    while x != 0 {
        n += x & 1;
        x = x >> 1;
    }
    n
}

fn sgrCode(ref StrBuf b, ref bool first, int n) {
    if !first { ref b.writeByte(59); }
    first = false;
    writeNum(ref b, n);
}

// sgrColor writes a color: base 30 for the foreground, 40 for the background.
fn sgrColor(ref StrBuf b, ref bool first, u32 c, int base) {
    let k = c & u32(C_KIND);
    if k == u32(C_IDX) {
        let i = int(c & 255);
        if i < 8 {
            sgrCode(ref b, ref first, base + i);
        } else if i < 16 {
            sgrCode(ref b, ref first, base + 60 + i - 8);
        } else {
            sgrCode(ref b, ref first, base + 8);
            ref b.write(";5;");
            writeNum(ref b, i);
        }
    } else if k == u32(C_RGB) {
        sgrCode(ref b, ref first, base + 8);
        ref b.write(";2;");
        writeNum(ref b, int((c >> 16) & 255));
        ref b.writeByte(59);
        writeNum(ref b, int((c >> 8) & 255));
        ref b.writeByte(59);
        writeNum(ref b, int(c & 255));
    } else {
        sgrCode(ref b, ref first, base + 9);
    }
}

// lastNonBlank is one past the last cell of c[0..w) that shows anything:
// a character or a background color.
fn lastNonBlank(*RawCell c, int w) : int unsafe {
    var e = w;
    while e > 0 && c[e - 1].ch == 0 && c[e - 1].bg == 0 { e -= 1; }
    e
}

// isCont reports whether cell x is the right half of the wide character before it.
fn isCont(*RawCell c, int x) : bool unsafe {
    x > 0 && (c[x].flags & u16(F_WIDE_CONT)) != 0 && (c[x - 1].flags & u16(F_WIDE)) != 0
}

// drawFresh draws rows on a cleared client screen. A wrapped row is drawn
// to its last column and the next row's first character makes the client
// wrap too, so it knows the rows are one line (for selecting text).
fn drawFresh(ref Out o, view List<Line> lines, int nrows, int ncols) unsafe {
    for y in 0..nrows {
        let p = lines[y].p;
        let c = cellsOf(p);
        let w = p[0].width < ncols ? p[0].width : ncols;
        let wrapped = p[0].wrapped && y + 1 < nrows && w == ncols;
        let tail = lastNonBlank(c, w);
        var end = wrapped ? w : tail;
        let cont = o.pending && o.soft && o.y == y - 1;
        if cont && end == 0 { end = 1; }
        var x = 0;
        while x < end {
            let cell = c[x];
            if isCont(c, x) {
                x += 1;
                continue;
            }
            let must = (x == 0 && cont) || (wrapped && x >= tail);
            if cell.ch == 0 && !must {
                let lim = wrapped ? tail : end;
                var r = x + 1;
                while r < lim && c[r].ch == 0 && c[r].bg == cell.bg && !isCont(c, r) { r += 1; }
                if cell.bg != 0 {
                    if r == w && !wrapped {
                        // to the end of the row: EL
                        ref o.moveTo(y, x);
                        ref o.setPen(Pen { bg: cell.bg });
                        ref o.b.write("\x1b[K");
                    } else {
                        ref o.erase(y, x, r - x, cell.bg);
                    }
                }
                x = r;
                continue;
            }
            ref o.writeCell(y, x, p, cell);
            x += (cell.flags & u16(F_WIDE)) != 0 ? 2 : 1;
        }
        o.soft = wrapped && o.pending && o.y == y;
    }
}

// sameAt reports whether column x shows the same in the old row a and the new row p.
fn sameAt(*LineBox a, *LineBox p, int x) : bool unsafe {
    let c = cellsOf(p)[x];
    if x >= a[0].width { return c.ch == 0 && c.bg == 0 && c.flags == 0; }
    sameCell(a, cellsOf(a)[x], p, c)
}

// drawDiff redraws what differs between the client's rows (old) and lines.
fn drawDiff(ref Out o, view List<Line> old, view List<Line> lines, int nrows, int ncols) unsafe {
    for y in 0..nrows {
        let a = old[y].p;
        let p = lines[y].p;
        if sameCells(a, p) { continue; }
        let c = cellsOf(p);
        let tail = lastNonBlank(c, ncols);
        var x = 0;
        while x < ncols {
            let cell = c[x];
            let wide = (cell.flags & u16(F_WIDE)) != 0 && x + 1 < ncols;
            if sameAt(a, p, x) && (!wide || sameAt(a, p, x + 1)) {
                x += wide ? 2 : 1;
                continue;
            }
            if isCont(c, x) {
                // only the right half changed: draw the whole character
                ref o.writeCell(y, x - 1, p, c[x - 1]);
                x += 1;
                continue;
            }
            if cell.ch == 0 {
                if x >= tail {
                    ref o.moveTo(y, x);
                    ref o.setPen(Pen { });
                    ref o.b.write("\x1b[K");
                    break;
                }
                var r = x + 1;
                while r < ncols && c[r].ch == 0 && c[r].bg == cell.bg && !isCont(c, r) { r += 1; }
                ref o.erase(y, x, r - x, cell.bg);
                x = r;
                continue;
            }
            ref o.writeCell(y, x, p, cell);
            x += wide ? 2 : 1;
        }
    }
}

fn tabsEqual(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    for i in 0..a.len() { if a[i] != b[i] { return false; } }
    true
}

impl Screen {
    priv fn out(view self) : Out { Out { ncols: self.ncols } }

    // placeCursor puts the client's cursor where this screen's is,
    // pending wrap included: that takes writing the last column again.
    priv fn placeCursor(view self, ref Out o) unsafe {
        if self.pending {
            if o.pending && o.y == self.cy && o.x == self.ncols - 1 {
                o.soft = false;
                return;
            }
            let p = self.lines[self.cy].p;
            let c = cellsOf(p);
            var x = self.ncols - 1;
            if isCont(c, x) { x -= 1; }
            ref o.moveTo(self.cy, x);
            ref o.writeCell(self.cy, x, p, c[x]);
            o.soft = false;
            return;
        }
        ref o.moveTo(self.cy, self.cx);
    }

    // contentsFormatted is what redraws the visible screen on a fresh
    // terminal: cursor visibility, the cells, the cursor, the pen (as the
    // vt100 crate's contents_formatted). stateFormatted adds the modes.
    fn contentsFormatted(view self) : str unsafe {
        var o = self.out();
        ref o.b.write(self.has(M_HIDE_CURSOR) ? "\x1b[?25l" : "\x1b[?25h");
        ref o.b.write("\x1b[m\x1b[H\x1b[J");
        drawFresh(ref o, self.lines, self.nrows, self.ncols);
        self.placeCursor(ref o);
        ref o.setPen(self.pen);
        ref o.b.take()
    }

    // contentsDiff is what turns a terminal showing prev (as
    // contentsFormatted drew it) into one showing this screen: the cells
    // that changed, the cursor and the pen. Screens of different sizes
    // give contentsFormatted.
    fn contentsDiff(view self, view Screen prev) : str unsafe {
        if prev.nrows != self.nrows || prev.ncols != self.ncols { return self.contentsFormatted(); }
        var o = self.out();
        if self.has(M_HIDE_CURSOR) != prev.has(M_HIDE_CURSOR) {
            ref o.b.write(self.has(M_HIDE_CURSOR) ? "\x1b[?25l" : "\x1b[?25h");
        }
        self.diffBody(ref o, prev, false);
        ref o.b.take()
    }

    // diffBody writes the cell and cursor changes from prev, with the
    // drawing modes (origin, insert, character sets) off while drawing;
    // all also brings the rest of the state across.
    priv fn diffBody(view self, ref Out o, view Screen prev, bool all) : bool unsafe {
        o.x = prev.cx;
        o.y = prev.cy;
        o.pending = prev.pending;
        o.pen = prev.pen;
        o.g0 = prev.g0;
        o.g1 = prev.g1;
        o.gl = prev.gl;
        if prev.has(M_ORIGIN) { o.originTop = prev.top; }
        var dirty = false;
        for y in 0..self.nrows {
            if !sameCells(prev.lines[y].p, self.lines[y].p) {
                dirty = true;
                break;
            }
        }
        // what the client is to be left with: this screen's modes, or for
        // contentsDiff the ones it had
        let wantOrigin = all ? self.has(M_ORIGIN) : prev.has(M_ORIGIN);
        let wantInsert = all ? self.has(M_INSERT) : prev.has(M_INSERT);
        let g0 = all ? self.g0 : prev.g0;
        let g1 = all ? self.g1 : prev.g1;
        let gl = all ? self.gl : prev.gl;
        let moved = self.cx != prev.cx || self.cy != prev.cy || self.pending != prev.pending;
        let marks = all && (self.top != prev.top || self.bottom != prev.bottom || !tabsEqual(self.tabs, prev.tabs) || self.saved != prev.saved);
        if !dirty && !moved && !marks && wantOrigin == prev.has(M_ORIGIN) {
            ref o.setPen(self.pen);
            if wantInsert != prev.has(M_INSERT) { ref o.b.write(wantInsert ? "\x1b[4h" : "\x1b[4l"); }
            ref o.charsets(g0, g1, gl);
            return false;
        }
        // the modes that change drawing off while drawing, and autowrap on
        // (so the client's pending wrap after the last column is what Out
        // expects)
        if prev.has(M_INSERT) { ref o.b.write("\x1b[4l"); }
        if prev.has(M_ORIGIN) {
            ref o.b.write("\x1b[?6l");
            o.originTop = -1;
            ref o.unknown();
        }
        if !prev.has(M_AUTOWRAP) { ref o.b.write("\x1b[?7h"); }
        ref o.charsets(0, o.g1, 0);
        if dirty { drawDiff(ref o, prev.lines, self.lines, self.nrows, self.ncols); }
        if all {
            if self.top != prev.top || self.bottom != prev.bottom { self.writeRegion(ref o); }
            if !tabsEqual(self.tabs, prev.tabs) { self.writeTabs(ref o, true); }
            if self.saved != prev.saved { self.writeSaved(ref o); }
        }
        if wantOrigin {
            ref o.b.write("\x1b[?6h");
            o.originTop = all ? self.top : prev.top;
            ref o.unknown();
        }
        self.placeCursor(ref o);
        if !all && !prev.has(M_AUTOWRAP) { ref o.b.write("\x1b[?7l"); }
        if wantInsert { ref o.b.write("\x1b[4h"); }
        ref o.setPen(self.pen);
        ref o.charsets(g0, g1, gl);
        true
    }

    priv fn writeRegion(view self, ref Out o) {
        ref o.b.write("\x1b[");
        if !self.fullRegion() {
            ref o.num(self.top + 1);
            ref o.b.writeByte(59);
            ref o.num(self.bottom + 1);
        }
        ref o.b.writeByte(114);
        o.originTop = -1;
        ref o.unknown();
    }

    // writeTabs sets the tab stops: from none (clear first), or on a
    // fresh terminal (every 8 columns), changing only what differs.
    priv fn writeTabs(view self, ref Out o, bool clear) {
        if clear { ref o.b.write("\x1b[3g"); }
        for i in 0..self.ncols {
            let want = self.tabs[i] != 0;
            let have = !clear && i > 0 && i % 8 == 0;
            if want == have { continue; }
            ref o.moveTo(0, i);
            ref o.b.write(want ? "\x1bH" : "\x1b[g");
        }
    }

    priv fn writeSaved(view self, ref Out o) unsafe { ref o.saveCursor(self.saved, self.top, self.lines, "\x1b7"); }

    // writeModes sets the modes that differ from prev's (or from a fresh
    // terminal's), but origin and insert mode, which diffBody handles.
    priv fn writeModes(view self, ref Out o, int prevModes, int prevStyle) {
        let m = self.modes;
        if (m & M_LNM) != (prevModes & M_LNM) { ref o.b.write((m & M_LNM) != 0 ? "\x1b[20h" : "\x1b[20l"); }
        if (m & M_AUTOWRAP) != (prevModes & M_AUTOWRAP) { ref o.b.write((m & M_AUTOWRAP) != 0 ? "\x1b[?7h" : "\x1b[?7l"); }
        if (m & M_REVERSE) != (prevModes & M_REVERSE) { ref o.b.write((m & M_REVERSE) != 0 ? "\x1b[?5h" : "\x1b[?5l"); }
        if self.cursorStyle != prevStyle {
            ref o.b.write("\x1b[");
            ref o.num(self.cursorStyle);
            ref o.b.write(" q");
        }
    }

    // writeAll draws everything on a fresh terminal but the input modes,
    // the title and the cursor's visibility.
    priv fn writeAll(view self, ref Out o) unsafe {
        ref o.b.write("\x1b[m\x1b[H\x1b[J");
        if self.alt {
            // the primary buffer under it, and its cursor as 1049 saved it
            drawFresh(ref o, self.other, self.nrows, self.ncols);
            // (the region is set for that only: drawing needs it whole)
            let ps = self.otherSaved;
            let region = ps.origin && !self.fullRegion();
            if region { self.writeRegion(ref o); }
            ref o.saveCursor(ps, self.top, self.other, "\x1b[?1049h");
            if region {
                ref o.b.write("\x1b[r");
                ref o.unknown();
            }
            o.pending = false;
            o.soft = false;
        }
        drawFresh(ref o, self.lines, self.nrows, self.ncols);
        if !self.fullRegion() { self.writeRegion(ref o); }
        if !tabsEqual(self.tabs, defaultTabs(self.ncols)) { self.writeTabs(ref o, false); }
        if self.saved.valid { self.writeSaved(ref o); }
        if self.has(M_ORIGIN) {
            ref o.b.write("\x1b[?6h");
            o.originTop = self.top;
            ref o.unknown();
        }
        self.placeCursor(ref o);
        if self.has(M_INSERT) { ref o.b.write("\x1b[4h"); }
        self.writeModes(ref o, M_AUTOWRAP, 0);
        ref o.setPen(self.pen);
        ref o.charsets(self.g0, self.g1, self.gl);
    }

    // stateFormatted is what brings a fresh terminal to this screen's whole
    // state: the alternate screen (with the primary one under it), the
    // cells, scroll region, tab stops, saved cursor, modes, cursor, pen,
    // character sets, input modes and title.
    fn stateFormatted(view self) : str unsafe {
        var o = self.out();
        ref o.b.write("\x1b[?25l");
        self.writeAll(ref o);
        ref o.b.write(self.inputModeFormatted());
        ref o.b.write(self.titleFormatted());
        if !self.has(M_HIDE_CURSOR) { ref o.b.write("\x1b[?25h"); }
        ref o.b.take()
    }

    // stateDiff is what turns a terminal in prev's state (as
    // stateFormatted or an earlier stateDiff left it) into this screen's.
    // A change of size or of buffer redraws everything.
    fn stateDiff(view self, view Screen prev) : str unsafe {
        var o = self.out();
        if prev.nrows != self.nrows || prev.ncols != self.ncols || prev.alt != self.alt || (self.alt && !self.sameOther(prev)) {
            if prev.alt { ref o.b.write("\x1b[?1049l"); }
            // back to a fresh terminal's modes, region, pen and character sets
            ref o.b.write("\x1b[?25l\x1b[m\x1b[r\x1b[?6l\x1b[4l\x1b[20l\x1b[?7h\x1b[?5l\x1b(B\x1b)B\x0f");
            if !tabsEqual(prev.tabs, defaultTabs(prev.ncols)) {
                ref o.b.write("\x1b[3g");
                var i = 8;
                while i < self.ncols {
                    ref o.b.write("\x1b[1;");
                    ref o.num(i + 1);
                    ref o.b.write("H\x1bH");
                    i += 8;
                }
            }
            self.writeAll(ref o);
            ref o.b.write(self.inputModeDiff(prev));
            ref o.b.write(self.titleDiff(prev));
            ref o.b.write(self.bellsDiff(prev));
            if !self.has(M_HIDE_CURSOR) { ref o.b.write("\x1b[?25h"); }
            return ref o.b.take();
        }
        let drew = self.diffBody(ref o, prev, true);
        self.writeModes(ref o, drew ? prev.modes | M_AUTOWRAP : prev.modes, prev.cursorStyle);
        ref o.b.write(self.inputModeDiff(prev));
        ref o.b.write(self.titleDiff(prev));
        ref o.b.write(self.bellsDiff(prev));
        if self.has(M_HIDE_CURSOR) != prev.has(M_HIDE_CURSOR) {
            ref o.b.write(self.has(M_HIDE_CURSOR) ? "\x1b[?25l" : "\x1b[?25h");
        }
        ref o.b.take()
    }

    // sameOther reports whether the buffer under the alternate screen is
    // unchanged since prev (it changes only by switching back and forth).
    priv fn sameOther(view self, view Screen prev) : bool unsafe {
        if self.otherSaved != prev.otherSaved { return false; }
        for y in 0..self.nrows {
            if !sameCells(prev.other[y].p, self.other[y].p) { return false; }
        }
        true
    }

    // inputModeFormatted sets the modes that change what the terminal
    // sends: keypad and cursor keys, bracketed paste, focus and mouse
    // reporting.
    fn inputModeFormatted(view self) : str { self.inputModes(0, 0, 0) }

    // inputModeDiff changes those modes from prev's to this screen's.
    fn inputModeDiff(view self, view Screen prev) : str { self.inputModes(prev.modes, prev.mouse, prev.mouseEnc) }

    priv fn inputModes(view self, int pm, int pmouse, int penc) : str {
        var b = StrBuf.new();
        let m = self.modes;
        if (m & M_APP_KEYPAD) != (pm & M_APP_KEYPAD) { ref b.write((m & M_APP_KEYPAD) != 0 ? "\x1b=" : "\x1b>"); }
        if (m & M_APP_CURSOR) != (pm & M_APP_CURSOR) { ref b.write((m & M_APP_CURSOR) != 0 ? "\x1b[?1h" : "\x1b[?1l"); }
        if (m & M_BRACKETED_PASTE) != (pm & M_BRACKETED_PASTE) { ref b.write((m & M_BRACKETED_PASTE) != 0 ? "\x1b[?2004h" : "\x1b[?2004l"); }
        if (m & M_FOCUS) != (pm & M_FOCUS) { ref b.write((m & M_FOCUS) != 0 ? "\x1b[?1004h" : "\x1b[?1004l"); }
        if self.mouse != pmouse {
            if pmouse != MOUSE_NONE { ref b.write("\x1b[?{mouseModeNumber(pmouse)}l"); }
            if self.mouse != MOUSE_NONE { ref b.write("\x1b[?{mouseModeNumber(self.mouse)}h"); }
        }
        if self.mouseEnc != penc {
            if penc != ENC_DEFAULT { ref b.write("\x1b[?{mouseEncNumber(penc)}l"); }
            if self.mouseEnc != ENC_DEFAULT { ref b.write("\x1b[?{mouseEncNumber(self.mouseEnc)}h"); }
        }
        ref b.take()
    }

    // titleFormatted sets the window title and icon name, when set.
    fn titleFormatted(view self) : str {
        if self.title.len() == 0 && self.icon.len() == 0 { return ""; }
        if self.title == self.icon { return "\x1b]0;{self.title}\x07"; }
        var b = StrBuf.new();
        if self.icon.len() > 0 { ref b.write("\x1b]1;{self.icon}\x07"); }
        if self.title.len() > 0 { ref b.write("\x1b]2;{self.title}\x07"); }
        ref b.take()
    }

    fn titleDiff(view self, view Screen prev) : str {
        var b = StrBuf.new();
        if self.icon != prev.icon { ref b.write("\x1b]1;{self.icon}\x07"); }
        if self.title != prev.title { ref b.write("\x1b]2;{self.title}\x07"); }
        ref b.take()
    }

    // attributesFormatted sets the pen: the SGR sequence from the default.
    fn attributesFormatted(view self) : str {
        var b = StrBuf.new();
        writeSgr(ref b, Pen { }, self.pen);
        ref b.take()
    }

    // bellsDiff rings the bells that rang since prev: BEL, ESC g.
    fn bellsDiff(view self, view Screen prev) : str {
        var b = StrBuf.new();
        if self.bells != prev.bells { ref b.writeByte(7); }
        if self.vbells != prev.vbells { ref b.write("\x1bg"); }
        ref b.take()
    }
}

fn mouseModeNumber(int m) : int {
    match m {
        1 => 9,
        2 => 1000,
        3 => 1002,
        _ => 1003,
    }
}

fn mouseEncNumber(int e) : int {
    match e {
        1 => 1005,
        2 => 1006,
        _ => 1015,
    }
}
