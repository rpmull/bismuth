package compiler

import (
	"math"
	"strconv"
	"strings"
	"unicode/utf8"
)

type Parser struct {
	toks     []Token
	i        int
	d        *Diags
	file     string
	noStruct int
	nextID   *int
	arrows   []ArrowBody // function bodies written the old way, `-> ...`
}

func ParseFile(path, src string, d *Diags) *File {
	toks := Lex(path, src, d)
	id := 0
	p := &Parser{toks: toks, d: d, file: path, nextID: &id}
	f := p.file_()
	f.Generated = IsGenerated(src)
	f.Arrows = p.arrows
	if n := len(p.arrows); n > 0 {
		// one error per file: the fix is the same for every function
		d.Errorf(p.arrows[0].Arrow, "functions no longer use ->: write the body in braces, fn name(...) : T { ... }, "+
			"or fn name(...) : T unsafe { ... } (%d function(s) in this file; bic fmt --fix -w rewrites them)", n)
	}
	return f
}

// IsGenerated reports whether source starts with Go's marker for generated
// files: a first line "// Code generated ... DO NOT EDIT.".
func IsGenerated(src string) bool {
	line := strings.TrimPrefix(src, "\ufeff")
	if i := strings.IndexByte(line, '\n'); i >= 0 {
		line = line[:i]
	}
	line = strings.TrimSpace(line)
	return strings.HasPrefix(line, "// Code generated ") && strings.HasSuffix(line, " DO NOT EDIT.")
}

func (p *Parser) tok() Token     { return p.toks[p.i] }
func (p *Parser) peek(n int) Token {
	if p.i+n < len(p.toks) {
		return p.toks[p.i+n]
	}
	return p.toks[len(p.toks)-1]
}
func (p *Parser) pos() Pos { return p.tok().Pos }
func (p *Parser) adv() Token {
	t := p.toks[p.i]
	if p.i < len(p.toks)-1 {
		p.i++
	}
	return t
}
func (p *Parser) is(s string) bool {
	t := p.tok()
	return (t.Kind == TPunct || t.Kind == TKeyword) && t.S == s
}
func (p *Parser) isAt(n int, s string) bool {
	t := p.peek(n)
	return (t.Kind == TPunct || t.Kind == TKeyword) && t.S == s
}
func (p *Parser) isIdent(s string) bool {
	t := p.tok()
	return t.Kind == TIdent && t.S == s
}
func (p *Parser) accept(s string) bool {
	if p.is(s) {
		p.adv()
		return true
	}
	return false
}
func (p *Parser) expect(s string) Token {
	if p.is(s) {
		return p.adv()
	}
	p.errExpected("'" + s + "'")
	return p.tok()
}

func (p *Parser) errExpected(what string) {
	t := p.tok()
	p.d.Errorf(t.Pos, "expected %s, found %s", what, t.String())
	// error recovery: skip one token to avoid infinite loops
	if t.Kind != TEOF {
		p.adv()
	}
}

func (p *Parser) ident() string {
	t := p.tok()
	if t.Kind == TIdent {
		p.adv()
		return t.S
	}
	p.errExpected("identifier")
	return "_error"
}

func (p *Parser) id() int { *p.nextID++; return *p.nextID }

// ---------------- file & items ----------------

func (p *Parser) file_() *File {
	f := &File{Path: p.file}
	for p.tok().Kind != TEOF {
		start := p.i
		p.item(f)
		if p.i == start {
			p.errExpected("declaration")
		}
	}
	return f
}

func (p *Parser) attrs() []Attr {
	var as []Attr
	for p.is("@") {
		a := Attr{Pos: p.pos()}
		p.adv()
		name := p.ident()
		for p.is(".") {
			p.adv()
			name += "." + p.ident()
		}
		a.Name = name
		if p.is("(") {
			p.adv()
			for !p.is(")") && p.tok().Kind != TEOF {
				if p.tok().Kind == TIdent && p.isAt(1, ":") {
					fp := p.pos()
					n := p.ident()
					p.expect(":")
					a.Args = append(a.Args, FieldInit{Pos: fp, Name: n, X: p.expr()})
				} else {
					a.Arg = p.expr()
					a.All = append(a.All, a.Arg)
				}
				if !p.accept(",") {
					break
				}
			}
			p.expect(")")
		}
		as = append(as, a)
	}
	return as
}

func (p *Parser) item(f *File) {
	attrs := p.attrs()
	priv := false
	if p.isIdent("priv") {
		priv = true
		p.adv()
	}
	t := p.tok()
	switch {
	case p.is("import"):
		f.Imports = append(f.Imports, p.importDecl())
	case p.is("fn") || p.is("async") || p.is("unsafe") || p.isIdent("export") || p.isIdent("extern"):
		fd := p.fnDecl(attrs)
		fd.Priv = priv
		f.Fns = append(f.Fns, fd)
	case p.is("struct"):
		sd := p.structDecl(attrs)
		f.Structs = append(f.Structs, sd)
		if sd.Methods != nil {
			f.Impls = append(f.Impls, sd.Methods)
		}
	case p.is("enum"):
		f.Enums = append(f.Enums, p.enumDecl())
	case p.is("impl"):
		f.Impls = append(f.Impls, p.implDecl())
	case p.is("type") || p.isIdent("distinct"):
		f.Types = append(f.Types, p.typeDecl())
	case p.is("const"):
		f.Consts = append(f.Consts, p.constDecl())
	case p.is("comptime"):
		s := p.comptimeAssert()
		f.Asserts = append(f.Asserts, s)
	default:
		p.d.Errorf(t.Pos, "expected a declaration (fn, struct, enum, impl, type, const, import), found %s", t.String())
		p.adv()
		// skip to something that looks like an item start
		for p.tok().Kind != TEOF && !p.is("fn") && !p.is("struct") && !p.is("enum") && !p.is("impl") && !p.is("const") && !p.is("import") && !p.is("@") {
			p.adv()
		}
	}
}

func (p *Parser) importDecl() *ImportDecl {
	d := &ImportDecl{Pos: p.pos()}
	p.expect("import")
	if p.isIdent("c") && p.peek(1).Kind == TStr {
		p.adv()
		d.C = true
		d.Header = p.strLitText()
		if p.isIdent("as") {
			p.adv()
			d.Alias = p.ident()
		}
		if p.isIdent("link") {
			p.adv()
			d.Links = append(d.Links, p.strLitText())
			for p.accept(",") {
				d.Links = append(d.Links, p.strLitText())
			}
		}
		p.expect(";")
		return d
	}
	name := p.ident()
	for p.is(".") {
		p.adv()
		name += "." + p.ident()
	}
	d.Path = name
	d.Alias = name
	if i := strings.LastIndex(name, "."); i >= 0 {
		d.Alias = name[i+1:]
	}
	if p.isIdent("as") {
		p.adv()
		d.Alias = p.ident()
	}
	p.expect(";")
	return d
}

func (p *Parser) strLitText() string {
	t := p.tok()
	if t.Kind != TStr {
		p.errExpected("string literal")
		return ""
	}
	p.adv()
	var sb strings.Builder
	for _, pt := range t.Parts {
		if pt.IsExpr {
			p.d.Errorf(t.Pos, "interpolation not allowed here")
		}
		sb.WriteString(pt.Lit)
	}
	return sb.String()
}

