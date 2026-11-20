package compiler

import (
	"fmt"
	"strings"
)

// check type-checks e with an optional expected type and records e.T.
func (c *Checker) check(e Expr, want Type) Type {
	if e.Ty() != nil {
		return e.Ty()
	}
	t := c.check1(e, want)
	if t == nil {
		t = tVoid
	}
	e.setTy(t)
	return t
}

// unwrapWant strips nullable/result wrappers to find what a literal or
// contextual expression should become.
func unwrapWant(want Type) Type {
	for {
		switch w := want.(type) {
		case *NullableT:
			want = w.Elem
			continue
		case *EnumT:
			if w.IsResult {
				want = resultOk(w)
				continue
			}
		}
		return want
	}
}

func (c *Checker) check1(e Expr, want Type) Type {
	switch v := e.(type) {
	case *IntLit:
		return c.checkIntLit(v, want)
	case *FloatLit:
		if v.Suffix == "f32" {
			return tF32
		}
		if v.Suffix == "f64" {
			return tF64
		}
		w := numBase(unwrapWant(want))
		if w != nil && isFloat(w) {
			return c.litTarget(unwrapWant(want))
		}
		return tUFlt
	case *BoolLit:
		return tBool
	case *CharLit:
		return tChar
	case *NullLit:
		if want != nil {
			if _, ok := want.(*NullableT); ok {
				return want
			}
			if _, ok := want.(*PtrT); ok {
				return want
			}
		}
		return tNull
	case *StrLit:
		for i := range v.Parts {
			p := &v.Parts[i]
			if p.X == nil {
				continue
			}
			t := c.defaultType(p.X, c.check(p.X, nil))
			switch t.(type) {
			case *ModuleT, *TypeValT, *CModT, *IntrinsicModT:
				c.errf(p.X.P(), "cannot interpolate %s", t)
			}
			if isVoid(t) {
				c.errf(p.X.P(), "cannot interpolate a void expression")
			}
			if _, isRes := isResult(t); isRes {
				// printing results is allowed (generated formatting)
			}
		}
		return tStr
	case *Paren:
		return c.check(v.X, want)
	case *Ident:
		return c.checkIdent(v, want)
	case *SelfExpr:
		s := c.curScope().lookup("self")
		if s == nil {
			c.errf(v.Pos, "self is only valid inside methods")
			return tVoid
		}
		v.Sym = s
		c.noteUse(s)
		return s.Type
	case *Member:
		return c.narrowedPath(v, c.checkMember(v, want))
	case *Index:
		return c.checkIndex(v)
	case *Call:
		return c.checkCall(v, want)
	case *Unary:
		return c.checkUnary(v, want)
	case *Binary:
		return c.checkBinary(v, want)
	case *Try:
		return c.checkTry(v)
	case *Unwrap:
		t := c.check(v.X, nil)
		if n, ok := isNullable(t); ok {
			return n.Elem
		}
		if r, ok := isResult(t); ok {
			return resultOk(r)
		}
		c.errf(v.Pos, "! needs a nullable value, got %s", t)
		return t
	case *Ternary:
		c.check(v.C, tBool)
		c.coerce(v.C, tBool, false)
		saveScope := c.scope
		c.pushScope()
		for _, s := range c.nullChecks(v.C, true) {
			c.narrow(s)
		}
		c.narrowPaths(v.C, true, v.A)
		ta := c.check(v.A, want)
		c.scope = saveScope
		c.pushScope()
		for _, s := range c.nullChecks(v.C, false) {
			c.narrow(s)
		}
		c.narrowPaths(v.C, false, v.B)
		tb := c.check(v.B, want)
		c.scope = saveScope
		if (ta == Type(tUInt) || ta == Type(tUFlt)) && tb != ta && tb != Type(tUInt) && tb != Type(tUFlt) {
			c.coerce(v.A, tb, false)
			return tb
		}
		if ta == tb {
			return ta
		}
		return c.joinTypes([]Expr{v.A, v.B}, []Type{ta, tb}, want, v.Pos)
	case *RangeExpr:
		var lt, ht Type
		if isContextual(v.Lo) && !isContextual(v.Hi) {
			ht = c.check(v.Hi, nil)
			lt = c.check(v.Lo, underRanged(ht))
		} else {
			lt = c.check(v.Lo, nil)
			ht = c.check(v.Hi, underRanged(lt))
		}
		et := underRanged(lt)
		if et == Type(tUInt) {
			et = underRanged(ht)
			if et == Type(tUInt) {
				et = tI64
			}
		}
		if !isInt(et) && kindOf(et) != KChar && !isFloat(et) {
			c.errf(v.Pos, "range bounds must be integers, got %s", et)
			et = tI64
		}
		c.coerce(v.Lo, et, false)
		c.coerce(v.Hi, et, false)
		return mkRange(et)
	case *Lambda:
		var wf *FuncT
		if want != nil {
			wf, _ = want.(*FuncT)
		}
		return c.checkLambda(v, wf)
	case *StructLit:
		return c.checkStructLit(v, want)
	case *EnumShort:
		w := unwrapWant(want)
		if et, ok := w.(*EnumT); ok {
			c.resolveEnum(et)
			if vr := et.Variant(v.Name); vr != nil {
				if len(vr.Fields) > 0 {
					c.errf(v.Pos, "variant %s carries data; write .%s(...)", vr.Name, vr.Name)
				}
				v.Variant = vr
				return et
			}
			c.errf(v.Pos, "%s has no variant %s", et, v.Name)
			return et
		}
		if want != nil {
			if r, ok := isResult(want); ok {
				if et, ok := resultErr(r).(*EnumT); ok {
					c.resolveEnum(et)
					if vr := et.Variant(v.Name); vr != nil {
						v.Variant = vr
						return et
					}
				}
			}
		}
		c.errf(v.Pos, "cannot infer the enum for .%s here; write Type.%s", v.Name, v.Name)
		return tVoid
	case *TupleLit:
		if len(v.Elems) == 0 {
			return tVoid
		}
		var ts []Type
		wt, _ := unwrapWant(want).(*TupleT)
		for i, el := range v.Elems {
			var w Type
			if wt != nil && i < len(wt.Elems) {
				w = wt.Elems[i]
			}
			t := c.check(el, w)
			if w != nil {
				c.coerce(el, w, false)
				t = w
			} else {
				t = c.defaultType(el, t)
			}
			ts = append(ts, t)
		}
		return mkTuple(ts)
	case *ArrayLit:
		return c.checkArrayLit(v, want)
	case *Block:
		return c.checkBlock(v, want, false)
	case *IfExpr:
		return c.checkIf(v, want)
	case *MatchExpr:
		return c.checkMatch(v, want)
	case *UnsafeExpr:
		c.unsafeN++
		t := c.checkBlock(v.Body, want, false)
		c.unsafeN--
		return t
	case *Await:
		return c.checkAwait(v, want)
	case *Spawn:
		return c.checkSpawn(v)
	case *RefExpr:
		if call, ok := v.X.(*Call); ok {
			call.RefMarked = true
			return c.check(call, want)
		}
		c.errf(v.Pos, "`ref` marks a mutating method call (ref x.method()) or a reference argument (f(ref x))")
		return c.check(v.X, want)
	case *SizeofExpr:
		t := c.resolveType(v.Type)
		s, _, ok := c.sizeAlign(t)
		if !ok {
			c.errf(v.Pos, "size of %s is not known at compile time", t)
			v.Val = -1
		} else {
			v.Val = s
		}
		return tUInt
	case *OffsetofExpr:
		t := c.resolveType(v.Type)
		st, ok := t.(*StructT)
		v.Val = -1
		if !ok {
			c.errf(v.Pos, "offsetof needs a struct type")
			return tUInt
		}
		c.resolveStruct(st)
		f := st.Field(v.Field)
		if f == nil {
			c.errf(v.Pos, "%s has no field %s", st, v.Field)
			return tUInt
		}
		v.Val = f.Offset
		return tUInt
	case *TypeExprE:
		return mkTypeVal(c.resolveType(v.Type))
	case *TypeTest:
		return c.checkTypeTest(v)
	}
	c.errf(e.P(), "unsupported expression")
	return tVoid
}

