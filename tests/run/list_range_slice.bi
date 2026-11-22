// xs[a..b] is xs.sub(a, b), and xs[a..=b] is xs.sub(a, b + 1) (#260)
fn main() {
    var List<int> xs = [10, 20, 30, 40, 50];
    let s = xs[1..3];
    print("{s.len()} {s[0]} {s[1]}");
    let t = xs[1..=3];
    print("{t.len()} {t[2]}");
    let sl = xs.asSlice();
    let u = sl[2..5];
    print("{u.len()} {u[2]}");
    let str h = "bismuth";
    print("{h[2..5]} {h[0..=1]}");
    var n = 0;
    for x in xs[3..5] { n += x; }
    print("{n}");
}
