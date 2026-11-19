package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/backend"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/macho"
	"git.philab.io/ryan/bismuth/compiler/opt"
)

// writeExe compiles the IR module to a native executable for the target OS
// and architecture, with the profile's code generation options. A Windows
// executable gets its resources from the packaging flags; with --app, a
// macOS build is a .app bundle at path.
func writeExe(m *ir.Module, path string, p profile, target, arch string, gui bool, app *appFlags) error {
	opts := backend.Options{
		OptLevel: p.level, Size: p.size, FramePointer: p.framePointers(), DebugInfo: p.g,
		OS: target, Arch: arch, Name: filepath.Base(path), GUI: gui,
	}
	var bundle *macho.Bundle
	var err error
	switch {
	case target == "windows":
		if opts.Resources, err = app.winResources(path, gui); err != nil {
			return err
		}
	case target == "darwin" && *app.app:
		if bundle, err = app.bundle(path); err != nil {
			return err
		}
		opts.Name = bundle.Executable
	}
	// with debug information, a Windows executable's PDB goes beside it
	pdbPath := strings.TrimSuffix(path, filepath.Ext(path)) + ".pdb"
	if abs, err := filepath.Abs(pdbPath); err == nil {
		opts.PDBName = abs
	}
	img, pdb, err := backend.CompileDebug(m, opts)
	if err != nil {
		return err
	}
	if pdb != nil {
		if err := os.WriteFile(pdbPath, pdb, 0644); err != nil {
			return err
		}
	}
	if bundle != nil {
		err = writeBundle(img, path, bundle)
	} else {
		err = os.WriteFile(path, img, 0755)
	}
	if err == nil && *app.signIdentity != "" {
		err = codesign(path, *app.signIdentity)
	}
	return err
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
