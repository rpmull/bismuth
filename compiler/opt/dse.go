package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// DSE removes stores that are overwritten before being read, stores into
// non-escaping allocas that are never read afterwards, stores that write
// back a value just loaded from the same location, and whole allocas that
// are only written.
func DSE(c *Ctx, f *ir.Func) bool {
	RemoveUnreachable(f)
	CopyElim(f)
	ai := newAliasInfo(c, f)
	changed := deadAllocas(f, ai)
	if changed {
		ai = newAliasInfo(c, f)
	}
	for _, b := range f.Blocks {
		for i := 0; i < len(b.Values); i++ {
			s := b.Values[i]
			if s.Block != b {
				continue
			}
			var l memLoc
			switch s.Op {
			case ir.OpStore:
				l = ai.typedLoc(s.Args[0], s.Args[1].Type)
				// store of a value just loaded from the same place
				if ld := s.Args[1]; ld.Op == ir.OpLoad && ld.Block == b && mustEqual(ai.loc(ld.Args[0], ld.Type.Size()), l) {
					clean := true
					for _, w := range b.Values[ld.Index()+1 : i] {
						if w.Block == b && ai.writes(w, l) {
							clean = false
							break
						}
					}
					if clean {
						killValue(s)
						changed = true
						continue
					}
				}
			case ir.OpMemset, ir.OpMemcpy, ir.OpMemmove:
				l, _ = ai.writeLoc(s)
				if l.size < 0 {
					continue
				}
				if l.size == 0 {
					killValue(s)
					changed = true
					continue
				}
			default:
				continue
			}
			if storeIsDead(ai, s, l) {
				killValue(s)
				changed = true
			}
		}
	}
	if changed {
		compact(f)
		DCE(f)
	}
	return changed
}

// storeIsDead scans forward from s along the unique path for an
// overwriting store before any possible read.
func storeIsDead(ai *aliasInfo, s *ir.Value, l memLoc) bool {
	b := s.Block
	i := s.Index() + 1
	visited := map[*ir.Block]bool{}
	for steps := 0; steps < 1000; {
		for ; i < len(b.Values); i++ {
			steps++
			w := b.Values[i]
			if w.Block != b {
				continue
			}
			if ai.reads(w, l) {
				return false
			}
			if wl, ok := ai.writeLoc(w); ok && mustCover(wl, l) && w.Op != ir.OpAtomicAdd && w.Op != ir.OpAtomicCAS && w.Op != ir.OpAtomicXchg {
				return true
			}
		}
		switch b.Kind {
		case ir.BlockRet, ir.BlockUnreachable:
			// stack slots die at return (an escaped one could only have
			// been read by a call, which the scan above checked)
			return l.base.Op == ir.OpAlloca
		case ir.BlockPlain:
			n := b.Succs[0]
			if len(n.Preds) != 1 || visited[n] {
				return false
			}
			visited[n] = true
			b, i = n, 0
		default:
			return false
		}
	}
	return false
}

// deadAllocas removes non-escaping allocas that are never read.
func deadAllocas(f *ir.Func, ai *aliasInfo) bool {
	u := f.Users()
	changed := false
	for _, a := range f.Entry().Values {
		if a.Op != ir.OpAlloca || !ai.nonEscapingAlloca(a) {
			continue
		}
		var writes []*ir.Value
		ok := true
		var walk func(p *ir.Value)
		walk = func(p *ir.Value) {
			for _, w := range u.ValueUsers(p) {
				if !ok {
					return
				}
				if w.Block == nil {
					continue // already deleted (the use lists are not updated)
				}
				switch w.Op {
				case ir.OpPtrAdd, ir.OpCopy:
					walk(w)
				case ir.OpStore, ir.OpMemset:
					if w.Args[0] == p {
						writes = append(writes, w)
					} else {
						ok = false
					}
				case ir.OpMemcpy, ir.OpMemmove:
					if w.Args[0] == p && w.Args[1] != p {
						writes = append(writes, w)
					} else {
						ok = false
					}
				default:
					ok = false
				}
			}
		}
		walk(a)
		if !ok {
			continue
		}
		for _, w := range writes {
			if w.Block != nil {
				killValue(w)
				changed = true
			}
		}
	}
	if changed {
		compact(f)
	}
	return changed
}
