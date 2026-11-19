package opt

import (
	"fmt"
	"math/rand"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Random program generator for differential testing. Programs are shaped
// like frontend output: every local lives in an alloca and is accessed by
// Load/Store; structs are allocas with constant-offset fields copied with
// Memcpy; arrays are indexed with masked indices; loops have bounded trip
// counts; calls only go to earlier functions (plus a bounded recursive
// one), so every program terminates and has no undefined behaviour.

type gvar struct {
	p *ir.Value
	t ir.Type
}

type gstruct struct {
	p      *ir.Value
	fields []gfield
	size   int64
}

type gfield struct {
	off int64
	t   ir.Type
}

type gen struct {
	r         *rand.Rand
	m         *ir.Module
	f         *ir.Func
	b         *ir.Block
	vars      []gvar
	structs   []gstruct
	arr       *ir.Value // local i64[8]
	callees   []*ir.Func
	mutators  []*ir.Func // void(ptr) on a 16-byte struct {i64, i32, i8}
	accessor  *ir.Func   // ptr(ptr list, i64 i): bounds-checked slot
	recur     *ir.Func
	budget    int
	loopDepth int
	ifDepth   int
	// typeSafe: memory outside allocas is only read with the type class it
	// was written with (programs valid for Ctx.TypeBasedAlias)
	typeSafe bool
	fscale   *ir.Func // void(ptr hdr {ptr data, i64 len}, f64 k) over f64 data
	mk       *ir.Func // void(ptr out, i64 x): writes a 16-byte struct (sret)
	fhdr     *ir.Value
	farr     *ir.Value
}

var intTypes = []ir.Type{ir.I8, ir.I16, ir.I32, ir.I64}

func (g *gen) intType() ir.Type {
	if g.r.Intn(3) == 0 {
		return ir.I64
	}
	return intTypes[g.r.Intn(len(intTypes))]
}

func (g *gen) cnst(t ir.Type) *ir.Value {
	v := g.b.NewValue(ir.OpConst, t)
	if t.IsFloat() {
		fs := []float64{0, 1, -1, 0.5, 3.25, -7.5, 1e10, 100}
		v.AuxFloat = fs[g.r.Intn(len(fs))]
		if t == ir.F32 {
			v.AuxFloat = float64(float32(v.AuxFloat))
		}
		return v
	}
	var x int64
	switch g.r.Intn(6) {
	case 0:
		x = 0
	case 1:
		x = 1
	case 2:
		x = -1
	case 3:
		x = int64(g.r.Intn(16))
	case 4:
		x = ir.MaxSigned(t)
		if g.r.Intn(2) == 0 {
			x = ir.MinSigned(t)
		}
	default:
		x = g.r.Int63() - g.r.Int63()
	}
	v.AuxInt = ir.NormInt(t, x)
	return v
}

func (g *gen) cint(t ir.Type, x int64) *ir.Value {
	v := g.b.NewValue(ir.OpConst, t)
	v.AuxInt = ir.NormInt(t, x)
	return v
}

func (g *gen) conv(v *ir.Value, t ir.Type) *ir.Value {
	switch {
	case v.Type == t:
		return v
	case v.Type.Size() < t.Size():
		op := ir.OpZExt
		if g.r.Intn(2) == 0 {
			op = ir.OpSExt
		}
		return g.b.NewValue(op, t, v)
	default:
		return g.b.NewValue(ir.OpTrunc, t, v)
	}
}

func (g *gen) leaf(t ir.Type) *ir.Value {
	if len(g.vars) == 0 {
		return g.cnst(t)
	}
	switch g.r.Intn(5) {
	case 0, 1:
		return g.cnst(t)
	case 2:
		if len(g.f.ParamValues) > 0 {
			p := g.f.ParamValues[g.r.Intn(len(g.f.ParamValues))]
			if p.Type.IsInt() && p.Type != ir.Ptr {
				return g.conv(p, t)
			}
		}
		return g.cnst(t)
	default:
		if len(g.vars) > 0 {
			vr := g.vars[g.r.Intn(len(g.vars))]
			ld := g.b.NewValue(ir.OpLoad, vr.t, vr.p)
			return g.conv(ld, t)
		}
		return g.cnst(t)
	}
}

func (g *gen) expr(t ir.Type, depth int) *ir.Value {
	if depth <= 0 || g.r.Intn(4) == 0 {
		return g.leaf(t)
	}
	switch k := g.r.Intn(20); {
	case k < 8:
		ops := []ir.Op{ir.OpAdd, ir.OpSub, ir.OpMul, ir.OpAnd, ir.OpOr, ir.OpXor, ir.OpAdd, ir.OpMul}
		op := ops[g.r.Intn(len(ops))]
		return g.b.NewValue(op, t, g.expr(t, depth-1), g.expr(t, depth-1))
	case k < 10:
		ops := []ir.Op{ir.OpShl, ir.OpLShr, ir.OpAShr}
		op := ops[g.r.Intn(len(ops))]
		var cnt *ir.Value
		if g.r.Intn(2) == 0 {
			cnt = g.cint(t, int64(g.r.Intn(t.Bits()+3)))
		} else {
			cnt = g.expr(g.intType(), depth-1)
		}
		return g.b.NewValue(op, t, g.expr(t, depth-1), cnt)
	case k < 12:
		// safe division
		x := g.expr(t, depth-1)
		y := g.expr(t, depth-1)
		if g.r.Intn(3) == 0 {
			d := int64(g.r.Intn(9) + 1)
			if g.r.Intn(2) == 0 && d > 1 {
				d = -d // never -1: MIN / -1 overflows
			}
			y = g.cint(t, d)
			if g.r.Intn(2) == 0 {
				y = g.cint(t, int64(1)<<uint(g.r.Intn(t.Bits()-1)))
			}
			ops := []ir.Op{ir.OpSDiv, ir.OpSRem, ir.OpUDiv, ir.OpURem}
			op := ops[g.r.Intn(4)]
			return g.b.NewValue(op, t, x, y)
		}
		if g.r.Intn(2) == 0 {
			y = g.b.NewValue(ir.OpOr, t, y, g.cint(t, 1))
			op := ir.OpUDiv
			if g.r.Intn(2) == 0 {
				op = ir.OpURem
			}
			return g.b.NewValue(op, t, x, y)
		}
		y = g.b.NewValue(ir.OpAnd, t, y, g.cint(t, 0x3f))
		y = g.b.NewValue(ir.OpOr, t, y, g.cint(t, 1))
		op := ir.OpSDiv
		if g.r.Intn(2) == 0 {
			op = ir.OpSRem
		}
		return g.b.NewValue(op, t, x, y)
	case k < 13:
		op := ir.OpNeg
		if g.r.Intn(2) == 0 {
			op = ir.OpNot
		}
		return g.b.NewValue(op, t, g.expr(t, depth-1))
	case k < 16:
		c := g.cond(depth - 1)
		return g.b.NewValue(ir.OpSelect, t, c, g.expr(t, depth-1), g.expr(t, depth-1))
	case k < 18:
		st := g.intType()
		return g.conv(g.expr(st, depth-1), t)
	default:
		// float round trip
		fe := g.fexpr(ir.F64, depth-1)
		lo := g.b.NewValue(ir.OpConst, ir.F64)
		lo.AuxFloat = -1e6
		hi := g.b.NewValue(ir.OpConst, ir.F64)
		hi.AuxFloat = 1e6
		cl := g.b.NewValue(ir.OpFMin, ir.F64, g.b.NewValue(ir.OpFMax, ir.F64, fe, lo), hi)
		i := g.b.NewValue(ir.OpFPToSI, ir.I32, cl)
		return g.conv(i, t)
	}
}

func (g *gen) fexpr(t ir.Type, depth int) *ir.Value {
	if depth <= 0 || g.r.Intn(3) == 0 {
		if g.r.Intn(2) == 0 {
			return g.cnst(t)
		}
		op := ir.OpSIToFP
		if g.r.Intn(3) == 0 {
			op = ir.OpUIToFP
		}
		return g.b.NewValue(op, t, g.expr(g.intType(), 1))
	}
	switch g.r.Intn(7) {
	case 0, 1:
		ops := []ir.Op{ir.OpFAdd, ir.OpFSub, ir.OpFMul, ir.OpFMin, ir.OpFMax}
		return g.b.NewValue(ops[g.r.Intn(len(ops))], t, g.fexpr(t, depth-1), g.fexpr(t, depth-1))
	case 2:
		return g.b.NewValue(ir.OpFDiv, t, g.fexpr(t, depth-1), g.cnst(t))
	case 3:
		ops := []ir.Op{ir.OpFNeg, ir.OpFAbs, ir.OpFSqrt}
		return g.b.NewValue(ops[g.r.Intn(3)], t, g.fexpr(t, depth-1))
	case 4:
		if t == ir.F64 {
			return g.b.NewValue(ir.OpFPExt, t, g.fexpr(ir.F32, depth-1))
		}
		return g.b.NewValue(ir.OpFPTrunc, t, g.fexpr(ir.F64, depth-1))
	default:
		c := g.cond(depth - 1)
		return g.b.NewValue(ir.OpSelect, t, c, g.fexpr(t, depth-1), g.fexpr(t, depth-1))
	}
}

func (g *gen) cond(depth int) *ir.Value {
	if g.r.Intn(6) == 0 {
		a, b := g.fexpr(ir.F64, depth), g.fexpr(ir.F64, depth)
		v := g.b.NewValue(ir.OpFCmp, ir.I1, a, b)
		v.AuxInt = int64(ir.PredFEQ) + int64(g.r.Intn(8))
		return v
	}
	t := g.intType()
	v := g.b.NewValue(ir.OpICmp, ir.I1, g.expr(t, depth), g.expr(t, depth))
	v.AuxInt = int64(g.r.Intn(10))
	if g.r.Intn(5) == 0 {
		v = g.b.NewValue(ir.OpNot, ir.I1, v)
	}
	return v
}

func (g *gen) newBlock() *ir.Block { return g.f.NewBlock(ir.BlockPlain) }

func (g *gen) jump(to *ir.Block) {
	g.b.Kind = ir.BlockPlain
	g.b.AddEdge(to)
	g.b = to
}

func (g *gen) stmt() {
	g.budget--
	if g.r.Intn(6) == 0 {
		g.stmt2()
		return
	}
	switch k := g.r.Intn(22); {
	case k < 6:
		vr := g.vars[g.r.Intn(len(g.vars))]
		g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.expr(vr.t, 3))
	case k < 8 && len(g.structs) > 0:
		s := g.structs[g.r.Intn(len(g.structs))]
		fl := s.fields[g.r.Intn(len(s.fields))]
		p := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, s.p, g.cint(ir.I64, fl.off))
		if g.r.Intn(2) == 0 {
			var x *ir.Value
			if fl.t.IsFloat() {
				x = g.fexpr(fl.t, 2)
			} else {
				x = g.expr(fl.t, 2)
			}
			g.b.NewValue(ir.OpStore, ir.Void, p, x)
		} else {
			ld := g.b.NewValue(ir.OpLoad, fl.t, p)
			vr := g.vars[g.r.Intn(len(g.vars))]
			var x *ir.Value
			if fl.t.IsFloat() {
				lo := g.b.NewValue(ir.OpConst, fl.t)
				lo.AuxFloat = -1e6
				hi := g.b.NewValue(ir.OpConst, fl.t)
				hi.AuxFloat = 1e6
				cl := g.b.NewValue(ir.OpFMin, fl.t, g.b.NewValue(ir.OpFMax, fl.t, ld, lo), hi)
				x = g.conv(g.b.NewValue(ir.OpFPToSI, ir.I32, cl), vr.t)
			} else {
				x = g.conv(ld, vr.t)
			}
			g.b.NewValue(ir.OpStore, ir.Void, vr.p, x)
		}
	case k < 9 && len(g.structs) > 1:
		a := g.structs[g.r.Intn(len(g.structs))]
		b := g.structs[g.r.Intn(len(g.structs))]
		if a.p != b.p && a.size == b.size {
			g.b.NewValue(ir.OpMemcpy, ir.Void, a.p, b.p, g.cint(ir.I64, a.size))
		}
	case k < 11:
		// array access with masked index
		idx := g.b.NewValue(ir.OpAnd, ir.I64, g.expr(ir.I64, 2), g.cint(ir.I64, 7))
		off := g.b.NewValue(ir.OpMul, ir.I64, idx, g.cint(ir.I64, 8))
		p := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, g.arr, off)
		if g.r.Intn(2) == 0 {
			g.b.NewValue(ir.OpStore, ir.Void, p, g.expr(ir.I64, 2))
		} else {
			vr := g.vars[g.r.Intn(len(g.vars))]
			g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.conv(g.b.NewValue(ir.OpLoad, ir.I64, p), vr.t))
		}
	case k < 12:
		// global array access
		ga := g.b.NewValue(ir.OpGlobalAddr, ir.Ptr)
		ga.Sym = "garr"
		idx := g.b.NewValue(ir.OpAnd, ir.I64, g.expr(ir.I64, 2), g.cint(ir.I64, 7))
		p := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, ga, g.b.NewValue(ir.OpShl, ir.I64, idx, g.cint(ir.I64, 3)))
		if g.r.Intn(2) == 0 {
			g.b.NewValue(ir.OpStore, ir.Void, p, g.expr(ir.I64, 2))
		} else {
			vr := g.vars[g.r.Intn(len(g.vars))]
			g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.conv(g.b.NewValue(ir.OpLoad, ir.I64, p), vr.t))
		}
	case k < 13:
		// read-only global
		ga := g.b.NewValue(ir.OpGlobalAddr, ir.Ptr)
		ga.Sym = "gro"
		off := int64(g.r.Intn(4) * 8)
		p := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, ga, g.cint(ir.I64, off))
		vr := g.vars[g.r.Intn(len(g.vars))]
		g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.conv(g.b.NewValue(ir.OpLoad, ir.I64, p), vr.t))
	case k < 15 && g.ifDepth < 3:
		c := g.cond(2)
		then, els, merge := g.newBlock(), g.newBlock(), g.newBlock()
		g.b.Kind = ir.BlockIf
		g.b.SetControl(c)
		g.b.AddEdge(then)
		g.b.AddEdge(els)
		g.ifDepth++
		g.b = then
		for n := g.r.Intn(3) + 1; n > 0 && g.budget > 0; n-- {
			g.stmt()
		}
		g.jump(merge)
		g.b = els
		if g.r.Intn(3) > 0 {
			for n := g.r.Intn(3); n > 0 && g.budget > 0; n-- {
				g.stmt()
			}
		}
		g.jump(merge)
		g.ifDepth--
	case k < 17 && g.loopDepth < 2:
		g.loop()
	case k < 19 && len(g.callees) > 0:
		callee := g.callees[g.r.Intn(len(g.callees))]
		var args []*ir.Value
		for _, pt := range callee.Params {
			args = append(args, g.expr(pt, 2))
		}
		var cv *ir.Value
		if g.r.Intn(4) == 0 {
			fa := g.b.NewValue(ir.OpFuncAddr, ir.Ptr)
			fa.Sym = callee.Name
			cv = g.b.NewValue(ir.OpCallInd, callee.Ret, append([]*ir.Value{fa}, args...)...)
		} else {
			cv = g.b.NewValue(ir.OpCall, callee.Ret, args...)
			cv.Sym = callee.Name
		}
		cv.Sig = &ir.Sig{Params: callee.Params, Ret: callee.Ret}
		vr := g.vars[g.r.Intn(len(g.vars))]
		g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.conv(cv, vr.t))
	case k < 20 && len(g.mutators) > 0 && len(g.structs) > 0:
		var s *gstruct
		for i := range g.structs {
			if g.structs[i].size == 16 {
				s = &g.structs[i]
			}
		}
		if s == nil {
			break
		}
		mu := g.mutators[g.r.Intn(len(g.mutators))]
		cv := g.b.NewValue(ir.OpCall, ir.Void, s.p)
		cv.Sym = mu.Name
		cv.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.Void}
	case k < 21 && g.accessor != nil:
		// list-like access through the bounds-checked accessor
		lp := g.listPtr()
		mask := int64(7)
		if g.r.Intn(8) == 0 {
			mask = 15 // may fail the bounds check: both versions must panic
		}
		idx := g.b.NewValue(ir.OpAnd, ir.I64, g.expr(ir.I64, 2), g.cint(ir.I64, mask))
		cv := g.b.NewValue(ir.OpCall, ir.Ptr, lp, idx)
		cv.Sym = g.accessor.Name
		cv.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr, ir.I64}, Ret: ir.Ptr}
		vr := g.vars[g.r.Intn(len(g.vars))]
		g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.conv(g.b.NewValue(ir.OpLoad, ir.I64, cv), vr.t))
	default:
		// print a variable
		vr := g.vars[g.r.Intn(len(g.vars))]
		fmtp := g.b.NewValue(ir.OpGlobalAddr, ir.Ptr)
		fmtp.Sym = "fmt"
		x := g.conv(g.b.NewValue(ir.OpLoad, vr.t, vr.p), ir.I64)
		cv := g.b.NewValue(ir.OpCall, ir.I32, fmtp, x)
		cv.Sym = "printf"
		cv.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true, Variadic: true}
	}
}

