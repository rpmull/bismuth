package compiler

// Lowering: checked Bismuth → ir.Module.
//
// Value model. Every Bismuth type is either a *scalar* (bool, integers,
// floats, char, plain enums, raw pointers, ranged/distinct of those) held
// in an SSA value, or an *aggregate* (str, structs, payload enums,
// nullables, tuples, arrays, closures) that lives in memory and is handled
// through a pointer. Every local variable gets an Alloca; the optimizer's
// mem2reg/SROA promote them.
//
// Ownership. An expression result is either *owned* (a fresh value the
// consumer must store or drop) or *borrowed* (a pointer to an existing
// place). Owned aggregates live in unregistered temporaries; consuming one
// is a memcpy (a move). Borrowed values are copied (copy glue: refcount
// increments, user clone hooks) when an owned value is needed. Drops run at
// scope exit, on every path, interleaved with defers.

import (
	"fmt"
	"sort"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

type Lower struct {
	c *Checker
	d *Diags
	m *ir.Module

	fnNames map[*FuncInst]string
	fnIR    map[*FuncInst]*ir.Func
	queue   []*FuncInst
	used    map[string]bool

	glue    map[string]*ir.Func
	glueQ   []func()
	strLits map[string]string
	lamFn   map[*Lambda]*ir.Func
	thunks  map[*FuncInst]*ir.Func

	fs     *lfn
	orphan map[*ir.Block]bool

	pendingVariadic []*ir.Value

	Checks bool
	labelN int

	// Debug records variables for debug information (Config.Debug).
	Debug    bool
	posFile  string
	posIdx   int32
	dbgTypes map[Type]*ir.DbgType
}

type lframe struct {
	kind    string // "fn", "scope", "temps", "loop"
	actions []laction
	temps   []ltemp
	stubs   []lstub
	brk     *ir.Block
	cont    *ir.Block
	// statement start (for zero-initializing temps)
	startB   *ir.Block
	startIdx int
}

type laction struct {
	ptr    *ir.Value
	t      Type
	defer_ Stmt
}

type ltemp struct {
	ptr *ir.Value
	t   Type
}

// lstub is an early-exit edge that must run this frame's temp drops before
// continuing to next.
type lstub struct {
	b    *ir.Block
	next *ir.Block
}

type lfn struct {
	f        *ir.Func
	b        *ir.Block
	ctx      *FnCtx
	ret      Type
	sret     *ir.Value
	env      *ir.Value
	frames   []*lframe
	locals   map[*Symbol]*ir.Value // address of storage
	bind     map[*Symbol]*ir.Value // address of a binding's place
	allocaAt int
	inst     *FuncInst
	isMain   bool
	// pos is the source position given to the values emitted next.
	pos ir.Pos
}

func NewLower(c *Checker, d *Diags) *Lower {
	return &Lower{used: map[string]bool{"main": true, "_start": true}, c: c, d: d, m: &ir.Module{}, fnNames: map[*FuncInst]string{}, fnIR: map[*FuncInst]*ir.Func{},
		glue: map[string]*ir.Func{}, strLits: map[string]string{}, lamFn: map[*Lambda]*ir.Func{},
		thunks: map[*FuncInst]*ir.Func{}, Checks: true}
}

// ---------------- drop analysis (shared with the checker) ----------------

func (c *Checker) needsDrop(t Type) bool {
	switch v := t.(type) {
	case *Prim:
		return v.K == KStr
	case *StructT:
		c.resolveStruct(v)
		c.structHooks(v)
		if v.DropHook != nil {
			return true
		}
		for _, f := range v.Fields {
			if c.needsDrop(f.Type) {
				return true
			}
		}
	case *EnumT:
		c.resolveEnum(v)
		for _, vr := range v.Variants {
			for _, f := range vr.Fields {
				if c.needsDrop(f.Type) {
					return true
				}
			}
		}
	case *NullableT:
		return c.needsDrop(v.Elem)
	case *TupleT:
		for _, e := range v.Elems {
			if c.needsDrop(e) {
				return true
			}
		}
	case *ArrayT:
		return c.needsDrop(v.Elem)
	case *RangedT:
		return c.needsDrop(v.Base)
	case *DistinctT:
		return c.needsDrop(v.Base)
	}
	return false
}

func (L *Lower) needsDrop(t Type) bool { return L.c.needsDrop(t) }

// ---------------- layout ----------------

// scalarOf returns the IR scalar type for t, or (Void, false) for aggregates.
func (L *Lower) scalarOf(t Type) (ir.Type, bool) {
	switch v := t.(type) {
	case *Prim:
		switch v.K {
		case KBool:
			return ir.I1, true
		case KI8, KU8:
			return ir.I8, true
		case KI16, KU16:
			return ir.I16, true
		case KI32, KU32, KChar:
			return ir.I32, true
		case KI64, KU64, KUntypedInt:
			return ir.I64, true
		case KF32, KUntypedFloat:
			return ir.F32, true
		case KF64:
			return ir.F64, true
		case KVoid, KNever:
			return ir.Void, true
		case KNull:
			return ir.Ptr, true
		}
		return ir.Void, false // str
	case *RangedT:
		return L.scalarOf(v.Base)
	case *DistinctT:
		return L.scalarOf(v.Base)
	case *PtrT, *CFnT:
		return ir.Ptr, true
	case *EnumT:
		L.c.resolveEnum(v)
		if !v.HasPayload() {
			return ir.I32, true
		}
	case *CNamedT:
		if v.Kind == "enum" || v.Under != nil {
			if v.Under != nil {
				return L.scalarOf(v.Under)
			}
			return ir.I32, true
		}
	case *RangeT:
		return L.scalarOf(v.Elem)
	}
	return ir.Void, false
}

func (L *Lower) isAgg(t Type) bool {
	_, ok := L.scalarOf(t)
	return !ok
}

// sizeOf returns size and alignment.
func (L *Lower) sizeOf(t Type) (int64, int64) {
	if c, ok := t.(*CNamedT); ok {
		return L.cLayout(c)
	}
	if st, ok := t.(*StructT); ok {
		L.c.resolveStruct(st)
		if st.Size < 0 {
			L.structLayoutWithC(st)
		}
		return st.Size, st.AlignV
	}
	s, a, ok := L.c.sizeAlign(t)
	if !ok {
		// aggregates containing C types
		switch v := t.(type) {
		case *NullableT:
			es, ea := L.sizeOf(v.Elem)
			return alignUp(es+1, ea), ea
		case *ArrayT:
			es, ea := L.sizeOf(v.Elem)
			return es * v.N, ea
		case *TupleT:
			var off, maxA int64 = 0, 1
			for _, e := range v.Elems {
				s, a := L.sizeOf(e)
				off = alignUp(off, a) + s
				if a > maxA {
					maxA = a
				}
			}
			return alignUp(off, maxA), maxA
		}
		return 8, 8
	}
	if a == 0 {
		a = 1
	}
	return s, a
}

func (L *Lower) structLayoutWithC(st *StructT) {
	var off, maxA int64 = 0, 1
	for _, f := range st.Fields {
		sz, al := L.sizeOf(f.Type)
		off += int64(f.PadPre)
		if st.Packed {
			al = 1
		}
		if f.Align > 0 {
			al = int64(f.Align)
		}
		off = alignUp(off, al)
		f.Offset = off
		off += sz
		if al > maxA {
			maxA = al
		}
	}
	off += int64(st.TailPad)
	st.Size, st.AlignV = alignUp(off, maxA), maxA
}

var cLayouts = map[*CNamedT][2]int64{}
var cFieldOffs = map[*Field]int64{}

func (L *Lower) cLayout(c *CNamedT) (int64, int64) {
	if l, ok := cLayouts[c]; ok {
		return l[0], l[1]
	}
	if c.Kind == "enum" || c.Under != nil {
		return 4, 4
	}
	if c.Kind == "opaque" {
		L.d.Errorf(Pos{}, "C type %s is opaque; it can only be used through a pointer", c)
		return 8, 8
	}
	var off, maxA, maxS int64 = 0, 1, 0
	for _, f := range c.Fields {
		sz, al := L.sizeOf(f.Type)
		if c.Kind == "union" {
			cFieldOffs[f] = 0
			if sz > maxS {
				maxS = sz
			}
		} else {
			off = alignUp(off, al)
			cFieldOffs[f] = off
			off += sz
		}
		if al > maxA {
			maxA = al
		}
	}
	if c.Kind == "union" {
		off = maxS
	}
	s := alignUp(off, maxA)
	cLayouts[c] = [2]int64{s, maxA}
	return s, maxA
}

func (L *Lower) fieldOffset(owner Type, f *Field) int64 {
	if c, ok := owner.(*CNamedT); ok {
		L.cLayout(c)
		return cFieldOffs[f]
	}
	if st, ok := owner.(*StructT); ok {
		L.sizeOf(st)
	}
	return f.Offset
}

// enum payload layout: tag i32 at 0, payload at payloadBase.
func (L *Lower) enumPayloadBase(e *EnumT) int64 {
	var maxA int64 = 4
	for _, v := range e.Variants {
		for _, f := range v.Fields {
			_, a := L.sizeOf(f.Type)
			if a > maxA {
				maxA = a
			}
		}
	}
	return alignUp(4, maxA)
}

func (L *Lower) variantFieldOffset(v *Variant, idx int) int64 {
	off := L.enumPayloadBase(v.Enum)
	for i, f := range v.Fields {
		s, a := L.sizeOf(f.Type)
		off = alignUp(off, a)
		if i == idx {
			return off
		}
		off += s
	}
	return off
}

func (L *Lower) tupleOffset(t *TupleT, idx int) int64 {
	var off int64
	for i, e := range t.Elems {
		s, a := L.sizeOf(e)
		off = alignUp(off, a)
		if i == idx {
			return off
		}
		off += s
	}
	return off
}

// ---------------- IR building helpers ----------------

func (L *Lower) blk() *ir.Block {
	if L.fs.b == nil {
		// code after a terminator: give it an orphan block (removed later)
		L.fs.b = L.fs.f.NewBlock(ir.BlockPlain)
		L.fs.b.Kind = ir.BlockUnreachable
		L.orphan[L.fs.b] = true
	}
	return L.fs.b
}

var _ = sort.Ints

func (L *Lower) emit(op ir.Op, t ir.Type, args ...*ir.Value) *ir.Value {
	v := L.blk().NewValue(op, t, args...)
	v.Pos = L.fs.pos
	return v
}

func (L *Lower) iconst(t ir.Type, x int64) *ir.Value {
	v := L.emit(ir.OpConst, t)
	v.AuxInt = ir.NormInt(t, x)
	return v
}

func (L *Lower) fconst(t ir.Type, f float64) *ir.Value {
	v := L.emit(ir.OpConst, t)
	if t == ir.F32 {
		f = float64(float32(f))
	}
	v.AuxFloat = f
	return v
}

func (L *Lower) i64(x int64) *ir.Value { return L.iconst(ir.I64, x) }

func (L *Lower) ptrAdd(p *ir.Value, off int64) *ir.Value {
	if off == 0 {
		return p
	}
	return L.emit(ir.OpPtrAdd, ir.Ptr, p, L.i64(off))
}

func (L *Lower) load(t ir.Type, p *ir.Value) *ir.Value { return L.emit(ir.OpLoad, t, p) }
func (L *Lower) store(p, v *ir.Value)                  { L.emit(ir.OpStore, ir.Void, p, v) }

func (L *Lower) memcpy(dst, src *ir.Value, n int64) {
	if n <= 0 || dst == src {
		return
	}
	L.emit(ir.OpMemcpy, ir.Void, dst, src, L.i64(n))
}

func (L *Lower) memzero(dst *ir.Value, n int64) {
	if n <= 0 {
		return
	}
	L.emit(ir.OpMemset, ir.Void, dst, L.iconst(ir.I8, 0), L.i64(n))
}

func (L *Lower) newBlock() *ir.Block {
	b := L.fs.f.NewBlock(ir.BlockPlain)
	return b
}

// jump ends the current block with a goto.
func (L *Lower) jump(to *ir.Block) {
	if L.fs.b == nil {
		return
	}
	b := L.fs.b
	b.Kind = ir.BlockPlain
	b.Pos = L.fs.pos
	b.AddEdge(to)
	L.fs.b = nil
}

func (L *Lower) branch(cond *ir.Value, t, f *ir.Block) {
	if L.fs.b == nil {
		return
	}
	b := L.fs.b
	b.Kind = ir.BlockIf
	b.Pos = L.fs.pos
	b.SetControl(cond)
	b.AddEdge(t)
	b.AddEdge(f)
	L.fs.b = nil
}

func (L *Lower) setBlock(b *ir.Block) { L.fs.b = b }

func (L *Lower) unreachable() {
	if L.fs.b == nil {
		return
	}
	L.fs.b.Kind = ir.BlockUnreachable
	L.fs.b = nil
}

// alloca creates a stack slot in the entry block.
func (L *Lower) alloca(size, align int64) *ir.Value {
	if size <= 0 {
		size = 1
	}
	if align <= 0 {
		align = 1
	}
	f := L.fs.f
	v := f.NewValue(ir.OpAlloca, ir.Ptr)
	v.AuxInt, v.Aux2 = size, align
	v.Pos = L.fs.pos
	f.Entry().InsertAt(L.fs.allocaAt, v)
	L.fs.allocaAt++
	return v
}

// threadedName is the process-wide flag std's threadStart sets before it
// starts a second thread (core.static<int>("rt.threaded")).
const threadedName = "static.rt.threaded"

func (L *Lower) threadedFlag() *ir.Value {
	if L.m.Global(threadedName) == nil {
		L.m.Globals = append(L.m.Globals, &ir.Global{Name: threadedName, Size: 8, Align: 8})
	}
	ga := L.emit(ir.OpGlobalAddr, ir.Ptr)
	ga.Sym = threadedName
	return ga
}

// rcAdd adds d to the reference count at p and returns the old count.
// Until the program starts a second thread nothing else can touch the
// count, so it is a plain add; afterwards it is atomic. A program that
// never starts a thread never writes the flag, and the optimizer folds
// the test away.
func (L *Lower) rcAdd(p *ir.Value, d int64) *ir.Value {
	tmp := L.alloca(8, 8)
	flag := L.load(ir.I64, L.threadedFlag())
	at, pl, join := L.newBlock(), L.newBlock(), L.newBlock()
	L.branch(L.icmp(ir.PredNE, flag, L.i64(0)), at, pl)
	L.setBlock(at)
	L.store(tmp, L.emit(ir.OpAtomicAdd, ir.I64, p, L.i64(d)))
	L.jump(join)
	L.setBlock(pl)
	old := L.load(ir.I64, p)
	L.store(p, L.emit(ir.OpAdd, ir.I64, old, L.i64(d)))
	L.store(tmp, old)
	L.jump(join)
	L.setBlock(join)
	return L.load(ir.I64, tmp)
}

// markThreadedIfExported sets the threaded flag at program start when the
// program exports C-callable functions, which C code may call from
// threads of its own.
func (L *Lower) markThreadedIfExported() {
	main := L.m.Func("main")
	if main == nil || len(main.Blocks) == 0 {
		return
	}
	exported := false
	for _, f := range L.m.Funcs {
		if f != main && f.Linkage == ir.LinkExport {
			exported = true
		}
	}
	if !exported {
		return
	}
	if L.m.Global(threadedName) == nil {
		L.m.Globals = append(L.m.Globals, &ir.Global{Name: threadedName, Size: 8, Align: 8})
	}
	e := main.Entry()
	i := 0
	for i < len(e.Values) && (e.Values[i].Op == ir.OpParam || e.Values[i].Op == ir.OpAlloca) {
		i++
	}
	ga := main.NewValue(ir.OpGlobalAddr, ir.Ptr)
	ga.Sym = threadedName
	one := main.NewValue(ir.OpConst, ir.I64)
	one.AuxInt = 1
	st := main.NewValue(ir.OpStore, ir.Void, ga, one)
	e.InsertAt(i, st)
	e.InsertAt(i, one)
	e.InsertAt(i, ga)
}

func (L *Lower) allocaT(t Type) *ir.Value {
	s, a := L.sizeOf(t)
	return L.alloca(s, a)
}

// ---------------- strings & globals ----------------

func (L *Lower) strData(s string) string {
	if n, ok := L.strLits[s]; ok {
		return n
	}
	n := fmt.Sprintf(".str.%d", len(L.strLits))
	L.strLits[s] = n
	L.m.Globals = append(L.m.Globals, &ir.Global{Name: n, Data: append([]byte(s), 0), Size: int64(len(s) + 1), Align: 1, ReadOnly: true})
	return n
}

// strLit builds a str value {ptr, len, buf=null} in a temp and returns its address.
func (L *Lower) strLit(s string) *ir.Value {
	tmp := L.alloca(24, 8)
	ga := L.emit(ir.OpGlobalAddr, ir.Ptr)
	ga.Sym = L.strData(s)
	L.store(tmp, ga)
	L.store(L.ptrAdd(tmp, 8), L.i64(int64(len(s))))
	L.store(L.ptrAdd(tmp, 16), L.iconst(ir.Ptr, 0))
	return tmp
}

// ---------------- names ----------------

func (L *Lower) unique(base string) string {
	base = sanitize(base)
	if base == "" {
		base = "f"
	}
	n := base
	for i := 2; L.used[n]; i++ {
		n = fmt.Sprintf("%s.%d", base, i)
	}
	L.used[n] = true
	return n
}

func sanitize(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '_', r == '.':
			b.WriteRune(r)
		case r == '<' || r == ',' || r == '(':
			b.WriteByte('_')
		case r == '?':
			b.WriteString("_opt")
		case r == '*':
			b.WriteString("p")
		case r == '!':
			b.WriteString("_or_")
		}
	}
	return b.String()
}

