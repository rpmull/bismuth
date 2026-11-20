package compiler

// Analysis is the frontend's view of a program for editor tooling (the
// language server, bils): diagnostics, and an index from source positions to
// the declarations the checker resolved there.
//
// The checker records what it resolves on the AST itself (Ident.Sym,
// Member.Field, Call.Inst, ...). Generic function bodies are checked once
// per instantiation on clones that keep the original positions, so the index
// is built by walking every checked body, original or clone, and keying each
// resolved name by its position. Positions are 1-based lines and byte
// columns, as everywhere in bic.

import (
	"fmt"
	"reflect"
	"sort"
	"strings"
)

// Loc is a position in a source file: 1-based line, 1-based byte column.
type Loc struct {
	File string
	Line int
	Col  int
}

func locOf(p Pos) Loc { return Loc{p.File, p.Line, p.Col} }

// Less orders locations within one file.
func (l Loc) Less(o Loc) bool {
	if l.File != o.File {
		return l.File < o.File
	}
	if l.Line != o.Line {
		return l.Line < o.Line
	}
	return l.Col < o.Col
}

func (l Loc) String() string { return fmt.Sprintf("%s:%d:%d", l.File, l.Line, l.Col) }

// EntKind classifies a declared name.
type EntKind int

const (
	EVar       EntKind = iota // local let/var binding
	EParam                    // function or lambda parameter, self
	EField                    // struct field
	EFunc                     // free function
	EMethod                   // function in an impl block
	EType                     // struct, enum, type alias or primitive
	ETypeParam                // generic type parameter
	EConst                    // module constant
	EModule                   // Bismuth module
	EVariant                  // enum variant
	ECSym                     // C function, variable, macro or type
	EBuiltin                  // builtin property such as a swizzle or len
)

var entKindNames = [...]string{"variable", "parameter", "field", "function", "method", "type",
	"type parameter", "constant", "module", "variant", "C symbol", "builtin"}

func (k EntKind) String() string { return entKindNames[k] }

// Entity is something with a name: a declaration in source, or a builtin.
type Entity struct {
	Kind EntKind
	Name string
	// Def is the location of the name in its declaration; File is empty for
	// entities without source (primitive types, builtins, C symbols).
	Def Loc
	// Sig is the declaration as Bismuth source (one line for functions,
	// the whole body for short structs and enums).
	Sig string
	// Doc is the // comment block directly above the declaration.
	Doc string
	// Type is the entity's type as text (variables, fields, constants).
	Type string
	// Parent names the owner: struct or enum of a field or variant, impl
	// target of a method.
	Parent string
	// TypeKind is "struct", "enum", "type", "distinct" or "prim" for EType.
	TypeKind string
	Mutable  bool
	Std      bool
	Fn       *FnDecl
	key      string
}

// Occurrence is one resolved name in a user file.
type Occurrence struct {
	Loc
	Len  int // bytes
	Ent  *Entity
	Type string // type of the expression at this point, if any
	Def  bool   // the declaring occurrence
}

// Hint is an inferred type to show before a binding written without one.
type Hint struct {
	At    Loc
	Label string
}

// FnScope is the extent of one function declaration and the locals and
// parameters declared in it.
type FnScope struct {
	File       string
	Start, End Loc
	Locals     []*Entity
}

// SrcFile is one source file with its tokens (string interpolations
// included), for position lookups.
type SrcFile struct {
	Path  string
	Src   string
	Toks  []Token
	AST   *File
	User  bool
	lines []int
}

// NewSrcFile lexes src. Lexing errors are ignored here; the analysis reports
// them through its own parse.
func NewSrcFile(path, src string) *SrcFile {
	f := &SrcFile{Path: path, Src: src, User: !strings.HasPrefix(path, "std/")}
	f.lines = append(f.lines, 0)
	for i := 0; i < len(src); i++ {
		if src[i] == '\n' {
			f.lines = append(f.lines, i+1)
		}
	}
	var d Diags
	for _, t := range Lex(path, src, &d) {
		f.Toks = append(f.Toks, t)
		if t.Kind == TStr && !t.Raw {
			f.Toks = append(f.Toks, interpTokens(path, t.Parts)...)
		}
	}
	sort.SliceStable(f.Toks, func(i, j int) bool { return locOf(f.Toks[i].Pos).Less(locOf(f.Toks[j].Pos)) })
	return f
}

// interpTokens lexes the expressions inside a string's interpolations, at
// their real positions (as the parser does).
func interpTokens(path string, parts []StrPart) []Token {
	var out []Token
	for _, part := range parts {
		if !part.IsExpr {
			continue
		}
		var d Diags
		for _, t := range Lex(path, part.Expr, &d) {
			if t.Kind == TEOF {
				continue
			}
			lp := t.Pos
			t.Pos = Pos{File: path, Line: part.Pos.Line + lp.Line - 1, Col: lp.Col}
			if lp.Line == 1 {
				t.Pos.Col = part.Pos.Col + lp.Col - 1
			}
			out = append(out, t)
			if t.Kind == TStr && !t.Raw {
				// nested strings keep relative positions only approximately
				out = append(out, interpTokens(path, t.Parts)...)
			}
		}
	}
	return out
}

// Lines is the number of lines in the file.
func (f *SrcFile) Lines() int { return len(f.lines) }

// LineText returns line n (1-based) without its newline.
func (f *SrcFile) LineText(n int) string {
	if n < 1 || n > len(f.lines) {
		return ""
	}
	start := f.lines[n-1]
	end := len(f.Src)
	if n < len(f.lines) {
		end = f.lines[n] - 1
	}
	if end > start && f.Src[end-1] == '\r' {
		end--
	}
	if end < start {
		return ""
	}
	return f.Src[start:end]
}

// Offset converts a line and byte column to a byte offset (-1 if outside).
func (f *SrcFile) Offset(line, col int) int {
	if line < 1 || line > len(f.lines) || col < 1 {
		return -1
	}
	off := f.lines[line-1] + col - 1
	if off > len(f.Src) {
		return -1
	}
	return off
}

