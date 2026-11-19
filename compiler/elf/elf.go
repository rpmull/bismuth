// Package elf writes dynamically linked x86-64 and AArch64 ELF executables
// (PIE) that
// the system dynamic loader runs directly. It is a tiny static linker: it
// lays out code and data, resolves code relocations, builds the GOT, the
// dynamic symbol table, hash table and dynamic relocations, and supplies
// the process entry stub (_start) that calls __libc_start_main.
//
// The output is ET_DYN (position independent executable) with:
//
//	R  segment: headers, .interp, .dynsym, .dynstr, .hash, .rela.dyn, .rodata
//	RX segment: .text (starting with _start)
//	RW segment: .dynamic, .got, .data.rel.ro (RELRO) | .data, .bss
//
// Imported functions and data objects are accessed through GOT slots
// filled by R_X86_64_GLOB_DAT relocations; absolute pointers in data use
// R_X86_64_RELATIVE (internal) or R_X86_64_64 (imported symbols); on
// AArch64 the same roles are played by R_AARCH64_GLOB_DAT, _RELATIVE and
// _ABS64, code reaches symbols with ADRP-based relocations (Program.
// ARM64Relocs), and segments are aligned to 64 KB so that kernels with 4,
// 16 and 64 KB pages all map them.
package elf

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"sort"

	"git.philab.io/ryan/bismuth/compiler/arm64"
	"git.philab.io/ryan/bismuth/compiler/dbg"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

// Arch is the target instruction set.
type Arch uint8

const (
	AMD64 Arch = iota // x86-64 (the default)
	ARM64             // AArch64
)

// Section identifies where a symbol or relocation lives.
type Section uint8

const (
	Text   Section = iota
	Rodata         // read-only data without relocations
	Relro          // data that is read-only after relocation
	Data           // initialized writable data
	Bss            // zero-initialized writable data
)

var sectionNames = [...]string{"text", "rodata", "relro", "data", "bss"}

func (s Section) String() string { return sectionNames[s] }

// Symbol is a symbol defined by the program.
type Symbol struct {
	Name    string
	Section Section
	Off     int64 // offset within the section
	Size    int64
	Func    bool
	Export  bool // visible in the dynamic symbol table (dlsym, C callbacks)
}

// DataReloc stores the absolute address of Sym+Addend as 8 bytes at Off in
// Section (Relro or Data). Sym may be defined or imported.
type DataReloc struct {
	Section Section
	Off     int64
	Sym     string
	Addend  int64
}

// Program is the input to Link.
type Program struct {
	// Arch selects the machine; TextRelocs apply to AMD64, ARM64Relocs to ARM64.
	Arch        Arch
	Text        []byte
	TextRelocs  []x86.Reloc   // offsets relative to Text
	ARM64Relocs []arm64.Reloc // offsets relative to Text

	Rodata      []byte
	RodataAlign int64
	Relro       []byte
	RelroAlign  int64
	Data        []byte
	DataAlign   int64
	BssSize     int64
	BssAlign    int64

	DataRelocs []DataReloc
	Symbols    []Symbol

	// ImportData names imported symbols that are data objects (e.g.
	// "stderr"); other undefined symbols are typed as functions.
	ImportData map[string]bool

	// Needed lists DT_NEEDED entries (sonames or absolute paths). libc.so.6
	// is added if missing.
	Needed  []string
	RunPath []string

	// Entry is the C-ABI main function (int main(int, char**)) passed to
	// __libc_start_main by the generated _start.
	Entry string
	// Interp overrides the program interpreter.
	Interp string

	// Debug, when set, describes the program for debuggers: Link adds
	// DWARF sections (not loaded at run time). Code offsets in it are
	// relative to Text.
	Debug *dbg.Info
}

