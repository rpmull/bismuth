package compiler

import (
	"fmt"
	"strings"
)

// ---------------- method lookup ----------------

type mcand struct {
	fd  *FnDecl
	env map[string]Type
	// owner is the base struct an inherited method is declared on (nil:
	// the type the method was looked up on)
	owner *StructT
}

// selfFor is the receiver type a candidate is instantiated with: the base
// that declares an inherited method, else the receiver's own type.
func (cd mcand) selfFor(t Type) Type {
	if cd.owner != nil {
		return cd.owner
	}
	return t
}

var implTargetCache = map[*ImplDecl]Type{}

func (c *Checker) matchImpl(id *ImplDecl, t Type) (map[string]Type, bool) {
	if tn, ok := id.Target.(*TyName); ok && tn.Mod == "" && len(tn.Args) == 0 {
		for _, tp := range id.TypeParams {
			if tp.Name == tn.Name {
				for _, b := range tp.Bounds {
					if !c.satisfies(t, b) {
						return nil, false
					}
				}
				// blanket impls apply to primitives only (no accidental matches)
				switch t.(type) {
				case *Prim, *RangedT, *DistinctT:
				default:
					if len(tp.Bounds) == 0 || tp.Bounds[0] != "Any" {
						return nil, false
					}
				}
				return map[string]Type{tn.Name: t}, true
			}
		}
	}
	saveMod, saveEnv, saveScope, saveSelf := c.mod, c.env, c.scope, c.selfType
	defer func() { c.mod, c.env, c.scope, c.selfType = saveMod, saveEnv, saveScope, saveSelf }()
	c.mod, c.scope, c.selfType = id.Mod, nil, nil
	if len(id.TypeParams) == 0 {
		tgt, ok := implTargetCache[id]
		if !ok {
			c.env = nil
			tgt = c.resolveType(id.Target)
			implTargetCache[id] = tgt
		}
		return map[string]Type{}, tgt == t
	}
	c.env = c.placeholderEnv(id.TypeParams, nil)
	tmpl := c.resolveType(id.Target)
	env := map[string]Type{}
	if !unify(tmpl, t, env) {
		return nil, false
	}
	for _, tp := range id.TypeParams {
		if env[tp.Name] == nil {
			return nil, false
		}
	}
	return env, true
}

func (c *Checker) methodCandidates(t Type, name string) []mcand {
	var r []mcand
	h := headOf(t)
	if h != "" {
		for _, e := range c.methods[h][name] {
			if env, ok := c.matchImpl(e.Impl, t); ok {
				r = append(r, mcand{fd: e.Fn, env: env})
			}
		}
	}
	if len(r) == 0 {
		// methods (with self) inherited from the structs t extends
		if st, ok := t.(*StructT); ok {
			c.resolveStruct(st)
			for b := st.Base; b != nil && len(r) == 0; b = b.Base {
				for _, e := range c.ownMethods(b)[name] {
					if e.Fn.HasSelf {
						r = append(r, mcand{fd: e.Fn, env: map[string]Type{}, owner: b})
					}
				}
			}
		}
	}
	if len(r) == 0 {
		for _, e := range c.methods["*blanket"][name] {
			if env, ok := c.matchImpl(e.Impl, t); ok {
				r = append(r, mcand{fd: e.Fn, env: env})
			}
		}
	}
	return r
}

func (c *Checker) hasMethodNamed(t Type, name string) bool {
	return len(c.methodCandidates(t, name)) > 0
}

// findMethodQuiet finds a non-generic method with self on t.
func (c *Checker) findMethodQuiet(t Type, name string) *FuncInst {
	for _, cd := range c.methodCandidates(t, name) {
		if len(cd.fd.TypeParams) == 0 && cd.fd.HasSelf {
			return c.instFn(cd.fd, cd.env, cd.selfFor(t), cd.fd.Pos)
		}
	}
	return nil
}

func (c *Checker) findMethod(t Type, name string, p Pos) *FuncInst {
	return c.findMethodQuiet(t, name)
}

// checkPrivMethod rejects a call to a `priv fn` method or static function
// from outside the module that declares it, as for private fields.
func (c *Checker) checkPrivMethod(fd *FnDecl, t Type, p Pos) {
	if fd.Priv && fd.Mod != nil && c.mod != nil && fd.Mod != c.mod {
		c.errf(p, "%s.%s is private to module %s", t, fd.Name, fd.Mod.Name)
	}
}

// ---------------- calls ----------------

// argPos marks calls that are direct call arguments (async calls there may
// become Task arguments).
var argPos = map[*Call]bool{}

func (c *Checker) checkCall(call *Call, want Type) Type {
	t := c.checkCall1(call, want)
	if call.Inst != nil && call.Inst.Decl.Async && !call.LazyTask {
		if !awaitDirect[call] && !argPos[call] {
			c.errf(call.Pos, "call to async fn %s must be awaited or spawned (await f(...) / spawn f(...))", call.Inst.Decl.Name)
		}
	}
	return t
}

func (c *Checker) checkCall1(call *Call, want Type) Type {
	for _, a := range call.Args {
		if ac, ok := a.X.(*Call); ok {
			argPos[ac] = true
		}
	}
	switch fn := call.Fn.(type) {
	case *Ident:
		if tp, ok := c.env[fn.Name]; ok && tp != nil {
			fn.T = mkTypeVal(tp)
			return c.typeCall(call, tp, want)
		}
		s := c.curScope().lookup(fn.Name)
		if s == nil {
			c.errf(fn.Pos, "undefined function %s%s", fn.Name, c.stdHint(fn.Name))
			c.checkArgsLoose(call)
			return tVoid
		}
		fn.Sym = s
		switch s.Kind {
		case SFunc:
			return c.callDecl(call, s.Fn, nil, nil, want)
		case SType:
			var targs []Type
			for _, ta := range call.TypeArgs {
				targs = append(targs, c.resolveType(ta))
			}
			t := c.typeFromSym(s, targs, fn.Pos)
			call.TypeArgs = nil // they belonged to the type
			if len(targs) == 0 {
				if st, ok := s.TypeDecl.(*StructDecl); ok && len(st.TypeParams) > 0 {
					// List() with expected List<T>
					if w, ok := unwrapWant(want).(*StructT); ok && w.Decl == st {
						t = w
					} else {
						c.errf(fn.Pos, "%s needs type arguments: %s<...>()", st.Name, st.Name)
						return tVoid
					}
				}
			}
			fn.T = mkTypeVal(t)
			return c.typeCall(call, t, want)
		case SVar:
			c.check(fn, nil)
			return c.closureCall(call, fn)
		case SBuiltin:
			c.errf(fn.Pos, "%s is a module", fn.Name)
			return tVoid
		}
		c.errf(fn.Pos, "%s is not callable", fn.Name)
		return tVoid
	case *Member:
		return c.memberCall(call, fn, want)
	case *EnumShort:
		w := unwrapWant(want)
		et, ok := w.(*EnumT)
		if !ok {
			c.errf(fn.Pos, "cannot infer the enum for .%s(...)", fn.Name)
			c.checkArgsLoose(call)
			return tVoid
		}
		c.resolveEnum(et)
		vr := et.Variant(fn.Name)
		if vr == nil {
			c.errf(fn.Pos, "%s has no variant %s", et, fn.Name)
			return et
		}
		fn.Variant = vr
		return c.variantCall(call, vr)
	case *TypeExprE:
		t := c.resolveType(fn.Type)
		fn.T = mkTypeVal(t)
		return c.typeCall(call, t, want)
	}
	ft := c.check(call.Fn, nil)
	switch ft.(type) {
	case *FuncT, *CFnT:
		return c.closureCall(call, call.Fn)
	}
	c.errf(call.Pos, "%s is not callable", ft)
	c.checkArgsLoose(call)
	return tVoid
}

