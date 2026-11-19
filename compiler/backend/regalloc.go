package backend

import (
	"fmt"
	"math"
	"math/bits"

	"git.philab.io/ryan/bismuth/compiler/x86"
)

// Register allocation is iterated register coalescing (George & Appel)
// over the MIR: liveness analysis, an interference graph with precolored
// physical registers, conservative coalescing (Briggs for virtual pairs,
// George for precolored), spill cost = sum of 10^loopdepth over
// occurrences divided by degree, and spill code rewriting with a restart.
// Values live across calls interfere with all caller-saved registers and
// therefore end up in callee-saved registers (or memory).

// ---------------------------------------------------------------------------
// CFG helpers

func (mf *mfunc) computePreds() {
	for _, b := range mf.blocks {
		b.preds = b.preds[:0]
	}
	for _, b := range mf.blocks {
		for _, s := range b.succs() {
			s.preds = append(s.preds, b)
		}
	}
}

// computeLoopDepth sets mblock.depth from natural loops.
func (mf *mfunc) computeLoopDepth() {
	mf.computePreds()
	n := len(mf.blocks)
	idx := map[*mblock]int{}
	for i, b := range mf.blocks {
		idx[b] = i
		b.depth = 0
	}
	// RPO from entry
	visited := make([]bool, n)
	var post []int
	var dfs func(i int)
	dfs = func(i int) {
		visited[i] = true
		for _, s := range mf.blocks[i].succs() {
			if !visited[idx[s]] {
				dfs(idx[s])
			}
		}
		post = append(post, i)
	}
	dfs(0)
	rpoNum := make([]int, n)
	for i := range rpoNum {
		rpoNum[i] = -1
	}
	var rpo []int
	for i := len(post) - 1; i >= 0; i-- {
		rpoNum[post[i]] = len(rpo)
		rpo = append(rpo, post[i])
	}
	idom := make([]int, n)
	for i := range idom {
		idom[i] = -1
	}
	idom[0] = 0
	intersect := func(a, b int) int {
		for a != b {
			for rpoNum[a] > rpoNum[b] {
				a = idom[a]
			}
			for rpoNum[b] > rpoNum[a] {
				b = idom[b]
			}
		}
		return a
	}
	for changed := true; changed; {
		changed = false
		for _, i := range rpo[1:] {
			nd := -1
			for _, p := range mf.blocks[i].preds {
				pi := idx[p]
				if idom[pi] < 0 {
					continue
				}
				if nd < 0 {
					nd = pi
				} else {
					nd = intersect(pi, nd)
				}
			}
			if nd >= 0 && idom[i] != nd {
				idom[i] = nd
				changed = true
			}
		}
	}
	dominates := func(a, b int) bool {
		for {
			if a == b {
				return true
			}
			if b == 0 || idom[b] < 0 {
				return false
			}
			b = idom[b]
		}
	}
	bodies := map[int]map[int]bool{}
	for _, bi := range rpo {
		for _, s := range mf.blocks[bi].succs() {
			h := idx[s]
			if rpoNum[h] >= 0 && dominates(h, bi) {
				body := bodies[h]
				if body == nil {
					body = map[int]bool{h: true}
					bodies[h] = body
				}
				stack := []int{bi}
				for len(stack) > 0 {
					x := stack[len(stack)-1]
					stack = stack[:len(stack)-1]
					if body[x] {
						continue
					}
					body[x] = true
					for _, p := range mf.blocks[x].preds {
						if rpoNum[idx[p]] >= 0 {
							stack = append(stack, idx[p])
						}
					}
				}
			}
		}
	}
	for _, body := range bodies {
		for x := range body {
			mf.blocks[x].depth++
		}
	}
}

// ---------------------------------------------------------------------------
// Sets

type bitset []uint64

func newBitset(n int) bitset       { return make(bitset, (n+63)/64) }
func (s bitset) has(i int) bool    { return s[i>>6]&(1<<(uint(i)&63)) != 0 }
func (s bitset) add(i int)         { s[i>>6] |= 1 << (uint(i) & 63) }
func (s bitset) remove(i int)      { s[i>>6] &^= 1 << (uint(i) & 63) }
func (s bitset) copyFrom(o bitset) { copy(s, o) }
func (s bitset) forEach(fn func(i int)) {
	for w, x := range s {
		for x != 0 {
			t := x & -x
			fn(w*64 + bits.TrailingZeros64(x))
			x ^= t
		}
	}
}

