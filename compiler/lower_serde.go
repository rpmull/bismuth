package compiler

import "git.philab.io/ryan/bismuth/compiler/ir"

// ---------------- generated serialization (core.serialize / core.deserialize) ----------------
//
// The glue for a type T and a writer W calls W's methods for each part of
// a T: writeNull/writeBool/writeInt/writeUint/writeFloat/writeStr/writeChar
// for scalars, beginObject/key/endObject for structs (non-private fields,
// by name) and Map<str, V>, beginArray/endArray for List, tuples and fixed
// arrays, writeStr with the variant's name for enums without data, and
// writeNull for a null T?. The reader glue mirrors it with R's read
// methods, each returning false once R has recorded an error. Which types
// qualify is checked in check_serde.go.

// serdeFunc returns the generated function that writes a t to a writer of
// type rw (or, when dec, reads one from a reader of that type), queueing
// its body the first time. ser(value *T, w *W); de(out *T, r *R) bool.
func (L *Lower) serdeFunc(dec bool, rw, t Type) *ir.Func {
	kind := "ser"
	ret := ir.Void
	if dec {
		kind = "de"
		ret = ir.I1
	}
	key := kind + ":" + typeKey(rw) + ":" + typeKey(t)
	if f, ok := L.glue[key]; ok {
		return f
	}
	f := L.m.NewFunc(L.unique(kind+"."+t.String()), []ir.Type{ir.Ptr, ir.Ptr}, ret)
	L.glue[key] = f
	L.glueQ = append(L.glueQ, func() { L.genSerde(dec, rw, t, f) })
	return f
}

func (L *Lower) callSerde(dec bool, rw, t Type, p, w *ir.Value) *ir.Value {
	f := L.serdeFunc(dec, rw, t)
	v := L.emit(ir.OpCall, f.Sig.Ret, p, w)
	v.Sym = f.Name
	v.Sig = &ir.Sig{Params: f.Sig.Params, Ret: f.Sig.Ret}
	return v
}

func (L *Lower) genSerde(dec bool, rw, t Type, f *ir.Func) {
	save := L.fs
	L.fs = &lfn{f: f, b: f.Entry(), locals: map[*Symbol]*ir.Value{}, bind: map[*Symbol]*ir.Value{}, allocaAt: len(f.ParamValues)}
	L.pushFrame("fn")
	p := f.ParamValues
	if dec {
		L.genDeser(rw, t, p[0], p[1])
		L.ret(L.iconst(ir.I1, 1))
	} else {
		L.genSer(rw, t, p[0], p[1])
		L.ret(nil)
	}
	L.popFrame()
	L.finishFunc()
	L.fs = save
}

// rwCall calls method name of the writer or reader at w.
func (L *Lower) rwCall(rw Type, name string, w *ir.Value, args ...*ir.Value) *ir.Value {
	return L.callFiVals(L.method(rw, name), append([]*ir.Value{w}, args...)).v
}

// structField finds a field of a std struct by name (Map's storage).
func structField(st *StructT, name string) *Field {
	for _, f := range st.Fields {
		if f.Name == name {
			return f
		}
	}
	return nil
}

// loop emits `while cond() { body() }`.
func (L *Lower) loop(cond func() *ir.Value, body func()) {
	head, bodyB, done := L.newBlock(), L.newBlock(), L.newBlock()
	L.jump(head)
	L.setBlock(head)
	L.branch(cond(), bodyB, done)
	L.setBlock(bodyB)
	body()
	L.jump(head)
	L.setBlock(done)
}

// countLoop emits `for i in 0..n { body(i) }` over an i64 n.
func (L *Lower) countLoop(n *ir.Value, body func(i *ir.Value)) {
	iv := L.alloca(8, 8)
	L.store(iv, L.i64(0))
	L.loop(func() *ir.Value { return L.icmp(ir.PredSLT, L.load(ir.I64, iv), n) }, func() {
		i := L.load(ir.I64, iv)
		body(i)
		L.store(iv, L.emit(ir.OpAdd, ir.I64, i, L.i64(1)))
	})
}