// listTag marks the list header's alloca (it survives cloning).
var listTag = ir.Pos{File: ir.FileIndex("list")}

// listPtr returns the address of the function's list header {data ptr, len i64}.
func (g *gen) listPtr() *ir.Value {
	for _, v := range g.f.Entry().Values {
		if v.Op == ir.OpAlloca && v.Pos == listTag {
			return v
		}
	}
	panic("no list")
}

func (g *gen) loop() {
	g.loopDepth++
	// counter
	ctr := g.f.NewValue(ir.OpAlloca, ir.Ptr)
	ctr.AuxInt, ctr.Aux2 = 8, 8
	g.f.Entry().InsertAt(len(g.f.ParamValues), ctr)
	g.b.NewValue(ir.OpStore, ir.Void, ctr, g.cint(ir.I64, 0))
	var bound *ir.Value
	if g.r.Intn(2) == 0 {
		bound = g.cint(ir.I64, int64(g.r.Intn(6)))
	} else {
		bound = g.b.NewValue(ir.OpAnd, ir.I64, g.expr(ir.I64, 2), g.cint(ir.I64, 7))
	}
	// keep the bound in a variable so it is loop invariant
	bv := g.f.NewValue(ir.OpAlloca, ir.Ptr)
	bv.AuxInt, bv.Aux2 = 8, 8
	g.f.Entry().InsertAt(len(g.f.ParamValues), bv)
	g.b.NewValue(ir.OpStore, ir.Void, bv, bound)
	hdr, body, exit := g.newBlock(), g.newBlock(), g.newBlock()
	g.jump(hdr)
	i := hdr.NewValue(ir.OpLoad, ir.I64, ctr)
	n := hdr.NewValue(ir.OpLoad, ir.I64, bv)
	c := hdr.NewValue(ir.OpICmp, ir.I1, i, n)
	c.AuxInt = int64(ir.PredSLT)
	hdr.Kind = ir.BlockIf
	hdr.SetControl(c)
	hdr.AddEdge(body)
	hdr.AddEdge(exit)
	g.b = body
	// expose the counter as a variable sometimes
	g.vars = append(g.vars, gvar{ctr, ir.I64})
	for k := g.r.Intn(3) + 1; k > 0 && g.budget > 0; k-- {
		g.stmt()
	}
	g.vars = g.vars[:len(g.vars)-1]
	// i++ (reload: the body may have written the counter variable; clamp so
	// the loop still terminates)
	i2 := g.b.NewValue(ir.OpLoad, ir.I64, ctr)
	i3 := g.b.NewValue(ir.OpAnd, ir.I64, i2, g.cint(ir.I64, 7))
	gt := g.b.NewValue(ir.OpICmp, ir.I1, i3, i)
	gt.AuxInt = int64(ir.PredSGT)
	i4 := g.b.NewValue(ir.OpAdd, ir.I64, g.b.NewValue(ir.OpSelect, ir.I64, gt, i3, i), g.cint(ir.I64, 1))
	g.b.NewValue(ir.OpStore, ir.Void, ctr, i4)
	g.jump(hdr)
	g.b = exit
	g.loopDepth--
}

