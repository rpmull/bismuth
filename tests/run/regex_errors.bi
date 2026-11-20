// std.text.regex: patterns compile refuses, each with the byte position
// of the problem.

import std.text.regex;

fn bad(str pattern) {
    match regex.compile(pattern) {
        Ok(re) => print("{pattern}: compiled"),
        Err(e) => print("{pattern}: {e.message()}"),
    }
}

fn main() {
    bad(r"(abc");
    bad(r"abc)");
    bad(r"a(b(c)d");
    bad(r"[abc");
    bad(r"[^");
    bad(r"[]");
    bad(r"[z-a]");
    bad(r"[a-\d]");
    bad(r"[[:alfa:]]");
    bad(r"*a");
    bad(r"a|+");
    bad(r"(?:?)");
    bad(r"{2}");
    bad(r"a{2,1}");
    bad(r"a{1001}");
    bad(r"a{2}{1001,}");
    bad(r"a++");
    bad(r"a\");
    bad(r"\q");
    bad(r"\1");
    bad(r"(a)\1");
    bad(r"\pL");
    bad(r"\x4");
    bad(r"\x{110000}");
    bad(r"\x{D800}");
    bad(r"\x{12");
    bad(r"(?=a)");
    bad(r"(?!a)");
    bad(r"(?<=a)");
    bad(r"(?<!a)");
    bad(r"(?>a)");
    bad(r"(?z)");
    bad(r"(?i");
    bad(r"(?)");
    bad(r"(?-)");
    bad(r"(?i-m-s)");
    bad(r"(?<name");
    bad(r"(?<>a)");
    bad(r"(?<1a>a)");
    bad(r"(?<a-b>a)");
    bad(r"(?<x>a)(?P<x>b)");
    bad(r"((((((((((a{1000}){1000})))))))))");
    match regex.compile("(".repeat(300)) {
        Ok(re) => print("300 (: compiled"),
        Err(e) => print("300 (: {e.message()}"),
    }
    // these are fine
    bad(r"a{,2}");
    bad(r"a{x");
    bad(r"(?i)(?-i)a");
    bad(r"[a-]");
    bad(r"\_\-\ ");
}