func (L *Lower) genSer(rw, t Type, v, w *ir.Value) {
	if d, ok := t.(*DistinctT); ok {
		L.genSer(rw, d.Base, v, w)
		return
	}
	if st, ok := t.(*StructT); ok && isMathStruct(st) {
		// vectors and matrices: an array of their components
		comps := L.mathComponents(st)
		L.rwCall(rw, "beginArray", w, L.i64(int64(len(comps))))
		for _, c := range comps {
			at := L.ptrAdd(v, c.off)
			if c.k == KF32 {
				L.rwCall(rw, "writeFloat", w, L.emit(ir.OpFPExt, ir.F64, L.load(ir.F32, at)), L.iconst(ir.I1, 1))
			} else {
				L.rwCall(rw, "writeInt", w, L.emit(ir.OpSExt, ir.I64, L.load(ir.I32, at)))
			}
		}
		L.rwCall(rw, "endArray", w)
		return
	}
	if e, ok := t.(*EnumT); ok {
		tag := L.load(ir.I32, v)
		for _, vr := range e.Variants {
			vr := vr
			L.ifThen(L.icmp(ir.PredEQ, tag, L.iconst(ir.I32, int64(vr.Index))), func() {
				L.rwCall(rw, "writeStr", w, L.strLit(vr.Name))
			})
		}
		return
	}
	if st, ok := L.scalarOf(t); ok {
		b := numBase(t)
		switch kindOf(b) {
		case KBool:
			L.rwCall(rw, "writeBool", w, L.load(ir.I1, v))
		case KChar:
			L.rwCall(rw, "writeChar", w, L.load(ir.I32, v))
		case KF32:
			L.rwCall(rw, "writeFloat", w, L.emit(ir.OpFPExt, ir.F64, L.load(ir.F32, v)), L.iconst(ir.I1, 1))
		case KF64:
			L.rwCall(rw, "writeFloat", w, L.load(ir.F64, v), L.iconst(ir.I1, 0))
		case KU64:
			L.rwCall(rw, "writeUint", w, L.load(ir.I64, v))
		default:
			L.rwCall(rw, "writeInt", w, L.toI64(L.load(st, v), b))
		}
		return
	}
	switch x := t.(type) {
	case *Prim: // str
		L.rwCall(rw, "writeStr", w, v)
	case *StructT:
		if x.Decl == L.c.listDecl {
			el := x.Args[0]
			es, _ := L.sizeOf(el)
			data := L.load(ir.Ptr, v)
			n := L.load(ir.I64, L.ptrAdd(v, 8))
			L.rwCall(rw, "beginArray", w, n)
			L.countLoop(n, func(i *ir.Value) {
				L.callSerde(false, rw, el, L.emit(ir.OpPtrAdd, ir.Ptr, data, L.emit(ir.OpMul, ir.I64, i, L.i64(es))), w)
			})
			L.rwCall(rw, "endArray", w)
			return
		}
		if x.Decl == L.c.mapDecl {
			L.sizeOf(x)
			kt, vt := x.Args[0], x.Args[1]
			ks, _ := L.sizeOf(kt)
			vs, _ := L.sizeOf(vt)
			kp := L.load(ir.Ptr, L.ptrAdd(v, L.fieldOffset(x, structField(x, "ks"))))
			vp := L.load(ir.Ptr, L.ptrAdd(v, L.fieldOffset(x, structField(x, "vs"))))
			used := L.load(ir.Ptr, L.ptrAdd(v, L.fieldOffset(x, structField(x, "used"))))
			cnt := L.load(ir.I64, L.ptrAdd(v, L.fieldOffset(x, structField(x, "count"))))
			capV := L.load(ir.I64, L.ptrAdd(v, L.fieldOffset(x, structField(x, "cap"))))
			L.rwCall(rw, "beginObject", w, cnt)
			L.countLoop(capV, func(i *ir.Value) {
				full := L.icmp(ir.PredEQ, L.load(ir.I8, L.emit(ir.OpPtrAdd, ir.Ptr, used, i)), L.iconst(ir.I8, 1))
				L.ifThen(full, func() {
					L.rwCall(rw, "key", w, L.emit(ir.OpPtrAdd, ir.Ptr, kp, L.emit(ir.OpMul, ir.I64, i, L.i64(ks))))
					L.callSerde(false, rw, vt, L.emit(ir.OpPtrAdd, ir.Ptr, vp, L.emit(ir.OpMul, ir.I64, i, L.i64(vs))), w)
				})
			})
			L.rwCall(rw, "endObject", w)
			return
		}
		n := 0
		for _, f := range x.Fields {
			if !f.Priv {
				n++
			}
		}
		L.rwCall(rw, "beginObject", w, L.i64(int64(n)))
		for _, f := range x.Fields {
			if f.Priv {
				continue
			}
			L.rwCall(rw, "key", w, L.strLit(f.Name))
			L.callSerde(false, rw, f.Type, L.ptrAdd(v, L.fieldOffset(x, f)), w)
		}
		L.rwCall(rw, "endObject", w)
	case *NullableT:
		has := L.nullHas(v, t)
		yes, no, join := L.newBlock(), L.newBlock(), L.newBlock()
		L.branch(has, yes, no)
		L.setBlock(yes)
		L.callSerde(false, rw, x.Elem, v, w)
		L.jump(join)
		L.setBlock(no)
		L.rwCall(rw, "writeNull", w)
		L.jump(join)
		L.setBlock(join)
	case *TupleT:
		L.rwCall(rw, "beginArray", w, L.i64(int64(len(x.Elems))))
		for i, e := range x.Elems {
			L.callSerde(false, rw, e, L.ptrAdd(v, L.tupleOffset(x, i)), w)
		}
		L.rwCall(rw, "endArray", w)
	case *ArrayT:
		es, _ := L.sizeOf(x.Elem)
		L.rwCall(rw, "beginArray", w, L.i64(x.N))
		for i := int64(0); i < x.N; i++ {
			L.callSerde(false, rw, x.Elem, L.ptrAdd(v, i*es), w)
		}
		L.rwCall(rw, "endArray", w)
	}
}

