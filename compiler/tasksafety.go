package compiler

import (
	"reflect"
	"sort"
	"strings"
)

// Shared writes from tasks.
//
// A spawned task and the iterations of a parallel for run at the same time
// as other code. Copies are private to them, and Mutex, Atomic and Chan
// synchronize, but an Rc handed to them shares one object: two tasks
// writing it race. checkTaskSharing rejects a task when
//
//   - an Rc<T> (or Weak<T>) is reachable from what the task is given: the
//     spawned call's arguments and receiver, or the variables a parallel
//     body captures. Reachability follows fields, tuples, nullables, enum
//     payloads, fixed arrays and type arguments (List<Rc<T>>,
//     Chan<Rc<T>>); not raw pointers, which is what keeps Mutex<T>,
//     Atomic<T> and Chan<T> of plain values usable, and
//   - the task's code writes into a T held by a smart-pointer handle
//     (anything with deref, which is Rc in std): an assignment, a ref
//     argument, a ref method call or ref iteration whose place goes
//     through the handle, in the spawned function, a parallel body, any
//     function they call (transitively, lambdas in them included), or
//     any call of a function value the task was given (reachable from its
//     inputs, like an Rc), whose code is unknown and counts as writing
//     every type. Closures the task's own code makes are scanned with it.
//
// Closures handed to a task are not looked into (their captures are not
// visible in their type), and a write on the spawning side while a task
// only reads is not caught.

type sharedWrite struct {
	t   Type
	pos Pos
	fn  string // function containing the write
}

type fnWrites struct {
	writes  []sharedWrite
	unknown *Pos // first call of a function value
	callees []*FuncInst
}

var rtFuncInstPtr = reflect.TypeOf((*FuncInst)(nil))

// directWrites scans one body for writes through smart pointers, calls of
// function values and the functions it calls.
func directWrites(body any, fname string) *fnWrites {
	w := &fnWrites{}
	seenFi := map[*FuncInst]bool{}
	addCallee := func(fi *FuncInst) {
		if fi != nil && !seenFi[fi] {
			seenFi[fi] = true
			w.callees = append(w.callees, fi)
		}
	}
	place := func(e Expr, p Pos) {
		if t := sharedPlaceType(e); t != nil {
			w.writes = append(w.writes, sharedWrite{t, p, fname})
		}
	}
	inspectAST(body, func(n any) {
		switch v := n.(type) {
		case *AssignStmt:
			place(v.L, v.Pos)
		case *Call:
			for i, a := range v.Args {
				if a.Ref {
					place(a.X, a.X.P())
				} else if i < len(v.Modes) && v.Modes[i] == PRef && i < len(v.Final) && v.Final[i] != nil {
					place(v.Final[i], v.Final[i].P())
				}
			}
			if v.RefMarked && v.Kind == CMethod {
				done := false
				for k := len(v.RecvVia) - 1; k >= 0; k-- {
					if t := derefElem(v.RecvVia[k]); t != nil {
						w.writes = append(w.writes, sharedWrite{t, v.Pos, fname})
						done = true
						break
					}
				}
				if !done && v.Recv != nil {
					place(v.Recv, v.Pos)
				}
			}
			if v.Kind == CClosure && w.unknown == nil {
				p := v.Pos
				w.unknown = &p
			}
			if m, ok := v.Fn.(*Member); ok {
				if id, ok := m.X.(*Ident); ok && id.Name == "mem" && m.Name == "take" && len(v.Args) > 0 {
					place(v.Args[0].X, v.Pos)
				}
			}
		case *ForStmt:
			if v.Ref {
				for _, it := range v.Iters {
					place(it.X, it.X.P())
				}
			}
		}
		// every function the node refers to may run
		rv := reflect.ValueOf(n).Elem()
		for i := 0; i < rv.NumField(); i++ {
			f := rv.Field(i)
			switch {
			case f.Type() == rtFuncInstPtr:
				if !f.IsNil() {
					addCallee(f.Interface().(*FuncInst))
				}
			case f.Kind() == reflect.Slice && f.Type().Elem() == rtFuncInstPtr:
				for k := 0; k < f.Len(); k++ {
					addCallee(f.Index(k).Interface().(*FuncInst))
				}
			}
		}
	})
	return w
}

// derefElem is T for a smart-pointer deref method returning *T.
func derefElem(fi *FuncInst) Type {
	if fi == nil || fi.Decl == nil || fi.Decl.Name != "deref" {
		return nil
	}
	if p, ok := fi.Ret.(*PtrT); ok {
		return p.Elem
	}
	return nil
}

// sharedPlaceType is the type of the object a write to place e lands in
// when that object is held by a smart pointer (the innermost deref on the
// path), or nil.
func sharedPlaceType(e Expr) Type {
	for {
		switch v := e.(type) {
		case *Paren:
			e = v.X
			continue
		case *RefExpr:
			e = v.X
			continue
		case *Index:
			e = v.X
			continue
		case *Member:
			if t := derefElem(v.Deref); t != nil {
				return t
			}
			e = v.X
			continue
		}
		return nil
	}
}

