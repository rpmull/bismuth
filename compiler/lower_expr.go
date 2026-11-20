package compiler

import (
	"fmt"
	"math"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// lval is a lowered expression result.
type lval struct {
	v     *ir.Value // scalar value, or pointer to the aggregate
	agg   bool
	owned bool // aggregate in an unregistered temp that the consumer owns
}

func finalType(e Expr) Type {
	if t := e.Conv(); t != nil {
		return t
	}
	return e.Ty()
}

// expr lowers e including its contextual conversion.
func (L *Lower) expr(e Expr) lval {
	old := L.setPos(e.P())
	r := L.raw(e)
	defer func() { L.fs.pos = old }()
	to := e.Conv()
	from := e.Ty()
	if to == nil || to == from || from == Type(tUInt) || from == Type(tUFlt) {
		return r
	}
	return L.convert(r, from, to)
}

func (L *Lower) scalar(e Expr) *ir.Value {
	r := L.expr(e)
	if r.agg {
		L.d.Errorf(e.P(), "internal: expected a scalar for %s", finalType(e))
		return L.iconst(ir.I64, 0)
	}
	if r.v == nil {
		return L.iconst(ir.I64, 0)
	}
	return r.v
}

// ownedPtr returns a pointer to an owned copy of aggregate e.
func (L *Lower) ownedPtr(e Expr) *ir.Value {
	r := L.expr(e)
	t := finalType(e)
	return L.ownLval(r, t)
}

func (L *Lower) ownLval(r lval, t Type) *ir.Value {
	if !r.agg {
		// scalar: spill into a temp (rare: scalar -> aggregate contexts)
		st, _ := L.scalarOf(t)
		tmp := L.alloca(st.Size(), st.Size())
		L.store(tmp, r.v)
		return tmp
	}
	if r.owned {
		return r.v
	}
	return L.copyValue(r.v, t)
}

// copyValue makes an owned copy of the aggregate at src.
func (L *Lower) copyValue(src *ir.Value, t Type) *ir.Value {
	tmp := L.allocaT(t)
	L.copyInto(tmp, src, t)
	return tmp
}

func (L *Lower) copyInto(dst, src *ir.Value, t Type) {
	s, _ := L.sizeOf(t)
	// a copy is a value of exactly t, even made from a struct extending t
	defer L.setVtable(dst, t)
	if !L.needsDrop(t) {
		L.memcpy(dst, src, s)
		return
	}
	if st, ok := t.(*StructT); ok && st.CloneHook == nil && hasDropHook(st) {
		L.d.Errorf(curPos, "cannot copy a value of type %s: it defines drop but not clone (pass it by ref/view instead)", st)
	}
	L.callGlue("copy", t, dst, src)
}

// hasDropHook reports whether st or a struct it extends defines drop.
func hasDropHook(st *StructT) bool {
	for x := st; x != nil; x = x.Base {
		if x.DropHook != nil {
			return true
		}
	}
	return false
}

var curPos Pos

func (L *Lower) dropAt(p *ir.Value, t Type) {
	if !L.needsDrop(t) || L.fs.b == nil {
		return
	}
	L.callGlue("drop", t, p)
}

// storeMove evaluates e as owned and moves it into dst.
func (L *Lower) storeMove(dst *ir.Value, e Expr) {
	t := finalType(e)
	if isVoid(t) || isNever(e.Ty()) {
		L.discard(e)
		return
	}
	// move out of a plain local on `return x` / `let y = x` is not done:
	// later uses would see a moved-from value. Values are copied.
	r := L.expr(e)
	L.moveInto(dst, r, t)
}

// storeMoveLocal is storeMove, but moves out of a plain local variable
// whose scope is ending (return x; block tail x), leaving it zeroed so its
// drop is a no-op.
func (L *Lower) storeMoveLocal(dst *ir.Value, e Expr) {
	inner := e
	for {
		if p, ok := inner.(*Paren); ok && p.Conv() == nil {
			inner = p.X
			continue
		}
		break
	}
	if id, ok := inner.(*Ident); ok && id.Sym != nil && id.Sym.Kind == SVar && id.Conv() == nil && e.Conv() == nil {
		s := id.Sym
		t := id.T
		if L.isAgg(t) && L.needsDrop(t) && s.NarrowOf == nil && !s.Binding && !s.Reduce && (!s.IsParam || s.Mode == PCopy) {
			if p, ok := L.fs.locals[s]; ok {
				sz, _ := L.sizeOf(t)
				L.memcpy(dst, p, sz)
				L.memzero(p, sz)
				return
			}
		}
	}
	L.storeMove(dst, e)
}

func (L *Lower) moveInto(dst *ir.Value, r lval, t Type) {
	if !r.agg {
		if r.v != nil {
			L.store(dst, r.v)
		}
		return
	}
	s, _ := L.sizeOf(t)
	if r.owned {
		L.memcpy(dst, r.v, s)
		return
	}
	L.copyInto(dst, r.v, t)
}

// placePtr returns an address holding e's value (borrowed).
func (L *Lower) placePtr(e Expr) *ir.Value {
	r := L.expr(e)
	return L.placeOfLval(r, finalType(e))
}

func (L *Lower) placeOfLval(r lval, t Type) *ir.Value {
	if r.agg {
		if r.owned {
			if r.v.Op != ir.OpAlloca && L.needsDrop(t) {
				// an owned value inside another (the payload of `f()?`):
				// move it to a slot of its own, which the statement's
				// temps frame can zero at its start
				tmp := L.allocaT(t)
				sz, _ := L.sizeOf(t)
				L.memcpy(tmp, r.v, sz)
				r.v = tmp
			}
			L.registerTemp(r.v, t)
		}
		return r.v
	}
	st, _ := L.scalarOf(t)
	tmp := L.alloca(st.Size(), max64(st.Size(), 1))
	if r.v != nil {
		L.store(tmp, r.v)
	}
	return tmp
}

func max64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}