func (c *Checker) checkArgsLoose(call *Call) {
	for _, a := range call.Args {
		c.check(a.X, nil)
	}
}

// cfnCall calls through a C function pointer, which needs unsafe: nothing
// checks that the address really is such a function.
func (c *Checker) cfnCall(call *Call, callee Expr, ft *CFnT) Type {
	if c.unsafeN == 0 {
		c.errf(call.Pos, "calling a C function pointer requires unsafe")
	}
	call.Kind = CCFn
	call.Callee = callee
	si := &sigInfo{ret: ft.Ret, variadic: ft.Variadic}
	for _, p := range ft.Params {
		si.ptypes = append(si.ptypes, FParam{Mode: PCopy, Type: p})
		si.names = append(si.names, "")
		si.defaults = append(si.defaults, nil)
	}
	c.bindArgs(call, si, map[string]Type{})
	return ft.Ret
}

func (c *Checker) closureCall(call *Call, callee Expr) Type {
	if cf, ok := callee.Ty().(*CFnT); ok {
		return c.cfnCall(call, callee, cf)
	}
	ft, ok := callee.Ty().(*FuncT)
	if !ok {
		c.errf(call.Pos, "%s is not callable", callee.Ty())
		c.checkArgsLoose(call)
		return tVoid
	}
	call.Kind = CClosure
	call.Callee = callee
	si := &sigInfo{ptypes: ft.Params, ret: ft.Ret}
	for range ft.Params {
		si.names = append(si.names, "")
		si.defaults = append(si.defaults, nil)
	}
	c.bindArgs(call, si, map[string]Type{})
	return ft.Ret
}

func (c *Checker) memberCall(call *Call, m *Member, want Type) Type {
	if id, ok := m.X.(*Ident); ok && id.Name == "super" && c.curScope().lookup("super") == nil {
		return c.superCall(call, m, want)
	}
	xt := c.check(m.X, nil)
	switch xv := xt.(type) {
	case *ModuleT:
		s := xv.Mod.Scope.Syms[m.Name]
		if s == nil || (s.Priv && xv.Mod != c.mod) {
			c.errf(m.Pos, "module %s has no public function %s", xv.Mod.Name, m.Name)
			c.checkArgsLoose(call)
			return tVoid
		}
		m.Kind, m.Sym = MModule, s
		switch s.Kind {
		case SFunc:
			return c.callDecl(call, s.Fn, nil, nil, want)
		case SType:
			var targs []Type
			for _, ta := range call.TypeArgs {
				targs = append(targs, c.resolveType(ta))
			}
			t := c.typeFromSym(s, targs, m.Pos)
			m.T = mkTypeVal(t)
			call.TypeArgs = nil
			return c.typeCall(call, t, want)
		}
		c.errf(m.Pos, "%s.%s is not callable", xv.Mod.Name, m.Name)
		return tVoid
	case *CModT:
		return c.cCall(call, m, xv.C)
	case *IntrinsicModT:
		if xv.Name == "core" && !coreIntrinsics[m.Name] {
			if cm := c.loadStd(stdRoot + ".core"); cm != nil && cm.Scope.Syms[m.Name] != nil {
				m.X.setTy(&ModuleT{Mod: cm})
				return c.memberCall(call, m, want)
			}
		}
		return c.intrinsicCall(call, xv.Name, m.Name, want)
	case *TypeValT:
		return c.staticCall(call, m, xv.T, want)
	}
	recv := xt
	if m.Safe {
		n, ok := isNullable(xt)
		if !ok {
			c.errf(m.Pos, "?. needs a nullable value; %s is never null", xt)
		} else {
			recv = n.Elem
			call.Safe = true
		}
	} else if n, ok := isNullable(xt); ok {
		if c.hasMethodNamed(n.Elem, m.Name) || m.Name == "str" {
			c.errf(m.Pos, "%s may be null: use ?.%s(...) or check it against null first", exprName(m.X), m.Name)
			recv = n.Elem
		}
	}
	if recv == Type(tUInt) || recv == Type(tUFlt) {
		recv = c.defaultType(m.X, recv)
	}
	t := c.methodCall(call, m, recv, want)
	if call.Safe && !isVoid(t) {
		return mkNullable(t)
	}
	return t
}

// superCall resolves super.name(args) in a method of a struct that
// extends another: the base's method, called on self without dispatch.
func (c *Checker) superCall(call *Call, m *Member, want Type) Type {
	self := &SelfExpr{EB: EB{Pos: m.X.P()}}
	var st *StructT
	if c.curScope().lookup("self") != nil {
		m.X = self
		st, _ = c.check(self, nil).(*StructT)
	}
	if st == nil || st.Base == nil {
		c.errf(self.Pos, "super is only valid in methods of a struct that extends another")
		c.checkArgsLoose(call)
		return tVoid
	}
	call.Super = true
	var cands []mcand
	for _, cd := range c.selfCands(st.Base, m.Name) {
		if cd.owner == nil {
			cd.owner = st.Base
		}
		cands = append(cands, cd)
	}
	if len(cands) == 0 {
		c.errf(m.Pos, "%s has no method %s", st.Base, m.Name)
		c.checkArgsLoose(call)
		return tVoid
	}
	for _, cd := range cands {
		if cd.fd.Body == nil && cd.fd.Virtual {
			c.errf(m.Pos, "%s.%s is required and has no body to call", cd.owner, m.Name)
			c.checkArgsLoose(call)
			return tVoid
		}
	}
	return c.callCands(call, cands, st, m, want)
}

// methodCall resolves recv.name(args).
func (c *Checker) methodCall(call *Call, m *Member, recv Type, want Type) Type {
	cands := c.selfCands(recv, m.Name)
	if len(cands) == 0 {
		// field holding a function
		if st, ok := recv.(*StructT); ok {
			c.resolveStruct(st)
			if f := st.Field(m.Name); f != nil {
				if _, isCFn := f.Type.(*CFnT); isCFn {
					m.Kind, m.Field = MField, f
					m.T = f.Type
					return c.closureCall(call, m)
				}
				if _, isFn := f.Type.(*FuncT); isFn {
					m.Kind, m.Field = MField, f
					m.T = f.Type
					return c.closureCall(call, m)
				}
			}
		}
		// universal builtins
		if t, ok := c.builtinMethod(call, m, recv, want); ok {
			return t
		}
		// smart pointer / slice fallbacks
		for _, via := range []string{"deref", "asSlice"} {
			vf := c.findMethodQuiet(recv, via)
			if vf == nil {
				continue
			}
			inner := vf.Ret
			if p, ok := inner.(*PtrT); ok && via == "deref" {
				inner = p.Elem
			} else if via == "deref" {
				continue
			}
			if len(c.selfCands(inner, m.Name)) > 0 || c.isBuiltinMethodName(inner, m.Name) {
				call.RecvVia = append(call.RecvVia, vf)
				return c.methodCall(call, m, inner, want)
			}
		}
		c.errf(m.Pos, "%s has no method %s", recv, m.Name)
		c.checkArgsLoose(call)
		return tVoid
	}
	return c.callCands(call, cands, recv, m, want)
}

