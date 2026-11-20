package compiler

import (
	"fmt"
	"math"
	"sort"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/shader"
)

// Shader stages: functions marked @vertex, @fragment or @compute(x, y, z)
// are checked against the shader subset of the language and compiled to
// SPIR-V, MSL and HLSL after the whole program has been type-checked (see
// docs/shaders.md). They stay ordinary functions too, so CPU code (and
// the IR interpreter) can call them.

// ShaderOut is one compiled shader stage.
type ShaderOut struct {
	Module *shader.Module
	SPIRV  []byte
	MSL    string
	HLSL   string
	// DXBC is the HLSL compiled for shader model 5.0 (vs_5_0, ps_5_0,
	// cs_5_0), which Direct3D 11 and 12 both create shaders from;
	// MetalLib is the MSL compiled into a Metal library. Each is empty
	// unless Config.Precompile could make it on this host.
	DXBC     []byte
	MetalLib []byte
	Bufs     []shader.VertexBuffer
	Attrs    []shader.VertexAttr
}

// Bindings are the stage's resource bindings in parameter order: what
// ShaderCode.bindings holds.
func (o *ShaderOut) Bindings() []shader.Binding {
	var binds []shader.Binding
	for _, p := range o.Module.Params {
		switch p.Kind {
		case shader.PUniform, shader.PTexture, shader.PSampler, shader.PStorage:
			binds = append(binds, p.Binding)
		}
	}
	return binds
}

// stageOf reads a function's stage attribute.
func stageOf(fd *FnDecl) (shader.Stage, [3]int, *Attr, bool) {
	for i := range fd.Attrs {
		a := &fd.Attrs[i]
		switch a.Name {
		case "vertex":
			return shader.Vertex, [3]int{}, a, true
		case "fragment":
			return shader.Fragment, [3]int{}, a, true
		case "compute":
			wg := [3]int{1, 1, 1}
			for j, x := range a.All {
				if j < 3 {
					wg[j] = int(constIntOf(x))
				}
			}
			return shader.Compute, wg, a, true
		}
	}
	return 0, [3]int{}, nil, false
}

// CheckShaders checks and compiles every shader stage of the program.
func (c *Checker) CheckShaders() {
	insts := append([]*FuncInst(nil), c.instList...)
	sort.SliceStable(insts, func(i, j int) bool { return insts[i].Pos.Line < insts[j].Pos.Line })
	for _, fi := range insts {
		st, wg, a, ok := stageOf(fi.Decl)
		if !ok {
			continue
		}
		if c.Shaders == nil {
			c.Shaders = map[*FuncInst]*ShaderOut{}
		}
		if _, done := c.Shaders[fi]; done {
			continue
		}
		out := c.compileShader(fi, st, wg, a)
		c.Shaders[fi] = out
		if out != nil && c.cfg != nil && c.cfg.Precompile != nil {
			if err := c.cfg.Precompile(out); err != nil {
				c.d.Warnf(fi.Decl.Pos, "shader %s: no precompiled binary (%v); it is compiled from source when loaded", fi.Decl.Name, err)
			}
		}
	}
}

func (c *Checker) compileShader(fi *FuncInst, st shader.Stage, wg [3]int, a *Attr) *ShaderOut {
	fd := fi.Decl
	b := &shaderBuilder{c: c, entry: fi, funcs: map[*FuncInst]*shader.Func{}, building: map[*FuncInst]bool{},
		structs: map[*StructT]*shader.Struct{}, vars: map[*Symbol]*shader.Var{}, lines: map[string]bool{}}
	b.m = &shader.Module{Stage: st, Name: fd.Name, Workgroup: wg}
	errs := c.d.ErrorCount()
	switch {
	case fd.Impl != nil || fd.HasSelf:
		c.errf(fd.Pos, "@%s: a shader stage must be a free function, not a method", st)
	case fi.Generic:
		c.errf(fd.Pos, "@%s: a shader stage can't be generic", st)
	case fd.Async || fd.ExternC || fd.ExportC:
		c.errf(fd.Pos, "@%s: a shader stage can't be async, extern or export", st)
	case fd.Unsafe:
		c.errf(fd.Pos, "@%s: a shader stage can't be unsafe", st)
	}
	if st == shader.Compute {
		for _, n := range wg {
			if n < 1 || n > 1024 {
				c.errf(a.Pos, "@compute: workgroup sizes are 1 to 1024, got %d, %d, %d", wg[0], wg[1], wg[2])
				break
			}
		}
	}
	if c.d.ErrorCount() > errs {
		return nil
	}
	b.entryFunc(fi)
	if c.d.ErrorCount() > errs {
		return nil
	}
	m := b.m
	shader.AssignBindings(m)
	out := &ShaderOut{Module: m}
	var err error
	if out.SPIRV, err = shader.EmitSPIRV(m); err == nil {
		if out.MSL, err = shader.EmitMSL(m); err == nil {
			out.HLSL, err = shader.EmitHLSL(m)
		}
	}
	if err != nil {
		c.errf(fd.Pos, "shader %s: %v", fd.Name, err)
		return nil
	}
	if st == shader.Vertex {
		out.Bufs, out.Attrs = shader.VertexLayout(m)
	}
	return out
}

type shaderBuilder struct {
	c        *Checker
	m        *shader.Module
	entry    *FuncInst
	funcs    map[*FuncInst]*shader.Func
	building map[*FuncInst]bool
	structs  map[*StructT]*shader.Struct
	vars     map[*Symbol]*shader.Var
	nvar     int

	fn    *shader.Func
	fi    *FuncInst
	out   *[]shader.Stmt
	quiet int    // inside a std function: report at the call site instead
	why   string // the first problem found while quiet
	bad   bool
	lines map[string]bool // lines with an error already
}

func (b *shaderBuilder) errf(p Pos, f string, a ...any) {
	b.bad = true
	if b.quiet > 0 {
		if b.why == "" {
			b.why = fmt.Sprintf(f, a...)
		}
		return
	}
	// one error per line: a bad type shows up in a declaration and its value
	key := fmt.Sprintf("%s:%d", p.File, p.Line)
	if b.lines[key] {
		return
	}
	b.lines[key] = true
	b.c.errf(p, "shader %s: %s", b.entry.Decl.Name, fmt.Sprintf(f, a...))
}

func (b *shaderBuilder) emit(s shader.Stmt) { *b.out = append(*b.out, s) }

func (b *shaderBuilder) newVar(name string, t shader.Type) *shader.Var {
	b.nvar++
	return &shader.Var{Name: name, T: t, ID: b.nvar}
}

func (b *shaderBuilder) symVar(s *Symbol, p Pos) *shader.Var {
	if v, ok := b.vars[s]; ok {
		return v
	}
	v := b.newVar(s.Name, b.typ(s.Type, p))
	b.vars[s] = v
	return v
}

// ---------------------------------------------------------------- types

func isCoreStruct(t Type, names ...string) (*StructT, bool) {
	st, ok := t.(*StructT)
	if !ok || st.Decl == nil || st.Decl.Mod == nil || !st.Decl.Mod.Prelude {
		return nil, false
	}
	for _, n := range names {
		if st.Decl.Name == n {
			return st, true
		}
	}
	return st, len(names) == 0
}

