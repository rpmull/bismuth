// Package pe writes x86-64 Windows executables (PE32+). It is the
// Windows twin of package elf, linking the same elf.Program: it lays out
// code and data, resolves code relocations, builds the import tables (the
// IAT is the GOT: imported functions are called through it), base
// relocations for absolute pointers so the image can load anywhere (ASLR),
// and supplies the entry stub that calls main and then the C runtime's exit.
//
// Sections:
//
//	.text   entry stub, then code                       (RX)
//	.rdata  read-only data, import directory and names  (R)
//	.data   IAT, local GOT, relro data, data, then bss  (RW)
//	.rsrc   resources: manifest, icon, version (rsrc.go) (R)
//	.reloc  base relocations                            (R, discardable)
//
// C runtime functions come from ucrtbase.dll (the Universal C Runtime, part
// of Windows 10 and later); other imports name their DLL with @link.
package pe

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"sort"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/dbg"
	"git.philab.io/ryan/bismuth/compiler/elf"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

const (
	imageBase     = 0x140000000
	sectAlign     = 0x1000
	fileAlign     = 0x200
	stackReserve  = 8 << 20 // as Linux and macOS give their main thread
	stackCommit   = 64 << 10
	heapReserve   = 1 << 20
	heapCommit    = 4 << 10
	dosHeaderSize = 64
	coffSize      = 20
	optSize       = 240
	sectHdrSize   = 40
	numDirs       = 16

	// CRT is the DLL for C runtime imports with no library of their own.
	CRT = "ucrtbase.dll"

	scnCode      = 0x00000020
	scnInitData  = 0x00000040
	scnDiscard   = 0x02000000
	scnExec      = 0x20000000
	scnRead      = 0x40000000
	scnWrite     = 0x80000000
	relBasedAbs  = 0
	relBasedDir  = 10
	dirImport    = 1
	dirBaseReloc = 5
	dirDebug     = 6
	dirIAT       = 12
)

// DLLName maps a library as the frontend names it to the DLL to import from:
// the C runtime for libc, libm or none, else the name with .dll added when
// it has no extension.
func DLLName(lib string) string {
	switch lib {
	case "", "c", "m", "libc.so.6", "libm.so.6", "libc", "libm":
		return CRT
	}
	if !strings.Contains(lib, ".") {
		return strings.ToLower(lib) + ".dll"
	}
	return lib
}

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

// startStub assembles the process entry: main(0, NULL) (the runtime reads
// the command line from the C runtime itself), then exit(main's result).
func startStub(entry string) ([]byte, []x86.Reloc, error) {
	a := x86.New()
	a.ALU(x86.SUB, 8, x86.R(x86.RSP), x86.Imm(40)) // home area, 16-byte alignment
	a.ALU(x86.XOR, 4, x86.R(x86.RCX), x86.R(x86.RCX))
	a.ALU(x86.XOR, 4, x86.R(x86.RDX), x86.R(x86.RDX))
	a.CallSym(entry)
	a.Mov(4, x86.R(x86.RCX), x86.R(x86.RAX))
	a.CallInd(x86.M(x86.GOTSym("exit")))
	a.Int3()
	a.Align(16)
	return a.Finish()
}

type dll struct {
	name  string
	funcs []string
}

// Link produces a console executable image. libs gives each imported
// symbol's library as the frontend names it (see DLLName).
func Link(p *elf.Program, libs map[string]string) ([]byte, error) {
	return LinkWith(p, libs, Config{})
}

// Config holds the image settings beyond the program itself.
type Config struct {
	// GUI marks the image for the Windows GUI subsystem: Windows starts it
	// without a console window (stdout and stderr then go nowhere unless
	// redirected).
	GUI bool
	// Resources go in the .rsrc section. nil, or an empty Manifest, gets
	// the default manifest (see Manifest).
	Resources *Resources
	// PDBName is the PDB file the image names in its CodeView debug
	// directory entry when the program has debug information.
	PDBName string
}

// LinkWith is Link with image settings.
func LinkWith(p *elf.Program, libs map[string]string, cfg Config) ([]byte, error) {
	img, _, err := LinkDebug(p, libs, cfg)
	return img, err
}

