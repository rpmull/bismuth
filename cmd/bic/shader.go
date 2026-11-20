package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"git.philab.io/ryan/bismuth/compiler"
)

// shaderMain writes every shader stage of a checked program (or just
// entry) to dir as a shader package, <fn>.bishader, which gfx.loadShader
// reads, and as <fn>.spv, <fn>.metal and <fn>.hlsl, with <fn>.dxbc and
// <fn>.metallib where this host could make them.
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
		files := []struct {
			ext  string
			data []byte
		}{{".bishader", shaderPackage(o)}, {".spv", o.SPIRV}, {".metal", []byte(o.MSL)}, {".hlsl", []byte(o.HLSL)}}
		if len(o.DXBC) > 0 {
			files = append(files, struct {
				ext  string
				data []byte
			}{".dxbc", o.DXBC})
		}
		if len(o.MetalLib) > 0 {
			files = append(files, struct {
				ext  string
				data []byte
			}{".metallib", o.MetalLib})
		}
		var exts []string
		for _, f := range files {
			if err := os.WriteFile(base+f.ext, f.data, 0o644); err != nil {
				fmt.Fprintln(os.Stderr, "bic:", err)
				return 1
			}
			exts = append(exts, strings.TrimPrefix(f.ext, "."))
		}
		fmt.Printf("%s: %s stage, entry %s -> %s.{%s}\n", o.Module.Name, o.Module.Stage, o.Module.EntryName(), base, strings.Join(exts, ","))
	}
	return 0
}

// shaderPackageMagic starts a .bishader file; the u32 after it is the
// format's version.
const shaderPackageMagic = "BISHADER"

// shaderPackage is a stage as gfx.loadShader reads it (std/gfx/shaderpack.bi):
// little-endian; the magic and version 1; the stage; the name, entry,
// SPIR-V, MSL, HLSL, DXBC and metallib, each a u32 length and its bytes;
// the workgroup size; then the vertex buffers (stride, instance), the
// attributes (location, buffer, offset, format) and the bindings (kind,
// slot, size, set, binding, metal, hlsl), each list a u32 count and i32s.
// The enum values are ShaderCode's (std/core/shader.bi).
func shaderPackage(o *compiler.ShaderOut) []byte {
	var b bytes.Buffer
	i32 := func(v int) { binary.Write(&b, binary.LittleEndian, int32(v)) }
	str := func(s []byte) {
		binary.Write(&b, binary.LittleEndian, uint32(len(s)))
		b.Write(s)
	}
	m := o.Module
	b.WriteString(shaderPackageMagic)
	i32(1)
	i32(int(m.Stage))
	for _, s := range [][]byte{[]byte(m.Name), []byte(m.EntryName()), o.SPIRV, []byte(o.MSL), []byte(o.HLSL), o.DXBC, o.MetalLib} {
		str(s)
	}
	for _, n := range m.Workgroup {
		i32(n)
	}
	i32(len(o.Bufs))
	for _, x := range o.Bufs {
		inst := 0
		if x.Instance {
			inst = 1
		}
		i32(x.Stride)
		i32(inst)
	}
	i32(len(o.Attrs))
	for _, a := range o.Attrs {
		i32(a.Location)
		i32(a.Buffer)
		i32(a.Offset)
		i32(int(a.Format))
	}
	binds := o.Bindings()
	i32(len(binds))
	for _, x := range binds {
		for _, v := range []int{int(x.Kind), x.Slot, x.Size, x.Set, x.Binding, x.Metal, x.HLSL} {
			i32(v)
		}
	}
	return b.Bytes()
}
