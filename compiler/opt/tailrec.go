package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// TailRec turns self tail calls ("v = call @f(...); ret v") into a jump
// back to the start of the function, with the parameters becoming phis.
func TailRec(c *Ctx, f *ir.Func) bool {
	if f.Sig != nil && (f.Sig.Variadic || f.Sig.RetStruct || f.Sig.RetMem) {
		return false
	}
	var tails []*ir.Block
	for _, b := range f.Blocks {
		if b.Kind != ir.BlockRet || len(b.Values) == 0 {
			continue
		}
		cv := b.Values[len(b.Values)-1]
		if cv.Op != ir.OpCall || cv.Sym != f.Name || !sigCompatible(f, cv) {
			continue
		}
		if f.Ret != ir.Void && (len(b.Controls) != 1 || b.Controls[0] != cv) {
			continue
		}
		if cv.Uses != len32(b.Controls) {
			continue
		}
		tails = append(tails, b)
	}
	if len(tails) == 0 {
		return false
	}
	// allocas must not escape (the callee would see the caller's frame)
	ai := newAliasInfo(c, f)
	for a, esc := range ai.escaped {
		_ = a
		if esc {
			return false
		}
	}
	old := f.Entry()
	if old.NumPhis() > 0 {
		return false
	}
	// new entry with params and allocas
	ne := f.NewBlock(ir.BlockPlain)
	var keep []*ir.Value
	for _, v := range old.Values {
		if v.Op == ir.OpParam || v.Op == ir.OpAlloca {
			v.Block = ne
			ne.Values = append(ne.Values, v)
		} else {
			keep = append(keep, v)
		}
	}
	old.Values = keep
	// move ne to the front
	for i, b := range f.Blocks {
		if b == ne {
			copy(f.Blocks[1:i+1], f.Blocks[:i])
			f.Blocks[0] = ne
			break
		}
	}
	ne.AddEdge(old)
	// phis for params
	phis := make([]*ir.Value, len(f.ParamValues))
	for i, p := range f.ParamValues {
		if p == nil || p.Block == nil {
			continue
		}
		phi := f.NewValue(ir.OpPhi, p.Type)
		old.InsertAt(0, phi)
		f.ReplaceUses(p, phi)
		phi.AddArg(p)
		phis[i] = phi
	}
	for _, b := range tails {
		cv := b.Values[len(b.Values)-1]
		args := append([]*ir.Value(nil), cv.Args...)
		b.Reset(ir.BlockPlain)
		b.Values = b.Values[:len(b.Values)-1]
		cv.ResetArgs()
		cv.Block = nil
		b.AddEdge(old)
		for i, phi := range phis {
			if phi == nil {
				continue
			}
			phi.AddArg(args[i])
		}
	}
	// params without a ParamValue entry are unused; nothing to do
	simplifyPhis(f)
	return true
}

func len32(s []*ir.Value) int32 {
	n := int32(0)
	for range s {
		n++
	}
	return n
}
