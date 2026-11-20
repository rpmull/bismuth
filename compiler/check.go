package compiler

import (
	"fmt"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"unicode"
)

type SymKind int

const (
	SVar SymKind = iota
	SConst
	SFunc
	SType
	SModule
	SCMod
	SBuiltin
)

type Symbol struct {
	Name    string
	Kind    SymKind
	Type    Type
	Mutable bool
	IsParam bool
	Mode    ParamMode
	Ctx     *FnCtx
	ID      int
	Pos     Pos
	// const
	Const     *ConstVal
	ConstDecl *ConstDecl
	Untyped   bool // untyped numeric constant
	// function
	Fn *FnDecl
	// type
	TypeVal  Type
	TypeDecl any // *StructDecl, *EnumDecl, *TypeDecl (resolved lazily)
	Mod      *Module
	CMod     *CModule
	Builtin  string
	// narrowing: this symbol is a non-null view of NarrowOf, made in
	// NarrowCtx at loop depth NarrowLoops
	NarrowOf    *Symbol
	NarrowCtx   *FnCtx
	NarrowLoops int
	// match binding: payload field of a scrutinee
	Binding bool
	// parallel-for element bound by ref
	ParElem bool
	// reduce accumulator inside a parallel body
	Reduce bool
	Used   bool
	Priv   bool
	IsSelf bool
	// set when the variable is assigned somewhere in a narrowed region
	Assigned bool
}

type Scope struct {
	Parent *Scope
	Syms   map[string]*Symbol
	Paths  map[string]Type // field paths narrowed to non-null (see narrowPaths)
}

func newScope(p *Scope) *Scope { return &Scope{Parent: p, Syms: map[string]*Symbol{}} }

func (s *Scope) lookup(n string) *Symbol {
	for sc := s; sc != nil; sc = sc.Parent {
		if sym, ok := sc.Syms[n]; ok {
			return sym
		}
	}
	return nil
}

type Module struct {
	Name     string
	Dir      string
	Files    []*File
	Scope    *Scope
	IsStd    bool
	Prelude  bool
	Impls    []*ImplDecl
	CImports []*CModule
	loaded   bool
}

// FnCtx is a function-like body: a function, a lambda, a parallel-for
// body or a spawned call thunk.
type FnCtx struct {
	Parent   *FnCtx
	Kind     string // "fn", "lambda", "par"
	Ret      Type
	Async    bool
	Unsafe   bool
	Inst     *FuncInst
	Lambda   *Lambda
	Par      *ForStmt
	Captures []*Symbol
	capSet   map[*Symbol]bool
	Loops    int
	lamMut   map[string]bool // names some lambda in the function assigns (see lambdaMutated)
}

func (f *FnCtx) addCapture(s *Symbol) {
	if f.capSet == nil {
		f.capSet = map[*Symbol]bool{}
	}
	if !f.capSet[s] {
		f.capSet[s] = true
		f.Captures = append(f.Captures, s)
	}
}

type FuncInst struct {
	Decl     *FnDecl
	Env      map[string]Type // impl + fn type params
	TypeArgs []Type
	Self     Type // receiver type for methods
	Params   []*Symbol
	PTypes   []FParam
	Ret      Type
	Body     Expr
	CName    string
	Checked  bool
	queued   bool
	Ctx      *FnCtx
	Mod      *Module
	SelfSym  *Symbol
	Generic  bool
	Used     bool
	Key      string
	Pos      Pos
}

func (f *FuncInst) FuncType() *FuncT { return mkFunc(f.PTypes, f.Ret) }

func (f *FuncInst) DisplayName() string {
	n := f.Decl.Name
	if f.Self != nil {
		n = f.Self.String() + "." + n
	}
	if len(f.TypeArgs) > 0 {
		var s []string
		for _, t := range f.TypeArgs {
			s = append(s, t.String())
		}
		n += "<" + strings.Join(s, ", ") + ">"
	}
	return n
}

type implEntry struct {
	Impl *ImplDecl
	Fn   *FnDecl
}

type Checker struct {
	d        *Diags
	mods     map[string]*Module
	modOrder []*Module
	main     *Module
	universe *Scope
	prelude  *Scope
	std      StdSource
	userDir  string

	// method tables: head key → name → entries
	methods map[string]map[string][]implEntry

	insts    map[string]*FuncInst
	instList []*FuncInst
	queue    []*FuncInst

	// current state
	mod      *Module
	scope    *Scope
	cur      *FnCtx
	env      map[string]Type
	selfType Type
	unsafeN  int
	symID    int
	tparamID int

	resultDecl *EnumDecl
	strbufDecl *StructDecl
	listDecl   *StructDecl
	mapDecl    *StructDecl

	CMods   []*CModule
	Links   []string
	Tests   []*FuncInst
	Hot     []*FuncInst
	Spawns  []*Spawn
	Lambdas []*Lambda
	ParFors []*ForStmt
	// Shaders holds the compiled shader stages (CheckShaders).
	Shaders map[*FuncInst]*ShaderOut

	writesMemo map[*FuncInst]*fnWrites // see checkTaskSharing

	// serdeDefaults are struct fields' default values, checked for
	// core.deserialize to fill missing fields with (check_serde.go)
	serdeDefaults map[*Field]Expr

	cfg *Config
	// declared but unused warnings etc.
	structList []*StructT
	enumList   []*EnumT
}

type Config struct {
	// Target is the OS the program is built for: linux, windows or darwin.
	// Empty means the standard library's target (see targetOS).
	Target   string
	CC       string
	CFlags   []string
	Includes []string
	NoLint   bool
	Hot      bool
	NoChecks bool
	// Debug records the variables of each function for debug information.
	Debug bool
	// ReadFile, when set, reads imported user modules in place of the disk
	// (a language server passes the editor's unsaved buffers through it).
	ReadFile func(path string) (string, error)
	// Precompile, when set, turns each compiled shader stage's HLSL and
	// MSL into the backends' binaries (out.DXBC, out.MetalLib) where the
	// host has their compilers, so programs load them instead of
	// compiling at run time. A failure only warns: the program then
	// compiles the source when it loads the shader.
	Precompile func(out *ShaderOut) error
}

// StdSource provides the embedded standard library.
type StdSource interface {
	Module(name string) (files map[string]string, ok bool)
	Prelude() []string
}

func NewChecker(d *Diags, std StdSource, cfg *Config) *Checker {
	c := &Checker{d: d, mods: map[string]*Module{}, std: std, methods: map[string]map[string][]implEntry{},
		insts: map[string]*FuncInst{}, cfg: cfg}
	c.universe = newScope(nil)
	c.initUniverse()
	c.prelude = newScope(c.universe)
	return c
}

func (c *Checker) errf(p Pos, f string, a ...any)  { c.d.Errorf(p, f, a...) }
func (c *Checker) warnf(p Pos, f string, a ...any) {
	if c.mod != nil && c.mod.IsStd {
		return
	}
	c.d.Warnf(p, f, a...)
}

