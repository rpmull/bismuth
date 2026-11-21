// comp_fixarrows: compiler/fixarrows_test.go, against parser and
// fixarrows. Go's ParseFile with Diags is parser.parseFileE (soft), and
// FormatDiags of a parse is fixarrows.diagsText.

import tests.t;
import tests.be_help as h;
import ast;
import parser;
import fixarrows;

// errorCount is Go's Diags.ErrorCount after ParseFile: the syntax errors
// and one for all old function bodies.
fn errorCount(view parser.ParseErrors pe) : int {
    var n = pe.errOffs.len();
    if pe.arrows > 0 { n += 1; }
    n
}

// fns lists the module's top-level functions (Go's File.Fns).
fn fns(view ast.Ast tr, int m) : List<int> {
    var out = List<int>();
    var i = 0;
    while i < tr.count(m) {
        let d = tr.kid(m, i);
        if tr.kind[d] == ast.N_FN { ref out.push(d); }
        i += 1;
    }
    out
}

fn TestOldArrowIsOneErrorPerFile(ref t.T tt) {
    let src = "fn a() -> \{ \}\nfn b() : int -> 1;\nfn c() : int \{ 2 \}\n";
    var tr = ast.newAst();
    var pe = parser.newParseErrors();
    let m = parser.parseFileE(ref tr, "main", "old.bi", src, false, true, ref pe);
    let msg = fixarrows.diagsText("old.bi", src, pe);
    if errorCount(pe) != 1 {
        ref tt.errorf("want one error, got {errorCount(pe)}:\n{msg}");
        return;
    }
    for want in ["old.bi:1:8", "functions no longer use ->", "2 function(s) in this file", "bic fmt --fix -w"] {
        if !msg.contains(want) { ref tt.errorf("missing {h.quote(want)} in {msg}"); }
    }
    let fs = fns(tr, m);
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
    let m = parser.parseFileE(ref tr, "main", "new.bi", src, false, true, ref pe);
    if errorCount(pe) > 0 {
        ref tt.errorf(fixarrows.diagsText("new.bi", src, pe));
        return;
    }
    let fs = fns(tr, m);
    let body = tr.b[fs[2]];
    if body < 0 || tr.kind[body] != ast.N_UNSAFE { ref tt.errorf("fn c's body is node kind {if body < 0 { -1 } else { tr.kind[body] }}, want an unsafe block"); }
}

fn TestFixArrows(ref t.T tt) {
    let List<str> ins = [
        "fn main() -> \{\n    print(\"hi\");\n\}\n",
        "fn len(view self) : int -> self.count;\n",
        "fn f(*u8 p) : u8 -> unsafe \{ p[0] \};\n",
        "fn f(*u8 p) : u8 -> unsafe \{ p[0] \}\n",
        "fn x() : int -> 1; // one\n",
        // over several lines: braces on their own lines (the formatter indents)
        "fn area(S s) : f32 -> match s \{\n    A(r) => r,\n\};\n",
        // a brace-ended body with its ';' left out
        "fn area(S s) : f32 -> match s \{\n    A(r) => r,\n\}\nfn g() -> \{\}\n",
        "fn ok() : int \{ 1 \}\n",
    ];
    let List<str> wants = [
        "fn main() \{\n    print(\"hi\");\n\}\n",
        "fn len(view self) : int \{ self.count \}\n",
        "fn f(*u8 p) : u8 unsafe \{ p[0] \}\n",
        "fn f(*u8 p) : u8 unsafe \{ p[0] \}\n",
        "fn x() : int \{ 1 \} // one\n",
        "fn area(S s) : f32 \{\nmatch s \{\n    A(r) => r,\n\}\n\}\n",
        "fn area(S s) : f32 \{\nmatch s \{\n    A(r) => r,\n\}\n\}\nfn g() \{\}\n",
        "fn ok() : int \{ 1 \}\n",
    ];
    var i = 0;
    while i < ins.len() {
        var n = 0;
        var err = "";
        let got = fixarrows.fixArrows("t.bi", ins[i], ref n, ref err);
        if err != "" {
            ref tt.errorf("fixArrows({h.quote(ins[i])}): {err}");
        } else if got != wants[i] {
            ref tt.errorf("fixArrows({h.quote(ins[i])})\n got {h.quote(got)}\nwant {h.quote(wants[i])}");
        }
        i += 1;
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
    if got != want || n != 3 { ref tt.errorf("fixRenames = {n}\n{got}\nwant 3\n{want}"); }
    let own = "struct Rc<T> \{ T v; \}\nfn f(Rc<int> r) \{\}\n";
    var n2 = 0;
    let got2 = fixarrows.fixRenames("t.bi", own, ref n2);
    if got2 != own || n2 != 0 { ref tt.errorf("a file with its own Rc was rewritten:\n{got2}"); }
}