func (c *Checker) selfCands(t Type, name string) []mcand {
	var r []mcand
	for _, cd := range c.methodCandidates(t, name) {
		if cd.fd.HasSelf {
			r = append(r, cd)
		}
	}
	return r
}

func (c *Checker) staticCands(t Type, name string) []mcand {
	var r []mcand
	for _, cd := range c.methodCandidates(t, name) {
		if !cd.fd.HasSelf {
			r = append(r, cd)
		}
	}
	return r
}

func (c *Checker) staticCall(call *Call, m *Member, t Type, want Type) Type {
	if et, ok := t.(*EnumT); ok {
		c.resolveEnum(et)
		if vr := et.Variant(m.Name); vr != nil {
			m.Kind, m.Variant = MVariant, vr
			// generic enum with inferred args from want
			if len(et.Args) > 0 && hasTypeParams(et) {
				if w, ok := unwrapWant(want).(*EnumT); ok && w.Decl == et.Decl {
					vr = w.Variant(m.Name)
				}
			}
			return c.variantCall(call, vr)
		}
	}
	if cands := c.staticCands(t, m.Name); len(cands) > 0 {
		m.Kind = MStatic
		return c.callCands(call, cands, t, nil, want)
	}
	if rt, ok := c.builtinStatic(call, m, t, want); ok {
		return rt
	}
	c.errf(m.Pos, "%s has no static function %s", t, m.Name)
	c.checkArgsLoose(call)
	return tVoid
}

// typeCall handles T(args): conversions for numeric types, T.new(args) otherwise.
func (c *Checker) typeCall(call *Call, t Type, want Type) Type {
	if isNumeric(t) || kindOf(t) == KChar || kindOf(t) == KBool {
		if _, ok := t.(*Prim); ok || isRangedOrDistinct(t) {
			return c.conversion(call, t)
		}
	}
	if _, ok := t.(*DistinctT); ok {
		return c.conversion(call, t)
	}
	if cands := c.staticCands(t, "new"); len(cands) > 0 {
		return c.callCands(call, cands, t, nil, want)
	}
	if st, ok := t.(*StructT); ok && len(call.Args) == 0 {
		// T() = all fields defaulted
		sl := &StructLit{EB: EB{Pos: call.Pos}}
		rt := c.checkStructLit(sl, st)
		call.Kind = CStructCtor
		call.Final = []Expr{sl}
		return rt
	}
	c.errf(call.Pos, "%s cannot be called (define a static fn new on it)", t)
	c.checkArgsLoose(call)
	return tVoid
}

func isRangedOrDistinct(t Type) bool {
	switch t.(type) {
	case *RangedT, *DistinctT:
		return true
	}
	return false
}

func (c *Checker) conversion(call *Call, to Type) Type {
	call.Kind = CConvert
	call.ConvTo = to
	if len(call.Args) != 1 || call.Args[0].Name != "" {
		c.errf(call.Pos, "conversion %s(x) takes one value", to)
		c.checkArgsLoose(call)
		return to
	}
	x := call.Args[0].X
	ft := c.check(x, nil)
	if ft == Type(tUInt) || ft == Type(tUFlt) {
		// literal: check it fits and adopt the target type
		if cv, ok := c.constEval(x); ok && isInt(to) && cv.Kind == CInt && !fitsInt(cv, to) {
			c.errf(call.Pos, "%d does not fit in %s; use %s.wrap(x) for wrapping or %s.clamp(x)", cv.I, rangeDesc(to), baseName(to), baseName(to))
		}
		if ft == Type(tUFlt) && isInt(to) {
			c.setLitType(x, tF64)
		} else if isNumeric(to) {
			c.setLitType(x, numBase(to))
		} else {
			c.setLitType(x, tI64)
		}
		call.Final = []Expr{x}
		return to
	}
	ok := false
	switch {
	case isNumeric(to) && isNumeric(ft):
		ok = true
	case kindOf(to) == KChar && isInt(ft):
		ok = true
	case isInt(to) && (kindOf(ft) == KChar || ft == Type(tBool)):
		ok = true
	case ft == to:
		ok = true
	}
	if d, isD := to.(*DistinctT); isD && !isNumeric(d.Base) && ft == d.Base {
		ok = true
	}
	if d, isD := ft.(*DistinctT); isD && d.Base == to {
		ok = true
	}
	if !ok {
		c.errf(call.Pos, "cannot convert %s to %s", ft, to)
	}
	if cv, cok := c.constEval(x); cok && isInt(to) && cv.Kind == CInt && !fitsInt(cv, to) {
		c.errf(call.Pos, "%d does not fit in %s; use %s.wrap(x)", cv.I, rangeDesc(to), baseName(to))
	}
	call.Final = []Expr{x}
	return to
}

func baseName(t Type) string { return t.String() }

func (c *Checker) variantCall(call *Call, vr *Variant) Type {
	call.Kind = CVariant
	call.Variant = vr
	si := &sigInfo{}
	for _, f := range vr.Fields {
		si.names = append(si.names, f.Name)
		si.ptypes = append(si.ptypes, FParam{Type: f.Type})
		si.defaults = append(si.defaults, nil)
	}
	c.bindArgs(call, si, map[string]Type{})
	return vr.Enum
}

// ---------------- binding ----------------

type sigInfo struct {
	names    []string
	defaults []Expr
	ptypes   []FParam
	ret      Type
	tparams  []TypeParam
	variadic bool
	defMod   *Module
	defEnv   map[string]Type
	defSelf  Type
}

func (c *Checker) declSig(fd *FnDecl, env map[string]Type, self Type) *sigInfo {
	full := c.placeholderEnv(fd.TypeParams, env)
	ps, ret := c.fnSig(fd, full, self)
	si := &sigInfo{ptypes: ps, ret: ret, tparams: fd.TypeParams, defMod: fd.Mod, defEnv: env, defSelf: self}
	for _, p := range fd.Params {
		si.names = append(si.names, p.Name)
		si.defaults = append(si.defaults, p.Default)
	}
	return si
}

