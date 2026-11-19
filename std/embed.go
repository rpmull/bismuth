// Package std embeds the Bismuth standard library sources.
package std

import (
	"embed"
	"io/fs"
	"path"
	"strings"
)

//go:embed *.bi core/*.bi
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
