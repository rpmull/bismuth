package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"

	"git.philab.io/ryan/bismuth/compiler"
)

// shaderMain writes every shader stage of a checked program (or just
// entry) to dir as <fn>.spv, <fn>.metal and <fn>.hlsl.
func shaderMain(res *compiler.Result, dir, entry string) int {
	if dir == "" {
		dir = "."
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		fmt.Fprintln(os.Stderr, "bic:", err)
		return 1
	}
	var outs []*compiler.ShaderOut
	for _, o := range res.Checker.Shaders {
		if o != nil && (entry == "" || o.Module.Name == entry) {
			outs = append(outs, o)
		}
	}
	sort.Slice(outs, func(i, j int) bool { return outs[i].Module.Name < outs[j].Module.Name })
	if len(outs) == 0 {
		if entry != "" {
			fmt.Fprintf(os.Stderr, "bic: no shader stage named %s (mark it @vertex, @fragment or @compute)\n", entry)
		} else {
			fmt.Fprintln(os.Stderr, "bic: no shader stages (functions marked @vertex, @fragment or @compute)")
		}
		return 1
	}
	for _, o := range outs {
		base := filepath.Join(dir, o.Module.Name)
		for _, f := range []struct {
			ext  string
			data []byte
		}{{".spv", o.SPIRV}, {".metal", []byte(o.MSL)}, {".hlsl", []byte(o.HLSL)}} {
			if err := os.WriteFile(base+f.ext, f.data, 0o644); err != nil {
				fmt.Fprintln(os.Stderr, "bic:", err)
				return 1
			}
		}
		fmt.Printf("%s: %s stage, entry %s -> %s.{spv,metal,hlsl}\n", o.Module.Name, o.Module.Stage, o.Module.EntryName(), base)
	}
	return 0
}
