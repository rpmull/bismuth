// std.term.vt: the screen written back out as escape sequences:
// contentsFormatted and stateFormatted (redraw on a fresh terminal),
// contentsDiff and stateDiff (from an earlier copy), the input-mode,
// title and bell pieces, and copies of a Screen being independent.
// Each output is shown, then replayed into a fresh emulator to check it
// recreates the screen.

import std.term.vt;

// esc shows control bytes readably.
fn esc(view str s) : str {
    var b = StrBuf.new();
    for c in s.bytes() {
        if c == 27 {
            ref b.write("\\e");
        } else if c < 32 {
            ref b.writeByte(94);
            ref b.writeByte(c + 64);
        } else {
            ref b.writeByte(c);
        }
    }
    ref b.take()
}

fn term(int rows, int cols, str input) : vt.Parser {
    var t = vt.Parser.new(rows, cols);
    ref t.processStr(input);
    t
}

// same compares two screens by what they show and do.
fn same(view vt.Screen a, view vt.Screen b) : bool {
    let (rows, cols) = a.size();
    if b.size() != a.size() { return false; }
    for y in 0..rows {
        for x in 0..cols {
            let ca = a.cell(y, x);
            let cb = b.cell(y, x);
            if ca == null || cb == null { return false; }
            // an empty cell and a space look the same
            let ta = ca.text == "" ? " " : ca.text;
            let tb = cb.text == "" ? " " : cb.text;
            if ta != tb || "{ca.style.bg}" != "{cb.style.bg}" { return false; }
            if ca.text != "" && cb.text != "" && "{ca.style}" != "{cb.style}" { return false; }
        }
    }
    a.cursorPosition() == b.cursorPosition() && a.wrapPending() == b.wrapPending() && "{a.pen()}" == "{b.pen()}"
        && a.hideCursor() == b.hideCursor()
}

fn sameState(view vt.Screen a, view vt.Screen b) : bool {
    same(a, b) && a.scrollRegion() == b.scrollRegion() && a.originMode() == b.originMode()
        && a.autowrap() == b.autowrap() && a.insertMode() == b.insertMode() && a.alternateScreen() == b.alternateScreen()
        && "{a.tabStops()}" == "{b.tabStops()}" && a.title() == b.title() && a.iconName() == b.iconName()
        && a.applicationCursor() == b.applicationCursor() && a.applicationKeypad() == b.applicationKeypad()
        && a.bracketedPaste() == b.bracketedPaste() && a.mouseMode() == b.mouseMode() && a.mouseEncoding() == b.mouseEncoding()
}

fn replay(view vt.Screen s, str out) : vt.Parser {
    let (rows, cols) = s.size();
    var c = vt.Parser.new(rows, cols);
    ref c.processStr(out);
    c
}

fn showFormatted(str label, view vt.Parser t) {
    let f = t.screen.contentsFormatted();
    let st = t.screen.stateFormatted();
    let c = replay(t.screen, f);
    let cs = replay(t.screen, st);
    print("{label}");
    print("  contents: {esc(f)}");
    print("  state:    {esc(st)}");
    print("  replayed: contents {same(t.screen, c.screen)}, state {sameState(t.screen, cs.screen)}");
}

