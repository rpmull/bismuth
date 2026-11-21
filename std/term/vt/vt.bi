// vt: a headless terminal emulator. Feed it what a program writes to its
// terminal and it keeps the screen: text, colors and attributes, the
// cursor, modes, title and scrollback, as xterm would show them.
//
//   var term = vt.Parser.new(24, 80, 1000);      // rows, columns, scrollback rows
//   ref term.process(bytes);                    // any chunks: state carries over
//   print(term.screen.contents());              // the visible text
//   let cell = term.screen.cell(0, 0);          // text, colors, attributes
//   let redraw = term.screen.stateFormatted();  // bytes that redraw it on a fresh terminal
//   let reply = ref term.takeReplies();          // answers to DSR/DA queries, for the program
//
// To send a client what changed, keep a copy of the screen and diff
// against it; copies share rows until they change, so they are cheap:
//
//   let before = term.screen;
//   ref term.process(more);
//   send(term.screen.stateDiff(before));
//
// The parser is Paul Williams' DEC ANSI state machine (Machine), with
// UTF-8 text. The screen follows xterm: pending wrap at the right margin,
// wide characters (2 columns, by the Unicode East Asian Width property),
// combining marks kept with the character before them, scroll regions,
// origin mode, insert mode, tab stops, the alternate screen (1049, 1047,
// 47), DEC line drawing, and the keypad, cursor-key, bracketed-paste,
// focus and mouse-reporting modes. Rows are contiguous arrays of 16-byte
// cells, scrolling moves row handles, and scrollback is a ring buffer, so
// feeding output costs no allocation per byte.

// Color is a cell's foreground or background color.
enum Color {
    Default,
    Idx(u8 index),            // the 256-color palette: 0-7 normal, 8-15 bright
    Rgb(u8 r, u8 g, u8 b),    // truecolor
}

// Style is how a cell's text is drawn.
struct Style {
    Color fg = Color.Default;
    Color bg = Color.Default;
    bool bold = false;
    bool dim = false;
    bool italic = false;
    bool underline = false;
    bool blink = false;
    bool inverse = false;
    bool invisible = false;
    bool strikethrough = false;
}

// Cell is one column of a row. text is its character with any combining
// marks, "" when the cell is empty. The right half of a wide character
// has no text and wideContinuation set.
struct Cell {
    str text;
    Style style;
    bool wide;
    bool wideContinuation;

    fn hasContents(view self) : bool { self.text.len() > 0 }
}

// MouseMode is which mouse events the program asked to be told about.
enum MouseMode {
    None,
    Press,          // ?9: button presses
    PressRelease,   // ?1000: presses and releases
    ButtonMotion,   // ?1002: and motion while a button is down
    AnyMotion,      // ?1003: and all motion
}

// MouseEncoding is how mouse reports are written.
enum MouseEncoding {
    Default,   // CSI M with bytes
    Utf8,      // ?1005
    Sgr,       // ?1006: CSI < b;x;y M/m
    Urxvt,     // ?1015
}

fn colorOf(u32 c) : Color {
    let k = c & u32(C_KIND);
    if k == u32(C_IDX) { return Color.Idx(u8.wrap(c)); }
    if k == u32(C_RGB) { return Color.Rgb(u8.wrap(c >> 16), u8.wrap(c >> 8), u8.wrap(c)); }
    Color.Default
}

fn styleOf(u32 fg, u32 bg, u16 f) : Style {
    Style {
        fg: colorOf(fg),
        bg: colorOf(bg),
        bold: (f & u16(F_BOLD)) != 0,
        dim: (f & u16(F_DIM)) != 0,
        italic: (f & u16(F_ITALIC)) != 0,
        underline: (f & u16(F_UNDERLINE)) != 0,
        blink: (f & u16(F_BLINK)) != 0,
        inverse: (f & u16(F_INVERSE)) != 0,
        invisible: (f & u16(F_INVISIBLE)) != 0,
        strikethrough: (f & u16(F_STRIKE)) != 0,
    }
}

// ---------------------------------------------------------------- Parser

// Parser is a terminal: the escape-sequence machine and the Screen it
// draws on. screen is public for reading (and copying, to diff against).
struct Parser {
    Screen screen;
    priv Machine m = Machine { };
    priv StrBuf replies = StrBuf.new();
}

impl Parser {
    // new makes a terminal of rows x cols keeping scrollback rows of
    // scrollback (0 for none).
    fn new(int rows, int cols, int scrollback = 0) : Parser {
        Parser { screen: Screen.new(rows, cols, scrollback) }
    }

    // process feeds output of the program. Chunks may split sequences and
    // characters anywhere.
    fn process(ref self, view List<u8> data) unsafe {
        ref self.processRaw(data.asSlice().data(), data.len());
    }