// discard evaluates e and drops an owned result.
func (L *Lower) discard(e Expr) {
	r := L.expr(e)
	t := finalType(e)
	if r.agg && r.owned && L.needsDrop(t) {
		L.dropAt(r.v, t)
	}
}

// argVal lowers an argument for a parameter of the given mode and type.
func (L *Lower) argVal(e Expr, mode ParamMode, t Type) *ir.Value {
	switch mode {
	case PRef:
		return L.addrOf(e)
	case PView:
		return L.placePtr(e)
	}
	if isVoid(t) {
		// a void parameter (T = void, as in Result.or(())) carries no
		// value: evaluate the argument and pass a dummy word
		L.discard(e)
		return L.i64(0)
	}
	if L.isAgg(t) {
		return L.ownedPtr(e)
	}
	return L.scalar(e)
}

// ---------------- places ----------------

// addrOf returns the address of a place expression.
func (L *Lower) addrOf(e Expr) *ir.Value {
	switch v := e.(type) {
	case *Paren:
		return L.addrOf(v.X)
	case *Ident:
		if v.Sym != nil && v.Sym.Kind == SVar {
			return L.symAddr(v.Sym)
		}
	case *SelfExpr:
		return L.symAddr(v.Sym)
	case *Member:
		switch v.Kind {
		case MField, MCField, MRcField, MTupleField:
			var base *ir.Value
			bt := finalType(v.X)
			if v.Builtin == "ptr" {
				base = L.scalar(v.X)
				bt = bt.(*PtrT).Elem
			} else {
				base = L.placePtr(v.X)
			}
			if v.Deref != nil {
				base = L.callFiVals(v.Deref, []*ir.Value{L.recvFromPtr(v.Deref, base)}).v
				bt = v.Deref.Ret.(*PtrT).Elem
			}
			if v.Kind == MTupleField {
				return L.ptrAdd(base, L.tupleOffset(bt.(*TupleT), v.Index))
			}
			return L.ptrAdd(base, L.fieldOffset(bt, v.Field))
		case MCMember:
			if v.CSym.Kind == "var" {
				ga := L.emit(ir.OpGlobalAddr, ir.Ptr)
				ga.Sym = v.CSym.Name
				L.importData(v.CSym.Name, v.CSym.Lib)
				return ga
			}
		}
	case *Index:
		return L.indexAddr(v)
	case *Unary:
		if v.Op == "*" {
			return L.scalar(v.X)
		}
	}
	// not a place: materialize
	return L.placePtr(e)
}

func (L *Lower) importData(name, lib string) {
	if L.m.Global(name) == nil {
		L.m.Globals = append(L.m.Globals, &ir.Global{Name: name, Linkage: ir.LinkImport, Lib: lib})
	}
}

func (L *Lower) symAddr(s *Symbol) *ir.Value {
	if s.NarrowOf != nil {
		return L.symAddr(s.NarrowOf) // the value sits at offset 0 of T?
	}
	if p, ok := L.fs.bind[s]; ok {
		return p
	}
	if p, ok := L.fs.locals[s]; ok {
		return p
	}
	// captured: env holds pointers in capture order
	if L.fs.env != nil && L.fs.ctx != nil {
		for i, c := range sortedSyms(L.fs.ctx.Captures) {
			if c == s {
				p := L.load(ir.Ptr, L.ptrAdd(L.fs.env, int64(8*i)))
				return p
			}
		}
	}
	L.d.Errorf(s.Pos, "internal: no storage for %s", s.Name)
	return L.alloca(8, 8)
}

func (L *Lower) indexAddr(ix *Index) *ir.Value {
	switch ix.Builtin {
	case "ptr":
		p := L.scalar(ix.X)
		i := L.scalar(ix.Idx[0])
		es, _ := L.sizeOf(ix.T)
		return L.emit(ir.OpPtrAdd, ir.Ptr, p, L.emit(ir.OpMul, ir.I64, L.toI64(i, finalType(ix.Idx[0])), L.i64(es)))
	case "array":
		at := finalType(ix.X).(*ArrayT)
		base := L.placePtr(ix.X)
		i := L.toI64(L.scalar(ix.Idx[0]), finalType(ix.Idx[0]))
		if L.Checks {
			L.boundsCheck(i, L.i64(at.N))
		}
		es, _ := L.sizeOf(at.Elem)
		return L.emit(ir.OpPtrAdd, ir.Ptr, base, L.emit(ir.OpMul, ir.I64, i, L.i64(es)))
	}
	fi := ix.Slot
	var recv *ir.Value
	if fi.Decl.SelfMode == PCopy {
		recv = L.ownedPtr(ix.X)
		if !L.isAgg(fi.Self) {
			recv = L.scalar(ix.X)
		}
	} else {
		recv = L.placePtr(ix.X)
	}
	args := []*ir.Value{recv}
	for i, a := range ix.Idx {
		args = append(args, L.argVal(a, fi.PTypes[i].Mode, fi.PTypes[i].Type))
	}
	return L.callFiVals(fi, args).v
}