func (c *Checker) initUniverse() {
	add := func(n string, t Type) {
		c.universe.Syms[n] = &Symbol{Name: n, Kind: SType, TypeVal: t}
	}
	// Only true primitives are native. Vectors, matrices, smart pointers,
	// collections, tasks and the rest live in the standard library.
	for _, k := range []Kind{KVoid, KBool, KI8, KI16, KI32, KI64, KU8, KU16, KU32, KU64, KF32, KF64, KChar, KStr} {
		add(primNames[k], prim(k))
	}
	add("never", tNever)
	add("int", tI64)
	add("uint", tU64)
	add("float", tF32)
	add("byte", tU8)
	c.universe.Syms["mem"] = &Symbol{Name: "mem", Kind: SBuiltin, Builtin: "mem"}
	c.universe.Syms["core"] = &Symbol{Name: "core", Kind: SBuiltin, Builtin: "core"}
}

// ---------------- module loading ----------------

func (c *Checker) LoadMain(path, src string) *Module {
	c.userDir = filepath.Dir(path)
	if abs, err := filepath.Abs(c.userDir); err == nil {
		c.userDir = abs
	}
	for _, pn := range c.std.Prelude() {
		m := c.loadStd(pn)
		if m == nil {
			continue
		}
		m.Prelude = true
		for n, s := range m.Scope.Syms {
			if s.Priv || s.Kind == SModule {
				continue
			}
			c.prelude.Syms[n] = s
		}
	}
	name := strings.TrimSuffix(filepath.Base(path), ".bi")
	m := &Module{Name: name, Dir: c.userDir}
	c.mods["main:"+name] = m
	f := ParseFile(path, src, c.d)
	m.Files = append(m.Files, f)
	c.collect(m)
	c.main = m
	return m
}

// stdRoot is the namespace the standard library lives in (std.net,
// std.net.http, ...). User modules can't be named under it.
const stdRoot = "std"

func isStdPath(name string) bool { return name == stdRoot || strings.HasPrefix(name, stdRoot+".") }

// stdNamespaces lists the importable std namespaces, when the std source can
// list them.
func (c *Checker) stdNamespaces() []string {
	if ml, ok := c.std.(interface{ Modules() []string }); ok {
		return ml.Modules()
	}
	return nil
}

// stdHint suggests the std namespace a module name was probably meant to be:
// the old, flat name of a std module (net, fs) or the last part of one
// (http for std.net.http).
func (c *Checker) stdHint(name string) string {
	var cands, inner []string
	for _, ns := range c.stdNamespaces() {
		if strings.HasPrefix(ns, name+".") {
			inner = append(inner, ns)
		}
	}
	if isStdPath(name) && len(inner) > 0 {
		sort.Strings(inner)
		return " (" + name + " only groups other namespaces: " + strings.Join(inner, ", ") + ")"
	}
	for _, ns := range c.stdNamespaces() {
		if ns == stdRoot+".core" {
			continue
		}
		if ns == stdRoot+"."+name || strings.HasSuffix(ns, "."+name) {
			cands = append(cands, ns)
		}
	}
	if len(cands) == 0 {
		return ""
	}
	sort.Strings(cands)
	return " (the standard library's is " + strings.Join(cands, " or ") + ": import " + cands[0] + ";)"
}

// loadStd loads a std namespace by its full name, std.net say.
func (c *Checker) loadStd(name string) *Module {
	if m, ok := c.mods["std:"+name]; ok {
		return m
	}
	files, ok := c.std.Module(name)
	if !ok {
		return nil
	}
	m := &Module{Name: name, IsStd: true}
	c.mods["std:"+name] = m
	var keys []string
	for k := range files {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		m.Files = append(m.Files, ParseFile("std/"+k, files[k], c.d))
	}
	c.collect(m)
	return m
}

func (c *Checker) loadUser(name string, pos Pos) *Module {
	if m, ok := c.mods["main:"+name]; ok {
		return m
	}
	base := filepath.Join(c.userDir, strings.ReplaceAll(name, ".", string(filepath.Separator)))
	read := readFile
	if c.cfg != nil && c.cfg.ReadFile != nil {
		read = c.cfg.ReadFile
	}
	// name.bi, else the target's own file: name_windows.bi, name_linux.bi,
	// name_darwin.bi, or name_unix.bi for Linux and macOS (as std's files)
	cands := []string{base + ".bi", base + "_" + c.targetOS() + ".bi"}
	if c.targetOS() != "windows" {
		cands = append(cands, base+"_unix.bi")
	}
	var path, src string
	for _, cand := range cands {
		if s, err := read(cand); err == nil {
			path, src = cand, s
			break
		}
	}
	if path == "" {
		return nil
	}
	m := &Module{Name: name, Dir: c.userDir}
	c.mods["main:"+name] = m
	m.Files = append(m.Files, ParseFile(path, src, c.d))
	c.collect(m)
	return m
}

func (c *Checker) declare(sc *Scope, s *Symbol, p Pos) {
	if old, ok := sc.Syms[s.Name]; ok && old.Kind != SModule {
		c.errf(p, "%s is already declared at %s", s.Name, old.Pos)
		return
	}
	s.Pos = p
	sc.Syms[s.Name] = s
}

func (c *Checker) collect(m *Module) {
	m.Scope = newScope(c.prelude)
	save := c.mod
	c.mod = m
	defer func() { c.mod = save }()
	for _, f := range m.Files {
		for _, imp := range f.Imports {
			if imp.C {
				cm := c.importC(imp, m)
				if cm != nil {
					c.declare(m.Scope, &Symbol{Name: imp.Alias, Kind: SCMod, CMod: cm, Priv: true}, imp.Pos)
				}
				continue
			}
			var im *Module
			if isStdPath(imp.Path) {
				im = c.loadStd(imp.Path)
			} else if !m.IsStd {
				im = c.loadUser(imp.Path, imp.Pos)
			}
			if im == nil {
				c.errf(imp.Pos, "unknown module %s%s", imp.Path, c.stdHint(imp.Path))
				continue
			}
			if old, ok := m.Scope.Syms[imp.Alias]; ok && old.Kind == SModule && old.Mod != im && old.Pos.File == imp.Pos.File {
				c.errf(imp.Pos, "%s is already imported as %s at %s; import one of them under another name (import %s as ...)", imp.Alias, old.Mod.Name, old.Pos, imp.Path)
				continue
			}
			m.Scope.Syms[imp.Alias] = &Symbol{Name: imp.Alias, Kind: SModule, Mod: im, Pos: imp.Pos}
		}
		for _, sd := range f.Structs {
			sd.Mod = m
			c.declare(m.Scope, &Symbol{Name: sd.Name, Kind: SType, TypeDecl: sd, Mod: m}, sd.Pos)
			c.lintName(sd.Pos, sd.Name, "type")
		}
		for _, ed := range f.Enums {
			ed.Mod = m
			c.declare(m.Scope, &Symbol{Name: ed.Name, Kind: SType, TypeDecl: ed, Mod: m}, ed.Pos)
			c.lintName(ed.Pos, ed.Name, "type")
			for _, v := range ed.Variants {
				if v.From == nil {
					c.lintName(v.Pos, v.Name, "variant")
				}
			}
			if m.IsStd && ed.Name == "Result" {
				c.resultDecl = ed
			}
		}
		for _, td := range f.Types {
			td.Mod = m
			c.declare(m.Scope, &Symbol{Name: td.Name, Kind: SType, TypeDecl: td, Mod: m}, td.Pos)
			c.lintName(td.Pos, td.Name, "type")
		}
		for _, cd := range f.Consts {
			cd.Mod = m
			c.declare(m.Scope, &Symbol{Name: cd.Name, Kind: SConst, ConstDecl: cd, Mod: m}, cd.Pos)
			c.lintName(cd.Pos, cd.Name, "const")
		}
		for _, fd := range f.Fns {
			fd.Mod = m
			c.declare(m.Scope, &Symbol{Name: fd.Name, Kind: SFunc, Fn: fd, Mod: m, Priv: fd.Priv}, fd.Pos)
			c.lintName(fd.Pos, fd.Name, "fn")
		}
		for _, id := range f.Impls {
			id.Mod = m
			m.Impls = append(m.Impls, id)
			for _, fd := range id.Fns {
				fd.Mod = m
				fd.Impl = id
				c.lintName(fd.Pos, fd.Name, "fn")
			}
		}
	}
	for _, sd := range c.structDeclsOf(m) {
		if m.IsStd && sd.Name == "StrBuf" {
			c.strbufDecl = sd
		}
		if m.IsStd && sd.Name == "List" {
			c.listDecl = sd
		}
		if m.IsStd && sd.Name == "Map" {
			c.mapDecl = sd
		}
	}
	// register impls (needs type heads)
	for _, id := range m.Impls {
		c.registerImpl(id)
	}
}

