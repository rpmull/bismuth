// pos: URIs, line tables and LSP positions (a port of lsp/text.go).

import minstall.fpath;

// uriToPath converts a file:// URI to a local path ("" if not a file URI).
fn uriToPath(view str uri) : str {
    let colon = uri.find(":");
    if colon == null { return ""; }
    let scheme = uri.sub(0, colon).toLower();
    if scheme != "file" { return ""; }
    var rest = uri.sub(colon + 1, uri.len());
    // drop the query and fragment
    var e = 0;
    while e < rest.len() && rest.byteAt(e) != 63 && rest.byteAt(e) != 35 { e += 1; }
    rest = rest.sub(0, e);
    if rest.startsWith("//") {
        var j = 2;
        while j < rest.len() && rest.byteAt(j) != 47 { j += 1; }
        rest = rest.sub(j, rest.len());
    }
    var ok = true;
    var p = unescape(rest, ref ok);
    if !ok { return ""; }
    // a Windows path's URI is file:///C:/dir/main.bi: its path is C:/dir/main.bi,
    // not /C:/dir/main.bi, which Windows reads as relative to the working directory (#617)
    if driveAfterSlash(p) { p = p.sub(1, p.len()); }
    cleanPath(p)
}

// driveAfterSlash reports whether p is "/C:" or starts "/C:/": a drive letter
// after the slash a file URI puts before every path.
fn driveAfterSlash(view str p) : bool {
    if p.len() < 3 || p.byteAt(0) != 47 || p.byteAt(2) != 58 { return false; }
    let c = p.byteAt(1);
    if !((c >= 65 && c <= 90) || (c >= 97 && c <= 122)) { return false; }
    p.len() == 3 || p.byteAt(3) == 47 || p.byteAt(3) == 92
}

fn unescape(view str s, ref bool ok) : str {
    var b = StrBuf.new();
    var i = 0;
    ok = true;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c == 37 {
            if i + 2 >= s.len() {
                ok = false;
                return "";
            }
            let h = hexv(int(s.byteAt(i + 1)));
            let l = hexv(int(s.byteAt(i + 2)));
            if h < 0 || l < 0 {
                ok = false;
                return "";
            }
            ref b.writeByte(u8(h * 16 + l));
            i += 3;
            continue;
        }
        ref b.writeByte(u8(c));
        i += 1;
    }
    b.str()
}

fn hexv(int c) : int {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 97 && c <= 102 { return c - 87; }
    if c >= 65 && c <= 70 { return c - 55; }
    -1
}

// pathToURI converts an absolute path to a file:// URI.
fn pathToURI(view str p0) : str {
    // Windows separates with \ too: C:\dir\lib.bi is file:///C:/dir/lib.bi,
    // not file:///C:%5Cdir%5Clib.bi (#617)
    var p = fpath.toSlash(p0);
    if !p.startsWith("/") { p = "/{p}"; }
    var b = StrBuf.new();
    ref b.write("file://");
    let hexd = "0123456789ABCDEF";
    var i = 0;
    while i < p.len() {
        let c = int(p.byteAt(i));
        let keep = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 45 || c == 95 || c == 46 || c == 126 ||
            c == 36 || c == 38 || c == 43 || c == 44 || c == 47 || c == 58 || c == 59 || c == 61 || c == 64;
        if keep {
            ref b.writeByte(u8(c));
        } else {
            ref b.writeByte(37);
            ref b.write(hexd.sub(c >> 4, (c >> 4) + 1));
            ref b.write(hexd.sub(c & 15, (c & 15) + 1));
        }
        i += 1;
    }
    b.str()
}

// cleanPath is filepath.Clean.
fn cleanPath(view str p) : str {
    if p == "" { return "."; }
    let rooted = p.byteAt(0) == 47;
    var parts = List<str>();
    var dotdot = 0;
    for e in p.split("/") {
        if e == "" || e == "." { continue; }
        if e == ".." {
            if parts.len() > dotdot {
                ref parts.pop();
            } else if !rooted {
                ref parts.push("..");
                dotdot += 1;
            }
            continue;
        }
        ref parts.push(e);
    }
    var b = StrBuf.new();
    if rooted { ref b.write("/"); }
    var i = 0;
    while i < parts.len() {
        if i > 0 { ref b.write("/"); }
        ref b.write(parts[i]);
        i += 1;
    }
    if b.len() == 0 { return "."; }
    b.str()
}

// dirOf is filepath.Dir.
fn dirOf(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 && p.byteAt(i) != 47 { i -= 1; }
    cleanPath(p.sub(0, i + 1))
}

