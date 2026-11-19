package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// promotable reports whether alloca a is only loaded and stored as a whole
// scalar of one type, and returns that type.
func promotable(a *ir.Value, u *ir.UseInfo) (ir.Type, bool) {
	if len(u.ControlUsers(a)) > 0 {
		return ir.Void, false
	}
	t := ir.Void
	for _, w := range u.ValueUsers(a) {
		var wt ir.Type
		switch {
		case w.Op == ir.OpLoad:
			wt = w.Type
		case w.Op == ir.OpStore && w.Args[0] == a && w.Args[1] != a:
			wt = w.Args[1].Type
		default:
			return ir.Void, false
		}
		if t == ir.Void {
			t = wt
		} else if t != wt {
			return ir.Void, false
		}
	}
	if t == ir.Void {
		t = ir.I64 // never accessed
	}
	if t.Size() > a.AuxInt {
		return ir.Void, false
	}
	return t, true
}

// Mem2Reg promotes scalar allocas to SSA values (pruned by DCE).
func Mem2Reg(f *ir.Func) bool {
	RemoveUnreachable(f)
	u := f.Users()
	var allocs []*ir.Value
	var types []ir.Type
	idx := map[*ir.Value]int{}
	for _, v := range f.Entry().Values {
		if v.Op != ir.OpAlloca {
			continue
		}
		if t, ok := promotable(v, u); ok {
			idx[v] = len(allocs)
			allocs = append(allocs, v)
			types = append(types, t)
		}
	}
	if len(allocs) == 0 {
		return false
	}
	// debug information: the variable each promoted slot held, if any
	var dbgVar []int32
	if len(f.Vars) > 0 {
		dbgVar = make([]int32, len(allocs))
		for i := range dbgVar {
			dbgVar[i] = -1
		}
		for vi, dv := range f.Vars {
			if ai, ok := idx[dv.Slot]; ok && dv.Slot != nil {
				dbgVar[ai] = int32(vi)
				dv.Slot = nil
			}
		}
	}
	noteDbg := func(ai int, val *ir.Value) {
		if dbgVar != nil && dbgVar[ai] >= 0 {
			for val.Op == ir.OpCopy {
				val = val.Args[0]
			}
			f.DbgVals = append(f.DbgVals, ir.DbgVal{Var: dbgVar[ai], V: val})
		}
	}
	dom := f.Dominators()
	df := dom.Frontiers()

	// placeholder undefs per type, in the entry block
	undefs := map[ir.Type]*ir.Value{}
	undef := func(t ir.Type) *ir.Value {
		if v, ok := undefs[t]; ok {
			return v
		}
		v := f.NewValue(ir.OpUndef, t)
		e := f.Entry()
		e.InsertAt(e.NumPhis(), v)
		undefs[t] = v
		return v
	}

	// create the placeholders up front: inserting into the entry block
	// while renaming iterates over it would skip values
	for _, t := range types {
		undef(t)
	}

	// phi placement
	phiOf := map[*ir.Value]int{} // phi -> alloca index
	for ai, a := range allocs {
		var defs []*ir.Block
		seen := map[*ir.Block]bool{}
		for _, w := range u.ValueUsers(a) {
			if w.Op == ir.OpStore && !seen[w.Block] {
				seen[w.Block] = true
				defs = append(defs, w.Block)
			}
		}
		has := map[*ir.Block]bool{}
		work := defs
		for len(work) > 0 {
			b := work[len(work)-1]
			work = work[:len(work)-1]
			for _, y := range df[b.ID] {
				if has[y] {
					continue
				}
				has[y] = true
				phi := f.NewValue(ir.OpPhi, types[ai])
				un := undef(types[ai])
				for range y.Preds {
					phi.AddArg(un)
				}
				y.InsertAt(0, phi)
				phiOf[phi] = ai
				noteDbg(ai, phi)
				if !seen[y] {
					seen[y] = true
					work = append(work, y)
				}
			}
		}
	}

	// renaming
	cur := make([]*ir.Value, len(allocs))
	var rename func(b *ir.Block)
	rename = func(b *ir.Block) {
		saved := append([]*ir.Value(nil), cur...)
		for _, v := range b.Values {
			if v.Op == ir.OpPhi {
				if ai, ok := phiOf[v]; ok {
					cur[ai] = v
				}
				continue
			}
			switch v.Op {
			case ir.OpLoad:
				if ai, ok := idx[v.Args[0]]; ok {
					val := cur[ai]
					if val == nil {
						val = undef(types[ai])
					}
					v.BecomeCopy(val)
				}
			case ir.OpStore:
				if ai, ok := idx[v.Args[0]]; ok {
					cur[ai] = v.Args[1]
					noteDbg(ai, v.Args[1])
					killValue(v)
				}
			}
		}
		for i, s := range b.Succs {
			j := b.EdgePredIndex(i)
			for _, phi := range s.Values {
				if phi.Op != ir.OpPhi {
					break
				}
				if ai, ok := phiOf[phi]; ok {
					val := cur[ai]
					if val == nil {
						val = undef(types[ai])
					}
					phi.SetArg(j, val)
				}
			}
		}
		for _, c := range dom.Children(b) {
			rename(c)
		}
		copy(cur, saved)
	}
	rename(f.Entry())
	for _, a := range allocs {
		killValue(a)
	}
	compact(f)
	CopyElim(f)
	DCE(f)
	return true
}
