package ir

import "fmt"

// Verify checks structural invariants of a function. It returns the first
// problem found, or nil.
func (f *Func) Verify() error {
	if f.Linkage == LinkImport {
		return nil
	}
	if len(f.Blocks) == 0 {
		return fmt.Errorf("%s: no blocks", f.Name)
	}
	inFunc := map[*Block]bool{}
	for _, b := range f.Blocks {
		inFunc[b] = true
	}
	defined := map[*Value]*Block{}
	for _, b := range f.Blocks {
		if b.Func != f {
			return fmt.Errorf("%s: b%d has wrong Func", f.Name, b.ID)
		}
		seenNonPhi := false
		for _, v := range b.Values {
			if v.Block != b {
				return fmt.Errorf("%s: v%d in b%d has Block b%v", f.Name, v.ID, b.ID, v.Block)
			}
			if _, dup := defined[v]; dup {
				return fmt.Errorf("%s: v%d appears twice", f.Name, v.ID)
			}
			defined[v] = b
			if v.Op == OpPhi {
				if seenNonPhi {
					return fmt.Errorf("%s: phi v%d after non-phi in b%d", f.Name, v.ID, b.ID)
				}
				if len(v.Args) != len(b.Preds) {
					return fmt.Errorf("%s: phi v%d has %d args, b%d has %d preds", f.Name, v.ID, len(v.Args), b.ID, len(b.Preds))
				}
			} else {
				seenNonPhi = true
			}
			if v.Op == OpAlloca && b != f.Blocks[0] {
				return fmt.Errorf("%s: alloca v%d outside the entry block", f.Name, v.ID)
			}
			if v.Op == OpParam && b != f.Blocks[0] {
				return fmt.Errorf("%s: param v%d outside the entry block", f.Name, v.ID)
			}
			if err := checkTypes(v); err != nil {
				return fmt.Errorf("%s: v%d: %v", f.Name, v.ID, err)
			}
		}
		switch b.Kind {
		case BlockPlain:
			if len(b.Succs) != 1 {
				return fmt.Errorf("%s: plain b%d has %d succs", f.Name, b.ID, len(b.Succs))
			}
		case BlockIf:
			if len(b.Succs) != 2 || len(b.Controls) != 1 || b.Controls[0].Type != I1 {
				return fmt.Errorf("%s: malformed if b%d", f.Name, b.ID)
			}
		case BlockRet:
			if len(b.Succs) != 0 {
				return fmt.Errorf("%s: ret b%d has succs", f.Name, b.ID)
			}
			if f.Ret == Void && len(b.Controls) != 0 || f.Ret != Void && (len(b.Controls) != 1 || b.Controls[0].Type != f.Ret) {
				return fmt.Errorf("%s: ret b%d does not match return type %s", f.Name, b.ID, f.Ret)
			}
		case BlockUnreachable:
			if len(b.Succs) != 0 {
				return fmt.Errorf("%s: unreachable b%d has succs", f.Name, b.ID)
			}
		case BlockSwitch:
			if len(b.Succs) != len(b.SwitchVals)+1 || len(b.Controls) != 1 {
				return fmt.Errorf("%s: malformed switch b%d", f.Name, b.ID)
			}
		}
		for _, s := range b.Succs {
			if !inFunc[s] {
				return fmt.Errorf("%s: b%d -> b%d not in function", f.Name, b.ID, s.ID)
			}
			if !containsBlock(s.Preds, b) {
				return fmt.Errorf("%s: b%d -> b%d missing pred link", f.Name, b.ID, s.ID)
			}
		}
		for _, p := range b.Preds {
			if !containsBlock(p.Succs, b) {
				return fmt.Errorf("%s: b%d pred b%d missing succ link", f.Name, b.ID, p.ID)
			}
		}
	}
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			for _, a := range v.Args {
				if _, ok := defined[a]; !ok {
					return fmt.Errorf("%s: v%d uses v%d which is not in the function", f.Name, v.ID, a.ID)
				}
			}
		}
		for _, c := range b.Controls {
			if _, ok := defined[c]; !ok {
				return fmt.Errorf("%s: b%d control v%d not in the function", f.Name, b.ID, c.ID)
			}
		}
	}
	return nil
}

func containsBlock(bs []*Block, b *Block) bool {
	for _, x := range bs {
		if x == b {
			return true
		}
	}
	return false
}

