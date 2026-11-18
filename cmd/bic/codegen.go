package main

import (
	"os"

	"git.philab.io/ryan/bismuth/compiler/backend"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/opt"
)

// writeExe compiles the IR module to a native ELF executable.
func writeExe(m *ir.Module, path string, olevel int) error {
	img, err := backend.Compile(m, backend.Options{OptLevel: olevel})
	if err != nil {
		return err
	}
	return os.WriteFile(path, img, 0755)
}

// optimize runs the IR optimizer at the given level (0-3).
func optimize(m *ir.Module, level int) error { return opt.Optimize(m, level) }
