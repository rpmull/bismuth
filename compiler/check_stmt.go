package compiler

import "fmt"

type loopInfo struct {
	hasBreak bool
	par      bool
}

var loopStack []*loopInfo
var inDefer int

func (c *Checker) pushScope() *Scope {
	c.scope = newScope(c.scope)
	return c.scope
}

func (c *Checker) declareLocal(name string, t Type, mutable bool, p Pos) *Symbol {
	s := c.newSym(name, SVar, t)
	s.Mutable = mutable
	s.Pos = p
	if name != "_" {
		if old, ok := c.scope.Syms[name]; ok && !old.IsParam {
			// shadowing in the same scope is allowed but warned
			c.warnf(p, "%s shadows an earlier binding in the same scope", name)
		}
		c.scope.Syms[name] = s
	}
	return s
}

// checkBlock checks a block. want is the expected value type (nil if any).
func (c *Checker) checkBlock(b *Block, want Type, fnBody bool) Type {
	saveScope := c.scope
	c.pushScope()
	defer func() { c.scope = saveScope }()
	diverged := false
	for i, s := range b.Stmts {
		if diverged {
			c.warnf(stmtPos(s), "unreachable code")
			diverged = false // warn once
			b.Diverges = true
		}
		if c.checkStmt(s) {
			diverged = true
			b.Diverges = true
		}
		// flow narrowing: if x == null { <diverges> }  →  x is T afterwards
		if es, ok := s.(*ExprStmt); ok {
			if ie, ok := es.X.(*IfExpr); ok && ie.Else == nil && ie.Then.Diverges {
				for _, sym := range c.nullChecks(ie.Cond, false) {
					c.pushScope()
					c.narrow(sym)
				}
				if len(nullCheckedPaths(ie.Cond, false)) > 0 {
					c.pushScope()
					c.narrowPaths(ie.Cond, false, b.Stmts[i+1:], b.Tail)
				}
			}
		}
		_ = i
	}
	if b.Tail != nil {
		t := c.check(b.Tail, want)
		if isNever(t) {
			b.Diverges = true
		}
		if ie, ok := b.Tail.(*IfExpr); ok && ie.Else == nil {
			b.T = tVoid
			return tVoid
		}
		if isNever(t) && b.Diverges {
			b.T = tNever
			return tNever
		}
		b.T = t
		return t
	}
	if b.Diverges {
		b.T = tNever
		return tNever
	}
	b.T = tVoid
	return tVoid
}

func stmtPos(s Stmt) Pos { return s.spos() }

// nullChecks returns the symbols proven non-null when cond evaluates to
// `truth`. Handles `x != null`, `x == null`, `null != x`, `a && b`.
func (c *Checker) nullChecks(cond Expr, truth bool) []*Symbol {
	switch v := cond.(type) {
	case *Paren:
		return c.nullChecks(v.X, truth)
	case *Binary:
		if v.Op == "&&" && truth {
			return append(c.nullChecks(v.L, true), c.nullChecks(v.R, true)...)
		}
		if v.Op == "||" && !truth {
			return append(c.nullChecks(v.L, false), c.nullChecks(v.R, false)...)
		}
		if v.Op == "!=" || v.Op == "==" {
			var x Expr
			if _, ok := v.R.(*NullLit); ok {
				x = v.L
			} else if _, ok := v.L.(*NullLit); ok {
				x = v.R
			}
			if x == nil {
				return nil
			}
			if (v.Op == "!=") != truth {
				return nil
			}
			if id, ok := x.(*Ident); ok && id.Sym != nil && id.Sym.Kind == SVar {
				if _, ok := isNullable(id.Sym.Type); ok {
					return []*Symbol{id.Sym}
				}
			}
		}
	case *Unary:
		if v.Op == "!" {
			return c.nullChecks(v.X, !truth)
		}
	}
	return nil
}

func (c *Checker) narrow(sym *Symbol) {
	n, _ := isNullable(sym.Type)
	root := sym
	for root.NarrowOf != nil {
		root = root.NarrowOf
	}
	if c.lambdaMutated(root.Name) {
		return // a lambda call could null it between the check and a use
	}
	ns := &Symbol{Name: sym.Name, Kind: SVar, Type: n.Elem, NarrowOf: root, Ctx: root.Ctx, ID: root.ID, Pos: sym.Pos, IsParam: root.IsParam, Mode: root.Mode, NarrowCtx: c.cur}
	if c.cur != nil {
		ns.NarrowLoops = c.cur.Loops
	}
	c.scope.Syms[sym.Name] = ns
}

