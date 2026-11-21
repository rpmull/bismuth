// Screen: the terminal's state, what the escape sequences act on.

// modes
const M_INSERT = 1;            // IRM (SM 4)
const M_LNM = 2;               // LNM (SM 20): LF, VT and FF also return the carriage
const M_ORIGIN = 4;            // DECOM (?6)
const M_AUTOWRAP = 8;          // DECAWM (?7)
const M_HIDE_CURSOR = 16;      // DECTCEM (?25) reset
const M_APP_CURSOR = 32;       // DECCKM (?1)
const M_APP_KEYPAD = 64;       // DECKPAM / DECNKM (?66)
const M_BRACKETED_PASTE = 128; // ?2004
const M_FOCUS = 256;           // ?1004
const M_REVERSE = 512;         // DECSCNM (?5)

// mouse reporting (MouseMode and MouseEncoding as ints)
const MOUSE_NONE = 0;
const MOUSE_PRESS = 1;           // ?9
const MOUSE_PRESS_RELEASE = 2;   // ?1000
const MOUSE_BUTTON_MOTION = 3;   // ?1002
const MOUSE_ANY_MOTION = 4;      // ?1003
const ENC_DEFAULT = 0;
const ENC_UTF8 = 1;              // ?1005
const ENC_SGR = 2;               // ?1006
const ENC_URXVT = 3;             // ?1015

// character sets for G0 and G1
const CS_ASCII = 0;
const CS_GRAPHICS = 1;           // DEC special graphics: line drawing

// Pen is the drawing style new characters get: colors and style flags.
struct Pen {
    u32 fg = 0;
    u32 bg = 0;
    u16 flags = 0;
}

// Saved is what DECSC saves (one per buffer, as in xterm).
struct Saved {
    int x = 0;
    int y = 0;
    bool pending = false;
    Pen pen = Pen { };
    bool origin = false;
    u8 g0 = 0;
    u8 g1 = 0;
    int gl = 0;
    bool valid = false;
}

// Screen is a terminal's screen: the grid of the active buffer (primary or
// alternate), the cursor, modes, title and the primary buffer's
// scrollback. Copying a Screen is cheap (rows are shared until written),
// which is how to keep one to diff against later.
struct Screen {
    priv int nrows;
    priv int ncols;
    priv List<Line> lines;     // the active buffer's rows
    priv List<Line> other;     // the other buffer's rows
    priv bool alt = false;
    priv Ring sb;              // the primary buffer's scrollback
    priv int cx = 0;
    priv int cy = 0;
    priv bool pending = false; // a character went into the last column: the next one wraps
    priv Saved saved = Saved { };
    priv Saved otherSaved = Saved { };
    priv int top = 0;
    priv int bottom = 0;
    priv Pen pen = Pen { };
    priv int modes = 8;
    priv int mouse = 0;
    priv int mouseEnc = 0;
    priv List<u8> tabs;
    priv str title = "";
    priv str icon = "";
    priv int bells = 0;
    priv int vbells = 0;
    priv u8 g0 = 0;
    priv u8 g1 = 0;
    priv int gl = 0;
    priv u32 lastCh = 0;
    priv int cursorStyle = 0;
}

fn blankLines(int rows, int cols) : List<Line> {
    var l = List<Line>.withCapacity(rows);
    for i in 0..rows { ref l.push(Line.new(cols, 0)); }
    l
}

fn defaultTabs(int cols) : List<u8> {
    var t = List<u8>.withCapacity(cols);
    for i in 0..cols { ref t.push(i > 0 && i % 8 == 0 ? u8(1) : u8(0)); }
    t
}

// decGraphics maps a character of the DEC special graphics set.
fn decGraphics(u32 c) : u32 {
    match c {
        0x5F => 0x20,
        0x60 => 0x25C6,
        0x61 => 0x2592,
        0x62 => 0x2409,
        0x63 => 0x240C,
        0x64 => 0x240D,
        0x65 => 0x240A,
        0x66 => 0xB0,
        0x67 => 0xB1,
        0x68 => 0x2424,
        0x69 => 0x240B,
        0x6A => 0x2518,
        0x6B => 0x2510,
        0x6C => 0x250C,
        0x6D => 0x2514,
        0x6E => 0x253C,
        0x6F => 0x23BA,
        0x70 => 0x23BB,
        0x71 => 0x2500,
        0x72 => 0x23BC,
        0x73 => 0x23BD,
        0x74 => 0x251C,
        0x75 => 0x2524,
        0x76 => 0x2534,
        0x77 => 0x252C,
        0x78 => 0x2502,
        0x79 => 0x2264,
        0x7A => 0x2265,
        0x7B => 0x3C0,
        0x7C => 0x2260,
        0x7D => 0xA3,
        0x7E => 0xB7,
        _ => c,
    }
}