func (g *gen) function(name string, params []ir.Type, ret ir.Type, nstmts int) *ir.Func {
	f := g.m.NewFunc(name, params, ret)
	g.f = f
	g.b = f.Entry()
	g.vars = nil
	g.structs = nil
	g.budget = nstmts
	g.loopDepth, g.ifDepth = 0, 0
	nv := g.r.Intn(4) + 2
	for i := 0; i < nv; i++ {
		t := g.intType()
		a := g.b.NewValue(ir.OpAlloca, ir.Ptr)
		a.AuxInt, a.Aux2 = t.Size(), t.Size()
		g.vars = append(g.vars, gvar{a, t})
	}
	// structs {i64 @0, i32 @8, i8 @12} (16 bytes) and {f64 @0, i16 @8, i64 @16} (24)
	for i := g.r.Intn(3); i > 0; i-- {
		a := g.b.NewValue(ir.OpAlloca, ir.Ptr)
		var s gstruct
		if g.r.Intn(2) == 0 {
			s = gstruct{a, []gfield{{0, ir.I64}, {8, ir.I32}, {12, ir.I8}}, 16}
		} else {
			s = gstruct{a, []gfield{{0, ir.F64}, {8, ir.I16}, {16, ir.I64}}, 24}
		}
		a.AuxInt, a.Aux2 = s.size, 8
		g.structs = append(g.structs, s)
	}
	arr := g.b.NewValue(ir.OpAlloca, ir.Ptr)
	arr.AuxInt, arr.Aux2 = 64, 8
	g.arr = arr
	// list header {data ptr -> arr, len 8}
	lst := g.b.NewValue(ir.OpAlloca, ir.Ptr)
	lst.AuxInt, lst.Aux2 = 16, 8
	lst.Pos = listTag
	if g.typeSafe {
		g.farr = g.b.NewValue(ir.OpAlloca, ir.Ptr)
		g.farr.AuxInt, g.farr.Aux2 = 64, 8
		g.fhdr = g.b.NewValue(ir.OpAlloca, ir.Ptr)
		g.fhdr.AuxInt, g.fhdr.Aux2 = 16, 8
		g.b.NewValue(ir.OpMemset, ir.Void, g.farr, g.cint(ir.I8, 0), g.cint(ir.I64, 64))
		g.b.NewValue(ir.OpStore, ir.Void, g.fhdr, g.farr)
		g.b.NewValue(ir.OpStore, ir.Void, g.b.NewValue(ir.OpPtrAdd, ir.Ptr, g.fhdr, g.cint(ir.I64, 8)), g.cint(ir.I64, int64(g.r.Intn(9))))
	}
	// initialisation
	all := g.vars
	for i, vr := range all {
		g.vars = all[:i]
		g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.expr(vr.t, 2))
	}
	g.vars = all
	for _, s := range g.structs {
		g.b.NewValue(ir.OpMemset, ir.Void, s.p, g.cint(ir.I8, 0), g.cint(ir.I64, s.size))
	}
	g.b.NewValue(ir.OpMemset, ir.Void, arr, g.cint(ir.I8, int64(g.r.Intn(3))), g.cint(ir.I64, 64))
	g.b.NewValue(ir.OpStore, ir.Void, lst, arr)
	g.b.NewValue(ir.OpStore, ir.Void, g.b.NewValue(ir.OpPtrAdd, ir.Ptr, lst, g.cint(ir.I64, 8)), g.cint(ir.I64, 8))
	for g.budget > 0 {
		g.stmt()
	}
	// result: combine variables and struct fields
	var acc *ir.Value = g.cint(ret, 0)
	for _, vr := range g.vars {
		x := g.conv(g.b.NewValue(ir.OpLoad, vr.t, vr.p), ret)
		acc = g.b.NewValue(ir.OpXor, ret, g.b.NewValue(ir.OpMul, ret, acc, g.cint(ret, 31)), x)
	}
	for _, s := range g.structs {
		for _, fl := range s.fields {
			if fl.t.IsFloat() {
				continue
			}
			p := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, s.p, g.cint(ir.I64, fl.off))
			x := g.conv(g.b.NewValue(ir.OpLoad, fl.t, p), ret)
			acc = g.b.NewValue(ir.OpAdd, ret, acc, x)
		}
	}
	if g.typeSafe {
		for off := int64(0); off < 64; off += 8 {
			x := g.clampToInt(g.b.NewValue(ir.OpLoad, ir.F64, g.b.NewValue(ir.OpPtrAdd, ir.Ptr, g.farr, g.cint(ir.I64, off))))
			acc = g.b.NewValue(ir.OpXor, ret, g.b.NewValue(ir.OpMul, ret, acc, g.cint(ret, 3)), g.conv(x, ret))
		}
	}
	idx := g.cint(ir.I64, int64(g.r.Intn(8)*8))
	acc = g.b.NewValue(ir.OpAdd, ret, acc, g.conv(g.b.NewValue(ir.OpLoad, ir.I64, g.b.NewValue(ir.OpPtrAdd, ir.Ptr, arr, idx)), ret))
	g.b.Kind = ir.BlockRet
	g.b.SetControl(acc)
	return f
}

