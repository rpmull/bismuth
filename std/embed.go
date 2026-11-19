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

// Source serves std modules: a module is either std/<name>.bi or the .bi
// files of directory std/<name>/. The "core" module is the prelude.
type Source struct{}

func (Source) Prelude() []string { return []string{"core"} }

func (Source) Module(name string) (map[string]string, bool) {
	out := map[string]string{}
	if ents, err := fs.ReadDir(files, name); err == nil {
		for _, e := range ents {
			if strings.HasSuffix(e.Name(), ".bi") {
				b, _ := files.ReadFile(path.Join(name, e.Name()))
				out[path.Join(name, e.Name())] = string(b)
			}
		}
		return out, len(out) > 0
	}
	b, err := files.ReadFile(name + ".bi")
	if err != nil {
		return nil, false
	}
	out[name+".bi"] = string(b)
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
		if e.IsDir() || strings.HasSuffix(e.Name(), ".bi") {
			out = append(out, n)
		}
	}
	return out
}