impl Screen {
    // new makes a blank screen; scrollback is how many rows scrolled off
    // the top of the primary buffer are kept.
    fn new(int rows, int cols, int scrollback = 0) : Screen {
        let r = rows < 1 ? 1 : rows;
        let c = cols < 1 ? 1 : cols;
        Screen {
            nrows: r,
            ncols: c,
            lines: blankLines(r, c),
            other: blankLines(r, c),
            sb: Ring.new(scrollback),
            bottom: r - 1,
            tabs: defaultTabs(c),
        }
    }

    priv fn has(view self, int m) : bool { (self.modes & m) != 0 }

    priv fn setMode(ref self, int m, bool on) {
        if on {
            self.modes = self.modes | m;
        } else {
            self.modes = self.modes & ~m;
        }
    }

    // rowBox is row y's block, ready to be written.
    priv fn rowBox(ref self, int y) : *LineBox unsafe {
        let l = self.lines.slot(y);
        ref l[0].mutBox()
    }

    // ------------------------------------------------------------ text

    // printAscii writes the printable ASCII bytes p[i..j) (G0 as ASCII,
    // no insert mode): whole runs per row.
    unsafe fn printAscii(ref self, *u8 p, int i0, int j) {
        var i = i0;
        let fg = self.pen.fg;
        let bg = self.pen.bg;
        let fl = self.pen.flags;
        while i < j {
            if self.pending { ref self.wrapNow(); }
            let b = ref self.rowBox(self.cy);
            let cells = cellsOf(b);
            let x = self.cx;
            let room = self.ncols - x;
            var k = j - i;
            if k > room { k = room; }
            if (cells[x].flags & u16(F_WIDE_CONT)) != 0 && x > 0 { fillBlank(cells, x - 1, x, cells[x - 1].bg); }
            var t = 0;
            while t < k {
                cells[x + t] = RawCell { ch: u32(p[i + t]), fg: fg, bg: bg, flags: fl, ext: 0 };
                t += 1;
            }
            let e = x + k;
            if e < self.ncols && (cells[e].flags & u16(F_WIDE_CONT)) != 0 { fillBlank(cells, e, e + 1, cells[e].bg); }
            i += k;
            if e >= self.ncols {
                self.cx = self.ncols - 1;
                if self.has(M_AUTOWRAP) {
                    self.pending = true;
                } else if i < j {
                    i = j - 1;   // without autowrap only the last one stays, in the last column
                }
            } else {
                self.cx = e;
            }
        }
        self.lastCh = u32(p[j - 1]);
    }

    // print writes one character at the cursor.
    fn print(ref self, u32 c0) unsafe {
        var c = c0;
        if c < 0x80 {
            if c >= 0x5F && (self.gl == 0 ? self.g0 : self.g1) == u8(CS_GRAPHICS) { c = decGraphics(c); }
        } else if c < 0xA0 {
            return;   // C1 controls are not shown
        }
        let w = widthOf(c);
        if w == 0 {
            ref self.combine(c);
            return;
        }
        if self.pending { ref self.wrapNow(); }
        if w == 2 {
            if self.ncols < 2 { return; }
            if self.cx == self.ncols - 1 {
                // it doesn't fit: wrap it, or without autowrap drop it, as
                // xterm.js and tmux do
                if !self.has(M_AUTOWRAP) { return; }
                ref self.wrapNow();
            }
        }
        let b = ref self.rowBox(self.cy);
        let cells = cellsOf(b);
        let x = self.cx;
        if self.has(M_INSERT) { ref self.shiftRight(cells, x, w); }
        if (cells[x].flags & u16(F_WIDE_CONT)) != 0 && x > 0 { fillBlank(cells, x - 1, x, cells[x - 1].bg); }
        let r = x + w - 1;
        if (cells[r].flags & u16(F_WIDE)) != 0 && r + 1 < self.ncols { fillBlank(cells, r + 1, r + 2, cells[r + 1].bg); }
        let p = self.pen;
        cells[x] = RawCell { ch: c, fg: p.fg, bg: p.bg, flags: p.flags | (w == 2 ? u16(F_WIDE) : u16(0)), ext: 0 };
        if w == 2 { cells[x + 1] = RawCell { ch: 0, fg: p.fg, bg: p.bg, flags: p.flags | u16(F_WIDE_CONT), ext: 0 }; }
        self.lastCh = c;
        let e = x + w;
        if e >= self.ncols {
            self.cx = self.ncols - 1;
            if self.has(M_AUTOWRAP) { self.pending = true; }
        } else {
            self.cx = e;
        }
    }

