// tool_format: format/format_test.go — the source formatter (srcfmt).

import tests.t;
import srcfmt;
import lexer;
import std.io.fs;

fn register(ref t.Suite s) {
    ref s.add("TestReindent");
    ref s.add("TestMatchAndOneLine");
    ref s.add("TestTabsAndCRLF");
    ref s.add("TestErrors");
    ref s.add("TestRepoSourcesKeepTokens");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestReindent" { TestReindent(ref tt); return true; }
    if name == "TestMatchAndOneLine" { TestMatchAndOneLine(ref tt); return true; }
    if name == "TestTabsAndCRLF" { TestTabsAndCRLF(ref tt); return true; }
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
}

fn TestTabsAndCRLF(ref t.T tt) {
    let got = srcfmt.formatSrc("fn f() \{\r\nx();\r\n\}\r\n", srcfmt.FmtOptions { tabSize: 0, useTabs: true });
    if !got.ok {
        ref tt.errorf(srcfmt.errorText(got));
        return;
    }
    if got.out != "fn f() \{\r\n\tx();\r\n\}\r\n" { ref tt.errorf("got {got.out.replace("\r", "\\r").replace("\t", "\\t")}"); }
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