// LocAt converts a byte offset to a location.
func (f *SrcFile) LocAt(off int) Loc {
	i := sort.Search(len(f.lines), func(i int) bool { return f.lines[i] > off }) - 1
	if i < 0 {
		i = 0
	}
	return Loc{f.Path, i + 1, off - f.lines[i] + 1}
}

// tokFrom returns the index of the first token at or after l.
func (f *SrcFile) tokFrom(l Loc) int {
	return sort.Search(len(f.Toks), func(i int) bool {
		p := f.Toks[i].Pos
		return p.Line > l.Line || (p.Line == l.Line && p.Col >= l.Col)
	})
}

// TokenAt returns the index of the token that starts at l, or -1.
func (f *SrcFile) TokenAt(l Loc) int {
	i := f.tokFrom(l)
	if i < len(f.Toks) && f.Toks[i].Pos.Line == l.Line && f.Toks[i].Pos.Col == l.Col {
		return i
	}
	return -1
}

// NameAfter finds the first identifier spelled name at or after l (within a
// few tokens), which is how declarations whose position is their keyword or
// type map to the location of their name.
func (f *SrcFile) NameAfter(l Loc, name string) Loc {
	i := f.tokFrom(l)
	for k := 0; k < 48 && i+k < len(f.Toks); k++ {
		t := f.Toks[i+k]
		if (t.Kind == TIdent || t.Kind == TKeyword) && t.S == name {
			return locOf(t.Pos)
		}
	}
	return l
}

func (f *SrcFile) tokOff(i int) int {
	if i >= len(f.Toks) {
		return len(f.Src)
	}
	p := f.Toks[i].Pos
	return f.Offset(p.Line, p.Col)
}

// Analysis is the result of analyzing one file and everything it imports.
type Analysis struct {
	Path string
	// Diags holds every diagnostic, for this file and the modules it loads.
	Diags []Diag
	// Parsed reports that the file parsed without syntax errors.
	Parsed bool
	// Checked reports that type checking ran.
	Checked bool
	Files   map[string]*SrcFile
	Occs    map[Loc]*Occurrence
	Ents    map[string]*Entity
	Hints   []Hint
	Scopes  []*FnScope
	// Imports maps each loaded user module file to the import declaration in
	// this file that (transitively) brought it in.
	Imports map[string]*ImportDecl

	c       *Checker
	main    *Module
	members map[Loc]Type
	read    func(string) (string, bool)
	insts   map[*FnDecl][]*FuncInst
	std     StdSource
}

// AnalyzeOptions configures Analyze.
type AnalyzeOptions struct {
	Std    StdSource
	NoLint bool
	// Overlay returns the editor's text for a file, when it has one.
	Overlay func(path string) (string, bool)
	// Force type-checks even when the file has syntax errors. Completion uses
	// it; diagnostics then include errors that follow from the bad syntax.
	Force bool
}

// Analyze parses, checks and indexes the file at path with contents src.
// Like ResetState, it must not run concurrently with another compilation.
func Analyze(path, src string, o AnalyzeOptions) *Analysis {
	ResetState()
	a := &Analysis{Path: path, Files: map[string]*SrcFile{}, Occs: map[Loc]*Occurrence{},
		Ents: map[string]*Entity{}, Imports: map[string]*ImportDecl{}, members: map[Loc]Type{}, std: o.Std}
	read := func(p string) (string, error) {
		if o.Overlay != nil {
			if s, ok := o.Overlay(p); ok {
				return s, nil
			}
		}
		return readFile(p)
	}
	a.read = func(p string) (string, bool) {
		if p == path {
			return src, true
		}
		if strings.HasPrefix(p, "std/") {
			if sf, ok := o.Std.(interface{ File(string) (string, bool) }); ok {
				return sf.File(p)
			}
			return "", false
		}
		s, err := read(p)
		return s, err == nil
	}
	d := &Diags{}
	c := NewChecker(d, o.Std, &Config{NoLint: o.NoLint, ReadFile: read})
	a.c = c
	func() {
		defer func() {
			if r := recover(); r != nil && !d.HasErrors() {
				d.Errorf(Pos{File: path, Line: 1, Col: 1}, "internal compiler error: %v", r)
			}
		}()
		a.main = c.LoadMain(path, src)
		a.Parsed = !d.HasErrors()
		if a.Parsed || o.Force {
			a.Checked = true
			c.CheckAll()
			if !d.HasErrors() {
				c.CheckShaders() // shader subset errors show in the editor too
			}
		}
	}()
	func() {
		defer func() { recover() }()
		a.index()
	}()
	if a.Checked && !o.Force && !d.HasErrors() {
		// lowering reports a few errors of its own (copying drop-only types)
		func() {
			defer func() { recover() }()
			NewLower(c, d).LowerModule()
		}()
	}
	a.Diags = d.List
	return a
}

// File returns the indexed source file for path, loading std and imported
// files on demand.
func (a *Analysis) File(path string) *SrcFile {
	if f, ok := a.Files[path]; ok {
		return f
	}
	src, ok := a.read(path)
	if !ok {
		a.Files[path] = nil
		return nil
	}
	f := NewSrcFile(path, src)
	a.Files[path] = f
	return f
}

// OccAt returns the occurrence whose name covers l.
func (a *Analysis) OccAt(l Loc) *Occurrence {
	f := a.File(l.File)
	if f == nil {
		return nil
	}
	line := f.LineText(l.Line)
	start := l.Col - 1
	if start > len(line) {
		return nil
	}
	for start > 0 && isIdentByte(line[start-1]) {
		start--
	}
	if o := a.Occs[Loc{l.File, l.Line, start + 1}]; o != nil && l.Col-1 <= start+o.Len {
		return o
	}
	return nil
}

// References returns every occurrence of e in the indexed user files.
func (a *Analysis) References(e *Entity) []*Occurrence {
	var out []*Occurrence
	for _, o := range a.Occs {
		if o.Ent == e {
			out = append(out, o)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Loc.Less(out[j].Loc) })
	return out
}

// OccsIn returns the occurrences in one file, in order.
func (a *Analysis) OccsIn(path string) []*Occurrence {
	var out []*Occurrence
	for _, o := range a.Occs {
		if o.File == path {
			out = append(out, o)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Loc.Less(out[j].Loc) })
	return out
}