func (p *Parser) typeParams() []TypeParam {
	var tps []TypeParam
	if !p.is("<") {
		return nil
	}
	p.adv()
	for !p.is(">") && p.tok().Kind != TEOF {
		tp := TypeParam{Name: p.ident()}
		if p.accept(":") {
			tp.Bounds = append(tp.Bounds, p.ident())
			for p.accept("+") {
				tp.Bounds = append(tp.Bounds, p.ident())
			}
		}
		tps = append(tps, tp)
		if !p.accept(",") {
			break
		}
	}
	p.expect(">")
	return tps
}

func (p *Parser) fnDecl(attrs []Attr) *FnDecl {
	fd := &FnDecl{Pos: p.pos(), Attrs: attrs}
	for {
		if p.isIdent("export") {
			p.adv()
			if p.isIdent("c") {
				p.adv()
			}
			fd.ExportC = true
		} else if p.isIdent("extern") {
			p.adv()
			if p.isIdent("c") {
				p.adv()
			}
			fd.ExternC = true
		} else if p.is("async") {
			p.adv()
			fd.Async = true
		} else if p.is("unsafe") {
			p.adv()
			fd.Unsafe = true
		} else if p.isIdent("virtual") {
			p.adv()
			fd.Virtual = true
		} else {
			break
		}
	}
	p.expect("fn")
	fd.Pos = p.pos()
	if p.is("new") {
		p.adv()
		fd.Name = "new"
	} else {
		fd.Name = p.ident()
	}
	fd.TypeParams = p.typeParams()
	p.expect("(")
	for !p.is(")") && p.tok().Kind != TEOF {
		pp := p.pos()
		if p.is("...") {
			p.adv()
			fd.Variadic = true
			break
		}
		pattrs := p.attrs()
		mode := PCopy
		if p.is("ref") {
			p.adv()
			mode = PRef
		} else if p.is("view") {
			p.adv()
			mode = PView
		}
		if p.is("self") {
			p.adv()
			if len(fd.Params) > 0 || fd.HasSelf {
				p.d.Errorf(pp, "self must be the first parameter")
			}
			fd.HasSelf = true
			fd.SelfMode = mode
		} else {
			ty := p.typ()
			name := p.ident()
			prm := Param{Pos: pp, Name: name, Type: ty, Mode: mode, Attrs: pattrs}
			if p.accept("=") {
				prm.Default = p.expr()
			}
			fd.Params = append(fd.Params, prm)
		}
		if !p.accept(",") {
			break
		}
	}
	p.expect(")")
	if p.accept(":") {
		fd.Ret = p.typ()
	}
	for _, a := range attrs {
		switch a.Name {
		case "hot":
			fd.Hot = true
			for _, ar := range a.Args {
				if ar.Name == "onReload" {
					if id, ok := ar.X.(*Ident); ok {
						fd.HotReload = id.Name
					}
				}
			}
		case "test":
			fd.Test = true
		case "cname":
			if s, ok := a.Arg.(*StrLit); ok && len(s.Parts) == 1 {
				fd.CName = s.Parts[0].Lit
			}
		case "link":
			if s, ok := a.Arg.(*StrLit); ok && len(s.Parts) == 1 {
				fd.Lib = s.Parts[0].Lit
			}
		}
	}
	if (fd.ExternC || fd.Virtual) && p.is(";") {
		// extern c fn f(...);   virtual fn f(...);  (required, no default)
		p.adv()
		return fd
	}
	switch {
	case p.is("{"):
		fd.Body = p.block()
	case p.is("unsafe") && p.isAt(1, "{"):
		// fn f() : T unsafe { ... }: safe to call, its whole body unsafe
		pos := p.pos()
		p.adv()
		fd.Body = &UnsafeExpr{EB: EB{Pos: pos}, Body: p.block()}
	case p.is("->"):
		p.arrowBody(fd)
	default:
		p.errExpected("a function body { ... }")
	}
	return fd
}

// ArrowBody is a function body written the way Bismuth used to, after
// `->`: a block, an unsafe block, or an expression ending in `;` (or in a
// brace, with the `;` left out). The parser still reads them, reports one
// error per file and records them, so `bic fmt --fix` can rewrite them.
type ArrowBody struct {
	Arrow     Pos // the "->"
	Kind      ArrowKind
	Semi      *Pos // the ';' after the body, when there is one
	End       Pos  // an expression body's last token
	Multiline bool // an expression body over more than one line
}

type ArrowKind uint8

const (
	ArrowBlock  ArrowKind = iota // -> { ... }
	ArrowUnsafe                  // -> unsafe { ... }
	ArrowExpr                    // -> expr;
)

func (p *Parser) arrowBody(fd *FnDecl) {
	a := ArrowBody{Arrow: p.pos()}
	p.adv()
	switch {
	case p.is("{"):
		a.Kind = ArrowBlock
		fd.Body = p.block()
	case p.is("unsafe") && p.isAt(1, "{"):
		a.Kind = ArrowUnsafe
		pos := p.pos()
		p.adv()
		fd.Body = &UnsafeExpr{EB: EB{Pos: pos}, Body: p.block()}
		if p.is(";") {
			s := p.pos()
			a.Semi = &s
			p.adv()
		}
	default:
		a.Kind = ArrowExpr
		start := p.pos()
		fd.Body = p.expr()
		a.End = p.toks[p.i-1].Pos
		a.Multiline = a.End.Line != start.Line
		// a brace-ended body (match x { }) may omit the ';'
		if !isBlockLike(fd.Body) || p.is(";") {
			s := p.pos()
			a.Semi = &s
			p.expect(";")
		}
	}
	p.arrows = append(p.arrows, a)
}

func (p *Parser) structDecl(attrs []Attr) *StructDecl {
	sd := &StructDecl{Pos: p.pos(), Attrs: attrs}
	p.expect("struct")
	sd.Pos = p.pos()
	sd.Name = p.ident()
	sd.TypeParams = p.typeParams()
	if p.accept(":") {
		// struct Spinner : Component { ... }
		sd.Base = p.typ()
	}
	if p.isIdent("packed") {
		p.adv()
		sd.Packed = true
		if p.accept("(") {
			e := p.ident()
			if e != "be" && e != "le" {
				p.d.Errorf(p.pos(), "packed byte order must be be or le")
			}
			sd.Endian = e
			p.expect(")")
		}
	}
	p.expect("{")
	for !p.is("}") && p.tok().Kind != TEOF {
		fp := p.pos()
		fattrs := p.attrs()
		if p.methodAhead() {
			// a method written in the struct's body: the same as one in
			// an impl block of the struct
			priv := false
			if p.isIdent("priv") {
				p.adv()
				priv = true
			}
			if sd.Methods == nil {
				sd.Methods = &ImplDecl{Pos: sd.Pos, Target: structSelfType(sd)}
				for _, tp := range sd.TypeParams {
					sd.Methods.TypeParams = append(sd.Methods.TypeParams, TypeParam{Name: tp.Name, Bounds: tp.Bounds})
				}
			}
			mfd := p.fnDecl(fattrs)
			mfd.Priv = priv
			mfd.InStruct = true
			mfd.Impl = sd.Methods
			sd.Methods.Fns = append(sd.Methods.Fns, mfd)
			continue
		}
		fd := FieldDecl{Pos: fp, Attrs: fattrs}
		isPad := false
		for _, a := range fattrs {
			switch a.Name {
			case "align":
				fd.Align = int(constIntOf(a.Arg))
			case "pad":
				fd.Pad = int(constIntOf(a.Arg))
				isPad = true
			}
		}
		if isPad && p.is(";") {
			p.adv()
			sd.Fields = append(sd.Fields, fd)
			continue
		}
		if p.isIdent("priv") {
			p.adv()
			fd.Priv = true
		}
		fd.Pos = p.pos()
		fd.Type = p.typ()
		fd.Name = p.ident()
		if p.accept("=") {
			fd.Default = p.expr()
		}
		p.expect(";")
		sd.Fields = append(sd.Fields, fd)
	}
	p.expect("}")
	return sd
}

