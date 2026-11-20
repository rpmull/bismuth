package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// Basic alias analysis.
//
// A pointer is decomposed into a base (the value at the root of a PtrAdd
// chain) and an offset (known if every PtrAdd offset is constant).
// Identified objects are Allocas and GlobalAddrs. Two accesses don't alias
// if they are based on different identified objects, if one is based on a
// non-escaping alloca and the other on anything else, or if they are based
// on the same base with known, non-overlapping byte ranges.

// ptrBaseOff follows PtrAdds with constant offsets; ok is false when a
// non-constant offset is found.
func ptrBaseOff(p *ir.Value) (*ir.Value, int64, bool) {
	var off int64
	for {
		switch p.Op {
		case ir.OpPtrAdd:
			if p.Args[1].Op != ir.OpConst {
				return p, off, false
			}
			off += p.Args[1].ConstInt()
			p = p.Args[0]
			continue
		case ir.OpCopy:
			p = p.Args[0]
			continue
		}
		return p, off, true
	}
}

// memBase returns the root object of p (through all PtrAdds) and the
// constant offset if every step is constant.
func memBase(p *ir.Value) (base *ir.Value, off int64, known bool) {
	known = true
	for {
		switch p.Op {
		case ir.OpPtrAdd:
			if p.Args[1].Op == ir.OpConst {
				off += p.Args[1].ConstInt()
			} else {
				known = false
			}
			p = p.Args[0]
			continue
		case ir.OpCopy:
			p = p.Args[0]
			continue
		}
		return p, off, known
	}
}

type memLoc struct {
	base  *ir.Value
	off   int64
	size  int64 // -1 unknown
	known bool  // offset known
	cls   uint8 // type class of a typed load/store (0: untyped / unknown)
}

// Type classes for type-based alias analysis.
const (
	clsNone uint8 = iota
	clsPtr
	clsInt
	clsFloat
)

func typeClass(t ir.Type) uint8 {
	switch {
	case t == ir.Ptr:
		return clsPtr
	case t.IsFloat():
		return clsFloat
	case t.IsInt():
		return clsInt
	}
	return clsNone
}

type aliasInfo struct {
	c       *Ctx
	escaped map[*ir.Value]bool // alloca -> address escapes
	// local: escaping allocas whose address only reaches nocapture
	// parameters of direct calls (see nocapture.go). No pointer that is
	// not derived from such a slot can point into it, and only calls that
	// receive it as an argument can access it.
	local map[*ir.Value]bool
	tbaa  bool // type-based rules apply in this function
}

func newAliasInfo(c *Ctx, f *ir.Func) *aliasInfo {
	ai := &aliasInfo{c: c, escaped: map[*ir.Value]bool{}, local: map[*ir.Value]bool{}}
	ai.tbaa = c != nil && c.TypeBasedAlias && !c.Punning[f.Name]
	u := f.Users()
	for _, v := range f.Entry().Values {
		if v.Op == ir.OpAlloca {
			esc := allocaEscapes(v, u)
			ai.escaped[v] = esc
			if esc && c != nil && c.nocap != nil && c.capturesFree(v, u) {
				ai.local[v] = true
			}
		}
	}
	// a no-alias parameter whose address the function never lets out is,
	// inside the function, as private as a non-escaping alloca: only
	// pointers derived from it reach its memory, and no call receives it
	for i, p := range f.ParamValues {
		if i < len(f.NoAlias) && f.NoAlias[i] && p.Type == ir.Ptr && !allocaEscapes(p, u) {
			ai.local[p] = true
		}
	}
	return ai
}

// allocaEscapes reports whether the address of a (or a derived pointer)
// can be observed other than by direct loads/stores/memory ops.
func allocaEscapes(a *ir.Value, u *ir.UseInfo) bool {
	seen := map[*ir.Value]bool{}
	var walk func(p *ir.Value) bool
	walk = func(p *ir.Value) bool {
		if seen[p] {
			return false
		}
		seen[p] = true
		if len(u.ControlUsers(p)) > 0 {
			return true
		}
		for _, w := range u.ValueUsers(p) {
			switch w.Op {
			case ir.OpPtrAdd, ir.OpCopy:
				if w.Args[0] != p {
					return true
				}
				if walk(w) {
					return true
				}
			case ir.OpLoad, ir.OpAtomicLoad, ir.OpICmp:
			case ir.OpStore, ir.OpAtomicStore, ir.OpAtomicAdd, ir.OpAtomicXchg:
				if w.Args[1] == p {
					return true
				}
			case ir.OpAtomicCAS:
				if w.Args[1] == p || w.Args[2] == p {
					return true
				}
			case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
			default:
				return true
			}
		}
		return false
	}
	return walk(a)
}

