// core.includeStr: a file's text read at compile time, relative to the
// source file holding the call, usable as a constant.
import testdata.include_str_mod as m;

const LOCAL = core.includeStr("testdata/include_str.txt");

fn main() {
    let t = core.includeStr("testdata/include_str.txt");
    print(t.trimEnd());
    print("{t.len()} bytes, {t.lines().len()} lines, {t.charCount()} chars");
    print("same in a const: {LOCAL == t}, from another directory's module: {m.text() == t}");
    print("{t.contains("\{braces\}")} {t.startsWith("Embedded")}");
}