func (c *Checker) checkStmt(s Stmt) bool {
	switch v := s.(type) {
	case *LetStmt:
		c.checkLet(v)
		return false
	case *AssignStmt:
		c.checkAssign(v)
		return false
	case *ExprStmt:
		t := c.check(v.X, nil)
		if r, ok := isResult(t); ok {
			if _, isSpawn := v.X.(*Spawn); !isSpawn {
				c.errf(v.X.P(), "unhandled result of type %s: use ?, .or(...), .expect(...) or match", r)
			}
		}
		if _, isSpawn := v.X.(*Spawn); isSpawn {
			// unbound task: owned by the enclosing scope
			return false
		}
		return isNever(t)
	case *ReturnStmt:
		c.checkReturn(v)
		return true
	case *BreakStmt:
		if len(loopStack) == 0 || c.cur.Loops == 0 {
			c.errf(v.Pos, "break outside of a loop")
		} else if loopStack[len(loopStack)-1].par {
			c.errf(v.Pos, "break is not allowed in a parallel for body")
		} else {
			loopStack[len(loopStack)-1].hasBreak = true
		}
		if inDefer > 0 {
			c.errf(v.Pos, "break is not allowed inside defer")
		}
		return true
	case *ContinueStmt:
		if len(loopStack) == 0 || c.cur.Loops == 0 {
			c.errf(v.Pos, "continue outside of a loop")
		}
		if inDefer > 0 {
			c.errf(v.Pos, "continue is not allowed inside defer")
		}
		return true
	case *DeferStmt:
		inDefer++
		if v.S != nil {
			c.checkStmt(v.S)
		}
		inDefer--
		return false
	case *WhileStmt:
		c.check(v.Cond, tBool)
		c.coerce(v.Cond, tBool, false)
		li := &loopInfo{}
		loopStack = append(loopStack, li)
		c.cur.Loops++
		saveScope := c.scope
		c.pushScope()
		for _, sym := range c.nullChecks(v.Cond, true) {
			c.narrow(sym)
		}
		c.narrowPaths(v.Cond, true, v.Body)
		c.checkBlock(v.Body, tVoid, false)
		c.discardTail(v.Body)
		c.scope = saveScope
		c.cur.Loops--
		loopStack = loopStack[:len(loopStack)-1]
		if bl, ok := v.Cond.(*BoolLit); ok && bl.Val && !li.hasBreak {
			return true
		}
		return false
	case *ForStmt:
		c.checkFor(v)
		return false
	case *AssertStmt:
		if v.Comptime {
			c.checkComptimeAssert(v)
		}
		return false
	}
	return false
}

// discardTail treats a block's tail expression as a statement (its value is unused).
func (c *Checker) discardTail(b *Block) {
	if b.Tail == nil {
		return
	}
	if r, ok := isResult(b.Tail.Ty()); ok {
		c.errf(b.Tail.P(), "unhandled result of type %s", r)
	}
}

func (c *Checker) checkLet(v *LetStmt) {
	var want Type
	if v.Type != nil {
		want = c.resolveType(v.Type)
	}
	if v.X == nil {
		if want == nil {
			c.errf(v.Pos, "var %s needs a type or an initial value", v.Name)
			want = tVoid
		}
		v.Sym = c.declareLocal(v.Name, want, v.Var, v.Pos)
		c.lintName(v.Pos, v.Name, "var")
		return
	}
	t := c.check(v.X, want)
	if want != nil {
		c.coerce(v.X, want, false)
		t = want
	} else {
		t = c.defaultType(v.X, t)
	}
	if isVoid(t) {
		c.errf(v.X.P(), "cannot bind a value of type void")
	}
	if t == Type(tNull) {
		c.errf(v.X.P(), "cannot infer the type of null; write the type: let T? %s = null;", v.Name)
		t = tVoid
	}
	if _, ok := t.(*ModuleT); ok {
		c.errf(v.X.P(), "a module is not a value")
	}
	if _, ok := t.(*TypeValT); ok {
		c.errf(v.X.P(), "a type is not a value")
	}
	if len(v.Names) > 0 {
		tup, ok := t.(*TupleT)
		if !ok || len(tup.Elems) != len(v.Names) {
			c.errf(v.Pos, "cannot unpack %s into %d names", t, len(v.Names))
			for _, n := range v.Names {
				v.Syms = append(v.Syms, c.declareLocal(n, tVoid, v.Var, v.Pos))
			}
			return
		}
		for i, n := range v.Names {
			v.Syms = append(v.Syms, c.declareLocal(n, tup.Elems[i], v.Var, v.Pos))
			c.lintName(v.Pos, n, "var")
		}
		return
	}
	if fnt, ok := t.(*FuncT); ok && v.Var {
		_ = fnt
	}
	v.Sym = c.declareLocal(v.Name, t, v.Var, v.Pos)
	c.lintName(v.Pos, v.Name, "var")
}