func (c *Checker) litTarget(w Type) Type {
	return w
}

func (c *Checker) checkIntLit(v *IntLit, want Type) Type {
	if v.Suffix != "" {
		s := c.universe.lookup(v.Suffix)
		if s == nil || s.TypeVal == nil || !isInt(s.TypeVal) {
			c.errf(v.Pos, "invalid integer suffix %s", v.Suffix)
			return tI64
		}
		cv := &ConstVal{Kind: CInt, I: int64(v.Val), U: v.Val > 1<<63-1}
		if !fitsInt(cv, s.TypeVal) {
			c.errf(v.Pos, "%s does not fit in %s", v.Text, s.TypeVal)
		}
		return s.TypeVal
	}
	w := unwrapWant(want)
	if w != nil && isNumeric(w) {
		if isInt(w) {
			cv := &ConstVal{Kind: CInt, I: int64(v.Val), U: v.Val > 1<<63-1}
			if !fitsInt(cv, w) {
				c.errf(v.Pos, "%s does not fit in %s", v.Text, rangeDesc(w))
			}
		}
		return w
	}
	return tUInt
}

func rangeDesc(t Type) string {
	if r, ok := t.(*RangedT); ok {
		return fmt.Sprintf("%s (%d..=%d)", r.Name, r.Lo, r.Hi)
	}
	return t.String()
}

// isContextual reports whether an expression's type depends on the
// expected type (so it should be checked after other arguments).
func isContextual(e Expr) bool {
	switch v := e.(type) {
	case *IntLit, *FloatLit, *NullLit, *Lambda, *EnumShort, *ArrayLit, *SizeofExpr, *OffsetofExpr:
		return true
	case *StructLit:
		return v.Type == nil
	case *Unary:
		return v.Op == "-" && isContextual(v.X)
	case *Paren:
		return isContextual(v.X)
	case *Binary:
		return isContextual(v.L) && isContextual(v.R)
	case *IfExpr, *MatchExpr, *Ternary:
		return true
	case *Block:
		return v.Tail != nil
	case *TupleLit:
		for _, el := range v.Elems {
			if isContextual(el) {
				return true
			}
		}
	case *Ident:
		return v.Sym != nil && v.Sym.Untyped
	}
	return false
}

// setLitType fixes the type of an untyped literal expression tree.
func (c *Checker) setLitType(e Expr, t Type) {
	if e == nil {
		return
	}
	cur := e.Ty()
	if cur != Type(tUInt) && cur != Type(tUFlt) {
		return
	}
	e.setTy(t)
	switch v := e.(type) {
	case *Unary:
		c.setLitType(v.X, t)
	case *Paren:
		c.setLitType(v.X, t)
	case *Binary:
		switch v.Op {
		case "<<", ">>":
			c.setLitType(v.L, t)
			c.setLitType(v.R, t)
		default:
			c.setLitType(v.L, t)
			c.setLitType(v.R, t)
		}
	case *Ternary:
		c.setLitType(v.A, t)
		c.setLitType(v.B, t)
	}
}

// assignable reports whether a value of type from may be used where to is expected.
func (c *Checker) assignable(from, to Type) bool {
	if from == to || isNever(from) {
		return true
	}
	if r, ok := from.(*RangedT); ok && r.Base == to {
		return true
	}
	if n, ok := to.(*NullableT); ok {
		if from == Type(tNull) {
			return true
		}
		return c.assignable(from, n.Elem)
	}
	if _, ok := to.(*PtrT); ok && from == Type(tNull) {
		return true
	}
	return handleUpcast(from, to)
}

// coerce converts e (already checked) to want, recording the conversion.
// allowRes permits wrapping into a Result (return positions).
func (c *Checker) coerce(e Expr, want Type, allowRes bool) bool {
	t := e.Ty()
	if want == nil || t == nil || t == want || isNever(t) || isVoid(want) && isVoid(t) {
		return true
	}
	if _, isWantVoid := want.(*Prim); isWantVoid && isVoid(want) {
		return true // value discarded
	}
	// untyped literals
	if t == Type(tUInt) || t == Type(tUFlt) {
		w := unwrapWant(want)
		if t == Type(tUFlt) && w != nil && isInt(w) {
			c.errf(e.P(), "float literal cannot become %s (no implicit conversions)", w)
			return false
		}
		if w == nil || !isNumeric(w) {
			c.errf(e.P(), "number cannot be used as %s", want)
			c.setLitType(e, tI64)
			return false
		}
		if isInt(w) {
			if cv, ok := c.constEval(e); ok && cv.Kind == CInt && !fitsInt(cv, w) {
				c.errf(e.P(), "%d does not fit in %s", cv.I, rangeDesc(w))
			}
		}
		if r, ok := w.(*RangedT); ok && r.IsF {
			if cv, ok := c.constEval(e); ok && !fitsInt(cv, w) {
				c.errf(e.P(), "%v does not fit in %s", cv.asFloat(), r.Name)
			}
		}
		c.setLitType(e, w)
		if w != want {
			e.setConv(want)
		}
		return true
	}
	if t == Type(tNull) {
		switch want.(type) {
		case *NullableT, *PtrT:
			e.setTy(want)
			return true
		}
		if r, ok := isResult(want); ok && allowRes {
			if _, ok := resultOk(r).(*NullableT); ok {
				e.setTy(resultOk(r))
				e.setConv(want)
				return true
			}
		}
		c.errf(e.P(), "null cannot be %s (only T? and pointers can be null)", want)
		return false
	}
	if r, ok := t.(*RangedT); ok && r.Base == want {
		e.setConv(want)
		return true
	}
	if handleUpcast(t, want) {
		e.setConv(want)
		return true
	}
	if n, ok := want.(*NullableT); ok {
		if c.assignable(t, n.Elem) {
			e.setConv(want)
			return true
		}
	}
	if allowRes {
		if r, ok := isResult(want); ok {
			if c.assignable(t, resultOk(r)) {
				e.setConv(want)
				return true
			}
			if t == resultErr(r) {
				e.setConv(want)
				return true
			}
			if c.fromVariant(resultErr(r), t) != nil {
				e.setConv(want)
				return true
			}
		}
	}
	c.errf(e.P(), "type mismatch: expected %s, got %s%s", want, t, mismatchHint(t, want))
	return false
}

