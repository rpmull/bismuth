package opt

import (
	"fmt"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Closure specialization.
//
// A closure value is passed as a pointer to its 16-byte representation:
// the function address at offset 0 and the environment at offset 8. A
// function that receives one and is not inlined (a recursive sort, a large
// higher-order helper) calls it indirectly on every use, and the lambda
// body can never be inlined into it.
//
// SpecializeClosures clones such a function for each lambda its callers
// pass, the way monomorphization over closure types does in Rust or C++:
// in the clone the function address is a constant (and the environment
// too when every caller stores the same constant), so devirtualization
// turns the indirect calls into direct ones that the inliner can then
// inline.
//
// A parameter qualifies when the callee only reads the closure (loads of
// its two words) and passes it on only to itself at the same position,
// either directly or through a 16-byte copy into a stack slot used for
// nothing else (the by-value copy the frontend makes). A call site
// qualifies when its argument points into a stack slot whose function
// word is only ever written with the address of one function, and which
// is used for nothing that could write it otherwise.

const (
	specMaxValues = 3000 // do not clone functions larger than this
	specMaxClones = 128  // per module
)

type closureParam struct {
	fnLoads  []*ir.Value // loads of the function word
	envLoads []*ir.Value // loads of the environment word
	fwd      []fwdCall   // calls passing the closure on to a closure parameter
}

// fwdCall is a call that passes the closure on as argument pos.
type fwdCall struct {
	call *ir.Value
	pos  int
}

type specKey struct {
	fn     string
	k      int
	sym    string
	env    int64
	hasEnv bool
}

type specializer struct {
	c      *Ctx
	shapes map[string]map[int]*closureParam
	busy   map[string]bool
	clones map[specKey]*ir.Func
	n      int
}

// SpecializeClosures runs closure specialization over the module and
// reports whether it changed anything.
func SpecializeClosures(c *Ctx) bool {
	c.Refresh()
	sp := &specializer{c: c, shapes: map[string]map[int]*closureParam{}, busy: map[string]bool{}, clones: map[specKey]*ir.Func{}}
	changed := false
	funcs := append([]*ir.Func(nil), c.M.Funcs...)
	for _, g := range funcs {
		if !defined(g) {
			continue
		}
		var u *ir.UseInfo
		for _, b := range g.Blocks {
			for _, v := range b.Values {
				if v.Op != ir.OpCall {
					continue
				}
				for k := range v.Args {
					callee := c.Func(v.Sym)
					if callee == nil || !defined(callee) || callee == g || callee.NoInline {
						break
					}
					a := v.Args[k]
					if a.Type != ir.Ptr || sp.shape(callee, k) == nil {
						continue
					}
					if u == nil {
						u = g.Users()
					}
					sym, env, hasEnv, ok := sp.contents(a, u)
					if !ok {
						continue
					}
					if clone := sp.clone(callee, k, sym, env, hasEnv); clone != nil {
						v.Sym = clone.Name
						changed = true
					}
				}
			}
		}
	}
	if changed {
		c.Refresh()
	}
	return changed
}

func numValues(f *ir.Func) int {
	n := 0
	for _, b := range f.Blocks {
		n += len(b.Values)
	}
	return n
}

// shape returns parameter k of f as a closure parameter, or nil.
func (sp *specializer) shape(f *ir.Func, k int) *closureParam {
	s, ok := sp.shapes[f.Name]
	if !ok {
		if sp.busy[f.Name] {
			return nil // mutual recursion: not proven
		}
		sp.busy[f.Name] = true
		s = map[int]*closureParam{}
		if defined(f) && numValues(f) <= specMaxValues {
			u := f.Users()
			for i, p := range f.ParamValues {
				if p != nil && p.Type == ir.Ptr {
					if cp := sp.closureShape(f, f.Name, i, p, u); cp != nil {
						s[i] = cp
					}
				}
			}
		}
		delete(sp.busy, f.Name)
		sp.shapes[f.Name] = s
	}
	return s[k]
}

// closureShape reports whether parameter k (value p) of f is only read as
// a closure and passed on to closure parameters: of f itself (named self)
// at the same position, or of other functions.
func (sp *specializer) closureShape(f *ir.Func, self string, k int, p *ir.Value, u *ir.UseInfo) *closureParam {
	cp := &closureParam{}
	// passOn records the positions call passes arg at, if all of them are
	// closure parameters.
	passOn := func(w *ir.Value, arg *ir.Value) bool {
		if w.Op != ir.OpCall {
			return false
		}
		g := sp.c.Func(w.Sym)
		if g == nil || !defined(g) || g.NoInline {
			return false
		}
		for j, a := range w.Args {
			if a != arg {
				continue
			}
			if w.Sym == self {
				if j != k {
					return false
				}
			} else if sp.shape(g, j) == nil {
				return false
			}
			cp.fwd = append(cp.fwd, fwdCall{w, j})
		}
		return true
	}
	var walk func(q *ir.Value, off int64) bool
	walk = func(q *ir.Value, off int64) bool {
		if len(u.ControlUsers(q)) > 0 {
			return false
		}
		for _, w := range u.ValueUsers(q) {
			if w.Block == nil {
				continue
			}
			switch w.Op {
			case ir.OpPtrAdd:
				if w.Args[0] != q || w.Args[1].Op != ir.OpConst || !walk(w, off+w.Args[1].ConstInt()) {
					return false
				}
			case ir.OpLoad:
				if w.Type.Size() != 8 {
					return false
				}
				switch off {
				case 0:
					if w.Type != ir.Ptr && w.Type != ir.I64 {
						return false
					}
					cp.fnLoads = append(cp.fnLoads, w)
				case 8:
					cp.envLoads = append(cp.envLoads, w)
				default:
					return false
				}
			case ir.OpMemcpy:
				// a by-value copy into a slot that is only passed on
				if off != 0 || w.Args[1] != q || w.Args[0] == q || w.Args[2].Op != ir.OpConst || w.Args[2].ConstInt() != 16 {
					return false
				}
				d := w.Args[0]
				if d.Op != ir.OpAlloca || d.AuxInt != 16 || len(u.ControlUsers(d)) > 0 {
					return false
				}
				for _, x := range u.ValueUsers(d) {
					if x.Block == nil || x == w {
						continue
					}
					if !passOn(x, d) {
						return false
					}
				}
			case ir.OpCall:
				if off != 0 || !passOn(w, q) {
					return false
				}
			default:
				return false
			}
		}
		return true
	}
	if !walk(p, 0) || len(cp.fnLoads)+len(cp.fwd) == 0 {
		return nil
	}
	return cp
}

// closureContents finds the function stored in the closure a points to.
func (sp *specializer) contents(a *ir.Value, u *ir.UseInfo) (sym string, env int64, hasEnv, ok bool) {
	c := sp.c
	base, off, known := ptrBaseOff(a)
	if !known || base.Op != ir.OpAlloca {
		return "", 0, false, false
	}
	envState := 0 // 0 none seen, 1 one constant, 2 unknown
	var walk func(q *ir.Value, qoff int64) bool
	overlaps := func(at, size, lo int64) bool { return at < lo+8 && lo < at+size }
	walk = func(q *ir.Value, qoff int64) bool {
		if len(u.ControlUsers(q)) > 0 {
			return false
		}
		for _, w := range u.ValueUsers(q) {
			if w.Block == nil {
				continue
			}
			switch w.Op {
			case ir.OpPtrAdd:
				if w.Args[0] != q {
					return false
				}
				if w.Args[1].Op != ir.OpConst {
					// an unknown offset: only reads are safe
					if !readOnlyUses(w, u) {
						return false
					}
					continue
				}
				if !walk(w, qoff+w.Args[1].ConstInt()) {
					return false
				}
			case ir.OpLoad, ir.OpICmp:
			case ir.OpStore:
				if w.Args[1] == q {
					return false // the address itself is stored
				}
				size := w.Args[1].Type.Size()
				if overlaps(qoff, size, off) {
					if qoff != off || size != 8 {
						return false
					}
					s := fnAddrOf(w.Args[1])
					if s == "" || (sym != "" && s != sym) {
						return false
					}
					sym = s
				}
				if overlaps(qoff, size, off+8) {
					if qoff == off+8 && size == 8 && w.Args[1].Op == ir.OpConst {
						x := w.Args[1].ConstInt()
						if envState == 0 {
							env, envState = x, 1
						} else if envState == 1 && env != x {
							envState = 2
						}
					} else {
						envState = 2
					}
				}
			case ir.OpMemcpy, ir.OpMemmove:
				if w.Args[0] == q {
					n := int64(-1)
					if w.Args[2].Op == ir.OpConst {
						n = w.Args[2].ConstInt()
					}
					if n < 0 || overlaps(qoff, n, off) {
						return false
					}
					if overlaps(qoff, n, off+8) {
						envState = 2
					}
				}
				if w.Args[2] == q {
					return false
				}
			case ir.OpMemset:
				if w.Args[0] != q {
					return false
				}
				n := int64(-1)
				if w.Args[2].Op == ir.OpConst {
					n = w.Args[2].ConstInt()
				}
				if n < 0 || overlaps(qoff, n, off) {
					return false
				}
				if overlaps(qoff, n, off+8) {
					envState = 2
				}
			case ir.OpCall:
				// only to closure parameters that read it
				callee := c.Func(w.Sym)
				if callee == nil || !defined(callee) || qoff != off {
					return false
				}
				for j, x := range w.Args {
					if x == q && sp.shape(callee, j) == nil {
						return false
					}
				}
			default:
				return false
			}
		}
		return true
	}
	if !walk(base, 0) || sym == "" {
		return "", 0, false, false
	}
	return sym, env, envState == 1, true
}

func readOnlyUses(p *ir.Value, u *ir.UseInfo) bool {
	if len(u.ControlUsers(p)) > 0 {
		return false
	}
	for _, w := range u.ValueUsers(p) {
		if w.Block == nil {
			continue
		}
		switch w.Op {
		case ir.OpLoad, ir.OpICmp:
		case ir.OpPtrAdd:
			if w.Args[0] != p || !readOnlyUses(w, u) {
				return false
			}
		default:
			return false
		}
	}
	return true
}

// fnAddrOf returns the function a stored value is the address of.
func fnAddrOf(v *ir.Value) string {
	for v.Op == ir.OpCopy || v.Op == ir.OpBitcast {
		v = v.Args[0]
	}
	if v.Op == ir.OpFuncAddr {
		return v.Sym
	}
	return ""
}

// clone returns f specialized with parameter k's closure fixed to sym (and
// its environment to env when hasEnv), or nil past the clone budget.
func (sp *specializer) clone(f *ir.Func, k int, sym string, env int64, hasEnv bool) *ir.Func {
	key := specKey{fn: f.Name, k: k, sym: sym, env: env, hasEnv: hasEnv}
	if g := sp.clones[key]; g != nil {
		return g
	}
	if sp.n >= specMaxClones {
		return nil
	}
	sp.n++
	c := sp.c
	g := f.Clone()
	g.Name = fmt.Sprintf("%s$c%d", f.Name, sp.n)
	g.Linkage = ir.LinkInternal
	sp.clones[key] = g
	c.M.Funcs = append(c.M.Funcs, g)
	c.Refresh()
	u := g.Users()
	cp := sp.closureShape(g, f.Name, k, g.ParamValues[k], u)
	if cp == nil {
		panic("opt: closure shape lost in clone of " + f.Name)
	}
	for _, l := range cp.fnLoads {
		if l.Type == ir.Ptr {
			l.Reset(ir.OpFuncAddr)
			l.Sym = sym
			continue
		}
		fa := g.NewValue(ir.OpFuncAddr, ir.Ptr)
		fa.Sym = sym
		l.Block.InsertAt(l.Index(), fa)
		l.Reset(ir.OpBitcast)
		l.AddArg(fa)
	}
	if hasEnv {
		for _, l := range cp.envLoads {
			l.BecomeConst(env)
		}
	}
	for _, fw := range cp.fwd {
		if fw.call.Sym == f.Name && fw.pos == k {
			fw.call.Sym = g.Name
			continue
		}
		h := c.Func(fw.call.Sym)
		if h == nil || sp.shape(h, fw.pos) == nil {
			continue
		}
		if h2 := sp.clone(h, fw.pos, sym, env, hasEnv); h2 != nil {
			fw.call.Sym = h2.Name
		}
	}
	Devirt(c, g)
	return g
}
