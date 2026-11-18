package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// ssaUpdater rebuilds SSA form for one variable that has several
// definitions (block -> value available at the end of that block). Phis
// are inserted on demand (Braun et al.); trivial ones are cleaned up later
// by simplifyPhis.
type ssaUpdater struct {
	f     *ir.Func
	t     ir.Type
	defs  map[*ir.Block]*ir.Value
	memo  map[*ir.Block]*ir.Value
	depth int
	undef *ir.Value
}

func newSSAUpdater(f *ir.Func, t ir.Type) *ssaUpdater {
	return &ssaUpdater{f: f, t: t, defs: map[*ir.Block]*ir.Value{}, memo: map[*ir.Block]*ir.Value{}}
}

func (u *ssaUpdater) getUndef() *ir.Value {
	if u.undef == nil {
		u.undef = u.f.NewValue(ir.OpUndef, u.t)
		e := u.f.Entry()
		e.InsertAt(e.NumPhis(), u.undef)
	}
	return u.undef
}

func (u *ssaUpdater) atEnd(b *ir.Block) *ir.Value {
	if d, ok := u.defs[b]; ok {
		return d
	}
	return u.atStart(b)
}

func (u *ssaUpdater) atStart(b *ir.Block) *ir.Value {
	if v, ok := u.memo[b]; ok {
		return v
	}
	switch len(b.Preds) {
	case 0:
		return u.getUndef()
	case 1:
		// cycles in reachable code always pass a multi-pred block whose
		// phi is memoized; only an unreachable all-single-pred cycle
		// could recurse forever.
		if u.depth > 2*u.f.NumBlocks()+8 {
			return u.getUndef()
		}
		u.depth++
		v := u.atEnd(b.Preds[0])
		u.depth--
		u.memo[b] = v
		return v
	}
	phi := u.f.NewValue(ir.OpPhi, u.t)
	b.InsertAt(0, phi)
	u.memo[b] = phi
	for _, p := range b.Preds {
		phi.AddArg(u.atEnd(p))
	}
	return phi
}

// rewriteUses rewrites the uses of old that are outside the "keep" blocks
// to the reaching definition. Phi uses are resolved at the end of the
// corresponding predecessor unless that predecessor is in skipPhiPreds.
func (u *ssaUpdater) rewriteUses(old *ir.Value, keep func(*ir.Block) bool, skipPhiPred func(*ir.Block) bool) {
	type use struct {
		v *ir.Value
		i int
	}
	var uses []use
	var ctls []*ir.Block
	for _, b := range u.f.Blocks {
		for _, v := range b.Values {
			for i, a := range v.Args {
				if a != old {
					continue
				}
				if v.Op == ir.OpPhi {
					p := b.Preds[i]
					if skipPhiPred != nil && skipPhiPred(p) {
						continue
					}
					if keep(p) && u.defs[p] == old {
						continue
					}
				} else if keep(b) {
					continue
				}
				uses = append(uses, use{v, i})
			}
		}
		if !keep(b) {
			for _, c := range b.Controls {
				if c == old {
					ctls = append(ctls, b)
				}
			}
		}
	}
	for _, x := range uses {
		var r *ir.Value
		if x.v.Op == ir.OpPhi {
			r = u.atEnd(x.v.Block.Preds[x.i])
		} else {
			r = u.atStart(x.v.Block)
		}
		if r != old {
			x.v.SetArg(x.i, r)
		}
	}
	for _, b := range ctls {
		r := u.atStart(b)
		for i, c := range b.Controls {
			if c == old && r != old {
				c.Uses--
				b.Controls[i] = r
				r.Uses++
			}
		}
	}
}
