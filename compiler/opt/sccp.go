package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// SCCP is Wegman-Zadeck sparse conditional constant propagation. Values
// proven constant on all executable paths are replaced by constants and
// branches on such values are folded (simplifycfg removes dead blocks).

type latKind uint8

const (
	latTop latKind = iota
	latConst
	latBottom
)

type lat struct {
	k latKind
	c uint64
}

type sccp struct {
	f        *ir.Func
	val      []lat
	execB    []bool
	execE    map[[2]int]bool // (block ID, succ index)
	users    *ir.UseInfo
	ssaWork  []*ir.Value
	flowWork [][2]*ir.Block
	ctlWork  []*ir.Block
	forced   []bool
}

func SCCP(f *ir.Func) bool {
	RemoveUnreachable(f)
	CopyElim(f)
	s := &sccp{f: f, val: make([]lat, f.NumValues()), execB: make([]bool, f.NumBlocks()),
		execE: map[[2]int]bool{}, users: f.Users(), forced: make([]bool, f.NumValues())}
	s.markBlock(f.Entry())
	for {
		s.solve()
		// branches on still-unknown conditions: treat as overdefined
		again := false
		for _, b := range f.Blocks {
			if !s.execB[b.ID] || len(b.Controls) == 0 || (b.Kind != ir.BlockIf && b.Kind != ir.BlockSwitch) {
				continue
			}
			c := b.Controls[0]
			if s.val[c.ID].k == latTop {
				s.forced[c.ID] = true
				s.set(c, lat{k: latBottom})
				again = true
			}
		}
		if !again {
			break
		}
	}
	changed := false
	var repl []*ir.Value
	for _, b := range f.Blocks {
		if !s.execB[b.ID] {
			continue
		}
		for _, v := range b.Values {
			l := s.val[v.ID]
			if l.k != latConst || v.Op == ir.OpConst || v.Op.HasSideEffects() || v.Type == ir.Void {
				continue
			}
			repl = append(repl, v)
		}
	}
	for _, v := range repl {
		k := f.ConstOfBits(v.Type, s.val[v.ID].c)
		v.BecomeCopy(k)
		changed = true
	}
	for _, b := range f.Blocks {
		if !s.execB[b.ID] {
			continue
		}
		// fold branches whose condition is constant on executable paths
		if b.Kind == ir.BlockIf || b.Kind == ir.BlockSwitch {
			c := b.Controls[0]
			if c.Op != ir.OpConst && s.val[c.ID].k == latConst {
				b.SetControl(f.ConstOfBits(c.Type, s.val[c.ID].c))
				changed = true
			}
		}
	}
	if changed {
		for _, b := range f.Blocks {
			fixPhiOrder(b)
		}
		CopyElim(f)
		foldAll(f)
		DCE(f)
	}
	return changed
}

func foldAll(f *ir.Func) {
	for _, b := range f.Blocks {
		foldBranch(f, b)
	}
	RemoveUnreachable(f)
	simplifyPhis(f)
}

func (s *sccp) markBlock(b *ir.Block) {
	if s.execB[b.ID] {
		return
	}
	s.execB[b.ID] = true
	for _, v := range b.Values {
		s.eval(v)
	}
	s.evalCtl(b)
}

func (s *sccp) markEdge(b *ir.Block, i int) {
	key := [2]int{b.ID, i}
	if s.execE[key] {
		return
	}
	s.execE[key] = true
	s.flowWork = append(s.flowWork, [2]*ir.Block{b, b.Succs[i]})
}

func (s *sccp) solve() {
	for len(s.flowWork) > 0 || len(s.ssaWork) > 0 {
		for len(s.flowWork) > 0 {
			e := s.flowWork[len(s.flowWork)-1]
			s.flowWork = s.flowWork[:len(s.flowWork)-1]
			t := e[1]
			if s.execB[t.ID] {
				for _, v := range t.Values {
					if v.Op != ir.OpPhi {
						break
					}
					s.eval(v)
				}
			} else {
				s.markBlock(t)
			}
		}
		for len(s.ssaWork) > 0 {
			v := s.ssaWork[len(s.ssaWork)-1]
			s.ssaWork = s.ssaWork[:len(s.ssaWork)-1]
			for _, w := range s.users.ValueUsers(v) {
				if w.Block != nil && s.execB[w.Block.ID] {
					s.eval(w)
				}
			}
			for _, b := range s.users.ControlUsers(v) {
				if s.execB[b.ID] {
					s.evalCtl(b)
				}
			}
		}
	}
}

func (s *sccp) set(v *ir.Value, l lat) {
	old := s.val[v.ID]
	if s.forced[v.ID] {
		l = lat{k: latBottom}
	}
	if old.k == latBottom || old == l {
		return
	}
	if old.k == latConst && l.k == latConst && old.c != l.c {
		l = lat{k: latBottom}
	}
	if l.k < old.k {
		return // never go back up the lattice
	}
	s.val[v.ID] = l
	s.ssaWork = append(s.ssaWork, v)
}

