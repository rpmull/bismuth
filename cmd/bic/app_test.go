package main

import (
	"bytes"
	"debug/pe"
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/std"
)

func parseApp(t *testing.T, args ...string) *appFlags {
	t.Helper()
	fs := flag.NewFlagSet("build", flag.ContinueOnError)
	a := addAppFlags(fs)
	if err := fs.Parse(args); err != nil {
		t.Fatal(err)
	}
	return a
}

func windowModule(t *testing.T, target string) *ir.Module {
	t.Helper()
	src := filepath.Join("..", "..", "examples", "window", "main.bi")
	res := compiler.CompileFile(src, std.Source{OS: target}, &compiler.Config{NoLint: true, Target: target})
	if res.Diags.HasErrors() {
		t.Fatal(compiler.FormatDiags(res.Diags, false))
	}
	return res.Module
}

const appIcon = "../../install/assets/bismuth-app.png"

func TestAppFlagChecks(t *testing.T) {
	for _, c := range []struct {
		args        []string
		cmd, target string
		ok          bool
	}{
		{nil, "build", "linux", true},
		{[]string{"--app"}, "build", "linux", false},
		{[]string{"--icon", "x.png"}, "build", "linux", false},
		{[]string{"--app"}, "run", "darwin", false},
		{[]string{"--app", "--icon", appIcon}, "build", "darwin", true},
		{[]string{"--icon", "x.png"}, "build", "darwin", false},
		{[]string{"--manifest", "m.xml"}, "build", "darwin", false},
		{[]string{"--icon", appIcon, "--app-version", "1.2"}, "build", "windows", true},
		{[]string{"--icon", "missing.png"}, "build", "windows", false},
		{[]string{"--app-version", "1.x"}, "build", "windows", false},
		{[]string{"--sign-identity", "Developer ID Application: X"}, "build", "windows", false},
	} {
		err := parseApp(t, c.args...).check(c.cmd, c.target)
		if (err == nil) != c.ok {
			t.Errorf("%v (%s, %s): %v", c.args, c.cmd, c.target, err)
		}
	}
}

func TestAppBundle(t *testing.T) {
	m := windowModule(t, "darwin")
	app := parseApp(t, "--app", "--icon", appIcon, "--app-name", "Bismuth Window", "--app-version", "2.1")
	if err := app.check("build", "darwin"); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	path := app.bundlePath(filepath.Join(dir, "Window"), "main.bi")
	if path != filepath.Join(dir, "Window.app") {
		t.Fatalf("bundle path %s", path)
	}
	for i := 0; i < 2; i++ { // the second build replaces the first
		if err := writeExe(m, path, profiles["default"], "darwin", "amd64", false, app); err != nil {
			t.Fatal(err)
		}
	}
	for _, f := range []string{"Info.plist", "MacOS/Bismuth Window", "Resources/AppIcon.icns", "_CodeSignature/CodeResources"} {
		if _, err := os.Stat(filepath.Join(path, "Contents", f)); err != nil {
			t.Error(err)
		}
	}
	if fi, err := os.Stat(filepath.Join(path, "Contents", "MacOS", "Bismuth Window")); err == nil && fi.Mode()&0o111 == 0 {
		t.Error("the executable is not executable")
	}
	info, _ := os.ReadFile(filepath.Join(path, "Contents", "Info.plist"))
	for _, want := range []string{"<string>local.bismuth.bismuth-window</string>", "<string>2.1</string>", "<key>NSHighResolutionCapable</key>\n\t<true/>"} {
		if !bytes.Contains(info, []byte(want)) {
			t.Errorf("Info.plist lacks %q", want)
		}
	}
	// something else in the way is not replaced
	other := filepath.Join(dir, "Other.app")
	os.WriteFile(other, []byte("x"), 0o644)
	if err := writeExe(m, other, profiles["default"], "darwin", "amd64", false, app); err == nil {
		t.Error("overwrote a file that is not a bundle")
	}
}

func TestWindowsResourcesFromFlags(t *testing.T) {
	m := windowModule(t, "windows")
	app := parseApp(t, "--icon", appIcon, "--app-version", "3.4.5", "--company", "Example Ltd")
	exe := filepath.Join(t.TempDir(), "win.exe")
	if err := writeExe(m, exe, profiles["default"], "windows", "amd64", true, app); err != nil {
		t.Fatal(err)
	}
	f, err := pe.Open(exe)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	data, err := f.Section(".rsrc").Data()
	if err != nil {
		t.Fatal(err)
	}
	u16 := func(s string) []byte {
		var b []byte
		for _, c := range s {
			b = append(b, byte(c), 0)
		}
		return b
	}
	for _, want := range [][]byte{u16("Example Ltd"), u16("3.4.5"), u16("win.exe"), []byte("PerMonitorV2"), []byte("\x89PNG")} {
		if !bytes.Contains(data, want) {
			t.Errorf(".rsrc lacks %q", strings.ReplaceAll(string(want), "\x00", ""))
		}
	}
}