func mismatchHint(from, to Type) string {
	if isNumeric(from) && isNumeric(to) {
		return fmt.Sprintf(" (convert explicitly: %s(x))", to)
	}
	if d, ok := from.(*DistinctT); ok && d.Base == to {
		return fmt.Sprintf(" (%s is distinct; convert with %s(x))", d.Name, to)
	}
	if d, ok := to.(*DistinctT); ok && d.Base == from {
		return fmt.Sprintf(" (%s is distinct; convert with %s(x))", d.Name, d.Name)
	}
	if r, ok := to.(*RangedT); ok && r.Base == from {
		return fmt.Sprintf(" (use %s.clamp(x), %s.check(x)? or %s(x))", r.Name, r.Name, r.Name)
	}
	if n, ok := from.(*NullableT); ok && n.Elem == to {
		return " (check for null first, or use ?? / !)"
	}
	if r, ok := isResult(from); ok && resultOk(r) == to {
		return " (handle the error with ?, .or(...) or .expect(...))"
	}
	return ""
}

// coerceReturn coerces a returned value to the function's return type.
func (c *Checker) coerceReturn(e Expr, ret Type) {
	if isVoid(ret) {
		if !isVoid(e.Ty()) && !isNever(e.Ty()) {
			if r, ok := isResult(e.Ty()); ok {
				c.errf(e.P(), "unhandled result of type %s", r)
			}
		}
		return
	}
	if r, ok := isResult(ret); ok && isVoid(resultOk(r)) && isVoid(e.Ty()) {
		return
	}
	c.coerce(e, ret, true)
}

// fromVariant finds the `from E` variant of enum t that wraps type e.
func (c *Checker) fromVariant(t, e Type) *Variant {
	et, ok := t.(*EnumT)
	if !ok {
		return nil
	}
	c.resolveEnum(et)
	for _, v := range et.Variants {
		if v.From != nil && v.From == e {
			return v
		}
	}
	return nil
}

func (c *Checker) noteUse(s *Symbol) {
	s.Used = true
	if c.cur == nil || s.Kind != SVar {
		return
	}
	root := s
	for root.NarrowOf != nil {
		root = root.NarrowOf
	}
	if root.Ctx == nil || root.Ctx == c.cur {
		return
	}
	for k := c.cur; k != nil && k != root.Ctx; k = k.Parent {
		k.addCapture(root)
	}
}

func (c *Checker) checkIdent(v *Ident, want Type) Type {
	if tp, ok := c.env[v.Name]; ok && tp != nil {
		return mkTypeVal(tp)
	}
	s := c.curScope().lookup(v.Name)
	if s == nil {
		c.errf(v.Pos, "undefined: %s%s", v.Name, c.stdHint(v.Name))
		return tVoid
	}
	v.Sym = s
	switch s.Kind {
	case SVar:
		c.noteUse(s)
		if reduceInnerOuter(s) {
			// the outer reduce var is not visible inside the body
		}
		return s.Type
	case SConst:
		cv := c.constOf(s)
		if cv == nil {
			return tVoid
		}
		if s.Untyped {
			if cv.Kind == CFloat {
				w := numBase(unwrapWant(want))
				if w != nil && isFloat(w) {
					return unwrapWant(want)
				}
				return tUFlt
			}
			w := unwrapWant(want)
			if w != nil && isNumeric(w) {
				if isInt(w) && !fitsInt(cv, w) {
					c.errf(v.Pos, "%s (%d) does not fit in %s", v.Name, cv.I, w)
				}
				return w
			}
			return tUInt
		}
		return s.Type
	case SFunc:
		if len(s.Fn.TypeParams) > 0 {
			wf, ok := want.(*FuncT)
			if !ok {
				c.errf(v.Pos, "cannot use generic function %s as a value without a known function type", v.Name)
				return tVoid
			}
			env := map[string]Type{}
			ps, ret := c.fnSig(s.Fn, c.placeholderEnv(s.Fn.TypeParams, nil), nil)
			for i := range ps {
				if i < len(wf.Params) {
					unify(ps[i].Type, wf.Params[i].Type, env)
				}
			}
			unify(ret, wf.Ret, env)
			v.Inst = c.instFn(s.Fn, env, nil, v.Pos)
		} else {
			v.Inst = c.instFn(s.Fn, map[string]Type{}, nil, v.Pos)
		}
		if s.Fn.Async {
			c.errf(v.Pos, "async function %s cannot be used as a value", v.Name)
		}
		return v.Inst.FuncType()
	case SType:
		return mkTypeVal(c.typeFromSym(s, nil, v.Pos))
	case SModule:
		return &ModuleT{Mod: s.Mod}
	case SCMod:
		return &CModT{C: s.CMod}
	case SBuiltin:
		return &IntrinsicModT{Name: s.Builtin}
	}
	return tVoid
}

func reduceInnerOuter(s *Symbol) bool { return false }

// placeholderEnv maps type params to fresh placeholders, keeping base bindings.
func (c *Checker) placeholderEnv(tps []TypeParam, base map[string]Type) map[string]Type {
	env := map[string]Type{}
	for k, t := range base {
		env[k] = t
	}
	for _, tp := range tps {
		env[tp.Name] = c.newTParam(tp.Name)
	}
	return env
}

// ---------------- members ----------------

func (c *Checker) checkMember(m *Member, want Type) Type {
	xt := c.check(m.X, nil)
	switch xv := xt.(type) {
	case *ModuleT:
		return c.moduleMember(m, xv.Mod, want)
	case *CModT:
		return c.cMember(m, xv.C, want)
	case *IntrinsicModT:
		if xv.Name == "core" && !coreIntrinsics[m.Name] {
			if cm := c.loadStd(stdRoot + ".core"); cm != nil && cm.Scope.Syms[m.Name] != nil {
				m.X.setTy(&ModuleT{Mod: cm})
				return c.moduleMember(m, cm, want)
			}
		}
		c.errf(m.Pos, "%s.%s must be called", xv.Name, m.Name)
		return tVoid
	case *TypeValT:
		return c.staticMember(m, xv.T, want)
	}
	if m.Safe {
		n, ok := isNullable(xt)
		if !ok {
			c.errf(m.Pos, "?. needs a nullable value; %s is never null", xt)
			return c.valueMember(m, xt)
		}
		t := c.valueMember(m, n.Elem)
		if isVoid(t) {
			return tVoid
		}
		return mkNullable(t)
	}
	if n, ok := isNullable(xt); ok {
		// members of a nullable need ?. unless null-checked
		if t := c.valueMemberQuiet(m, n.Elem); t != nil {
			c.errf(m.Pos, "%s may be null: use ?.%s or check it against null first", exprName(m.X), m.Name)
			return t
		}
	}
	if xt == Type(tUInt) || xt == Type(tUFlt) {
		xt = c.defaultType(m.X, xt)
	}
	return c.valueMember(m, xt)
}

func exprName(e Expr) string {
	switch v := e.(type) {
	case *Ident:
		return v.Name
	case *SelfExpr:
		return "self"
	case *Member:
		return exprName(v.X) + "." + v.Name
	}
	return "value"
}

func (c *Checker) valueMemberQuiet(m *Member, t Type) Type {
	saveN := len(c.d.List)
	saveE := c.d.errors
	r := c.valueMember(m, t)
	if c.d.errors != saveE {
		c.d.List = c.d.List[:saveN]
		c.d.errors = saveE
		return nil
	}
	return r
}