// sparseSet supports O(1) add/remove/has and iteration over members.
type sparseSet struct {
	dense  []int32
	sparse []int32
}

func newSparseSet(n int) *sparseSet {
	return &sparseSet{sparse: make([]int32, n)}
}

func (s *sparseSet) has(i int) bool {
	p := s.sparse[i]
	return int(p) < len(s.dense) && s.dense[p] == int32(i)
}

func (s *sparseSet) add(i int) {
	if !s.has(i) {
		s.sparse[i] = int32(len(s.dense))
		s.dense = append(s.dense, int32(i))
	}
}

func (s *sparseSet) remove(i int) {
	if s.has(i) {
		p := s.sparse[i]
		last := s.dense[len(s.dense)-1]
		s.dense[p] = last
		s.sparse[last] = p
		s.dense = s.dense[:len(s.dense)-1]
	}
}

func (s *sparseSet) clear() { s.dense = s.dense[:0] }

// ---------------------------------------------------------------------------
// Liveness

type liveInfo struct {
	liveIn, liveOut []bitset
}

func (mf *mfunc) instRegs(in *inst) (uses, defs []vreg) {
	in.visitRegs(func(r *vreg, role int) {
		if mf.fixedReg(*r) {
			return
		}
		if role&roleUse != 0 {
			uses = append(uses, *r)
		}
		if role&roleDef != 0 {
			defs = append(defs, *r)
		}
	})
	return
}

func (mf *mfunc) termRegs(t *term) (uses, defs []vreg) {
	t.visitRegs(func(r *vreg, role int) {
		if role&roleUse != 0 {
			uses = append(uses, *r)
		}
		if role&roleDef != 0 {
			defs = append(defs, *r)
		}
	})
	return
}

func (mf *mfunc) liveness() *liveInfo {
	n := len(mf.class)
	nb := len(mf.blocks)
	li := &liveInfo{liveIn: make([]bitset, nb), liveOut: make([]bitset, nb)}
	gen := make([]bitset, nb)
	kill := make([]bitset, nb)
	for i, b := range mf.blocks {
		b.id = i
		g, k := newBitset(n), newBitset(n)
		see := func(uses, defs []vreg) {
			for _, u := range uses {
				if !k.has(int(u)) {
					g.add(int(u))
				}
			}
			for _, d := range defs {
				k.add(int(d))
			}
		}
		for _, in := range b.insts {
			see(mf.instRegs(in))
		}
		see(mf.termRegs(&b.term))
		gen[i], kill[i] = g, k
		li.liveIn[i] = newBitset(n)
		li.liveOut[i] = newBitset(n)
	}
	words := (n + 63) / 64
	for changed := true; changed; {
		changed = false
		for i := nb - 1; i >= 0; i-- {
			b := mf.blocks[i]
			out := li.liveOut[i]
			for _, s := range b.succs() {
				in := li.liveIn[s.id]
				for w := 0; w < words; w++ {
					out[w] |= in[w]
				}
			}
			in := li.liveIn[i]
			for w := 0; w < words; w++ {
				nw := gen[i][w] | (out[w] &^ kill[i][w])
				if nw != in[w] {
					in[w] = nw
					changed = true
				}
			}
		}
	}
	return li
}

// ---------------------------------------------------------------------------
// Iterated register coalescing

const (
	stPrecolored uint8 = iota
	stInitial
	stSimplify
	stFreeze
	stSpill
	stSpilled
	stCoalesced
	stColored
	stSelect
	stUnused
)

const (
	mvWorklist uint8 = iota
	mvActive
	mvCoalesced
	mvConstrained
	mvFrozen
)

type ircMove struct{ dst, src int32 }

type irc struct {
	mf       *mfunc
	n        int
	k        [2]int
	colors   [2][]int32 // allocation order per class
	adjList  [][]int32
	degree   []int32
	alias    []int32
	color    []int32
	state    []uint8
	wlPos    []int32
	moveList [][]int32
	moves    []ircMove
	mstate   []uint8
	cost     []float64
	adjBits  []uint64
	adjMap   map[uint64]struct{}

	simplifyWL, freezeWL, spillWL []int32
	worklistMoves                 []int32
	selectStack                   []int32
	spilled                       []int32
	mark                          []int32
	stamp                         int32
}

