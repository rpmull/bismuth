package std

import "testing"

func TestModulesSkipOSParts(t *testing.T) {
	has := map[string]bool{}
	for _, m := range (Source{}).Modules() {
		has[m] = true
	}
	for _, want := range []string{"core", "fs", "net", "os", "time"} {
		if !has[want] {
			t.Errorf("missing module %s", want)
		}
	}
	for _, part := range []string{"fs_windows", "fs_unix", "net_linux", "os_unix", "net_darwin"} {
		if has[part] {
			t.Errorf("%s listed as a module", part)
		}
	}
}

func TestModuleParts(t *testing.T) {
	for _, c := range []struct {
		os, part string
		in       bool
	}{
		{"linux", "fs_linux.bi", true}, {"linux", "fs_unix.bi", true}, {"linux", "fs_windows.bi", false},
		{"windows", "fs_windows.bi", true}, {"windows", "fs_unix.bi", false},
		{"darwin", "fs_darwin.bi", true}, {"darwin", "fs_unix.bi", true}, {"darwin", "fs_linux.bi", false},
	} {
		files, ok := Source{OS: c.os}.Module("fs")
		if !ok {
			t.Fatalf("%s: no fs module", c.os)
		}
		if _, got := files[c.part]; got != c.in {
			t.Errorf("%s: fs has %s = %v, want %v", c.os, c.part, got, c.in)
		}
	}
	if _, ok := (Source{}).Module("fs_windows"); ok {
		t.Error("fs_windows is importable on its own")
	}
}
