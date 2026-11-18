package ir

import "sort"

// ---------------------------------------------------------------------------
// Orders

// Postorder returns the blocks reachable from the entry in postorder.
func (f *Func) Postorder() []*Block {
	seen := make([]bool, f.NumBlocks())
	var order []*Block
	type frame struct {
		b *Block
		i int
	}
	stack := []frame{{f.Entry(), 0}}
	seen[f.Entry().ID] = true
	for len(stack) > 0 {
		top := &stack[len(stack)-1]
		if top.i < len(top.b.Succs) {
			s := top.b.Succs[top.i]
			top.i++
			if !seen[s.ID] {
				seen[s.ID] = true
				stack = append(stack, frame{s, 0})
			}
			continue
		}
		order = append(order, top.b)
		stack = stack[:len(stack)-1]
	}
	return order
}

// RPO returns the reachable blocks in reverse postorder.
func (f *Func) RPO() []*Block {
	po := f.Postorder()
	for i, j := 0, len(po)-1; i < j; i, j = i+1, j-1 {
		po[i], po[j] = po[j], po[i]
	}
	return po
}

// ---------------------------------------------------------------------------
// Dominators

// DomTree is a dominator (or post-dominator) tree. Side tables are indexed
// by Block.ID and are valid for the blocks that existed when it was built.
type DomTree struct {
	f        *Func
	post     bool
	idom     []*Block
	children [][]*Block
	pre, end []int32  // DFS interval numbering for O(1) dominance queries
	order    []*Block // RPO (or reverse post-dominator order)
	reach    []bool
}

// Dominators computes the dominator tree with the Cooper-Harvey-Kennedy
// algorithm. Unreachable blocks have no idom and are dominated by nothing.
func (f *Func) Dominators() *DomTree {
	rpo := f.RPO()
	return buildDom(f, rpo, func(b *Block) []*Block { return b.Preds }, false, []*Block{f.Entry()})
}

// PostDominators computes the post-dominator tree. Exit blocks (Ret,
// Unreachable) are children of a virtual root; IPostDom of an exit is nil.
// Blocks that cannot reach an exit (infinite loops) are not covered.
func (f *Func) PostDominators() *DomTree {
	// reverse CFG postorder from all exits
	n := f.NumBlocks()
	seen := make([]bool, n)
	var po []*Block
	var exits []*Block
	for _, b := range f.Blocks {
		if len(b.Succs) == 0 {
			exits = append(exits, b)
		}
	}
	var visit func(b *Block)
	visit = func(b *Block) {
		seen[b.ID] = true
		for _, p := range b.Preds {
			if !seen[p.ID] {
				visit(p)
			}
		}
		po = append(po, b)
	}
	for _, e := range exits {
		if !seen[e.ID] {
			visit(e)
		}
	}
	for i, j := 0, len(po)-1; i < j; i, j = i+1, j-1 {
		po[i], po[j] = po[j], po[i]
	}
	// po is now in reverse postorder of the reverse CFG, but multiple roots:
	// put exits first so they are processed as roots.
	return buildDom(f, po, func(b *Block) []*Block { return b.Succs }, true, exits)
}

func buildDom(f *Func, order []*Block, preds func(*Block) []*Block, post bool, roots []*Block) *DomTree {
	n := f.NumBlocks()
	d := &DomTree{f: f, post: post, idom: make([]*Block, n), children: make([][]*Block, n),
		pre: make([]int32, n), end: make([]int32, n), order: order, reach: make([]bool, n)}
	num := make([]int, n)
	for i := range num {
		num[i] = -1
	}
	for i, b := range order {
		num[b.ID] = i
		d.reach[b.ID] = true
	}
	isRoot := make([]bool, n)
	// virtual root: index -1 (represented by a sentinel: idom = self for roots)
	for _, r := range roots {
		isRoot[r.ID] = true
	}
	idx := make([]int, n) // idom as order index; -2 undefined; -1 virtual root
	for i := range idx {
		idx[i] = -2
	}
	for _, r := range roots {
		if num[r.ID] >= 0 {
			idx[num[r.ID]] = -1
		}
	}
	intersect := func(a, b int) int {
		for a != b {
			if a == -1 || b == -1 {
				return -1
			}
			for a > b {
				a = idx[a]
				if a == -1 {
					return -1
				}
			}
			for b > a {
				b = idx[b]
				if b == -1 {
					return -1
				}
			}
		}
		return a
	}
	changed := true
	for changed {
		changed = false
		for i, b := range order {
			if isRoot[b.ID] {
				continue
			}
			nd := -2
			for _, p := range preds(b) {
				pi := num[p.ID]
				if pi < 0 || idx[pi] == -2 {
					continue
				}
				if nd == -2 {
					nd = pi
				} else {
					nd = intersect(pi, nd)
				}
			}
			if nd != -2 && idx[i] != nd {
				idx[i] = nd
				changed = true
			}
		}
	}
	for i, b := range order {
		if idx[i] >= 0 {
			p := order[idx[i]]
			d.idom[b.ID] = p
			d.children[p.ID] = append(d.children[p.ID], b)
		}
	}
	// DFS numbering
	var cnt int32
	var dfs func(b *Block)
	dfs = func(b *Block) {
		d.pre[b.ID] = cnt
		cnt++
		for _, c := range d.children[b.ID] {
			dfs(c)
		}
		d.end[b.ID] = cnt
	}
	for i, b := range order {
		if idx[i] == -1 {
			dfs(b)
		}
	}
	return d
}

