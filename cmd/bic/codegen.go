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
// and architecture, with the profile's code generation options.
func writeExe(m *ir.Module, path string, p profile, target, arch string, gui bool) error {
	img, err := backend.Compile(m, backend.Options{
		OptLevel: p.level, Size: p.size, FramePointer: p.framePointers(),
		OS: target, Arch: arch, Name: filepath.Base(path), GUI: gui,
	})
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

// optimize runs the IR optimizer at the profile's level (1-3, or -Os).
func optimize(m *ir.Module, p profile) error {
	return opt.OptimizeWith(&opt.Ctx{M: m, Size: p.size}, p.level)
}
