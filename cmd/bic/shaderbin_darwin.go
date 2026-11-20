package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
)

// the oldest macOS the libraries load on
const metalMinMacOS = "11.0"

// metalID names the Metal compiler, asked once per bic run.
var metalID = sync.OnceValue(func() string {
	v, _ := exec.Command("xcrun", "-sdk", "macosx", "metal", "--version").CombinedOutput()
	return "metal " + strings.TrimSpace(string(v)) + " min " + metalMinMacOS
})

func shaderCompilerID(kind string) string {
	if kind != "metallib" {
		return kind
	}
	return metalID()
}

// compileMetalLib compiles MSL to a Metal library with Xcode's tools.
func compileMetalLib(msl, name string) ([]byte, error) {
	if _, err := exec.LookPath("xcrun"); err != nil {
		return nil, errNoCompiler
	}
	if err := exec.Command("xcrun", "-sdk", "macosx", "-f", "metal").Run(); err != nil {
		return nil, errNoCompiler // Command Line Tools without the Metal toolchain
	}
	dir, err := os.MkdirTemp("", "bic-metal")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	src := filepath.Join(dir, name+".metal")
	air := filepath.Join(dir, name+".air")
	lib := filepath.Join(dir, name+".metallib")
	if err := os.WriteFile(src, []byte(msl), 0o644); err != nil {
		return nil, err
	}
	if out, err := exec.Command("xcrun", "-sdk", "macosx", "metal", "-c", "-mmacosx-version-min="+metalMinMacOS, "-o", air, src).CombinedOutput(); err != nil {
		return nil, fmt.Errorf("metal: %v: %s", err, out)
	}
	if out, err := exec.Command("xcrun", "-sdk", "macosx", "metallib", "-o", lib, air).CombinedOutput(); err != nil {
		return nil, fmt.Errorf("metallib: %v: %s", err, out)
	}
	return os.ReadFile(lib)
}

func compileDXBC(hlsl, name, entry, profile string) ([]byte, error) { return nil, errNoCompiler }
