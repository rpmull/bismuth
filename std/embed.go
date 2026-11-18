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
