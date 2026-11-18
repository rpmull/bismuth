package main

import (
	"os"

	"git.philab.io/ryan/bismuth/compiler/backend"
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// writeExe compiles the IR module to a native ELF executable.
func writeExe(m *ir.Module, path string, olevel int) error {
	img, err := backend.Compile(m, backend.Options{OptLevel: olevel})
	if err != nil {
		return err
	}
	return os.WriteFile(path, img, 0755)
}

// optimize is wired to package opt once it is complete.
func optimize(m *ir.Module, level int) error { return nil }