// clampToInt converts an f64 to i32 without undefined behaviour.
func (g *gen) clampToInt(x *ir.Value) *ir.Value {
	lo := g.b.NewValue(ir.OpConst, ir.F64)
	lo.AuxFloat = -1e6
	hi := g.b.NewValue(ir.OpConst, ir.F64)
	hi.AuxFloat = 1e6
	cl := g.b.NewValue(ir.OpFMin, ir.F64, g.b.NewValue(ir.OpFMax, ir.F64, x, lo), hi)
	return g.b.NewValue(ir.OpFPToSI, ir.I32, cl)
}

// genModule builds a random module whose entry point is @main(i64, i32) i64.
func genModule(seed int64) *ir.Module { return genModuleOpts(seed, false) }

// genModuleOpts optionally generates type-safe programs (see gen.typeSafe).
func genModuleOpts(seed int64, typeSafe bool) *ir.Module {
	r := rand.New(rand.NewSource(seed))
	m := &ir.Module{Entry: "main"}
	g := &gen{r: r, m: m, typeSafe: typeSafe}
	if typeSafe {
		// fscale(hdr, k): for i < hdr.len { hdr.data[i] = hdr.data[i]*k + i }
		f := m.NewFunc("fscale", []ir.Type{ir.Ptr, ir.F64}, ir.Void)
		e := f.Entry()
		hdr, k := f.ParamValues[0], f.ParamValues[1]
		h, body, exit := f.NewBlock(ir.BlockIf), f.NewBlock(ir.BlockPlain), f.NewBlock(ir.BlockRet)
		e.AddEdge(h)
		i := h.NewValue(ir.OpPhi, ir.I64)
		n := h.NewValue(ir.OpLoad, ir.I64, h.NewValue(ir.OpPtrAdd, ir.Ptr, hdr, f.ConstInt(ir.I64, 8)))
		c := h.NewValue(ir.OpICmp, ir.I1, i, n)
		c.AuxInt = int64(ir.PredSLT)
		h.SetControl(c)
		h.AddEdge(body)
		h.AddEdge(exit)
		data := body.NewValue(ir.OpLoad, ir.Ptr, hdr)
		p := body.NewValue(ir.OpPtrAdd, ir.Ptr, data, body.NewValue(ir.OpShl, ir.I64, i, f.ConstInt(ir.I64, 3)))
		x := body.NewValue(ir.OpLoad, ir.F64, p)
		y := body.NewValue(ir.OpFAdd, ir.F64, body.NewValue(ir.OpFMul, ir.F64, x, k), body.NewValue(ir.OpSIToFP, ir.F64, i))
		body.NewValue(ir.OpStore, ir.Void, p, y)
		i2 := body.NewValue(ir.OpAdd, ir.I64, i, f.ConstInt(ir.I64, 1))
		body.AddEdge(h)
		i.AddArg(f.ConstInt(ir.I64, 0))
		i.AddArg(i2)
		g.fscale = f
	}
	data := make([]byte, 64)
	r.Read(data)
	m.Globals = append(m.Globals, &ir.Global{Name: "garr", Size: 64, Align: 8, Data: data})
	ro := make([]byte, 32)
	r.Read(ro)
	m.Globals = append(m.Globals, &ir.Global{Name: "gro", Size: 32, Align: 8, Data: ro, ReadOnly: true})
	m.Globals = append(m.Globals, &ir.Global{Name: "fmt", Size: 6, Align: 1, Data: []byte("%lld\n\x00"), ReadOnly: true})
	m.Import("printf", &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true, Variadic: true}, "")
	pan := m.Import("bi_panic_index", &ir.Sig{Params: []ir.Type{ir.I64, ir.I64}, Ret: ir.Void}, "")
	pan.NoReturn = true

	// accessor: slot(ptr list, i64 i) ptr  -- bounds checked
	{
		f := m.NewFunc("List_i64__slot", []ir.Type{ir.Ptr, ir.I64}, ir.Ptr)
		f.InlineHint = true
		e := f.Entry()
		self, i := f.ParamValues[0], f.ParamValues[1]
		lenp := e.NewValue(ir.OpPtrAdd, ir.Ptr, self, e.Func.ConstInt(ir.I64, 8))
		n := e.NewValue(ir.OpLoad, ir.I64, lenp)
		c := e.NewValue(ir.OpICmp, ir.I1, i, n)
		c.AuxInt = int64(ir.PredUGE)
		bad, ok := f.NewBlock(ir.BlockUnreachable), f.NewBlock(ir.BlockRet)
		e.Kind = ir.BlockIf
		e.SetControl(c)
		e.AddEdge(bad)
		e.AddEdge(ok)
		pc := bad.NewValue(ir.OpCall, ir.Void, i, n)
		pc.Sym = "bi_panic_index"
		pc.Sig = &ir.Sig{Params: []ir.Type{ir.I64, ir.I64}, Ret: ir.Void}
		data := ok.NewValue(ir.OpLoad, ir.Ptr, self)
		off := ok.NewValue(ir.OpMul, ir.I64, i, f.ConstInt(ir.I64, 8))
		p := ok.NewValue(ir.OpPtrAdd, ir.Ptr, data, off)
		ok.SetControl(p)
		g.accessor = f
	}
	// sret constructor of the 16-byte struct {i64 @0, i32 @8, i8 @12}
	{
		f := m.NewFunc("mk16", []ir.Type{ir.Ptr, ir.I64}, ir.Void)
		e := f.Entry()
		out, x := f.ParamValues[0], f.ParamValues[1]
		e.NewValue(ir.OpStore, ir.Void, out, e.NewValue(ir.OpMul, ir.I64, x, f.ConstInt(ir.I64, 3)))
		e.NewValue(ir.OpStore, ir.Void, e.NewValue(ir.OpPtrAdd, ir.Ptr, out, f.ConstInt(ir.I64, 8)), e.NewValue(ir.OpTrunc, ir.I32, x))
		e.NewValue(ir.OpStore, ir.Void, e.NewValue(ir.OpPtrAdd, ir.Ptr, out, f.ConstInt(ir.I64, 12)), f.ConstInt(ir.I8, 5))
		e.Kind = ir.BlockRet
		f.NoInline = true // keep the call so the sret copy pattern survives
		g.mk = f
	}
	// doubly recursive: fibr(n) = n < 2 ? n : fibr(n-1) + fibr(n-2), n <= 7
	{
		f := m.NewFunc("fibr", []ir.Type{ir.I64}, ir.I64)
		e := f.Entry()
		n := f.ParamValues[0]
		c := e.NewValue(ir.OpICmp, ir.I1, n, f.ConstInt(ir.I64, 2))
		c.AuxInt = int64(ir.PredSLT)
		base, rec := f.NewBlock(ir.BlockRet), f.NewBlock(ir.BlockRet)
		e.Kind = ir.BlockIf
		e.SetControl(c)
		e.AddEdge(base)
		e.AddEdge(rec)
		base.SetControl(n)
		sig := &ir.Sig{Params: []ir.Type{ir.I64}, Ret: ir.I64}
		c1 := rec.NewValue(ir.OpCall, ir.I64, rec.NewValue(ir.OpAdd, ir.I64, n, f.ConstInt(ir.I64, -1)))
		c1.Sym, c1.Sig = "fibr", sig
		c2 := rec.NewValue(ir.OpCall, ir.I64, rec.NewValue(ir.OpAdd, ir.I64, n, f.ConstInt(ir.I64, -2)))
		c2.Sym, c2.Sig = "fibr", sig
		rec.SetControl(rec.NewValue(ir.OpAdd, ir.I64, c1, c2))
		w := m.NewFunc("fibw", []ir.Type{ir.I64}, ir.I64)
		we := w.Entry()
		wc := we.NewValue(ir.OpCall, ir.I64, we.NewValue(ir.OpAnd, ir.I64, w.ParamValues[0], w.ConstInt(ir.I64, 7)))
		wc.Sym, wc.Sig = "fibr", sig
		we.Kind = ir.BlockRet
		we.SetControl(wc)
		g.callees = append(g.callees, w)
	}
	// mutators on the 16-byte struct
	for i := 0; i < 2; i++ {
		f := m.NewFunc(fmt.Sprintf("mut%d", i), []ir.Type{ir.Ptr}, ir.Void)
		e := f.Entry()
		g.f, g.b = f, e
		self := f.ParamValues[0]
		p8 := e.NewValue(ir.OpPtrAdd, ir.Ptr, self, f.ConstInt(ir.I64, 8))
		x := e.NewValue(ir.OpLoad, ir.I64, self)
		y := e.NewValue(ir.OpLoad, ir.I32, p8)
		x2 := e.NewValue(ir.OpAdd, ir.I64, x, g.conv(y, ir.I64))
		e.NewValue(ir.OpStore, ir.Void, self, x2)
		e.NewValue(ir.OpStore, ir.Void, p8, e.NewValue(ir.OpAdd, ir.I32, y, f.ConstInt(ir.I32, int64(i+1))))
		e.Kind = ir.BlockRet
		g.mutators = append(g.mutators, f)
	}
	// bounded recursion: rec(n, acc) = n <= 0 ? acc : rec(n-1, acc*3+n)
	{
		f := m.NewFunc("rec", []ir.Type{ir.I64, ir.I64}, ir.I64)
		e := f.Entry()
		n, acc := f.ParamValues[0], f.ParamValues[1]
		c := e.NewValue(ir.OpICmp, ir.I1, n, f.ConstInt(ir.I64, 0))
		c.AuxInt = int64(ir.PredSLE)
		done, more := f.NewBlock(ir.BlockRet), f.NewBlock(ir.BlockRet)
		e.Kind = ir.BlockIf
		e.SetControl(c)
		e.AddEdge(done)
		e.AddEdge(more)
		done.SetControl(acc)
		n1 := more.NewValue(ir.OpAdd, ir.I64, n, f.ConstInt(ir.I64, -1))
		a1 := more.NewValue(ir.OpAdd, ir.I64, more.NewValue(ir.OpMul, ir.I64, acc, f.ConstInt(ir.I64, 3)), n)
		cv := more.NewValue(ir.OpCall, ir.I64, n1, a1)
		cv.Sym = "rec"
		cv.Sig = &ir.Sig{Params: []ir.Type{ir.I64, ir.I64}, Ret: ir.I64}
		more.SetControl(cv)
		g.recur = f
	}
	// accumulator recursion: racc(n, k) = n <= 0 ? k : (n ^ k) OP racc(n-1, k*3)
	{
		ops := []ir.Op{ir.OpAdd, ir.OpMul, ir.OpXor, ir.OpOr, ir.OpAnd}
		op := ops[r.Intn(len(ops))]
		f := m.NewFunc("racc", []ir.Type{ir.I64, ir.I64}, ir.I64)
		e := f.Entry()
		n, k := f.ParamValues[0], f.ParamValues[1]
		c := e.NewValue(ir.OpICmp, ir.I1, n, f.ConstInt(ir.I64, 0))
		c.AuxInt = int64(ir.PredSLE)
		done, more := f.NewBlock(ir.BlockRet), f.NewBlock(ir.BlockPlain)
		join := f.NewBlock(ir.BlockRet)
		e.Kind = ir.BlockIf
		e.SetControl(c)
		e.AddEdge(done)
		e.AddEdge(more)
		done.SetControl(k)
		x := more.NewValue(ir.OpXor, ir.I64, n, k)
		n1 := more.NewValue(ir.OpAdd, ir.I64, n, f.ConstInt(ir.I64, -1))
		k1 := more.NewValue(ir.OpMul, ir.I64, k, f.ConstInt(ir.I64, 3))
		cv := more.NewValue(ir.OpCall, ir.I64, n1, k1)
		cv.Sym = "racc"
		cv.Sig = &ir.Sig{Params: []ir.Type{ir.I64, ir.I64}, Ret: ir.I64}
		var res *ir.Value
		if r.Intn(2) == 0 {
			res = more.NewValue(op, ir.I64, x, cv)
		} else {
			res = more.NewValue(op, ir.I64, cv, x)
		}
		more.AddEdge(join)
		ph := join.NewValue(ir.OpPhi, ir.I64, res)
		join.SetControl(ph)
		w := m.NewFunc("raccw", []ir.Type{ir.I64}, ir.I64)
		we := w.Entry()
		wn := we.NewValue(ir.OpAnd, ir.I64, w.ParamValues[0], w.ConstInt(ir.I64, 15))
		wc := we.NewValue(ir.OpCall, ir.I64, wn, w.ParamValues[0])
		wc.Sym = "racc"
		wc.Sig = &ir.Sig{Params: []ir.Type{ir.I64, ir.I64}, Ret: ir.I64}
		we.Kind = ir.BlockRet
		we.SetControl(wc)
		g.callees = append(g.callees, w)
	}
	recWrap := m.NewFunc("recw", []ir.Type{ir.I64}, ir.I64)
	{
		e := recWrap.Entry()
		n := e.NewValue(ir.OpAnd, ir.I64, recWrap.ParamValues[0], recWrap.ConstInt(ir.I64, 15))
		cv := e.NewValue(ir.OpCall, ir.I64, n, recWrap.ParamValues[0])
		cv.Sym = "rec"
		cv.Sig = &ir.Sig{Params: []ir.Type{ir.I64, ir.I64}, Ret: ir.I64}
		e.Kind = ir.BlockRet
		e.SetControl(cv)
	}
	g.callees = append(g.callees, recWrap)
	// a pure helper (removable, CSE-able, hoistable) and an I/O-only one
	{
		f := m.NewFunc("pure_mix", []ir.Type{ir.I64, ir.I64}, ir.I64)
		e := f.Entry()
		a, b := f.ParamValues[0], f.ParamValues[1]
		x := e.NewValue(ir.OpXor, ir.I64, e.NewValue(ir.OpMul, ir.I64, a, f.ConstInt(ir.I64, -0x61c8864680b583eb)), b)
		ga := e.NewValue(ir.OpGlobalAddr, ir.Ptr)
		ga.Sym = "gro"
		ro := e.NewValue(ir.OpLoad, ir.I64, ga)
		e.Kind = ir.BlockRet
		e.SetControl(e.NewValue(ir.OpAdd, ir.I64, x, ro))
		g.callees = append(g.callees, f)
		h := m.NewFunc("say", []ir.Type{ir.I64}, ir.I64)
		e = h.Entry()
		fp := e.NewValue(ir.OpGlobalAddr, ir.Ptr)
		fp.Sym = "fmt"
		pc := e.NewValue(ir.OpCall, ir.I32, fp, h.ParamValues[0])
		pc.Sym = "printf"
		pc.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr}, Ret: ir.I32, CABI: true, Variadic: true}
		e.Kind = ir.BlockRet
		e.SetControl(h.ParamValues[0])
		g.callees = append(g.callees, h)
	}
	nf := r.Intn(3) + 1
	for i := 0; i < nf; i++ {
		var params []ir.Type
		for k := r.Intn(3); k >= 0; k-- {
			params = append(params, g.intType())
		}
		ret := g.intType()
		f := g.function(fmt.Sprintf("f%d", i), params, ret, r.Intn(6)+2)
		if r.Intn(3) == 0 {
			f.InlineHint = true
		}
		g.callees = append(g.callees, f)
	}
	g.function("main", []ir.Type{ir.I64, ir.I32}, ir.I64, r.Intn(10)+4)
	return m
}

