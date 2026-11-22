// A map whose keys come and go keeps working, and keeps its size: a
// table full of deleted slots is rehashed at the same size instead of
// doubling at every rehash (it once reached 148 MB for 1000 entries).
fn main() {
    var m = Map<int, int>();
    for i in 0..1000 { ref m.set(i, i * 2); }
    for i in 1000..2000000 {
        ref m.set(i, i * 2);
        let old = ref m.remove(i - 1000);
        assert((old ?? -1) == (i - 1000) * 2, "removed the wrong value");
    }
    var sum = 0;
    for k, v in m {
        assert(v == k * 2, "wrong value");
        sum += k;
    }
    print("{m.len()} {sum} {m.get(1999999) ?? -1} {m.has(1998999)} {m.has(1999000)}");
    // grows as before when the entries themselves fill it
    var g = Map<str, int>();
    for i in 0..5000 { ref g.set("k{i}", i); }
    for i in 0..2500 { let _ = ref g.remove("k{i * 2}"); }
    for i in 0..2500 { ref g.set("n{i}", i); }
    print("{g.len()} {g.get("k1") ?? -1} {g.get("k2") ?? -1} {g.get("n2499") ?? -1}");
}
