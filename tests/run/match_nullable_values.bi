// value patterns on a nullable scrutinee: null, a literal, a constant
const BIG = 100;

fn label(int? n) : str {
    match n {
        null => "none",
        0 => "zero",
        BIG => "big",
        _ => "some",
    }
}

fn word(str? s) : str {
    match s {
        null => "none",
        "a" => "A",
        _ => "other",
    }
}

fn main() {
    print("{label(null)} {label(0)} {label(100)} {label(5)}");
    print("{word(null)} {word("a")} {word("b")}");
}