func (L *Lower) fnName(fi *FuncInst) string {
	if n, ok := L.fnNames[fi]; ok {
		return n
	}
	fd := fi.Decl
	var n string
	switch {
	case fd.ExternC:
		n = fd.Name
		if fd.CName != "" {
			n = fd.CName
		}
		L.used[n] = true
	case fd.ExportC:
		n = fd.Name
		L.used[n] = true
	default:
		base := fd.Name
		if fi.Self != nil {
			base = fi.Self.String() + "." + fd.Name
		} else if fd.Mod != nil {
			base = fd.Mod.Name + "." + fd.Name
		}
		if len(fi.TypeArgs) > 0 {
			var ts []string
			for _, t := range fi.TypeArgs {
				ts = append(ts, t.String())
			}
			base += "<" + strings.Join(ts, ",") + ">"
		}
		n = L.unique(base)
	}
	L.fnNames[fi] = n
	L.queue = append(L.queue, fi)
	return n
}

// ---------------- signatures ----------------

type sigShape struct {
	params []ir.Type
	ret    ir.Type
	sret   bool
	env    bool
}

// bisSig: [sret] [env] [self] params...
func (L *Lower) bisSig(self Type, selfMode ParamMode, hasSelf bool, ps []FParam, ret Type, env bool) sigShape {
	var sh sigShape
	if rt, ok := L.scalarOf(ret); ok {
		sh.ret = rt
	} else {
		sh.sret = true
		sh.ret = ir.Void
		sh.params = append(sh.params, ir.Ptr)
	}
	if env {
		sh.env = true
		sh.params = append(sh.params, ir.Ptr)
	}
	add := func(t Type, m ParamMode) {
		if m != PCopy {
			sh.params = append(sh.params, ir.Ptr)
			return
		}
		if st, ok := L.scalarOf(t); ok {
			sh.params = append(sh.params, voidParam(st))
		} else {
			sh.params = append(sh.params, ir.Ptr)
		}
	}
	if hasSelf {
		add(self, selfMode)
	}
	for _, p := range ps {
		add(p.Type, p.Mode)
	}
	return sh
}

