// A string compared with a short literal is compared as words, inline
// (mopt.combine.compareBytes): every length up to and past what it takes,
// with a difference at each byte, both ways round and through startsWith,
// endsWith and find.
@noinline fn id(view str s) : str { s.sub(0, s.len()) }

@noinline fn is1(view str s) : int { (s == "a" ? 1 : 0) + ("a" != s ? 2 : 0) + (s.startsWith("a") ? 4 : 0) + (s.endsWith("a") ? 8 : 0) + (s.contains("a") ? 16 : 0) }
@noinline fn is2(view str s) : int { (s == "qq" ? 1 : 0) + ("qq" != s ? 2 : 0) + (s.startsWith("qq") ? 4 : 0) + (s.endsWith("qq") ? 8 : 0) + (s.contains("qq") ? 16 : 0) }
@noinline fn is3(view str s) : int { (s == "aé" ? 1 : 0) + ("aé" != s ? 2 : 0) + (s.startsWith("aé") ? 4 : 0) + (s.endsWith("aé") ? 8 : 0) + (s.contains("aé") ? 16 : 0) }
@noinline fn is4(view str s) : int { (s == "aé3" ? 1 : 0) + ("aé3" != s ? 2 : 0) + (s.startsWith("aé3") ? 4 : 0) + (s.endsWith("aé3") ? 8 : 0) + (s.contains("aé3") ? 16 : 0) }
@noinline fn is5(view str s) : int { (s == "aé3#" ? 1 : 0) + ("aé3#" != s ? 2 : 0) + (s.startsWith("aé3#") ? 4 : 0) + (s.endsWith("aé3#") ? 8 : 0) + (s.contains("aé3#") ? 16 : 0) }
@noinline fn is7(view str s) : int { (s == "aé3#xY" ? 1 : 0) + ("aé3#xY" != s ? 2 : 0) + (s.startsWith("aé3#xY") ? 4 : 0) + (s.endsWith("aé3#xY") ? 8 : 0) + (s.contains("aé3#xY") ? 16 : 0) }
@noinline fn is8(view str s) : int { (s == "aé3#xYz" ? 1 : 0) + ("aé3#xYz" != s ? 2 : 0) + (s.startsWith("aé3#xYz") ? 4 : 0) + (s.endsWith("aé3#xYz") ? 8 : 0) + (s.contains("aé3#xYz") ? 16 : 0) }
@noinline fn is9(view str s) : int { (s == "aé3#xYz0" ? 1 : 0) + ("aé3#xYz0" != s ? 2 : 0) + (s.startsWith("aé3#xYz0") ? 4 : 0) + (s.endsWith("aé3#xYz0") ? 8 : 0) + (s.contains("aé3#xYz0") ? 16 : 0) }
@noinline fn is12(view str s) : int { (s == "aé3#xYz0-9_" ? 1 : 0) + ("aé3#xYz0-9_" != s ? 2 : 0) + (s.startsWith("aé3#xYz0-9_") ? 4 : 0) + (s.endsWith("aé3#xYz0-9_") ? 8 : 0) + (s.contains("aé3#xYz0-9_") ? 16 : 0) }
@noinline fn is15(view str s) : int { (s == "aé3#xYz0-9_;AB" ? 1 : 0) + ("aé3#xYz0-9_;AB" != s ? 2 : 0) + (s.startsWith("aé3#xYz0-9_;AB") ? 4 : 0) + (s.endsWith("aé3#xYz0-9_;AB") ? 8 : 0) + (s.contains("aé3#xYz0-9_;AB") ? 16 : 0) }
@noinline fn is16(view str s) : int { (s == "aé3#xYz0-9_;ABC" ? 1 : 0) + ("aé3#xYz0-9_;ABC" != s ? 2 : 0) + (s.startsWith("aé3#xYz0-9_;ABC") ? 4 : 0) + (s.endsWith("aé3#xYz0-9_;ABC") ? 8 : 0) + (s.contains("aé3#xYz0-9_;ABC") ? 16 : 0) }
@noinline fn is17(view str s) : int { (s == "aé3#xYz0-9_;ABCD" ? 1 : 0) + ("aé3#xYz0-9_;ABCD" != s ? 2 : 0) + (s.startsWith("aé3#xYz0-9_;ABCD") ? 4 : 0) + (s.endsWith("aé3#xYz0-9_;ABCD") ? 8 : 0) + (s.contains("aé3#xYz0-9_;ABCD") ? 16 : 0) }

// each: f for s, and how often it is as for s with one byte changed
fn each(str s, fn(view str) : int f) {
    var changed = 0;
    for i in 0..s.len() {
        var b = s.bytes().toList();
        b[i] = b[i] ^ 1;
        unsafe {
            let t = core.strFromBytes(b.asSlice().data(), b.len());
            changed += f(t);
        }
    }
    print("{s.len()}: {f(s)} {f(id("{s}!"))} {f(id("!{s}"))} {f(id("-{s}-"))} {changed} {f("")}");
}

// a store between the comparison and what it compares is not moved over it
@noinline fn order(ref List<u8> b) : int unsafe {
    let p = b.asSlice().data();
    let same = core.bytesEq(p, core.strData("abc"), 3);
    b[1] = 0;
    let after = core.bytesEq(p, core.strData("abc"), 3);
    (same ? 1 : 0) + (after ? 2 : 0)
}

// the length known from the branch, in blocks past a loop and a phi
@noinline fn known(view str s) : int {
    var n = s.len();
    if n == 4 {
        for i in 0..3 { n += s.len(); }
        return n + (s == "four" ? 100 : 0);
    }
    n != 5 ? n : n * 10 + s.len()
}

fn main() {
    each("a", is1);
    each("qq", is2);
    each("aé", is3);
    each("aé3", is4);
    each("aé3#", is5);
    each("aé3#xY", is7);
    each("aé3#xYz", is8);
    each("aé3#xYz0", is9);
    each("aé3#xYz0-9_", is12);
    each("aé3#xYz0-9_;AB", is15);
    each("aé3#xYz0-9_;ABC", is16);
    each("aé3#xYz0-9_;ABCD", is17);
    var List<u8> b = [97, 98, 99];
    print("{order(ref b)} {known("four")} {known("fivee")} {known("sixsix")} {known(id("fout"))}");
}