func isIdentByte(c byte) bool {
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c >= 0x80
}

// ---------------- index building ----------------

type tparamDef struct {
	name string
	def  Loc
}

type walker struct {
	a       *Analysis
	mod     *Module
	file    *SrcFile
	tparams []tparamDef
	scope   *FnScope
	seen    map[uintptr]bool
}

func (a *Analysis) index() {
	c := a.c
	a.insts = map[*FnDecl][]*FuncInst{}
	for _, fi := range c.instList {
		a.insts[fi.Decl] = append(a.insts[fi.Decl], fi)
	}
	mods := c.userMods()
	for _, m := range mods {
		for _, f := range m.Files {
			if sf := a.File(f.Path); sf != nil {
				sf.AST = f
			}
		}
	}
	// which import of the main file brought each user module in
	if a.main != nil {
		for _, f := range a.main.Files {
			for _, imp := range f.Imports {
				if imp.C {
					continue
				}
				if s := a.main.Scope.Syms[imp.Alias]; s != nil && s.Kind == SModule && s.Mod != nil && !s.Mod.IsStd {
					a.markImport(s.Mod, imp, map[*Module]bool{})
				}
			}
		}
	}
	for _, m := range mods {
		for _, f := range m.Files {
			sf := a.File(f.Path)
			if sf == nil {
				continue
			}
			w := &walker{a: a, mod: m, file: sf, seen: map[uintptr]bool{}}
			w.fileDecls(f)
		}
	}
}

func (a *Analysis) markImport(m *Module, imp *ImportDecl, seen map[*Module]bool) {
	if seen[m] {
		return
	}
	seen[m] = true
	for _, f := range m.Files {
		if _, ok := a.Imports[f.Path]; !ok {
			a.Imports[f.Path] = imp
		}
		for _, sub := range f.Imports {
			if s := m.Scope.Syms[sub.Alias]; s != nil && s.Kind == SModule && s.Mod != nil && !s.Mod.IsStd {
				a.markImport(s.Mod, imp, seen)
			}
		}
	}
}

func (w *walker) fileDecls(f *File) {
	a := w.a
	for _, imp := range f.Imports {
		if imp.C {
			if s := w.mod.Scope.Syms[imp.Alias]; s != nil {
				l := a.nameLoc(imp.Pos, imp.Alias)
				w.occ(l, imp.Alias, a.symEnt(s), nil, true)
			}
			continue
		}
		s := w.mod.Scope.Syms[imp.Alias]
		if s == nil || s.Mod == nil {
			continue
		}
		e := a.modEnt(s.Mod)
		first := strings.Split(imp.Path, ".")[0]
		w.occ(a.nameLoc(imp.Pos, first), first, e, nil, false)
		if imp.Alias != imp.Path && imp.Alias != first {
			w.occ(a.nameLoc(imp.Pos, imp.Alias), imp.Alias, e, nil, false)
		}
	}
	for _, sd := range f.Structs {
		e := a.declEnt(sd)
		w.occ(e.Def, sd.Name, e, nil, true)
		w.tparams = w.tparamDefs(sd.Pos, sd.TypeParams)
		for i := range sd.Fields {
			fd := &sd.Fields[i]
			if fd.Name == "" {
				continue
			}
			fe := a.fieldDeclEnt(sd, fd)
			w.occ(fe.Def, fd.Name, fe, nil, true)
			w.walkAny(fd.Type)
			w.walkAny(fd.Default)
		}
		w.tparams = nil
	}
	for _, ed := range f.Enums {
		e := a.declEnt(ed)
		w.occ(e.Def, ed.Name, e, nil, true)
		w.tparams = w.tparamDefs(ed.Pos, ed.TypeParams)
		for i := range ed.Variants {
			vd := &ed.Variants[i]
			ve := a.variantDeclEnt(ed, vd)
			w.occ(ve.Def, vd.Name, ve, nil, true)
			for _, p := range vd.Fields {
				w.walkAny(p.Type)
			}
			w.walkAny(vd.From)
		}
		w.tparams = nil
	}
	for _, td := range f.Types {
		e := a.declEnt(td)
		w.occ(e.Def, td.Name, e, nil, true)
		w.walkAny(td.Type)
		w.walkAny(td.Lo)
		w.walkAny(td.Hi)
	}
	for _, cd := range f.Consts {
		e := a.constEnt(cd)
		w.occ(e.Def, cd.Name, e, nil, true)
		w.walkAny(cd.Type)
		w.walkAny(cd.X)
	}
	for _, fd := range f.Fns {
		w.fn(fd, nil)
	}
	for _, id := range f.Impls {
		w.tparams = w.tparamDefs(id.Pos, id.TypeParams)
		w.walkAny(id.Target)
		base := w.tparams
		for _, fd := range id.Fns {
			w.fn(fd, base)
		}
		w.tparams = nil
	}
	for _, as := range f.Asserts {
		w.walkAny(as)
	}
}

func (w *walker) tparamDefs(at Pos, tps []TypeParam) []tparamDef {
	var out []tparamDef
	for _, tp := range tps {
		out = append(out, tparamDef{tp.Name, w.file.NameAfter(locOf(at), tp.Name)})
	}
	return out
}

func (w *walker) fn(fd *FnDecl, implTparams []tparamDef) {
	a := w.a
	e := a.fnEnt(fd)
	w.occ(e.Def, fd.Name, e, nil, true)
	w.tparams = append(append([]tparamDef(nil), implTparams...), w.tparamDefs(fd.Pos, fd.TypeParams)...)
	start, end := a.declRange(w.file, fd.Pos)
	sc := &FnScope{File: w.file.Path, Start: start, End: end}
	a.Scopes = append(a.Scopes, sc)
	w.scope = sc
	insts := a.insts[fd]
	for i, p := range fd.Params {
		pe := a.paramEnt(fd, i)
		if len(insts) > 0 && i < len(insts[0].PTypes) && insts[0].PTypes[i].Type != nil {
			if pe.Type == "" {
				pe.Type = insts[0].PTypes[i].Type.String()
			}
		}
		w.occ(pe.Def, p.Name, pe, nil, true)
		sc.Locals = append(sc.Locals, pe)
		w.walkAny(p.Type)
		w.walkAny(p.Default)
	}
	w.walkAny(fd.Ret)
	if len(insts) == 0 {
		w.walkAny(fd.Body)
	}
	for _, fi := range insts {
		w.seen = map[uintptr]bool{}
		w.walkAny(fi.Body)
	}
	w.scope = nil
	w.tparams = implTparams
}

