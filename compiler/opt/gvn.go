package opt

import (
	"fmt"
	"math"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// GVN performs dominator-based common subexpression elimination of pure
// values, merges identical phis, and eliminates redundant loads by
// forwarding from dominating stores, loads, memsets and memcpys when no
// intervening instruction may write the location (see alias.go).
func GVN(c *Ctx, f *ir.Func) bool {
	RemoveUnreachable(f)
	CopyElim(f)
	dom := f.Dominators()
	changed := cse(f, dom)
	if pureCalls(c, f, dom) {
		changed = true
	}
	if loadForward(c, f, dom) {
		changed = true
	}
	if changed {
		CopyElim(f)
		DCE(f)
	}
	return changed
}

type cseKey struct {
	op   ir.Op
	t    ir.Type
	aux  int64
	aux2 int64
	sym  string
	n    int
	a    [3]int
}

func cseable(v *ir.Value) bool {
	switch v.Op {
	case ir.OpParam, ir.OpCopy, ir.OpPhi, ir.OpAlloca:
		return false
	}
	return v.Op.IsPure() && len(v.Args) <= 3
}

func keyOf(v *ir.Value) cseKey {
	k := cseKey{op: v.Op, t: v.Type, aux: v.AuxInt, aux2: v.Aux2, sym: v.Sym, n: len(v.Args)}
	if v.Op == ir.OpConst && v.Type.IsFloat() {
		k.aux = int64(math.Float64bits(v.AuxFloat))
	} else if v.Op == ir.OpConst {
		k.aux = int64(ir.ConstBits(v))
	}
	for i, a := range v.Args {
		k.a[i] = a.ID
	}
	if v.Op.IsCommutative() && k.a[0] > k.a[1] {
		k.a[0], k.a[1] = k.a[1], k.a[0]
	}
	if v.Op == ir.OpICmp && k.a[0] > k.a[1] {
		k.a[0], k.a[1] = k.a[1], k.a[0]
		k.aux = int64(ir.Pred(k.aux).Swapped())
	}
	return k
}

func cse(f *ir.Func, dom *ir.DomTree) bool {
	changed := false
	table := map[cseKey]*ir.Value{}
	var walk func(b *ir.Block)
	walk = func(b *ir.Block) {
		var added []cseKey
		// identical phis in the same block
		phis := b.Phis()
		for i, p := range phis {
			if p.Op != ir.OpPhi {
				continue
			}
			for _, q := range phis[:i] {
				if q.Op != ir.OpPhi || q.Type != p.Type {
					continue
				}
				same := true
				for k := range p.Args {
					if p.Args[k] != q.Args[k] {
						same = false
						break
					}
				}
				if same {
					p.BecomeCopy(q)
					changed = true
					break
				}
			}
		}
		for _, v := range b.Values {
			// resolve copies created during this walk
			for i, a := range v.Args {
				if a.Op == ir.OpCopy {
					r := a
					for r.Op == ir.OpCopy {
						r = r.Args[0]
					}
					v.SetArg(i, r)
				}
			}
			if !cseable(v) {
				continue
			}
			k := keyOf(v)
			if w, ok := table[k]; ok {
				v.BecomeCopy(w)
				changed = true
				continue
			}
			table[k] = v
			added = append(added, k)
		}
		for _, ch := range dom.Children(b) {
			walk(ch)
		}
		for _, k := range added {
			delete(table, k)
		}
	}
	walk(f.Entry())
	if changed {
		for _, b := range f.Blocks {
			fixPhiOrder(b)
		}
	}
	return changed
}

// ---------------------------------------------------------------------------
// Load forwarding

type loadFwd struct {
	c      *Ctx
	f      *ir.Func
	ai     *aliasInfo
	dom    *ir.DomTree
	budget int
}

func loadForward(c *Ctx, f *ir.Func, dom *ir.DomTree) bool {
	lf := &loadFwd{c: c, f: f, ai: newAliasInfo(c, f), dom: dom}
	changed := false
	for _, b := range dom.Order() {
		for i := 0; i < len(b.Values); i++ {
			v := b.Values[i]
			if v.Op != ir.OpLoad || v.Block != b {
				continue
			}
			lf.budget = 400
			if r := lf.available(v); r != nil {
				v.BecomeCopy(r)
				changed = true
				i = v.Index() // conversions may have been inserted
			}
		}
	}
	return changed
}

// convertForLoad converts a value of the same size as ld's type, or
// returns nil if no exact conversion exists.
func convertForLoad(x *ir.Value, ld *ir.Value, fromLoad bool) *ir.Value {
	t := ld.Type
	if x.Type == t {
		return x
	}
	if x.Type.Size() != t.Size() {
		return nil
	}
	if x.Type == ir.I1 && t == ir.I8 {
		if fromLoad {
			return nil // an i1 load of a byte > 1 is undef; the i8 load is not
		}
		return insertBefore(ld, ir.OpZExt, t, x)
	}
	if x.Type == ir.I8 && t == ir.I1 {
		return insertBefore(ld, ir.OpTrunc, t, x)
	}
	return convertTo(x, t, ld)
}

func (lf *loadFwd) available(ld *ir.Value) *ir.Value {
	l := lf.ai.loc(ld.Args[0], ld.Type.Size())
	b := ld.Block
	idx := ld.Index()
	for {
		for i := idx - 1; i >= 0; i-- {
			lf.budget--
			if lf.budget <= 0 {
				return nil
			}
			w := b.Values[i]
			if r, stop := lf.match(w, ld, l); r != nil || stop {
				return r
			}
		}
		d := lf.dom.Idom(b)
		if d == nil {
			return nil
		}
		if !(len(b.Preds) == 1 && b.Preds[0] == d) && lf.regionWrites(d, b, l) {
			return nil
		}
		b = d
		idx = len(d.Values)
	}
}

// match checks one earlier instruction w. It returns a value for ld, or
// stop=true if w may clobber the location.
func (lf *loadFwd) match(w, ld *ir.Value, l memLoc) (*ir.Value, bool) {
	ai := lf.ai
	switch w.Op {
	case ir.OpStore:
		sl := ai.loc(w.Args[0], w.Args[1].Type.Size())
		if mustEqual(sl, l) {
			if r := convertForLoad(w.Args[1], ld, false); r != nil {
				return r, false
			}
			return nil, true
		}
		if ai.mayAlias(sl, l) {
			return nil, true
		}
		return nil, false
	case ir.OpLoad:
		if mustEqual(ai.loc(w.Args[0], w.Type.Size()), l) {
			if r := convertForLoad(w, ld, true); r != nil {
				return r, false
			}
		}
		return nil, false
	case ir.OpMemset:
		wl, _ := ai.writeLoc(w)
		if mustCover(wl, l) && w.Args[1].Op == ir.OpConst {
			by := ir.ConstBits(w.Args[1]) & 0xff
			var bits uint64
			for i := int64(0); i < l.size; i++ {
				bits |= by << (8 * i)
			}
			if ld.Type == ir.I1 && by > 1 {
				return nil, true
			}
			if ld.Type == ir.Ptr && bits != 0 {
				return nil, true
			}
			return lf.f.ConstOfBits(ld.Type, bits), false
		}
		if ai.mayAlias(wl, l) {
			return nil, true
		}
		return nil, false
	case ir.OpMemcpy, ir.OpMemmove:
		wl, _ := ai.writeLoc(w)
		if mustCover(wl, l) {
			// read the same bytes from the source, just before the copy
			delta := l.off - wl.off
			src := w.Args[1]
			if delta != 0 {
				k := lf.f.ConstInt(ir.I64, delta)
				src = insertBefore(w, ir.OpPtrAdd, ir.Ptr, src, k)
			}
			nl := insertBefore(w, ir.OpLoad, ld.Type, src)
			return nl, false
		}
		if ai.mayAlias(wl, l) {
			return nil, true
		}
		return nil, false
	}
	if ai.writes(w, l) {
		return nil, true
	}
	return nil, false
}

// regionWrites reports whether any block on a path from d to b (excluding
// d, including b itself if it is on a cycle) may write l.
func (lf *loadFwd) regionWrites(d, b *ir.Block, l memLoc) bool {
	seen := map[*ir.Block]bool{d: true}
	stack := append([]*ir.Block(nil), b.Preds...)
	n := 0
	for len(stack) > 0 {
		x := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		if seen[x] {
			continue
		}
		seen[x] = true
		n++
		if n > 64 {
			return true
		}
		for _, w := range x.Values {
			lf.budget--
			if lf.ai.writes(w, l) {
				return true
			}
		}
		if lf.budget <= 0 {
			return true
		}
		stack = append(stack, x.Preds...)
	}
	return false
}

// pureCalls removes unused calls to functions that neither write memory
// nor fail to return, and merges identical calls to functions that also
// don't read memory when one dominates the other.
func pureCalls(c *Ctx, f *ir.Func, dom *ir.DomTree) bool {
	changed := false
	type key struct {
		sym  string
		args string
	}
	seen := map[key][]*ir.Value{}
	for _, b := range dom.Order() {
		for _, v := range b.Values {
			if v.Op != ir.OpCall || v.Block != b {
				continue
			}
			if !c.Removable(v.Sym) {
				continue
			}
			a := c.Attrs(v.Sym)
			if v.Uses == 0 {
				killValue(v)
				changed = true
				continue
			}
			if !a.NoRead || v.Type == ir.Void {
				continue
			}
			k := key{v.Sym, ""}
			for _, x := range v.Args {
				k.args += fmt.Sprintf("%d,", x.ID)
			}
			for _, w := range seen[k] {
				if w.Block != nil && w.Type == v.Type && dom.ValueDominates(w, v) {
					v.BecomeCopy(w)
					changed = true
					break
				}
			}
			if v.Op == ir.OpCall {
				seen[k] = append(seen[k], v)
			}
		}
	}
	if changed {
		compact(f)
	}
	return changed
}