func (b *shaderBuilder) typ(t Type, p Pos) shader.Type {
	switch v := t.(type) {
	case *Prim:
		switch v.K {
		case KVoid, KNever:
			return shader.TVoid
		case KBool:
			return shader.TBool
		case KI32, KI64, KUntypedInt:
			return shader.TInt
		case KU32, KU64:
			return shader.TUint
		case KF32, KUntypedFloat:
			return shader.TFloat
		case KF64:
			b.errf(p, "f64 is not available on the GPU (Metal has no doubles); use f32")
		case KI8, KI16, KU8, KU16:
			b.errf(p, "%s is not available in shader code; use i32 or u32", v)
		case KChar:
			b.errf(p, "char is not available in shader code")
		case KStr:
			b.errf(p, "strings are not available in shader code")
		default:
			b.errf(p, "%s is not available in shader code", v)
		}
		return shader.TInt
	case *StructT:
		if st, ok := isCoreStruct(v, "vec2", "vec3", "vec4", "ivec2", "ivec3", "mat4", "Texture2D", "Sampler", "Rgba8"); ok {
			switch st.Decl.Name {
			case "vec2", "vec3", "vec4":
				return shader.Vec(shader.TFloat, int(st.Decl.Name[3]-'0'))
			case "ivec2", "ivec3":
				return shader.Vec(shader.TInt, int(st.Decl.Name[4]-'0'))
			case "mat4":
				return shader.TMat4
			case "Texture2D":
				return shader.TTexture
			case "Sampler":
				return shader.TSampler
			case "Rgba8":
				return shader.Vec(shader.TFloat, 4)
			}
		}
		if b.c.sliceElem(v) != nil {
			b.errf(p, "a Slice<T> is a storage buffer, which only a shader stage's own parameters can be")
			return shader.TInt
		}
		return b.structType(v, p)
	case *ArrayT:
		el := b.typ(v.Elem, p)
		sz, _, _ := b.c.sizeAlign(v.Elem)
		if shader.IsResource(el) {
			b.errf(p, "arrays of %s are not supported in shader code", v.Elem)
		}
		return shader.Arr(el, int(v.N), int(sz))
	case *EnumT:
		b.c.resolveEnum(v)
		if v.IsResult {
			b.errf(p, "results (T ! E) are not available in shader code")
		} else if v.HasPayload() {
			b.errf(p, "enums with data (%s) are not available in shader code; plain enums are", v)
		}
		return shader.TInt
	case *DistinctT:
		return b.typ(v.Base, p)
	case *RangedT:
		b.errf(p, "ranged types (%s) are not checked on the GPU; use %s", v, v.Base)
		return b.typ(v.Base, p)
	case *NullableT:
		b.errf(p, "nullable types (%s) are not available in shader code", v)
	case *PtrT:
		b.errf(p, "pointers are not available in shader code")
	case *FuncT, *CFnT:
		b.errf(p, "function values and closures are not available in shader code")
	case *TupleT:
		b.errf(p, "tuples are not available in shader code; use a struct")
	case *BuiltinT:
		b.errf(p, "%s lives on the heap, which shader code can't use", v)
	default:
		b.errf(p, "%s is not available in shader code", t)
	}
	return shader.TInt
}

func (b *shaderBuilder) structType(st *StructT, p Pos) shader.Type {
	if s, ok := b.structs[st]; ok {
		return s
	}
	b.c.resolveStruct(st)
	if st.Decl != nil && st.Decl.Mod != nil && st.Decl.Mod.IsStd {
		switch st.Decl.Name {
		case "List", "Map", "Set", "StrBuf", "Arena", "Shared", "Weak":
			b.errf(p, "%s lives on the heap, which shader code can't use", st)
			return shader.TInt
		}
	}
	s := &shader.Struct{Name: st.Name, Size: int(st.Size), Align: int(st.AlignV)}
	b.structs[st] = s
	for _, f := range st.Fields {
		ft := b.typ(f.Type, f.Pos)
		if shader.IsResource(ft) {
			b.errf(p, "%s can't hold a %s: textures, samplers and buffers are only parameters", st, f.Type)
		}
		sf := &shader.Field{Name: f.Name, Type: ft, Offset: int(f.Offset), Format: shader.FormatOf(ft)}
		if _, ok := isCoreStruct(f.Type, "Rgba8"); ok {
			sf.Format = shader.FUnorm8x4
		}
		for _, a := range f.Attrs {
			switch a.Name {
			case "position":
				sf.Position = true
			case "depth":
				sf.Depth = true
			case "flat":
				sf.Flat = true
			case "align", "pad":
			default:
				b.c.errf(a.Pos, "unknown field attribute @%s (shader fields take @position, @depth and @flat)", a.Name)
			}
		}
		s.Fields = append(s.Fields, sf)
	}
	return s
}

// ---------------------------------------------------------------- entry

func attrNamed(as []Attr, names ...string) *Attr {
	for i := range as {
		for _, n := range names {
			if as[i].Name == n {
				return &as[i]
			}
		}
	}
	return nil
}

var builtinAttrs = map[string]shader.BuiltinVar{
	"vertexIndex": shader.BVertexIndex, "instanceIndex": shader.BInstanceIndex, "frontFacing": shader.BFrontFacing,
	"globalId": shader.BGlobalID, "localId": shader.BLocalID, "groupId": shader.BGroupID, "localIndex": shader.BLocalIndex,
}

var builtinStages = map[shader.BuiltinVar]shader.Stage{
	shader.BVertexIndex: shader.Vertex, shader.BInstanceIndex: shader.Vertex, shader.BFrontFacing: shader.Fragment,
	shader.BGlobalID: shader.Compute, shader.BLocalID: shader.Compute, shader.BGroupID: shader.Compute, shader.BLocalIndex: shader.Compute,
}

func (b *shaderBuilder) entryFunc(fi *FuncInst) {
	fd := fi.Decl
	st := b.m.Stage
	main := &shader.Func{Name: fd.Name}
	b.m.Main = main
	varyings := false
	for i, prm := range fd.Params {
		sym := fi.Params[i]
		t := sym.Type
		pp := &shader.Param{}
		for _, a := range prm.Attrs {
			switch a.Name {
			case "uniform", "instance":
			default:
				if _, ok := builtinAttrs[a.Name]; !ok {
					b.c.errf(a.Pos, "unknown parameter attribute @%s (shader parameters take @uniform, @instance, @vertexIndex, @instanceIndex, @frontFacing, @globalId, @localId, @groupId, @localIndex)", a.Name)
				}
			}
		}
		if prm.Mode == PRef {
			b.errf(prm.Pos, "parameter %s: shader stage parameters can't be ref", prm.Name)
		}
		switch {
		case attrNamed(prm.Attrs, "vertexIndex", "instanceIndex", "frontFacing", "globalId", "localId", "groupId", "localIndex") != nil:
			a := attrNamed(prm.Attrs, "vertexIndex", "instanceIndex", "frontFacing", "globalId", "localId", "groupId", "localIndex")
			bv := builtinAttrs[a.Name]
			pp.Kind, pp.Builtin = shader.PBuiltin, bv
			if builtinStages[bv] != st {
				b.errf(prm.Pos, "@%s is a %s stage input, not a %s one", a.Name, builtinStages[bv], st)
			}
			want := shader.BuiltinVarType(bv)
			if got := b.typ(t, prm.Pos); got != want {
				wn := map[shader.Type]string{shader.TInt: "i32", shader.TBool: "bool", shader.Vec(shader.TInt, 3): "ivec3"}[want]
				b.errf(prm.Pos, "@%s needs type %s, not %s", a.Name, wn, t)
			}
		case attrNamed(prm.Attrs, "uniform") != nil:
			pp.Kind = shader.PUniform
			s, ok := t.(*StructT)
			if !ok || b.c.sliceElem(t) != nil {
				b.errf(prm.Pos, "@uniform %s: a uniform block is a struct, not %s", prm.Name, t)
				break
			}
			if _, core := isCoreStruct(s, "vec2", "vec3", "vec4", "ivec2", "ivec3", "mat4", "Texture2D", "Sampler", "Rgba8"); core {
				b.errf(prm.Pos, "@uniform %s: a uniform block is a struct of your own, not %s", prm.Name, t)
				break
			}
			if ss, ok := b.typ(t, prm.Pos).(*shader.Struct); ok {
				b.checkBlock(ss, true, prm.Pos)
			}
		case b.c.sliceElem(t) != nil:
			pp.Kind = shader.PStorage
			el := b.typ(b.c.sliceElem(t), prm.Pos)
			sz, _, _ := b.c.sizeAlign(b.c.sliceElem(t))
			bt := &shader.Buffer{Elem: el, Stride: int(sz), ReadOnly: prm.Mode == PView}
			switch et := el.(type) {
			case *shader.Struct:
				b.checkBlock(et, false, prm.Pos)
			case *shader.Scalar:
				if et.K == shader.Bool {
					b.errf(prm.Pos, "storage buffer %s: bool has no fixed size on the GPU; use u32", prm.Name)
				}
			case *shader.Vector:
				if et.N == 3 || et.Elem.K == shader.Bool {
					b.errf(prm.Pos, "storage buffer %s: the GPU strides %s elements to 16 bytes, the CPU to %d; use vec4 or a struct padded to 16 bytes", prm.Name, b.c.sliceElem(t), sz)
				}
			default:
				b.errf(prm.Pos, "storage buffer %s: elements are scalars, vectors or structs of them, not %s", prm.Name, b.c.sliceElem(t))
			}
			v := b.newVar(prm.Name, bt)
			b.vars[sym] = v
		default:
			switch b.typ(t, prm.Pos).(type) {
			case *shader.Texture:
				pp.Kind = shader.PTexture
			case *shader.SamplerT:
				pp.Kind = shader.PSampler
			case *shader.Struct:
				switch st {
				case shader.Vertex:
					pp.Kind = shader.PVertex
					pp.Instance = attrNamed(prm.Attrs, "instance") != nil
					pp.Slot = len(b.m.ParamsOf(shader.PVertex))
					b.checkVertexStruct(t.(*StructT), prm.Pos)
				case shader.Fragment:
					if varyings {
						b.errf(prm.Pos, "a fragment stage takes one varyings struct (the vertex stage's result); %s is a second one: mark uniforms @uniform", prm.Name)
					}
					varyings = true
					pp.Kind = shader.PVaryings
					b.checkVaryings(t.(*StructT), prm.Pos, false)
				default:
					b.errf(prm.Pos, "parameter %s: compute stages take builtins (@globalId, ...), @uniform blocks, textures, samplers and storage buffers (Slice<T>)", prm.Name)
				}
			default:
				b.errf(prm.Pos, "parameter %s needs an attribute: @uniform for uniform blocks, or a builtin (@vertexIndex, @globalId, ...)", prm.Name)
			}
		}
		if pp.Kind != shader.PUniform && pp.Kind != shader.PVertex && pp.Kind != shader.PVaryings && attrNamed(prm.Attrs, "instance") != nil {
			b.errf(prm.Pos, "@instance marks a vertex struct parameter")
		}
		v := b.symVar(sym, prm.Pos)
		pp.V = v
		main.Params = append(main.Params, v)
		b.m.Params = append(b.m.Params, pp)
	}
	// result
	rt := b.typ(fi.Ret, fd.Pos)
	switch st {
	case shader.Vertex:
		s, ok := fi.Ret.(*StructT)
		if !ok || rt == nil {
			b.errf(fd.Pos, "a @vertex function returns a struct with a @position vec4 field (and the varyings for the fragment stage)")
		} else {
			b.checkVaryings(s, fd.Pos, true)
		}
	case shader.Fragment:
		switch r := rt.(type) {
		case *shader.Vector:
			if r != shader.Vec(shader.TFloat, 4) {
				b.errf(fd.Pos, "a @fragment function returns a vec4 color, or a struct of vec4 colors")
			}
		case *shader.Struct:
			for _, f := range r.Fields {
				if f.Depth {
					if f.Type != shader.TFloat {
						b.errf(fd.Pos, "@depth field %s must be f32", f.Name)
					}
					continue
				}
				if f.Type != shader.Vec(shader.TFloat, 4) || f.Position {
					b.errf(fd.Pos, "fragment output field %s must be a vec4 color (or a @depth f32)", f.Name)
				}
			}
		default:
			b.errf(fd.Pos, "a @fragment function returns a vec4 color, or a struct of vec4 colors")
		}
	case shader.Compute:
		if rt != shader.TVoid {
			b.errf(fd.Pos, "a @compute function returns nothing; write results to a storage buffer (Slice<T>)")
		}
	}
	b.m.Out = rt
	main.Ret = rt
	b.funcBody(fi, main)
}

