package compiler

import (
	"fmt"
	"sort"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Virtual methods and struct inheritance.
//
// A struct with virtual methods (its own or inherited) keeps a pointer to
// its type's vtable at offset 0. A struct that extends another starts with
// the other's whole layout, so a pointer to it is a pointer to its base and
// is passed to the base's methods unchanged. A vtable is read-only data:
//
//	+0   the base's vtable (0 for the root), for `is` and `as`
//	+8   the exact drop glue of the type (0 when no struct in the family
//	     needs dropping)
//	+16  one function per virtual slot, the root's slots first
//
// Owned values always hold their own type's vtable: a struct literal stores
// it, and a copy into a slot of a base type (the receiver of a base method
// taking self by copy) stores the base's. Only a value reached by address
// (a view or ref parameter, self, a Shared handle) can be of a type that
// extends its static type, and only calls through those dispatch.
//
// A call of a virtual method is direct when every struct that can be
// behind the receiver uses the same method for the slot: the program is
// compiled whole, so a struct nothing extends, or whose extensions keep
// the method, needs no dispatch. Otherwise it loads the method from the
// vtable, which the optimizer turns back into a direct call (and inlines)
// wherever it can see which vtable the object was built with.
const (
	vtParent = 0
	vtDrop   = 8
	vtSlots  = 16
)

// recvVal lowers the receiver of a call of fi.
func (L *Lower) recvVal(fi *FuncInst, recv Expr, via []*FuncInst) *ir.Value {
	if len(via) == 0 {
		return L.argVal(recv, fi.Decl.SelfMode, fi.Self)
	}
	cur := L.placePtr(recv)
	for _, vf := range via {
		r := L.callFiVals(vf, []*ir.Value{L.recvFromPtr(vf, cur)})
		if vf.Decl.Name == "deref" {
			cur = r.v
		} else {
			cur = L.placeOfLval(r, vf.Ret)
		}
	}
	return L.recvFromPtr(fi, cur)
}

// methodCallV calls fi with receiver recv, through the vtable when fi is
// the virtual method in slot of static receiver type st and some struct
// that can be behind the receiver replaces it.
func (L *Lower) methodCallV(fi *FuncInst, recv Expr, call *Call, via []*FuncInst, slot *VSlot, st *StructT) lval {
	if slot == nil || st == nil {
		return L.methodCall(fi, recv, call, via)
	}
	if target := L.devirt(st, slot); target != nil {
		return L.methodCall(target, recv, call, via)
	}
	rv := L.recvVal(fi, recv, via)
	vals := []*ir.Value{rv}
	if call != nil {
		vals = append(vals, L.callArgs(call, false)...)
	}
	if ts := L.dispatchTargets(st, slot); ts != nil && !isNever(fi.Ret) {
		return L.guardedCall(fi, vals, ts)
	}
	vt := L.load(ir.Ptr, rv)
	fp := L.load(ir.Ptr, L.ptrAdd(vt, int64(vtSlots+8*slot.Index)))
	sh := L.fiSig(fi)
	args := []*ir.Value{fp}
	var sret *ir.Value
	if sh.sret {
		sret = L.allocaT(fi.Ret)
		args = append(args, sret)
	}
	args = append(args, vals...)
	v := L.emit(ir.OpCallInd, sh.ret, args...)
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

// devirt returns the one method every struct that can be behind a
// receiver of static type st uses for slot, or nil when they differ (or
// none can be built, so the call can't happen).
func (L *Lower) devirt(st *StructT, slot *VSlot) *FuncInst {
	var one *VImpl
	same := true
	var walk func(s *StructT)
	walk = func(s *StructT) {
		L.c.resolveVirtuals(s)
		if !s.Abstract && slot.Index < len(s.Impls) {
			im := s.Impls[slot.Index]
			if one == nil {
				one = im
			} else if im.Fn != one.Fn || im.Owner != one.Owner {
				same = false
			}
		}
		for _, sub := range s.Subs {
			walk(sub)
		}
	}
	walk(st)
	if one == nil || !same || one.Fn.Body == nil {
		return nil
	}
	return L.implInst(one)
}

// maxGuarded is the most structs a virtual call tells apart by comparing
// vtables before it calls through the vtable instead.
const maxGuarded = 6

type vtTarget struct {
	st *StructT
	fi *FuncInst
}

// dispatchTargets lists the structs that can be behind a receiver of
// static type st, with the method each uses for slot, when there are few
// enough to compare (nil otherwise). The deepest come first, and st itself
// last: a base that others extend is seldom built itself.
func (L *Lower) dispatchTargets(st *StructT, slot *VSlot) []vtTarget {
	var ts []vtTarget
	type lv struct {
		s *StructT
		d int
	}
	var all []lv
	var walk func(s *StructT, d int)
	walk = func(s *StructT, d int) {
		L.c.resolveVirtuals(s)
		if !s.Abstract {
			all = append(all, lv{s, d})
		}
		for _, sub := range s.Subs {
			walk(sub, d+1)
		}
	}
	walk(st, 0)
	if len(all) < 2 || len(all) > maxGuarded {
		return nil
	}
	sort.SliceStable(all, func(i, j int) bool { return all[i].d > all[j].d })
	for _, x := range all {
		im := x.s.Impls[slot.Index]
		if im == nil || im.Fn.Body == nil {
			return nil
		}
		ts = append(ts, vtTarget{x.s, L.implInst(im)})
	}
	return ts
}

// guardedCall calls the method of the struct behind the receiver (vals[0])
// directly: it compares the receiver's vtable with each struct's but the
// last, which is the only one left (only those structs can be there). The
// calls are direct, so small methods are inlined, and the branch waits for
// one load (the vtable pointer), not two.
func (L *Lower) guardedCall(fi *FuncInst, vals []*ir.Value, ts []vtTarget) lval {
	sh := L.fiSig(fi)
	var sret, res *ir.Value
	if sh.sret {
		sret = L.allocaT(fi.Ret)
	} else if sh.ret != ir.Void {
		res = L.alloca(sh.ret.Size(), sh.ret.Size())
	}
	vt := L.load(ir.Ptr, vals[0])
	join := L.newBlock()
	for i, tg := range ts {
		if i < len(ts)-1 {
			yes, next := L.newBlock(), L.newBlock()
			L.branch(L.icmp(ir.PredEQ, vt, L.vtableAddr(tg.st)), yes, next)
			L.setBlock(yes)
			L.guardedCallOne(tg.fi, sh, sret, res, vals)
			L.jump(join)
			L.setBlock(next)
			continue
		}
		L.guardedCallOne(tg.fi, sh, sret, res, vals)
		L.jump(join)
	}
	L.setBlock(join)
	switch {
	case sret != nil:
		return lval{v: sret, agg: true, owned: true}
	case res != nil:
		return lval{v: L.load(sh.ret, res)}
	}
	return lval{}
}

func (L *Lower) guardedCallOne(fi *FuncInst, sh sigShape, sret, res *ir.Value, vals []*ir.Value) {
	var args []*ir.Value
	if sret != nil {
		args = append(args, sret)
	}
	args = append(args, vals...)
	v := L.emit(ir.OpCall, sh.ret, args...)
	v.Sym = L.fnName(fi)
	v.Sig = L.irSigOf(sh)
	if res != nil {
		L.store(res, v)
	}
}

// implInst is the function instance of a vtable entry.
func (L *Lower) implInst(im *VImpl) *FuncInst {
	fi := L.c.instFn(im.Fn, map[string]Type{}, im.Owner, im.Fn.Pos)
	L.c.drain()
	return fi
}

// familyNeedsDrop reports whether st or any struct extending it needs
// dropping: what a drop of a value whose exact type isn't known must do.
func (c *Checker) familyNeedsDrop(st *StructT) bool {
	if c.needsDropExact(st) {
		return true
	}
	for _, sub := range st.Subs {
		if c.familyNeedsDrop(sub) {
			return true
		}
	}
	return false
}

// needsDropExact reports whether a value of exactly type st needs dropping.
func (c *Checker) needsDropExact(st *StructT) bool {
	c.resolveStruct(st)
	for x := st; x != nil; x = x.Base {
		c.structHooks(x)
		if x.DropHook != nil {
			return true
		}
	}
	for _, f := range st.Fields {
		if c.needsDrop(f.Type) {
			return true
		}
	}
	return false
}

// vtableName returns the symbol of st's vtable, emitting it the first time.
func (L *Lower) vtableName(st *StructT) string {
	if L.vtables == nil {
		L.vtables = map[*StructT]string{}
	}
	if n, ok := L.vtables[st]; ok {
		return n
	}
	L.c.resolveVirtuals(st)
	name := L.unique(".vt." + st.Name)
	L.vtables[st] = name
	g := &ir.Global{Name: name, Size: int64(vtSlots + 8*len(st.Slots)), Align: 8, ReadOnly: true}
	g.Data = make([]byte, g.Size)
	L.m.Globals = append(L.m.Globals, g)
	if st.Base != nil {
		g.Relocs = append(g.Relocs, ir.Reloc{Off: vtParent, Sym: L.vtableName(st.Base)})
	}
	if L.c.familyNeedsDrop(st.Root()) {
		g.Relocs = append(g.Relocs, ir.Reloc{Off: vtDrop, Sym: L.glueFunc("dropx", st).Name})
	}
	for i, im := range st.Impls {
		if im == nil {
			continue
		}
		g.Relocs = append(g.Relocs, ir.Reloc{Off: int64(vtSlots + 8*i), Sym: L.fnName(L.implInst(im))})
	}
	return name
}

// vtableAddr is the address of st's vtable.
func (L *Lower) vtableAddr(st *StructT) *ir.Value {
	a := L.emit(ir.OpGlobalAddr, ir.Ptr)
	a.Sym = L.vtableName(st)
	return a
}

// setVtable makes the struct at p a value of exactly type t, when t has
// virtual methods.
func (L *Lower) setVtable(p *ir.Value, t Type) {
	if st, ok := t.(*StructT); ok && st.Poly {
		L.store(p, L.vtableAddr(st))
	}
}

// genDropVirtual drops the struct at p, whose exact type is st or a struct
// extending it, through its vtable. A zeroed (moved-out) value has no
// vtable and nothing to drop.
func (L *Lower) genDropVirtual(st *StructT, p *ir.Value) {
	vt := L.load(ir.Ptr, p)
	L.ifThen(L.icmp(ir.PredNE, vt, L.iconst(ir.Ptr, 0)), func() {
		fp := L.load(ir.Ptr, L.ptrAdd(vt, vtDrop))
		v := L.emit(ir.OpCallInd, ir.Void, fp, p)
		v.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.Void}
	})
}

// genDropExact drops a struct of exactly type v: each level's drop hook,
// the most derived first, then every field.
func (L *Lower) genDropExact(v *StructT, p *ir.Value) {
	for x := v; x != nil; x = x.Base {
		if x.DropHook == nil {
			continue
		}
		hook := x.DropHook
		s, _ := L.sizeOf(v)
		z := L.isZeroMem(p, s)
		L.ifThen(L.emit(ir.OpNot, ir.I1, z), func() { L.callFiVals(hook, []*ir.Value{p}) })
	}
	for _, f := range v.Fields {
		L.dropAt(L.ptrAdd(p, L.fieldOffset(v, f)), f.Type)
	}
}

// genRequiredStub fills the body of a required virtual method (one written
// without a body): it is only in vtables of structs that can't be built,
// so reaching it is a bug.
func (L *Lower) genRequiredStub(fi *FuncInst, name string) {
	sh := L.fiSig(fi)
	f := L.newFn(name, sh)
	f.NoReturn = false
	L.fnIR[fi] = f
	save := L.fs
	L.fs = &lfn{f: f, b: f.Entry(), locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(f.ParamValues), inst: fi}
	L.pushFrame("fn")
	L.panicMsg(fmt.Sprintf("%s.%s is required and was called on a %s, which has no body for it", fi.Self, fi.Decl.Name, fi.Self))
	L.popFrame()
	L.finishFunc()
	L.fs = save
}

// isA tests whether the vtable vt is target's or that of a struct
// extending it.
func (L *Lower) isA(vt *ir.Value, target *StructT) *ir.Value {
	want := L.vtableAddr(target)
	if len(target.Subs) == 0 {
		return L.icmp(ir.PredEQ, vt, want)
	}
	// walk up the bases: vt, its base's, ... until target's or the root's
	res := L.alloca(1, 1)
	L.store(res, L.iconst(ir.I1, 0))
	cur := L.alloca(8, 8)
	L.store(cur, vt)
	head, body, hit, done := L.newBlock(), L.newBlock(), L.newBlock(), L.newBlock()
	L.jump(head)
	L.setBlock(head)
	c := L.load(ir.Ptr, cur)
	L.branch(L.icmp(ir.PredEQ, c, L.iconst(ir.Ptr, 0)), done, body)
	L.setBlock(body)
	next := L.newBlock()
	L.branch(L.icmp(ir.PredEQ, c, want), hit, next)
	L.setBlock(next)
	L.store(cur, L.load(ir.Ptr, L.ptrAdd(c, vtParent)))
	L.jump(head)
	L.setBlock(hit)
	L.store(res, L.iconst(ir.I1, 1))
	L.jump(done)
	L.setBlock(done)
	return L.load(ir.I1, res)
}

// typeTestExpr lowers `x is T` and `x as T`.
func (L *Lower) typeTestExpr(v *TypeTest) lval {
	p := L.placePtr(v.X)
	if !v.Handle {
		// a struct value or place: its vtable is at offset 0
		return lval{v: L.isA(L.load(ir.Ptr, p), v.Target)}
	}
	// a Shared<S> (or Shared<S>?) handle: one word, the box's address; the
	// value follows the box's counts word
	box := L.load(ir.Ptr, p)
	res := L.alloca(8, 8)
	L.store(res, L.iconst(ir.Ptr, 0))
	test := func() {
		vt := L.load(ir.Ptr, L.ptrAdd(box, L.sharedValueOff()))
		L.ifThen(L.isA(vt, v.Target), func() { L.store(res, box) })
	}
	if v.Null {
		L.ifThen(L.icmp(ir.PredNE, box, L.iconst(ir.Ptr, 0)), test)
	} else {
		test()
	}
	if !v.As {
		return lval{v: L.icmp(ir.PredNE, L.load(ir.Ptr, res), L.iconst(ir.Ptr, 0))}
	}
	// Shared<T>?: the same handle when the test holds, else null. It is
	// borrowed from x, which outlives the statement; a copy takes a count.
	return lval{v: res, agg: true}
}

// sharedValueOff is the offset of the value in a Shared box (after the
// counts word; values with virtual methods are 8-aligned).
func (L *Lower) sharedValueOff() int64 { return 8 }
