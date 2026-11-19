package opt

import (
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// BCE folds integer comparisons whose outcome is implied by dominating
// branch conditions, value ranges and induction over loop phis. Its main
// target is the frontend's bounds checks ("ICmp uge i n -> panic"), which
// disappear when i is a loop induction variable bounded by n, but it also
// removes any other redundant comparison.
//
// The prover establishes that a relation "x pred y" holds at a block:
//   - facts: conditions of dominating If/Switch edges (And/Or/Not are
//     decomposed);
//   - constant ranges (constants, And masks, URem, LShr, ZExt, SExt, facts
//     against constants);
//   - unsigned from signed: x <u y if x <s y and x >=s 0;
//   - induction: a relation on a phi holds if it holds for every incoming
//     value on its edge (cyclic queries are assumed to hold, which is the
//     inductive hypothesis);
//   - x+1 >=s 0 if x >=s 0 and x <s z for some z (no overflow).

type fact struct {
	p    ir.Pred
	a, b *ir.Value
}

type prover struct {
	f        *ir.Func
	dom      *ir.DomTree
	facts    map[*ir.Block][]fact
	inprog   map[relKey]bool
	budget   int
	cmpUsers map[*ir.Value][]*ir.Value // value -> other operands it is compared with
}

type relKey struct {
	p    ir.Pred
	x, y *ir.Value
}

func newProver(f *ir.Func) *prover {
	pr := &prover{f: f, dom: f.Dominators(), facts: map[*ir.Block][]fact{}, cmpUsers: map[*ir.Value][]*ir.Value{}}
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op == ir.OpICmp {
				pr.cmpUsers[v.Args[0]] = append(pr.cmpUsers[v.Args[0]], v.Args[1])
				pr.cmpUsers[v.Args[1]] = append(pr.cmpUsers[v.Args[1]], v.Args[0])
			}
		}
	}
	return pr
}

// addCond appends the facts implied by cond == truth.
func addCond(out []fact, cond *ir.Value, truth bool, depth int) []fact {
	if depth > 4 {
		return out
	}
	switch cond.Op {
	case ir.OpICmp:
		p := ir.Pred(cond.AuxInt)
		if !truth {
			p = p.Inverted()
		}
		out = append(out, fact{p, cond.Args[0], cond.Args[1]})
	case ir.OpNot:
		out = addCond(out, cond.Args[0], !truth, depth+1)
	case ir.OpAnd:
		if truth && cond.Type == ir.I1 {
			out = addCond(out, cond.Args[0], true, depth+1)
			out = addCond(out, cond.Args[1], true, depth+1)
		}
	case ir.OpOr:
		if !truth && cond.Type == ir.I1 {
			out = addCond(out, cond.Args[0], false, depth+1)
			out = addCond(out, cond.Args[1], false, depth+1)
		}
	}
	return out
}

// edgeFacts returns the facts known on edge p -> p.Succs[k].
func edgeFacts(p *ir.Block, k int) []fact {
	switch p.Kind {
	case ir.BlockIf:
		if p.Succs[0] == p.Succs[1] {
			return nil
		}
		return addCond(nil, p.Controls[0], k == 0, 0)
	case ir.BlockSwitch:
		s := p.Succs[k]
		for i, t := range p.Succs {
			if t == s && i != k {
				return nil
			}
		}
		if k < len(p.SwitchVals) {
			c := p.Controls[0]
			kc := &ir.Value{ID: -1, Op: ir.OpConst, Type: c.Type, AuxInt: p.SwitchVals[k]}
			return []fact{{ir.PredEQ, c, kc}}
		}
	}
	return nil
}

// edgeDominates reports whether every path into s comes through p -> s
// (other preds of s are back edges dominated by s).
func (pr *prover) edgeDominates(p, s *ir.Block) bool {
	n := 0
	for _, q := range s.Preds {
		if q == p {
			n++
		} else if !pr.dom.Dominates(s, q) {
			return false
		}
	}
	return n == 1
}

func (pr *prover) factsAt(b *ir.Block) []fact {
	if fs, ok := pr.facts[b]; ok {
		return fs
	}
	var fs []fact
	for x := b; x != nil; x = pr.dom.Idom(x) {
		p := pr.dom.Idom(x)
		if p == nil {
			break
		}
		for k, s := range p.Succs {
			if pr.dom.Dominates(s, b) && pr.edgeDominates(p, s) {
				fs = append(fs, edgeFacts(p, k)...)
			}
		}
	}
	pr.facts[b] = fs
	return fs
}

