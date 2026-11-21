// for loops unpack tuples as let (a, b) = t does (#119)
fn main() {
    let List<(str, int)> pairs = [("a", 1), ("bb", 2), ("ccc", 3)];
    for (k, v) in pairs { print("{k}={v}"); }
    for i, (k, v) in pairs { print("{i}: {k} {v}"); }
    for (k, v) in pairs {
        for (k2, v2) in pairs { if v < v2 { print("{k} < {k2}"); } }
    }
    let List<(int, f64, bool)> t3 = [(1, 2.5, true), (2, 0.5, false)];
    var f64 sum = 0.0;
    for (a, b, c) in t3 { if c { sum += f64(a) * b; } }
    print("{sum}");
    var m = Map<str, int>();
    for (k, v) in pairs { ref m.set(k, v * 10); }
    print("{m.get("bb")}");
}
