// Reading the screen: its state, cells, and text with and without the
// scrollback.

impl Screen {
    // size is (rows, columns).
    fn size(view self) : (int, int) { (self.nrows, self.ncols) }
    fn rows(view self) : int { self.nrows }
    fn cols(view self) : int { self.ncols }

    // cursorPosition is (row, column), 0-based from the top left of the
    // screen. After a character went into the last column the cursor
    // stays there until the next one wraps (see wrapPending).
    fn cursorPosition(view self) : (int, int) { (self.cy, self.cx) }
    fn wrapPending(view self) : bool { self.pending }

    // reportedCursor is the position DSR 6 reports: 1-based, rows from the
    // top margin in origin mode.
    fn reportedCursor(view self) : (int, int) {
        let y = self.has(M_ORIGIN) ? self.cy - self.top : self.cy;
        (y + 1, self.cx + 1)
    }

    fn hideCursor(view self) : bool { self.has(M_HIDE_CURSOR) }
    fn alternateScreen(view self) : bool { self.alt }
    fn applicationCursor(view self) : bool { self.has(M_APP_CURSOR) }
    fn applicationKeypad(view self) : bool { self.has(M_APP_KEYPAD) }
    fn bracketedPaste(view self) : bool { self.has(M_BRACKETED_PASTE) }
    fn focusReporting(view self) : bool { self.has(M_FOCUS) }
    fn insertMode(view self) : bool { self.has(M_INSERT) }
    fn originMode(view self) : bool { self.has(M_ORIGIN) }
    fn autowrap(view self) : bool { self.has(M_AUTOWRAP) }
    fn newlineMode(view self) : bool { self.has(M_LNM) }
    fn reverseVideo(view self) : bool { self.has(M_REVERSE) }
    // cursorStyle is the last DECSCUSR (CSI n SP q) shape, 0 for the default.
    fn cursorStyle(view self) : int { self.cursorStyle }

    fn mouseMode(view self) : MouseMode {
        match self.mouse {
            1 => MouseMode.Press,
            2 => MouseMode.PressRelease,
            3 => MouseMode.ButtonMotion,
            4 => MouseMode.AnyMotion,
            _ => MouseMode.None,
        }
    }

    fn mouseEncoding(view self) : MouseEncoding {
        match self.mouseEnc {
            1 => MouseEncoding.Utf8,
            2 => MouseEncoding.Sgr,
            3 => MouseEncoding.Urxvt,
            _ => MouseEncoding.Default,
        }
    }

    // scrollRegion is the (top, bottom) rows of the scroll region, inclusive.
    fn scrollRegion(view self) : (int, int) { (self.top, self.bottom) }

    // title and iconName are what OSC 2 and OSC 1 set (OSC 0 sets both).
    fn title(view self) : str { self.title }
    fn iconName(view self) : str { self.icon }

    // audibleBells and visualBells count BEL and ESC g so far.
    fn audibleBells(view self) : int { self.bells }
    fn visualBells(view self) : int { self.vbells }

    // pen is the style characters are written with now.
    fn pen(view self) : Style { styleOf(self.pen.fg, self.pen.bg, self.pen.flags) }

    fn penRaw(view self) : Pen { self.pen }
    fn setPenRaw(ref self, Pen p) { self.pen = p; }

    // tabStops are the columns with a tab stop.
    fn tabStops(view self) : List<int> {
        var r = List<int>();
        for i in 0..self.ncols { if self.tabs[i] != 0 { ref r.push(i); } }
        r
    }

    // cell is the cell at row, col of the visible screen, or null outside it.
    fn cell(view self, int row, int col) : Cell? unsafe {
        if row < 0 || row >= self.nrows || col < 0 || col >= self.ncols { return null; }
        boxCell(self.lines[row].p, col)
    }

    // rowText is the text of a row, without trailing spaces.
    fn rowText(view self, int row) : str unsafe {
        if row < 0 || row >= self.nrows { return ""; }
        var b = StrBuf.new();
        boxText(ref b, self.lines[row].p, self.ncols, true);
        ref b.take()
    }

    // rowWrapped reports whether a row's text goes on in the next row:
    // it was broken there by autowrap.
    fn rowWrapped(view self, int row) : bool unsafe {
        if row < 0 || row >= self.nrows { return false; }
        self.lines[row].p[0].wrapped
    }

    // contents is the visible text: rows without trailing spaces, joined
    // with newlines except where a row wraps into the next, and no
    // trailing empty lines.
    fn contents(view self) : str unsafe {
        var b = StrBuf.new();
        for y in 0..self.nrows { linesText(ref b, self.lines[y].p, self.ncols, y + 1 < self.nrows); }
        trimNewlines(ref b);
        ref b.take()
    }