// valueMember resolves x.name for a value of type t (not a call).
func (c *Checker) valueMember(m *Member, t Type) Type {
	switch tv := t.(type) {
	case *StructT:
		c.resolveStruct(tv)
		if f := tv.Field(m.Name); f != nil {
			if !(f.Priv && fieldMod(f, tv) != c.mod) {
				m.Kind, m.Field = MField, f
				return f.Type
			}
			if fi := c.findMethodQuiet(t, m.Name); fi == nil || len(fi.PTypes) != 0 {
				c.errf(m.Pos, "field %s of %s is private", m.Name, tv)
				m.Kind, m.Field = MField, f
				return f.Type
			}
		}
	case *TupleT:
		var idx int
		if _, err := fmt.Sscanf(m.Name, "%d", &idx); err == nil && idx >= 0 && idx < len(tv.Elems) {
			m.Kind, m.Index = MTupleField, idx
			return tv.Elems[idx]
		}
	case *CNamedT:
		for _, f := range tv.Fields {
			if f.Name == m.Name {
				m.Kind, m.Field = MCField, f
				return f.Type
			}
		}
	case *ArrayT:
		if m.Name == "len" {
			m.Kind, m.Builtin = MBuiltin, "len"
			return tI64
		}
	case *PtrT:
		// field access through a raw pointer requires unsafe
		if c.unsafeN == 0 {
			c.errf(m.Pos, "field access through a raw pointer requires unsafe")
		}
		inner := &Member{EB: EB{Pos: m.Pos}, X: m.X, Name: m.Name}
		_ = inner
		if st, ok := tv.Elem.(*StructT); ok {
			c.resolveStruct(st)
			if f := st.Field(m.Name); f != nil {
				m.Kind, m.Field, m.Builtin = MField, f, "ptr"
				return f.Type
			}
		}
		if ct, ok := tv.Elem.(*CNamedT); ok {
			for _, f := range ct.Fields {
				if f.Name == m.Name {
					m.Kind, m.Field, m.Builtin = MCField, f, "ptr"
					return f.Type
				}
			}
		}
	}
	// builtin universal properties
	if m.Name == "str" {
		// x.str is a method; as property it formats
	}
	// zero-argument method used as a property: x.len, v.normalized, 90.deg
	if fi := c.findMethodQuiet(t, m.Name); fi != nil && len(fi.PTypes) == 0 && len(fi.Decl.TypeParams) == 0 {
		c.checkPrivMethod(fi.Decl, t, m.Pos)
		if fi.Decl.SelfMode == PRef {
			c.errf(m.Pos, "%s mutates its receiver; call it as `ref x.%s()`", m.Name, m.Name)
		}
		if fi.Decl.Async {
			c.errf(m.Pos, "%s is async; call it with await", m.Name)
		}
		m.Kind, m.Method = MProp, fi
		if st, ok := t.(*StructT); ok {
			if fi.Self != t && m.Deref == nil && m.X.Ty() == t {
				m.X.setConv(fi.Self) // inherited: the receiver as its base
			}
			if sl := c.virtualSlot(st, fi.Decl); sl != nil {
				m.VSlot, m.VRecv = sl, st
			}
		}
		return fi.Ret
	}
	// smart pointer deref
	if d := c.findMethodQuiet(t, "deref"); d != nil {
		if p, ok := d.Ret.(*PtrT); ok && len(d.PTypes) == 0 {
			m.Deref = d
			return c.valueMember(m, p.Elem)
		}
	}
	if c.hasMethodNamed(t, m.Name) {
		c.errf(m.Pos, "%s.%s is a method; call it with ()", t, m.Name)
		return tVoid
	}
	c.errf(m.Pos, "%s has no field or property %s", t, m.Name)
	return tVoid
}

func (c *Checker) moduleMember(m *Member, mod *Module, want Type) Type {
	s := mod.Scope.Syms[m.Name]
	if s == nil || (s.Priv && mod != c.mod) || s.Kind == SCMod {
		c.errf(m.Pos, "module %s has no public member %s", mod.Name, m.Name)
		return tVoid
	}
	m.Kind, m.Sym = MModule, s
	switch s.Kind {
	case SConst:
		cv := c.constOf(s)
		if cv == nil {
			return tVoid
		}
		if s.Untyped {
			w := unwrapWant(want)
			if w != nil && isNumeric(w) {
				return w
			}
			if cv.Kind == CFloat {
				return tUFlt
			}
			return tUInt
		}
		return s.Type
	case SFunc:
		if len(s.Fn.TypeParams) > 0 {
			c.errf(m.Pos, "generic function %s.%s must be called", mod.Name, m.Name)
			return tVoid
		}
		m.Method = c.instFn(s.Fn, map[string]Type{}, nil, m.Pos)
		return m.Method.FuncType()
	case SType:
		return mkTypeVal(c.typeFromSym(s, nil, m.Pos))
	case SModule:
		return &ModuleT{Mod: s.Mod}
	}
	return tVoid
}

func (c *Checker) staticMember(m *Member, t Type, want Type) Type {
	// enum variant
	if et, ok := t.(*EnumT); ok {
		c.resolveEnum(et)
		if vr := et.Variant(m.Name); vr != nil {
			m.Kind, m.Variant = MVariant, vr
			if len(vr.Fields) > 0 {
				c.errf(m.Pos, "variant %s carries data; write %s.%s(...)", vr.Name, et.Decl.Name, vr.Name)
			}
			return et
		}
	}
	// builtin type constants: u8.max, i32.min, Hp.min
	if bt, ok := c.builtinStaticProp(t, m.Name); ok {
		m.Kind, m.Builtin = MStatic, m.Name
		return bt
	}
	// static zero-arg function used as constant-like property is not allowed
	if c.hasMethodNamed(t, m.Name) {
		c.errf(m.Pos, "%s.%s is a function; call it with ()", t, m.Name)
		return tVoid
	}
	c.errf(m.Pos, "%s has no member %s", t, m.Name)
	return tVoid
}

func (c *Checker) builtinStaticProp(t Type, name string) (Type, bool) {
	switch name {
	case "min", "max":
		if isInt(t) || isFloat(t) {
			return t, true
		}
	case "inf", "nan", "epsilon":
		if isFloat(t) && kindOf(t) >= 0 {
			return t, true
		}
	case "bits":
		if isInt(t) {
			return tI64, true
		}
	}
	return nil, false
}

func (c *Checker) builtinTypeConst(m *Member) (*ConstVal, bool) {
	tv, ok := m.X.Ty().(*TypeValT)
	if !ok {
		return nil, false
	}
	t := tv.T
	switch m.Builtin {
	case "min", "max":
		if r, ok := t.(*RangedT); ok {
			if r.IsF {
				if m.Builtin == "min" {
					return &ConstVal{Kind: CFloat, F: r.FLo}, true
				}
				return &ConstVal{Kind: CFloat, F: r.FHi}, true
			}
			if m.Builtin == "min" {
				return &ConstVal{Kind: CInt, I: r.Lo}, true
			}
			return &ConstVal{Kind: CInt, I: r.Hi}, true
		}
		if isInt(t) {
			lo, hi := intRange(kindOf(numBase(t)))
			if m.Builtin == "min" {
				return &ConstVal{Kind: CInt, I: lo}, true
			}
			return &ConstVal{Kind: CInt, I: int64(hi), U: hi > 1<<63-1}, true
		}
	case "bits":
		return &ConstVal{Kind: CInt, I: int64(intBits(kindOf(numBase(t))))}, true
	}
	return nil, false
}

