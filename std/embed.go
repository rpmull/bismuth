// Package std embeds the Bismuth standard library sources.
package std

import (
	"embed"
	"io/fs"
	"path"
	"strings"
)

// ui/fonts holds the source of ui/fontdata.bi and its licence, not std code.
//
//go:embed audio cli collections collision core crypto db encoding gamepad gfx interop io linq net noise os rand text time uuid window ui/*.bi
var files embed.FS

// Root is the namespace the standard library lives in: std.net is
// directory std/net, std.net.http is std/net/http, and so on.
const Root = "std"

// Source serves std modules for one target OS. A module is a namespace,
// std.<a>.<b>, made of the .bi files directly in directory std/<a>/<b>/
// (the namespaces nested in it are directories of their own). Files named
// <base>_<os>.bi belong to that OS only, and <base>_unix.bi to Linux and
// macOS; the others are shared. std.core is the prelude.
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

func (Source) Prelude() []string { return []string{Root + ".core"} }

// dir maps a namespace (std.net.http) to its embedded directory (net/http).
func dir(name string) (string, bool) {
	rest, ok := strings.CutPrefix(name, Root+".")
	if !ok || rest == "" {
		return "", false
	}
	for _, seg := range strings.Split(rest, ".") {
		if seg == "" || strings.ContainsAny(seg, "/\\") {
			return "", false
		}
	}
	return strings.ReplaceAll(rest, ".", "/"), true
}

// Module returns the target's files of namespace name (std.net), keyed by
// their embedded path (net/net.bi).
func (s Source) Module(name string) (map[string]string, bool) {
	d, ok := dir(name)
	if !ok {
		return nil, false
	}
	ents, err := fs.ReadDir(files, d)
	if err != nil {
		return nil, false
	}
	out := map[string]string{}
	any := false
	for _, e := range ents {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".bi") {
			continue
		}
		any = true
		if s.wants(fileOS(e.Name())) {
			b, _ := files.ReadFile(path.Join(d, e.Name()))
			out[path.Join(d, e.Name())] = string(b)
		}
	}
	return out, any
}

// File returns the source of one std file, by its embedded path ("net/net.bi",
// "core/vec.bi") or as diagnostics name it ("std/net/net.bi").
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

// Modules lists the importable std namespaces (std.net, std.net.http, ...):
// the directories holding .bi files.
func (Source) Modules() []string {
	var out []string
	fs.WalkDir(files, ".", func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.IsDir() || p == "." {
			return nil
		}
		ents, _ := fs.ReadDir(files, p)
		for _, e := range ents {
			if !e.IsDir() && strings.HasSuffix(e.Name(), ".bi") {
				out = append(out, Root+"."+strings.ReplaceAll(p, "/", "."))
				break
			}
		}
		return nil
	})
	return out
}

// TargetOS reports the OS this source is for (linux, windows or darwin), so
// the compiler can lay out C types for it.
func (s Source) TargetOS() string { return s.target() }
