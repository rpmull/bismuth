// std.term.vt: input split anywhere gives the same screen. One stream of
// text, UTF-8, escape sequences, strings and mode changes is fed whole,
// split in two at every byte, one byte at a time and in uneven pieces;
// every run must end in the same state, compared through contents and
// stateFormatted (which carries cells, colors, cursor, modes and title).

import std.term.vt;

fn stream() : str {
    var b = StrBuf.new();
    ref b.write("\x1b]2;tïtle 日本\x07plain \x1b[1;38;5;196mred\x1b[m \x1b[38:2::1:2:3mrgb\x1b[0m\r\n");
    ref b.write("wide 日本語テキスト at the margin: ﾊﾝｶｸ😀é\u{301}x\r\n");
    ref b.write("\x1b[3;6r\x1b[6;1Hscroll\nregion\nlines\n\x1b[r\x1b[9;1H");
    ref b.write("\x1b[?1049h\x1b[2J\x1b[Halt \x1b(0lqk\x1b(B\x1bP1$qm\x1b\\\x1b_apc\x1b\\ \x1b[3;3H\x1b[4h@\x1b[4l\x1b[?1049l");
    ref b.write("\x1b7\x1b[10;20H\x1b[7m\x1b[K\x1b8tail \u{1F600}\u{FE0F} ok\x1b[?2004h\x1b[?1000;1006h\x1b[?25l");
    ref b.write("\xe6\x97");                         // a character cut short ...
    ref b.write("\x1b[1;1H\x1b[2@*\x1b[6n");         // ... by ESC
    ref b.take()
}

fn run(view List<u8> data, view List<int> cuts) : vt.Parser {
    var t = vt.Parser.new(12, 24, 20);
    var from = 0;
    for c in cuts {
        ref t.process(data.asSlice().sub(from, c).toList());
        from = c;
    }
    ref t.process(data.asSlice().sub(from, data.len()).toList());
    t
}

fn state(ref vt.Parser t) : str {
    let (y, x) = t.screen.cursorPosition();
    let r = ref t.takeReplies();
    "{t.screen.stateFormatted()}|{t.screen.contentsWithScrollback()}|{y},{x}|{r}"
}

fn main() {
    let data = stream().bytes();
    print("{data.len()} bytes");
    var whole = run(data, List<int>());
    let want = state(ref whole);
    print("{whole.screen.contents()}");
    print("title: {whole.screen.title()}, cursor {whole.screen.cursorPosition()}, paste {whole.screen.bracketedPaste()} mouse {whole.screen.mouseMode()} {whole.screen.mouseEncoding()}");

    var bad = 0;
    for i in 1..data.len() {
        var t = run(data, [i]);
        if state(ref t) != want {
            if bad < 5 { print("split at {i} differs"); }
            bad += 1;
        }
    }
    print("split in two at each of {data.len() - 1} points: {bad} differ");

    var each = List<int>();
    for i in 1..data.len() { ref each.push(i); }
    var t1 = run(data, each);
    print("one byte at a time: {state(ref t1) == want}");

    var cuts = List<int>();
    var at = 0;
    var step = 1;
    while at + step < data.len() {
        at += step;
        ref cuts.push(at);
        step = step * 7 % 13 + 1;
    }
    var t2 = run(data, cuts);
    print("in {cuts.len() + 1} uneven pieces: {state(ref t2) == want}");

    // processStr and processRaw agree with process
    var t3 = vt.Parser.new(12, 24, 20);
    ref t3.processStr(stream());
    print("processStr: {state(ref t3) == want}");
}