const infDegree = 1 << 30

func (a *irc) cls(i int32) regClass { return a.mf.class[i] }

func (a *irc) adjHas(u, v int32) bool {
	if a.adjBits != nil {
		if u > v {
			u, v = v, u
		}
		i := int(v)*(int(v)+1)/2 + int(u)
		return a.adjBits[i>>6]&(1<<(uint(i)&63)) != 0
	}
	_, ok := a.adjMap[uint64(u)<<32|uint64(uint32(v))]
	return ok
}

func (a *irc) adjAdd(u, v int32) {
	if a.adjBits != nil {
		if u > v {
			u, v = v, u
		}
		i := int(v)*(int(v)+1)/2 + int(u)
		a.adjBits[i>>6] |= 1 << (uint(i) & 63)
		return
	}
	a.adjMap[uint64(u)<<32|uint64(uint32(v))] = struct{}{}
	a.adjMap[uint64(v)<<32|uint64(uint32(u))] = struct{}{}
}

func (a *irc) addEdge(u, v int32) {
	cls := a.mf.class
	if u == v || cls[u] != cls[v] || a.adjHas(u, v) {
		return
	}
	a.adjAdd(u, v)
	if a.state[u] != stPrecolored {
		a.adjList[u] = append(a.adjList[u], v)
		a.degree[u]++
	}
	if a.state[v] != stPrecolored {
		a.adjList[v] = append(a.adjList[v], u)
		a.degree[v]++
	}
}

func (a *irc) K(i int32) int32 { return int32(a.k[a.cls(i)]) }

func (a *irc) wlAdd(list *[]int32, st uint8, i int32) {
	a.state[i] = st
	a.wlPos[i] = int32(len(*list))
	*list = append(*list, i)
}

func (a *irc) wlRemove(list *[]int32, i int32) {
	p := a.wlPos[i]
	l := *list
	last := l[len(l)-1]
	l[p] = last
	a.wlPos[last] = p
	*list = l[:len(l)-1]
}

func (a *irc) listFor(st uint8) *[]int32 {
	switch st {
	case stSimplify:
		return &a.simplifyWL
	case stFreeze:
		return &a.freezeWL
	case stSpill:
		return &a.spillWL
	}
	return nil
}

func (a *irc) moveTo(i int32, st uint8) {
	if l := a.listFor(a.state[i]); l != nil {
		a.wlRemove(l, i)
	}
	if l := a.listFor(st); l != nil {
		a.wlAdd(l, st, i)
	} else {
		a.state[i] = st
	}
}

func (a *irc) forAdjacent(n int32, fn func(m int32)) {
	for _, m := range a.adjList[n] {
		if s := a.state[m]; s != stSelect && s != stCoalesced {
			fn(m)
		}
	}
}

func (a *irc) moveRelated(n int32) bool {
	for _, m := range a.moveList[n] {
		if s := a.mstate[m]; s == mvActive || s == mvWorklist {
			return true
		}
	}
	return false
}

func (a *irc) enableMoves(n int32) {
	for _, m := range a.moveList[n] {
		if a.mstate[m] == mvActive {
			a.mstate[m] = mvWorklist
			a.worklistMoves = append(a.worklistMoves, m)
		}
	}
}

func (a *irc) decrementDegree(m int32) {
	if a.state[m] == stPrecolored {
		return
	}
	d := a.degree[m]
	a.degree[m]--
	if d == a.K(m) {
		a.enableMoves(m)
		a.forAdjacent(m, a.enableMoves)
		if a.state[m] == stSpill {
			if a.moveRelated(m) {
				a.moveTo(m, stFreeze)
			} else {
				a.moveTo(m, stSimplify)
			}
		}
	}
}

func (a *irc) getAlias(n int32) int32 {
	for a.state[n] == stCoalesced {
		n = a.alias[n]
	}
	return n
}