    fn processStr(ref self, view str s) unsafe {
        ref self.processRaw(core.strData(s), core.strLen(s));
    }

    unsafe fn processRaw(ref self, *u8 p, int n) {
        var i = 0;
        while i < n {
            let b = p[i];
            if b >= 0x20 && b < 0x7F && self.m.inGround() && self.screen.asciiFast() {
                var j = i + 1;
                while j < n && p[j] >= 0x20 && p[j] < 0x7F { j += 1; }
                ref self.screen.printAscii(p, i, j);
                i = j;
                continue;
            }
            let a = ref self.m.step(b);
            if !self.m.again() { i += 1; }
            match a {
                Print => ref self.screen.print(self.m.ch()),
                Execute => {
                    ref self.screen.forgetLast();
                    ref self.execute(self.m.final());
                },
                Csi => {
                    if self.m.final() != 98 { ref self.screen.forgetLast(); }
                    ref self.csi();
                },
                Esc => {
                    ref self.screen.forgetLast();
                    ref self.esc();
                },
                Osc => {
                    ref self.screen.forgetLast();
                    ref self.osc();
                },
                _ => { },
            }
        }
    }

    // resize changes the terminal's size (see Screen.resize).
    fn resize(ref self, int rows, int cols) unsafe { ref self.screen.resize(rows, cols); }

    // takeReplies returns the bytes the terminal answers queries with
    // (DSR, DA, window size), which the host writes back to the program,
    // and forgets them.
    fn takeReplies(ref self) : str { ref self.replies.take() }

    fn hasReplies(view self) : bool { self.replies.len() > 0 }

    priv fn execute(ref self, u8 c) unsafe {
        match c {
            7 => ref self.screen.bell(),
            8 => ref self.screen.backspace(),
            9 => ref self.screen.tab(1),
            10 | 11 | 12 => ref self.screen.lineFeed(),
            13 => ref self.screen.carriageReturn(),
            14 => ref self.screen.shiftOut(),
            15 => ref self.screen.shiftIn(),
            _ => { },
        }
    }

    priv fn esc(ref self) unsafe {
        let f = self.m.final();
        let ni = self.m.intermediateCount();
        if ni == 0 {
            match f {
                55 => ref self.screen.saveCursor(),          // 7 DECSC
                56 => ref self.screen.restoreCursor(),       // 8 DECRC
                61 => ref self.screen.setKeypad(true),       // = DECKPAM
                62 => ref self.screen.setKeypad(false),      // > DECKPNM
                68 => ref self.screen.index(),               // D IND
                69 => {                                      // E NEL
                    ref self.screen.carriageReturn();
                    ref self.screen.index();
                },
                72 => ref self.screen.setTabStop(),          // H HTS
                77 => ref self.screen.reverseIndex(),        // M RI
                99 => ref self.screen.reset(),               // c RIS
                103 => ref self.screen.visualBell(),         // g
                _ => { },
            }
            return;
        }
        if ni != 1 { return; }
        let i0 = self.m.intermediate(0);
        if i0 == 35 && f == 56 { ref self.screen.alignmentTest(); }   // # 8 DECALN
        if i0 == 40 { ref self.screen.designate(0, f); }              // ( G0
        if i0 == 41 { ref self.screen.designate(1, f); }              // ) G1
    }

