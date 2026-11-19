fn main() {
    var total = 0;
    var b = StrBuf.new();
    for i in 0..2000000 {
        let s = "item-{i}";
        total += s.len;
        if s.endsWith("7") { ref b.write(s); ref b.write(","); }
    }
    let joined = ref b.take();
    let parts = joined.split(",");
    var h = 0;
    for p in parts { h += p.len; }
    print("{total} {parts.len} {h}");
}
