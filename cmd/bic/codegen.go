package main

import (
	"errors"
	"os"
	"path/filepath"

	"git.philab.io/ryan/bismuth/compiler/backend"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/opt"
)

// writeExe compiles the IR module to a native executable for the target OS
// and architecture.
func writeExe(m *ir.Module, path string, olevel int, target, arch string, gui bool) error {
	img, err := backend.Compile(m, backend.Options{OptLevel: olevel, OS: target, Arch: arch, Name: filepath.Base(path), GUI: gui})
	if err != nil {
		return err
	}
	return os.WriteFile(path, img, 0755)
}

// unsupported reports whether err is the arm64 backend declining IR it
// can't compile yet.
func unsupported(err error) bool {
	var u *backend.UnsupportedError
	return errors.As(err, &u)
}

// optimize runs the IR optimizer at the given level (0-3).
func optimize(m *ir.Module, level int) error { return opt.Optimize(m, level) }
