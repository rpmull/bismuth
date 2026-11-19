package ir

import "math"

// Mutation helpers used by the optimizer (additive; they keep Value.Uses
// consistent).

// Reset turns v into a fresh op with no args (adjusting use counts).
func (v *Value) Reset(op Op) {
	v.ResetArgs()
	v.Op = op
	v.AuxInt, v.AuxFloat, v.Aux2 = 0, 0, 0
	v.Sym = ""
	v.Sig = nil
}

// BecomeCopy turns v into "Copy w" (w must have v's type). Later copy
// elimination rewrites all uses of v to w.
func (v *Value) BecomeCopy(w *Value) {
	if v == w {
		panic("ir: BecomeCopy of itself")
	}
	w.Uses++ // keep w alive across the reset in case v already used it
	v.Reset(OpCopy)
	v.AddArg(w)
	w.Uses--
}

// BecomeConst turns v into an integer/pointer constant.
func (v *Value) BecomeConst(x int64) {
	v.Reset(OpConst)
	v.AuxInt = NormInt(v.Type, x)
}

// BecomeConstBits turns v into a constant with canonical bits x.
func (v *Value) BecomeConstBits(x uint64) {
	v.Reset(OpConst)
	SetConstBits(v, x)
}

// SetArgs replaces all args.
func (v *Value) SetArgs(args ...*Value) {
	for _, a := range args {
		a.Uses++
	}
	v.ResetArgs()
	v.Args = append(v.Args, args...)
}

// Index returns v's position in its block, or -1.
func (v *Value) Index() int {
	for i, x := range v.Block.Values {
		if x == v {
			return i
		}
	}
	return -1
}

// IsConstInt reports whether v is an integer constant equal to x (compared
// after normalisation to v's width).
func (v *Value) IsConstInt(x int64) bool {
	return v.Op == OpConst && v.Type.IsInt() && Mask(v.Type, uint64(v.AuxInt)) == Mask(v.Type, uint64(x))
}

// Bits returns the canonical bits of a constant.
func (v *Value) Bits() uint64 { return ConstBits(v) }

// NumPhis returns the number of leading phis of b.
func (b *Block) NumPhis() int {
	n := 0
	for _, v := range b.Values {
		if v.Op != OpPhi {
			break
		}
		n++
	}
	return n
}

// Phis returns the leading phis of b.
func (b *Block) Phis() []*Value { return b.Values[:b.NumPhis()] }

// PredIndex returns the index of p in b.Preds (first occurrence), or -1.
func (b *Block) PredIndex(p *Block) int {
	for i, x := range b.Preds {
		if x == p {
			return i
		}
	}
	return -1
}

// SuccIndex returns the index of s in b.Succs (first occurrence), or -1.
func (b *Block) SuccIndex(s *Block) int {
	for i, x := range b.Succs {
		if x == s {
			return i
		}
	}
	return -1
}

// RemovePred removes Preds[i] and the matching phi arguments. It does not
// touch the predecessor's Succs.
func (b *Block) RemovePred(i int) {
	for _, v := range b.Values {
		if v.Op != OpPhi {
			break
		}
		v.Args[i].Uses--
		v.Args = append(v.Args[:i], v.Args[i+1:]...)
	}
	b.Preds = append(b.Preds[:i], b.Preds[i+1:]...)
}

// RemoveSucc removes the edge b -> Succs[i] on both sides (phi args in the
// successor are dropped). For Switch blocks the matching SwitchVals entry is
// removed too (i must not be the default edge then).
func (b *Block) RemoveSucc(i int) {
	s := b.Succs[i]
	// find which occurrence of b in s.Preds corresponds to this edge
	occ := 0
	for j := 0; j < i; j++ {
		if b.Succs[j] == s {
			occ++
		}
	}
	for j, p := range s.Preds {
		if p == b {
			if occ == 0 {
				s.RemovePred(j)
				break
			}
			occ--
		}
	}
	b.Succs = append(b.Succs[:i], b.Succs[i+1:]...)
	if b.Kind == BlockSwitch && i < len(b.SwitchVals) {
		b.SwitchVals = append(b.SwitchVals[:i], b.SwitchVals[i+1:]...)
	}
}

// EdgePredIndex returns the index in b.Succs[i].Preds of the edge b->Succs[i].
func (b *Block) EdgePredIndex(i int) int {
	s := b.Succs[i]
	occ := 0
	for j := 0; j < i; j++ {
		if b.Succs[j] == s {
			occ++
		}
	}
	for j, p := range s.Preds {
		if p == b {
			if occ == 0 {
				return j
			}
			occ--
		}
	}
	return -1
}

// RedirectSucc redirects the edge b->Succs[i] to n, which gets b appended to
// its Preds (callers must append phi args to n's phis). The old successor
// loses the pred and its phi args.
func (b *Block) RedirectSucc(i int, n *Block) {
	old := b.Succs[i]
	j := b.EdgePredIndex(i)
	old.RemovePred(j)
	b.Succs[i] = n
	n.Preds = append(n.Preds, b)
}

// RemoveValue removes v from its block (it must be unused). Its args lose a use.
func (b *Block) RemoveValue(v *Value) {
	for i, x := range b.Values {
		if x == v {
			b.Values = append(b.Values[:i], b.Values[i+1:]...)
			v.ResetArgs()
			v.Block = nil
			return
		}
	}
}

