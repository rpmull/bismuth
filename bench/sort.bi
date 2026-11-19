fn main() {
    let n = 5000000;
    var xs = List<int>.withCapacity(n);
    var u64 x = 88172645463325252;
    for i in 0..n {
        x = x ^ (x << 13); x = x ^ (x >> 7); x = x ^ (x << 17);
        ref xs.push(int(x >> 20));
    }
    ref xs.sort();
    var u64 h = 0;
    for v in xs { h = h * 31 + u64.wrap(v); }
    print("{xs[0]} {xs[n - 1]} {h}");
}
