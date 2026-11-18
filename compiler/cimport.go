package compiler

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

// CModule is a C header imported with `import c "h.h" as name`.
type CModule struct {
	Alias   string
	Header  string
	Dir     string
	Links   []string
	Funcs   map[string]*cDecl
	Vars    map[string]*cDecl
	Typedef map[string]*ctype
	Tags    map[string]*ctype // "struct X", "union X", "enum X"
	Enums   map[string]int64
	Macros  map[string]string
	Safe    map[string]bool
	types   map[string]*CNamedT
	syms    map[string]*CSym
	probed  map[string]Type
	probedBytes map[string][]byte
	err     bool
}

// CSym is a resolved member of a C module.
type CSym struct {
	Name     string
	Kind     string // "func", "const", "var", "macro"
	Params   []Type
	CStr     []bool // parameter accepts str (const char*)
	Ret      Type
	Variadic bool
	Safe     bool
	Type     Type
	Const    *ConstVal
	HasConst bool
	// Bytes is the value of a probed macro (its in-memory representation).
	Bytes []byte
}

type ctype struct {
	kind     string // prim, ptr, array, func, struct, union, enum, typedef
	name     string
	elem     *ctype
	n        int64
	params   []*ctype
	variadic bool
	ret      *ctype
	isConst  bool
	fields   []cfield
	defined  bool
}

type cfield struct {
	name string
	t    *ctype
}

type cDecl struct {
	name string
	t    *ctype
}

func (c *Checker) ccPath() string {
	if c.cfg != nil && c.cfg.CC != "" {
		return c.cfg.CC
	}
	if p := os.Getenv("CC"); p != "" {
		return p
	}
	return "cc"
}

func (c *Checker) importC(imp *ImportDecl, m *Module) *CModule {
	dir := m.Dir
	if dir == "" {
		dir = "."
	}
	cm := &CModule{Alias: imp.Alias, Header: imp.Header, Dir: dir, Funcs: map[string]*cDecl{}, Vars: map[string]*cDecl{},
		Typedef: map[string]*ctype{}, Tags: map[string]*ctype{}, Enums: map[string]int64{}, Macros: map[string]string{},
		Safe: map[string]bool{}, types: map[string]*CNamedT{}, syms: map[string]*CSym{}, probed: map[string]Type{}, probedBytes: map[string][]byte{}}
	if cm.Alias == "" {
		cm.Alias = strings.TrimSuffix(filepath.Base(imp.Header), ".h")
	}
	for _, l := range imp.Links {
		if strings.HasSuffix(l, ".c") || strings.HasSuffix(l, ".o") || strings.HasSuffix(l, ".a") || strings.HasSuffix(l, ".so") || strings.Contains(l, "/") {
			p := l
			if !filepath.IsAbs(p) {
				p = filepath.Join(dir, l)
			}
			cm.Links = append(cm.Links, p)
		} else {
			cm.Links = append(cm.Links, "-l"+strings.TrimPrefix(l, "-l"))
		}
	}
	c.Links = append(c.Links, cm.Links...)
	c.CMods = append(c.CMods, cm)
	m.CImports = append(m.CImports, cm)

	tmp, err := os.MkdirTemp("", "bic-cimport")
	if err != nil {
		c.errf(imp.Pos, "import c: %v", err)
		return cm
	}
	defer os.RemoveAll(tmp)
	src := filepath.Join(tmp, "h.c")
	os.WriteFile(src, []byte("#include \""+imp.Header+"\"\n"), 0644)
	args := []string{"-E", "-P", "-I" + dir}
	if c.cfg != nil {
		for _, inc := range c.cfg.Includes {
			args = append(args, "-I"+inc)
		}
	}
	out, err := exec.Command(c.ccPath(), append(args, src)...).CombinedOutput()
	if err != nil {
		c.errf(imp.Pos, "import c %q: the C preprocessor failed:\n%s", imp.Header, strings.TrimSpace(string(out)))
		cm.err = true
		return cm
	}
	p := &cparser{toks: ctokenize(string(out)), m: cm}
	p.parse()
	margs := append([]string{"-E", "-dM", "-I" + dir}, src)
	if mout, err := exec.Command(c.ccPath(), margs...).Output(); err == nil {
		for _, line := range strings.Split(string(mout), "\n") {
			if !strings.HasPrefix(line, "#define ") {
				continue
			}
			rest := line[len("#define "):]
			sp := strings.IndexAny(rest, " (")
			if sp < 0 {
				continue
			}
			if rest[sp] == '(' {
				continue // function-like macro
			}
			name, body := rest[:sp], strings.TrimSpace(rest[sp+1:])
			if strings.HasPrefix(name, "_") {
				continue
			}
			cm.Macros[name] = body
		}
	}
	// @bi.safe markers in the header text
	for _, hp := range []string{filepath.Join(dir, imp.Header)} {
		if b, err := os.ReadFile(hp); err == nil {
			re := regexp.MustCompile(`@bi\.safe[^\n]*\n[^;(]*?\b([A-Za-z_]\w*)\s*\(`)
			for _, mm := range re.FindAllStringSubmatch(string(b), -1) {
				cm.Safe[mm[1]] = true
			}
		}
	}
	return cm
}