// voidParam gives a void parameter (a generic T = void) a dummy i64 word:
// IR values cannot be void, and keeping the slot keeps argument positions
// the same for every instantiation.
func voidParam(t ir.Type) ir.Type {
	if t == ir.Void {
		return ir.I64
	}
	return t
}

func (L *Lower) fiSig(fi *FuncInst) sigShape {
	return L.bisSig(fi.Self, fi.Decl.SelfMode, fi.Decl.HasSelf, fi.PTypes, fi.Ret, false)
}

// cSig computes the SysV C signature for an extern function.
func (L *Lower) cSig(ps []Type, ret Type, variadic bool) *ir.Sig {
	sig := &ir.Sig{CABI: true, Variadic: variadic}
	hasInfo := false
	if rt, ok := L.scalarOf(ret); ok {
		sig.Ret = rt
	} else {
		s, _ := L.sizeOf(ret)
		sig.RetHFA = L.hfaOf(ret)
		if s <= 16 {
			sig.RetStruct, sig.RetSize = true, s
			sig.RetClasses = L.eightClasses(ret)
		} else {
			sig.RetMem, sig.RetSize = true, s
			sig.Params = append(sig.Params, ir.Ptr)
			sig.ArgInfo = append(sig.ArgInfo, ir.ArgInfo{})
		}
		sig.Ret = ir.Void
	}
	for _, p := range ps {
		if st, ok := L.scalarOf(p); ok {
			sig.Params = append(sig.Params, st)
			sig.ArgInfo = append(sig.ArgInfo, ir.ArgInfo{})
			continue
		}
		hasInfo = true
		s, a := L.sizeOf(p)
		sig.Params = append(sig.Params, ir.Ptr)
		if s <= 16 && !L.hasUnalignedOrMixed(p) {
			sig.ArgInfo = append(sig.ArgInfo, ir.ArgInfo{Class: ir.ArgStructRegs, Size: s, Classes: L.eightClasses(p), Align: a, HFA: L.hfaOf(p)})
		} else {
			sig.ArgInfo = append(sig.ArgInfo, ir.ArgInfo{Class: ir.ArgStructMem, Size: s, Align: a, HFA: L.hfaOf(p)})
		}
	}
	if !hasInfo {
		sig.ArgInfo = nil
	}
	return sig
}