// defaultType turns literal types into concrete defaults.
func (c *Checker) defaultType(e Expr, t Type) Type {
	switch t {
	case tUInt:
		c.setLitType(e, tI64)
		return tI64
	case tUFlt:
		c.setLitType(e, tF32)
		return tF32
	}
	return t
}

func (c *Checker) checkAssign(v *AssignStmt) {
	lt := c.check(v.L, nil)
	if id, ok := unparen(v.L).(*Ident); ok && v.Op == "=" && id.Sym != nil && id.Sym.NarrowOf != nil {
		c.assignNarrowed(v, id)
		return
	}
	c.requireMutable(v.L, v.Pos)
	if v.Op == "=" {
		c.check(v.R, lt)
		c.coerce(v.R, lt, false)
		return
	}
	op := v.Op[:len(v.Op)-1]
	rt := c.check(v.R, c.arithWant(lt, op))
	res := c.binaryResult(op, v.L, v.R, lt, rt, v.Pos)
	if res != nil && !c.assignable(res, lt) && !isNever(res) {
		c.errf(v.Pos, "%s %s %s produces %s, which cannot be stored in %s", lt, op, rt, res, lt)
	}
}

func (c *Checker) arithWant(lt Type, op string) Type {
	if isVec(lt) && (op == "*" || op == "/") {
		return nil
	}
	if r, ok := lt.(*RangedT); ok {
		return r.Base
	}
	return lt
}

// rootSym finds the variable at the root of a place expression.
func rootSym(e Expr) *Symbol {
	switch v := e.(type) {
	case *Ident:
		return v.Sym
	case *SelfExpr:
		return v.Sym
	case *Member:
		return rootSym(v.X)
	case *Index:
		return rootSym(v.X)
	case *Paren:
		return rootSym(v.X)
	}
	return nil
}

// safeMember finds a ?. member access on the way to a place (x?.f, x?.f.g)
func safeMember(e Expr) *Member {
	for {
		switch v := e.(type) {
		case *Paren:
			e = v.X
		case *Member:
			if v.Safe {
				return v
			}
			e = v.X
		case *Index:
			e = v.X
		default:
			return nil
		}
	}
}

func isPlaceExpr(e Expr) bool {
	switch v := e.(type) {
	case *Ident:
		return v.Sym != nil && v.Sym.Kind == SVar
	case *SelfExpr:
		return true
	case *Member:
		if v.Safe {
			return false // x?.f is a value, null when x is: nothing to write to
		}
		switch v.Kind {
		case MField, MTupleField, MSwizzle, MRcField, MCField:
			if v.Kind == MRcField {
				return true
			}
			if v.Kind == MSwizzle && len(v.Name) != 1 {
				return false
			}
			return isPlaceExpr(v.X) || v.Kind == MRcField
		case MBuiltin:
			return false
		}
		return false
	case *Index:
		return v.Builtin == "ptr" || v.Builtin == "array" || v.Slot != nil || v.Builtin == "slice"
	case *Unary:
		return v.Op == "*"
	}
	return false
}

// requireMutable checks that e is an assignable place and records
// parallel-for write rules.
func (c *Checker) requireMutable(e Expr, p Pos) {
	if m := safeMember(e); m != nil {
		x := exprName(m.X)
		c.errf(p, "cannot assign through ?.: check %s against null first (if %s != null { %s.%s = ... })", x, x, x, m.Name)
		return
	}
	if !isPlaceExpr(e) {
		c.errf(p, "cannot assign to this expression")
		return
	}
	c.checkMutablePlace(e, p, "assign to")
}

