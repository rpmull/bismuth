package dbg

import (
	"encoding/binary"
	"path"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Section is a named debug section.
type Section struct {
	Name string // ".debug_info", ...
	Data []byte
}

// DWARF constants (DWARF 4).
const (
	dwTagArrayType    = 0x01
	dwTagFormalParam  = 0x05
	dwTagMember       = 0x0d
	dwTagPointerType  = 0x0f
	dwTagCompileUnit  = 0x11
	dwTagStructType   = 0x13
	dwTagSubrangeType = 0x21
	dwTagBaseType     = 0x24
	dwTagSubprogram   = 0x2e
	dwTagVariable     = 0x34
	dwChildrenNo      = 0
	dwChildrenYes     = 1
	dwAtLocation      = 0x02
	dwAtName          = 0x03
	dwAtByteSize      = 0x0b
	dwAtStmtList      = 0x10
	dwAtLowPC         = 0x11
	dwAtHighPC        = 0x12
	dwAtLanguage      = 0x13
	dwAtCompDir       = 0x1b
	dwAtProducer      = 0x25
	dwAtCount         = 0x37
	dwAtDataMemberLoc = 0x38
	dwAtDeclFile      = 0x3a
	dwAtDeclLine      = 0x3b
	dwAtEncoding      = 0x3e
	dwAtExternal      = 0x3f
	dwAtFrameBase     = 0x40
	dwAtType          = 0x49
	dwAtArtificial    = 0x34
	dwFormAddr        = 0x01
	dwFormData2       = 0x05
	dwFormData8       = 0x07
	dwFormString      = 0x08
	dwFormData1       = 0x0b
	dwFormFlag        = 0x0c
	dwFormUdata       = 0x0f
	dwFormRef4        = 0x13
	dwFormSecOffset   = 0x17
	dwFormExprloc     = 0x18
	dwAteBoolean      = 0x02
	dwAteFloat        = 0x04
	dwAteSigned       = 0x05
	dwAteUnsigned     = 0x08
	dwAteUTF          = 0x10
	dwLangC99         = 0x0c
	dwOpAddr          = 0x03
	dwOpDeref         = 0x06
	dwOpReg0          = 0x50
	dwOpBreg0         = 0x70
	dwOpRegx          = 0x90
	dwOpBregx         = 0x92
	dwOpImplicitValue = 0x9e
	dwLnsCopy         = 1
	dwLnsAdvancePC    = 2
	dwLnsAdvanceLine  = 3
	dwLnsSetFile      = 4
	dwLnsSetColumn    = 5
	dwLneEndSequence  = 1
	dwLneSetAddress   = 2
	lineOpcodeBase    = 13
)

// abbreviation codes
const (
	abCU  = 1 + iota
	abSub // with children; +1 without; +2, +3 without decl_file/line
	_
	_
	_
	abVar // varCode: 12 variants
	_
	_
	_
	_
	_
	_
	_
	_
	_
	_
	_
	abBase
	abPtr
	abPtrVoid
	abStruct
	abStructOpaque
	abMember
	abArray
	abSubrange
)

func abbrevs() []byte {
	var b buf
	def := func(code, tag int, children byte, attrs ...int) {
		b.uleb(uint64(code))
		b.uleb(uint64(tag))
		b.u8(children)
		for i := 0; i < len(attrs); i += 2 {
			b.uleb(uint64(attrs[i]))
			b.uleb(uint64(attrs[i+1]))
		}
		b.u8(0)
		b.u8(0)
	}
	def(abCU, dwTagCompileUnit, dwChildrenYes,
		dwAtProducer, dwFormString, dwAtLanguage, dwFormData2, dwAtName, dwFormString,
		dwAtCompDir, dwFormString, dwAtLowPC, dwFormAddr, dwAtHighPC, dwFormData8, dwAtStmtList, dwFormSecOffset)
	decl := []int{dwAtDeclFile, dwFormUdata, dwAtDeclLine, dwFormUdata}
	for nd := 0; nd < 2; nd++ {
		a := []int{dwAtName, dwFormString}
		if nd == 0 {
			a = append(a, decl...)
		}
		a = append(a, dwAtLowPC, dwFormAddr, dwAtHighPC, dwFormData8, dwAtExternal, dwFormFlag, dwAtArtificial, dwFormFlag,
			dwAtFrameBase, dwFormExprloc)
		def(abSub+2*nd, dwTagSubprogram, dwChildrenYes, a...)
		def(abSub+2*nd+1, dwTagSubprogram, dwChildrenNo, a...)
	}
	for param := 0; param < 2; param++ {
		for lk := 0; lk < 3; lk++ {
			for nd := 0; nd < 2; nd++ {
				a := []int{dwAtName, dwFormString}
				if nd == 0 {
					a = append(a, decl...)
				}
				a = append(a, dwAtType, dwFormRef4)
				switch lk {
				case 1:
					a = append(a, dwAtLocation, dwFormExprloc)
				case 2:
					a = append(a, dwAtLocation, dwFormSecOffset)
				}
				tag := dwTagVariable
				if param == 1 {
					tag = dwTagFormalParam
				}
				def(varCode(param == 1, lk, nd == 1), tag, dwChildrenNo, a...)
			}
		}
	}
	def(abBase, dwTagBaseType, dwChildrenNo, dwAtName, dwFormString, dwAtEncoding, dwFormData1, dwAtByteSize, dwFormUdata)
	def(abPtr, dwTagPointerType, dwChildrenNo, dwAtByteSize, dwFormUdata, dwAtType, dwFormRef4)
	def(abPtrVoid, dwTagPointerType, dwChildrenNo, dwAtByteSize, dwFormUdata)
	def(abStruct, dwTagStructType, dwChildrenYes, dwAtName, dwFormString, dwAtByteSize, dwFormUdata)
	def(abStructOpaque, dwTagStructType, dwChildrenNo, dwAtName, dwFormString, dwAtByteSize, dwFormUdata)
	def(abMember, dwTagMember, dwChildrenNo, dwAtName, dwFormString, dwAtType, dwFormRef4, dwAtDataMemberLoc, dwFormUdata)
	def(abArray, dwTagArrayType, dwChildrenYes, dwAtType, dwFormRef4)
	def(abSubrange, dwTagSubrangeType, dwChildrenNo, dwAtType, dwFormRef4, dwAtCount, dwFormUdata)
	b.u8(0)
	return b.b
}

// varCode is the abbreviation of a variable DIE: a parameter or not; no
// location (0), one expression (1) or a location list (2); without a
// declaration's file and line.
func varCode(param bool, lk int, noDecl bool) int {
	c := abVar + lk*2
	if param {
		c += 6
	}
	if noDecl {
		c++
	}
	return c
}

// dwarfReg maps the backend's register numbers to DWARF's.
func (a Arch) dwarfReg(r int) int {
	if a == ARM64 {
		if r >= 32 {
			return 64 + r - 32 // V0..V31
		}
		return r // X0..X30, SP = 31
	}
	if r >= 16 {
		return 17 + r - 16 // XMM0..15
	}
	return [16]int{0, 2, 1, 3, 7, 6, 4, 5, 8, 9, 10, 11, 12, 13, 14, 15}[r]
}

// expr encodes a location as a DWARF expression.
func (a Arch) expr(l Loc) []byte {
	var b buf
	switch l.Kind {
	case LocReg:
		r := a.dwarfReg(l.Reg)
		if r < 32 {
			b.u8(byte(dwOpReg0 + r))
		} else {
			b.u8(dwOpRegx)
			b.uleb(uint64(r))
		}
	case LocMem, LocDeref:
		r := a.dwarfReg(l.Reg)
		if r < 32 {
			b.u8(byte(dwOpBreg0 + r))
		} else {
			b.u8(dwOpBregx)
			b.uleb(uint64(r))
		}
		b.sleb(l.Off)
		if l.Kind == LocDeref {
			b.u8(dwOpDeref)
		}
	case LocConst:
		// the value's bytes (a float constant is its bits, not a number)
		n := l.Size
		if n <= 0 || n > 8 {
			n = 8
		}
		b.u8(dwOpImplicitValue)
		b.uleb(uint64(n))
		for i := int64(0); i < n; i++ {
			b.u8(byte(l.Const >> (8 * i)))
		}
	}
	return b.b
}

// DWARF returns the DWARF sections for a program whose code starts at
// address base.
func DWARF(info *Info, base uint64) []Section {
	files, dirs := splitFiles(info.Files)
	line := lineProgram(info, base, files, dirs)

	var loc buf
	var d buf
	d.u32(0) // unit_length, patched
	d.u16(4) // version
	d.u32(0) // abbrev offset
	d.u8(8)  // address size
	d.uleb(abCU)
	d.str(info.Producer)
	d.u16(dwLangC99)
	d.str(info.Name)
	d.str(info.CompDir)
	d.u64(base)
	d.u64(info.CodeSize)
	d.u32(0) // stmt_list

	types := &typeTable{}
	fb := info.Arch.frameBase()
	for i := range info.Funcs {
		f := &info.Funcs[i]
		code := abSub
		if len(f.Vars) == 0 {
			code++
		}
		if f.File == 0 {
			code += 2
		}
		d.uleb(uint64(code))
		d.str(f.Name)
		if f.File != 0 {
			d.uleb(uint64(f.File))
			d.uleb(uint64(f.Line))
		}
		d.u64(base + f.Lo)
		d.u64(f.Hi - f.Lo)
		d.flag(f.External)
		d.flag(f.Artificial)
		d.uleb(uint64(len(fb)))
		d.bytes(fb)
		if len(f.Vars) == 0 {
			continue
		}
		for _, v := range f.Vars {
			lk := 2
			switch {
			case len(v.Locs) == 0:
				lk = 0
			case wholeFunc(v.Locs):
				lk = 1
			}
			d.uleb(uint64(varCode(v.Param > 0, lk, v.File == 0)))
			d.str(v.Name)
			if v.File != 0 {
				d.uleb(uint64(v.File))
				d.uleb(uint64(v.Line))
			}
			types.ref(&d, v.Type)
			switch {
			case len(v.Locs) == 0:
			case wholeFunc(v.Locs):
				e := info.Arch.expr(v.Locs[0])
				d.uleb(uint64(len(e)))
				d.bytes(e)
			default:
				d.u32(uint32(len(loc.b)))
				for _, l := range v.Locs {
					// offsets from the unit's base address (its low_pc)
					loc.u64(l.Lo)
					loc.u64(l.Hi)
					e := info.Arch.expr(l)
					loc.u16(uint16(len(e)))
					loc.bytes(e)
				}
				loc.u64(0)
				loc.u64(0)
			}
		}
		d.u8(0) // end of the subprogram's children
	}
	types.emit(&d)
	d.u8(0) // end of the unit's children
	binary.LittleEndian.PutUint32(d.b[0:], uint32(len(d.b)-4))

	var ar buf
	ar.u32(0)
	ar.u16(2)
	ar.u32(0)
	ar.u8(8)
	ar.u8(0)
	ar.u32(0) // pad the header to 16 bytes
	ar.u64(base)
	ar.u64(info.CodeSize)
	ar.u64(0)
	ar.u64(0)
	binary.LittleEndian.PutUint32(ar.b[0:], uint32(len(ar.b)-4))

	secs := []Section{
		{".debug_abbrev", abbrevs()},
		{".debug_info", d.b},
		{".debug_line", line},
		{".debug_aranges", ar.b},
	}
	if len(loc.b) > 0 {
		secs = append(secs, Section{".debug_loc", loc.b})
	}
	return secs
}

// frameBase is the subprogram's DW_AT_frame_base: the frame pointer, which
// every function compiled with debug information keeps.
func (a Arch) frameBase() []byte {
	if a == ARM64 {
		return []byte{dwOpReg0 + 29}
	}
	return []byte{dwOpReg0 + 6}
}

// splitFiles names each file for the line table: absolute names by their
// directory and base name, relative ones (resolved against the unit's
// directory) as they are.
func splitFiles(names []string) (files []fileEntry, dirs []string) {
	dirIdx := map[string]int{}
	for _, n := range names {
		n = strings.ReplaceAll(n, "\\", "/")
		dir, base := 0, n
		if path.IsAbs(n) || len(n) > 2 && n[1] == ':' {
			dname, b := path.Split(n)
			dname = strings.TrimSuffix(dname, "/")
			if dname == "" {
				dname = "/"
			}
			k, ok := dirIdx[dname]
			if !ok {
				dirs = append(dirs, dname)
				k = len(dirs)
				dirIdx[dname] = k
			}
			dir, base = k, b
		}
		files = append(files, fileEntry{base, dir})
	}
	return
}

type fileEntry struct {
	name string
	dir  int
}

// lineProgram builds .debug_line: one sequence over all the code.
func lineProgram(info *Info, base uint64, files []fileEntry, dirs []string) []byte {
	var b buf
	b.u32(0) // unit_length
	b.u16(4) // version
	b.u32(0) // header_length
	hdrStart := len(b.b)
	b.u8(1)                                             // minimum_instruction_length
	b.u8(1)                                             // maximum_operations_per_instruction
	b.u8(1)                                             // default_is_stmt
	b.u8(0xfb)                                          // line_base = -5
	b.u8(14)                                            // line_range
	b.u8(lineOpcodeBase)                                // opcode_base
	b.bytes([]byte{0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1}) // standard_opcode_lengths
	for _, d := range dirs {
		b.str(d)
	}
	b.u8(0)
	for _, f := range files {
		b.str(f.name)
		b.uleb(uint64(f.dir))
		b.uleb(0)
		b.uleb(0)
	}
	b.u8(0)
	binary.LittleEndian.PutUint32(b.b[6:], uint32(len(b.b)-hdrStart))

	b.u8(0)
	b.uleb(9)
	b.u8(dwLneSetAddress)
	b.u64(base)
	addr, file, line, col := uint64(0), 1, 1, 0
	row := func(l Line) {
		if l.Addr > addr {
			b.u8(dwLnsAdvancePC)
			b.uleb(l.Addr - addr)
			addr = l.Addr
		}
		if l.File != file && l.File > 0 {
			b.u8(dwLnsSetFile)
			b.uleb(uint64(l.File))
			file = l.File
		}
		if l.Line != line {
			b.u8(dwLnsAdvanceLine)
			b.sleb(int64(l.Line - line))
			line = l.Line
		}
		if l.Col != col {
			b.u8(dwLnsSetColumn)
			b.uleb(uint64(l.Col))
			col = l.Col
		}
		b.u8(dwLnsCopy)
	}
	for _, rows := range sortedRows(info) {
		row(rows)
	}
	if info.CodeSize > addr {
		b.u8(dwLnsAdvancePC)
		b.uleb(info.CodeSize - addr)
	}
	b.u8(0)
	b.uleb(1)
	b.u8(dwLneEndSequence)
	binary.LittleEndian.PutUint32(b.b[0:], uint32(len(b.b)-4))
	return b.b
}

// sortedRows returns the rows of all functions in address order. Each
// function starts with a row (its declaration's line, or line 0 for code
// without one) so that no code inherits the previous function's line.
func sortedRows(info *Info) []Line {
	var out []Line
	for i := range info.Funcs {
		f := &info.Funcs[i]
		if len(f.Lines) == 0 || f.Lines[0].Addr > f.Lo {
			out = append(out, Line{Addr: f.Lo, File: f.File, Line: f.Line})
		}
		for _, l := range f.Lines {
			if l.Addr < f.Lo || l.Addr >= f.Hi {
				continue
			}
			if n := len(out); n > 0 && out[n-1].Addr == l.Addr {
				out[n-1] = l // nothing between: the later row wins
				continue
			}
			out = append(out, l)
		}
	}
	// functions are laid out in order; keep the table monotonic anyway
	for i := 1; i < len(out); i++ {
		if out[i].Addr < out[i-1].Addr {
			out[i].Addr = out[i-1].Addr
		}
	}
	return out
}

// typeTable emits the type DIEs after the subprograms, patching the
// references to them.
type typeTable struct {
	order []*ir.DbgType
	index map[*ir.DbgType]int
	fix   []typeFix
}

type typeFix struct {
	at int // offset of the ref4 in .debug_info
	t  *ir.DbgType
}

func (tt *typeTable) ref(d *buf, t *ir.DbgType) {
	if t == nil {
		t = unknownType
	}
	if tt.index == nil {
		tt.index = map[*ir.DbgType]int{}
	}
	if _, ok := tt.index[t]; !ok {
		tt.index[t] = -1
		tt.order = append(tt.order, t)
	}
	tt.fix = append(tt.fix, typeFix{len(d.b), t})
	d.u32(0)
}

func (tt *typeTable) emit(d *buf) {
	off := map[*ir.DbgType]int{}
	for i := 0; i < len(tt.order); i++ { // order grows as members refer to more types
		t := tt.order[i]
		off[t] = len(d.b)
		switch t.Kind {
		case ir.DbgPointer:
			if t.Elem == nil {
				d.uleb(abPtrVoid)
				d.uleb(8)
				break
			}
			d.uleb(abPtr)
			d.uleb(8)
			tt.ref(d, t.Elem)
		case ir.DbgStruct:
			if len(t.Fields) == 0 {
				d.uleb(abStructOpaque)
				d.str(t.Name)
				d.uleb(uint64(t.Size))
				break
			}
			d.uleb(abStruct)
			d.str(t.Name)
			d.uleb(uint64(t.Size))
			for _, f := range t.Fields {
				d.uleb(abMember)
				d.str(f.Name)
				tt.ref(d, f.Type)
				d.uleb(uint64(f.Off))
			}
			d.u8(0)
		case ir.DbgArray:
			d.uleb(abArray)
			tt.ref(d, t.Elem)
			d.uleb(abSubrange)
			tt.ref(d, indexType)
			d.uleb(uint64(t.Len))
			d.u8(0)
		default:
			d.uleb(abBase)
			d.str(t.Name)
			enc := map[ir.DbgKind]byte{ir.DbgSigned: dwAteSigned, ir.DbgUnsigned: dwAteUnsigned, ir.DbgBool: dwAteBoolean,
				ir.DbgFloat: dwAteFloat, ir.DbgChar: dwAteUTF}[t.Kind]
			d.u8(enc)
			d.uleb(uint64(t.Size))
		}
	}
	for _, f := range tt.fix {
		binary.LittleEndian.PutUint32(d.b[f.at:], uint32(off[f.t]))
	}
}

var unknownType = &ir.DbgType{Kind: ir.DbgStruct, Name: "?"}

var indexType = &ir.DbgType{Kind: ir.DbgUnsigned, Name: "__index", Size: 8}

// buf is a little-endian byte writer.
type buf struct{ b []byte }

func (b *buf) u8(x byte)      { b.b = append(b.b, x) }
func (b *buf) u16(x uint16)   { b.b = binary.LittleEndian.AppendUint16(b.b, x) }
func (b *buf) u32(x uint32)   { b.b = binary.LittleEndian.AppendUint32(b.b, x) }
func (b *buf) u64(x uint64)   { b.b = binary.LittleEndian.AppendUint64(b.b, x) }
func (b *buf) bytes(x []byte) { b.b = append(b.b, x...) }
func (b *buf) str(s string)   { b.b = append(append(b.b, s...), 0) }
func (b *buf) flag(x bool) {
	if x {
		b.u8(1)
	} else {
		b.u8(0)
	}
}

func (b *buf) uleb(x uint64) {
	for {
		c := byte(x & 0x7f)
		x >>= 7
		if x != 0 {
			c |= 0x80
		}
		b.b = append(b.b, c)
		if x == 0 {
			return
		}
	}
}

func (b *buf) sleb(x int64) {
	for {
		c := byte(x & 0x7f)
		x >>= 7
		if x == 0 && c&0x40 == 0 || x == -1 && c&0x40 != 0 {
			b.b = append(b.b, c)
			return
		}
		b.b = append(b.b, c|0x80)
	}
}