func (c *Checker) structDeclsOf(m *Module) []*StructDecl {
	var r []*StructDecl
	for _, f := range m.Files {
		r = append(r, f.Structs...)
	}
	return r
}

func (c *Checker) lintName(p Pos, name, kind string) {
	if c.mod != nil && c.mod.IsStd || (c.cfg != nil && c.cfg.NoLint) || name == "_" || strings.HasPrefix(name, "_") {
		return
	}
	if c.generatedFile(p.File) {
		return
	}
	switch kind {
	case "type", "variant":
		if !isPascal(name) {
			c.d.Warnf(p, "%s name %s should be PascalCase", kind, name)
		}
	case "fn", "var", "field":
		if !isCamel(name) {
			c.d.Warnf(p, "%s name %s should be camelCase", kind, name)
		}
	case "const":
		if !isScreaming(name) {
			c.d.Warnf(p, "constant name %s should be SCREAMING_CASE", name)
		}
	}
}

// generatedFile reports whether path is a generated file of a loaded module.
func (c *Checker) generatedFile(path string) bool {
	for _, m := range c.mods {
		for _, f := range m.Files {
			if f.Path == path {
				return f.Generated
			}
		}
	}
	if c.mod != nil {
		for _, f := range c.mod.Files {
			if f.Path == path {
				return f.Generated
			}
		}
	}
	return false
}

func isPascal(s string) bool {
	r := []rune(s)
	return len(r) > 0 && unicode.IsUpper(r[0]) && !strings.Contains(s, "_")
}
func isCamel(s string) bool {
	r := []rune(s)
	return len(r) > 0 && unicode.IsLower(r[0]) && !strings.Contains(s, "_")
}
func isScreaming(s string) bool {
	for _, r := range s {
		if unicode.IsLower(r) {
			return false
		}
	}
	return true
}

// head key for method tables
func (c *Checker) headOfTypeExpr(te TypeExpr, tparams []TypeParam) string {
	switch v := te.(type) {
	case *TyName:
		for _, tp := range tparams {
			if tp.Name == v.Name {
				return "*blanket"
			}
		}
		if v.Mod == "" {
			if b := builtinGenericKind(v.Name); b != "" {
				return "builtin:" + b
			}
		}
		save := c.env
		c.env = nil
		defer func() { c.env = save }()
		sym := c.lookupTypeSym(v)
		if sym == nil {
			// implicitly generic impl param like impl List<T> where T unknown
			c.errf(v.Pos, "unknown type %s in impl", v.Name)
			return ""
		}
		if sym.TypeVal != nil {
			return headOf(sym.TypeVal)
		}
		switch d := sym.TypeDecl.(type) {
		case *StructDecl:
			return fmt.Sprintf("struct:%p", d)
		case *EnumDecl:
			return fmt.Sprintf("enum:%p", d)
		case *TypeDecl:
			return fmt.Sprintf("tdecl:%p", d)
		}
	case *TyNullable:
		return "nullable"
	case *TyPtr:
		return "ptr"
	case *TyArray:
		return "array"
	case *TyTuple:
		return "tuple"
	}
	return ""
}

func builtinGenericKind(n string) string { return "" }

func headOf(t Type) string {
	switch v := t.(type) {
	case *Prim:
		return "prim:" + primNames[v.K]
	case *StructT:
		return fmt.Sprintf("struct:%p", v.Decl)
	case *EnumT:
		return fmt.Sprintf("enum:%p", v.Decl)
	case *BuiltinT:
		return "builtin:" + v.Kind
	case *RangedT:
		return fmt.Sprintf("tdecl:%p", v.Decl)
	case *DistinctT:
		return fmt.Sprintf("tdecl:%p", v.Decl)
	case *NullableT:
		return "nullable"
	case *PtrT:
		return "ptr"
	case *CFnT:
		return "cfn"
	case *ArrayT:
		return "array"
	case *TupleT:
		return "tuple"
	}
	return ""
}

func (c *Checker) registerImpl(id *ImplDecl) {
	// impl List<T> where T is not a known type: treat T as an impl type param
	if tn, ok := id.Target.(*TyName); ok && len(id.TypeParams) == 0 {
		for _, a := range tn.Args {
			if an, ok := a.(*TyName); ok && an.Mod == "" && len(an.Args) == 0 && c.lookupTypeSymQuiet(an.Name) == nil {
				id.TypeParams = append(id.TypeParams, TypeParam{Name: an.Name})
			}
		}
	}
	save := c.mod
	c.mod = id.Mod
	h := c.headOfTypeExpr(id.Target, id.TypeParams)
	c.mod = save
	if h == "" {
		return
	}
	tab := c.methods[h]
	if tab == nil {
		tab = map[string][]implEntry{}
		c.methods[h] = tab
	}
	for _, fd := range id.Fns {
		tab[fd.Name] = append(tab[fd.Name], implEntry{Impl: id, Fn: fd})
	}
}

func (c *Checker) lookupTypeSymQuiet(n string) *Symbol {
	var sc *Scope
	if c.mod != nil {
		sc = c.mod.Scope
	} else {
		sc = c.prelude
	}
	s := sc.lookup(n)
	if s != nil && s.Kind == SType {
		return s
	}
	return nil
}

// ---------------- type resolution ----------------

func (c *Checker) curScope() *Scope {
	if c.scope != nil {
		return c.scope
	}
	if c.mod != nil {
		return c.mod.Scope
	}
	return c.prelude
}

func (c *Checker) lookupTypeSym(tn *TyName) *Symbol {
	if tn.Mod == "core" {
		// core.T names the prelude's T, for a module whose own T shadows it
		// (std.gfx's Sampler handle and the shader Sampler type)
		if ms := c.curScope().lookup("core"); ms != nil && ms.Kind == SBuiltin {
			if s := c.prelude.lookup(tn.Name); s != nil && s.Kind == SType {
				return s
			}
			return nil
		}
	}
	if tn.Mod != "" {
		ms := c.curScope().lookup(tn.Mod)
		if ms == nil {
			c.errf(tn.Pos, "unknown module %s", tn.Mod)
			return nil
		}
		switch ms.Kind {
		case SModule:
			s := ms.Mod.Scope.Syms[tn.Name]
			if s == nil || s.Kind != SType {
				return nil
			}
			return s
		case SCMod:
			ct := c.cType(ms.CMod, tn.Name, tn.Pos)
			if ct == nil {
				return nil
			}
			return &Symbol{Name: tn.Name, Kind: SType, TypeVal: ct}
		}
		return nil
	}
	s := c.curScope().lookup(tn.Name)
	if s == nil {
		// lazily loaded std module types are always qualified
		return nil
	}
	if s.Kind != SType {
		return nil
	}
	return s
}