// ---------- C tokenizer & declaration parser ----------

type ctok struct {
	s     string
	ident bool
	num   bool
}

func ctokenize(src string) []ctok {
	var toks []ctok
	i := 0
	for i < len(src) {
		ch := src[i]
		switch {
		case ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r':
			i++
		case ch == '#':
			for i < len(src) && src[i] != '\n' {
				i++
			}
		case ch == '/' && i+1 < len(src) && src[i+1] == '/':
			for i < len(src) && src[i] != '\n' {
				i++
			}
		case ch == '/' && i+1 < len(src) && src[i+1] == '*':
			j := strings.Index(src[i+2:], "*/")
			if j < 0 {
				i = len(src)
			} else {
				i += j + 4
			}
		case ch == '_' || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z'):
			j := i
			for j < len(src) && (src[j] == '_' || (src[j] >= 'a' && src[j] <= 'z') || (src[j] >= 'A' && src[j] <= 'Z') || (src[j] >= '0' && src[j] <= '9')) {
				j++
			}
			toks = append(toks, ctok{s: src[i:j], ident: true})
			i = j
		case ch >= '0' && ch <= '9':
			j := i
			for j < len(src) && (isHex(src[j]) || src[j] == 'x' || src[j] == 'X' || src[j] == '.' || src[j] == 'u' || src[j] == 'U' || src[j] == 'l' || src[j] == 'L') {
				j++
			}
			toks = append(toks, ctok{s: src[i:j], num: true})
			i = j
		case ch == '"' || ch == '\'':
			j := i + 1
			for j < len(src) && src[j] != ch {
				if src[j] == '\\' {
					j++
				}
				j++
			}
			toks = append(toks, ctok{s: src[i : j+1]})
			i = j + 1
		case ch == '.' && strings.HasPrefix(src[i:], "..."):
			toks = append(toks, ctok{s: "..."})
			i += 3
		default:
			toks = append(toks, ctok{s: string(ch)})
			i++
		}
	}
	return toks
}

type cparser struct {
	toks []ctok
	i    int
	m    *CModule
}

func (p *cparser) peek() string {
	if p.i < len(p.toks) {
		return p.toks[p.i].s
	}
	return ""
}
func (p *cparser) next() string {
	s := p.peek()
	p.i++
	return s
}
func (p *cparser) eof() bool { return p.i >= len(p.toks) }

func (p *cparser) skipBalanced(open, close string) {
	depth := 0
	for !p.eof() {
		s := p.next()
		if s == open {
			depth++
		} else if s == close {
			depth--
			if depth == 0 {
				return
			}
		}
	}
}

func (p *cparser) skipAttrs() {
	for {
		s := p.peek()
		switch s {
		case "__attribute__", "__attribute", "__declspec", "__asm__", "__asm", "asm", "_Alignas", "__alignas", "alignas":
			p.next()
			if p.peek() == "(" {
				p.skipBalanced("(", ")")
			}
		case "__extension__", "__restrict", "__restrict__", "restrict", "volatile", "__volatile__", "__inline", "__inline__", "inline", "_Noreturn", "__forceinline", "_Nonnull", "_Nullable", "__nonnull", "_Thread_local", "__thread", "register", "auto", "__cdecl", "__stdcall":
			p.next()
		default:
			return
		}
	}
}

