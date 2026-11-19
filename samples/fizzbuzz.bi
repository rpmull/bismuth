// Loops, `if` / `else if`, the ternary operator and `match` on ranges.
//
//   bic run fizzbuzz.bi

fn fizzbuzz(int n) : str {
    if n % 15 == 0 { return "FizzBuzz"; }
    if n % 3 == 0 { return "Fizz"; }
    if n % 5 == 0 { return "Buzz"; }
    "{n}"
}

fn size(int n) : str {
    match n {
        0 => "none",
        1..=9 => "small",
        10..=99 => "medium",
        _ => "large",
    }
}

fn main() {
    for i in 1..=15 {
        print(fizzbuzz(i));
    }

    var fizz = 0;
    var buzz = 0;
    for i in 1..=100 {
        if i % 15 == 0 {
            fizz += 1;
            buzz += 1;
        } else if i % 3 == 0 {
            fizz += 1;
        } else if i % 5 == 0 {
            buzz += 1;
        }
    }
    print("1..=100 has {fizz} fizzes and {buzz} buzzes");

    for n in [0, 7, 42, 1000] {
        let parity = n % 2 == 0 ? "even" : "odd";
        print("{n} is {size(n)} and {parity}");
    }
}