func (b *shaderBuilder) checkBlock(s *shader.Struct, uniform bool, p Pos) {
	for _, f := range s.Fields {
		if f.Format == shader.FUnorm8x4 {
			b.errf(p, "%s.%s: Rgba8 is a vertex attribute format; use vec4 or u32 here", s.Name, f.Name)
			return
		}
	}
	if err := shader.CheckBlockLayout(s, uniform); err != nil {
		what := "storage buffer element"
		if uniform {
			what = "uniform block"
		}
		b.errf(p, "%s %s: %v", what, s.Name, err)
	}
}

func (b *shaderBuilder) checkVertexStruct(st *StructT, p Pos) {
	s, ok := b.typ(st, p).(*shader.Struct)
	if !ok {
		return
	}
	for _, f := range s.Fields {
		if f.Format == shader.FNone || f.Position || f.Depth {
			b.errf(p, "vertex struct %s: field %s (%s) is not a vertex attribute; use f32, vec2-4, i32, u32, ivec2-3 or Rgba8", s.Name, f.Name, f.Type)
		}
	}
}

func (b *shaderBuilder) checkVaryings(st *StructT, p Pos, out bool) {
	s, ok := b.typ(st, p).(*shader.Struct)
	if !ok {
		return
	}
	pos := 0
	for _, f := range s.Fields {
		switch {
		case f.Position:
			pos++
			if f.Type != shader.Vec(shader.TFloat, 4) {
				b.errf(p, "%s.%s: @position must be a vec4", s.Name, f.Name)
			}
		case f.Depth:
			b.errf(p, "%s.%s: @depth belongs to a fragment stage's output", s.Name, f.Name)
		case f.Format == shader.FUnorm8x4:
			b.errf(p, "%s.%s: Rgba8 is a vertex attribute format; pass the color on as a vec4", s.Name, f.Name)
		case f.Format == shader.FNone:
			b.errf(p, "%s.%s: %s can't be passed between stages; use f32, vec2-4, i32, u32 or ivec2-3", s.Name, f.Name, f.Type)
		}
	}
	if out && pos != 1 {
		b.errf(p, "the vertex stage's result %s needs exactly one @position vec4 field (the clip-space position)", s.Name)
	}
}

// ---------------------------------------------------------------- functions

func (b *shaderBuilder) funcBody(fi *FuncInst, f *shader.Func) {
	saveFn, saveFi, saveOut := b.fn, b.fi, b.out
	b.fn, b.fi = f, fi
	b.out = &f.Body
	b.building[fi] = true
	body := fi.Body
	if u, ok := body.(*UnsafeExpr); ok {
		b.errf(u.Pos, "unsafe code is not available in shader code")
		body = u.Body
	}
	if blk, ok := body.(*Block); ok {
		b.block(blk, func(tail Expr) {
			if tail != nil && !isVoid(finalType(tail)) && !isNever(finalType(tail)) {
				b.emit(&shader.Return{X: b.expr(tail)})
			} else if tail != nil {
				b.exprStmt(tail)
			}
		})
	} else if body != nil {
		b.emit(&shader.Return{X: b.expr(body)})
	}
	delete(b.building, fi)
	b.fn, b.fi, b.out = saveFn, saveFi, saveOut
}

// helper returns the shader function for a call of fi, building it on
// first use.
func (b *shaderBuilder) helper(fi *FuncInst, p Pos) *shader.Func {
	if f, ok := b.funcs[fi]; ok {
		return f
	}
	if b.building[fi] || fi == b.entry {
		b.errf(p, "%s calls itself: recursion is not available in shader code", fi.DisplayName())
		return nil
	}
	fd := fi.Decl
	if fd.ExternC || fi.Body == nil {
		b.errf(p, "C function %s can't be called from shader code", fd.Name)
		return nil
	}
	if fd.Async {
		b.errf(p, "async functions are not available in shader code")
		return nil
	}
	if _, _, _, ok := stageOf(fd); ok {
		b.errf(p, "%s is a shader stage; stages can't call each other (move the shared code into a plain function)", fd.Name)
		return nil
	}
	std := fd.Mod != nil && fd.Mod.IsStd
	if std {
		b.quiet++
	}
	saveBad, saveWhy := b.bad, b.why
	b.bad, b.why = false, ""
	f := &shader.Func{Name: fi.DisplayName()}
	if fd.HasSelf {
		if fd.SelfMode == PRef {
			b.errf(fd.Pos, "%s takes ref self: mutating methods are not available in shader code yet", fi.DisplayName())
		}
		f.Params = append(f.Params, b.symVar(fi.SelfSym, fd.Pos))
	}
	for i, prm := range fd.Params {
		if prm.Mode == PRef {
			b.errf(prm.Pos, "%s: ref parameters are not available in shader code yet; return the new value", fi.DisplayName())
		}
		f.Params = append(f.Params, b.symVar(fi.Params[i], prm.Pos))
	}
	f.Ret = b.typ(fi.Ret, fd.Pos)
	if shader.IsResource(f.Ret) {
		b.errf(fd.Pos, "%s returns a %s: textures and samplers can only be passed as parameters", fi.DisplayName(), fi.Ret)
	}
	b.funcBody(fi, f)
	bad, why := b.bad, b.why
	if std {
		b.quiet--
	}
	b.bad, b.why = saveBad || bad, saveWhy
	if bad {
		if std {
			if why == "" {
				why = "it is not shader code"
			}
			b.errf(p, "%s can't be used in shader code: %s", fi.DisplayName(), why)
		}
		return nil
	}
	b.funcs[fi] = f
	b.m.Funcs = append(b.m.Funcs, f)
	return f
}