fn main() {
    print("== formatted");
    showFormatted("empty", term(3, 10, ""));
    showFormatted("text, colors and a cursor", term(3, 10, "ab \x1b[1;31mred\x1b[m\r\n\x1b[44m  \x1b[m x\x1b[4mu\x1b[2;2H"));
    showFormatted("background-only cells", term(2, 10, "\x1b[42m\x1b[2K\x1b[m\x1b[1;3H\x1b[41m\x1b[3X\x1b[m"));
    showFormatted("wrapped rows draw through the margin", term(3, 5, "abcdefgh"));
    showFormatted("a wide character that did not fit", term(3, 5, "abcd日本"));
    showFormatted("wrap pending at the end", term(3, 5, "abcde"));
    showFormatted("wrap pending after a wide character", term(2, 4, "ab日"));
    showFormatted("combining marks and 256/truecolor", term(2, 10, "e\u{301}\x1b[38;5;100mx\x1b[48;2;1;2;3my\x1b[m"));
    showFormatted("hidden cursor, pen left set", term(2, 6, "\x1b[?25l\x1b[3;35m"));
    showFormatted("region, origin mode, tabs, saved cursor, modes, title", term(5, 20,
        "\x1b]2;T\x07\x1b]1;I\x07\x1b[3g\x1b[1;5H\x1bH\x1b[2;3H\x1b[1m\x1b7\x1b[m\x1b[2;4r\x1b[?6h\x1b[2;2Hx\x1b[4h\x1b[?7l\x1b(0\x1b[?1h\x1b=\x1b[?2004h\x1b[?1002h\x1b[?1006h\x1b[4 q"));
    showFormatted("alternate screen over the primary one", term(3, 8, "main\x1b[2;3H\x1b[?1049h\x1b[3;1Halt"));

    print("== diffs");
    var t = term(3, 10, "hello\r\nworld");
    var before = t.screen;
    print("unchanged: '{esc(t.screen.stateDiff(before))}' '{esc(t.screen.contentsDiff(before))}'");
    ref t.processStr("\x1b[1;2Ha");
    print("one cell: {esc(t.screen.contentsDiff(before))}");
    print("the copy did not change: '{before.rowText(0)}' now '{t.screen.rowText(0)}'");
    before = t.screen;
    ref t.processStr("\x1b[2;1H\x1b[K\x1b[31mX\x1b[m\x1b[3;8H\x1b[43m\x1b[2X\x1b[m");
    print("erase, color: {esc(t.screen.contentsDiff(before))}");
    before = t.screen;
    ref t.processStr("\r\n\n\n");
    print("scrolled: {esc(t.screen.contentsDiff(before))}");
    before = t.screen;
    ref t.processStr("\x1b[?25l\x1b[?2004h\x1b]2;new\x07\x07\x1b[2;5r");
    print("modes, title, bell, region: {esc(t.screen.stateDiff(before))}");
    before = t.screen;
    ref t.processStr("\x1b[?1049hfull");
    print("to the alternate screen: {esc(t.screen.stateDiff(before))}");
    before = t.screen;
    ref t.resize(2, 6);
    print("resized: {esc(t.screen.contentsDiff(before))}");

    // a chain of diffs keeps a client in step
    var src = vt.Parser.new(6, 20);
    var client = vt.Parser.new(6, 20);
    ref client.processStr(src.screen.stateFormatted());
    let List<str> steps = [
        "$ ls -l\r\ntotal 0\r\n",
        "\x1b[1;32mok\x1b[m 日本語 \x1b[38;2;9;9;9mtruecolor\x1b[m\r\n",
        "\x1b[?1049h\x1b[H\x1b[2J\x1b[2;3r\x1b[?6h\x1b[Hvim\x1b[2;1Hlines\x1b[4h",
        "\x1b[4l\x1b[?6l\x1b[r\x1b[?1049l\x1b[?25l",
        "abcdefghijklmnopqrstuvwxyz\x1b(0qqq\x1b(B",
        "\x1b[?25h\x1b7\x1b[1;1H\x1b[2K\x1b8end",
    ];
    var ok = true;
    for s in steps {
        let prev = src.screen;
        ref src.processStr(s);
        ref client.processStr(src.screen.stateDiff(prev));
        if !sameState(src.screen, client.screen) { ok = false; }
    }
    print("six stateDiffs in a row keep the client in step: {ok}");
    print(client.screen.contents());

    print("== pieces");
    t = term(2, 10, "\x1b[?1h\x1b=\x1b[?2004h\x1b[?1004h\x1b[?1003h\x1b[?1015h\x1b]0;same\x07");
    print("input modes: {esc(t.screen.inputModeFormatted())}");
    print("title: {esc(t.screen.titleFormatted())}");
    before = t.screen;
    ref t.processStr("\x1b[?1l\x1b>\x1b[?1000h\x1b[?1015l\x1b]1;icon\x07\x07\x1bg");
    print("input mode diff: {esc(t.screen.inputModeDiff(before))}");
    print("title diff: {esc(t.screen.titleDiff(before))}");
    print("bells diff: {esc(t.screen.bellsDiff(before))}");
}