// Reset changes the block kind and drops controls, switch values and the
// likely hint.
func (b *Block) Reset(kind BlockKind) {
	b.SetControl(nil)
	b.Kind = kind
	b.SwitchVals = nil
	b.Likely = 0
}

// RemoveBlock removes b from f.Blocks. b must have no preds; its succ edges
// are removed and its values release their args.
func (f *Func) RemoveBlock(b *Block) {
	for len(b.Succs) > 0 {
		b.RemoveSucc(len(b.Succs) - 1)
	}
	b.SetControl(nil)
	for _, v := range b.Values {
		v.ResetArgs()
		v.Block = nil
	}
	b.Values = nil
	for i, x := range f.Blocks {
		if x == b {
			f.Blocks = append(f.Blocks[:i], f.Blocks[i+1:]...)
			break
		}
	}
}

// ConstInt creates an integer/pointer constant at the start of the entry
// block (after any phis).
func (f *Func) ConstInt(t Type, x int64) *Value {
	v := f.NewValue(OpConst, t)
	v.AuxInt = NormInt(t, x)
	e := f.Entry()
	e.InsertAt(e.NumPhis(), v)
	return v
}

// ConstFloat creates a float constant in the entry block.
func (f *Func) ConstFloat(t Type, x float64) *Value {
	v := f.NewValue(OpConst, t)
	if t == F32 {
		x = float64(float32(x))
	}
	v.AuxFloat = x
	e := f.Entry()
	e.InsertAt(e.NumPhis(), v)
	return v
}

// ConstOfBits creates a constant with canonical bits x in the entry block.
func (f *Func) ConstOfBits(t Type, x uint64) *Value {
	v := f.NewValue(OpConst, t)
	SetConstBits(v, x)
	e := f.Entry()
	e.InsertAt(e.NumPhis(), v)
	return v
}

// InsertNew creates a value at position i of b.
func (b *Block) InsertNew(i int, op Op, t Type, args ...*Value) *Value {
	v := b.Func.NewValue(op, t, args...)
	b.InsertAt(i, v)
	return v
}

// CopyValueFields copies the non-arg fields of src into dst.
func CopyValueFields(dst, src *Value) {
	dst.Op, dst.Type = src.Op, src.Type
	dst.AuxInt, dst.AuxFloat, dst.Aux2 = src.AuxInt, src.AuxFloat, src.Aux2
	dst.Sym, dst.Sig, dst.Pos = src.Sym, src.Sig, src.Pos
}

// FloatEq compares constant floats bitwise (distinguishes -0 and NaNs).
func FloatEq(a, b float64) bool { return math.Float64bits(a) == math.Float64bits(b) }

// Clone deep-copies the module (functions, globals); value and block IDs are
// preserved.
func (m *Module) Clone() *Module {
	n := &Module{Libs: append([]string(nil), m.Libs...), Entry: m.Entry}
	for _, g := range m.Globals {
		g2 := *g
		if g.Data != nil {
			g2.Data = append([]byte{}, g.Data...)
		}
		g2.Relocs = append([]Reloc(nil), g.Relocs...)
		n.Globals = append(n.Globals, &g2)
	}
	for _, f := range m.Funcs {
		n.Funcs = append(n.Funcs, f.Clone())
	}
	return n
}

// Clone deep-copies a function preserving IDs.
func (f *Func) Clone() *Func {
	g := *f
	g.Blocks = nil
	g.ParamValues = nil
	bm := map[*Block]*Block{}
	vm := map[*Value]*Value{}
	for _, b := range f.Blocks {
		nb := &Block{ID: b.ID, Kind: b.Kind, Func: &g, Likely: b.Likely, Pos: b.Pos,
			SwitchVals: append([]int64(nil), b.SwitchVals...)}
		bm[b] = nb
		g.Blocks = append(g.Blocks, nb)
		for _, v := range b.Values {
			nv := &Value{ID: v.ID, Block: nb}
			CopyValueFields(nv, v)
			vm[v] = nv
			nb.Values = append(nb.Values, nv)
		}
	}
	for _, b := range f.Blocks {
		nb := bm[b]
		for _, v := range b.Values {
			nv := vm[v]
			for _, a := range v.Args {
				nv.Args = append(nv.Args, vm[a])
			}
		}
		for _, c := range b.Controls {
			nb.Controls = append(nb.Controls, vm[c])
		}
		for _, s := range b.Succs {
			nb.Succs = append(nb.Succs, bm[s])
		}
		for _, p := range b.Preds {
			nb.Preds = append(nb.Preds, bm[p])
		}
	}
	for _, p := range f.ParamValues {
		g.ParamValues = append(g.ParamValues, vm[p])
	}
	g.Inlines = append([]InlineSite(nil), f.Inlines...)
	g.Vars = nil
	for _, dv := range f.Vars {
		nv := *dv
		nv.Slot = vm[dv.Slot]
		g.Vars = append(g.Vars, &nv)
	}
	g.DbgVals = nil
	for _, d := range f.DbgVals {
		if nv := vm[d.V]; nv != nil {
			g.DbgVals = append(g.DbgVals, DbgVal{Var: d.Var, V: nv})
		}
	}
	g.ComputeUses()
	return &g
}