func (c *Checker) resolveType(te TypeExpr) Type {
	if te == nil {
		return tVoid
	}
	switch v := te.(type) {
	case *TyName:
		return c.resolveTyName(v)
	case *TyNullable:
		e := c.resolveType(v.Elem)
		if isVoid(e) {
			c.errf(v.Pos, "void? is not a type")
		}
		return mkNullable(e)
	case *TyResult:
		return c.mkResult(c.resolveType(v.Ok), c.resolveType(v.Err), v.Pos)
	case *TyPtr:
		return mkPtr(c.resolveType(v.Elem))
	case *TyTuple:
		var es []Type
		for _, e := range v.Elems {
			es = append(es, c.resolveType(e))
		}
		return mkTuple(es)
	case *TyFn:
		var ps []FParam
		for _, p := range v.Params {
			ps = append(ps, FParam{Mode: p.Mode, Type: c.resolveType(p.Type)})
		}
		r := Type(tVoid)
		if v.Ret != nil {
			r = c.resolveType(v.Ret)
		}
		if v.C {
			var cps []Type
			for i, p := range ps {
				if p.Mode != PCopy {
					c.errf(v.Params[i].Type.tpos(), "a C function pointer's parameters are passed by copy (C has no ref or view)")
				}
				cps = append(cps, p.Type)
			}
			if v.COM {
				if len(cps) == 0 {
					c.errf(v.Pos, "a COM method takes the object pointer (this) as its first parameter")
				} else if _, ok := cps[0].(*PtrT); !ok {
					c.errf(v.Params[0].Type.tpos(), "a COM method's first parameter is the object pointer (this), not %s", cps[0])
				}
				if v.Variadic {
					c.errf(v.Pos, "a COM method (extern com fn) can't be variadic")
				}
				return mkComFn(cps, r)
			}
			return mkCFn(cps, r, v.Variadic)
		}
		if v.Variadic {
			c.errf(v.Pos, "only a C function pointer type (extern c fn) can be variadic")
		}
		return mkFunc(ps, r)
	case *TyArray:
		cv, ok := c.constEval(v.N)
		n := int64(0)
		if !ok || cv.Kind != CInt {
			c.errf(v.Pos, "array size must be a constant integer")
		} else {
			n = cv.I
		}
		return mkArray(n, c.resolveType(v.Elem))
	}
	return tVoid
}

func (c *Checker) mkResult(ok, err Type, p Pos) Type {
	if c.resultDecl == nil {
		c.errf(p, "Result is not available (std core not loaded)")
		return tVoid
	}
	return c.instEnum(c.resultDecl, []Type{ok, err})
}

func (c *Checker) resolveTyName(v *TyName) Type {
	if v.Mod == "" {
		if c.env != nil {
			if t, ok := c.env[v.Name]; ok {
				if len(v.Args) > 0 {
					c.errf(v.Pos, "type parameter %s takes no type arguments", v.Name)
				}
				return t
			}
		}
		if v.Name == "Self" {
			if c.selfType == nil {
				c.errf(v.Pos, "Self is only valid inside impl blocks")
				return tVoid
			}
			return c.selfType
		}
		if k := builtinGenericKind(v.Name); k != "" && k != "Arena" {
			if len(v.Args) != 1 {
				c.errf(v.Pos, "%s takes exactly one type argument", v.Name)
				return tVoid
			}
			return mkBuiltin(k, c.resolveType(v.Args[0]))
		}
		if v.Name == "Result" && len(v.Args) == 2 {
			return c.mkResult(c.resolveType(v.Args[0]), c.resolveType(v.Args[1]), v.Pos)
		}
	}
	sym := c.lookupTypeSym(v)
	if sym == nil && v.Mod == "" && v.Name == "Rc" {
		// Rc<T> was renamed Shared<T> in November 2026
		if s := c.prelude.lookup("Shared"); s != nil && s.Kind == SType {
			c.warnf(v.Pos, "Rc is now called Shared; write Shared<...> (`bic fmt --fix -w .` rewrites it)")
			sym = s
		}
	}
	if sym == nil {
		if v.Mod == "" {
			if s := c.curScope().lookup(v.Name); s != nil {
				c.errf(v.Pos, "%s is not a type", v.Name)
				return tVoid
			}
		}
		name := v.Name
		if v.Mod != "" {
			name = v.Mod + "." + v.Name
		}
		c.errf(v.Pos, "unknown type %s", name)
		return tVoid
	}
	var args []Type
	for _, a := range v.Args {
		args = append(args, c.resolveType(a))
	}
	return c.typeFromSym(sym, args, v.Pos)
}

func (c *Checker) typeFromSym(sym *Symbol, args []Type, p Pos) Type {
	if sym.TypeVal != nil {
		if len(args) > 0 {
			c.errf(p, "%s takes no type arguments", sym.Name)
		}
		return sym.TypeVal
	}
	switch d := sym.TypeDecl.(type) {
	case *StructDecl:
		if len(args) != len(d.TypeParams) {
			c.errf(p, "%s expects %d type argument(s), got %d", d.Name, len(d.TypeParams), len(args))
			return tVoid
		}
		return c.instStruct(d, args)
	case *EnumDecl:
		if len(args) != len(d.TypeParams) {
			c.errf(p, "%s expects %d type argument(s), got %d", d.Name, len(d.TypeParams), len(args))
			return tVoid
		}
		return c.instEnum(d, args)
	case *TypeDecl:
		t := c.resolveTypeDecl(sym, d)
		return t
	}
	return tVoid
}

func (c *Checker) resolveTypeDecl(sym *Symbol, d *TypeDecl) Type {
	if sym.TypeVal != nil {
		return sym.TypeVal
	}
	save := c.mod
	saveEnv, saveScope := c.env, c.scope
	c.mod, c.env, c.scope = d.Mod, nil, nil
	defer func() { c.mod, c.env, c.scope = save, saveEnv, saveScope }()
	base := c.resolveType(d.Type)
	switch {
	case d.Distinct:
		t := &DistinctT{Name: d.Name, Base: base, Mod: d.Mod, Decl: d}
		sym.TypeVal = t
	case d.Lo != nil:
		if !isNumeric(base) {
			c.errf(d.Pos, "ranged types need a numeric base type")
			sym.TypeVal = base
			return base
		}
		r := &RangedT{Name: d.Name, Base: base, Mod: d.Mod, Decl: d}
		lo, ok1 := c.constEval(d.Lo)
		hi, ok2 := c.constEval(d.Hi)
		if !ok1 || !ok2 {
			c.errf(d.Pos, "range bounds must be constants")
		} else if isFloat(base) {
			r.IsF = true
			r.FLo, r.FHi = lo.asFloat(), hi.asFloat()
		} else {
			r.Lo, r.Hi = lo.I, hi.I
			if !d.Inclusive {
				r.Hi--
			}
			if r.Lo > r.Hi {
				c.errf(d.Pos, "empty range %d..=%d", r.Lo, r.Hi)
			}
		}
		sym.TypeVal = r
	default:
		sym.TypeVal = base // plain alias
	}
	return sym.TypeVal
}

