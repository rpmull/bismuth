package ir

import (
	"fmt"
	"strconv"
	"strings"
)

// Parse reads a module in the text format produced by Module.String.
// Parse(m.String()).String() == m.String() for any well-formed module.
func Parse(src string) (*Module, error) {
	p := &parser{lines: strings.Split(src, "\n")}
	m, err := p.module()
	if err != nil {
		return nil, fmt.Errorf("ir.Parse: line %d: %v", p.ln, err)
	}
	return m, nil
}

// MustParse is Parse that panics on error (for tests).
func MustParse(src string) *Module {
	m, err := Parse(src)
	if err != nil {
		panic(err)
	}
	return m
}

type parser struct {
	lines []string
	i     int // next line index
	ln    int // current line number (1-based)
}

func (p *parser) next() (string, bool) {
	for p.i < len(p.lines) {
		l := p.lines[p.i]
		p.i++
		p.ln = p.i
		t := strings.TrimSpace(l)
		if t == "" || strings.HasPrefix(t, "#") || strings.HasPrefix(t, "//") {
			continue
		}
		return t, true
	}
	return "", false
}

// lexer over one line
type lex struct {
	s string
	i int
}

func (l *lex) skip() {
	for l.i < len(l.s) && (l.s[l.i] == ' ' || l.s[l.i] == '\t') {
		l.i++
	}
}

func (l *lex) eof() bool { l.skip(); return l.i >= len(l.s) }

func (l *lex) peek() byte {
	l.skip()
	if l.i < len(l.s) {
		return l.s[l.i]
	}
	return 0
}

// word reads a token up to whitespace or one of the delimiters "(),[]".
func (l *lex) word() string {
	l.skip()
	st := l.i
	for l.i < len(l.s) {
		c := l.s[l.i]
		if c == ' ' || c == '\t' || c == '(' || c == ')' || c == ',' || c == '[' || c == ']' {
			break
		}
		if c == '"' { // quoted part inside a word (lib="x")
			end, err := quotedEnd(l.s, l.i)
			if err != nil {
				l.i = len(l.s)
				break
			}
			l.i = end
			continue
		}
		l.i++
	}
	return l.s[st:l.i]
}

func (l *lex) expect(c byte) error {
	if l.peek() != c {
		return fmt.Errorf("expected %q at %q", c, l.s[l.i:])
	}
	l.i++
	return nil
}

func (l *lex) rest() string { l.skip(); return l.s[l.i:] }

// quotedEnd returns the index just after the Go-quoted string starting at i.
func quotedEnd(s string, i int) (int, error) {
	if i >= len(s) || s[i] != '"' {
		return 0, fmt.Errorf("expected string")
	}
	for j := i + 1; j < len(s); j++ {
		switch s[j] {
		case '\\':
			j++
		case '"':
			return j + 1, nil
		}
	}
	return 0, fmt.Errorf("unterminated string")
}

func (l *lex) quoted() (string, error) {
	l.skip()
	end, err := quotedEnd(l.s, l.i)
	if err != nil {
		return "", err
	}
	q := l.s[l.i:end]
	l.i = end
	return strconv.Unquote(q)
}

func parseType(s string) (Type, error) {
	for i, n := range typeNames {
		if n == s {
			return Type(i), nil
		}
	}
	return Void, fmt.Errorf("unknown type %q", s)
}

func (p *parser) module() (*Module, error) {
	m := &Module{}
	for {
		line, ok := p.next()
		if !ok {
			break
		}
		l := &lex{s: line}
		switch kw := l.word(); kw {
		case "entry":
			m.Entry = strings.TrimPrefix(l.word(), "@")
		case "lib":
			s, err := l.quoted()
			if err != nil {
				return nil, err
			}
			m.Libs = append(m.Libs, s)
		case "global":
			g, err := parseGlobal(l)
			if err != nil {
				return nil, err
			}
			m.Globals = append(m.Globals, g)
		case "import":
			if w := l.word(); w != "func" {
				return nil, fmt.Errorf("expected func after import, got %q", w)
			}
			f, err := p.funcHeader(l, true)
			if err != nil {
				return nil, err
			}
			m.Funcs = append(m.Funcs, f)
		case "func":
			f, err := p.funcHeader(l, false)
			if err != nil {
				return nil, err
			}
			if err := p.funcBody(f); err != nil {
				return nil, fmt.Errorf("func %s: %v", f.Name, err)
			}
			m.Funcs = append(m.Funcs, f)
		default:
			return nil, fmt.Errorf("unexpected %q", kw)
		}
	}
	return m, nil
}

