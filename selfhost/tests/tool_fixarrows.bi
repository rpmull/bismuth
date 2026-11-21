// tool_fixarrows: compiler/fixarrows_test.go — old `->` function bodies:
// one error per file from the parser, and `bic fmt --fix`'s rewrites
// (fixarrows.fixArrows, fixarrows.fixRenames).

import tests.t;
import ast;
import parser;
import fixarrows;
import mlsp.rpc;

fn register(ref t.Suite s) {
    ref s.add("TestOldArrowIsOneErrorPerFile");
    ref s.add("TestNewBodies");
    ref s.add("TestFixArrows");
    ref s.add("TestFixRenames");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestOldArrowIsOneErrorPerFile" { TestOldArrowIsOneErrorPerFile(ref tt); return true; }
    if name == "TestNewBodies" { TestNewBodies(ref tt); return true; }
    if name == "TestFixArrows" { TestFixArrows(ref tt); return true; }
    if name == "TestFixRenames" { TestFixRenames(ref tt); return true; }
    false
}

// fns lists a parsed file's top-level functions.
fn fns(view ast.Ast tr, int f) : List<int> {
    var out = List<int>();
    var i = 0;
    while i < tr.count(f) {
        let d = tr.kid(f, i);
        if tr.kind[d] == ast.N_FN { ref out.push(d); }
        i += 1;
    }
    out
}

fn errorCount(view parser.ParseErrors pe) : int { pe.errOffs.len() + (if pe.arrows > 0 { 1 } else { 0 }) }

fn TestOldArrowIsOneErrorPerFile(ref t.T tt) {
    let src = "fn a() -> \{ \}\nfn b() : int -> 1;\nfn c() : int \{ 2 \}\n";
    var tr = ast.newAst();
    var pe = parser.newParseErrors();
    let f = parser.parseFileE(ref tr, "main", "old.bi", src, false, true, ref pe);
    let msg = fixarrows.diagsText("old.bi", src, pe);
    if errorCount(pe) != 1 {
        ref tt.errorf("want one error, got {errorCount(pe)}:\n{msg}");
        return;
    }
    for want in ["old.bi:1:8", "functions no longer use ->", "2 function(s) in this file", "bic fmt --fix -w"] {
        if !msg.contains(want) { ref tt.errorf("missing \"{want}\" in {msg}"); }
    }
    let fs = fns(tr, f);
    if fs.len() != 3 || tr.b[fs[1]] < 0 { ref tt.errorf("old bodies should still parse: {fs.len()} functions"); }
}

fn TestNewBodies(ref t.T tt) {
    let src = "fn a() \{ \}
fn b() : int \{ 1 \}
fn c(*u8 p) : u8 unsafe \{ p[0] \}
fn d() : List<int> \{ List<int>() \}
extern c fn e(int x) : int;
struct S \{ int x; \}
impl S \{
    fn get(view self) : int \{ self.x \}
    fn raw(view self) : *int unsafe \{ mem.addr(self.x) \}
\}
";
    var tr = ast.newAst();
    var pe = parser.newParseErrors();
    let f = parser.parseFileE(ref tr, "main", "new.bi", src, false, true, ref pe);
    if errorCount(pe) > 0 {
        ref tt.errorf(fixarrows.diagsText("new.bi", src, pe));
        return;
    }
    let fs = fns(tr, f);
    if fs.len() < 3 {
        ref tt.errorf("{fs.len()} functions");
        return;
    }
    let body = tr.b[fs[2]];
    if body < 0 || tr.kind[body] != ast.N_UNSAFE { ref tt.errorf("fn c's body is node kind {if body < 0 { -1 } else { tr.kind[body] }}, want an unsafe block"); }
}

fn TestFixArrows(ref t.T tt) {
    let cases = [
        ["fn main() -> \{\n    print(\"hi\");\n\}\n", "fn main() \{\n    print(\"hi\");\n\}\n"],
        ["fn len(view self) : int -> self.count;\n", "fn len(view self) : int \{ self.count \}\n"],
        ["fn f(*u8 p) : u8 -> unsafe \{ p[0] \};\n", "fn f(*u8 p) : u8 unsafe \{ p[0] \}\n"],
        ["fn f(*u8 p) : u8 -> unsafe \{ p[0] \}\n", "fn f(*u8 p) : u8 unsafe \{ p[0] \}\n"],
        ["fn x() : int -> 1; // one\n", "fn x() : int \{ 1 \} // one\n"],
        // over several lines: braces on their own lines (the formatter indents)
        ["fn area(S s) : f32 -> match s \{\n    A(r) => r,\n\};\n", "fn area(S s) : f32 \{\nmatch s \{\n    A(r) => r,\n\}\n\}\n"],
        // a brace-ended body with its ';' left out
        ["fn area(S s) : f32 -> match s \{\n    A(r) => r,\n\}\nfn g() -> \{\}\n", "fn area(S s) : f32 \{\nmatch s \{\n    A(r) => r,\n\}\n\}\nfn g() \{\}\n"],
        ["fn ok() : int \{ 1 \}\n", "fn ok() : int \{ 1 \}\n"],
    ];
    for c in cases {
        var n = 0;
        var err = "";
        let got = fixarrows.fixArrows("t.bi", c[0], ref n, ref err);
        if err != "" {
            ref tt.errorf("FixArrows({rpc.goQuote(c[0])}): {err}");
            continue;
        }
        if got != c[1] { ref tt.errorf("FixArrows({rpc.goQuote(c[0])})\n got {rpc.goQuote(got)}\nwant {rpc.goQuote(c[1])}"); }
    }
    var n = 0;
    var err = "";
    fixarrows.fixArrows("t.bi", "fn a() -> \{ let = ; \}\n", ref n, ref err);
    if err == "" { ref tt.errorf("a file with other syntax errors should be refused"); }
}

fn TestFixRenames(ref t.T tt) {
    let src = "struct Node \{ Rc<Node>? next; \}\nfn f(List<Rc<Node>> xs) : Rc<Node> \{ xs[0] \}\nfn g() \{ let x = m.Rc<int>; let Rc = 1; \}\n";
    let want = "struct Node \{ Shared<Node>? next; \}\nfn f(List<Shared<Node>> xs) : Shared<Node> \{ xs[0] \}\nfn g() \{ let x = m.Rc<int>; let Rc = 1; \}\n";
    var n = 0;
    let got = fixarrows.fixRenames("t.bi", src, ref n);
    if got != want || n != 3 { ref tt.errorf("FixRenames = {n}\n{got}\nwant 3\n{want}"); }
    let own = "struct Rc<T> \{ T v; \}\nfn f(Rc<int> r) \{\}\n";
    let got2 = fixarrows.fixRenames("t.bi", own, ref n);
    if got2 != own || n != 0 { ref tt.errorf("a file with its own Rc was rewritten:\n{got2}"); }
}