func (L *Lower) hasUnalignedOrMixed(t Type) bool {
	if st, ok := t.(*StructT); ok && st.Packed {
		return true
	}
	return false
}

// hfaOf returns the homogeneous floating-point aggregate (AAPCS64) that
// t is, if any: one to four f32 or f64 members of the same type, counted
// through nested structs and arrays. The SysV classes ignore it; the
// AArch64 backend passes such structs in V registers.
func (L *Lower) hfaOf(t Type) ir.HFA {
	var h ir.HFA
	ok := true
	var walk func(t Type, off int64)
	walk = func(t Type, off int64) {
		if !ok {
			return
		}
		if st, isScalar := L.scalarOf(t); isScalar {
			if !st.IsFloat() || h.N == 4 || (h.N > 0 && st != h.Elem) {
				ok = false
				return
			}
			h.Elem = st
			h.Off[h.N] = uint16(off)
			h.N++
			return
		}
		switch v := t.(type) {
		case *StructT:
			for _, f := range v.Fields {
				walk(f.Type, off+L.fieldOffset(v, f))
			}
		case *CNamedT:
			if v.Kind == "union" {
				ok = false // not classified: passed as a plain composite
				return
			}
			for _, f := range v.Fields {
				walk(f.Type, off+L.fieldOffset(v, f))
			}
		case *ArrayT:
			es, _ := L.sizeOf(v.Elem)
			for i := int64(0); i < v.N; i++ {
				walk(v.Elem, off+i*es)
			}
		default:
			ok = false
		}
	}
	walk(t, 0)
	if !ok || h.N == 0 {
		return ir.HFA{}
	}
	return h
}