    // wrapNow moves to the start of the next row for a pending wrap,
    // scrolling at the bottom margin, and marks the row as continued.
    priv fn wrapNow(ref self) unsafe {
        let b = ref self.rowBox(self.cy);
        b[0].wrapped = true;
        self.cx = 0;
        self.pending = false;
        ref self.index();
    }

    // combine attaches a zero-width character (a combining mark, ZWJ, a
    // variation selector) to the character before the cursor.
    priv fn combine(ref self, u32 c) unsafe {
        var y = self.cy;
        var x = self.cx - 1;
        if self.pending { x = self.cx; }
        if x < 0 {
            if y == 0 || !self.lines[y - 1].p[0].wrapped { return; }
            y -= 1;
            x = self.ncols - 1;
        }
        let b = ref self.rowBox(y);
        let cells = cellsOf(b);
        if (cells[x].flags & u16(F_WIDE_CONT)) != 0 && x > 0 { x -= 1; }
        if cells[x].ch == 0 { return; }
        var s = StrBuf.new();
        ref s.writeChar(char(c));
        if (cells[x].flags & u16(F_EXT)) != 0 {
            let i = int(cells[x].ext);
            let old = b[0].ext[i];
            if old.len() < 32 { b[0].ext[i] = old.concat(s.str()); }
            return;
        }
        if b[0].ext.len() >= 2 * b[0].width + 16 || b[0].ext.len() >= 65535 { compactExt(b); }
        if b[0].ext.len() >= 65535 { return; }
        cells[x].ext = u16(b[0].ext.len());
        cells[x].flags = cells[x].flags | u16(F_EXT);
        let mark = ref s.take();
        ref b[0].ext.push(mark);
    }

    // ------------------------------------------------------------ cursor

    // index moves down a row, scrolling the region at its bottom margin (IND).
    fn index(ref self) unsafe {
        if self.cy == self.bottom {
            ref self.scrollUp(1);
        } else if self.cy < self.nrows - 1 {
            self.cy += 1;
        }
    }

    // reverseIndex moves up a row, scrolling the region down at its top
    // margin (RI).
    fn reverseIndex(ref self) unsafe {
        self.pending = false;
        if self.cy == self.top {
            ref self.scrollDown(1);
        } else if self.cy > 0 {
            self.cy -= 1;
        }
    }

    fn lineFeed(ref self) unsafe {
        self.pending = false;
        if self.has(M_LNM) { self.cx = 0; }
        ref self.index();
    }

    fn carriageReturn(ref self) {
        self.cx = 0;
        self.pending = false;
    }

    fn backspace(ref self) {
        if self.cx > 0 { self.cx -= 1; }
        self.pending = false;
    }

    fn tab(ref self, int n) {
        if self.pending { return; }
        var k = n;
        while k > 0 && self.cx < self.ncols - 1 {
            self.cx += 1;
            while self.cx < self.ncols - 1 && self.tabs[self.cx] == 0 { self.cx += 1; }
            k -= 1;
        }
    }

    fn backTab(ref self, int n) {
        self.pending = false;
        var k = n;
        while k > 0 && self.cx > 0 {
            self.cx -= 1;
            while self.cx > 0 && self.tabs[self.cx] == 0 { self.cx -= 1; }
            k -= 1;
        }
    }