// joinPath is filepath.Join of two elements.
fn joinPath(view str a, view str b) : str {
    if a == "" { return cleanPath(b); }
    if b == "" { return cleanPath(a); }
    cleanPath("{a}/{b}")
}

// relPath is filepath.Rel for two absolute paths ("" and false when it
// cannot be made relative).
fn relPath(view str base0, view str targ0, ref bool ok) : str {
    let base = cleanPath(base0);
    let targ = cleanPath(targ0);
    ok = true;
    if base == targ { return "."; }
    var bs = List<str>();
    var ts = List<str>();
    for x in base.split("/") {
        if x != "" { ref bs.push(x); }
    }
    for x in targ.split("/") {
        if x != "" { ref ts.push(x); }
    }
    var i = 0;
    while i < bs.len() && i < ts.len() && bs[i] == ts[i] { i += 1; }
    var b = StrBuf.new();
    var k = i;
    while k < bs.len() {
        if b.len() > 0 { ref b.write("/"); }
        ref b.write("..");
        k += 1;
    }
    k = i;
    while k < ts.len() {
        if b.len() > 0 { ref b.write("/"); }
        ref b.write(ts[k]);
        k += 1;
    }
    b.str()
}

// lineStarts returns the byte offset of each line in text.
fn lineStarts(view str text) : List<int> {
    var ls = List<int>();
    ref ls.push(0);
    var i = 0;
    while i < text.len() {
        if text.byteAt(i) == 10 { ref ls.push(i + 1); }
        i += 1;
    }
    ls
}

// lineAt returns line n (0-based) of text, without the newline.
fn lineAt(view str text, view List<int> ls, int n) : str {
    if n < 0 || n >= ls.len() { return ""; }
    var end = text.len();
    if n + 1 < ls.len() { end = ls[n + 1] - 1; }
    var s = text.sub(ls[n], end);
    if s.endsWith("\r") { s = s.sub(0, s.len() - 1); }
    s
}

// runeAt decodes the rune at s[i] as Go ranges over a string: its value
// (0xFFFD for an invalid byte) and its width in w.
fn runeAt(view str s, int i, ref int w) : int {
    let c = int(s.byteAt(i));
    if c < 128 {
        w = 1;
        return c;
    }
    var n = 0;
    var r = 0;
    var min = 0;
    if c >= 194 && c <= 223 {
        n = 2;
        r = c & 31;
        min = 128;
    } else if c >= 224 && c <= 239 {
        n = 3;
        r = c & 15;
        min = 2048;
    } else if c >= 240 && c <= 244 {
        n = 4;
        r = c & 7;
        min = 65536;
    } else {
        w = 1;
        return 65533;
    }
    if i + n > s.len() {
        w = 1;
        return 65533;
    }
    var k = 1;
    while k < n {
        let d = int(s.byteAt(i + k));
        if d < 128 || d > 191 {
            w = 1;
            return 65533;
        }
        r = (r << 6) | (d & 63);
        k += 1;
    }
    if r < min || r > 1114111 || (r >= 55296 && r <= 57343) {
        w = 1;
        return 65533;
    }
    w = n;
    r
}

// unitsToByte converts a column in the client's units (UTF-16 code units,
// or bytes with utf8) to a byte column of line.
fn unitsToByte(view str line, int units, bool utf8) : int {
    if utf8 {
        if units > line.len() { return line.len(); }
        return units;
    }
    var n = 0;
    var i = 0;
    while i < line.len() {
        if n >= units { return i; }
        var w = 0;
        let r = runeAt(line, i, ref w);
        if r >= 65536 { n += 2; } else { n += 1; }
        i += w;
    }
    line.len()
}

// byteToUnits converts a byte column of line to the client's units.
fn byteToUnits(view str line, int b0, bool utf8) : int {
    var b = b0;
    if b > line.len() { b = line.len(); }
    if b < 0 { b = 0; }
    if utf8 { return b; }
    var n = 0;
    var i = 0;
    while i < b {
        // utf8.DecodeRuneInString on line[:b]
        var w = 0;
        var r = runeAt(line, i, ref w);
        if i + w > b {
            w = 1;
            r = 65533;
        }
        if r >= 65536 { n += 2; } else { n += 1; }
        i += w;
    }
    n
}

fn isIdentByte(int c) : bool { c == 95 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c >= 128 }

fn isIdentStartByte(int c) : bool { c == 95 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c >= 128 }
