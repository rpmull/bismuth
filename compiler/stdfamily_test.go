package compiler

import (
	"path/filepath"
	"regexp"
	"testing"

	"git.philab.io/ryan/bismuth/std"
)

// famSource is the standard library plus std.fam, a module whose structs
// extend one another.
type famSource struct{ std.Source }

func (s famSource) Module(name string) (map[string]string, bool) {
	if name == "std.fam" {
		return map[string]string{
			"fam/fam.bi": `struct Base {
    virtual fn name(view self) : str;
    virtual fn loud(view self) : bool { false }
}
fn make() : Shared<Base> { new Derived { n: 1 } }
`,
			"fam/derived.bi": `struct Derived : Base {
    int n;
    fn name(view self) : str { "derived" }
    fn loud(view self) : bool { true }
}
`,
		}, true
	}
	return s.Source.Module(name)
}

// A std module's struct families are known before calls are compiled, so
// Derived's vtable holds its slots. (tests/run/audio_mix.bi runs calls
// through std.audio's Backend family end to end.)
func TestStdFamilies(t *testing.T) {
	dir := writeFiles(t, map[string]string{
		"main.bi": "import std.fam;\nfn main() {\n    let b = fam.make();\n    print(\"{b.name()} {b.loud()}\");\n}\n",
	})
	res := CompileFile(filepath.Join(dir, "main.bi"), famSource{std.Source{OS: "linux"}}, &Config{NoLint: true})
	if res.Diags.HasErrors() {
		t.Fatal(FormatDiags(res.Diags, false))
	}
	ir := res.Module.String()
	// Derived's vtable: parent, drop, then its two slots
	if !regexp.MustCompile(`global @\.vt\.Derived\S* size=32 `).MatchString(ir) {
		t.Errorf("Derived's vtable lacks its slots:\n%s", ir)
	}
}