// methodAhead reports whether a struct body continues with a method
// (`fn`, `virtual fn`, `priv fn`, `async fn`, `unsafe fn`) rather than a
// field.
func (p *Parser) methodAhead() bool {
	i := 0
	if p.isIdent("priv") {
		i = 1
	}
	for {
		t := p.peek(i)
		switch {
		case t.Kind == TKeyword && t.S == "fn":
			// fn name(...) is a method; fn(int) : int name; a field
			n := p.peek(i + 1)
			return n.Kind == TIdent || n.Kind == TKeyword && n.S == "new"
		case t.Kind == TKeyword && (t.S == "async" || t.S == "unsafe"):
			i++
		case t.Kind == TIdent && t.S == "virtual":
			i++
		default:
			return false
		}
	}
}

// structSelfType is the type a struct's own methods are written on: the
// struct, applied to its type parameters.
func structSelfType(sd *StructDecl) TypeExpr {
	tn := &TyName{Pos: sd.Pos, Name: sd.Name}
	for _, tp := range sd.TypeParams {
		tn.Args = append(tn.Args, &TyName{Pos: sd.Pos, Name: tp.Name})
	}
	return tn
}

func constIntOf(e Expr) int64 {
	if il, ok := e.(*IntLit); ok {
		return int64(il.Val)
	}
	return 0
}

func (p *Parser) enumDecl() *EnumDecl {
	ed := &EnumDecl{}
	p.expect("enum")
	ed.Pos = p.pos()
	ed.Name = p.ident()
	ed.TypeParams = p.typeParams()
	p.expect("{")
	for !p.is("}") && p.tok().Kind != TEOF {
		vd := VariantDecl{Pos: p.pos()}
		if p.isIdent("from") {
			p.adv()
			vd.From = p.typ()
			if tn, ok := vd.From.(*TyName); ok {
				vd.Name = tn.Name
			}
		} else {
			vd.Name = p.ident()
			if p.accept("(") {
				for !p.is(")") && p.tok().Kind != TEOF {
					pp := p.pos()
					ty := p.typ()
					name := ""
					if p.tok().Kind == TIdent {
						name = p.ident()
					}
					vd.Fields = append(vd.Fields, Param{Pos: pp, Name: name, Type: ty})
					if !p.accept(",") {
						break
					}
				}
				p.expect(")")
			}
		}
		ed.Variants = append(ed.Variants, vd)
		if !p.accept(",") {
			if p.is(";") {
				p.d.Errorf(p.pos(), "enum variants are separated by ',', not ';'")
				p.adv()
				continue
			}
			break
		}
	}
	p.expect("}")
	return ed
}

func (p *Parser) implDecl() *ImplDecl {
	id := &ImplDecl{Pos: p.pos()}
	p.expect("impl")
	id.TypeParams = p.typeParams()
	id.Target = p.typ()
	p.expect("{")
	for !p.is("}") && p.tok().Kind != TEOF {
		attrs := p.attrs()
		priv := false
		if p.isIdent("priv") {
			p.adv()
			priv = true
		}
		if !(p.is("fn") || p.is("async") || p.is("unsafe") || p.isIdent("extern") || p.isIdent("virtual")) {
			p.errExpected("fn in impl block")
			continue
		}
		fd := p.fnDecl(attrs)
		fd.Priv = priv
		fd.Impl = id
		id.Fns = append(id.Fns, fd)
	}
	p.expect("}")
	return id
}

func (p *Parser) typeDecl() *TypeDecl {
	td := &TypeDecl{Pos: p.pos()}
	if p.isIdent("distinct") {
		p.adv()
		td.Distinct = true
	}
	p.expect("type")
	td.Pos = p.pos()
	td.Name = p.ident()
	p.expect("=")
	td.Type = p.typ()
	if p.accept("in") {
		r := p.binary(precRange)
		if re, ok := r.(*RangeExpr); ok {
			td.Lo, td.Hi, td.Inclusive = re.Lo, re.Hi, re.Inclusive
		} else {
			p.d.Errorf(r.P(), "expected a range like 0..=100")
		}
	}
	p.expect(";")
	return td
}

func (p *Parser) constDecl() *ConstDecl {
	cd := &ConstDecl{Pos: p.pos()}
	p.expect("const")
	if !(p.tok().Kind == TIdent && p.isAt(1, "=")) {
		cd.Type = p.typ()
	}
	cd.Pos = p.pos()
	cd.Name = p.ident()
	p.expect("=")
	cd.X = p.expr()
	p.expect(";")
	return cd
}

func (p *Parser) comptimeAssert() *AssertStmt {
	s := &AssertStmt{SB: SB{p.pos()}, Comptime: true}
	p.expect("comptime")
	if !p.isIdent("assert") {
		p.errExpected("assert after comptime")
	} else {
		p.adv()
	}
	s.X = p.expr()
	if p.accept(",") {
		s.Msg = p.expr()
	}
	p.expect(";")
	return s
}

// ---------------- types ----------------

func (p *Parser) typ() TypeExpr {
	t := p.typeAtomPost()
	if p.is("!") && !p.isAt(1, "=") {
		pos := p.pos()
		p.adv()
		e := p.typeAtomPost()
		t = &TyResult{Pos: pos, Ok: t, Err: e}
	}
	return t
}

func (p *Parser) typeAtomPost() TypeExpr {
	t := p.typeAtom()
	for p.is("?") {
		t = &TyNullable{Pos: p.pos(), Elem: t}
		p.adv()
	}
	return t
}

