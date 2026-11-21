// strs.bi in the self-hosted subset: endsWith and split written out.
fn main() {
    var total = 0;
    var b = StrBuf.new();
    for i in 0..2000000 {
        let s = "item-{i}";
        total += s.len();
        if s.byteAt(s.len() - 1) == 55 {
            ref b.write(s);
            ref b.write(",");
        }
    }
    let joined = b.str();
    var parts = List<str>();
    var st = 0;
    var i = 0;
    while i <= joined.len() {
        if i == joined.len() || joined.byteAt(i) == 44 {
            ref parts.push(joined.sub(st, i));
            st = i + 1;
        }
        i += 1;
    }
    var h = 0;
    for p in parts { h += p.len(); }
    print("{total} {parts.len()} {h}");
}
