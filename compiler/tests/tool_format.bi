// tool_format: format/format_test.go, the source formatter (srcfmt).

import tests.t;
import srcfmt;
import lexer;
import std.io.fs;

fn register(ref t.Suite s) {
    ref s.add("TestReindent");
    ref s.add("TestMatchAndOneLine");
    ref s.add("TestLabels");
    ref s.add("TestTrailingNotes");
    ref s.add("TestTabsAndCRLF");
    ref s.add("TestStringTrailingSpace");
    ref s.add("TestErrors");
    ref s.add("TestRepoSourcesKeepTokens");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestReindent" { TestReindent(ref tt); return true; }
    if name == "TestMatchAndOneLine" { TestMatchAndOneLine(ref tt); return true; }
    if name == "TestLabels" { TestLabels(ref tt); return true; }
    if name == "TestTrailingNotes" { TestTrailingNotes(ref tt); return true; }
    if name == "TestTabsAndCRLF" { TestTabsAndCRLF(ref tt); return true; }
    if name == "TestStringTrailingSpace" { TestStringTrailingSpace(ref tt); return true; }
    if name == "TestErrors" { TestErrors(ref tt); return true; }
    if name == "TestRepoSourcesKeepTokens" { TestRepoSourcesKeepTokens(ref tt); return true; }
    false
}

fn TestReindent(ref t.T tt) {
    let input = "
fn main() \{
let total = items
.filter(x => \{
x.active
\})
.sum();
  if a \{   
          b();
      \} else \{
  c();
\}


    var p = Player \{
id: 1,
        name: \"x \{y\}\",   // trailing
    \};
let s = \"brace \{ in \} string\";
let r = r\"raw \{
 keeps \} this\";
    /* block
         comment kept */
    return a +
b;
\}
";
    let want = "fn main() \{
    let total = items
        .filter(x => \{
            x.active
        \})
        .sum();
    if a \{
        b();
    \} else \{
        c();
    \}

    var p = Player \{
        id: 1,
        name: \"x \{y\}\",   // trailing
    \};
    let s = \"brace \{ in \} string\";
    let r = r\"raw \{
 keeps \} this\";
    /* block
         comment kept */
    return a +
        b;
\}
";
    let got = srcfmt.source(input);
    if !got.ok {
        ref tt.errorf(srcfmt.errorText(got));
        return;
    }
    if got.out != want { ref tt.errorf("got:\n{got.out}\nwant:\n{want}"); }
    let again = srcfmt.source(got.out);
    if again.out != got.out { ref tt.errorf("not idempotent:\n{again.out}"); }
}

// a goto mark alone on its line is a statement, not an unfinished
// expression the next line continues (#799)
fn TestLabels(ref t.T tt) {
    let input = "fn f() \{\nif a \{ goto done; \}\nrows: for x in xs \{\nbreak rows;\n\}\ndone:\nx();\n\}\n";
    let want = "fn f() \{\n    if a \{ goto done; \}\n    rows: for x in xs \{\n        break rows;\n    \}\n    done:\n    x();\n\}\n";
    let got = srcfmt.source(input);
    if !got.ok {
        ref tt.errorf(srcfmt.errorText(got));
        return;
    }
    if got.out != want { ref tt.errorf("got:\n{got.out}\nwant:\n{want}"); }
}