// eightClasses classifies each eightbyte of a small struct (SysV).
func (L *Lower) eightClasses(t Type) [2]ir.EightClass {
	var cls [2]ir.EightClass
	allFloat := [2]bool{true, true}
	var walk func(t Type, off int64)
	walk = func(t Type, off int64) {
		if st, ok := L.scalarOf(t); ok {
			if !st.IsFloat() {
				allFloat[off/8] = false
			}
			return
		}
		switch v := t.(type) {
		case *StructT:
			for _, f := range v.Fields {
				walk(f.Type, off+L.fieldOffset(v, f))
			}
		case *CNamedT:
			for _, f := range v.Fields {
				walk(f.Type, off+L.fieldOffset(v, f))
			}
		case *ArrayT:
			es, _ := L.sizeOf(v.Elem)
			for i := int64(0); i < v.N; i++ {
				walk(v.Elem, off+i*es)
			}
		default:
			allFloat[off/8] = false
			if s, _ := L.sizeOf(t); off+s > 8 && off < 8 {
				allFloat[1] = false
			}
		}
	}
	walk(t, 0)
	for i := 0; i < 2; i++ {
		if allFloat[i] {
			cls[i] = ir.ClassSSE
		} else {
			cls[i] = ir.ClassInt
		}
	}
	return cls
}