// Idom returns the immediate dominator of b (nil for the entry / roots /
// unreachable blocks).
func (d *DomTree) Idom(b *Block) *Block {
	if b.ID >= len(d.idom) {
		return nil
	}
	return d.idom[b.ID]
}

// Children returns the blocks immediately dominated by b.
func (d *DomTree) Children(b *Block) []*Block {
	if b.ID >= len(d.children) {
		return nil
	}
	return d.children[b.ID]
}

// Reachable reports whether b was reachable when the tree was built.
func (d *DomTree) Reachable(b *Block) bool { return b.ID < len(d.reach) && d.reach[b.ID] }

// Dominates reports whether a dominates b (reflexive).
func (d *DomTree) Dominates(a, b *Block) bool {
	if !d.Reachable(a) || !d.Reachable(b) {
		return false
	}
	return d.pre[a.ID] <= d.pre[b.ID] && d.end[b.ID] <= d.end[a.ID]
}

// StrictlyDominates reports whether a dominates b and a != b.
func (d *DomTree) StrictlyDominates(a, b *Block) bool { return a != b && d.Dominates(a, b) }

// Order returns the blocks in the order the tree was built from (RPO for
// dominators).
func (d *DomTree) Order() []*Block { return d.order }

// PreorderDFS returns the tree's blocks in dominator-tree preorder.
func (d *DomTree) Preorder() []*Block {
	var out []*Block
	var walk func(b *Block)
	walk = func(b *Block) {
		out = append(out, b)
		for _, c := range d.children[b.ID] {
			walk(c)
		}
	}
	for _, b := range d.order {
		if d.idom[b.ID] == nil {
			walk(b)
		}
	}
	return out
}

// ValueDominates reports whether the definition of a dominates the point
// just before value u (u must be placed in a block). Phi uses should be
// checked against the end of the corresponding predecessor instead.
func (d *DomTree) ValueDominates(a, u *Value) bool {
	if a.Block == u.Block {
		for _, v := range a.Block.Values {
			if v == a {
				return true
			}
			if v == u {
				return false
			}
		}
		return false
	}
	return d.Dominates(a.Block, u.Block)
}

// Frontiers returns the dominance frontier of each block, indexed by ID.
func (d *DomTree) Frontiers() [][]*Block {
	n := d.f.NumBlocks()
	df := make([][]*Block, n)
	in := func(s []*Block, b *Block) bool {
		for _, x := range s {
			if x == b {
				return true
			}
		}
		return false
	}
	for _, b := range d.order {
		ps := b.Preds
		if d.post {
			ps = b.Succs
		}
		if len(ps) < 2 {
			continue
		}
		for _, p := range ps {
			if !d.Reachable(p) {
				continue
			}
			for r := p; r != nil && r != d.idom[b.ID]; r = d.idom[r.ID] {
				if !in(df[r.ID], b) {
					df[r.ID] = append(df[r.ID], b)
				}
				if r == d.idom[r.ID] {
					break
				}
			}
		}
	}
	return df
}

// ---------------------------------------------------------------------------
// Loops

// Loop is a natural loop.
type Loop struct {
	Header   *Block
	Blocks   []*Block // all blocks, header first
	Parent   *Loop
	Children []*Loop
	Depth    int // 1 for outermost loops
	in       map[*Block]bool
}

// Contains reports whether b is in the loop (including nested loops).
func (l *Loop) Contains(b *Block) bool { return l.in[b] }