fn TestMatchAndOneLine(ref t.T tt) {
    let input = "fn area(Shape s) : f32 \{\nmatch s \{\n  Circle(r)  => PI * r * r,\nRect(w, h) =>\nw * h,\n\}\n\}\n";
    let want = "fn area(Shape s) : f32 \{\n    match s \{\n        Circle(r)  => PI * r * r,\n        Rect(w, h) =>\n            w * h,\n    \}\n\}\n";
    let got = srcfmt.source(input);
    if !got.ok {
        ref tt.errorf(srcfmt.errorText(got));
        return;
    }
    if got.out != want { ref tt.errorf("got:\n{got.out}\nwant:\n{want}"); }
    // a for whose list spans lines: the body one level in from the for (#247)
    let in2 = "fn f(str u) : bool \{\nfor o in [\"A\", \"B\",\n\"C\"] \{\nif u == o \{ return true; \}\n\}\nfalse\n\}\n";
    let want2 = "fn f(str u) : bool \{\n    for o in [\"A\", \"B\",\n        \"C\"] \{\n        if u == o \{ return true; \}\n    \}\n    false\n\}\n";
    let got2 = srcfmt.source(in2);
    if !got2.ok || got2.out != want2 { ref tt.errorf("list spanning lines, got:\n{got2.out}\nwant:\n{want2}"); }
    // a wrapped if, else if or while condition: the block one level in
    // from the statement, its brace level with it (#261); a lambda body or
    // a struct literal opened on a continuation line keeps the extra level
    let in3 = "fn f(bool a, bool b) : int \{\nif a ||\nb \{\nreturn 2;\n\} else if a &&\nb \{\nreturn 3;\n\}\nwhile a &&\nb \{\nbreak;\n\}\nlet n = xs.count() +\nys.countWhere(y => \{\ny > 0\n\});\nlet p = a ||\nP \{\nx: 1,\n\};\n1\n\}\n";
    let want3 = "fn f(bool a, bool b) : int \{\n    if a ||\n        b \{\n        return 2;\n    \} else if a &&\n        b \{\n        return 3;\n    \}\n    while a &&\n        b \{\n        break;\n    \}\n    let n = xs.count() +\n        ys.countWhere(y => \{\n            y > 0\n        \});\n    let p = a ||\n        P \{\n            x: 1,\n        \};\n    1\n\}\n";
    let got3 = srcfmt.source(in3);
    if !got3.ok || got3.out != want3 { ref tt.errorf("wrapped conditions, got:\n{got3.out}\nwant:\n{want3}"); }
    let again3 = srcfmt.source(want3);
    if !again3.ok || again3.out != want3 { ref tt.errorf("wrapped conditions not idempotent:\n{again3.out}"); }
    // wrapped declarations: a fn or method whose parameters or result
    // wrap, a struct whose base goes on the next line; and a condition
    // whose call spans lines before the block's brace (#261)
    let in4 = "fn walk(int a, int b,\nref List<str> out) \{\nfor x in out \{\nprint(x);\n\}\n\}\n@noinline priv fn long(int a) :\nint \{\na\n\}\nimpl Box \{\nfn get(view self, int i,\nint j) :\nint \{\nself.v\n\}\n\}\nstruct Pulse :\nBackend \{\nint rate;\n\}\nfn g(bool a) : bool \{\nif f(a,\na) ||\na \{\nreturn true;\n\}\nfalse\n\}\n";
    let want4 = "fn walk(int a, int b,\n    ref List<str> out) \{\n    for x in out \{\n        print(x);\n    \}\n\}\n@noinline priv fn long(int a) :\n    int \{\n    a\n\}\nimpl Box \{\n    fn get(view self, int i,\n        int j) :\n        int \{\n        self.v\n    \}\n\}\nstruct Pulse :\n    Backend \{\n    int rate;\n\}\nfn g(bool a) : bool \{\n    if f(a,\n        a) ||\n        a \{\n        return true;\n    \}\n    false\n\}\n";
    let got4 = srcfmt.source(in4);
    if !got4.ok || got4.out != want4 { ref tt.errorf("wrapped declarations, got:\n{got4.out}\nwant:\n{want4}"); }
    let again4 = srcfmt.source(want4);
    if !again4.ok || again4.out != want4 { ref tt.errorf("wrapped declarations not idempotent:\n{again4.out}"); }
    // a header whose last line closes brackets opened on a continuation
    // line: the block still opens at the statement's level (#772)
    let in6 = "fn h(bool a, bool b, bool c) : int \{\nif !a || !b ||\n(c && (!a || !b ||\n!c)) \{\nreturn 1;\n\}\nif a ||\nf(b,\nc) \{\nreturn 2;\n\} else if b &&\ng(a, [c,\nc]) \{\nreturn 3;\n\}\nwhile a ||\nf(b,\nc) && b \{\nbreak;\n\}\n0\n\}\n";
    let want6 = "fn h(bool a, bool b, bool c) : int \{\n    if !a || !b ||\n        (c && (!a || !b ||\n                !c)) \{\n        return 1;\n    \}\n    if a ||\n        f(b,\n            c) \{\n        return 2;\n    \} else if b &&\n        g(a, [c,\n            c]) \{\n        return 3;\n    \}\n    while a ||\n        f(b,\n            c) && b \{\n        break;\n    \}\n    0\n\}\n";
    let got6 = srcfmt.source(in6);
    if !got6.ok || got6.out != want6 { ref tt.errorf("brackets closed by a header's last line, got:\n{got6.out}\nwant:\n{want6}"); }
    let again6 = srcfmt.source(want6);
    if !again6.ok || again6.out != want6 { ref tt.errorf("brackets closed by a header's last line not idempotent:\n{again6.out}"); }
    // a statement that starts with an enum variant (`.other`, `.Ok(v)`)
    // after a finished statement or a block's brace is not a method chain;
    // a leading . after an unfinished expression still is
    let in5 = "fn k(int m) : Kind \{\nif m == 1 \{ return .file; \}\n.other\n\}\nfn w(int n) : str ! str \{\n.Ok(\"x\")\n\}\nfn c() : int \{\nlet n = xs\n.len();\nn;\n.A\n\}\n";
    let want5 = "fn k(int m) : Kind \{\n    if m == 1 \{ return .file; \}\n    .other\n\}\nfn w(int n) : str ! str \{\n    .Ok(\"x\")\n\}\nfn c() : int \{\n    let n = xs\n        .len();\n    n;\n    .A\n\}\n";
    let got5 = srcfmt.source(in5);
    if !got5.ok || got5.out != want5 { ref tt.errorf("leading enum variants, got:\n{got5.out}\nwant:\n{want5}"); }
    // leading .Variant match arms after a comma stay aligned with the match body (#620)
    let in6 = "fn arm(Kind k) : int \{\nmatch k \{\n.A => 1,\n.B => 2,\n.C => 3,\n\}\n\}\n";
    let want6 = "fn arm(Kind k) : int \{\n    match k \{\n        .A => 1,\n        .B => 2,\n        .C => 3,\n    \}\n\}\n";
    let got6 = srcfmt.source(in6);
    if !got6.ok || got6.out != want6 { ref tt.errorf("leading .Variant match arms, got:\n{got6.out}\nwant:\n{want6}"); }
    let again6 = srcfmt.source(want6);
    if !again6.ok || again6.out != want6 { ref tt.errorf("leading .Variant match arms not idempotent:\n{again6.out}"); }
}

