package opt

import (
	"sort"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// SROA (scalar replacement of aggregates) splits allocas that are only
// accessed through constant offsets (PtrAdd chains) by Load/Store, and
// copied with constant-size Memcpy/Memmove/Memset, into one alloca per
// slice, so that Mem2Reg can promote every field to an SSA value.
//
// Each alloca is partitioned at the boundary points of all its accesses
// (and of the ranges copied to/from it). A typed access that covers exactly
// one slice uses it directly (same-size type differences become bitcasts);
// a wider access spanning several slices (e.g. an i64 load of two f32
// fields) is composed from / decomposed into the slices with
// zext/shl/or and lshr/trunc. Copies between split allocas use the common
// refinement of both partitions (boundaries propagate across memcpy
// links); copies from/to other memory become per-slice loads/stores of
// that memory.

const sroaMaxSlices = 64

type sroaSlice struct {
	off, size int64
	t         ir.Type
	alloca    *ir.Value
	typed     bool // t is the single type of exact accesses (a field type)
}

type sroaPtr struct {
	ai  int // candidate index
	off int64
}

type sroaAccess struct {
	off, size int64
	t         ir.Type
}

type sroaCand struct {
	a      *ir.Value
	ok     bool
	dead   bool // permanently rejected
	accs   []sroaAccess
	bounds map[int64]bool
	ranges [][2]int64 // memcpy/memset ranges
	links  []sroaLink
	ext    [][2]int64   // ranges copied to/from memory that is not split
	slices []*sroaSlice // final partition, sorted by off
}

type sroaLink struct {
	other         int   // other candidate
	myOff, othOff int64 // range starts
	n             int64
}

// find returns the slice starting exactly at off.
func (c *sroaCand) find(off int64) *sroaSlice {
	i := sort.Search(len(c.slices), func(i int) bool { return c.slices[i].off >= off })
	if i < len(c.slices) && c.slices[i].off == off {
		return c.slices[i]
	}
	return nil
}

// span returns the consecutive slices exactly covering [off, off+n).
func (c *sroaCand) span(off, n int64) []*sroaSlice {
	i := sort.Search(len(c.slices), func(i int) bool { return c.slices[i].off >= off })
	var out []*sroaSlice
	end := off
	for ; i < len(c.slices) && end < off+n; i++ {
		s := c.slices[i]
		if s.off != end {
			return nil
		}
		out = append(out, s)
		end = s.off + s.size
	}
	if end != off+n {
		return nil
	}
	return out
}

func canonicalSliceType(a, b ir.Type) ir.Type {
	if a == b {
		return a
	}
	return intOfSize(a.Size())
}

func intOfSize(n int64) ir.Type {
	switch n {
	case 1:
		return ir.I8
	case 2:
		return ir.I16
	case 4:
		return ir.I32
	case 8:
		return ir.I64
	}
	return ir.Void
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
func SROA(f *ir.Func) bool { return sroa(f, nil, false) }

// sroa sets *pun when it reads or writes memory outside the split allocas
// with chunks whose type is not a field type (see Ctx.TypeBasedAlias). In
// strict mode such allocas are left alone instead (they usually get typed
// field accesses after inlining).
func sroa(f *ir.Func, pun *bool, strict bool) bool {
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
		if sroaPartition(cands, strict) {
			return sroaRewrite(f, cands, ptrs, accs, pun)
		}
	}
	return false
}

// sroaAnalyze collects accesses of every still-ok candidate.
func sroaAnalyze(f *ir.Func, u *ir.UseInfo, cands []*sroaCand) (map[*ir.Value]sroaPtr, []*ir.Value) {
	ptrs := map[*ir.Value]sroaPtr{}
	var accs []*ir.Value
	seenAcc := map[*ir.Value]bool{}
	for _, c := range cands {
		c.ok = !c.dead && c.a.Block != nil
		c.accs, c.ranges, c.links, c.slices, c.ext = nil, nil, nil, nil, nil
		c.bounds = map[int64]bool{}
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
			c := cands[p.ai]
			c.accs = append(c.accs, sroaAccess{p.off, t.Size(), t})
			c.bounds[p.off] = true
			c.bounds[p.off+t.Size()] = true
		case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
			n := w.Args[2].ConstInt()
			d, dok := ptrs[w.Args[0]]
			var s sroaPtr
			sok := false
			if w.Op != ir.OpMemset {
				s, sok = ptrs[w.Args[1]]
			}
			if n == 0 {
				continue
			}
			if dok && cands[d.ai].ok {
				c := cands[d.ai]
				c.ranges = append(c.ranges, [2]int64{d.off, d.off + n})
				c.bounds[d.off], c.bounds[d.off+n] = true, true
			}
			if sok && cands[s.ai].ok {
				c := cands[s.ai]
				c.ranges = append(c.ranges, [2]int64{s.off, s.off + n})
				c.bounds[s.off], c.bounds[s.off+n] = true, true
			}
			if dok && sok && cands[d.ai].ok && cands[s.ai].ok {
				cands[d.ai].links = append(cands[d.ai].links, sroaLink{s.ai, d.off, s.off, n})
				cands[s.ai].links = append(cands[s.ai].links, sroaLink{d.ai, s.off, d.off, n})
			} else {
				if dok && cands[d.ai].ok && w.Op != ir.OpMemset {
					cands[d.ai].ext = append(cands[d.ai].ext, [2]int64{d.off, d.off + n})
				}
				if sok && cands[s.ai].ok {
					cands[s.ai].ext = append(cands[s.ai].ext, [2]int64{s.off, s.off + n})
				}
			}
		}
	}
	return ptrs, accs
}