func (a *irc) addWorkList(u int32) {
	if a.state[u] != stPrecolored && !a.moveRelated(u) && a.degree[u] < a.K(u) && a.state[u] == stFreeze {
		a.moveTo(u, stSimplify)
	}
}

func (a *irc) ok(t, r int32) bool {
	return a.degree[t] < a.K(t) || a.state[t] == stPrecolored || a.adjHas(t, r)
}

// conservative is the Briggs test: the merged node has fewer than K
// neighbors of significant degree.
func (a *irc) conservative(u, v int32) bool {
	k := int32(0)
	K := a.K(u)
	a.stamp++
	st := a.stamp
	for _, x := range [2]int32{u, v} {
		for _, n := range a.adjList[x] {
			if s := a.state[n]; s == stSelect || s == stCoalesced || a.mark[n] == st {
				continue
			}
			a.mark[n] = st
			if a.state[n] == stPrecolored || a.degree[n] >= K {
				k++
				if k >= K {
					return false
				}
			}
		}
	}
	return true
}

func (a *irc) combine(u, v int32) {
	a.moveTo(v, stCoalesced)
	a.alias[v] = u
	a.moveList[u] = append(a.moveList[u], a.moveList[v]...)
	a.enableMoves(v)
	a.forAdjacent(v, func(t int32) {
		a.addEdge(t, u)
		a.decrementDegree(t)
	})
	if a.degree[u] >= a.K(u) && a.state[u] == stFreeze {
		a.moveTo(u, stSpill)
	}
}

func (a *irc) coalesce() {
	m := a.worklistMoves[len(a.worklistMoves)-1]
	a.worklistMoves = a.worklistMoves[:len(a.worklistMoves)-1]
	if a.mstate[m] != mvWorklist {
		return
	}
	x := a.getAlias(a.moves[m].dst)
	y := a.getAlias(a.moves[m].src)
	u, v := x, y
	if a.state[y] == stPrecolored {
		u, v = y, x
	}
	switch {
	case u == v:
		a.mstate[m] = mvCoalesced
		a.addWorkList(u)
	case a.state[v] == stPrecolored || a.adjHas(u, v):
		a.mstate[m] = mvConstrained
		a.addWorkList(u)
		a.addWorkList(v)
	default:
		okAll := false
		if a.state[u] == stPrecolored {
			okAll = true
			a.forAdjacent(v, func(t int32) {
				if okAll && !a.ok(t, u) {
					okAll = false
				}
			})
		} else {
			okAll = a.conservative(u, v)
		}
		if okAll {
			a.mstate[m] = mvCoalesced
			a.combine(u, v)
			a.addWorkList(u)
		} else {
			a.mstate[m] = mvActive
		}
	}
}

func (a *irc) freezeMoves(u int32) {
	for _, m := range a.moveList[u] {
		if s := a.mstate[m]; s != mvActive && s != mvWorklist {
			continue
		}
		x, y := a.moves[m].dst, a.moves[m].src
		var v int32
		if a.getAlias(y) == a.getAlias(u) {
			v = a.getAlias(x)
		} else {
			v = a.getAlias(y)
		}
		a.mstate[m] = mvFrozen
		if a.state[v] == stFreeze && !a.moveRelated(v) && a.degree[v] < a.K(v) {
			a.moveTo(v, stSimplify)
		}
	}
}

func (a *irc) freeze() {
	u := a.freezeWL[len(a.freezeWL)-1]
	a.moveTo(u, stSimplify)
	a.freezeMoves(u)
}

func (a *irc) simplify() {
	n := a.simplifyWL[len(a.simplifyWL)-1]
	a.wlRemove(&a.simplifyWL, n)
	a.state[n] = stSelect
	a.selectStack = append(a.selectStack, n)
	a.forAdjacent(n, a.decrementDegree)
}

func (a *irc) selectSpill() {
	best := int32(-1)
	bestCost := math.Inf(1)
	for _, n := range a.spillWL {
		c := a.cost[n] / float64(a.degree[n]+1)
		if a.mf.noSpill[n] {
			c = math.Inf(1)
		}
		if best < 0 || c < bestCost {
			best, bestCost = n, c
		}
	}
	a.moveTo(best, stSimplify)
	a.freezeMoves(best)
}