// boundsCheck emits the canonical check the optimizer recognizes:
// if (u64)i >= (u64)n { panicIndex(i, n) }
func (L *Lower) boundsCheck(i, n *ir.Value) {
	bad, ok := L.newBlock(), L.newBlock()
	L.branch(L.icmp(ir.PredUGE, i, n), bad, ok)
	L.fs.b = nil
	bb := bad
	bb.Likely = 0
	L.setBlock(bad)
	if fi := L.std("panicIndex"); fi != nil {
		L.callFiVals(fi, []*ir.Value{i, n})
	}
	L.unreachable()
	L.setBlock(ok)
}

// recvFromPtr passes a pointer to a value as receiver of fi.
func (L *Lower) recvFromPtr(fi *FuncInst, p *ir.Value) *ir.Value {
	if fi.Decl.SelfMode == PCopy {
		if st, ok := L.scalarOf(fi.Self); ok {
			return L.load(st, p)
		}
		return L.copyValue(p, fi.Self)
	}
	return p
}

// ---------------- raw lowering ----------------

func (L *Lower) raw(e Expr) lval {
	curPos = e.P()
	t := e.Ty()
	switch v := e.(type) {
	case *IntLit:
		return L.numConst(float64(v.Val), int64(v.Val), t, false)
	case *FloatLit:
		return L.numConst(v.Val, int64(v.Val), t, true)
	case *BoolLit:
		if v.Val {
			return lval{v: L.iconst(ir.I1, 1)}
		}
		return lval{v: L.iconst(ir.I1, 0)}
	case *CharLit:
		return lval{v: L.iconst(ir.I32, int64(v.Val))}
	case *NullLit:
		if _, ok := t.(*NullableT); ok {
			tmp := L.allocaT(t)
			s, _ := L.sizeOf(t)
			L.memzero(tmp, s)
			return lval{v: tmp, agg: true, owned: true}
		}
		return lval{v: L.iconst(ir.Ptr, 0)}
	case *StrLit:
		return L.strLitExpr(v)
	case *Paren:
		return L.expr(v.X)
	case *placeExpr:
		if L.isAgg(t) {
			return lval{v: v.ptr, agg: true}
		}
		st, _ := L.scalarOf(t)
		return lval{v: L.load(st, v.ptr)}
	case *Ident:
		return L.identExpr(v)
	case *SelfExpr:
		return L.placeRead(L.symAddr(v.Sym), t)
	case *Member:
		return L.memberExpr(v)
	case *Index:
		return L.placeRead(L.indexAddr(v), t)
	case *Call:
		return L.callExpr(v)
	case *Unary:
		return L.unaryExpr(v)
	case *Binary:
		return L.binaryExpr(v)
	case *Try:
		return L.tryExpr(v)
	case *Unwrap:
		return L.unwrapExpr(v)
	case *Ternary:
		return L.valueOf(t, func(dst *ir.Value) {
			c := L.scalar(v.C)
			a, b, join := L.newBlock(), L.newBlock(), L.newBlock()
			L.branch(c, a, b)
			L.setBlock(a)
			L.storeMove(dst, v.A)
			L.jump(join)
			L.setBlock(b)
			L.storeMove(dst, v.B)
			L.jump(join)
			L.setBlock(join)
		})
	case *Lambda:
		return L.lambdaExpr(v)
	case *StructLit:
		return L.structLitExpr(v)
	case *EnumShort:
		return L.variantConst(v.Variant)
	case *TupleLit:
		if len(v.Elems) == 0 {
			return lval{}
		}
		tup := t.(*TupleT)
		tmp := L.allocaT(tup)
		for i, el := range v.Elems {
			L.storeMove(L.ptrAdd(tmp, L.tupleOffset(tup, i)), el)
		}
		return lval{v: tmp, agg: true, owned: true}
	case *ArrayLit:
		return L.arrayLitExpr(v)
	case *Block:
		return L.valueOf(t, func(dst *ir.Value) { L.blockInto(v, dst) })
	case *IfExpr:
		return L.valueOf(t, func(dst *ir.Value) { L.ifInto(v, dst) })
	case *MatchExpr:
		return L.valueOf(t, func(dst *ir.Value) { L.matchInto(v, dst) })
	case *UnsafeExpr:
		return L.valueOf(t, func(dst *ir.Value) { L.blockInto(v.Body, dst) })
	case *Await:
		return L.awaitExpr(v)
	case *Spawn:
		return L.spawnExpr(v.X.(*Call), t)
	case *RefExpr:
		return L.expr(v.X)
	case *TypeTest:
		return L.typeTestExpr(v)
	case *SizeofExpr:
		return L.numConst(float64(v.Val), v.Val, t, false)
	case *OffsetofExpr:
		return L.numConst(float64(v.Val), v.Val, t, false)
	case *RangeExpr:
		L.d.Errorf(v.Pos, "a range can only be used in for loops, match patterns and slicing")
		return lval{v: L.i64(0)}
	}
	L.d.Errorf(e.P(), "internal: cannot lower %T", e)
	return lval{v: L.i64(0)}
}

// placeExpr wraps an existing address as an expression.
type placeExpr struct {
	EB
	ptr *ir.Value
}

func (L *Lower) placeRead(p *ir.Value, t Type) lval {
	if L.isAgg(t) {
		return lval{v: p, agg: true}
	}
	st, _ := L.scalarOf(t)
	if st == ir.Void {
		return lval{}
	}
	return lval{v: L.load(st, p)}
}

