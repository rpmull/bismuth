// std.term.vt: the screen as xterm keeps it: autowrap with pending wrap,
// wide characters (also at the right margin), combining marks, cursor
// movement, erasing and editing, scroll regions and origin mode, tabs,
// insert mode, saved cursors, the alternate screen, DEC line drawing,
// REP, DECALN, RIS, SGR into cells, titles, modes, replies to queries,
// scrollback and resize.

import std.term.vt;

fn show(view vt.Parser t, str label) {
    let (rows, cols) = t.screen.size();
    let (cy, cx) = t.screen.cursorPosition();
    print("-- {label}: cursor {cy},{cx}{t.screen.wrapPending() ? " (wrap pending)" : ""}");
    for y in 0..rows {
        let w = t.screen.rowWrapped(y) ? " +" : "";
        print("  |{pad(t.screen.rowText(y), cols)}|{w}");
    }
}

// pad fills a row's text out to cols columns.
fn pad(str s, int cols) : str {
    var b = StrBuf.new();
    ref b.write(s);
    for i in vt.strWidth(s)..cols { ref b.writeByte(32); }
    ref b.take()
}

fn term(int rows, int cols, str input) : vt.Parser {
    var t = vt.Parser.new(rows, cols);
    ref t.processStr(input);
    t
}

fn styleText(view vt.Style s) : str {
    var b = StrBuf.new();
    ref b.write("fg {s.fg} bg {s.bg}");
    if s.bold { ref b.write(" bold"); }
    if s.dim { ref b.write(" dim"); }
    if s.italic { ref b.write(" italic"); }
    if s.underline { ref b.write(" underline"); }
    if s.blink { ref b.write(" blink"); }
    if s.inverse { ref b.write(" inverse"); }
    if s.invisible { ref b.write(" invisible"); }
    if s.strikethrough { ref b.write(" strike"); }
    ref b.take()
}

fn cellText(view vt.Parser t, int y, int x) : str {
    let c = t.screen.cell(y, x);
    if c == null { return "none"; }
    var flags = "";
    if c.wide { flags = " wide"; }
    if c.wideContinuation { flags = " cont"; }
    "'{c.text}'{flags} {styleText(c.style)}"
}