func (ai *aliasInfo) loc(p *ir.Value, size int64) memLoc {
	b, off, known := memBase(p)
	return memLoc{base: b, off: off, size: size, known: known}
}

// typedLoc is the location of a plain (non-atomic) load/store of type t.
func (ai *aliasInfo) typedLoc(p *ir.Value, t ir.Type) memLoc {
	l := ai.loc(p, t.Size())
	l.cls = typeClass(t)
	return l
}

func sameBase(a, b *ir.Value) bool {
	if a == b {
		return true
	}
	if a.Op == ir.OpGlobalAddr && b.Op == ir.OpGlobalAddr && a.Sym == b.Sym {
		return true
	}
	return false
}

func identified(v *ir.Value) bool { return v.Op == ir.OpAlloca || v.Op == ir.OpGlobalAddr }

func (ai *aliasInfo) nonEscapingAlloca(v *ir.Value) bool {
	if v.Op != ir.OpAlloca {
		return false
	}
	esc, ok := ai.escaped[v]
	return ok && !esc
}

// privateAlloca reports whether v is an alloca that no pointer outside its
// own derivations can reach: non-escaping, or passed only to nocapture
// parameters.
func (ai *aliasInfo) privateAlloca(v *ir.Value) bool {
	return ai.nonEscapingAlloca(v) || ai.local[v]
}

func (ai *aliasInfo) mayAlias(a, b memLoc) bool {
	if sameBase(a.base, b.base) {
		if a.known && b.known && a.size >= 0 && b.size >= 0 {
			return a.off < b.off+b.size && b.off < a.off+a.size
		}
		return true
	}
	if identified(a.base) && identified(b.base) {
		return false
	}
	if ai.privateAlloca(a.base) || ai.privateAlloca(b.base) {
		return false
	}
	// type-based: with the frontend's guarantee that memory is only read
	// with the type class it was last written with (outside punning
	// functions, and except through Memcpy/Memmove/Memset), typed accesses
	// of different classes through different bases are disjoint. Accesses
	// from the same base were decided above by their offsets.
	if ai.tbaa && a.cls != clsNone && b.cls != clsNone && a.cls != b.cls {
		return false
	}
	return true
}

// mustCover reports whether outer certainly covers all bytes of inner.
func mustCover(outer, inner memLoc) bool {
	return sameBase(outer.base, inner.base) && outer.known && inner.known && outer.size >= 0 && inner.size >= 0 &&
		outer.off <= inner.off && inner.off+inner.size <= outer.off+outer.size
}

func mustEqual(a, b memLoc) bool {
	return sameBase(a.base, b.base) && a.known && b.known && a.off == b.off && a.size == b.size
}

func (ai *aliasInfo) roGlobal(base *ir.Value) bool {
	if base.Op != ir.OpGlobalAddr || ai.c == nil || ai.c.M == nil {
		return false
	}
	g := ai.c.M.Global(base.Sym)
	return g != nil && g.ReadOnly
}

// libc functions that never write caller-visible memory.
var libcNoWrite = map[string]bool{
	"strlen": true, "strcmp": true, "memcmp": true, "puts": true, "printf": true, "write": true,
	"putchar": true, "malloc": true, "calloc": true, "abort": true, "exit": true, "_exit": true,
	"sqrt": true, "sin": true, "cos": true, "tan": true, "exp": true, "log": true, "floor": true,
	"ceil": true, "fabs": true, "round": true, "trunc": true, "pow": true, "fmod": true, "atan2": true,
}

