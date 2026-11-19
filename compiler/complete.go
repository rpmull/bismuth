package compiler

import (
	"sort"
	"strconv"
	"strings"
)

// Completion is one candidate name for editor completion.
type Completion struct {
	Label  string
	Kind   EntKind
	Detail string // signature or type
	Doc    string
	// Snippet, when set, is an LSP snippet to insert instead of Label.
	Snippet string
}

// MemberCompletions lists what can follow the '.' or '?.' token at dot:
// fields and methods of a value, static functions and variants of a type,
// public members of a module. ok is false when the receiver's type is not
// known.
func (a *Analysis) MemberCompletions(dot Loc) (out []Completion, ok bool) {
	t, found := a.members[dot]
	if !found || t == nil {
		return nil, false
	}
	defer func() {
		if recover() != nil {
			out, ok = nil, false
		}
	}()
	seen := map[string]bool{}
	add := func(c Completion) {
		if c.Label == "" || seen[c.Label] || strings.HasPrefix(c.Label, "_") {
			return
		}
		seen[c.Label] = true
		out = append(out, c)
	}
	switch tv := t.(type) {
	case *ModuleT:
		for _, s := range scopeSyms(tv.Mod.Scope) {
			if s.Priv || s.Kind == SModule || s.Kind == SCMod {
				continue
			}
			if e := a.symEnt(s); e != nil {
				add(entCompletion(s.Name, e))
			}
		}
	case *CModT:
		for _, c := range cModCompletions(tv.C) {
			add(c)
		}
	case *TypeValT:
		if et, ok := tv.T.(*EnumT); ok {
			a.c.resolveEnum(et)
			for _, v := range et.Variants {
				add(entCompletion(v.Name, a.variantEnt(v)))
			}
		}
		a.methodCompletions(tv.T, false, add)
	case *IntrinsicModT:
		return nil, false
	default:
		elem := t
		if n, ok := isNullable(t); ok {
			elem = n.Elem
		}
		a.valueCompletions(elem, add, 0)
	}
	sort.SliceStable(out, func(i, j int) bool {
		if out[i].Kind != out[j].Kind {
			return out[i].Kind == EField || (out[i].Kind == EVariant && out[j].Kind != EField)
		}
		return out[i].Label < out[j].Label
	})
	return out, true
}

func (a *Analysis) valueCompletions(t Type, add func(Completion), depth int) {
	if st, ok := t.(*StructT); ok {
		a.c.resolveStruct(st)
		for _, f := range st.Fields {
			if f.Priv && fieldMod(f, st) != a.main {
				continue
			}
			add(entCompletion(f.Name, a.fieldEnt(st, f)))
		}
	}
	if tup, ok := t.(*TupleT); ok {
		for i, el := range tup.Elems {
			add(Completion{Label: strconv.Itoa(i), Kind: EField, Detail: typeText(el)})
		}
	}
	a.methodCompletions(t, true, add)
	// methods inherited from the structs t extends (add skips names
	// already offered, so overrides are listed once)
	if st, ok := t.(*StructT); ok {
		for b := st.Base; b != nil; b = b.Base {
			a.methodCompletions(b, true, add)
		}
	}
	// members reached through deref() (Shared<T>, Weak<T>) and asSlice()
	if depth == 0 {
		for _, via := range []string{"deref", "asSlice"} {
			if vf := a.c.findMethodQuiet(t, via); vf != nil {
				inner := vf.Ret
				if p, ok := inner.(*PtrT); ok {
					inner = p.Elem
				}
				a.valueCompletions(inner, add, depth+1)
			}
		}
	}
}

func (a *Analysis) methodCompletions(t Type, self bool, add func(Completion)) {
	var names []string
	byName := map[string][]implEntry{}
	for _, h := range []string{headOf(t), "*blanket"} {
		for n, es := range a.c.methods[h] {
			if _, ok := byName[n]; !ok {
				names = append(names, n)
			}
			byName[n] = append(byName[n], es...)
		}
	}
	sort.Strings(names)
	for _, n := range names {
		for _, ie := range byName[n] {
			if ie.Fn.HasSelf != self || (ie.Fn.Priv && ie.Fn.Mod != a.main) {
				continue
			}
			if _, ok := a.c.matchImplQuiet(ie.Impl, t); !ok {
				continue
			}
			add(entCompletion(n, a.fnEnt(ie.Fn)))
			break
		}
	}
}