// covered reports whether some access or copied range touches [a, b).
func (c *sroaCand) covered(a, b int64) bool {
	for _, x := range c.accs {
		if x.off < b && a < x.off+x.size {
			return true
		}
	}
	for _, r := range c.ranges {
		if r[0] < b && a < r[1] {
			return true
		}
	}
	return false
}

func (c *sroaCand) sortedBounds() []int64 {
	var bs []int64
	for b := range c.bounds {
		bs = append(bs, b)
	}
	sort.Slice(bs, func(i, j int) bool { return bs[i] < bs[j] })
	return bs
}

// validSlice reports whether [a, b) can be one scalar slice: a
// power-of-two size up to 8 that is either exactly accessed with a typed
// load/store, or (a copied gap) no wider than the alloca's alignment and
// aligned, so it is likely to match the fields later accesses use.
func (c *sroaCand) validSlice(a, b, align int64) bool {
	n := b - a
	if n > 8 || intOfSize(n) == ir.Void {
		return false
	}
	for _, x := range c.accs {
		if x.off == a && x.size == n {
			return true
		}
	}
	return n <= align && a%n == 0
}

// onlyExactI1 reports whether byte a is only ever accessed by exact i1
// loads/stores (no wider access, copy or memset touches it).
func (c *sroaCand) onlyExactI1(a int64) bool {
	for _, x := range c.accs {
		if x.off <= a && a < x.off+x.size && (x.off != a || x.t != ir.I1) {
			return false
		}
	}
	for _, r := range c.ranges {
		if r[0] <= a && a < r[1] {
			return false
		}
	}
	return true
}

// sroaPartition computes the final slices of every candidate. It returns
// false if a candidate had to be rejected (the analysis is then redone).
func sroaPartition(cands []*sroaCand, strict bool) bool {
	failed := false
	fail := func(c *sroaCand) {
		if c.ok {
			c.ok, c.dead = false, true
			failed = true
		}
	}
	// propagate boundaries across copy links and split intervals that are
	// not valid scalar slices, until stable
	for round := 0; round < 64; round++ {
		changed := false
		for _, c := range cands {
			if !c.ok {
				continue
			}
			for _, l := range c.links {
				o := cands[l.other]
				if !o.ok {
					continue
				}
				for b := range c.bounds {
					if b >= l.myOff && b <= l.myOff+l.n {
						if nb := b - l.myOff + l.othOff; !o.bounds[nb] {
							o.bounds[nb] = true
							changed = true
						}
					}
				}
			}
		}
		for _, c := range cands {
			if !c.ok {
				continue
			}
			align := c.a.Aux2
			if align <= 0 || align > 8 {
				align = 8
			}
			bs := c.sortedBounds()
			for i := 0; i+1 < len(bs); i++ {
				a, b := bs[i], bs[i+1]
				if !c.covered(a, b) {
					continue
				}
				if c.validSlice(a, b, align) {
					continue
				}
				// split into aligned power-of-two chunks
				for x := a; x < b; {
					sz := align
					for sz > 1 && (x%sz != 0 || x+sz > b) {
						sz /= 2
					}
					x += sz
					if x < b && !c.bounds[x] {
						c.bounds[x] = true
						changed = true
					}
				}
			}
		}
		if !changed {
			break
		}
	}
	for _, c := range cands {
		if !c.ok {
			continue
		}
		bs := c.sortedBounds()
		for i := 0; i+1 < len(bs); i++ {
			a, b := bs[i], bs[i+1]
			if !c.covered(a, b) {
				continue
			}
			t := intOfSize(b - a)
			if t == ir.Void {
				fail(c)
				break
			}
			// type from accesses exactly covering the slice
			st := ir.Void
			typed := true
			for _, x := range c.accs {
				if x.off == a && x.size == b-a {
					if st == ir.Void {
						st = x.t
					} else {
						if st != x.t {
							typed = false
						}
						st = canonicalSliceType(st, x.t)
					}
				}
			}
			if st == ir.Void {
				st, typed = t, false
			}
			if st == ir.I1 && !c.onlyExactI1(a) {
				st = ir.I8 // the byte may hold values other than 0/1
			}
			c.slices = append(c.slices, &sroaSlice{off: a, size: b - a, t: st, typed: typed})
		}
		if c.ok && len(c.slices) > sroaMaxSlices {
			fail(c)
		}
	}
	// strict: no untyped chunk may be copied to/from other memory
	if strict {
		for _, c := range cands {
			if !c.ok {
				continue
			}
			for _, s := range c.slices {
				if s.typed {
					continue
				}
				for _, r := range c.ext {
					if s.off < r[1] && r[0] < s.off+s.size {
						fail(c)
					}
				}
			}
		}
	}
	// linked copies need identical partitions over the copied ranges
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
				if s.off >= l.myOff && s.off+s.size <= l.myOff+l.n {
					if t := o.find(s.off - l.myOff + l.othOff); t == nil || t.size != s.size {
						fail(c)
						fail(o)
					}
				}
			}
		}
	}
	return !failed
}

