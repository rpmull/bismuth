// Package install puts the Bismuth toolchain (bic, and bils when it sits
// beside bic) on a machine, updates it in place and takes it off again,
// following what established toolchains do on each OS:
//
//   - Linux and macOS: binaries in ~/.local/bin (XDG), PATH through a
//     small env script sourced from the shell profiles as rustup does, and
//     on Linux a shared-mime-info type for .bi files.
//   - Windows: binaries in %LOCALAPPDATA%\Programs\Bismuth\bin, the user
//     Path in HKCU\Environment, and a .bi file association under
//     HKCU\Software\Classes.
//
// `bic install`, `bic uninstall` and `bic upgrade` are thin wrappers over
// Install, Uninstall and Upgrade.
package install

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// Options says where and how to install. The zero value installs for the
// current user on this machine.
type Options struct {
	// System installs machine-wide: /usr/local on Linux and macOS,
	// %ProgramFiles%\Bismuth on Windows (with HKLM for PATH and file
	// types). It needs root or an administrator.
	System bool
	// Prefix installs under this directory instead: binaries in Prefix/bin.
	Prefix string
	// NoModifyPath leaves PATH (shell profiles, the Windows Path) alone.
	NoModifyPath bool
	// NoRegister leaves file types alone (.bi stays unknown to the OS).
	NoRegister bool
	// RegistryRoot, on Windows, is a key under HKCU (or HKLM with System)
	// that stands in for both Environment and Software\Classes: Path goes
	// to RegistryRoot\Environment, file types to RegistryRoot\Classes, and
	// nothing is broadcast. Tests and CI use it to leave the host's real
	// settings alone.
	RegistryRoot string

	// Source is the bic binary to install (default: the running one). bils
	// is installed with it when the same directory has one.
	Source string
	// Version is the version of Source, recorded for `bic version`.
	Version string
	// Out gets the report of what changed (default os.Stdout).
	Out io.Writer

	// For tests: the OS whose conventions apply (default runtime.GOOS),
	// the home directory (default os.UserHomeDir), the environment
	// (default os.Getenv) and the Windows registry (default the real one).
	GOOS     string
	Home     string
	Getenv   func(string) string
	Registry Registry
}

// Layout is where an install lives.
type Layout struct {
	GOOS   string
	System bool
	Prefix bool   // installed under an explicit --prefix
	Home   string // the user's home directory
	Root   string // Windows: the Bismuth directory; elsewhere the prefix (~/.local)
	Bin    string // where bic and bils go
	Data   string // shared data: ~/.local/share ($XDG_DATA_HOME), PREFIX/share; Windows: Root
	State  string // install.json, env scripts, the icon: Data/bismuth; Windows: Root
}

func (o *Options) defaults() error {
	if o.GOOS == "" {
		o.GOOS = runtime.GOOS
	}
	if o.Getenv == nil {
		o.Getenv = os.Getenv
	}
	if o.Out == nil {
		o.Out = os.Stdout
	}
	if o.Home == "" {
		h, err := os.UserHomeDir()
		if err != nil && !o.System && o.Prefix == "" {
			return fmt.Errorf("no home directory: %v (use --prefix)", err)
		}
		o.Home = h
	}
	if o.Prefix != "" {
		p, err := filepath.Abs(o.Prefix)
		if err != nil {
			return err
		}
		o.Prefix = p
	}
	return nil
}

// Resolve works out where an install with these options lives.
func Resolve(o Options) (*Layout, error) {
	if err := o.defaults(); err != nil {
		return nil, err
	}
	return resolve(&o)
}

func resolve(o *Options) (*Layout, error) {
	l := &Layout{GOOS: o.GOOS, System: o.System, Prefix: o.Prefix != "", Home: o.Home}
	if o.GOOS == "windows" {
		switch {
		case o.Prefix != "":
			l.Root = o.Prefix
		case o.System:
			pf := o.Getenv("ProgramFiles")
			if pf == "" {
				return nil, errors.New("%ProgramFiles% is not set")
			}
			l.Root = filepath.Join(pf, "Bismuth")
		default:
			local := o.Getenv("LOCALAPPDATA")
			if local == "" {
				local = filepath.Join(o.Home, "AppData", "Local")
			}
			l.Root = filepath.Join(local, "Programs", "Bismuth")
		}
		l.Bin = filepath.Join(l.Root, "bin")
		l.Data = l.Root
		l.State = l.Root
		return l, nil
	}
	switch {
	case o.Prefix != "":
		l.Root = o.Prefix
		l.Data = filepath.Join(o.Prefix, "share")
	case o.System:
		l.Root = "/usr/local"
		l.Data = "/usr/local/share"
	default:
		l.Root = filepath.Join(o.Home, ".local")
		l.Data = filepath.Join(o.Home, ".local", "share")
		if x := o.Getenv("XDG_DATA_HOME"); filepath.IsAbs(x) {
			l.Data = x
		}
	}
	l.Bin = filepath.Join(l.Root, "bin")
	l.State = filepath.Join(l.Data, "bismuth")
	return l, nil
}

// Exe is the file name of a tool on the layout's OS.
func (l *Layout) Exe(tool string) string {
	if l.GOOS == "windows" {
		return tool + ".exe"
	}
	return tool
}

// tools are installed in this order; bic must be first (it's the one that
// is always there).
var tools = []string{"bic", "bils"}

// tilde shortens a path under the home directory for messages.
func (l *Layout) tilde(p string) string {
	if l.Home != "" && l.GOOS != "windows" {
		if rel, err := filepath.Rel(l.Home, p); err == nil && !strings.HasPrefix(rel, "..") {
			return filepath.Join("~", rel)
		}
	}
	return p
}