func (p *cparser) parse() {
	for !p.eof() {
		start := p.i
		p.externalDecl()
		if p.i == start {
			p.next()
		}
	}
}

func (p *cparser) skipToSemi() {
	depth := 0
	for !p.eof() {
		s := p.next()
		switch s {
		case "{", "(", "[":
			depth++
		case "}", ")", "]":
			depth--
		case ";":
			if depth <= 0 {
				return
			}
		}
	}
}

func (p *cparser) externalDecl() {
	if p.peek() == ";" {
		p.next()
		return
	}
	if p.peek() == "_Static_assert" || p.peek() == "static_assert" {
		p.skipToSemi()
		return
	}
	isTypedef, base, ok := p.specifiers()
	if !ok {
		p.skipToSemi()
		return
	}
	if p.peek() == ";" {
		p.next()
		return
	}
	for {
		name, t := p.declarator(base)
		p.skipAttrs()
		if p.peek() == "{" {
			// function definition (static inline): record prototype, skip body
			p.skipBalanced("{", "}")
			if name != "" && t.kind == "func" && !isTypedef {
				p.m.Funcs[name] = &cDecl{name, t}
			}
			return
		}
		if p.peek() == "=" {
			// initializer
			for !p.eof() && p.peek() != "," && p.peek() != ";" {
				if p.peek() == "{" {
					p.skipBalanced("{", "}")
					continue
				}
				if p.peek() == "(" {
					p.skipBalanced("(", ")")
					continue
				}
				p.next()
			}
		}
		if name != "" {
			if isTypedef {
				p.m.Typedef[name] = t
			} else if t.kind == "func" {
				p.m.Funcs[name] = &cDecl{name, t}
			} else {
				p.m.Vars[name] = &cDecl{name, t}
			}
		}
		if p.peek() == "," {
			p.next()
			continue
		}
		break
	}
	if p.peek() == ";" {
		p.next()
	} else {
		p.skipToSemi()
	}
}

var cPrimWords = map[string]bool{"void": true, "char": true, "short": true, "int": true, "long": true, "float": true, "double": true, "signed": true, "unsigned": true, "_Bool": true, "bool": true, "__int128": true, "_Complex": true, "__int64": true, "__int32": true}

// specifiers parses declaration specifiers into a base type.
func (p *cparser) specifiers() (bool, *ctype, bool) {
	isTypedef := false
	var words []string
	var base *ctype
	isConst := false
	for !p.eof() {
		p.skipAttrs()
		s := p.peek()
		switch {
		case s == "typedef":
			isTypedef = true
			p.next()
		case s == "extern" || s == "static":
			p.next()
		case s == "const" || s == "__const":
			isConst = true
			p.next()
		case cPrimWords[s]:
			words = append(words, s)
			p.next()
		case s == "struct" || s == "union" || s == "enum":
			base = p.tagType()
			if base == nil {
				return isTypedef, nil, false
			}
		case p.i < len(p.toks) && p.toks[p.i].ident && base == nil && len(words) == 0:
			if t, ok := p.m.Typedef[s]; ok {
				_ = t
				base = &ctype{kind: "typedef", name: s}
				p.next()
			} else if s == "__builtin_va_list" || s == "va_list" || s == "__gnuc_va_list" {
				base = &ctype{kind: "prim", name: "va_list"}
				p.next()
			} else {
				// unknown type name
				return isTypedef, nil, false
			}
		default:
			goto done
		}
	}
done:
	if base == nil {
		if len(words) == 0 {
			return isTypedef, nil, false
		}
		base = &ctype{kind: "prim", name: canonPrim(words)}
	}
	if isConst {
		cp := *base
		cp.isConst = true
		base = &cp
	}
	return isTypedef, base, true
}