func predImplies(q, p ir.Pred) bool {
	if q == p {
		return true
	}
	switch q {
	case ir.PredEQ:
		return p == ir.PredSLE || p == ir.PredSGE || p == ir.PredULE || p == ir.PredUGE
	case ir.PredSLT:
		return p == ir.PredSLE || p == ir.PredNE
	case ir.PredSGT:
		return p == ir.PredSGE || p == ir.PredNE
	case ir.PredULT:
		return p == ir.PredULE || p == ir.PredNE
	case ir.PredUGT:
		return p == ir.PredUGE || p == ir.PredNE
	}
	return false
}

func sameVal(a, b *ir.Value) bool {
	if a == b {
		return true
	}
	if a.Op == ir.OpConst && b.Op == ir.OpConst && a.Type == b.Type && a.Type.IsInt() {
		return ir.ConstBits(a) == ir.ConstBits(b)
	}
	return false
}

type srange struct {
	ulo, uhi uint64
	slo, shi int64
}

func fullRange(t ir.Type) srange {
	return srange{0, ir.MaxUnsigned(t), ir.MinSigned(t), ir.MaxSigned(t)}
}

func exactRange(t ir.Type, x uint64) srange {
	s := ir.Signed(t, x)
	return srange{x, x, s, s}
}

// rangeOf computes a conservative range of v at b.
func (pr *prover) rangeOf(b *ir.Block, v *ir.Value, extra []fact, depth int) srange {
	t := v.Type
	if x, ok := cbits(v); ok && v.Op == ir.OpConst {
		return exactRange(t, x)
	}
	r := fullRange(t)
	if depth > 6 {
		return r
	}
	narrowU := func(lo, hi uint64) {
		if lo > r.ulo {
			r.ulo = lo
		}
		if hi < r.uhi {
			r.uhi = hi
		}
	}
	narrowS := func(lo, hi int64) {
		if lo > r.slo {
			r.slo = lo
		}
		if hi < r.shi {
			r.shi = hi
		}
	}
	switch v.Op {
	case ir.OpAnd:
		if c, ok := cbits(v.Args[1]); ok {
			narrowU(0, c)
			if ir.Signed(t, c) >= 0 {
				narrowS(0, ir.Signed(t, c))
			}
		} else {
			// x & y <=u min(x, y); non-negative if either operand is
			a := pr.rangeOf(b, v.Args[0], extra, depth+1)
			c := pr.rangeOf(b, v.Args[1], extra, depth+1)
			narrowU(0, minU(a.uhi, c.uhi))
			if a.slo >= 0 {
				narrowS(0, a.shi)
			}
			if c.slo >= 0 {
				narrowS(0, c.shi)
			}
		}
	case ir.OpURem:
		yr := pr.rangeOf(b, v.Args[1], extra, depth+1)
		if yr.uhi > 0 {
			narrowU(0, yr.uhi-1)
			if int64(yr.uhi-1) >= 0 && yr.uhi-1 <= uint64(ir.MaxSigned(t)) {
				narrowS(0, int64(yr.uhi-1))
			}
		}
	case ir.OpLShr:
		if c, ok := cbits(v.Args[1]); ok && c%uint64(t.Bits()) > 0 {
			m := ir.MaxUnsigned(t) >> (c % uint64(t.Bits()))
			narrowU(0, m)
			narrowS(0, int64(m))
		}
	case ir.OpZExt:
		st := v.Args[0].Type
		if st.Size() < t.Size() || st == ir.I1 {
			sr := pr.rangeOf(b, v.Args[0], extra, depth+1)
			narrowU(sr.ulo, sr.uhi)
			narrowS(int64(sr.ulo), int64(sr.uhi))
		}
	case ir.OpSExt:
		st := v.Args[0].Type
		if st != ir.I1 {
			sr := pr.rangeOf(b, v.Args[0], extra, depth+1)
			narrowS(sr.slo, sr.shi)
			if sr.slo >= 0 {
				narrowU(uint64(sr.slo), uint64(sr.shi))
			}
		}
	case ir.OpSelect:
		a := pr.rangeOf(b, v.Args[1], extra, depth+1)
		c := pr.rangeOf(b, v.Args[2], extra, depth+1)
		narrowU(minU(a.ulo, c.ulo), maxU(a.uhi, c.uhi))
		narrowS(minS(a.slo, c.slo), maxS(a.shi, c.shi))
	}
	// facts against constants
	apply := func(fs []fact) {
		for _, fc := range fs {
			p, a, c := fc.p, fc.a, fc.b
			if !sameVal(a, v) {
				if sameVal(c, v) {
					p, a, c = p.Swapped(), c, a
				} else {
					continue
				}
			}
			k, ok := cbits(c)
			if !ok || c.Type != t {
				continue
			}
			sk := ir.Signed(t, k)
			switch p {
			case ir.PredEQ:
				narrowU(k, k)
				narrowS(sk, sk)
			case ir.PredULT:
				if k > 0 {
					narrowU(0, k-1)
				}
			case ir.PredULE:
				narrowU(0, k)
			case ir.PredUGT:
				if k < ir.MaxUnsigned(t) {
					narrowU(k+1, ir.MaxUnsigned(t))
				}
			case ir.PredUGE:
				narrowU(k, ir.MaxUnsigned(t))
			case ir.PredSLT:
				if sk > ir.MinSigned(t) {
					narrowS(ir.MinSigned(t), sk-1)
				}
			case ir.PredSLE:
				narrowS(ir.MinSigned(t), sk)
			case ir.PredSGT:
				if sk < ir.MaxSigned(t) {
					narrowS(sk+1, ir.MaxSigned(t))
				}
			case ir.PredSGE:
				narrowS(sk, ir.MaxSigned(t))
			}
		}
	}
	apply(pr.factsAt(b))
	apply(extra)
	// signed non-negative ranges are also unsigned ranges and vice versa
	if r.slo >= 0 {
		narrowU(uint64(r.slo), uint64(r.shi))
	}
	if r.uhi <= uint64(ir.MaxSigned(t)) {
		narrowS(int64(r.ulo), int64(r.uhi))
	}
	return r
}

