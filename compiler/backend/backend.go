// Package backend compiles an ir.Module to an x86-64 executable (ELF, PE
// or Mach-O) or an AArch64 Linux ELF executable.
//
// Pipeline per function: instruction selection (isel.go, isel_call.go;
// arm64_isel.go for AArch64) produces MIR over virtual registers with
// physical-register constraints for the calling convention; phi nodes are
// eliminated with parallel copies on (split) edges; iterated register
// coalescing assigns registers (regalloc.go, shared by both targets); the
// emitter lays out the frame and blocks and encodes machine code with
// package x86 (emit.go) or arm64 (arm64_emit.go). Package elf links the
// result. docs/arm64.md describes the AArch64 design.
package backend

import (
	"encoding/binary"
	"fmt"
	"sort"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/arm64"
	"git.philab.io/ryan/bismuth/compiler/elf"
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/macho"
	"git.philab.io/ryan/bismuth/compiler/pe"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

// Options controls code generation.
type Options struct {
	// OptLevel is the optimization level (0 = fastest compile). Instruction
	// selection and register allocation do not vary by it: neither a faster
	// allocator at 0 nor loop alignment at 2+ paid off when measured (see
	// "Optimization levels and build profiles" in docs/compiler.md). bic
	// asks for frame pointers at levels 0 and 1 through FramePointer.
	OptLevel int
	// Size (-Os) packs functions back to back instead of aligning each to
	// 16 bytes.
	Size bool
	// Debug keeps frame pointers (rbp chains) for debuggers and profilers.
	Debug bool
	// FramePointer forces frame pointers even without Debug.
	FramePointer bool
	// Interp overrides the ELF program interpreter.
	Interp string
	// RunPath adds DT_RUNPATH directories for shared library lookup.
	RunPath []string
	// OS is the target operating system: "linux" (the default when empty),
	// "windows" (a PE executable, Win64 C calling convention) or "darwin"
	// (a Mach-O executable).
	OS string
	// GUI builds a Windows executable for the GUI subsystem (no console
	// window); other targets ignore it.
	GUI bool
	// Resources are a Windows executable's manifest, icon and version
	// information; nil gives the default manifest. Other targets ignore it.
	Resources *pe.Resources
	// Arch is the instruction set: "amd64" (the default when empty) or
	// "arm64" (Linux only so far). IR the arm64 backend can't compile yet
	// fails with an *UnsupportedError.
	Arch string
	// Name is the executable's file name, which a macOS code signature
	// carries as its identifier.
	Name string
	// DumpMIR, if non-nil, receives the machine IR of each function after
	// register allocation (for debugging the backend).
	DumpMIR func(fn string, text string)
	// DebugInfo adds debug information: DWARF line tables, functions and
	// variables in ELF and Mach-O executables, and a PDB for PE ones
	// (CompileDebug returns it). It implies frame pointers and does not
	// change the code.
	DebugInfo bool
	// CompDir is the directory relative source file names are resolved
	// against (the working directory when empty).
	CompDir string
	// PDBName is the PDB a Windows executable with DebugInfo names (by
	// default Name with .pdb in place of .exe).
	PDBName string
}

const poolSym = "__bic.const"

type constPool struct {
	data []byte
	idx  map[[3]uint64]int64
}

func (p *constPool) add(b []byte, align int, key [3]uint64) int64 {
	if p.idx == nil {
		p.idx = map[[3]uint64]int64{}
	}
	if off, ok := p.idx[key]; ok {
		return off
	}
	for len(p.data)%align != 0 {
		p.data = append(p.data, 0)
	}
	off := int64(len(p.data))
	p.data = append(p.data, b...)
	p.idx[key] = off
	return off
}

func (p *constPool) add32(x uint32) int64 {
	var b [4]byte
	binary.LittleEndian.PutUint32(b[:], x)
	return p.add(b[:], 4, [3]uint64{4, uint64(x), 0})
}

func (p *constPool) add64(x uint64) int64 {
	var b [8]byte
	binary.LittleEndian.PutUint64(b[:], x)
	return p.add(b[:], 8, [3]uint64{8, x, 0})
}

func (p *constPool) add128(lo, hi uint64) int64 {
	var b [16]byte
	binary.LittleEndian.PutUint64(b[:], lo)
	binary.LittleEndian.PutUint64(b[8:], hi)
	return p.add(b[:], 16, [3]uint64{16, lo, hi})
}

type modState struct {
	m         *ir.Module
	opts      Options
	asm       *x86.Asm
	funcLabel map[string]x86.Label
	globals   map[string]*ir.Global
	funcs     map[string]*ir.Func
	pool      constPool
	// arm64: generating AArch64 code with a64 (funcLabel holds a64's
	// labels, converted)
	arm64 bool
	a64   *arm64.Asm
	// pdb receives a Windows executable's PDB
	pdb *[]byte
}

// Compile translates the module to an ELF executable image.
func Compile(m *ir.Module, opts Options) ([]byte, error) {
	img, _, err := CompileDebug(m, opts)
	return img, err
}

// CompileDebug is Compile that also returns the PDB of a Windows
// executable built with DebugInfo (nil otherwise), which belongs beside
// the executable as PDBName.
func CompileDebug(m *ir.Module, opts Options) (img, pdb []byte, err error) {
	img, err = compile(m, opts, &pdb)
	return img, pdb, err
}

func compile(m *ir.Module, opts Options, pdb *[]byte) ([]byte, error) {
	if err := m.Verify(); err != nil {
		return nil, fmt.Errorf("backend: invalid IR: %v", err)
	}
	ms := &modState{
		m: m, opts: opts, asm: x86.New(), pdb: pdb,
		funcLabel: map[string]x86.Label{},
		globals:   map[string]*ir.Global{},
		funcs:     map[string]*ir.Func{},
	}
	switch opts.Arch {
	case "", "amd64":
	case "arm64":
		if opts.OS != "" && opts.OS != "linux" {
			return nil, &UnsupportedError{What: "arm64 code for " + opts.OS}
		}
		ms.arm64, ms.a64 = true, arm64.New()
	default:
		return nil, fmt.Errorf("backend: unknown target architecture %q", opts.Arch)
	}
	for _, g := range m.Globals {
		if _, dup := ms.globals[g.Name]; dup {
			return nil, fmt.Errorf("backend: duplicate global %s", g.Name)
		}
		ms.globals[g.Name] = g
	}
	var defined []*ir.Func
	for _, f := range m.Funcs {
		ms.funcs[f.Name] = f
		if f.Linkage != ir.LinkImport {
			if _, ok := ms.globals[f.Name]; ok {
				return nil, fmt.Errorf("backend: %s is both a function and a global", f.Name)
			}
			if ms.arm64 {
				ms.funcLabel[f.Name] = x86.Label(ms.a64.NewLabel())
			} else {
				ms.funcLabel[f.Name] = ms.asm.NewLabel()
			}
			defined = append(defined, f)
		}
	}
	entry := m.Entry
	if entry == "" {
		entry = "main"
	}
	if _, ok := ms.funcLabel[entry]; !ok {
		return nil, fmt.Errorf("backend: entry function %q is not defined", entry)
	}
	if ms.arm64 {
		code, relocs, extents, dfs, err := ms.compileARM64(defined)
		if err != nil {
			return nil, err
		}
		p := &elf.Program{Arch: elf.ARM64, Text: code, ARM64Relocs: relocs, Entry: entry,
			ImportData: map[string]bool{}, Interp: opts.Interp, RunPath: opts.RunPath}
		if opts.DebugInfo {
			p.Debug = ms.debugInfo(dfs, func(l int) int { return ms.a64.LabelOffset(arm64.Label(l)) }, len(code))
		}
		for i, f := range defined {
			p.Symbols = append(p.Symbols, elf.Symbol{
				Name: f.Name, Section: elf.Text, Off: int64(extents[i][0]), Size: int64(extents[i][1] - extents[i][0]),
				Func: true, Export: f.Linkage == ir.LinkExport,
			})
		}
		return ms.link(p)
	}
	fp := opts.Debug || opts.FramePointer || opts.DebugInfo
	ends := make([]x86.Label, len(defined))
	var dfs []*fnDebug
	for i, f := range defined {
		mf, err := ms.compileFunc(f)
		if err != nil {
			return nil, err
		}
		ffp := fp || mf.maxAlign() > 16
		used, err := mf.allocate(ffp)
		if err != nil {
			return nil, err
		}
		if opts.DumpMIR != nil {
			opts.DumpMIR(f.Name, mf.String())
		}
		e := &emitter{a: ms.asm, mf: mf, fp: ffp, win: opts.OS == "windows", falign: 16}
		if opts.Size {
			e.falign = 1
		}
		if opts.DebugInfo {
			e.dbg = ms.newFnDebug(f, mf, int(ms.funcLabel[f.Name]))
			dfs = append(dfs, e.dbg)
		}
		e.emitFunc(ms.funcLabel[f.Name], used)
		ends[i] = ms.asm.NewLabel()
		ms.asm.Bind(ends[i])
		if e.dbg != nil {
			e.dbg.end = int(ends[i])
		}
	}
	code, relocs, err := ms.asm.Finish()
	if err != nil {
		return nil, err
	}

	p := &elf.Program{
		Text:       code,
		TextRelocs: relocs,
		Entry:      entry,
		ImportData: map[string]bool{},
		Interp:     opts.Interp,
		RunPath:    opts.RunPath,
	}
	if opts.DebugInfo {
		p.Debug = ms.debugInfo(dfs, func(l int) int { return ms.asm.LabelOffset(x86.Label(l)) }, len(code))
	}
	for i, f := range defined {
		start := ms.asm.LabelOffset(ms.funcLabel[f.Name])
		end := ms.asm.LabelOffset(ends[i])
		p.Symbols = append(p.Symbols, elf.Symbol{
			Name: f.Name, Section: elf.Text, Off: int64(start), Size: int64(end - start),
			Func: true, Export: f.Linkage == ir.LinkExport,
		})
	}
	return ms.link(p)
}

// link lays out the module's data and constant pool around the generated
// code and writes the executable for the target OS.
func (ms *modState) link(p *elf.Program) ([]byte, error) {
	m, opts := ms.m, ms.opts
	// Data layout.
	type secBuf struct {
		data  []byte
		align int64
		size  int64 // for bss
	}
	var ro, relro, data secBuf
	var bssSize, bssAlign int64 = 0, 1
	place := func(s *secBuf, g *ir.Global, size, align int64) int64 {
		for int64(len(s.data))%align != 0 {
			s.data = append(s.data, 0)
		}
		off := int64(len(s.data))
		buf := make([]byte, size)
		copy(buf, g.Data)
		s.data = append(s.data, buf...)
		if align > s.align {
			s.align = align
		}
		return off
	}
	// constant pool first (16-byte aligned) so its symbol is in rodata
	globals := append([]*ir.Global{}, m.Globals...)
	sort.SliceStable(globals, func(i, j int) bool { return globals[i].Align > globals[j].Align })
	for _, g := range globals {
		if g.Linkage == ir.LinkImport {
			p.ImportData[g.Name] = true
			continue
		}
		size := g.Size
		if int64(len(g.Data)) > size {
			size = int64(len(g.Data))
		}
		align := g.Align
		if align < 1 {
			align = 1
		}
		var sec elf.Section
		var off int64
		switch {
		case len(g.Relocs) > 0 && g.ReadOnly:
			sec, off = elf.Relro, place(&relro, g, size, align)
		case g.ReadOnly:
			sec, off = elf.Rodata, place(&ro, g, size, align)
		case g.Data != nil || len(g.Relocs) > 0:
			sec, off = elf.Data, place(&data, g, size, align)
		default:
			for bssSize%align != 0 {
				bssSize++
			}
			off = bssSize
			bssSize += size
			if align > bssAlign {
				bssAlign = align
			}
			sec = elf.Bss
		}
		p.Symbols = append(p.Symbols, elf.Symbol{Name: g.Name, Section: sec, Off: off, Size: size, Export: g.Linkage == ir.LinkExport})
		for _, r := range g.Relocs {
			if r.Off < 0 || r.Off+8 > size {
				return nil, fmt.Errorf("backend: relocation in %s at %d out of range", g.Name, r.Off)
			}
			if sec != elf.Relro && sec != elf.Data {
				return nil, fmt.Errorf("backend: relocation in %s", g.Name)
			}
			if _, ok := ms.funcs[r.Sym]; !ok {
				if _, ok := ms.globals[r.Sym]; !ok {
					return nil, fmt.Errorf("backend: relocation in %s against unknown symbol %s", g.Name, r.Sym)
				}
			}
			p.DataRelocs = append(p.DataRelocs, elf.DataReloc{Section: sec, Off: off + r.Off, Sym: r.Sym, Addend: r.Addend})
		}
	}
	if len(ms.pool.data) > 0 {
		for int64(len(ro.data))%16 != 0 {
			ro.data = append(ro.data, 0)
		}
		p.Symbols = append(p.Symbols, elf.Symbol{Name: poolSym, Section: elf.Rodata, Off: int64(len(ro.data)), Size: int64(len(ms.pool.data))})
		ro.data = append(ro.data, ms.pool.data...)
		if ro.align < 16 {
			ro.align = 16
		}
	}
	p.Rodata, p.RodataAlign = ro.data, ro.align
	p.Relro, p.RelroAlign = relro.data, relro.align
	p.Data, p.DataAlign = data.data, data.align
	p.BssSize, p.BssAlign = bssSize, bssAlign

	// Libraries.
	seen := map[string]bool{}
	linux := opts.OS == "" || opts.OS == "linux"
	addLib := func(l string) {
		if linux && l != "" && ir.LibFile("linux", l) != l {
			// a library named without its file ("gfx"): libgfx.so, found
			// beside the executable as on Windows, else on the system path
			l = ir.LibFile("linux", l)
			if len(p.RunPath) == 0 {
				p.RunPath = []string{"$ORIGIN"}
			}
		}
		if l != "" && !seen[l] {
			seen[l] = true
			p.Needed = append(p.Needed, l)
		}
	}
	addLib("libc.so.6")
	addLib("libm.so.6")
	for _, l := range m.Libs {
		addLib(l)
	}
	for _, f := range m.Funcs {
		if f.Linkage == ir.LinkImport {
			addLib(f.Lib)
		}
	}
	for _, g := range m.Globals {
		if g.Linkage == ir.LinkImport {
			addLib(g.Lib)
		}
	}
	switch opts.OS {
	case "", "linux":
		return elf.Link(p)
	case "windows":
		libs := map[string]string{}
		for _, f := range m.Funcs {
			if f.Linkage == ir.LinkImport {
				libs[f.Name] = f.Lib
			}
		}
		name := opts.PDBName
		if name == "" {
			name = strings.TrimSuffix(opts.Name, ".exe") + ".pdb"
		}
		img, pdb, err := pe.LinkDebug(p, libs, pe.Config{GUI: opts.GUI, Resources: opts.Resources, PDBName: name})
		if ms.pdb != nil {
			*ms.pdb = pdb
		}
		return img, err
	case "darwin":
		libs := map[string]string{}
		for _, f := range m.Funcs {
			if f.Linkage == ir.LinkImport {
				libs[f.Name] = f.Lib
			}
		}
		return macho.Link(p, libs, p.Needed, opts.Name)
	}
	return nil, fmt.Errorf("backend: unknown target OS %q", opts.OS)
}

func (ms *modState) compileFunc(f *ir.Func) (mf *mfunc, err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("backend: %s: internal error: %v", f.Name, r)
		}
	}()
	fb := ms.newFnBuilder(f)
	if err := fb.build(); err != nil {
		return nil, err
	}
	if ms.opts.DebugInfo {
		fb.mf.dbgVars = fb.trackVars()
	}
	return fb.mf, nil
}