// callDecl calls a free function declaration.
func (c *Checker) callDecl(call *Call, fd *FnDecl, implEnv map[string]Type, self Type, want Type) Type {
	if implEnv == nil {
		implEnv = map[string]Type{}
	}
	if fd.HasSelf && self == nil {
		c.errf(call.Pos, "%s is a method", fd.Name)
	}
	si := c.declSig(fd, implEnv, self)
	si.variadic = fd.Variadic
	inf := map[string]Type{}
	for k, v := range implEnv {
		inf[k] = v
	}
	if len(call.TypeArgs) > 0 {
		// the leading type arguments may be given and the rest inferred
		// from the arguments: db.query<Score>(sql, 1000)
		if len(call.TypeArgs) > len(fd.TypeParams) {
			c.errf(call.Pos, "%s expects %d type argument(s), got %d", fd.Name, len(fd.TypeParams), len(call.TypeArgs))
		}
		for i, ta := range call.TypeArgs {
			if i < len(fd.TypeParams) {
				inf[fd.TypeParams[i].Name] = c.resolveType(ta)
			}
		}
	}
	// the expected type can fix the return type's params: let List<int> xs = make()
	if want != nil && hasTypeParams(si.ret) {
		tmp := map[string]Type{}
		if unify(si.ret, want, tmp) {
			for k, v := range tmp {
				if inf[k] == nil {
					inf[k] = v
				}
			}
		}
	}
	if !c.bindArgs(call, si, inf) {
		return tVoid
	}
	if fd.Unsafe && c.unsafeN == 0 {
		c.errf(call.Pos, "%s is unsafe; call it inside unsafe { }", fd.Name)
	}
	fi := c.instFn(fd, inf, self, call.Pos)
	call.Inst = fi
	if call.Kind == CUnresolved {
		call.Kind = CFunc
	}
	return fi.Ret
}

// callCands picks among overloads and calls the method.
func (c *Checker) callCands(call *Call, cands []mcand, recv Type, m *Member, want Type) Type {
	pre := c.precheck(call)
	var ok []mcand
	for _, cd := range cands {
		if c.candFits(call, cd, recv, pre) {
			ok = append(ok, cd)
		}
	}
	var pick mcand
	switch {
	case len(ok) == 1:
		pick = ok[0]
	case len(ok) == 0:
		if len(cands) == 1 {
			pick = cands[0] // report precise errors via binding
		} else {
			var sigs []string
			for _, cd := range cands {
				sigs = append(sigs, c.sigString(cd, recv))
			}
			name := cands[0].fd.Name
			c.errf(call.Pos, "no overload of %s matches these arguments; candidates:\n    %s", name, strings.Join(sigs, "\n    "))
			c.checkArgsLoose(call)
			return tVoid
		}
	default:
		// prefer exact parameter types
		best, bestScore, tie := ok[0], -1, false
		for _, cd := range ok {
			s := c.exactScore(call, cd, recv, pre)
			if s > bestScore {
				best, bestScore, tie = cd, s, false
			} else if s == bestScore {
				tie = true
			}
		}
		if tie {
			c.errf(call.Pos, "ambiguous call to %s", ok[0].fd.Name)
		}
		pick = best
	}
	fd := pick.fd
	c.checkPrivMethod(fd, recv, call.Pos)
	if m != nil {
		call.Kind = CMethod
		call.Recv = m.X
		call.RecvMode = fd.SelfMode
		if fd.SelfMode == PRef {
			if !call.RefMarked {
				c.errf(call.Pos, "%s mutates %s: mark the call with ref (`ref %s.%s(...)`)", fd.Name, exprName(m.X), exprName(m.X), fd.Name)
			}
			if len(call.RecvVia) == 0 || call.RecvVia[len(call.RecvVia)-1].Decl.Name == "deref" {
				if len(call.RecvVia) == 0 {
					if !isPlaceExpr(m.X) {
						c.errf(call.Pos, "cannot call mutating method %s on a temporary value", fd.Name)
					} else {
						c.checkMutablePlace(m.X, call.Pos, "mutate")
					}
				}
			} else {
				c.errf(call.Pos, "cannot call mutating method %s through %s", fd.Name, call.RecvVia[len(call.RecvVia)-1].Decl.Name)
			}
			if call.Safe {
				c.errf(call.Pos, "cannot call a mutating method through ?.")
			}
		} else if call.RefMarked && len(call.RecvVia) == 0 {
			c.warnf(call.Pos, "%s does not mutate its receiver; drop the ref", fd.Name)
		}
	}
	self := pick.selfFor(recv)
	if pick.owner != nil && m != nil && len(call.RecvVia) == 0 && m.X.Ty() == recv {
		// an inherited method gets the receiver as the base it is declared on
		m.X.setConv(pick.owner)
	}
	t := c.callDecl(call, fd, pick.env, self, want)
	if m != nil {
		call.Kind = CMethod
		if st, ok := recv.(*StructT); ok && !call.Super {
			if sl := c.virtualSlot(st, fd); sl != nil {
				call.VSlot, call.VRecv = sl, st
			}
		}
	}
	return t
}

// virtualSlot is the virtual slot fd fills when called on a receiver of
// static type st, or nil when fd is not a virtual method.
func (c *Checker) virtualSlot(st *StructT, fd *FnDecl) *VSlot {
	if !st.Poly || !fd.HasSelf {
		return nil
	}
	c.resolveVirtuals(st)
	sl := st.Slot(fd.Name)
	if sl == nil || st.Impls[sl.Index].Fn != fd {
		return nil
	}
	return sl
}

func (c *Checker) sigString(cd mcand, recv Type) string {
	si := c.declSig(cd.fd, cd.env, recv)
	var ps []string
	for i, p := range si.ptypes {
		ps = append(ps, fmt.Sprintf("%s%s %s", p.Mode, p.Type, si.names[i]))
	}
	return fmt.Sprintf("%s(%s)", cd.fd.Name, strings.Join(ps, ", "))
}

// precheck checks non-contextual arguments without an expected type.
func (c *Checker) precheck(call *Call) map[Expr]Type {
	pre := map[Expr]Type{}
	for _, a := range call.Args {
		if isContextual(a.X) {
			continue
		}
		pre[a.X] = c.check(a.X, nil)
	}
	return pre
}

func (c *Checker) slotArgs(call *Call, names []string, defaults []Expr, quiet bool) ([]int, bool) {
	// returns for each call arg the parameter index
	idx := make([]int, len(call.Args))
	used := make([]bool, len(names))
	pos := 0
	for i, a := range call.Args {
		if a.Name == "" {
			if pos >= len(names) {
				return nil, false
			}
			idx[i] = pos
			used[pos] = true
			pos++
			continue
		}
		found := -1
		for j, n := range names {
			if n == a.Name {
				found = j
			}
		}
		if found < 0 || used[found] {
			return nil, false
		}
		idx[i] = found
		used[found] = true
	}
	for j := range names {
		if !used[j] && defaults[j] == nil {
			return nil, false
		}
	}
	return idx, true
}

func (c *Checker) candFits(call *Call, cd mcand, recv Type, pre map[Expr]Type) bool {
	if len(call.TypeArgs) > len(cd.fd.TypeParams) {
		return false
	}
	si := c.declSig(cd.fd, cd.env, recv)
	idx, ok := c.slotArgs(call, si.names, si.defaults, true)
	if !ok {
		return false
	}
	inf := map[string]Type{}
	for i, a := range call.Args {
		pt := si.ptypes[idx[i]].Type
		if t, ok := pre[a.X]; ok {
			if hasTypeParams(pt) {
				if !unify(pt, t, inf) && !c.taskArgFits(pt, a.X, t, inf) {
					return false
				}
				continue
			}
			if !c.assignable(t, pt) && !c.taskArgFits(pt, a.X, t, inf) && !(t == Type(tUInt) && isNumeric(pt)) {
				return false
			}
			continue
		}
		if !c.contextualFits(a.X, pt) {
			return false
		}
	}
	return true
}