    fn setTabStop(ref self) { self.tabs[self.cx] = 1; }

    fn clearTabStops(ref self, int mode) {
        if mode == 0 {
            self.tabs[self.cx] = 0;
        } else if mode == 3 {
            for i in 0..self.ncols { self.tabs[i] = 0; }
        }
    }

    // moveTo puts the cursor at row y, column x (0-based; rows relative to
    // the top margin in origin mode), clamped to the screen or region.
    fn moveTo(ref self, int y, int x) {
        var yy = y;
        var lo = 0;
        var hi = self.nrows - 1;
        if self.has(M_ORIGIN) {
            yy += self.top;
            lo = self.top;
            hi = self.bottom;
        }
        self.cy = yy < lo ? lo : yy > hi ? hi : yy;
        self.cx = x < 0 ? 0 : x >= self.ncols ? self.ncols - 1 : x;
        self.pending = false;
    }

    fn setColumn(ref self, int x) {
        self.cx = x < 0 ? 0 : x >= self.ncols ? self.ncols - 1 : x;
        self.pending = false;
    }

    // setRow is VPA: row y in origin-mode terms, column unchanged.
    fn setRow(ref self, int y) { ref self.moveTo(y, self.cx); }

    fn up(ref self, int n) {
        let lim = self.cy >= self.top ? self.top : 0;
        let y = self.cy - n;
        self.cy = y < lim ? lim : y;
        self.pending = false;
    }

    fn down(ref self, int n) {
        let lim = self.cy <= self.bottom ? self.bottom : self.nrows - 1;
        let y = self.cy + n;
        self.cy = y > lim ? lim : y;
        self.pending = false;
    }

    fn forward(ref self, int n) { ref self.setColumn(self.cx + n); }
    fn backward(ref self, int n) { ref self.setColumn(self.cx - n); }

    // saveCursor is DECSC.
    fn saveCursor(ref self) {
        self.saved = Saved {
            x: self.cx,
            y: self.cy,
            pending: self.pending,
            pen: self.pen,
            origin: self.has(M_ORIGIN),
            g0: self.g0,
            g1: self.g1,
            gl: self.gl,
            valid: true,
        };
    }

    // restoreCursor is DECRC: home and default style when nothing was saved.
    fn restoreCursor(ref self) {
        let s = self.saved;
        self.cx = s.x >= self.ncols ? self.ncols - 1 : s.x;
        self.cy = s.y >= self.nrows ? self.nrows - 1 : s.y;
        self.pending = s.pending && self.cx == self.ncols - 1 && self.has(M_AUTOWRAP);
        self.pen = s.pen;
        ref self.setMode(M_ORIGIN, s.origin);
        if s.origin {
            // as xterm: back inside the margins
            if self.cy < self.top { self.cy = self.top; }
            if self.cy > self.bottom { self.cy = self.bottom; }
        }
        self.g0 = s.g0;
        self.g1 = s.g1;
        self.gl = s.gl;
    }

    // ------------------------------------------------------------ erasing

    // eraseCells empties cells [a, b) of row y with the pen's background,
    // and the halves of wide characters cut at either end.
    priv fn eraseCells(ref self, int y, int a, int b) unsafe {
        if b <= a { return; }
        let lb = ref self.rowBox(y);
        let c = cellsOf(lb);
        if a > 0 && (c[a].flags & u16(F_WIDE_CONT)) != 0 { fillBlank(c, a - 1, a, c[a - 1].bg); }
        if b < self.ncols && (c[b].flags & u16(F_WIDE_CONT)) != 0 { fillBlank(c, b, b + 1, c[b].bg); }
        fillBlank(c, a, b, self.pen.bg);
    }

    // blankRow empties row y, replacing a shared block rather than copying it.
    priv fn blankRow(ref self, int y) unsafe {
        let l = self.lines.slot(y);
        ref l[0].reuse(self.ncols, self.pen.bg);
    }

    // edgeX is the cursor's column for erasing and editing: one past the
    // last column while a wrap is pending (as xterm.js, tmux and the vt100
    // crate have it), so EL 0, ECH, ICH and DCH there change nothing and
    // the pending wrap survives them.
    priv fn edgeX(view self) : int { self.pending ? self.ncols : self.cx }