// ---------------------------------------------------------------- statements

// block builds b's statements; tail receives its tail expression (or nil).
func (b *shaderBuilder) block(blk *Block, tail func(Expr)) {
	for _, s := range blk.Stmts {
		b.stmt(s)
	}
	tail(blk.Tail)
}

func (b *shaderBuilder) stmts(blk *Block) []shader.Stmt {
	var list []shader.Stmt
	save := b.out
	b.out = &list
	b.block(blk, func(t Expr) {
		if t != nil {
			b.exprStmt(t)
		}
	})
	b.out = save
	return list
}

func (b *shaderBuilder) stmt(s Stmt) {
	switch v := s.(type) {
	case *LetStmt:
		if v.Sym == nil {
			b.errf(v.Pos, "tuple destructuring is not available in shader code")
			return
		}
		x := b.expr(v.X)
		b.emit(&shader.Local{V: b.symVar(v.Sym, v.Pos), Init: x})
	case *AssignStmt:
		b.assign(v)
	case *ExprStmt:
		b.exprStmt(v.X)
	case *ReturnStmt:
		if v.AsErr {
			b.errf(v.Pos, "results are not available in shader code")
			return
		}
		if v.X == nil || isVoid(finalType(v.X)) {
			if v.X != nil {
				b.exprStmt(v.X)
			}
			b.emit(&shader.Return{})
			return
		}
		b.emit(&shader.Return{X: b.expr(v.X)})
	case *BreakStmt:
		b.emit(&shader.Break{})
	case *ContinueStmt:
		b.emit(&shader.Continue{})
	case *WhileStmt:
		c, pre := b.capture(func() shader.Expr { return b.expr(v.Cond) })
		body := b.stmts(v.Body)
		if len(pre) > 0 {
			body = append(append(pre, &shader.If{C: &shader.Unary{Op: "!", X: c}, Then: []shader.Stmt{&shader.Break{}}}), body...)
			c = nil
		}
		b.emit(&shader.Loop{C: c, Body: body})
	case *ForStmt:
		b.forStmt(v)
	case *DeferStmt:
		b.errf(v.Pos, "defer is not available in shader code")
	case *AssertStmt:
		if !v.Comptime {
			b.errf(v.Pos, "assert is not available in shader code")
		}
	default:
		b.errf(stmtPos(s), "this statement is not available in shader code")
	}
}

func (b *shaderBuilder) forStmt(v *ForStmt) {
	if v.Parallel || v.Await || len(v.Reduce) > 0 {
		b.errf(v.Pos, "parallel for and for await are not available in shader code")
		return
	}
	if len(v.Iters) != 1 {
		b.errf(v.Pos, "for loops over several sequences are not available in shader code")
		return
	}
	it := v.Iters[0]
	switch v.How {
	case "range":
		re, ok := it.X.(*RangeExpr)
		if !ok {
			b.errf(v.Pos, "for loops in shader code go over a range (a..b) or a fixed array")
			return
		}
		if v.IndexSym != nil {
			b.errf(v.Pos, "for i, x in a range is not available in shader code")
		}
		i := b.symVar(it.Sym, v.Pos)
		b.emit(&shader.Local{V: i, Init: b.expr(re.Lo)})
		hi := b.newVar("hi", i.T)
		b.emit(&shader.Local{V: hi, Init: b.expr(re.Hi)})
		op := "<"
		if re.Inclusive {
			op = "<="
		}
		one := b.one(i.T)
		body := b.stmts(v.Body)
		b.emit(&shader.Loop{C: &shader.Binary{Op: op, L: &shader.Ref{V: i}, R: &shader.Ref{V: hi}}, Body: body,
			Cont: []shader.Stmt{&shader.Assign{L: &shader.Ref{V: i}, R: &shader.Binary{Op: "+", L: &shader.Ref{V: i}, R: one}}}})
	case "array":
		if v.Ref {
			b.errf(v.Pos, "for x in ref is not available in shader code yet; index the array")
			return
		}
		at, ok := b.typ(finalType(it.X), v.Pos).(*shader.Array)
		if !ok {
			return
		}
		arr := b.newVar("arr", at)
		b.emit(&shader.Local{V: arr, Init: b.expr(it.X)})
		idx := b.newVar("i", shader.TInt)
		if v.IndexSym != nil {
			idx = b.symVar(v.IndexSym, v.Pos)
		}
		b.emit(&shader.Local{V: idx, Init: &shader.Const{T: shader.TInt}})
		x := b.symVar(it.Sym, v.Pos)
		body := append([]shader.Stmt{&shader.Local{V: x, Init: &shader.Index{X: &shader.Ref{V: arr}, I: &shader.Ref{V: idx}}}}, b.stmts(v.Body)...)
		b.emit(&shader.Loop{C: &shader.Binary{Op: "<", L: &shader.Ref{V: idx}, R: &shader.Const{T: shader.TInt, Bits: uint32(at.N)}},
			Body: body, Cont: []shader.Stmt{&shader.Assign{L: &shader.Ref{V: idx}, R: &shader.Binary{Op: "+", L: &shader.Ref{V: idx}, R: &shader.Const{T: shader.TInt, Bits: 1}}}}})
	default:
		b.errf(v.Pos, "for loops in shader code go over a range (a..b) or a fixed array")
	}
}

func (b *shaderBuilder) one(t shader.Type) shader.Expr {
	sc := shader.ScalarOf(t)
	if sc.K == shader.Float {
		return &shader.Const{T: sc, Bits: math.Float32bits(1)}
	}
	return &shader.Const{T: sc, Bits: 1}
}

func (b *shaderBuilder) assign(v *AssignStmt) {
	if v.Op == "=" {
		r := b.expr(v.R)
		l := b.place(v.L)
		if l != nil {
			b.emit(&shader.Assign{L: l, R: r})
		}
		return
	}
	op := v.Op[:len(v.Op)-1]
	l := b.place(v.L)
	if l == nil {
		return
	}
	var r shader.Expr
	if fi, ok := opAssignMethods[v.Pos]; ok {
		r = b.callInst(fi, l, []Expr{v.R}, v.Pos)
	} else {
		r = b.arith(op, l, b.expr(v.R), v.Pos)
	}
	b.emit(&shader.Assign{L: l, R: r})
}

// exprStmt builds e for its effects.
func (b *shaderBuilder) exprStmt(e Expr) {
	switch v := e.(type) {
	case *IfExpr:
		b.ifStmt(v, nil)
		return
	case *Block:
		for _, s := range b.stmts(v) {
			b.emit(s)
		}
		return
	case *Paren:
		b.exprStmt(v.X)
		return
	case *UnsafeExpr:
		b.errf(v.Pos, "unsafe code is not available in shader code")
		return
	case *Call:
		x := b.expr(e)
		if c, ok := x.(*shader.Call); ok {
			b.emit(&shader.Eval{X: c})
		}
		return
	}
	b.expr(e) // checked for the subset; no effects
}

