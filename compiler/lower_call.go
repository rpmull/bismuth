package compiler

import (
	"fmt"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// ---------------- calls ----------------

func (L *Lower) irSigOf(sh sigShape) *ir.Sig {
	return &ir.Sig{Params: sh.params, Ret: sh.ret}
}

// callFiVals calls a Bismuth function with already-lowered self/params.
func (L *Lower) callFiVals(fi *FuncInst, vals []*ir.Value) lval {
	if fi == nil {
		return lval{v: L.i64(0)}
	}
	if fi.Decl.ExternC {
		return L.callExtern(fi, vals)
	}
	if fi.Decl.ExportC {
		// the function is compiled for C callers: call it the same way
		var ps []Type
		for _, p := range fi.PTypes {
			ps = append(ps, p.Type)
		}
		sig := L.cSig(ps, fi.Ret, false)
		return L.emitCCall(L.fnName(fi), sig, fi.Ret, vals, nil, isNever(fi.Ret))
	}
	sh := L.fiSig(fi)
	var args []*ir.Value
	var sret *ir.Value
	if sh.sret {
		sret = L.allocaT(fi.Ret)
		args = append(args, sret)
	}
	args = append(args, vals...)
	v := L.emit(ir.OpCall, sh.ret, args...)
	v.Sym = L.fnName(fi)
	v.Sig = L.irSigOf(sh)
	if isNever(fi.Ret) {
		L.unreachable()
		return lval{}
	}
	if sret != nil {
		return lval{v: sret, agg: true, owned: true}
	}
	if sh.ret == ir.Void {
		return lval{}
	}
	return lval{v: v}
}

// callFi is used by the entry point: optional explicit sret.
func (L *Lower) callFi(fi *FuncInst, sret *ir.Value, vals []*ir.Value) *ir.Value {
	sh := L.fiSig(fi)
	var args []*ir.Value
	if sh.sret {
		if sret == nil {
			sret = L.allocaT(fi.Ret)
		}
		args = append(args, sret)
	}
	args = append(args, vals...)
	v := L.emit(ir.OpCall, sh.ret, args...)
	v.Sym = L.fnName(fi)
	v.Sig = L.irSigOf(sh)
	return v
}

// callExtern calls an `extern c fn` with the C ABI. vals for aggregates
// are pointers (borrowed).
func (L *Lower) callExtern(fi *FuncInst, vals []*ir.Value) lval {
	sig := L.cSig(L.externParams(fi), fi.Ret, fi.Decl.Variadic)
	name := L.fnName(fi)
	f := L.m.Import(name, sig, fi.Decl.Lib)
	if isNever(fi.Ret) {
		f.NoReturn = true
	}
	return L.emitCCall(name, sig, fi.Ret, vals, L.pendingVariadic, isNever(fi.Ret))
}

// externParams are the C parameter types of an `extern c fn`: a str
// parameter is a const char*.
func (L *Lower) externParams(fi *FuncInst) []Type {
	var ps []Type
	for _, p := range fi.PTypes {
		if isStr(p.Type) {
			ps = append(ps, mkPtr(tI8))
		} else {
			ps = append(ps, p.Type)
		}
	}
	return ps
}

func (L *Lower) emitCCall(name string, sig *ir.Sig, ret Type, vals []*ir.Value, variadic []*ir.Value, noret bool) lval {
	var args []*ir.Value
	var out *ir.Value
	if sig.RetMem {
		out = L.allocaT(ret)
		args = append(args, out)
	}
	args = append(args, vals...)
	args = append(args, variadic...)
	if sig.RetStruct {
		out = L.allocaT(ret)
		args = append(args, out)
	}
	v := L.emit(ir.OpCall, sig.Ret, args...)
	v.Sym = name
	v.Sig = sig
	if noret {
		L.unreachable()
		return lval{}
	}
	if out != nil {
		return lval{v: out, agg: true, owned: true}
	}
	if sig.Ret == ir.Void {
		return lval{}
	}
	return lval{v: v}
}

// emitCFnCall calls the C function at address fp; vals for aggregates are
// pointers (borrowed), as for emitCCall. variadic are a variadic
// signature's arguments after the fixed ones, already promoted.
func (L *Lower) emitCFnCall(fp *ir.Value, sig *ir.Sig, ret Type, vals, variadic []*ir.Value) lval {
	args := []*ir.Value{fp}
	var out *ir.Value
	if sig.RetMem {
		out = L.allocaT(ret)
		args = append(args, out)
	}
	args = append(args, vals...)
	args = append(args, variadic...)
	if sig.RetStruct {
		out = L.allocaT(ret)
		args = append(args, out)
	}
	v := L.emit(ir.OpCallInd, sig.Ret, args...)
	v.Sig = sig
	if isNever(ret) {
		L.unreachable()
		return lval{}
	}
	if out != nil {
		return lval{v: out, agg: true, owned: true}
	}
	if sig.Ret == ir.Void {
		return lval{}
	}
	return lval{v: v}
}

// emitComCall calls the COM method at address fp. MSVC's C++ member
// functions return every struct (of any size) through a hidden pointer
// passed after this, and give the pointer back in RAX: the call is made as
// to the C function R* m(this, R* out, args...). Elsewhere a COM method is
// called as a C function.
func (L *Lower) emitComCall(fp *ir.Value, ft *CFnT, vals []*ir.Value) lval {
	if _, scalar := L.scalarOf(ft.Ret); scalar || L.c.targetOS() != "windows" || len(vals) == 0 {
		return L.emitCFnCall(fp, L.cSig(ft.Params, ft.Ret, false), ft.Ret, vals, nil)
	}
	rp := mkPtr(ft.Ret)
	ps := append([]Type{ft.Params[0], rp}, ft.Params[1:]...)
	out := L.allocaT(ft.Ret)
	args := append([]*ir.Value{vals[0], out}, vals[1:]...)
	L.emitCFnCall(fp, L.cSig(ps, rp, false), rp, args, nil)
	return lval{v: out, agg: true, owned: true}
}

func (L *Lower) callArgs(call *Call, extern bool) []*ir.Value {
	var vals []*ir.Value
	for i, a := range call.Final {
		if a == nil {
			continue
		}
		if c2, ok := a.(*Call); ok && c2.LazyTask {
			vals = append(vals, L.spawnExpr(c2, c2.T).v)
			continue
		}
		mode := call.Modes[i]
		t := finalType(a)
		if call.Inst != nil && i < len(call.Inst.PTypes) {
			t = call.Inst.PTypes[i].Type
		}
		if extern && isStr(t) {
			// a str is NUL-terminated: C gets its bytes as a const char*
			vals = append(vals, L.load(ir.Ptr, L.placePtr(a)))
			continue
		}
		if extern && mode == PCopy && L.isAgg(t) {
			vals = append(vals, L.placePtr(a))
			continue
		}
		vals = append(vals, L.argVal(a, mode, t))
	}
	return vals
}

func (L *Lower) callExpr(call *Call) lval {
	if call.LazyTask {
		return L.spawnExpr(call, call.T)
	}
	if call.Safe && call.Kind == CBuiltin {
		return L.safeBuiltinCall(call)
	}
	switch call.Kind {
	case CFunc:
		fi := call.Inst
		args := L.callArgs(call, fi.Decl.ExternC || fi.Decl.ExportC)
		if fi.Decl.Variadic {
			L.pendingVariadic = L.variadicArgs(call.Variadic)
			defer func() { L.pendingVariadic = nil }()
		}
		return L.callFiVals(fi, args)
	case CMethod:
		if call.Safe {
			return L.safeMethodCall(call)
		}
		return L.methodCallV(call.Inst, call.Recv, call, call.RecvVia, call.VSlot, call.VRecv)
	case CCFn:
		ft := call.Callee.Ty().(*CFnT)
		fp := L.scalar(call.Callee)
		if ft.COM {
			return L.emitComCall(fp, ft, L.callArgs(call, true))
		}
		vals := L.callArgs(call, true)
		var extra []*ir.Value
		if ft.Variadic {
			extra = L.variadicArgs(call.Variadic)
		}
		return L.emitCFnCall(fp, L.cSig(ft.Params, ft.Ret, ft.Variadic), ft.Ret, vals, extra)
	case CClosure:
		ft := call.Callee.Ty().(*FuncT)
		clo := L.placePtr(call.Callee)
		return L.callClosure(clo, ft, L.callArgs(call, false))
	case CConvert:
		return L.conversionExpr(call)
	case CVariant:
		vr := call.Variant
		e := vr.Enum
		if !e.HasPayload() {
			return lval{v: L.iconst(ir.I32, int64(vr.Index))}
		}
		tmp := L.allocaT(e)
		L.store(tmp, L.iconst(ir.I32, int64(vr.Index)))
		for i, a := range call.Final {
			L.storeMove(L.ptrAdd(tmp, L.variantFieldOffset(vr, i)), a)
		}
		return lval{v: tmp, agg: true, owned: true}
	case CC:
		return L.cCallExpr(call)
	case CStructCtor:
		return L.expr(call.Final[0])
	case CBuiltin:
		return L.builtinCall(call)
	}
	L.d.Errorf(call.Pos, "internal: unresolved call")
	return lval{v: L.i64(0)}
}

func (L *Lower) callClosure(clo *ir.Value, ft *FuncT, vals []*ir.Value) lval {
	sh := L.bisSig(nil, PCopy, false, ft.Params, ft.Ret, true)
	fp := L.load(ir.Ptr, clo)
	env := L.load(ir.Ptr, L.ptrAdd(clo, 8))
	args := []*ir.Value{fp}
	var sret *ir.Value
	if sh.sret {
		sret = L.allocaT(ft.Ret)
		args = append(args, sret)
	}
	args = append(args, env)
	args = append(args, vals...)
	v := L.emit(ir.OpCallInd, sh.ret, args...)
	v.Sig = L.irSigOf(sh)
	if sret != nil {
		return lval{v: sret, agg: true, owned: true}
	}
	if sh.ret == ir.Void {
		return lval{}
	}
	return lval{v: v}
}

// methodCall calls fi with receiver expression recv.
func (L *Lower) methodCall(fi *FuncInst, recv Expr, call *Call, via []*FuncInst) lval {
	rv := L.recvVal(fi, recv, via)
	vals := []*ir.Value{rv}
	if call != nil {
		vals = append(vals, L.callArgs(call, fi.Decl.ExternC)...)
	}
	return L.callFiVals(fi, vals)
}

func (L *Lower) callMethodExprs(fi *FuncInst, recv Expr, args []Expr) lval {
	vals := []*ir.Value{L.argVal(recv, fi.Decl.SelfMode, fi.Self)}
	for i, a := range args {
		vals = append(vals, L.argVal(a, fi.PTypes[i].Mode, fi.PTypes[i].Type))
	}
	return L.callFiVals(fi, vals)
}

func (L *Lower) safeMethodCall(call *Call) lval {
	m := call.Fn.(*Member)
	xt := finalType(m.X)
	n := xt.(*NullableT)
	o := L.placePtr(m.X)
	fi := call.Inst
	inner := &placeExpr{EB: EB{T: n.Elem}, ptr: o}
	rt := call.T
	return L.valueOf(rt, func(dst *ir.Value) {
		has := L.nullHas(o, xt)
		yes, no, join := L.newBlock(), L.newBlock(), L.newBlock()
		L.branch(has, yes, no)
		L.setBlock(yes)
		r := L.methodCallV(fi, inner, call, call.RecvVia, call.VSlot, call.VRecv)
		if dst != nil {
			if fi.Ret == rt {
				L.moveInto(dst, r, rt)
			} else {
				L.moveInto(dst, L.convert(r, fi.Ret, rt), rt)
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

func (L *Lower) safeBuiltinCall(call *Call) lval {
	xt := finalType(call.Recv)
	n := xt.(*NullableT)
	o := L.placePtr(call.Recv)
	rt := call.T
	inner := *call
	inner.Safe = false
	inner.Recv = &placeExpr{EB: EB{T: n.Elem}, ptr: o}
	return L.valueOf(rt, func(dst *ir.Value) {
		has := L.nullHas(o, xt)
		yes, no, join := L.newBlock(), L.newBlock(), L.newBlock()
		L.branch(has, yes, no)
		L.setBlock(yes)
		r := L.builtinCall(&inner)
		if dst != nil {
			el := rt.(*NullableT).Elem
			L.moveInto(dst, r, el)
			L.nullMarkSome(dst, rt)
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

func (L *Lower) cCallExpr(call *Call) lval {
	s := call.CSym
	var ps []Type
	for i, p := range s.Params {
		if s.CStr[i] {
			ps = append(ps, mkPtr(tI8))
		} else {
			ps = append(ps, p)
		}
	}
	sig := L.cSig(ps, s.Ret, s.Variadic)
	L.m.Import(s.Name, sig, s.Lib)
	var vals []*ir.Value
	for i, a := range call.Final {
		if i < len(s.CStr) && s.CStr[i] {
			vals = append(vals, L.load(ir.Ptr, L.placePtr(a)))
			continue
		}
		t := finalType(a)
		if L.isAgg(t) {
			vals = append(vals, L.placePtr(a))
		} else {
			vals = append(vals, L.scalar(a))
		}
	}
	extra := L.variadicArgs(call.Variadic)
	return L.emitCCall(s.Name, sig, s.Ret, vals, extra, false)
}

// variadicArgs lowers C variadic arguments with default promotions.
func (L *Lower) variadicArgs(as []Expr) []*ir.Value {
	var extra []*ir.Value
	for _, a := range as {
		t := finalType(a)
		if isStr(t) {
			extra = append(extra, L.load(ir.Ptr, L.placePtr(a)))
			continue
		}
		v := L.scalar(a)
		if v.Type == ir.F32 {
			v = L.emit(ir.OpFPExt, ir.F64, v)
		} else if v.Type == ir.I1 || v.Type == ir.I8 || v.Type == ir.I16 {
			if isSigned(t) {
				v = L.emit(ir.OpSExt, ir.I32, v)
			} else {
				v = L.emit(ir.OpZExt, ir.I32, v)
			}
		}
		extra = append(extra, v)
	}
	return extra
}

// ---------------- closures ----------------

func (L *Lower) closureValue(fnSym string, env *ir.Value) lval {
	tmp := L.alloca(16, 8)
	fa := L.emit(ir.OpFuncAddr, ir.Ptr)
	fa.Sym = fnSym
	L.store(tmp, fa)
	if env == nil {
		env = L.iconst(ir.Ptr, 0)
	}
	L.store(L.ptrAdd(tmp, 8), env)
	return lval{v: tmp, agg: true, owned: true}
}

// fnValue turns a plain function into a closure value via a thunk.
func (L *Lower) fnValue(fi *FuncInst) lval {
	th, ok := L.thunks[fi]
	if !ok {
		ft := fi.FuncType()
		sh := L.bisSig(nil, PCopy, false, ft.Params, ft.Ret, true)
		th = L.m.NewFunc(L.unique("thunk."+fi.Decl.Name), sh.params, sh.ret)
		L.thunks[fi] = th
		inner := L.fiSig(fi)
		save := L.fs
		L.fs = &lfn{f: th, b: th.Entry(), locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(th.ParamValues)}
		var args []*ir.Value
		pv := th.ParamValues
		if sh.sret {
			args = append(args, pv[0])
			pv = pv[1:]
		}
		pv = pv[1:] // env
		args = append(args, pv...)
		v := L.emit(ir.OpCall, inner.ret, args...)
		v.Sym = L.fnName(fi)
		v.Sig = L.irSigOf(inner)
		if inner.ret == ir.Void {
			L.ret(nil)
		} else {
			L.ret(v)
		}
		L.finishFunc()
		L.fs = save
	}
	return L.closureValue(th.Name, nil)
}

func (L *Lower) lambdaExpr(l *Lambda) lval {
	ctx := l.Ctx
	ft := l.T.(*FuncT)
	caps := sortedSyms(ctx.Captures)
	f, ok := L.lamFn[l]
	if !ok {
		sh := L.bisSig(nil, PCopy, false, ft.Params, ft.Ret, true)
		f = L.m.NewFunc(L.unique("lambda"), sh.params, sh.ret)
		L.lamFn[l] = f
		save := L.fs
		L.fs = &lfn{f: f, b: f.Entry(), ctx: ctx, ret: ft.Ret, locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(f.ParamValues)}
		f.Pos = L.irPos(l.Pos)
		L.fs.pos = f.Pos
		L.pushFrame("fn")
		pi := 0
		if sh.sret {
			L.fs.sret = f.ParamValues[0]
			pi++
		}
		L.fs.env = f.ParamValues[pi]
		pi++
		for i, p := range l.Params {
			pv := f.ParamValues[pi]
			pi++
			mode := ft.Params[i].Mode
			t := ft.Params[i].Type
			if mode != PCopy {
				L.fs.locals[p.Sym] = pv
				L.addVar(p.Sym, t, pv, true, i+1)
				continue
			}
			if st, ok := L.scalarOf(t); ok {
				st = voidParam(st)
				slot := L.alloca(st.Size(), max64(st.Size(), 1))
				L.store(slot, pv)
				L.fs.locals[p.Sym] = slot
				L.addVar(p.Sym, t, slot, false, i+1)
			} else {
				L.fs.locals[p.Sym] = pv
				L.addVar(p.Sym, t, pv, true, i+1)
				L.addDrop(pv, t)
			}
		}
		L.genBody(l.Body, ft.Ret)
		L.popFrame()
		L.finishFunc()
		L.fs = save
	}
	if len(caps) == 0 {
		return L.closureValue(f.Name, nil)
	}
	env := L.alloca(int64(8*len(caps)), 8)
	for i, s := range caps {
		L.store(L.ptrAdd(env, int64(8*i)), L.symAddr(s))
	}
	return L.closureValue(f.Name, env)
}

// ---------------- literals ----------------

func (L *Lower) structLitExpr(sl *StructLit) lval {
	st := sl.ST
	tmp := L.allocaT(st)
	switch tv := st.(type) {
	case *StructT:
		s, _ := L.sizeOf(tv)
		if tv.Packed || tv.TailPad > 0 || hasPadding(tv) {
			L.memzero(tmp, s)
		}
		for i, f := range tv.Fields {
			if i < len(sl.Final) && sl.Final[i] != nil {
				L.storeMove(L.ptrAdd(tmp, L.fieldOffset(tv, f)), sl.Final[i])
			}
		}
	case *CNamedT:
		s, _ := L.sizeOf(tv)
		L.memzero(tmp, s)
		for i, f := range tv.Fields {
			if i < len(sl.Final) && sl.Final[i] != nil {
				L.storeMove(L.ptrAdd(tmp, L.fieldOffset(tv, f)), sl.Final[i])
			}
		}
	default:
		return lval{}
	}
	L.setVtable(tmp, st)
	if sl.New && sl.NewFn != nil {
		return L.callFiVals(sl.NewFn, []*ir.Value{tmp})
	}
	return lval{v: tmp, agg: true, owned: true}
}

func hasPadding(s *StructT) bool {
	for _, f := range s.Fields {
		if f.PadPre > 0 {
			return true
		}
	}
	return false
}

func (L *Lower) arrayLitExpr(a *ArrayLit) lval {
	if a.ListNew != nil {
		lst := L.callFiVals(a.ListNew, nil).v
		for _, el := range a.Elems {
			L.callFiVals(a.ListPush, []*ir.Value{lst, L.argVal(el, a.ListPush.PTypes[0].Mode, a.ListPush.PTypes[0].Type)})
		}
		return lval{v: lst, agg: true, owned: true}
	}
	at := a.T.(*ArrayT)
	tmp := L.allocaT(at)
	es, _ := L.sizeOf(at.Elem)
	for i, el := range a.Elems {
		L.storeMove(L.ptrAdd(tmp, int64(i)*es), el)
	}
	return lval{v: tmp, agg: true, owned: true}
}

// ---------------- try / unwrap / await / spawn ----------------

func (L *Lower) tryExpr(t *Try) lval {
	xt := finalType(t.X)
	p := L.ownLval(L.expr(t.X), xt)
	okB, errB := L.newBlock(), L.newBlock()
	if t.Nullable {
		n := xt.(*NullableT)
		has := L.nullHas(p, xt)
		L.branch(has, okB, errB)
		L.setBlock(errB)
		L.exitTo(0, func() { L.retDefault() })
		L.setBlock(okB)
		return L.ownedRead(p, n.Elem)
	}
	r, _ := isResult(xt)
	tag := L.load(ir.I32, p)
	L.branch(L.icmp(ir.PredEQ, tag, L.iconst(ir.I32, 0)), okB, errB)
	L.setBlock(errB)
	fr, _ := isResult(L.fs.ret)
	src := L.ptrAdd(p, L.variantFieldOffset(r.Variant("Err"), 0))
	sret := L.fs.sret
	if sret != nil && fr != nil {
		L.store(sret, L.iconst(ir.I32, 1))
		dst := L.ptrAdd(sret, L.variantFieldOffset(fr.Variant("Err"), 0))
		et := resultErr(r)
		if t.Wrap != nil {
			L.wrapVariant(dst, t.Wrap, lval{v: src, agg: L.isAgg(et), owned: true}, et)
			if !L.isAgg(et) {
				st, _ := L.scalarOf(et)
				L.store(L.ptrAdd(dst, L.variantFieldOffset(t.Wrap, 0)), L.load(st, src))
			}
		} else {
			s, _ := L.sizeOf(et)
			L.memcpy(dst, src, s)
		}
	}
	L.exitTo(0, func() { L.ret(nil) })
	L.setBlock(okB)
	if isVoid(resultOk(r)) {
		return lval{}
	}
	return L.ownedRead(L.ptrAdd(p, L.variantFieldOffset(r.Variant("Ok"), 0)), resultOk(r))
}

// ownedRead takes the payload at p (inside the value `?` or `!` unwraps).
func (L *Lower) ownedRead(p *ir.Value, t Type) lval {
	if L.isAgg(t) {
		// move it to a slot of its own: p is computed on the success path
		// only, and a statement temporary (`f(g()?)`) must be an address
		// that is valid, and zeroed, from the statement's start
		tmp := L.allocaT(t)
		s, _ := L.sizeOf(t)
		L.memcpy(tmp, p, s)
		return lval{v: tmp, agg: true, owned: true}
	}
	st, _ := L.scalarOf(t)
	if st == ir.Void {
		return lval{}
	}
	return lval{v: L.load(st, p)}
}

func (L *Lower) unwrapExpr(u *Unwrap) lval {
	xt := finalType(u.X)
	xv := L.expr(u.X)
	if n, ok := xt.(*NullableT); ok && xv.agg && !xv.owned {
		// x! of a place: test it there and lend the value, as the place
		// itself would be (a consumer that needs its own copy makes one)
		okB, badB := L.newBlock(), L.newBlock()
		L.branch(L.nullHas(xv.v, xt), okB, badB)
		L.setBlock(badB)
		curPos = u.Pos
		L.panicMsg("unwrapped a null value")
		L.setBlock(okB)
		return L.placeRead(xv.v, n.Elem)
	}
	p := L.ownLval(xv, xt)
	okB, badB := L.newBlock(), L.newBlock()
	if n, ok := xt.(*NullableT); ok {
		has := L.nullHas(p, xt)
		L.branch(has, okB, badB)
		L.setBlock(badB)
		curPos = u.Pos
		L.panicMsg("unwrapped a null value")
		L.setBlock(okB)
		return L.ownedRead(p, n.Elem)
	}
	r, _ := isResult(xt)
	tag := L.load(ir.I32, p)
	L.branch(L.icmp(ir.PredEQ, tag, L.iconst(ir.I32, 0)), okB, badB)
	L.setBlock(badB)
	ep := L.ptrAdd(p, L.variantFieldOffset(r.Variant("Err"), 0))
	msg := L.formatToStr(resultErr(r), ep)
	if fi := L.std("panicAt"); fi != nil {
		L.callFiVals(fi, []*ir.Value{L.strLit(u.Pos.String()), msg})
	}
	L.unreachable()
	L.setBlock(okB)
	if isVoid(resultOk(r)) {
		return lval{}
	}
	return L.ownedRead(L.ptrAdd(p, L.variantFieldOffset(r.Variant("Ok"), 0)), resultOk(r))
}

func (L *Lower) awaitExpr(a *Await) lval {
	if !a.OnTask {
		return L.expr(a.X)
	}
	tt := finalType(a.X)
	el := L.c.taskElem(tt)
	tp := L.placePtr(a.X)
	h := L.load(ir.Ptr, tp)
	L.callFiVals(L.std("taskJoin"), []*ir.Value{h})
	if isVoid(el) {
		return lval{}
	}
	res := L.callFiVals(L.std("taskResult"), []*ir.Value{h}).v
	if L.isAgg(el) {
		return lval{v: L.copyValue(res, el), agg: true, owned: true}
	}
	st, _ := L.scalarOf(el)
	return lval{v: L.load(st, res)}
}

// spawnExpr starts call on a new task and returns the Task value.
func (L *Lower) spawnExpr(call *Call, taskT Type) lval {
	el := L.c.taskElem(taskT)
	fi := call.Inst
	var argTypes []Type
	var argExprs []Expr
	if call.Kind == CMethod {
		argTypes = append(argTypes, fi.Self)
		argExprs = append(argExprs, call.Recv)
	}
	for i, a := range call.Final {
		argTypes = append(argTypes, fi.PTypes[i].Type)
		argExprs = append(argExprs, a)
	}
	var offs []int64
	var off int64
	for _, t := range argTypes {
		s, a := L.sizeOf(t)
		off = alignUp(off, a)
		offs = append(offs, off)
		off += s
	}
	size := max64(alignUp(off, 8), 8)
	// run thunk: closure ABI (env, res ptr)
	run := L.m.NewFunc(L.unique("spawn."+fi.Decl.Name), []ir.Type{ir.Ptr, ir.Ptr}, ir.Void)
	save := L.fs
	L.fs = &lfn{f: run, b: run.Entry(), locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(run.ParamValues)}
	env, res := run.ParamValues[0], run.ParamValues[1]
	var vals []*ir.Value
	for i, t := range argTypes {
		p := L.ptrAdd(env, offs[i])
		if st, ok := L.scalarOf(t); ok {
			vals = append(vals, L.load(st, p))
		} else {
			vals = append(vals, p) // owned in place; the callee drops it
		}
	}
	r := L.callFiVals(fi, vals)
	if !isVoid(el) && L.fs.b != nil {
		L.moveInto(res, r, el)
	}
	L.callC(L.libc("free", []ir.Type{ir.Ptr}, ir.Void), env)
	L.ret(nil)
	L.finishFunc()
	// drop thunk for the result
	dropName := ""
	if !isVoid(el) {
		dropName = L.dropThunk(el)
	}
	L.fs = save
	block := L.callC(L.libc("malloc", []ir.Type{ir.I64}, ir.Ptr), L.i64(size))
	for i, a := range argExprs {
		L.storeMove(L.ptrAdd(block, offs[i]), a)
	}
	runClo := L.closureValue(run.Name, block)
	var dropClo lval
	if dropName != "" {
		dropClo = L.closureValue(dropName, nil)
	} else {
		dropClo = L.closureValue(L.dropThunk(tI64), nil)
	}
	rs := int64(0)
	if !isVoid(el) {
		rs, _ = L.sizeOf(el)
	}
	h := L.callFiVals(L.std("taskSpawn"), []*ir.Value{runClo.v, L.i64(rs), dropClo.v}).v
	tmp := L.allocaT(taskT)
	L.store(tmp, h)
	return lval{v: tmp, agg: true, owned: true}
}

// dropThunk returns a closure-ABI function (env, ptr) that drops a T.
func (L *Lower) dropThunk(t Type) string {
	key := "dropthunk:" + typeKey(t)
	if f, ok := L.glue[key]; ok {
		return f.Name
	}
	f := L.m.NewFunc(L.unique("dropthunk."+t.String()), []ir.Type{ir.Ptr, ir.Ptr}, ir.Void)
	L.glue[key] = f
	save := L.fs
	L.fs = &lfn{f: f, b: f.Entry(), locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(f.ParamValues)}
	L.dropAt(f.ParamValues[1], t)
	L.ret(nil)
	L.finishFunc()
	L.fs = save
	return f.Name
}

// ---------------- match ----------------

func (L *Lower) matchInto(m *MatchExpr, dst *ir.Value) {
	st := finalType(m.X)
	L.stmtFrame(func() {
		sp := L.placePtr(m.X)
		join := L.newBlock()
		for _, arm := range m.Arms {
			body, next := L.newBlock(), L.newBlock()
			// pattern alternatives
			for pi, p := range arm.Pats {
				alt := next
				if pi < len(arm.Pats)-1 {
					alt = L.newBlock()
				}
				L.patTest(p, st, sp, body, alt, arm.Guard == nil)
				L.setBlock(alt)
				if pi == len(arm.Pats)-1 {
					L.fs.b = nil
				}
			}
			L.setBlock(body)
			for _, p := range arm.Pats {
				L.bindPat(p, st, sp)
			}
			if arm.Guard != nil {
				var g *ir.Value
				L.stmtFrame(func() { g = L.scalar(arm.Guard) })
				gb := L.newBlock()
				L.branch(g, gb, next)
				L.setBlock(gb)
			}
			if blk, ok := arm.Body.(*Block); ok {
				L.branchInto(blk, dst)
			} else if dst != nil && !isNever(arm.Body.Ty()) && !isVoid(finalType(arm.Body)) {
				L.stmtFrame(func() { L.storeMove(dst, arm.Body) })
			} else {
				L.exprStmt(arm.Body)
			}
			L.jump(join)
			L.setBlock(next)
		}
		// exhaustive: falling through is impossible
		L.unreachable()
		L.setBlock(join)
		if len(join.Preds) == 0 {
			L.fs.b = nil
		}
	})
}

// patTest branches to yes if pattern p matches the value at sp, else no.
func (L *Lower) patTest(p Pattern, st Type, sp *ir.Value, yes, no *ir.Block, _ bool) {
	val := func() *ir.Value {
		s, _ := L.scalarOf(st)
		return L.load(s, sp)
	}
	switch v := p.(type) {
	case *PWild:
		L.jump(yes)
	case *PNull:
		has := L.nullHas(sp, st)
		L.branch(has, no, yes)
	case *PLit:
		if isStr(underRanged(st)) {
			lit := L.placePtr(v.X)
			L.branch(L.callFiVals(L.std("strEq"), []*ir.Value{sp, lit}).v, yes, no)
			return
		}
		x := val()
		l := L.scalar(v.X)
		L.branch(L.cmpScalars("==", st, x, l), yes, no)
	case *PRange:
		x := val()
		lo := L.scalar(v.Lo)
		hi := L.scalar(v.Hi)
		c1 := L.cmpScalars(">=", underRanged(st), x, lo)
		op := "<="
		if !v.Inclusive {
			op = "<"
		}
		c2 := L.cmpScalars(op, underRanged(st), x, hi)
		L.branch(L.emit(ir.OpAnd, ir.I1, c1, c2), yes, no)
	case *PVariant:
		if v.BindAll != nil {
			if _, ok := st.(*NullableT); ok {
				has := L.nullHas(sp, st)
				L.branch(has, yes, no)
				return
			}
			L.jump(yes)
			return
		}
		if v.Variant == nil {
			L.jump(no)
			return
		}
		tag := L.load(ir.I32, sp)
		L.branch(L.icmp(ir.PredEQ, tag, L.iconst(ir.I32, int64(v.Variant.Index))), yes, no)
	default:
		L.jump(no)
	}
}

func (L *Lower) bindPat(p Pattern, st Type, sp *ir.Value) {
	pv, ok := p.(*PVariant)
	if !ok {
		return
	}
	if pv.BindAll != nil {
		L.fs.bind[pv.BindAll] = sp // T? value sits at offset 0
		return
	}
	if pv.Variant == nil {
		return
	}
	for i, s := range pv.Syms {
		if s != nil && i >= len(pv.Variant.Fields) && isVoid(s.Type) {
			L.fs.bind[s] = L.alloca(8, 8) // a void field: nothing is stored
			continue
		}
		if s == nil || i >= len(pv.Variant.Fields) {
			continue
		}
		L.fs.bind[s] = L.ptrAdd(sp, L.variantFieldOffset(pv.Variant, i))
	}
}

// ---------------- conversions & builtins ----------------

func (L *Lower) conversionExpr(call *Call) lval {
	to := call.ConvTo
	x := call.Final[0]
	from := finalType(x)
	if from == Type(tUInt) || from == Type(tUFlt) {
		if cv, ok := L.c.constEval(x); ok {
			return L.constVal(cv, to)
		}
	}
	if L.isAgg(from) || L.isAgg(to) {
		return L.expr(x)
	}
	v := L.scalar(x)
	if r, ok := to.(*RangedT); ok {
		base := numBase(r.Base)
		cv := L.numCast(v, from, base)
		return lval{v: L.rangedCheck(r, cv, base)}
	}
	tb, fb := numBase(to), numBase(from)
	if L.Checks && isInt(tb) && (isNumeric(fb) || kindOf(fb) == KChar || fb == Type(tBool)) && !widens(fb, tb) {
		L.convCheck(v, fb, tb, to)
	}
	if fb == Type(tBool) {
		st, _ := L.scalarOf(tb)
		return lval{v: L.emit(ir.OpZExt, st, v)}
	}
	if kindOf(fb) == KChar {
		fb = tU32
	}
	if kindOf(tb) == KChar {
		tb = tU32
	}
	return lval{v: L.numCast(v, fb, tb)}
}

func widens(from, to Type) bool {
	fk, tk := kindOf(from), kindOf(to)
	if fk == KBool {
		return true
	}
	if fk == KChar {
		fk = KU32
	}
	if tk == KChar {
		tk = KU32
	}
	if !isIntKind(fk) || !isIntKind(tk) {
		return false
	}
	flo, fhi := intRange(fk)
	tlo, thi := intRange(tk)
	return flo >= tlo && fhi <= thi
}

// convCheck panics when v (of type from) does not fit in integer type to.
func (L *Lower) convCheck(v *ir.Value, from, to, display Type) {
	k := kindOf(to)
	lo, hi := intRange(k)
	bad, ok := L.newBlock(), L.newBlock()
	var cond *ir.Value
	if v.Type.IsFloat() {
		lf := L.fconst(v.Type, float64(lo))
		hf := L.fconst(v.Type, float64(hi))
		inr := L.emit(ir.OpAnd, ir.I1, L.fcmp(ir.PredFGE, v, lf), L.fcmp(ir.PredFLE, v, hf))
		cond = L.emit(ir.OpNot, ir.I1, inr)
	} else {
		w := L.toI64(v, from)
		if isSigned(from) {
			c1 := L.icmp(ir.PredSLT, w, L.i64(lo))
			var c2 *ir.Value
			if hi > 1<<63-1 {
				c2 = L.iconst(ir.I1, 0)
			} else {
				c2 = L.icmp(ir.PredSGT, w, L.i64(int64(hi)))
			}
			if k == KU64 {
				c1 = L.icmp(ir.PredSLT, w, L.i64(0))
			}
			cond = L.emit(ir.OpOr, ir.I1, c1, c2)
		} else {
			cond = L.icmp(ir.PredUGT, w, L.i64(int64(hi)))
		}
	}
	L.branch(cond, bad, ok)
	L.setBlock(bad)
	L.panicMsg(fmt.Sprintf("value does not fit in %s", display))
	L.setBlock(ok)
}

func (L *Lower) builtinCall(call *Call) lval {
	switch call.Builtin {
	case "str":
		t := finalType(call.Recv)
		p := L.placePtr(call.Recv)
		return lval{v: L.formatToStr(t, p), agg: true, owned: true}
	case "hash":
		return lval{v: L.hashAt(finalType(call.Recv), L.placePtr(call.Recv))}
	case "bytes":
		st := finalType(call.Recv).(*StructT)
		at := mkArray(st.Size, tU8)
		out := L.allocaT(at)
		L.callGlue("bytes", st, out, L.placePtr(call.Recv))
		return lval{v: out, agg: true, owned: true}
	case "fromBytes":
		return L.fromBytes(call)
	case "wrap", "clamp", "check":
		return L.wrapClampCheck(call)
	}
	return L.intrinsic(call)
}

func (L *Lower) fromBytes(call *Call) lval {
	st := call.ConvTo.(*StructT)
	rt := call.T
	res, _ := isResult(rt)
	x := call.Final[0]
	xt := finalType(x)
	var ptr, n *ir.Value
	pl := L.placePtr(x)
	if at, ok := xt.(*ArrayT); ok {
		ptr, n = pl, L.i64(at.N)
	} else {
		sp := pl
		if as := L.c.findMethodQuiet(xt, "asSlice"); as != nil {
			sp = L.placeOfLval(L.callFiVals(as, []*ir.Value{pl}), as.Ret)
		}
		ptr, n = L.load(ir.Ptr, sp), L.load(ir.I64, L.ptrAdd(sp, 8))
	}
	out := L.allocaT(rt)
	short, ok, join := L.newBlock(), L.newBlock(), L.newBlock()
	L.branch(L.icmp(ir.PredSLT, n, L.i64(st.Size)), short, ok)
	L.setBlock(short)
	L.store(out, L.iconst(ir.I32, 1))
	L.store(L.ptrAdd(out, L.variantFieldOffset(res.Variant("Err"), 0)), L.iconst(ir.I32, 0))
	L.jump(join)
	L.setBlock(ok)
	L.store(out, L.iconst(ir.I32, 0))
	L.callGlue("frombytes", st, L.ptrAdd(out, L.variantFieldOffset(res.Variant("Ok"), 0)), ptr)
	L.jump(join)
	L.setBlock(join)
	return lval{v: out, agg: true, owned: true}
}

func (L *Lower) wrapClampCheck(call *Call) lval {
	to := call.ConvTo
	x := call.Final[0]
	from := finalType(x)
	v := L.scalar(x)
	tst, _ := L.scalarOf(to)
	var lo, hi float64
	var ilo, ihi int64
	isF := isFloat(to)
	if r, ok := to.(*RangedT); ok {
		if r.IsF {
			lo, hi = r.FLo, r.FHi
		} else {
			ilo, ihi = r.Lo, r.Hi
		}
	} else if isInt(to) {
		l, h := intRange(kindOf(numBase(to)))
		ilo = l
		if h > 1<<63-1 {
			ihi = 1<<63 - 1
		} else {
			ihi = int64(h)
		}
	} else {
		lo, hi = math_inf(-1), math_inf(1)
	}
	if call.Builtin == "wrap" {
		return lval{v: L.numCast(v, from, numBase(to))}
	}
	var below, above *ir.Value
	var inner *ir.Value
	if isF || v.Type.IsFloat() {
		fv := v
		if !v.Type.IsFloat() {
			fv = L.numCast(v, from, tF64)
		} else if v.Type == ir.F32 {
			fv = L.emit(ir.OpFPExt, ir.F64, v)
		}
		if !isF {
			lo, hi = float64(ilo), float64(ihi)
		}
		below = L.fcmp(ir.PredFLT, fv, L.fconst(ir.F64, lo))
		above = L.fcmp(ir.PredFGT, fv, L.fconst(ir.F64, hi))
		if call.Builtin == "clamp" {
			c1 := L.emit(ir.OpSelect, ir.F64, below, L.fconst(ir.F64, lo), fv)
			c2 := L.emit(ir.OpSelect, ir.F64, above, L.fconst(ir.F64, hi), c1)
			return lval{v: L.numCast(c2, tF64, numBase(to))}
		}
		inner = L.numCast(fv, tF64, numBase(to))
	} else {
		w := L.toI64(v, from)
		if isSigned(from) || !isInt(from) {
			below = L.icmp(ir.PredSLT, w, L.i64(ilo))
			above = L.icmp(ir.PredSGT, w, L.i64(ihi))
		} else {
			below = L.iconst(ir.I1, 0)
			if ilo > 0 {
				below = L.icmp(ir.PredULT, w, L.i64(ilo))
			}
			above = L.icmp(ir.PredUGT, w, L.i64(ihi))
		}
		if call.Builtin == "clamp" {
			c1 := L.emit(ir.OpSelect, ir.I64, below, L.i64(ilo), w)
			c2 := L.emit(ir.OpSelect, ir.I64, above, L.i64(ihi), c1)
			if tst == ir.I64 {
				return lval{v: c2}
			}
			return lval{v: L.emit(ir.OpTrunc, tst, c2)}
		}
		inner = w
		if tst != ir.I64 {
			inner = L.emit(ir.OpTrunc, tst, w)
		}
	}
	// check: T ! RangeError
	rt := call.T
	res, _ := isResult(rt)
	out := L.allocaT(rt)
	bad := L.emit(ir.OpOr, ir.I1, below, above)
	badB, okB, join := L.newBlock(), L.newBlock(), L.newBlock()
	L.branch(bad, badB, okB)
	L.setBlock(badB)
	L.store(out, L.iconst(ir.I32, 1))
	L.store(L.ptrAdd(out, L.variantFieldOffset(res.Variant("Err"), 0)), L.iconst(ir.I32, 0))
	L.jump(join)
	L.setBlock(okB)
	L.store(out, L.iconst(ir.I32, 0))
	L.store(L.ptrAdd(out, L.variantFieldOffset(res.Variant("Ok"), 0)), inner)
	L.jump(join)
	L.setBlock(join)
	return lval{v: out, agg: true, owned: true}
}

func math_inf(s int) float64 {
	if s < 0 {
		return -1.7976931348623157e308
	}
	return 1.7976931348623157e308
}

func (L *Lower) hashAt(t Type, p *ir.Value) *ir.Value {
	if st, ok := L.scalarOf(t); ok {
		v := L.load(st, p)
		if st.IsFloat() {
			if st == ir.F32 {
				v = L.emit(ir.OpFPExt, ir.F64, v)
			}
			return L.callFiVals(L.std("hashF64"), []*ir.Value{v}).v
		}
		return L.callFiVals(L.std("hashU64"), []*ir.Value{L.toI64(v, tU64)}).v
	}
	if isStr(t) {
		return L.callFiVals(L.std("strHash"), []*ir.Value{p}).v
	}
	return L.callGlue("hash", t, p)
}

func (L *Lower) intrinsic(call *Call) lval {
	a := func(i int) *ir.Value { return L.scalar(call.Final[i]) }
	elemSize := func(i int) int64 {
		pt := finalType(call.Final[i]).(*PtrT)
		s, _ := L.sizeOf(pt.Elem)
		if isVoid(pt.Elem) {
			return 1
		}
		return s
	}
	idxAddr := func(pi, ii int) *ir.Value {
		return L.emit(ir.OpPtrAdd, ir.Ptr, a(pi), L.emit(ir.OpMul, ir.I64, a(ii), L.i64(elemSize(pi))))
	}
	malloc := func() *ir.Func { return L.libc("malloc", []ir.Type{ir.I64}, ir.Ptr) }
	switch call.Builtin {
	case "mem.alloc":
		s, _ := L.sizeOf(call.ConvTo)
		return lval{v: L.callC(malloc(), L.emit(ir.OpMul, ir.I64, a(0), L.i64(s)))}
	case "mem.allocZeroed":
		s, _ := L.sizeOf(call.ConvTo)
		return lval{v: L.callC(L.libc("calloc", []ir.Type{ir.I64, ir.I64}, ir.Ptr), a(0), L.i64(s))}
	case "mem.realloc":
		s, _ := L.sizeOf(call.ConvTo)
		return lval{v: L.callC(L.libc("realloc", []ir.Type{ir.Ptr, ir.I64}, ir.Ptr), a(0), L.emit(ir.OpMul, ir.I64, a(1), L.i64(s)))}
	case "mem.free":
		L.callC(L.libc("free", []ir.Type{ir.Ptr}, ir.Void), a(0))
		return lval{}
	case "mem.write":
		dst := idxAddr(0, 1)
		L.storeMove(dst, call.Final[2])
		return lval{}
	case "mem.read":
		pt := finalType(call.Final[0]).(*PtrT)
		src := idxAddr(0, 1)
		if L.isAgg(pt.Elem) {
			tmp := L.allocaT(pt.Elem)
			s, _ := L.sizeOf(pt.Elem)
			L.memcpy(tmp, src, s)
			return lval{v: tmp, agg: true, owned: true}
		}
		return L.placeRead(src, pt.Elem)
	case "mem.drop":
		pt := finalType(call.Final[0]).(*PtrT)
		L.dropAt(idxAddr(0, 1), pt.Elem)
		return lval{}
	case "mem.copy", "mem.move":
		op := ir.OpMemcpy
		if call.Builtin == "mem.move" {
			op = ir.OpMemmove
		}
		L.emit(op, ir.Void, a(0), a(1), L.emit(ir.OpMul, ir.I64, a(2), L.i64(elemSize(0))))
		return lval{}
	case "mem.zero":
		L.emit(ir.OpMemset, ir.Void, a(0), L.iconst(ir.I8, 0), L.emit(ir.OpMul, ir.I64, a(1), L.i64(elemSize(0))))
		return lval{}
	case "mem.offset":
		return lval{v: idxAddr(0, 1)}
	case "mem.cast":
		return lval{v: a(0)}
	case "mem.null":
		return lval{v: L.iconst(ir.Ptr, 0)}
	case "mem.isNull":
		return lval{v: L.icmp(ir.PredEQ, a(0), L.iconst(ir.Ptr, 0))}
	case "mem.addr":
		return lval{v: L.addrOf(call.Final[0])}
	case "mem.size":
		s, _ := L.sizeOf(call.ConvTo)
		return lval{v: L.i64(s)}
	case "mem.align":
		_, al := L.sizeOf(call.ConvTo)
		return lval{v: L.i64(al)}
	case "mem.needsDrop":
		if L.needsDrop(call.ConvTo) {
			return lval{v: L.iconst(ir.I1, 1)}
		}
		return lval{v: L.iconst(ir.I1, 0)}
	case "mem.forget":
		L.expr(call.Final[0]) // owned value is simply not dropped
		return lval{}
	case "mem.take":
		x := call.Final[0]
		t := finalType(x)
		p := L.addrOf(x)
		s, _ := L.sizeOf(t)
		if L.isAgg(t) {
			tmp := L.allocaT(t)
			L.memcpy(tmp, p, s)
			L.memzero(p, s)
			return lval{v: tmp, agg: true, owned: true}
		}
		st, _ := L.scalarOf(t)
		v := L.load(st, p)
		L.memzero(p, s)
		return lval{v: v}
	case "core.fmt":
		t := finalType(call.Final[1])
		if t == Type(tUInt) {
			t = tI64
		}
		L.fmtInto(L.addrOf(call.Final[0]), t, L.placePtr(call.Final[1]), L.placePtr(call.Final[2]), false)
		return lval{}
	case "core.fmtQuoted":
		t := finalType(call.Final[1])
		L.fmtInto(L.addrOf(call.Final[0]), t, L.placePtr(call.Final[1]), L.placePtr(call.Final[2]), true)
		return lval{}
	case "core.hash":
		return lval{v: L.hashAt(finalType(call.Final[0]), L.placePtr(call.Final[0]))}
	case "core.typeName":
		return lval{v: L.strLit(call.ConvTo.String()), agg: true, owned: true}
	case "core.fields":
		return lval{v: L.strLit(L.fieldsDesc(call.ConvTo)), agg: true, owned: true}
	case "core.checks":
		if L.Checks {
			return lval{v: L.iconst(ir.I1, 1)}
		}
		return lval{v: L.iconst(ir.I1, 0)}
	case "core.checkIndex":
		i, n := a(0), a(1)
		if L.Checks {
			L.boundsCheck(i, n)
		}
		return lval{v: i}
	case "core.strData":
		return lval{v: L.load(ir.Ptr, L.placePtr(call.Final[0]))}
	case "core.strLen":
		return lval{v: L.load(ir.I64, L.ptrAdd(L.placePtr(call.Final[0]), 8))}
	case "core.strBuf":
		return lval{v: L.load(ir.Ptr, L.ptrAdd(L.placePtr(call.Final[0]), 16))}
	case "core.makeStr":
		tmp := L.alloca(24, 8)
		L.store(tmp, a(0))
		L.store(L.ptrAdd(tmp, 8), a(1))
		L.store(L.ptrAdd(tmp, 16), a(2))
		return lval{v: tmp, agg: true, owned: true}
	case "core.fnAddr":
		id := call.Final[0].(*Ident)
		fa := L.emit(ir.OpFuncAddr, ir.Ptr)
		fa.Sym = L.fnName(id.Inst)
		return lval{v: fa}
	case "core.atomicAdd":
		return lval{v: L.emit(ir.OpAtomicAdd, ir.I64, a(0), a(1))}
	case "core.atomicLoad":
		return lval{v: L.emit(ir.OpAtomicLoad, ir.I64, a(0))}
	case "core.atomicStore":
		L.emit(ir.OpAtomicStore, ir.Void, a(0), a(1))
		return lval{}
	case "core.atomicXchg":
		return lval{v: L.emit(ir.OpAtomicXchg, ir.I64, a(0), a(1))}
	case "core.atomicCas":
		return lval{v: L.emit(ir.OpAtomicCAS, ir.I1, a(0), a(1), a(2))}
	case "core.fsqrt":
		x := a(0)
		return lval{v: L.emit(ir.OpFSqrt, x.Type, x)}
	case "core.fabs":
		x := a(0)
		return lval{v: L.emit(ir.OpFAbs, x.Type, x)}
	case "core.bitcast":
		x := a(0)
		st, _ := L.scalarOf(call.ConvTo)
		if st == x.Type {
			return lval{v: x} // *u8 <-> extern c fn: same machine word
		}
		return lval{v: L.emit(ir.OpBitcast, st, x)}
	case "core.shader":
		return L.shaderCode(call)
	case "core.static":
		sl := call.Final[0].(*StrLit)
		name := "static." + sl.Parts[0].Lit
		if L.m.Global(name) == nil {
			sz, al := L.sizeOf(call.ConvTo)
			L.m.Globals = append(L.m.Globals, &ir.Global{Name: name, Size: max64(sz, 8), Align: max64(al, 8)})
		}
		ga := L.emit(ir.OpGlobalAddr, ir.Ptr)
		ga.Sym = name
		return lval{v: ga}
	case "core.encode":
		t := finalType(call.Final[0])
		L.callGlue("enc", t, L.placePtr(call.Final[0]), L.addrOf(call.Final[1]))
		return lval{}
	case "core.decode":
		t := call.ConvTo
		rt := call.T
		res, _ := isResult(rt)
		out := L.allocaT(rt)
		s, _ := L.sizeOf(rt)
		L.memzero(out, s)
		ok := L.callGlue("dec", t, L.ptrAdd(out, L.variantFieldOffset(res.Variant("Ok"), 0)), a(0), a(1), L.addrOf(call.Final[2]))
		bad, join := L.newBlock(), L.newBlock()
		L.branch(ok, join, bad)
		L.setBlock(bad)
		L.dropAt(L.ptrAdd(out, L.variantFieldOffset(res.Variant("Ok"), 0)), t)
		L.memzero(out, s)
		L.store(out, L.iconst(ir.I32, 1))
		L.jump(join)
		L.setBlock(join)
		return lval{v: out, agg: true, owned: true}
	case "core.serialize":
		L.callSerde(false, finalType(call.Final[1]), finalType(call.Final[0]), L.placePtr(call.Final[0]), L.addrOf(call.Final[1]))
		return lval{}
	case "core.deserialize":
		t := call.ConvTo
		rt := call.T
		res, _ := isResult(rt)
		out := L.allocaT(rt)
		s, _ := L.sizeOf(rt)
		L.memzero(out, s)
		okAt := L.ptrAdd(out, L.variantFieldOffset(res.Variant("Ok"), 0))
		ok := L.callSerde(true, finalType(call.Final[0]), t, okAt, L.addrOf(call.Final[0]))
		bad, join := L.newBlock(), L.newBlock()
		L.branch(ok, join, bad)
		L.setBlock(bad)
		L.dropAt(okAt, t)
		L.memzero(out, s)
		L.store(out, L.iconst(ir.I32, 1))
		L.jump(join)
		L.setBlock(join)
		return lval{v: out, agg: true, owned: true}
	case "core.callPtr":
		// core.callPtr(fnptr, arg) : *u8 — call a C-ABI fn(*u8) : *u8
		v := L.emit(ir.OpCallInd, ir.Ptr, a(0), a(1))
		v.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.Ptr, CABI: true}
		return lval{v: v}
	}
	L.d.Errorf(call.Pos, "internal: unknown intrinsic %s", call.Builtin)
	return lval{v: L.i64(0)}
}

// fieldsDesc is core.fields<T>(): "" unless T is a struct, else a line
// "<size> <flags>" (flags: "-", or "v" for a vtable and "p" for packed)
// and one line "<offset> <name> <type>" per field, in order. Distinct
// types are written as their base type.
func (L *Lower) fieldsDesc(t Type) string {
	st, ok := t.(*StructT)
	if !ok {
		return ""
	}
	size, _ := L.sizeOf(st)
	flags := ""
	if st.Poly {
		flags += "v"
	}
	if st.Packed {
		flags += "p"
	}
	if flags == "" {
		flags = "-"
	}
	var b strings.Builder
	fmt.Fprintf(&b, "%d %s", size, flags)
	for _, f := range st.Fields {
		fmt.Fprintf(&b, "\n%d %s %s", L.fieldOffset(st, f), f.Name, fieldsTypeName(f.Type))
	}
	return b.String()
}

func fieldsTypeName(t Type) string {
	switch v := t.(type) {
	case *DistinctT:
		return fieldsTypeName(v.Base)
	case *NullableT:
		return fieldsTypeName(v.Elem) + "?"
	}
	return t.String()
}

// ---------------- glue functions ----------------

// callGlue calls (generating on demand) a per-type helper:
// drop(p), copy(dst, src), eq(a, b) i1, hash(p) i64, fmt(sb, p, spec),
// bytes(out, p), frombytes(p, in).
func (L *Lower) callGlue(kind string, t Type, args ...*ir.Value) *ir.Value {
	f := L.glueFunc(kind, t)
	v := L.emit(ir.OpCall, f.Sig.Ret, args...)
	v.Sym = f.Name
	v.Sig = &ir.Sig{Params: f.Sig.Params, Ret: f.Sig.Ret}
	return v
}

// glueFunc returns the generated glue function of the kind for t, queueing
// its body the first time.
func (L *Lower) glueFunc(kind string, t Type) *ir.Func {
	key := kind + ":" + typeKey(t)
	f, ok := L.glue[key]
	var params []ir.Type
	ret := ir.Void
	switch kind {
	case "drop", "dropx", "hash":
		params = []ir.Type{ir.Ptr}
		if kind == "hash" {
			ret = ir.I64
		}
	case "copy", "eq", "bytes", "frombytes":
		params = []ir.Type{ir.Ptr, ir.Ptr}
		if kind == "eq" {
			ret = ir.I1
		}
	case "fmt":
		params = []ir.Type{ir.Ptr, ir.Ptr, ir.Ptr}
	case "enc":
		params = []ir.Type{ir.Ptr, ir.Ptr} // value, StrBuf
	case "dec":
		params = []ir.Type{ir.Ptr, ir.Ptr, ir.I64, ir.Ptr} // out, data, n, pos
		ret = ir.I1
	}
	if !ok {
		f = L.m.NewFunc(L.unique(kind+"."+t.String()), params, ret)
		if kind == "drop" || kind == "copy" {
			f.InlineHint = isStr(t)
		}
		L.glue[key] = f
		gf := f
		L.glueQ = append(L.glueQ, func() { L.genGlue(kind, t, gf) })
	}
	return f
}

func (L *Lower) genGlue(kind string, t Type, f *ir.Func) {
	save := L.fs
	L.fs = &lfn{f: f, b: f.Entry(), locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(f.ParamValues)}
	L.pushFrame("fn")
	p := f.ParamValues
	switch kind {
	case "drop":
		L.genDrop(t, p[0])
		L.ret(nil)
	case "dropx":
		L.genDropExact(t.(*StructT), p[0])
		L.ret(nil)
	case "copy":
		L.genCopy(t, p[0], p[1])
		L.ret(nil)
	case "eq":
		L.ret(L.genEq(t, p[0], p[1]))
	case "hash":
		L.ret(L.genHash(t, p[0]))
	case "fmt":
		L.genFmt(t, p[0], p[1], p[2])
		L.ret(nil)
	case "bytes", "frombytes":
		L.genBytes(t.(*StructT), p[0], p[1], kind == "bytes")
		L.ret(nil)
	case "enc":
		L.genEnc(t, p[0], p[1])
		L.ret(nil)
	case "dec":
		L.genDec(t, p[0], p[1], p[2], p[3])
		L.ret(L.iconst(ir.I1, 1))
	}
	L.popFrame()
	L.finishFunc()
	L.fs = save
}

// ifThen emits `if cond { body }` in the current function.
func (L *Lower) ifThen(cond *ir.Value, body func()) {
	yes, join := L.newBlock(), L.newBlock()
	L.branch(cond, yes, join)
	L.setBlock(yes)
	body()
	L.jump(join)
	L.setBlock(join)
}

// eachVariant dispatches on an enum tag.
func (L *Lower) eachVariant(e *EnumT, p *ir.Value, body func(v *Variant)) {
	tag := L.load(ir.I32, p)
	for _, vr := range e.Variants {
		vr := vr
		L.ifThen(L.icmp(ir.PredEQ, tag, L.iconst(ir.I32, int64(vr.Index))), func() { body(vr) })
	}
}

// isZeroMem tests whether the n bytes at p are all zero (a moved-out
// value). Small objects are tested inline as an OR of their words, which
// the optimizer folds when it knows the stored values.
func (L *Lower) isZeroMem(p *ir.Value, n int64) *ir.Value {
	if n <= 0 || n > 64 {
		return L.callFiVals(L.std("memIsZero"), []*ir.Value{p, L.i64(n)}).v
	}
	var acc *ir.Value
	or := func(x *ir.Value) {
		if x.Type != ir.I64 {
			x = L.emit(ir.OpZExt, ir.I64, x)
		}
		if acc == nil {
			acc = x
		} else {
			acc = L.emit(ir.OpOr, ir.I64, acc, x)
		}
	}
	off := int64(0)
	for ; off+8 <= n; off += 8 {
		or(L.load(ir.I64, L.ptrAdd(p, off)))
	}
	for ; off < n; off++ {
		or(L.load(ir.I8, L.ptrAdd(p, off)))
	}
	return L.icmp(ir.PredEQ, acc, L.i64(0))
}

func (L *Lower) genDrop(t Type, p *ir.Value) {
	switch v := t.(type) {
	case *Prim: // str
		buf := L.load(ir.Ptr, L.ptrAdd(p, 16))
		L.ifThen(L.icmp(ir.PredNE, buf, L.iconst(ir.Ptr, 0)), func() {
			old := L.rcAdd(buf, -1)
			L.ifThen(L.icmp(ir.PredEQ, old, L.i64(1)), func() {
				L.callC(L.libc("free", []ir.Type{ir.Ptr}, ir.Void), buf)
			})
		})
	case *StructT:
		if v.Poly && len(v.Subs) > 0 {
			// the value may be of a struct extending v
			L.genDropVirtual(v, p)
			return
		}
		L.genDropExact(v, p)
	case *EnumT:
		L.eachVariant(v, p, func(vr *Variant) {
			for i, f := range vr.Fields {
				L.dropAt(L.ptrAdd(p, L.variantFieldOffset(vr, i)), f.Type)
			}
		})
	case *NullableT:
		has := L.nullHas(p, t)
		L.ifThen(has, func() { L.dropAt(p, v.Elem) })
	case *TupleT:
		for i, e := range v.Elems {
			L.dropAt(L.ptrAdd(p, L.tupleOffset(v, i)), e)
		}
	case *ArrayT:
		es, _ := L.sizeOf(v.Elem)
		for i := int64(0); i < v.N; i++ {
			L.dropAt(L.ptrAdd(p, i*es), v.Elem)
		}
	case *RangedT:
		L.genDrop(v.Base, p)
	case *DistinctT:
		L.genDrop(v.Base, p)
	}
}

func (L *Lower) genCopy(t Type, dst, src *ir.Value) {
	s, _ := L.sizeOf(t)
	switch v := t.(type) {
	case *Prim: // str
		L.memcpy(dst, src, 24)
		buf := L.load(ir.Ptr, L.ptrAdd(src, 16))
		L.ifThen(L.icmp(ir.PredNE, buf, L.iconst(ir.Ptr, 0)), func() {
			L.rcAdd(buf, 1)
		})
	case *StructT:
		if v.CloneHook != nil {
			z := L.isZeroMem(src, s)
			zb, nb, join := L.newBlock(), L.newBlock(), L.newBlock()
			L.branch(z, zb, nb)
			L.setBlock(zb)
			L.memcpy(dst, src, s)
			L.jump(join)
			L.setBlock(nb)
			sh := L.fiSig(v.CloneHook)
			c := L.emit(ir.OpCall, ir.Void, dst, src)
			c.Sym = L.fnName(v.CloneHook)
			c.Sig = L.irSigOf(sh)
			L.jump(join)
			L.setBlock(join)
			return
		}
		L.memcpy(dst, src, s)
		for _, f := range v.Fields {
			if L.needsDrop(f.Type) {
				off := L.fieldOffset(v, f)
				L.copyInto(L.ptrAdd(dst, off), L.ptrAdd(src, off), f.Type)
			}
		}
	case *EnumT:
		L.memcpy(dst, src, s)
		L.eachVariant(v, src, func(vr *Variant) {
			for i, f := range vr.Fields {
				if L.needsDrop(f.Type) {
					off := L.variantFieldOffset(vr, i)
					L.copyInto(L.ptrAdd(dst, off), L.ptrAdd(src, off), f.Type)
				}
			}
		})
	case *NullableT:
		L.memcpy(dst, src, s)
		has := L.nullHas(src, t)
		L.ifThen(has, func() { L.copyInto(dst, src, v.Elem) })
	case *TupleT:
		L.memcpy(dst, src, s)
		for i, e := range v.Elems {
			if L.needsDrop(e) {
				off := L.tupleOffset(v, i)
				L.copyInto(L.ptrAdd(dst, off), L.ptrAdd(src, off), e)
			}
		}
	case *ArrayT:
		L.memcpy(dst, src, s)
		es, _ := L.sizeOf(v.Elem)
		for i := int64(0); i < v.N; i++ {
			L.copyInto(L.ptrAdd(dst, i*es), L.ptrAdd(src, i*es), v.Elem)
		}
	default:
		L.memcpy(dst, src, s)
	}
}

// genEq returns an i1 comparing values at a and b (short-circuit via a slot).
func (L *Lower) genEq(t Type, a, b *ir.Value) *ir.Value {
	res := L.alloca(1, 1)
	L.store(res, L.iconst(ir.I1, 0))
	done := L.newBlock()
	check := func(c *ir.Value) {
		next := L.newBlock()
		L.branch(c, next, done)
		L.setBlock(next)
	}
	switch v := t.(type) {
	case *StructT:
		for _, f := range v.Fields {
			off := L.fieldOffset(v, f)
			check(L.eqAt(f.Type, L.ptrAdd(a, off), L.ptrAdd(b, off)))
		}
	case *EnumT:
		ta, tb := L.load(ir.I32, a), L.load(ir.I32, b)
		check(L.icmp(ir.PredEQ, ta, tb))
		for _, vr := range v.Variants {
			if len(vr.Fields) == 0 {
				continue
			}
			vr := vr
			isV, other := L.newBlock(), L.newBlock()
			L.branch(L.icmp(ir.PredEQ, ta, L.iconst(ir.I32, int64(vr.Index))), isV, other)
			L.setBlock(isV)
			for i, f := range vr.Fields {
				off := L.variantFieldOffset(vr, i)
				check(L.eqAt(f.Type, L.ptrAdd(a, off), L.ptrAdd(b, off)))
			}
			L.store(res, L.iconst(ir.I1, 1))
			L.jump(done)
			L.setBlock(other)
		}
	case *NullableT:
		ha := L.nullHas(a, t)
		hb := L.nullHas(b, t)
		check(L.icmp(ir.PredEQ, ha, hb))
		bothNull, some := L.newBlock(), L.newBlock()
		L.branch(ha, some, bothNull)
		L.setBlock(bothNull)
		L.store(res, L.iconst(ir.I1, 1))
		L.jump(done)
		L.setBlock(some)
		check(L.eqAt(v.Elem, a, b))
	case *TupleT:
		for i, e := range v.Elems {
			off := L.tupleOffset(v, i)
			check(L.eqAt(e, L.ptrAdd(a, off), L.ptrAdd(b, off)))
		}
	case *ArrayT:
		es, _ := L.sizeOf(v.Elem)
		for i := int64(0); i < v.N; i++ {
			check(L.eqAt(v.Elem, L.ptrAdd(a, i*es), L.ptrAdd(b, i*es)))
		}
	}
	L.store(res, L.iconst(ir.I1, 1))
	L.jump(done)
	L.setBlock(done)
	return L.load(ir.I1, res)
}

func (L *Lower) genHash(t Type, p *ir.Value) *ir.Value {
	h := L.alloca(8, 8)
	L.store(h, L.i64(-3750763034362895579))
	mix := func(x *ir.Value) {
		cur := L.load(ir.I64, h)
		L.store(h, L.callFiVals(L.std("hashMix"), []*ir.Value{cur, x}).v)
	}
	switch v := t.(type) {
	case *StructT:
		for _, f := range v.Fields {
			mix(L.hashAt(f.Type, L.ptrAdd(p, L.fieldOffset(v, f))))
		}
	case *EnumT:
		tag := L.load(ir.I32, p)
		mix(L.emit(ir.OpZExt, ir.I64, tag))
		L.eachVariant(v, p, func(vr *Variant) {
			for i, f := range vr.Fields {
				mix(L.hashAt(f.Type, L.ptrAdd(p, L.variantFieldOffset(vr, i))))
			}
		})
	case *NullableT:
		has := L.nullHas(p, t)
		L.ifThen(has, func() { mix(L.hashAt(v.Elem, p)) })
	case *TupleT:
		for i, e := range v.Elems {
			mix(L.hashAt(e, L.ptrAdd(p, L.tupleOffset(v, i))))
		}
	case *ArrayT:
		es, _ := L.sizeOf(v.Elem)
		for i := int64(0); i < v.N; i++ {
			mix(L.hashAt(v.Elem, L.ptrAdd(p, i*es)))
		}
	}
	return L.load(ir.I64, h)
}

func (L *Lower) genFmt(t Type, sb, p, spec *ir.Value) {
	write := L.method(L.strbufType(), "write")
	puts := func(s string) { L.callFiVals(write, []*ir.Value{sb, L.strLit(s)}) }
	switch v := t.(type) {
	case *StructT:
		if v.FormatHook != nil {
			L.callFiVals(v.FormatHook, []*ir.Value{p, sb, spec})
			return
		}
		puts(v.Name + " { ")
		first := true
		for _, f := range v.Fields {
			if f.Priv {
				continue
			}
			if !first {
				puts(", ")
			}
			first = false
			puts(f.Name + ": ")
			L.fmtInto(sb, f.Type, L.ptrAdd(p, L.fieldOffset(v, f)), spec, true)
		}
		puts(" }")
	case *EnumT:
		if !v.HasPayload() {
			tag := L.load(ir.I32, p)
			for _, vr := range v.Variants {
				vr := vr
				L.ifThen(L.icmp(ir.PredEQ, tag, L.iconst(ir.I32, int64(vr.Index))), func() { puts(vr.Name) })
			}
			return
		}
		L.eachVariant(v, p, func(vr *Variant) {
			if vr.From != nil {
				L.fmtInto(sb, vr.Fields[0].Type, L.ptrAdd(p, L.variantFieldOffset(vr, 0)), spec, true)
				return
			}
			label := vr.Name
			if !v.IsResult {
				label = v.Decl.Name + "." + vr.Name
			}
			puts(label)
			if len(vr.Fields) > 0 {
				puts("(")
				for i, f := range vr.Fields {
					if i > 0 {
						puts(", ")
					}
					L.fmtInto(sb, f.Type, L.ptrAdd(p, L.variantFieldOffset(vr, i)), spec, true)
				}
				puts(")")
			}
		})
	case *NullableT:
		has := L.nullHas(p, t)
		yes, no, join := L.newBlock(), L.newBlock(), L.newBlock()
		L.branch(has, yes, no)
		L.setBlock(yes)
		L.fmtInto(sb, v.Elem, p, spec, false)
		L.jump(join)
		L.setBlock(no)
		puts("null")
		L.jump(join)
		L.setBlock(join)
	case *TupleT:
		puts("(")
		for i, e := range v.Elems {
			if i > 0 {
				puts(", ")
			}
			L.fmtInto(sb, e, L.ptrAdd(p, L.tupleOffset(v, i)), spec, true)
		}
		puts(")")
	case *ArrayT:
		if v.Elem == Type(tU8) {
			L.callFiVals(L.std("fmtBytes"), []*ir.Value{sb, p, L.i64(v.N), spec})
			return
		}
		puts("[")
		es, _ := L.sizeOf(v.Elem)
		for i := int64(0); i < v.N; i++ {
			if i > 0 {
				puts(", ")
			}
			L.fmtInto(sb, v.Elem, L.ptrAdd(p, i*es), spec, true)
		}
		puts("]")
	default:
		L.fmtInto(sb, t, p, spec, false)
	}
}

// genBytes encodes (or decodes) a packed struct with its byte order.
func (L *Lower) genBytes(st *StructT, a, b *ir.Value, enc bool) {
	// enc: a = out bytes, b = struct ptr; dec: a = struct ptr, b = in bytes
	var walk func(t Type, off int64)
	walk = func(t Type, off int64) {
		switch v := t.(type) {
		case *StructT:
			for _, f := range v.Fields {
				walk(f.Type, off+L.fieldOffset(v, f))
			}
			return
		case *ArrayT:
			es, _ := L.sizeOf(v.Elem)
			for i := int64(0); i < v.N; i++ {
				walk(v.Elem, off+i*es)
			}
			return
		}
		sc, ok := L.scalarOf(t)
		if !ok {
			return
		}
		if sc == ir.I1 {
			sc = ir.I8
		}
		swap := st.Endian == "be" // x86-64 is little-endian
		if enc {
			x := L.load(sc, L.ptrAdd(b, off))
			if swap {
				x = L.bswap(x)
			}
			L.store(L.ptrAdd(a, off), x)
		} else {
			x := L.load(sc, L.ptrAdd(b, off))
			if swap {
				x = L.bswap(x)
			}
			L.store(L.ptrAdd(a, off), x)
		}
	}
	walk(st, 0)
}

// bswap reverses the bytes of a scalar.
func (L *Lower) bswap(v *ir.Value) *ir.Value {
	t := v.Type
	n := t.Size()
	if n <= 1 {
		return v
	}
	it := t
	switch t {
	case ir.F32:
		it = ir.I32
	case ir.F64:
		it = ir.I64
	}
	x := v
	if it != t {
		x = L.emit(ir.OpBitcast, it, v)
	}
	var res *ir.Value
	for i := int64(0); i < n; i++ {
		// byte i moves to position n-1-i
		b := L.emit(ir.OpAnd, it, L.emit(ir.OpLShr, it, x, L.iconst(it, 8*i)), L.iconst(it, 0xff))
		b = L.emit(ir.OpShl, it, b, L.iconst(it, 8*(n-1-i)))
		if res == nil {
			res = b
		} else {
			res = L.emit(ir.OpOr, it, res, b)
		}
	}
	if it != t {
		res = L.emit(ir.OpBitcast, t, res)
	}
	return res
}

// ---------------- generated binary encoding ----------------
//
// Packed structs: their exact bytes (with their declared byte order).
// Scalars: little-endian, fixed width (bool 1 byte, char 4).
// str: u32 length + bytes. List<T>: u32 count + elements.
// Structs/tuples/arrays: fields in order. Enums: i32 tag + payload.
// T?: one byte (0/1) + value.

func (L *Lower) encBytes(sb, p *ir.Value, n int64) {
	wb := L.method(L.strbufType(), "writeBytes")
	L.callFiVals(wb, []*ir.Value{sb, p, L.i64(n)})
}

func (L *Lower) genEnc(t Type, v, sb *ir.Value) {
	if st, ok := L.scalarOf(t); ok {
		if st == ir.I1 {
			tmp := L.alloca(1, 1)
			L.store(tmp, L.emit(ir.OpZExt, ir.I8, L.load(ir.I1, v)))
			L.encBytes(sb, tmp, 1)
			return
		}
		L.encBytes(sb, v, st.Size())
		return
	}
	switch x := t.(type) {
	case *Prim: // str
		n := L.load(ir.I64, L.ptrAdd(v, 8))
		tmp := L.alloca(4, 4)
		L.store(tmp, L.emit(ir.OpTrunc, ir.I32, n))
		L.encBytes(sb, tmp, 4)
		wb := L.method(L.strbufType(), "writeBytes")
		L.callFiVals(wb, []*ir.Value{sb, L.load(ir.Ptr, v), n})
	case *StructT:
		if x.Packed {
			tmp := L.alloca(x.Size, 1)
			L.callGlue("bytes", x, tmp, v)
			L.encBytes(sb, tmp, x.Size)
			return
		}
		if x.Decl == L.c.listDecl {
			el := x.Args[0]
			es, _ := L.sizeOf(el)
			data := L.load(ir.Ptr, v)
			n := L.load(ir.I64, L.ptrAdd(v, 8))
			tmp := L.alloca(4, 4)
			L.store(tmp, L.emit(ir.OpTrunc, ir.I32, n))
			L.encBytes(sb, tmp, 4)
			iv := L.alloca(8, 8)
			L.store(iv, L.i64(0))
			head, body, done := L.newBlock(), L.newBlock(), L.newBlock()
			L.jump(head)
			L.setBlock(head)
			L.branch(L.icmp(ir.PredSLT, L.load(ir.I64, iv), n), body, done)
			L.setBlock(body)
			i := L.load(ir.I64, iv)
			L.callGlue("enc", el, L.emit(ir.OpPtrAdd, ir.Ptr, data, L.emit(ir.OpMul, ir.I64, i, L.i64(es))), sb)
			L.store(iv, L.emit(ir.OpAdd, ir.I64, i, L.i64(1)))
			L.jump(head)
			L.setBlock(done)
			return
		}
		for _, f := range x.Fields {
			L.callGlue("enc", f.Type, L.ptrAdd(v, L.fieldOffset(x, f)), sb)
		}
	case *EnumT:
		L.encBytes(sb, v, 4)
		L.eachVariant(x, v, func(vr *Variant) {
			for i, f := range vr.Fields {
				L.callGlue("enc", f.Type, L.ptrAdd(v, L.variantFieldOffset(vr, i)), sb)
			}
		})
	case *NullableT:
		// the wire format keeps its flag byte for niche nullables too
		has := L.nullHas(v, t)
		hp := L.alloca(1, 1)
		L.store(hp, L.emit(ir.OpZExt, ir.I8, has))
		L.encBytes(sb, hp, 1)
		L.ifThen(has, func() { L.callGlue("enc", x.Elem, v, sb) })
	case *TupleT:
		for i, e := range x.Elems {
			L.callGlue("enc", e, L.ptrAdd(v, L.tupleOffset(x, i)), sb)
		}
	case *ArrayT:
		es, _ := L.sizeOf(x.Elem)
		for i := int64(0); i < x.N; i++ {
			L.callGlue("enc", x.Elem, L.ptrAdd(v, i*es), sb)
		}
	}
}

// decTake checks that k bytes remain and returns their address, advancing
// pos; on shortage it returns false from the glue function.
func (L *Lower) decTake(data, n, pos *ir.Value, k int64) *ir.Value {
	cur := L.load(ir.I64, pos)
	end := L.emit(ir.OpAdd, ir.I64, cur, L.i64(k))
	bad, ok := L.newBlock(), L.newBlock()
	L.branch(L.icmp(ir.PredSGT, end, n), bad, ok)
	L.setBlock(bad)
	L.ret(L.iconst(ir.I1, 0))
	L.setBlock(ok)
	L.store(pos, end)
	return L.emit(ir.OpPtrAdd, ir.Ptr, data, cur)
}

func (L *Lower) decSub(t Type, out, data, n, pos *ir.Value) {
	ok := L.callGlue("dec", t, out, data, n, pos)
	bad, good := L.newBlock(), L.newBlock()
	L.branch(ok, good, bad)
	L.setBlock(bad)
	L.ret(L.iconst(ir.I1, 0))
	L.setBlock(good)
}

func (L *Lower) genDec(t Type, out, data, n, pos *ir.Value) {
	if st, ok := L.scalarOf(t); ok {
		if st == ir.I1 {
			p := L.decTake(data, n, pos, 1)
			b := L.load(ir.I8, p)
			L.store(out, L.icmp(ir.PredNE, b, L.iconst(ir.I8, 0)))
			return
		}
		p := L.decTake(data, n, pos, st.Size())
		L.memcpy(out, p, st.Size())
		return
	}
	switch x := t.(type) {
	case *Prim: // str
		lp := L.decTake(data, n, pos, 4)
		ln := L.emit(ir.OpZExt, ir.I64, L.load(ir.I32, lp))
		cur := L.load(ir.I64, pos)
		end := L.emit(ir.OpAdd, ir.I64, cur, ln)
		bad, ok := L.newBlock(), L.newBlock()
		L.branch(L.icmp(ir.PredSGT, end, n), bad, ok)
		L.setBlock(bad)
		L.ret(L.iconst(ir.I1, 0))
		L.setBlock(ok)
		L.store(pos, end)
		s := L.callFiVals(L.std("strFromBytes"), []*ir.Value{L.emit(ir.OpPtrAdd, ir.Ptr, data, cur), ln})
		L.memcpy(out, s.v, 24)
	case *StructT:
		if x.Packed {
			p := L.decTake(data, n, pos, x.Size)
			L.callGlue("frombytes", x, out, p)
			return
		}
		L.setVtable(out, x)
		if x.Decl == L.c.listDecl {
			el := x.Args[0]
			es, _ := L.sizeOf(el)
			lp := L.decTake(data, n, pos, 4)
			cnt := L.emit(ir.OpZExt, ir.I64, L.load(ir.I32, lp))
			// List.withCapacity then decode elements in place
			wc := L.c.staticCands(x, "withCapacity")
			var fi *FuncInst
			for _, cd := range wc {
				fi = L.c.instFn(cd.fd, cd.env, x, cd.fd.Pos)
			}
			L.c.drain()
			lst := L.callFiVals(fi, []*ir.Value{cnt})
			L.memcpy(out, lst.v, 24)
			buf := L.load(ir.Ptr, out)
			iv := L.alloca(8, 8)
			L.store(iv, L.i64(0))
			head, body, done := L.newBlock(), L.newBlock(), L.newBlock()
			L.jump(head)
			L.setBlock(head)
			L.branch(L.icmp(ir.PredSLT, L.load(ir.I64, iv), cnt), body, done)
			L.setBlock(body)
			i := L.load(ir.I64, iv)
			L.decSub(el, L.emit(ir.OpPtrAdd, ir.Ptr, buf, L.emit(ir.OpMul, ir.I64, i, L.i64(es))), data, n, pos)
			i2 := L.emit(ir.OpAdd, ir.I64, i, L.i64(1))
			L.store(iv, i2)
			L.store(L.ptrAdd(out, 8), i2) // count grows as elements decode
			L.jump(head)
			L.setBlock(done)
			return
		}
		for _, f := range x.Fields {
			L.decSub(f.Type, L.ptrAdd(out, L.fieldOffset(x, f)), data, n, pos)
		}
	case *EnumT:
		p := L.decTake(data, n, pos, 4)
		tag := L.load(ir.I32, p)
		L.store(out, tag)
		bad, ok := L.newBlock(), L.newBlock()
		L.branch(L.icmp(ir.PredUGE, tag, L.iconst(ir.I32, int64(len(x.Variants)))), bad, ok)
		L.setBlock(bad)
		L.ret(L.iconst(ir.I1, 0))
		L.setBlock(ok)
		L.eachVariant(x, out, func(vr *Variant) {
			for i, f := range vr.Fields {
				L.decSub(f.Type, L.ptrAdd(out, L.variantFieldOffset(vr, i)), data, n, pos)
			}
		})
	case *NullableT:
		p := L.decTake(data, n, pos, 1)
		has := L.icmp(ir.PredNE, L.load(ir.I8, p), L.iconst(ir.I8, 0))
		if nicheNullable(t) {
			L.store(out, L.iconst(ir.Ptr, 0)) // null unless the value follows
		} else {
			L.store(L.ptrAdd(out, L.nullableHasOff(t)), has)
		}
		L.ifThen(has, func() { L.decSub(x.Elem, out, data, n, pos) })
	case *TupleT:
		for i, e := range x.Elems {
			L.decSub(e, L.ptrAdd(out, L.tupleOffset(x, i)), data, n, pos)
		}
	case *ArrayT:
		es, _ := L.sizeOf(x.Elem)
		for i := int64(0); i < x.N; i++ {
			L.decSub(x.Elem, L.ptrAdd(out, i*es), data, n, pos)
		}
	}
}