func (s *sccp) evalCtl(b *ir.Block) {
	switch b.Kind {
	case ir.BlockPlain:
		s.markEdge(b, 0)
	case ir.BlockIf:
		l := s.val[b.Controls[0].ID]
		switch l.k {
		case latConst:
			if l.c&1 != 0 {
				s.markEdge(b, 0)
			} else {
				s.markEdge(b, 1)
			}
		case latBottom:
			s.markEdge(b, 0)
			s.markEdge(b, 1)
		}
	case ir.BlockSwitch:
		c := b.Controls[0]
		l := s.val[c.ID]
		switch l.k {
		case latConst:
			k := len(b.SwitchVals)
			for i, sv := range b.SwitchVals {
				if ir.Mask(c.Type, uint64(sv)) == l.c {
					k = i
					break
				}
			}
			s.markEdge(b, k)
		case latBottom:
			for i := range b.Succs {
				s.markEdge(b, i)
			}
		}
	}
}

// edgeOfPred returns the succ index in p of the edge feeding pred slot j of b.
func edgeOfPred(b *ir.Block, j int) int {
	p := b.Preds[j]
	occ := 0
	for k := 0; k < j; k++ {
		if b.Preds[k] == p {
			occ++
		}
	}
	for i, s := range p.Succs {
		if s == b {
			if occ == 0 {
				return i
			}
			occ--
		}
	}
	return -1
}

func (s *sccp) eval(v *ir.Value) {
	if s.val[v.ID].k == latBottom {
		return
	}
	switch v.Op {
	case ir.OpConst:
		s.set(v, lat{latConst, ir.ConstBits(v)})
		return
	case ir.OpPhi:
		res := lat{k: latTop}
		b := v.Block
		for j, a := range v.Args {
			if !s.execE[[2]int{b.Preds[j].ID, edgeOfPred(b, j)}] {
				continue
			}
			if a.Op == ir.OpUndef {
				continue
			}
			l := s.val[a.ID]
			switch {
			case l.k == latTop:
			case l.k == latBottom:
				s.set(v, lat{k: latBottom})
				return
			case res.k == latTop:
				res = l
			case res.c != l.c:
				s.set(v, lat{k: latBottom})
				return
			}
		}
		if res.k != latTop {
			s.set(v, res)
		}
		return
	case ir.OpCopy:
		if l := s.val[v.Args[0].ID]; l.k != latTop {
			s.set(v, l)
		}
		return
	}
	if !v.Op.IsPure() || v.Op == ir.OpParam || v.Op == ir.OpGlobalAddr || v.Op == ir.OpFuncAddr ||
		v.Op == ir.OpUndef || v.Op == ir.OpPtrAdd || v.Type == ir.Void {
		s.set(v, lat{k: latBottom})
		return
	}
	var args [3]uint64
	top, bottom := false, false
	for i, a := range v.Args {
		l := s.val[a.ID]
		switch l.k {
		case latTop:
			top = true
		case latBottom:
			bottom = true
		default:
			args[i] = l.c
		}
	}
	// partial evaluation with an overdefined operand
	if bottom || top {
		if r, ok := partialFold(v, s.val); ok {
			s.set(v, lat{latConst, r})
			return
		}
		if bottom {
			s.set(v, lat{k: latBottom})
		}
		return
	}
	at := ir.Void
	if len(v.Args) > 0 {
		at = v.Args[0].Type
	}
	r, ok := ir.Fold(v.Op, v.Type, at, v.AuxInt, args[:len(v.Args)])
	if !ok {
		s.set(v, lat{k: latBottom})
		return
	}
	s.set(v, lat{latConst, r})
}

// partialFold folds ops whose result is fixed by one constant operand.
func partialFold(v *ir.Value, val []lat) (uint64, bool) {
	cst := func(i int) (uint64, bool) {
		l := val[v.Args[i].ID]
		return l.c, l.k == latConst
	}
	switch v.Op {
	case ir.OpAnd, ir.OpMul:
		for i := 0; i < 2; i++ {
			if c, ok := cst(i); ok && c == 0 {
				return 0, true
			}
		}
	case ir.OpOr:
		for i := 0; i < 2; i++ {
			if c, ok := cst(i); ok && c == ir.MaxUnsigned(v.Type) {
				return c, true
			}
		}
	case ir.OpSelect:
		if c, ok := cst(0); ok {
			if c&1 != 0 {
				return cst(1)
			}
			return cst(2)
		}
		a, aok := cst(1)
		b, bok := cst(2)
		if aok && bok && a == b && val[v.Args[0].ID].k == latBottom {
			return a, true
		}
	}
	return 0, false
}