// ---- generic AST walk ----

var (
	rtExpr  = reflect.TypeOf((*Expr)(nil)).Elem()
	rtStmt  = reflect.TypeOf((*Stmt)(nil)).Elem()
	rtPat   = reflect.TypeOf((*Pattern)(nil)).Elem()
	rtTExpr = reflect.TypeOf((*TypeExpr)(nil)).Elem()
)

func isASTType(t reflect.Type) bool {
	return t.Implements(rtExpr) || t.Implements(rtStmt) || t.Implements(rtPat) || t.Implements(rtTExpr)
}

func (w *walker) walkAny(x any) {
	if x == nil {
		return
	}
	v := reflect.ValueOf(x)
	if v.Kind() == reflect.Ptr && v.IsNil() {
		return
	}
	w.walk(v)
}

func (w *walker) walk(v reflect.Value) {
	switch v.Kind() {
	case reflect.Interface:
		if !v.IsNil() {
			w.walk(v.Elem())
		}
	case reflect.Ptr:
		if v.IsNil() || !isASTType(v.Type()) {
			return
		}
		if w.seen[v.Pointer()] {
			return
		}
		w.seen[v.Pointer()] = true
		w.visit(v.Interface())
		w.walk(v.Elem())
	case reflect.Struct:
		t := v.Type()
		for i := 0; i < v.NumField(); i++ {
			if t.Field(i).IsExported() {
				w.walk(v.Field(i))
			}
		}
	case reflect.Slice, reflect.Array:
		for i := 0; i < v.Len(); i++ {
			w.walk(v.Index(i))
		}
	}
}

func typeText(t Type) string {
	if t == nil {
		return ""
	}
	switch t.(type) {
	case *TypeValT, *ModuleT, *CModT, *IntrinsicModT:
		return ""
	}
	return t.String()
}

func (w *walker) visit(n any) {
	a := w.a
	switch v := n.(type) {
	case *Ident:
		var e *Entity
		switch {
		case v.Sym != nil:
			e = a.symEnt(v.Sym)
		case v.Inst != nil:
			e = a.fnEnt(v.Inst.Decl)
		default:
			e = w.lookupGlobal(v.Name)
		}
		if e != nil {
			w.occ(locOf(v.Pos), v.Name, e, v.T, false)
		}
	case *SelfExpr:
		if v.Sym != nil {
			w.occ(locOf(v.Pos), "self", a.symEnt(v.Sym), v.T, false)
		}
	case *Member:
		if v.X != nil {
			if xt := v.X.Ty(); xt != nil {
				if _, ok := a.members[locOf(v.Pos)]; !ok {
					a.members[locOf(v.Pos)] = xt
				}
			}
		}
		if e := a.memberEnt(v); e != nil {
			w.occ(w.afterDot(v.Pos), v.Name, e, v.T, false)
		}
	case *Call:
		switch fn := v.Fn.(type) {
		case *Member:
			if v.Kind == CVariant && v.Variant != nil {
				w.occ(w.afterDot(fn.Pos), fn.Name, a.variantEnt(v.Variant), nil, false)
			} else if v.Inst != nil {
				w.occ(w.afterDot(fn.Pos), fn.Name, a.fnEnt(v.Inst.Decl), nil, false)
			}
		case *Ident:
			if fn.Sym == nil && v.Inst != nil {
				w.occ(locOf(fn.Pos), fn.Name, a.fnEnt(v.Inst.Decl), nil, false)
			} else if fn.Sym == nil {
				if e := w.lookupGlobal(fn.Name); e != nil {
					w.occ(locOf(fn.Pos), fn.Name, e, nil, false)
				}
			}
		}
	case *StructLit:
		st, _ := v.ST.(*StructT)
		for _, fi := range v.Fields {
			if st == nil {
				break
			}
			if f := st.Field(fi.Name); f != nil {
				w.occ(locOf(fi.Pos), fi.Name, a.fieldEnt(st, f), f.Type, false)
			}
		}
	case *LetStmt:
		if v.Sym != nil {
			e := w.local(v.Sym, v.Pos)
			if v.Type == nil && e != nil && v.Sym.Type != nil && e.Def.File != "" {
				if tt := typeText(v.Sym.Type); tt != "" && tt != "void" {
					a.addHint(e.Def, tt+" ")
				}
			}
		}
		for _, s := range v.Syms {
			if e := w.local(s, v.Pos); e != nil && s.Type != nil && e.Def.File != "" {
				if tt := typeText(s.Type); tt != "" && tt != "void" {
					a.addHint(e.Def, tt+" ")
				}
			}
		}
	case *ForStmt:
		if v.IndexSym != nil {
			w.local(v.IndexSym, v.Pos)
		}
		for _, it := range v.Iters {
			if it.Sym != nil {
				w.local(it.Sym, v.Pos)
			}
		}
		for _, r := range v.Reduce {
			if r.Sym != nil {
				w.local(r.Sym, v.Pos)
			}
		}
	case *Lambda:
		for _, p := range v.Params {
			if p.Sym != nil {
				w.local(p.Sym, p.Pos)
			}
		}
	case *PVariant:
		if v.Variant != nil {
			w.occ(a.nameLoc(v.Pos, v.Name), v.Name, a.variantEnt(v.Variant), nil, false)
		}
		for _, s := range v.Syms {
			if s != nil {
				w.local(s, v.Pos)
			}
		}
		if v.BindAll != nil {
			w.local(v.BindAll, v.Pos)
		}
	case *EnumShort:
		if v.Variant != nil {
			w.occ(a.nameLoc(v.Pos, v.Name), v.Name, a.variantEnt(v.Variant), nil, false)
		}
	case *TyName:
		w.tyName(v)
	}
}