func parseGlobal(l *lex) (*Global, error) {
	g := &Global{}
	name := l.word()
	if !strings.HasPrefix(name, "@") {
		return nil, fmt.Errorf("bad global name %q", name)
	}
	g.Name = name[1:]
	for !l.eof() {
		w := l.word()
		switch {
		case strings.HasPrefix(w, "size="):
			n, err := strconv.ParseInt(w[5:], 10, 64)
			if err != nil {
				return nil, err
			}
			g.Size = n
		case strings.HasPrefix(w, "align="):
			n, err := strconv.ParseInt(w[6:], 10, 64)
			if err != nil {
				return nil, err
			}
			g.Align = n
		case w == "ro":
			g.ReadOnly = true
		case w == "import":
			g.Linkage = LinkImport
		case strings.HasPrefix(w, "lib="):
			s, err := strconv.Unquote(w[4:])
			if err != nil {
				return nil, err
			}
			g.Lib = s
		case strings.HasPrefix(w, "data="):
			s, err := strconv.Unquote(w[5:])
			if err != nil {
				return nil, err
			}
			g.Data = []byte(s)
		case strings.HasPrefix(w, "reloc="):
			r := w[6:]
			colon := strings.IndexByte(r, ':')
			plus := strings.LastIndexByte(r, '+')
			if colon < 0 || plus < colon || r[colon+1] != '@' {
				return nil, fmt.Errorf("bad reloc %q", w)
			}
			off, err := strconv.ParseInt(r[:colon], 10, 64)
			if err != nil {
				return nil, err
			}
			add, err := strconv.ParseInt(r[plus+1:], 10, 64)
			if err != nil {
				return nil, err
			}
			g.Relocs = append(g.Relocs, Reloc{Off: off, Sym: r[colon+2 : plus], Addend: add})
		default:
			return nil, fmt.Errorf("unexpected %q in global", w)
		}
	}
	return g, nil
}

// sigHead parses "(t, t) ret".
func sigHead(l *lex) (*Sig, error) {
	s := &Sig{}
	if err := l.expect('('); err != nil {
		return nil, err
	}
	for l.peek() != ')' {
		t, err := parseType(l.word())
		if err != nil {
			return nil, err
		}
		s.Params = append(s.Params, t)
		if l.peek() == ',' {
			l.i++
		}
	}
	l.i++
	rt, err := parseType(l.word())
	if err != nil {
		return nil, err
	}
	s.Ret = rt
	return s, nil
}

func parseClasses(s string) ([2]EightClass, error) {
	var c [2]EightClass
	if len(s) != 2 {
		return c, fmt.Errorf("bad classes %q", s)
	}
	c[0] = EightClass(s[0] - '0')
	c[1] = EightClass(s[1] - '0')
	return c, nil
}