fn TestTabsAndCRLF(ref t.T tt) {
    let got = srcfmt.formatSrc("fn f() \{\r\nx();\r\n\}\r\n", srcfmt.FmtOptions { tabSize: 0, useTabs: true });
    if !got.ok {
        ref tt.errorf(srcfmt.errorText(got));
        return;
    }
    if got.out != "fn f() \{\r\n\tx();\r\n\}\r\n" { ref tt.errorf("got {got.out.replace("\r", "\\r").replace("\t", "\\t")}"); }
}

// The white space ending a line inside a multi-line string is the
// string's: formatting keeps it, on the string's first line too, while the
// code lines around it lose theirs.
fn TestStringTrailingSpace(ref t.T tt) {
    let src = "fn f() \{   \nlet s = \"a \nb  \nc\";  \nlet r = r\"x \ny\";\n\}\n";
    let got = srcfmt.source(src);
    if !got.ok {
        ref tt.errorf(srcfmt.errorText(got));
        return;
    }
    let want = "fn f() \{\n    let s = \"a \nb  \nc\";\n    let r = r\"x \ny\";\n\}\n";
    if got.out != want { ref tt.errorf("got\n{got.out.replace(" \n", "·\n")}want\n{want.replace(" \n", "·\n")}"); }
}

fn TestErrors(ref t.T tt) {
    for src in ["fn f() \{\n", "fn f() \}\n", "let s = \"abc;\n", "/* open\n", "f(];\n"] {
        if srcfmt.source(src).ok { ref tt.errorf("{src}: expected an error"); }
    }
}

// glob is filepath.Glob of dir/*.bi, or of dir/*/*.bi with sub.
fn glob(view str dir, bool sub, ref List<str> out) {
    let names = fs.listDir(dir).or(List<str>());
    for n in names {
        let p = "{dir}/{n}";
        if sub {
            if fs.listDir(p).isOk() { glob(p, false, ref out); }
        } else if n.endsWith(".bi") && fs.listDir(p).isErr() {
            ref out.push(p);
        }
    }
}

// Formatting the repository's own sources must keep every token.
fn TestRepoSourcesKeepTokens(ref t.T tt) {
    var files = List<str>();
    glob("../std", false, ref files);
    glob("../std/core", false, ref files);
    glob("../tests/run", false, ref files);
    glob("../examples", true, ref files);
    glob("../bench", false, ref files);
    if files.len() == 0 {
        ref tt.skip("no sources");
        return;
    }
    for f in files {
        let r = fs.readText(f);
        if r.isErr() {
            ref tt.errorf("{f}: cannot read");
            return;
        }
        let src = r.or("");
        let got = srcfmt.source(src);
        if !got.ok {
            ref tt.errorf("{f}: {srcfmt.errorText(got)}");
            continue;
        }
        if tokens(src) != tokens(got.out) { ref tt.errorf("{f}: tokens changed"); }
        if srcfmt.source(got.out).out != got.out { ref tt.errorf("{f}: not idempotent"); }
    }
}

// tokens is the token stream as text: each token's kind and spelling.
fn tokens(view str src) : str {
    var err = "";
    var off = 0;
    let toks = lexer.lexSoft("x.bi", "{src}", false, ref err, ref off);
    var sb = StrBuf.new();
    var i = 0;
    while i < toks.kind.len() {
        ref sb.write("{toks.kind[i]} {src.sub(toks.start[i], toks.end[i])}\n");
        i += 1;
    }
    sb.str()
}

// the lines that go on with a trailing comment, in its column, stay there
// when its statement moves (#863)
fn TestTrailingNotes(ref t.T tt) {
    let got = srcfmt.source("const A = 1;    // first
                // second
                // third
// of B
const B = 2;

fn main() \{
let é = 1; // a note
           // continued

           // not after a blank line
  // nor in another column
let y = \"a // b\";
        // no comment above
\}
");
    let want = "const A = 1;    // first
                // second
                // third
// of B
const B = 2;

fn main() \{
    let é = 1; // a note
               // continued

    // not after a blank line
    // nor in another column
    let y = \"a // b\";
    // no comment above
\}
";
    if !got.ok {
        ref tt.errorf(srcfmt.errorText(got));
        return;
    }
    if got.out != want { ref tt.errorf("got:\n{got.out}\nwant:\n{want}"); }
    if srcfmt.source(got.out).out != got.out { ref tt.errorf("not idempotent"); }
}
