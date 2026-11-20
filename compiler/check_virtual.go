package compiler

import (
	"fmt"
	"sort"
	"strings"
)

// Checking of struct inheritance and virtual methods (see lower_virtual.go
// for how they are compiled).

// stdHandle reports whether t is std's Shared<T> or Weak<T> (kind
// "Shared" or "Weak") and gives T.
func stdHandle(t Type) (string, Type) {
	st, ok := t.(*StructT)
	if !ok || st.Decl == nil || st.Decl.Mod == nil || !st.Decl.Mod.IsStd || len(st.Args) != 1 {
		return "", nil
	}
	switch st.Decl.Name {
	case "Shared", "Weak":
		return st.Decl.Name, st.Args[0]
	}
	return "", nil
}

// handleUpcast reports whether a Shared<D> (or Weak<D>) may be used as a
// Shared<B> (Weak<B>): D extends B and B has virtual methods, so the
// object is dropped as what it is through its vtable. The handle's bits
// don't change.
func handleUpcast(from, to Type) bool {
	fk, fe := stdHandle(from)
	tk, te := stdHandle(to)
	if fk == "" || fk != tk {
		return false
	}
	return structUpcast(fe, te) && te.(*StructT).Poly
}

// structUpcast reports whether from is a struct extending the struct to
// (and not to itself).
func structUpcast(from, to Type) bool {
	fs, ok := from.(*StructT)
	ts, ok2 := to.(*StructT)
	return ok && ok2 && fs != ts && fs.Extends(ts)
}

// resolveFamilies resolves every non-generic struct of the user's modules,
// and every struct of the loaded std modules that extends another, before
// any function is checked, so each struct knows all the structs that
// extend it (calls are compiled knowing every override), and checks the
// virtual methods of each family.
func (c *Checker) resolveFamilies() {
	var poly []*StructT
	for _, m := range c.familyMods() {
		c.mod = m
		for _, f := range m.Files {
			for _, sd := range f.Structs {
				if len(sd.TypeParams) > 0 {
					continue
				}
				// a std struct that extends nothing is resolved when used:
				// only those extending another add to a family
				if m.IsStd && sd.Base == nil {
					continue
				}
				st := c.instStruct(sd, nil)
				c.resolveStruct(st)
				if st.Poly || st.Base != nil {
					poly = append(poly, st)
				}
			}
		}
		c.mod = nil
	}
	// generic structs can't have virtual methods (each instance would need
	// its own family)
	for h, tab := range c.methods {
		_ = h
		for _, es := range tab {
			for _, e := range es {
				if e.Fn.Virtual && e.Impl != nil && len(e.Impl.TypeParams) > 0 && e.Fn.Mod != nil && !e.Fn.Mod.IsStd {
					c.errf(e.Fn.Pos, "a generic struct cannot have virtual methods yet (%s)", e.Fn.Name)
				}
			}
		}
	}
	for _, st := range poly {
		c.resolveVirtuals(st)
		c.structHooks(st)
		c.checkInheritedHooks(st)
		// every method a vtable holds is checked and compiled
		for _, im := range st.Impls {
			if im != nil {
				c.instFn(im.Fn, map[string]Type{}, im.Owner, im.Fn.Pos)
			}
		}
	}
}

// familyMods are the user's modules, then the std modules loaded so far,
// in name order: the modules whose structs can form families.
func (c *Checker) familyMods() []*Module {
	mods := c.userMods()
	var std []*Module
	for k, m := range c.mods {
		if !strings.HasPrefix(k, "main:") && m.IsStd {
			std = append(std, m)
		}
	}
	sort.Slice(std, func(i, j int) bool { return std[i].Name < std[j].Name })
	return append(mods, std...)
}

// checkInheritedHooks rejects a struct that would copy a base's state
// without the base's clone.
func (c *Checker) checkInheritedHooks(st *StructT) {
	if st.Base == nil || st.CloneHook != nil {
		return
	}
	for b := st.Base; b != nil; b = b.Base {
		c.structHooks(b)
		if b.CloneHook != nil {
			c.errf(st.Decl.Pos, "%s extends %s, which defines clone: %s needs its own fn clone(view self) : %s", st, b, st, st)
			return
		}
	}
}

// abstractReason explains why a struct with required methods can't be
// built ("" when it can).
func (c *Checker) abstractReason(st *StructT) string {
	if !st.Poly {
		return ""
	}
	c.resolveVirtuals(st)
	if !st.Abstract {
		return ""
	}
	for i, im := range st.Impls {
		if im.Fn.Body == nil {
			return fmt.Sprintf("%s is required (declared in %s without a body) and %s doesn't define it", st.Slots[i].Name, st.Slots[i].Owner, st)
		}
	}
	return ""
}

// checkTypeTest checks `x is T` and `x as T`.
func (c *Checker) checkTypeTest(v *TypeTest) Type {
	xt := c.check(v.X, nil)
	target, ok := c.resolveType(v.Type).(*StructT)
	op := "is"
	if v.As {
		op = "as"
	}
	if !ok {
		c.errf(v.Pos, "%s needs a struct type after it", op)
		return tBool
	}
	c.resolveStruct(target)
	v.Target = target
	src := xt
	if n, isN := xt.(*NullableT); isN {
		src = n.Elem
		v.Null = true
	}
	if k, e := stdHandle(src); k == "Shared" {
		v.Handle = true
		src = e
	} else if v.Null {
		c.errf(v.Pos, "%s on a nullable value needs a Shared<T>? handle; %s is %s", op, exprName(v.X), xt)
		return tBool
	} else if v.As {
		c.errf(v.Pos, "as needs a Shared handle (Shared<T> or Shared<T>?); %s is %s. Test a struct with `is`", exprName(v.X), xt)
		return tBool
	}
	st, ok := src.(*StructT)
	if !ok || !st.Poly {
		c.errf(v.Pos, "%s needs a struct with virtual methods (or a Shared handle to one); %s is %s", op, exprName(v.X), xt)
		return tBool
	}
	if !target.Extends(st) && !st.Extends(target) {
		c.errf(v.Pos, "%s never holds a %s: %s doesn't extend %s", exprName(v.X), target, target, st)
	}
	if v.As {
		return mkNullable(c.rcOf(target, v.Pos))
	}
	return tBool
}

// satisfiesStruct reports whether bound names a struct (T: Component) and,
// if so, whether t is it or extends it.
func (c *Checker) satisfiesStruct(t Type, bound string) (bool, bool) {
	s := c.lookupTypeSymQuiet(bound)
	if s == nil {
		return false, false
	}
	sd, ok := s.TypeDecl.(*StructDecl)
	if !ok || len(sd.TypeParams) > 0 {
		return false, false
	}
	b := c.instStruct(sd, nil)
	c.resolveStruct(b)
	st, ok := t.(*StructT)
	return true, ok && st.Extends(b)
}
