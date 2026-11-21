// A str? (or char?) inside a struct, enum, tuple, list or map is quoted as
// a str there is; on its own it prints unquoted, as a str does (#163).

struct P {
    str a;
    str? b;
    List<str?> c;
    (str?, int) d;
    char? e;
}

enum E { V(str? s), W(int n, str? t) }

fn main() {
    var c = List<str?>.new();
    ref c.push("x");
    ref c.push(null);
    let p = P { a: "a", b: "b", c: c, d: ("top", 1), e: 'q' };
    print("{p}");
    let none = P { a: "a", b: null, c: List<str?>.new(), d: (null, 2), e: null };
    print("{none}");
    print("{E.V("e")} {E.V(null)} {E.W(3, "t")}");
    var m = Map<str, str?>.new();
    ref m.set("k", "v");
    print("{m}");
    let str? s = "plain";
    let str? n = null;
    let char? ch = 'z';
    print("{s} {n} {ch}");
    let t = (s, n);
    print("{t}");
}
