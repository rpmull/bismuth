// A match of an integer on literal patterns lowers to one switch (a jump
// table when the values are dense): several literals per arm, a last `_`,
// negative and small types, arms with values and blocks, the match as a
// function's result and as the step of a state machine.

struct Pair { int a; str b; }

fn name(int x) : str {
    match x {
        0 => "zero",
        1 | 2 => "small",
        3 => "three",
        -1 => "minus one",
        100 => "hundred",
        _ => "other",
    }
}

fn pair(i32 x) : Pair {
    match x {
        -2 => Pair { a: -2, b: "neg" },
        5 => Pair { a: 5, b: "five" },
        6 | 7 | 8 => {
            let n = int(x) * 10;
            Pair { a: n, b: "many" }
        },
        9 => Pair { a: 9, b: "nine" },
        _ => Pair { a: 0, b: "none" },
    }
}

fn kind(u8 b) : int {
    var r = 0;
    match b {
        0 => { r = 1; },
        9 | 10 | 13 => { r = 2; },
        32 => { r = 3; },
        255 => { r = 4; },
        _ => { r = 5; },
    }
    r
}

// a state machine as C transpiled to Bismuth writes it
fn collatzSteps(int start) : int {
    var st = 0;
    var n = start;
    var steps = 0;
    loop {
        match st {
            0 => {
                if n == 1 { st = 3; continue; }
                st = if n % 2 == 0 { 1 } else { 2 };
                continue;
            },
            1 => {
                n = n / 2;
                steps += 1;
                st = 0;
                continue;
            },
            2 => {
                n = 3 * n + 1;
                steps += 1;
                st = 0;
                continue;
            },
            3 => { break; },
            _ => { panic("bad state {st}"); },
        }
    }
    steps
}

fn main() {
    for x in [-3, -1, 0, 1, 2, 3, 4, 100, 101] { print("{x}: {name(x)}"); }
    for x in [-2, 5, 6, 8, 9, 10] {
        let p = pair(i32(x));
        print("{p.a} {p.b}");
    }
    var List<int> ks = [];
    for b in [0, 9, 10, 13, 32, 200, 255] { ref ks.push(kind(u8(b))); }
    print("{ks}");
    print("{collatzSteps(27)} {collatzSteps(1)}");
}