// ---------------- driver ----------------

// LowerModule lowers all reachable functions.
func (L *Lower) LowerModule() *ir.Module {
	L.orphan = map[*ir.Block]bool{}
	var mainFi *FuncInst
	for _, fi := range L.c.instList {
		if fi.Decl.Name == "main" && fi.Decl.Mod == L.c.main && fi.Self == nil {
			mainFi = fi
		}
		if fi.Decl.Mod != nil && !fi.Decl.Mod.IsStd && fi.Checked && !fi.Decl.ExternC {
			L.fnName(fi)
		}
	}
	if mainFi != nil {
		L.genEntry(mainFi)
	}
	L.drainQueues()
	L.markThreadedIfExported()
	L.m.Libs = append(L.m.Libs, "libm.so.6")
	for _, cm := range L.c.CMods {
		L.m.Libs = append(L.m.Libs, cm.Links...)
	}
	return L.m
}

func (L *Lower) drainQueues() {
	for len(L.queue) > 0 || len(L.glueQ) > 0 {
		for len(L.queue) > 0 {
			fi := L.queue[0]
			L.queue = L.queue[1:]
			if _, done := L.fnIR[fi]; done {
				continue
			}
			L.c.drain()
			L.genFunc(fi)
		}
		for len(L.glueQ) > 0 {
			g := L.glueQ[0]
			L.glueQ = L.glueQ[1:]
			g()
		}
	}
}