func (c *Checker) instStruct(d *StructDecl, args []Type) *StructT {
	m := tt.structs[d]
	if m == nil {
		m = map[string]*StructT{}
		tt.structs[d] = m
	}
	k := typesKey(args)
	if s, ok := m[k]; ok {
		return s
	}
	name := d.Name
	if len(args) > 0 {
		var as []string
		for _, a := range args {
			as = append(as, a.String())
		}
		name += "<" + strings.Join(as, ", ") + ">"
	}
	s := &StructT{Decl: d, Args: args, Name: name, Packed: d.Packed, Endian: d.Endian, Mod: d.Mod, Size: -1}
	m[k] = s
	concrete := true
	for _, a := range args {
		if hasTypeParams(a) {
			concrete = false
		}
	}
	if concrete {
		c.structList = append(c.structList, s)
	}
	return s
}

func (c *Checker) instEnum(d *EnumDecl, args []Type) *EnumT {
	m := tt.enums[d]
	if m == nil {
		m = map[string]*EnumT{}
		tt.enums[d] = m
	}
	k := typesKey(args)
	if e, ok := m[k]; ok {
		return e
	}
	name := d.Name
	if len(args) > 0 {
		var as []string
		for _, a := range args {
			as = append(as, a.String())
		}
		name += "<" + strings.Join(as, ", ") + ">"
	}
	e := &EnumT{Decl: d, Args: args, Name: name, Mod: d.Mod, IsResult: d == c.resultDecl}
	m[k] = e
	concrete := true
	for _, a := range args {
		if hasTypeParams(a) {
			concrete = false
		}
	}
	if concrete {
		c.enumList = append(c.enumList, e)
	}
	return e
}

func (c *Checker) withDeclEnv(mod *Module, tps []TypeParam, args []Type, f func()) {
	saveMod, saveEnv, saveScope, saveSelf := c.mod, c.env, c.scope, c.selfType
	c.mod = mod
	c.scope = nil
	c.env = map[string]Type{}
	for i, tp := range tps {
		if i < len(args) {
			c.env[tp.Name] = args[i]
		}
	}
	f()
	c.mod, c.env, c.scope, c.selfType = saveMod, saveEnv, saveScope, saveSelf
}

// byValueStruct is the struct stored inline in a field of type t: t
// itself, or the element of a nullable, fixed array or tuple.
func byValueStruct(t Type) *StructT {
	switch v := t.(type) {
	case *StructT:
		return v
	case *NullableT:
		return byValueStruct(v.Elem)
	case *ArrayT:
		return byValueStruct(v.Elem)
	case *TupleT:
		for _, e := range v.Elems {
			if st := byValueStruct(e); st != nil && st.resolving && !st.resolved {
				return st
			}
		}
	}
	return nil
}

func (c *Checker) resolveStruct(s *StructT) {
	if s.resolved || s.resolving {
		if s.resolving && !s.resolved {
			// recursive by-value reference
		}
		return
	}
	s.resolving = true
	d := s.Decl
	c.withDeclEnv(d.Mod, d.TypeParams, s.Args, func() {
		c.selfType = s
		if d.Base != nil {
			c.resolveBase(s)
		}
		own := c.declaresVirtual(s)
		if own && s.Base != nil && !s.Base.Poly {
			c.errf(d.Pos, "%s extends %s, which has no virtual methods, so %s can't add any: a family's virtual methods start in its first struct (declare one in %s)", d.Name, s.Base, d.Name, s.Base.Root())
			own = false
		}
		s.Poly = (s.Base != nil && s.Base.Poly) || own
		if s.Poly && s.Packed {
			c.errf(d.Pos, "a packed struct cannot have virtual methods")
		}
		pad := 0
		for _, fd := range d.Fields {
			if fd.Name == "" {
				pad += fd.Pad
				continue
			}
			ft := c.resolveType(fd.Type)
			if isVoid(ft) {
				continue
			}
			if st := byValueStruct(ft); st != nil && st.resolving && !st.resolved {
				// T? and [N]T hold the T inline, so they don't break the cycle
				c.errf(fd.Pos, "struct %s contains itself by value; use Shared<%s> (or Shared<%s>? for an optional link)", d.Name, st.Name, st.Name)
				continue
			}
			if s.Base != nil {
				if bf := s.Base.Field(fd.Name); bf != nil {
					c.errf(fd.Pos, "field %s is already in %s, which %s extends (declared at %s)", fd.Name, s.Base, d.Name, bf.Pos)
					continue
				}
			}
			f := &Field{Name: fd.Name, Type: ft, Priv: fd.Priv, Default: fd.Default, Align: fd.Align, PadPre: pad, Index: len(s.Fields), Pos: fd.Pos, Attrs: fd.Attrs, Owner: s}
			pad = 0
			s.Fields = append(s.Fields, f)
			c.lintName(fd.Pos, fd.Name, "field")
		}
		s.TailPad = pad
	})
	s.resolved = true
	s.resolving = false
	// layout
	if !layoutStruct(s, func(t Type) (int64, int64, bool) { return c.sizeAlign(t) }) {
		s.Size = -1
	}
	if s.Base != nil && s.Poly && s.Size >= 0 && s.AlignV > s.Root().AlignV {
		c.errf(d.Pos, "%s is aligned to %d bytes, more than %s (%d): a struct with virtual methods can't raise its family's alignment", s, s.AlignV, s.Root(), s.Root().AlignV)
	}
	if len(d.TypeParams) == 0 && (s.Poly || s.Base != nil) {
		c.resolveVirtuals(s)
	}
}

// layoutStruct places the struct's own fields after its header (the
// vtable pointer, or the whole base) and sets Size and AlignV. Inherited
// fields keep the base's offsets. It is false when a field's size is
// unknown (C opaque types); size gives a type's size and alignment.
func layoutStruct(s *StructT, size func(Type) (int64, int64, bool)) bool {
	var off, maxA int64 = 0, 1
	first := 0
	if s.Base != nil {
		if s.Base.Size < 0 {
			return false
		}
		off, maxA = s.Base.Size, s.Base.AlignV
		first = len(s.Base.Fields)
	} else if s.Poly {
		off, maxA = 8, 8
	}
	for _, f := range s.Fields[first:] {
		sz, al, ok := size(f.Type)
		if !ok {
			return false
		}
		off += int64(f.PadPre)
		if s.Packed {
			al = 1
		}
		if f.Align > 0 {
			al = int64(f.Align)
		}
		off = alignUp(off, al)
		f.Offset = off
		off += sz
		if al > maxA {
			maxA = al
		}
	}
	off += int64(s.TailPad)
	s.Size = alignUp(off, maxA)
	s.AlignV = maxA
	return true
}