// ifStmt builds an if; with dst set, each branch's value goes to dst.
func (b *shaderBuilder) ifStmt(v *IfExpr, dst *shader.Var) {
	c := b.expr(v.Cond)
	branch := func(e Expr) []shader.Stmt {
		var list []shader.Stmt
		save := b.out
		b.out = &list
		switch x := e.(type) {
		case *Block:
			b.block(x, func(t Expr) {
				if t == nil {
					return
				}
				if dst != nil && !isNever(finalType(t)) {
					b.emit(&shader.Assign{L: &shader.Ref{V: dst}, R: b.expr(t)})
				} else {
					b.exprStmt(t)
				}
			})
		case *IfExpr:
			b.ifStmt(x, dst)
		case nil:
		default:
			if dst != nil {
				b.emit(&shader.Assign{L: &shader.Ref{V: dst}, R: b.expr(x)})
			} else {
				b.exprStmt(x)
			}
		}
		b.out = save
		return list
	}
	then := branch(v.Then)
	var els []shader.Stmt
	if v.Else != nil {
		els = branch(v.Else)
	}
	b.emit(&shader.If{C: c, Then: then, Else: els})
}

// capture builds f's expression with the statements it needs collected
// apart, for contexts that evaluate it only sometimes.
func (b *shaderBuilder) capture(f func() shader.Expr) (shader.Expr, []shader.Stmt) {
	var list []shader.Stmt
	save := b.out
	b.out = &list
	x := f()
	b.out = save
	return x, list
}

// ---------------------------------------------------------------- places

func (b *shaderBuilder) place(e Expr) shader.Expr {
	switch v := e.(type) {
	case *Ident:
		if v.Sym == nil || v.Sym.Kind != SVar {
			b.errf(v.Pos, "%s can't be assigned", v.Name)
			return nil
		}
		return &shader.Ref{V: b.symVar(v.Sym, v.Pos)}
	case *SelfExpr:
		return &shader.Ref{V: b.symVar(v.Sym, v.Pos)}
	case *Paren:
		return b.place(v.X)
	case *Member, *Index:
		x := b.expr(e)
		switch x.(type) {
		case *shader.Member, *shader.Index, *shader.BufElem:
			return x
		}
	}
	b.errf(e.P(), "this can't be assigned in shader code")
	return nil
}

// ---------------------------------------------------------------- expressions

func (b *shaderBuilder) bad0() shader.Expr { return &shader.Const{T: shader.TInt} }

// expr builds e with its contextual conversion.
func (b *shaderBuilder) expr(e Expr) shader.Expr {
	x := b.raw(e)
	to, from := e.Conv(), e.Ty()
	if to == nil || to == from || from == Type(tUInt) || from == Type(tUFlt) {
		return x
	}
	switch to.(type) {
	case *DistinctT:
		return x
	}
	if _, ok := from.(*DistinctT); ok {
		return x
	}
	if r, ok := from.(*RangedT); ok && r.Base == to {
		return x
	}
	if isNever(from) {
		return x
	}
	b.errf(e.P(), "converting %s to %s is not available in shader code", from, to)
	return x
}

func (b *shaderBuilder) floatConst(f float64) shader.Expr {
	return &shader.Const{T: shader.TFloat, Bits: math.Float32bits(float32(f))}
}

// constOf builds a numeric constant of type t (a literal's own type).
func (b *shaderBuilder) constOf(f float64, i int64, isF bool, t Type, p Pos) shader.Expr {
	st := b.typ(t, p)
	sc, ok := st.(*shader.Scalar)
	if !ok {
		b.errf(p, "a number is not a %s", t)
		return b.bad0()
	}
	switch sc.K {
	case shader.Float:
		if !isF {
			f = float64(i)
		}
		return b.floatConst(f)
	case shader.Bool:
		if i != 0 {
			return &shader.Const{T: sc, Bits: 1}
		}
		return &shader.Const{T: sc}
	}
	if isF {
		i = int64(f)
	}
	if i > math.MaxUint32 || i < math.MinInt32 {
		b.errf(p, "%d does not fit in 32 bits, the size of integers on the GPU", i)
	}
	return &shader.Const{T: sc, Bits: uint32(i)}
}

func (b *shaderBuilder) constVal(cv *ConstVal, t Type, p Pos) shader.Expr {
	switch cv.Kind {
	case CInt, CChar:
		if isFloat(t) {
			return b.constOf(cv.asFloat(), 0, true, t, p)
		}
		return b.constOf(0, cv.I, false, t, p)
	case CFloat:
		return b.constOf(cv.F, 0, true, t, p)
	case CBool:
		if cv.B {
			return &shader.Const{T: shader.TBool, Bits: 1}
		}
		return &shader.Const{T: shader.TBool}
	case CAgg:
		return b.expr(cv.X)
	case CStr:
		b.errf(p, "strings are not available in shader code")
	}
	return b.bad0()
}

func (b *shaderBuilder) raw(e Expr) shader.Expr {
	t := e.Ty()
	switch v := e.(type) {
	case *IntLit:
		return b.constOf(float64(v.Val), int64(v.Val), false, t, v.Pos)
	case *FloatLit:
		return b.constOf(v.Val, int64(v.Val), true, t, v.Pos)
	case *BoolLit:
		if v.Val {
			return &shader.Const{T: shader.TBool, Bits: 1}
		}
		return &shader.Const{T: shader.TBool}
	case *CharLit:
		b.errf(v.Pos, "char is not available in shader code")
	case *StrLit:
		b.errf(v.Pos, "strings are not available in shader code")
	case *NullLit:
		b.errf(v.Pos, "null is not available in shader code")
	case *Paren:
		return b.expr(v.X)
	case *Ident:
		switch v.Sym.Kind {
		case SVar:
			if v.Sym.Ctx != nil && b.fi != nil && v.Sym.Ctx.Inst != b.fi {
				b.errf(v.Pos, "%s is captured from outside: shader code only sees its own variables", v.Name)
			}
			return &shader.Ref{V: b.symVar(v.Sym, v.Pos)}
		case SConst:
			return b.constVal(v.Sym.Const, t, v.Pos)
		case SFunc:
			b.errf(v.Pos, "function values are not available in shader code")
		default:
			b.errf(v.Pos, "%s is not a value in shader code", v.Name)
		}
	case *SelfExpr:
		return &shader.Ref{V: b.symVar(v.Sym, v.Pos)}
	case *Member:
		return b.member(v)
	case *Index:
		return b.index(v)
	case *Call:
		return b.call(v)
	case *Unary:
		if v.Method != nil {
			return b.callInst(v.Method, b.expr(v.X), nil, v.Pos)
		}
		x := b.expr(v.X)
		switch v.Op {
		case "-", "!", "~":
			return &shader.Unary{Op: v.Op, X: x}
		}
		b.errf(v.Pos, "operator %s is not available in shader code", v.Op)
	case *Binary:
		return b.binary(v)
	case *Ternary:
		c := b.expr(v.C)
		return b.lazySelect(c, func() shader.Expr { return b.expr(v.A) }, func() shader.Expr { return b.expr(v.B) }, t, v.Pos)
	case *StructLit:
		return b.structLit(v)
	case *ArrayLit:
		at, ok := b.typ(t, v.Pos).(*shader.Array)
		if !ok || v.ListNew != nil {
			b.errf(v.Pos, "a List lives on the heap, which shader code can't use; use a fixed array")
			return b.bad0()
		}
		var els []shader.Expr
		for _, x := range v.Elems {
			els = append(els, b.expr(x))
		}
		return &shader.Construct{T: at, Args: els}
	case *EnumShort:
		if v.Variant != nil && !v.Variant.Enum.HasPayload() {
			return &shader.Const{T: shader.TInt, Bits: uint32(v.Variant.Index)}
		}
		b.errf(v.Pos, "enums with data are not available in shader code")
	case *Block:
		var tail shader.Expr
		for _, s := range b.stmts(&Block{EB: v.EB, Stmts: v.Stmts}) {
			b.emit(s)
		}
		if v.Tail != nil {
			tail = b.expr(v.Tail)
		}
		if tail == nil {
			return b.bad0()
		}
		return tail
	case *IfExpr:
		st := b.typ(t, v.Pos)
		dst := b.newVar("if", st)
		b.emit(&shader.Local{V: dst})
		b.ifStmt(v, dst)
		return &shader.Ref{V: dst}
	case *MatchExpr:
		b.errf(v.Pos, "match is not available in shader code yet; use if")
	case *UnsafeExpr:
		b.errf(v.Pos, "unsafe code is not available in shader code")
	case *Lambda:
		b.errf(v.Pos, "closures are not available in shader code")
	case *Await, *Spawn:
		b.errf(e.P(), "async code is not available in shader code")
	case *Try, *Unwrap:
		b.errf(e.P(), "results and nullable values are not available in shader code")
	case *SizeofExpr:
		return b.constOf(0, v.Val, false, t, v.Pos)
	case *OffsetofExpr:
		return b.constOf(0, v.Val, false, t, v.Pos)
	case *TupleLit:
		b.errf(v.Pos, "tuples are not available in shader code; use a struct")
	case *RefExpr:
		b.errf(v.Pos, "ref arguments are not available in shader code yet")
	default:
		b.errf(e.P(), "this expression is not available in shader code")
	}
	return b.bad0()
}