// matchImplQuiet reports whether impl id applies to t without reporting
// errors.
func (c *Checker) matchImplQuiet(id *ImplDecl, t Type) (env map[string]Type, ok bool) {
	if id == nil {
		return nil, true
	}
	saveN, saveE := len(c.d.List), c.d.errors
	defer func() {
		if recover() != nil {
			ok = false
		}
		c.d.List, c.d.errors = c.d.List[:saveN], saveE
	}()
	return c.matchImpl(id, t)
}

func cModCompletions(cm *CModule) []Completion {
	var out []Completion
	for n := range cm.Funcs {
		out = append(out, Completion{Label: n, Kind: ECSym, Detail: "C function"})
	}
	for n := range cm.Vars {
		out = append(out, Completion{Label: n, Kind: ECSym, Detail: "C variable"})
	}
	for n := range cm.Typedef {
		out = append(out, Completion{Label: n, Kind: EType, Detail: "C type"})
	}
	for n := range cm.Macros {
		out = append(out, Completion{Label: n, Kind: EConst, Detail: "C macro"})
	}
	for n := range cm.Enums {
		out = append(out, Completion{Label: n, Kind: EConst, Detail: "C enum constant"})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Label < out[j].Label })
	return out
}

// ScopeCompletions lists the names visible at l: locals of the enclosing
// function declared before l, the module's declarations and imports, the
// prelude and the primitive types.
func (a *Analysis) ScopeCompletions(l Loc) []Completion {
	var out []Completion
	seen := map[string]bool{}
	add := func(c Completion) {
		if c.Label == "" || seen[c.Label] || c.Label == "_" {
			return
		}
		seen[c.Label] = true
		out = append(out, c)
	}
	var inner *FnScope
	for _, sc := range a.Scopes {
		if sc.File == l.File && !l.Less(sc.Start) && l.Less(sc.End) {
			if inner == nil || inner.Start.Less(sc.Start) {
				inner = sc
			}
		}
	}
	if inner != nil {
		// later declarations shadow earlier ones
		for i := len(inner.Locals) - 1; i >= 0; i-- {
			e := inner.Locals[i]
			if e.Def.Less(l) {
				add(entCompletion(e.Name, e))
			}
		}
	}
	var mod *Module
	for _, m := range a.c.userMods() {
		for _, f := range m.Files {
			if f.Path == l.File {
				mod = m
			}
		}
	}
	if mod == nil {
		mod = a.main
	}
	if mod != nil && mod.Scope != nil {
		for _, s := range scopeSyms(mod.Scope) {
			if e := a.symEnt(s); e != nil {
				add(entCompletion(s.Name, e))
			}
		}
	}
	for _, s := range scopeSyms(a.c.prelude) {
		if s.Priv || s.Kind == SModule {
			continue
		}
		if e := a.symEnt(s); e != nil {
			add(entCompletion(s.Name, e))
		}
	}
	for _, s := range scopeSyms(a.c.universe) {
		if e := a.symEnt(s); e != nil {
			add(entCompletion(s.Name, e))
		}
	}
	return out
}

// StdModules lists the std modules that can be imported.
func (a *Analysis) StdModules() []string {
	if ml, ok := a.std.(interface{ Modules() []string }); ok {
		return ml.Modules()
	}
	return nil
}

func scopeSyms(sc *Scope) []*Symbol {
	if sc == nil {
		return nil
	}
	var out []*Symbol
	for _, s := range sc.Syms {
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out
}

func entCompletion(label string, e *Entity) Completion {
	c := Completion{Label: label, Kind: e.Kind, Detail: e.Sig, Doc: e.Doc}
	switch e.Kind {
	case EVar, EParam, EField:
		if e.Type != "" {
			c.Detail = e.Type
		}
	case EType:
		if e.TypeKind != "" && e.TypeKind != "prim" {
			c.Detail = e.TypeKind + " " + e.Name
		}
	}
	if strings.Contains(c.Detail, "\n") {
		c.Detail = strings.SplitN(c.Detail, "\n", 2)[0]
	}
	return c
}