// local records the declaring occurrence of a local symbol. at is the
// position of the declaring construct, for symbols the checker made without
// one (lambda parameters, loop indices).
func (w *walker) local(s *Symbol, at Pos) *Entity {
	if s.Name == "_" {
		return nil
	}
	if s.Pos.File == "" && at.File != "" {
		s.Pos = at
	}
	e := w.a.symEnt(s)
	if e == nil || e.Def.File == "" {
		return e
	}
	w.occ(e.Def, s.Name, e, s.Type, true)
	if w.scope != nil {
		for _, x := range w.scope.Locals {
			if x == e {
				return e
			}
		}
		w.scope.Locals = append(w.scope.Locals, e)
	}
	return e
}

func (w *walker) lookupGlobal(name string) *Entity {
	if w.mod == nil || w.mod.Scope == nil {
		return nil
	}
	s := w.mod.Scope.lookup(name)
	if s == nil || s.Kind == SVar {
		return nil
	}
	return w.a.symEnt(s)
}

func (w *walker) tyName(t *TyName) {
	a := w.a
	if t.Name == "_error" || t.Name == "Self" || w.mod == nil {
		return
	}
	if t.Mod != "" {
		ms := w.mod.Scope.lookup(t.Mod)
		if ms == nil {
			return
		}
		w.occ(locOf(t.Pos), t.Mod, a.symEnt(ms), nil, false)
		nl := a.nameLoc(Pos{t.Pos.File, t.Pos.Line, t.Pos.Col + len(t.Mod)}, t.Name)
		switch ms.Kind {
		case SModule:
			if s := ms.Mod.Scope.Syms[t.Name]; s != nil {
				w.occ(nl, t.Name, a.symEnt(s), nil, false)
			}
		case SCMod:
			w.occ(nl, t.Name, a.ent(ECSym, t.Name, Loc{}, func(e *Entity) {
				e.Sig, e.Parent, e.TypeKind = "C type "+t.Mod+"."+t.Name, t.Mod, "type"
			}), nil, false)
		}
		return
	}
	for i := len(w.tparams) - 1; i >= 0; i-- {
		tp := w.tparams[i]
		if tp.name == t.Name {
			e := a.ent(ETypeParam, tp.name, tp.def, func(e *Entity) { e.Sig = "type parameter " + tp.name })
			w.occ(tp.def, tp.name, e, nil, true)
			w.occ(locOf(t.Pos), t.Name, e, nil, false)
			return
		}
	}
	if s := w.mod.Scope.lookup(t.Name); s != nil && s.Kind == SType {
		w.occ(locOf(t.Pos), t.Name, a.symEnt(s), nil, false)
	}
}

// afterDot returns the location of the name following the '.' or '?.' token
// at p.
func (w *walker) afterDot(p Pos) Loc {
	f := w.a.File(p.File)
	if f == nil {
		return locOf(p)
	}
	i := f.TokenAt(locOf(p))
	if i < 0 || i+1 >= len(f.Toks) {
		return locOf(p)
	}
	if s := f.Toks[i].S; s != "." && s != "?." {
		return locOf(p)
	}
	return locOf(f.Toks[i+1].Pos)
}

func (w *walker) occ(l Loc, name string, e *Entity, t Type, def bool) {
	a := w.a
	if e == nil || l.File == "" {
		return
	}
	f := a.File(l.File)
	if f == nil || !f.User {
		return
	}
	// only positions that really spell the name (desugared nodes may carry
	// the position of the construct they came from)
	off := f.Offset(l.Line, l.Col)
	if off < 0 || !strings.HasPrefix(f.Src[off:], name) {
		return
	}
	if end := off + len(name); end < len(f.Src) && isIdentByte(f.Src[end]) {
		return
	}
	if off > 0 && isIdentByte(f.Src[off-1]) {
		return
	}
	if old := a.Occs[l]; old != nil {
		if old.Type == "" {
			old.Type = typeText(t)
		}
		if def {
			old.Def = true
		}
		return
	}
	a.Occs[l] = &Occurrence{Loc: l, Len: len(name), Ent: e, Type: typeText(t), Def: def}
}

func (a *Analysis) addHint(at Loc, label string) {
	for _, h := range a.Hints {
		if h.At == at {
			return
		}
	}
	a.Hints = append(a.Hints, Hint{At: at, Label: label})
}

// ---------------- entities ----------------

func (a *Analysis) ent(k EntKind, name string, def Loc, fill func(*Entity)) *Entity {
	key := fmt.Sprintf("%d|%s", k, name)
	if def.File != "" {
		key = def.String()
	}
	if e, ok := a.Ents[key]; ok {
		return e
	}
	e := &Entity{Kind: k, Name: name, Def: def, key: key, Std: strings.HasPrefix(def.File, "std/")}
	a.Ents[key] = e
	if fill != nil {
		fill(e)
	}
	return e
}

func (a *Analysis) nameLoc(p Pos, name string) Loc {
	if f := a.File(p.File); f != nil {
		return f.NameAfter(locOf(p), name)
	}
	return locOf(p)
}

