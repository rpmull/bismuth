package backend

// Debug information (Options.DebugInfo). Instruction selection gives each
// MIR instruction the source position of the IR value it came from; the
// emitters call fnDebug.line before each instruction, which binds a label
// wherever the source line changes. Once the code is final the labels give
// code offsets, and debugInfo describes the program for package dbg, which
// writes DWARF (ELF, Mach-O) or a PDB (PE). Variable locations come from
// varLocs (debugvars.go).

import (
	"os"
	"sort"

	"git.philab.io/ryan/bismuth/compiler/dbg"
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// lineMark is a line-table row: code from the label on is pos's line.
type lineMark struct {
	label int
	pos   ir.Pos
}

// fnDebug collects one function's debug information during emission.
type fnDebug struct {
	f  *ir.Func
	mf *mfunc
	// mark binds a new label at the current code position.
	mark func() int
	rows []lineMark
	last ir.Pos
	// start and end label the function's code
	start, end int
	// vars tracks variable locations (nil without variables)
	vars *varTracker
	// frameSize: stack pointer to CFA distance after the prologue
	frameSize int64
}

func (ms *modState) newFnDebug(f *ir.Func, mf *mfunc, start int) *fnDebug {
	d := &fnDebug{f: f, mf: mf, start: start, vars: mf.dbgVars}
	if ms.arm64 {
		d.mark = func() int {
			l := ms.a64.NewLabel()
			ms.a64.Bind(l)
			return int(l)
		}
	} else {
		d.mark = func() int {
			l := ms.asm.NewLabel()
			ms.asm.Bind(l)
			return int(l)
		}
	}
	if d.vars != nil {
		d.vars.mark = d.mark
	}
	return d
}

// prologueDone is called once the frame is laid out and the prologue
// emitted: variable homes in stack slots are known from here.
func (d *fnDebug) prologueDone() {
	if d != nil && d.vars != nil {
		d.vars.resolve(d.mf)
	}
}

// line records that the code emitted next comes from p.
func (d *fnDebug) line(p ir.Pos) {
	if d == nil || !p.Known() || p.SameLine(d.last) {
		return
	}
	d.last = p
	d.rows = append(d.rows, lineMark{d.mark(), p})
}

// debugInfo describes the compiled functions for package dbg. offset maps
// a label to its final code offset; codeSize is the size of the code.
func (ms *modState) debugInfo(fns []*fnDebug, offset func(int) int, codeSize int) *dbg.Info {
	info := &dbg.Info{Producer: "bic (Bismuth)", CodeSize: uint64(codeSize)}
	if ms.arm64 {
		info.Arch = dbg.ARM64
	}
	info.CompDir = ms.opts.CompDir
	if info.CompDir == "" {
		info.CompDir, _ = os.Getwd()
	}
	fileIdx := map[int32]int{}
	file := func(i int32) int {
		if i == 0 {
			return 0
		}
		if k, ok := fileIdx[i]; ok {
			return k
		}
		info.Files = append(info.Files, ir.FileName(i))
		fileIdx[i] = len(info.Files)
		return len(info.Files)
	}
	for _, d := range fns {
		f := d.f
		df := dbg.Func{
			Name: f.Name, File: file(f.Pos.File), Line: int(f.Pos.Line),
			Lo: uint64(offset(d.start)), Hi: uint64(offset(d.end)),
			External:   f.Linkage == ir.LinkExport,
			Artificial: !f.Pos.Known(),
			FrameSize:  uint32(d.frameSize),
		}
		if info.Name == "" && f.Pos.Known() && !isStdFile(f.Pos.FileName()) {
			info.Name = f.Pos.FileName()
		}
		for _, r := range d.rows {
			df.Lines = append(df.Lines, dbg.Line{Addr: uint64(offset(r.label)), File: file(r.pos.File), Line: int(r.pos.Line), Col: int(r.pos.Col)})
		}
		sort.SliceStable(df.Lines, func(i, j int) bool { return df.Lines[i].Addr < df.Lines[j].Addr })
		if d.vars != nil && d.vars.mf != nil {
			d.vars.end(d.end)
			df.Vars = d.vars.finish(offset, file)
		}
		info.Funcs = append(info.Funcs, df)
	}
	if info.Name == "" {
		info.Name = ms.opts.Name
	}
	return info
}

func isStdFile(name string) bool {
	return len(name) > 4 && name[:4] == "std/"
}