func (c *Checker) checkMutablePlace(e Expr, p Pos, what string) {
	switch v := e.(type) {
	case *Paren:
		c.checkMutablePlace(v.X, p, what)
		return
	case *Unary: // *ptr
		if c.unsafeN == 0 {
			c.errf(p, "dereferencing a raw pointer requires unsafe")
		}
		return
	case *Index:
		if v.Builtin == "ptr" {
			if c.unsafeN == 0 {
				c.errf(p, "indexing a raw pointer requires unsafe")
			}
			return
		}
		approved := c.checkParWrite(e, p)
		if approved {
			saved := parApproved
			parApproved = true
			defer func() { parApproved = saved }()
		}
		if v.Builtin == "slice" {
			// a Slice is a view handle: writing elements needs a mutable binding
			c.checkMutablePlace(v.X, p, what)
			return
		}
		c.checkMutablePlace(v.X, p, what)
		return
	case *Member:
		if v.Kind == MRcField {
			c.checkParWrite(e, p)
			return
		}
		if v.Kind == MCField && !isPlaceExpr(v.X) {
			return
		}
		c.checkMutablePlace(v.X, p, what)
		return
	}
	s := rootSym(e)
	if s == nil {
		c.errf(p, "cannot %s this expression", what)
		return
	}
	if s.NarrowOf != nil {
		// writes through a narrowed variable keep it non-null; whole-value
		// replacements are checked by the callers (assignNarrowed,
		// narrowedWhole)
		s = s.NarrowOf
	}
	if s.Binding && !s.Mutable {
		c.errf(p, "cannot %s %s: match and loop bindings are read-only (use `for x in ref xs`)", what, s.Name)
		return
	}
	if !s.Mutable {
		switch {
		case s.IsSelf:
			c.errf(p, "cannot %s self: the method takes `%sself`; declare it `ref self`", what, s.Mode)
		case s.IsParam && s.Mode == PView:
			c.errf(p, "cannot %s %s: it is a view parameter", what, s.Name)
		default:
			c.errf(p, "cannot %s %s: it is a let binding (use var)", what, s.Name)
		}
		return
	}
	c.checkParWrite(e, p)
}

// parApproved suppresses repeated checks on the base of an approved
// element write (img[x, y] = ...).
var parApproved bool

// checkParWrite enforces that a parallel-for body writes only to its own
// element. It reports whether e is an approved per-element write.
func (c *Checker) checkParWrite(e Expr, p Pos) bool {
	ctx := c.cur
	if ctx == nil || parApproved {
		return false
	}
	var par *FnCtx
	for k := ctx; k != nil; k = k.Parent {
		if k.Kind == "par" {
			par = k
			break
		}
		if k.Kind == "fn" {
			break
		}
	}
	if par == nil {
		return false
	}
	s := rootSym(e)
	if s == nil {
		return false
	}
	root := s
	for root.NarrowOf != nil {
		root = root.NarrowOf
	}
	// symbols defined inside the parallel body are fine
	if c.ctxWithin(root.Ctx, par) {
		return false
	}
	// captured: allowed only as base[loopvars...]
	if ix, ok := e.(*Index); ok {
		if id, ok := ix.X.(*Ident); ok && id.Sym == s && len(ix.Idx) == len(par.Par.Iters) {
			okIdx := true
			for i, ie := range ix.Idx {
				iid, ok := ie.(*Ident)
				if !ok || iid.Sym == nil || iid.Sym != par.Par.Iters[i].Sym {
					okIdx = false
				}
			}
			if okIdx {
				return true
			}
		}
	}
	c.errf(p, "parallel for: iterations may only write to their own element; %s is shared (use reduce, Atomic<T>, Mutex<T> or Chan<T>)", s.Name)
	return false
}

func (c *Checker) ctxWithin(k, anc *FnCtx) bool {
	for ; k != nil; k = k.Parent {
		if k == anc {
			return true
		}
	}
	return false
}

func (c *Checker) checkReturn(v *ReturnStmt) {
	if inDefer > 0 {
		c.errf(v.Pos, "return is not allowed inside defer")
	}
	if c.cur.Kind == "par" {
		c.errf(v.Pos, "return is not allowed in a parallel for body (use continue)")
		return
	}
	ret := c.cur.Ret
	if c.cur.Kind == "lambda" && ret == nil {
		// inferred lambda return type
		if v.X == nil {
			c.cur.Ret = tVoid
			return
		}
		t := c.defaultType(v.X, c.check(v.X, nil))
		c.cur.Ret = t
		return
	}
	if v.X == nil {
		if isVoid(ret) {
			return
		}
		if e, ok := isResult(ret); ok && isVoid(resultOk(e)) {
			return
		}
		c.errf(v.Pos, "missing return value of type %s", ret)
		return
	}
	c.check(v.X, ret)
	c.coerceReturn(v.X, ret)
}

// ---------------- for loops ----------------