// Latches returns the in-loop predecessors of the header.
func (l *Loop) Latches() []*Block {
	var out []*Block
	for _, p := range l.Header.Preds {
		if l.in[p] {
			out = append(out, p)
		}
	}
	return out
}

// Preheader returns the unique out-of-loop predecessor of the header if it
// has the header as its only successor, else nil.
func (l *Loop) Preheader() *Block {
	var ph *Block
	for _, p := range l.Header.Preds {
		if l.in[p] {
			continue
		}
		if ph != nil && ph != p {
			return nil
		}
		ph = p
	}
	if ph == nil || len(ph.Succs) != 1 {
		return nil
	}
	return ph
}

// ExitBlocks returns the distinct out-of-loop successors of loop blocks.
func (l *Loop) ExitBlocks() []*Block {
	var out []*Block
	seen := map[*Block]bool{}
	for _, b := range l.Blocks {
		for _, s := range b.Succs {
			if !l.in[s] && !seen[s] {
				seen[s] = true
				out = append(out, s)
			}
		}
	}
	return out
}

// ExitingBlocks returns the loop blocks with a successor outside the loop.
func (l *Loop) ExitingBlocks() []*Block {
	var out []*Block
	for _, b := range l.Blocks {
		for _, s := range b.Succs {
			if !l.in[s] {
				out = append(out, b)
				break
			}
		}
	}
	return out
}

// LoopForest holds the natural loops of a function.
type LoopForest struct {
	Loops     []*Loop // innermost loops come before their parents
	innermost []*Loop // by block ID
}

// LoopOf returns the innermost loop containing b, or nil.
func (lf *LoopForest) LoopOf(b *Block) *Loop {
	if b.ID >= len(lf.innermost) {
		return nil
	}
	return lf.innermost[b.ID]
}

// Depth returns the loop nesting depth of b (0 outside loops).
func (lf *LoopForest) Depth(b *Block) int {
	if l := lf.LoopOf(b); l != nil {
		return l.Depth
	}
	return 0
}

// Loops finds the natural loops (back edges whose target dominates the
// source). Back edges to the same header are merged into one loop.
// Irreducible cycles are not reported.
func (f *Func) Loops(d *DomTree) *LoopForest {
	lf := &LoopForest{innermost: make([]*Loop, f.NumBlocks())}
	byHeader := map[*Block]*Loop{}
	var headers []*Block
	for _, h := range d.order {
		for _, p := range h.Preds {
			if d.Dominates(h, p) {
				l := byHeader[h]
				if l == nil {
					l = &Loop{Header: h, in: map[*Block]bool{h: true}, Blocks: []*Block{h}}
					byHeader[h] = l
					headers = append(headers, h)
				}
				// walk backwards from p
				stack := []*Block{p}
				for len(stack) > 0 {
					b := stack[len(stack)-1]
					stack = stack[:len(stack)-1]
					if l.in[b] || !d.Reachable(b) {
						continue
					}
					l.in[b] = true
					l.Blocks = append(l.Blocks, b)
					stack = append(stack, b.Preds...)
				}
			}
		}
	}
	loops := make([]*Loop, 0, len(headers))
	for _, h := range headers {
		loops = append(loops, byHeader[h])
	}
	// sort by size so inner loops (smaller) come first
	sort.SliceStable(loops, func(i, j int) bool { return len(loops[i].Blocks) < len(loops[j].Blocks) })
	for i, l := range loops {
		for _, o := range loops[i+1:] {
			if o.in[l.Header] && o != l {
				l.Parent = o
				o.Children = append(o.Children, l)
				break
			}
		}
		for _, b := range l.Blocks {
			if lf.innermost[b.ID] == nil {
				lf.innermost[b.ID] = l
			}
		}
	}
	var setDepth func(l *Loop, dep int)
	setDepth = func(l *Loop, dep int) {
		l.Depth = dep
		for _, c := range l.Children {
			setDepth(c, dep+1)
		}
	}
	for _, l := range loops {
		if l.Parent == nil {
			setDepth(l, 1)
		}
	}
	lf.Loops = loops
	return lf
}

// ---------------------------------------------------------------------------
// Def-use

// UseInfo lists, for every value, the values using it as an argument and
// the blocks using it as a control. A value appears once per use.
type UseInfo struct {
	vals [][]*Value
	ctrl [][]*Block
}

