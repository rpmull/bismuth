// Integers, operators, control flow and match.

fn fib(int n) : int { if n < 2 { n } else { fib(n - 1) + fib(n - 2) } }

fn classify(int n) : str {
    match n {
        0 => "zero",
        1 | 2 | 3 => "small",
        4..=9 => "medium",
        -5..0 => "negative",
        _ => "large",
    }
}

fn collatz(int start) : int {
    var n = start;
    var steps = 0;
    while n != 1 {
        if n % 2 == 0 { n = n / 2; } else { n = 3 * n + 1; }
        steps += 1;
    }
    steps
}

fn gcd(int a, int b) : int {
    var x = a;
    var y = b;
    while y != 0 {
        let t = x % y;
        x = y;
        y = t;
    }
    x
}

fn bump(ref int counter, int by) { counter += by; }

fn main() {
    print("fib {fib(10)} {fib(20)}");
    print("{7 / 2} {-7 / 2} {7 % 3} {-7 % 3} {2 + 3 * 4} {(2 + 3) * 4} {1 << 10} {1024 >> 3} {-1024 >> 3}");
    print("{0xFF & 0x0F} {0xF0 | 0x0F} {0xFF ^ 0x0F} {~0} {1_000_000} {0b1011}");
    print("{3 < 4} {3 <= 3} {3 > 4} {3 >= 4} {3 == 3} {3 != 3} {!true} {true && false} {true || false}");
    print("{classify(0)} {classify(2)} {classify(7)} {classify(-3)} {classify(100)}");
    print("collatz {collatz(27)} gcd {gcd(1071, 462)}");
    var total = 0;
    for i in 0..10 {
        if i == 3 { continue; }
        if i == 8 { break; }
        total += i;
    }
    for i in 1..=4 { total *= 2; total -= i; }
    print("total {total}");
    var c = 5;
    bump(ref c, 7);
    bump(ref c, -2);
    print("counter {c}");
    let big = 9223372036854775807;
    let small = -9223372036854775807 - 1;
    print("{big} {small} {big / 1000000007}");
    let b = u8(200);
    let s = int(b) + 100;
    print("u8 {b} {s} {u8(s - 100)}");
    let sign = if c > 0 { 1 } else if c < 0 { -1 } else { 0 };
    let parity = match c % 2 { 0 => "even", _ => "odd" };
    print("sign {sign} {parity}");
    var flags = 0;
    flags |= 4;
    flags |= 1;
    flags &= 5;
    flags ^= 1;
    flags <<= 2;
    print("flags {flags}");
    var nested = 0;
    var i = 0;
    while i < 5 {
        var j = 0;
        while j < 5 {
            if (i + j) % 3 == 0 { nested += i * j; }
            j += 1;
        }
        i += 1;
    }
    print("nested {nested}");
}
