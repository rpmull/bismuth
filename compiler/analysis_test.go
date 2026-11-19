package compiler_test

import (
	"os"
	"path/filepath"
	"testing"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/std"
)

func analyzeFile(t *testing.T, path string) *compiler.Analysis {
	t.Helper()
	src, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	abs, _ := filepath.Abs(path)
	return compiler.Analyze(abs, string(src), compiler.AnalyzeOptions{Std: std.Source{}, NoLint: true})
}

// The test programs check cleanly, every resolved name points at a
// declaration that spells it, and analyzing again gives the same index
// (ResetState leaves nothing behind).
func TestAnalyzeTestPrograms(t *testing.T) {
	files, _ := filepath.Glob("../tests/run/*.bi")
	if len(files) == 0 {
		t.Skip("no test programs")
	}
	for _, f := range files {
		a := analyzeFile(t, f)
		if !a.Parsed || !a.Checked {
			t.Errorf("%s: parsed=%v checked=%v", f, a.Parsed, a.Checked)
		}
		for _, d := range a.Diags {
			if !d.Warning {
				t.Errorf("%s: unexpected error %s: %s", f, d.Pos, d.Msg)
			}
		}
		if len(a.Occs) == 0 {
			t.Errorf("%s: empty index", f)
		}
		for _, o := range a.Occs {
			if o.Ent.Def.File == "" {
				continue
			}
			df := a.File(o.Ent.Def.File)
			if df == nil {
				t.Errorf("%s: %s defined in unreadable %s", f, o.Ent.Name, o.Ent.Def.File)
				continue
			}
			off := df.Offset(o.Ent.Def.Line, o.Ent.Def.Col)
			if o.Ent.Kind != compiler.EModule && (off < 0 || off+len(o.Ent.Name) > len(df.Src) || df.Src[off:off+len(o.Ent.Name)] != o.Ent.Name) {
				t.Errorf("%s: %s at %v: definition %v does not spell the name", f, o.Ent.Name, o.Loc, o.Ent.Def)
			}
		}
		b := analyzeFile(t, f)
		if len(a.Occs) != len(b.Occs) || len(a.Diags) != len(b.Diags) {
			t.Errorf("%s: second analysis differs: %d/%d occurrences, %d/%d diagnostics", f, len(a.Occs), len(b.Occs), len(a.Diags), len(b.Diags))
		}
	}
}

func TestAnalyzeErrorPrograms(t *testing.T) {
	files, _ := filepath.Glob("../tests/errors/*.bi")
	for _, f := range files {
		a := analyzeFile(t, f)
		errs := 0
		for _, d := range a.Diags {
			if !d.Warning {
				errs++
			}
		}
		if errs == 0 {
			t.Errorf("%s: expected errors", f)
		}
	}
}

func TestMemberCompletions(t *testing.T) {
	src := "struct P { int hp; str name; }\nimpl P { fn heal(ref self) -> { self.hp = 1; } }\nfn main() -> {\n    var p = P { hp: 1, name: \"x\" };\n    p.bilsCompletionMarker;\n}\n"
	a := compiler.Analyze("/tmp/x.bi", src, compiler.AnalyzeOptions{Std: std.Source{}, Force: true})
	cs, ok := a.MemberCompletions(compiler.Loc{File: "/tmp/x.bi", Line: 5, Col: 6})
	if !ok {
		t.Fatal("no receiver type at the dot")
	}
	got := map[string]bool{}
	for _, c := range cs {
		got[c.Label] = true
	}
	for _, w := range []string{"hp", "name", "heal"} {
		if !got[w] {
			t.Errorf("missing %s in %v", w, got)
		}
	}
}