// Users computes use lists for the function's current state.
func (f *Func) Users() *UseInfo {
	n := f.NumValues()
	u := &UseInfo{vals: make([][]*Value, n), ctrl: make([][]*Block, n)}
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			for _, a := range v.Args {
				u.vals[a.ID] = append(u.vals[a.ID], v)
			}
		}
		for _, c := range b.Controls {
			u.ctrl[c.ID] = append(u.ctrl[c.ID], b)
		}
	}
	return u
}

// ValueUsers returns the values using v (once per argument slot).
func (u *UseInfo) ValueUsers(v *Value) []*Value {
	if v.ID >= len(u.vals) {
		return nil
	}
	return u.vals[v.ID]
}

// ControlUsers returns the blocks using v as a control.
func (u *UseInfo) ControlUsers(v *Value) []*Block {
	if v.ID >= len(u.ctrl) {
		return nil
	}
	return u.ctrl[v.ID]
}

// ReplaceUses rewrites every use of old (args and controls) to nw and
// returns how many uses were rewritten.
func (f *Func) ReplaceUses(old, nw *Value) int {
	n := 0
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			for i, a := range v.Args {
				if a == old {
					v.SetArg(i, nw)
					n++
				}
			}
		}
		for i, c := range b.Controls {
			if c == old {
				old.Uses--
				b.Controls[i] = nw
				nw.Uses++
				n++
			}
		}
	}
	return n
}

// ---------------------------------------------------------------------------
// CFG edits

// SplitEdge inserts a new empty Plain block on the edge b -> b.Succs[i] and
// returns it. Phi arguments in the successor keep their position.
func (f *Func) SplitEdge(b *Block, i int) *Block {
	s := b.Succs[i]
	j := b.EdgePredIndex(i)
	n := f.NewBlock(BlockPlain)
	b.Succs[i] = n
	n.Preds = append(n.Preds, b)
	n.Succs = append(n.Succs, s)
	s.Preds[j] = n
	return n
}

// SplitCriticalEdges splits every edge from a block with several successors
// to a block with several predecessors. It returns the number of splits.
func (f *Func) SplitCriticalEdges() int {
	n := 0
	blocks := append([]*Block(nil), f.Blocks...)
	for _, b := range blocks {
		if len(b.Succs) < 2 {
			continue
		}
		for i, s := range b.Succs {
			if len(s.Preds) > 1 {
				f.SplitEdge(b, i)
				n++
			}
		}
	}
	return n
}

// SplitPreds creates a new block N that receives the edges from the given
// predecessors of b (each must be a pred of b) and jumps to b. Phis of b get
// a single argument for N; where the moved arguments differ a new phi is
// created in N. Returns N.
func (f *Func) SplitPreds(b *Block, preds []*Block) *Block {
	n := f.NewBlock(BlockPlain)
	move := map[*Block]int{}
	for _, p := range preds {
		move[p]++
	}
	var idxs []int
	for j, p := range b.Preds {
		if move[p] > 0 {
			move[p]--
			idxs = append(idxs, j)
		}
	}
	// new phis in n
	for _, phi := range b.Phis() {
		var args []*Value
		same := true
		for _, j := range idxs {
			args = append(args, phi.Args[j])
			if phi.Args[j] != phi.Args[idxs[0]] {
				same = false
			}
		}
		var nv *Value
		if same {
			nv = args[0]
		} else {
			nv = f.NewValue(OpPhi, phi.Type, args...)
			n.InsertAt(n.NumPhis(), nv)
		}
		// replace first moved arg with nv, drop the others (from the back)
		phi.SetArg(idxs[0], nv)
	}
	// rewire: n gets the moved preds in order. The k-th occurrence of p in
	// b.Preds corresponds to the k-th occurrence of b in p.Succs; compute
	// all positions before editing.
	type redirect struct {
		p *Block
		k int
	}
	var reds []redirect
	for _, j := range idxs {
		p := b.Preds[j]
		occ := 0
		for k := 0; k < j; k++ {
			if b.Preds[k] == p {
				occ++
			}
		}
		for k, s := range p.Succs {
			if s == b {
				if occ == 0 {
					reds = append(reds, redirect{p, k})
					break
				}
				occ--
			}
		}
		n.Preds = append(n.Preds, p)
	}
	for _, r := range reds {
		r.p.Succs[r.k] = n
	}
	b.Preds[idxs[0]] = n
	for k := len(idxs) - 1; k >= 1; k-- {
		b.RemovePred(idxs[k])
	}
	n.Succs = append(n.Succs, b)
	return n
}