func minU(a, b uint64) uint64 {
	if a < b {
		return a
	}
	return b
}
func maxU(a, b uint64) uint64 {
	if a > b {
		return a
	}
	return b
}
func minS(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}
func maxS(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}

// holds tries to prove "x p y" at block b (with extra edge facts).
func (pr *prover) holds(b *ir.Block, p ir.Pred, x, y *ir.Value, extra []fact, depth int) bool {
	pr.budget--
	if pr.budget <= 0 || depth > 12 || !x.Type.IsInt() || x.Type != y.Type {
		return false
	}
	// normalize > and >= to < and <=
	switch p {
	case ir.PredSGT, ir.PredSGE, ir.PredUGT, ir.PredUGE:
		p, x, y = p.Swapped(), y, x
	}
	t := x.Type
	if cx, ok := cbits(x); ok {
		if cy, ok := cbits(y); ok {
			return ir.ICmpBits(p, t, cx, cy)
		}
	}
	if sameVal(x, y) {
		return p == ir.PredEQ || p == ir.PredSLE || p == ir.PredULE
	}
	check := func(fs []fact) bool {
		for _, fc := range fs {
			if sameVal(fc.a, x) && sameVal(fc.b, y) && predImplies(fc.p, p) {
				return true
			}
			if sameVal(fc.a, y) && sameVal(fc.b, x) && predImplies(fc.p.Swapped(), p) {
				return true
			}
		}
		return false
	}
	if check(extra) || check(pr.factsAt(b)) {
		return true
	}
	// relational facts from the definition of x
	if (p == ir.PredULT || p == ir.PredULE) && x.Op == ir.OpURem && sameVal(x.Args[1], y) {
		return true // x % y < y (y == 0 is undefined)
	}
	if p == ir.PredULE && x.Op == ir.OpAnd && (sameVal(x.Args[0], y) || sameVal(x.Args[1], y)) {
		return true
	}
	rx := pr.rangeOf(b, x, extra, 0)
	ry := pr.rangeOf(b, y, extra, 0)
	switch p {
	case ir.PredULT:
		if rx.uhi < ry.ulo {
			return true
		}
	case ir.PredULE:
		if rx.uhi <= ry.ulo {
			return true
		}
	case ir.PredSLT:
		if rx.shi < ry.slo {
			return true
		}
	case ir.PredSLE:
		if rx.shi <= ry.slo {
			return true
		}
	case ir.PredNE:
		if rx.uhi < ry.ulo || ry.uhi < rx.ulo {
			return true
		}
	}
	// unsigned from signed with non-negative x
	if p == ir.PredULT || p == ir.PredULE {
		sp := ir.PredSLT
		if p == ir.PredULE {
			sp = ir.PredSLE
		}
		if pr.holds(b, sp, x, y, extra, depth+1) && pr.nonNeg(b, x, extra, depth+1) {
			return true
		}
	}
	// x <s y where x = a + c, c >= 0 const ... (not handled)
	// induction over phis
	if pr.phiInduction(b, p, x, y, extra, depth) {
		return true
	}
	return false
}