// ---------------- index ----------------

func (c *Checker) checkIndex(ix *Index) Type {
	xt := c.check(ix.X, nil)
	switch tv := xt.(type) {
	case *PtrT:
		if c.unsafeN == 0 {
			c.errf(ix.Pos, "indexing a raw pointer requires unsafe")
		}
		if len(ix.Idx) != 1 {
			c.errf(ix.Pos, "pointer index takes one integer")
		}
		for _, i := range ix.Idx {
			c.checkIntArg(i)
		}
		ix.Builtin = "ptr"
		return tv.Elem
	case *ArrayT:
		if len(ix.Idx) != 1 {
			c.errf(ix.Pos, "array index takes one integer")
		}
		for _, i := range ix.Idx {
			c.checkIntArg(i)
		}
		ix.Builtin = "array"
		return tv.Elem
	}
	if n, ok := isNullable(xt); ok {
		c.errf(ix.Pos, "%s may be null", n)
		return tVoid
	}
	slot, pre := c.pickSlot(xt, ix)
	if slot == nil {
		// through deref (Rc<List<T>>)
		if d := c.findMethodQuiet(xt, "deref"); d != nil {
			c.errf(ix.Pos, "index through a smart pointer: write (%s.deref())[...] or use a method", exprName(ix.X))
		}
		c.errf(ix.Pos, "%s cannot be indexed (it has no slot method)", xt)
		return tVoid
	}
	p, ok := slot.Ret.(*PtrT)
	if !ok {
		c.errf(ix.Pos, "slot must return a pointer")
		return tVoid
	}
	if len(ix.Idx) != len(slot.PTypes) {
		c.errf(ix.Pos, "%s takes %d index value(s)", xt, len(slot.PTypes))
	}
	for i, ie := range ix.Idx {
		if i < len(slot.PTypes) {
			if !(pre && i == 0) {
				c.check(ie, slot.PTypes[i].Type)
			}
			c.coerce(ie, slot.PTypes[i].Type, false)
		}
	}
	ix.Slot = slot
	return p.Elem
}

// pickSlot finds the slot method that x[i] calls. A type may declare
// several, such as v[0] and v["key"] on a JSON value: then the type of the
// first index picks one, and pre reports that it is already checked.
func (c *Checker) pickSlot(xt Type, ix *Index) (slot *FuncInst, pre bool) {
	var cands []mcand
	for _, cd := range c.methodCandidates(xt, "slot") {
		if len(cd.fd.TypeParams) == 0 && cd.fd.HasSelf {
			cands = append(cands, cd)
		}
	}
	if len(cands) == 0 {
		return nil, false
	}
	if len(cands) == 1 || len(ix.Idx) == 0 {
		cd := cands[0]
		return c.instFn(cd.fd, cd.env, cd.selfFor(xt), cd.fd.Pos), false
	}
	t := c.check(ix.Idx[0], nil)
	var first *FuncInst
	for _, cd := range cands {
		fi := c.instFn(cd.fd, cd.env, cd.selfFor(xt), cd.fd.Pos)
		if first == nil {
			first = fi
		}
		if len(fi.PTypes) != len(ix.Idx) {
			continue
		}
		pt := fi.PTypes[0].Type
		if t == pt || (t == Type(tUInt) || isInt(t)) && isInt(pt) {
			return fi, true
		}
	}
	return first, true
}

func (c *Checker) checkIntArg(e Expr) {
	t := c.check(e, tI64)
	if !isInt(t) {
		c.errf(e.P(), "index must be an integer, got %s", t)
		return
	}
	if t != Type(tI64) {
		e.setConv(nil)
	}
}

// ---------------- operators ----------------

var opMethods = map[string]string{"+": "opAdd", "-": "opSub", "*": "opMul", "/": "opDiv", "%": "opMod"}
var opRMethods = map[string]string{"+": "opRAdd", "-": "opRSub", "*": "opRMul", "/": "opRDiv"}

func (c *Checker) checkUnary(u *Unary, want Type) Type {
	switch u.Op {
	case "-":
		t := c.check(u.X, want)
		if t == Type(tUInt) || t == Type(tUFlt) {
			return t
		}
		if isNumeric(t) {
			if !isSigned(t) && !isFloat(t) {
				c.errf(u.Pos, "cannot negate unsigned %s", t)
			}
			return underRanged(t)
		}
		if fi := c.findMethodQuiet(t, "opNeg"); fi != nil {
			u.Method = fi
			return fi.Ret
		}
		c.errf(u.Pos, "cannot negate %s", t)
		return t
	case "!":
		t := c.check(u.X, tBool)
		c.coerce(u.X, tBool, false)
		_ = t
		return tBool
	case "~":
		t := c.check(u.X, want)
		if t == Type(tUInt) {
			return t
		}
		if !isInt(t) {
			c.errf(u.Pos, "~ needs an integer, got %s", t)
		}
		return underRanged(t)
	case "*":
		t := c.check(u.X, nil)
		p, ok := t.(*PtrT)
		if !ok {
			c.errf(u.Pos, "cannot dereference %s", t)
			return tVoid
		}
		if c.unsafeN == 0 {
			c.errf(u.Pos, "dereferencing a raw pointer requires unsafe")
		}
		return p.Elem
	case "&":
		var w Type
		if p, ok := want.(*PtrT); ok {
			w = p.Elem
		}
		t := c.check(u.X, w)
		if c.unsafeN == 0 {
			c.errf(u.Pos, "taking an address requires unsafe")
		}
		if !isPlaceExpr(u.X) {
			c.errf(u.Pos, "cannot take the address of this expression")
		}
		return mkPtr(t)
	}
	return tVoid
}

func (c *Checker) checkBinary(b *Binary, want Type) Type {
	switch b.Op {
	case "&&", "||":
		c.check(b.L, tBool)
		c.coerce(b.L, tBool, false)
		saveScope := c.scope
		c.pushScope()
		for _, s := range c.nullChecks(b.L, b.Op == "&&") {
			c.narrow(s)
		}
		c.narrowPaths(b.L, b.Op == "&&", b.R)
		c.check(b.R, tBool)
		c.coerce(b.R, tBool, false)
		c.scope = saveScope
		return tBool
	case "??":
		lt := c.check(b.L, nil)
		n, ok := isNullable(lt)
		if !ok {
			c.errf(b.Pos, "?? needs a nullable value on the left, got %s", lt)
			c.check(b.R, lt)
			return lt
		}
		var w Type = n.Elem
		if want != nil {
			if wn, ok := want.(*NullableT); ok && wn.Elem == n.Elem {
				w = want
			}
		}
		rt := c.check(b.R, w)
		if rn, ok := rt.(*NullableT); ok && rn == lt {
			return lt
		}
		c.coerce(b.R, n.Elem, false)
		return n.Elem
	}
	// order: check non-literal side first so literals adapt
	var lt, rt Type
	if isContextual(b.L) && !isContextual(b.R) {
		rt = c.check(b.R, nil)
		lt = c.check(b.L, c.operandWant(rt, b.Op, true))
	} else {
		var lw Type
		if isContextual(b.L) && isContextual(b.R) && want != nil && isNumeric(unwrapWant(want)) && !isCmp(b.Op) {
			lw = unwrapWant(want)
		}
		lt = c.check(b.L, lw)
		rt = c.check(b.R, c.operandWant(lt, b.Op, false))
	}
	return c.binaryResult(b.Op, b.L, b.R, lt, rt, b.Pos, b)
}

