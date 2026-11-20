package opt

import (
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// ---------------------------------------------------------------------------
// Function attributes

// ComputeAttrs infers NoWrite/NoRead/NoReturn/Terminate for every defined
// function (fixed point over the call graph).
func (c *Ctx) ComputeAttrs() {
	c.Refresh()
	attrs := map[string]*FuncAttrs{}
	var fs []*ir.Func
	for _, f := range c.M.Funcs {
		if defined(f) {
			a := &FuncAttrs{NoWrite: true, NoRead: true, NoIO: true, NoReturn: f.NoReturn}
			hasRet := false
			for _, b := range f.Blocks {
				if b.Kind == ir.BlockRet {
					hasRet = true
				}
			}
			if !hasRet {
				a.NoReturn = true
			}
			attrs[f.Name] = a
			fs = append(fs, f)
		}
	}
	c.attrs = attrs
	c.nocap = nil // recomputed below, after the attributes
	importAttr := func(name string) (nw, nr, nio, term bool) {
		f := c.funcs[name]
		if f == nil || f.Linkage != ir.LinkImport {
			return false, false, false, false
		}
		nw, nr, nio = libcNoWrite[name], libcNoRead[name], libcNoIO[name]
		term = nio && !f.NoReturn
		return
	}
	cyclic := map[string]bool{}
	for _, f := range fs {
		cyclic[f.Name] = hasCycle(f)
	}
	ais := map[*ir.Func]*aliasInfo{}
	for _, f := range fs {
		ais[f] = newAliasInfo(c, f)
	}
	for changed := true; changed; {
		changed = false
		for _, f := range fs {
			a := attrs[f.Name]
			ai := ais[f]
			nw, nr, nio, term := true, true, true, !cyclic[f.Name]
			for _, b := range f.Blocks {
				for _, v := range b.Values {
					switch v.Op {
					case ir.OpCall:
						if ca := attrs[v.Sym]; ca != nil {
							nw = nw && ca.NoWrite
							nr = nr && ca.NoRead
							nio = nio && ca.NoIO
							term = term && ca.Terminate
						} else {
							w, r, io, t := importAttr(v.Sym)
							nw, nr, nio, term = nw && w, nr && r, nio && io, term && t
						}
					case ir.OpCallInd, ir.OpFence:
						nw, nr, nio, term = false, false, false, false
					case ir.OpAtomicLoad, ir.OpAtomicStore, ir.OpAtomicAdd, ir.OpAtomicXchg, ir.OpAtomicCAS:
						nio = false // synchronization is observable
					default:
						if wl, ok := ai.writeLoc(v); ok && !ai.nonEscapingAlloca(wl.base) {
							nw = false
						}
						if v.Op == ir.OpLoad || v.Op == ir.OpAtomicLoad || v.Op == ir.OpMemcpy || v.Op == ir.OpMemmove ||
							v.Op == ir.OpAtomicAdd || v.Op == ir.OpAtomicXchg || v.Op == ir.OpAtomicCAS {
							p := v.Args[0]
							if v.Op == ir.OpMemcpy || v.Op == ir.OpMemmove {
								p = v.Args[1]
							}
							base, _, _ := memBase(p)
							if !ai.nonEscapingAlloca(base) && !ai.roGlobal(base) {
								nr = false
							}
						}
					}
				}
			}
			// NoWrite/NoRead/NoIO only decrease; Terminate only increases
			nw = nw && a.NoWrite
			nr = nr && a.NoRead
			nio = nio && a.NoIO
			term = term || a.Terminate
			if a.NoWrite != nw || a.NoRead != nr || a.NoIO != nio || a.Terminate != term {
				a.NoWrite, a.NoRead, a.NoIO, a.Terminate = nw, nr, nio, term
				changed = true
			}
		}
	}
	// Terminate was computed optimistically for NoWrite/NoRead but
	// pessimistically from false; recursion keeps it false.
	for _, a := range attrs {
		if a.NoReturn {
			a.Terminate = false
		}
	}
	c.computeNoCapture(fs)
}

func hasCycle(f *ir.Func) bool {
	state := make([]uint8, f.NumBlocks())
	var visit func(b *ir.Block) bool
	visit = func(b *ir.Block) bool {
		state[b.ID] = 1
		for _, s := range b.Succs {
			if state[s.ID] == 1 {
				return true
			}
			if state[s.ID] == 0 && visit(s) {
				return true
			}
		}
		state[b.ID] = 2
		return false
	}
	return visit(f.Entry())
}

// ---------------------------------------------------------------------------
// Devirtualization

// Devirt turns indirect calls through a known function address into
// direct calls.
func Devirt(c *Ctx, f *ir.Func) bool {
	CopyElim(f)
	changed := false
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op != ir.OpCallInd || v.Args[0].Op != ir.OpFuncAddr {
				continue
			}
			callee := c.Func(v.Args[0].Sym)
			if callee == nil || !sigCompatible(callee, v) {
				continue
			}
			args := append([]*ir.Value(nil), v.Args[1:]...)
			sym, sig := callee.Name, v.Sig
			for _, a := range args {
				a.Uses++
			}
			v.Reset(ir.OpCall)
			v.Sym, v.Sig = sym, sig
			v.SetArgs(args...)
			for _, a := range args {
				a.Uses--
			}
			changed = true
		}
	}
	return changed
}