// indexedAttr reports whether w is pre, an argument index and "=".
func indexedAttr(w, pre string) bool {
	eq := strings.IndexByte(w, '=')
	if !strings.HasPrefix(w, pre) || eq <= len(pre) {
		return false
	}
	for _, c := range w[len(pre):eq] {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

// parseHFA parses HFA.String's format.
func parseHFA(w string) (HFA, error) {
	var h HFA
	x := strings.IndexByte(w, 'x')
	if x < 0 {
		return h, fmt.Errorf("bad hfa %q", w)
	}
	n, err := strconv.Atoi(w[:x])
	if err != nil || n < 1 || n > 4 {
		return h, fmt.Errorf("bad hfa %q", w)
	}
	rest, offs := w[x+1:], ""
	if at := strings.IndexByte(rest, '@'); at >= 0 {
		rest, offs = rest[:at], rest[at+1:]
	}
	t, err := parseType(rest)
	if err != nil || !t.IsFloat() {
		return h, fmt.Errorf("bad hfa %q", w)
	}
	h.N, h.Elem = uint8(n), t
	for i := 0; i < n; i++ {
		h.Off[i] = uint16(int64(i) * t.Size())
	}
	if offs != "" {
		ps := strings.Split(offs, ".")
		if len(ps) != n {
			return h, fmt.Errorf("bad hfa %q", w)
		}
		for i, p := range ps {
			o, err := strconv.ParseUint(p, 10, 16)
			if err != nil {
				return h, fmt.Errorf("bad hfa %q", w)
			}
			h.Off[i] = uint16(o)
		}
	}
	return h, nil
}

// sigAttr tries to apply one signature suffix word; it reports false if w
// is not a signature attribute.
func sigAttr(s *Sig, w string) (bool, error) {
	switch {
	case w == "cabi":
		s.CABI = true
	case w == "variadic":
		s.Variadic = true
	case w == "retmem":
		s.RetMem = true
	case strings.HasPrefix(w, "retmem="):
		n, err := strconv.ParseInt(w[len("retmem="):], 10, 64)
		if err != nil {
			return false, err
		}
		s.RetMem, s.RetSize = true, n
	case strings.HasPrefix(w, "rethfa="):
		h, err := parseHFA(w[len("rethfa="):])
		if err != nil {
			return false, err
		}
		s.RetHFA = h
	case indexedAttr(w, "hfa"), indexedAttr(w, "align"):
		eq := strings.IndexByte(w, '=')
		pre := "hfa"
		if w[0] == 'a' {
			pre = "align"
		}
		idx, err := strconv.Atoi(w[len(pre):eq])
		if err != nil || idx < 0 || idx >= len(s.ArgInfo) {
			return false, fmt.Errorf("bad %q (it follows its arg%d=)", w, idx)
		}
		if pre == "hfa" {
			h, err := parseHFA(w[eq+1:])
			if err != nil {
				return false, err
			}
			s.ArgInfo[idx].HFA = h
		} else {
			n, err := strconv.ParseInt(w[eq+1:], 10, 64)
			if err != nil {
				return false, err
			}
			s.ArgInfo[idx].Align = n
		}
	case strings.HasPrefix(w, "retstruct="):
		r := w[len("retstruct="):]
		i := strings.IndexByte(r, ':')
		if i < 0 {
			return false, fmt.Errorf("bad %q", w)
		}
		n, err := strconv.ParseInt(r[:i], 10, 64)
		if err != nil {
			return false, err
		}
		c, err := parseClasses(r[i+1:])
		if err != nil {
			return false, err
		}
		s.RetStruct, s.RetSize, s.RetClasses = true, n, c
	case strings.HasPrefix(w, "arg") && strings.Contains(w, "="):
		eq := strings.IndexByte(w, '=')
		idx, err := strconv.Atoi(w[3:eq])
		if err != nil {
			return false, nil
		}
		parts := strings.Split(w[eq+1:], ":")
		var ai ArgInfo
		switch {
		case parts[0] == "regs" && len(parts) == 3:
			n, err := strconv.ParseInt(parts[1], 10, 64)
			if err != nil {
				return false, err
			}
			c, err := parseClasses(parts[2])
			if err != nil {
				return false, err
			}
			ai = ArgInfo{Class: ArgStructRegs, Size: n, Classes: c}
		case parts[0] == "mem" && len(parts) == 2:
			n, err := strconv.ParseInt(parts[1], 10, 64)
			if err != nil {
				return false, err
			}
			ai = ArgInfo{Class: ArgStructMem, Size: n}
		default:
			return false, fmt.Errorf("bad %q", w)
		}
		want := len(s.Params)
		if idx+1 > want {
			want = idx + 1
		}
		for len(s.ArgInfo) < want {
			s.ArgInfo = append(s.ArgInfo, ArgInfo{})
		}
		s.ArgInfo[idx] = ai
	default:
		return false, nil
	}
	return true, nil
}

func (p *parser) funcHeader(l *lex, imp bool) (*Func, error) {
	name := l.word()
	if !strings.HasPrefix(name, "@") {
		return nil, fmt.Errorf("bad function name %q", name)
	}
	sig, err := sigHead(l)
	if err != nil {
		return nil, err
	}
	f := &Func{Name: name[1:], Params: sig.Params, Ret: sig.Ret, Sig: sig}
	if imp {
		f.Linkage = LinkImport
		f.ABI = ABIC
	}
	for !l.eof() {
		if l.peek() == '{' && !imp {
			l.i++
			break
		}
		w := l.word()
		if ok, err := sigAttr(sig, w); err != nil {
			return nil, err
		} else if ok {
			continue
		}
		switch {
		case w == "export":
			f.Linkage = LinkExport
		case w == "noreturn":
			f.NoReturn = true
		case w == "inline":
			f.InlineHint = true
		case w == "noinline":
			f.NoInline = true
		case strings.HasPrefix(w, "lib="):
			s, err := strconv.Unquote(w[4:])
			if err != nil {
				return nil, err
			}
			f.Lib = s
		default:
			return nil, fmt.Errorf("unexpected %q in function header", w)
		}
	}
	if sig.CABI {
		f.ABI = ABIC
	}
	return f, nil
}

type pendingArgs struct {
	v    *Value
	args []int
}

type pendingBlock struct {
	b     *Block
	ctrls []int
	preds []int
	succs []int
}

func parseRef(w string, pre byte) (int, bool) {
	if len(w) < 2 || w[0] != pre {
		return 0, false
	}
	n, err := strconv.Atoi(w[1:])
	if err != nil || n < 0 {
		return 0, false
	}
	return n, true
}

func (p *parser) funcBody(f *Func) error {
	blocks := map[int]*Block{}
	getBlock := func(id int) *Block {
		if b, ok := blocks[id]; ok {
			return b
		}
		b := &Block{ID: id, Func: f}
		blocks[id] = b
		return b
	}
	values := map[int]*Value{}
	var pv []pendingArgs
	var pb []*pendingBlock
	var cur *pendingBlock
	maxV, maxB := -1, -1
	for {
		line, ok := p.next()
		if !ok {
			return fmt.Errorf("missing }")
		}
		if line == "}" {
			break
		}
		l := &lex{s: line}
		first := l.word()
		// block header "bN:" with optional "<- bP ..."
		if strings.HasSuffix(first, ":") && strings.HasPrefix(first, "b") {
			id, ok := parseRef(first[:len(first)-1], 'b')
			if !ok {
				return fmt.Errorf("bad block label %q", first)
			}
			b := getBlock(id)
			for _, x := range f.Blocks {
				if x == b {
					return fmt.Errorf("duplicate block b%d", id)
				}
			}
			f.Blocks = append(f.Blocks, b)
			if id > maxB {
				maxB = id
			}
			cur = &pendingBlock{b: b}
			pb = append(pb, cur)
			if !l.eof() {
				if w := l.word(); w != "<-" {
					return fmt.Errorf("unexpected %q after block label", w)
				}
				for !l.eof() {
					pid, ok := parseRef(l.word(), 'b')
					if !ok {
						return fmt.Errorf("bad pred list")
					}
					cur.preds = append(cur.preds, pid)
				}
			}
			continue
		}
		if cur == nil {
			return fmt.Errorf("value outside a block")
		}
		// value "vN:type = Op ..."
		if strings.HasPrefix(first, "v") && strings.Contains(first, ":") {
			c := strings.IndexByte(first, ':')
			id, ok := parseRef(first[:c], 'v')
			if !ok {
				return fmt.Errorf("bad value %q", first)
			}
			t, err := parseType(first[c+1:])
			if err != nil {
				return err
			}
			if l.word() != "=" {
				return fmt.Errorf("expected = in value")
			}
			if _, dup := values[id]; dup {
				return fmt.Errorf("duplicate value v%d", id)
			}
			v := &Value{ID: id, Type: t, Block: cur.b}
			values[id] = v
			if id > maxV {
				maxV = id
			}
			cur.b.Values = append(cur.b.Values, v)
			args, err := parseValueRest(l, v)
			if err != nil {
				return fmt.Errorf("v%d: %v", id, err)
			}
			pv = append(pv, pendingArgs{v, args})
			continue
		}
		// terminator
		kind := -1
		for i, n := range blockKindNames {
			if n == first {
				kind = i
			}
		}
		if kind < 0 {
			return fmt.Errorf("unexpected %q", first)
		}
		cur.b.Kind = BlockKind(kind)
		for !l.eof() {
			if l.peek() == '[' {
				l.i++
				n, err := strconv.ParseInt(l.word(), 10, 64)
				if err != nil {
					return err
				}
				if err := l.expect(']'); err != nil {
					return err
				}
				cur.b.SwitchVals = append(cur.b.SwitchVals, n)
				continue
			}
			w := l.word()
			if w == "->" {
				for !l.eof() {
					w := l.word()
					if strings.HasPrefix(w, "likely=") {
						n, err := strconv.Atoi(w[7:])
						if err != nil {
							return err
						}
						cur.b.Likely = int8(n)
						continue
					}
					sid, ok := parseRef(w, 'b')
					if !ok {
						return fmt.Errorf("bad successor %q", w)
					}
					cur.succs = append(cur.succs, sid)
				}
				break
			}
			if strings.HasPrefix(w, "likely=") {
				n, err := strconv.Atoi(w[7:])
				if err != nil {
					return err
				}
				cur.b.Likely = int8(n)
				continue
			}
			id, ok := parseRef(w, 'v')
			if !ok {
				return fmt.Errorf("bad control %q", w)
			}
			cur.ctrls = append(cur.ctrls, id)
		}
	}
	// resolve
	for _, x := range pv {
		for _, id := range x.args {
			a, ok := values[id]
			if !ok {
				return fmt.Errorf("v%d uses undefined v%d", x.v.ID, id)
			}
			x.v.Args = append(x.v.Args, a)
		}
	}
	for _, x := range pb {
		for _, id := range x.ctrls {
			a, ok := values[id]
			if !ok {
				return fmt.Errorf("b%d control uses undefined v%d", x.b.ID, id)
			}
			x.b.Controls = append(x.b.Controls, a)
		}
		for _, id := range x.preds {
			b, ok := blocks[id]
			if !ok {
				return fmt.Errorf("b%d has unknown pred b%d", x.b.ID, id)
			}
			x.b.Preds = append(x.b.Preds, b)
		}
		for _, id := range x.succs {
			b, ok := blocks[id]
			if !ok {
				return fmt.Errorf("b%d has unknown succ b%d", x.b.ID, id)
			}
			x.b.Succs = append(x.b.Succs, b)
		}
	}
	for id := range blocks {
		found := false
		for _, b := range f.Blocks {
			if b.ID == id {
				found = true
			}
		}
		if !found {
			return fmt.Errorf("block b%d referenced but not defined", id)
		}
	}
	if len(f.Blocks) == 0 {
		return fmt.Errorf("no blocks")
	}
	f.nextValueID = maxV + 1
	f.nextBlockID = maxB + 1
	f.ParamValues = make([]*Value, len(f.Params))
	for _, v := range f.Blocks[0].Values {
		if v.Op == OpParam && v.AuxInt >= 0 && int(v.AuxInt) < len(f.ParamValues) {
			f.ParamValues[v.AuxInt] = v
		}
	}
	f.ComputeUses()
	return nil
}

// parseValueRest parses "Op [aux] @sym sig... vA vB ; pos" and returns arg IDs.
func parseValueRest(l *lex, v *Value) ([]int, error) {
	opName := l.word()
	op, ok := OpByName(opName)
	if !ok {
		return nil, fmt.Errorf("unknown op %q", opName)
	}
	v.Op = op
	// position comment
	if k := strings.Index(l.s[l.i:], " ; "); k >= 0 {
		v.Pos = ParsePos(l.s[l.i+k+3:])
		l.s = l.s[:l.i+k]
	}
	switch op {
	case OpConst, OpParam, OpICmp, OpFCmp, OpAlloca:
		if err := l.expect('['); err != nil {
			return nil, err
		}
		w := l.word()
		switch op {
		case OpConst:
			if v.Type.IsFloat() {
				f, err := strconv.ParseFloat(w, 64)
				if err != nil {
					return nil, err
				}
				v.AuxFloat = f
			} else {
				n, err := strconv.ParseInt(w, 10, 64)
				if err != nil {
					return nil, err
				}
				v.AuxInt = n
			}
		case OpParam:
			n, err := strconv.ParseInt(w, 10, 64)
			if err != nil {
				return nil, err
			}
			v.AuxInt = n
		case OpICmp, OpFCmp:
			pr, ok := PredByName(w)
			if !ok {
				return nil, fmt.Errorf("unknown predicate %q", w)
			}
			v.AuxInt = int64(pr)
		case OpAlloca:
			n, err := strconv.ParseInt(w, 10, 64)
			if err != nil {
				return nil, err
			}
			v.AuxInt = n
			if err := l.expect(','); err != nil {
				return nil, err
			}
			a, err := strconv.ParseInt(l.word(), 10, 64)
			if err != nil {
				return nil, err
			}
			v.Aux2 = a
		}
		if err := l.expect(']'); err != nil {
			return nil, err
		}
	case OpGlobalAddr, OpFuncAddr:
		w := l.word()
		if !strings.HasPrefix(w, "@") {
			return nil, fmt.Errorf("expected symbol")
		}
		v.Sym = w[1:]
	case OpCall, OpCallInd:
		if op == OpCall {
			w := l.word()
			if !strings.HasPrefix(w, "@") {
				return nil, fmt.Errorf("expected callee symbol")
			}
			v.Sym = w[1:]
		}
		s, err := sigHead(l)
		if err != nil {
			return nil, err
		}
		v.Sig = s
		for !l.eof() {
			save := l.i
			w := l.word()
			if _, isRef := parseRef(w, 'v'); isRef {
				l.i = save
				break
			}
			ok, err := sigAttr(s, w)
			if err != nil {
				return nil, err
			}
			if !ok {
				return nil, fmt.Errorf("unexpected %q in call", w)
			}
		}
	}
	var args []int
	for !l.eof() {
		w := l.word()
		id, ok := parseRef(w, 'v')
		if !ok {
			return nil, fmt.Errorf("bad argument %q", w)
		}
		args = append(args, id)
	}
	return args, nil
}

// ParsePos reads a position as Pos.String prints it: file:line:col with an
// optional " inl=N". Text it can't read becomes a position in a file of
// that name (line 0).
func ParsePos(s string) Pos {
	var p Pos
	if k := strings.LastIndex(s, " inl="); k >= 0 {
		if n, err := strconv.Atoi(s[k+5:]); err == nil {
			p.Inl = int32(n)
			s = s[:k]
		}
	}
	parts := strings.Split(s, ":")
	if len(parts) >= 3 {
		line, err1 := strconv.Atoi(parts[len(parts)-2])
		col, err2 := strconv.Atoi(parts[len(parts)-1])
		if err1 == nil && err2 == nil {
			p.File = FileIndex(strings.Join(parts[:len(parts)-2], ":"))
			p.Line, p.Col = int32(line), int32(col)
			return p
		}
	}
	p.File = FileIndex(s)
	return p
}