// std looks up a prelude function by name and instantiates it.
func (L *Lower) std(name string) *FuncInst {
	s := L.c.prelude.lookup(name)
	if s == nil || s.Kind != SFunc {
		L.d.Errorf(Pos{}, "internal: std function %s is missing", name)
		return nil
	}
	fi := L.c.instFn(s.Fn, map[string]Type{}, nil, s.Fn.Pos)
	L.c.drain()
	return fi
}

func (L *Lower) stdType(name string) Type {
	s := L.c.prelude.lookup(name)
	if s == nil || s.Kind != SType {
		L.d.Errorf(Pos{}, "internal: std type %s is missing", name)
		return tVoid
	}
	return L.c.typeFromSym(s, nil, Pos{})
}

func (L *Lower) method(t Type, name string) *FuncInst {
	fi := L.c.findMethodQuiet(t, name)
	if fi == nil {
		L.d.Errorf(Pos{}, "internal: %s has no method %s", t, name)
		return nil
	}
	L.c.drain()
	return fi
}

// libc declares an imported C function.
func (L *Lower) libc(name string, params []ir.Type, ret ir.Type) *ir.Func {
	sig := &ir.Sig{Params: params, Ret: ret, CABI: true}
	f := L.m.Import(name, sig, "")
	if name == "abort" || name == "exit" || name == "_exit" {
		f.NoReturn = true
	}
	return f
}

func (L *Lower) callC(f *ir.Func, args ...*ir.Value) *ir.Value {
	v := L.emit(ir.OpCall, f.Sig.Ret, args...)
	v.Sym = f.Name
	v.Sig = f.Sig
	if f.NoReturn {
		L.unreachable()
	}
	return v
}