func sigCompatible(callee *ir.Func, call *ir.Value) bool {
	s := call.Sig
	if s == nil || s.Variadic != (callee.Sig != nil && callee.Sig.Variadic) {
		return false
	}
	if len(s.Params) != len(callee.Params) || s.Ret != callee.Ret {
		return false
	}
	for i, p := range s.Params {
		if callee.Params[i] != p {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Global DCE

// GlobalDCE removes internal functions (and read-only/internal globals are
// kept) that are no longer referenced.
func GlobalDCE(c *Ctx) bool {
	m := c.M
	used := map[string]bool{}
	var work []string
	mark := func(s string) {
		if !used[s] {
			used[s] = true
			work = append(work, s)
		}
	}
	for _, f := range m.Funcs {
		if f.Linkage == ir.LinkExport || f.Linkage == ir.LinkImport {
			mark(f.Name)
		}
	}
	for _, g := range m.Globals {
		for _, r := range g.Relocs {
			mark(r.Sym)
		}
	}
	mark(m.Entry)
	byName := map[string]*ir.Func{}
	for _, f := range m.Funcs {
		byName[f.Name] = f
	}
	for len(work) > 0 {
		s := work[len(work)-1]
		work = work[:len(work)-1]
		f := byName[s]
		if f == nil {
			continue
		}
		for _, b := range f.Blocks {
			for _, v := range b.Values {
				if v.Sym != "" {
					mark(v.Sym)
				}
			}
		}
	}
	out := m.Funcs[:0]
	changed := false
	for _, f := range m.Funcs {
		if used[f.Name] {
			out = append(out, f)
		} else {
			changed = true
		}
	}
	m.Funcs = out
	if changed {
		c.Refresh()
	}
	return changed
}

// ---------------------------------------------------------------------------
// Inlining

// FuncSize is the inliner's size estimate.
func FuncSize(f *ir.Func) int { return funcSize(nil, f) }

// funcSize estimates code size; with a context, cold blocks (paths that
// end in a panic) count only one unit each since they are laid out of line
// and rarely executed.
func funcSize(c *Ctx, f *ir.Func) int {
	var cold []bool
	if c != nil {
		cold = coldBlocks(c, f)
	}
	n := 0
	for _, b := range f.Blocks {
		if cold != nil && cold[b.ID] {
			n++
			continue
		}
		for _, v := range b.Values {
			switch v.Op {
			case ir.OpConst, ir.OpParam, ir.OpCopy, ir.OpPhi, ir.OpUndef, ir.OpAlloca:
			case ir.OpCall, ir.OpCallInd:
				n += 2 + len(v.Args)/2
			case ir.OpMemcpy, ir.OpMemset, ir.OpMemmove:
				n += 2
			default:
				n++
			}
		}
		if b.Kind == ir.BlockIf || b.Kind == ir.BlockSwitch {
			n++
		}
	}
	return n
}

func inlinable(callee *ir.Func, call *ir.Value) bool {
	if !defined(callee) || callee.NoInline || !sigCompatible(callee, call) {
		return false
	}
	s := callee.Sig
	if s != nil && (s.Variadic || s.RetStruct || s.RetMem) {
		return false
	}
	if s != nil {
		for _, a := range s.ArgInfo {
			if a.Class != ir.ArgScalar {
				return false
			}
		}
	}
	if call.Sig.RetStruct || call.Sig.RetMem {
		return false
	}
	if len(callee.Entry().Preds) > 0 {
		return false
	}
	return true
}

// maxInlineCycle is the most functions a recursive cycle may have for its
// members to be inlined into each other.
const maxInlineCycle = 4

type inlineBudget struct {
	tiny, hint, single, normal, loop, maxCaller int
}

func (c *Ctx) budget() inlineBudget {
	if c.Size {
		return inlineBudget{tiny: 6, hint: 12, single: 300, normal: 6, loop: 8, maxCaller: 6000}
	}
	if c.Level >= 3 {
		return inlineBudget{tiny: 30, hint: 250, single: 2000, normal: 80, loop: 150, maxCaller: 30000}
	}
	return inlineBudget{tiny: 12, hint: 80, single: 300, normal: 25, loop: 45, maxCaller: 6000}
}

// Inline inlines calls bottom-up over the call graph according to a cost
// model. A recursive function is never inlined into itself here (see
// RecursiveInline); small members of a cycle are inlined into the others.
func Inline(c *Ctx) bool {
	c.Refresh()
	m := c.M
	if c.attrs == nil {
		c.ComputeAttrs()
	}
	sccs := callGraphSCCs(m)
	sccOf := map[string]int{}
	c.sccSize = map[int]int{}
	for i, s := range sccs {
		for _, f := range s {
			sccOf[f.Name] = i
		}
		c.sccSize[i] = len(s)
	}
	// call-site counts
	sites := map[string]int{}
	addrTaken := map[string]bool{}
	for _, g := range m.Globals {
		for _, r := range g.Relocs {
			addrTaken[r.Sym] = true
		}
	}
	for _, f := range m.Funcs {
		for _, b := range f.Blocks {
			for _, v := range b.Values {
				switch v.Op {
				case ir.OpCall:
					sites[v.Sym]++
				case ir.OpFuncAddr:
					addrTaken[v.Sym] = true
				}
			}
		}
	}
	bud := c.budget()
	changed := false
	for _, scc := range sccs { // callees first
		for _, f := range scc {
			if !defined(f) {
				continue
			}
			if c.inlineInto(f, sccOf, sites, addrTaken, bud) {
				changed = true
				c.cleanup(f, false)
			}
		}
	}
	return changed
}

// InlineInto inlines eligible calls into a single function (used after
// devirtualization exposes new direct calls).
func (c *Ctx) InlineInto(f *ir.Func) bool {
	m := c.M
	sccs := callGraphSCCs(m)
	sccOf := map[string]int{}
	c.sccSize = map[int]int{}
	for i, s := range sccs {
		for _, g := range s {
			sccOf[g.Name] = i
		}
		c.sccSize[i] = len(s)
	}
	sites := map[string]int{}
	addrTaken := map[string]bool{}
	for _, g := range m.Globals {
		for _, r := range g.Relocs {
			addrTaken[r.Sym] = true
		}
	}
	for _, g := range m.Funcs {
		for _, b := range g.Blocks {
			for _, v := range b.Values {
				switch v.Op {
				case ir.OpCall:
					sites[v.Sym]++
				case ir.OpFuncAddr:
					addrTaken[v.Sym] = true
				}
			}
		}
	}
	return c.inlineInto(f, sccOf, sites, addrTaken, c.budget())
}

func (c *Ctx) inlineInto(f *ir.Func, sccOf map[string]int, sites map[string]int, addrTaken map[string]bool, bud inlineBudget) bool {
	changed := false
	depth := map[*ir.Value]int{}
	size := funcSize(c, f)
	for round := 0; round < 8; round++ {
		var lf *ir.LoopForest
		dom := f.Dominators()
		lf = f.Loops(dom)
		var calls []*ir.Value
		for _, b := range f.Blocks {
			for _, v := range b.Values {
				if v.Op == ir.OpCall {
					calls = append(calls, v)
				}
			}
		}
		did := false
		for _, cv := range calls {
			if cv.Block == nil {
				continue
			}
			callee := c.Func(cv.Sym)
			if callee == nil || callee == f || !inlinable(callee, cv) {
				continue
			}
			if depth[cv] > 3 {
				continue
			}
			cs := funcSize(c, callee)
			if k := sccOf[callee.Name]; k == sccOf[f.Name] {
				// another member of f's recursive cycle: only in a short
				// cycle of small functions that don't call themselves, a
				// few levels deep, so it becomes one self-recursive
				// function (the drop glue of a tree of Shared nodes). The
				// big cycles that panic paths tie library code into are
				// left alone.
				if c.sccSize[k] > maxInlineCycle || cs > bud.normal || depth[cv] >= 3 || selfRecursive(callee) {
					continue
				}
			}
			limit := bud.normal
			if callee.InlineHint {
				limit = bud.hint
			}
			if lf.Depth(cv.Block) > 0 && limit < bud.loop {
				limit = bud.loop
			}
			if sites[callee.Name] == 1 && !addrTaken[callee.Name] && callee.Linkage == ir.LinkInternal && callee.Name != c.M.Entry && !selfRecursive(callee) {
				if limit < bud.single {
					limit = bud.single
				}
			}
			for _, a := range cv.Args {
				if a.Op == ir.OpConst || a.Op == ir.OpFuncAddr || a.Op == ir.OpAlloca {
					limit += 6
				}
			}
			if c.IsNoReturn(callee.Name) && cs > bud.tiny {
				continue // keep cold paths out of line
			}
			if cs > bud.tiny && (cs > limit || size+cs > bud.maxCaller) {
				continue
			}
			if c.Punning[callee.Name] {
				c.markPunning(f)
			}
			recursive := selfRecursive(callee)
			newCalls := inlineCall(f, cv, callee)
			for _, nc := range newCalls {
				depth[nc] = depth[cv] + 1
				if recursive && nc.Sym == callee.Name {
					depth[nc] = 1 << 20 // never unroll recursion here
				}
				sites[nc.Sym]++
			}
			sites[callee.Name]--
			size += cs
			did = true
			changed = true
		}
		if !did {
			break
		}
		CopyElim(f)
	}
	return changed
}

// inlineCall replaces call cv in f by a copy of callee's body. It returns
// the direct calls created by the copy.
func inlineCall(f *ir.Func, cv *ir.Value, callee *ir.Func) []*ir.Value {
	b := cv.Block
	i := cv.Index()
	// split b after the call
	cont := f.NewBlock(ir.BlockPlain)
	rest := append([]*ir.Value(nil), b.Values[i+1:]...)
	for _, v := range rest {
		v.Block = cont
	}
	cont.Values = rest
	cont.Kind, cont.Controls, cont.SwitchVals, cont.Likely = b.Kind, b.Controls, b.SwitchVals, b.Likely
	cont.Succs = b.Succs
	for _, s := range cont.Succs {
		for k, p := range s.Preds {
			if p == b {
				s.Preds[k] = cont
			}
		}
	}
	b.Values = b.Values[:i]
	b.Controls, b.Succs, b.SwitchVals = nil, nil, nil
	b.Kind, b.Likely = ir.BlockPlain, 0

	// clone
	bm := map[*ir.Block]*ir.Block{}
	vm := map[*ir.Value]*ir.Value{}
	entry := f.Entry()
	for _, cb := range callee.Blocks {
		bm[cb] = f.NewBlock(cb.Kind)
	}
	for _, p := range callee.Entry().Values {
		if p.Op == ir.OpParam {
			if int(p.AuxInt) < len(cv.Args) {
				vm[p] = cv.Args[p.AuxInt]
			}
		}
	}
	var created []*ir.Value
	// the copies keep the callee's positions, inlined at the call's
	inlPos := f.AddInlines(callee, cv.Pos)
	for _, cb := range callee.Blocks {
		nb := bm[cb]
		for _, v := range cb.Values {
			if v.Op == ir.OpParam {
				continue
			}
			nv := f.NewValue(v.Op, v.Type)
			ir.CopyValueFields(nv, v)
			if v.Pos.Known() {
				nv.Pos = inlPos(v.Pos)
			}
			vm[v] = nv
			if v.Op == ir.OpAlloca {
				entry.InsertAt(entry.NumPhis(), nv)
				continue
			}
			nv.Block = nb
			nb.Values = append(nb.Values, nv)
			if v.Op == ir.OpCall {
				created = append(created, nv)
			}
		}
	}
	undefs := map[ir.Type]*ir.Value{}
	mapv := func(a *ir.Value) *ir.Value {
		if r, ok := vm[a]; ok {
			return r
		}
		// a param beyond the args (malformed) -> undef
		if u, ok := undefs[a.Type]; ok {
			return u
		}
		u := f.NewValue(ir.OpUndef, a.Type)
		entry.InsertAt(entry.NumPhis(), u)
		undefs[a.Type] = u
		return u
	}
	for _, cb := range callee.Blocks {
		for _, v := range cb.Values {
			if v.Op == ir.OpParam {
				continue
			}
			nv := vm[v]
			for _, a := range v.Args {
				nv.AddArg(mapv(a))
			}
		}
	}
	type ret struct {
		blk *ir.Block
		val *ir.Value
	}
	var rets []ret
	for _, cb := range callee.Blocks {
		nb := bm[cb]
		nb.Likely = cb.Likely
		if cb.Pos.Known() {
			nb.Pos = inlPos(cb.Pos)
		}
		nb.SwitchVals = append([]int64(nil), cb.SwitchVals...)
		for _, s := range cb.Succs {
			nb.Succs = append(nb.Succs, bm[s])
		}
		for _, p := range cb.Preds {
			nb.Preds = append(nb.Preds, bm[p])
		}
		if cb.Kind == ir.BlockRet {
			var rv *ir.Value
			if len(cb.Controls) > 0 {
				rv = mapv(cb.Controls[0])
			}
			nb.Kind = ir.BlockPlain
			rets = append(rets, ret{nb, rv})
			continue
		}
		for _, ctl := range cb.Controls {
			nb.SetControl(mapv(ctl))
		}
	}
	b.AddEdge(bm[callee.Entry()])
	for _, r := range rets {
		r.blk.AddEdge(cont)
	}
	// result
	if cv.Type != ir.Void && cv.Uses > 0 {
		var res *ir.Value
		switch len(rets) {
		case 0:
			res = mapv(&ir.Value{Type: cv.Type, ID: -1})
		case 1:
			res = rets[0].val
		default:
			phi := f.NewValue(ir.OpPhi, cv.Type)
			for _, r := range rets {
				phi.AddArg(r.val)
			}
			cont.InsertAt(0, phi)
			res = phi
		}
		cv.ResetArgs()
		cv.Op = ir.OpCopy
		cv.Sym, cv.Sig = "", nil
		cv.AddArg(res)
		cont.InsertAt(cont.NumPhis(), cv)
	} else {
		cv.ResetArgs()
		cv.Block = nil
	}
	return created
}

// callGraphSCCs returns the strongly connected components of the call
// graph in bottom-up order (callees before callers).
func callGraphSCCs(m *ir.Module) [][]*ir.Func {
	byName := map[string]*ir.Func{}
	for _, f := range m.Funcs {
		byName[f.Name] = f
	}
	index := map[*ir.Func]int{}
	low := map[*ir.Func]int{}
	onStack := map[*ir.Func]bool{}
	var stack []*ir.Func
	var out [][]*ir.Func
	n := 0
	var strong func(f *ir.Func)
	strong = func(f *ir.Func) {
		index[f] = n
		low[f] = n
		n++
		stack = append(stack, f)
		onStack[f] = true
		for _, b := range f.Blocks {
			for _, v := range b.Values {
				if v.Op != ir.OpCall && v.Op != ir.OpFuncAddr {
					continue
				}
				g := byName[v.Sym]
				if g == nil {
					continue
				}
				if _, ok := index[g]; !ok {
					strong(g)
					if low[g] < low[f] {
						low[f] = low[g]
					}
				} else if onStack[g] && index[g] < low[f] {
					low[f] = index[g]
				}
			}
		}
		if low[f] == index[f] {
			var scc []*ir.Func
			for {
				g := stack[len(stack)-1]
				stack = stack[:len(stack)-1]
				onStack[g] = false
				scc = append(scc, g)
				if g == f {
					break
				}
			}
			out = append(out, scc)
		}
	}
	for _, f := range m.Funcs {
		if _, ok := index[f]; !ok {
			strong(f)
		}
	}
	return out
}

// GlobalOpt marks internal globals that are never written (their address
// is only used to load from) as read-only, so loads from them fold to
// constants.
func GlobalOpt(c *Ctx) bool {
	m := c.M
	written := map[string]bool{}
	for _, g := range m.Globals {
		for _, r := range g.Relocs {
			written[r.Sym] = true // address stored in data: may escape
		}
	}
	for _, f := range m.Funcs {
		if !defined(f) {
			continue
		}
		u := f.Users()
		for _, b := range f.Blocks {
			for _, v := range b.Values {
				if v.Op == ir.OpGlobalAddr && !written[v.Sym] && globalWritten(v, u) {
					written[v.Sym] = true
				}
			}
		}
	}
	changed := false
	for _, g := range m.Globals {
		if !g.ReadOnly && g.Linkage == ir.LinkInternal && !written[g.Name] {
			g.ReadOnly = true
			changed = true
		}
	}
	return changed
}

// globalWritten reports whether the pointer p (or one derived from it)
// may be written through or escapes.
func globalWritten(p *ir.Value, u *ir.UseInfo) bool {
	if len(u.ControlUsers(p)) > 0 {
		return true
	}
	for _, w := range u.ValueUsers(p) {
		switch w.Op {
		case ir.OpPtrAdd, ir.OpCopy:
			if w.Args[0] != p || globalWritten(w, u) {
				return true
			}
		case ir.OpLoad, ir.OpICmp:
		case ir.OpMemcpy, ir.OpMemmove:
			if w.Args[0] == p || w.Args[2] == p {
				return true
			}
		default:
			return true
		}
	}
	return false
}

// RecursiveInline inlines a small directly self-recursive function into
// itself a few levels deep (like gcc's recursive inlining): each level
// replaces the self calls of the previous level with a copy of the
// original body, so the number of executed calls drops geometrically while
// code grows linearly with the depth.
func RecursiveInline(c *Ctx, f *ir.Func) bool {
	if f.NoInline || !defined(f) {
		return false
	}
	// depth 3 at -O2: the body is at most 40 instructions, so the copy
	// stays small, and executed calls drop by another factor
	depth, limit := 3, 40
	if c.Level >= 3 {
		depth, limit = 4, 60
	}
	var calls []*ir.Value
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op == ir.OpCall && v.Sym == f.Name && inlinable(f, v) {
				calls = append(calls, v)
			}
		}
	}
	if len(calls) == 0 || len(calls) > 2 || funcSize(c, f) > limit {
		return false
	}
	snap := f.Clone()
	changed := false
	for d := 0; d < depth && len(calls) > 0; d++ {
		var next []*ir.Value
		for _, cv := range calls {
			if cv.Block == nil {
				continue
			}
			for _, nc := range inlineCall(f, cv, snap) {
				if nc.Sym == f.Name {
					next = append(next, nc)
				}
			}
			changed = true
		}
		calls = next
	}
	if changed {
		CopyElim(f)
	}
	return changed
}

// selfRecursive reports whether f calls itself directly.
func selfRecursive(f *ir.Func) bool {
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op == ir.OpCall && v.Sym == f.Name {
				return true
			}
		}
	}
	return false
}