    // eraseDisplay is ED: 0 from the cursor, 1 to the cursor, 2 all, 3 the scrollback.
    fn eraseDisplay(ref self, int mode) unsafe {
        let x = self.edgeX();
        if mode == 0 {
            if x < self.ncols {
                ref self.eraseCells(self.cy, x, self.ncols);
                let b = ref self.rowBox(self.cy);
                b[0].wrapped = false;
            }
            for y in self.cy + 1..self.nrows { ref self.blankRow(y); }
        } else if mode == 1 {
            for y in 0..self.cy { ref self.blankRow(y); }
            ref self.eraseCells(self.cy, 0, x < self.ncols ? x + 1 : self.ncols);
        } else if mode == 2 {
            for y in 0..self.nrows { ref self.blankRow(y); }
        } else if mode == 3 {
            ref self.sb.clear();
        }
    }

    // eraseLine is EL: 0 from the cursor, 1 to the cursor, 2 the whole row.
    fn eraseLine(ref self, int mode) unsafe {
        let x = self.edgeX();
        if mode == 0 {
            if x < self.ncols {
                ref self.eraseCells(self.cy, x, self.ncols);
                let b = ref self.rowBox(self.cy);
                b[0].wrapped = false;
            }
        } else if mode == 1 {
            ref self.eraseCells(self.cy, 0, x < self.ncols ? x + 1 : self.ncols);
        } else if mode == 2 {
            ref self.blankRow(self.cy);
        }
    }

    // eraseChars is ECH.
    fn eraseChars(ref self, int n) unsafe {
        if self.pending { return; }
        let e = self.cx + n;
        ref self.eraseCells(self.cy, self.cx, e > self.ncols ? self.ncols : e);
    }

    // shiftRight opens n empty cells at x, pushing the rest of the row
    // right; cells pushed past the edge are lost.
    priv fn shiftRight(ref self, *RawCell c, int x, int n0) unsafe {
        let w = self.ncols;
        let n = n0 > w - x ? w - x : n0;
        if (c[x].flags & u16(F_WIDE_CONT)) != 0 && x > 0 {
            fillBlank(c, x - 1, x + 1, c[x].bg);
        }
        if w - x - n > 0 { mem.move(mem.offset(c, x + n), mem.offset(c, x), w - x - n); }
        fillBlank(c, x, x + n, self.pen.bg);
        if (c[w - 1].flags & u16(F_WIDE)) != 0 { fillBlank(c, w - 1, w, c[w - 1].bg); }
    }

    // insertChars is ICH.
    fn insertChars(ref self, int n) unsafe {
        if self.pending { return; }
        let b = ref self.rowBox(self.cy);
        ref self.shiftRight(cellsOf(b), self.cx, n);
    }

    // deleteChars is DCH: the rest of the row moves left over n cells.
    fn deleteChars(ref self, int n0) unsafe {
        if self.pending { return; }
        let w = self.ncols;
        let x = self.cx;
        let n = n0 > w - x ? w - x : n0;
        let b = ref self.rowBox(self.cy);
        let c = cellsOf(b);
        if (c[x].flags & u16(F_WIDE_CONT)) != 0 && x > 0 { fillBlank(c, x - 1, x, c[x - 1].bg); }
        if x + n < w && (c[x + n].flags & u16(F_WIDE_CONT)) != 0 { fillBlank(c, x + n, x + n + 1, c[x + n].bg); }
        if w - x - n > 0 { mem.move(mem.offset(c, x), mem.offset(c, x + n), w - x - n); }
        fillBlank(c, w - n, w, self.pen.bg);
    }

    // ------------------------------------------------------------ scrolling

    // fullRegion reports whether the scroll region is the whole screen.
    priv fn fullRegion(view self) : bool { self.top == 0 && self.bottom == self.nrows - 1 }