// LinkDebug is LinkWith that also returns a PDB with the program's debug
// information (p.Debug; nil without it). The image's debug directory names
// the PDB as cfg.PDBName with the PDB's GUID and age.
func LinkDebug(p *elf.Program, libs map[string]string, cfg Config) (_ []byte, pdb []byte, _ error) {
	if p.Entry == "" {
		return nil, nil, fmt.Errorf("pe: no entry function")
	}
	stub, stubRel, err := startStub(p.Entry)
	if err != nil {
		return nil, nil, err
	}
	stubLen := int64(len(stub))
	text := append(append([]byte{}, stub...), p.Text...)
	relocs := append([]x86.Reloc{}, stubRel...)
	for _, r := range p.TextRelocs {
		r.Off += int(stubLen)
		relocs = append(relocs, r)
	}

	defs := map[string]*elf.Symbol{}
	syms := append([]elf.Symbol{}, p.Symbols...)
	for i := range syms {
		s := &syms[i]
		if _, dup := defs[s.Name]; dup {
			return nil, nil, fmt.Errorf("pe: duplicate symbol %s", s.Name)
		}
		if s.Section == elf.Text {
			s.Off += stubLen
		}
		defs[s.Name] = s
	}
	if s, ok := defs[p.Entry]; !ok || s.Section != elf.Text {
		return nil, nil, fmt.Errorf("pe: entry %s is not a defined function", p.Entry)
	}

	// Slots referenced through the GOT: imports go to the IAT, defined
	// symbols to local slots holding their (relocated) address.
	var localGOT []string
	localIdx := map[string]int{}
	byDLL := map[string]*dll{}
	imported := map[string]bool{}
	for _, r := range relocs {
		if r.Kind != x86.RelGOTPC32 {
			if _, ok := defs[r.Sym]; !ok {
				return nil, nil, fmt.Errorf("pe: direct reference to undefined symbol %s (imports must go through the GOT)", r.Sym)
			}
			continue
		}
		if _, ok := defs[r.Sym]; ok {
			if _, seen := localIdx[r.Sym]; !seen {
				localIdx[r.Sym] = len(localGOT)
				localGOT = append(localGOT, r.Sym)
			}
			continue
		}
		if p.ImportData[r.Sym] {
			return nil, nil, fmt.Errorf("pe: imported data object %s is not supported on Windows", r.Sym)
		}
		if imported[r.Sym] {
			continue
		}
		imported[r.Sym] = true
		name := DLLName(libs[r.Sym])
		d := byDLL[name]
		if d == nil {
			d = &dll{name: name}
			byDLL[name] = d
		}
		d.funcs = append(d.funcs, r.Sym)
	}
	for _, r := range p.DataRelocs {
		if _, ok := defs[r.Sym]; !ok {
			return nil, nil, fmt.Errorf("pe: data pointer to imported symbol %s is not supported on Windows", r.Sym)
		}
	}
	var dlls []*dll
	for _, d := range byDLL {
		sort.Strings(d.funcs)
		dlls = append(dlls, d)
	}
	sort.Slice(dlls, func(i, j int) bool { return dlls[i].name < dlls[j].name })

	// .rdata: rodata, then the import directory, lookup tables, hint/name
	// entries and DLL names (offsets within the section).
	var rdata bytes.Buffer
	rdata.Write(p.Rodata)
	pad := func(b *bytes.Buffer, a int64) {
		for int64(b.Len())%a != 0 {
			b.WriteByte(0)
		}
	}
	pad(&rdata, 8)
	importDirOff := int64(rdata.Len())
	importDirSize := int64(20 * (len(dlls) + 1))
	rdata.Write(make([]byte, importDirSize))
	iltOff := make([]int64, len(dlls))
	for i, d := range dlls {
		iltOff[i] = int64(rdata.Len())
		rdata.Write(make([]byte, 8*(len(d.funcs)+1)))
	}
	hintOff := map[string]int64{}
	for _, d := range dlls {
		for _, f := range d.funcs {
			pad(&rdata, 2)
			hintOff[f] = int64(rdata.Len())
			rdata.Write([]byte{0, 0})
			rdata.WriteString(f)
			rdata.WriteByte(0)
		}
	}
	nameOff := make([]int64, len(dlls))
	for i, d := range dlls {
		nameOff[i] = int64(rdata.Len())
		rdata.WriteString(d.name)
		rdata.WriteByte(0)
	}
	// with debug information: a CodeView debug directory entry naming the
	// PDB (RSDS: GUID, age, file name)
	var guid [16]byte
	debugDirOff, rsdsOff, rsdsLen := int64(-1), int64(0), int64(0)
	if p.Debug != nil {
		guid = dbg.PDBGUID(p.Text, p.Rodata, p.Data, []byte(cfg.PDBName))
		pad(&rdata, 4)
		debugDirOff = int64(rdata.Len())
		rdata.Write(make([]byte, 28))
		rsdsOff = int64(rdata.Len())
		rdata.WriteString("RSDS")
		rdata.Write(guid[:])
		binary.Write(&rdata, binary.LittleEndian, uint32(pdbAge))
		rdata.WriteString(cfg.PDBName)
		rdata.WriteByte(0)
		rsdsLen = int64(rdata.Len()) - rsdsOff
	}

	// .data: IAT, local GOT, relro, data; bss after the file bytes.
	var data bytes.Buffer
	iatOff := make([]int64, len(dlls))
	iatSlot := map[string]int64{}
	for i, d := range dlls {
		iatOff[i] = int64(data.Len())
		for j, f := range d.funcs {
			iatSlot[f] = iatOff[i] + int64(8*j)
		}
		data.Write(make([]byte, 8*(len(d.funcs)+1)))
	}
	iatSize := int64(data.Len())
	localGOTOff := int64(data.Len())
	data.Write(make([]byte, 8*len(localGOT)))
	pad(&data, maxi(p.RelroAlign, 1))
	relroOff := int64(data.Len())
	data.Write(p.Relro)
	pad(&data, maxi(p.DataAlign, 1))
	dataOff := int64(data.Len())
	data.Write(p.Data)
	bssOff := alignUp(int64(data.Len()), maxi(p.BssAlign, 1))
	dataVirt := bssOff + p.BssSize

	// Section RVAs.
	res := Resources{}
	if cfg.Resources != nil {
		res = *cfg.Resources
	}
	if res.Manifest == "" {
		res.Manifest = Manifest(cfg.GUI)
	}
	nsec := 5
	headersSize := alignUp(dosHeaderSize+4+coffSize+optSize+int64(nsec)*sectHdrSize, fileAlign)
	textRVA := int64(sectAlign)
	rdataRVA := alignUp(textRVA+int64(len(text)), sectAlign)
	dataRVA := alignUp(rdataRVA+maxi(int64(rdata.Len()), 1), sectAlign)
	rsrcRVA := alignUp(dataRVA+maxi(dataVirt, 1), sectAlign)
	rsrc, err := buildRsrc(&res, rsrcRVA)
	if err != nil {
		return nil, nil, err
	}
	relocRVA := alignUp(rsrcRVA+int64(len(rsrc)), sectAlign)

	secBase := func(s elf.Section) int64 {
		switch s {
		case elf.Text:
			return textRVA
		case elf.Rodata:
			return rdataRVA
		case elf.Relro:
			return dataRVA + relroOff
		case elf.Data:
			return dataRVA + dataOff
		}
		return dataRVA + bssOff
	}
	symRVA := func(name string) int64 {
		s := defs[name]
		return secBase(s.Section) + s.Off
	}

	// Code relocations.
	for _, r := range relocs {
		P := textRVA + int64(r.Off)
		var S int64
		switch r.Kind {
		case x86.RelPC32:
			S = symRVA(r.Sym)
		case x86.RelGOTPC32:
			if i, ok := localIdx[r.Sym]; ok {
				S = dataRVA + localGOTOff + int64(8*i)
			} else {
				S = dataRVA + iatSlot[r.Sym]
			}
		default:
			return nil, nil, fmt.Errorf("pe: unknown relocation kind %d", r.Kind)
		}
		v := S + r.Addend - P
		if v < -1<<31 || v >= 1<<31 {
			return nil, nil, fmt.Errorf("pe: relocation to %s out of range", r.Sym)
		}
		binary.LittleEndian.PutUint32(text[r.Off:], uint32(int32(v)))
	}

	// Absolute pointers: written for the preferred base, fixed up by the
	// loader through base relocations.
	db := data.Bytes()
	var fixups []int64 // RVAs of 8-byte absolute pointers
	for i, name := range localGOT {
		off := localGOTOff + int64(8*i)
		binary.LittleEndian.PutUint64(db[off:], uint64(imageBase+symRVA(name)))
		fixups = append(fixups, dataRVA+off)
	}
	for _, r := range p.DataRelocs {
		var off int64
		switch r.Section {
		case elf.Relro:
			off = relroOff + r.Off
		case elf.Data:
			off = dataOff + r.Off
		default:
			return nil, nil, fmt.Errorf("pe: data relocation in section %s", r.Section)
		}
		binary.LittleEndian.PutUint64(db[off:], uint64(imageBase+symRVA(r.Sym)+r.Addend))
		fixups = append(fixups, dataRVA+off)
	}

	// Import tables.
	rb := rdata.Bytes()
	for i, d := range dlls {
		e := rb[importDirOff+int64(20*i):]
		binary.LittleEndian.PutUint32(e[0:], uint32(rdataRVA+iltOff[i]))
		binary.LittleEndian.PutUint32(e[12:], uint32(rdataRVA+nameOff[i]))
		binary.LittleEndian.PutUint32(e[16:], uint32(dataRVA+iatOff[i]))
		for j, f := range d.funcs {
			h := uint64(rdataRVA + hintOff[f])
			binary.LittleEndian.PutUint64(rb[iltOff[i]+int64(8*j):], h)
			binary.LittleEndian.PutUint64(db[iatOff[i]+int64(8*j):], h)
		}
	}

	// Base relocations, one block per 4 KB page.
	var reloc bytes.Buffer
	sort.Slice(fixups, func(i, j int) bool { return fixups[i] < fixups[j] })
	for i := 0; i < len(fixups); {
		page := fixups[i] &^ 0xfff
		j := i
		for j < len(fixups) && fixups[j]&^0xfff == page {
			j++
		}
		n := j - i
		if n%2 == 1 {
			n++ // pad to a 4-byte block with an ABSOLUTE entry
		}
		binary.Write(&reloc, binary.LittleEndian, uint32(page))
		binary.Write(&reloc, binary.LittleEndian, uint32(8+2*n))
		for k := i; k < j; k++ {
			binary.Write(&reloc, binary.LittleEndian, uint16(relBasedDir<<12|fixups[k]&0xfff))
		}
		if (j-i)%2 == 1 {
			binary.Write(&reloc, binary.LittleEndian, uint16(relBasedAbs))
		}
		i = j
	}
	if reloc.Len() == 0 {
		// one no-op block: the image stays relocatable (ASLR) with nothing to fix
		binary.Write(&reloc, binary.LittleEndian, uint32(textRVA))
		binary.Write(&reloc, binary.LittleEndian, uint32(12))
		binary.Write(&reloc, binary.LittleEndian, uint16(relBasedAbs))
		binary.Write(&reloc, binary.LittleEndian, uint16(relBasedAbs))
	}

	type section struct {
		name    string
		rva     int64
		virt    int64
		body    []byte
		flags   uint32
		fileOff int64
		rawSize int64
	}
	secs := []*section{
		{name: ".text", rva: textRVA, virt: int64(len(text)), body: text, flags: scnCode | scnExec | scnRead},
		{name: ".rdata", rva: rdataRVA, virt: int64(rdata.Len()), body: rb, flags: scnInitData | scnRead},
		{name: ".data", rva: dataRVA, virt: dataVirt, body: db, flags: scnInitData | scnRead | scnWrite},
		{name: ".rsrc", rva: rsrcRVA, virt: int64(len(rsrc)), body: rsrc, flags: scnInitData | scnRead},
		{name: ".reloc", rva: relocRVA, virt: int64(reloc.Len()), body: reloc.Bytes(), flags: scnInitData | scnRead | scnDiscard},
	}
	off := headersSize
	for _, s := range secs {
		s.fileOff = off
		s.rawSize = alignUp(int64(len(s.body)), fileAlign)
		if s.rawSize == 0 {
			s.fileOff = 0
		}
		off += s.rawSize
		if s.virt == 0 {
			s.virt = 1
		}
	}
	sizeOfImage := alignUp(relocRVA+secs[len(secs)-1].virt, sectAlign)

	out := make([]byte, off)
	le := binary.LittleEndian
	// DOS header: just "MZ" and the offset of the PE header.
	out[0], out[1] = 'M', 'Z'
	le.PutUint32(out[0x3c:], dosHeaderSize)
	h := out[dosHeaderSize:]
	copy(h, "PE\x00\x00")
	c := h[4:]
	le.PutUint16(c[0:], 0x8664) // AMD64
	le.PutUint16(c[2:], uint16(nsec))
	le.PutUint16(c[16:], optSize)
	le.PutUint16(c[18:], 0x0022) // EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE
	o := c[coffSize:]
	le.PutUint16(o[0:], 0x20b) // PE32+
	o[2] = 14                  // linker version
	le.PutUint32(o[4:], uint32(secs[0].rawSize))
	var initData int64
	for _, s := range secs[1:] {
		initData += s.rawSize
	}
	le.PutUint32(o[8:], uint32(initData))
	le.PutUint32(o[16:], uint32(textRVA)) // entry: the stub at the start of .text
	le.PutUint32(o[20:], uint32(textRVA))
	le.PutUint64(o[24:], imageBase)
	le.PutUint32(o[32:], sectAlign)
	le.PutUint32(o[36:], fileAlign)
	le.PutUint16(o[40:], 6) // OS version 6.0
	le.PutUint16(o[48:], 6) // subsystem version 6.0
	le.PutUint32(o[56:], uint32(sizeOfImage))
	le.PutUint32(o[60:], uint32(headersSize))
	subsystem := uint16(3) // IMAGE_SUBSYSTEM_WINDOWS_CUI
	if cfg.GUI {
		subsystem = 2 // IMAGE_SUBSYSTEM_WINDOWS_GUI
	}
	le.PutUint16(o[68:], subsystem)
	// HIGH_ENTROPY_VA | DYNAMIC_BASE | NX_COMPAT | TERMINAL_SERVER_AWARE
	le.PutUint16(o[70:], 0x0020|0x0040|0x0100|0x8000)
	le.PutUint64(o[72:], stackReserve)
	le.PutUint64(o[80:], stackCommit)
	le.PutUint64(o[88:], heapReserve)
	le.PutUint64(o[96:], heapCommit)
	le.PutUint32(o[108:], numDirs)
	dir := func(i int, rva, size int64) {
		le.PutUint32(o[112+8*i:], uint32(rva))
		le.PutUint32(o[116+8*i:], uint32(size))
	}
	if len(dlls) > 0 {
		dir(dirImport, rdataRVA+importDirOff, importDirSize)
		dir(dirIAT, dataRVA, iatSize)
	}
	dir(dirResource, rsrcRVA, int64(len(rsrc)))
	dir(dirBaseReloc, relocRVA, int64(reloc.Len()))
	if debugDirOff >= 0 {
		dir(dirDebug, rdataRVA+debugDirOff, 28)
		e := rb[debugDirOff:]
		le.PutUint32(e[12:], 2) // IMAGE_DEBUG_TYPE_CODEVIEW
		le.PutUint32(e[16:], uint32(rsdsLen))
		le.PutUint32(e[20:], uint32(rdataRVA+rsdsOff))
		le.PutUint32(e[24:], uint32(secs[1].fileOff+rsdsOff))
	}
	sh := o[optSize:]
	for i, s := range secs {
		e := sh[i*sectHdrSize:]
		copy(e[0:8], s.name)
		le.PutUint32(e[8:], uint32(s.virt))
		le.PutUint32(e[12:], uint32(s.rva))
		le.PutUint32(e[16:], uint32(s.rawSize))
		le.PutUint32(e[20:], uint32(s.fileOff))
		le.PutUint32(e[36:], s.flags)
		copy(out[s.fileOff:], s.body)
	}
	if p.Debug != nil {
		pdb = dbg.PDB(p.Debug, dbg.PDBImage{
			GUID: guid, Age: pdbAge, TextSection: 1, TextOffset: uint32(stubLen),
			TextFlags: secs[0].flags, SectionHeaders: append([]byte(nil), sh[:len(secs)*sectHdrSize]...),
		})
	}
	return out, pdb, nil
}

// pdbAge is the age of every PDB written: each build writes a new one.
const pdbAge = 1