func (c *Checker) exactScore(call *Call, cd mcand, recv Type, pre map[Expr]Type) int {
	si := c.declSig(cd.fd, cd.env, recv)
	idx, _ := c.slotArgs(call, si.names, si.defaults, true)
	s := 0
	for i, a := range call.Args {
		pt := si.ptypes[idx[i]].Type
		if t, ok := pre[a.X]; ok && t == pt {
			s += 2
		}
		if _, isF := a.X.(*FloatLit); isF && isFloat(pt) {
			s++
		}
		if _, isI := a.X.(*IntLit); isI && isInt(pt) {
			s++
		}
	}
	return s
}

func (c *Checker) contextualFits(e Expr, pt Type) bool {
	w := unwrapWant(pt)
	switch v := e.(type) {
	case *IntLit:
		return w != nil && isNumeric(w) || hasTypeParams(pt)
	case *FloatLit:
		return w != nil && isFloat(w) || hasTypeParams(pt)
	case *Unary:
		return c.contextualFits(v.X, pt)
	case *Paren:
		return c.contextualFits(v.X, pt)
	case *NullLit:
		switch pt.(type) {
		case *NullableT, *PtrT:
			return true
		}
		return hasTypeParams(pt)
	case *Lambda:
		ft, ok := pt.(*FuncT)
		return ok && len(ft.Params) == len(v.Params)
	case *StructLit:
		switch w.(type) {
		case *StructT, *CNamedT:
			return true
		}
		return false
	case *EnumShort:
		if et, ok := w.(*EnumT); ok {
			c.resolveEnum(et)
			return et.Variant(v.Name) != nil
		}
		return false
	}
	return true
}

func (c *Checker) taskArgFits(pt Type, arg Expr, at Type, inf map[string]Type) bool {
	call, ok := arg.(*Call)
	if !ok || call.Inst == nil || !call.Inst.Decl.Async {
		return false
	}
	el := c.taskElemTmpl(pt)
	if el == nil {
		return false
	}
	return unify(el, at, inf)
}

// taskElemTmpl returns the element of a (possibly templated) Task<X>.
func (c *Checker) taskElemTmpl(t Type) Type {
	if st, ok := t.(*StructT); ok && st.Decl.Name == "Task" && st.Mod != nil && st.Mod.IsStd && len(st.Args) == 1 {
		return st.Args[0]
	}
	return nil
}

// bindArgs matches arguments to parameters, infers type parameters (into
// inf) and checks every argument.
func (c *Checker) bindArgs(call *Call, si *sigInfo, inf map[string]Type) bool {
	n := len(si.ptypes)
	slots := make([]Expr, n)
	refs := make([]bool, n)
	pos := 0
	okAll := true
	for _, a := range call.Args {
		i := -1
		if a.Name == "" {
			if pos < n {
				i = pos
				pos++
			} else if si.variadic {
				t := c.check(a.X, nil)
				t = c.defaultType(a.X, t)
				if t == Type(tF32) {
					a.X.setConv(tF64) // C default promotion
				}
				call.Variadic = append(call.Variadic, a.X)
				continue
			} else {
				c.errf(a.X.P(), "too many arguments (expected %d)", n)
				c.check(a.X, nil)
				okAll = false
				continue
			}
		} else {
			for j, nm := range si.names {
				if nm == a.Name {
					i = j
				}
			}
			if i < 0 {
				c.errf(a.X.P(), "no parameter named %s", a.Name)
				c.check(a.X, nil)
				okAll = false
				continue
			}
		}
		if slots[i] != nil {
			c.errf(a.X.P(), "parameter %s given twice", si.names[i])
			okAll = false
			continue
		}
		slots[i] = a.X
		refs[i] = a.Ref
	}
	// defaults
	isDefault := make([]bool, n)
	for i := range slots {
		if slots[i] == nil {
			if si.defaults[i] != nil {
				slots[i] = cloneExpr(si.defaults[i])
				isDefault[i] = true
			} else {
				nm := si.names[i]
				if nm == "" {
					nm = fmt.Sprintf("#%d", i+1)
				}
				c.errf(call.Pos, "missing argument %s", nm)
				okAll = false
			}
		}
	}
	tmplHas := func(i int) bool { return hasTypeParams(si.ptypes[i].Type) }
	cur := func(i int) Type { return c.subst(si.ptypes[i].Type, inf) }
	// pass 1: non-contextual
	for i, a := range slots {
		if a == nil || isDefault[i] || isContextual(a) {
			continue
		}
		w := cur(i)
		if hasTypeParams(w) || c.taskElemTmpl(w) != nil {
			w = nil
		}
		t := c.check(a, w)
		if call2, ok := a.(*Call); ok && call2.Inst != nil && call2.Inst.Decl.Async && !awaitDirect[call2] {
			if el := c.taskElemTmpl(si.ptypes[i].Type); el != nil {
				unify(el, t, inf)
				call2.LazyTask = true
				call2.T = c.taskType(t, call2.Pos)
				c.Spawns = append(c.Spawns, &Spawn{EB: EB{Pos: call2.Pos, T: call2.T}, X: call2, ID: -len(c.Spawns) - 1})
				continue
			}
		}
		if tmplHas(i) {
			if !unify(si.ptypes[i].Type, c.defaultType(a, t), inf) {
				c.errf(a.P(), "argument of type %s does not match parameter type %s", t, c.subst(si.ptypes[i].Type, inf))
				okAll = false
			}
		}
	}
	// pass 2: contextual non-lambdas
	for i, a := range slots {
		if a == nil || isDefault[i] || !isContextual(a) {
			continue
		}
		if _, isL := a.(*Lambda); isL {
			continue
		}
		w := cur(i)
		if hasTypeParams(w) {
			w = nil
		}
		t := c.check(a, w)
		if tmplHas(i) {
			unify(si.ptypes[i].Type, c.defaultType(a, t), inf)
		}
	}
	// pass 3: lambdas
	for i, a := range slots {
		l, isL := a.(*Lambda)
		if !isL || isDefault[i] {
			continue
		}
		w := cur(i)
		wf, _ := w.(*FuncT)
		if wf == nil {
			if !hasTypeParams(w) {
				c.errf(a.P(), "a lambda cannot be passed as %s", w)
			}
		}
		t := c.checkLambda(l, wf)
		if tmplHas(i) {
			unify(si.ptypes[i].Type, t, inf)
		}
	}
	for _, tp := range si.tparams {
		if inf[tp.Name] == nil {
			c.errf(call.Pos, "cannot infer type parameter %s; give it explicitly: <...>", tp.Name)
			inf[tp.Name] = tVoid
			okAll = false
		}
	}
	// final coercions and modes
	call.Final = slots
	call.Modes = make([]ParamMode, n)
	for i, a := range slots {
		if a == nil {
			continue
		}
		pt := c.subst(si.ptypes[i].Type, inf)
		mode := si.ptypes[i].Mode
		call.Modes[i] = mode
		if isDefault[i] {
			saveMod, saveScope, saveEnv, saveSelf := c.mod, c.scope, c.env, c.selfType
			if si.defMod != nil {
				c.mod = si.defMod
			}
			c.scope = nil
			c.env = inf
			c.selfType = si.defSelf
			c.check(a, pt)
			c.coerce(a, pt, false)
			c.mod, c.scope, c.env, c.selfType = saveMod, saveScope, saveEnv, saveSelf
			continue
		}
		if call2, ok := a.(*Call); ok && call2.LazyTask {
			continue
		}
		if a.Ty() == nil {
			c.check(a, pt)
		}
		if mode != PCopy && structUpcast(a.Ty(), pt) {
			// a struct passed by address as a struct it extends
			a.setConv(pt)
		} else {
			c.coerce(a, pt, false)
		}
		switch mode {
		case PRef:
			if !refs[i] {
				c.errf(a.P(), "parameter %s takes a reference: pass `ref %s`", si.names[i], exprName(a))
			}
			if !isPlaceExpr(a) {
				c.errf(a.P(), "only variables, fields and elements can be passed by ref")
			} else {
				// a ref T parameter can't store null; a ref T? one could
				if _, nul := isNullable(pt); !nul || !c.narrowedWhole(a, a.P(), "pass by ref") {
					c.checkMutablePlace(a, a.P(), "pass by ref")
				}
			}
		default:
			if refs[i] {
				c.errf(a.P(), "parameter %s is not a ref parameter; remove `ref`", si.names[i])
			}
		}
	}
	return okAll
}