    // scrollUp moves the region's rows up n, with empty rows at its bottom.
    // Rows leaving the top of a whole-screen region of the primary buffer
    // go to the scrollback.
    fn scrollUp(ref self, int n0) unsafe {
        let span = self.bottom - self.top + 1;
        let n = n0 > span ? span : n0;
        let keep = !self.alt && self.fullRegion() && self.sb.limit() > 0;
        for k in 0..n {
            var removed = ref self.lines.remove(self.top);
            if keep {
                var blank = ref self.sb.push(mem.take(removed), self.ncols, self.pen.bg);
                ref self.lines.insert(self.bottom, mem.take(blank));
            } else {
                ref removed.reuse(self.ncols, self.pen.bg);
                ref self.lines.insert(self.bottom, mem.take(removed));
            }
        }
    }

    // scrollDown moves the region's rows down n, with empty rows at its top.
    fn scrollDown(ref self, int n0) unsafe {
        let span = self.bottom - self.top + 1;
        let n = n0 > span ? span : n0;
        for k in 0..n {
            var l = ref self.lines.remove(self.bottom);
            ref l.reuse(self.ncols, self.pen.bg);
            ref self.lines.insert(self.top, mem.take(l));
        }
    }

    // insertLines is IL: n empty rows at the cursor, inside the region.
    fn insertLines(ref self, int n0) unsafe {
        if self.cy < self.top || self.cy > self.bottom { return; }
        let span = self.bottom - self.cy + 1;
        let n = n0 > span ? span : n0;
        for k in 0..n {
            var l = ref self.lines.remove(self.bottom);
            ref l.reuse(self.ncols, self.pen.bg);
            ref self.lines.insert(self.cy, mem.take(l));
        }
        self.cx = 0;
        self.pending = false;
    }

    // deleteLines is DL: n rows at the cursor go, empty ones come in at
    // the bottom margin.
    fn deleteLines(ref self, int n0) unsafe {
        if self.cy < self.top || self.cy > self.bottom { return; }
        let span = self.bottom - self.cy + 1;
        let n = n0 > span ? span : n0;
        for k in 0..n {
            var l = ref self.lines.remove(self.cy);
            ref l.reuse(self.ncols, self.pen.bg);
            ref self.lines.insert(self.bottom, mem.take(l));
        }
        self.cx = 0;
        self.pending = false;
    }

    // setRegion is DECSTBM with 1-based rows (0 for the default); the
    // cursor goes home.
    fn setRegion(ref self, int top1, int bottom1) {
        let t = top1 == 0 ? 0 : top1 - 1;
        var b = bottom1 == 0 ? self.nrows - 1 : bottom1 - 1;
        if b >= self.nrows { b = self.nrows - 1; }
        if t >= b { return; }
        self.top = t;
        self.bottom = b;
        ref self.moveTo(0, 0);
    }

    // ------------------------------------------------------------ buffers

    priv fn enterAlt(ref self) {
        if self.alt { return; }
        swap(ref self.lines, ref self.other);
        swap(ref self.saved, ref self.otherSaved);
        self.alt = true;
    }

    priv fn leaveAlt(ref self) {
        if !self.alt { return; }
        swap(ref self.lines, ref self.other);
        swap(ref self.saved, ref self.otherSaved);
        self.alt = false;
    }

    priv fn clearAll(ref self) unsafe {
        for y in 0..self.nrows { ref self.blankRow(y); }
    }

    // setPrivateMode is DECSET (on) and DECRST for one mode number.
    fn setPrivateMode(ref self, int m, bool on) unsafe {
        match m {
            1 => ref self.setMode(M_APP_CURSOR, on),
            5 => ref self.setMode(M_REVERSE, on),
            6 => {
                ref self.setMode(M_ORIGIN, on);
                ref self.moveTo(0, 0);
            },
            7 => {
                ref self.setMode(M_AUTOWRAP, on);
                if !on { self.pending = false; }
            },
            9 => ref self.setMouse(MOUSE_PRESS, on),
            25 => ref self.setMode(M_HIDE_CURSOR, !on),
            47 => {
                if on { ref self.enterAlt(); } else { ref self.leaveAlt(); }
            },
            66 => ref self.setMode(M_APP_KEYPAD, on),
            1000 => ref self.setMouse(MOUSE_PRESS_RELEASE, on),
            1002 => ref self.setMouse(MOUSE_BUTTON_MOTION, on),
            1003 => ref self.setMouse(MOUSE_ANY_MOTION, on),
            1004 => ref self.setMode(M_FOCUS, on),
            1005 => ref self.setMouseEnc(ENC_UTF8, on),
            1006 => ref self.setMouseEnc(ENC_SGR, on),
            1015 => ref self.setMouseEnc(ENC_URXVT, on),
            1047 => {
                if on {
                    ref self.enterAlt();
                } else if self.alt {
                    ref self.clearAll();
                    ref self.leaveAlt();
                }
            },
            1048 => {
                if on { ref self.saveCursor(); } else { ref self.restoreCursor(); }
            },
            1049 => {
                // as xterm: save, switch, clear; switch back, restore
                if on {
                    ref self.saveCursor();
                    ref self.enterAlt();
                    ref self.clearAll();
                } else {
                    ref self.leaveAlt();
                    ref self.restoreCursor();
                }
            },
            2004 => ref self.setMode(M_BRACKETED_PASTE, on),
            _ => { },
        }
    }

