package opt

import "git.philab.io/ryan/bismuth/compiler/ir"

// TailRec turns self tail calls into a jump back to the start of the
// function, with the parameters becoming phis:
//
//	v = call @f(...); ret v
//
// It also handles accumulator recursion (as LLVM's TRE does): a return of
// "x op call @f(...)" where op is an associative and commutative integer
// op (Add, Mul, And, Or, Xor) and x is computed before the call. The
// partial results are accumulated in a phi, and every other return
// becomes "acc op value":
//
//	fib(n) = n < 2 ? n : fib(n-1) + fib(n-2)
//
// keeps one recursive call and loops for the other.
func TailRec(c *Ctx, f *ir.Func) bool {
	if f.Sig != nil && (f.Sig.Variadic || f.Sig.RetStruct || f.Sig.RetMem) {
		return false
	}
	dupReturns(f)
	type site struct {
		b   *ir.Block
		cv  *ir.Value
		x   *ir.Value // accumulated operand (nil: plain tail call)
		res *ir.Value // the op value (nil for plain)
	}
	var sites []site
	accOp := ir.OpInvalid
	for _, b := range f.Blocks {
		if b.Kind != ir.BlockRet || len(b.Values) == 0 {
			continue
		}
		// last non-const value
		vals := b.Values
		last := len(vals) - 1
		for last >= 0 && vals[last].Op == ir.OpConst {
			last--
		}
		if last < 0 {
			continue
		}
		isSelf := func(v *ir.Value) bool {
			return v.Op == ir.OpCall && v.Sym == f.Name && sigCompatible(f, v)
		}
		if cv := vals[last]; isSelf(cv) {
			if f.Ret != ir.Void && (len(b.Controls) != 1 || b.Controls[0] != cv) {
				continue
			}
			if cv.Uses != int32(len(b.Controls)) {
				continue
			}
			sites = append(sites, site{b: b, cv: cv})
			continue
		}
		// accumulator form: r = op x cv; ret r
		r := vals[last]
		if f.Ret == ir.Void || len(b.Controls) != 1 || b.Controls[0] != r || r.Uses != 1 || last < 1 {
			continue
		}
		switch r.Op {
		case ir.OpAdd, ir.OpMul, ir.OpAnd, ir.OpOr, ir.OpXor:
		default:
			continue
		}
		if !r.Type.IsInt() || accOp != ir.OpInvalid && accOp != r.Op {
			continue
		}
		cv := vals[last-1]
		if !isSelf(cv) || cv.Uses != 1 {
			continue
		}
		var x *ir.Value
		switch {
		case r.Args[1] == cv && r.Args[0] != cv:
			x = r.Args[0]
		case r.Args[0] == cv && r.Args[1] != cv:
			x = r.Args[1]
		default:
			continue
		}
		// x must be computed before the call (not after it)
		if x.Block == b && x.Index() > cv.Index() {
			continue
		}
		accOp = r.Op
		sites = append(sites, site{b: b, cv: cv, x: x, res: r})
	}
	if len(sites) == 0 {
		return false
	}
	// allocas must not escape (the callee would see the caller's frame)
	ai := newAliasInfo(c, f)
	for _, esc := range ai.escaped {
		if esc {
			return false
		}
	}
	old := f.Entry()
	if old.NumPhis() > 0 {
		return false
	}
	// new entry with params and allocas
	ne := f.NewBlock(ir.BlockPlain)
	var keep []*ir.Value
	for _, v := range old.Values {
		if v.Op == ir.OpParam || v.Op == ir.OpAlloca {
			v.Block = ne
			ne.Values = append(ne.Values, v)
		} else {
			keep = append(keep, v)
		}
	}
	old.Values = keep
	for i, b := range f.Blocks {
		if b == ne {
			copy(f.Blocks[1:i+1], f.Blocks[:i])
			f.Blocks[0] = ne
			break
		}
	}
	ne.AddEdge(old)
	phis := make([]*ir.Value, len(f.ParamValues))
	for i, p := range f.ParamValues {
		if p == nil || p.Block == nil {
			continue
		}
		phi := f.NewValue(ir.OpPhi, p.Type)
		old.InsertAt(0, phi)
		f.ReplaceUses(p, phi)
		phi.AddArg(p)
		phis[i] = phi
	}
	var acc *ir.Value
	if accOp != ir.OpInvalid {
		var id int64
		switch accOp {
		case ir.OpMul:
			id = 1
		case ir.OpAnd:
			id = -1
		}
		k := f.NewValue(ir.OpConst, f.Ret)
		k.AuxInt = ir.NormInt(f.Ret, id)
		k.Block = ne
		ne.Values = append(ne.Values, k)
		acc = f.NewValue(ir.OpPhi, f.Ret)
		old.InsertAt(0, acc)
		acc.AddArg(k)
	}
	isSite := map[*ir.Block]bool{}
	for _, s := range sites {
		isSite[s.b] = true
	}
	// other returns combine with the accumulator
	if acc != nil {
		for _, b := range f.Blocks {
			if b.Kind != ir.BlockRet || isSite[b] {
				continue
			}
			rv := b.Controls[0]
			nv := b.NewValue(accOp, f.Ret, acc, rv)
			b.SetControl(nv)
		}
	}
	for _, s := range sites {
		b, cv := s.b, s.cv
		args := append([]*ir.Value(nil), cv.Args...)
		nextAcc := acc
		if s.x != nil {
			x := s.x
			if x.Op == ir.OpParam && int(x.AuxInt) < len(phis) && phis[x.AuxInt] != nil {
				x = phis[x.AuxInt] // params were replaced by the loop phis
			}
			nextAcc = b.NewValue(accOp, f.Ret, acc, x)
		}
		b.Reset(ir.BlockPlain)
		if s.res != nil {
			killValue(s.res)
		}
		killValue(cv)
		b.AddEdge(old)
		for i, phi := range phis {
			if phi != nil {
				phi.AddArg(args[i])
			}
		}
		if acc != nil {
			acc.AddArg(nextAcc)
		}
	}
	compact(f)
	simplifyPhis(f)
	return true
}

// dupReturns copies "b: r = Phi(...); Ret r" into those Plain predecessors
// whose incoming value comes from a self call (directly or as an operand
// of an integer op), exposing tail calls.
func dupReturns(f *ir.Func) bool {
	changed := false
	for _, b := range append([]*ir.Block(nil), f.Blocks...) {
		if b.Kind != ir.BlockRet || len(b.Controls) != 1 || b == f.Entry() {
			continue
		}
		r := b.Controls[0]
		if r.Op != ir.OpPhi || r.Block != b || r.Uses != 1 {
			continue
		}
		only := true
		for _, v := range b.Values {
			if v != r && v.Op != ir.OpConst {
				only = false
			}
		}
		if !only || b.NumPhis() != 1 {
			continue
		}
		for j := 0; j < len(b.Preds); j++ {
			p := b.Preds[j]
			a := r.Args[j]
			if p.Kind != ir.BlockPlain || p == b || a.Block != p {
				continue
			}
			self := func(v *ir.Value) bool { return v.Op == ir.OpCall && v.Sym == f.Name }
			if !self(a) && !(len(a.Args) == 2 && (self(a.Args[0]) || self(a.Args[1]))) {
				continue
			}
			p.RemoveSucc(0) // drops phi arg j
			p.Reset(ir.BlockRet)
			p.SetControl(a)
			j--
			changed = true
		}
	}
	if changed {
		RemoveUnreachable(f)
		simplifyPhis(f)
	}
	return changed
}
