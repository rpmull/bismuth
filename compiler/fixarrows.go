package compiler

import (
	"fmt"
	"sort"
	"strings"
)

// FixArrows rewrites function bodies written the old way, after `->`, into
// the current form, and returns the new source and how many it rewrote:
//
//	fn f() : T -> { ... }          fn f() : T { ... }
//	fn f() : T -> unsafe { ... };  fn f() : T unsafe { ... }
//	fn f() : T -> expr;            fn f() : T { expr }
//
// An expression body over several lines gets its braces on lines of their
// own; running the formatter afterwards indents it (bic fmt --fix does).
// Source with other syntax errors is left alone, as the positions of its
// bodies can't be trusted.
func FixArrows(path, src string) (string, int, error) {
	d := &Diags{}
	f := ParseFile(path, src, d)
	if len(f.Arrows) == 0 {
		return src, 0, nil
	}
	if d.ErrorCount() > 1 {
		return src, 0, fmt.Errorf("%s has syntax errors besides old function bodies; fix those first:\n%s", path, FormatDiags(d, false))
	}
	lines := []int{0} // byte offset of each line's start, by line number - 1
	for i := 0; i < len(src); i++ {
		if src[i] == '\n' {
			lines = append(lines, i+1)
		}
	}
	off := func(p Pos) int { return lines[p.Line-1] + p.Col - 1 }
	type edit struct {
		from, to int // replace src[from:to]
		with     string
	}
	var edits []edit
	// the arrow and the blanks after it on its line
	arrowSpan := func(p Pos) (int, int) {
		a := off(p)
		b := a + 2
		for b < len(src) && (src[b] == ' ' || src[b] == '\t') {
			b++
		}
		return a, b
	}
	for _, a := range f.Arrows {
		from, to := arrowSpan(a.Arrow)
		switch a.Kind {
		case ArrowBlock:
			edits = append(edits, edit{from, to, ""})
		case ArrowUnsafe:
			edits = append(edits, edit{from, to, ""})
			if a.Semi != nil {
				s := off(*a.Semi)
				edits = append(edits, edit{s, s + 1, ""})
			}
		case ArrowExpr:
			open, close := "{ ", " }"
			if a.Multiline {
				open, close = "{\n", "\n}"
			}
			edits = append(edits, edit{from, to, open})
			if a.Semi != nil {
				s := off(*a.Semi)
				edits = append(edits, edit{s, s + 1, close})
			} else {
				e := off(a.End) + 1 // after the body's closing brace
				edits = append(edits, edit{e, e, close})
			}
		}
	}
	sort.Slice(edits, func(i, j int) bool { return edits[i].from > edits[j].from })
	out := src
	for _, e := range edits {
		out = out[:e.from] + e.with + out[e.to:]
	}
	// a fixed file must parse with no errors at all
	d2 := &Diags{}
	if f2 := ParseFile(path, out, d2); d2.HasErrors() || len(f2.Arrows) > 0 {
		return src, 0, fmt.Errorf("%s: rewriting old function bodies went wrong (please report it):\n%s", path, strings.TrimSpace(FormatDiags(d2, false)))
	}
	return out, len(f.Arrows), nil
}

// FixRenames rewrites names the language has renamed, and returns the new
// source and how many it rewrote: Rc<T> is Shared<T> since November 2026.
// Only the type, written with its type argument, is renamed; a file that
// declares a type of its own named Rc is left alone.
func FixRenames(path, src string) (string, int) {
	d := &Diags{}
	toks := Lex(path, src, d)
	if d.HasErrors() {
		return src, 0
	}
	for i := 0; i+1 < len(toks); i++ {
		if toks[i].Kind == TKeyword && (toks[i].S == "struct" || toks[i].S == "enum" || toks[i].S == "type") && toks[i+1].Kind == TIdent && toks[i+1].S == "Rc" {
			return src, 0
		}
	}
	lines := []int{0}
	for i := 0; i < len(src); i++ {
		if src[i] == '\n' {
			lines = append(lines, i+1)
		}
	}
	var at []int
	for i := 0; i+1 < len(toks); i++ {
		t := toks[i]
		if t.Kind != TIdent || t.S != "Rc" || toks[i+1].Kind != TPunct || toks[i+1].S != "<" {
			continue
		}
		if i > 0 && toks[i-1].Kind == TPunct && (toks[i-1].S == "." || toks[i-1].S == "?.") {
			continue // a member named Rc, or a module's own Rc
		}
		at = append(at, lines[t.Pos.Line-1]+t.Pos.Col-1)
	}
	out := src
	for j := len(at) - 1; j >= 0; j-- {
		o := at[j]
		if o+2 <= len(out) && out[o:o+2] == "Rc" {
			out = out[:o] + "Shared" + out[o+2:]
		}
	}
	return out, len(at)
}
