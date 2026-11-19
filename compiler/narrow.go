package compiler

import (
	"fmt"
	"reflect"
)

// Null narrowing support: which variables a region of code can change.
// The checks are syntactic and by name, so a shadowing binding of the
// same name only makes them more conservative.

// inspectAST calls f for every AST node under root, parents first.
func inspectAST(root any, f func(n any)) {
	seen := map[uintptr]bool{}
	var walk func(v reflect.Value)
	walk = func(v reflect.Value) {
		switch v.Kind() {
		case reflect.Interface:
			if !v.IsNil() {
				walk(v.Elem())
			}
		case reflect.Ptr:
			if v.IsNil() || !isASTType(v.Type()) || seen[v.Pointer()] {
				return
			}
			seen[v.Pointer()] = true
			f(v.Interface())
			walk(v.Elem())
		case reflect.Struct:
			t := v.Type()
			for i := 0; i < v.NumField(); i++ {
				if t.Field(i).IsExported() {
					walk(v.Field(i))
				}
			}
		case reflect.Slice, reflect.Array:
			for i := 0; i < v.Len(); i++ {
				walk(v.Index(i))
			}
		}
	}
	if root == nil {
		return
	}
	v := reflect.ValueOf(root)
	if v.Kind() == reflect.Ptr && v.IsNil() {
		return
	}
	walk(v)
}

// placeRootName is the variable at the root of a place (x in x.a[i].b),
// or "" when e is not rooted at a name.
func placeRootName(e Expr) string {
	switch v := e.(type) {
	case *Ident:
		return v.Name
	case *SelfExpr:
		return "self"
	case *Member:
		return placeRootName(v.X)
	case *Index:
		return placeRootName(v.X)
	case *Paren:
		return placeRootName(v.X)
	case *RefExpr:
		return placeRootName(v.X)
	}
	return ""
}

// mutatedNames adds to set the root name of every place the code under n
// can change: assignment targets, ref arguments, receivers of ref-marked
// method calls, `for x in ref xs` and mem.take.
func mutatedNames(n any, set map[string]bool) {
	add := func(e Expr) {
		if name := placeRootName(e); name != "" {
			set[name] = true
		}
	}
	inspectAST(n, func(n any) {
		switch v := n.(type) {
		case *AssignStmt:
			add(v.L)
		case *Call:
			for _, a := range v.Args {
				if a.Ref {
					add(a.X)
				}
			}
			if m, ok := v.Fn.(*Member); ok {
				if v.RefMarked {
					add(m.X)
				}
				if id, ok := m.X.(*Ident); ok && id.Name == "mem" && m.Name == "take" && len(v.Args) > 0 {
					add(v.Args[0].X)
				}
			}
		case *Unary:
			if v.Op == "&" {
				add(v.X)
			}
		case *ForStmt:
			if v.Ref {
				for _, it := range v.Iters {
					add(it.X)
				}
			}
		}
	})
}

// lambdaMutated reports whether a lambda anywhere in the current function
// may change the variable called name. Lambdas capture by reference, so
// calling one can null a variable between its check and its use.
func (c *Checker) lambdaMutated(name string) bool {
	top := c.cur
	for top != nil && top.Parent != nil {
		top = top.Parent
	}
	if top == nil || top.Inst == nil {
		return false
	}
	if top.lamMut == nil {
		top.lamMut = map[string]bool{}
		body := top.Inst.Body
		if body == nil && top.Inst.Decl != nil {
			body = top.Inst.Decl.Body
		}
		inspectAST(body, func(n any) {
			if l, ok := n.(*Lambda); ok {
				mutatedNames(l.Body, top.lamMut)
			}
		})
	}
	return top.lamMut[name]
}

// assignNarrowed handles `x = value` where x is narrowed to non-null: the
// store goes to the nullable variable itself. A value that may be null ends
// the narrowing for the rest of every enclosing region that narrowed x;
// that is only sound when no loop or lambda boundary lies between the
// null check and the assignment (an earlier use in the loop body would
// see the null on the next iteration).
func (c *Checker) assignNarrowed(v *AssignStmt, id *Ident) {
	s := id.Sym
	root := s.NarrowOf
	id.Sym = root
	id.setTy(root.Type)
	c.requireMutable(v.L, v.Pos)
	rt := c.check(v.R, root.Type)
	c.coerce(v.R, root.Type, false)
	_, maybeNull := isNullable(rt)
	if isPrim(rt, KNull) {
		maybeNull = true
	}
	if !maybeNull {
		return // still non-null: every narrowing stays valid
	}
	var scopes []*Scope
	for sc := c.scope; sc != nil; sc = sc.Parent {
		ns, ok := sc.Syms[s.Name]
		if !ok {
			continue
		}
		if ns.NarrowOf != root {
			break
		}
		if ns.NarrowCtx != c.cur || c.cur == nil || ns.NarrowLoops != c.cur.Loops {
			c.errf(v.Pos, "cannot assign a nullable value to %s here: it was checked against null outside this loop or lambda (assign before the null check, or check again after the assignment)", s.Name)
			return
		}
		scopes = append(scopes, sc)
	}
	for _, sc := range scopes {
		sc.Syms[s.Name] = root
	}
}