fn main() {
    print("== autowrap and pending wrap");
    var t = term(3, 5, "abcde");
    show(t, "a full row leaves the cursor on the last column");
    ref t.processStr("f");
    show(t, "the next character wraps");
    t = term(3, 5, "abcde\r\nx");
    show(t, "CR clears a pending wrap");
    t = term(3, 5, "abcde\x1b[Dx");
    show(t, "so does cursor movement");
    t = term(3, 5, "abcde\x08x");
    show(t, "BS from a pending wrap");
    t = term(3, 5, "abcde\x1b[Kx");
    show(t, "EL 0 at a pending wrap erases nothing, the wrap stays");
    t = term(3, 5, "\x1b[?7labcdefgh");
    show(t, "no autowrap: the last column is overwritten");
    t = term(2, 5, "abcdefghijklmn");
    show(t, "wrapping at the bottom scrolls");

    print("== wide characters");
    t = term(3, 6, "日本語x");
    show(t, "three wide characters fill a row");
    print("cells: {cellText(t, 0, 0)} / {cellText(t, 0, 1)}");
    t = term(3, 5, "ab日本語");
    show(t, "one that does not fit wraps whole, leaving the last column empty");
    t = term(3, 5, "\x1b[?7labcd日");
    show(t, "without autowrap it is dropped");
    t = term(2, 6, "日本語\x1b[1;2Hx");
    show(t, "overwriting the right half clears the left");
    t = term(2, 6, "日本語\x1b[1;3Hx");
    show(t, "overwriting the left half clears the right");
    t = term(2, 6, "ab日c\x1b[1;2H本");
    show(t, "a wide character over another's left half");
    t = term(2, 8, "ﾊﾝｶｸ全角😀x");
    show(t, "halfwidth, fullwidth and emoji");

    print("== combining marks");
    t = term(2, 6, "e\u{301}a\u{308}\u{304}x");
    show(t, "marks join the character before them");
    print("cells: {cellText(t, 0, 0)} / {cellText(t, 0, 1)} / {cellText(t, 0, 2)}");
    t = term(2, 3, "abc\u{301}");
    print("at a pending wrap: {cellText(t, 0, 2)}");
    t = term(2, 3, "abcd");
    ref t.processStr("\r\u{301}x");
    print("at column 0: '{t.screen.rowText(1)}'");
    t = term(2, 4, "日\u{301}");
    print("on a wide character: {cellText(t, 0, 0)}");
    t = term(2, 4, "\u{301}a");
    print("with nothing before: '{t.screen.rowText(0)}'");

    print("== cursor movement");
    t = term(5, 10, "\x1b[3;4H*\x1b[2A+\x1b[5B-\x1b[20C>\x1b[30D<");
    show(t, "CUP CUU CUD CUF CUB, clamped");
    t = term(5, 10, "\x1b[3;5Hx\x1b[Ea\x1b[2Fb\x1b[7Gc\x1b[4dd\x1b[;H@");
    show(t, "CNL CPL CHA VPA, CUP default");
    t = term(5, 10, "\x1b[2;2H\x1b[0A\x1b[0C*\x1b[5;10f#\x1b[2`h\x1b[3ag\x1b[e!");
    show(t, "0 counts as 1, HVP, HPA, HPR, VPR");

    print("== erasing");
    t = term(3, 6, "abcdef\r\nghijkl\r\nmnopqr\x1b[2;3H\x1b[J");
    show(t, "ED 0");
    t = term(3, 6, "abcdef\r\nghijkl\r\nmnopqr\x1b[2;3H\x1b[1J");
    show(t, "ED 1");
    t = term(3, 6, "abcdef\r\nghijkl\r\nmnopqr\x1b[2;3H\x1b[2J");
    show(t, "ED 2 leaves the cursor");
    t = term(3, 6, "abcdef\r\nghijkl\r\nmnopqr\x1b[2;3H\x1b[K\x1b[3;3H\x1b[1K\x1b[1;3H\x1b[2K");
    show(t, "EL 0, 1, 2");
    t = term(2, 8, "abcdefgh\x1b[1;3H\x1b[3X\x1b[2;7H\x1b[44m\x1b[9X");
    show(t, "ECH, clamped at the margin");
    print("erased with the background: {cellText(t, 1, 7)}");
    t = term(1, 8, "ab日本cd\x1b[1;4H\x1b[K");
    show(t, "erasing from a wide character's right half takes all of it");

    print("== inserting and deleting");
    t = term(1, 8, "abcdefgh\x1b[1;3H\x1b[2@");
    show(t, "ICH");
    t = term(1, 8, "abcdefgh\x1b[1;3H\x1b[2P");
    show(t, "DCH");
    t = term(1, 8, "abcdefgh\x1b[1;3H\x1b[20P");
    show(t, "DCH past the end");
    t = term(1, 8, "abcdef日\x1b[1;2H\x1b[@");
    show(t, "a wide character pushed past the margin is dropped");
    t = term(4, 4, "aaaa\r\nbbbb\r\ncccc\r\ndddd\x1b[2;3H\x1b[L");
    show(t, "IL: the cursor goes to column 0");
    t = term(4, 4, "aaaa\r\nbbbb\r\ncccc\r\ndddd\x1b[2;3H\x1b[2M");
    show(t, "DL");
    t = term(3, 8, "\x1b[4habc\x1b[1;1Hxy\x1b[4lz");
    show(t, "insert mode");

    print("== scrolling and regions");
    t = term(4, 4, "aaaa\r\nbbbb\r\ncccc\r\ndddd\x1b[2S");
    show(t, "SU");
    t = term(4, 4, "aaaa\r\nbbbb\r\ncccc\r\ndddd\x1b[T");
    show(t, "SD");
    t = term(5, 4, "1\r\n2\r\n3\r\n4\r\n5\x1b[2;4r\x1b[4;1H\n\n");
    show(t, "LF at the bottom margin scrolls the region");
    t = term(5, 4, "1\r\n2\r\n3\r\n4\r\n5\x1b[2;4r\x1b[2;1H\x1bM\x1bM");
    show(t, "RI at the top margin");
    t = term(5, 4, "1\r\n2\r\n3\r\n4\r\n5\x1b[2;4r\x1b[5;1H\n\nx");
    show(t, "below the region LF stops at the last row");
    t = term(5, 4, "1\r\n2\r\n3\r\n4\r\n5\x1b[2;4r\x1b[1;1H\x1b[L\x1b[3S");
    show(t, "IL outside the region does nothing; SU scrolls the region");
    t = term(5, 6, "\x1b[2;4r\x1b[?6h\x1b[Ha\x1b[9;9Hb\x1b[2;2Hc");
    show(t, "origin mode: rows count from the top margin, clamped to it");
    ref t.processStr("\x1b[6n\x1b[?6n");
    let r1 = ref t.takeReplies();
    print("DSR in origin mode: {r1.bytes()}");
    t = term(5, 6, "\x1b[3;9r\x1b[3;4r\x1b[2;2r");
    print("region after DECSTBM 3;9 (clamped), 3;4 and 2;2 (ignored): {t.screen.scrollRegion()}");
    t = term(4, 4, "abcd\r\nefgh\x1bD\x1bD\x1bD\x1bE+");
    show(t, "IND and NEL");

    print("== tabs");
    t = term(1, 20, "a\tb\tc\td");
    show(t, "every 8 columns");
    t = term(2, 20, "\x1b[3g\x1b[1;4H\x1bH\x1b[1;11H\x1bH\r\ta\tb\tc\r\n\x1b[2;15H\x1b[Zx\x1b[2Zy\x1b[1;1H\x1b[2Iz");
    print("tab stops: {t.screen.tabStops()}");
    show(t, "HTS, TBC 3, CBT, CHT");
    t = term(1, 20, "\x1b[1;9H\x1b[g\r\tx");
    show(t, "TBC 0 clears one stop");

    print("== saved cursor");
    t = term(3, 8, "\x1b[2;3H\x1b[1;31m\x1b7\x1b[m\x1b[3;8Hz\x1b8x\x1b[su\x1b[1;1H\x1b[uv");
    show(t, "DECSC/DECRC and SCOSC/SCORC");
    print("restored pen: {cellText(t, 1, 2)}");
    t = term(2, 4, "\x1b8x");
    show(t, "DECRC with nothing saved goes home");

    print("== alternate screen");
    t = term(3, 6, "main\r\ntext\x1b[?1049halt");
    show(t, "1049 saves the cursor, switches and clears");
    print("alternate: {t.screen.alternateScreen()}");
    ref t.processStr("\x1b[?1049l!");
    show(t, "and back, cursor restored");
    t = term(3, 6, "one\x1b[?47hxx\x1b[?47l\x1b[?47h");
    show(t, "47 keeps the alternate screen's text");
    t = term(3, 6, "one\x1b[?1047hxx\x1b[?1047l\x1b[?1047h");
    show(t, "1047 clears it on the way out");
    t = term(3, 6, "\x1b[2;3H\x1b[?1048h\x1b[H\x1b[?1048lx");
    show(t, "1048 saves and restores the cursor");

    print("== line drawing");
    t = term(3, 8, "\x1b(0lqqk\r\nx  x\r\nmqqj\x1b(B ok");
    show(t, "G0 as DEC special graphics");
    t = term(1, 8, "\x1b)0a\x0eqq\x0fqq");
    show(t, "G1 through SO and SI");

    print("== REP, DECALN, RIS");
    t = term(2, 6, "ab\x1b[3b\x1b[1b");
    show(t, "REP repeats the character just printed");
    t = term(2, 6, "a\r\x1b[3b");
    show(t, "but not after anything else");
    t = term(3, 4, "\x1b[2;3r\x1b[2;2H\x1b#8");
    show(t, "DECALN");
    print("region {t.screen.scrollRegion()}");
    t = term(3, 4, "\x1b[?1049h\x1b[?25l\x1b]2;x\x07\x1b[1mab\x1bc");
    show(t, "RIS");
    print("alt {t.screen.alternateScreen()} hidden {t.screen.hideCursor()} title '{t.screen.title()}' pen {styleText(t.screen.pen())}");

    print("== SGR");
    t = term(1, 40, "\x1b[1;2;3;4;5;7;8;9ma\x1b[22;23;24;25;27;28;29mb\x1b[31;42mc\x1b[91;103md\x1b[38;5;200;48;5;17me\x1b[38;2;1;2;3;48;2;250;251;252mf\x1b[39;49mg");
    for x in 0..7 { print("{cellText(t, 0, x)}"); }
    t = term(1, 40, "\x1b[38:2::10:20:30;4mh\x1b[38:2:40:50:60;4:0mi\x1b[48:5:99;21mj\x1b[0;7;1mk\x1b[mm\x1b[38;5mn\x1b[38;2;1mo\x1b[1;38;5;300mp\x1b[58:2::1:2:3;3mq");
    for x in 0..9 { print("{cellText(t, 0, x)}"); }
    t = term(1, 10, "\x1b[1;34m");
    print("pen: {styleText(t.screen.pen())}");

    print("== title, modes, bells, replies");
    t = term(2, 10, "\x1b]0;both\x07");
    print("title '{t.screen.title()}' icon '{t.screen.iconName()}'");
    ref t.processStr("\x1b]2;window \u{1F600}\x1b\\\x1b]1;tab\x07\x1b]52;c;aGk=\x07\x1b]7;x\x07");
    print("title '{t.screen.title()}' icon '{t.screen.iconName()}'");
    ref t.processStr("\x1b]2;bad \xff\xfe bytes\x07");
    print("title '{t.screen.title()}'");
    t = term(2, 10, "\x1b[?1h\x1b=\x1b[?2004h\x1b[?1004h\x1b[?1000h\x1b[?1006h\x1b[?25l\x1b[4h\x1b[20h\x1b[?5h\x1b[5 q");
    let s = t.screen;
    print("app cursor {s.applicationCursor()} keypad {s.applicationKeypad()} paste {s.bracketedPaste()} focus {s.focusReporting()} mouse {s.mouseMode()} {s.mouseEncoding()}");
    print("hidden {s.hideCursor()} insert {s.insertMode()} newline {s.newlineMode()} reverse {s.reverseVideo()} cursor style {s.cursorStyle()}");
    ref t.processStr("\x1b[?1002h\x1b[?1000l\x1b>\x1b[?1l\x1b[?1006l\x1b[?1005h");
    print("mouse {t.screen.mouseMode()} {t.screen.mouseEncoding()} (1000l leaves 1002 on), keypad {t.screen.applicationKeypad()}");
    ref t.processStr("\x1b[?1002l\x1b[?9h");
    print("mouse {t.screen.mouseMode()}");
    t = term(3, 10, "ab\x1b[20h\ncd");
    show(t, "LNM: LF also returns");
    t = term(2, 10, "\x07\x07\x1bg");
    print("bells {t.screen.audibleBells()} visual {t.screen.visualBells()}");
    t = term(24, 80, "\x1b[5;7H\x1b[6n\x1b[5n\x1b[c\x1b[>c\x1b[18t\x1b[?6n");
    let r2 = ref t.takeReplies();
    print("replies {r2.bytes()}");
    print("then none: {t.hasReplies()} '{ref t.takeReplies()}'");

    print("== scrollback");
    t = vt.Parser.new(2, 5, 3);
    ref t.processStr("1\r\n2\r\n3\r\n4\r\n5\r\n6");
    print("kept {t.screen.scrollbackLen()} of limit {t.screen.scrollbackLimit()}: '{t.screen.scrollbackText(0)}' '{t.screen.scrollbackText(1)}' '{t.screen.scrollbackText(2)}'");
    print("with scrollback: {t.screen.contentsWithScrollback().bytes()}");
    ref t.processStr("\x1b[?1049h\r\n\r\n\r\n\x1b[?1049l");
    print("the alternate screen keeps none: {t.screen.scrollbackLen()}");
    ref t.screen.setScrollbackLimit(1);
    print("limit 1: '{t.screen.scrollbackText(0)}', len {t.screen.scrollbackLen()}");
    t = vt.Parser.new(3, 5, 5);
    ref t.processStr("a\r\nb\r\nc\x1b[1;2r\x1b[2;1H\n\n");
    print("a region that isn't the whole screen keeps none: {t.screen.scrollbackLen()} ({t.screen.contents().bytes()})");
    ref t.processStr("\x1b[r\x1b[3;1H\n");
    print("the whole screen does: {t.screen.scrollbackLen()}");
    ref t.processStr("\x1b[3J");
    print("ED 3 clears it: {t.screen.scrollbackLen()}");
    t = vt.Parser.new(2, 6, 10);
    ref t.processStr("abcdefgh\r\nij");
    print("a wrapped row in the scrollback: {t.screen.scrollbackWrapped(0)} '{t.screen.contentsWithScrollback()}'");
    let sc = t.screen.scrollbackCell(0, 1);
    print("scrollback cell: '{sc?.text ?? "?"}', past the row: {t.screen.scrollbackCell(0, 9) == null}");

    print("== resize");
    t = vt.Parser.new(4, 6, 10);
    ref t.processStr("one\r\ntwo\r\nthree\r\nfour");
    ref t.resize(2, 6);
    show(t, "fewer rows: the top goes to the scrollback, the cursor's row stays");
    print("scrollback: {t.screen.scrollbackLen()}");
    ref t.resize(3, 3);
    show(t, "narrower: rows are cut");
    ref t.resize(3, 8);
    show(t, "wider: not reflowed");
    t = term(3, 8, "\x1b[2;3r\x1b[3;4Habc日本語");
    ref t.resize(4, 5);
    show(t, "a region is kept, the cursor clamped, a cut wide character cleared");
    print("region {t.screen.scrollRegion()}");
    t = term(3, 10, "\x1b[1;20Hx");
    ref t.resize(3, 20);
    print("tab stops after widening: {t.screen.tabStops()}");
    t = term(3, 4, "abc\x1b[?1049h\x1b[3;1Hxyz");
    ref t.resize(2, 4);
    show(t, "the alternate screen resized");
    ref t.processStr("\x1b[?1049l");
    show(t, "and the primary one under it");
    ref t.resize(0, 0);
    print("at least 1x1: {t.screen.size()}");

    print("== contents");
    t = term(5, 6, "ab   \r\n\r\nabcdefgh  \r\n");
    print("{t.screen.contents().bytes()}");
    t = term(3, 4, "\x1b[2;2Hx");
    print("rows: '{t.screen.rowText(0)}' '{t.screen.rowText(1)}', out of range: {t.screen.cell(3, 0) == null} {t.screen.cell(0, 4) == null} '{t.screen.rowText(9)}'");
    t = term(3, 6, "ab日本cdef\r\nxy   ");
    print("between: [{t.screen.contentsBetween(0, 1, 2, 2).bytes()}] [{t.screen.contentsBetween(0, 2, 0, 4)}] [{t.screen.contentsBetween(1, 0, 1, 6)}]");
}