const (
	pageSize = 0x1000

	ptLoad      = 1
	ptDynamic   = 2
	ptInterp    = 3
	ptPhdr      = 6
	ptGNUStack  = 0x6474e551
	ptGNURelro  = 0x6474e552
	pfX         = 1
	pfW         = 2
	pfR         = 4
	dtNull      = 0
	dtNeeded    = 1
	dtHash      = 4
	dtStrtab    = 5
	dtSymtab    = 6
	dtRela      = 7
	dtRelasz    = 8
	dtRelaent   = 9
	dtStrsz     = 10
	dtSyment    = 11
	dtDebug     = 21
	dtFlags     = 30
	dtRunpath   = 29
	dtFlags1    = 0x6ffffffb
	dtRelacount = 0x6ffffff9
	dfBindNow   = 8
	df1Now      = 1
	df1PIE      = 0x08000000

	rX8664_64       = 1
	rX8664GlobDat   = 6
	rX8664Relative  = 8
	rAArch64Abs64   = 257
	rAArch64GlobDat = 1025
	rAArch64Rel     = 1027
	ehdrMachineA64  = 183
	arm64Interp     = "/lib/ld-linux-aarch64.so.1"
	arm64PageSize   = 0x10000 // max-page-size: 4, 16 and 64 KB kernels
	stbLocal        = 0
	stbGlobal       = 1
	sttNotype       = 0
	sttObject       = 1
	sttFunc         = 2
	shtProgbits     = 1
	shtSymtab       = 2
	shtStrtab       = 3
	shtRela         = 4
	shtHash         = 5
	shtDynamic      = 6
	shtNobits       = 8
	shtDynsym       = 11
	shfWrite        = 1
	shfAlloc        = 2
	shfExecinstr    = 4
	shfInfoLink     = 0x40
	ehdrSize        = 64
	phdrSize        = 56
	shdrSize        = 64
	symSize         = 24
	relaSize        = 24
	dynSize         = 16
	defaultInterp   = "/lib64/ld-linux-x86-64.so.2"
	libcStartMain   = "__libc_start_main"
	startSymbol     = "_start"
	textAlignment   = 16
	defaultSoname   = "libc.so.6"
	numProgHeaders  = 8
	sectionCount    = 16 // including the null section
	ehdrMachineX64  = 62
	ehdrTypeDyn     = 3
	elfClass64      = 2
	elfData2LSB     = 1
	elfVersion      = 1
	elfOSABISysV    = 0
	shnUndef        = 0
	shnAbs          = 0xfff1
	maxSymbolLength = 1 << 16
)

type strtab struct {
	buf bytes.Buffer
	idx map[string]uint32
}

func newStrtab() *strtab {
	s := &strtab{idx: map[string]uint32{}}
	s.buf.WriteByte(0)
	s.idx[""] = 0
	return s
}

func (s *strtab) add(x string) uint32 {
	if i, ok := s.idx[x]; ok {
		return i
	}
	i := uint32(s.buf.Len())
	s.buf.WriteString(x)
	s.buf.WriteByte(0)
	s.idx[x] = i
	return i
}

func alignUp(x, a int64) int64 {
	if a <= 1 {
		return x
	}
	return (x + a - 1) &^ (a - 1)
}

func elfHash(name string) uint32 {
	var h uint32
	for i := 0; i < len(name); i++ {
		h = (h << 4) + uint32(name[i])
		g := h & 0xf0000000
		if g != 0 {
			h ^= g >> 24
		}
		h &^= g
	}
	return h
}

// startStub assembles _start. It calls
// __libc_start_main(main, argc, argv, 0, 0, rtld_fini, stack_end).
func startStub(entry string) ([]byte, []x86.Reloc, error) {
	a := x86.New()
	a.ALU(x86.XOR, 4, x86.R(x86.RBP), x86.R(x86.RBP)) // outermost frame
	a.Mov(8, x86.R(x86.R9), x86.R(x86.RDX))           // rtld_fini
	a.Pop(x86.RSI)                                    // argc
	a.Mov(8, x86.R(x86.RDX), x86.R(x86.RSP))          // argv
	a.ALU(x86.AND, 8, x86.R(x86.RSP), x86.Imm(-16))
	a.Push(x86.RAX)                                 // keep 16-byte alignment
	a.Push(x86.RSP)                                 // stack_end
	a.ALU(x86.XOR, 4, x86.R(x86.R8), x86.R(x86.R8)) // fini
	a.ALU(x86.XOR, 4, x86.R(x86.RCX), x86.R(x86.RCX))
	a.Lea(8, x86.RDI, x86.RIPSym(entry, 0))
	a.CallInd(x86.M(x86.GOTSym(libcStartMain)))
	a.Hlt()
	a.Align(textAlignment)
	return a.Finish()
}