func (L *Lower) numConst(f float64, i int64, t Type, isF bool) lval {
	if t == Type(tUInt) || t == nil {
		t = tI64
	}
	if t == Type(tUFlt) {
		t = tF32
	}
	st, ok := L.scalarOf(t)
	if !ok {
		st = ir.I64
	}
	if st.IsFloat() {
		if !isF {
			f = float64(i)
		}
		return lval{v: L.fconst(st, f)}
	}
	if isF {
		i = int64(f)
	}
	return lval{v: L.iconst(st, i)}
}

func (L *Lower) constVal(cv *ConstVal, t Type) lval {
	switch cv.Kind {
	case CAgg:
		return L.expr(cv.X)
	case CInt, CChar:
		if isFloat(t) {
			return L.numConst(cv.asFloat(), 0, t, true)
		}
		return L.numConst(0, cv.I, t, false)
	case CFloat:
		return L.numConst(cv.F, 0, t, true)
	case CBool:
		if cv.B {
			return lval{v: L.iconst(ir.I1, 1)}
		}
		return lval{v: L.iconst(ir.I1, 0)}
	case CStr:
		return lval{v: L.strLit(cv.S), agg: true, owned: true}
	}
	return lval{v: L.i64(0)}
}

func (L *Lower) identExpr(v *Ident) lval {
	s := v.Sym
	switch s.Kind {
	case SVar:
		return L.placeRead(L.symAddr(s), v.T)
	case SConst:
		return L.constVal(s.Const, v.T)
	case SFunc:
		return L.fnValue(v.Inst)
	}
	L.d.Errorf(v.Pos, "%s is not a value", v.Name)
	return lval{v: L.i64(0)}
}

// valueOf runs gen with a destination slot and returns it as an owned value.
func (L *Lower) valueOf(t Type, gen func(dst *ir.Value)) lval {
	if isVoid(t) || isNever(t) {
		gen(nil)
		return lval{}
	}
	dst := L.allocaT(t)
	gen(dst)
	if L.isAgg(t) {
		return lval{v: dst, agg: true, owned: true}
	}
	st, _ := L.scalarOf(t)
	if L.fs.b == nil {
		return lval{v: nil}
	}
	return lval{v: L.load(st, dst)}
}

// ---------------- conversions ----------------

func (L *Lower) convert(r lval, from, to Type) lval {
	if isNever(from) {
		if L.isAgg(to) {
			return lval{v: L.allocaT(to), agg: true, owned: true}
		}
		st, _ := L.scalarOf(to)
		if st == ir.Void {
			return lval{}
		}
		return lval{v: L.zeroScalar(st)}
	}
	if rt, ok := from.(*RangedT); ok && rt.Base == to {
		return r
	}
	if fs, ok := from.(*StructT); ok && r.agg {
		if ts, ok := to.(*StructT); ok && fs != ts && fs.Extends(ts) {
			// a struct as its base, by address: the base is its prefix. An
			// owned value stays owned (and dropped) as what it is, so a
			// copy taken from it is a base value with the base's vtable.
			p := r.v
			if r.owned {
				p = L.placeOfLval(r, fs)
			}
			return lval{v: p, agg: true}
		}
	}
	if n, ok := to.(*NullableT); ok {
		if from == to {
			// already a T?: the Ok payload of a T? ! E, where wrapping it
			// again would turn null into a present zero value
			return r
		}
		tmp := L.allocaT(to)
		if from == Type(tNull) {
			s, _ := L.sizeOf(to)
			L.memzero(tmp, s)
			return lval{v: tmp, agg: true, owned: true}
		}
		inner := L.convert(r, from, n.Elem)
		L.moveInto(tmp, inner, n.Elem)
		L.nullMarkSome(tmp, to)
		// zero the padding-free has byte region beyond is fine
		return lval{v: tmp, agg: true, owned: true}
	}
	if res, ok := isResult(to); ok {
		tmp := L.allocaT(to)
		okV, errV := res.Variant("Ok"), res.Variant("Err")
		switch {
		case L.c.assignable(from, resultOk(res)):
			L.store(tmp, L.iconst(ir.I32, 0))
			if !isVoid(resultOk(res)) {
				inner := L.convert(r, from, resultOk(res))
				L.moveInto(L.ptrAdd(tmp, L.variantFieldOffset(okV, 0)), inner, resultOk(res))
			}
		case from == resultErr(res):
			L.store(tmp, L.iconst(ir.I32, 1))
			L.moveInto(L.ptrAdd(tmp, L.variantFieldOffset(errV, 0)), r, from)
		default:
			vr := L.c.fromVariant(resultErr(res), from)
			L.store(tmp, L.iconst(ir.I32, 1))
			ep := L.ptrAdd(tmp, L.variantFieldOffset(errV, 0))
			L.wrapVariant(ep, vr, r, from)
		}
		return lval{v: tmp, agg: true, owned: true}
	}
	if isNumeric(from) && isNumeric(to) && !r.agg {
		return lval{v: L.numCast(r.v, from, to)}
	}
	return r
}

// wrapVariant writes enum value vr(inner) at p.
func (L *Lower) wrapVariant(p *ir.Value, vr *Variant, inner lval, innerT Type) {
	if vr == nil {
		return
	}
	if !vr.Enum.HasPayload() {
		L.store(p, L.iconst(ir.I32, int64(vr.Index)))
		return
	}
	L.store(p, L.iconst(ir.I32, int64(vr.Index)))
	L.moveInto(L.ptrAdd(p, L.variantFieldOffset(vr, 0)), inner, innerT)
}