// deOk returns false from the glue function unless ok holds.
func (L *Lower) deOk(ok *ir.Value) {
	bad, good := L.newBlock(), L.newBlock()
	L.branch(ok, good, bad)
	L.setBlock(bad)
	L.ret(L.iconst(ir.I1, 0))
	L.setBlock(good)
}

// deSub reads a u into the zeroed memory at out.
func (L *Lower) deSub(rw, u Type, out, r *ir.Value) {
	L.deOk(L.callSerde(true, rw, u, out, r))
}

// deTemp reads a u into a zeroed temporary and returns its address; on
// failure what was read is dropped and the glue returns false.
func (L *Lower) deTemp(rw, u Type, r *ir.Value) *ir.Value {
	tmp := L.allocaT(u)
	s, _ := L.sizeOf(u)
	L.memzero(tmp, s)
	ok := L.callSerde(true, rw, u, tmp, r)
	bad, good := L.newBlock(), L.newBlock()
	L.branch(ok, good, bad)
	L.setBlock(bad)
	L.dropAt(tmp, u)
	L.ret(L.iconst(ir.I1, 0))
	L.setBlock(good)
	return tmp
}

// ownedArg passes the value at p to a copy parameter of type u, which
// takes it over.
func (L *Lower) ownedArg(u Type, p *ir.Value) *ir.Value {
	if st, ok := L.scalarOf(u); ok {
		return L.load(st, p)
	}
	return p
}

// newOf calls a std collection's static new().
func (L *Lower) newOf(st *StructT) *ir.Value {
	var fi *FuncInst
	for _, cd := range L.c.staticCands(st, "new") {
		if len(cd.fd.Params) == 0 && len(cd.fd.TypeParams) == 0 {
			fi = L.c.instFn(cd.fd, cd.env, st, cd.fd.Pos)
		}
	}
	L.c.drain()
	return L.callFiVals(fi, nil).v
}