// resolveBase resolves the struct s extends and takes its fields.
func (c *Checker) resolveBase(s *StructT) {
	d := s.Decl
	bt := c.resolveType(d.Base)
	b, ok := bt.(*StructT)
	switch {
	case !ok:
		if bt != Type(tVoid) {
			c.errf(d.Pos, "%s can only extend a struct, not %s", d.Name, bt)
		}
		return
	case b.Decl == nil || b.Decl.Mod == nil:
		c.errf(d.Pos, "%s cannot extend %s", d.Name, b)
		return
	case len(d.TypeParams) > 0 || len(b.Args) > 0:
		c.errf(d.Pos, "generic structs cannot extend or be extended yet (%s : %s)", d.Name, b)
		return
	case d.Packed || b.Packed:
		c.errf(d.Pos, "packed structs cannot extend or be extended (%s : %s)", d.Name, b)
		return
	}
	if b.resolving && !b.resolved {
		c.errf(d.Pos, "%s extends itself through %s", d.Name, b)
		return
	}
	c.resolveStruct(b)
	if b.Extends(s) {
		c.errf(d.Pos, "%s extends itself through %s", d.Name, b)
		return
	}
	s.Base = b
	b.Subs = append(b.Subs, s)
	s.Fields = append(s.Fields, b.Fields...)
	// inherited hooks are found through the base (see structHooks)
}

// ownMethods are the methods declared on s itself (in its body or in impl
// blocks of it), by name.
func (c *Checker) ownMethods(s *StructT) map[string][]implEntry {
	return c.methods[headOf(s)]
}

// declaresVirtual reports whether s's own methods include a virtual one.
func (c *Checker) declaresVirtual(s *StructT) bool {
	for _, es := range c.ownMethods(s) {
		for _, e := range es {
			if e.Fn.Virtual {
				return true
			}
		}
	}
	return false
}

// protocolHooks may be written on a struct and on structs extending it
// without either being virtual: each level's drop runs, and clone and
// format belong to the exact type.
var protocolHooks = map[string]bool{"drop": true, "clone": true, "format": true}

