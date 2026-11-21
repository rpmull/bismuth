// Strings, string buffers, interpolation and list literals.

fn reverse(view str s) : str {
    var sb = StrBuf.new();
    var i = s.len() - 1;
    while i >= 0 {
        ref sb.writeByte(s.byteAt(i));
        i -= 1;
    }
    sb.str()
}

fn words(view str s) : List<str> {
    var out = List<str>();
    var start = 0;
    var i = 0;
    while i <= s.len() {
        if i == s.len() || s.byteAt(i) == 32 {
            if i > start { ref out.push(s.sub(start, i)); }
            start = i + 1;
        }
        i += 1;
    }
    out
}

fn kind(view str w) : int {
    match w {
        "the" | "a" => 1,
        "fox" => 2,
        _ => 0,
    }
}

fn main() {
    let s = "the quick brown fox jumps over a lazy dog";
    let ws = words(s);
    var sb = StrBuf.new();
    for w in ws {
        if sb.len() > 0 { ref sb.write(","); }
        ref sb.write(reverse(w));
    }
    print(sb.str());
    print("{ws.len()} words, first {ws[0]}, last {ws[ws.len() - 1]}");
    var counts = [0, 0, 0];
    for w in ws { counts[kind(w)] += 1; }
    print("kinds {counts[0]} {counts[1]} {counts[2]}");
    print("braces \{ok} {{also}} tab[\t] quote[\"] hex[\x41]");
    let empty = "";
    print("empty {empty.len()} {empty.isEmpty()} {s.isEmpty()} {s.byteAt(4)} [{s.sub(4, 9)}]");
    print("eq {s == s} {ws[0] == "the"} {ws[1] != "quick"}");
    var bytes = List<u8>();
    for w in ws { ref bytes.push(w.byteAt(0)); }
    var initials = StrBuf.new();
    for b in bytes { ref initials.writeByte(b - 32); }
    print(initials.str());
    let nums = [3, 1, 4, 1, 5, 9, 2, 6];
    var line = StrBuf.new();
    for n in nums { ref line.write("{n * n} "); }
    print(line.str());
    ref sb.clear();
    print("cleared {sb.len()}");
}