// numCast converts scalar v between numeric types (no range checks).
func (L *Lower) numCast(v *ir.Value, from, to Type) *ir.Value {
	ft, _ := L.scalarOf(from)
	tt2, _ := L.scalarOf(to)
	if ft == tt2 {
		return v
	}
	switch {
	case ft.IsFloat() && tt2.IsFloat():
		if tt2 == ir.F64 {
			return L.emit(ir.OpFPExt, tt2, v)
		}
		return L.emit(ir.OpFPTrunc, tt2, v)
	case ft.IsFloat():
		if isSigned(to) {
			return L.emit(ir.OpFPToSI, tt2, v)
		}
		return L.emit(ir.OpFPToUI, tt2, v)
	case tt2.IsFloat():
		if isSigned(from) {
			return L.emit(ir.OpSIToFP, tt2, v)
		}
		return L.emit(ir.OpUIToFP, tt2, v)
	}
	if tt2.Size() < ft.Size() || ft == ir.I1 && tt2 == ir.I1 {
		return L.emit(ir.OpTrunc, tt2, v)
	}
	if tt2.Size() == ft.Size() && ft != ir.I1 {
		return v
	}
	if isSigned(from) {
		return L.emit(ir.OpSExt, tt2, v)
	}
	return L.emit(ir.OpZExt, tt2, v)
}

// ---------------- strings ----------------

func (L *Lower) strbufType() Type { return L.stdType("StrBuf") }

func (L *Lower) strLitExpr(v *StrLit) lval {
	allLit := true
	lit := ""
	for _, p := range v.Parts {
		if p.X != nil {
			allLit = false
			break
		}
		lit += p.Lit
	}
	if allLit {
		return lval{v: L.strLit(lit), agg: true, owned: true}
	}
	sbT := L.strbufType()
	sb := L.allocaT(sbT)
	s, _ := L.sizeOf(sbT)
	L.memzero(sb, s)
	write := L.method(sbT, "write")
	for _, p := range v.Parts {
		if p.X == nil {
			if p.Lit != "" {
				L.callFiVals(write, []*ir.Value{sb, L.strLit(p.Lit)})
			}
			continue
		}
		t := finalType(p.X)
		if t == Type(tUInt) {
			t = tI64
		}
		val := L.placePtr(p.X)
		L.fmtInto(sb, t, val, L.strLit(p.Spec), false)
	}
	take := L.method(sbT, "take")
	return L.callFiVals(take, []*ir.Value{sb})
}

// formatToStr formats the value at p into a new owned str.
func (L *Lower) formatToStr(t Type, p *ir.Value) *ir.Value {
	sbT := L.strbufType()
	sb := L.allocaT(sbT)
	s, _ := L.sizeOf(sbT)
	L.memzero(sb, s)
	L.fmtInto(sb, t, p, L.strLit(""), false)
	return L.callFiVals(L.method(sbT, "take"), []*ir.Value{sb}).v
}

// fmtInto formats the value at p (type t) into the StrBuf at sb.
func (L *Lower) fmtInto(sb *ir.Value, t Type, p *ir.Value, spec *ir.Value, quoted bool) {
	q := L.iconst(ir.I1, 0)
	if quoted {
		q = L.iconst(ir.I1, 1)
	}
	switch v := numBase(t).(type) {
	case *Prim:
		switch v.K {
		case KStr:
			L.callFiVals(L.std("fmtStr"), []*ir.Value{sb, p, spec, q})
			return
		case KBool:
			L.callFiVals(L.std("fmtBool"), []*ir.Value{sb, L.load(ir.I1, p), spec})
			return
		case KChar:
			L.callFiVals(L.std("fmtChar"), []*ir.Value{sb, L.load(ir.I32, p), spec, q})
			return
		case KF32:
			x := L.emit(ir.OpFPExt, ir.F64, L.load(ir.F32, p))
			L.callFiVals(L.std("fmtFloat"), []*ir.Value{sb, x, spec, L.iconst(ir.I1, 1)})
			return
		case KF64:
			L.callFiVals(L.std("fmtFloat"), []*ir.Value{sb, L.load(ir.F64, p), spec, L.iconst(ir.I1, 0)})
			return
		case KI8, KI16, KI32, KI64:
			st, _ := L.scalarOf(v)
			x := L.toI64(L.load(st, p), v)
			L.callFiVals(L.std("fmtInt"), []*ir.Value{sb, x, spec})
			return
		case KU8, KU16, KU32, KU64:
			st, _ := L.scalarOf(v)
			x := L.toI64(L.load(st, p), v)
			L.callFiVals(L.std("fmtUint"), []*ir.Value{sb, x, spec, L.i64(int64(intBits(v.K)))})
			return
		case KVoid:
			return
		}
	case *PtrT, *CFnT:
		L.callFiVals(L.std("fmtPtr"), []*ir.Value{sb, L.load(ir.Ptr, p)})
		return
	case *FuncT:
		L.callFiVals(L.method(L.strbufType(), "write"), []*ir.Value{sb, L.strLit("<fn>")})
		return
	case *CNamedT:
		if v.Kind == "enum" || v.Under != nil {
			L.callFiVals(L.std("fmtInt"), []*ir.Value{sb, L.emit(ir.OpSExt, ir.I64, L.load(ir.I32, p)), spec})
			return
		}
		L.callFiVals(L.method(L.strbufType(), "write"), []*ir.Value{sb, L.strLit("<" + v.Name + ">")})
		return
	}
	L.callGlue("fmt", t, sb, p, spec)
}