func (a *Analysis) symEnt(s *Symbol) *Entity {
	for s.NarrowOf != nil {
		s = s.NarrowOf
	}
	switch s.Kind {
	case SVar:
		if s.IsSelf {
			return a.ent(EParam, "self:"+typeText(s.Type), Loc{}, func(e *Entity) {
				e.Name = "self"
				e.Type = typeText(s.Type)
				e.Sig = strings.TrimSpace(s.Mode.String()+"self") + " : " + e.Type
				e.Mutable = s.Mode == PRef
			})
		}
		def := Loc{}
		if s.Pos.File != "" {
			def = a.nameLoc(s.Pos, s.Name)
		}
		k := EVar
		if s.IsParam {
			k = EParam
		}
		if def.File == "" {
			return a.ent(k, fmt.Sprintf("%s#%d", s.Name, s.ID), def, func(e *Entity) {
				e.Name = s.Name
				fillVar(e, s)
			})
		}
		return a.ent(k, s.Name, def, func(e *Entity) { fillVar(e, s) })
	case SConst:
		if s.ConstDecl != nil {
			return a.constEnt(s.ConstDecl)
		}
		return a.ent(EConst, s.Name, Loc{}, func(e *Entity) { e.Type = typeText(s.Type); e.Sig = "const " + s.Name })
	case SFunc:
		if s.Fn != nil {
			return a.fnEnt(s.Fn)
		}
	case SType:
		if s.TypeDecl != nil {
			return a.declEnt(s.TypeDecl)
		}
		return a.ent(EType, s.Name, Loc{}, func(e *Entity) {
			e.TypeKind = "prim"
			e.Sig = "type " + s.Name
			if s.TypeVal != nil && s.TypeVal.String() != s.Name {
				e.Sig += " = " + s.TypeVal.String()
			}
		})
	case SModule:
		if s.Mod != nil {
			return a.modEnt(s.Mod)
		}
	case SCMod:
		def := Loc{}
		if s.Pos.File != "" {
			def = a.nameLoc(s.Pos, s.Name)
		}
		return a.ent(EModule, s.Name, def, func(e *Entity) {
			e.TypeKind = "c"
			if s.CMod != nil {
				e.Sig = fmt.Sprintf("import c %q as %s", s.CMod.Header, s.Name)
			}
		})
	case SBuiltin:
		return a.ent(EModule, s.Name, Loc{}, func(e *Entity) { e.Sig = "builtin module " + s.Name })
	}
	return nil
}

func fillVar(e *Entity, s *Symbol) {
	e.Type = typeText(s.Type)
	e.Mutable = s.Mutable
	switch {
	case s.IsParam:
		e.Sig = s.Mode.String() + e.Type + " " + s.Name
	case s.Binding:
		e.Sig = e.Type + " " + s.Name
	case s.Mutable:
		e.Sig = "var " + e.Type + " " + s.Name
	default:
		e.Sig = "let " + e.Type + " " + s.Name
	}
}

func (a *Analysis) modEnt(m *Module) *Entity {
	def := Loc{}
	if len(m.Files) > 0 {
		def = Loc{m.Files[0].Path, 1, 1}
	}
	key := "module:" + m.Name
	if e, ok := a.Ents[key]; ok {
		return e
	}
	e := &Entity{Kind: EModule, Name: m.Name, Def: def, key: key, Std: m.IsStd, Sig: "import " + m.Name}
	if m.IsStd {
		e.Sig = "std module " + m.Name
	}
	if len(m.Files) > 0 {
		if f := a.File(m.Files[0].Path); f != nil {
			e.Doc = docAt(f, 1, true)
		}
	}
	a.Ents[key] = e
	return e
}

func (a *Analysis) fnEnt(fd *FnDecl) *Entity {
	k := EFunc
	if fd.Impl != nil {
		k = EMethod
	}
	def := a.nameLoc(fd.Pos, fd.Name)
	return a.ent(k, fd.Name, def, func(e *Entity) {
		e.Fn = fd
		f := a.File(fd.Pos.File)
		if f == nil {
			e.Sig = "fn " + fd.Name
			return
		}
		e.Sig = strings.TrimSuffix(collapse(f.textUntil(f.declStart(def), "->", ";", "{")), " unsafe")
		if fd.Impl != nil {
			e.Parent = collapse(typeExprText(f, fd.Impl.Target))
		}
		e.Doc = a.docFor(f, fd.Pos, fd.Attrs)
	})
}

func (a *Analysis) paramEnt(fd *FnDecl, i int) *Entity {
	p := fd.Params[i]
	def := a.nameLoc(p.Pos, p.Name)
	return a.ent(EParam, p.Name, def, func(e *Entity) {
		e.Mutable = p.Mode == PRef
		if f := a.File(p.Pos.File); f != nil {
			e.Sig = p.Mode.String() + collapse(typeExprText(f, p.Type)) + " " + p.Name
		}
	})
}

func (a *Analysis) constEnt(cd *ConstDecl) *Entity {
	def := a.nameLoc(cd.Pos, cd.Name)
	return a.ent(EConst, cd.Name, def, func(e *Entity) {
		if f := a.File(cd.Pos.File); f != nil {
			e.Sig = collapse(f.textUntil(f.declStart(def), ";"))
			e.Doc = a.docFor(f, cd.Pos, nil)
		}
		if cd.Mod != nil {
			if s := cd.Mod.Scope.Syms[cd.Name]; s != nil && s.Type != nil {
				e.Type = typeText(s.Type)
			}
		}
	})
}

// declEnt returns the entity of a struct, enum or type declaration.
func (a *Analysis) declEnt(d any) *Entity {
	var pos Pos
	var name, kind string
	var attrs []Attr
	switch v := d.(type) {
	case *StructDecl:
		pos, name, kind, attrs = v.Pos, v.Name, "struct", v.Attrs
	case *EnumDecl:
		pos, name, kind = v.Pos, v.Name, "enum"
	case *TypeDecl:
		pos, name, kind = v.Pos, v.Name, "type"
		if v.Distinct {
			kind = "distinct"
		}
	default:
		return nil
	}
	def := a.nameLoc(pos, name)
	return a.ent(EType, name, def, func(e *Entity) {
		e.TypeKind = kind
		f := a.File(pos.File)
		if f == nil {
			e.Sig = kind + " " + name
			return
		}
		start := f.declStart(def)
		switch kind {
		case "struct", "enum":
			full := f.textBlock(start)
			if strings.Count(full, "\n") <= 24 {
				e.Sig = dedent(full)
			} else {
				e.Sig = collapse(f.textUntil(start, "{")) + " { … }"
			}
		default:
			e.Sig = collapse(f.textUntil(start, ";"))
		}
		e.Doc = a.docFor(f, start.pos(), attrs)
	})
}

func (l Loc) pos() Pos { return Pos{l.File, l.Line, l.Col} }

func (a *Analysis) fieldDeclEnt(sd *StructDecl, fd *FieldDecl) *Entity {
	def := a.nameLoc(fd.Pos, fd.Name)
	return a.ent(EField, fd.Name, def, func(e *Entity) {
		e.Parent = sd.Name
		if f := a.File(fd.Pos.File); f != nil {
			e.Sig = collapse(typeExprText(f, fd.Type)) + " " + fd.Name
			e.Doc = a.docFor(f, fd.Pos, nil)
		}
	})
}

