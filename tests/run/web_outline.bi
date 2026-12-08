// On the web target the body of each outermost loop holding other loops,
// in a function that runs once, becomes a function of its own (#780): its
// values read from outside, its edges out (back to the loop, a break out
// of the loop, a return from inside it) and the values used after it all
// cross that call. The output is the same on every target.
fn search(int n) : int {
    for i in 0..n {
        for j in 0..n {
            if i * j == 42 { return i * 100 + j; }
        }
    }
    -1
}

fn main() {
    var total = 0;
    var last = "";
    var hits = List<int>();
    for i in 0..20 {
        if i % 7 == 3 { continue; }
        var row = 0;
        for j in 0..i {
            row += j * i;
            if row > 900 { break; }
        }
        total += row;
        last = "row {i}: {row}";
        if total > 20000 { break; }
        for k in 0..3 { ref hits.push(i * 3 + k); }
    }
    print("{total} {last} {hits.len()} {hits[hits.len() - 1]}");
    print("{search(10)} {search(5)}");
    // a loop whose body ends the program's work early
    var found = -1;
    var f64 acc = 0.0;
    for a in 1..50 {
        for b in 1..50 {
            acc += f64(a) / f64(b);
            if a * a + b * b == 25 * 25 && found < 0 { found = a * 1000 + b; }
        }
        if found >= 0 { break; }
    }
    print("{found} {acc:.3}");
}