// ---------------- members ----------------

func (L *Lower) memberExpr(m *Member) lval {
	t := m.T
	switch m.Kind {
	case MModule:
		s := m.Sym
		switch s.Kind {
		case SConst:
			return L.constVal(s.Const, t)
		case SFunc:
			return L.fnValue(m.Method)
		}
	case MCMember:
		cs := m.CSym
		if cs.HasConst && cs.Kind == "const" {
			return L.constVal(cs.Const, t)
		}
		if cs.Kind == "var" {
			return L.placeRead(L.addrOf(m), t)
		}
		if cs.Kind == "macro" && cs.Bytes != nil {
			// value computed by the C compiler at import time
			name := ".cmacro." + m.Name
			if L.m.Global(name) == nil {
				L.m.Globals = append(L.m.Globals, &ir.Global{Name: name, Data: cs.Bytes, Size: int64(len(cs.Bytes)), Align: 8, ReadOnly: true})
			}
			ga := L.emit(ir.OpGlobalAddr, ir.Ptr)
			ga.Sym = name
			return L.placeRead(ga, t)
		}
		L.d.Errorf(m.Pos, "C macro %s could not be evaluated", m.Name)
		return lval{v: L.i64(0)}
	case MVariant:
		return L.variantConst(m.Variant)
	case MStatic:
		if cv, ok := L.c.builtinTypeConst(m); ok {
			return L.constVal(cv, t)
		}
		st, _ := L.scalarOf(t)
		switch m.Builtin {
		case "inf":
			return lval{v: L.fconst(st, math.Inf(1))}
		case "nan":
			return lval{v: L.fconst(st, math.NaN())}
		case "epsilon":
			if st == ir.F32 {
				return lval{v: L.fconst(st, float64(math.SmallestNonzeroFloat32*0+1.1920929e-07))}
			}
			return lval{v: L.fconst(st, 2.220446049250313e-16)}
		}
	case MBuiltin:
		if m.Safe {
			return L.safeMember(m)
		}
		if m.Builtin == "len" {
			return lval{v: L.i64(m.X.Ty().(*ArrayT).N)}
		}
	case MProp:
		// x?.len on a nullable x: the method runs only when x has a
		// value, exactly as x?.len() does, and the result is nullable.
		if m.Safe {
			return L.safeMember(m)
		}
		var via []*FuncInst
		if m.Deref != nil {
			via = []*FuncInst{m.Deref}
		}
		return L.methodCallV(m.Method, m.X, nil, via, m.VSlot, m.VRecv)
	}
	if m.Safe {
		return L.safeMember(m)
	}
	return L.placeRead(L.addrOf(m), t)
}

func (L *Lower) safeMember(m *Member) lval {
	xt := finalType(m.X)
	n := xt.(*NullableT)
	o := L.placePtr(m.X)
	rt := m.T
	inner := &placeExpr{EB: EB{T: n.Elem}, ptr: o}
	clone := *m
	clone.Safe = false
	clone.X = inner
	clone.T = nil
	return L.valueOf(rt, func(dst *ir.Value) {
		has := L.nullHas(o, xt)
		yes, no, join := L.newBlock(), L.newBlock(), L.newBlock()
		L.branch(has, yes, no)
		L.setBlock(yes)
		var val lval
		var vt Type
		switch m.Kind {
		case MProp:
			var via []*FuncInst
			if m.Deref != nil {
				via = []*FuncInst{m.Deref}
			}
			val = L.methodCallV(m.Method, inner, nil, via, m.VSlot, m.VRecv)
			vt = m.Method.Ret
		case MBuiltin:
			val = lval{v: L.i64(n.Elem.(*ArrayT).N)}
			vt = tI64
		default:
			ft, _ := L.memberFieldType(m, n.Elem)
			vt = ft
			clone.T = ft
			val = L.placeRead(L.addrOf(&clone), ft)
		}
		if dst != nil {
			if vt == rt {
				L.moveInto(dst, val, rt)
			} else {
				L.moveInto(dst, L.convert(L.ownedLval(val, vt), vt, rt), rt)
			}
		}
		L.jump(join)
		L.setBlock(no)
		if dst != nil {
			s, _ := L.sizeOf(rt)
			L.memzero(dst, s)
		}
		L.jump(join)
		L.setBlock(join)
	})
}

func (L *Lower) ownedLval(r lval, t Type) lval {
	if r.agg && !r.owned {
		return lval{v: L.copyValue(r.v, t), agg: true, owned: true}
	}
	return r
}

func (L *Lower) memberFieldType(m *Member, base Type) (Type, bool) {
	switch m.Kind {
	case MField, MCField, MRcField:
		return m.Field.Type, true
	case MTupleField:
		return base.(*TupleT).Elems[m.Index], true
	}
	return m.T, false
}

func (L *Lower) variantConst(vr *Variant) lval {
	e := vr.Enum
	if !e.HasPayload() {
		return lval{v: L.iconst(ir.I32, int64(vr.Index))}
	}
	tmp := L.allocaT(e)
	s, _ := L.sizeOf(e)
	L.memzero(tmp, s)
	L.store(tmp, L.iconst(ir.I32, int64(vr.Index)))
	return lval{v: tmp, agg: true, owned: true}
}

// ---------------- operators ----------------

