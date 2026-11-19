package ir

import (
	"fmt"
	"sync"
)

// Debug information carried by the IR: source positions on values and
// functions, inlined-at chains, and the variables a debugger can show.
// None of it affects code generation; the backend turns it into DWARF or
// CodeView when asked for debug information (bic -g / --debug).

// Pos is a source position. File indexes the process-wide file table
// (FileIndex, FileName); 0 is no file. Line and Col are 1-based; a zero
// Line means the position is unknown. Inl, when nonzero, is the 1-based
// index in the function's Inlines of the call site this value was inlined
// through.
type Pos struct {
	File, Line, Col, Inl int32
}

// Known reports whether p names a source line.
func (p Pos) Known() bool { return p.Line > 0 }

// FileName is the name of p's file ("" if none).
func (p Pos) FileName() string { return FileName(p.File) }

func (p Pos) String() string {
	if p.File == 0 && p.Line == 0 && p.Col == 0 && p.Inl == 0 {
		return ""
	}
	s := fmt.Sprintf("%s:%d:%d", FileName(p.File), p.Line, p.Col)
	if p.Inl != 0 {
		s += fmt.Sprintf(" inl=%d", p.Inl)
	}
	return s
}

// SameLine reports whether p and q are on the same line of the same file
// in the same inlined instance.
func (p Pos) SameLine(q Pos) bool { return p.File == q.File && p.Line == q.Line && p.Inl == q.Inl }

var files struct {
	sync.RWMutex
	names []string
	index map[string]int32
}

// FileIndex interns a source file name and returns its index (>= 1). The
// table is shared by every module in the process; file names are few.
func FileIndex(name string) int32 {
	files.RLock()
	i, ok := files.index[name]
	files.RUnlock()
	if ok {
		return i
	}
	files.Lock()
	defer files.Unlock()
	if i, ok := files.index[name]; ok {
		return i
	}
	if files.index == nil {
		files.index = map[string]int32{}
		files.names = []string{""}
	}
	i = int32(len(files.names))
	files.names = append(files.names, name)
	files.index[name] = i
	return i
}

// FileName returns the name FileIndex gave index i ("" for 0 or unknown).
func FileName(i int32) string {
	files.RLock()
	defer files.RUnlock()
	if i <= 0 || int(i) >= len(files.names) {
		return ""
	}
	return files.names[i]
}

// InlineSite is one inlining step: the values of Callee's body that were
// copied into this function at the call at Call. Call.Inl links to the
// enclosing site when the call itself was inlined code.
type InlineSite struct {
	Callee string
	Call   Pos
}

// AddInlines records that callee's body is being copied into f at a call
// at pos, and returns a function that maps a position of callee's values
// to the position the copy should carry (callee's own inlined-at chain is
// appended under the new site).
func (f *Func) AddInlines(callee *Func, call Pos) func(Pos) Pos {
	f.Inlines = append(f.Inlines, InlineSite{Callee: callee.Name, Call: call})
	site := int32(len(f.Inlines))
	remap := make([]int32, len(callee.Inlines)+1)
	remap[0] = site
	for j, s := range callee.Inlines {
		c := s.Call
		if c.Inl >= 0 && int(c.Inl) < len(remap) {
			c.Inl = remap[c.Inl]
		} else {
			c.Inl = site
		}
		f.Inlines = append(f.Inlines, InlineSite{Callee: s.Callee, Call: c})
		remap[j+1] = int32(len(f.Inlines))
	}
	return func(p Pos) Pos {
		if p.Inl >= 0 && int(p.Inl) < len(remap) {
			p.Inl = remap[p.Inl]
		} else {
			p.Inl = site
		}
		return p
	}
}

// DbgKind classifies a DbgType.
type DbgKind uint8

const (
	DbgSigned   DbgKind = iota // signed integer
	DbgUnsigned                // unsigned integer
	DbgBool
	DbgFloat
	DbgChar    // a Unicode code point (Bismuth char)
	DbgPointer // Elem is the pointee (nil: untyped)
	DbgStruct  // Fields at their offsets
	DbgArray   // Len elements of Elem
)

// DbgType describes a variable's type for the debugger.
type DbgType struct {
	Kind   DbgKind
	Name   string
	Size   int64
	Elem   *DbgType
	Len    int64
	Fields []DbgField
}

// DbgField is a member of a DbgStruct.
type DbgField struct {
	Name string
	Off  int64
	Type *DbgType
}

// DbgVar is a source variable of a function. Its storage is either the
// stack slot Slot (an Alloca that holds it for the whole function), or a
// sequence of SSA values recorded in Func.DbgVals as the variable is
// assigned (after promotion to registers).
type DbgVar struct {
	Name  string
	Type  *DbgType
	Pos   Pos
	Param int // 1-based parameter number, 0 for a local
	// Slot is the variable's stack slot until it is promoted; Ref is true
	// when the slot holds the variable's address rather than its value
	// (parameters passed by reference, aggregates the caller owns).
	Slot *Value
	Ref  bool
}

// DbgVal says that from V's definition on, variable Var (an index into
// Func.Vars) holds V.
type DbgVal struct {
	Var int32
	V   *Value
}

// VarOfSlot returns the index of the variable whose slot is a, or -1.
func (f *Func) VarOfSlot(a *Value) int {
	if len(f.Vars) == 0 {
		return -1
	}
	for i, v := range f.Vars {
		if v.Slot == a {
			return i
		}
	}
	return -1
}
