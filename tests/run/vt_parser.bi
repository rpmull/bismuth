// std.term.vt: the escape-sequence state machine (Paul Williams' DEC ANSI
// parser) on its own: what each byte completes, parameters with colon
// subparameters, private markers and intermediates, OSC/DCS/SOS strings,
// CAN/SUB and ESC cutting sequences short, and UTF-8 decoding with U+FFFD
// for bad input (the WHATWG decoder's cases).

import std.term.vt;

// trace runs bytes through a Machine and writes what it completed.
fn trace(view str input) : str {
    var m = vt.Machine.new();
    var out = StrBuf.new();
    var text = StrBuf.new();
    var put = StrBuf.new();
    let bytes = input.bytes();
    var i = 0;
    while i < bytes.len() {
        let a = ref m.step(bytes[i]);
        if !m.again() { i += 1; }
        if a == vt.Action.Print {
            ref text.writeChar(char(m.ch()));
            continue;
        }
        if a == vt.Action.None { continue; }
        if text.len() > 0 {
            ref out.write("\"{ref text.take()}\" ");
        }
        match a {
            Execute => ref out.write("X{m.final()} "),
            Esc => ref out.write("ESC({inters(m)}{char(u32(m.final()))}) "),
            Csi => ref out.write("CSI({seqText(m)}) "),
            Osc => ref out.write("OSC({oscText(m)}) "),
            DcsHook => ref out.write("DCS({seqText(m)}) "),
            DcsPut => ref put.writeByte(m.final()),
            DcsUnhook => ref out.write("PUT({ref put.take()}) UNHOOK "),
            _ => { },
        }
    }
    if text.len() > 0 { ref out.write("\"{ref text.take()}\" "); }
    if !m.inGround() { ref out.write("(state {m.state()})"); }
    ref out.take()
}

fn oscText(view vt.Machine m) : str {
    var b = StrBuf.new();
    for x in m.oscData() { ref b.writeByte(x); }
    ref b.take()
}

fn inters(view vt.Machine m) : str {
    var b = StrBuf.new();
    for i in 0..m.intermediateCount() {
        if i < 2 { ref b.writeByte(m.intermediate(i)); }
    }
    if m.intermediateCount() > 2 { ref b.write("+"); }
    ref b.take()
}

fn seqText(view vt.Machine m) : str {
    var b = StrBuf.new();
    if m.prefix() != 0 { ref b.writeByte(m.prefix()); }
    for i in 0..m.paramCount() {
        if i > 0 { ref b.write(m.isSub(i) ? ":" : ";"); }
        ref b.write("{m.rawParam(i)}");
    }
    let it = inters(m);
    if it.len() > 0 { ref b.write(" {it}"); }
    ref b.write(" {char(u32(m.final()))}");
    ref b.take()
}

// cps lists the code points a byte string decodes to.
fn cps(view List<u8> bytes) : str {
    var m = vt.Machine.new();
    var b = StrBuf.new();
    var i = 0;
    while i < bytes.len() {
        let a = ref m.step(bytes[i]);
        if !m.again() { i += 1; }
        if a == vt.Action.Print { ref b.write("{m.ch():X} "); }
        if a == vt.Action.Execute { ref b.write("ctl{m.final()} "); }
        if a == vt.Action.Csi { ref b.write("csi{char(u32(m.final()))} "); }
    }
    if !m.inGround() { ref b.write("(mid-character)"); }
    ref b.take()
}

fn hex(str s) : List<u8> {
    var r = List<u8>();
    for w in s.split(" ") {
        var v = 0;
        for c in w.chars() {
            let d = c.isDigit() ? int(u32(c)) - 48 : int(u32(c.toLower())) - 87;
            v = v * 16 + d;
        }
        ref r.push(u8(v));
    }
    r
}

fn main() {
    print("== text and controls");
    print(trace("hello\r\n\tA\x07"));
    print(trace("a\x7fb"));
    print("== CSI");
    print(trace("\x1b[m\x1b[1;31m\x1b[;5H\x1b[38;2;10;20;30m"));
    print(trace("\x1b[38:2::10:20:30m\x1b[4:3m\x1b[58:5:9m"));
    print(trace("\x1b[?1049h\x1b[>c\x1b[=1c\x1b[?25;1000l"));
    print(trace("\x1b[!p\x1b[2 q\x1b[1$p"));
    print(trace("\x1b[99999999m\x1b[1;2;3;4;5;6;7;8;9;10;11;12;13;14;15;16;17;18;19;20;21;22;23;24;25;26;27;28;29;30;31;32;33;34m"));
    print("== malformed CSI is ignored to its final byte");
    print(trace("\x1b[1?2hX\x1b[1 2hY\x1b[1;2"));
    print("== controls inside a sequence run, the sequence goes on");
    print(trace("\x1b[1\n2H"));
    print("== ESC");
    print(trace("\x1b7\x1b8\x1b(0\x1b)B\x1b#8\x1bc\x1b%G"));
    print("== OSC, ended by BEL or ST; ST's ESC \\ also dispatches ESC \\");
    print(trace("\x1b]0;title one\x07\x1b]2;two\x1b\\x"));
    print(trace("\x1b]2;tab\there\x07"));
    print(trace("\x1b]2;日本\x07"));
    print("== DCS passthrough, SOS/PM/APC ignored");
    print(trace("\x1bP1$qm\x1b\\\x1bPq#0;2;0;0;0\x1b\\"));
    print(trace("\x1b_apc data\x1b\\\x1b^pm\x1b\\\x1bXsos\x1b\\ok"));
    print("== CAN and SUB cancel; ESC restarts");
    print(trace("\x1b[1;2\x18x\x1b]2;cut\x1ay\x1bPq\x18z\x1b[1\x1b[2Jw"));
    print("== cut off at the end");
    print(trace("\x1b[12;3"));

    print("== UTF-8");
    print(cps(hex("41 c3 a9 e6 97 a5 f0 9f 98 80")));
    print("overlong       {cps(hex("c0 af e0 80 af f0 80 80 af"))}");
    print("surrogate      {cps(hex("ed a0 80 ed bf bf"))}");
    print("too large      {cps(hex("f4 90 80 80 f5 80"))}");
    print("lone cont      {cps(hex("80 bf 41"))}");
    print("truncated      {cps(hex("e6 97 41 f0 9f 98 42"))}");
    print("cut by ESC     {cps(hex("e6 97 1b 5b 6d 43"))}");
    print("cut by control {cps(hex("c3 0a"))}");
    print("limits         {cps(hex("c2 80 df bf e0 a0 80 ef bf bf f0 90 80 80 f4 8f bf bf"))}");
    print("invalid bytes  {cps(hex("fe ff c1 bf"))}");
    print("unfinished     {cps(hex("f0 9f 98"))}");
    // one byte at a time across calls: the state stays
    var m = vt.Machine.new();
    var got = StrBuf.new();
    for b in hex("e6 97 a5 1b 5b 33 31 6d") {
        let a = ref m.step(b);
        if a == vt.Action.Print { ref got.write("print {m.ch():X} "); }
        if a == vt.Action.Csi { ref got.write("csi {m.rawParam(0)}{char(u32(m.final()))}"); }
    }
    print(got.str());
}