func (c *Checker) checkFor(v *ForStmt) {
	saveScope := c.scope
	defer func() { c.scope = saveScope }()
	var par *FnCtx
	outerCur := c.cur
	if v.Parallel {
		if len(v.Iters) > 2 {
			c.errf(v.Pos, "parallel for supports at most two dimensions")
		}
		if v.Await {
			c.errf(v.Pos, "parallel for cannot be combined with await")
		}
		for _, o := range v.ParOpts {
			switch o.Name {
			case "chunk":
				c.check(o.X, tI64)
				c.coerce(o.X, tI64, false)
				v.Chunk = o.X
			case "tile":
				var w, h int
				if sl, ok := o.X.(*StrLit); ok && len(sl.Parts) == 1 {
					fmt.Sscanf(sl.Parts[0].Lit, "%dx%d", &w, &h)
				}
				if w <= 0 || h <= 0 {
					c.errf(o.Pos, "tile must look like 16x16")
				}
				v.TileW, v.TileH = w, h
			default:
				c.errf(o.Pos, "unknown parallel option %s (chunk, tile)", o.Name)
			}
		}
	}
	// iterables are evaluated in the enclosing context
	for i := range v.Iters {
		it := &v.Iters[i]
		t := c.check(it.X, nil)
		t = c.defaultType(it.X, t)
		c.classifyIter(v, it, t, i)
	}
	for i := range v.Reduce {
		r := &v.Reduce[i]
		t := c.check(r.Init, nil)
		t = c.defaultType(r.Init, t)
		if !v.Parallel {
			c.errf(v.Pos, "reduce is only valid on parallel for")
		}
		switch r.Op {
		case "+", "*":
			if !isNumeric(t) && !isVec(t) {
				c.errf(v.Pos, "reduce (%s) needs a numeric value", r.Op)
			}
		case "min", "max":
			if !isNumeric(t) {
				c.errf(v.Pos, "reduce (%s) needs a numeric value", r.Op)
			}
		case "&&", "||":
			if t != Type(tBool) {
				c.errf(v.Pos, "reduce (%s) needs bool", r.Op)
			}
		case "&", "|", "^":
			if !isInt(t) {
				c.errf(v.Pos, "reduce (%s) needs an integer", r.Op)
			}
		default:
			c.errf(v.Pos, "unknown reduce operator %s", r.Op)
		}
		r.Sym = c.newSym(r.Name, SVar, t) // outer result var, declared after the loop
		r.Sym.Mutable = true
	}
	c.pushScope()
	if v.Parallel {
		par = &FnCtx{Parent: c.cur, Kind: "par", Ret: tVoid, Par: v, Unsafe: c.cur.Unsafe}
		v.Ctx = par
		c.cur = par
		c.ParFors = append(c.ParFors, v)
	}
	for i := range v.Iters {
		it := &v.Iters[i]
		s := c.newSym(it.Name, SVar, v.iterElem(i))
		s.Pos = v.Pos
		switch v.How {
		case "range":
			s.Mutable = false
		case "iter":
			s.Mutable = false
		default:
			s.Binding = true
			s.Mutable = v.Ref
			if v.Parallel && v.Ref {
				s.ParElem = true
			}
		}
		it.Sym = s
		if it.Name != "_" {
			c.scope.Syms[it.Name] = s
		}
	}
	if v.Index != "" {
		// for i, x in xs  or  for k, v in pairs
		if tup, ok := v.Elem.(*TupleT); ok && len(tup.Elems) == 2 && v.How == "iter" {
			v.How = "iter2"
			ks := c.newSym(v.Index, SVar, tup.Elems[0])
			vs := c.newSym(v.Iters[0].Name, SVar, tup.Elems[1])
			v.IndexSym = ks
			v.Iters[0].Sym = vs
			c.scope.Syms[v.Index] = ks
			c.scope.Syms[v.Iters[0].Name] = vs
		} else {
			if v.How == "range" || v.How == "iter" {
				c.errf(v.Pos, "for i, x needs an indexable collection")
			}
			v.IndexSym = c.newSym(v.Index, SVar, tI64)
			c.scope.Syms[v.Index] = v.IndexSym
		}
	}
	for i := range v.Reduce {
		r := &v.Reduce[i]
		inner := c.newSym(r.Name, SVar, r.Sym.Type)
		inner.Mutable = true
		inner.Reduce = true
		c.scope.Syms[r.Name] = inner
		r.Sym.Binding = false
		v.Reduce[i].Sym = r.Sym
		v.Reduce[i].Sym.Used = true
		// keep inner in a side slot through Init expression? store on struct
		reduceInner[r.Sym] = inner
	}
	li := &loopInfo{par: v.Parallel}
	loopStack = append(loopStack, li)
	c.cur.Loops++
	c.checkBlock(v.Body, tVoid, false)
	c.discardTail(v.Body)
	c.cur.Loops--
	loopStack = loopStack[:len(loopStack)-1]
	c.cur = outerCur
	c.scope = saveScope
	// reduce results are visible after the loop
	for _, r := range v.Reduce {
		r.Sym.Ctx = c.cur
		c.scope.Syms[r.Name] = r.Sym
	}
}

