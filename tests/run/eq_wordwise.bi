// The generated == of integer data compares the bytes as words (8, 4, 2
// and 1 at a time, memcmp for a long run): each case here flips every byte
// or field in turn and must see the difference, and data with floats,
// padding, strings or nullables between the integers keeps its own
// comparison (padding bytes never count, -0.0 == 0.0, a NaN differs from
// itself).
import std.collections;
struct B1 { [1]u8 b; }

fn check1() : int {
    var bad = 0;
    var a = B1 { b: [0u8; 1] };
    for i in 0..1 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..1 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B2 { [2]u8 b; }

fn check2() : int {
    var bad = 0;
    var a = B2 { b: [0u8; 2] };
    for i in 0..2 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..2 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B3 { [3]u8 b; }

fn check3() : int {
    var bad = 0;
    var a = B3 { b: [0u8; 3] };
    for i in 0..3 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..3 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B4 { [4]u8 b; }

fn check4() : int {
    var bad = 0;
    var a = B4 { b: [0u8; 4] };
    for i in 0..4 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..4 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B5 { [5]u8 b; }

fn check5() : int {
    var bad = 0;
    var a = B5 { b: [0u8; 5] };
    for i in 0..5 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..5 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B6 { [6]u8 b; }

fn check6() : int {
    var bad = 0;
    var a = B6 { b: [0u8; 6] };
    for i in 0..6 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..6 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B7 { [7]u8 b; }

fn check7() : int {
    var bad = 0;
    var a = B7 { b: [0u8; 7] };
    for i in 0..7 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..7 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B8 { [8]u8 b; }

fn check8() : int {
    var bad = 0;
    var a = B8 { b: [0u8; 8] };
    for i in 0..8 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..8 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B9 { [9]u8 b; }

fn check9() : int {
    var bad = 0;
    var a = B9 { b: [0u8; 9] };
    for i in 0..9 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..9 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B11 { [11]u8 b; }

fn check11() : int {
    var bad = 0;
    var a = B11 { b: [0u8; 11] };
    for i in 0..11 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..11 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B12 { [12]u8 b; }

fn check12() : int {
    var bad = 0;
    var a = B12 { b: [0u8; 12] };
    for i in 0..12 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..12 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B13 { [13]u8 b; }

fn check13() : int {
    var bad = 0;
    var a = B13 { b: [0u8; 13] };
    for i in 0..13 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..13 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B15 { [15]u8 b; }

fn check15() : int {
    var bad = 0;
    var a = B15 { b: [0u8; 15] };
    for i in 0..15 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..15 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B16 { [16]u8 b; }

fn check16() : int {
    var bad = 0;
    var a = B16 { b: [0u8; 16] };
    for i in 0..16 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..16 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B17 { [17]u8 b; }

fn check17() : int {
    var bad = 0;
    var a = B17 { b: [0u8; 17] };
    for i in 0..17 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..17 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B23 { [23]u8 b; }

fn check23() : int {
    var bad = 0;
    var a = B23 { b: [0u8; 23] };
    for i in 0..23 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..23 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B24 { [24]u8 b; }

fn check24() : int {
    var bad = 0;
    var a = B24 { b: [0u8; 24] };
    for i in 0..24 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..24 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B31 { [31]u8 b; }

fn check31() : int {
    var bad = 0;
    var a = B31 { b: [0u8; 31] };
    for i in 0..31 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..31 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B32 { [32]u8 b; }

fn check32() : int {
    var bad = 0;
    var a = B32 { b: [0u8; 32] };
    for i in 0..32 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..32 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B33 { [33]u8 b; }

fn check33() : int {
    var bad = 0;
    var a = B33 { b: [0u8; 33] };
    for i in 0..33 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..33 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B63 { [63]u8 b; }

fn check63() : int {
    var bad = 0;
    var a = B63 { b: [0u8; 63] };
    for i in 0..63 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..63 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B64 { [64]u8 b; }

fn check64() : int {
    var bad = 0;
    var a = B64 { b: [0u8; 64] };
    for i in 0..64 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..64 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B65 { [65]u8 b; }

fn check65() : int {
    var bad = 0;
    var a = B65 { b: [0u8; 65] };
    for i in 0..65 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..65 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
struct B100 { [100]u8 b; }

fn check100() : int {
    var bad = 0;
    var a = B100 { b: [0u8; 100] };
    for i in 0..100 { a.b[i] = u8.wrap(i * 37 + 1); }
    var c = a;
    if !(a == c) || a != c || !(a.b == c.b) { bad += 1; }
    for i in 0..100 {
        c = a;
        c.b[i] = c.b[i] ^ 0x80;
        if a == c || !(a != c) || a.b == c.b { bad += 1; }
    }
    bad
}
enum Kind { Red, Green, Blue }
distinct type Id = u32;
type Pct = i16 in 0..=100;

// 24 bytes, no padding
struct Key {
    i32 a;
    i32 b;
    u16 c;
    u16 d;
    u32 e;
    int f;
}

// every kind of plain scalar, packed without gaps: 1 + 1 + 2 + 4 + 4 + 4 + 8 + 8
struct Scalars {
    bool flag;
    u8 small;
    Pct pct;
    char ch;
    Kind kind;
    Id id;
    i64 big;
    *u8 p;
}

// padding after a and at the end: those bytes never count
struct Padded {
    u8 a;
    int b;
    u16 c;
}

// integers on both sides of a float and a string
struct Mixed {
    i32 a;
    i32 b;
    f32 x;
    u16 c;
    u16 d;
    str name;
    i64 e;
    i64 f;
    int? maybe = null;
    u8 g;
    u8 h;
}

struct Inner {
    u16 lo;
    u16 hi;
    i32 mid;
}

struct Outer {
    Inner first;
    [3]Inner rest;
    u64 tail;
}

struct Floats {
    f32 x;
    i32 n;
    f64 y;
}

enum Shape {
    Dot,
    Box(i32 w, i32 h, i64 depth),
    Tag(u8 t),
    Named(str name, i32 a, i32 b),
}

fn keyChecks() : int {
    var bad = 0;
    let k = Key { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6 };
    var o = k;
    if !(k == o) { bad += 1; }
    o = k; o.a = -1;
    if k == o { bad += 1; }
    o = k; o.b = 0x01000002;
    if k == o { bad += 1; }
    o = k; o.c = 0x0103;
    if k == o { bad += 1; }
    o = k; o.d = 0;
    if k == o { bad += 1; }
    o = k; o.e = 0x80000005;
    if k == o { bad += 1; }
    o = k; o.f = 6 + (1 << 56);
    if k == o { bad += 1; }
    bad
}

fn scalarChecks() : int {
    var bad = 0;
    var u8 target = 7;
    var u8 other = 7;
    let s = Scalars { flag: true, small: 200, pct: 50, ch: 'x', kind: .Green, id: 9, big: -5, p: unsafe { mem.addr(target) } };
    var o = s;
    if !(s == o) { bad += 1; }
    o = s; o.flag = false;
    if s == o { bad += 1; }
    o = s; o.small = 201;
    if s == o { bad += 1; }
    o = s; o.pct = 51;
    if s == o { bad += 1; }
    o = s; o.ch = 'y';
    if s == o { bad += 1; }
    o = s; o.kind = .Blue;
    if s == o { bad += 1; }
    o = s; o.id = 10;
    if s == o { bad += 1; }
    o = s; o.big = 5;
    if s == o { bad += 1; }
    o = s; o.p = unsafe { mem.addr(other) };
    if s == o { bad += 1; }
    bad
}

fn paddedChecks() : int {
    var bad = 0;
    var a = Padded { a: 1, b: 2, c: 3 };
    var b = Padded { a: 1, b: 2, c: 3 };
    unsafe {
        // different bytes in the padding of each
        let pa = mem.cast<u8>(mem.addr(a));
        let pb = mem.cast<u8>(mem.addr(b));
        for i in 1..8 { pa[i] = 0xAA; pb[i] = 0x55; }
        for i in 18..24 { pa[i] = 0x11; pb[i] = 0xEE; }
    }
    if !(a == b) { bad += 1; }
    b.c = 4;
    if a == b { bad += 1; }
    b.c = 3; b.a = 9;
    if a == b { bad += 1; }
    let (u8, u16) t = (1, 2);
    var (u8, u16) u = (1, 2);
    unsafe {
        let pu = mem.cast<u8>(mem.addr(u));
        pu[1] = 0x77;
    }
    if !(t == u) { bad += 1; }
    u.1 = 3;
    if t == u { bad += 1; }
    bad
}

fn mixedChecks() : int {
    var bad = 0;
    let m = Mixed { a: 1, b: 2, x: 0.0, c: 3, d: 4, name: "one", e: 5, f: 6, g: 7, h: 8 };
    var o = m;
    if !(m == o) { bad += 1; }
    o.x = -0.0;
    if !(m == o) { bad += 1; }
    o.name = "o{"ne"}";
    if !(m == o) { bad += 1; }
    o = m; o.a = 9;
    if m == o { bad += 1; }
    o = m; o.b = 9;
    if m == o { bad += 1; }
    o = m; o.x = 1.0;
    if m == o { bad += 1; }
    o = m; o.c = 9;
    if m == o { bad += 1; }
    o = m; o.d = 9;
    if m == o { bad += 1; }
    o = m; o.name = "two";
    if m == o { bad += 1; }
    o = m; o.e = 9;
    if m == o { bad += 1; }
    o = m; o.f = 9;
    if m == o { bad += 1; }
    o = m; o.maybe = 0;
    if m == o { bad += 1; }
    o = m; o.g = 9;
    if m == o { bad += 1; }
    o = m; o.h = 9;
    if m == o { bad += 1; }
    var zero = 0.0;
    let nan = zero / zero;
    let f = Floats { x: nan, n: 1, y: 2.0 };
    let g = f;
    if f == g { bad += 1; }
    let p = Floats { x: 0.0, n: 1, y: -0.0 };
    let q = Floats { x: -0.0, n: 1, y: 0.0 };
    if !(p == q) { bad += 1; }
    bad
}

fn nestedChecks() : int {
    var bad = 0;
    let i = Inner { lo: 1, hi: 2, mid: 3 };
    let a = Outer { first: i, rest: [i, i, i], tail: 4 };
    var b = a;
    if !(a == b) { bad += 1; }
    b = a; b.first.hi = 9;
    if a == b { bad += 1; }
    b = a; b.rest[0].lo = 9;
    if a == b { bad += 1; }
    b = a; b.rest[1].mid = 9;
    if a == b { bad += 1; }
    b = a; b.rest[2].hi = 9;
    if a == b { bad += 1; }
    b = a; b.tail = 9;
    if a == b { bad += 1; }
    var [100]i32 xs = [0i32; 100];
    for k in 0..100 { xs[k] = i32(k * k); }
    var ys = xs;
    if !(xs == ys) { bad += 1; }
    for k in 0..100 {
        ys = xs;
        ys[k] = ys[k] + 1;
        if xs == ys { bad += 1; }
    }
    let (i32, i32, i64) t = (1, 2, 3);
    var u = t;
    if !(t == u) { bad += 1; }
    u.0 = 0;
    if t == u { bad += 1; }
    u = t; u.1 = 0;
    if t == u { bad += 1; }
    u = t; u.2 = 0;
    if t == u { bad += 1; }
    bad
}

fn enumChecks() : int {
    var bad = 0;
    let a = Shape.Box(1, 2, 3);
    if !(a == Shape.Box(1, 2, 3)) { bad += 1; }
    if a == Shape.Box(9, 2, 3) || a == Shape.Box(1, 9, 3) || a == Shape.Box(1, 2, 9) || a == Shape.Dot { bad += 1; }
    if !(Shape.Tag(5) == Shape.Tag(5)) || Shape.Tag(5) == Shape.Tag(6) { bad += 1; }
    let n = Shape.Named("n", 1, 2);
    if !(n == Shape.Named("n", 1, 2)) || n == Shape.Named("m", 1, 2) || n == Shape.Named("n", 0, 2) || n == Shape.Named("n", 1, 0) { bad += 1; }
    // a Box left in a value that then holds a Tag: the old payload bytes do not count
    var x = Shape.Box(7, 7, 7);
    x = Shape.Tag(5);
    var y = Shape.Box(8, 8, 8);
    y = Shape.Tag(5);
    if !(x == y) { bad += 1; }
    bad
}

fn mapChecks() : int {
    var bad = 0;
    var m = Map<Key, int>();
    for i in 0..200 {
        ref m.set(Key { a: i32(i), b: i32(i % 7), c: u16(i % 5), d: 1, e: u32(i * 3), f: i * 1000003 }, i);
    }
    for i in 0..200 {
        let got = m.get(Key { a: i32(i), b: i32(i % 7), c: u16(i % 5), d: 1, e: u32(i * 3), f: i * 1000003 });
        if (got ?? -1) != i { bad += 1; }
        if m.has(Key { a: i32(i), b: i32(i % 7), c: u16(i % 5), d: 2, e: u32(i * 3), f: i * 1000003 }) { bad += 1; }
    }
    var seen = collections.Set<B32>();
    var d = B32 { b: [0u8; 32] };
    for i in 0..32 {
        d.b[i] = 1;
        ref seen.add(d);
    }
    if seen.len() != 32 || !seen.has(d) { bad += 1; }
    d.b[31] = 2;
    if seen.has(d) { bad += 1; }
    let List<B5> fives = [B5 { b: [1, 2, 3, 4, 5] }, B5 { b: [1, 2, 3, 4, 6] }];
    if (fives.indexOf(B5 { b: [1, 2, 3, 4, 6] }) ?? -1) != 1 || fives.contains(B5 { b: [1, 2, 3, 5, 5] }) { bad += 1; }
    bad
}

fn main() {
    var bytes = 0;
    bytes += check1();
    bytes += check2();
    bytes += check3();
    bytes += check4();
    bytes += check5();
    bytes += check6();
    bytes += check7();
    bytes += check8();
    bytes += check9();
    bytes += check11();
    bytes += check12();
    bytes += check13();
    bytes += check15();
    bytes += check16();
    bytes += check17();
    bytes += check23();
    bytes += check24();
    bytes += check31();
    bytes += check32();
    bytes += check33();
    bytes += check63();
    bytes += check64();
    bytes += check65();
    bytes += check100();
    print("byte arrays: {bytes} wrong");
    print("keys: {keyChecks()} wrong");
    print("scalars: {scalarChecks()} wrong");
    print("padding: {paddedChecks()} wrong");
    print("mixed: {mixedChecks()} wrong");
    print("nested: {nestedChecks()} wrong");
    print("enums: {enumChecks()} wrong");
    print("maps: {mapChecks()} wrong");
}
