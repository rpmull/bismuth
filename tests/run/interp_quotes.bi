// Char literals, nested strings and block comments inside an interpolation:
// their quotes and braces do not end it (#162).

fn tag(char c) : str { "<{c}>" }

fn main() {
    let c = '}';
    print("{c == '}'}");
    print("{'{'}");
    print("{'"'}");
    print("[{'\''}]");
    print("{c /* } */}");
    print("{tag('}')} {tag('{')} {tag('"')}");
    print("{"a}b"} {"{c}"} {"{'{'}"}");
    print("{c == ':'}");
    print("{42:>5}|{c:>3}|");
    let n = 7;
    print("{n /* { */ + 1}");
}