func (L *Lower) unaryExpr(u *Unary) lval {
	switch u.Op {
	case "-":
		if u.Method != nil {
			return L.callMethodExprs(u.Method, u.X, nil)
		}
		x := L.scalar(u.X)
		if x.Type.IsFloat() {
			return lval{v: L.emit(ir.OpFNeg, x.Type, x)}
		}
		return lval{v: L.emit(ir.OpNeg, x.Type, x)}
	case "!":
		return lval{v: L.emit(ir.OpNot, ir.I1, L.scalar(u.X))}
	case "~":
		x := L.scalar(u.X)
		return lval{v: L.emit(ir.OpNot, x.Type, x)}
	case "*":
		return L.placeRead(L.scalar(u.X), u.T)
	case "&":
		return lval{v: L.addrOf(u.X)}
	}
	return lval{v: L.i64(0)}
}

func (L *Lower) arith(op string, t Type, a, b *ir.Value, p Pos) *ir.Value {
	st := a.Type
	if st.IsFloat() {
		switch op {
		case "+":
			return L.emit(ir.OpFAdd, st, a, b)
		case "-":
			return L.emit(ir.OpFSub, st, a, b)
		case "*":
			return L.emit(ir.OpFMul, st, a, b)
		case "/":
			return L.emit(ir.OpFDiv, st, a, b)
		case "%":
			name := "fmod"
			if st == ir.F32 {
				name = "fmodf"
			}
			f := L.m.Import(name, &ir.Sig{Params: []ir.Type{st, st}, Ret: st, CABI: true}, "libm.so.6")
			L.needLib("libm.so.6")
			return L.callC(f, a, b)
		}
	}
	signed := isSigned(t)
	switch op {
	case "+":
		return L.emit(ir.OpAdd, st, a, b)
	case "-":
		return L.emit(ir.OpSub, st, a, b)
	case "*":
		return L.emit(ir.OpMul, st, a, b)
	case "/", "%":
		if L.Checks {
			L.divCheck(b)
		}
		var op2 ir.Op
		switch {
		case op == "/" && signed:
			op2 = ir.OpSDiv
		case op == "/":
			op2 = ir.OpUDiv
		case signed:
			op2 = ir.OpSRem
		default:
			op2 = ir.OpURem
		}
		if signed && L.Checks {
			// x / -1 with x == MIN overflows (traps on x86): define it as wrapping
			return L.safeSignedDiv(op2, a, b)
		}
		return L.emit(op2, st, a, b)
	case "&":
		return L.emit(ir.OpAnd, st, a, b)
	case "|":
		return L.emit(ir.OpOr, st, a, b)
	case "^":
		return L.emit(ir.OpXor, st, a, b)
	case "<<":
		return L.emit(ir.OpShl, st, a, L.shiftCount(b, st))
	case ">>":
		if signed {
			return L.emit(ir.OpAShr, st, a, L.shiftCount(b, st))
		}
		return L.emit(ir.OpLShr, st, a, L.shiftCount(b, st))
	}
	L.d.Errorf(p, "internal: operator %s", op)
	return a
}

func (L *Lower) shiftCount(b *ir.Value, st ir.Type) *ir.Value {
	if b.Type == st {
		return b
	}
	if b.Type.Size() > st.Size() {
		return L.emit(ir.OpTrunc, st, b)
	}
	return L.emit(ir.OpZExt, st, b)
}

func (L *Lower) safeSignedDiv(op ir.Op, a, b *ir.Value) *ir.Value {
	st := a.Type
	isNeg1 := L.icmp(ir.PredEQ, b, L.iconst(st, -1))
	// a / -1 == -a ; a % -1 == 0 (wrapping)
	one := L.iconst(st, 1)
	safeB := L.emit(ir.OpSelect, st, isNeg1, one, b)
	q := L.emit(op, st, a, safeB)
	var alt *ir.Value
	if op == ir.OpSDiv {
		alt = L.emit(ir.OpNeg, st, a)
	} else {
		alt = L.iconst(st, 0)
	}
	return L.emit(ir.OpSelect, st, isNeg1, alt, q)
}

func (L *Lower) divCheck(b *ir.Value) {
	bad, ok := L.newBlock(), L.newBlock()
	L.branch(L.icmp(ir.PredEQ, b, L.iconst(b.Type, 0)), bad, ok)
	L.setBlock(bad)
	L.panicMsg("division by zero")
	L.setBlock(ok)
}

func (L *Lower) panicMsg(msg string) {
	if fi := L.std("panicAt"); fi != nil {
		L.callFiVals(fi, []*ir.Value{L.strLit(curPos.String()), L.strLit(msg)})
	}
	L.unreachable()
}

func (L *Lower) needLib(lib string) {
	for _, l := range L.m.Libs {
		if l == lib {
			return
		}
	}
	L.m.Libs = append(L.m.Libs, lib)
}

func predFor(op string, t Type, isF bool) ir.Pred {
	if isF {
		switch op {
		case "==":
			return ir.PredFEQ
		case "!=":
			return ir.PredFNE
		case "<":
			return ir.PredFLT
		case "<=":
			return ir.PredFLE
		case ">":
			return ir.PredFGT
		case ">=":
			return ir.PredFGE
		}
	}
	signed := isSigned(t)
	switch op {
	case "==":
		return ir.PredEQ
	case "!=":
		return ir.PredNE
	case "<":
		if signed {
			return ir.PredSLT
		}
		return ir.PredULT
	case "<=":
		if signed {
			return ir.PredSLE
		}
		return ir.PredULE
	case ">":
		if signed {
			return ir.PredSGT
		}
		return ir.PredUGT
	case ">=":
		if signed {
			return ir.PredSGE
		}
		return ir.PredUGE
	}
	return ir.PredEQ
}

