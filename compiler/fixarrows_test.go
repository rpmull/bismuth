package compiler

import (
	"strings"
	"testing"
)

func TestOldArrowIsOneErrorPerFile(t *testing.T) {
	d := &Diags{}
	f := ParseFile("old.bi", "fn a() -> { }\nfn b() : int -> 1;\nfn c() : int { 2 }\n", d)
	if d.ErrorCount() != 1 {
		t.Fatalf("want one error, got %d:\n%s", d.ErrorCount(), FormatDiags(d, false))
	}
	msg := FormatDiags(d, false)
	for _, want := range []string{"old.bi:1:8", "functions no longer use ->", "2 function(s) in this file", "bic fmt --fix -w"} {
		if !strings.Contains(msg, want) {
			t.Errorf("missing %q in %s", want, msg)
		}
	}
	if len(f.Fns) != 3 || f.Fns[1].Body == nil {
		t.Errorf("old bodies should still parse: %d functions", len(f.Fns))
	}
}

func TestNewBodies(t *testing.T) {
	src := `fn a() { }
fn b() : int { 1 }
fn c(*u8 p) : u8 unsafe { p[0] }
fn d() : List<int> { List<int>() }
extern c fn e(int x) : int;
struct S { int x; }
impl S {
    fn get(view self) : int { self.x }
    fn raw(view self) : *int unsafe { mem.addr(self.x) }
}
`
	d := &Diags{}
	f := ParseFile("new.bi", src, d)
	if d.HasErrors() {
		t.Fatal(FormatDiags(d, false))
	}
	if _, ok := f.Fns[2].Body.(*UnsafeExpr); !ok {
		t.Errorf("fn c's body is %T, want an unsafe block", f.Fns[2].Body)
	}
}

func TestFixArrows(t *testing.T) {
	for _, c := range []struct{ in, want string }{
		{"fn main() -> {\n    print(\"hi\");\n}\n", "fn main() {\n    print(\"hi\");\n}\n"},
		{"fn len(view self) : int -> self.count;\n", "fn len(view self) : int { self.count }\n"},
		{"fn f(*u8 p) : u8 -> unsafe { p[0] };\n", "fn f(*u8 p) : u8 unsafe { p[0] }\n"},
		{"fn f(*u8 p) : u8 -> unsafe { p[0] }\n", "fn f(*u8 p) : u8 unsafe { p[0] }\n"},
		{"fn x() : int -> 1; // one\n", "fn x() : int { 1 } // one\n"},
		// over several lines: braces on their own lines (the formatter indents)
		{"fn area(S s) : f32 -> match s {\n    A(r) => r,\n};\n", "fn area(S s) : f32 {\nmatch s {\n    A(r) => r,\n}\n}\n"},
		// a brace-ended body with its ';' left out
		{"fn area(S s) : f32 -> match s {\n    A(r) => r,\n}\nfn g() -> {}\n", "fn area(S s) : f32 {\nmatch s {\n    A(r) => r,\n}\n}\nfn g() {}\n"},
		{"fn ok() : int { 1 }\n", "fn ok() : int { 1 }\n"},
	} {
		got, _, err := FixArrows("t.bi", c.in)
		if err != nil {
			t.Errorf("FixArrows(%q): %v", c.in, err)
			continue
		}
		if got != c.want {
			t.Errorf("FixArrows(%q)\n got %q\nwant %q", c.in, got, c.want)
		}
	}
	if _, _, err := FixArrows("t.bi", "fn a() -> { let = ; }\n"); err == nil {
		t.Error("a file with other syntax errors should be refused")
	}
}

func TestFixRenames(t *testing.T) {
	src := "struct Node { Rc<Node>? next; }\nfn f(List<Rc<Node>> xs) : Rc<Node> { xs[0] }\nfn g() { let x = m.Rc<int>; let Rc = 1; }\n"
	want := "struct Node { Shared<Node>? next; }\nfn f(List<Shared<Node>> xs) : Shared<Node> { xs[0] }\nfn g() { let x = m.Rc<int>; let Rc = 1; }\n"
	got, n := FixRenames("t.bi", src)
	if got != want || n != 3 {
		t.Errorf("FixRenames = %d\n%s\nwant 3\n%s", n, got, want)
	}
	own := "struct Rc<T> { T v; }\nfn f(Rc<int> r) {}\n"
	if got, n := FixRenames("t.bi", own); got != own || n != 0 {
		t.Errorf("a file with its own Rc was rewritten:\n%s", got)
	}
}
