package dbg

// CodeView debug information in a PDB 7.0 file, the format Visual Studio,
// WinDbg and RemedyBG read for Windows executables. The executable names
// the PDB (and its GUID and age) in a CodeView debug directory entry,
// which package pe writes.
//
// The PDB is an MSF container (a little file system of 4 KB blocks) of
// streams:
//
//	1  PDB info: version, GUID, age, the named streams ("/names")
//	2  TPI: type records (structs, pointers, arrays) and their hashes
//	3  DBI: the module list, section contributions and map, source files,
//	   and the stream of the image's section headers
//	4  IPI: id records (none)
//	   /names: the string table that source file names index
//	   the module's stream: CodeView symbols (S_GPROC32 for each function
//	   with its variables) and C13 line tables (DEBUG_S_LINES) with the
//	   file table (DEBUG_S_FILECHKSMS)
//	   the public symbols (S_PUB32), and the globals and publics hash
//	   streams that index them
//
// The layouts follow the descriptions in LLVM's PDB documentation
// (llvm/docs/PDB) and its reader, which llvm-pdbutil uses.

import (
	"crypto/sha256"
	"encoding/binary"
	"hash/crc32"
	"path"
	"sort"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// PDBImage is what the PDB needs to know of the executable.
type PDBImage struct {
	GUID      [16]byte
	Age       uint32
	Signature uint32
	// TextSection is the 1-based number of the section that holds the
	// code, and TextOffset the code's offset within it.
	TextSection uint16
	TextOffset  uint32
	// TextFlags are that section's characteristics.
	TextFlags uint32
	// SectionHeaders are the image's section headers (40 bytes each).
	SectionHeaders []byte
}

// PDBGUID derives a GUID for a build from bytes that identify it.
func PDBGUID(parts ...[]byte) [16]byte {
	h := sha256.New()
	for _, p := range parts {
		h.Write(p)
	}
	var g [16]byte
	copy(g[:], h.Sum(nil))
	g[7] = g[7]&0x0f | 0x50 // a name-based (version 5) GUID
	g[8] = g[8]&0x3f | 0x80
	return g
}

const (
	msfBlock     = 4096
	cvSignature  = 4 // CV_SIGNATURE_C13
	invalidIndex = 0xffff

	sObjName      = 0x1101
	sCompile3     = 0x113c
	sGProc32      = 0x1110
	sLProc32      = 0x110f
	sFrameProc    = 0x1012
	sRegRel32     = 0x1111
	sLocal        = 0x113e
	sDefRangeReg  = 0x1141
	sDefRangeRel  = 0x1145
	sEnd          = 0x0006
	sPub32        = 0x110e
	debugSLines   = 0xf2
	debugSChksums = 0xf4

	lfPointer   = 0x1002
	lfFieldList = 0x1203
	lfArray     = 0x1503
	lfStructure = 0x1505
	lfMember    = 0x150d
	lfULong     = 0x8004
	lfUQuad     = 0x800a

	tVoid    = 0x0003
	t64PVoid = 0x0603
	tBool08  = 0x0030
	tReal32  = 0x0040
	tReal64  = 0x0041
	tChar32  = 0x007b
	tUInt8   = 0x0077
)

// cvReg maps the backend's x86-64 register numbers to CodeView's
// (CV_AMD64_*); -1 if there is none.
func cvReg(r int) int {
	switch {
	case r < 16:
		return [16]int{328, 330, 331, 329, 335, 334, 332, 333, 336, 337, 338, 339, 340, 341, 342, 343}[r]
	case r < 32:
		return 154 + r - 16 // XMM0..15
	}
	return -1
}

// PDB returns a PDB file for an x86-64 executable.
func PDB(info *Info, img PDBImage) []byte {
	var m msf
	m.add(nil) // 0: the old directory
	infoIdx := m.add(nil)
	tpiIdx := m.add(nil)
	dbiIdx := m.add(nil)
	ipiIdx := m.add(nil)
	namesIdx := m.add(nil)
	tpiHashIdx := m.add(nil)
	modIdx := m.add(nil)
	sectIdx := m.add(nil)
	symIdx := m.add(nil)
	globIdx := m.add(nil)
	pubIdx := m.add(nil)

	names := newStrTab()
	types := &tpiBuilder{idx: map[*ir.DbgType]uint32{}, fwd: map[*ir.DbgType]uint32{}}

	// The module: symbols, then line tables.
	files := make([]string, len(info.Files))
	for i, f := range info.Files {
		files[i] = winPath(info.CompDir, f)
	}
	var chk buf // DEBUG_S_FILECHKSMS
	chkOff := make([]uint32, len(files))
	for i, f := range files {
		chkOff[i] = uint32(len(chk.b))
		chk.u32(names.add(f))
		chk.u16(0) // no checksum
		chk.u16(0)
	}
	var syms buf
	syms.u32(cvSignature)
	sym := func(kind uint16, body []byte) int {
		at := len(syms.b)
		n := 2 + len(body)
		pad := (4 - (2+n)%4) % 4
		syms.u16(uint16(n + pad))
		syms.u16(kind)
		syms.bytes(body)
		syms.bytes(make([]byte, pad))
		return at
	}
	var b buf
	b.u32(0)
	b.str(info.Name)
	sym(sObjName, b.b)
	b = buf{}
	b.u32(0)    // language C, no flags
	b.u16(0xd0) // x64
	b.bytes(make([]byte, 16))
	b.str(info.Producer)
	sym(sCompile3, b.b)

	var lines buf
	type pub struct {
		name string
		off  uint32
	}
	var pubs []pub
	for i := range info.Funcs {
		f := &info.Funcs[i]
		off := img.TextOffset + uint32(f.Lo)
		size := uint32(f.Hi - f.Lo)
		pubs = append(pubs, pub{f.Name, off})
		b = buf{}
		b.u32(0) // parent
		b.u32(0) // end, patched
		b.u32(0) // next
		b.u32(size)
		b.u32(0)
		b.u32(size)
		b.u32(0) // no function type
		b.u32(off)
		b.u16(img.TextSection)
		b.u8(0)
		b.str(f.Name)
		kind := uint16(sGProc32)
		if !f.External {
			kind = sLProc32
		}
		proc := sym(kind, b.b)
		b = buf{}
		b.u32(f.FrameSize)
		b.u32(0)
		b.u32(0)
		b.u32(0)
		b.u32(0)
		b.u16(0)
		b.u32(1<<14 | 1<<16) // locals and parameters relative to RSP
		sym(sFrameProc, b.b)
		for _, v := range f.Vars {
			t := types.typ(v.Type)
			if len(v.Locs) == 1 && v.Locs[0].Lo == 0 && v.Locs[0].Hi == 0 && v.Locs[0].Kind == LocMem && cvReg(v.Locs[0].Reg) > 0 {
				l := v.Locs[0]
				b = buf{}
				b.u32(uint32(int32(l.Off)))
				b.u32(t)
				b.u16(uint16(cvReg(l.Reg)))
				b.str(v.Name)
				sym(sRegRel32, b.b)
				continue
			}
			var ranges [][]byte
			for _, l := range v.Locs {
				r := cvReg(l.Reg)
				if r < 0 || l.Kind != LocReg && l.Kind != LocMem {
					continue // constants and indirect slots have no CodeView range
				}
				for lo := l.Lo; lo < l.Hi; lo += 0xffff {
					n := l.Hi - lo
					if n > 0xffff {
						n = 0xffff
					}
					rb := buf{}
					rb.u16(uint16(r))
					if l.Kind == LocMem {
						rb.u16(0)
						rb.u32(uint32(int32(l.Off)))
					} else {
						rb.u16(0)
					}
					rb.u32(img.TextOffset + uint32(lo))
					rb.u16(img.TextSection)
					rb.u16(uint16(n))
					if l.Kind == LocMem {
						ranges = append(ranges, append([]byte{0x45, 0x11}, rb.b...))
					} else {
						ranges = append(ranges, append([]byte{0x41, 0x11}, rb.b...))
					}
				}
			}
			b = buf{}
			b.u32(t)
			flags := uint16(0)
			if v.Param > 0 {
				flags |= 1
			}
			if len(ranges) == 0 {
				flags |= 0x100 // optimized out
			}
			b.u16(flags)
			b.str(v.Name)
			sym(sLocal, b.b)
			for _, r := range ranges {
				sym(binary.LittleEndian.Uint16(r), r[2:])
			}
		}
		end := sym(sEnd, nil)
		binary.LittleEndian.PutUint32(syms.b[proc+8:], uint32(end))

		// DEBUG_S_LINES: blocks of rows by file
		var body buf
		body.u32(off)
		body.u16(img.TextSection)
		body.u16(0)
		body.u32(size)
		rows := f.Lines
		for j := 0; j < len(rows); {
			file := rows[j].File
			k := j
			var entries buf
			n := 0
			for ; k < len(rows) && rows[k].File == file; k++ {
				r := rows[k]
				if r.Line <= 0 || r.Line > 0xffffff || r.Addr < f.Lo || r.Addr >= f.Hi {
					continue
				}
				entries.u32(uint32(r.Addr - f.Lo))
				entries.u32(uint32(r.Line) | 1<<31)
				n++
			}
			if n > 0 && file > 0 && file <= len(chkOff) {
				body.u32(chkOff[file-1])
				body.u32(uint32(n))
				body.u32(uint32(12 + len(entries.b)))
				body.bytes(entries.b)
			}
			j = k
		}
		subsection(&lines, debugSLines, body.b)
	}
	subsection(&lines, debugSChksums, chk.b)
	var mod buf
	mod.bytes(syms.b)
	mod.bytes(lines.b)
	mod.u32(0) // global references
	m.set(modIdx, mod.b)

	// Public symbols, indexed by the publics stream; no globals.
	var symRec buf
	sort.SliceStable(pubs, func(i, j int) bool { return pubs[i].off < pubs[j].off })
	var gsi []gsiRec
	var addrMap buf
	for _, p := range pubs {
		at := len(symRec.b)
		b = buf{}
		b.u32(2) // function
		b.u32(p.off)
		b.u16(img.TextSection)
		b.str(p.name)
		n := 2 + len(b.b)
		pad := (4 - (2+n)%4) % 4
		symRec.u16(uint16(n + pad))
		symRec.u16(sPub32)
		symRec.bytes(b.b)
		symRec.bytes(make([]byte, pad))
		gsi = append(gsi, gsiRec{p.name, uint32(at)})
		addrMap.u32(uint32(at))
	}
	m.set(symIdx, symRec.b)
	m.set(globIdx, gsiHash(nil))
	pubHash := gsiHash(gsi)
	var ps buf
	ps.u32(uint32(len(pubHash)))
	ps.u32(uint32(len(addrMap.b)))
	ps.u32(0)
	ps.u32(0)
	ps.u16(0)
	ps.u16(0)
	ps.u32(0)
	ps.u32(0)
	ps.bytes(pubHash)
	ps.bytes(addrMap.b)
	m.set(pubIdx, ps.b)

	// Types.
	tpi, hash := types.streams(tpiHashIdx)
	m.set(tpiIdx, tpi)
	m.set(tpiHashIdx, hash)
	empty := &tpiBuilder{}
	ipi, _ := empty.streams(invalidIndex)
	m.set(ipiIdx, ipi)
	m.set(namesIdx, names.bytes())
	m.set(sectIdx, img.SectionHeaders)

	// DBI.
	var modi buf
	modi.u32(0)
	contrib := func(b *buf) {
		b.u16(img.TextSection)
		b.u16(0)
		b.u32(img.TextOffset)
		b.u32(uint32(info.CodeSize))
		b.u32(img.TextFlags)
		b.u16(0) // module 0
		b.u16(0)
		b.u32(0)
		b.u32(0)
	}
	contrib(&modi)
	modi.u16(0)
	modi.u16(uint16(modIdx))
	modi.u32(uint32(len(syms.b)))
	modi.u32(0)
	modi.u32(uint32(len(lines.b)))
	modi.u16(uint16(len(files)))
	modi.u16(0)
	modi.u32(0)
	modi.u32(0)
	modi.u32(0)
	modi.str(info.Name)
	modi.str(info.Name)
	modi.align4()
	var secContrib buf
	secContrib.u32(0xeffe0000 + 19970605)
	contrib(&secContrib)
	nsect := len(img.SectionHeaders) / 40
	var secMap buf
	secMap.u16(uint16(nsect + 1))
	secMap.u16(uint16(nsect + 1))
	for i := 0; i < nsect; i++ {
		h := img.SectionHeaders[40*i:]
		ch := binary.LittleEndian.Uint32(h[36:])
		fl := uint16(0x8 | 0x100) // 32-bit address, selector
		if ch&0x40000000 != 0 {
			fl |= 0x1
		}
		if ch&0x80000000 != 0 {
			fl |= 0x2
		}
		if ch&0x20000000 != 0 {
			fl |= 0x4
		}
		secMap.u16(fl)
		secMap.u16(0)
		secMap.u16(0)
		secMap.u16(uint16(i + 1))
		secMap.u16(0xffff)
		secMap.u16(0xffff)
		secMap.u32(0)
		secMap.u32(binary.LittleEndian.Uint32(h[8:]))
	}
	secMap.u16(0x200 | 0x8) // absolute
	secMap.u16(0)
	secMap.u16(0)
	secMap.u16(uint16(nsect + 1))
	secMap.u16(0xffff)
	secMap.u16(0xffff)
	secMap.u32(0)
	secMap.u32(0xffffffff)
	var fileInfo buf
	fileInfo.u16(1)
	fileInfo.u16(uint16(len(files)))
	fileInfo.u16(0)
	fileInfo.u16(uint16(len(files)))
	var fnames buf
	for _, f := range files {
		fileInfo.u32(uint32(len(fnames.b)))
		fnames.str(f)
	}
	fileInfo.bytes(fnames.b)
	fileInfo.align4()
	var dbgHdr buf
	for i := 0; i < 11; i++ {
		if i == 5 {
			dbgHdr.u16(uint16(sectIdx))
		} else {
			dbgHdr.u16(invalidIndex)
		}
	}
	var dbi buf
	dbi.u32(0xffffffff)
	dbi.u32(19990903)
	dbi.u32(img.Age)
	dbi.u16(uint16(globIdx))
	dbi.u16(0x8000 | 14<<8 | 11) // new format, as toolchain 14.11
	dbi.u16(uint16(pubIdx))
	dbi.u16(0)
	dbi.u16(uint16(symIdx))
	dbi.u16(0)
	dbi.u32(uint32(len(modi.b)))
	dbi.u32(uint32(len(secContrib.b)))
	dbi.u32(uint32(len(secMap.b)))
	dbi.u32(uint32(len(fileInfo.b)))
	dbi.u32(0) // type server map
	dbi.u32(0)
	dbi.u32(uint32(len(dbgHdr.b)))
	ec := newStrTab().bytes() // edit-and-continue names: none
	dbi.u32(uint32(len(ec)))
	dbi.u16(0)
	dbi.u16(0x8664)
	dbi.u32(0)
	dbi.bytes(modi.b)
	dbi.bytes(secContrib.b)
	dbi.bytes(secMap.b)
	dbi.bytes(fileInfo.b)
	dbi.bytes(ec)
	dbi.bytes(dbgHdr.b)
	m.set(dbiIdx, dbi.b)

	// PDB info.
	var is buf
	is.u32(20000404)
	is.u32(img.Signature)
	is.u32(img.Age)
	is.bytes(img.GUID[:])
	// named streams: "/names"
	is.u32(uint32(len("/names") + 1))
	is.str("/names")
	is.u32(1) // size
	is.u32(1) // capacity
	is.u32(1) // present: one word
	is.u32(1)
	is.u32(0) // deleted: no words
	is.u32(0) // key: offset of "/names"
	is.u32(uint32(namesIdx))
	is.u32(20140508) // feature: VC140
	m.set(infoIdx, is.b)
	return m.bytes()
}

func subsection(b *buf, kind uint32, body []byte) {
	b.u32(kind)
	b.u32(uint32(len(body)))
	b.bytes(body)
	b.align4()
}

func (b *buf) align4() {
	for len(b.b)%4 != 0 {
		b.u8(0)
	}
}

// winPath names a source file as the PDB records it: absolute, joined to
// the build directory when relative.
func winPath(dir, f string) string {
	if strings.HasPrefix(f, "/") || len(f) > 2 && f[1] == ':' || dir == "" {
		return f
	}
	if strings.Contains(dir, "\\") {
		return dir + "\\" + strings.ReplaceAll(f, "/", "\\")
	}
	return path.Join(dir, f)
}

// hashStringV1 is the PDB's string hash (LLVM's hashStringV1).
func hashStringV1(s string) uint32 {
	var r uint32
	n := len(s)
	i := 0
	for ; i+4 <= n; i += 4 {
		r ^= binary.LittleEndian.Uint32([]byte(s[i : i+4]))
	}
	if n-i >= 2 {
		r ^= uint32(binary.LittleEndian.Uint16([]byte(s[i : i+2])))
		i += 2
	}
	if n-i == 1 {
		r ^= uint32(s[i])
	}
	r |= 0x20202020
	r ^= r >> 11
	return r ^ r>>16
}

// jamCRC is CRC-32 without the final inversion, from 0 (LLVM's JamCRC).
func jamCRC(b []byte) uint32 {
	return ^crc32.Update(0xffffffff, crc32.IEEETable, b)
}

// strTab is a PDB string table (/names).
type strTab struct {
	buf  []byte
	offs map[string]uint32
	list []string
}

func newStrTab() *strTab { return &strTab{buf: []byte{0}, offs: map[string]uint32{"": 0}} }

func (t *strTab) add(s string) uint32 {
	if o, ok := t.offs[s]; ok {
		return o
	}
	o := uint32(len(t.buf))
	t.buf = append(append(t.buf, s...), 0)
	t.offs[s] = o
	t.list = append(t.list, s)
	return o
}

func (t *strTab) bytes() []byte {
	var b buf
	b.u32(0xeffeeffe)
	b.u32(1)
	b.u32(uint32(len(t.buf)))
	b.bytes(t.buf)
	nb := uint32(len(t.list)*2 + 1)
	buckets := make([]uint32, nb)
	for _, s := range t.list {
		i := hashStringV1(s) % nb
		for buckets[i] != 0 {
			i = (i + 1) % nb
		}
		buckets[i] = t.offs[s]
	}
	b.u32(nb)
	for _, x := range buckets {
		b.u32(x)
	}
	b.u32(uint32(len(t.list)))
	return b.b
}

// GSI hash tables (the globals and publics streams).
type gsiRec struct {
	name string
	off  uint32 // in the symbol record stream
}

const gsiBuckets = 4096

func gsiHash(recs []gsiRec) []byte {
	type hr struct {
		gsiRec
		bucket uint32
	}
	hs := make([]hr, len(recs))
	for i, r := range recs {
		hs[i] = hr{r, hashStringV1(r.name) % gsiBuckets}
	}
	sort.SliceStable(hs, func(i, j int) bool {
		if hs[i].bucket != hs[j].bucket {
			return hs[i].bucket < hs[j].bucket
		}
		a, b := hs[i].name, hs[j].name
		if len(a) != len(b) {
			return len(a) < len(b)
		}
		return strings.ToLower(a) < strings.ToLower(b)
	})
	var records, bitmap, buckets buf
	words := make([]uint32, (gsiBuckets+32)/32)
	for i, h := range hs {
		records.u32(h.off + 1)
		records.u32(1)
		if i == 0 || hs[i-1].bucket != h.bucket {
			words[h.bucket/32] |= 1 << (h.bucket % 32)
			buckets.u32(uint32(i * 12))
		}
	}
	for _, w := range words {
		bitmap.u32(w)
	}
	var b buf
	b.u32(0xffffffff)
	b.u32(0xeffe0000 + 19990810)
	b.u32(uint32(len(records.b)))
	b.u32(uint32(len(bitmap.b) + len(buckets.b)))
	b.bytes(records.b)
	b.bytes(bitmap.b)
	b.bytes(buckets.b)
	return b.b
}

// tpiBuilder collects type records.
type tpiBuilder struct {
	recs   [][]byte
	hashes []uint32
	idx    map[*ir.DbgType]uint32
	fwd    map[*ir.DbgType]uint32
	fwds   []*ir.DbgType // in the order referenced
}

func (t *tpiBuilder) add(kind uint16, body []byte, hash uint32, udt bool) uint32 {
	n := 2 + len(body)
	pad := (4 - (2+n)%4) % 4
	var r buf
	r.u16(uint16(n + pad))
	r.u16(kind)
	r.bytes(body)
	for i := pad; i > 0; i-- {
		r.u8(byte(0xf0 + i))
	}
	if !udt {
		hash = jamCRC(r.b)
	}
	t.recs = append(t.recs, r.b)
	t.hashes = append(t.hashes, hash)
	return 0x1000 + uint32(len(t.recs)-1)
}

func numeric(b *buf, x uint64) {
	switch {
	case x < 0x8000:
		b.u16(uint16(x))
	case x <= 0xffffffff:
		b.u16(lfULong)
		b.u32(uint32(x))
	default:
		b.u16(lfUQuad)
		b.u64(x)
	}
}

func (t *tpiBuilder) typ(d *ir.DbgType) uint32 {
	if d == nil {
		return tVoid
	}
	if i, ok := t.idx[d]; ok {
		return i
	}
	var i uint32
	switch d.Kind {
	case ir.DbgSigned, ir.DbgUnsigned:
		base := map[int64]uint32{1: 0x68, 2: 0x72, 4: 0x74, 8: 0x76}[d.Size]
		if base == 0 {
			base = 0x76
		}
		if d.Kind == ir.DbgUnsigned {
			base++
		}
		i = base
	case ir.DbgBool:
		i = tBool08
	case ir.DbgChar:
		i = tChar32
	case ir.DbgFloat:
		i = tReal32
		if d.Size == 8 {
			i = tReal64
		}
	case ir.DbgPointer:
		switch {
		case d.Elem == nil:
			i = t64PVoid
		default:
			var ref uint32
			if d.Elem.Kind == ir.DbgStruct {
				ref = t.fwdRef(d.Elem)
			} else {
				ref = t.typ(d.Elem)
			}
			if ref < 0x1000 && ref&0xff00 == 0 {
				i = 0x600 | ref
				break
			}
			var b buf
			b.u32(ref)
			b.u32(0x0c | 8<<13) // 64-bit pointer
			i = t.add(lfPointer, b.b, 0, false)
		}
	case ir.DbgArray:
		elem := t.typ(d.Elem)
		var b buf
		b.u32(elem)
		b.u32(tUInt8)
		numeric(&b, uint64(d.Size))
		b.str("")
		i = t.add(lfArray, b.b, 0, false)
	default: // structs
		var fl buf
		for _, f := range d.Fields {
			ft := t.typ(f.Type)
			fl.u16(lfMember)
			fl.u16(3) // public
			fl.u32(ft)
			numeric(&fl, uint64(f.Off))
			fl.str(f.Name)
			for p := (4 - len(fl.b)%4) % 4; p > 0; p-- {
				fl.u8(byte(0xf0 + p))
			}
		}
		flIdx := t.add(lfFieldList, fl.b, 0, false)
		var b buf
		b.u16(uint16(len(d.Fields)))
		b.u16(0)
		b.u32(flIdx)
		b.u32(0)
		b.u32(0)
		numeric(&b, uint64(d.Size))
		b.str(d.Name)
		i = t.add(lfStructure, b.b, hashStringV1(d.Name), true)
	}
	t.idx[d] = i
	return i
}

// fwdRef returns a forward reference to a struct, which pointers use so
// that types may refer to themselves.
func (t *tpiBuilder) fwdRef(d *ir.DbgType) uint32 {
	if i, ok := t.fwd[d]; ok {
		return i
	}
	var b buf
	b.u16(0)
	b.u16(0x80) // forward reference
	b.u32(0)
	b.u32(0)
	b.u32(0)
	numeric(&b, 0)
	b.str(d.Name)
	i := t.add(lfStructure, b.b, 0, false)
	t.fwd[d] = i
	t.fwds = append(t.fwds, d)
	return i
}

// streams returns the TPI (or IPI) stream and its hash stream.
func (t *tpiBuilder) streams(hashIdx int) (stream, hash []byte) {
	// define the structs that only pointers refer to
	for i := 0; i < len(t.fwds); i++ {
		t.typ(t.fwds[i])
	}
	const buckets = 0x3ffff
	var recs buf
	var offs buf
	next := 0 // an index entry about every 8 KB of records
	for i, r := range t.recs {
		if len(recs.b) >= next {
			offs.u32(0x1000 + uint32(i))
			offs.u32(uint32(len(recs.b)))
			next = len(recs.b) + 8192
		}
		recs.bytes(r)
	}
	var hv buf
	for _, h := range t.hashes {
		hv.u32(h % buckets)
	}
	var b buf
	b.u32(20040203)
	b.u32(56)
	b.u32(0x1000)
	b.u32(0x1000 + uint32(len(t.recs)))
	b.u32(uint32(len(recs.b)))
	if hashIdx == invalidIndex || len(t.recs) == 0 {
		b.u16(invalidIndex)
	} else {
		b.u16(uint16(hashIdx))
	}
	b.u16(invalidIndex)
	b.u32(4)
	b.u32(buckets)
	b.u32(0)
	b.u32(uint32(len(hv.b)))
	b.u32(uint32(len(hv.b)))
	b.u32(uint32(len(offs.b)))
	b.u32(uint32(len(hv.b) + len(offs.b)))
	b.u32(0)
	b.bytes(recs.b)
	return b.b, append(hv.b, offs.b...)
}

// msf lays out streams in an MSF 7.0 file.
type msf struct{ streams [][]byte }

func (m *msf) add(b []byte) int {
	m.streams = append(m.streams, b)
	return len(m.streams) - 1
}

func (m *msf) set(i int, b []byte) { m.streams[i] = b }

func (m *msf) bytes() []byte {
	next := 3 // blocks 0-2: superblock and the two free block maps
	alloc := func() int {
		for next%msfBlock == 1 || next%msfBlock == 2 {
			next++
		}
		b := next
		next++
		return b
	}
	blocksOf := func(n int) []int {
		var bs []int
		for i := 0; i < n; i += msfBlock {
			bs = append(bs, alloc())
		}
		return bs
	}
	streamBlocks := make([][]int, len(m.streams))
	for i, s := range m.streams {
		streamBlocks[i] = blocksOf(len(s))
	}
	var dir buf
	dir.u32(uint32(len(m.streams)))
	for _, s := range m.streams {
		dir.u32(uint32(len(s)))
	}
	for _, bs := range streamBlocks {
		for _, b := range bs {
			dir.u32(uint32(b))
		}
	}
	dirBlocks := blocksOf(len(dir.b))
	mapBlock := alloc()
	nblocks := next
	out := make([]byte, nblocks*msfBlock)
	put := func(blocks []int, data []byte) {
		for i, b := range blocks {
			end := (i + 1) * msfBlock
			if end > len(data) {
				end = len(data)
			}
			copy(out[b*msfBlock:], data[i*msfBlock:end])
		}
	}
	for i, s := range m.streams {
		put(streamBlocks[i], s)
	}
	put(dirBlocks, dir.b)
	for i, b := range dirBlocks {
		binary.LittleEndian.PutUint32(out[mapBlock*msfBlock+4*i:], uint32(b))
	}
	// free block map 1: a bit per block, set when free; it lives in block
	// 1 of each 4096-block interval
	for i := 0; i*8 < nblocks || i%msfBlock != 0; i++ {
		var x byte
		for j := 0; j < 8; j++ {
			if i*8+j >= nblocks {
				x |= 1 << j
			}
		}
		blk := 1 + (i/msfBlock)*msfBlock
		if blk >= nblocks {
			break
		}
		out[blk*msfBlock+i%msfBlock] = x
	}
	// free block map 2 is unused: all free
	for i := 2; i < nblocks; i += msfBlock {
		for j := 0; j < msfBlock; j++ {
			out[i*msfBlock+j] = 0xff
		}
	}
	copy(out, "Microsoft C/C++ MSF 7.00\r\n\x1aDS\x00\x00\x00")
	le := binary.LittleEndian
	le.PutUint32(out[32:], msfBlock)
	le.PutUint32(out[36:], 1)
	le.PutUint32(out[40:], uint32(nblocks))
	le.PutUint32(out[44:], uint32(len(dir.b)))
	le.PutUint32(out[48:], 0)
	le.PutUint32(out[52:], uint32(mapBlock))
	return out
}