func canonPrim(words []string) string {
	has := map[string]int{}
	for _, w := range words {
		has[w]++
	}
	switch {
	case has["void"] > 0:
		return "void"
	case has["_Bool"] > 0 || has["bool"] > 0:
		return "bool"
	case has["float"] > 0:
		return "float"
	case has["double"] > 0:
		if has["long"] > 0 {
			return "long double"
		}
		return "double"
	case has["char"] > 0:
		if has["unsigned"] > 0 {
			return "unsigned char"
		}
		if has["signed"] > 0 {
			return "signed char"
		}
		return "char"
	case has["short"] > 0:
		if has["unsigned"] > 0 {
			return "unsigned short"
		}
		return "short"
	case has["long"] >= 2 || has["__int64"] > 0:
		if has["unsigned"] > 0 {
			return "unsigned long long"
		}
		return "long long"
	case has["long"] == 1:
		if has["unsigned"] > 0 {
			return "unsigned long"
		}
		return "long"
	case has["__int128"] > 0:
		return "__int128"
	}
	if has["unsigned"] > 0 {
		return "unsigned int"
	}
	return "int"
}

func (p *cparser) tagType() *ctype {
	kw := p.next()
	p.skipAttrs()
	name := ""
	if p.i < len(p.toks) && p.toks[p.i].ident {
		name = p.next()
	}
	p.skipAttrs()
	key := kw + " " + name
	var t *ctype
	if name != "" {
		if old, ok := p.m.Tags[key]; ok {
			t = old
		}
	}
	if t == nil {
		t = &ctype{kind: kw, name: name}
		if name != "" {
			p.m.Tags[key] = t
		}
	}
	if p.peek() != "{" {
		return t
	}
	p.next()
	t.defined = true
	if kw == "enum" {
		var val int64
		for !p.eof() && p.peek() != "}" {
			en := p.next()
			p.skipAttrs()
			if p.peek() == "=" {
				p.next()
				var expr []string
				depth := 0
				for !p.eof() && !(depth == 0 && (p.peek() == "," || p.peek() == "}")) {
					s := p.next()
					if s == "(" {
						depth++
					} else if s == ")" {
						depth--
					}
					expr = append(expr, s)
				}
				if v, ok := p.evalCExpr(expr); ok {
					val = v
				}
			}
			p.m.Enums[en] = val
			val++
			if p.peek() == "," {
				p.next()
			}
		}
		p.next()
		return t
	}
	for !p.eof() && p.peek() != "}" {
		_, fb, ok := p.specifiers()
		if !ok {
			p.skipToSemi()
			t.fields = nil
			t.kind = "opaque-" + kw
			continue
		}
		for {
			fname, ft := p.declarator(fb)
			if p.peek() == ":" {
				// bit-field: not representable
				p.next()
				p.next()
				t.kind = "opaque-" + kw
			}
			p.skipAttrs()
			if fname != "" {
				t.fields = append(t.fields, cfield{fname, ft})
			} else if ft.kind == "struct" || ft.kind == "union" {
				// anonymous member: flatten its fields
				t.fields = append(t.fields, ft.fields...)
			}
			if p.peek() == "," {
				p.next()
				continue
			}
			break
		}
		if p.peek() == ";" {
			p.next()
		}
	}
	p.next()
	return t
}

func (p *cparser) evalCExpr(ts []string) (int64, bool) {
	s := strings.Join(ts, " ")
	s = strings.NewReplacer("(", " ( ", ")", " ) ").Replace(s)
	fs := strings.Fields(s)
	// simple forms: N, -N, (N), A << B, enum constant
	var vals []int64
	var ops []string
	for _, f := range fs {
		if f == "(" || f == ")" {
			continue
		}
		if v, ok := parseCInt(f); ok {
			vals = append(vals, v)
		} else if v, ok := p.m.Enums[f]; ok {
			vals = append(vals, v)
		} else if f == "-" && len(vals) == len(ops) {
			ops = append(ops, "neg")
		} else if f == "<<" || f == "|" || f == "+" || f == "-" || f == "*" || f == "~" {
			ops = append(ops, f)
		} else {
			return 0, false
		}
	}
	if len(vals) == 0 {
		return 0, false
	}
	if len(ops) == 0 {
		return vals[0], true
	}
	if len(ops) == 1 && ops[0] == "neg" && len(vals) == 1 {
		return -vals[0], true
	}
	if len(ops) == 1 && ops[0] == "~" && len(vals) == 1 {
		return ^vals[0], true
	}
	if len(ops) == 1 && len(vals) == 2 {
		a, b := vals[0], vals[1]
		switch ops[0] {
		case "<<":
			return a << uint(b), true
		case "|":
			return a | b, true
		case "+":
			return a + b, true
		case "-":
			return a - b, true
		case "*":
			return a * b, true
		}
	}
	return 0, false
}