func (L *Lower) cmpScalars(op string, t Type, a, b *ir.Value) *ir.Value {
	if a.Type.IsFloat() {
		return L.fcmp(predFor(op, t, true), a, b)
	}
	return L.icmp(predFor(op, t, false), a, b)
}

func (L *Lower) binaryExpr(b *Binary) lval {
	lt := finalType(b.L)
	switch b.Special {
	case "null":
		other := b.L
		if _, ok := b.L.(*NullLit); ok {
			other = b.R
		}
		ot := finalType(other)
		if _, isP := ot.(*PtrT); isP {
			p := L.scalar(other)
			return lval{v: L.icmp(predFor(b.Op, tI64, false), p, L.iconst(ir.Ptr, 0))}
		}
		pp := L.placePtr(other)
		has := L.nullHas(pp, ot)
		if b.Op == "==" {
			return lval{v: L.emit(ir.OpNot, ir.I1, has)}
		}
		return lval{v: has}
	case "eq":
		a := L.placePtr(b.L)
		c := L.placePtr(b.R)
		r := L.eqAt(underRanged(lt), a, c)
		if b.Op == "!=" {
			r = L.emit(ir.OpNot, ir.I1, r)
		}
		return lval{v: r}
	case "strcmp":
		a := L.placePtr(b.L)
		c := L.placePtr(b.R)
		r := L.callFiVals(L.std("strCmp"), []*ir.Value{a, c}).v
		return lval{v: L.icmp(predFor(b.Op, tI64, false), r, L.i64(0))}
	case "cmp":
		r := L.callMethodExprs(b.Method, b.L, []Expr{b.R}).v
		return lval{v: L.cmpScalars(b.Op, tI64, r, L.iconst(r.Type, 0))}
	case "op":
		if b.Swap {
			return L.callMethodExprs(b.Method, b.R, []Expr{b.L})
		}
		return L.callMethodExprs(b.Method, b.L, []Expr{b.R})
	}
	switch b.Op {
	case "&&", "||":
		return L.valueOf(tBool, func(dst *ir.Value) {
			l := L.scalar(b.L)
			rhs, short, join := L.newBlock(), L.newBlock(), L.newBlock()
			if b.Op == "&&" {
				L.branch(l, rhs, short)
			} else {
				L.branch(l, short, rhs)
			}
			L.setBlock(short)
			L.store(dst, l)
			L.jump(join)
			L.setBlock(rhs)
			L.store(dst, L.scalar(b.R))
			L.jump(join)
			L.setBlock(join)
		})
	case "??":
		return L.coalesce(b)
	case "==", "!=", "<", "<=", ">", ">=":
		a := L.scalar(b.L)
		c := L.scalar(b.R)
		return lval{v: L.cmpScalars(b.Op, underRanged(lt), a, c)}
	}
	a := L.scalar(b.L)
	c := L.scalar(b.R)
	return lval{v: L.arith(b.Op, b.T, a, c, b.Pos)}
}

func (L *Lower) coalesce(b *Binary) lval {
	lt := finalType(b.L)
	n := lt.(*NullableT)
	o := L.placePtr(b.L)
	rt := b.T
	return L.valueOf(rt, func(dst *ir.Value) {
		has := L.nullHas(o, lt)
		yes, no, join := L.newBlock(), L.newBlock(), L.newBlock()
		L.branch(has, yes, no)
		L.setBlock(yes)
		if rt == lt {
			L.copyInto(dst, o, lt)
		} else {
			L.moveInto(dst, L.placeRead(o, n.Elem), n.Elem)
		}
		L.jump(join)
		L.setBlock(no)
		L.storeMove(dst, b.R)
		L.jump(join)
		L.setBlock(join)
	})
}

// eqAt compares the values at a and b.
func (L *Lower) eqAt(t Type, a, b *ir.Value) *ir.Value {
	if st, ok := L.scalarOf(t); ok {
		x, y := L.load(st, a), L.load(st, b)
		if st.IsFloat() {
			return L.fcmp(ir.PredFEQ, x, y)
		}
		return L.icmp(ir.PredEQ, x, y)
	}
	if isStr(t) {
		return L.callFiVals(L.std("strEq"), []*ir.Value{a, b}).v
	}
	return L.callGlue("eq", t, a, b)
}

func (L *Lower) rangedCheck(r *RangedT, v *ir.Value, base Type) *ir.Value {
	bad, ok := L.newBlock(), L.newBlock()
	var cond *ir.Value
	if r.IsF {
		lo := L.fconst(v.Type, r.FLo)
		hi := L.fconst(v.Type, r.FHi)
		inLo := L.fcmp(ir.PredFGE, v, lo)
		inHi := L.fcmp(ir.PredFLE, v, hi)
		cond = L.emit(ir.OpNot, ir.I1, L.emit(ir.OpAnd, ir.I1, inLo, inHi))
	} else {
		lo := L.iconst(v.Type, r.Lo)
		hi := L.iconst(v.Type, r.Hi)
		p1, p2 := ir.PredSLT, ir.PredSGT
		if !isSigned(base) {
			p1, p2 = ir.PredULT, ir.PredUGT
		}
		cond = L.emit(ir.OpOr, ir.I1, L.icmp(p1, v, lo), L.icmp(p2, v, hi))
	}
	L.branch(cond, bad, ok)
	L.setBlock(bad)
	L.panicMsg(fmt.Sprintf("value out of range for %s", r.Name))
	L.setBlock(ok)
	return v
}