func (a *irc) assignColors() {
	for len(a.selectStack) > 0 {
		n := a.selectStack[len(a.selectStack)-1]
		a.selectStack = a.selectStack[:len(a.selectStack)-1]
		c := a.cls(n)
		var forbidden physRegs
		for _, w := range a.adjList[n] {
			w = a.getAlias(w)
			if s := a.state[w]; s == stColored || s == stPrecolored {
				forbidden[a.color[w]] = true
			}
		}
		chosen := int32(-1)
		// biased coloring: prefer a move partner's color
		for _, m := range a.moveList[n] {
			p := a.getAlias(a.moves[m].dst)
			if p == n {
				p = a.getAlias(a.moves[m].src)
			}
			if s := a.state[p]; (s == stColored || s == stPrecolored) && !forbidden[a.color[p]] && a.cls(p) == c {
				chosen = a.color[p]
				break
			}
		}
		if chosen < 0 {
			for _, col := range a.colors[c] {
				if !forbidden[col] {
					chosen = col
					break
				}
			}
		}
		if chosen < 0 {
			a.state[n] = stSpilled
			a.spilled = append(a.spilled, n)
		} else {
			a.state[n] = stColored
			a.color[n] = chosen
		}
	}
	for i := int32(firstVirt); i < int32(a.n); i++ {
		if a.state[i] == stCoalesced {
			a.color[i] = a.color[a.getAlias(i)]
		}
	}
}

// run performs one round of allocation. It returns the spilled nodes (nil
// on success, with a.color filled in).
func (a *irc) run(li *liveInfo, colors [2][]int32) []int32 {
	mf := a.mf
	n := len(mf.class)
	a.n = n
	a.colors = colors
	a.k = [2]int{len(colors[0]), len(colors[1])}
	a.adjList = make([][]int32, n)
	a.degree = make([]int32, n)
	a.alias = make([]int32, n)
	a.color = make([]int32, n)
	a.state = make([]uint8, n)
	a.wlPos = make([]int32, n)
	a.moveList = make([][]int32, n)
	a.cost = make([]float64, n)
	a.mark = make([]int32, n)
	a.stamp = 0
	a.moves = a.moves[:0]
	a.mstate = a.mstate[:0]
	a.simplifyWL, a.freezeWL, a.spillWL = nil, nil, nil
	a.worklistMoves, a.selectStack, a.spilled = nil, nil, nil
	if n <= 16384 {
		a.adjBits = make([]uint64, (n*(n+1)/2+63)/64)
		a.adjMap = nil
	} else {
		a.adjBits = nil
		a.adjMap = map[uint64]struct{}{}
	}
	for i := 0; i < n; i++ {
		a.color[i] = -1
		if i < int(firstVirt) {
			a.state[i] = stPrecolored
			a.color[i] = int32(i)
			a.degree[i] = infDegree
		} else {
			a.state[i] = stUnused
		}
	}
	// Build.
	live := newSparseSet(n)
	crossed := make([]bool, n)
	for bi, b := range mf.blocks {
		w := 1.0
		for d := 0; d < b.depth && d < 6; d++ {
			w *= 10
		}
		live.clear()
		li.liveOut[bi].forEach(func(i int) { live.add(i) })
		step := func(uses, defs []vreg, isMove bool, early bool, isCall bool) {
			for _, r := range uses {
				a.cost[r] += w
				if a.state[r] == stUnused {
					a.state[r] = stInitial
				}
			}
			for _, r := range defs {
				a.cost[r] += w
				if a.state[r] == stUnused {
					a.state[r] = stInitial
				}
			}
			if isMove {
				live.remove(int(uses[0]))
				m := int32(len(a.moves))
				a.moves = append(a.moves, ircMove{int32(defs[0]), int32(uses[0])})
				a.mstate = append(a.mstate, mvWorklist)
				a.moveList[defs[0]] = append(a.moveList[defs[0]], m)
				a.moveList[uses[0]] = append(a.moveList[uses[0]], m)
				a.worklistMoves = append(a.worklistMoves, m)
			}
			if isCall {
				// The clobbered registers interfere with every value live
				// across the call; add those edges once per value.
				for _, l := range live.dense {
					if l >= int32(firstVirt) && !crossed[l] {
						crossed[l] = true
						for _, d := range defs {
							a.addEdge(l, int32(d))
						}
					}
				}
				for _, d := range defs {
					live.remove(int(d))
				}
				defs = nil
			}
			for _, d := range defs {
				live.add(int(d))
			}
			for _, d := range defs {
				for _, l := range live.dense {
					a.addEdge(l, int32(d))
				}
			}
			if early {
				for _, d := range defs {
					for _, u := range uses {
						a.addEdge(int32(d), int32(u))
					}
				}
			}
			for _, d := range defs {
				live.remove(int(d))
			}
			for _, u := range uses {
				live.add(int(u))
			}
		}
		tu, td := mf.termRegs(&b.term)
		step(tu, td, false, b.term.kind == tSwitch, false)
		for i := len(b.insts) - 1; i >= 0; i-- {
			in := b.insts[i]
			u, d := mf.instRegs(in)
			isMove := in.op == mCopy && in.a.kind == oReg && in.b.kind == oReg && in.a.reg != in.b.reg
			step(u, d, isMove, in.early, in.op == mCall)
		}
	}
	// Make worklists.
	for i := int32(firstVirt); i < int32(n); i++ {
		if a.state[i] != stInitial {
			continue
		}
		switch {
		case a.degree[i] >= a.K(i):
			a.wlAdd(&a.spillWL, stSpill, i)
		case a.moveRelated(i):
			a.wlAdd(&a.freezeWL, stFreeze, i)
		default:
			a.wlAdd(&a.simplifyWL, stSimplify, i)
		}
	}
	for {
		switch {
		case len(a.simplifyWL) > 0:
			a.simplify()
		case len(a.worklistMoves) > 0:
			a.coalesce()
		case len(a.freezeWL) > 0:
			a.freeze()
		case len(a.spillWL) > 0:
			a.selectSpill()
		default:
			a.assignColors()
			return a.spilled
		}
	}
}