func unparen(e Expr) Expr {
	for {
		p, ok := e.(*Paren)
		if !ok {
			return e
		}
		e = p.X
	}
}

// narrowedWhole rejects passing a whole narrowed variable where the callee
// could store null into it (a ref T? parameter) or move it out. Writes
// through it (fields, elements, ref methods of T) keep it non-null.
func (c *Checker) narrowedWhole(e Expr, p Pos, what string) bool {
	id, ok := unparen(e).(*Ident)
	if !ok || id.Sym == nil || id.Sym.NarrowOf == nil {
		return false
	}
	c.errf(p, "cannot %s %s while it is narrowed to non-null; do it before the null check", what, id.Name)
	return true
}

// pathKey names a field path that a null check can narrow: x.a.b through
// plain struct fields, where x is a local variable or a copy parameter of
// the current function. Nothing else can reach such storage except
// through code that names x (assignments, ref arguments, ref method
// calls) or a lambda capturing it; fields reached through an Rc, a ref or
// view parameter, a binding or a pointer may be changed by any call, so
// they are not narrowed.
func (c *Checker) pathKey(e Expr) (string, *Symbol) {
	var names []string
	for {
		switch v := e.(type) {
		case *Paren:
			e = v.X
			continue
		case *Member:
			if v.Kind != MField || v.Safe || v.Field == nil || v.Deref != nil || v.Builtin != "" {
				return "", nil
			}
			names = append(names, v.Name)
			e = v.X
			continue
		}
		break
	}
	if len(names) == 0 {
		return "", nil
	}
	var s *Symbol
	switch v := e.(type) {
	case *Ident:
		s = v.Sym
	case *SelfExpr:
		s = v.Sym
	}
	if s == nil || s.Kind != SVar {
		return "", nil
	}
	for s.NarrowOf != nil {
		s = s.NarrowOf
	}
	if s.Binding || s.ParElem || s.Reduce || (s.IsParam && s.Mode != PCopy) || s.Ctx == nil || s.Ctx != c.cur {
		return "", nil
	}
	key := fmt.Sprintf("%p", s)
	for i := len(names) - 1; i >= 0; i-- {
		key += "." + names[i]
	}
	return key, s
}

// nullCheckedPaths is nullChecks for field paths: the members proven
// non-null when cond evaluates to truth.
func nullCheckedPaths(cond Expr, truth bool) []*Member {
	switch v := cond.(type) {
	case *Paren:
		return nullCheckedPaths(v.X, truth)
	case *Binary:
		if v.Op == "&&" && truth {
			return append(nullCheckedPaths(v.L, true), nullCheckedPaths(v.R, true)...)
		}
		if v.Op == "||" && !truth {
			return append(nullCheckedPaths(v.L, false), nullCheckedPaths(v.R, false)...)
		}
		if (v.Op == "!=" || v.Op == "==") && (v.Op == "!=") == truth {
			x := v.L
			if _, ok := v.L.(*NullLit); ok {
				x = v.R
			} else if _, ok := v.R.(*NullLit); !ok {
				return nil
			}
			if m, ok := unparen(x).(*Member); ok {
				return []*Member{m}
			}
		}
	case *Unary:
		if v.Op == "!" {
			return nullCheckedPaths(v.X, !truth)
		}
	}
	return nil
}

// narrowPaths narrows the field paths that cond proves non-null for the
// code in region (the AST the narrowing covers), unless that code can
// change the path's root variable: then the narrowing would need flow
// analysis, and the field stays nullable.
func (c *Checker) narrowPaths(cond Expr, truth bool, region ...any) {
	ms := nullCheckedPaths(cond, truth)
	if len(ms) == 0 {
		return
	}
	var mut map[string]bool
	for _, m := range ms {
		key, root := c.pathKey(m)
		if key == "" {
			continue
		}
		n, ok := isNullable(m.Ty())
		if !ok {
			continue
		}
		if mut == nil {
			mut = map[string]bool{}
			for _, r := range region {
				mutatedNames(r, mut)
			}
		}
		if mut[root.Name] || c.lambdaMutated(root.Name) {
			continue
		}
		if c.scope.Paths == nil {
			c.scope.Paths = map[string]Type{}
		}
		c.scope.Paths[key] = n.Elem
	}
}

// narrowedPath gives a member read its narrowed type inside a region where
// a null check covers its path.
func (c *Checker) narrowedPath(m *Member, t Type) Type {
	if _, ok := isNullable(t); !ok || c.scope == nil {
		return t
	}
	key, _ := c.pathKey(m)
	if key == "" {
		return t
	}
	for sc := c.scope; sc != nil; sc = sc.Parent {
		if nt, ok := sc.Paths[key]; ok {
			return nt
		}
	}
	return t
}