// ---------------- builtin methods & statics ----------------

func (c *Checker) isBuiltinMethodName(t Type, name string) bool {
	switch name {
	case "str", "hash":
		return true
	case "bytes":
		st, ok := t.(*StructT)
		return ok && st.Packed
	}
	return false
}

// builtinMethod handles methods every type has: x.str(), x.hash(),
// packed.bytes().
func (c *Checker) builtinMethod(call *Call, m *Member, recv Type, want Type) (Type, bool) {
	switch m.Name {
	case "str":
		if len(call.Args) != 0 {
			return nil, false
		}
		call.Kind, call.Builtin, call.Recv, call.RecvMode = CBuiltin, "str", m.X, PView
		return tStr, true
	case "hash":
		if len(call.Args) != 0 || !c.hasEq(recv) {
			return nil, false
		}
		call.Kind, call.Builtin, call.Recv, call.RecvMode = CBuiltin, "hash", m.X, PView
		return tU64, true
	case "bytes":
		st, ok := recv.(*StructT)
		if !ok || !st.Packed || len(call.Args) != 0 {
			return nil, false
		}
		c.checkPlainData(st, call.Pos)
		call.Kind, call.Builtin, call.Recv, call.RecvMode = CBuiltin, "bytes", m.X, PView
		return mkArray(st.Size, tU8), true
	}
	return nil, false
}

func (c *Checker) checkPlainData(t Type, p Pos) bool {
	switch v := t.(type) {
	case *Prim:
		if isStr(t) || isVoid(t) {
			c.errf(p, "%s is not plain data (packed byte encoding needs fixed-size fields)", t)
			return false
		}
		return true
	case *RangedT, *DistinctT:
		return c.checkPlainData(numBase(t), p)
	case *StructT:
		c.resolveStruct(v)
		for _, f := range v.Fields {
			if !c.checkPlainData(f.Type, p) {
				return false
			}
		}
		return true
	case *ArrayT:
		return c.checkPlainData(v.Elem, p)
	case *EnumT:
		c.resolveEnum(v)
		if v.HasPayload() {
			c.errf(p, "%s carries data and is not plain data", t)
			return false
		}
		return true
	}
	c.errf(p, "%s is not plain data", t)
	return false
}

// checkEncodable reports types the generated binary encoding cannot handle.
func (c *Checker) checkEncodable(t Type, p Pos) {
	switch v := t.(type) {
	case *Prim:
		if isVoid(t) {
			c.errf(p, "void cannot be encoded")
		}
	case *RangedT, *DistinctT:
	case *StructT:
		if v.Decl == c.listDecl {
			c.checkEncodable(v.Args[0], p)
			return
		}
		c.resolveStruct(v)
		for _, f := range v.Fields {
			if _, isPtr := f.Type.(*PtrT); isPtr {
				c.errf(p, "%s cannot be sent: field %s is a raw pointer", v, f.Name)
				return
			}
			c.checkEncodable(f.Type, p)
		}
	case *EnumT:
		c.resolveEnum(v)
		for _, vr := range v.Variants {
			for _, f := range vr.Fields {
				c.checkEncodable(f.Type, p)
			}
		}
	case *NullableT:
		c.checkEncodable(v.Elem, p)
	case *TupleT:
		for _, e := range v.Elems {
			c.checkEncodable(e, p)
		}
	case *ArrayT:
		c.checkEncodable(v.Elem, p)
	default:
		c.errf(p, "%s cannot be encoded (pointers and functions have no wire form)", t)
	}
}

func (c *Checker) preludeType(name string, p Pos) Type {
	s := c.prelude.lookup(name)
	if s == nil || s.Kind != SType {
		c.errf(p, "std type %s is not available", name)
		return tVoid
	}
	return c.typeFromSym(s, nil, p)
}

// builtinStatic: T.wrap/clamp/check for numeric & ranged types, T.fromBytes.
func (c *Checker) builtinStatic(call *Call, m *Member, t Type, want Type) (Type, bool) {
	switch m.Name {
	case "wrap", "clamp", "check":
		if !isNumeric(t) {
			return nil, false
		}
		if _, isD := t.(*DistinctT); isD {
			return nil, false
		}
		if m.Name == "wrap" && !isInt(t) {
			c.errf(m.Pos, "wrap is only defined for integer types")
		}
		if m.Name == "wrap" {
			if _, isR := t.(*RangedT); isR {
				c.errf(m.Pos, "ranged types cannot wrap; use clamp or check")
			}
		}
		call.Kind, call.Builtin, call.ConvTo = CBuiltin, m.Name, t
		if len(call.Args) != 1 {
			c.errf(call.Pos, "%s.%s takes one value", t, m.Name)
			c.checkArgsLoose(call)
			return t, true
		}
		x := call.Args[0].X
		xt := c.check(x, nil)
		if xt == Type(tUInt) || xt == Type(tUFlt) {
			if isFloat(t) || xt == Type(tUFlt) {
				c.setLitType(x, tF64)
			} else {
				c.setLitType(x, tI64)
			}
			xt = x.Ty()
		}
		if !isNumeric(xt) {
			c.errf(x.P(), "%s.%s needs a number, got %s", t, m.Name, xt)
		}
		call.Final = []Expr{x}
		if m.Name == "check" {
			return c.mkResult(t, c.preludeType("RangeError", m.Pos), m.Pos), true
		}
		return t, true
	case "fromBytes":
		st, ok := t.(*StructT)
		if !ok || !st.Packed {
			return nil, false
		}
		c.checkPlainData(st, call.Pos)
		call.Kind, call.Builtin, call.ConvTo = CBuiltin, "fromBytes", t
		if len(call.Args) != 1 {
			c.errf(call.Pos, "fromBytes takes one byte buffer")
			c.checkArgsLoose(call)
			return t, true
		}
		x := call.Args[0].X
		xt := c.check(x, nil)
		ok2 := false
		if a, isA := xt.(*ArrayT); isA && a.Elem == Type(tU8) {
			ok2 = true
		} else if as := c.findMethodQuiet(xt, "asSlice"); as != nil && c.sliceElem(as.Ret) == Type(tU8) {
			ok2 = true
		} else if c.sliceElem(xt) == Type(tU8) {
			ok2 = true
		}
		if !ok2 {
			c.errf(x.P(), "fromBytes needs bytes ([N]u8, Slice<u8> or List<u8>), got %s", xt)
		}
		call.Final = []Expr{x}
		return c.mkResult(t, c.preludeType("DecodeError", m.Pos), m.Pos), true
	}
	return nil, false
}