    // contentsBetween is the visible text from row r0, column c0 to row
    // r1, column c1 (exclusive), as contents writes it: for copying a
    // selection.
    fn contentsBetween(view self, int r0, int c0, int r1, int c1) : str unsafe {
        var b = StrBuf.new();
        let top = r0 < 0 ? 0 : r0;
        let last = r1 >= self.nrows ? self.nrows - 1 : r1;
        var y = top;
        while y <= last {
            let p = self.lines[y].p;
            let from = y == r0 ? (c0 < 0 ? 0 : c0) : 0;
            let to = y == r1 ? (c1 > self.ncols ? self.ncols : c1) : self.ncols;
            let joined = p[0].wrapped && y < last;
            if to > from {
                var row = StrBuf.new();
                boxText(ref row, p, to, !joined);
                // drop the columns before from (cells, not bytes)
                ref b.write(dropColumns(p, row.str(), from, to));
            }
            if y < last && !joined { ref b.writeByte(10); }
            y += 1;
        }
        ref b.take()
    }

    // ------------------------------------------------------------ scrollback

    // scrollbackLen is the number of rows in the scrollback; row 0 is the oldest.
    fn scrollbackLen(view self) : int { self.sb.len() }
    fn scrollbackLimit(view self) : int { self.sb.limit() }

    // setScrollbackLimit keeps at most n rows of scrollback from now on,
    // dropping the oldest if there are more.
    fn setScrollbackLimit(ref self, int n) unsafe { ref self.sb.setLimit(n); }

    fn clearScrollback(ref self) unsafe { ref self.sb.clear(); }

    // scrollbackText is scrollback row i's text, without trailing spaces.
    fn scrollbackText(view self, int i) : str unsafe {
        if i < 0 || i >= self.sb.len() { return ""; }
        let p = self.sb.at(i);
        var b = StrBuf.new();
        boxText(ref b, p, p[0].width, true);
        ref b.take()
    }

    fn scrollbackCell(view self, int i, int col) : Cell? unsafe {
        if i < 0 || i >= self.sb.len() || col < 0 { return null; }
        let p = self.sb.at(i);
        if col >= p[0].width { return null; }
        boxCell(p, col)
    }

    fn scrollbackWrapped(view self, int i) : bool unsafe {
        if i < 0 || i >= self.sb.len() { return false; }
        self.sb.at(i)[0].wrapped
    }

    // contentsWithScrollback is the scrollback's text followed by the
    // visible screen's, as contents writes them.
    fn contentsWithScrollback(view self) : str unsafe {
        var b = StrBuf.new();
        for i in 0..self.sb.len() {
            let p = self.sb.at(i);
            linesText(ref b, p, p[0].width, true);
        }
        for y in 0..self.nrows { linesText(ref b, self.lines[y].p, self.ncols, y + 1 < self.nrows); }
        trimNewlines(ref b);
        ref b.take()
    }
}

// boxCell is cell col of a row as a Cell.
fn boxCell(*LineBox p, int col) : Cell unsafe {
    let c = cellsOf(p)[col];
    var b = StrBuf.new();
    if c.ch != 0 {
        ref b.writeChar(char(c.ch));
        if (c.flags & u16(F_EXT)) != 0 { ref b.write(p[0].ext[int(c.ext)]); }
    }
    Cell {
        text: ref b.take(),
        style: styleOf(c.fg, c.bg, c.flags),
        wide: (c.flags & u16(F_WIDE)) != 0,
        wideContinuation: (c.flags & u16(F_WIDE_CONT)) != 0,
    }
}

// boxText writes the text of a row's first width cells: empty cells as
// spaces, the right halves of wide characters as nothing; trim drops
// trailing spaces.
fn boxText(ref StrBuf b, *LineBox p, int width, bool trim) unsafe {
    let c = cellsOf(p);
    let w = p[0].width < width ? p[0].width : width;
    let start = b.len();
    for x in 0..w {
        let ch = c[x].ch;
        if ch == 0 {
            if (c[x].flags & u16(F_WIDE_CONT)) == 0 { ref b.writeByte(32); }
        } else if ch < 0x80 {
            ref b.writeByte(u8(ch));
        } else {
            ref b.writeChar(char(ch));
        }
        if (c[x].flags & u16(F_EXT)) != 0 { ref b.write(p[0].ext[int(c[x].ext)]); }
    }
    if trim {
        var n = b.len();
        while n > start && b.byteAt(n - 1) == 32 { n -= 1; }
        ref b.truncate(n);
    }
}

// dropColumns cuts the text of a row's first `to` cells (as boxText wrote
// it) down to the cells from column `from` on.
fn dropColumns(*LineBox p, str text, int from, int to) : str unsafe {
    if from == 0 { return text; }
    var b = StrBuf.new();
    boxText(ref b, p, from, false);
    let skip = b.len();
    if skip >= text.len() { return ""; }
    text.sub(skip, text.len())
}

// linesText writes a row as part of a run of rows: a wrapped row is
// written in full and runs on into the next; others are trimmed and end
// with a newline. last is false for the final row, which never runs on.
fn linesText(ref StrBuf b, *LineBox p, int width, bool notLast) unsafe {
    let joined = p[0].wrapped && notLast;
    boxText(ref b, p, width, !joined);
    if !joined { ref b.writeByte(10); }
}

fn trimNewlines(ref StrBuf b) {
    var n = b.len();
    while n > 0 && b.byteAt(n - 1) == 10 { n -= 1; }
    ref b.truncate(n);
}
