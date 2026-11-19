package format

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler"
)

func TestReindent(t *testing.T) {
	in := `
fn main() {
let total = items
.filter(x => {
x.active
})
.sum();
  if a {   
          b();
      } else {
  c();
}


    var p = Player {
id: 1,
        name: "x {y}",   // trailing
    };
let s = "brace { in } string";
let r = r"raw {
 keeps } this";
    /* block
         comment kept */
    return a +
b;
}
`
	want := `fn main() {
    let total = items
        .filter(x => {
            x.active
        })
        .sum();
    if a {
        b();
    } else {
        c();
    }

    var p = Player {
        id: 1,
        name: "x {y}",   // trailing
    };
    let s = "brace { in } string";
    let r = r"raw {
 keeps } this";
    /* block
         comment kept */
    return a +
        b;
}
`
	got, err := Source(in)
	if err != nil {
		t.Fatal(err)
	}
	if got != want {
		t.Errorf("got:\n%s\nwant:\n%s", got, want)
	}
	again, _ := Source(got)
	if again != got {
		t.Errorf("not idempotent:\n%s", again)
	}
}

func TestMatchAndOneLine(t *testing.T) {
	in := "fn area(Shape s) : f32 {\nmatch s {\n  Circle(r)  => PI * r * r,\nRect(w, h) =>\nw * h,\n}\n}\n"
	want := "fn area(Shape s) : f32 {\n    match s {\n        Circle(r)  => PI * r * r,\n        Rect(w, h) =>\n            w * h,\n    }\n}\n"
	got, err := Source(in)
	if err != nil {
		t.Fatal(err)
	}
	if got != want {
		t.Errorf("got:\n%s\nwant:\n%s", got, want)
	}
}

func TestTabsAndCRLF(t *testing.T) {
	got, err := Format("fn f() {\r\nx();\r\n}\r\n", Options{UseTabs: true})
	if err != nil {
		t.Fatal(err)
	}
	if got != "fn f() {\r\n\tx();\r\n}\r\n" {
		t.Errorf("got %q", got)
	}
}

func TestErrors(t *testing.T) {
	for _, src := range []string{"fn f() {\n", "fn f() }\n", "let s = \"abc;\n", "/* open\n", "f(];\n"} {
		if _, err := Source(src); err == nil {
			t.Errorf("%q: expected an error", src)
		}
	}
}

// Formatting the repository's own sources must keep every token.
func TestRepoSourcesKeepTokens(t *testing.T) {
	var files []string
	for _, g := range []string{"../std/*.bi", "../std/core/*.bi", "../tests/run/*.bi", "../examples/*/*.bi", "../bench/*.bi"} {
		m, _ := filepath.Glob(g)
		files = append(files, m...)
	}
	if len(files) == 0 {
		t.Skip("no sources")
	}
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		got, err := Source(string(b))
		if err != nil {
			t.Errorf("%s: %v", f, err)
			continue
		}
		if a, b := tokens(string(b)), tokens(got); a != b {
			t.Errorf("%s: tokens changed", f)
		}
		if again, _ := Source(got); again != got {
			t.Errorf("%s: not idempotent", f)
		}
	}
}

func tokens(src string) string {
	var d compiler.Diags
	var sb strings.Builder
	for _, tk := range compiler.Lex("x.bi", src, &d) {
		sb.WriteString(tk.S)
		for _, p := range tk.Parts {
			sb.WriteString(p.Lit + "\x00" + p.Expr + "\x00" + p.Spec)
		}
		sb.WriteByte(1)
	}
	return sb.String()
}