func (a *Analysis) fieldEnt(owner Type, f *Field) *Entity {
	if f.Pos.File == "" {
		return a.ent(EField, fmt.Sprintf("%s.%s", typeText(owner), f.Name), Loc{}, func(e *Entity) {
			e.Name = f.Name
			e.Type = typeText(f.Type)
			e.Parent = typeText(owner)
			e.Sig = e.Type + " " + f.Name
		})
	}
	def := a.nameLoc(f.Pos, f.Name)
	return a.ent(EField, f.Name, def, func(e *Entity) {
		e.Type = typeText(f.Type)
		e.Parent = strings.TrimSuffix(typeText(owner), "?")
		e.Sig = e.Type + " " + f.Name
		if sf := a.File(f.Pos.File); sf != nil {
			e.Doc = a.docFor(sf, f.Pos, nil)
		}
	})
}

func (a *Analysis) variantDeclEnt(ed *EnumDecl, vd *VariantDecl) *Entity {
	def := a.nameLoc(vd.Pos, vd.Name)
	return a.ent(EVariant, vd.Name, def, func(e *Entity) {
		e.Parent = ed.Name
		if f := a.File(vd.Pos.File); f != nil {
			e.Sig = ed.Name + "." + collapse(f.textUntil(locOf(vd.Pos), ",", "}"))
			e.Doc = a.docFor(f, vd.Pos, nil)
		}
	})
}

func (a *Analysis) variantEnt(v *Variant) *Entity {
	if v.Enum != nil && v.Enum.Decl != nil {
		for i := range v.Enum.Decl.Variants {
			if vd := &v.Enum.Decl.Variants[i]; vd.Name == v.Name {
				return a.variantDeclEnt(v.Enum.Decl, vd)
			}
		}
	}
	return a.ent(EVariant, v.Name, Loc{}, nil)
}

func (a *Analysis) memberEnt(m *Member) *Entity {
	var owner Type
	if m.X != nil {
		owner = m.X.Ty()
	}
	switch m.Kind {
	case MField, MRcField:
		if m.Field != nil {
			return a.fieldEnt(owner, m.Field)
		}
	case MCField:
		if m.Field != nil {
			return a.ent(ECSym, typeText(owner)+"."+m.Name, Loc{}, func(e *Entity) {
				e.Name, e.Type, e.Parent = m.Name, typeText(m.Field.Type), typeText(owner)
				e.Sig = e.Type + " " + m.Name
			})
		}
	case MMethod, MProp, MStatic:
		if m.Method != nil {
			return a.fnEnt(m.Method.Decl)
		}
	case MModule:
		if m.Sym != nil {
			return a.symEnt(m.Sym)
		}
	case MVariant:
		if m.Variant != nil {
			return a.variantEnt(m.Variant)
		}
	case MCMember:
		if m.CSym != nil {
			cs := m.CSym
			return a.ent(ECSym, typeText(owner)+"."+cs.Name, Loc{}, func(e *Entity) {
				e.Name, e.Parent, e.TypeKind = cs.Name, strings.TrimPrefix(typeText(owner), "C module "), cs.Kind
				e.Sig = cSig(cs)
				if cs.Type != nil {
					e.Type = typeText(cs.Type)
				}
			})
		}
	case MSwizzle, MTupleField, MBuiltin:
		return a.ent(EBuiltin, typeText(owner)+"."+m.Name, Loc{}, func(e *Entity) {
			e.Name, e.Parent = m.Name, typeText(owner)
			e.Type = typeText(m.T)
			e.Sig = e.Type + " " + m.Name
		})
	}
	return nil
}

func cSig(cs *CSym) string {
	switch cs.Kind {
	case "func":
		var ps []string
		for _, p := range cs.Params {
			ps = append(ps, typeText(p))
		}
		if cs.Variadic {
			ps = append(ps, "...")
		}
		ret := ""
		if cs.Ret != nil && !isVoid(cs.Ret) {
			ret = " : " + typeText(cs.Ret)
		}
		return fmt.Sprintf("extern c fn %s(%s)%s", cs.Name, strings.Join(ps, ", "), ret)
	}
	if cs.Type != nil {
		return fmt.Sprintf("C %s %s %s", cs.Kind, typeText(cs.Type), cs.Name)
	}
	return "C " + cs.Kind + " " + cs.Name
}

// ---------------- source text helpers ----------------

var declWords = map[string]bool{"struct": true, "enum": true, "type": true, "distinct": true, "const": true,
	"priv": true, "virtual": true, "fn": true, "async": true, "unsafe": true, "impl": true, "export": true, "extern": true}

// declStart backs up from a declaration's name over its keywords.
func (f *SrcFile) declStart(l Loc) Loc {
	i := f.TokenAt(l)
	if i < 0 {
		return l
	}
	for i > 0 {
		t := f.Toks[i-1]
		if t.Kind != TKeyword && t.Kind != TIdent {
			break
		}
		if declWords[t.S] || (t.S == "c" && i > 1 && (f.Toks[i-2].S == "export" || f.Toks[i-2].S == "extern")) {
			i--
			continue
		}
		break
	}
	return locOf(f.Toks[i].Pos)
}

// textUntil returns the source from l up to (not including) the first token
// in stops at bracket depth zero.
func (f *SrcFile) textUntil(l Loc, stops ...string) string {
	i := f.tokFrom(l)
	start := f.tokOff(i)
	depth := 0
	for ; i < len(f.Toks); i++ {
		t := f.Toks[i]
		if t.Kind == TEOF {
			break
		}
		if depth == 0 && (t.Kind == TPunct || t.Kind == TKeyword) {
			for _, s := range stops {
				if t.S == s {
					return strings.TrimSpace(f.Src[start:f.tokOff(i)])
				}
			}
		}
		if t.Kind == TPunct {
			switch t.S {
			case "(", "[", "{":
				depth++
			case ")", "]", "}":
				depth--
			}
		}
	}
	if start < 0 {
		return ""
	}
	return strings.TrimSpace(f.Src[start:f.tokOff(i)])
}

