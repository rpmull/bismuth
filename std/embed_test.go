package std

import (
	"bytes"
	"encoding/base64"
	"os"
	"regexp"
	"strings"
	"testing"
)

func TestModules(t *testing.T) {
	has := map[string]bool{}
	for _, m := range (Source{}).Modules() {
		has[m] = true
	}
	for _, want := range []string{"std.core", "std.io.fs", "std.io.stdin", "std.net", "std.net.http", "std.net.tls", "std.os", "std.os.process", "std.time", "std.cli", "std.gfx", "std.gfx.image", "std.gfx.model", "std.io.compression.lz4", "std.ui", "std.gamepad", "std.db.sqlite", "std.rand", "std.noise", "std.collision", "std.io.compression.deflate", "std.io.compression.zlib", "std.io.compression.gzip", "std.crypto", "std.encoding.hex", "std.encoding.base64", "std.uuid", "std.encoding.json", "std.audio", "std.interop.com", "std.encoding.csv", "std.encoding.toml", "std.text.regex"} {
		if !has[want] {
			t.Errorf("missing module %s", want)
		}
	}
	for _, not := range []string{"std.io", "std.db", "std.interop", "std.io.compression", "std.io.fs.fs_windows", "net", "fs", "std.encoding", "std.text"} {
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

// The built-in font in ui/fontdata.bi must be ui/fonts/InstrumentSans-UI.ttf,
// whose licence (ui/fonts/OFL.txt) it is distributed under.
func TestUIFontData(t *testing.T) {
	src, err := os.ReadFile("ui/fontdata.bi")
	if err != nil {
		t.Fatal(err)
	}
	ttf, err := os.ReadFile("ui/fonts/InstrumentSans-UI.ttf")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat("ui/fonts/OFL.txt"); err != nil {
		t.Fatal(err)
	}
	var b64 strings.Builder
	for _, m := range regexp.MustCompile(`(?m)^\s+"([A-Za-z0-9+/=]+)",$`).FindAllStringSubmatch(string(src), -1) {
		b64.WriteString(m[1])
	}
	got, err := base64.StdEncoding.DecodeString(b64.String())
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, ttf) {
		t.Errorf("ui/fontdata.bi holds %d bytes that differ from ui/fonts/InstrumentSans-UI.ttf (%d bytes)", len(got), len(ttf))
	}
	if _, ok := (Source{}).File("ui/fonts/OFL.txt"); ok {
		t.Errorf("ui/fonts is compiled into bic")
	}
}
