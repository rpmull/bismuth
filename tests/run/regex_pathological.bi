// std.text.regex on patterns that take a backtracking engine exponential
// time, over tens of thousands of characters. Every search here is linear,
// so the program finishes at once; it prints spans, not timings.

import std.text.regex;

fn show(str pattern, view str hay) {
    let re = regex.compile(pattern).unwrap();
    let m = re.find(hay);
    let c = re.captures(hay);
    var n = 0;
    var last = -1;
    for x in re.findAll(hay) {
        n += 1;
        last = x.end;
    }
    let span = m != null ? "{m.start}..{m.end}" : "none";
    let group = c != null && c.len() > 1 ? "{c.start(1)}..{c.end(1)}" : "-";
    print("{pattern} on {hay.len} bytes: find {span}, group 1 {group}, {n} matches ending {last}, isMatch {re.isMatch(hay)}");
}

fn main() {
    let a = "a".repeat(30000);
    show(r"(a*)*b", a);
    show(r"(a*)*b", a.concat("b"));
    show(r"(a|aa)*c", a);
    show(r"(a|aa)*c", a.concat("c"));
    show(r"(a|a)*$", a);
    show(r"(a+)+$", a.concat("!"));
    show(r"(?:a+)+b", a.concat("ab"));
    show(r"(a*)*", a);
    show(r"(a?){30}a{30}", "a".repeat(30));
    show(r"(?i)(A|AA)*C", a.concat("C"));
    show(r"(.*)*X", a);
    show(r"(x+x+)+y", "x".repeat(20000));
    show(r"(\w+\s?)*$", "word ".repeat(6000).concat("!"));
    show(r"^(([a-z])+.)+[A-Z]([a-z])+$", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaa".repeat(1000).concat("!"));
    show(r"(\d+)*,", "1234567890".repeat(3000));
    show(r"(a|b|ab)*bc", "ab".repeat(15000).concat("c"));
    show(r"\b\w+\b", "lorem ipsum dolor sit amet ".repeat(2000));
    show(r"[aeiou]{3,}", "the quick brown fox jumps over the lazy dog, queueing ".repeat(1000));
    show(r"(?s)<(\w+)>.*?</\w+>", "<b>x</b>".repeat(5000).concat("<i>"));
}
