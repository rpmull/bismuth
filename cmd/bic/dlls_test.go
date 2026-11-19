package main

import (
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/std"
)

// examples/particles imports gfx.dll: missing until it sits beside the
// executable or the source, with gfx.c named as the way to build it.
func TestMissingDLLsNamesTheLibraryAndItsSource(t *testing.T) {
	src := filepath.Join("..", "..", "examples", "particles", "main.bi")
	res := compiler.CompileFile(src, std.Source{OS: "windows"}, &compiler.Config{NoLint: true, Target: "windows"})
	if res.Diags.HasErrors() {
		t.Fatal(compiler.FormatDiags(res.Diags, false))
	}
	dir := t.TempDir()
	exe := filepath.Join(dir, "main.exe")
	if err := writeExe(res.Module, exe, profiles["default"], "windows", "amd64", false, addAppFlags(flag.NewFlagSet("build", flag.ContinueOnError))); err != nil {
		t.Fatal(err)
	}
	// a Windows directory with the system's DLLs in it
	root := filepath.Join(dir, "Windows")
	sys := filepath.Join(root, "System32")
	os.MkdirAll(sys, 0o755)
	for _, d := range []string{"ucrtbase.dll", "kernel32.dll", "ws2_32.dll", "user32.dll", "bcrypt.dll", "secur32.dll", "crypt32.dll", "ntdll.dll", "advapi32.dll"} {
		os.WriteFile(filepath.Join(sys, d), nil, 0o644)
	}
	env := func(k string) string {
		if k == "SystemRoot" {
			return root
		}
		return ""
	}
	miss := missingDLLs(exe, nil, env)
	if len(miss) != 1 || miss[0] != "gfx.dll" {
		t.Fatalf("missing %v, want [gfx.dll]", miss)
	}
	help := dllHelp(miss, exe, src)
	if !strings.Contains(help, "gfx.c") || !strings.Contains(help, "cl /LD gfx.c") {
		t.Errorf("help doesn't say how to build gfx.dll: %s", help)
	}
	if miss := missingDLLs(exe, []string{filepath.Join(dir, "elsewhere")}, env); len(miss) != 1 {
		t.Errorf("missing %v", miss)
	}
	os.WriteFile(filepath.Join(dir, "gfx.dll"), nil, 0o644)
	if miss := missingDLLs(exe, nil, env); len(miss) != 0 {
		t.Errorf("gfx.dll beside main.exe, still missing %v", miss)
	}
}