// lazySelect is c ? a : b, keeping a and b lazy when they need statements.
func (b *shaderBuilder) lazySelect(c shader.Expr, a, bb func() shader.Expr, t Type, p Pos) shader.Expr {
	xa, pa := b.capture(a)
	xb, pb := b.capture(bb)
	if len(pa) == 0 && len(pb) == 0 {
		return &shader.Select{C: c, A: xa, B: xb}
	}
	dst := b.newVar("sel", b.typ(t, p))
	b.emit(&shader.Local{V: dst})
	b.emit(&shader.If{C: c, Then: append(pa, &shader.Assign{L: &shader.Ref{V: dst}, R: xa}),
		Else: append(pb, &shader.Assign{L: &shader.Ref{V: dst}, R: xb})})
	return &shader.Ref{V: dst}
}

func vecComp(name string) int {
	return strings.IndexByte("xyzw", name[0])
}

func (b *shaderBuilder) member(m *Member) shader.Expr {
	t := m.T
	switch m.Kind {
	case MField:
		xt := finalType(m.X)
		if st, ok := isCoreStruct(xt, "vec2", "vec3", "vec4", "ivec2", "ivec3"); ok && st != nil {
			return &shader.Member{X: b.expr(m.X), I: vecComp(m.Name)}
		}
		if _, ok := isCoreStruct(xt, "mat4"); ok {
			b.errf(m.Pos, "mat4.m is the CPU layout of a matrix; index it (m.m[i]) or use mat4's methods")
			return b.bad0()
		}
		if _, ok := isCoreStruct(xt, "Rgba8"); ok {
			b.errf(m.Pos, "read an Rgba8 with toVec4() in shader code")
			return b.bad0()
		}
		if _, ok := isCoreStruct(xt, "Texture2D", "Sampler"); ok {
			b.errf(m.Pos, "%s fields are CPU-side state; use its methods", xt)
			return b.bad0()
		}
		x := b.expr(m.X)
		if _, ok := x.Type().(*shader.Struct); !ok {
			b.errf(m.Pos, "field %s of %s is not available in shader code", m.Name, xt)
			return b.bad0()
		}
		return &shader.Member{X: x, I: m.Field.Index}
	case MProp:
		return b.callInst(m.Method, b.expr(m.X), nil, m.Pos)
	case MModule:
		if m.Sym.Kind == SConst {
			return b.constVal(m.Sym.Const, t, m.Pos)
		}
		b.errf(m.Pos, "%s is not a value in shader code", m.Name)
	case MVariant:
		if !m.Variant.Enum.HasPayload() {
			return &shader.Const{T: shader.TInt, Bits: uint32(m.Variant.Index)}
		}
		b.errf(m.Pos, "enums with data are not available in shader code")
	case MStatic:
		if cv, ok := b.c.builtinTypeConst(m); ok {
			return b.constVal(cv, t, m.Pos)
		}
		switch m.Builtin {
		case "inf":
			return b.floatConst(math.Inf(1))
		case "nan":
			return b.floatConst(math.NaN())
		case "epsilon":
			return b.floatConst(1.1920929e-07)
		}
		b.errf(m.Pos, "%s is not available in shader code", m.Name)
	case MBuiltin:
		if m.Builtin == "len" {
			if a, ok := finalType(m.X).(*ArrayT); ok {
				return &shader.Const{T: shader.TInt, Bits: uint32(a.N)}
			}
		}
		b.errf(m.Pos, "%s is not available in shader code", m.Name)
	default:
		b.errf(m.Pos, "this member access is not available in shader code")
	}
	return b.bad0()
}

func (b *shaderBuilder) index(ix *Index) shader.Expr {
	if len(ix.Idx) != 1 {
		b.errf(ix.Pos, "this indexing is not available in shader code")
		return b.bad0()
	}
	i := b.expr(ix.Idx[0])
	if sc := shader.ScalarOf(i.Type()); sc == nil || (sc.K != shader.Int && sc.K != shader.Uint) {
		b.errf(ix.Pos, "an index is an integer")
		return b.bad0()
	}
	xt := finalType(ix.X)
	// mat4.m[i]: element i of the column-major matrix
	if mm, ok := ix.X.(*Member); ok && mm.Kind == MField && mm.Name == "m" {
		if _, ok := isCoreStruct(finalType(mm.X), "mat4"); ok {
			mat := b.expr(mm.X)
			if c, ok := i.(*shader.Const); ok {
				k := int(int32(c.Bits))
				if k < 0 || k > 15 {
					b.errf(ix.Pos, "mat4 element %d is out of range 0..15", k)
					return b.bad0()
				}
				return &shader.Member{X: &shader.Member{X: mat, I: k / 4}, I: k % 4}
			}
			four := &shader.Const{T: shader.ScalarOf(i.Type()), Bits: 4}
			return &shader.Index{X: &shader.Index{X: mat, I: &shader.Binary{Op: "/", L: i, R: four}}, I: &shader.Binary{Op: "%", L: i, R: four}}
		}
	}
	if b.c.sliceElem(xt) != nil {
		if id, ok := ix.X.(*Ident); ok && id.Sym != nil {
			if v, ok := b.vars[id.Sym]; ok {
				if _, isB := v.T.(*shader.Buffer); isB {
					return &shader.BufElem{Buf: v, I: i}
				}
			}
		}
		b.errf(ix.Pos, "only a stage's storage buffer parameters can be indexed like this in shader code")
		return b.bad0()
	}
	if _, ok := xt.(*ArrayT); ok {
		return &shader.Index{X: b.expr(ix.X), I: i}
	}
	b.errf(ix.Pos, "indexing %s is not available in shader code", xt)
	return b.bad0()
}

func (b *shaderBuilder) structLit(v *StructLit) shader.Expr {
	if v.New {
		b.errf(v.Pos, "new allocates on the heap, which shader code can't use")
		return b.bad0()
	}
	st, ok := v.ST.(*StructT)
	if !ok {
		b.errf(v.Pos, "this literal is not available in shader code")
		return b.bad0()
	}
	if _, ok := isCoreStruct(st, "mat4"); ok {
		// mat4 { m: [16 floats, column by column] }
		if len(v.Final) == 1 {
			if al, ok := v.Final[0].(*ArrayLit); ok && len(al.Elems) == 16 {
				var cols []shader.Expr
				for c := 0; c < 4; c++ {
					var comps []shader.Expr
					for r := 0; r < 4; r++ {
						comps = append(comps, b.expr(al.Elems[c*4+r]))
					}
					cols = append(cols, &shader.Construct{T: shader.Vec(shader.TFloat, 4), Args: comps})
				}
				return &shader.Construct{T: shader.TMat4, Args: cols}
			}
		}
		b.errf(v.Pos, "build a mat4 with mat4.identity(), mat4.new(d) or an array literal of 16 floats")
		return b.bad0()
	}
	if _, ok := isCoreStruct(st, "Texture2D", "Sampler", "Rgba8"); ok {
		b.errf(v.Pos, "%s values come from the stage's parameters in shader code", st)
		return b.bad0()
	}
	t := b.typ(st, v.Pos)
	var args []shader.Expr
	for _, x := range v.Final {
		args = append(args, b.expr(x))
	}
	return &shader.Construct{T: t, Args: args}
}

func (b *shaderBuilder) splatTo(t shader.Type, x shader.Expr) shader.Expr {
	if _, ok := t.(*shader.Vector); ok {
		if _, isS := x.Type().(*shader.Scalar); isS {
			return &shader.Construct{T: t, Args: []shader.Expr{x}}
		}
	}
	return x
}

