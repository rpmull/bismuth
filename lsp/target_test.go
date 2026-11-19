package lsp

import (
	"encoding/json"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestTargetSetting(t *testing.T) {
	s := NewServer(strings.NewReader(""), nil, Options{})
	want := map[string]string{"windows": "windows", "darwin": "darwin"}[runtime.GOOS]
	if want == "" {
		want = "linux"
	}
	if got := s.targetOS(); got != want {
		t.Errorf("default target %q, want this machine's %q", got, want)
	}
	// in order: an unknown target keeps the one before it
	for _, c := range []struct{ in, out string }{
		{`{"target":"windows"}`, "windows"},
		{`{"bismuth":{"target":"macos"}}`, "darwin"},
		{`{"target":"plan9"}`, "darwin"},
		{`{"target":""}`, want},
	} {
		s.applySettings(json.RawMessage(c.in))
		if got := s.targetOS(); got != c.out {
			t.Errorf("%s: target %q, want %q", c.in, got, c.out)
		}
	}
}

// Programs are checked against the target's std: os.pid() resolves through
// the per-OS file of that target.
func TestTargetStd(t *testing.T) {
	src := "import std.os;\nfn main() { print(\"{os.pid()}\"); }\n"
	path := filepath.Join(t.TempDir(), "main.bi")
	for _, target := range []string{"linux", "windows", "darwin"} {
		s := NewServer(strings.NewReader(""), nil, Options{})
		s.target = target
		a := s.analyzeText(path, src, true, false)
		for _, d := range a.Diags {
			if !d.Warning {
				t.Errorf("%s: %s: %s", target, d.Pos, d.Msg)
			}
		}
		other := "std/os/os_windows.bi"
		if target == "windows" {
			other = "std/os/os_unix.bi"
		}
		if f, ok := a.Files[other]; ok && f != nil {
			t.Errorf("%s: analysis loaded %s", target, other)
		}
	}
}
