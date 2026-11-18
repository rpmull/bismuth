package opt

import (
	"sort"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// SROA (scalar replacement of aggregates) splits allocas that are only
// accessed through constant offsets (PtrAdd chains) by Load/Store, and
// copied with constant-size Memcpy/Memmove/Memset, into one alloca per
// accessed field ("slice"). Copies between such allocas are rewritten into
// per-field loads and stores, so that Mem2Reg can then promote every field
// to an SSA value. Copies from/to other memory become per-field
// loads/stores of that memory.

const sroaMaxSlices = 64

type sroaSlice struct {
	off, size int64
	t         ir.Type
	alloca    *ir.Value
}

type sroaPtr struct {
	ai  int // candidate index
	off int64
}

type sroaCand struct {
	a      *ir.Value
	ok     bool
	dead   bool         // permanently rejected
	slices []*sroaSlice // sorted by off, non-overlapping
	ranges [][2]int64   // memcpy/memset ranges
	links  []sroaLink
}

type sroaLink struct {
	other         int   // other candidate
	myOff, othOff int64 // range starts
	n             int64
}

func (c *sroaCand) find(off int64) *sroaSlice {
	i := sort.Search(len(c.slices), func(i int) bool { return c.slices[i].off+c.slices[i].size > off })
	if i < len(c.slices) && c.slices[i].off <= off {
		return c.slices[i]
	}
	return nil
}

// add inserts a slice; it returns false on a conflicting overlap.
func (c *sroaCand) add(off, size int64, t ir.Type) (changed, ok bool) {
	for _, s := range c.slices {
		if s.off == off && s.size == size {
			if s.t != t {
				s.t = canonicalSliceType(s.t, t)
			}
			return false, true
		}
		if off < s.off+s.size && s.off < off+size {
			return false, false
		}
	}
	c.slices = append(c.slices, &sroaSlice{off: off, size: size, t: t})
	sort.Slice(c.slices, func(i, j int) bool { return c.slices[i].off < c.slices[j].off })
	return true, true
}

func canonicalSliceType(a, b ir.Type) ir.Type {
	if a == b {
		return a
	}
	switch a.Size() {
	case 1:
		return ir.I8
	case 2:
		return ir.I16
	case 4:
		return ir.I32
	}
	return ir.I64
}

// convertTo converts x (same size as t) to type t, inserting before u.
func convertTo(x *ir.Value, t ir.Type, u *ir.Value) *ir.Value {
	if x.Type == t {
		return x
	}
	switch {
	case x.Type == ir.I1 && t == ir.I8:
		return insertBefore(u, ir.OpZExt, t, x)
	case x.Type == ir.I8 && t == ir.I1:
		return insertBefore(u, ir.OpTrunc, t, x)
	case x.Type == ir.Ptr && t == ir.F64 || x.Type == ir.F64 && t == ir.Ptr:
		mid := insertBefore(u, ir.OpBitcast, ir.I64, x)
		return insertBefore(u, ir.OpBitcast, t, mid)
	}
	return insertBefore(u, ir.OpBitcast, t, x)
}

// SROA splits aggregate allocas into scalars (see above).
func SROA(f *ir.Func) bool {
	RemoveUnreachable(f)
	CopyElim(f)
	u := f.Users()
	var cands []*sroaCand
	for _, v := range f.Entry().Values {
		if v.Op == ir.OpAlloca {
			cands = append(cands, &sroaCand{a: v})
		}
	}
	if len(cands) == 0 {
		return false
	}
	for attempt := 0; attempt < 8; attempt++ {
		ptrs, accs := sroaAnalyze(f, u, cands)
		if sroaPropagate(cands) {
			return sroaRewrite(f, cands, ptrs, accs)
		}
	}
	return false
}

type sroaAcc struct {
	v *ir.Value
}

// sroaAnalyze collects accesses of every still-ok candidate.
func sroaAnalyze(f *ir.Func, u *ir.UseInfo, cands []*sroaCand) (map[*ir.Value]sroaPtr, []*ir.Value) {
	ptrs := map[*ir.Value]sroaPtr{}
	var accs []*ir.Value
	seenAcc := map[*ir.Value]bool{}
	for _, c := range cands {
		c.ok = !c.dead && c.a.Block != nil
		c.slices, c.ranges, c.links = nil, nil, nil
	}
	for ai, c := range cands {
		if !c.ok {
			continue
		}
		size := c.a.AuxInt
		ok := true
		simple := true // only whole-object loads/stores of one type at offset 0
		var simpleT ir.Type
		var local []*ir.Value
		var walk func(p *ir.Value, off int64)
		walk = func(p *ir.Value, off int64) {
			if !ok {
				return
			}
			if len(u.ControlUsers(p)) > 0 {
				ok = false
				return
			}
			ptrs[p] = sroaPtr{ai, off}
			for _, w := range u.ValueUsers(p) {
				switch w.Op {
				case ir.OpPtrAdd:
					if w.Args[0] != p || w.Args[1].Op != ir.OpConst {
						ok = false
						return
					}
					simple = false
					walk(w, off+w.Args[1].ConstInt())
				case ir.OpLoad:
					n := w.Type.Size()
					if off < 0 || off+n > size {
						ok = false
						return
					}
					if off != 0 || n != size || simpleT != ir.Void && simpleT != w.Type {
						simple = false
					}
					simpleT = w.Type
					local = append(local, w)
				case ir.OpStore:
					if w.Args[0] != p || w.Args[1] == p {
						ok = false
						return
					}
					n := w.Args[1].Type.Size()
					if off < 0 || off+n > size {
						ok = false
						return
					}
					if off != 0 || n != size || simpleT != ir.Void && simpleT != w.Args[1].Type {
						simple = false
					}
					simpleT = w.Args[1].Type
					local = append(local, w)
				case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
					simple = false
					if w.Args[2].Op != ir.OpConst {
						ok = false
						return
					}
					n := w.Args[2].ConstInt()
					if n < 0 || off < 0 || off+n > size {
						ok = false
						return
					}
					if w.Op == ir.OpMemset {
						if w.Args[0] != p || w.Args[1].Op != ir.OpConst {
							ok = false
							return
						}
					}
					local = append(local, w)
				default:
					ok = false
					return
				}
			}
		}
		walk(c.a, 0)
		if !ok || simple {
			c.ok, c.dead = false, true
			continue
		}
		for _, w := range local {
			if !seenAcc[w] {
				seenAcc[w] = true
				accs = append(accs, w)
			}
		}
	}
	// typed slices, ranges and links
	for _, w := range accs {
		switch w.Op {
		case ir.OpLoad, ir.OpStore:
			p, ok := ptrs[w.Args[0]]
			if !ok || !cands[p.ai].ok {
				continue
			}
			t := w.Type
			if w.Op == ir.OpStore {
				t = w.Args[1].Type
			}
			if _, good := cands[p.ai].add(p.off, t.Size(), t); !good {
				cands[p.ai].ok, cands[p.ai].dead = false, true
			}
		case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
			n := w.Args[2].ConstInt()
			d, dok := ptrs[w.Args[0]]
			var s sroaPtr
			sok := false
			if w.Op != ir.OpMemset {
				s, sok = ptrs[w.Args[1]]
			}
			if dok && cands[d.ai].ok {
				cands[d.ai].ranges = append(cands[d.ai].ranges, [2]int64{d.off, d.off + n})
			}
			if sok && cands[s.ai].ok {
				cands[s.ai].ranges = append(cands[s.ai].ranges, [2]int64{s.off, s.off + n})
			}
			if dok && sok && cands[d.ai].ok && cands[s.ai].ok {
				cands[d.ai].links = append(cands[d.ai].links, sroaLink{s.ai, d.off, s.off, n})
				cands[s.ai].links = append(cands[s.ai].links, sroaLink{d.ai, s.off, d.off, n})
			}
		}
	}
	return ptrs, accs
}

// sroaPropagate makes slices consistent across memcpy links, fills gaps
// in copied ranges and validates range boundaries. It returns true when
// the candidate set is final; false means some candidate failed and the
// analysis must be redone.
func sroaPropagate(cands []*sroaCand) bool {
	failed := false
	fail := func(c *sroaCand) {
		if c.ok {
			c.ok, c.dead = false, true
			failed = true
		}
	}
	propagate := func() {
		for changed := true; changed && !failed; {
			changed = false
			for _, c := range cands {
				if !c.ok {
					continue
				}
				for _, l := range c.links {
					o := cands[l.other]
					if !o.ok {
						continue
					}
					for _, s := range c.slices {
						if s.off < l.myOff || s.off+s.size > l.myOff+l.n {
							if s.off < l.myOff+l.n && l.myOff < s.off+s.size {
								fail(c) // straddles the copied range
							}
							continue
						}
						ch, good := o.add(s.off-l.myOff+l.othOff, s.size, s.t)
						if !good {
							fail(c)
							fail(o)
						}
						if ch {
							changed = true
						}
					}
				}
			}
		}
	}
	propagate()
	if failed {
		return false
	}
	// gap filling
	for _, c := range cands {
		if !c.ok {
			continue
		}
		for _, r := range c.ranges {
			for x := r[0]; x < r[1]; {
				if s := c.find(x); s != nil {
					if s.off < r[0] || s.off+s.size > r[1] {
						fail(c)
						break
					}
					x = s.off + s.size
					continue
				}
				// largest aligned chunk that stays in the gap
				end := r[1]
				for _, s := range c.slices {
					if s.off > x && s.off < end {
						end = s.off
					}
				}
				sz := int64(8)
				for sz > 1 && (x%sz != 0 || x+sz > end) {
					sz /= 2
				}
				t := map[int64]ir.Type{1: ir.I8, 2: ir.I16, 4: ir.I32, 8: ir.I64}[sz]
				c.add(x, sz, t)
				x += sz
			}
		}
		propagate()
		if failed {
			return false
		}
	}
	for _, c := range cands {
		if c.ok && len(c.slices) > sroaMaxSlices {
			fail(c)
		}
	}
	return !failed
}

func sroaRewrite(f *ir.Func, cands []*sroaCand, ptrs map[*ir.Value]sroaPtr, accs []*ir.Value) bool {
	any := false
	entry := f.Entry()
	for _, c := range cands {
		if !c.ok {
			continue
		}
		any = true
		for _, s := range c.slices {
			al := f.NewValue(ir.OpAlloca, ir.Ptr)
			al.AuxInt = s.size
			al.Aux2 = s.size
			if al.Aux2 > 8 {
				al.Aux2 = 8
			}
			entry.InsertAt(entry.NumPhis(), al)
			s.alloca = al
		}
	}
	if !any {
		return false
	}
	cand := func(p *ir.Value) (*sroaCand, int64, bool) {
		x, ok := ptrs[p]
		if !ok || !cands[x.ai].ok {
			return nil, 0, false
		}
		return cands[x.ai], x.off, true
	}
	offPtr := func(p *ir.Value, k int64, u *ir.Value) *ir.Value {
		if k == 0 {
			return p
		}
		kc := f.ConstInt(ir.I64, k)
		return insertBefore(u, ir.OpPtrAdd, ir.Ptr, p, kc)
	}
	for _, w := range accs {
		if w.Block == nil {
			continue
		}
		switch w.Op {
		case ir.OpLoad:
			c, off, ok := cand(w.Args[0])
			if !ok {
				continue
			}
			s := c.find(off)
			ld := insertBefore(w, ir.OpLoad, s.t, s.alloca)
			w.BecomeCopy(convertTo(ld, w.Type, w))
		case ir.OpStore:
			c, off, ok := cand(w.Args[0])
			if !ok {
				continue
			}
			s := c.find(off)
			x := convertTo(w.Args[1], s.t, w)
			insertBefore(w, ir.OpStore, ir.Void, s.alloca, x)
			killValue(w)
		case ir.OpMemset:
			c, off, ok := cand(w.Args[0])
			if !ok {
				continue
			}
			n := w.Args[2].ConstInt()
			by := ir.ConstBits(w.Args[1]) & 0xff
			for _, s := range c.slices {
				if s.off < off || s.off+s.size > off+n {
					continue
				}
				var bits uint64
				for i := int64(0); i < s.size; i++ {
					bits |= by << (8 * i)
				}
				if s.t == ir.I1 {
					bits &= 1
				}
				k := f.ConstOfBits(s.t, bits)
				insertBefore(w, ir.OpStore, ir.Void, s.alloca, k)
			}
			killValue(w)
		case ir.OpMemcpy, ir.OpMemmove:
			n := w.Args[2].ConstInt()
			dc, doff, dok := cand(w.Args[0])
			sc, soff, sok := cand(w.Args[1])
			if !dok && !sok {
				continue
			}
			type pend struct {
				dst *ir.Value // pointer
				val *ir.Value
			}
			var stores []pend
			if dok {
				for _, s := range dc.slices {
					if s.off < doff || s.off+s.size > doff+n {
						continue
					}
					rel := s.off - doff
					var val *ir.Value
					if sok {
						ss := sc.find(soff + rel)
						ld := insertBefore(w, ir.OpLoad, ss.t, ss.alloca)
						val = convertTo(ld, s.t, w)
					} else {
						val = insertBefore(w, ir.OpLoad, s.t, offPtr(w.Args[1], rel, w))
					}
					stores = append(stores, pend{s.alloca, val})
				}
			} else {
				for _, s := range sc.slices {
					if s.off < soff || s.off+s.size > soff+n {
						continue
					}
					rel := s.off - soff
					ld := insertBefore(w, ir.OpLoad, s.t, s.alloca)
					stores = append(stores, pend{offPtr(w.Args[0], rel, w), ld})
				}
			}
			for _, st := range stores {
				insertBefore(w, ir.OpStore, ir.Void, st.dst, st.val)
			}
			killValue(w)
		}
	}
	for _, c := range cands {
		if c.ok {
			// the old alloca and its PtrAdds die in DCE
			_ = c
		}
	}
	compact(f)
	CopyElim(f)
	DCE(f)
	Mem2Reg(f)
	return true
}
