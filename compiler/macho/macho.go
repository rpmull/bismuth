// Package macho writes x86-64 macOS executables (Mach-O, PIE) from the same
// elf.Program that package elf links for Linux. dyld loads them directly:
// LC_MAIN names main, which dyld calls with (argc, argv, envp, apple) and
// whose result it passes to exit, so there is no start stub. Imported
// functions and data are reached through __DATA_CONST,__got slots that dyld
// binds (classic LC_DYLD_INFO opcodes); absolute pointers in data are
// rebased by the ASLR slide. The image carries an ad-hoc code signature
// (SHA-256 page hashes), which Apple Silicon Macs running it through
// Rosetta 2 and hardened systems expect.
//
// Segments:
//
//	__PAGEZERO   4 GB of nothing at address 0
//	__TEXT       header and load commands, __text, __const (read-only data)
//	__DATA_CONST __got, __const (data read-only after fixups)
//	__DATA       __data, __bss
//	__LINKEDIT   rebase and bind opcodes, export trie, symbols, signature
package macho

import (
	"bytes"
	"crypto/sha256"
	"encoding/binary"
	"fmt"
	"path/filepath"
	"sort"

	"git.philab.io/ryan/bismuth/compiler/dbg"
	"git.philab.io/ryan/bismuth/compiler/elf"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

const (
	base     = 0x100000000 // __TEXT's address, above __PAGEZERO
	pageSize = 0x1000

	mhMagic64   = 0xfeedfacf
	cpuX8664    = 0x01000007
	cpuSubAll   = 3
	mhExecute   = 2
	mhNoUndefs  = 0x1
	mhDyldLink  = 0x4
	mhTwoLevel  = 0x80
	mhPIE       = 0x200000
	lcSegment64 = 0x19
	lcSymtab    = 0x2
	lcDysymtab  = 0xb
	lcLoadDylib = 0xc
	lcDylinker  = 0xe
	lcUUID      = 0x1b
	lcCodeSig   = 0x1d
	lcBuildVer  = 0x32
	lcDyldInfo  = 0x80000022
	lcMain      = 0x80000028
	vmRead      = 1
	vmWrite     = 2
	vmExec      = 4
	sgReadOnly  = 0x10

	sRegular    = 0x0
	sZerofill   = 0x1
	sNonLazyPtr = 0x6
	sPureInstr  = 0x80000000
	sSomeInstr  = 0x400
	sAttrDebug  = 0x02000000

	nUndf = 0x0
	nExt  = 0x1
	nSect = 0xe

	indirectLocal = 0x80000000

	rebaseTypePointer = 1
	rebaseSetType     = 0x10
	rebaseSetSegOff   = 0x20
	rebaseDoImmTimes  = 0x50
	bindSetDylibImm   = 0x10
	bindSetDylibSpec  = 0x30
	bindSetSymbol     = 0x40
	bindSetType       = 0x50
	bindSetAddend     = 0x60
	bindSetSegOff     = 0x70
	bindDoBind        = 0x90
	bindTypePointer   = 1
	flatLookup        = 0xe // BIND_SPECIAL_DYLIB_FLAT_LOOKUP (-2) as a 4-bit immediate
	flatOrdinal       = 0xfe

	libSystem = "/usr/lib/libSystem.B.dylib"
	dylinker  = "/usr/lib/dyld"

	// macOS 10.15, SDK 14.0
	minOS = 10<<16 | 15<<8
	sdk   = 14 << 16

	segText      = 1 // segment indexes, __PAGEZERO is 0
	segDataConst = 2
	segData      = 3
)

func alignUp(x, a int64) int64 {
	if a <= 1 {
		return x
	}
	return (x + a - 1) &^ (a - 1)
}

func maxi(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}

func uleb(b *bytes.Buffer, x uint64) {
	for {
		c := byte(x & 0x7f)
		x >>= 7
		if x != 0 {
			c |= 0x80
		}
		b.WriteByte(c)
		if x == 0 {
			return
		}
	}
}

func sleb(b *bytes.Buffer, x int64) {
	for {
		c := byte(x & 0x7f)
		x >>= 7
		done := (x == 0 && c&0x40 == 0) || (x == -1 && c&0x40 != 0)
		if !done {
			c |= 0x80
		}
		b.WriteByte(c)
		if done {
			return
		}
	}
}

// DylibPath maps a library as the frontend names it to the dylib a macOS
// executable loads: libSystem for libc and libm, else the name itself
// (a path, or lib<name>.dylib for a bare name).
func DylibPath(lib string) string {
	switch lib {
	case "", "c", "m", "libc.so.6", "libm.so.6", "libc", "libm", "libSystem", "System":
		return libSystem
	}
	if filepath.Ext(lib) == "" && !filepath.IsAbs(lib) {
		return "lib" + lib + ".dylib"
	}
	return lib
}

type segment struct {
	name             string
	vmaddr, vmsize   int64
	fileoff, filesz  int64
	maxprot, initpro uint32
	flags            uint32
	sects            []*section
}

type section struct {
	name, seg  string
	addr, size int64
	offset     int64 // file offset, 0 for zerofill
	align      int64
	flags      uint32
	reserved1  uint32
}

// Link produces the executable image. libs gives each imported symbol's
// library as the frontend names it (see DylibPath); name is the
// signature's identifier (the output file's base name).
func Link(p *elf.Program, libs map[string]string, needed []string, name string) ([]byte, error) {
	if p.Entry == "" {
		return nil, fmt.Errorf("macho: no entry function")
	}
	defs := map[string]*elf.Symbol{}
	for i := range p.Symbols {
		s := &p.Symbols[i]
		if _, dup := defs[s.Name]; dup {
			return nil, fmt.Errorf("macho: duplicate symbol %s", s.Name)
		}
		defs[s.Name] = s
	}
	if s, ok := defs[p.Entry]; !ok || s.Section != elf.Text {
		return nil, fmt.Errorf("macho: entry %s is not a defined function", p.Entry)
	}

	// GOT slots: imports first (bound by dyld), then defined symbols
	// (rebased).
	var gotSyms []string
	gotIndex := map[string]int{}
	var imports []string
	isImport := map[string]bool{}
	addImport := func(s string) {
		if !isImport[s] {
			isImport[s] = true
			imports = append(imports, s)
		}
	}
	for _, r := range p.TextRelocs {
		if r.Kind == x86.RelGOTPC32 {
			if _, ok := gotIndex[r.Sym]; !ok {
				gotIndex[r.Sym] = -1
				gotSyms = append(gotSyms, r.Sym)
			}
			if _, ok := defs[r.Sym]; !ok {
				addImport(r.Sym)
			}
		} else if _, ok := defs[r.Sym]; !ok {
			return nil, fmt.Errorf("macho: direct reference to undefined symbol %s (imports must go through the GOT)", r.Sym)
		}
	}
	for _, r := range p.DataRelocs {
		if _, ok := defs[r.Sym]; !ok {
			addImport(r.Sym)
		}
	}
	sort.SliceStable(gotSyms, func(i, j int) bool {
		_, di := defs[gotSyms[i]]
		_, dj := defs[gotSyms[j]]
		return !di && dj
	})
	for i, s := range gotSyms {
		gotIndex[s] = i
	}

	// Libraries: libSystem, then any others; with others, imports bind by
	// flat lookup, as which library exports what is not known here.
	dylibs := []string{libSystem}
	seenLib := map[string]bool{libSystem: true}
	for _, l := range needed {
		if d := DylibPath(l); !seenLib[d] {
			seenLib[d] = true
			dylibs = append(dylibs, d)
		}
	}
	for _, s := range imports {
		if d := DylibPath(libs[s]); !seenLib[d] {
			seenLib[d] = true
			dylibs = append(dylibs, d)
		}
	}
	flat := len(dylibs) > 1

	// Load command sizes, to place __text after them.
	pad8 := func(n int64) int64 { return alignUp(n, 8) }
	sizeofcmds := int64(0)
	ncmds := 0
	addCmd := func(n int64) { sizeofcmds += n; ncmds++ }
	addCmd(72)        // __PAGEZERO
	addCmd(72 + 2*80) // __TEXT: __text, __const
	addCmd(72 + 2*80) // __DATA_CONST: __got, __const
	addCmd(72 + 2*80) // __DATA: __data, __bss
	// __DWARF: debug information (not mapped readable), before __LINKEDIT,
	// which the code signature must end
	var dwarf []dbg.Section
	if p.Debug != nil {
		dwarf = dbg.DWARF(p.Debug, 0) // sized here, written below at the code's address
		addCmd(72 + 80*int64(len(dwarf)))
	}
	addCmd(72) // __LINKEDIT
	addCmd(48)        // LC_DYLD_INFO_ONLY
	addCmd(24)        // LC_SYMTAB
	addCmd(80)        // LC_DYSYMTAB
	addCmd(pad8(12 + int64(len(dylinker)) + 1))
	addCmd(24) // LC_UUID
	addCmd(24) // LC_BUILD_VERSION
	addCmd(24) // LC_MAIN
	for _, d := range dylibs {
		addCmd(pad8(24 + int64(len(d)) + 1))
	}
	addCmd(16) // LC_CODE_SIGNATURE
	headerSize := 32 + sizeofcmds

	// __TEXT
	textOff := alignUp(headerSize, 16)
	rodataOff := alignUp(textOff+int64(len(p.Text)), maxi(p.RodataAlign, 1))
	textSegSize := alignUp(rodataOff+int64(len(p.Rodata)), pageSize)
	// __DATA_CONST
	dcOff := textSegSize
	gotOff := dcOff
	relroOff := alignUp(gotOff+int64(8*len(gotSyms)), maxi(p.RelroAlign, 1))
	dcSize := maxi(alignUp(relroOff+int64(len(p.Relro))-dcOff, pageSize), pageSize)
	// __DATA
	dOff := dcOff + dcSize
	dataOff := alignUp(dOff, maxi(p.DataAlign, 1))
	dataFileEnd := dataOff + int64(len(p.Data))
	bssOff := alignUp(dataFileEnd, maxi(p.BssAlign, 1))
	dFileSize := alignUp(dataFileEnd-dOff, pageSize)
	dVMSize := maxi(alignUp(bssOff+p.BssSize-dOff, pageSize), pageSize)
	linkOff := dOff + dFileSize
	// (file offsets equal addresses minus base: __TEXT starts at file 0)
	addr := func(off int64) int64 { return base + off }
	dwarfOff, dwarfSize := linkOff, int64(0)
	if p.Debug != nil {
		dwarf = dbg.DWARF(p.Debug, uint64(addr(textOff)))
		for _, s := range dwarf {
			dwarfSize += int64(len(s.Data))
		}
		dwarfSize = alignUp(dwarfSize, pageSize)
		linkOff += dwarfSize
	}

	secBase := func(s elf.Section) int64 {
		switch s {
		case elf.Text:
			return textOff
		case elf.Rodata:
			return rodataOff
		case elf.Relro:
			return relroOff
		case elf.Data:
			return dataOff
		}
		return bssOff
	}
	symOff := func(n string) int64 { s := defs[n]; return secBase(s.Section) + s.Off }

	// Code relocations.
	text := append([]byte{}, p.Text...)
	for _, r := range p.TextRelocs {
		P := textOff + int64(r.Off)
		var S int64
		switch r.Kind {
		case x86.RelPC32:
			S = symOff(r.Sym)
		case x86.RelGOTPC32:
			S = gotOff + int64(8*gotIndex[r.Sym])
		default:
			return nil, fmt.Errorf("macho: unknown relocation kind %d", r.Kind)
		}
		v := S + r.Addend - P
		if v < -1<<31 || v >= 1<<31 {
			return nil, fmt.Errorf("macho: relocation to %s out of range", r.Sym)
		}
		binary.LittleEndian.PutUint32(text[r.Off:], uint32(int32(v)))
	}

	// The file, up to __LINKEDIT.
	out := make([]byte, linkOff)
	copy(out[textOff:], text)
	copy(out[rodataOff:], p.Rodata)
	copy(out[relroOff:], p.Relro)
	copy(out[dataOff:], p.Data)
	var dwarfSects []*section
	at := dwarfOff
	for _, s := range dwarf {
		copy(out[at:], s.Data)
		dwarfSects = append(dwarfSects, &section{name: "__" + s.Name[1:], seg: "__DWARF",
			addr: addr(dOff+dVMSize) + at - dwarfOff, size: int64(len(s.Data)), offset: at, align: 1, flags: sAttrDebug})
		at += int64(len(s.Data))
	}

	// Rebase and bind opcodes.
	type fix struct {
		seg    int
		off    int64 // within the segment
		sym    string
		addend int64
	}
	segStart := map[int]int64{segDataConst: dcOff, segData: dOff}
	var rebases, binds []fix
	for i, s := range gotSyms {
		at := gotOff + int64(8*i)
		if _, ok := defs[s]; ok {
			binary.LittleEndian.PutUint64(out[at:], uint64(addr(symOff(s))))
			rebases = append(rebases, fix{seg: segDataConst, off: at - dcOff})
		} else {
			binds = append(binds, fix{seg: segDataConst, off: at - dcOff, sym: s})
		}
	}
	for _, r := range p.DataRelocs {
		var at int64
		seg := segData
		switch r.Section {
		case elf.Relro:
			at, seg = relroOff+r.Off, segDataConst
		case elf.Data:
			at = dataOff + r.Off
		default:
			return nil, fmt.Errorf("macho: data relocation in section %s", r.Section)
		}
		if _, ok := defs[r.Sym]; ok {
			binary.LittleEndian.PutUint64(out[at:], uint64(addr(symOff(r.Sym))+r.Addend))
			rebases = append(rebases, fix{seg: seg, off: at - segStart[seg]})
		} else {
			binds = append(binds, fix{seg: seg, off: at - segStart[seg], sym: r.Sym, addend: r.Addend})
		}
	}
	var rebase bytes.Buffer
	if len(rebases) > 0 {
		rebase.WriteByte(rebaseSetType | rebaseTypePointer)
		for _, f := range rebases {
			rebase.WriteByte(rebaseSetSegOff | byte(f.seg))
			uleb(&rebase, uint64(f.off))
			rebase.WriteByte(rebaseDoImmTimes | 1)
		}
	}
	rebase.WriteByte(0)
	var bind bytes.Buffer
	for _, f := range binds {
		if flat {
			bind.WriteByte(bindSetDylibSpec | flatLookup)
		} else {
			bind.WriteByte(bindSetDylibImm | 1)
		}
		bind.WriteByte(bindSetSymbol)
		bind.WriteString("_" + f.sym)
		bind.WriteByte(0)
		bind.WriteByte(bindSetType | bindTypePointer)
		if f.addend != 0 {
			bind.WriteByte(bindSetAddend)
			sleb(&bind, f.addend)
		}
		bind.WriteByte(bindSetSegOff | byte(f.seg))
		uleb(&bind, uint64(f.off))
		bind.WriteByte(bindDoBind)
	}
	bind.WriteByte(0)
	// export trie: __mh_execute_header at offset 0
	var export bytes.Buffer
	export.Write([]byte{0, 1})
	export.WriteString("__mh_execute_header")
	export.WriteByte(0)
	uleb(&export, uint64(export.Len()+1))
	export.Write([]byte{2, 0, 0, 0})

	// Symbols: locals (defined), then undefined imports.
	strtab := bytes.NewBuffer([]byte{' ', 0})
	type nlist struct {
		strx  uint32
		typ   uint8
		sect  uint8
		desc  uint16
		value uint64
	}
	sectNum := map[elf.Section]uint8{elf.Text: 1, elf.Rodata: 2, elf.Relro: 4, elf.Data: 5, elf.Bss: 6}
	var syms []nlist
	locals := append([]elf.Symbol{}, p.Symbols...)
	sort.SliceStable(locals, func(i, j int) bool { return symOff(locals[i].Name) < symOff(locals[j].Name) })
	for _, s := range locals {
		x := uint32(strtab.Len())
		strtab.WriteString("_" + s.Name)
		strtab.WriteByte(0)
		syms = append(syms, nlist{strx: x, typ: nSect, sect: sectNum[s.Section], value: uint64(addr(symOff(s.Name)))})
	}
	nlocal := len(syms)
	undefIdx := map[string]int{}
	sortedImports := append([]string{}, imports...)
	sort.Strings(sortedImports)
	for _, s := range sortedImports {
		x := uint32(strtab.Len())
		strtab.WriteString("_" + s)
		strtab.WriteByte(0)
		ord := uint16(1)
		if flat {
			ord = flatOrdinal
		}
		undefIdx[s] = len(syms)
		syms = append(syms, nlist{strx: x, typ: nUndf | nExt, desc: ord << 8})
	}
	for strtab.Len()%8 != 0 {
		strtab.WriteByte(0)
	}
	var indirect []uint32
	for _, s := range gotSyms {
		if i, ok := undefIdx[s]; ok {
			indirect = append(indirect, uint32(i))
		} else {
			indirect = append(indirect, indirectLocal)
		}
	}

	// __LINKEDIT layout.
	var le bytes.Buffer
	rebaseOff := linkOff + int64(le.Len())
	le.Write(rebase.Bytes())
	for le.Len()%8 != 0 {
		le.WriteByte(0)
	}
	bindOff := linkOff + int64(le.Len())
	le.Write(bind.Bytes())
	for le.Len()%8 != 0 {
		le.WriteByte(0)
	}
	exportOff := linkOff + int64(le.Len())
	le.Write(export.Bytes())
	for le.Len()%8 != 0 {
		le.WriteByte(0)
	}
	symOffset := linkOff + int64(le.Len())
	for _, s := range syms {
		binary.Write(&le, binary.LittleEndian, s.strx)
		le.WriteByte(s.typ)
		le.WriteByte(s.sect)
		binary.Write(&le, binary.LittleEndian, s.desc)
		binary.Write(&le, binary.LittleEndian, s.value)
	}
	indirectOff := linkOff + int64(le.Len())
	for _, x := range indirect {
		binary.Write(&le, binary.LittleEndian, x)
	}
	strOff := linkOff + int64(le.Len())
	le.Write(strtab.Bytes())
	for le.Len()%16 != 0 {
		le.WriteByte(0)
	}
	sigOff := linkOff + int64(le.Len())
	if name == "" {
		name = "a.out"
	}
	sigSize := signatureSize(sigOff, name)
	linkSize := sigOff + sigSize - linkOff

	segs := []*segment{
		{name: "__PAGEZERO", vmsize: base},
		{name: "__TEXT", vmaddr: base, vmsize: textSegSize, filesz: textSegSize, maxprot: vmRead | vmExec, initpro: vmRead | vmExec,
			sects: []*section{
				{name: "__text", seg: "__TEXT", addr: addr(textOff), size: int64(len(p.Text)), offset: textOff, align: 16, flags: sRegular | sPureInstr | sSomeInstr},
				{name: "__const", seg: "__TEXT", addr: addr(rodataOff), size: int64(len(p.Rodata)), offset: rodataOff, align: maxi(p.RodataAlign, 1)},
			}},
		{name: "__DATA_CONST", vmaddr: addr(dcOff), vmsize: dcSize, fileoff: dcOff, filesz: dcSize, maxprot: vmRead | vmWrite, initpro: vmRead | vmWrite, flags: sgReadOnly,
			sects: []*section{
				{name: "__got", seg: "__DATA_CONST", addr: addr(gotOff), size: int64(8 * len(gotSyms)), offset: gotOff, align: 8, flags: sNonLazyPtr},
				{name: "__const", seg: "__DATA_CONST", addr: addr(relroOff), size: int64(len(p.Relro)), offset: relroOff, align: maxi(p.RelroAlign, 1)},
			}},
		{name: "__DATA", vmaddr: addr(dOff), vmsize: dVMSize, fileoff: dOff, filesz: dFileSize, maxprot: vmRead | vmWrite, initpro: vmRead | vmWrite,
			sects: []*section{
				{name: "__data", seg: "__DATA", addr: addr(dataOff), size: int64(len(p.Data)), offset: dataOff, align: maxi(p.DataAlign, 1)},
				{name: "__bss", seg: "__DATA", addr: addr(bssOff), size: p.BssSize, align: maxi(p.BssAlign, 1), flags: sZerofill},
			}},
		{name: "__LINKEDIT", vmaddr: addr(dOff + dVMSize + dwarfSize), vmsize: alignUp(linkSize, pageSize), fileoff: linkOff, filesz: linkSize, maxprot: vmRead, initpro: vmRead},
	}
	if len(dwarfSects) > 0 {
		dw := &segment{name: "__DWARF", vmaddr: addr(dOff + dVMSize), vmsize: dwarfSize, fileoff: dwarfOff, filesz: dwarfSize, sects: dwarfSects}
		segs = append(segs[:len(segs)-1], dw, segs[len(segs)-1])
	}

	// Header and load commands.
	var h bytes.Buffer
	w := func(v any) { binary.Write(&h, binary.LittleEndian, v) }
	name16 := func(s string) { var b [16]byte; copy(b[:], s); h.Write(b[:]) }
	flags := uint32(mhNoUndefs | mhDyldLink | mhTwoLevel | mhPIE)
	w([8]uint32{mhMagic64, cpuX8664, cpuSubAll, mhExecute, uint32(ncmds), uint32(sizeofcmds), flags, 0})
	for _, s := range segs {
		w(uint32(lcSegment64))
		w(uint32(72 + 80*len(s.sects)))
		name16(s.name)
		w([4]uint64{uint64(s.vmaddr), uint64(s.vmsize), uint64(s.fileoff), uint64(s.filesz)})
		w([4]uint32{s.maxprot, s.initpro, uint32(len(s.sects)), s.flags})
		for _, x := range s.sects {
			name16(x.name)
			name16(x.seg)
			w([2]uint64{uint64(x.addr), uint64(x.size)})
			al := uint32(0)
			for int64(1)<<al < x.align {
				al++
			}
			w([8]uint32{uint32(x.offset), al, 0, 0, x.flags, x.reserved1, 0, 0})
		}
	}
	w([12]uint32{lcDyldInfo, 48,
		uint32(rebaseOff), uint32(rebase.Len()), uint32(bindOff), uint32(bind.Len()),
		0, 0, 0, 0, uint32(exportOff), uint32(export.Len())})
	w([6]uint32{lcSymtab, 24, uint32(symOffset), uint32(len(syms)), uint32(strOff), uint32(strtab.Len())})
	w([20]uint32{lcDysymtab, 80,
		0, uint32(nlocal), uint32(nlocal), 0, uint32(nlocal), uint32(len(syms) - nlocal),
		0, 0, 0, 0, 0, 0, uint32(indirectOff), uint32(len(indirect)), 0, 0, 0, 0})
	dl := pad8(12 + int64(len(dylinker)) + 1)
	w([3]uint32{lcDylinker, uint32(dl), 12})
	h.WriteString(dylinker)
	h.Write(make([]byte, dl-12-int64(len(dylinker))))
	uuidAt := h.Len() + 8
	w([2]uint32{lcUUID, 24})
	h.Write(make([]byte, 16))
	w([6]uint32{lcBuildVer, 24, 1, minOS, sdk, 0}) // platform macOS
	w([2]uint32{lcMain, 24})
	w([2]uint64{uint64(symOff(p.Entry)), 0})
	for _, d := range dylibs {
		n := pad8(24 + int64(len(d)) + 1)
		w([6]uint32{lcLoadDylib, uint32(n), 24, 2, 0x10000, 0x10000})
		h.WriteString(d)
		h.Write(make([]byte, n-24-int64(len(d))))
	}
	w([4]uint32{lcCodeSig, 16, uint32(sigOff), uint32(sigSize)})
	if int64(h.Len()) != headerSize {
		return nil, fmt.Errorf("macho: header is %d bytes, expected %d", h.Len(), headerSize)
	}
	copy(out, h.Bytes())

	img := append(out, le.Bytes()...)
	// UUID: a hash of the image so far (deterministic builds)
	sum := sha256.Sum256(img)
	copy(img[uuidAt:], sum[:16])
	img[uuidAt+6] = img[uuidAt+6]&0x0f | 0x30 // a name-based UUID
	img[uuidAt+8] = img[uuidAt+8]&0x3f | 0x80
	sig := sign(img, name, textSegSize)
	if int64(len(sig)) != sigSize {
		return nil, fmt.Errorf("macho: signature is %d bytes, expected %d", len(sig), sigSize)
	}
	return append(img, sig...), nil
}