// rewriteSpills inserts loads/stores for spilled vregs.
func (mf *mfunc) rewriteSpills(spilled []int32) {
	slotOf := map[vreg]int{}
	for _, s := range spilled {
		slotOf[vreg(s)] = mf.newSlot(8, 8)
		if mf.dbgVars != nil {
			mf.dbgVars.spill[vreg(s)] = slotOf[vreg(s)]
		}
	}
	for _, b := range mf.blocks {
		var out []*inst
		for _, in := range b.insts {
			// direct memory forms for copies
			if in.op == mCopy {
				_, sd := slotOf[in.a.reg]
				_, ss := slotOf[in.b.reg]
				switch {
				case sd && !ss:
					out = append(out, &inst{op: mMov, sz: 8, a: slotOp(slotOf[in.a.reg], 0), b: in.b, pos: in.pos})
					continue
				case ss && !sd:
					out = append(out, &inst{op: mMov, sz: 8, a: in.a, b: slotOp(slotOf[in.b.reg], 0), pos: in.pos})
					continue
				}
			}
			// use a spilled source directly as a memory operand where possible
			if in.b.kind == oReg {
				if slot, ok := slotOf[in.b.reg]; ok && canFoldSpill(in) && !regIn(in.a, in.b.reg) && !inList(in.uses, in.b.reg) {
					in.b = slotOp(slot, 0)
				}
			}
			var pre, post []*inst
			temps := map[vreg]vreg{}
			in.visitRegs(func(r *vreg, role int) {
				slot, ok := slotOf[*r]
				if !ok {
					return
				}
				orig := *r
				t, seen := temps[orig]
				if !seen {
					t = mf.newVreg(mf.classOf(orig))
					mf.noSpill[t] = true
					temps[orig] = t
				}
				*r = t
				if role&roleUse != 0 && !hasLoad(pre, t) {
					pre = append(pre, &inst{op: mMov, sz: 8, a: regOp(t), b: slotOp(slot, 0), pos: in.pos})
				}
				if role&roleDef != 0 && !hasStore(post, t) {
					post = append(post, &inst{op: mMov, sz: 8, a: slotOp(slot, 0), b: regOp(t), pos: in.pos})
				}
			})
			out = append(out, pre...)
			out = append(out, in)
			out = append(out, post...)
		}
		var pre []*inst
		temps := map[vreg]vreg{}
		b.term.visitRegs(func(r *vreg, role int) {
			slot, ok := slotOf[*r]
			if !ok {
				return
			}
			if role&roleDef != 0 {
				panic(fmt.Sprintf("backend: spilled terminator def %v", *r))
			}
			t, seen := temps[*r]
			if !seen {
				t = mf.newVreg(mf.classOf(*r))
				mf.noSpill[t] = true
				temps[*r] = t
				pre = append(pre, &inst{op: mMov, sz: 8, a: regOp(t), b: slotOp(slot, 0)})
			}
			*r = t
		})
		out = append(out, pre...)
		b.insts = out
	}
}

