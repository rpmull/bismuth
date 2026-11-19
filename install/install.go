package install

import (
	_ "embed"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

//go:embed assets/bismuth.svg
var iconSVG []byte

//go:embed assets/bismuth.ico
var iconICO []byte

// Install installs (or updates in place) the toolchain the options name,
// puts its directory on PATH and registers .bi files, printing what
// changed. Running it again is safe: unchanged files are left alone and
// PATH entries and file types are never added twice.
func Install(o Options) error {
	if err := o.defaults(); err != nil {
		return err
	}
	l, err := resolve(&o)
	if err != nil {
		return err
	}
	src := o.Source
	if src == "" {
		if src, err = os.Executable(); err != nil {
			return err
		}
	}
	if p, err := filepath.EvalSymlinks(src); err == nil {
		src = p
	}
	if err := os.MkdirAll(l.Bin, 0o755); err != nil {
		return err
	}
	cleanAside(l.Bin)
	old := l.ReadManifest()
	verNote := " " + o.Version
	if old != nil && old.Version != "" && old.Version != o.Version {
		verNote = fmt.Sprintf(" (%s → %s)", old.Version, o.Version)
	}
	var installed []string
	for i, t := range tools {
		from := src
		if i > 0 {
			from = filepath.Join(filepath.Dir(src), l.Exe(t))
			if _, err := os.Stat(from); err != nil {
				if _, err := os.Stat(filepath.Join(l.Bin, l.Exe(t))); err == nil {
					fmt.Fprintf(o.Out, "warning: no %s beside %s; the installed %s is left as it was\n", t, src, t)
				}
				continue
			}
		}
		to := filepath.Join(l.Bin, l.Exe(t))
		what, err := placeFile(from, to, l.GOOS)
		if err != nil {
			return fmt.Errorf("installing %s: %w", t, err)
		}
		installed = append(installed, t)
		switch what {
		case placedNew:
			fmt.Fprintf(o.Out, "installed %s %s in %s\n", t, o.Version, l.tilde(l.Bin))
		case placedUpdated:
			fmt.Fprintf(o.Out, "updated %s%s in %s\n", t, verNote, l.tilde(l.Bin))
		case placedUnchanged, placedSelf:
			fmt.Fprintf(o.Out, "%s %s is up to date in %s\n", t, o.Version, l.tilde(l.Bin))
		}
	}
	if err := l.writeManifest(&Manifest{Version: o.Version, Bin: l.Bin, Tools: installed, Installed: time.Now().UTC().Truncate(time.Second)}); err != nil {
		return err
	}

	var errs []error
	if !o.NoRegister {
		if err := registerFileType(&o, l); err != nil {
			errs = append(errs, fmt.Errorf("registering .bi files: %w", err))
		}
	}
	if !o.NoModifyPath {
		if err := addToPath(&o, l); err != nil {
			errs = append(errs, fmt.Errorf("adding %s to PATH: %w", l.Bin, err))
		}
	}
	return errors.Join(errs...)
}

// Uninstall removes what Install put in place: the binaries, the PATH
// entry and profile lines, the file type, and the install record. It
// leaves shared directories such as ~/.local/bin.
func Uninstall(o Options) error {
	if err := o.defaults(); err != nil {
		return err
	}
	l, err := resolve(&o)
	if err != nil {
		return err
	}
	var errs []error
	for _, t := range tools {
		p := filepath.Join(l.Bin, l.Exe(t))
		gone, err := removeFile(p)
		if err != nil && l.GOOS == "windows" {
			// the running bic.exe: move it out of the way and delete it
			// once it exits
			gone, err = true, removeRunning(p)
		}
		if err != nil {
			errs = append(errs, err)
		} else if gone {
			fmt.Fprintf(o.Out, "removed %s\n", l.tilde(p))
		}
	}
	cleanAside(l.Bin)
	if !o.NoModifyPath {
		if err := removeFromPath(&o, l); err != nil {
			errs = append(errs, err)
		}
	}
	if !o.NoRegister {
		if err := unregisterFileType(&o, l); err != nil {
			errs = append(errs, err)
		}
	}
	if _, err := removeFile(l.manifestPath()); err != nil {
		errs = append(errs, err)
	}
	removeEmptyDir(l.State)
	if l.GOOS == "windows" && !l.Prefix {
		// the Bismuth directory is ours alone
		removeEmptyDir(l.Bin)
		removeEmptyDir(l.Root)
	}
	if len(errs) == 0 {
		fmt.Fprintln(o.Out, "Bismuth is uninstalled")
	}
	return errors.Join(errs...)
}

// Installed returns the install recorded for the current user, or the
// machine-wide one, and its layout; nil when there is neither.
func Installed() (*Layout, *Manifest) {
	for _, sys := range []bool{false, true} {
		l, err := Resolve(Options{System: sys})
		if err != nil {
			continue
		}
		if m := l.ReadManifest(); m != nil {
			return l, m
		}
	}
	return nil, nil
}

// registerFileType tells the OS what a .bi file is.
func registerFileType(o *Options, l *Layout) error {
	switch l.GOOS {
	case "windows":
		icon := filepath.Join(l.State, "bismuth.ico")
		if _, err := writeFileAtomic(icon, iconICO, 0o644); err != nil {
			return err
		}
		r, err := o.registry(l)
		if err != nil {
			return err
		}
		changed, err := registerWindows(r, l, icon, o.Out)
		if err != nil {
			return err
		}
		if changed {
			fmt.Fprintln(o.Out, `registered .bi files (Bismuth.Source: open and edit in Notepad, "Run with bic")`)
			r.notifyAssoc()
		} else {
			fmt.Fprintln(o.Out, ".bi files are already registered")
		}
		return nil
	case "darwin":
		// see docs/tooling.md, "File types on macOS"
		return nil
	default:
		return registerMime(o, l)
	}
}

func unregisterFileType(o *Options, l *Layout) error {
	switch l.GOOS {
	case "windows":
		r, err := o.registry(l)
		if err != nil {
			return err
		}
		changed, err := unregisterWindows(r)
		if err != nil {
			return err
		}
		removeFile(filepath.Join(l.State, "bismuth.ico"))
		if changed {
			fmt.Fprintln(o.Out, "unregistered .bi files")
			r.notifyAssoc()
		}
		return nil
	case "darwin":
		return nil
	default:
		return unregisterMime(o, l)
	}
}

func addToPath(o *Options, l *Layout) error {
	if l.GOOS == "windows" {
		r, err := o.registry(l)
		if err != nil {
			return err
		}
		return addWindowsPath(o, r, l)
	}
	return addProfilePath(o, l)
}

func removeFromPath(o *Options, l *Layout) error {
	if l.GOOS == "windows" {
		r, err := o.registry(l)
		if err != nil {
			return err
		}
		return removeWindowsPath(o, r, l)
	}
	return removeProfilePath(o, l)
}