func parseCInt(s string) (int64, bool) {
	s = strings.TrimRight(s, "uUlL")
	if v, err := strconv.ParseInt(s, 0, 64); err == nil {
		return v, true
	}
	if v, err := strconv.ParseUint(s, 0, 64); err == nil {
		return int64(v), true
	}
	return 0, false
}

// declarator parses pointers, a name and suffixes.
func (p *cparser) declarator(base *ctype) (string, *ctype) {
	p.skipAttrs()
	t := base
	for p.peek() == "*" {
		p.next()
		t = &ctype{kind: "ptr", elem: t}
		for p.peek() == "const" || p.peek() == "__const" || p.peek() == "volatile" || p.peek() == "restrict" || p.peek() == "__restrict" || p.peek() == "_Nonnull" || p.peek() == "_Nullable" {
			if p.peek() == "const" {
				t.isConst = true
			}
			p.next()
		}
		p.skipAttrs()
	}
	name := ""
	var inner func(*ctype) *ctype
	if p.peek() == "(" && p.i+1 < len(p.toks) && (p.toks[p.i+1].s == "*" || p.toks[p.i+1].s == "^") {
		// function pointer or grouped declarator: ( *name ) suffixes
		p.next()
		ptrs := 0
		for p.peek() == "*" || p.peek() == "^" {
			p.next()
			ptrs++
			p.skipAttrs()
		}
		p.skipAttrs()
		if p.i < len(p.toks) && p.toks[p.i].ident {
			name = p.next()
		}
		for p.peek() == "[" {
			p.skipBalanced("[", "]")
		}
		if p.peek() == ")" {
			p.next()
		}
		inner = func(x *ctype) *ctype {
			for k := 0; k < ptrs; k++ {
				x = &ctype{kind: "ptr", elem: x}
			}
			return x
		}
	} else if p.i < len(p.toks) && p.toks[p.i].ident && !cPrimWords[p.peek()] {
		name = p.next()
	}
	p.skipAttrs()
	// suffixes
	t = p.suffixes(t)
	if inner != nil {
		t = inner(t)
	}
	return name, t
}

func (p *cparser) suffixes(t *ctype) *ctype {
	if p.peek() == "[" {
		p.next()
		var expr []string
		for !p.eof() && p.peek() != "]" {
			expr = append(expr, p.next())
		}
		p.next()
		n, ok := p.evalCExpr(expr)
		if !ok {
			n = 0
		}
		inner := p.suffixes(t)
		return &ctype{kind: "array", elem: inner, n: n}
	}
	if p.peek() == "(" {
		p.next()
		ft := &ctype{kind: "func", ret: t}
		for !p.eof() && p.peek() != ")" {
			if p.peek() == "..." {
				p.next()
				ft.variadic = true
				continue
			}
			_, pb, ok := p.specifiers()
			if !ok {
				// unparseable parameter: skip to , or )
				depth := 0
				for !p.eof() {
					if p.peek() == "(" {
						depth++
					} else if p.peek() == ")" {
						if depth == 0 {
							break
						}
						depth--
					} else if p.peek() == "," && depth == 0 {
						break
					}
					p.next()
				}
				ft.params = append(ft.params, &ctype{kind: "prim", name: "?"})
			} else {
				_, pt := p.declarator(pb)
				if pt.kind == "array" {
					pt = &ctype{kind: "ptr", elem: pt.elem}
				}
				if !(pt.kind == "prim" && pt.name == "void" && len(ft.params) == 0 && p.peek() == ")") {
					ft.params = append(ft.params, pt)
				}
			}
			if p.peek() == "," {
				p.next()
			}
		}
		p.next()
		p.skipAttrs()
		return ft
	}
	return t
}

// ---------- mapping C types to Bismuth ----------