func (c *Checker) sliceElem(t Type) Type {
	if st, ok := t.(*StructT); ok && st.Decl.Name == "Slice" && st.Mod != nil && st.Mod.IsStd && len(st.Args) == 1 {
		return st.Args[0]
	}
	return nil
}

// ---------------- intrinsics: mem.* and core.* ----------------

// coreIntrinsics are compiler-provided core.* functions; other core.x
// names refer to the std core module.
var coreIntrinsics = map[string]bool{"fmt": true, "fmtQuoted": true, "hash": true, "typeName": true, "fields": true,
	"checkIndex": true, "checks": true, "strData": true, "strBuf": true, "strLen": true, "makeStr": true, "fnAddr": true,
	"atomicAdd": true, "atomicXchg": true, "atomicStore": true, "atomicLoad": true, "atomicCas": true,
	"fsqrt": true, "fabs": true, "bitcast": true, "callPtr": true, "static": true,
	"encode": true, "decode": true, "shader": true, "serialize": true, "deserialize": true}

func (c *Checker) typeArg(call *Call, i int) Type {
	if i < len(call.TypeArgs) {
		return c.resolveType(call.TypeArgs[i])
	}
	return nil
}

func (c *Checker) intrinsicCall(call *Call, mod, name string, want Type) Type {
	call.Kind, call.Builtin = CBuiltin, mod+"."+name
	args := func(n int) bool {
		if len(call.Args) != n {
			c.errf(call.Pos, "%s.%s takes %d argument(s)", mod, name, n)
			c.checkArgsLoose(call)
			return false
		}
		return true
	}
	needUnsafe := func() {
		if c.unsafeN == 0 {
			c.errf(call.Pos, "%s.%s requires unsafe", mod, name)
		}
	}
	ptrArg := func(i int, elem Type) Type {
		x := call.Args[i].X
		var w Type
		if elem != nil {
			w = mkPtr(elem)
		}
		t := c.check(x, w)
		if w != nil {
			c.coerce(x, w, false)
		}
		p, ok := t.(*PtrT)
		if !ok {
			c.errf(x.P(), "expected a pointer, got %s", t)
			return tVoid
		}
		return p.Elem
	}
	intArg := func(i int) {
		x := call.Args[i].X
		c.check(x, tI64)
		c.coerce(x, tI64, false)
	}
	setFinal := func() {
		for _, a := range call.Args {
			call.Final = append(call.Final, a.X)
		}
	}
	defer setFinal()
	if mod == "mem" {
		switch name {
		case "alloc", "allocZeroed":
			needUnsafe()
			t := c.typeArg(call, 0)
			if t == nil {
				c.errf(call.Pos, "mem.%s needs a type: mem.%s<T>(n)", name, name)
				t = tU8
			}
			call.ConvTo = t
			if args(1) {
				intArg(0)
			}
			return mkPtr(t)
		case "realloc":
			needUnsafe()
			if !args(2) {
				return tVoid
			}
			t := c.typeArg(call, 0)
			el := ptrArg(0, t)
			intArg(1)
			call.ConvTo = el
			return mkPtr(el)
		case "free":
			needUnsafe()
			if args(1) {
				ptrArg(0, nil)
			}
			return tVoid
		case "write":
			needUnsafe()
			if !args(3) {
				return tVoid
			}
			el := ptrArg(0, c.typeArg(call, 0))
			intArg(1)
			c.check(call.Args[2].X, el)
			c.coerce(call.Args[2].X, el, false)
			return tVoid
		case "read":
			needUnsafe()
			if !args(2) {
				return tVoid
			}
			el := ptrArg(0, c.typeArg(call, 0))
			intArg(1)
			return el
		case "drop":
			needUnsafe()
			if !args(2) {
				return tVoid
			}
			ptrArg(0, c.typeArg(call, 0))
			intArg(1)
			return tVoid
		case "copy", "move":
			needUnsafe()
			if !args(3) {
				return tVoid
			}
			el := ptrArg(0, c.typeArg(call, 0))
			ptrArg(1, el)
			intArg(2)
			return tVoid
		case "zero":
			needUnsafe()
			if !args(2) {
				return tVoid
			}
			ptrArg(0, c.typeArg(call, 0))
			intArg(1)
			return tVoid
		case "offset":
			needUnsafe()
			if !args(2) {
				return tVoid
			}
			el := ptrArg(0, c.typeArg(call, 0))
			intArg(1)
			return mkPtr(el)
		case "cast":
			needUnsafe()
			t := c.typeArg(call, 0)
			if t == nil {
				c.errf(call.Pos, "mem.cast<T>(p) needs a target type")
				t = tU8
			}
			call.ConvTo = t
			if args(1) {
				ptrArg(0, nil)
			}
			return mkPtr(t)
		case "null":
			t := c.typeArg(call, 0)
			if t == nil {
				t = tU8
			}
			call.ConvTo = t
			args(0)
			return mkPtr(t)
		case "isNull":
			if args(1) {
				ptrArg(0, nil)
			}
			return tBool
		case "addr":
			needUnsafe()
			if !args(1) {
				return tVoid
			}
			t := c.check(call.Args[0].X, nil)
			if !isPlaceExpr(call.Args[0].X) {
				c.errf(call.Pos, "mem.addr needs a variable, field or element")
			}
			return mkPtr(t)
		case "size", "align":
			t := c.typeArg(call, 0)
			if t == nil {
				c.errf(call.Pos, "mem.%s<T>() needs a type", name)
				t = tU8
			}
			call.ConvTo = t
			args(0)
			return tI64
		case "needsDrop":
			t := c.typeArg(call, 0)
			if t == nil {
				t = tU8
			}
			call.ConvTo = t
			args(0)
			return tBool
		case "take":
			if !args(1) {
				return tVoid
			}
			t := c.check(call.Args[0].X, nil)
			if !isPlaceExpr(call.Args[0].X) {
				c.errf(call.Pos, "mem.take needs a variable, field or element")
			} else {
				if !c.narrowedWhole(call.Args[0].X, call.Pos, "move out of") {
					c.checkMutablePlace(call.Args[0].X, call.Pos, "move out of")
				}
			}
			return t
		case "forget":
			needUnsafe()
			if args(1) {
				c.check(call.Args[0].X, nil)
			}
			return tVoid
		}
	}
	if mod == "core" {
		switch name {
		case "fmt":
			// core.fmt(ref StrBuf b, view T v, str spec)
			if !args(3) {
				return tVoid
			}
			c.check(call.Args[0].X, nil)
			c.defaultType(call.Args[1].X, c.check(call.Args[1].X, nil))
			c.check(call.Args[2].X, tStr)
			c.coerce(call.Args[2].X, tStr, false)
			return tVoid
		case "hash":
			if !args(1) {
				return tU64
			}
			c.defaultType(call.Args[0].X, c.check(call.Args[0].X, nil))
			return tU64
		case "typeName":
			t := c.typeArg(call, 0)
			if t == nil {
				t = tVoid
			}
			call.ConvTo = t
			args(0)
			return tStr
		case "fields":
			// core.fields<T>() : str, T's field layout for library code
			// that fills structs from outside data (std.db.sqlite)
			t := c.typeArg(call, 0)
			if t == nil {
				c.errf(call.Pos, "core.fields<T>() needs a type")
				t = tVoid
			}
			call.ConvTo = t
			args(0)
			return tStr
		case "fmtQuoted":
			if !args(3) {
				return tVoid
			}
			c.check(call.Args[0].X, nil)
			c.defaultType(call.Args[1].X, c.check(call.Args[1].X, nil))
			c.check(call.Args[2].X, tStr)
			c.coerce(call.Args[2].X, tStr, false)
			return tVoid
		case "checkIndex":
			if args(2) {
				intArg(0)
				intArg(1)
			}
			return tI64
		case "checks":
			// true unless built with --unchecked: guards run-time checks
			// written in Bismuth (the arena slice generation check)
			args(0)
			return tBool
		case "strData", "strBuf", "strLen":
			if args(1) {
				c.check(call.Args[0].X, tStr)
				c.coerce(call.Args[0].X, tStr, false)
			}
			if name == "strLen" {
				return tI64
			}
			return mkPtr(tU8)
		case "makeStr":
			needUnsafe()
			if args(3) {
				ptrArg(0, tU8)
				intArg(1)
				ptrArg(2, tU8)
			}
			return tStr
		case "fnAddr":
			if args(1) {
				id, ok := call.Args[0].X.(*Ident)
				t := c.check(call.Args[0].X, nil)
				if !ok || id.Sym == nil || id.Sym.Kind != SFunc {
					c.errf(call.Pos, "core.fnAddr needs a function name")
				} else if ft, ok := t.(*FuncT); ok && (id.Sym.Fn == nil || !id.Sym.Fn.ExportC) {
					// an export c fn takes structs by value with the C ABI
					for _, p := range ft.Params {
						if _, isS := c.scalarType(p.Type); !isS || p.Mode != PCopy {
							c.errf(call.Pos, "core.fnAddr needs a function with scalar parameters (C callable)")
						}
					}
				}
			}
			return mkPtr(tU8)
		case "atomicAdd", "atomicXchg", "atomicStore", "atomicLoad", "atomicCas":
			needUnsafe()
			n := map[string]int{"atomicAdd": 2, "atomicXchg": 2, "atomicStore": 2, "atomicLoad": 1, "atomicCas": 3}[name]
			if !args(n) {
				return tVoid
			}
			ptrArg(0, tI64)
			for i := 1; i < n; i++ {
				intArg(i)
			}
			switch name {
			case "atomicStore":
				return tVoid
			case "atomicCas":
				return tBool
			}
			return tI64
		case "fsqrt", "fabs":
			if !args(1) {
				return tF64
			}
			t := c.check(call.Args[0].X, nil)
			if t == Type(tUFlt) {
				t = c.defaultType(call.Args[0].X, t)
			}
			if !isFloat(t) {
				c.errf(call.Pos, "core.%s needs a float", name)
			}
			return t
		case "bitcast":
			t := c.typeArg(call, 0)
			if t == nil {
				c.errf(call.Pos, "core.bitcast<T>(x) needs a target type")
				t = tI64
			}
			call.ConvTo = t
			if args(1) {
				c.check(call.Args[0].X, nil)
			}
			return t
		case "static":
			needUnsafe()
			t := c.typeArg(call, 0)
			if t == nil {
				c.errf(call.Pos, "core.static<T>(\"name\") needs a type")
				t = tU8
			}
			call.ConvTo = t
			if args(1) {
				if sl, ok := call.Args[0].X.(*StrLit); !ok || len(sl.Parts) != 1 || sl.Parts[0].X != nil {
					c.errf(call.Pos, "core.static needs a string literal name")
				}
				c.check(call.Args[0].X, tStr)
			}
			return mkPtr(t)
		case "encode":
			// core.encode(view T v, ref StrBuf out)
			if args(2) {
				t := c.defaultType(call.Args[0].X, c.check(call.Args[0].X, nil))
				c.checkEncodable(t, call.Pos)
				c.check(call.Args[1].X, nil)
			}
			return tVoid
		case "decode":
			// core.decode<T>(*u8 p, int n, ref int pos) : T ! DecodeError
			t := c.typeArg(call, 0)
			if t == nil {
				c.errf(call.Pos, "core.decode<T>(p, n, ref pos) needs a type")
				t = tI64
			}
			call.ConvTo = t
			c.checkEncodable(t, call.Pos)
			if args(3) {
				ptrArg(0, tU8)
				intArg(1)
				c.check(call.Args[2].X, tI64)
			}
			return c.mkResult(t, c.preludeType("DecodeError", call.Pos), call.Pos)
		case "serialize":
			// core.serialize(view T v, ref W w): w's write methods for v (check_serde.go)
			if args(2) {
				t := c.defaultType(call.Args[0].X, c.check(call.Args[0].X, nil))
				wt := c.check(call.Args[1].X, nil)
				c.checkSerde(t, wt, false, call.Pos)
			}
			return tVoid
		case "deserialize":
			// core.deserialize<T>(ref R r) : T ! DecodeError, from r's read methods
			t := c.typeArg(call, 0)
			if t == nil {
				c.errf(call.Pos, "core.deserialize<T>(ref r) needs a type")
				t = tI64
			}
			call.ConvTo = t
			if args(1) {
				rt := c.check(call.Args[0].X, nil)
				c.checkSerde(t, rt, true, call.Pos)
			}
			return c.mkResult(t, c.preludeType("DecodeError", call.Pos), call.Pos)
		case "callPtr":
			needUnsafe()
			if args(2) {
				ptrArg(0, nil)
				ptrArg(1, nil)
			}
			return mkPtr(tU8)
		case "shader":
			// core.shader(f): the shader stage f, compiled at compile time
			t := c.preludeType("ShaderCode", call.Pos)
			if args(1) {
				x := call.Args[0].X
				c.check(x, nil)
				if fi := shaderFnOf(x); fi == nil {
					c.errf(call.Pos, "core.shader needs the name of a function marked @vertex, @fragment or @compute")
				} else if _, _, _, ok := stageOf(fi.Decl); !ok {
					c.errf(call.Pos, "core.shader: %s is not a shader stage; mark it @vertex, @fragment or @compute(x, y, z)", fi.Decl.Name)
				}
			}
			return t
		}
	}
	c.errf(call.Pos, "unknown intrinsic %s.%s", mod, name)
	c.checkArgsLoose(call)
	call.Final = nil
	return tVoid
}