func isCmp(op string) bool {
	switch op {
	case "==", "!=", "<", "<=", ">", ">=":
		return true
	}
	return false
}

func (c *Checker) operandWant(other Type, op string, otherIsRight bool) Type {
	if other == Type(tUInt) || other == Type(tUFlt) {
		return nil
	}
	if _, ok := other.(*StructT); ok {
		return nil // operator methods decide
	}
	if op == "<<" || op == ">>" {
		if otherIsRight {
			return nil
		}
		return nil
	}
	return underRanged(other)
}

// binaryResult computes the result of l op r. b may be nil (compound assignment).
func (c *Checker) binaryResult(op string, le, re Expr, lt, rt Type, p Pos, bs ...*Binary) Type {
	var b *Binary
	if len(bs) > 0 {
		b = bs[0]
	}
	// null comparisons
	if op == "==" || op == "!=" {
		if lt == Type(tNull) || rt == Type(tNull) {
			other, oe := lt, le
			if lt == Type(tNull) {
				other, oe = rt, re
			}
			switch other.(type) {
			case *NullableT, *PtrT:
				if lt == Type(tNull) {
					le.setTy(other)
				} else {
					re.setTy(other)
				}
				if b != nil {
					b.Special = "null"
				}
				return tBool
			}
			c.errf(p, "%s is never null", exprName(oe))
			return tBool
		}
	}
	// untyped literal on both sides
	if (lt == Type(tUInt) || lt == Type(tUFlt)) && (rt == Type(tUInt) || rt == Type(tUFlt)) {
		if isCmp(op) {
			c.setLitType(le, c.defaultType(nil, lt))
			c.setLitType(re, c.defaultType(nil, rt))
			if lt != rt {
				c.errf(p, "cannot compare integer and float literals")
			}
			return tBool
		}
		if lt == Type(tUFlt) || rt == Type(tUFlt) {
			if lt == Type(tUInt) || rt == Type(tUInt) {
				c.errf(p, "cannot mix integer and float literals (write 2.0)")
			}
			return tUFlt
		}
		return tUInt
	}
	if lt == Type(tUInt) || lt == Type(tUFlt) {
		c.coerce(le, underRanged(rt), false)
		lt = le.Ty()
	}
	if rt == Type(tUInt) || rt == Type(tUFlt) {
		if op == "<<" || op == ">>" {
			c.setLitType(re, tI64)
			rt = tI64
		} else if _, ok := lt.(*StructT); ok {
			// struct op literal: decided by operator method
		} else {
			c.coerce(re, underRanged(lt), false)
			rt = re.Ty()
		}
	}
	l0, r0 := lt, rt
	lt, rt = underRanged(lt), underRanged(rt)
	if isNever(lt) || isNever(rt) {
		return tNever
	}
	switch op {
	case "==", "!=":
		if lt != rt {
			c.errf(p, "cannot compare %s with %s", l0, r0)
			return tBool
		}
		if !c.hasEq(lt) {
			c.errf(p, "%s values cannot be compared with ==", lt)
		}
		if b != nil && needsEqGlue(lt) {
			b.Special = "eq"
		}
		return tBool
	case "<", "<=", ">", ">=":
		if lt != rt {
			c.errf(p, "cannot compare %s with %s", l0, r0)
			return tBool
		}
		if isNumeric(lt) || kindOf(lt) == KChar {
			return tBool
		}
		if isStr(lt) {
			if b != nil {
				b.Special = "strcmp"
			}
			return tBool
		}
		if fi := c.findMethodQuiet(lt, "opCmp"); fi != nil && len(fi.PTypes) == 1 {
			if b != nil {
				b.Special, b.Method = "cmp", fi
			}
			return tBool
		}
		c.errf(p, "%s values are not ordered (define opCmp)", lt)
		return tBool
	case "&", "|", "^":
		if lt == Type(tBool) && rt == Type(tBool) {
			return tBool
		}
		if !isInt(lt) || lt != rt {
			c.errf(p, "%s needs two integers of the same type, got %s and %s", op, l0, r0)
		}
		return lt
	case "<<", ">>":
		if !isInt(lt) || !isInt(rt) {
			c.errf(p, "%s needs integers, got %s and %s", op, l0, r0)
		}
		return lt
	case "+", "-", "*", "/", "%":
		if isNumeric(lt) && lt == rt {
			if op == "%" && isFloat(lt) {
				if b != nil {
					b.Special = "fmod"
				}
			}
			return lt
		}
		// operator methods: l.opAdd(r), or r.opRMul(l) for scalar * vector
		if name, ok := opMethods[op]; ok {
			if fi := c.findOpMethod(lt, name, rt, re); fi != nil {
				if b != nil {
					b.Special, b.Method = "op", fi
				} else {
					opAssignMethods[p] = fi
				}
				return fi.Ret
			}
		}
		if name, ok := opRMethods[op]; ok {
			if fi := c.findOpMethod(rt, name, lt, le); fi != nil {
				if b != nil {
					b.Special, b.Method, b.Swap = "op", fi, true
				}
				return fi.Ret
			}
		}
		if isNumeric(lt) && isNumeric(rt) {
			c.errf(p, "mismatched types %s %s %s (no implicit conversions; convert one side explicitly)", l0, op, r0)
			return lt
		}
		if isStr(lt) && isStr(rt) && op == "+" {
			c.errf(p, "strings are not concatenated with +; use interpolation \"{a}{b}\"")
			return tStr
		}
		c.errf(p, "operator %s is not defined for %s and %s", op, l0, r0)
		return lt
	}
	c.errf(p, "unknown operator %s", op)
	return tVoid
}

// opAssignMethods records operator methods for compound assignments.
var opAssignMethods = map[Pos]*FuncInst{}

// findOpMethod finds an operator method on t taking an argument of type at.
func (c *Checker) findOpMethod(t Type, name string, at Type, ae Expr) *FuncInst {
	cands := c.methodCandidates(t, name)
	if len(cands) == 0 {
		return nil
	}
	// exact match first
	for _, cd := range cands {
		if len(cd.fd.TypeParams) > 0 || len(cd.fd.Params) != 1 {
			continue
		}
		fi := c.instFn(cd.fd, cd.env, t, ae.P())
		pt := fi.PTypes[0].Type
		if pt == at {
			return fi
		}
	}
	// literal argument adapting to the parameter
	if at == Type(tUInt) || at == Type(tUFlt) {
		for _, cd := range cands {
			if len(cd.fd.TypeParams) > 0 || len(cd.fd.Params) != 1 {
				continue
			}
			fi := c.instFn(cd.fd, cd.env, t, ae.P())
			pt := fi.PTypes[0].Type
			if isNumeric(pt) && !(at == Type(tUFlt) && isInt(pt)) {
				c.coerce(ae, pt, false)
				return fi
			}
		}
	}
	return nil
}

