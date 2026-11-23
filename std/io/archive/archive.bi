// archive: what std.io.archive.zip and std.io.archive.tar share. cleanPath
// turns an entry's name into a relative path that stays inside the folder
// it is unpacked to, which is what a caller needs to refuse path
// traversal ("zip slip"):
//
//   let rel = archive.cleanPath(entry.name)?;    // "a/b.txt", or a PathError
//   fs.writeBytes("{dest}/{rel}", bytes)?;

// PathError is why cleanPath refused a name.
enum PathError {
    Empty,       // nothing left once "." and empty parts are dropped: "", ".", "./"
    Absolute,    // a root, drive or share: "/x", "\x", "C:x", "//host/share"
    Parent,      // a ".." part (or one of dots and spaces Windows could read as it)
    BadChar,     // a NUL or other control character, or ':' (a drive or an NTFS stream)
}

// cleanPath normalizes an archive entry's name to a relative path with "/"
// between its parts: "\" counts as "/", and empty and "." parts are
// dropped, as is a trailing "/". It refuses absolute paths, drive letters,
// ".." parts and control characters, so joining the result to a folder
// never leaves that folder (links inside the folder are the caller's to
// refuse: archives report them, never follow them).
fn cleanPath(view str name) : str ! PathError {
    let n = name.len();
    if n == 0 { return PathError.Empty; }
    let c0 = name.byteAt(0);
    if c0 == 47 || c0 == 92 { return PathError.Absolute; }
    if n >= 2 && name.byteAt(1) == 58 && isAsciiLetter(c0) { return PathError.Absolute; }
    var out = StrBuf.withCapacity(n);
    var start = 0;
    var i = 0;
    while i <= n {
        let c = i < n ? name.byteAt(i) : u8(47);
        if c < 32 || c == 127 { return PathError.BadChar; }
        if c == 58 { return PathError.BadChar; }
        if c == 47 || c == 92 {
            if i > start {
                let part = name.sub(start, i);
                if part != "." {
                    if dotsAndSpaces(part) { return PathError.Parent; }
                    if out.len() > 0 { ref out.writeByte(47); }
                    ref out.write(part);
                }
            }
            start = i + 1;
        }
        i += 1;
    }
    if out.len() == 0 { return PathError.Empty; }
    ref out.take()
}

fn isAsciiLetter(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }

// dotsAndSpaces: "..", "...", ". ." and the like, which are ".." on
// Windows once its trailing dots and spaces are trimmed.
fn dotsAndSpaces(view str part) : bool {
    var dots = 0;
    for i in 0..part.len() {
        let c = part.byteAt(i);
        if c == 46 {
            dots += 1;
        } else if c != 32 {
            return false;
        }
    }
    dots >= 2
}

// decodeName makes a str of a name's raw bytes: as UTF-8 when they are
// valid UTF-8, otherwise byte by byte as code page 437 (zip's legacy
// encoding) when cp437 is set, or Latin-1 (tar) when not.
fn decodeName(Slice<u8> b, bool cp437 = false) : str unsafe {
    if validUtf8(b.data(), b.len()) { return core.strFromBytes(b.data(), b.len()); }
    var out = StrBuf.withCapacity(b.len() * 2);
    var table = List<char>();
    if cp437 {
        for ch in CP437_HIGH.chars() { ref table.push(ch); }
    }
    for c in b {
        if c < 0x80 {
            ref out.writeByte(c);
        } else if cp437 {
            ref out.writeChar(table[int(c) - 128]);
        } else {
            ref out.writeChar(char(u32(c)));
        }
    }
    ref out.take()
}

// the characters of code page 437's bytes 0x80 to 0xFF
const CP437_HIGH = "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{a0}";

// validUtf8 checks that n bytes at p are well-formed UTF-8 (no overlong
// forms, surrogates or code points past U+10FFFF).
fn validUtf8(*u8 p, int n) : bool unsafe {
    var i = 0;
    while i < n {
        let c = p[i];
        if c < 0x80 {
            i += 1;
            continue;
        }
        if c < 0xC2 || c > 0xF4 { return false; }
        if c < 0xE0 {
            if i + 1 >= n || (p[i + 1] & 0xC0) != 0x80 { return false; }
            i += 2;
            continue;
        }
        if c < 0xF0 {
            if i + 2 >= n { return false; }
            let c1 = p[i + 1];
            if (c1 & 0xC0) != 0x80 || (p[i + 2] & 0xC0) != 0x80 { return false; }
            if c == 0xE0 && c1 < 0xA0 { return false; }
            if c == 0xED && c1 >= 0xA0 { return false; }
            i += 3;
            continue;
        }
        if i + 3 >= n { return false; }
        let c1 = p[i + 1];
        if (c1 & 0xC0) != 0x80 || (p[i + 2] & 0xC0) != 0x80 || (p[i + 3] & 0xC0) != 0x80 { return false; }
        if c == 0xF0 && c1 < 0x90 { return false; }
        if c == 0xF4 && c1 >= 0x90 { return false; }
        i += 4;
    }
    true
}