// reduceInner maps the outer reduce symbol to the per-job accumulator symbol.
var reduceInner = map[*Symbol]*Symbol{}

func (v *ForStmt) iterElem(i int) Type {
	if i == 0 {
		return v.Elem
	}
	return v.Elem2
}

func (c *Checker) classifyIter(v *ForStmt, it *ForIter, t Type, i int) {
	set := func(how string, elem Type) {
		if i == 0 {
			v.How = how
			v.Elem = elem
		} else {
			if how != "range" || v.How != "range" {
				c.errf(it.X.P(), "multi-dimensional parallel for needs ranges")
			}
			v.Elem2 = elem
		}
	}
	if re, ok := it.X.(*RangeExpr); ok {
		_ = re
		rt := t.(*RangeT)
		set("range", rt.Elem)
		if v.Ref {
			c.errf(it.X.P(), "cannot iterate a range by ref")
		}
		return
	}
	if v.Await && !v.Parallel {
		// for await x in stream: iterator protocol
	}
	if a, ok := t.(*ArrayT); ok {
		set("array", a.Elem)
		if v.Ref {
			c.requireMutable(it.X, it.X.P())
		}
		return
	}
	// index protocol: len + slot
	if lenF, slotF := c.findMethodQuiet(t, "len"), c.findMethodQuiet(t, "slot"); lenF != nil && slotF != nil {
		if p, ok := slotF.Ret.(*PtrT); ok {
			v.Len, v.Slot = lenF, slotF
			set("index", p.Elem)
			if v.Ref {
				c.checkMutablePlace(it.X, it.X.P(), "iterate by ref over")
			}
			return
		}
	}
	if nextF := c.findMethodQuiet(t, "next"); nextF != nil {
		if n, ok := isNullable(nextF.Ret); ok && nextF.Decl.SelfMode == PRef {
			v.Next = nextF
			set("iter", n.Elem)
			if v.Parallel {
				c.errf(it.X.P(), "parallel for needs a range or an indexable collection, not an iterator")
			}
			if v.Ref {
				c.errf(it.X.P(), "cannot iterate an iterator by ref")
			}
			return
		}
	}
	// iterate via .iter()
	if iterF := c.findMethodQuiet(t, "iter"); iterF != nil && len(iterF.PTypes) == 0 {
		if nextF := c.findMethodQuiet(iterF.Ret, "next"); nextF != nil {
			if n, ok := isNullable(nextF.Ret); ok {
				v.Next = nextF
				v.IterFn = iterF
				set("iter", n.Elem)
				return
			}
		}
	}
	c.errf(it.X.P(), "cannot iterate over %s (needs a range, an array, len()+slot(), or next())", t)
	set("range", tI64)
}

// ---------------- if / match ----------------

func (c *Checker) checkIf(e *IfExpr, want Type) Type {
	c.check(e.Cond, tBool)
	c.coerce(e.Cond, tBool, false)
	saveScope := c.scope
	c.pushScope()
	for _, s := range c.nullChecks(e.Cond, true) {
		c.narrow(s)
	}
	c.narrowPaths(e.Cond, true, e.Then)
	if e.Else == nil {
		c.checkBlock(e.Then, nil, false)
		c.discardTail(e.Then)
		c.scope = saveScope
		e.T = tVoid
		return tVoid
	}
	tt1 := c.checkBlock(e.Then, want, false)
	c.scope = saveScope
	c.pushScope()
	for _, s := range c.nullChecks(e.Cond, false) {
		c.narrow(s)
	}
	c.narrowPaths(e.Cond, false, e.Else)
	var tt2 Type
	switch el := e.Else.(type) {
	case *Block:
		tt2 = c.checkBlock(el, want, false)
	case *IfExpr:
		tt2 = c.checkIf(el, want)
	}
	c.scope = saveScope
	t := c.joinTypes([]Expr{blockValue(e.Then), elseValue(e.Else)}, []Type{tt1, tt2}, want, e.Pos)
	e.T = t
	return t
}

