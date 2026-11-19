package main

import (
	"os"
	"path/filepath"

	"git.philab.io/ryan/bismuth/compiler/backend"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/opt"
)

// writeExe compiles the IR module to a native executable for the target OS.
func writeExe(m *ir.Module, path string, p profile, target string) error {
	img, err := backend.Compile(m, backend.Options{
		OptLevel: p.level, Size: p.size, FramePointer: p.framePointers(),
		OS: target, Name: filepath.Base(path),
	})
	if err != nil {
		return err
	}
	return os.WriteFile(path, img, 0755)
}

// optimize runs the IR optimizer at the profile's level (1-3, or -Os).
func optimize(m *ir.Module, p profile) error {
	return opt.OptimizeWith(&opt.Ctx{M: m, Size: p.size}, p.level)
}