func (p *Parser) typeAtom() TypeExpr {
	pos := p.pos()
	switch {
	case p.is("*"):
		p.adv()
		return &TyPtr{Pos: pos, Elem: p.typeAtom()}
	case p.is("("):
		p.adv()
		var elems []TypeExpr
		for !p.is(")") && p.tok().Kind != TEOF {
			elems = append(elems, p.typ())
			if !p.accept(",") {
				break
			}
		}
		p.expect(")")
		if len(elems) == 1 {
			return elems[0]
		}
		return &TyTuple{Pos: pos, Elems: elems}
	case p.is("["):
		p.adv()
		n := p.expr()
		p.expect("]")
		return &TyArray{Pos: pos, N: n, Elem: p.typeAtom()}
	case p.is("fn") || (p.isIdent("extern") && p.peek(1).Kind == TIdent && (p.peek(1).S == "c" || p.peek(1).S == "com") && p.isAt(2, "fn")):
		ft := &TyFn{Pos: pos}
		if p.isIdent("extern") {
			// extern c fn(i32, *u8) : i32, a pointer to a C function;
			// extern com fn(*T, ...) : R, to a COM (C++) method
			p.adv()
			ft.COM = p.tok().S == "com"
			p.adv()
			ft.C = true
		}
		p.adv()
		p.expect("(")
		for !p.is(")") && p.tok().Kind != TEOF {
			if p.is("...") {
				// C variadic: only last, and only in extern c fn types
				// (the checker reports the latter)
				p.adv()
				ft.Variadic = true
				break
			}
			m := PCopy
			if p.accept("ref") {
				m = PRef
			} else if p.accept("view") {
				m = PView
			}
			ft.Params = append(ft.Params, TyParam{Mode: m, Type: p.typ()})
			// optional parameter name in function types
			if p.tok().Kind == TIdent && (p.isAt(1, ",") || p.isAt(1, ")")) {
				p.adv()
			}
			if !p.accept(",") {
				break
			}
		}
		p.expect(")")
		if p.accept(":") {
			ft.Ret = p.typeAtomPostNoResult()
			if p.is("!") && !p.isAt(1, "=") {
				pp := p.pos()
				p.adv()
				ft.Ret = &TyResult{Pos: pp, Ok: ft.Ret, Err: p.typeAtomPost()}
			}
		}
		return ft
	case p.is("self"):
		p.adv()
		return &TyName{Pos: pos, Name: "Self"}
	}
	if p.tok().Kind != TIdent {
		p.errExpected("type")
		return &TyName{Pos: pos, Name: "_error"}
	}
	name := p.ident()
	tn := &TyName{Pos: pos, Name: name}
	if p.is(".") && p.peek(1).Kind == TIdent {
		p.adv()
		tn.Mod = name
		tn.Name = p.ident()
	}
	if p.is("<") {
		p.adv()
		tn.Args = p.typeArgsRest()
	}
	return tn
}

func (p *Parser) typeAtomPostNoResult() TypeExpr { return p.typeAtomPost() }

// typeArgsRest parses after '<' up to and including '>'.
func (p *Parser) typeArgsRest() []TypeExpr {
	var args []TypeExpr
	for !p.is(">") && p.tok().Kind != TEOF {
		args = append(args, p.typ())
		if !p.accept(",") {
			break
		}
	}
	p.expect(">")
	return args
}

// tryTypeArgs speculatively parses <T, U> and succeeds only when followed
// by one of the tokens in follow.
func (p *Parser) tryTypeArgs(follow ...string) ([]TypeExpr, bool) {
	if !p.is("<") {
		return nil, false
	}
	save := p.i
	saveErrs := len(p.d.List)
	saveCount := p.d.errors
	p.adv()
	var args []TypeExpr
	ok := true
	for !p.is(">") {
		if p.tok().Kind == TEOF {
			ok = false
			break
		}
		if !p.looksLikeTypeStart() {
			ok = false
			break
		}
		args = append(args, p.typ())
		if len(p.d.List) != saveErrs {
			ok = false
			break
		}
		if !p.accept(",") {
			break
		}
	}
	if ok && p.is(">") {
		p.adv()
		for _, f := range follow {
			if f == "{field:" {
				if p.is("{") && p.fieldInitAhead() {
					return args, true
				}
				continue
			}
			if p.is(f) {
				return args, true
			}
		}
	}
	p.i = save
	p.d.List = p.d.List[:saveErrs]
	p.d.errors = saveCount
	return nil, false
}

func (p *Parser) looksLikeTypeStart() bool {
	t := p.tok()
	if t.Kind == TIdent {
		return true
	}
	return p.is("*") || p.is("(") || p.is("[") || p.is("fn") || p.is("self") || p.isIdent("extern")
}

// ---------------- statements ----------------

func (p *Parser) block() *Block {
	b := &Block{EB: EB{Pos: p.pos()}}
	p.expect("{")
	for !p.is("}") && p.tok().Kind != TEOF {
		start := p.i
		s, tail := p.stmt()
		if tail != nil {
			if ie, ok := tail.(*IfExpr); ok && ie.Else == nil {
				// an if without else has no value: it is a statement
				b.Stmts = append(b.Stmts, &ExprStmt{SB: SB{tail.P()}, X: tail})
				continue
			}
			if p.is("}") {
				b.Tail = tail
				break
			}
			// block-like expression statement in the middle
			b.Stmts = append(b.Stmts, &ExprStmt{SB: SB{tail.P()}, X: tail})
			continue
		}
		if s != nil {
			b.Stmts = append(b.Stmts, s)
		}
		if p.i == start {
			p.adv()
		}
	}
	p.expect("}")
	return b
}

func isBlockLike(e Expr) bool {
	switch e.(type) {
	case *IfExpr, *MatchExpr, *Block, *UnsafeExpr:
		return true
	}
	return false
}

// stmt returns either a statement, or (for an expression without a
// trailing ';') the expression as a potential block tail.
func (p *Parser) stmt() (Stmt, Expr) {
	pos := p.pos()
	switch {
	case p.is(";"):
		p.adv()
		return nil, nil
	case p.is("let") || p.is("var"):
		return p.letStmt(), nil
	case p.is("return"):
		p.adv()
		r := &ReturnStmt{SB: SB{pos}}
		if !p.is(";") && !p.is("}") {
			r.X = p.expr()
		}
		p.expect(";")
		return r, nil
	case p.is("break"):
		p.adv()
		p.expect(";")
		return &BreakStmt{SB{pos}}, nil
	case p.is("continue"):
		p.adv()
		p.expect(";")
		return &ContinueStmt{SB{pos}}, nil
	case p.is("defer"):
		p.adv()
		var s Stmt
		if p.is("{") {
			b := p.block()
			s = &ExprStmt{SB: SB{b.Pos}, X: b}
		} else {
			s2, tail := p.stmt()
			if tail != nil {
				s2 = &ExprStmt{SB: SB{tail.P()}, X: tail}
			}
			s = s2
		}
		return &DeferStmt{SB: SB{pos}, S: s}, nil
	case p.is("while"):
		p.adv()
		p.noStruct++
		c := p.expr()
		p.noStruct--
		return &WhileStmt{SB: SB{pos}, Cond: c, Body: p.block()}, nil
	case p.is("loop"):
		p.adv()
		return &WhileStmt{SB: SB{pos}, Cond: &BoolLit{EB: EB{Pos: pos}, Val: true}, Body: p.block()}, nil
	case p.is("for"):
		return p.forStmt(false, nil), nil
	case p.isIdent("parallel") && (p.isAt(1, "for") || (p.isAt(1, "(") && p.parenThenFor())):
		p.adv()
		var opts []FieldInit
		if p.accept("(") {
			opts = p.parOpts()
			p.expect(")")
		}
		return p.forStmt(true, opts), nil
	case p.is("comptime"):
		return p.comptimeAssert(), nil
	case p.is("{"):
		b := p.block()
		return nil, b
	case p.is("if"):
		// statement-position if/match/unsafe take no postfix operators, so a
		// following line starting with '(' or '.' begins a new statement
		e := p.ifExpr()
		if p.is(";") {
			p.adv()
		}
		return nil, e
	case p.is("match"):
		e := p.matchExpr()
		if p.is(";") {
			p.adv()
			return &ExprStmt{SB: SB{pos}, X: e}, nil
		}
		return nil, e
	case p.is("unsafe") && p.isAt(1, "{"):
		p.adv()
		e := &UnsafeExpr{EB: EB{Pos: pos}, Body: p.block()}
		if p.is(";") {
			p.adv()
			return &ExprStmt{SB: SB{pos}, X: e}, nil
		}
		return nil, e
	}
	e := p.expr()
	if op := p.tok(); op.Kind == TPunct && isAssignOp(op.S) {
		p.adv()
		r := p.expr()
		p.expect(";")
		return &AssignStmt{SB: SB{pos}, Op: op.S, L: e, R: r}, nil
	}
	if p.is(";") {
		p.adv()
		return &ExprStmt{SB: SB{pos}, X: e}, nil
	}
	if isBlockLike(e) || p.is("}") {
		return nil, e
	}
	p.errExpected("';'")
	return &ExprStmt{SB: SB{pos}, X: e}, nil
}