func checkTypes(v *Value) error {
	argT := func(i int, t Type) error {
		if i >= len(v.Args) {
			return fmt.Errorf("%s missing arg %d", v.Op, i)
		}
		if v.Args[i].Type != t {
			return fmt.Errorf("%s arg %d is %s, want %s", v.Op, i, v.Args[i].Type, t)
		}
		return nil
	}
	n := func(k int) error {
		if len(v.Args) != k {
			return fmt.Errorf("%s has %d args, want %d", v.Op, len(v.Args), k)
		}
		return nil
	}
	switch v.Op {
	case OpAdd, OpSub, OpMul, OpSDiv, OpUDiv, OpSRem, OpURem, OpAnd, OpOr, OpXor:
		if err := n(2); err != nil {
			return err
		}
		if !v.Type.IsInt() {
			return fmt.Errorf("%s on %s", v.Op, v.Type)
		}
		if err := argT(0, v.Type); err != nil {
			return err
		}
		return argT(1, v.Type)
	case OpShl, OpLShr, OpAShr:
		if err := n(2); err != nil {
			return err
		}
		return argT(0, v.Type)
	case OpNeg, OpNot:
		if err := n(1); err != nil {
			return err
		}
		return argT(0, v.Type)
	case OpFAdd, OpFSub, OpFMul, OpFDiv, OpFMin, OpFMax:
		if err := n(2); err != nil {
			return err
		}
		if !v.Type.IsFloat() {
			return fmt.Errorf("%s on %s", v.Op, v.Type)
		}
		if err := argT(0, v.Type); err != nil {
			return err
		}
		return argT(1, v.Type)
	case OpFNeg, OpFSqrt, OpFAbs:
		if err := n(1); err != nil {
			return err
		}
		return argT(0, v.Type)
	case OpICmp, OpFCmp:
		if err := n(2); err != nil {
			return err
		}
		if v.Type != I1 {
			return fmt.Errorf("compare must produce i1")
		}
		if v.Args[0].Type != v.Args[1].Type {
			return fmt.Errorf("compare of %s and %s", v.Args[0].Type, v.Args[1].Type)
		}
	case OpSelect:
		if err := n(3); err != nil {
			return err
		}
		if err := argT(0, I1); err != nil {
			return err
		}
		if err := argT(1, v.Type); err != nil {
			return err
		}
		return argT(2, v.Type)
	case OpLoad, OpAtomicLoad:
		if err := n(1); err != nil {
			return err
		}
		return argT(0, Ptr)
	case OpStore, OpAtomicStore:
		if err := n(2); err != nil {
			return err
		}
		return argT(0, Ptr)
	case OpPtrAdd:
		if err := n(2); err != nil {
			return err
		}
		if err := argT(0, Ptr); err != nil {
			return err
		}
		return argT(1, I64)
	case OpMemcpy, OpMemmove:
		if err := n(3); err != nil {
			return err
		}
		if err := argT(0, Ptr); err != nil {
			return err
		}
		if err := argT(1, Ptr); err != nil {
			return err
		}
		return argT(2, I64)
	case OpMemset:
		if err := n(3); err != nil {
			return err
		}
		if err := argT(0, Ptr); err != nil {
			return err
		}
		if err := argT(1, I8); err != nil {
			return err
		}
		return argT(2, I64)
	case OpCall, OpCallInd:
		if v.Sig == nil {
			return fmt.Errorf("call without signature")
		}
		args := v.Args
		if v.Op == OpCallInd {
			if len(args) == 0 || args[0].Type != Ptr {
				return fmt.Errorf("callind needs a ptr callee")
			}
			args = args[1:]
		}
		np := len(v.Sig.Params)
		extra := 0
		if v.Sig.RetStruct {
			extra = 1
		}
		if v.Sig.Variadic {
			if len(args) < np+extra {
				return fmt.Errorf("too few args for variadic call")
			}
		} else if len(args) != np+extra {
			return fmt.Errorf("call has %d args, signature wants %d", len(args), np+extra)
		}
		for i := 0; i < np; i++ {
			if args[i].Type != v.Sig.Params[i] {
				return fmt.Errorf("call arg %d is %s, want %s", i, args[i].Type, v.Sig.Params[i])
			}
		}
		if v.Type != v.Sig.Ret {
			return fmt.Errorf("call result %s != signature %s", v.Type, v.Sig.Ret)
		}
	case OpAtomicAdd, OpAtomicXchg:
		if err := n(2); err != nil {
			return err
		}
		if err := argT(0, Ptr); err != nil {
			return err
		}
		return argT(1, v.Type)
	case OpAtomicCAS:
		if err := n(3); err != nil {
			return err
		}
		return argT(0, Ptr)
	case OpSExt, OpZExt:
		if err := n(1); err != nil {
			return err
		}
		if v.Args[0].Type.Size() > v.Type.Size() && v.Args[0].Type != I1 {
			return fmt.Errorf("%s from %s to %s", v.Op, v.Args[0].Type, v.Type)
		}
	case OpTrunc:
		if err := n(1); err != nil {
			return err
		}
		if v.Args[0].Type.Size() < v.Type.Size() {
			return fmt.Errorf("trunc from %s to %s", v.Args[0].Type, v.Type)
		}
	}
	return nil
}

// Verify checks every function in the module.
func (m *Module) Verify() error {
	names := map[string]bool{}
	for _, f := range m.Funcs {
		if names[f.Name] {
			return fmt.Errorf("duplicate function %s", f.Name)
		}
		names[f.Name] = true
		if err := f.Verify(); err != nil {
			return err
		}
	}
	return nil
}
