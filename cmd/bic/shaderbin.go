package main

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"runtime"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/compiler/shader"
)

// Precompiled shader binaries (issue #68). Where bic runs on Windows it
// compiles each shader stage's HLSL to DXBC with d3dcompiler_47.dll, and
// on macOS its MSL to a Metal library with Xcode's metal and metallib, so
// the program creates its D3D and Metal shaders from bytecode instead of
// compiling them when it starts. Elsewhere the program falls back to
// compiling the source at load (and D3D caches what it compiled).
//
// Binaries are cached under the user's cache folder (bismuth/shaders),
// keyed by a hash of the compiler, its options and the source, so a
// rebuild compiles only the stages that changed. BIC_SHADER_BINARIES=0
// turns precompiling off.

// errNoCompiler means the host has no compiler for that binary: no
// warning, the program compiles the source at load.
var errNoCompiler = errors.New("no compiler on this host")

// shaderProfile is the D3D target of a stage, as D3DCompile names it.
func shaderProfile(s shader.Stage) string {
	switch s {
	case shader.Vertex:
		return "vs_5_0"
	case shader.Fragment:
		return "ps_5_0"
	}
	return "cs_5_0"
}

// precompileHook returns the compiler.Config.Precompile for a build for
// target (linux, windows or darwin), or for every target the host can
// serve when all is set (bic shader).
func precompileHook(target string, all bool) func(*compiler.ShaderOut) error {
	if os.Getenv("BIC_SHADER_BINARIES") == "0" {
		return nil
	}
	dxbc := runtime.GOOS == "windows" && (all || target == "windows")
	metal := runtime.GOOS == "darwin" && (all || target == "darwin")
	if !dxbc && !metal {
		return nil
	}
	return func(out *compiler.ShaderOut) error {
		var errs []error
		if dxbc {
			b, err := cachedBinary("dxbc", shaderProfile(out.Module.Stage)+"\x00"+out.Module.EntryName()+"\x00"+out.HLSL, func() ([]byte, error) {
				return compileDXBC(out.HLSL, out.Module.Name, out.Module.EntryName(), shaderProfile(out.Module.Stage))
			})
			if err == nil {
				out.DXBC = b
			} else if !errors.Is(err, errNoCompiler) {
				errs = append(errs, err)
			}
		}
		if metal {
			b, err := cachedBinary("metallib", out.MSL, func() ([]byte, error) { return compileMetalLib(out.MSL, out.Module.Name) })
			if err == nil {
				out.MetalLib = b
			} else if !errors.Is(err, errNoCompiler) {
				errs = append(errs, err)
			}
		}
		return errors.Join(errs...)
	}
}

// cachedBinary returns the binary made from key's source, from the cache
// when an earlier build made it.
func cachedBinary(kind, key string, make func() ([]byte, error)) ([]byte, error) {
	sum := sha256.Sum256([]byte(kind + "\x00" + shaderCompilerID(kind) + "\x00" + key))
	dir := ""
	if base, err := os.UserCacheDir(); err == nil {
		dir = filepath.Join(base, "bismuth", "shaders")
	}
	path := filepath.Join(dir, hex.EncodeToString(sum[:16])+"."+kind)
	if dir != "" {
		if b, err := os.ReadFile(path); err == nil && len(b) > 0 {
			return b, nil
		}
	}
	b, err := make()
	if err != nil {
		return nil, err
	}
	if dir != "" && os.MkdirAll(dir, 0o755) == nil {
		// a file of its own, renamed into place: builds running at once
		// never read half of one
		if f, err := os.CreateTemp(dir, "*.tmp"); err == nil {
			_, werr := f.Write(b)
			if f.Close() == nil && werr == nil && os.Rename(f.Name(), path) == nil {
				return b, nil
			}
			os.Remove(f.Name())
		}
	}
	return b, nil
}