func (c *Checker) mapCType(cm *CModule, t *ctype, depth int) Type {
	if t == nil || depth > 20 {
		return tVoid
	}
	switch t.kind {
	case "prim":
		switch t.name {
		case "void":
			return tVoid
		case "bool":
			return tBool
		case "char", "signed char":
			return tI8
		case "unsigned char":
			return tU8
		case "short":
			return tI16
		case "unsigned short":
			return tU16
		case "int":
			return tI32
		case "unsigned int":
			return tU32
		case "long", "long long":
			return tI64
		case "unsigned long", "unsigned long long":
			return tU64
		case "float":
			return tF32
		case "double":
			return tF64
		}
		return mkPtr(tVoid)
	case "ptr":
		if t.elem.kind == "func" {
			return mkPtr(tVoid)
		}
		e := c.mapCType(cm, t.elem, depth+1)
		return mkPtr(e)
	case "array":
		return mkArray(t.n, c.mapCType(cm, t.elem, depth+1))
	case "typedef":
		switch t.name {
		case "size_t", "uintptr_t", "uint64_t", "__uint64_t":
			return tU64
		case "ssize_t", "intptr_t", "ptrdiff_t", "int64_t", "__int64_t", "off_t", "time_t":
			return tI64
		case "int8_t", "__int8_t":
			return tI8
		case "uint8_t", "__uint8_t":
			return tU8
		case "int16_t", "__int16_t":
			return tI16
		case "uint16_t", "__uint16_t":
			return tU16
		case "int32_t", "__int32_t":
			return tI32
		case "uint32_t", "__uint32_t":
			return tU32
		}
		if nt, ok := cm.types[t.name]; ok {
			return nt
		}
		under := cm.Typedef[t.name]
		if under == nil {
			return mkPtr(tVoid)
		}
		switch under.kind {
		case "struct", "union", "opaque-struct", "opaque-union":
			nt := &CNamedT{CName: t.name, Name: t.name, Kind: strings.TrimPrefix(under.kind, "opaque-"), Mod: cm}
			if strings.HasPrefix(under.kind, "opaque") || !under.defined {
				nt.Kind = "opaque"
			}
			cm.types[t.name] = nt
			for _, f := range under.fields {
				nt.Fields = append(nt.Fields, &Field{Name: f.name, Type: c.mapCType(cm, f.t, depth+1)})
			}
			return nt
		case "enum":
			nt := &CNamedT{CName: t.name, Name: t.name, Kind: "enum", Under: tI32, Mod: cm}
			cm.types[t.name] = nt
			return nt
		case "func":
			return mkPtr(tVoid)
		}
		return c.mapCType(cm, under, depth+1)
	case "struct", "union", "opaque-struct", "opaque-union":
		key := t.kind + " " + t.name
		if nt, ok := cm.types[key]; ok {
			return nt
		}
		if t.name == "" {
			return mkPtr(tVoid)
		}
		nt := &CNamedT{CName: strings.TrimPrefix(t.kind, "opaque-") + " " + t.name, Name: t.name, Kind: t.kind, Mod: cm}
		if !t.defined || strings.HasPrefix(t.kind, "opaque") {
			nt.Kind = "opaque"
		}
		cm.types[key] = nt
		for _, f := range t.fields {
			nt.Fields = append(nt.Fields, &Field{Name: f.name, Type: c.mapCType(cm, f.t, depth+1)})
		}
		return nt
	case "enum":
		return tI32
	case "func":
		return mkPtr(tVoid)
	}
	return mkPtr(tVoid)
}

func isCStrType(t *ctype) bool {
	return t != nil && t.kind == "ptr" && t.elem.kind == "prim" && (t.elem.name == "char") && t.elem.isConst
}

// cType resolves rl.Color as a type.
func (c *Checker) cType(cm *CModule, name string, p Pos) Type {
	if _, ok := cm.Typedef[name]; ok {
		return c.mapCType(cm, &ctype{kind: "typedef", name: name}, 0)
	}
	if t, ok := cm.Tags["struct "+name]; ok {
		return c.mapCType(cm, t, 0)
	}
	if t, ok := cm.Tags["union "+name]; ok {
		return c.mapCType(cm, t, 0)
	}
	if !cm.err {
		c.errf(p, "C header %s has no type %s", cm.Header, name)
	}
	return nil
}

