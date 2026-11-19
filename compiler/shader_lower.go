package compiler

import (
	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/shader"
)

// shaderFnOf returns the function an expression names (core.shader's
// argument), or nil.
func shaderFnOf(x Expr) *FuncInst {
	switch v := x.(type) {
	case *Ident:
		if v.Sym != nil && v.Sym.Kind == SFunc {
			return v.Inst
		}
	case *Member:
		if v.Kind == MModule && v.Sym != nil && v.Sym.Kind == SFunc {
			return v.Method
		}
	case *Paren:
		return shaderFnOf(v.X)
	}
	return nil
}

// shaderCode lowers core.shader(f) to a ShaderCode value holding f's
// compiled code and interface, all constant data.
func (L *Lower) shaderCode(call *Call) lval {
	fi := shaderFnOf(call.Final[0])
	out := L.c.Shaders[fi]
	st := call.T.(*StructT)
	L.c.resolveStruct(st)
	tmp := L.allocaT(st)
	size, _ := L.sizeOf(st)
	L.memzero(tmp, size)
	if out == nil {
		L.d.Errorf(call.Pos, "internal: %s was not compiled as a shader", fi.Decl.Name)
		return lval{v: tmp, agg: true, owned: true}
	}
	m := out.Module
	setInt := func(base *ir.Value, s *StructT, name string, v int) {
		L.c.resolveStruct(s)
		f := s.Field(name)
		t, _ := L.scalarOf(f.Type)
		L.store(L.ptrAdd(base, f.Offset), L.iconst(t, int64(v)))
	}
	setStr := func(name, text string) {
		p := L.ptrAdd(tmp, st.Field(name).Offset)
		ga := L.emit(ir.OpGlobalAddr, ir.Ptr)
		ga.Sym = L.strData(text)
		L.store(p, ga)
		L.store(L.ptrAdd(p, 8), L.i64(int64(len(text))))
		L.store(L.ptrAdd(p, 16), L.iconst(ir.Ptr, 0))
	}
	elem := func(name string, i int) (*ir.Value, *StructT) {
		f := st.Field(name)
		at := f.Type.(*ArrayT)
		es := at.Elem.(*StructT)
		L.c.resolveStruct(es)
		return L.ptrAdd(tmp, f.Offset+int64(i)*es.Size), es
	}
	setInt(tmp, st, "stage", int(m.Stage))
	setStr("name", m.Name)
	setStr("entry", m.EntryName())
	setStr("spirv", string(out.SPIRV))
	setStr("msl", out.MSL)
	setStr("hlsl", out.HLSL)
	setInt(tmp, st, "groupX", m.Workgroup[0])
	setInt(tmp, st, "groupY", m.Workgroup[1])
	setInt(tmp, st, "groupZ", m.Workgroup[2])
	limit := func(field string, n int) int {
		max := int(st.Field(field).Type.(*ArrayT).N)
		if n > max {
			L.d.Errorf(call.Pos, "shader %s has %d %s; ShaderCode holds %d", m.Name, n, field, max)
			return max
		}
		return n
	}
	nb := limit("buffers", len(out.Bufs))
	setInt(tmp, st, "bufferCount", nb)
	for i := 0; i < nb; i++ {
		p, es := elem("buffers", i)
		setInt(p, es, "stride", out.Bufs[i].Stride)
		inst := 0
		if out.Bufs[i].Instance {
			inst = 1
		}
		setInt(p, es, "instance", inst)
	}
	na := limit("attrs", len(out.Attrs))
	setInt(tmp, st, "attrCount", na)
	for i := 0; i < na; i++ {
		a := out.Attrs[i]
		p, es := elem("attrs", i)
		setInt(p, es, "location", a.Location)
		setInt(p, es, "buffer", a.Buffer)
		setInt(p, es, "offset", a.Offset)
		setInt(p, es, "format", int(a.Format))
	}
	var binds []shader.Binding
	for _, p := range m.Params {
		switch p.Kind {
		case shader.PUniform, shader.PTexture, shader.PSampler, shader.PStorage:
			binds = append(binds, p.Binding)
		}
	}
	n := limit("bindings", len(binds))
	setInt(tmp, st, "bindingCount", n)
	for i := 0; i < n; i++ {
		b := binds[i]
		p, es := elem("bindings", i)
		setInt(p, es, "kind", int(b.Kind))
		setInt(p, es, "slot", b.Slot)
		setInt(p, es, "size", b.Size)
		setInt(p, es, "set", b.Set)
		setInt(p, es, "binding", b.Binding)
		setInt(p, es, "metal", b.Metal)
		setInt(p, es, "hlsl", b.HLSL)
	}
	return lval{v: tmp, agg: true, owned: true}
}