// available reports whether y can be referenced at the start of block X.
func (pr *prover) available(y *ir.Value, X *ir.Block) bool {
	if y.Op == ir.OpConst || y.Block == nil {
		return true
	}
	return pr.dom.StrictlyDominates(y.Block, X)
}

func (pr *prover) phiInduction(b *ir.Block, p ir.Pred, x, y *ir.Value, extra []fact, depth int) bool {
	try := func(p ir.Pred, x, y *ir.Value) bool {
		if x.Op != ir.OpPhi || !pr.available(y, x.Block) || !pr.dom.Dominates(x.Block, b) {
			return false
		}
		key := relKey{p, x, y}
		if pr.inprog[key] {
			return true // inductive hypothesis
		}
		pr.inprog[key] = true
		defer delete(pr.inprog, key)
		X := x.Block
		for j, a := range x.Args {
			P := X.Preds[j]
			k := edgeOfPred(X, j)
			ef := edgeFacts(P, k)
			if !pr.holds(P, p, a, y, ef, depth+1) {
				return false
			}
		}
		return true
	}
	if try(p, x, y) {
		return true
	}
	return y.Op == ir.OpPhi && try(p.Swapped(), y, x)
}

// nonNeg proves x >=s 0 at b.
func (pr *prover) nonNeg(b *ir.Block, x *ir.Value, extra []fact, depth int) bool {
	if depth > 12 || pr.budget <= 0 {
		return false
	}
	pr.budget--
	if pr.rangeOf(b, x, extra, 0).slo >= 0 {
		return true
	}
	key := relKey{ir.PredSGE, x, nil}
	if x.Op == ir.OpPhi && pr.dom.Dominates(x.Block, b) {
		if pr.inprog[key] {
			return true
		}
		pr.inprog[key] = true
		defer delete(pr.inprog, key)
		X := x.Block
		for j, a := range x.Args {
			P := X.Preds[j]
			ef := edgeFacts(P, edgeOfPred(X, j))
			if !pr.nonNeg(P, a, ef, depth+1) {
				return false
			}
		}
		return true
	}
	// facts x >= 0 / x > -1 / 0 <= x
	for _, fs := range [][]fact{extra, pr.factsAt(b)} {
		for _, fc := range fs {
			if sameVal(fc.a, x) {
				if (fc.p == ir.PredSGE || fc.p == ir.PredSGT) && pr.rangeOf(b, fc.b, extra, 0).slo >= 0 {
					return true
				}
			}
			if sameVal(fc.b, x) {
				if (fc.p == ir.PredSLE || fc.p == ir.PredSLT) && pr.rangeOf(b, fc.a, extra, 0).slo >= 0 {
					return true
				}
			}
		}
	}
	// x = a + c or a * c with a, c >= 0 and small enough not to overflow
	if (x.Op == ir.OpAdd || x.Op == ir.OpMul) && !(x.Op == ir.OpAdd && isC(x.Args[1], 1)) {
		a, c := x.Args[0], x.Args[1]
		if pr.nonNeg(b, a, extra, depth+1) && pr.nonNeg(b, c, extra, depth+1) {
			ha, ok1 := pr.upperS(b, a, extra, depth+1)
			hc, ok2 := pr.upperS(b, c, extra, depth+1)
			max := ir.MaxSigned(x.Type)
			if ok1 && ok2 {
				if x.Op == ir.OpAdd && ha <= max-hc {
					return true
				}
				if x.Op == ir.OpMul && (hc == 0 || ha <= max/hc) {
					return true
				}
			}
		}
	}
	// x = a + 1 with a >= 0 and a <s z for some z (cannot overflow)
	if x.Op == ir.OpAdd && isC(x.Args[1], 1) {
		a := x.Args[0]
		if !pr.nonNeg(b, a, extra, depth+1) {
			return false
		}
		cands := append([]*ir.Value(nil), pr.cmpUsers[a]...)
		cands = append(cands, pr.cmpUsers[x]...)
		for _, z := range cands {
			if z.Type == a.Type && z != a && z != x && pr.holds(b, ir.PredSLT, a, z, extra, depth+1) {
				return true
			}
		}
	}
	return false
}