// libc functions without external side effects (besides their result).
var libcNoIO = map[string]bool{
	"strlen": true, "strcmp": true, "memcmp": true,
	"sqrt": true, "sin": true, "cos": true, "tan": true, "exp": true, "log": true, "floor": true,
	"ceil": true, "fabs": true, "round": true, "trunc": true, "pow": true, "fmod": true, "atan2": true,
}

// libc functions that never read caller-visible memory.
var libcNoRead = map[string]bool{
	"putchar": true, "malloc": true, "calloc": true, "abort": true, "exit": true, "_exit": true,
	"sqrt": true, "sin": true, "cos": true, "tan": true, "exp": true, "log": true, "floor": true,
	"ceil": true, "fabs": true, "round": true, "trunc": true, "pow": true, "fmod": true, "atan2": true,
}

func (ai *aliasInfo) callWrites(w *ir.Value) bool {
	if w.Op != ir.OpCall {
		return true
	}
	if a := ai.c.Attrs(w.Sym); a != nil {
		return !a.NoWrite
	}
	if f := ai.c.Func(w.Sym); f != nil && f.Linkage == ir.LinkImport {
		return !libcNoWrite[w.Sym]
	}
	return true
}

func (ai *aliasInfo) callReads(w *ir.Value) bool {
	if w.Op != ir.OpCall {
		return true
	}
	if a := ai.c.Attrs(w.Sym); a != nil {
		return !a.NoRead
	}
	if f := ai.c.Func(w.Sym); f != nil && f.Linkage == ir.LinkImport {
		return !libcNoRead[w.Sym]
	}
	return true
}

// writeLoc returns the location written by a memory-writing value.
func (ai *aliasInfo) writeLoc(w *ir.Value) (memLoc, bool) {
	switch w.Op {
	case ir.OpStore:
		return ai.typedLoc(w.Args[0], w.Args[1].Type), true
	case ir.OpAtomicStore:
		return ai.loc(w.Args[0], w.Args[1].Type.Size()), true
	case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
		n := int64(-1)
		if w.Args[2].Op == ir.OpConst {
			n = w.Args[2].ConstInt()
		}
		return ai.loc(w.Args[0], n), true
	case ir.OpAtomicAdd, ir.OpAtomicXchg:
		return ai.loc(w.Args[0], w.Type.Size()), true
	case ir.OpAtomicCAS:
		return ai.loc(w.Args[0], w.Args[1].Type.Size()), true
	}
	return memLoc{}, false
}

// writes reports whether w may write any byte of l.
func (ai *aliasInfo) writes(w *ir.Value, l memLoc) bool {
	switch w.Op {
	case ir.OpCall, ir.OpCallInd:
		if ai.nonEscapingAlloca(l.base) || ai.roGlobal(l.base) {
			return false
		}
		if ai.local[l.base] && !callArgBasedOn(w, l.base) {
			return false
		}
		return ai.callWrites(w)
	case ir.OpFence:
		return !ai.privateAlloca(l.base)
	}
	if wl, ok := ai.writeLoc(w); ok {
		return ai.mayAlias(wl, l)
	}
	return false
}

// reads reports whether w may read any byte of l.
func (ai *aliasInfo) reads(w *ir.Value, l memLoc) bool {
	switch w.Op {
	case ir.OpLoad:
		return ai.mayAlias(ai.typedLoc(w.Args[0], w.Type), l)
	case ir.OpAtomicLoad:
		return ai.mayAlias(ai.loc(w.Args[0], w.Type.Size()), l)
	case ir.OpMemcpy, ir.OpMemmove:
		n := int64(-1)
		if w.Args[2].Op == ir.OpConst {
			n = w.Args[2].ConstInt()
		}
		return ai.mayAlias(ai.loc(w.Args[1], n), l)
	case ir.OpAtomicAdd, ir.OpAtomicXchg, ir.OpAtomicCAS:
		wl, _ := ai.writeLoc(w)
		return ai.mayAlias(wl, l)
	case ir.OpCall, ir.OpCallInd:
		if ai.nonEscapingAlloca(l.base) {
			return false
		}
		if ai.local[l.base] && !callArgBasedOn(w, l.base) {
			return false
		}
		return ai.callReads(w)
	case ir.OpFence:
		return !ai.privateAlloca(l.base)
	}
	return false
}
