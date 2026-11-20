package std

import "testing"

func TestModules(t *testing.T) {
	has := map[string]bool{}
	for _, m := range (Source{}).Modules() {
		has[m] = true
	}
	for _, want := range []string{"std.core", "std.io.fs", "std.net", "std.net.http", "std.net.tls", "std.os", "std.time", "std.gfx", "std.gfx.image", "std.io.compression.lz4", "std.crypto", "std.encoding.hex", "std.encoding.base64", "std.uuid"} {
		if !has[want] {
			t.Errorf("missing module %s", want)
		}
	}
	for _, not := range []string{"std.io", "std.interop", "std.encoding", "std.io.compression", "std.io.fs.fs_windows", "net", "fs"} {
		if has[not] {
			t.Errorf("%s listed as a module", not)
		}
	}
}

func TestModuleParts(t *testing.T) {
	for _, c := range []struct {
		os, part string
		in       bool
	}{
		{"linux", "io/fs/fs_linux.bi", true}, {"linux", "io/fs/fs_unix.bi", true}, {"linux", "io/fs/fs_windows.bi", false},
		{"windows", "io/fs/fs_windows.bi", true}, {"windows", "io/fs/fs_unix.bi", false},
		{"darwin", "io/fs/fs_darwin.bi", true}, {"darwin", "io/fs/fs_unix.bi", true}, {"darwin", "io/fs/fs_linux.bi", false},
	} {
		files, ok := Source{OS: c.os}.Module("std.io.fs")
		if !ok {
			t.Fatalf("%s: no std.io.fs module", c.os)
		}
		if _, got := files[c.part]; got != c.in {
			t.Errorf("%s: std.io.fs has %s = %v, want %v", c.os, c.part, got, c.in)
		}
	}
	for _, bad := range []string{"fs", "std.io", "std.io.fs.fs_windows", "std", "std.", "std..net", "std.net/../os"} {
		if _, ok := (Source{}).Module(bad); ok {
			t.Errorf("%s is importable", bad)
		}
	}
	files, _ := (Source{}).Module("std.net")
	for k := range files {
		if k != "net/net.bi" && k != "net/net_linux.bi" && k != "net/net_unix.bi" {
			t.Errorf("std.net has %s", k)
		}
	}
}