// upperS finds a bound h with x <=s h at b: from x's range, or from a
// value x is compared with somewhere whose range is bounded.
func (pr *prover) upperS(b *ir.Block, x *ir.Value, extra []fact, depth int) (int64, bool) {
	t := x.Type
	max := ir.MaxSigned(t)
	best := pr.rangeOf(b, x, extra, 0).shi
	if best < max || depth > 12 {
		return best, best < max
	}
	for _, z := range pr.cmpUsers[x] {
		if z.Type != t || z == x || pr.budget <= 0 {
			continue
		}
		zr := pr.rangeOf(b, z, extra, 0)
		if zr.shi == max || zr.shi-1 >= best {
			continue
		}
		if pr.holds(b, ir.PredSLT, x, z, extra, depth+1) {
			best = zr.shi - 1
		}
	}
	return best, best < max
}

// BCE folds provably constant integer comparisons (see above).
func BCE(c *Ctx, f *ir.Func) bool {
	RemoveUnreachable(f)
	CopyElim(f)
	pr := newProver(f)
	changed := false
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op != ir.OpICmp || v.Uses == 0 {
				continue
			}
			p := ir.Pred(v.AuxInt)
			x, y := v.Args[0], v.Args[1]
			if x.Op == ir.OpConst && y.Op == ir.OpConst {
				continue
			}
			for _, truth := range []bool{true, false} {
				q := p
				if !truth {
					q = p.Inverted()
				}
				pr.budget = 3000
				pr.inprog = map[relKey]bool{}
				if pr.holds(b, q, x, y, nil, 0) {
					if truth {
						v.BecomeConst(1)
					} else {
						v.BecomeConst(0)
					}
					changed = true
					break
				}
			}
		}
	}
	// branch conditions decided at the branching block (the compare may be
	// defined earlier, where less is known)
	for _, b := range f.Blocks {
		if b.Kind != ir.BlockIf {
			continue
		}
		ctl := b.Controls[0]
		if ctl.Op == ir.OpConst {
			continue
		}
		if known, val := pr.condKnown(b, ctl); known {
			b.SetControl(f.ConstInt(ir.I1, b2i(val)))
			changed = true
			continue
		}
		if ctl.Op != ir.OpICmp || ctl.Block == b {
			continue
		}
		p := ir.Pred(ctl.AuxInt)
		for _, truth := range []bool{true, false} {
			q := p
			if !truth {
				q = p.Inverted()
			}
			pr.budget = 3000
			pr.inprog = map[relKey]bool{}
			if pr.holds(b, q, ctl.Args[0], ctl.Args[1], nil, 0) {
				b.SetControl(f.ConstInt(ir.I1, b2i(truth)))
				changed = true
				break
			}
		}
	}
	if changed {
		foldAll(f)
		DCE(f)
	}
	return changed
}

func b2i(b bool) int64 {
	if b {
		return 1
	}
	return 0
}

// condKnown reports whether the i1 value c is decided at block b by a
// dominating edge that branched on c (or on Not c).
func (pr *prover) condKnown(b *ir.Block, c *ir.Value) (bool, bool) {
	for x := b; x != nil; x = pr.dom.Idom(x) {
		p := pr.dom.Idom(x)
		if p == nil {
			break
		}
		if p.Kind != ir.BlockIf || p.Succs[0] == p.Succs[1] {
			continue
		}
		pc, neg := p.Controls[0], false
		for pc.Op == ir.OpNot {
			pc, neg = pc.Args[0], !neg
		}
		cc, cneg := c, false
		for cc.Op == ir.OpNot {
			cc, cneg = cc.Args[0], !cneg
		}
		if pc != cc {
			continue
		}
		for k, s := range p.Succs {
			if pr.dom.Dominates(s, b) && pr.edgeDominates(p, s) {
				return true, (k == 0) != neg != cneg
			}
		}
	}
	return false, false
}