func isAssignOp(s string) bool {
	switch s {
	case "=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=":
		return true
	}
	return false
}

func (p *Parser) parenThenFor() bool {
	depth := 0
	for k := 1; p.i+k < len(p.toks); k++ {
		t := p.peek(k)
		if t.Kind == TPunct && t.S == "(" {
			depth++
		} else if t.Kind == TPunct && t.S == ")" {
			depth--
			if depth == 0 {
				return p.isAt(k+1, "for")
			}
		} else if t.Kind == TEOF {
			return false
		}
	}
	return false
}

func (p *Parser) parOpts() []FieldInit {
	var opts []FieldInit
	for !p.is(")") && p.tok().Kind != TEOF {
		fp := p.pos()
		name := p.ident()
		p.expect(":")
		if name == "tile" {
			// 16x16 lexes as Int(16) Ident(x16)
			w := p.tok()
			if w.Kind == TInt && p.peek(1).Kind == TIdent && strings.HasPrefix(p.peek(1).S, "x") {
				p.adv()
				h := p.adv()
				opts = append(opts, FieldInit{Pos: fp, Name: "tile", X: &StrLit{EB: EB{Pos: fp}, Parts: []StrSeg{{Lit: w.S + h.S}}}})
			} else {
				p.errExpected("tile size like 16x16")
			}
		} else {
			opts = append(opts, FieldInit{Pos: fp, Name: name, X: p.expr()})
		}
		if !p.accept(",") {
			break
		}
	}
	return opts
}

func (p *Parser) forStmt(parallel bool, opts []FieldInit) *ForStmt {
	fs := &ForStmt{SB: SB{p.pos()}, Parallel: parallel, ParOpts: opts}
	p.expect("for")
	if p.accept("await") {
		fs.Await = true
	}
	for {
		name := p.ident()
		if !parallel && p.is(",") && p.peek(1).Kind == TIdent && p.isAt(2, "in") {
			// for i, x in xs
			p.adv()
			fs.Index = name
			name = p.ident()
		}
		p.expect("in")
		if p.accept("ref") {
			fs.Ref = true
		}
		p.noStruct++
		x := p.expr()
		p.noStruct--
		fs.Iters = append(fs.Iters, ForIter{Name: name, X: x})
		if p.is(",") && p.peek(1).Kind == TIdent && p.isAt(2, "in") {
			p.adv()
			continue
		}
		break
	}
	for p.isIdent("reduce") {
		p.adv()
		for {
			p.expect("(")
			op := p.tok()
			p.adv()
			p.expect(")")
			rs := ReduceSpec{Op: op.S, Name: p.ident()}
			p.expect("=")
			p.noStruct++
			rs.Init = p.expr()
			p.noStruct--
			fs.Reduce = append(fs.Reduce, rs)
			if p.is(",") && p.isAt(1, "(") {
				p.adv()
				continue
			}
			break
		}
	}
	fs.Body = p.block()
	fs.ID = p.id()
	return fs
}

func (p *Parser) letStmt() *LetStmt {
	ls := &LetStmt{SB: SB{p.pos()}}
	ls.Var = p.is("var")
	p.adv()
	if p.is("(") {
		// tuple destructuring
		p.adv()
		for !p.is(")") && p.tok().Kind != TEOF {
			ls.Names = append(ls.Names, p.ident())
			if !p.accept(",") {
				break
			}
		}
		p.expect(")")
	} else {
		// typed binding: Type name (= | ;)
		save := p.i
		saveErrs := len(p.d.List)
		saveCount := p.d.errors
		typed := false
		if p.looksLikeTypeStart() {
			t := p.typ()
			if len(p.d.List) == saveErrs && p.tok().Kind == TIdent && (p.isAt(1, "=") || p.isAt(1, ";")) {
				ls.Type = t
				typed = true
			}
		}
		if !typed {
			p.i = save
			p.d.List = p.d.List[:saveErrs]
			p.d.errors = saveCount
		}
		ls.Name = p.ident()
	}
	if p.accept("=") {
		ls.X = p.expr()
	} else if !ls.Var {
		p.d.Errorf(ls.Pos, "let binding needs a value")
	}
	p.expect(";")
	return ls
}

// ---------------- expressions ----------------

const (
	precNone     = 0
	precCoalesce = 1
	precOr       = 2
	precAnd      = 3
	precCmp      = 4
	precRange    = 5
	precBitOr    = 6
	precBitXor   = 7
	precBitAnd   = 8
	precShift    = 9
	precAdd      = 10
	precMul      = 11
)

func (p *Parser) binPrec() (string, int, int) {
	t := p.tok()
	if t.Kind != TPunct {
		return "", -1, 0
	}
	switch t.S {
	case "??":
		return "??", precCoalesce, 1
	case "||":
		return "||", precOr, 1
	case "&&":
		return "&&", precAnd, 1
	case "==", "!=", "<", "<=", ">=":
		return t.S, precCmp, 1
	case ">":
		// two adjacent '>' form a shift
		n := p.peek(1)
		if n.Kind == TPunct && n.S == ">" && !n.WS {
			return ">>", precShift, 2
		}
		return ">", precCmp, 1
	case "..", "..=":
		return t.S, precRange, 1
	case "|":
		return "|", precBitOr, 1
	case "^":
		return "^", precBitXor, 1
	case "&":
		return "&", precBitAnd, 1
	case "<<":
		return "<<", precShift, 1
	case "+", "-":
		return t.S, precAdd, 1
	case "*", "/", "%":
		return t.S, precMul, 1
	}
	return "", -1, 0
}

func (p *Parser) expr() Expr {
	if l := p.tryLambda(); l != nil {
		return l
	}
	c := p.binary(precCoalesce)
	if p.is("?") {
		pos := p.pos()
		p.adv()
		a := p.expr()
		p.expect(":")
		b := p.expr()
		return &Ternary{EB: EB{Pos: pos}, C: c, A: a, B: b}
	}
	return c
}