// genDeser reads a t into out, which is zeroed.
func (L *Lower) genDeser(rw, t Type, out, r *ir.Value) {
	if d, ok := t.(*DistinctT); ok {
		L.genDeser(rw, d.Base, out, r)
		return
	}
	if st, ok := t.(*StructT); ok && isMathStruct(st) {
		comps := L.mathComponents(st)
		n := int64(len(comps))
		L.deOk(L.rwCall(rw, "beginArray", r))
		for _, c := range comps {
			L.deFixedElem(rw, prim(c.k), L.ptrAdd(out, c.off), r, n)
		}
		L.deFixedEnd(rw, r, n)
		return
	}
	if e, ok := t.(*EnumT); ok {
		L.deOk(L.rwCall(rw, "readTag", r))
		done := L.newBlock()
		for _, vr := range e.Variants {
			yes, next := L.newBlock(), L.newBlock()
			L.branch(L.rwCall(rw, "keyIs", r, L.strLit(vr.Name)), yes, next)
			L.setBlock(yes)
			L.store(out, L.iconst(ir.I32, int64(vr.Index)))
			L.jump(done)
			L.setBlock(next)
		}
		L.rwCall(rw, "badTag", r, L.strLit(e.Name))
		L.ret(L.iconst(ir.I1, 0))
		L.setBlock(done)
		return
	}
	if st, ok := L.scalarOf(t); ok {
		b := numBase(t)
		k := kindOf(b)
		switch {
		case k == KBool:
			L.deOk(L.rwCall(rw, "readBool", r, out))
		case k == KChar:
			L.deOk(L.rwCall(rw, "readChar", r, out))
		case k == KF64:
			L.deOk(L.rwCall(rw, "readFloat", r, out))
		case k == KF32:
			tmp := L.alloca(8, 8)
			L.store(tmp, L.fconst(ir.F64, 0))
			L.deOk(L.rwCall(rw, "readFloat", r, tmp))
			L.store(out, L.emit(ir.OpFPTrunc, ir.F32, L.load(ir.F64, tmp)))
		case k == KU64 && !isRangedInt(t):
			L.deOk(L.rwCall(rw, "readUint", r, out))
		default:
			lo, hi := intRange(k)
			lo64, hi64 := lo, int64(hi)
			if hi > 1<<63-1 {
				hi64 = 1<<63 - 1
			}
			if rg, ok := rangedOf(t); ok {
				lo64, hi64 = rg.Lo, rg.Hi
			}
			tmp := L.alloca(8, 8)
			L.store(tmp, L.i64(0))
			L.deOk(L.rwCall(rw, "readInt", r, tmp, L.i64(lo64), L.i64(hi64)))
			x := L.load(ir.I64, tmp)
			if st != ir.I64 {
				x = L.emit(ir.OpTrunc, st, x)
			}
			L.store(out, x)
		}
		return
	}
	switch x := t.(type) {
	case *Prim: // str
		L.deOk(L.rwCall(rw, "readStr", r, out))
	case *StructT:
		if x.Decl == L.c.listDecl {
			el := x.Args[0]
			L.deOk(L.rwCall(rw, "beginArray", r))
			lst := L.newOf(x)
			s, _ := L.sizeOf(x)
			L.memcpy(out, lst, s)
			push := L.method(x, "push")
			L.loop(func() *ir.Value { return L.rwCall(rw, "more", r) }, func() {
				tmp := L.deTemp(rw, el, r)
				L.callFiVals(push, []*ir.Value{out, L.ownedArg(el, tmp)})
			})
			L.deOk(L.rwCall(rw, "ok", r))
			return
		}
		if x.Decl == L.c.mapDecl {
			vt := x.Args[1]
			L.deOk(L.rwCall(rw, "beginObject", r))
			m := L.newOf(x)
			s, _ := L.sizeOf(x)
			L.memcpy(out, m, s)
			set := L.method(x, "set")
			L.loop(func() *ir.Value { return L.rwCall(rw, "nextKey", r) }, func() {
				k := L.rwCall(rw, "key", r)
				val := L.allocaT(vt)
				vs, _ := L.sizeOf(vt)
				L.memzero(val, vs)
				ok := L.callSerde(true, rw, vt, val, r)
				bad, good := L.newBlock(), L.newBlock()
				L.branch(ok, good, bad)
				L.setBlock(bad)
				L.dropAt(val, vt)
				L.dropAt(k, tStr)
				L.ret(L.iconst(ir.I1, 0))
				L.setBlock(good)
				L.callFiVals(set, []*ir.Value{out, k, L.ownedArg(vt, val)})
			})
			L.deOk(L.rwCall(rw, "ok", r))
			return
		}
		L.setVtable(out, x)
		var fields []*Field
		for _, f := range x.Fields {
			if !f.Priv {
				fields = append(fields, f)
			}
		}
		L.deOk(L.rwCall(rw, "beginObject", r))
		seen := L.alloca(int64(len(fields))+1, 1)
		L.memzero(seen, int64(len(fields))+1)
		L.loop(func() *ir.Value { return L.rwCall(rw, "nextKey", r) }, func() {
			next := L.newBlock()
			for i, f := range fields {
				i, f := i, f
				yes, no := L.newBlock(), L.newBlock()
				L.branch(L.rwCall(rw, "keyIs", r, L.strLit(f.Name)), yes, no)
				L.setBlock(yes)
				flag := L.ptrAdd(seen, int64(i))
				dup := L.icmp(ir.PredNE, L.load(ir.I8, flag), L.iconst(ir.I8, 0))
				L.ifThen(dup, func() {
					L.rwCall(rw, "duplicate", r, L.strLit(f.Name))
					L.ret(L.iconst(ir.I1, 0))
				})
				L.store(flag, L.iconst(ir.I8, 1))
				L.deSub(rw, f.Type, L.ptrAdd(out, L.fieldOffset(x, f)), r)
				L.jump(next)
				L.setBlock(no)
			}
			// a member the struct has no field for
			L.deOk(L.rwCall(rw, "skipValue", r))
			L.jump(next)
			L.setBlock(next)
		})
		L.deOk(L.rwCall(rw, "ok", r))
		for _, f := range x.Fields {
			if d := L.c.serdeDefaults[f]; f.Priv && d != nil {
				L.storeMove(L.ptrAdd(out, L.fieldOffset(x, f)), d)
			}
		}
		for i, f := range fields {
			f := f
			_, isN := f.Type.(*NullableT)
			d := L.c.serdeDefaults[f]
			if d == nil && isN {
				continue // null, as it is zeroed
			}
			flag := L.ptrAdd(seen, int64(i))
			L.ifThen(L.icmp(ir.PredEQ, L.load(ir.I8, flag), L.iconst(ir.I8, 0)), func() {
				if d != nil {
					L.storeMove(L.ptrAdd(out, L.fieldOffset(x, f)), d)
					return
				}
				L.rwCall(rw, "missing", r, L.strLit(f.Name))
				L.ret(L.iconst(ir.I1, 0))
			})
		}
	case *NullableT:
		isNull := L.rwCall(rw, "readNull", r)
		yes, no := L.newBlock(), L.newBlock()
		L.branch(isNull, yes, no)
		L.setBlock(no)
		L.deSub(rw, x.Elem, out, r)
		L.nullMarkSome(out, t)
		L.jump(yes)
		L.setBlock(yes)
	case *TupleT:
		L.deOk(L.rwCall(rw, "beginArray", r))
		n := int64(len(x.Elems))
		for i, e := range x.Elems {
			L.deFixedElem(rw, e, L.ptrAdd(out, L.tupleOffset(x, i)), r, n)
		}
		L.deFixedEnd(rw, r, n)
	case *ArrayT:
		es, _ := L.sizeOf(x.Elem)
		L.deOk(L.rwCall(rw, "beginArray", r))
		for i := int64(0); i < x.N; i++ {
			L.deFixedElem(rw, x.Elem, L.ptrAdd(out, i*es), r, x.N)
		}
		L.deFixedEnd(rw, r, x.N)
	}
}