func blockValue(b *Block) Expr {
	if b.Tail != nil {
		return b.Tail
	}
	return b
}

func elseValue(e Expr) Expr {
	if b, ok := e.(*Block); ok {
		return blockValue(b)
	}
	return e
}

// joinTypes computes the type of a multi-branch expression.
func (c *Checker) joinTypes(es []Expr, ts []Type, want Type, p Pos) Type {
	if want != nil && !isVoid(want) {
		_, isRes := isResult(want)
		for i, t := range ts {
			if isNever(t) {
				continue
			}
			c.coerce(es[i], want, isRes)
		}
		return want
	}
	var res Type
	for _, t := range ts {
		if isNever(t) {
			continue
		}
		if t == Type(tUInt) || t == Type(tUFlt) || t == Type(tNull) {
			continue
		}
		res = t
		break
	}
	if res == nil {
		for _, t := range ts {
			if !isNever(t) {
				if t == Type(tNull) {
					continue
				}
				res = c.defaultType(nil, t)
				break
			}
		}
	}
	if res == nil {
		allNever := true
		for _, t := range ts {
			if !isNever(t) {
				allNever = false
			}
		}
		if allNever {
			return tNever
		}
		c.errf(p, "cannot infer the type of null here")
		return tVoid
	}
	// a null branch makes the result nullable
	for _, t := range ts {
		if t == Type(tNull) {
			res = mkNullable(res)
		}
	}
	for i, t := range ts {
		if isNever(t) {
			continue
		}
		if t != res {
			c.coerce(es[i], res, false)
		}
	}
	return res
}

func (c *Checker) checkMatch(e *MatchExpr, want Type) Type {
	st := c.check(e.X, nil)
	st = c.defaultType(e.X, st)
	var ts []Type
	var es []Expr
	covered := map[int]bool{}
	catchAll := false
	nullCovered := false
	trueC, falseC := false, false
	saveScope := c.scope
	for ai := range e.Arms {
		arm := &e.Arms[ai]
		c.scope = saveScope
		c.pushScope()
		armCatch := false
		for _, pt := range arm.Pats {
			if len(arm.Pats) > 1 {
				if pv, ok := pt.(*PVariant); ok && len(pv.Binds) > 0 {
					c.errf(pv.Pos, "alternative patterns cannot bind names")
				}
			}
			ca, vidx, isNull, bv := c.checkPattern(pt, st)
			if ca {
				armCatch = true
			}
			if arm.Guard == nil {
				if vidx >= 0 {
					covered[vidx] = true
				}
				if isNull {
					nullCovered = true
				}
				if bv == 1 {
					trueC = true
				} else if bv == 0 {
					falseC = true
				}
			}
		}
		if arm.Guard != nil {
			c.check(arm.Guard, tBool)
			c.coerce(arm.Guard, tBool, false)
		} else if armCatch {
			if catchAll {
				c.warnf(arm.Pos, "unreachable match arm")
			}
			catchAll = true
		}
		t := c.check(arm.Body, want)
		if b, ok := arm.Body.(*Block); ok && b.Tail == nil && !isNever(t) {
			t = tVoid
		}
		ts = append(ts, t)
		es = append(es, arm.Body)
	}
	c.scope = saveScope
	// exhaustiveness
	if !catchAll {
		switch tv := st.(type) {
		case *EnumT:
			c.resolveEnum(tv)
			var missing []string
			for _, v := range tv.Variants {
				if !covered[v.Index] {
					missing = append(missing, v.Name)
				}
			}
			if len(missing) > 0 {
				c.errf(e.Pos, "match on %s is not exhaustive: missing %v (add the arms or `_ =>`)", st, missing)
			}
		case *NullableT:
			if !nullCovered || !covered[1] {
				c.errf(e.Pos, "match on %s is not exhaustive: cover null and the value (or use _)", st)
			}
		default:
			if st == Type(tBool) {
				if !(trueC && falseC) {
					c.errf(e.Pos, "match on bool is not exhaustive")
				}
			} else {
				c.errf(e.Pos, "match on %s is not exhaustive: add a `_ =>` arm", st)
			}
		}
	}
	if len(e.Arms) == 0 {
		e.T = tNever
		return tNever
	}
	// statement-like match (all void) or value
	allVoid := true
	for _, t := range ts {
		if !isVoid(t) && !isNever(t) {
			allVoid = false
		}
	}
	if allVoid && (want == nil || isVoid(want)) {
		allNever := true
		for _, t := range ts {
			if !isNever(t) {
				allNever = false
			}
		}
		if allNever {
			e.T = tNever
			return tNever
		}
		e.T = tVoid
		return tVoid
	}
	t := c.joinTypes(es, ts, want, e.Pos)
	e.T = t
	return t
}