    priv fn csi(ref self) unsafe {
        let f = self.m.final();
        let pfx = self.m.prefix();
        let ni = self.m.intermediateCount();
        if ni > 0 {
            if ni == 1 && pfx == 0 {
                let i0 = self.m.intermediate(0);
                if i0 == 33 && f == 112 { ref self.screen.softReset(); }                  // ! p DECSTR
                if i0 == 32 && f == 113 { ref self.screen.setCursorStyle(self.m.rawParam(0)); }   // SP q DECSCUSR
            }
            return;
        }
        if pfx == 63 {
            // ?
            if f == 104 || f == 108 {
                let on = f == 104;
                for i in 0..self.m.paramCount() { ref self.screen.setPrivateMode(self.m.rawParam(i), on); }
            } else if f == 74 {
                ref self.screen.eraseDisplay(self.m.rawParam(0));
            } else if f == 75 {
                ref self.screen.eraseLine(self.m.rawParam(0));
            } else if f == 110 && self.m.rawParam(0) == 6 {
                let (r, c) = self.screen.reportedCursor();
                ref self.replies.write("\x1b[?{r};{c}R");
            }
            return;
        }
        if pfx == 62 {
            // >
            if f == 99 && self.m.rawParam(0) == 0 { ref self.replies.write("\x1b[>1;10;0c"); }
            return;
        }
        if pfx != 0 { return; }
        match f {
            64 => ref self.screen.insertChars(self.m.param(0, 1)),                  // @ ICH
            65 => ref self.screen.up(self.m.param(0, 1)),                           // A CUU
            66 => ref self.screen.down(self.m.param(0, 1)),                         // B CUD
            67 => ref self.screen.forward(self.m.param(0, 1)),                      // C CUF
            68 => ref self.screen.backward(self.m.param(0, 1)),                     // D CUB
            69 => {                                                            // E CNL
                ref self.screen.down(self.m.param(0, 1));
                ref self.screen.carriageReturn();
            },
            70 => {                                                            // F CPL
                ref self.screen.up(self.m.param(0, 1));
                ref self.screen.carriageReturn();
            },
            71 | 96 => ref self.screen.setColumn(self.m.param(0, 1) - 1),            // G CHA, ` HPA
            72 | 102 => ref self.screen.moveTo(self.m.param(0, 1) - 1, self.m.param(1, 1) - 1),   // H CUP, f HVP
            73 => ref self.screen.tab(self.m.param(0, 1)),                          // I CHT
            74 => ref self.screen.eraseDisplay(self.m.rawParam(0)),                 // J ED
            75 => ref self.screen.eraseLine(self.m.rawParam(0)),                    // K EL
            76 => ref self.screen.insertLines(self.m.param(0, 1)),                  // L IL
            77 => ref self.screen.deleteLines(self.m.param(0, 1)),                  // M DL
            80 => ref self.screen.deleteChars(self.m.param(0, 1)),                  // P DCH
            83 => ref self.screen.scrollUp(self.m.param(0, 1)),                     // S SU
            84 => {                                                            // T SD
                if self.m.paramCount() <= 1 { ref self.screen.scrollDown(self.m.param(0, 1)); }
            },
            88 => ref self.screen.eraseChars(self.m.param(0, 1)),                   // X ECH
            90 => ref self.screen.backTab(self.m.param(0, 1)),                      // Z CBT
            97 => ref self.screen.forward(self.m.param(0, 1)),                      // a HPR
            98 => ref self.screen.repeat(self.m.param(0, 1)),                       // b REP
            99 => {                                                            // c DA
                if self.m.rawParam(0) == 0 { ref self.replies.write("\x1b[?1;2c"); }
            },
            100 => ref self.screen.setRow(self.m.param(0, 1) - 1),                  // d VPA
            101 => ref self.screen.down(self.m.param(0, 1)),                        // e VPR
            103 => ref self.screen.clearTabStops(self.m.rawParam(0)),               // g TBC
            104 | 108 => {                                                      // h SM, l RM
                for i in 0..self.m.paramCount() { ref self.screen.setAnsiMode(self.m.rawParam(i), f == 104); }
            },
            109 => ref self.sgr(),                                             // m SGR
            110 => {                                                           // n DSR
                let q = self.m.rawParam(0);
                if q == 5 { ref self.replies.write("\x1b[0n"); }
                if q == 6 {
                    let (r, c) = self.screen.reportedCursor();
                    ref self.replies.write("\x1b[{r};{c}R");
                }
            },
            114 => ref self.screen.setRegion(self.m.rawParam(0), self.m.rawParam(1)),    // r DECSTBM
            115 => {                                                           // s SCOSC
                if self.m.paramCount() == 0 { ref self.screen.saveCursor(); }
            },
            116 => {                                                           // t XTWINOPS
                if self.m.rawParam(0) == 18 {
                    let (r, c) = self.screen.size();
                    ref self.replies.write("\x1b[8;{r};{c}t");
                }
            },
            117 => {                                                           // u SCORC
                if self.m.paramCount() == 0 { ref self.screen.restoreCursor(); }
            },
            _ => { },
        }
    }