// genEntry emits the C-ABI `main` that runs the Bismuth program.
func (L *Lower) genEntry(mainFi *FuncInst) {
	f := L.m.NewFunc("main", []ir.Type{ir.I32, ir.Ptr}, ir.I32)
	f.Linkage = ir.LinkExport
	f.ABI = ir.ABIC
	f.Sig.CABI = true
	L.m.Entry = "main"
	L.fs = &lfn{f: f, b: f.Entry(), locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(f.ParamValues), isMain: true}
	L.pushFrame("fn")
	if init := L.std("rtInit"); init != nil {
		L.callFi(init, nil, []*ir.Value{f.ParamValues[0], f.ParamValues[1]})
	}
	exit := L.std("rtExit")
	ret := mainFi.Ret
	var code *ir.Value
	switch {
	case isVoid(ret):
		L.callFi(mainFi, nil, nil)
		code = L.iconst(ir.I32, 0)
	case isInt(ret):
		r := L.callFi(mainFi, nil, nil)
		code = L.emit(ir.OpTrunc, ir.I32, r)
	default:
		r, _ := isResult(ret)
		tmp := L.allocaT(ret)
		L.callFi(mainFi, tmp, nil)
		tag := L.load(ir.I32, tmp)
		errB, okB, done := L.newBlock(), L.newBlock(), L.newBlock()
		L.branch(L.icmp(ir.PredEQ, tag, L.iconst(ir.I32, 1)), errB, okB)
		// error: print it
		L.setBlock(errB)
		et := resultErr(r)
		ep := L.ptrAdd(tmp, L.variantFieldOffset(r.Variant("Err"), 0))
		if pe := L.std("printMainError"); pe != nil {
			s := L.formatToStr(et, ep)
			L.callFi(pe, nil, []*ir.Value{s})
		}
		if exit != nil {
			L.callFi(exit, nil, nil)
		}
		errRet := L.iconst(ir.I32, 1)
		L.fs.b.Kind = ir.BlockRet
		L.fs.b.SetControl(errRet)
		L.fs.b = nil
		L.setBlock(okB)
		if isInt(resultOk(r)) {
			okv := L.load(ir.I64, L.ptrAdd(tmp, L.variantFieldOffset(r.Variant("Ok"), 0)))
			code = L.emit(ir.OpTrunc, ir.I32, okv)
		} else {
			code = L.iconst(ir.I32, 0)
		}
		L.jump(done)
		L.setBlock(done)
		ph := L.emit(ir.OpPhi, ir.I32, code)
		code = ph
	}
	if exit != nil {
		L.callFi(exit, nil, nil)
	}
	L.fs.b.Kind = ir.BlockRet
	L.fs.b.SetControl(code)
	L.fs.b = nil
	L.popFrame()
	L.finishFunc()
}

// finishFunc removes orphan blocks.
func (L *Lower) finishFunc() {
	f := L.fs.f
	// remove blocks unreachable from entry
	reach := map[*ir.Block]bool{}
	var walk func(b *ir.Block)
	walk = func(b *ir.Block) {
		if reach[b] {
			return
		}
		reach[b] = true
		for _, s := range b.Succs {
			walk(s)
		}
	}
	walk(f.Entry())
	var keep []*ir.Block
	for _, b := range f.Blocks {
		if reach[b] {
			keep = append(keep, b)
			continue
		}
		for _, s := range b.Succs {
			// remove pred link + matching phi args
			for i, p := range s.Preds {
				if p == b {
					s.Preds = append(s.Preds[:i], s.Preds[i+1:]...)
					for _, v := range s.Values {
						if v.Op == ir.OpPhi && i < len(v.Args) {
							v.Args = append(v.Args[:i], v.Args[i+1:]...)
						}
					}
					break
				}
			}
		}
	}
	f.Blocks = keep
	// blocks that never got a terminator (fell off the end of void funcs)
	for _, b := range f.Blocks {
		if b.Kind == ir.BlockPlain && len(b.Succs) == 0 {
			if f.Ret == ir.Void {
				b.Kind = ir.BlockRet
			} else {
				b.Kind = ir.BlockUnreachable
			}
		}
	}
	f.ComputeUses()
	if err := f.Verify(); err != nil {
		L.d.Errorf(Pos{}, "internal compiler error (IR): %v", err)
	}
}

// orphan blocks created for dead code
func (L *Lower) isOrphan(b *ir.Block) bool { return L.orphan[b] }