// taskWrites is the union of the direct writes of every function reachable
// from the roots.
func (c *Checker) taskWrites(bodies []any, names []string, roots []*FuncInst) (writes []sharedWrite, unknown *Pos, unknownFn string) {
	if c.writesMemo == nil {
		c.writesMemo = map[*FuncInst]*fnWrites{}
	}
	seen := map[*FuncInst]bool{}
	queue := append([]*FuncInst(nil), roots...)
	take := func(w *fnWrites, name string) {
		writes = append(writes, w.writes...)
		if w.unknown != nil && unknown == nil {
			unknown, unknownFn = w.unknown, name
		}
		queue = append(queue, w.callees...)
	}
	for i, b := range bodies {
		take(directWrites(b, names[i]), names[i])
	}
	for len(queue) > 0 {
		fi := queue[0]
		queue = queue[1:]
		if seen[fi] || fi.Body == nil {
			continue
		}
		seen[fi] = true
		w := c.writesMemo[fi]
		if w == nil {
			w = directWrites(fi.Body, fi.Decl.Name)
			c.writesMemo[fi] = w
		}
		take(w, fi.Decl.Name)
	}
	return
}

// fnValueKey marks, in a rcTargets set, that a function value is
// reachable: a closure the task gets may be called by it.
const fnValueKey = "\x00fn"

// rcTargets adds to set every T for which an Rc<T> or Weak<T> is
// reachable from a value of type t (and fnValueKey for a function value).
func rcTargets(t Type, set map[string]Type, seen map[Type]bool) {
	if t == nil || seen[t] {
		return
	}
	seen[t] = true
	switch v := t.(type) {
	case *StructT:
		if v.Decl != nil && v.Decl.Mod != nil && v.Decl.Mod.IsStd && (v.Decl.Name == "Shared" || v.Decl.Name == "Weak") && len(v.Args) == 1 {
			set[v.Args[0].String()] = v.Args[0]
		}
		for _, a := range v.Args {
			rcTargets(a, set, seen)
		}
		for _, f := range v.Fields {
			if _, raw := f.Type.(*PtrT); !raw {
				rcTargets(f.Type, set, seen)
			}
		}
	case *EnumT:
		for _, a := range v.Args {
			rcTargets(a, set, seen)
		}
		for _, vr := range v.Variants {
			for _, f := range vr.Fields {
				rcTargets(f.Type, set, seen)
			}
		}
	case *NullableT:
		rcTargets(v.Elem, set, seen)
	case *TupleT:
		for _, e := range v.Elems {
			rcTargets(e, set, seen)
		}
	case *ArrayT:
		rcTargets(v.Elem, set, seen)
	case *FuncT:
		set[fnValueKey] = nil
	case *DistinctT:
		rcTargets(v.Base, set, seen)
	case *BuiltinT:
		if v.Kind == "Shared" || v.Kind == "Weak" {
			if v.Elem != nil {
				set[v.Elem.String()] = v.Elem
			}
		}
		rcTargets(v.Elem, set, seen)
	}
}

// checkTaskSharing runs after all bodies are checked (see the comment at
// the top of this file).
func (c *Checker) checkTaskSharing() {
	for _, sp := range c.Spawns {
		call, ok := sp.X.(*Call)
		if !ok || call.Inst == nil {
			continue
		}
		targets := map[string]Type{}
		seen := map[Type]bool{}
		for _, a := range call.Final {
			if a != nil {
				rcTargets(finalType(a), targets, seen)
			}
		}
		if call.Recv != nil {
			rcTargets(finalType(call.Recv), targets, seen)
		}
		_, fnGiven := targets[fnValueKey]
		delete(targets, fnValueKey)
		if len(targets) == 0 {
			continue
		}
		writes, unknown, unknownFn := c.taskWrites(nil, nil, []*FuncInst{call.Inst})
		if !fnGiven {
			unknown = nil // every closure it calls was made by its own code, scanned above
		}
		c.reportTaskSharing(sp.Pos, "spawn "+call.Inst.Decl.Name+": the task", "share writable state through Mutex<T>, Atomic<T> or Chan<T>, or give the task its own copy", targets, writes, unknown, unknownFn)
	}
	for _, pf := range c.ParFors {
		if pf.Ctx == nil {
			continue
		}
		targets := map[string]Type{}
		seen := map[Type]bool{}
		for _, s := range pf.Ctx.Captures {
			if s.Kind == SVar && !s.Reduce {
				rcTargets(s.Type, targets, seen)
			}
		}
		_, fnGiven := targets[fnValueKey]
		delete(targets, fnValueKey)
		if len(targets) == 0 {
			continue
		}
		writes, unknown, unknownFn := c.taskWrites([]any{pf.Body}, []string{"the loop body"}, nil)
		if !fnGiven {
			unknown = nil
		}
		c.reportTaskSharing(pf.Pos, "parallel for: the body", "share writable state through Mutex<T>, Atomic<T> or Chan<T>, or use reduce", targets, writes, unknown, unknownFn)
	}
}

// reportTaskSharing reports the first write (or function-value call) of
// the task that can reach one of the shared Rc targets.
func (c *Checker) reportTaskSharing(at Pos, subject, fix string, targets map[string]Type, writes []sharedWrite, unknown *Pos, unknownFn string) {
	for _, w := range writes {
		if _, ok := targets[w.t.String()]; ok {
			c.errf(at, "%s writes to the %s behind a Shared handle %s (in %s, %s:%d); %s", subject, w.t, "that other threads also hold", w.fn, shortFile(w.pos.File), w.pos.Line, fix)
			return
		}
	}
	if unknown != nil {
		var names []string
		for k := range targets {
			names = append(names, k)
		}
		sort.Strings(names)
		c.errf(at, "%s calls a function value (in %s, %s:%d), which could write to the %s behind a Shared handle that other threads also hold; %s", subject, unknownFn, shortFile(unknown.File), unknown.Line, strings.Join(names, ", "), fix)
	}
}

func shortFile(f string) string {
	if i := strings.LastIndexAny(f, "/\\"); i >= 0 {
		return f[i+1:]
	}
	return f
}