// deFixedElem reads one element of an array of n (a tuple or [n]T).
func (L *Lower) deFixedElem(rw, u Type, out, r *ir.Value, n int64) {
	more := L.rwCall(rw, "more", r)
	short, ok := L.newBlock(), L.newBlock()
	L.branch(more, ok, short)
	L.setBlock(short)
	L.rwCall(rw, "wrongLen", r, L.i64(n))
	L.ret(L.iconst(ir.I1, 0))
	L.setBlock(ok)
	L.deSub(rw, u, out, r)
}

// deFixedEnd checks that an array of n has ended.
func (L *Lower) deFixedEnd(rw Type, r *ir.Value, n int64) {
	more := L.rwCall(rw, "more", r)
	long, ok := L.newBlock(), L.newBlock()
	L.branch(more, long, ok)
	L.setBlock(long)
	L.rwCall(rw, "wrongLen", r, L.i64(n))
	L.ret(L.iconst(ir.I1, 0))
	L.setBlock(ok)
	L.deOk(L.rwCall(rw, "ok", r))
}

func isRangedInt(t Type) bool {
	_, ok := rangedOf(t)
	return ok
}

// rangedOf finds the integer range a (possibly distinct) ranged type
// declares.
func rangedOf(t Type) (*RangedT, bool) {
	for {
		switch v := t.(type) {
		case *RangedT:
			if v.IsF {
				return nil, false
			}
			return v, true
		case *DistinctT:
			t = v.Base
		default:
			return nil, false
		}
	}
}

type mathComp struct {
	off int64
	k   Kind
}

// mathComponents lists the f32 or i32 components of a math struct in
// order, with their offsets (mat4's [16]f32 is sixteen of them).
func (L *Lower) mathComponents(st *StructT) []mathComp {
	L.sizeOf(st)
	var out []mathComp
	var walk func(t Type, off int64)
	walk = func(t Type, off int64) {
		switch v := t.(type) {
		case *StructT:
			for _, f := range v.Fields {
				walk(f.Type, off+L.fieldOffset(v, f))
			}
		case *ArrayT:
			es, _ := L.sizeOf(v.Elem)
			for i := int64(0); i < v.N; i++ {
				walk(v.Elem, off+i*es)
			}
		case *Prim:
			out = append(out, mathComp{off: off, k: v.K})
		}
	}
	walk(st, 0)
	return out
}