func (c *Checker) cSym(cm *CModule, name string, p Pos) *CSym {
	if s, ok := cm.syms[name]; ok {
		return s
	}
	var s *CSym
	if f, ok := cm.Funcs[name]; ok {
		s = &CSym{Name: name, Kind: "func", Ret: c.mapCType(cm, f.t.ret, 0), Variadic: f.t.variadic, Safe: cm.Safe[name]}
		for _, pt := range f.t.params {
			s.Params = append(s.Params, c.mapCType(cm, pt, 0))
			s.CStr = append(s.CStr, isCStrType(pt))
		}
	} else if v, ok := cm.Enums[name]; ok {
		s = &CSym{Name: name, Kind: "const", Type: tI32, Const: &ConstVal{Kind: CInt, I: v}, HasConst: true}
	} else if v, ok := cm.Vars[name]; ok {
		s = &CSym{Name: name, Kind: "var", Type: c.mapCType(cm, v.t, 0)}
	} else if body, ok := cm.Macros[name]; ok {
		s = c.macroSym(cm, name, body, p)
	}
	if s != nil {
		cm.syms[name] = s
	}
	return s
}

func (c *Checker) macroSym(cm *CModule, name, body string, p Pos) *CSym {
	b := strings.TrimSpace(body)
	for strings.HasPrefix(b, "(") && strings.HasSuffix(b, ")") && strings.Count(b, "(") == 1 {
		b = strings.TrimSpace(b[1 : len(b)-1])
	}
	if v, ok := parseCInt(b); ok && !strings.ContainsAny(b, ".eE") || (ok && strings.HasPrefix(b, "0x")) {
		t := Type(tI32)
		if strings.ContainsAny(b, "lL") || v > 2147483647 || v < -2147483648 {
			t = tI64
		}
		if strings.ContainsAny(b, "uU") {
			t = tU32
			if strings.ContainsAny(b, "lL") {
				t = tU64
			}
		}
		return &CSym{Name: name, Kind: "const", Type: t, Const: &ConstVal{Kind: CInt, I: v}, HasConst: true}
	}
	if strings.HasPrefix(b, "-") {
		if v, ok := parseCInt(strings.TrimSpace(b[1:])); ok {
			return &CSym{Name: name, Kind: "const", Type: tI32, Const: &ConstVal{Kind: CInt, I: -v}, HasConst: true}
		}
	}
	fb := strings.TrimRight(b, "fF")
	if f, err := strconv.ParseFloat(fb, 64); err == nil {
		t := Type(tF64)
		if strings.HasSuffix(b, "f") || strings.HasSuffix(b, "F") {
			t = tF32
		}
		return &CSym{Name: name, Kind: "const", Type: t, Const: &ConstVal{Kind: CFloat, F: f}, HasConst: true}
	}
	if strings.HasPrefix(b, "\"") && strings.HasSuffix(b, "\"") {
		if s, err := strconv.Unquote(b); err == nil {
			return &CSym{Name: name, Kind: "const", Type: tStr, Const: &ConstVal{Kind: CStr, S: s}, HasConst: true}
		}
	}
	// otherwise ask the C compiler for the expression's type
	t := c.probeMacro(cm, name, p)
	if t == nil {
		return nil
	}
	return &CSym{Name: name, Kind: "macro", Type: t, Bytes: cm.probedBytes[name]}
}

