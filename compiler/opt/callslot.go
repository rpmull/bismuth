package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// CallSlot elides the copy after a call that returns an aggregate through
// a temporary (the frontend's sret pattern):
//
//	t = alloca n; call @g(..., t, ...); ...; memcpy d <- t (n bytes)
//
// becomes "call @g(..., d, ...)" when
//   - t is used only by the call (once) and the copy, which copies all of t;
//   - g does not capture that parameter (it only loads, stores and copies
//     through it, or passes it on to parameters that don't capture);
//   - d is a constant offset into an alloca a with room for n bytes, and
//     nothing between the call and the copy touches a;
//   - a has not escaped before the copy: its address-exposing uses all
//     come after the copy (same block, or blocks dominated by it), and the
//     copy is not inside a loop.
//
// Then g cannot observe a other than through the argument, so writing the
// result into d directly is equivalent (bytes g leaves unwritten were
// undefined in t and now keep d's old contents, a refinement).
func CallSlot(c *Ctx, f *ir.Func) bool {
	u := f.Users()
	var dom *ir.DomTree
	var lf *ir.LoopForest
	nocap := map[[2]interface{}]bool{}
	changed := false
	for _, b := range f.Blocks {
		for i, m := range b.Values {
			if m.Op != ir.OpMemcpy || m.Block != b || m.Args[2].Op != ir.OpConst {
				continue
			}
			t := m.Args[1]
			n := m.Args[2].ConstInt()
			if t.Op != ir.OpAlloca || t.AuxInt != n || len(u.ValueUsers(t)) != 2 || len(u.ControlUsers(t)) != 0 {
				continue
			}
			var call *ir.Value
			for _, w := range u.ValueUsers(t) {
				if w != m {
					call = w
				}
			}
			if call == nil || call.Op != ir.OpCall || call.Block != b || call.Index() >= i {
				continue
			}
			k := -1
			for j, a := range call.Args {
				if a == t {
					if k >= 0 {
						k = -2
					}
					k = j
				}
			}
			callee := c.Func(call.Sym)
			if k < 0 || callee == nil || !defined(callee) || !paramNoCapture(c, callee, k, nocap, 0) {
				continue
			}
			d := m.Args[0]
			a, off, ok := ptrBaseOff(d)
			if !ok || a.Op != ir.OpAlloca || off < 0 || off+n > a.AuxInt || a == t {
				continue
			}
			// nothing between the call and the copy may touch a
			clean := true
			for _, w := range b.Values[call.Index()+1 : i] {
				for _, x := range w.Args {
					if bx, _, _ := memBase(x); bx == a {
						clean = false
					}
				}
				if w.Op == ir.OpCall || w.Op == ir.OpCallInd {
					clean = false // could reach a through captured pointers
				}
			}
			for _, x := range call.Args {
				if bx, _, _ := memBase(x); bx == a {
					clean = false
				}
			}
			if !clean {
				continue
			}
			if dom == nil {
				dom = f.Dominators()
				lf = f.Loops(dom)
			}
			if lf.LoopOf(b) != nil || !escapesOnlyAfter(a, m, u, dom) {
				continue
			}
			// d must be computed before the call to be passed to it
			if d.Block == b && d.Index() > call.Index() || d.Block != b && !dom.Dominates(d.Block, b) {
				continue
			}
			call.SetArg(k, d)
			killValue(m)
			changed = true
		}
	}
	if changed {
		compact(f)
		DCE(f)
	}
	return changed
}

// escapesOnlyAfter reports whether every address-exposing use of alloca a
// (or of pointers derived from it) comes after value m: later in m's
// block, or in a block strictly dominated by m's block.
func escapesOnlyAfter(a, m *ir.Value, u *ir.UseInfo, dom *ir.DomTree) bool {
	after := func(w *ir.Value) bool {
		if w.Block == m.Block {
			return w.Index() > m.Index()
		}
		return dom.StrictlyDominates(m.Block, w.Block)
	}
	seen := map[*ir.Value]bool{}
	var walk func(p *ir.Value) bool
	walk = func(p *ir.Value) bool {
		if seen[p] {
			return true
		}
		seen[p] = true
		if len(u.ControlUsers(p)) > 0 {
			return false
		}
		for _, w := range u.ValueUsers(p) {
			switch w.Op {
			case ir.OpPtrAdd, ir.OpCopy:
				if w.Args[0] != p || !walk(w) {
					return false
				}
			case ir.OpLoad, ir.OpICmp:
			case ir.OpStore:
				if w.Args[1] == p && !after(w) {
					return false
				}
			case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
			default:
				if w != m && !after(w) {
					return false
				}
			}
		}
		return true
	}
	return walk(a)
}

// paramNoCapture reports whether callee never lets its k-th parameter
// pointer (or a pointer derived from it) escape: it is only loaded from,
// stored to (as the address), copied to/from, compared, or passed to a
// parameter that does not capture either.
func paramNoCapture(c *Ctx, callee *ir.Func, k int, memo map[[2]interface{}]bool, depth int) bool {
	if c != nil && c.nocap != nil {
		// the module-wide fixed point (nocapture.go) is sound for recursion
		return c.ParamNoCapture(callee.Name, k)
	}
	key := [2]interface{}{callee.Name, k}
	if r, ok := memo[key]; ok {
		return r
	}
	if depth > 4 || k >= len(callee.ParamValues) || callee.ParamValues[k] == nil {
		return false
	}
	memo[key] = true // optimistic for recursion
	u := callee.Users()
	seen := map[*ir.Value]bool{}
	var walk func(p *ir.Value) bool
	walk = func(p *ir.Value) bool {
		if seen[p] {
			return true
		}
		seen[p] = true
		if len(u.ControlUsers(p)) > 0 {
			return false
		}
		for _, w := range u.ValueUsers(p) {
			switch w.Op {
			case ir.OpPtrAdd, ir.OpCopy:
				if w.Args[0] != p || !walk(w) {
					return false
				}
			case ir.OpLoad, ir.OpICmp:
			case ir.OpStore:
				if w.Args[1] == p {
					return false
				}
			case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
			case ir.OpCall:
				g := c.Func(w.Sym)
				if g == nil || !defined(g) {
					return false
				}
				for j, a := range w.Args {
					if a == p && !paramNoCapture(c, g, j, memo, depth+1) {
						return false
					}
				}
			default:
				return false
			}
		}
		return true
	}
	r := walk(callee.ParamValues[k])
	memo[key] = r
	return r
}
