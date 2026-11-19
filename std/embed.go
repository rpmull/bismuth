// Package std embeds the Bismuth standard library sources.
package std

import (
	"embed"
	"io/fs"
	"path"
	"strings"
)

//go:embed *.bi core/*.bi gfx/*.bi collections/*.bi linq/*.bi
var files embed.FS

// Source serves std modules for one target OS: a module is either
// std/<name>.bi or the .bi files of directory std/<name>/. Files named
// <base>_<os>.bi belong to that OS only, and <base>_unix.bi to Linux and
// macOS; the others are shared. A module std/<name>.bi also takes the
// std/<name>_<os>.bi (or _unix) files beside it. The "core" module is the
// prelude.
type Source struct {
	// OS is the target: "linux" (the default when empty), "windows" or "darwin".
	OS string
}

var osNames = []string{"linux", "windows", "darwin", "unix"}

func (s Source) target() string {
	if s.OS == "" {
		return "linux"
	}
	return s.OS
}

// fileOS returns the OS a std file name is restricted to, or "".
func fileOS(name string) string {
	base := strings.TrimSuffix(path.Base(name), ".bi")
	for _, o := range osNames {
		if strings.HasSuffix(base, "_"+o) {
			return o
		}
	}
	return ""
}

// wants reports whether a file restricted to o is part of the target's build.
func (s Source) wants(o string) bool {
	t := s.target()
	switch o {
	case "":
		return true
	case "unix":
		return t == "linux" || t == "darwin"
	}
	return o == t
}

func (Source) Prelude() []string { return []string{"core"} }

func (s Source) Module(name string) (map[string]string, bool) {
	out := map[string]string{}
	if ents, err := fs.ReadDir(files, name); err == nil {
		for _, e := range ents {
			if strings.HasSuffix(e.Name(), ".bi") && s.wants(fileOS(e.Name())) {
				b, _ := files.ReadFile(path.Join(name, e.Name()))
				out[path.Join(name, e.Name())] = string(b)
			}
		}
		return out, len(out) > 0
	}
	if fileOS(name+".bi") != "" {
		return nil, false // per-OS files are parts of a module, not modules
	}
	b, err := files.ReadFile(name + ".bi")
	if err != nil {
		return nil, false
	}
	out[name+".bi"] = string(b)
	for _, o := range osNames {
		if !s.wants(o) {
			continue
		}
		part := name + "_" + o + ".bi"
		if b, err := files.ReadFile(part); err == nil {
			out[part] = string(b)
		}
	}
	return out, true
}

// File returns the source of one std file, by its embedded path ("net.bi",
// "core/vec.bi") or as diagnostics name it ("std/net.bi").
func (Source) File(name string) (string, bool) {
	b, err := files.ReadFile(strings.TrimPrefix(name, "std/"))
	if err != nil {
		return "", false
	}
	return string(b), true
}

// Files lists every embedded std file as "std/<path>".
func (Source) Files() []string {
	var out []string
	fs.WalkDir(files, ".", func(p string, d fs.DirEntry, err error) error {
		if err == nil && !d.IsDir() && strings.HasSuffix(p, ".bi") {
			out = append(out, "std/"+p)
		}
		return nil
	})
	return out
}

// Modules lists the importable std module names.
func (Source) Modules() []string {
	var out []string
	ents, _ := fs.ReadDir(files, ".")
	for _, e := range ents {
		n := strings.TrimSuffix(e.Name(), ".bi")
		// fs_windows.bi and the like are parts of fs, not modules of their own
		if (e.IsDir() || strings.HasSuffix(e.Name(), ".bi")) && fileOS(e.Name()) == "" {
			out = append(out, n)
		}
	}
	return out
}

// TargetOS reports the OS this source is for (linux, windows or darwin), so
// the compiler can lay out C types for it.
func (s Source) TargetOS() string { return s.target() }