// arith builds l op r for numbers and vectors (a scalar side is splatted).
func (b *shaderBuilder) arith(op string, l, r shader.Expr, p Pos) shader.Expr {
	lt, rt := l.Type(), r.Type()
	if _, ok := lt.(*shader.Matrix); ok && op == "*" {
		return &shader.Binary{Op: op, L: l, R: r}
	}
	if op == "<<" || op == ">>" {
		// the shift count may have another integer type
		return &shader.Binary{Op: op, L: l, R: r}
	}
	if _, ok := lt.(*shader.Vector); ok {
		r = b.splatTo(lt, r)
	} else if _, ok := rt.(*shader.Vector); ok {
		l = b.splatTo(rt, l)
	}
	if l.Type() != r.Type() {
		b.errf(p, "operator %s on %s and %s is not available in shader code", op, lt, rt)
	}
	return &shader.Binary{Op: op, L: l, R: r}
}

func (b *shaderBuilder) binary(v *Binary) shader.Expr {
	switch v.Special {
	case "op":
		if v.Swap {
			return b.callInst(v.Method, b.expr(v.R), []Expr{v.L}, v.Pos)
		}
		return b.callInst(v.Method, b.expr(v.L), []Expr{v.R}, v.Pos)
	case "cmp":
		r := b.callInst(v.Method, b.expr(v.L), []Expr{v.R}, v.Pos)
		return &shader.Binary{Op: v.Op, L: r, R: &shader.Const{T: shader.ScalarOf(r.Type())}}
	case "eq":
		l, r := b.expr(v.L), b.expr(v.R)
		eq := b.equal(l, r, v.Pos)
		if v.Op == "!=" {
			return &shader.Unary{Op: "!", X: eq}
		}
		return eq
	case "":
	default:
		b.errf(v.Pos, "operator %s on %s is not available in shader code", v.Op, finalType(v.L))
		return b.bad0()
	}
	switch v.Op {
	case "&&", "||":
		l := b.expr(v.L)
		r, pre := b.capture(func() shader.Expr { return b.expr(v.R) })
		if len(pre) == 0 {
			return &shader.Binary{Op: v.Op, L: l, R: r}
		}
		dst := b.newVar("cond", shader.TBool)
		b.emit(&shader.Local{V: dst, Init: l})
		c := shader.Expr(&shader.Ref{V: dst})
		if v.Op == "||" {
			c = &shader.Unary{Op: "!", X: c}
		}
		b.emit(&shader.If{C: c, Then: append(pre, &shader.Assign{L: &shader.Ref{V: dst}, R: r})})
		return &shader.Ref{V: dst}
	case "??":
		b.errf(v.Pos, "?? is not available in shader code")
		return b.bad0()
	case "==", "!=", "<", "<=", ">", ">=":
		l, r := b.expr(v.L), b.expr(v.R)
		if _, ok := l.Type().(*shader.Scalar); !ok {
			b.errf(v.Pos, "comparing %s with %s is not available in shader code", finalType(v.L), v.Op)
		}
		return &shader.Binary{Op: v.Op, L: l, R: r}
	}
	return b.arith(v.Op, b.expr(v.L), b.expr(v.R), v.Pos)
}

// equal compares two values of one type component by component.
func (b *shaderBuilder) equal(l, r shader.Expr, p Pos) shader.Expr {
	switch t := l.Type().(type) {
	case *shader.Scalar:
		return &shader.Binary{Op: "==", L: l, R: r}
	case *shader.Vector:
		return &shader.Builtin{Op: shader.BAll, Args: []shader.Expr{&shader.Binary{Op: "==", L: l, R: r}}, T: shader.TBool}
	case *shader.Struct:
		var acc shader.Expr
		for i := range t.Fields {
			e := b.equal(&shader.Member{X: l, I: i}, &shader.Member{X: r, I: i}, p)
			if acc == nil {
				acc = e
			} else {
				acc = &shader.Binary{Op: "&&", L: acc, R: e}
			}
		}
		if acc == nil {
			return &shader.Const{T: shader.TBool, Bits: 1}
		}
		return acc
	}
	b.errf(p, "comparing %s values is not available in shader code", l.Type())
	return &shader.Const{T: shader.TBool}
}

// ---------------------------------------------------------------- calls

func (b *shaderBuilder) call(call *Call) shader.Expr {
	if call.Safe || call.LazyTask {
		b.errf(call.Pos, "this call is not available in shader code")
		return b.bad0()
	}
	switch call.Kind {
	case CFunc:
		var recv shader.Expr
		return b.callInstModes(call.Inst, recv, call.Final, call.Modes, call.Pos)
	case CMethod:
		if call.RecvMode == PRef {
			b.errf(call.Pos, "%s mutates its receiver: mutating methods are not available in shader code yet", call.Inst.DisplayName())
			return b.bad0()
		}
		if len(call.RecvVia) > 0 {
			b.errf(call.Pos, "this method call is not available in shader code")
			return b.bad0()
		}
		return b.callInstModes(call.Inst, b.expr(call.Recv), call.Final, call.Modes, call.Pos)
	case CConvert:
		x := b.expr(call.Final[0])
		to := b.typ(call.ConvTo, call.Pos)
		if lit, ok := x.(*shader.Const); ok {
			if sc, ok := to.(*shader.Scalar); ok && lit.T.K != shader.Bool && sc.K != shader.Bool {
				// fold conversions of literals
				var f float64
				switch lit.T.K {
				case shader.Float:
					f = float64(math.Float32frombits(lit.Bits))
				case shader.Int:
					f = float64(int32(lit.Bits))
				default:
					f = float64(lit.Bits)
				}
				return b.constOf(f, int64(f), true, call.ConvTo, call.Pos)
			}
		}
		if _, ok := to.(*shader.Scalar); !ok {
			b.errf(call.Pos, "converting to %s is not available in shader code", call.ConvTo)
			return x
		}
		if _, ok := x.Type().(*shader.Scalar); !ok {
			b.errf(call.Pos, "converting %s is not available in shader code", finalType(call.Final[0]))
			return x
		}
		if x.Type() == to {
			return x
		}
		return &shader.Convert{T: to, X: x}
	case CBuiltin:
		switch call.Builtin {
		case "core.fsqrt", "core.fabs":
			x := b.expr(call.Final[0])
			op := shader.BSqrt
			if call.Builtin == "core.fabs" {
				op = shader.BAbs
			}
			return &shader.Builtin{Op: op, Args: []shader.Expr{x}, T: x.Type()}
		}
		b.errf(call.Pos, "%s is not available in shader code", call.Builtin)
	case CStructCtor:
		return b.expr(call.Final[0])
	case CVariant:
		if !call.Variant.Enum.HasPayload() {
			return &shader.Const{T: shader.TInt, Bits: uint32(call.Variant.Index)}
		}
		b.errf(call.Pos, "enums with data are not available in shader code")
	case CClosure:
		b.errf(call.Pos, "calling a closure or function value is not available in shader code")
	case CC, CCFn:
		b.errf(call.Pos, "C functions can't be called from shader code")
	default:
		b.errf(call.Pos, "this call is not available in shader code")
	}
	return b.bad0()
}

func (b *shaderBuilder) callInstModes(fi *FuncInst, recv shader.Expr, args []Expr, modes []ParamMode, p Pos) shader.Expr {
	for i, m := range modes {
		if m == PRef && i < len(args) {
			b.errf(p, "%s takes a ref argument: ref parameters are not available in shader code yet", fi.DisplayName())
			return b.bad0()
		}
	}
	return b.callInst(fi, recv, args, p)
}