func needsEqGlue(t Type) bool {
	switch t.(type) {
	case *Prim:
		return isStr(t)
	case *DistinctT, *RangedT, *PtrT, *CFnT:
		return false
	}
	return true
}

func (c *Checker) hasEq(t Type) bool {
	switch v := t.(type) {
	case *Prim:
		return !isVoid(t)
	case *StructT:
		c.resolveStruct(v)
		for _, f := range v.Fields {
			if !c.hasEq(f.Type) {
				return false
			}
		}
		return true
	case *EnumT:
		c.resolveEnum(v)
		for _, vr := range v.Variants {
			for _, f := range vr.Fields {
				if !c.hasEq(f.Type) {
					return false
				}
			}
		}
		return true
	case *NullableT:
		return c.hasEq(v.Elem)
	case *TupleT:
		for _, e := range v.Elems {
			if !c.hasEq(e) {
				return false
			}
		}
		return true
	case *ArrayT:
		return c.hasEq(v.Elem)
	case *RangedT, *DistinctT, *PtrT, *CFnT:
		return true
	case *FuncT:
		return false
	case *CNamedT:
		return v.Kind == "enum" || v.Under != nil
	}
	return false
}

// ---------------- try, await, spawn ----------------

func (c *Checker) checkTry(v *Try) Type {
	t := c.check(v.X, nil)
	if inDefer > 0 {
		c.errf(v.Pos, "? is not allowed inside defer")
	}
	if c.cur == nil || c.cur.Kind == "par" {
		c.errf(v.Pos, "? cannot be used here")
		return tVoid
	}
	ret := c.cur.Ret
	if n, ok := isNullable(t); ok {
		v.Nullable = true
		if _, ok := isNullable(ret); !ok && ret != nil {
			c.errf(v.Pos, "? on a nullable value needs the function to return a nullable type, not %s", ret)
		}
		return n.Elem
	}
	r, ok := isResult(t)
	if !ok {
		c.errf(v.Pos, "? needs a result (T ! E) or nullable value, got %s", t)
		return t
	}
	if ret == nil {
		c.errf(v.Pos, "? inside a lambda needs an explicit result return type")
		return resultOk(r)
	}
	fr, ok := isResult(ret)
	if !ok {
		c.errf(v.Pos, "? passes the error up, but this function returns %s; change it to %s ! %s, or handle the error with .or(...)/.expect(...)/match", ret, ret, resultErr(r))
		return resultOk(r)
	}
	if resultErr(fr) != resultErr(r) {
		vr := c.fromVariant(resultErr(fr), resultErr(r))
		if vr == nil {
			c.errf(v.Pos, "error type %s does not convert to %s (declare `from %s` in %s)", resultErr(r), resultErr(fr), resultErr(r), resultErr(fr))
		}
		v.Wrap = vr
	}
	return resultOk(r)
}

func isAsyncCall(e Expr) (*Call, bool) {
	call, ok := e.(*Call)
	if !ok {
		return nil, false
	}
	return call, call.LazyTask
}

func (c *Checker) checkAwait(v *Await, want Type) Type {
	if call, ok := v.X.(*Call); ok {
		awaitDirect[call] = true
	}
	t := c.check(v.X, nil)
	if call, ok := v.X.(*Call); ok && call.Inst != nil && call.Inst.Decl.Async {
		// await f(x) of an async fn runs it inline
		return t
	}
	if call, ok := v.X.(*Call); ok && call.Kind == CMethod && call.Inst != nil && call.Inst.Decl.Async {
		return t
	}
	if el := c.taskElem(t); el != nil {
		v.OnTask = true
		if !isPlaceExpr(v.X) {
			// awaiting a temporary task is fine
		}
		return el
	}
	c.errf(v.Pos, "nothing to await: %s is not a Task or an async call", t)
	return t
}

// awaitDirect marks calls that appear directly under await.
var awaitDirect = map[*Call]bool{}

func (c *Checker) taskElem(t Type) Type {
	if st, ok := t.(*StructT); ok && st.Decl.Name == "Task" && st.Mod != nil && st.Mod.IsStd && len(st.Args) == 1 {
		return st.Args[0]
	}
	return nil
}

func (c *Checker) taskType(el Type, p Pos) Type {
	s := c.prelude.lookup("Task")
	if s == nil {
		c.errf(p, "Task is not available (std task not loaded)")
		return tVoid
	}
	return c.typeFromSym(s, []Type{el}, p)
}

func (c *Checker) checkSpawn(v *Spawn) Type {
	call, ok := v.X.(*Call)
	if !ok {
		c.errf(v.Pos, "spawn needs a function call")
		return tVoid
	}
	awaitDirect[call] = true
	t := c.check(call, nil)
	if call.RefMarked {
		c.errf(v.Pos, "a spawned task cannot take references to the caller's data")
	}
	for i, m := range call.Modes {
		if m == PRef || m == PView {
			c.errf(call.Final[i].P(), "a spawned call cannot take ref/view arguments; pass a copy")
		}
	}
	if call.Kind == CMethod && call.RecvMode != PCopy {
		c.errf(v.Pos, "a spawned method call needs a `self` (copy) receiver")
	}
	if call.Kind == CClosure {
		c.errf(v.Pos, "spawn needs a direct function call, not a closure")
	}
	c.Spawns = append(c.Spawns, v)
	return c.taskType(t, v.Pos)
}

// ---------------- lambdas ----------------

func (c *Checker) checkLambda(l *Lambda, want *FuncT) Type {
	if l.Ctx != nil {
		return l.T
	}
	ctx := &FnCtx{Parent: c.cur, Kind: "lambda", Lambda: l, Unsafe: c.cur != nil && c.cur.Unsafe}
	if want != nil && !hasTypeParams(want.Ret) {
		ctx.Ret = want.Ret
	}
	l.Ctx = ctx
	saveScope, saveCur := c.scope, c.cur
	c.scope = newScope(c.curScope())
	c.cur = ctx
	var ps []FParam
	for i := range l.Params {
		p := &l.Params[i]
		var pt Type
		mode := p.Mode
		if p.Type != nil {
			pt = c.resolveType(p.Type)
		} else if want != nil && i < len(want.Params) && !hasTypeParams(want.Params[i].Type) {
			pt = want.Params[i].Type
			if mode == PCopy {
				mode = want.Params[i].Mode
			}
		} else {
			c.errf(p.Pos, "cannot infer the type of lambda parameter %s; write it: (T %s) => ...", p.Name, p.Name)
			pt = tVoid
		}
		if want != nil && i < len(want.Params) && want.Params[i].Mode != mode && p.Type != nil {
			mode = want.Params[i].Mode
		}
		p.Mode = mode
		s := c.newSym(p.Name, SVar, pt)
		s.IsParam, s.Mode, s.Mutable = true, mode, mode != PView
		p.Sym = s
		if p.Name != "_" {
			c.scope.Syms[p.Name] = s
		}
		ps = append(ps, FParam{Mode: mode, Type: pt})
	}
	if want != nil && len(want.Params) != len(l.Params) {
		c.errf(l.Pos, "lambda takes %d parameter(s), expected %d", len(l.Params), len(want.Params))
	}
	var ret Type
	if b, ok := l.Body.(*Block); ok {
		bt := c.checkBlock(b, ctx.Ret, true)
		if ctx.Ret != nil {
			ret = ctx.Ret
			if b.Tail != nil {
				c.coerceReturn(b.Tail, ret)
			} else if !isVoid(ret) && !b.Diverges {
				if e, ok := isResult(ret); !(ok && isVoid(resultOk(e))) {
					c.errf(l.Pos, "lambda must return %s", ret)
				}
			}
		} else if b.Tail != nil {
			ret = c.defaultType(b.Tail, bt)
		} else if ctx.Ret != nil {
			ret = ctx.Ret
		} else {
			ret = tVoid
		}
	} else {
		bt := c.check(l.Body, ctx.Ret)
		if ctx.Ret != nil {
			ret = ctx.Ret
			c.coerceReturn(l.Body, ret)
		} else {
			ret = c.defaultType(l.Body, bt)
		}
	}
	if isNever(ret) {
		ret = tVoid
		if want != nil && want.Ret != nil && !hasTypeParams(want.Ret) {
			ret = want.Ret
		}
	}
	ctx.Ret = ret
	l.Ret = ret
	c.scope, c.cur = saveScope, saveCur
	c.Lambdas = append(c.Lambdas, l)
	ft := mkFunc(ps, ret)
	l.T = ft
	return ft
}

