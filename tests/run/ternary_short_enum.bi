// `c ? .A : .B`: shorthand enum values in a ternary (not a try then a
// field), and blocking with a void function (#250)

enum E { A, B }

fn pick(bool c) : E { c ? .A : .B }

enum Bad { Empty }

fn word(str s) : str ! Bad {
    if s == "" { return Bad.Empty; }
    s
}

// `x?` with the method chain on the next line stays a try
fn chained(str s) : int ! Bad {
    let n = word(s)?
        .len();
    n
}

fn work() : int {
    blocking(() => print("void in a task"));
    blocking(() => 20) + 1
}

fn main() {
    let c = false;
    let E x = c ? .A : .B;
    print("{x == E.B} {pick(true) == E.A}");
    let E y = !c ? .A : .B;
    print("{y == E.A}");
    print("{chained("abc").or(-1)} {chained("").or(-1)}");

    blocking(() => print("void outside a task"));
    print("{blocking(() => 41) + 1}");
    let t = spawn work();
    print("{await t}");
}