// checkPattern returns (catchAll, variantIndex or -1, isNull, boolValue(-1/0/1)).
func (c *Checker) checkPattern(p Pattern, st Type) (bool, int, bool, int) {
	switch v := p.(type) {
	case *PWild:
		return true, -1, false, -1
	case *PNull:
		if _, ok := isNullable(st); !ok {
			c.errf(v.Pos, "null pattern on non-nullable type %s", st)
		}
		return false, 0, true, -1
	case *PLit:
		lt := underRanged(st)
		if d, ok := st.(*DistinctT); ok {
			lt = d
		}
		c.check(v.X, lt)
		c.coerce(v.X, lt, false)
		if _, ok := c.constEval(v.X); !ok {
			c.errf(v.Pos, "match patterns must be constants")
		}
		if bl, ok := v.X.(*BoolLit); ok {
			if bl.Val {
				return false, -1, false, 1
			}
			return false, -1, false, 0
		}
		return false, -1, false, -1
	case *PRange:
		lt := underRanged(st)
		if !isInt(lt) && kindOf(lt) != KChar && !isFloat(lt) {
			c.errf(v.Pos, "range patterns need a numeric or char scrutinee, not %s", st)
		}
		c.check(v.Lo, lt)
		c.coerce(v.Lo, lt, false)
		c.check(v.Hi, lt)
		c.coerce(v.Hi, lt, false)
		return false, -1, false, -1
	case *PVariant:
		switch tv := st.(type) {
		case *EnumT:
			c.resolveEnum(tv)
			vr := tv.Variant(v.Name)
			if v.Qual != "" && v.Qual != tv.Decl.Name {
				c.errf(v.Pos, "pattern type %s does not match %s", v.Qual, st)
			}
			if vr == nil {
				if v.Qual == "" && !v.HasParens && isLowerStart(v.Name) {
					v.BindAll = c.bindPattern(v.Name, st, v.Pos)
					return true, -1, false, -1
				}
				c.errf(v.Pos, "%s has no variant %s", st, v.Name)
				return false, -1, false, -1
			}
			v.Variant = vr
			if v.HasParens {
				// A field whose type is void in this instance (Ok of
				// `void ! E`) is not stored, but a pattern may still
				// name it, as Result's generic methods do with Ok(v).
				if len(vr.Fields) == 0 && vr.From == nil && vr.Index < len(tv.Decl.Variants) && len(v.Binds) == len(tv.Decl.Variants[vr.Index].Fields) {
					for _, b := range v.Binds {
						v.Syms = append(v.Syms, c.bindPattern(b, tVoid, v.Pos))
					}
					return false, vr.Index, false, -1
				}
				if len(v.Binds) != len(vr.Fields) {
					c.errf(v.Pos, "variant %s has %d field(s), pattern binds %d", vr.Name, len(vr.Fields), len(v.Binds))
				}
				for i, b := range v.Binds {
					var ft Type = tVoid
					if i < len(vr.Fields) {
						ft = vr.Fields[i].Type
					}
					v.Syms = append(v.Syms, c.bindPattern(b, ft, v.Pos))
				}
			}
			return false, vr.Index, false, -1
		case *NullableT:
			if v.HasParens || v.Qual != "" {
				c.errf(v.Pos, "use a plain name to bind the non-null value of %s", st)
			}
			v.BindAll = c.bindPattern(v.Name, tv.Elem, v.Pos)
			return false, 1, false, -1
		default:
			if v.HasParens || v.Qual != "" {
				c.errf(v.Pos, "%s is not an enum", st)
				return false, -1, false, -1
			}
			v.BindAll = c.bindPattern(v.Name, st, v.Pos)
			return true, -1, false, -1
		}
	}
	return false, -1, false, -1
}

func isLowerStart(s string) bool { return len(s) > 0 && s[0] >= 'a' && s[0] <= 'z' }

func (c *Checker) bindPattern(name string, t Type, p Pos) *Symbol {
	s := c.newSym(name, SVar, t)
	s.Binding = true
	s.Pos = p
	if name != "_" {
		c.scope.Syms[name] = s
	}
	return s
}