    // sgr applies SGR (CSI ... m) to the pen.
    priv fn sgr(ref self) {
        let n = self.m.paramCount();
        var p = self.screen.penRaw();
        if n == 0 {
            ref self.screen.setPenRaw(Pen { });
            return;
        }
        var i = 0;
        while i < n {
            let v = self.m.rawParam(i);
            var next = i + 1;
            if v == 38 || v == 48 || v == 58 {
                var u32 col = 0;
                var ok = false;
                if self.m.isSub(i + 1) {
                    // 38:5:n, 38:2:r:g:b or 38:2:cs:r:g:b
                    var j = i + 1;
                    while self.m.isSub(j) { j += 1; }
                    let k = j - i - 1;
                    let mode = self.m.rawParam(i + 1);
                    if mode == 5 && k >= 2 {
                        col = u32(C_IDX) | u32(clamp8(self.m.rawParam(i + 2)));
                        ok = true;
                    } else if mode == 2 && k >= 4 {
                        let o = k >= 5 ? i + 3 : i + 2;
                        col = rgb(self.m.rawParam(o), self.m.rawParam(o + 1), self.m.rawParam(o + 2));
                        ok = true;
                    }
                    next = j;
                } else {
                    let mode = self.m.rawParam(i + 1);
                    if mode == 5 && i + 2 < n {
                        col = u32(C_IDX) | u32(clamp8(self.m.rawParam(i + 2)));
                        ok = true;
                        next = i + 3;
                    } else if mode == 2 && i + 4 < n {
                        col = rgb(self.m.rawParam(i + 2), self.m.rawParam(i + 3), self.m.rawParam(i + 4));
                        ok = true;
                        next = i + 5;
                    } else {
                        next = n;   // malformed: the rest can't be read reliably
                    }
                }
                if ok && v == 38 { p.fg = col; }
                if ok && v == 48 { p.bg = col; }
            } else {
                var fl = p.flags;
                match v {
                    0 => {
                        p = Pen { };
                        fl = 0;
                    },
                    1 => { fl = fl | u16(F_BOLD); },
                    2 => { fl = fl | u16(F_DIM); },
                    3 => { fl = fl | u16(F_ITALIC); },
                    4 => {
                        // 4:0 is no underline; 4:1 to 4:5 are its styles
                        if self.m.isSub(i + 1) && self.m.rawParam(i + 1) == 0 {
                            fl = fl & ~u16(F_UNDERLINE);
                        } else {
                            fl = fl | u16(F_UNDERLINE);
                        }
                    },
                    5 | 6 => { fl = fl | u16(F_BLINK); },
                    7 => { fl = fl | u16(F_INVERSE); },
                    8 => { fl = fl | u16(F_INVISIBLE); },
                    9 => { fl = fl | u16(F_STRIKE); },
                    21 => { fl = fl | u16(F_UNDERLINE); },
                    22 => { fl = fl & ~u16(F_BOLD | F_DIM); },
                    23 => { fl = fl & ~u16(F_ITALIC); },
                    24 => { fl = fl & ~u16(F_UNDERLINE); },
                    25 => { fl = fl & ~u16(F_BLINK); },
                    27 => { fl = fl & ~u16(F_INVERSE); },
                    28 => { fl = fl & ~u16(F_INVISIBLE); },
                    29 => { fl = fl & ~u16(F_STRIKE); },
                    39 => { p.fg = 0; },
                    49 => { p.bg = 0; },
                    _ => {
                        if v >= 30 && v <= 37 { p.fg = u32(C_IDX) | u32(v - 30); }
                        if v >= 40 && v <= 47 { p.bg = u32(C_IDX) | u32(v - 40); }
                        if v >= 90 && v <= 97 { p.fg = u32(C_IDX) | u32(v - 82); }
                        if v >= 100 && v <= 107 { p.bg = u32(C_IDX) | u32(v - 92); }
                    },
                }
                p.flags = fl;
                while self.m.isSub(next) { next += 1; }
            }
            i = next;
        }
        ref self.screen.setPenRaw(p);
    }

    // osc handles OSC 0, 1 and 2: the icon name and window title.
    priv fn osc(ref self) {
        let d = self.m.oscData();
        var i = 0;
        var code = 0;
        while i < d.len() && d[i] >= 48 && d[i] <= 57 && code < 100000 {
            code = code * 10 + int(d[i]) - 48;
            i += 1;
        }
        if i == 0 || i >= d.len() || d[i] != 59 { return; }
        if code > 2 { return; }
        let text = decodeText(d.sub(i + 1, d.len()));
        if code == 0 || code == 2 { ref self.screen.setTitle(text); }
        if code == 0 || code == 1 { ref self.screen.setIconName(text); }
    }
}

fn clamp8(int v) : u8 { v > 255 ? u8(255) : u8(v) }

fn rgb(int r, int g, int b) : u32 { u32(C_RGB) | (u32(clamp8(r)) << 16) | (u32(clamp8(g)) << 8) | u32(clamp8(b)) }

// decodeText turns bytes into a str, with U+FFFD for what is not UTF-8.
fn decodeText(Slice<u8> d) : str {
    var m = Machine.new();
    var b = StrBuf.withCapacity(d.len());
    var i = 0;
    while i < d.len() {
        let a = ref m.step(d[i]);
        if !m.again() { i += 1; }
        if a == Action.Print { ref b.writeChar(char(m.ch())); }
    }
    if !m.inGround() { ref b.writeChar(char(0xFFFD)); }
    ref b.take()
}
