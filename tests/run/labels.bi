// Labelled loops and blocks with break and continue to a label, and goto
// to a mark ahead in the same or an enclosing block (#799): the jumps run
// the defers and drops of the scopes they leave.

fn find(List<List<int>> g, int want) : str {
    var r = "none";
    outer: for i, row in g {
        for j, v in row {
            if v < 0 { continue outer; }
            if v == want {
                r = "{i},{j}";
                break outer;
            }
        }
    }
    r
}
fn classify(int x) : str {
    var s = StrBuf.new();
    if x < 0 { goto negative; }
    ref s.write("non-negative ");
    if x == 0 { goto done; }
    ref s.write("positive ");
    goto done;
    negative:
        ref s.write("negative ");
    done:
        ref s.write("end");
    s.str()
}
fn blockExit(int x) : int {
    var r = 0;
    check: {
        if x > 10 { break check; }
        r += 1;
        if x > 5 { break check; }
        r += 10;
    }
    r
}
fn labels() {
    let List<List<int>> g = [[1, 2], [-1, 7], [3, 7]];
    print("{find(g, 7)} {find(g, 9)}");
    print("{classify(-3)} | {classify(0)} | {classify(4)}");
    print("{blockExit(1)} {blockExit(7)} {blockExit(20)}");
    var n = 0;
    spin: loop {
        n += 1;
        if n < 5 { continue spin; }
        break spin;
    }
    print("{n}");
}

struct Noisy {
    str name;
}
fn consume(Noisy n) { print("consumed {n.name.len()}"); }
fn run(int mode) {
    let a = Noisy { name: "a{mode}".repeat(40) };
    {
        let b = Noisy { name: "b{mode}".repeat(40) };
        defer print("defer in block {mode}");
        if mode == 1 { goto skip; }
        consume(a);
    }
    print("after block {mode}");
    skip:
        print("at skip {mode}");
    outer: for i in 0..3 {
        let c = Noisy { name: "c{i}".repeat(40) };
        for j in 0..3 {
            let d = Noisy { name: "d{i}{j}".repeat(40) };
            if j == 1 && mode == 1 { continue outer; }
            if j == 1 { break outer; }
        }
    }
    done: {
        let e = Noisy { name: "e".repeat(80) };
        if mode == 1 { break done; }
        print("not left {mode}");
    }
    print("end {mode}");
}
fn drops() {
    run(0);
    run(1);
}

fn main() {
    labels();
    drops();
}
