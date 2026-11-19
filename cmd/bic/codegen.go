package main

import (
	"os"
	"path/filepath"

	"git.philab.io/ryan/bismuth/compiler/backend"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/opt"
)

// writeExe compiles the IR module to a native executable for the target OS.
func writeExe(m *ir.Module, path string, olevel int, target string, gui bool) error {
	img, err := backend.Compile(m, backend.Options{OptLevel: olevel, OS: target, Name: filepath.Base(path), GUI: gui})
	if err != nil {
		return err
	}
	return os.WriteFile(path, img, 0755)
}

// optimize runs the IR optimizer at the given level (0-3).
func optimize(m *ir.Module, level int) error { return opt.Optimize(m, level) }