// callInst calls fi (recv is the receiver of a method, or nil).
func (b *shaderBuilder) callInst(fi *FuncInst, recv shader.Expr, args []Expr, p Pos) shader.Expr {
	if fi.Self != nil && b.c.sliceElem(fi.Self) != nil {
		if fi.Decl.Name == "len" || fi.Decl.Name == "count" {
			b.errf(p, "a storage buffer's length is not available on every GPU (Metal has none); pass the count in a @uniform block")
		} else {
			b.errf(p, "Slice.%s is not available in shader code; index the storage buffer", fi.Decl.Name)
		}
		return b.bad0()
	}
	var xs []shader.Expr
	if recv != nil {
		xs = append(xs, recv)
	}
	for _, a := range args {
		xs = append(xs, b.expr(a))
	}
	if x, ok := b.intrinsic(fi, xs, p); ok {
		return x
	}
	if fi.Decl.Name == "discard" && fi.Decl.Mod != nil && fi.Decl.Mod.Prelude && fi.Self == nil {
		if b.m.Stage != shader.Fragment {
			b.errf(p, "discard() ends a fragment invocation; it is not available in a %s stage", b.m.Stage)
		}
		b.emit(&shader.Discard{})
		if b.fn != nil {
			b.fn.Discards = true
		}
		return b.bad0()
	}
	if fi.Decl.ExternC {
		if op, ok := cMath[cNameOf(fi.Decl)]; ok && len(xs) > 0 {
			if xs[0].Type() != shader.TFloat {
				b.errf(p, "%s takes f32 in shader code", fi.Decl.Name)
			}
			return &shader.Builtin{Op: op, Args: xs, T: shader.TFloat}
		}
	}
	f := b.helper(fi, p)
	if f == nil {
		return b.bad0()
	}
	if len(f.Params) != len(xs) {
		b.errf(p, "internal: %s takes %d arguments, got %d", fi.DisplayName(), len(f.Params), len(xs))
		return b.bad0()
	}
	for i, x := range xs {
		if shader.IsResource(f.Params[i].T) {
			if _, ok := x.(*shader.Ref); !ok {
				b.errf(p, "pass textures and samplers by name")
			}
		}
	}
	if f.Discards && b.fn != nil {
		b.fn.Discards = true
	}
	return &shader.Call{F: f, Args: xs}
}

func cNameOf(fd *FnDecl) string {
	if fd.CName != "" {
		return fd.CName
	}
	return fd.Name
}

// cMath maps the C math functions std calls to GPU built-ins.
var cMath = map[string]shader.BuiltinOp{
	"sinf": shader.BSin, "cosf": shader.BCos, "tanf": shader.BTan, "asinf": shader.BAsin, "acosf": shader.BAcos,
	"atanf": shader.BAtan, "atan2f": shader.BAtan2, "expf": shader.BExp, "exp2f": shader.BExp2, "logf": shader.BLog,
	"log2f": shader.BLog2, "powf": shader.BPow, "floorf": shader.BFloor, "ceilf": shader.BCeil, "roundf": shader.BRound,
	"truncf": shader.BTrunc, "sqrtf": shader.BSqrt, "fabsf": shader.BAbs, "fminf": shader.BMin, "fmaxf": shader.BMax,
}

func isSwizzle(n string) bool {
	if len(n) < 2 || len(n) > 4 {
		return false
	}
	for i := 0; i < len(n); i++ {
		if strings.IndexByte("xyzw", n[i]) < 0 {
			return false
		}
	}
	return true
}

// intrinsic maps calls of std functions with GPU built-in equivalents.
// Other std functions compile from their Bismuth bodies.
func (b *shaderBuilder) intrinsic(fi *FuncInst, xs []shader.Expr, p Pos) (shader.Expr, bool) {
	fd := fi.Decl
	if fd.Mod == nil || !fd.Mod.Prelude {
		return nil, false
	}
	name := fd.Name
	bi := func(op shader.BuiltinOp, t shader.Type, args ...shader.Expr) (shader.Expr, bool) {
		return &shader.Builtin{Op: op, Args: args, T: t}, true
	}
	self := ""
	if st, ok := fi.Self.(*StructT); ok {
		self = st.Decl.Name
	}
	switch self {
	case "vec2", "vec3", "vec4", "ivec2", "ivec3":
		vt := b.typ(fi.Self, p)
		isF := shader.ScalarOf(vt).K == shader.Float
		switch {
		case name == "new":
			return &shader.Construct{T: vt, Args: xs}, true
		case name == "opAdd" || name == "opSub" || name == "opMul" || name == "opDiv":
			op := map[string]string{"opAdd": "+", "opSub": "-", "opMul": "*", "opDiv": "/"}[name]
			return b.arith(op, xs[0], xs[1], p), true
		case name == "opRMul":
			return b.arith("*", xs[1], xs[0], p), true
		case name == "opNeg":
			return &shader.Unary{Op: "-", X: xs[0]}, true
		case isSwizzle(name) && len(xs) == 1:
			var comps []int
			for i := 0; i < len(name); i++ {
				comps = append(comps, vecComp(name[i:]))
			}
			return &shader.Swizzle{X: xs[0], Comps: comps}, true
		case name == "abs":
			return bi(shader.BAbs, vt, xs...)
		case name == "min":
			return bi(shader.BMin, vt, xs...)
		case name == "max":
			return bi(shader.BMax, vt, xs...)
		case !isF:
			return nil, false
		case name == "dot":
			return bi(shader.BDot, shader.TFloat, xs...)
		case name == "length":
			return bi(shader.BLength, shader.TFloat, xs...)
		case name == "lengthSq":
			return bi(shader.BDot, shader.TFloat, xs[0], xs[0])
		case name == "distance":
			return bi(shader.BDistance, shader.TFloat, xs...)
		case name == "cross":
			return bi(shader.BCross, vt, xs...)
		case name == "lerp":
			return bi(shader.BMix, vt, xs[0], xs[1], b.splatTo(vt, xs[2]))
		case name == "floor":
			return bi(shader.BFloor, vt, xs...)
		case name == "ceil":
			return bi(shader.BCeil, vt, xs...)
		case name == "round":
			return bi(shader.BRound, vt, xs...)
		case name == "fract":
			return bi(shader.BFract, vt, xs...)
		case name == "sqrt":
			return bi(shader.BSqrt, vt, xs...)
		case name == "clamp":
			return bi(shader.BClamp, vt, xs...)
		case name == "step" && len(xs) == 2:
			return bi(shader.BStep, vt, xs...)
		case name == "reflect":
			return bi(shader.BReflect, vt, xs...)
		}
		return nil, false
	case "mat4":
		switch name {
		case "identity":
			var cols []shader.Expr
			for c := 0; c < 4; c++ {
				var comps []shader.Expr
				for r := 0; r < 4; r++ {
					v := 0.0
					if r == c {
						v = 1
					}
					comps = append(comps, b.floatConst(v))
				}
				cols = append(cols, &shader.Construct{T: shader.Vec(shader.TFloat, 4), Args: comps})
			}
			return &shader.Construct{T: shader.TMat4, Args: cols}, true
		case "opMul":
			return &shader.Binary{Op: "*", L: xs[0], R: xs[1]}, true
		case "transposed":
			return bi(shader.BTranspose, shader.TMat4, xs...)
		case "at":
			return &shader.Index{X: &shader.Index{X: xs[0], I: xs[1]}, I: xs[2]}, true
		}
		return nil, false
	case "Rgba8":
		if name == "toVec4" {
			return xs[0], true
		}
		return nil, false
	case "Texture2D":
		v4 := shader.Vec(shader.TFloat, 4)
		switch name {
		case "sample":
			if b.m.Stage != shader.Fragment {
				// implicit derivatives exist only in fragment stages
				return bi(shader.BSampleLevel, v4, xs[0], xs[1], xs[2], b.floatConst(0))
			}
			return bi(shader.BSample, v4, xs...)
		case "sampleLevel":
			return bi(shader.BSampleLevel, v4, xs...)
		case "load":
			return bi(shader.BLoad, v4, xs...)
		case "size":
			return bi(shader.BTexSize, shader.Vec(shader.TInt, 2), xs...)
		}
		b.errf(p, "Texture2D.%s is not available in shader code", name)
		return b.bad0(), true
	case "":
		if fi.Self != nil {
			return nil, false
		}
		f := shader.TFloat
		switch name {
		case "fract":
			return bi(shader.BFract, f, xs...)
		case "mix":
			return bi(shader.BMix, f, xs...)
		case "step":
			return bi(shader.BStep, f, xs...)
		case "smoothstep":
			return bi(shader.BSmoothstep, f, xs...)
		case "inverseSqrt":
			return bi(shader.BInverseSqrt, f, xs...)
		case "asin", "acos", "atan2":
			op := map[string]shader.BuiltinOp{"asin": shader.BAsin, "acos": shader.BAcos, "atan2": shader.BAtan2}[name]
			at := b.typ(fi.Ret, p)
			return &shader.Construct{T: at, Args: []shader.Expr{&shader.Builtin{Op: op, Args: xs, T: f}}}, true
		}
	}
	return nil, false
}
