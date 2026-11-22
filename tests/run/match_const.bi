// A const name in a match pattern compares against the constant's value,
// as an enum variant name does. It used to bind a new name that matched
// everything, so every value took the first arm.

const RED = 1;
const GREEN = 2;
const BLUE = 3;
const HELLO = "hello";
const LETTER = 'q';

fn color(int x) : str {
    match x {
        RED | GREEN => "warm-ish",
        BLUE => "blue",
        other => "other {other}",
    }
}

fn word(str s) : str {
    match s {
        HELLO => "greeting",
        _ => "?",
    }
}

fn ch(char c) : int {
    match c {
        LETTER => 1,
        _ => 0,
    }
}

fn main() {
    print("{color(1)} {color(2)} {color(3)} {color(7)}");
    print("{word("hello")} {word("bye")}");
    print("{ch('q')} {ch('r')}");
}