// ---------------- struct / array literals ----------------

func (c *Checker) checkStructLit(sl *StructLit, want Type) Type {
	var st Type
	if sl.Type != nil {
		st = c.resolveType(sl.Type)
	} else {
		w := unwrapWant(want)
		if sl.New && w != nil {
			if inner := c.derefTarget(w); inner != nil {
				w = inner
			}
		}
		st = w
		if st == nil {
			c.errf(sl.Pos, "cannot infer the type of this struct literal; write Type { ... }")
			return tVoid
		}
	}
	sl.ST = st
	switch tv := st.(type) {
	case *StructT:
		c.resolveStruct(tv)
		c.structHooks(tv)
		if why := c.abstractReason(tv); why != "" {
			c.errf(sl.Pos, "cannot build a %s: %s", tv, why)
		}
		final := make([]Expr, len(tv.Fields))
		for _, fi := range sl.Fields {
			f := tv.Field(fi.Name)
			if f == nil {
				c.errf(fi.Pos, "%s has no field %s", tv, fi.Name)
				c.check(fi.X, nil)
				continue
			}
			if f.Priv && fieldMod(f, tv) != c.mod {
				c.errf(fi.Pos, "field %s of %s is private", f.Name, tv)
			}
			if final[f.Index] != nil {
				c.errf(fi.Pos, "field %s set twice", fi.Name)
			}
			c.check(fi.X, f.Type)
			c.coerce(fi.X, f.Type, false)
			final[f.Index] = fi.X
		}
		var missing []string
		for i, f := range tv.Fields {
			if final[i] != nil {
				continue
			}
			if f.Default == nil {
				if _, isN := f.Type.(*NullableT); isN {
					// nullable fields default to null
					nl := &NullLit{EB: EB{Pos: sl.Pos}}
					nl.T = f.Type
					final[i] = nl
					continue
				}
				missing = append(missing, f.Name)
				continue
			}
			d := cloneExpr(f.Default)
			saveMod, saveScope, saveEnv := c.mod, c.scope, c.env
			c.mod, c.scope = fieldMod(f, tv), nil
			c.env = map[string]Type{}
			for i, tp := range tv.Decl.TypeParams {
				c.env[tp.Name] = tv.Args[i]
			}
			c.check(d, f.Type)
			c.coerce(d, f.Type, false)
			c.mod, c.scope, c.env = saveMod, saveScope, saveEnv
			final[i] = d
		}
		if len(missing) > 0 {
			c.errf(sl.Pos, "missing field(s) %s in %s literal", strings.Join(missing, ", "), tv)
		}
		sl.Final = final
		if sl.New {
			rt := c.rcOf(tv, sl.Pos)
			for _, cd := range c.staticCands(rt, "new") {
				if len(cd.fd.Params) == 1 && len(cd.fd.TypeParams) == 0 {
					sl.NewFn = c.instFn(cd.fd, cd.env, rt, sl.Pos)
				}
			}
			if sl.NewFn == nil {
				c.errf(sl.Pos, "Shared has no new(T) constructor")
			}
			return rt
		}
		return tv
	case *CNamedT:
		final := make([]Expr, len(tv.Fields))
		for _, fi := range sl.Fields {
			idx := -1
			for i, f := range tv.Fields {
				if f.Name == fi.Name {
					idx = i
				}
			}
			if idx < 0 {
				c.errf(fi.Pos, "%s has no field %s", tv, fi.Name)
				c.check(fi.X, nil)
				continue
			}
			c.check(fi.X, tv.Fields[idx].Type)
			c.coerce(fi.X, tv.Fields[idx].Type, false)
			final[idx] = fi.X
		}
		sl.Final = final
		return tv
	}
	if len(sl.Fields) == 0 && (want == nil || isVoid(want)) {
		return tVoid
	}
	c.errf(sl.Pos, "%s is not a struct", st)
	return tVoid
}

// derefTarget returns T for a smart pointer type (one with deref() : *T).
func (c *Checker) derefTarget(t Type) Type {
	if d := c.findMethodQuiet(t, "deref"); d != nil {
		if p, ok := d.Ret.(*PtrT); ok {
			return p.Elem
		}
	}
	return nil
}

func (c *Checker) rcOf(t Type, p Pos) Type {
	s := c.prelude.lookup("Shared")
	if s == nil {
		c.errf(p, "new needs std Shared")
		return tVoid
	}
	return c.typeFromSym(s, []Type{t}, p)
}

func (c *Checker) checkArrayLit(a *ArrayLit, want Type) Type {
	w := unwrapWant(want)
	var et Type
	isList := false
	if at, ok := w.(*ArrayT); ok {
		et = at.Elem
		if int64(len(a.Elems)) != at.N {
			c.errf(a.Pos, "array literal has %d elements, %s needs %d", len(a.Elems), at, at.N)
		}
	} else if st, ok := w.(*StructT); ok && st.Decl == c.listDecl && len(st.Args) == 1 {
		et = st.Args[0]
		isList = true
	}
	for i, el := range a.Elems {
		t := c.check(el, et)
		if et == nil {
			et = c.defaultType(el, t)
		} else {
			c.coerce(el, et, false)
		}
		_ = i
	}
	if et == nil {
		c.errf(a.Pos, "cannot infer the element type of an empty array literal")
		return tVoid
	}
	if isList {
		for _, cd := range c.staticCands(w, "new") {
			if len(cd.fd.Params) == 0 {
				a.ListNew = c.instFn(cd.fd, cd.env, w, a.Pos)
			}
		}
		a.ListPush = c.findMethodQuiet(w, "push")
		if a.ListNew == nil || a.ListPush == nil {
			c.errf(a.Pos, "List literal needs List.new() and push")
		}
		return w
	}
	return mkArray(int64(len(a.Elems)), et)
}

// listLits marks array literals that build a List.
var listLits = map[*ArrayLit]bool{}
