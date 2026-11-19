package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// Parameter capture inference.
//
// A pointer parameter is nocapture when the callee never lets the address
// (or a pointer derived from it) outlive the call or become reachable from
// anywhere else: it is only loaded from, stored through, used by memory
// intrinsics, compared, or passed to parameters that are nocapture
// themselves. It is never stored as a value, returned, merged by a phi or
// select, converted to an integer or passed to an unknown function.
//
// The result is computed pessimistically (every parameter starts as
// capturing and is proven nocapture once all of its uses are), so mutual
// recursion through a parameter keeps it capturing, and the fixed point is
// sound.
//
// The alias analysis uses it for stack slots whose address is only ever
// handed to nocapture parameters: no pointer in the function that is not
// derived from the slot can point into it, and a call can only touch it
// when the slot is one of its arguments.

// computeNoCapture fills c.nocap for every defined function in fs.
func (c *Ctx) computeNoCapture(fs []*ir.Func) {
	nocap := map[string][]bool{}
	uses := map[*ir.Func]*ir.UseInfo{}
	for _, f := range fs {
		nocap[f.Name] = make([]bool, len(f.ParamValues))
		uses[f] = f.Users()
	}
	c.nocap = nocap
	for changed := true; changed; {
		changed = false
		for _, f := range fs {
			nc := nocap[f.Name]
			for k, p := range f.ParamValues {
				if nc[k] || p == nil || p.Type != ir.Ptr {
					continue
				}
				if !c.capturesFree(p, uses[f]) {
					continue
				}
				nc[k] = true
				changed = true
			}
		}
	}
}

// ParamNoCapture reports whether parameter k of the named function is
// known not to be captured.
func (c *Ctx) ParamNoCapture(name string, k int) bool {
	if c == nil || c.nocap == nil {
		return false
	}
	nc := c.nocap[name]
	return k >= 0 && k < len(nc) && nc[k]
}

// capturesFree reports whether the pointer p (a parameter or an alloca)
// is used only in ways that do not capture it, given the current nocap
// facts.
func (c *Ctx) capturesFree(p *ir.Value, u *ir.UseInfo) bool {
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
			if w.Block == nil {
				continue
			}
			switch w.Op {
			case ir.OpPtrAdd, ir.OpCopy:
				if w.Args[0] != p || !walk(w) {
					return false
				}
			case ir.OpLoad, ir.OpAtomicLoad, ir.OpICmp:
			case ir.OpStore, ir.OpAtomicStore, ir.OpAtomicAdd, ir.OpAtomicXchg:
				if w.Args[1] == p {
					return false
				}
			case ir.OpAtomicCAS:
				if w.Args[1] == p || w.Args[2] == p {
					return false
				}
			case ir.OpMemcpy, ir.OpMemmove, ir.OpMemset:
			case ir.OpCall:
				g := c.Func(w.Sym)
				if g == nil || !defined(g) {
					return false
				}
				for j, a := range w.Args {
					if a == p && !c.ParamNoCapture(w.Sym, j) {
						return false
					}
				}
			default:
				return false
			}
		}
		return true
	}
	return walk(p)
}

// callArgBasedOn reports whether one of call's arguments is a pointer
// derived from base.
func callArgBasedOn(call *ir.Value, base *ir.Value) bool {
	args := call.Args
	if call.Op == ir.OpCallInd && len(args) > 0 {
		args = args[1:]
	}
	for _, a := range args {
		if a.Type != ir.Ptr {
			continue
		}
		if b, _, _ := memBase(a); b == base {
			return true
		}
	}
	return false
}