    // setAnsiMode is SM (on) and RM for one mode number.
    fn setAnsiMode(ref self, int m, bool on) {
        if m == 4 { ref self.setMode(M_INSERT, on); }
        if m == 20 { ref self.setMode(M_LNM, on); }
    }

    // A mode is turned off only by resetting the one that is on, as xterm does.
    priv fn setMouse(ref self, int mode, bool on) {
        if on {
            self.mouse = mode;
        } else if self.mouse == mode {
            self.mouse = MOUSE_NONE;
        }
    }

    priv fn setMouseEnc(ref self, int enc, bool on) {
        if on {
            self.mouseEnc = enc;
        } else if self.mouseEnc == enc {
            self.mouseEnc = ENC_DEFAULT;
        }
    }

    fn setKeypad(ref self, bool app) { ref self.setMode(M_APP_KEYPAD, app); }

    fn designate(ref self, int g, u8 set) {
        let cs = set == 48 ? u8(CS_GRAPHICS) : u8(CS_ASCII);
        if g == 0 { self.g0 = cs; }
        if g == 1 { self.g1 = cs; }
    }

    fn shiftOut(ref self) { self.gl = 1; }
    fn shiftIn(ref self) { self.gl = 0; }

    // asciiFast reports whether printable ASCII can take printAscii.
    fn asciiFast(view self) : bool {
        (self.gl == 0 ? self.g0 : self.g1) == u8(CS_ASCII) && !self.has(M_INSERT)
    }

    fn setTitle(ref self, str t) { self.title = t; }
    fn setIconName(ref self, str t) { self.icon = t; }
    fn bell(ref self) { self.bells += 1; }
    fn visualBell(ref self) { self.vbells += 1; }
    fn setCursorStyle(ref self, int s) { self.cursorStyle = s; }

    // forgetLast ends what REP repeats: only a character printed just
    // before it (ECMA-48).
    fn forgetLast(ref self) { self.lastCh = 0; }

    // repeat is REP: the character printed just before, n more times.
    fn repeat(ref self, int n) unsafe {
        if self.lastCh == 0 { return; }
        let c = self.lastCh;
        let lim = n > self.nrows * self.ncols ? self.nrows * self.ncols : n;
        for k in 0..lim { ref self.print(c); }
    }

    // alignmentTest is DECALN: the screen filled with E.
    fn alignmentTest(ref self) unsafe {
        self.top = 0;
        self.bottom = self.nrows - 1;
        for y in 0..self.nrows {
            let b = ref self.rowBox(y);
            let c = cellsOf(b);
            for x in 0..self.ncols { c[x] = RawCell { ch: 69, fg: 0, bg: 0, flags: 0, ext: 0 }; }
            b[0].wrapped = false;
            if b[0].ext.len() > 0 { ref b[0].ext.clear(); }
        }
        ref self.moveTo(0, 0);
    }

    // softReset is DECSTR.
    fn softReset(ref self) {
        ref self.setMode(M_INSERT | M_ORIGIN | M_APP_CURSOR | M_APP_KEYPAD | M_HIDE_CURSOR, false);
        ref self.setMode(M_AUTOWRAP, true);
        self.top = 0;
        self.bottom = self.nrows - 1;
        self.pen = Pen { };
        self.saved = Saved { };
        self.g0 = 0;
        self.g1 = 0;
        self.gl = 0;
        self.pending = false;
    }