// textBlock returns the source from l through the brace block that follows.
func (f *SrcFile) textBlock(l Loc) string {
	i := f.tokFrom(l)
	start := f.tokOff(i)
	depth := 0
	for ; i < len(f.Toks); i++ {
		t := f.Toks[i]
		if t.Kind == TEOF {
			break
		}
		if t.Kind != TPunct {
			continue
		}
		switch t.S {
		case "(", "[", "{":
			depth++
		case ")", "]":
			depth--
		case "}":
			depth--
			if depth == 0 {
				return f.Src[start : f.tokOff(i)+1]
			}
		case ";":
			if depth == 0 {
				return f.Src[start:f.tokOff(i)]
			}
		}
	}
	return f.Src[start:f.tokOff(i)]
}

// declRange returns the extent of the declaration starting at p: through
// its closing brace, or its terminating ';'.
func (a *Analysis) declRange(f *SrcFile, p Pos) (Loc, Loc) {
	return f.DeclExtent(locOf(p))
}

// DeclExtent returns the start and end (exclusive) of the declaration whose
// first token is at l.
func (f *SrcFile) DeclExtent(l Loc) (Loc, Loc) {
	i := f.tokFrom(l)
	if i >= len(f.Toks) {
		return l, l
	}
	start := locOf(f.Toks[i].Pos)
	depth := 0
	for ; i < len(f.Toks); i++ {
		t := f.Toks[i]
		if t.Kind == TEOF {
			break
		}
		if t.Kind != TPunct {
			continue
		}
		switch t.S {
		case "(", "[", "{":
			depth++
		case ")", "]":
			depth--
		case "}":
			depth--
			if depth == 0 {
				next := f.Toks[min(i+1, len(f.Toks)-1)]
				if next.Kind == TPunct && next.S == ";" {
					return start, f.LocAt(f.tokOff(i+1) + 1)
				}
				if next.Kind == TKeyword && next.S == "else" {
					continue
				}
				return start, f.LocAt(f.tokOff(i) + 1)
			}
		case ";":
			if depth == 0 {
				return start, f.LocAt(f.tokOff(i) + 1)
			}
		}
	}
	return start, f.LocAt(len(f.Src))
}

func typeExprText(_ *SrcFile, te TypeExpr) string { return TypeExprString(te) }

// TypeExprString prints a type as written in Bismuth source.
func TypeExprString(te TypeExpr) string {
	switch v := te.(type) {
	case nil:
		return ""
	case *TyName:
		s := v.Name
		if v.Name == "Self" {
			s = "self"
		}
		if v.Mod != "" {
			s = v.Mod + "." + s
		}
		if len(v.Args) > 0 {
			var as []string
			for _, x := range v.Args {
				as = append(as, TypeExprString(x))
			}
			s += "<" + strings.Join(as, ", ") + ">"
		}
		return s
	case *TyNullable:
		return TypeExprString(v.Elem) + "?"
	case *TyResult:
		return TypeExprString(v.Ok) + " ! " + TypeExprString(v.Err)
	case *TyPtr:
		return "*" + TypeExprString(v.Elem)
	case *TyTuple:
		var es []string
		for _, x := range v.Elems {
			es = append(es, TypeExprString(x))
		}
		return "(" + strings.Join(es, ", ") + ")"
	case *TyArray:
		n := "_"
		switch x := v.N.(type) {
		case *IntLit:
			n = x.Text
		case *Ident:
			n = x.Name
		}
		return "[" + n + "]" + TypeExprString(v.Elem)
	case *TyFn:
		var ps []string
		for _, p := range v.Params {
			ps = append(ps, p.Mode.String()+TypeExprString(p.Type))
		}
		if v.Variadic {
			ps = append(ps, "...")
		}
		s := "fn(" + strings.Join(ps, ", ") + ")"
		if v.COM {
			s = "extern com " + s
		} else if v.C {
			s = "extern c " + s
		}
		if v.Ret != nil {
			s += " : " + TypeExprString(v.Ret)
		}
		return s
	}
	return ""
}

func (a *Analysis) docFor(f *SrcFile, p Pos, attrs []Attr) string {
	line := p.Line
	for _, at := range attrs {
		if at.Pos.File == p.File && at.Pos.Line < line {
			line = at.Pos.Line
		}
	}
	// attributes on lines of their own
	for line > 1 && strings.HasPrefix(strings.TrimSpace(f.LineText(line-1)), "@") {
		line--
	}
	return docAt(f, line, false)
}

// docAt collects the // comment lines directly above line (or, with top,
// at the top of the file).
func docAt(f *SrcFile, line int, top bool) string {
	var out []string
	if top {
		for n := 1; n <= f.Lines(); n++ {
			t := strings.TrimSpace(f.LineText(n))
			if !strings.HasPrefix(t, "//") {
				break
			}
			out = append(out, commentText(t))
		}
		return strings.TrimSpace(strings.Join(out, "\n"))
	}
	for n := line - 1; n >= 1; n-- {
		t := strings.TrimSpace(f.LineText(n))
		if !strings.HasPrefix(t, "//") {
			break
		}
		out = append([]string{commentText(t)}, out...)
	}
	return strings.TrimSpace(strings.Join(out, "\n"))
}

func commentText(t string) string {
	t = strings.TrimLeft(t, "/")
	if strings.HasPrefix(t, " ") {
		t = t[1:]
	}
	return t
}

func collapse(s string) string { return strings.Join(strings.Fields(s), " ") }

func dedent(s string) string {
	lines := strings.Split(s, "\n")
	if len(lines) < 2 {
		return s
	}
	ind := -1
	for _, l := range lines[1:] {
		if strings.TrimSpace(l) == "" {
			continue
		}
		n := len(l) - len(strings.TrimLeft(l, " \t"))
		if ind < 0 || n < ind {
			ind = n
		}
	}
	// the closing brace sets the base indentation
	last := lines[len(lines)-1]
	base := len(last) - len(strings.TrimLeft(last, " \t"))
	for i := 1; i < len(lines); i++ {
		if len(lines[i]) >= base {
			lines[i] = lines[i][base:]
		}
	}
	_ = ind
	return strings.Join(lines, "\n")
}