// canFoldSpill reports whether operand b of in may be an 8-byte stack slot.
func canFoldSpill(in *inst) bool {
	switch in.op {
	case mALU, mImul2, mCmov:
		return in.a.kind == oReg
	case mMov:
		return in.a.kind == oReg && in.sz <= 8
	case mMovzx, mMovsx, mCvtsi2s, mCvtts2si, mSSEDef:
		return true
	case mSSE:
		switch in.sse {
		case x86.ADDSS, x86.ADDSD, x86.SUBSS, x86.SUBSD, x86.MULSS, x86.MULSD, x86.DIVSS, x86.DIVSD,
			x86.MINSS, x86.MINSD, x86.MAXSS, x86.MAXSD, x86.UCOMISS, x86.UCOMISD:
			return true
		}
	}
	return false
}

func regIn(o opnd, r vreg) bool {
	return o.kind == oReg && o.reg == r || o.kind == oMem && (o.base == r || o.index == r)
}

func inList(l []vreg, r vreg) bool {
	for _, x := range l {
		if x == r {
			return true
		}
	}
	return false
}

func hasLoad(l []*inst, t vreg) bool {
	for _, in := range l {
		if in.a.kind == oReg && in.a.reg == t {
			return true
		}
	}
	return false
}

func hasStore(l []*inst, t vreg) bool {
	for _, in := range l {
		if in.b.kind == oReg && in.b.reg == t {
			return true
		}
	}
	return false
}

// allocate runs register allocation to completion and rewrites all
// registers to physical ones. It returns the set of used physical registers.
func (mf *mfunc) allocate(framePointer bool) (physRegs, error) {
	mf.computeLoopDepth()
	var colors [2][]int32
	fallback := [2]int32{int32(x86.R11), int32(x86.X15)}
	if mf.arm64 {
		colors = a64Colors(framePointer)
		fallback = a64Fallback
	} else {
		order := []x86.Reg{x86.RAX, x86.RCX, x86.RDX, x86.RSI, x86.RDI, x86.R8, x86.R9, x86.R10, x86.R11,
			x86.RBX, x86.R12, x86.R13, x86.R14, x86.R15}
		if !framePointer {
			order = append(order, x86.RBP)
		}
		for _, r := range order {
			colors[0] = append(colors[0], int32(r))
		}
		for i := 0; i < 16; i++ {
			colors[1] = append(colors[1], int32(x86.X0)+int32(i))
		}
	}
	var a irc
	a.mf = mf
	var used physRegs
	for round := 0; ; round++ {
		if round > 30 {
			return used, fmt.Errorf("backend: register allocation did not converge in %s", mf.name)
		}
		li := mf.liveness()
		spilled := a.run(li, colors)
		mf.raRounds++
		if len(spilled) == 0 {
			break
		}
		mf.rewriteSpills(spilled)
	}
	if mf.dbgVars != nil {
		mf.dbgVars.allocated(a.color)
	}
	// Rewrite to physical registers.
	assign := func(r *vreg, role int) {
		if mf.fixedReg(*r) || *r < 0 {
			return
		}
		c := a.color[*r]
		if c < 0 {
			// never live (e.g. dead definition without interference info)
			c = fallback[mf.classOf(*r)]
		}
		*r = vreg(c)
		used[c] = true
	}
	for _, b := range mf.blocks {
		var out []*inst
		for _, in := range b.insts {
			in.visitRegs(assign)
			if in.op == mCopy && in.a.reg == in.b.reg {
				continue
			}
			out = append(out, in)
		}
		b.insts = out
		b.term.visitRegs(assign)
	}
	return used, nil
}
