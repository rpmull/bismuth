package ir

import "testing"

func TestPosRoundTrip(t *testing.T) {
	p := Pos{File: FileIndex("std/core/list.bi"), Line: 12, Col: 5, Inl: 3}
	if s := p.String(); s != "std/core/list.bi:12:5 inl=3" {
		t.Fatalf("String: %q", s)
	}
	if q := ParsePos(p.String()); q != p {
		t.Fatalf("ParsePos(%q) = %+v", p.String(), q)
	}
	if (Pos{}).String() != "" || (Pos{}).Known() {
		t.Fatal("the zero position is unknown and prints as nothing")
	}
	if FileIndex("a.bi") != FileIndex("a.bi") || FileName(FileIndex("a.bi")) != "a.bi" {
		t.Fatal("file table")
	}
}

// AddInlines appends the callee's own inlined-at chain under the new call
// site.
func TestAddInlines(t *testing.T) {
	file := FileIndex("x.bi")
	callee := &Func{Name: "g", Inlines: []InlineSite{{Callee: "h", Call: Pos{File: file, Line: 7}}}}
	f := &Func{Name: "f", Inlines: []InlineSite{{Callee: "k", Call: Pos{File: file, Line: 1}}}}
	m := f.AddInlines(callee, Pos{File: file, Line: 20})
	if len(f.Inlines) != 3 || f.Inlines[1].Callee != "g" || f.Inlines[2].Callee != "h" || f.Inlines[2].Call.Inl != 2 {
		t.Fatalf("inlines: %+v", f.Inlines)
	}
	if got := m(Pos{File: file, Line: 3}); got.Inl != 2 {
		t.Fatalf("a callee value: %+v", got)
	}
	if got := m(Pos{File: file, Line: 9, Inl: 1}); got.Inl != 3 {
		t.Fatalf("a value the callee inlined from h: %+v", got)
	}
}