// startStubARM64 assembles _start for AArch64: the kernel leaves argc at
// [sp] and the dynamic loader passes rtld_fini in x0.
func startStubARM64(entry string) ([]byte, []arm64.Reloc, error) {
	a := arm64.New()
	a.Emit(arm64.MovReg(8, arm64.FP, arm64.ZR)) // outermost frame
	a.Emit(arm64.MovReg(8, arm64.LR, arm64.ZR))
	a.Emit(arm64.MovReg(8, arm64.X5, arm64.X0))                    // rtld_fini
	a.Emit(arm64.LdStImm(arm64.LDRX, arm64.X1.Num(), arm64.SP, 0)) // argc
	a.Emit(arm64.AddImm(arm64.ADD, 8, arm64.X2, arm64.SP, 8))      // argv
	a.Emit(arm64.MovSP(arm64.X6, arm64.SP))                        // stack_end
	a.Emit(arm64.MovReg(8, arm64.X3, arm64.ZR))                    // init
	a.Emit(arm64.MovReg(8, arm64.X4, arm64.ZR))                    // fini
	a.AddrOf(arm64.X0, entry, 0)
	a.LoadGOT(arm64.IP0, libcStartMain)
	a.Emit(arm64.Blr(arm64.IP0))
	a.Emit(arm64.Brk(1))
	a.Align(textAlignment)
	code, rel, err := a.Finish()
	return code, rel, err
}

// textReloc is a code relocation of either architecture.
type textReloc struct {
	off int
	sym string
	got bool
	x86 x86.Reloc
	a64 arm64.Reloc
}

type layout struct {
	interpOff, dynsymOff, dynstrOff, hashOff, relaOff, rodataOff int64
	textOff, dynamicOff, gotOff, relroOff, dataOff, bssOff       int64
	rEnd, rxEnd, relroEnd, rwFileEnd, rwMemEnd                   int64
}