// toBits converts a slice-typed value to an integer of the slice size.
func toBits(x *ir.Value, u *ir.Value) *ir.Value {
	switch x.Type {
	case ir.I1:
		return insertBefore(u, ir.OpZExt, ir.I8, x)
	case ir.F32, ir.F64, ir.Ptr:
		return insertBefore(u, ir.OpBitcast, intOfSize(x.Type.Size()), x)
	}
	return x
}

// fromBits converts an integer to type t of the same size.
func fromBits(x *ir.Value, t ir.Type, u *ir.Value) *ir.Value {
	switch t {
	case ir.I1:
		return insertBefore(u, ir.OpTrunc, ir.I1, x)
	case ir.F32, ir.F64, ir.Ptr:
		return insertBefore(u, ir.OpBitcast, t, x)
	}
	return x
}

func sroaRewrite(f *ir.Func, cands []*sroaCand, ptrs map[*ir.Value]sroaPtr, accs []*ir.Value, pun *bool) bool {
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
			ss := c.span(off, w.Type.Size())
			if len(ss) == 1 {
				ld := insertBefore(w, ir.OpLoad, ss[0].t, ss[0].alloca)
				w.BecomeCopy(convertTo(ld, w.Type, w))
				continue
			}
			// compose from several slices (little endian)
			it := intOfSize(w.Type.Size())
			var acc *ir.Value
			for _, s := range ss {
				x := toBits(insertBefore(w, ir.OpLoad, s.t, s.alloca), w)
				if x.Type != it {
					x = insertBefore(w, ir.OpZExt, it, x)
				}
				if sh := (s.off - off) * 8; sh > 0 {
					x = insertBefore(w, ir.OpShl, it, x, f.ConstInt(it, sh))
				}
				if acc == nil {
					acc = x
				} else {
					acc = insertBefore(w, ir.OpOr, it, acc, x)
				}
			}
			w.BecomeCopy(fromBits(acc, w.Type, w))
		case ir.OpStore:
			c, off, ok := cand(w.Args[0])
			if !ok {
				continue
			}
			val := w.Args[1]
			ss := c.span(off, val.Type.Size())
			if len(ss) == 1 {
				x := convertTo(val, ss[0].t, w)
				insertBefore(w, ir.OpStore, ir.Void, ss[0].alloca, x)
				killValue(w)
				continue
			}
			it := intOfSize(val.Type.Size())
			bits := toBits(val, w)
			for _, s := range ss {
				x := bits
				if sh := (s.off - off) * 8; sh > 0 {
					x = insertBefore(w, ir.OpLShr, it, x, f.ConstInt(it, sh))
				}
				if pt := intOfSize(s.size); pt != it {
					x = insertBefore(w, ir.OpTrunc, pt, x)
				}
				insertBefore(w, ir.OpStore, ir.Void, s.alloca, fromBits(x, s.t, w))
			}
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
						src := sc.find(soff + rel)
						ld := insertBefore(w, ir.OpLoad, src.t, src.alloca)
						val = convertTo(ld, s.t, w)
					} else {
						if !s.typed && pun != nil {
							*pun = true // untyped chunk read from other memory
						}
						val = insertBefore(w, ir.OpLoad, s.t, offPtr(w.Args[1], rel, w))
					}
					stores = append(stores, pend{s.alloca, val})
				}
			} else {
				for _, s := range sc.slices {
					if s.off < soff || s.off+s.size > soff+n {
						continue
					}
					if !s.typed && pun != nil {
						*pun = true // untyped chunk written to other memory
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
	// the old allocas and their PtrAdds die in DCE
	compact(f)
	CopyElim(f)
	DCE(f)
	Mem2Reg(f)
	return true
}