func (p *Parser) binary(minPrec int) Expr {
	l := p.unary()
	for {
		if (p.isIdent("is") || p.isIdent("as")) && precCmp >= minPrec && p.typeTestAhead() {
			// x is Spinner, x as Spinner: a type test binds like a comparison
			tt := &TypeTest{EB: EB{Pos: p.pos()}, X: l, As: p.isIdent("as")}
			p.adv()
			tt.Type = p.typeAtom()
			l = tt
			continue
		}
		op, prec, ntok := p.binPrec()
		if prec < minPrec || prec < 0 {
			return l
		}
		pos := p.pos()
		for k := 0; k < ntok; k++ {
			p.adv()
		}
		if op == ".." || op == "..=" {
			r := p.binary(prec + 1)
			l = &RangeExpr{EB: EB{Pos: pos}, Lo: l, Hi: r, Inclusive: op == "..="}
			continue
		}
		var r Expr
		if op == "??" {
			r = p.binary(prec) // right assoc
		} else {
			r = p.binary(prec + 1)
		}
		l = &Binary{EB: EB{Pos: pos}, Op: op, L: l, R: r}
	}
}

// typeTestAhead reports whether `is`/`as` at the cursor starts a type
// test: a type name follows it.
func (p *Parser) typeTestAhead() bool {
	n := p.peek(1)
	return n.Kind == TIdent && n.S != "is" && n.S != "as"
}

func (p *Parser) unary() Expr {
	pos := p.pos()
	switch {
	case p.is("-") || p.is("!") || p.is("~") || p.is("*") || p.is("&"):
		op := p.adv().S
		x := p.unary()
		return &Unary{EB: EB{Pos: pos}, Op: op, X: x}
	case p.is("ref"):
		p.adv()
		x := p.unary()
		// `ref f.write(x)?` marks the call, then propagates: the `?` and
		// `!` postfixes bind to (ref f.write(x)), not inside the ref
		var outer Expr
		slot := &x
		for {
			switch v := (*slot).(type) {
			case *Try:
				if outer == nil {
					outer = x
				}
				slot = &v.X
				continue
			case *Unwrap:
				if outer == nil {
					outer = x
				}
				slot = &v.X
				continue
			}
			break
		}
		if c, ok := (*slot).(*Call); ok {
			c.RefMarked = true
			if outer != nil {
				*slot = &RefExpr{EB: EB{Pos: pos}, X: c}
				return outer
			}
		}
		return &RefExpr{EB: EB{Pos: pos}, X: x}
	case p.is("await"):
		p.adv()
		x := p.postfix(p.primary(), true)
		a := &Await{EB: EB{Pos: pos}, X: x}
		return p.postfix(a, false)
	case p.is("spawn"):
		p.adv()
		x := p.postfix(p.primary(), false)
		return &Spawn{EB: EB{Pos: pos}, X: x, ID: p.id()}
	case p.is("new"):
		p.adv()
		x := p.postfix(p.primary(), false)
		if sl, ok := x.(*StructLit); ok {
			sl.New = true
			return sl
		}
		p.d.Errorf(pos, "new must be followed by a struct literal: new T { ... }")
		return x
	}
	return p.postfix(p.primary(), false)
}

// canStartExpr reports whether the current token could start an operand;
// used to tell a postfix '?' (error propagation) from a ternary '?'.
func (p *Parser) canStartExprAt(n int) bool {
	t := p.peek(n)
	switch t.Kind {
	case TIdent, TInt, TFloat, TStr, TChar:
		return true
	case TKeyword:
		switch t.S {
		case "self", "null", "true", "false", "new", "match", "if", "await", "spawn", "unsafe", "ref":
			return true
		}
	case TPunct:
		switch t.S {
		case "(", "-", "!", "~", "[":
			return true
		}
	}
	return false
}

func (p *Parser) postfix(x Expr, stopAtTry bool) Expr {
	for {
		pos := p.pos()
		switch {
		case p.is("."):
			p.adv()
			t := p.tok()
			if t.Kind == TInt {
				// tuple field .0
				p.adv()
				x = &Member{EB: EB{Pos: pos}, X: x, Name: t.S}
				continue
			}
			if t.Kind == TFloat && !strings.ContainsAny(t.S, "eE") {
				// x.0.1 lexes as x . 0.1
				p.adv()
				parts := strings.SplitN(t.S, ".", 2)
				x = &Member{EB: EB{Pos: pos}, X: x, Name: parts[0]}
				x = &Member{EB: EB{Pos: pos}, X: x, Name: parts[1]}
				continue
			}
			var name string
			if t.Kind == TKeyword {
				name = t.S
				p.adv()
			} else {
				name = p.ident()
			}
			x = &Member{EB: EB{Pos: pos}, X: x, Name: name}
		case p.is("?."):
			p.adv()
			if t := p.tok(); t.Kind == TInt {
				// tuple field of a nullable tuple: e?.0
				p.adv()
				x = &Member{EB: EB{Pos: pos}, X: x, Name: t.S, Safe: true}
				continue
			}
			name := p.ident()
			x = &Member{EB: EB{Pos: pos}, X: x, Name: name, Safe: true}
		case p.is("("):
			x = p.call(x, nil)
		case p.is("<"):
			// generic call / generic struct literal / generic static access
			switch x.(type) {
			case *Ident, *Member:
			default:
				return x
			}
			follow := []string{"(", "."}
			if p.noStruct == 0 {
				follow = append(follow, "{")
			} else {
				follow = append(follow, "{field:")
			}
			args, ok := p.tryTypeArgs(follow...)
			if !ok {
				return x
			}
			if p.is("(") {
				x = p.call(x, args)
			} else if p.is("{") {
				tn := exprToTyName(x)
				if tn == nil {
					p.d.Errorf(pos, "expected a type name before '{'")
					return x
				}
				tn.Args = args
				x = p.structLit(tn)
			} else {
				tn := exprToTyName(x)
				if tn == nil {
					p.d.Errorf(pos, "expected a type name")
					return x
				}
				tn.Args = args
				x = &TypeExprE{EB: EB{Pos: pos}, Type: tn}
			}
		case p.is("["):
			p.adv()
			ix := &Index{EB: EB{Pos: pos}, X: x}
			for !p.is("]") && p.tok().Kind != TEOF {
				ix.Idx = append(ix.Idx, p.expr())
				if !p.accept(",") {
					break
				}
			}
			p.expect("]")
			x = ix
		case p.is("?"):
			if stopAtTry {
				return x
			}
			if p.canStartExprAt(1) {
				return x // ternary
			}
			p.adv()
			x = &Try{EB: EB{Pos: pos}, X: x}
		case p.is("!") && !p.canStartExprAt(1):
			p.adv()
			x = &Unwrap{EB: EB{Pos: pos}, X: x}
		case p.is("{") && (p.noStruct == 0 && p.structLitAhead() || p.noStruct > 0 && p.fieldInitAhead()):
			tn := exprToTyName(x)
			if tn == nil {
				return x
			}
			x = p.structLit(tn)
		default:
			return x
		}
	}
}

// TypeExprE is a type used in expression position (e.g. Map<str, int>.new()).
type TypeExprE struct {
	EB
	Type TypeExpr
}