    // reset is RIS: everything back to the start but the size and the
    // scrollback limit (the scrollback itself is cleared).
    fn reset(ref self) unsafe {
        let s = Screen.new(self.nrows, self.ncols, self.sb.limit());
        let b = self.bells;
        let v = self.vbells;
        self = s;
        self.bells = b;
        self.vbells = v;
    }

    // ------------------------------------------------------------ resize

    // resize changes the size, keeping the contents (no reflow): rows are
    // cut or padded on the right, and rows are dropped or added at the
    // bottom. When the cursor's row would be cut off, rows leave from the
    // top instead (into the scrollback, on the primary buffer), so the
    // cursor stays on its text.
    fn resize(ref self, int rows0, int cols0) unsafe {
        let rows = rows0 < 1 ? 1 : rows0;
        let cols = cols0 < 1 ? 1 : cols0;
        if rows == self.nrows && cols == self.ncols { return; }
        let wasFull = self.fullRegion();
        // the cursor's row stays: rows above it scroll off when it would be cut
        var lift = 0;
        if self.cy >= rows { lift = self.cy - rows + 1; }
        resizeBuffer(ref self.lines, ref self.sb, rows, cols, self.ncols, lift, !self.alt);
        // the other buffer has its own cursor (saved); keep its top
        var otherLift = 0;
        if self.alt && self.otherSaved.valid && self.otherSaved.y >= rows { otherLift = self.otherSaved.y - rows + 1; }
        resizeBuffer(ref self.other, ref self.sb, rows, cols, self.ncols, otherLift, self.alt);
        self.cy -= lift;
        self.saved.y -= lift;
        self.otherSaved.y -= otherLift;
        if cols != self.ncols {
            // a pending wrap belonged to the old right margin
            self.pending = false;
            self.saved.pending = false;
            self.otherSaved.pending = false;
        }
        self.nrows = rows;
        self.ncols = cols;
        // the region: still the whole screen if it was, else clamped
        if wasFull || self.bottom >= rows {
            self.bottom = rows - 1;
        }
        if wasFull || self.top >= self.bottom {
            self.top = 0;
            self.bottom = rows - 1;
        }
        // tab stops: new columns get the default every 8
        while self.tabs.len() < cols {
            let i = self.tabs.len();
            ref self.tabs.push(i > 0 && i % 8 == 0 ? u8(1) : u8(0));
        }
        ref self.tabs.truncate(cols);
        if self.cx >= cols { self.cx = cols - 1; }
        if self.cy < 0 { self.cy = 0; }
        if self.cy >= rows { self.cy = rows - 1; }
        clampSaved(ref self.saved, rows, cols);
        clampSaved(ref self.otherSaved, rows, cols);
    }
}

// resizeBuffer resizes one buffer's rows: lift rows leave from the top (to
// the scrollback when primary is true), then rows are cut or added at the
// bottom, and every row is cut or padded to cols.
fn resizeBuffer(ref List<Line> ls, ref Ring sb, int rows, int cols, int oldCols, int lift, bool primary) unsafe {
    for k in 0..lift {
        var l = ref ls.remove(0);
        if primary && sb.limit() > 0 { let spare = ref sb.push(mem.take(l), cols, 0); }
    }
    while ls.len() > rows { let gone = ref ls.pop(); }
    if cols != oldCols {
        for i in 0..ls.len() {
            let p = ls.slot(i);
            ref p[0].resize(cols);
        }
    }
    while ls.len() < rows { ref ls.push(Line.new(cols, 0)); }
}

fn clampSaved(ref Saved s, int rows, int cols) {
    if s.y < 0 { s.y = 0; }
    if s.y >= rows { s.y = rows - 1; }
    if s.x >= cols { s.x = cols - 1; }
}

// compactExt drops combining marks no cell refers to any more.
fn compactExt(*LineBox b) unsafe {
    let c = cellsOf(b);
    var keep = List<str>();
    for x in 0..b[0].width {
        if (c[x].flags & u16(F_EXT)) != 0 {
            ref keep.push(b[0].ext[int(c[x].ext)]);
            c[x].ext = u16(keep.len() - 1);
        }
    }
    b[0].ext = keep;
}