// resolveVirtuals builds s's virtual slots and the method it uses for
// each, checking that overrides match what they replace.
func (c *Checker) resolveVirtuals(s *StructT) {
	if s.virtDone {
		return
	}
	// the base and the own methods are known only once s is resolved (a
	// std struct may first be met here, by a call through its base)
	c.resolveStruct(s)
	if s.virtDone {
		return // resolveStruct did it
	}
	s.virtDone = true
	b := s.Base
	if b != nil {
		c.resolveVirtuals(b)
		s.Slots = append(s.Slots, b.Slots...)
		s.Impls = append(s.Impls, b.Impls...)
	}
	own := c.ownMethods(s)
	var names []string
	for n := range own {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, name := range names {
		es := own[name]
		var withSelf []*FnDecl
		for _, e := range es {
			if e.Fn.HasSelf {
				withSelf = append(withSelf, e.Fn)
			} else if e.Fn.Virtual {
				c.errf(e.Fn.Pos, "virtual fn %s needs a receiver: view self or ref self", name)
			}
		}
		if len(withSelf) == 0 {
			continue
		}
		fd := withSelf[0]
		slot := s.Slot(name)
		isVirt := slot != nil || fd.Virtual
		if isVirt && len(withSelf) > 1 {
			c.errf(withSelf[1].Pos, "virtual fn %s cannot be overloaded", name)
		}
		if slot == nil && !fd.Virtual {
			if b != nil && !protocolHooks[name] {
				if bf := c.inheritedMethod(b, name); bf != nil {
					c.errf(fd.Pos, "%s.%s replaces %s.%s, which is not virtual; write `virtual fn %s` in %s to let structs that extend it replace it", s, name, bf.owner, name, name, bf.owner)
				}
			}
			continue
		}
		if len(fd.TypeParams) > 0 {
			c.errf(fd.Pos, "virtual fn %s cannot have type parameters", name)
			continue
		}
		if fd.SelfMode == PCopy {
			c.errf(fd.Pos, "virtual fn %s takes view self or ref self, not a copy", name)
			continue
		}
		if fd.Async {
			c.errf(fd.Pos, "virtual fn %s cannot be async", name)
			continue
		}
		if slot == nil {
			slot = &VSlot{Name: name, Index: len(s.Slots), Decl: fd, Owner: s}
			s.Slots = append(s.Slots, slot)
			s.Impls = append(s.Impls, &VImpl{Fn: fd, Owner: s})
			continue
		}
		// an override: it must take and return what the slot does
		if fd.Body == nil {
			c.errf(fd.Pos, "%s.%s overrides %s.%s, so it needs a body", s, name, slot.Owner, name)
		}
		if msg := c.overrideMismatch(slot, fd, s); msg != "" {
			c.errf(fd.Pos, "%s.%s does not match %s.%s: %s", s, name, slot.Owner, name, msg)
			continue
		}
		s.Impls[slot.Index] = &VImpl{Fn: fd, Owner: s}
	}
	s.Abstract = false
	for _, im := range s.Impls {
		if im.Fn.Body == nil {
			s.Abstract = true
		}
	}
}

// overrideMismatch describes how fd, declared on s, differs from the
// virtual method it replaces ("" when it matches).
func (c *Checker) overrideMismatch(slot *VSlot, fd *FnDecl, s *StructT) string {
	sd := slot.Decl
	if fd.SelfMode != sd.SelfMode {
		return fmt.Sprintf("the receiver is %sself, not %sself", fd.SelfMode, sd.SelfMode)
	}
	if len(fd.Params) != len(sd.Params) {
		return fmt.Sprintf("it takes %d parameter(s), not %d", len(fd.Params), len(sd.Params))
	}
	bps, bret := c.fnSig(sd, map[string]Type{}, slot.Owner)
	ps, ret := c.fnSig(fd, map[string]Type{}, s)
	for i := range ps {
		if ps[i].Mode != bps[i].Mode || ps[i].Type != bps[i].Type {
			return fmt.Sprintf("parameter %s is %s%s, not %s%s", fd.Params[i].Name, ps[i].Mode, ps[i].Type, bps[i].Mode, bps[i].Type)
		}
	}
	if ret != bret {
		return fmt.Sprintf("it returns %s, not %s", ret, bret)
	}
	if fd.Unsafe != sd.Unsafe {
		return "one of them is unsafe"
	}
	return ""
}

type inherited struct {
	fd    *FnDecl
	owner *StructT
}

// inheritedMethod finds a method with self named name on b or its bases.
func (c *Checker) inheritedMethod(b *StructT, name string) *inherited {
	for x := b; x != nil; x = x.Base {
		for _, e := range c.ownMethods(x)[name] {
			if e.Fn.HasSelf {
				return &inherited{e.Fn, x}
			}
		}
	}
	return nil
}

func (c *Checker) resolveEnum(e *EnumT) {
	if e.resolved {
		return
	}
	e.resolved = true
	d := e.Decl
	c.withDeclEnv(d.Mod, d.TypeParams, e.Args, func() {
		c.selfType = e
		for i, vd := range d.Variants {
			v := &Variant{Name: vd.Name, Index: i, Enum: e}
			if vd.From != nil {
				ft := c.resolveType(vd.From)
				v.From = ft
				v.Fields = []*Field{{Name: "value", Type: ft, Index: 0}}
			}
			for j, p := range vd.Fields {
				ft := c.resolveType(p.Type)
				if isVoid(ft) {
					continue
				}
				n := p.Name
				if n == "" {
					n = fmt.Sprintf("_%d", j)
				}
				v.Fields = append(v.Fields, &Field{Name: n, Type: ft, Index: len(v.Fields)})
			}
			e.Variants = append(e.Variants, v)
		}
	})
}

func (s *StructT) Field(name string) *Field {
	for _, f := range s.Fields {
		if f.Name == name {
			return f
		}
	}
	return nil
}

// ---------------- functions & instantiation ----------------

func (c *Checker) newTParam(name string) *TypeParamT {
	c.tparamID++
	return &TypeParamT{Name: name, ID: c.tparamID}
}

// sigEnv builds a type environment for a function decl: impl bindings plus
// its own type params mapped to placeholders (or to given type args).
func (c *Checker) fnSig(fd *FnDecl, env map[string]Type, self Type) ([]FParam, Type) {
	var ps []FParam
	saveMod, saveEnv, saveScope, saveSelf := c.mod, c.env, c.scope, c.selfType
	c.mod, c.env, c.scope, c.selfType = fd.Mod, env, nil, self
	for _, p := range fd.Params {
		ps = append(ps, FParam{Mode: p.Mode, Type: c.resolveType(p.Type)})
	}
	ret := Type(tVoid)
	if fd.Ret != nil {
		ret = c.resolveType(fd.Ret)
	}
	c.mod, c.env, c.scope, c.selfType = saveMod, saveEnv, saveScope, saveSelf
	return ps, ret
}

// instFn returns the instance of fd for the complete environment env (impl
// type params and fn type params all bound).
func (c *Checker) instFn(fd *FnDecl, env map[string]Type, self Type, pos Pos) *FuncInst {
	var keyb strings.Builder
	fmt.Fprintf(&keyb, "%p|", fd)
	var names []string
	for n := range env {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, n := range names {
		fmt.Fprintf(&keyb, "%s=%s;", n, typeKey(env[n]))
	}
	if self != nil {
		keyb.WriteString("self=" + typeKey(self))
	}
	key := keyb.String()
	if fi, ok := c.insts[key]; ok {
		return fi
	}
	fi := &FuncInst{Decl: fd, Env: env, Self: self, Mod: fd.Mod, Key: key, Pos: pos}
	for _, tp := range fd.TypeParams {
		fi.TypeArgs = append(fi.TypeArgs, env[tp.Name])
	}
	fi.Generic = len(fd.TypeParams) > 0 || (fd.Impl != nil && len(fd.Impl.TypeParams) > 0)
	c.insts[key] = fi
	c.instList = append(c.instList, fi)
	fi.PTypes, fi.Ret = c.fnSig(fd, env, self)
	for _, tp := range fd.TypeParams {
		if t := env[tp.Name]; t != nil {
			c.checkBounds(tp, t, pos)
		}
	}
	if fd.Body != nil {
		if fi.Generic {
			fi.Body = cloneExpr(fd.Body)
		} else {
			fi.Body = fd.Body
		}
	}
	if fd.Test {
		c.Tests = append(c.Tests, fi)
	}
	if fd.Hot {
		c.Hot = append(c.Hot, fi)
	}
	c.enqueue(fi)
	return fi
}

func (c *Checker) checkBounds(tp TypeParam, t Type, pos Pos) {
	for _, b := range tp.Bounds {
		if !c.satisfies(t, b) {
			c.errf(pos, "%s does not satisfy %s (required by type parameter %s)", t, b, tp.Name)
		}
	}
}

func (c *Checker) satisfies(t Type, bound string) bool {
	switch bound {
	case "Int":
		return isInt(t)
	case "Float":
		return isFloat(t)
	case "Num":
		return isNumeric(t)
	case "Ord":
		return isNumeric(t) || isStr(t) || kindOf(t) == KChar
	case "Eq", "Hash":
		return c.hasEq(t)
	case "Vec":
		return isVec(t)
	case "Copy":
		return !c.needsDrop(t)
	case "Any", "Send", "Fmt", "Arith":
		return true
	}
	// a struct: T must be it or extend it (T: Component)
	if isStruct, ok := c.satisfiesStruct(t, bound); isStruct {
		return ok
	}
	// unknown bounds are accepted (documented as hints)
	return true
}

func (c *Checker) enqueue(fi *FuncInst) {
	if fi.queued {
		return
	}
	fi.queued = true
	c.queue = append(c.queue, fi)
}

// CheckAll checks the main module and drains the instantiation queue.
func (c *Checker) CheckAll() {
	c.resolveFamilies()
	// user modules: check every non-generic function, consts and asserts
	for _, m := range c.userMods() {
		c.mod = m
		for _, f := range m.Files {
			for _, cd := range f.Consts {
				c.constOf(m.Scope.Syms[cd.Name])
			}
			for _, td := range f.Types {
				if s := m.Scope.Syms[td.Name]; s != nil {
					c.resolveTypeDecl(s, td)
				}
			}
			for _, fd := range f.Fns {
				if len(fd.TypeParams) == 0 {
					c.instFn(fd, map[string]Type{}, nil, fd.Pos)
				}
			}
			for _, sd := range f.Structs {
				if len(sd.TypeParams) == 0 {
					st := c.instStruct(sd, nil)
					c.resolveStruct(st)
					c.structHooks(st)
					c.checkFieldDefaults(st)
				}
			}
			for _, ed := range f.Enums {
				if len(ed.TypeParams) == 0 {
					c.resolveEnum(c.instEnum(ed, nil))
				}
			}
			for _, id := range f.Impls {
				if len(id.TypeParams) > 0 {
					continue
				}
				c.withDeclEnv(m, nil, nil, func() {
					self := c.resolveType(id.Target)
					for _, fd := range id.Fns {
						if len(fd.TypeParams) == 0 {
							c.instFn(fd, map[string]Type{}, self, fd.Pos)
						}
					}
				})
			}
		}
		c.mod = nil
	}
	c.drain()
	for _, m := range c.userMods() {
		c.mod = m
		for _, f := range m.Files {
			for _, a := range f.Asserts {
				c.scope = nil
				c.checkComptimeAssert(a)
			}
		}
	}
	c.mod = nil
	c.drain()
	c.checkTaskSharing()
}

func (c *Checker) drain() {
	for len(c.queue) > 0 {
		fi := c.queue[0]
		c.queue = c.queue[1:]
		c.checkFnBody(fi)
	}
	// struct hooks may instantiate more
	for i := 0; i < len(c.structList); i++ {
		s := c.structList[i]
		c.resolveStruct(s)
		c.structHooks(s)
	}
	if len(c.queue) > 0 {
		c.drain()
	}
}

func (c *Checker) userMods() []*Module {
	var r []*Module
	for k, m := range c.mods {
		if strings.HasPrefix(k, "main:") {
			r = append(r, m)
		}
	}
	sort.Slice(r, func(i, j int) bool { return r[i].Name < r[j].Name })
	return r
}

// structHooks finds user-defined drop/clone/format methods.
func (c *Checker) structHooks(s *StructT) {
	if s.hooksDone {
		return
	}
	s.hooksDone = true
	for _, h := range []string{"drop", "clone", "format"} {
		fi := c.findMethod(s, h, s.Decl.Pos)
		if fi == nil {
			continue
		}
		if fi.Self != Type(s) && h != "format" {
			// drop and clone belong to each level: a base's drop runs from
			// the drop of what extends it (genDropExact)
			continue
		}
		switch h {
		case "drop":
			if fi.Decl.SelfMode != PRef || len(fi.PTypes) != 0 {
				c.errf(fi.Decl.Pos, "drop must be fn drop(ref self)")
				continue
			}
			s.DropHook = fi
		case "clone":
			if fi.Ret != Type(s) || len(fi.PTypes) != 0 {
				c.errf(fi.Decl.Pos, "clone must be fn clone(view self) : %s", s)
				continue
			}
			s.CloneHook = fi
		case "format":
			s.FormatHook = fi
		}
	}
}

func (c *Checker) checkFieldDefaults(s *StructT) {
	saveScope := c.scope
	c.scope = nil
	for _, f := range s.Fields {
		if f.Default != nil {
			x := cloneExpr(f.Default)
			c.check(x, f.Type)
			c.coerce(x, f.Type, false)
		}
	}
	c.scope = saveScope
}

// scalarType reports whether t is passed in a register (not an aggregate).
func (c *Checker) scalarType(t Type) (Type, bool) {
	switch v := t.(type) {
	case *Prim:
		return t, v.K != KStr
	case *RangedT, *DistinctT, *PtrT, *CFnT:
		return t, true
	case *EnumT:
		c.resolveEnum(v)
		return t, !v.HasPayload()
	}
	return t, false
}

func (c *Checker) newSym(name string, k SymKind, t Type) *Symbol {
	c.symID++
	return &Symbol{Name: name, Kind: k, Type: t, ID: c.symID, Ctx: c.cur}
}

func (c *Checker) checkFnBody(fi *FuncInst) {
	if fi.Checked {
		return
	}
	fi.Checked = true
	fd := fi.Decl
	saveMod, saveEnv, saveScope, saveCur, saveSelf, saveUnsafe := c.mod, c.env, c.scope, c.cur, c.selfType, c.unsafeN
	defer func() {
		c.mod, c.env, c.scope, c.cur, c.selfType, c.unsafeN = saveMod, saveEnv, saveScope, saveCur, saveSelf, saveUnsafe
	}()
	c.mod = fd.Mod
	c.env = fi.Env
	c.selfType = fi.Self
	c.unsafeN = 0
	if fd.Unsafe || fd.ExternC {
		c.unsafeN = 1
	}
	ctx := &FnCtx{Kind: "fn", Ret: fi.Ret, Async: fd.Async, Inst: fi, Unsafe: fd.Unsafe}
	fi.Ctx = ctx
	c.cur = ctx
	c.scope = newScope(fd.Mod.Scope)
	if fd.HasSelf {
		s := c.newSym("self", SVar, fi.Self)
		s.IsParam, s.Mode, s.IsSelf = true, fd.SelfMode, true
		s.Mutable = fd.SelfMode != PView
		c.scope.Syms["self"] = s
		fi.SelfSym = s
	}
	for i, p := range fd.Params {
		s := c.newSym(p.Name, SVar, fi.PTypes[i].Type)
		s.IsParam, s.Mode = true, p.Mode
		s.Mutable = p.Mode != PView
		s.Pos = p.Pos
		if _, dup := c.scope.Syms[p.Name]; dup {
			c.errf(p.Pos, "duplicate parameter %s", p.Name)
		}
		c.scope.Syms[p.Name] = s
		fi.Params = append(fi.Params, s)
		c.lintName(p.Pos, p.Name, "var")
		if p.Mode == PCopy && !fd.ExternC {
			if sz, _, ok := c.sizeAlign(s.Type); ok && sz > 64 {
				c.warnf(p.Pos, "parameter %s copies %d bytes; consider `view %s %s`", p.Name, sz, s.Type, p.Name)
			}
		}
		if p.Default != nil {
			x := cloneExpr(p.Default)
			c.check(x, s.Type)
			c.coerce(x, s.Type, false)
		}
	}
	if fd.ExportC {
		// C passes and returns bitwise copies: nothing may own memory
		for i, p := range fd.Params {
			if t := fi.PTypes[i].Type; c.needsDrop(t) {
				c.errf(p.Pos, "an export c fn parameter cannot own memory (%s is not a C type)", t)
			}
		}
		if c.needsDrop(fi.Ret) {
			c.errf(fd.Pos, "an export c fn result cannot own memory (%s is not a C type)", fi.Ret)
		}
	}
	if fd.ExternC || fd.Body == nil {
		return
	}
	if fd.Hot && !fd.Mod.IsStd {
		c.warnf(fd.Pos, "@hot: hot reload is not implemented yet; %s compiles as a normal function", fd.Name)
	}
	if fd.Name == "main" && fd.Impl == nil && fd.Mod == c.main {
		ok := isVoid(fi.Ret) || isPrim(fi.Ret, KI32, KI64)
		if e, isr := isResult(fi.Ret); isr && (isVoid(resultOk(e)) || isPrim(resultOk(e), KI32, KI64)) {
			ok = true
		}
		if !ok || len(fi.Params) > 0 {
			c.errf(fd.Pos, "main must be fn main() with return type void, int, or void ! E")
		}
	}
	c.checkBody(fi.Body, fi.Ret, fd.Pos)
}

// checkBody checks a function or lambda body against its return type.
func (c *Checker) checkBody(body Expr, ret Type, pos Pos) {
	if b, ok := body.(*Block); ok {
		c.checkBlock(b, ret, true)
		if b.Tail != nil {
			c.coerceReturn(b.Tail, ret)
		} else if !isVoid(ret) && !b.Diverges {
			if e, ok := isResult(ret); ok && isVoid(resultOk(e)) {
				// falling off the end of a void ! E function returns Ok
				return
			}
			c.errf(pos, "missing return: function returns %s but control reaches the end of its body", ret)
		}
		return
	}
	c.check(body, ret)
	c.coerceReturn(body, ret)
}

// ---------------- AST cloning ----------------

var exprIface = reflect.TypeOf((*Expr)(nil)).Elem()

func cloneExpr(e Expr) Expr {
	if e == nil {
		return nil
	}
	v := cloneValue(reflect.ValueOf(e))
	return v.Interface().(Expr)
}

func cloneValue(v reflect.Value) reflect.Value {
	switch v.Kind() {
	case reflect.Ptr:
		if v.IsNil() {
			return v
		}
		// do not clone declarations, modules or checker data
		switch v.Interface().(type) {
		case *Module, *FnDecl, *StructDecl, *EnumDecl, *ImplDecl, *TypeDecl, *ConstDecl, *Symbol, *FuncInst, *FnCtx, *Variant, *Field, *CSym:
			return v
		}
		if _, isType := v.Interface().(Type); isType {
			if _, isExpr := v.Interface().(Expr); !isExpr {
				if _, isTE := v.Interface().(TypeExpr); !isTE {
					return v
				}
			}
		}
		nv := reflect.New(v.Elem().Type())
		nv.Elem().Set(cloneValue(v.Elem()))
		return nv
	case reflect.Interface:
		if v.IsNil() {
			return v
		}
		cv := cloneValue(v.Elem())
		nv := reflect.New(v.Type()).Elem()
		nv.Set(cv)
		return nv
	case reflect.Struct:
		nv := reflect.New(v.Type()).Elem()
		for i := 0; i < v.NumField(); i++ {
			f := nv.Field(i)
			if !f.CanSet() {
				continue
			}
			f.Set(cloneValue(v.Field(i)))
		}
		return nv
	case reflect.Slice:
		if v.IsNil() {
			return v
		}
		nv := reflect.MakeSlice(v.Type(), v.Len(), v.Len())
		for i := 0; i < v.Len(); i++ {
			nv.Index(i).Set(cloneValue(v.Index(i)))
		}
		return nv
	}
	return v
}
