fn main() {
    var m = Map<int, int>.new();
    let n = 2000000;
    var i = 0;
    while i < n { ref m.set(i * 7919 % 4000037, i); i += 1; }
    var s = 0;
    i = 0;
    while i < n * 2 { s += m.get(i) ?? 1; i += 1; }
    print("{m.len} {s}");
}
