package compiler

import (
	"sort"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// ---------------- frames & cleanup ----------------

func (L *Lower) pushFrame(kind string) *lframe {
	f := &lframe{kind: kind}
	L.fs.frames = append(L.fs.frames, f)
	return f
}

func (L *Lower) popFrame() *lframe {
	f := L.fs.frames[len(L.fs.frames)-1]
	L.fs.frames = L.fs.frames[:len(L.fs.frames)-1]
	return f
}

func (L *Lower) scopeFrame() *lframe {
	for i := len(L.fs.frames) - 1; i >= 0; i-- {
		if k := L.fs.frames[i].kind; k == "scope" || k == "fn" {
			return L.fs.frames[i]
		}
	}
	return nil
}

// addDrop schedules ptr (of type t) to be dropped when the scope exits.
func (L *Lower) addDrop(ptr *ir.Value, t Type) {
	if !L.needsDrop(t) {
		return
	}
	f := L.scopeFrame()
	f.actions = append(f.actions, laction{ptr: ptr, t: t})
}

// registerTemp schedules an owned temporary to be dropped at statement end.
func (L *Lower) registerTemp(ptr *ir.Value, t Type) {
	if !L.needsDrop(t) {
		return
	}
	for i := len(L.fs.frames) - 1; i >= 0; i-- {
		if f := L.fs.frames[i]; f.kind == "temps" {
			f.temps = append(f.temps, ltemp{ptr, t})
			return
		}
	}
	// no statement frame: drop it at function scope
	L.addDrop(ptr, t)
}

func (L *Lower) runActions(f *lframe) {
	for j := len(f.actions) - 1; j >= 0; j-- {
		a := f.actions[j]
		if a.defer_ != nil {
			L.stmt(a.defer_)
		} else {
			L.dropAt(a.ptr, a.t)
		}
	}
}

// exitTo emits cleanup for frames [stop, top] (innermost first) and then
// finish(), which must terminate the block.
func (L *Lower) exitTo(stop int, finish func()) {
	for i := len(L.fs.frames) - 1; i >= stop; i-- {
		f := L.fs.frames[i]
		switch f.kind {
		case "temps":
			stub, next := L.newBlock(), L.newBlock()
			L.jump(stub)
			f.stubs = append(f.stubs, lstub{stub, next})
			L.setBlock(next)
		case "scope", "fn":
			// defers may themselves use frames; run them with the frame stack
			// truncated to this level so their early exits are not possible
			// (the checker forbids return/break/? inside defer).
			saved := L.fs.frames
			L.fs.frames = saved[: i+1 : i+1] // cap: frames the defer pushes must not overwrite saved ones
			L.runActions(f)
			L.fs.frames = saved
		}
	}
	finish()
}

// stmtFrame runs gen inside a statement temps frame.
func (L *Lower) stmtFrame(gen func()) { L.tempsFrame(gen, false) }

// scopeTempsFrame is stmtFrame whose temporaries, once gen has finished,
// live until the enclosing scope exits instead of being dropped at once:
// for the iterator of a for loop, which may read them (`for x in f().iter()`).
func (L *Lower) scopeTempsFrame(gen func()) { L.tempsFrame(gen, true) }

func (L *Lower) tempsFrame(gen func(), keep bool) {
	f := L.pushFrame("temps")
	f.startB = L.blk()
	f.startIdx = len(f.startB.Values)
	allocaBefore := L.fs.allocaAt
	gen()
	L.popFrame()
	if len(f.temps) == 0 && len(f.stubs) == 0 {
		return
	}
	// zero-initialize temps at statement start so early exits may drop them
	idx := f.startIdx
	if f.startB == L.fs.f.Entry() {
		idx += L.fs.allocaAt - allocaBefore
	}
	for _, t := range f.temps {
		s, _ := L.sizeOf(t.t)
		zero := L.fs.f.NewValue(ir.OpConst, ir.I8)
		n := L.fs.f.NewValue(ir.OpConst, ir.I64)
		n.AuxInt = s
		ms := L.fs.f.NewValue(ir.OpMemset, ir.Void, t.ptr, zero, n)
		zero.Pos, n.Pos, ms.Pos = L.fs.pos, L.fs.pos, L.fs.pos
		f.startB.InsertAt(idx, zero)
		f.startB.InsertAt(idx+1, n)
		f.startB.InsertAt(idx+2, ms)
	}
	for _, t := range f.temps {
		if keep {
			L.addDrop(t.ptr, t.t)
		} else {
			L.dropAt(t.ptr, t.t)
		}
	}
	saved := L.fs.b
	for _, st := range f.stubs {
		L.setBlock(st.b)
		for _, t := range f.temps {
			L.dropAt(t.ptr, t.t)
		}
		L.jump(st.next)
	}
	L.fs.b = saved
}

// ---------------- functions ----------------

func (L *Lower) newFn(name string, sh sigShape) *ir.Func {
	f := L.m.NewFunc(name, sh.params, sh.ret)
	return f
}

func (L *Lower) genFunc(fi *FuncInst) {
	fd := fi.Decl
	name := L.fnName(fi)
	if fd.ExternC {
		sig := L.cSig(L.externParams(fi), fi.Ret, false)
		f := L.m.Import(name, sig, fd.Lib)
		if isNever(fi.Ret) {
			f.NoReturn = true
		}
		L.fnIR[fi] = f
		return
	}
	if fd.Virtual && fd.Body == nil && fi.Checked {
		L.genRequiredStub(fi, name)
		return
	}
	if fi.Body == nil || !fi.Checked {
		L.fnIR[fi] = nil
		return
	}
	var f *ir.Func
	var sh sigShape
	if fd.ExportC {
		var ps []Type
		for _, p := range fi.PTypes {
			ps = append(ps, p.Type)
		}
		sig := L.cSig(ps, fi.Ret, false)
		params := sig.Params
		if sig.RetStruct {
			// a small struct result: the body writes it to a buffer, the
			// last IR parameter, which the backend returns in registers
			params = append(append([]ir.Type{}, params...), ir.Ptr)
		}
		f = L.m.NewFunc(name, params, sig.Ret)
		f.Sig = sig
		f.Linkage = ir.LinkExport
		f.ABI = ir.ABIC
		sh = sigShape{params: params, ret: sig.Ret, sret: sig.RetMem}
	} else {
		sh = L.fiSig(fi)
		f = L.newFn(name, sh)
	}
	if isNever(fi.Ret) {
		f.NoReturn = true
	}
	L.fnIR[fi] = f
	save := L.fs
	L.fs = &lfn{f: f, b: f.Entry(), ctx: fi.Ctx, ret: fi.Ret, locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(f.ParamValues), inst: fi}
	f.Pos = L.irPos(fd.Pos)
	L.fs.pos = f.Pos
	L.pushFrame("fn")
	pi := 0
	if !fd.ExportC {
		// the result slot and owned copies of aggregate arguments are the
		// callee's alone (callFiVals passes fresh temporaries)
		f.NoAlias = make([]bool, len(f.ParamValues))
	}
	if sh.sret {
		L.fs.sret = f.ParamValues[0]
		if f.NoAlias != nil {
			f.NoAlias[0] = true
		}
		pi++
	}
	if f.Sig != nil && f.Sig.RetStruct && len(f.Params) == len(f.Sig.Params)+1 {
		L.fs.sret = f.ParamValues[len(f.Params)-1]
	}
	nparam := 0
	bindParam := func(s *Symbol, t Type, mode ParamMode) {
		pv := f.ParamValues[pi]
		pi++
		nparam++
		if mode != PCopy {
			L.fs.locals[s] = pv // pointer to caller's place
			L.addVar(s, t, pv, true, nparam)
			return
		}
		if st, ok := L.scalarOf(t); ok {
			st = voidParam(st)
			slot := L.alloca(st.Size(), st.Size())
			L.store(slot, pv)
			L.fs.locals[s] = slot
			L.addVar(s, t, slot, false, nparam)
			return
		}
		// owned aggregate in caller-provided memory
		if f.NoAlias != nil {
			f.NoAlias[pi-1] = true
		}
		L.fs.locals[s] = pv
		L.addVar(s, t, pv, true, nparam)
		L.addDrop(pv, t)
	}
	if fd.HasSelf {
		bindParam(fi.SelfSym, fi.Self, fd.SelfMode)
	}
	for i, p := range fi.Params {
		bindParam(p, fi.PTypes[i].Type, fi.PTypes[i].Mode)
	}
	L.genBody(fi.Body, fi.Ret)
	L.popFrame()
	L.finishFunc()
	L.fs = save
	if fd.Attrs != nil {
		for _, a := range fd.Attrs {
			if a.Name == "inline" {
				f.InlineHint = true
			}
			if a.Name == "noinline" {
				f.NoInline = true
			}
		}
	}
}

func (L *Lower) genBody(body Expr, ret Type) {
	if b, ok := body.(*Block); ok {
		for _, s := range b.Stmts {
			L.stmt(s)
		}
		if b.Tail != nil {
			L.returnExpr(b.Tail)
			return
		}
		if b.Diverges {
			L.unreachable()
			return
		}
		L.exitTo(0, func() { L.retDefault() })
		return
	}
	L.returnExpr(body)
}

// retDefault returns from a function that fell off its end (void, or
// void ! E which returns Ok).
func (L *Lower) retDefault() {
	if L.fs.b == nil {
		return
	}
	if L.fs.sret != nil {
		// zero = Ok for void ! E, null for T?
		s, _ := L.sizeOf(L.fs.ret)
		L.memzero(L.fs.sret, s)
	}
	b := L.fs.b
	b.Kind = ir.BlockRet
	b.Pos = L.fs.pos
	if L.fs.f.Ret != ir.Void {
		b.SetControl(L.zeroScalar(L.fs.f.Ret))
	}
	L.fs.b = nil
}

func (L *Lower) zeroScalar(t ir.Type) *ir.Value {
	if t.IsFloat() {
		return L.fconst(t, 0)
	}
	return L.iconst(t, 0)
}

func (L *Lower) ret(v *ir.Value) {
	if L.fs.b == nil {
		return
	}
	b := L.fs.b
	b.Kind = ir.BlockRet
	b.Pos = L.fs.pos
	if v != nil && L.fs.f.Ret != ir.Void {
		b.SetControl(v)
	}
	L.fs.b = nil
}

// returnExpr evaluates e as the function result and returns.
func (L *Lower) returnExpr(e Expr) {
	t := finalType(e)
	if isNever(e.Ty()) {
		L.stmtFrame(func() { L.discard(e) })
		L.unreachable()
		return
	}
	ret := L.fs.ret
	if isVoid(ret) || (isVoid(t) && L.fs.sret == nil) {
		L.stmtFrame(func() { L.discard(e) })
		L.exitTo(0, func() { L.retDefault() })
		return
	}
	if L.fs.sret != nil {
		if isVoid(t) {
			// void ! E with a void tail
			L.stmtFrame(func() { L.discard(e) })
			L.exitTo(0, func() { L.retDefault() })
			return
		}
		L.stmtFrame(func() { L.storeMoveLocal(L.fs.sret, e) })
		L.exitTo(0, func() { L.ret(nil) })
		return
	}
	var v *ir.Value
	L.stmtFrame(func() { v = L.scalar(e) })
	L.exitTo(0, func() { L.ret(v) })
}

// ---------------- statements ----------------

func (L *Lower) stmt(s Stmt) {
	L.setPos(s.spos())
	switch v := s.(type) {
	case *LetStmt:
		L.letStmt(v)
	case *AssignStmt:
		L.assignStmt(v)
	case *ExprStmt:
		L.exprStmt(v.X)
	case *ReturnStmt:
		if v.X == nil {
			L.exitTo(0, func() { L.retDefault() })
			return
		}
		L.returnExpr(v.X)
	case *BreakStmt:
		li := L.loopIndex()
		target := L.fs.frames[li].brk
		L.exitTo(li+1, func() { L.jump(target) })
	case *ContinueStmt:
		li := L.loopIndex()
		target := L.fs.frames[li].cont
		L.exitTo(li+1, func() { L.jump(target) })
	case *DeferStmt:
		f := L.scopeFrame()
		f.actions = append(f.actions, laction{defer_: v.S})
	case *WhileStmt:
		L.whileStmt(v)
	case *ForStmt:
		if v.Parallel {
			L.parFor(v)
		} else {
			L.forStmt(v)
		}
	case *AssertStmt:
	}
}

func (L *Lower) loopIndex() int {
	for i := len(L.fs.frames) - 1; i >= 0; i-- {
		if L.fs.frames[i].kind == "loop" {
			return i
		}
	}
	return 0
}

// localSlot allocates storage for a local symbol.
func (L *Lower) localSlot(s *Symbol) *ir.Value {
	p := L.allocaT(s.Type)
	L.fs.locals[s] = p
	L.addVar(s, s.Type, p, false, 0)
	return p
}

func (L *Lower) letStmt(v *LetStmt) {
	if len(v.Syms) > 0 {
		tt := finalType(v.X)
		tup := tt.(*TupleT)
		tmp := L.allocaT(tup)
		L.stmtFrame(func() { L.storeMove(tmp, v.X) })
		for i, s := range v.Syms {
			L.fs.locals[s] = L.ptrAdd(tmp, L.tupleOffset(tup, i))
			L.addVar(s, s.Type, L.fs.locals[s], true, 0)
			L.addDrop(L.fs.locals[s], s.Type)
		}
		return
	}
	s := v.Sym
	slot := L.localSlot(s)
	if v.X == nil {
		sz, _ := L.sizeOf(s.Type)
		L.memzero(slot, sz)
		L.addDrop(slot, s.Type)
		return
	}
	L.stmtFrame(func() { L.storeMove(slot, v.X) })
	L.addDrop(slot, s.Type)
}

func (L *Lower) assignStmt(v *AssignStmt) {
	lt := v.L.Ty()
	L.stmtFrame(func() {
		if v.Op == "=" {
			if L.isAgg(lt) {
				src := L.ownedPtr(v.R)
				dst := L.addrOf(v.L)
				L.replaceAt(dst, src, lt)
			} else {
				val := L.scalar(v.R)
				dst := L.addrOf(v.L)
				L.store(dst, val)
			}
			return
		}
		op := v.Op[:len(v.Op)-1]
		if fi, ok := opAssignMethods[v.Pos]; ok {
			dst := L.addrOf(v.L)
			var recv *ir.Value
			if fi.Decl.SelfMode == PCopy {
				recv = L.copyValue(dst, lt)
			} else {
				recv = dst
			}
			res := L.callFiVals(fi, []*ir.Value{recv, L.argVal(v.R, fi.PTypes[0].Mode, fi.PTypes[0].Type)})
			if L.isAgg(lt) {
				L.replaceAt(dst, res.v, lt)
			} else {
				L.store(dst, res.v)
			}
			return
		}
		dst := L.addrOf(v.L)
		st, _ := L.scalarOf(lt)
		cur := L.load(st, dst)
		r := L.scalar(v.R)
		res := L.arith(op, underRanged(lt), cur, r, v.Pos)
		if rt, ok := lt.(*RangedT); ok {
			res = L.rangedCheck(rt, res, underRanged(lt))
		}
		L.store(dst, res)
	})
}

// replaceAt drops the value of type t at dst and moves the owned value at
// src there. A struct with virtual methods at dst may be of a struct
// extending t (dst is a ref parameter, self or a shared object): its t
// part is replaced and it stays what it is, keeping its vtable.
func (L *Lower) replaceAt(dst, src *ir.Value, t Type) {
	s, _ := L.sizeOf(t)
	if st, ok := t.(*StructT); ok && st.Poly {
		if L.needsDrop(t) {
			L.callGlue("dropx", st, dst)
		}
		L.memcpy(L.ptrAdd(dst, 8), L.ptrAdd(src, 8), s-8)
		return
	}
	L.dropAt(dst, t)
	L.memcpy(dst, src, s)
}

func (L *Lower) exprStmt(e Expr) {
	switch v := e.(type) {
	case *IfExpr:
		L.ifInto(v, nil)
		return
	case *MatchExpr:
		L.matchInto(v, nil)
		return
	case *Block:
		L.blockInto(v, nil)
		return
	case *UnsafeExpr:
		L.blockInto(v.Body, nil)
		return
	case *Spawn:
		// an unbound task belongs to the enclosing scope
		t := v.T
		slot := L.allocaT(t)
		L.stmtFrame(func() { L.storeMove(slot, v) })
		L.addDrop(slot, t)
		return
	}
	L.stmtFrame(func() { L.discard(e) })
}

// blockInto lowers a block; if dst != nil its tail value is moved there.
func (L *Lower) blockInto(b *Block, dst *ir.Value) {
	L.pushFrame("scope")
	for _, s := range b.Stmts {
		L.stmt(s)
	}
	if b.Tail != nil {
		if dst != nil && !isNever(b.Tail.Ty()) && !isVoid(finalType(b.Tail)) {
			L.stmtFrame(func() { L.storeMoveLocal(dst, b.Tail) })
		} else {
			L.exprStmt(b.Tail)
		}
	}
	f := L.popFrame()
	if L.fs.b != nil {
		L.runActions(f)
	}
}

// branchInto stores the value of a match arm's or if branch's block in dst.
// A block whose value converts to the whole expression's type (an error
// value into a result, a T into a T?) goes through storeMove, which applies
// the conversion: blockInto alone would store the unconverted value (#22).
func (L *Lower) branchInto(b *Block, dst *ir.Value) {
	if dst != nil && b.Conv() != nil && b.Conv() != b.Ty() {
		L.storeMove(dst, b)
		return
	}
	L.blockInto(b, dst)
}

func (L *Lower) ifInto(v *IfExpr, dst *ir.Value) {
	var c *ir.Value
	L.stmtFrame(func() { c = L.scalar(v.Cond) })
	thenB, elseB, join := L.newBlock(), L.newBlock(), L.newBlock()
	L.branch(c, thenB, elseB)
	L.setBlock(thenB)
	L.branchInto(v.Then, dst)
	L.jump(join)
	L.setBlock(elseB)
	if v.Else != nil {
		switch el := v.Else.(type) {
		case *Block:
			L.branchInto(el, dst)
		case *IfExpr:
			L.ifInto(el, dst)
		}
	}
	L.jump(join)
	L.setBlock(join)
	if len(join.Preds) == 0 {
		L.fs.b = nil
		join.Kind = ir.BlockUnreachable
	}
}

// ---------------- loops ----------------

func (L *Lower) loopFrame(brk, cont *ir.Block) *lframe {
	f := L.pushFrame("loop")
	f.brk, f.cont = brk, cont
	return f
}

func (L *Lower) whileStmt(v *WhileStmt) {
	head, body, cont, exit := L.newBlock(), L.newBlock(), L.newBlock(), L.newBlock()
	L.jump(head)
	L.setBlock(head)
	if bl, ok := v.Cond.(*BoolLit); ok && bl.Val {
		L.jump(body)
	} else {
		var c *ir.Value
		L.stmtFrame(func() { c = L.scalar(v.Cond) })
		L.branch(c, body, exit)
	}
	L.setBlock(body)
	L.loopFrame(exit, cont)
	L.blockInto(v.Body, nil)
	L.jump(cont)
	L.popFrame()
	L.setBlock(cont)
	L.setPos(v.Pos)
	L.jump(head)
	L.setBlock(exit)
	if len(exit.Preds) == 0 {
		L.fs.b = nil
	}
}

func (L *Lower) icmp(p ir.Pred, a, b *ir.Value) *ir.Value {
	v := L.emit(ir.OpICmp, ir.I1, a, b)
	v.AuxInt = int64(p)
	return v
}

func (L *Lower) fcmp(p ir.Pred, a, b *ir.Value) *ir.Value {
	v := L.emit(ir.OpFCmp, ir.I1, a, b)
	v.AuxInt = int64(p)
	return v
}

func (L *Lower) forStmt(v *ForStmt) {
	it := v.Iters[0]
	L.pushFrame("scope")
	body, cont, exit := L.newBlock(), L.newBlock(), L.newBlock()
	switch v.How {
	case "range":
		re := it.X.(*RangeExpr)
		et := v.Elem
		st, _ := L.scalarOf(et)
		var lo, hi *ir.Value
		L.stmtFrame(func() { lo = L.scalar(re.Lo); hi = L.scalar(re.Hi) })
		ivar := L.alloca(st.Size(), st.Size())
		L.fs.locals[it.Sym] = ivar
		L.addVar(it.Sym, et, ivar, false, 0)
		L.store(ivar, lo)
		signed := isSigned(et) || kindOf(numBase(et)) == KChar && false
		lt, le := ir.PredULT, ir.PredULE
		if signed {
			lt, le = ir.PredSLT, ir.PredSLE
		}
		var idxVar *ir.Value
		if v.IndexSym != nil {
			idxVar = L.alloca(8, 8)
			L.fs.locals[v.IndexSym] = idxVar
			L.addVar(v.IndexSym, tI64, idxVar, false, 0)
			L.store(idxVar, L.i64(0))
		}
		if re.Inclusive {
			L.branch(L.icmp(le, lo, hi), body, exit)
		} else {
			head := L.newBlock()
			L.jump(head)
			L.setBlock(head)
			cur := L.load(st, ivar)
			L.branch(L.icmp(lt, cur, hi), body, exit)
			// cont increments then goes back to head
			L.setBlock(body)
			L.loopFrame(exit, cont)
			L.blockInto(v.Body, nil)
			L.jump(cont)
			L.popFrame()
			L.setBlock(cont)
			L.setPos(v.Pos)
			c2 := L.load(st, ivar)
			L.store(ivar, L.emit(ir.OpAdd, st, c2, L.iconst(st, 1)))
			if idxVar != nil {
				L.store(idxVar, L.emit(ir.OpAdd, ir.I64, L.load(ir.I64, idxVar), L.i64(1)))
			}
			L.jump(head)
			break
		}
		L.setBlock(body)
		L.loopFrame(exit, cont)
		L.blockInto(v.Body, nil)
		L.jump(cont)
		L.popFrame()
		L.setBlock(cont)
		L.setPos(v.Pos)
		c2 := L.load(st, ivar)
		next := L.newBlock()
		L.branch(L.icmp(ir.PredEQ, c2, hi), exit, next)
		L.setBlock(next)
		L.store(ivar, L.emit(ir.OpAdd, st, c2, L.iconst(st, 1)))
		if idxVar != nil {
			L.store(idxVar, L.emit(ir.OpAdd, ir.I64, L.load(ir.I64, idxVar), L.i64(1)))
		}
		L.jump(body)
	case "array", "index":
		var coll *ir.Value
		L.stmtFrame(func() {
			lv := L.expr(it.X)
			if lv.owned {
				// keep a temporary collection alive for the whole loop
				coll = lv.v
				L.addDrop(coll, finalType(it.X))
			} else {
				coll = L.placeOfLval(lv, finalType(it.X))
			}
		})
		var n *ir.Value
		if v.How == "array" {
			n = L.i64(it.X.Ty().(*ArrayT).N)
		} else {
			n = L.callFiVals(v.Len, []*ir.Value{L.recvFromPtr(v.Len, coll)}).v
		}
		ivar := L.alloca(8, 8)
		L.store(ivar, L.i64(0))
		if v.IndexSym != nil {
			L.fs.locals[v.IndexSym] = ivar
			L.addVar(v.IndexSym, tI64, ivar, false, 0)
		}
		head := L.newBlock()
		L.jump(head)
		L.setBlock(head)
		i := L.load(ir.I64, ivar)
		L.branch(L.icmp(ir.PredSLT, i, n), body, exit)
		L.setBlock(body)
		i2 := L.load(ir.I64, ivar)
		var ep *ir.Value
		if v.How == "array" {
			es, _ := L.sizeOf(v.Elem)
			ep = L.emit(ir.OpPtrAdd, ir.Ptr, coll, L.emit(ir.OpMul, ir.I64, i2, L.i64(es)))
		} else {
			ep = L.callFiVals(v.Slot, []*ir.Value{L.recvFromPtr(v.Slot, coll), i2}).v
		}
		L.fs.bind[it.Sym] = ep
		L.addVar(it.Sym, v.Elem, ep, true, 0)
		L.loopFrame(exit, cont)
		L.blockInto(v.Body, nil)
		L.jump(cont)
		L.popFrame()
		L.setBlock(cont)
		L.setPos(v.Pos)
		L.store(ivar, L.emit(ir.OpAdd, ir.I64, L.load(ir.I64, ivar), L.i64(1)))
		L.jump(head)
	case "iter", "iter2":
		itT := it.X.Ty()
		if v.IterFn != nil {
			itT = v.IterFn.Ret
		}
		itSlot := L.allocaT(itT)
		// the iterator may point into temporaries of its expression (a
		// List or Map it walks), so they are dropped when the loop ends,
		// after the iterator
		L.scopeTempsFrame(func() {
			if v.IterFn != nil {
				r := L.callFiVals(v.IterFn, []*ir.Value{L.argVal(it.X, v.IterFn.Decl.SelfMode, v.IterFn.Self)})
				L.moveInto(itSlot, r, itT)
			} else {
				L.storeMove(itSlot, it.X)
			}
		})
		L.addDrop(itSlot, itT)
		head := L.newBlock()
		L.jump(head)
		L.setBlock(head)
		nt := v.Next.Ret
		nx := L.callFiVals(v.Next, []*ir.Value{itSlot})
		has := L.nullHas(nx.v, nt)
		L.branch(has, body, exit)
		L.setBlock(body)
		L.loopFrame(exit, cont)
		L.pushFrame("scope")
		elemP := nx.v // payload at offset 0, owned
		if v.How == "iter2" {
			tup := v.Elem.(*TupleT)
			L.fs.locals[v.IndexSym] = L.ptrAdd(elemP, L.tupleOffset(tup, 0))
			L.fs.locals[it.Sym] = L.ptrAdd(elemP, L.tupleOffset(tup, 1))
			L.addVar(v.IndexSym, tup.Elems[0], L.fs.locals[v.IndexSym], true, 0)
			L.addVar(it.Sym, tup.Elems[1], L.fs.locals[it.Sym], true, 0)
			L.addDrop(L.fs.locals[v.IndexSym], tup.Elems[0])
			L.addDrop(L.fs.locals[it.Sym], tup.Elems[1])
		} else {
			L.fs.locals[it.Sym] = elemP
			L.addVar(it.Sym, v.Elem, elemP, true, 0)
			L.addDrop(elemP, v.Elem)
		}
		L.blockInto(v.Body, nil)
		inner := L.popFrame()
		if L.fs.b != nil {
			L.runActions(inner)
		}
		L.jump(cont)
		L.popFrame()
		L.setBlock(cont)
		L.setPos(v.Pos)
		L.jump(head)
	}
	L.setBlock(exit)
	if len(exit.Preds) == 0 {
		L.fs.b = nil
	}
	f := L.popFrame()
	if L.fs.b != nil {
		L.runActions(f)
	}
}

func (L *Lower) nullableHasOff(t Type) int64 {
	n := t.(*NullableT)
	s, _ := L.sizeOf(n.Elem)
	return s
}

// nullHas loads whether the nullable at p holds a value: its flag byte, or
// for a niche nullable (nicheNullable) whether its pointer is non-zero.
func (L *Lower) nullHas(p *ir.Value, t Type) *ir.Value {
	if nicheNullable(t) {
		return L.icmp(ir.PredNE, L.load(ir.Ptr, p), L.iconst(ir.Ptr, 0))
	}
	return L.load(ir.I1, L.ptrAdd(p, L.nullableHasOff(t)))
}

// nullMarkSome records that the nullable at p, whose value was just
// stored, holds it (nothing to do for a niche nullable).
func (L *Lower) nullMarkSome(p *ir.Value, t Type) {
	if nicheNullable(t) {
		return
	}
	L.store(L.ptrAdd(p, L.nullableHasOff(t)), L.iconst(ir.I1, 1))
}

// ---------------- parallel for ----------------

// parEnv describes how a parallel job reaches captured variables.
func (L *Lower) parFor(v *ForStmt) {
	ctx := v.Ctx
	caps := sortedSyms(ctx.Captures)
	twoD := len(v.Iters) == 2
	L.labelN++
	// env layout: [caps ptrs...][lo0][lo1][coll][red ptr, init]...
	off := int64(8 * len(caps))
	lo0Off, lo1Off, collOff := off, off+8, off+16
	off += 24
	type redInfo struct{ ptrOff, initOff, size int64 }
	var reds []redInfo
	for _, r := range v.Reduce {
		s, a := L.sizeOf(r.Sym.Type)
		ri := redInfo{ptrOff: off}
		off += 8
		off = alignUp(off, a)
		ri.initOff = off
		ri.size = s
		off += s
		reds = append(reds, ri)
	}
	envSize := alignUp(off, 8)

	// ---- job function: (env, lo, hi, job) or (env, x0, x1, y0, y1, job)
	var params []ir.Type
	if twoD {
		params = []ir.Type{ir.Ptr, ir.I64, ir.I64, ir.I64, ir.I64, ir.I64}
	} else {
		params = []ir.Type{ir.Ptr, ir.I64, ir.I64, ir.I64}
	}
	jf := L.m.NewFunc(L.unique("par.job"), params, ir.Void)
	save := L.fs
	L.fs = &lfn{f: jf, b: jf.Entry(), ctx: ctx, ret: tVoid, locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(jf.ParamValues), env: jf.ParamValues[0]}
	env := jf.ParamValues[0]
	L.pushFrame("fn")
	for i, s := range caps {
		L.fs.locals[s] = L.load(ir.Ptr, L.ptrAdd(env, int64(8*i)))
	}
	// per-job reduce accumulators
	var accs []*ir.Value
	for i, r := range v.Reduce {
		inner := reduceInner[r.Sym]
		acc := L.allocaT(r.Sym.Type)
		L.fs.locals[inner] = acc
		L.reduceIdentity(r, acc, L.ptrAdd(env, reds[i].initOff))
		accs = append(accs, acc)
	}
	body, cont, exit := L.newBlock(), L.newBlock(), L.newBlock()
	if twoD {
		x0, x1, y0, y1 := jf.ParamValues[1], jf.ParamValues[2], jf.ParamValues[3], jf.ParamValues[4]
		xv, yv := L.alloca(8, 8), L.alloca(8, 8)
		L.store(yv, y0)
		yHead, xInit, xHead, yNext := L.newBlock(), L.newBlock(), L.newBlock(), L.newBlock()
		L.jump(yHead)
		L.setBlock(yHead)
		L.branch(L.icmp(ir.PredSLT, L.load(ir.I64, yv), y1), xInit, exit)
		L.setBlock(xInit)
		L.store(xv, x0)
		L.jump(xHead)
		L.setBlock(xHead)
		L.branch(L.icmp(ir.PredSLT, L.load(ir.I64, xv), x1), body, yNext)
		L.setBlock(body)
		lo0 := L.load(ir.I64, L.ptrAdd(env, lo0Off))
		lo1 := L.load(ir.I64, L.ptrAdd(env, lo1Off))
		L.bindRangeVar(v.Iters[0].Sym, v.Elem, L.emit(ir.OpAdd, ir.I64, lo0, L.load(ir.I64, xv)))
		L.bindRangeVar(v.Iters[1].Sym, v.Elem2, L.emit(ir.OpAdd, ir.I64, lo1, L.load(ir.I64, yv)))
		L.loopFrame(exit, cont)
		L.blockInto(v.Body, nil)
		L.jump(cont)
		L.popFrame()
		L.setBlock(cont)
		L.store(xv, L.emit(ir.OpAdd, ir.I64, L.load(ir.I64, xv), L.i64(1)))
		L.jump(xHead)
		L.setBlock(yNext)
		L.store(yv, L.emit(ir.OpAdd, ir.I64, L.load(ir.I64, yv), L.i64(1)))
		L.jump(yHead)
	} else {
		lo, hi := jf.ParamValues[1], jf.ParamValues[2]
		iv := L.alloca(8, 8)
		L.store(iv, lo)
		head := L.newBlock()
		L.jump(head)
		L.setBlock(head)
		L.branch(L.icmp(ir.PredSLT, L.load(ir.I64, iv), hi), body, exit)
		L.setBlock(body)
		i := L.load(ir.I64, iv)
		switch v.How {
		case "range":
			lo0 := L.load(ir.I64, L.ptrAdd(env, lo0Off))
			L.bindRangeVar(v.Iters[0].Sym, v.Elem, L.emit(ir.OpAdd, ir.I64, lo0, i))
		case "array":
			coll := L.load(ir.Ptr, L.ptrAdd(env, collOff))
			es, _ := L.sizeOf(v.Elem)
			L.fs.bind[v.Iters[0].Sym] = L.emit(ir.OpPtrAdd, ir.Ptr, coll, L.emit(ir.OpMul, ir.I64, i, L.i64(es)))
		case "index":
			coll := L.load(ir.Ptr, L.ptrAdd(env, collOff))
			L.fs.bind[v.Iters[0].Sym] = L.callFiVals(v.Slot, []*ir.Value{L.recvFromPtr(v.Slot, coll), i}).v
		}
		L.loopFrame(exit, cont)
		L.blockInto(v.Body, nil)
		L.jump(cont)
		L.popFrame()
		L.setBlock(cont)
		L.store(iv, L.emit(ir.OpAdd, ir.I64, L.load(ir.I64, iv), L.i64(1)))
		L.jump(head)
	}
	L.setBlock(exit)
	job := jf.ParamValues[len(jf.ParamValues)-1]
	for i, r := range v.Reduce {
		s, _ := L.sizeOf(r.Sym.Type)
		arr := L.load(ir.Ptr, L.ptrAdd(env, reds[i].ptrOff))
		dst := L.emit(ir.OpPtrAdd, ir.Ptr, arr, L.emit(ir.OpMul, ir.I64, job, L.i64(s)))
		L.memcpy(dst, accs[i], s)
	}
	L.exitTo(0, func() { L.ret(nil) })
	L.popFrame()
	L.finishFunc()
	L.fs = save

	// ---- call site
	for _, r := range v.Reduce {
		slot := L.localSlot(r.Sym)
		L.addDrop(slot, r.Sym.Type)
	}
	envP := L.alloca(envSize, 8)
	for i, s := range caps {
		L.store(L.ptrAdd(envP, int64(8*i)), L.symAddr(s))
	}
	L.store(L.ptrAdd(envP, lo0Off), L.i64(0))
	L.store(L.ptrAdd(envP, lo1Off), L.i64(0))
	var n1, n2 *ir.Value
	for i, it := range v.Iters {
		var n *ir.Value
		switch v.How {
		case "range":
			re := it.X.(*RangeExpr)
			L.stmtFrame(func() {
				a := L.toI64(L.scalar(re.Lo), it.Sym.Type)
				b := L.toI64(L.scalar(re.Hi), it.Sym.Type)
				if i == 0 {
					L.store(L.ptrAdd(envP, lo0Off), a)
				} else {
					L.store(L.ptrAdd(envP, lo1Off), a)
				}
				d := L.emit(ir.OpSub, ir.I64, b, a)
				if re.Inclusive {
					d = L.emit(ir.OpAdd, ir.I64, d, L.i64(1))
				}
				neg := L.icmp(ir.PredSLT, d, L.i64(0))
				n = L.emit(ir.OpSelect, ir.I64, neg, L.i64(0), d)
			})
		case "array":
			var coll *ir.Value
			L.stmtFrame(func() { coll = L.placePtr(it.X) })
			L.store(L.ptrAdd(envP, collOff), coll)
			n = L.i64(it.X.Ty().(*ArrayT).N)
		case "index":
			var coll *ir.Value
			L.stmtFrame(func() {
				lv := L.expr(it.X)
				if lv.owned {
					coll = lv.v
					L.addDrop(coll, finalType(it.X))
				} else {
					coll = L.placeOfLval(lv, finalType(it.X))
				}
			})
			L.store(L.ptrAdd(envP, collOff), coll)
			n = L.callFiVals(v.Len, []*ir.Value{L.recvFromPtr(v.Len, coll)}).v
		}
		if i == 0 {
			n1 = n
		} else {
			n2 = n
		}
	}
	chunk := L.i64(0)
	if v.Chunk != nil {
		L.stmtFrame(func() { chunk = L.scalar(v.Chunk) })
	}
	var nj *ir.Value
	if twoD {
		nj = L.callFiVals(L.std("parJobs2"), []*ir.Value{n1, n2, L.i64(int64(v.TileW)), L.i64(int64(v.TileH))}).v
	} else {
		nj = L.callFiVals(L.std("parJobs"), []*ir.Value{n1, chunk}).v
	}
	malloc := L.libc("malloc", []ir.Type{ir.I64}, ir.Ptr)
	free := L.libc("free", []ir.Type{ir.Ptr}, ir.Void)
	var arrs []*ir.Value
	for i, r := range v.Reduce {
		s, _ := L.sizeOf(r.Sym.Type)
		arr := L.callC(malloc, L.emit(ir.OpMul, ir.I64, L.emit(ir.OpAdd, ir.I64, nj, L.i64(1)), L.i64(s)))
		L.store(L.ptrAdd(envP, reds[i].ptrOff), arr)
		L.stmtFrame(func() { L.storeMove(L.ptrAdd(envP, reds[i].initOff), r.Init) })
		arrs = append(arrs, arr)
	}
	// closure {job, env}
	clo := L.alloca(16, 8)
	fa := L.emit(ir.OpFuncAddr, ir.Ptr)
	fa.Sym = jf.Name
	L.store(clo, fa)
	L.store(L.ptrAdd(clo, 8), envP)
	if twoD {
		L.callFiVals(L.std("parallelFor2"), []*ir.Value{n1, n2, L.i64(int64(v.TileW)), L.i64(int64(v.TileH)), clo})
	} else {
		L.callFiVals(L.std("parallelFor"), []*ir.Value{n1, chunk, clo})
	}
	// combine partial reductions
	for i, r := range v.Reduce {
		outer := L.fs.locals[r.Sym]
		s, _ := L.sizeOf(r.Sym.Type)
		L.memcpy(outer, L.ptrAdd(envP, reds[i].initOff), s)
		jv := L.alloca(8, 8)
		L.store(jv, L.i64(0))
		head, bodyB, done := L.newBlock(), L.newBlock(), L.newBlock()
		L.jump(head)
		L.setBlock(head)
		L.branch(L.icmp(ir.PredSLT, L.load(ir.I64, jv), nj), bodyB, done)
		L.setBlock(bodyB)
		part := L.emit(ir.OpPtrAdd, ir.Ptr, arrs[i], L.emit(ir.OpMul, ir.I64, L.load(ir.I64, jv), L.i64(s)))
		L.reduceCombine(r, outer, part)
		L.store(jv, L.emit(ir.OpAdd, ir.I64, L.load(ir.I64, jv), L.i64(1)))
		L.jump(head)
		L.setBlock(done)
		L.callC(free, arrs[i])
	}
}

func (L *Lower) toI64(v *ir.Value, t Type) *ir.Value {
	if v.Type == ir.I64 {
		return v
	}
	if isSigned(t) {
		return L.emit(ir.OpSExt, ir.I64, v)
	}
	return L.emit(ir.OpZExt, ir.I64, v)
}

func (L *Lower) bindRangeVar(s *Symbol, t Type, v64 *ir.Value) {
	st, _ := L.scalarOf(t)
	slot := L.alloca(st.Size(), st.Size())
	val := v64
	if st != ir.I64 {
		val = L.emit(ir.OpTrunc, st, v64)
	}
	L.store(slot, val)
	L.fs.locals[s] = slot
}

func (L *Lower) reduceIdentity(r ReduceSpec, acc, init *ir.Value) {
	t := r.Sym.Type
	st, scalar := L.scalarOf(t)
	set := func(v *ir.Value) { L.store(acc, v) }
	switch r.Op {
	case "+", "|", "^", "||":
		if scalar {
			set(L.zeroScalar(st))
			return
		}
		s, _ := L.sizeOf(t)
		L.memzero(acc, s)
		return
	case "*":
		if scalar {
			if st.IsFloat() {
				set(L.fconst(st, 1))
			} else {
				set(L.iconst(st, 1))
			}
			return
		}
	case "&&":
		set(L.iconst(ir.I1, 1))
		return
	case "&":
		set(L.iconst(st, -1))
		return
	}
	s, _ := L.sizeOf(t)
	L.memcpy(acc, init, s)
}

func (L *Lower) reduceCombine(r ReduceSpec, acc, part *ir.Value) {
	t := r.Sym.Type
	st, scalar := L.scalarOf(t)
	if scalar {
		a := L.load(st, acc)
		b := L.load(st, part)
		var res *ir.Value
		switch r.Op {
		case "min", "max":
			var lt *ir.Value
			if st.IsFloat() {
				lt = L.fcmp(ir.PredFLT, b, a)
				if r.Op == "max" {
					lt = L.fcmp(ir.PredFGT, b, a)
				}
			} else {
				p := ir.PredSLT
				if !isSigned(t) {
					p = ir.PredULT
				}
				if r.Op == "max" {
					p = p.Swapped()
				}
				lt = L.icmp(p, b, a)
			}
			res = L.emit(ir.OpSelect, st, lt, b, a)
		case "&&":
			res = L.emit(ir.OpAnd, ir.I1, a, b)
		case "||":
			res = L.emit(ir.OpOr, ir.I1, a, b)
		default:
			res = L.arith(r.Op, t, a, b, Pos{})
		}
		L.store(acc, res)
		return
	}
	if name, ok := opMethods[r.Op]; ok {
		if fi := L.c.findOpMethod(t, name, t, &Ident{EB: EB{T: t}}); fi != nil {
			L.c.drain()
			var recv *ir.Value
			if fi.Decl.SelfMode == PCopy {
				recv = L.copyValue(acc, t)
			} else {
				recv = acc
			}
			arg := part
			if fi.PTypes[0].Mode == PCopy {
				arg = L.copyValue(part, t)
			}
			res := L.callFiVals(fi, []*ir.Value{recv, arg})
			L.dropAt(acc, t)
			L.moveInto(acc, res, t)
			return
		}
	}
	L.d.Errorf(Pos{}, "reduce (%s) is not supported for %s", r.Op, t)
}

func sortedSyms(ss []*Symbol) []*Symbol {
	r := append([]*Symbol(nil), ss...)
	sort.SliceStable(r, func(i, j int) bool { return r[i].ID < r[j].ID })
	return r
}