func (c *Checker) probeMacro(cm *CModule, name string, p Pos) Type {
	if t, ok := cm.probed[name]; ok {
		return t
	}
	var cases []string
	var types []Type
	addCase := func(cname string, t Type) {
		cases = append(cases, fmt.Sprintf("%s: %d", cname, len(types)))
		types = append(types, t)
	}
	addCase("int", tI32)
	addCase("unsigned int", tU32)
	addCase("long", tI64)
	addCase("unsigned long", tU64)
	addCase("long long", tI64)
	addCase("unsigned long long", tU64)
	addCase("float", tF32)
	addCase("double", tF64)
	addCase("char*", mkPtr(tI8))
	addCase("const char*", mkPtr(tI8))
	addCase("_Bool", tBool)
	for tn, under := range cm.Typedef {
		if under.kind == "struct" || under.kind == "union" {
			if t := c.mapCType(cm, &ctype{kind: "typedef", name: tn}, 0); t != nil {
				addCase(tn, t)
			}
		}
	}
	tmp, err := os.MkdirTemp("", "bic-probe")
	if err != nil {
		return nil
	}
	defer os.RemoveAll(tmp)
	src := fmt.Sprintf("#include \"%s\"\n#include <stdio.h>\nint main(void){ printf(\"%%d \", _Generic((%s), %s, default: -1)); "+
		"__typeof__((%s)) v_ = (%s); unsigned char* p_ = (unsigned char*)&v_; for (unsigned i = 0; i < sizeof v_; i++) printf(\"%%02x\", p_[i]); return 0; }\n",
		cm.Header, name, strings.Join(cases, ", "), name, name)
	sp := filepath.Join(tmp, "p.c")
	os.WriteFile(sp, []byte(src), 0644)
	exe := filepath.Join(tmp, "p")
	args := []string{"-w", "-I" + cm.Dir, sp, "-o", exe}
	if out, err := exec.Command(c.ccPath(), args...).CombinedOutput(); err != nil {
		c.errf(p, "cannot determine the type of C macro %s: %s", name, firstLine(string(out)))
		cm.probed[name] = nil
		return nil
	}
	out, err := exec.Command(exe).Output()
	if err != nil {
		return nil
	}
	fields := strings.Fields(string(out))
	idx := -1
	if len(fields) > 0 {
		idx, _ = strconv.Atoi(fields[0])
	}
	if idx < 0 || idx >= len(types) {
		c.errf(p, "C macro %s has a type Bismuth cannot represent", name)
		cm.probed[name] = nil
		return nil
	}
	if len(fields) > 1 {
		var bs []byte
		hx := fields[1]
		for i := 0; i+1 < len(hx); i += 2 {
			v, _ := strconv.ParseUint(hx[i:i+2], 16, 8)
			bs = append(bs, byte(v))
		}
		cm.probedBytes[name] = bs
	}
	cm.probed[name] = types[idx]
	return types[idx]
}

func firstLine(s string) string {
	s = strings.TrimSpace(s)
	if i := strings.IndexByte(s, '\n'); i >= 0 {
		return s[:i]
	}
	return s
}

// cMember resolves rl.NAME used as a value.
func (c *Checker) cMember(m *Member, cm *CModule, want Type) Type {
	s := c.cSym(cm, m.Name, m.Pos)
	if s == nil {
		if t := c.cType(cm, m.Name, m.Pos); t != nil {
			return mkTypeVal(t)
		}
		return tVoid
	}
	m.Kind, m.CSym = MCMember, s
	switch s.Kind {
	case "func":
		c.errf(m.Pos, "C function %s must be called", m.Name)
		return tVoid
	case "const":
		return s.Type
	}
	return s.Type
}

// cCall checks a call of a C function.
func (c *Checker) cCall(call *Call, m *Member, cm *CModule) Type {
	s := c.cSym(cm, m.Name, m.Pos)
	if s == nil || s.Kind != "func" {
		if s == nil {
			if t := c.cType(cm, m.Name, m.Pos); t != nil {
				// C struct "constructor" rl.Color(...) is not supported; use literals
				c.errf(m.Pos, "use a struct literal for C type %s: %s.%s { field: value }", m.Name, cm.Alias, m.Name)
			}
		} else {
			c.errf(m.Pos, "%s.%s is not a function", cm.Alias, m.Name)
		}
		c.checkArgsLoose(call)
		return tVoid
	}
	m.Kind, m.CSym = MCMember, s
	call.Kind, call.CSym = CC, s
	si := &sigInfo{variadic: s.Variadic, ret: s.Ret}
	needsUnsafe := false
	for i, pt := range s.Params {
		if s.CStr[i] {
			pt = tStr // const char* accepts str
		} else if _, isP := pt.(*PtrT); isP {
			needsUnsafe = true
		}
		si.ptypes = append(si.ptypes, FParam{Type: pt})
		si.names = append(si.names, "")
		si.defaults = append(si.defaults, nil)
	}
	if _, isP := s.Ret.(*PtrT); isP {
		needsUnsafe = true
	}
	if needsUnsafe && !s.Safe && c.unsafeN == 0 {
		c.errf(call.Pos, "C function %s takes or returns raw pointers; call it inside unsafe { } (or mark it @bi.safe in the header)", m.Name)
	}
	c.bindArgs(call, si, map[string]Type{})
	return s.Ret
}

func readFile(p string) (string, error) {
	b, err := os.ReadFile(p)
	return string(b), err
}