func exprToTyName(x Expr) *TyName {
	switch v := x.(type) {
	case *Ident:
		return &TyName{Pos: v.Pos, Name: v.Name}
	case *Member:
		if id, ok := v.X.(*Ident); ok {
			return &TyName{Pos: id.Pos, Mod: id.Name, Name: v.Name}
		}
	}
	return nil
}

func (p *Parser) structLitAhead() bool {
	// after '{': '}' or ident ':'
	if p.isAt(1, "}") {
		return true
	}
	return p.fieldInitAhead()
}

// fieldInitAhead reports '{' ident ':'. No block starts that way, so it is
// a struct literal even in an if/while/for/match head, where a bare '{'
// opens the body (`for i in Countdown { n: 3 } { ... }`); an empty
// `T {}` there is still the body.
func (p *Parser) fieldInitAhead() bool {
	return p.peek(1).Kind == TIdent && p.isAt(2, ":")
}

func (p *Parser) structLit(tn *TyName) *StructLit {
	sl := &StructLit{EB: EB{Pos: p.pos()}}
	if tn != nil {
		sl.Type = tn
		sl.Pos = tn.Pos
	}
	p.expect("{")
	old := p.noStruct
	p.noStruct = 0
	for !p.is("}") && p.tok().Kind != TEOF {
		fp := p.pos()
		name := p.ident()
		p.expect(":")
		sl.Fields = append(sl.Fields, FieldInit{Pos: fp, Name: name, X: p.expr()})
		if !p.accept(",") {
			break
		}
	}
	p.noStruct = old
	p.expect("}")
	return sl
}

func (p *Parser) call(fn Expr, targs []TypeExpr) Expr {
	c := &Call{EB: EB{Pos: p.pos()}, Fn: fn, TypeArgs: targs}
	if m, ok := fn.(*Member); ok {
		c.Pos = m.Pos
	}
	p.expect("(")
	old := p.noStruct
	p.noStruct = 0
	for !p.is(")") && p.tok().Kind != TEOF {
		a := Arg{}
		if p.tok().Kind == TIdent && p.isAt(1, ":") && !p.isAt(1, "::") {
			a.Name = p.ident()
			p.adv()
		}
		a.X = p.expr()
		// `ref x` passes a mutable reference; `ref x.f()` marks a mutating call
		if re, ok := a.X.(*RefExpr); ok {
			if _, isCall := re.X.(*Call); !isCall {
				a.Ref = true
				a.X = re.X
			}
		}
		c.Args = append(c.Args, a)
		if !p.accept(",") {
			break
		}
	}
	p.noStruct = old
	p.expect(")")
	return c
}

func (p *Parser) tryLambda() Expr {
	pos := p.pos()
	// x => ...
	if p.tok().Kind == TIdent && p.isAt(1, "=>") {
		name := p.ident()
		p.adv()
		return p.lambdaBody(pos, []Param{{Pos: pos, Name: name}})
	}
	if !p.is("(") {
		return nil
	}
	// find matching paren and check for =>
	depth := 0
	k := 0
	for ; p.i+k < len(p.toks); k++ {
		t := p.peek(k)
		if t.Kind == TPunct && t.S == "(" {
			depth++
		} else if t.Kind == TPunct && t.S == ")" {
			depth--
			if depth == 0 {
				break
			}
		} else if t.Kind == TEOF {
			return nil
		}
	}
	if !p.isAt(k+1, "=>") {
		return nil
	}
	p.adv() // (
	var params []Param
	for !p.is(")") && p.tok().Kind != TEOF {
		pp := Param{Pos: p.pos()}
		if p.accept("ref") {
			pp.Mode = PRef
		} else if p.accept("view") {
			pp.Mode = PView
		}
		if p.tok().Kind == TIdent && (p.isAt(1, ",") || p.isAt(1, ")")) {
			pp.Name = p.ident()
		} else {
			pp.Type = p.typ()
			pp.Name = p.ident()
		}
		params = append(params, pp)
		if !p.accept(",") {
			break
		}
	}
	p.expect(")")
	p.expect("=>")
	return p.lambdaBody(pos, params)
}

func (p *Parser) lambdaBody(pos Pos, params []Param) Expr {
	l := &Lambda{EB: EB{Pos: pos}, Params: params, ID: p.id()}
	if p.is("{") {
		old := p.noStruct
		p.noStruct = 0
		l.Body = p.block()
		p.noStruct = old
	} else {
		l.Body = p.expr()
	}
	return l
}

func (p *Parser) primary() Expr {
	t := p.tok()
	pos := t.Pos
	switch t.Kind {
	case TInt:
		p.adv()
		return parseIntLit(p.d, t)
	case TFloat:
		p.adv()
		return parseFloatLit(p.d, t)
	case TStr:
		p.adv()
		return p.strLit(t)
	case TChar:
		p.adv()
		r, _ := utf8.DecodeRuneInString(t.S)
		return &CharLit{EB: EB{Pos: pos}, Val: r}
	case TIdent:
		if (t.S == "sizeof" || t.S == "alignof") && p.isAt(1, "(") {
			p.adv()
			p.adv()
			ty := p.typ()
			p.expect(")")
			se := &SizeofExpr{EB: EB{Pos: pos}, Type: ty}
			if t.S == "alignof" {
				return &Call{EB: EB{Pos: pos}, Fn: &Ident{EB: EB{Pos: pos}, Name: "alignof"}, Kind: CBuiltin, Builtin: "alignof", TypeArgs: []TypeExpr{ty}}
			}
			return se
		}
		if t.S == "offsetof" && p.isAt(1, "(") {
			p.adv()
			p.adv()
			ty := p.typ()
			p.expect(",")
			f := p.ident()
			p.expect(")")
			return &OffsetofExpr{EB: EB{Pos: pos}, Type: ty, Field: f}
		}
		p.adv()
		return &Ident{EB: EB{Pos: pos}, Name: t.S}
	case TKeyword:
		switch t.S {
		case "true", "false":
			p.adv()
			return &BoolLit{EB: EB{Pos: pos}, Val: t.S == "true"}
		case "null":
			p.adv()
			return &NullLit{EB: EB{Pos: pos}}
		case "self":
			p.adv()
			return &SelfExpr{EB: EB{Pos: pos}}
		case "if":
			return p.ifExpr()
		case "match":
			return p.matchExpr()
		case "unsafe":
			p.adv()
			return &UnsafeExpr{EB: EB{Pos: pos}, Body: p.block()}
		case "fn":
			// fn literal: fn(T a) : R -> body
		}
	case TPunct:
		switch t.S {
		case "(":
			p.adv()
			old := p.noStruct
			p.noStruct = 0
			if p.is(")") {
				p.adv()
				p.noStruct = old
				return &TupleLit{EB: EB{Pos: pos}}
			}
			e := p.expr()
			if p.is(",") {
				tl := &TupleLit{EB: EB{Pos: pos}, Elems: []Expr{e}}
				for p.accept(",") {
					if p.is(")") {
						break
					}
					tl.Elems = append(tl.Elems, p.expr())
				}
				p.expect(")")
				p.noStruct = old
				return tl
			}
			p.expect(")")
			p.noStruct = old
			return &Paren{EB: EB{Pos: pos}, X: e}
		case "{":
			if p.structLitAhead() {
				return p.structLit(nil)
			}
			old := p.noStruct
			p.noStruct = 0
			b := p.block()
			p.noStruct = old
			return b
		case ".":
			// .variant shorthand
			if p.peek(1).Kind == TIdent {
				p.adv()
				name := p.ident()
				return &EnumShort{EB: EB{Pos: pos}, Name: name}
			}
		case "[":
			// array literal [a, b, c]
			p.adv()
			al := &ArrayLit{EB: EB{Pos: pos}}
			for !p.is("]") && p.tok().Kind != TEOF {
				al.Elems = append(al.Elems, p.expr())
				if !p.accept(",") {
					break
				}
			}
			p.expect("]")
			return al
		}
	}
	p.errExpected("expression")
	return &NullLit{EB: EB{Pos: pos}}
}