// Link produces the executable image.
func Link(p *Program) ([]byte, error) {
	if p.Entry == "" {
		return nil, fmt.Errorf("elf: no entry function")
	}
	interp := p.Interp
	pageSize, machine := int64(pageSize), uint16(ehdrMachineX64)
	relDynAbs, relDynGlob, relDynRel := uint64(rX8664_64), uint64(rX8664GlobDat), uint64(rX8664Relative)
	var stub []byte
	var relocs []textReloc
	switch p.Arch {
	case AMD64:
		if interp == "" {
			interp = defaultInterp
		}
		s, stubRel, err := startStub(p.Entry)
		if err != nil {
			return nil, err
		}
		stub = s
		for _, r := range stubRel {
			relocs = append(relocs, textReloc{off: r.Off, sym: r.Sym, got: r.Kind == x86.RelGOTPC32, x86: r})
		}
		for _, r := range p.TextRelocs {
			r.Off += len(stub)
			relocs = append(relocs, textReloc{off: r.Off, sym: r.Sym, got: r.Kind == x86.RelGOTPC32, x86: r})
		}
	case ARM64:
		if interp == "" {
			interp = arm64Interp
		}
		pageSize, machine = arm64PageSize, ehdrMachineA64
		relDynAbs, relDynGlob, relDynRel = rAArch64Abs64, rAArch64GlobDat, rAArch64Rel
		s, stubRel, err := startStubARM64(p.Entry)
		if err != nil {
			return nil, err
		}
		stub = s
		for _, r := range stubRel {
			relocs = append(relocs, textReloc{off: r.Off, sym: r.Sym, got: r.Kind.IsGOT(), a64: r})
		}
		for _, r := range p.ARM64Relocs {
			r.Off += len(stub)
			relocs = append(relocs, textReloc{off: r.Off, sym: r.Sym, got: r.Kind.IsGOT(), a64: r})
		}
	default:
		return nil, fmt.Errorf("elf: unknown architecture %d", p.Arch)
	}
	stubLen := int64(len(stub))
	text := append(append([]byte{}, stub...), p.Text...)

	// Defined symbols.
	defs := map[string]*Symbol{}
	syms := append([]Symbol{{Name: startSymbol, Section: Text, Off: -stubLen, Size: stubLen, Func: true}}, p.Symbols...)
	for i := range syms {
		s := &syms[i]
		if _, dup := defs[s.Name]; dup {
			return nil, fmt.Errorf("elf: duplicate symbol %s", s.Name)
		}
		if s.Section == Text {
			s.Off += stubLen
		}
		defs[s.Name] = s
	}
	if s, ok := defs[p.Entry]; !ok || s.Section != Text {
		return nil, fmt.Errorf("elf: entry %s is not a defined function", p.Entry)
	}

	// GOT slots: every symbol referenced through the GOT.
	var gotSyms []string
	gotIndex := map[string]int{}
	for _, r := range relocs {
		if r.got {
			if _, ok := gotIndex[r.sym]; !ok {
				gotIndex[r.sym] = len(gotSyms)
				gotSyms = append(gotSyms, r.sym)
			}
		} else if _, ok := defs[r.sym]; !ok {
			return nil, fmt.Errorf("elf: direct reference to undefined symbol %s (imports must go through the GOT)", r.sym)
		}
	}

	// Dynamic symbols: imports (undefined) then exports.
	dynstr := newStrtab()
	needed := append([]string{}, p.Needed...)
	hasLibc := false
	for _, n := range needed {
		if n == defaultSoname {
			hasLibc = true
		}
	}
	if !hasLibc {
		needed = append([]string{defaultSoname}, needed...)
	}
	neededIdx := make([]uint32, len(needed))
	for i, n := range needed {
		neededIdx[i] = dynstr.add(n)
	}
	var runpathIdx uint32
	if len(p.RunPath) > 0 {
		rp := ""
		for i, d := range p.RunPath {
			if i > 0 {
				rp += ":"
			}
			rp += d
		}
		runpathIdx = dynstr.add(rp)
	}
	type dsym struct {
		name    string
		import_ bool
		def     *Symbol
	}
	dsyms := []dsym{{}}
	dynIndex := map[string]int{}
	addImport := func(name string) {
		if _, ok := dynIndex[name]; ok {
			return
		}
		dynIndex[name] = len(dsyms)
		dsyms = append(dsyms, dsym{name: name, import_: true})
	}
	for _, s := range gotSyms {
		if _, ok := defs[s]; !ok {
			addImport(s)
		}
	}
	for _, r := range p.DataRelocs {
		if _, ok := defs[r.Sym]; !ok {
			addImport(r.Sym)
		}
	}
	for i := range syms {
		if syms[i].Export {
			dynIndex[syms[i].Name] = len(dsyms)
			dsyms = append(dsyms, dsym{name: syms[i].Name, def: &syms[i]})
		}
	}
	nameIdx := make([]uint32, len(dsyms))
	for i, d := range dsyms {
		if i > 0 {
			nameIdx[i] = dynstr.add(d.name)
		}
	}

	// Count dynamic relocations.
	nRelative := 0
	for _, s := range gotSyms {
		if _, ok := defs[s]; ok {
			nRelative++
		}
	}
	for _, r := range p.DataRelocs {
		if _, ok := defs[r.Sym]; ok {
			nRelative++
		}
	}
	nRela := len(gotSyms) + len(p.DataRelocs)

	// Dynamic section entries.
	type dynEnt struct{ tag, val int64 }
	var dyn []dynEnt // values patched after layout
	for _, n := range neededIdx {
		dyn = append(dyn, dynEnt{dtNeeded, int64(n)})
	}
	if len(p.RunPath) > 0 {
		dyn = append(dyn, dynEnt{dtRunpath, int64(runpathIdx)})
	}
	dynFixed := len(dyn)
	dyn = append(dyn,
		dynEnt{dtHash, 0}, dynEnt{dtStrtab, 0}, dynEnt{dtSymtab, 0},
		dynEnt{dtStrsz, 0}, dynEnt{dtSyment, symSize},
		dynEnt{dtRela, 0}, dynEnt{dtRelasz, int64(nRela * relaSize)}, dynEnt{dtRelaent, relaSize},
		dynEnt{dtRelacount, int64(nRelative)},
		dynEnt{dtDebug, 0},
		dynEnt{dtFlags, dfBindNow},
		dynEnt{dtFlags1, df1Now | df1PIE},
		dynEnt{dtNull, 0})

	// Hash table.
	nbucket := len(dsyms)/2 + 1
	hash := make([]uint32, 2+nbucket+len(dsyms))
	hash[0] = uint32(nbucket)
	hash[1] = uint32(len(dsyms))
	buckets := hash[2 : 2+nbucket]
	chains := hash[2+nbucket:]
	for i := 1; i < len(dsyms); i++ {
		h := elfHash(dsyms[i].name) % uint32(nbucket)
		chains[i] = buckets[h]
		buckets[h] = uint32(i)
	}

	// Layout.
	var L layout
	off := int64(ehdrSize + numProgHeaders*phdrSize)
	L.interpOff = off
	off += int64(len(interp) + 1)
	off = alignUp(off, 8)
	L.dynsymOff = off
	off += int64(len(dsyms) * symSize)
	L.dynstrOff = off
	dynstrBytes := dynstr.buf.Bytes()
	off += int64(len(dynstrBytes))
	off = alignUp(off, 8)
	L.hashOff = off
	off += int64(len(hash) * 4)
	off = alignUp(off, 8)
	L.relaOff = off
	off += int64(nRela * relaSize)
	rodataAlign := maxi(p.RodataAlign, 1)
	off = alignUp(off, rodataAlign)
	L.rodataOff = off
	off += int64(len(p.Rodata))
	L.rEnd = off

	off = alignUp(off, pageSize)
	L.textOff = off
	off += int64(len(text))
	L.rxEnd = off

	off = alignUp(off, pageSize)
	L.dynamicOff = off
	off += int64(len(dyn) * dynSize)
	off = alignUp(off, 8)
	L.gotOff = off
	off += int64(len(gotSyms) * 8)
	off = alignUp(off, maxi(p.RelroAlign, 1))
	L.relroOff = off
	off += int64(len(p.Relro))
	L.relroEnd = off
	off = alignUp(off, pageSize)
	L.dataOff = alignUp(off, maxi(p.DataAlign, 1))
	off = L.dataOff + int64(len(p.Data))
	L.rwFileEnd = off
	L.bssOff = alignUp(off, maxi(p.BssAlign, 1))
	L.rwMemEnd = L.bssOff + p.BssSize

	secBase := func(s Section) int64 {
		switch s {
		case Text:
			return L.textOff
		case Rodata:
			return L.rodataOff
		case Relro:
			return L.relroOff
		case Data:
			return L.dataOff
		}
		return L.bssOff
	}
	symAddr := func(name string) (int64, bool) {
		s, ok := defs[name]
		if !ok {
			return 0, false
		}
		return secBase(s.Section) + s.Off, true
	}

	// Patch code relocations.
	for _, tr := range relocs {
		P := L.textOff + int64(tr.off)
		var S int64
		if tr.got {
			S = L.gotOff + int64(gotIndex[tr.sym])*8
		} else {
			S, _ = symAddr(tr.sym)
		}
		if p.Arch == ARM64 {
			if err := arm64.Apply(text, tr.a64, P, S); err != nil {
				return nil, fmt.Errorf("elf: %v", err)
			}
			continue
		}
		r := tr.x86
		switch r.Kind {
		case x86.RelPC32, x86.RelGOTPC32:
		default:
			return nil, fmt.Errorf("elf: unknown relocation kind %d", r.Kind)
		}
		v := S + r.Addend - P
		if v < -1<<31 || v >= 1<<31 {
			return nil, fmt.Errorf("elf: relocation to %s out of range", r.Sym)
		}
		binary.LittleEndian.PutUint32(text[r.Off:], uint32(int32(v)))
	}

	// Dynamic relocations: RELATIVE first.
	type rela struct {
		off  int64
		info uint64
		add  int64
	}
	var rel, relAbs []rela
	for i, s := range gotSyms {
		slot := L.gotOff + int64(i)*8
		if a, ok := symAddr(s); ok {
			rel = append(rel, rela{slot, relDynRel, a})
		} else {
			relAbs = append(relAbs, rela{slot, uint64(dynIndex[s])<<32 | relDynGlob, 0})
		}
	}
	relro := append([]byte{}, p.Relro...)
	data := append([]byte{}, p.Data...)
	for _, r := range p.DataRelocs {
		var buf []byte
		switch r.Section {
		case Relro:
			buf = relro
		case Data:
			buf = data
		default:
			return nil, fmt.Errorf("elf: data relocation in section %s", r.Section)
		}
		if r.Off < 0 || r.Off+8 > int64(len(buf)) {
			return nil, fmt.Errorf("elf: data relocation at %d out of bounds", r.Off)
		}
		where := secBase(r.Section) + r.Off
		if a, ok := symAddr(r.Sym); ok {
			rel = append(rel, rela{where, relDynRel, a + r.Addend})
			binary.LittleEndian.PutUint64(buf[r.Off:], uint64(a+r.Addend))
		} else {
			relAbs = append(relAbs, rela{where, uint64(dynIndex[r.Sym])<<32 | relDynAbs, r.Addend})
		}
	}
	sort.SliceStable(rel, func(i, j int) bool { return rel[i].off < rel[j].off })
	rel = append(rel, relAbs...)

	// Patch dynamic entries.
	for i := dynFixed; i < len(dyn); i++ {
		switch dyn[i].tag {
		case dtHash:
			dyn[i].val = L.hashOff
		case dtStrtab:
			dyn[i].val = L.dynstrOff
		case dtSymtab:
			dyn[i].val = L.dynsymOff
		case dtStrsz:
			dyn[i].val = int64(len(dynstrBytes))
		case dtRela:
			dyn[i].val = L.relaOff
		}
	}

	// Section indices.
	const (
		shInterp = 1 + iota
		shDynsym
		shDynstr
		shHash
		shRela
		shRodata
		shText
		shDynamic
		shGot
		shRelro
		shData
		shBss
		shSymtab
		shStrtab
		shShstrtab
	)
	secIndex := func(s Section) uint16 {
		switch s {
		case Text:
			return shText
		case Rodata:
			return shRodata
		case Relro:
			return shRelro
		case Data:
			return shData
		}
		return shBss
	}

	// Write the image.
	img := make([]byte, L.rwFileEnd)
	le := binary.LittleEndian
	copy(img[L.interpOff:], interp)
	for i, d := range dsyms {
		if i == 0 {
			continue
		}
		o := L.dynsymOff + int64(i*symSize)
		le.PutUint32(img[o:], nameIdx[i])
		if d.import_ {
			typ := byte(sttFunc)
			if p.ImportData[d.name] {
				typ = sttObject
			}
			img[o+4] = stbGlobal<<4 | typ
		} else {
			typ := byte(sttObject)
			if d.def.Func {
				typ = sttFunc
			}
			img[o+4] = stbGlobal<<4 | typ
			le.PutUint16(img[o+6:], secIndex(d.def.Section))
			a, _ := symAddr(d.name)
			le.PutUint64(img[o+8:], uint64(a))
			le.PutUint64(img[o+16:], uint64(d.def.Size))
		}
	}
	copy(img[L.dynstrOff:], dynstrBytes)
	for i, h := range hash {
		le.PutUint32(img[L.hashOff+int64(i*4):], h)
	}
	for i, r := range rel {
		o := L.relaOff + int64(i*relaSize)
		le.PutUint64(img[o:], uint64(r.off))
		le.PutUint64(img[o+8:], r.info)
		le.PutUint64(img[o+16:], uint64(r.add))
	}
	copy(img[L.rodataOff:], p.Rodata)
	copy(img[L.textOff:], text)
	for i, d := range dyn {
		o := L.dynamicOff + int64(i*dynSize)
		le.PutUint64(img[o:], uint64(d.tag))
		le.PutUint64(img[o+8:], uint64(d.val))
	}
	copy(img[L.relroOff:], relro)
	copy(img[L.dataOff:], data)

	// Static symbol table (for debuggers and profilers).
	strt := newStrtab()
	var symtab bytes.Buffer
	symtab.Write(make([]byte, symSize))
	writeSym := func(s *Symbol, bind byte) {
		var e [symSize]byte
		le.PutUint32(e[0:], strt.add(s.Name))
		typ := byte(sttObject)
		if s.Func {
			typ = sttFunc
		}
		e[4] = bind<<4 | typ
		le.PutUint16(e[6:], secIndex(s.Section))
		a, _ := symAddr(s.Name)
		le.PutUint64(e[8:], uint64(a))
		le.PutUint64(e[16:], uint64(s.Size))
		symtab.Write(e[:])
	}
	nLocal := 1
	for i := range syms {
		if !syms[i].Export && syms[i].Name != startSymbol {
			writeSym(&syms[i], stbLocal)
			nLocal++
		}
	}
	for i := range syms {
		if syms[i].Export || syms[i].Name == startSymbol {
			writeSym(&syms[i], stbGlobal)
		}
	}
	shstr := newStrtab()
	type shdr struct {
		name            string
		typ             uint32
		flags           uint64
		addr, off, size int64
		link, info      uint32
		align, entsize  int64
	}
	symtabOff := int64(len(img))
	img = append(img, symtab.Bytes()...)
	strtabOff := int64(len(img))
	img = append(img, strt.buf.Bytes()...)
	shdrs := []shdr{
		{},
		{".interp", shtProgbits, shfAlloc, L.interpOff, L.interpOff, int64(len(interp) + 1), 0, 0, 1, 0},
		{".dynsym", shtDynsym, shfAlloc, L.dynsymOff, L.dynsymOff, int64(len(dsyms) * symSize), shDynstr, 1, 8, symSize},
		{".dynstr", shtStrtab, shfAlloc, L.dynstrOff, L.dynstrOff, int64(len(dynstrBytes)), 0, 0, 1, 0},
		{".hash", shtHash, shfAlloc, L.hashOff, L.hashOff, int64(len(hash) * 4), shDynsym, 0, 8, 4},
		{".rela.dyn", shtRela, shfAlloc, L.relaOff, L.relaOff, int64(nRela * relaSize), shDynsym, 0, 8, relaSize},
		{".rodata", shtProgbits, shfAlloc, L.rodataOff, L.rodataOff, int64(len(p.Rodata)), 0, 0, rodataAlign, 0},
		{".text", shtProgbits, shfAlloc | shfExecinstr, L.textOff, L.textOff, int64(len(text)), 0, 0, textAlignment, 0},
		{".dynamic", shtDynamic, shfAlloc | shfWrite, L.dynamicOff, L.dynamicOff, int64(len(dyn) * dynSize), shDynstr, 0, 8, dynSize},
		{".got", shtProgbits, shfAlloc | shfWrite, L.gotOff, L.gotOff, int64(len(gotSyms) * 8), 0, 0, 8, 8},
		{".data.rel.ro", shtProgbits, shfAlloc | shfWrite, L.relroOff, L.relroOff, int64(len(p.Relro)), 0, 0, maxi(p.RelroAlign, 1), 0},
		{".data", shtProgbits, shfAlloc | shfWrite, L.dataOff, L.dataOff, int64(len(p.Data)), 0, 0, maxi(p.DataAlign, 1), 0},
		{".bss", shtNobits, shfAlloc | shfWrite, L.bssOff, L.bssOff, p.BssSize, 0, 0, maxi(p.BssAlign, 1), 0},
		{".symtab", shtSymtab, 0, 0, symtabOff, int64(symtab.Len()), shStrtab, uint32(nLocal), 8, symSize},
		{".strtab", shtStrtab, 0, 0, strtabOff, int64(strt.buf.Len()), 0, 0, 1, 0},
		{".shstrtab", shtStrtab, 0, 0, 0, 0, 0, 0, 1, 0},
	}
	if len(shdrs) != sectionCount {
		return nil, fmt.Errorf("elf: internal error: section count")
	}
	nameOff := make([]uint32, len(shdrs))
	for i := range shdrs {
		nameOff[i] = shstr.add(shdrs[i].name)
	}
	if p.Debug != nil {
		// DWARF: non-allocated sections after the section names' table
		for _, s := range dbg.DWARF(p.Debug, uint64(L.textOff+stubLen)) {
			shdrs = append(shdrs, shdr{s.Name, shtProgbits, 0, 0, int64(len(img)), int64(len(s.Data)), 0, 0, 1, 0})
			nameOff = append(nameOff, shstr.add(s.Name))
			img = append(img, s.Data...)
		}
	}
	shdrs[shShstrtab].off = int64(len(img))
	shdrs[shShstrtab].size = int64(shstr.buf.Len())
	img = append(img, shstr.buf.Bytes()...)
	for len(img)%8 != 0 {
		img = append(img, 0)
	}
	shoff := int64(len(img))
	for i, s := range shdrs {
		var e [shdrSize]byte
		le.PutUint32(e[0:], nameOff[i])
		le.PutUint32(e[4:], s.typ)
		le.PutUint64(e[8:], s.flags)
		le.PutUint64(e[16:], uint64(s.addr))
		le.PutUint64(e[24:], uint64(s.off))
		le.PutUint64(e[32:], uint64(s.size))
		le.PutUint32(e[40:], s.link)
		le.PutUint32(e[44:], s.info)
		le.PutUint64(e[48:], uint64(s.align))
		le.PutUint64(e[56:], uint64(s.entsize))
		img = append(img, e[:]...)
	}

	// ELF header.
	copy(img[0:], []byte{0x7f, 'E', 'L', 'F', elfClass64, elfData2LSB, elfVersion, elfOSABISysV})
	le.PutUint16(img[16:], ehdrTypeDyn)
	le.PutUint16(img[18:], machine)
	le.PutUint32(img[20:], elfVersion)
	le.PutUint64(img[24:], uint64(L.textOff)) // _start
	le.PutUint64(img[32:], ehdrSize)
	le.PutUint64(img[40:], uint64(shoff))
	le.PutUint32(img[48:], 0)
	le.PutUint16(img[52:], ehdrSize)
	le.PutUint16(img[54:], phdrSize)
	le.PutUint16(img[56:], numProgHeaders)
	le.PutUint16(img[58:], shdrSize)
	le.PutUint16(img[60:], uint16(len(shdrs)))
	le.PutUint16(img[62:], shShstrtab)

	// Program headers.
	ph := func(i int, typ, flags uint32, off, filesz, memsz, align int64) {
		o := ehdrSize + i*phdrSize
		le.PutUint32(img[o:], typ)
		le.PutUint32(img[o+4:], flags)
		le.PutUint64(img[o+8:], uint64(off))
		le.PutUint64(img[o+16:], uint64(off)) // vaddr == offset
		le.PutUint64(img[o+24:], uint64(off))
		le.PutUint64(img[o+32:], uint64(filesz))
		le.PutUint64(img[o+40:], uint64(memsz))
		le.PutUint64(img[o+48:], uint64(align))
	}
	phSize := int64(numProgHeaders * phdrSize)
	ph(0, ptPhdr, pfR, ehdrSize, phSize, phSize, 8)
	ph(1, ptInterp, pfR, L.interpOff, int64(len(interp)+1), int64(len(interp)+1), 1)
	ph(2, ptLoad, pfR, 0, L.rEnd, L.rEnd, pageSize)
	ph(3, ptLoad, pfR|pfX, L.textOff, L.rxEnd-L.textOff, L.rxEnd-L.textOff, pageSize)
	ph(4, ptLoad, pfR|pfW, L.dynamicOff, L.rwFileEnd-L.dynamicOff, L.rwMemEnd-L.dynamicOff, pageSize)
	ph(5, ptDynamic, pfR|pfW, L.dynamicOff, int64(len(dyn)*dynSize), int64(len(dyn)*dynSize), 8)
	ph(6, ptGNUStack, pfR|pfW, 0, 0, 0, 16)
	relroSize := alignUp(L.relroEnd, pageSize) - L.dynamicOff
	ph(7, ptGNURelro, pfR, L.dynamicOff, relroSize, relroSize, 1)
	// PT_GNU_STACK has no address
	o := ehdrSize + 6*phdrSize
	le.PutUint64(img[o+8:], 0)
	le.PutUint64(img[o+16:], 0)
	le.PutUint64(img[o+24:], 0)
	return img, nil
}

func maxi(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}
