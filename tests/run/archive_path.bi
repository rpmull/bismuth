// std.io.archive.cleanPath: entry names cleaned to relative paths, and the
// absolute, drive, ".." and control-character ones refused.
import std.io.archive;

fn errName(archive.PathError e) : str {
    match e {
        Empty => "Empty",
        Absolute => "Absolute",
        Parent => "Parent",
        BadChar => "BadChar",
    }
}

// shown prints a name with its control characters as \xNN.
fn shown(view str s) : str {
    var b = StrBuf.new();
    for i in 0..s.len() {
        let c = s.byteAt(i);
        if c < 32 || c == 127 {
            ref b.write("\\x{c:02x}");
        } else {
            ref b.writeByte(c);
        }
    }
    ref b.take()
}

fn main() {
    let List<str> names = [
        "a/b.txt", "./a//b/./c", "dir/", "a\\b\\c.txt", "ünï/€.txt", ".hidden/x", "a/./", "a/...b", "a b/c d",
        "", ".", "./", "//",
        "/etc/passwd", "\\server\\share", "//host/share", "C:\\Windows", "c:x", "x:y",
        "../x", "a/../../x", "a/..", "a/..\\b", "...", "a/... /b", "a/.. /b",
        "ab:c", "a\u{0}b", "tab\there", "line\nbreak", "del\u{7f}",
    ];
    for n in names {
        match archive.cleanPath(n) {
            Ok(p) => print("[{shown(n)}] -> [{p}]"),
            Err(e) => print("[{shown(n)}] -> {errName(e)}"),
        }
    }
}