// stmt2 generates the rarer statement kinds.
func (g *gen) stmt2() {
	switch g.r.Intn(6) {
	case 0:
		// switch on a small value
		x := g.b.NewValue(ir.OpAnd, ir.I32, g.expr(ir.I32, 2), g.cint(ir.I32, 7))
		n := g.r.Intn(3) + 1
		merge := g.newBlock()
		sw := g.b
		sw.Kind = ir.BlockSwitch
		sw.SetControl(x)
		used := map[int64]bool{}
		var targets []*ir.Block
		for i := 0; i < n; i++ {
			v := int64(g.r.Intn(8))
			if used[v] {
				continue
			}
			used[v] = true
			sw.SwitchVals = append(sw.SwitchVals, v)
			targets = append(targets, g.newBlock())
		}
		def := g.newBlock()
		for _, t := range targets {
			sw.AddEdge(t)
		}
		sw.AddEdge(def)
		for _, t := range append(targets, def) {
			g.b = t
			if g.budget > 0 && g.r.Intn(3) > 0 {
				g.stmt()
			}
			g.jump(merge)
		}
	case 1:
		if g.loopDepth >= 2 {
			return
		}
		// loop with an early exit: for i < n { if c break; ... }
		g.loopDepth++
		ctr := g.f.NewValue(ir.OpAlloca, ir.Ptr)
		ctr.AuxInt, ctr.Aux2 = 8, 8
		g.f.Entry().InsertAt(len(g.f.ParamValues), ctr)
		g.b.NewValue(ir.OpStore, ir.Void, ctr, g.cint(ir.I64, 0))
		hdr, body, cont, exit := g.newBlock(), g.newBlock(), g.newBlock(), g.newBlock()
		g.jump(hdr)
		i := hdr.NewValue(ir.OpLoad, ir.I64, ctr)
		c := hdr.NewValue(ir.OpICmp, ir.I1, i, hdr.Func.ConstInt(ir.I64, int64(g.r.Intn(9))))
		c.AuxInt = int64(ir.PredSLT)
		hdr.Kind = ir.BlockIf
		hdr.SetControl(c)
		hdr.AddEdge(body)
		hdr.AddEdge(exit)
		g.b = body
		bc := g.cond(2)
		body.Kind = ir.BlockIf
		body.SetControl(bc)
		body.AddEdge(exit)
		body.AddEdge(cont)
		g.b = cont
		if g.budget > 0 {
			g.stmt()
		}
		i2 := g.b.NewValue(ir.OpAdd, ir.I64, i, g.cint(ir.I64, 1))
		g.b.NewValue(ir.OpStore, ir.Void, ctr, i2)
		g.jump(hdr)
		g.b = exit
		g.loopDepth--
	case 2:
		if g.loopDepth > 0 && g.r.Intn(2) == 0 {
			// global += expr inside a loop (scalar promotion candidate;
			// garr also has masked-index accesses that may alias it)
			ga := g.b.NewValue(ir.OpGlobalAddr, ir.Ptr)
			ga.Sym = "garr"
			p := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, ga, g.cint(ir.I64, 48))
			x := g.b.NewValue(ir.OpLoad, ir.I64, p)
			g.b.NewValue(ir.OpStore, ir.Void, p, g.b.NewValue(ir.OpAdd, ir.I64, x, g.expr(ir.I64, 2)))
			return
		}
		// atomics on a variable-sized global slot
		ga := g.b.NewValue(ir.OpGlobalAddr, ir.Ptr)
		ga.Sym = "garr"
		p := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, ga, g.cint(ir.I64, 56))
		vr := g.vars[g.r.Intn(len(g.vars))]
		var r *ir.Value
		switch g.r.Intn(3) {
		case 0:
			r = g.b.NewValue(ir.OpAtomicAdd, ir.I64, p, g.expr(ir.I64, 1))
		case 1:
			r = g.b.NewValue(ir.OpAtomicXchg, ir.I64, p, g.expr(ir.I64, 1))
		default:
			old := g.b.NewValue(ir.OpAtomicLoad, ir.I64, p)
			ok := g.b.NewValue(ir.OpAtomicCAS, ir.I1, p, old, g.expr(ir.I64, 1))
			r = g.b.NewValue(ir.OpZExt, ir.I64, ok)
		}
		g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.conv(r, vr.t))
	case 3:
		if g.loopDepth >= 2 {
			return
		}
		// canonical bounds-checked loop: for i in 0..len { acc += list.slot(i) }
		g.loopDepth++
		lp := g.listPtr()
		lenp := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, lp, g.cint(ir.I64, 8))
		n := g.b.NewValue(ir.OpLoad, ir.I64, lenp)
		ctr := g.f.NewValue(ir.OpAlloca, ir.Ptr)
		ctr.AuxInt, ctr.Aux2 = 8, 8
		g.f.Entry().InsertAt(len(g.f.ParamValues), ctr)
		g.b.NewValue(ir.OpStore, ir.Void, ctr, g.cint(ir.I64, 0))
		hdr, body, exit := g.newBlock(), g.newBlock(), g.newBlock()
		g.jump(hdr)
		i := hdr.NewValue(ir.OpLoad, ir.I64, ctr)
		c := hdr.NewValue(ir.OpICmp, ir.I1, i, n)
		c.AuxInt = int64(ir.PredSLT)
		hdr.Kind = ir.BlockIf
		hdr.SetControl(c)
		hdr.AddEdge(body)
		hdr.AddEdge(exit)
		g.b = body
		cv := g.b.NewValue(ir.OpCall, ir.Ptr, lp, i)
		cv.Sym = g.accessor.Name
		cv.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr, ir.I64}, Ret: ir.Ptr}
		x := g.b.NewValue(ir.OpLoad, ir.I64, cv)
		vr := g.vars[g.r.Intn(len(g.vars))]
		old := g.conv(g.b.NewValue(ir.OpLoad, vr.t, vr.p), ir.I64)
		g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.conv(g.b.NewValue(ir.OpAdd, ir.I64, old, x), vr.t))
		if g.r.Intn(2) == 0 {
			// write back through the slot too
			cv2 := g.b.NewValue(ir.OpCall, ir.Ptr, lp, i)
			cv2.Sym = g.accessor.Name
			cv2.Sig = cv.Sig
			g.b.NewValue(ir.OpStore, ir.Void, cv2, g.b.NewValue(ir.OpAdd, ir.I64, x, i))
		}
		g.b.NewValue(ir.OpStore, ir.Void, ctr, g.b.NewValue(ir.OpAdd, ir.I64, i, g.cint(ir.I64, 1)))
		g.jump(hdr)
		g.b = exit
		g.loopDepth--
	case 4:
		if g.mk != nil && g.r.Intn(2) == 0 {
			// s = mk16(x) through a temporary (frontend sret shape)
			var s *gstruct
			for i := range g.structs {
				if g.structs[i].size == 16 {
					s = &g.structs[i]
				}
			}
			if s == nil {
				return
			}
			tmp := g.f.NewValue(ir.OpAlloca, ir.Ptr)
			tmp.AuxInt, tmp.Aux2 = 16, 8
			g.f.Entry().InsertAt(len(g.f.ParamValues), tmp)
			cv := g.b.NewValue(ir.OpCall, ir.Void, tmp, g.expr(ir.I64, 2))
			cv.Sym = g.mk.Name
			cv.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr, ir.I64}, Ret: ir.Void}
			g.b.NewValue(ir.OpMemcpy, ir.Void, s.p, tmp, g.cint(ir.I64, 16))
			return
		}
		// change the list length (0..8): later loops see a runtime bound
		lp := g.listPtr()
		lenp := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, lp, g.cint(ir.I64, 8))
		x := g.b.NewValue(ir.OpURem, ir.I64, g.expr(ir.I64, 2), g.cint(ir.I64, 9))
		g.b.NewValue(ir.OpStore, ir.Void, lenp, x)
	default:
		if g.typeSafe {
			// f64 list kernel through the header pointer, or a typed read
			if g.r.Intn(2) == 0 {
				k := g.b.NewValue(ir.OpConst, ir.F64)
				k.AuxFloat = []float64{0.5, -1, 2, 1.25}[g.r.Intn(4)]
				cv := g.b.NewValue(ir.OpCall, ir.Void, g.fhdr, k)
				cv.Sym = g.fscale.Name
				cv.Sig = &ir.Sig{Params: []ir.Type{ir.Ptr, ir.F64}, Ret: ir.Void}
			} else {
				idx := g.b.NewValue(ir.OpAnd, ir.I64, g.expr(ir.I64, 2), g.cint(ir.I64, 7))
				p := g.b.NewValue(ir.OpPtrAdd, ir.Ptr, g.farr, g.b.NewValue(ir.OpShl, ir.I64, idx, g.cint(ir.I64, 3)))
				x := g.clampToInt(g.b.NewValue(ir.OpLoad, ir.F64, p))
				vr := g.vars[g.r.Intn(len(g.vars))]
				g.b.NewValue(ir.OpStore, ir.Void, vr.p, g.conv(x, vr.t))
			}
			return
		}
		// struct copy to/from the global array (memory that may alias)
		if len(g.structs) == 0 {
			return
		}
		s := g.structs[g.r.Intn(len(g.structs))]
		ga := g.b.NewValue(ir.OpGlobalAddr, ir.Ptr)
		ga.Sym = "garr"
		if g.r.Intn(2) == 0 {
			g.b.NewValue(ir.OpMemcpy, ir.Void, ga, s.p, g.cint(ir.I64, s.size))
		} else {
			g.b.NewValue(ir.OpMemcpy, ir.Void, s.p, ga, g.cint(ir.I64, s.size))
		}
	}
}