// Paren keeps parenthesised expressions distinct (so `(x)` is not a place
// that can be passed as ref, and for printing).
type Paren struct {
	EB
	X Expr
}


func (p *Parser) ifExpr() Expr {
	pos := p.pos()
	p.expect("if")
	p.noStruct++
	c := p.expr()
	p.noStruct--
	ie := &IfExpr{EB: EB{Pos: pos}, Cond: c}
	ie.Then = p.block()
	if p.accept("else") {
		if p.is("if") {
			ie.Else = p.ifExpr()
		} else {
			ie.Else = p.block()
		}
	}
	return ie
}

func (p *Parser) matchExpr() Expr {
	pos := p.pos()
	p.expect("match")
	p.noStruct++
	x := p.expr()
	p.noStruct--
	me := &MatchExpr{EB: EB{Pos: pos}, X: x}
	p.expect("{")
	for !p.is("}") && p.tok().Kind != TEOF {
		arm := Arm{Pos: p.pos()}
		for {
			arm.Pats = append(arm.Pats, p.pattern())
			if !p.accept("|") {
				break
			}
		}
		if p.accept("if") {
			arm.Guard = p.expr()
		}
		p.expect("=>")
		if p.is("{") {
			arm.Body = p.block()
		} else {
			arm.Body = p.expr()
		}
		me.Arms = append(me.Arms, arm)
		if !p.accept(",") {
			if p.is(";") {
				p.d.Errorf(p.pos(), "match arms are separated by ',', not ';'")
				p.adv()
				continue
			}
			if _, ok := arm.Body.(*Block); ok && !p.is("}") {
				continue
			}
			break
		}
	}
	p.expect("}")
	return me
}

func (p *Parser) pattern() Pattern {
	pos := p.pos()
	t := p.tok()
	if t.Kind == TIdent && t.S == "_" {
		p.adv()
		return &PWild{Pos: pos}
	}
	if p.is("null") {
		p.adv()
		return &PNull{Pos: pos}
	}
	if t.Kind == TInt || t.Kind == TFloat || t.Kind == TStr || t.Kind == TChar || p.is("-") || p.is("true") || p.is("false") {
		lo := p.unary()
		if p.is("..") || p.is("..=") {
			incl := p.adv().S == "..="
			hi := p.unary()
			return &PRange{Pos: pos, Lo: lo, Hi: hi, Inclusive: incl}
		}
		return &PLit{Pos: pos, X: lo}
	}
	if p.is(".") {
		p.adv()
	}
	if t.Kind == TIdent || p.tok().Kind == TIdent {
		pv := &PVariant{Pos: pos}
		name := p.ident()
		if p.is(".") {
			p.adv()
			pv.Qual = name
			name = p.ident()
		}
		pv.Name = name
		if p.accept("(") {
			pv.HasParens = true
			for !p.is(")") && p.tok().Kind != TEOF {
				pv.Binds = append(pv.Binds, p.ident())
				if !p.accept(",") {
					break
				}
			}
			p.expect(")")
		}
		return pv
	}
	p.errExpected("pattern")
	return &PWild{Pos: pos}
}

func parseIntLit(d *Diags, t Token) *IntLit {
	s := t.S
	suffix := ""
	body := s
	low := strings.ToLower(s)
	if strings.HasPrefix(low, "0x") {
		if k := strings.IndexAny(s[2:], "iu"); k >= 0 {
			body, suffix = s[:k+2], s[k+2:]
		}
	} else if strings.HasPrefix(low, "0b") || strings.HasPrefix(low, "0o") {
		if k := strings.IndexAny(s[2:], "iu"); k >= 0 {
			body, suffix = s[:k+2], s[k+2:]
		}
	} else if k := strings.IndexAny(s, "iu"); k >= 0 {
		body, suffix = s[:k], s[k:]
	}
	clean := strings.ReplaceAll(body, "_", "")
	var v uint64
	var err error
	switch {
	case strings.HasPrefix(strings.ToLower(clean), "0x"):
		v, err = strconv.ParseUint(clean[2:], 16, 64)
	case strings.HasPrefix(strings.ToLower(clean), "0b"):
		v, err = strconv.ParseUint(clean[2:], 2, 64)
	case strings.HasPrefix(strings.ToLower(clean), "0o"):
		v, err = strconv.ParseUint(clean[2:], 8, 64)
	default:
		v, err = strconv.ParseUint(clean, 10, 64)
	}
	if err != nil {
		d.Errorf(t.Pos, "invalid integer literal %s", s)
	}
	return &IntLit{EB: EB{Pos: t.Pos}, Text: s, Val: v, Suffix: suffix}
}

func parseFloatLit(d *Diags, t Token) *FloatLit {
	s := t.S
	suffix := ""
	body := s
	if k := strings.IndexByte(s, 'f'); k >= 0 {
		body, suffix = s[:k], s[k:]
	}
	clean := strings.ReplaceAll(body, "_", "")
	v, err := strconv.ParseFloat(clean, 64)
	if err != nil && !math.IsInf(v, 0) {
		d.Errorf(t.Pos, "invalid float literal %s", s)
	}
	if suffix != "" && suffix != "f32" && suffix != "f64" {
		d.Errorf(t.Pos, "invalid float suffix %s", suffix)
	}
	return &FloatLit{EB: EB{Pos: t.Pos}, Text: s, Val: v, Suffix: suffix}
}

func (p *Parser) strLit(t Token) Expr {
	sl := &StrLit{EB: EB{Pos: t.Pos}, Raw: t.Raw}
	for _, part := range t.Parts {
		if !part.IsExpr {
			sl.Parts = append(sl.Parts, StrSeg{Lit: part.Lit})
			continue
		}
		toks := Lex(p.file, part.Expr, p.d)
		// fix positions to the interpolation site
		for k := range toks {
			lp := toks[k].Pos
			toks[k].Pos = Pos{File: p.file, Line: part.Pos.Line + lp.Line - 1, Col: lp.Col}
			if lp.Line == 1 {
				toks[k].Pos.Col = part.Pos.Col + lp.Col - 1
			}
		}
		sub := &Parser{toks: toks, d: p.d, file: p.file, nextID: p.nextID}
		e := sub.expr()
		if sub.tok().Kind != TEOF {
			p.d.Errorf(sub.pos(), "unexpected %s in interpolation", sub.tok().String())
		}
		sl.Parts = append(sl.Parts, StrSeg{X: e, Spec: part.Spec})
	}
	return sl
}
