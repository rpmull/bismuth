package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// LikelyHints marks branches whose one side can only end in a noreturn
// call or Unreachable (panics, failed checks) as unlikely to take that
// side (Block.Likely).
func LikelyHints(c *Ctx, f *ir.Func) bool {
	cold := coldBlocks(c, f)
	changed := false
	for _, b := range f.Blocks {
		if b.Kind != ir.BlockIf {
			continue
		}
		c0, c1 := cold[b.Succs[0].ID], cold[b.Succs[1].ID]
		var want int8
		switch {
		case c0 && !c1:
			want = -1
		case c1 && !c0:
			want = 1
		default:
			continue
		}
		if b.Likely != want {
			b.Likely = want
			changed = true
		}
	}
	return changed
}

// coldBlocks returns, by block ID, whether every path from the block ends
// in a noreturn call / Unreachable without returning.
func coldBlocks(c *Ctx, f *ir.Func) []bool {
	cold := make([]bool, f.NumBlocks())
	for _, b := range f.Blocks {
		if b.Kind == ir.BlockUnreachable {
			cold[b.ID] = true
			continue
		}
		for _, v := range b.Values {
			if v.Op == ir.OpCall && c.IsNoReturn(v.Sym) {
				cold[b.ID] = true
			}
		}
	}
	for changed := true; changed; {
		changed = false
		for _, b := range f.Blocks {
			if cold[b.ID] || len(b.Succs) == 0 {
				continue
			}
			all := true
			for _, s := range b.Succs {
				if !cold[s.ID] {
					all = false
					break
				}
			}
			if all {
				cold[b.ID] = true
				changed = true
			}
		}
	}
	return cold
}

// PlaceConsts moves each constant next to its uses: right before the
// first user in each using block (duplicating per block), or at the end of
// the predecessor for phi uses. This keeps constant live ranges short for
// the backend.
func PlaceConsts(f *ir.Func) bool {
	CopyElim(f)
	type site struct {
		b     *ir.Block
		first *ir.Value // nil: end of block
	}
	changed := false
	var consts []*ir.Value
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op == ir.OpConst {
				consts = append(consts, v)
			}
		}
	}
	if len(consts) == 0 {
		return false
	}
	// collect use sites
	pos := map[*ir.Value]int{}
	for _, b := range f.Blocks {
		for i, v := range b.Values {
			pos[v] = i
		}
	}
	sites := map[*ir.Value]map[*ir.Block]*ir.Value{}
	endUse := map[*ir.Value]map[*ir.Block]bool{}
	addSite := func(k *ir.Value, b *ir.Block, u *ir.Value) {
		m := sites[k]
		if m == nil {
			m = map[*ir.Block]*ir.Value{}
			sites[k] = m
		}
		if old, ok := m[b]; !ok || old != nil && u != nil && pos[u] < pos[old] {
			m[b] = u
		}
	}
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			for j, a := range v.Args {
				if a.Op != ir.OpConst {
					continue
				}
				if v.Op == ir.OpPhi {
					p := b.Preds[j]
					if endUse[a] == nil {
						endUse[a] = map[*ir.Block]bool{}
					}
					endUse[a][p] = true
					continue
				}
				addSite(a, b, v)
			}
		}
		for _, c := range b.Controls {
			if c.Op == ir.OpConst {
				if endUse[c] == nil {
					endUse[c] = map[*ir.Block]bool{}
				}
				endUse[c][b] = true
			}
		}
	}
	type repl struct {
		user *ir.Value
		b    *ir.Block
	}
	for _, k := range consts {
		m := sites[k]
		ends := endUse[k]
		// blocks that have both a value use and an end use share one copy
		for b := range ends {
			if _, ok := m[b]; !ok {
				if m == nil {
					m = map[*ir.Block]*ir.Value{}
					sites[k] = m
				}
				m[b] = nil
			}
		}
		if len(m) == 0 {
			continue
		}
		// already well placed: single site in the const's own block, before its use
		if len(m) == 1 {
			if u, ok := m[k.Block]; ok && (u == nil || pos[k] < pos[u]) {
				continue
			}
		}
		copies := map[*ir.Block]*ir.Value{}
		for b, first := range m {
			nk := f.NewValue(ir.OpConst, k.Type)
			ir.CopyValueFields(nk, k)
			nk.Block = b
			if first == nil {
				b.Values = append(b.Values, nk)
			} else {
				i := first.Index()
				b.Values = append(b.Values, nil)
				copy(b.Values[i+1:], b.Values[i:])
				b.Values[i] = nk
			}
			copies[b] = nk
		}
		// rewrite uses
		for _, b := range f.Blocks {
			for _, v := range b.Values {
				for j, a := range v.Args {
					if a != k {
						continue
					}
					if v.Op == ir.OpPhi {
						v.SetArg(j, copies[b.Preds[j]])
					} else {
						v.SetArg(j, copies[b])
					}
				}
			}
			for i, c := range b.Controls {
				if c == k {
					k.Uses--
					b.Controls[i] = copies[b]
					copies[b].Uses++
				}
			}
		}
		changed = true
	}
	if changed {
		DCE(f)
	}
	return changed
}
