package shader

import (
	"fmt"
	"math"
	"strconv"
	"strings"
)

// EmitMSL compiles m to Metal Shading Language source (MSL 2.0). The
// entry function is m.EntryName().
func EmitMSL(m *Module) (string, error) { return emitText(m, false) }

// EmitHLSL compiles m to HLSL source for shader model 5.0 (D3DCompile with
// target vs_5_0, ps_5_0 or cs_5_0, or dxc). The entry function is
// m.EntryName(). Vertex attributes have the semantic TEXCOORD<location>.
func EmitHLSL(m *Module) (string, error) { return emitText(m, true) }

type textGen struct {
	m      *Module
	hlsl   bool
	out    strings.Builder
	body   *strings.Builder
	ind    int
	pre    []string
	ntmp   int
	conts  [][]Stmt
	names  map[*Var]string
	global map[*Var]string // HLSL: resource parameters of main are globals
	cbuf   map[*Var]string // HLSL: the prefix of a uniform block's cbuffer members
	snames map[*Struct]string
	sorder []*Struct
	used   map[string]bool
	lay    map[*Struct]int // structs that need layout twins: 1 uniform, 2 storage
	fnames map[*Func]string
	main   bool
}

type textErr struct{ error }

func (g *textGen) fail(f string, a ...any) { panic(textErr{fmt.Errorf(f, a...)}) }

func emitText(m *Module, hlsl bool) (src string, err error) {
	g := &textGen{m: m, hlsl: hlsl, names: map[*Var]string{}, global: map[*Var]string{}, cbuf: map[*Var]string{}, snames: map[*Struct]string{},
		used: map[string]bool{}, lay: map[*Struct]int{}, fnames: map[*Func]string{}}
	defer func() {
		if r := recover(); r != nil {
			if e, ok := r.(textErr); ok {
				src, err = "", e
				return
			}
			panic(r)
		}
	}()
	g.generate()
	return g.out.String(), nil
}

var reserved = map[string]bool{}

func init() {
	for _, w := range strings.Fields(`auto bool break case char class const constant constexpr continue default delete
	device do double else enum explicit extern false float for fragment friend goto half if inline int kernel long main
	namespace new operator private protected public register return sampler short signed sizeof static struct switch
	template this thread threadgroup true typedef typename union unsigned using vertex virtual void volatile while
	texture texture2d array vec matrix vector string uniform in out inout line lineadj point triangle triangleadj
	sample centroid linear nointerpolation noperspective precise shared groupshared packoffset cbuffer tbuffer
	technique pass compile discard asm row_major column_major snorm unorm lerp frac saturate mul min max abs
	clamp dot cross length normalize round floor ceil sin cos tan pow exp log sqrt rsqrt step smoothstep all any
	SamplerState Texture2D Buffer RWBuffer StructuredBuffer RWStructuredBuffer metal fmod mix select distance
	reflect transpose atan2 atan asin acos trunc exp2 log2 ddx ddy dfdx dfdy fwidth float2 float3 float4 int2 int3
	int4 uint uint2 uint3 uint4 bool2 bool3 bool4 float4x4 uint8_t uchar ushort ulong as_type`) {
		reserved[w] = true
	}
}

func ident(s string) string {
	s = Sanitize(s)
	if reserved[s] || s == "" || (s[0] >= '0' && s[0] <= '9') || strings.HasPrefix(s, "bi_") || strings.HasPrefix(s, "_") {
		return s + "_"
	}
	return s
}

func (g *textGen) unique(base string) string {
	n := base
	for i := 2; g.used[n]; i++ {
		n = fmt.Sprintf("%s%d", base, i)
	}
	g.used[n] = true
	return n
}

// ---------------------------------------------------------------- types

func (g *textGen) useType(t Type) {
	switch v := t.(type) {
	case *Array:
		g.useType(v.Elem)
	case *Struct:
		if _, ok := g.snames[v]; ok {
			return
		}
		g.snames[v] = "" // in progress
		for _, f := range v.Fields {
			g.useType(f.Type)
		}
		g.snames[v] = g.unique("S_" + Sanitize(v.Name))
		g.sorder = append(g.sorder, v)
	case *Buffer:
		g.useType(v.Elem)
	}
}

func scalarName(k ScalarKind) string { return [...]string{"bool", "int", "uint", "float"}[k] }

func (g *textGen) typeName(t Type) string {
	switch v := t.(type) {
	case *VoidT:
		return "void"
	case *Scalar:
		return scalarName(v.K)
	case *Vector:
		return fmt.Sprintf("%s%d", scalarName(v.Elem.K), v.N)
	case *Matrix:
		return fmt.Sprintf("float%dx%d", v.N, v.N)
	case *Array:
		if g.hlsl {
			g.fail("HLSL has no array values here")
		}
		return fmt.Sprintf("array<%s, %d>", g.typeName(v.Elem), v.N)
	case *Struct:
		g.useType(v)
		return g.snames[v]
	case *Texture:
		if g.hlsl {
			return "Texture2D<float4>"
		}
		return "texture2d<float>"
	case *SamplerT:
		if g.hlsl {
			return "SamplerState"
		}
		return "sampler"
	}
	g.fail("no %s type for %s", g.lang(), t)
	return ""
}

func (g *textGen) lang() string {
	if g.hlsl {
		return "HLSL"
	}
	return "MSL"
}

// decl declares name with type t (HLSL arrays put their size after the name).
func (g *textGen) decl(t Type, name string) string {
	if a, ok := t.(*Array); ok && g.hlsl {
		dims := ""
		for {
			dims += fmt.Sprintf("[%d]", a.N)
			inner, ok := a.Elem.(*Array)
			if !ok {
				return fmt.Sprintf("%s %s%s", g.typeName(a.Elem), name, dims)
			}
			a = inner
		}
	}
	return g.typeName(t) + " " + name
}

// ---------------------------------------------------------------- output

func (g *textGen) line(f string, a ...any) {
	g.body.WriteString(strings.Repeat("    ", g.ind))
	fmt.Fprintf(g.body, f, a...)
	g.body.WriteByte('\n')
}

func (g *textGen) preLine(f string, a ...any) {
	g.pre = append(g.pre, strings.Repeat("    ", g.ind)+fmt.Sprintf(f, a...))
}

func (g *textGen) flush() {
	for _, l := range g.pre {
		g.body.WriteString(l + "\n")
	}
	g.pre = nil
}

func (g *textGen) tmp() string {
	g.ntmp++
	return fmt.Sprintf("bi_t%d", g.ntmp)
}

func (g *textGen) varName(v *Var) string {
	if n, ok := g.global[v]; ok {
		return n
	}
	if n, ok := g.names[v]; ok {
		return n
	}
	n := fmt.Sprintf("%s_%d", ident(v.Name), v.ID)
	g.names[v] = n
	return n
}

// ---------------------------------------------------------------- module

func (g *textGen) generate() {
	m := g.m
	// collect the types every function uses
	var walkT func(t Type)
	walkT = func(t Type) { g.useType(t) }
	for _, p := range m.Params {
		walkT(p.V.T)
		switch p.Kind {
		case PUniform:
			g.lay[p.V.T.(*Struct)] |= 1
		case PStorage:
			if st, ok := p.V.T.(*Buffer).Elem.(*Struct); ok {
				g.lay[st] |= 2
			}
		}
	}
	walkT(m.Out)
	for _, f := range append(append([]*Func(nil), m.Funcs...), m.Main) {
		for _, p := range f.Params {
			walkT(p.T)
		}
		walkT(f.Ret)
		walkStmts(f.Body, func(e Expr) { walkT(e.Type()) }, func(s Stmt) {
			if l, ok := s.(*Local); ok {
				walkT(l.V.T)
			}
		})
	}
	for _, f := range m.Funcs {
		g.fnames[f] = g.unique("f_" + Sanitize(f.Name))
	}
	g.fnames[m.Main] = g.unique(Sanitize(m.Name) + "_body")

	var head strings.Builder
	if g.hlsl {
		fmt.Fprintf(&head, "// HLSL generated by bic from %s (%s stage). Entry point: %s.\n", m.Name, m.Stage, m.EntryName())
	} else {
		fmt.Fprintf(&head, "// MSL generated by bic from %s (%s stage). Entry point: %s.\n", m.Name, m.Stage, m.EntryName())
		head.WriteString("#include <metal_stdlib>\nusing namespace metal;\n")
	}
	g.out.WriteString(head.String())
	// structs
	for _, s := range g.sorder {
		g.out.WriteString("\nstruct " + g.snames[s] + " {\n")
		for _, f := range s.Fields {
			fmt.Fprintf(&g.out, "    %s;\n", g.decl(f.Type, ident(f.Name)))
		}
		g.out.WriteString("};\n")
		if g.hlsl {
			g.hlslMake(s)
		}
	}
	for _, s := range g.sorder {
		if g.lay[s] != 0 && !(g.hlsl && g.lay[s] == 1) {
			g.layoutStruct(s)
		}
	}
	// resources (HLSL globals)
	if g.hlsl {
		g.hlslResources()
	}
	// functions
	for _, f := range m.Funcs {
		g.function(f, false)
	}
	g.function(m.Main, true)
	g.entry()
}

func walkStmts(list []Stmt, fe func(Expr), fs func(Stmt)) {
	var we func(e Expr)
	we = func(e Expr) {
		if e == nil {
			return
		}
		fe(e)
		switch v := e.(type) {
		case *Member:
			we(v.X)
		case *Index:
			we(v.X)
			we(v.I)
		case *Swizzle:
			we(v.X)
		case *Unary:
			we(v.X)
		case *Binary:
			we(v.L)
			we(v.R)
		case *Call:
			for _, a := range v.Args {
				we(a)
			}
		case *Builtin:
			for _, a := range v.Args {
				we(a)
			}
		case *Construct:
			for _, a := range v.Args {
				we(a)
			}
		case *Convert:
			we(v.X)
		case *Select:
			we(v.C)
			we(v.A)
			we(v.B)
		case *BufElem:
			we(v.I)
		}
	}
	var ws func(l []Stmt)
	ws = func(l []Stmt) {
		for _, s := range l {
			fs(s)
			switch v := s.(type) {
			case *Local:
				we(v.Init)
			case *Assign:
				we(v.L)
				we(v.R)
			case *If:
				we(v.C)
				ws(v.Then)
				ws(v.Else)
			case *Loop:
				we(v.C)
				ws(v.Body)
				ws(v.Cont)
			case *Return:
				we(v.X)
			case *Eval:
				we(v.X)
			}
		}
	}
	ws(list)
}

// hlslMake writes make_S, HLSL's stand-in for a struct constructor.
func (g *textGen) hlslMake(s *Struct) {
	n := g.snames[s]
	var ps []string
	for i, f := range s.Fields {
		ps = append(ps, g.decl(f.Type, fmt.Sprintf("a%d", i)))
	}
	fmt.Fprintf(&g.out, "%s make_%s(%s) {\n    %s r;\n", n, n, strings.Join(ps, ", "), n)
	for i, f := range s.Fields {
		fmt.Fprintf(&g.out, "    r.%s = a%d;\n", ident(f.Name), i)
	}
	g.out.WriteString("    return r;\n}\n")
}

// layoutStruct writes S_layout, the struct with S's exact CPU layout (for
// uniform and storage buffers), and the conversions between the two.
func (g *textGen) layoutStruct(s *Struct) {
	n := g.snames[s]
	ln := n + "_layout"
	fmt.Fprintf(&g.out, "\nstruct %s {\n", ln)
	cur, npad := 0, 0
	pad := func(to int) {
		if to <= cur {
			return
		}
		if g.hlsl {
			for ; cur < to; cur += 4 {
				fmt.Fprintf(&g.out, "    uint bi_pad%d;\n", npad)
				npad++
			}
		} else {
			fmt.Fprintf(&g.out, "    char bi_pad%d[%d];\n", npad, to-cur)
			npad++
		}
		cur = to
	}
	for _, f := range s.Fields {
		pad(f.Offset)
		fn := ident(f.Name)
		switch ft := f.Type.(type) {
		case *Vector:
			if g.hlsl {
				fmt.Fprintf(&g.out, "    %s %s;\n", g.typeName(ft), fn)
			} else {
				fmt.Fprintf(&g.out, "    packed_%s %s;\n", g.typeName(ft), fn)
			}
			cur += 4 * ft.N
		case *Matrix:
			fmt.Fprintf(&g.out, "    packed_float4 %s[4];\n", fn)
			cur += 64
		case *Array:
			cols := 1
			if _, ok := ft.Elem.(*Matrix); ok {
				cols = 4
			}
			fmt.Fprintf(&g.out, "    packed_float4 %s[%d];\n", fn, ft.N*cols)
			cur += 16 * ft.N * cols
		default:
			fmt.Fprintf(&g.out, "    %s %s;\n", g.typeName(f.Type), fn)
			cur += 4
		}
	}
	pad(s.Size)
	g.out.WriteString("};\n")
	// conversions
	fmt.Fprintf(&g.out, "%s%s %s_from(%s x) {\n    %s r;\n", g.static(), n, n, ln, n)
	for _, f := range s.Fields {
		fn := ident(f.Name)
		switch ft := f.Type.(type) {
		case *Matrix:
			fmt.Fprintf(&g.out, "    r.%s = float4x4(x.%s[0], x.%s[1], x.%s[2], x.%s[3]);\n", fn, fn, fn, fn, fn)
		case *Array:
			for i := 0; i < ft.N; i++ {
				if _, ok := ft.Elem.(*Matrix); ok {
					fmt.Fprintf(&g.out, "    r.%s[%d] = float4x4(x.%s[%d], x.%s[%d], x.%s[%d], x.%s[%d]);\n", fn, i,
						fn, 4*i, fn, 4*i+1, fn, 4*i+2, fn, 4*i+3)
				} else {
					fmt.Fprintf(&g.out, "    r.%s[%d] = %s(x.%s[%d]);\n", fn, i, g.typeName(ft.Elem), fn, i)
				}
			}
		case *Vector:
			fmt.Fprintf(&g.out, "    r.%s = %s(x.%s);\n", fn, g.typeName(ft), fn)
		default:
			fmt.Fprintf(&g.out, "    r.%s = x.%s;\n", fn, fn)
		}
	}
	g.out.WriteString("    return r;\n}\n")
	if g.lay[s]&2 == 0 {
		return // uniform blocks are only read
	}
	fmt.Fprintf(&g.out, "%s%s %s_to(%s x) {\n    %s r;\n", g.static(), ln, n, n, ln)
	for i := 0; i < npad && g.hlsl; i++ {
		fmt.Fprintf(&g.out, "    r.bi_pad%d = 0u;\n", i)
	}
	for _, f := range s.Fields {
		fn := ident(f.Name)
		switch f.Type.(type) {
		case *Matrix, *Array:
			g.fail("%s: a %s in a storage buffer element", s.Name, f.Type)
		default:
			fmt.Fprintf(&g.out, "    r.%s = x.%s;\n", fn, fn)
		}
	}
	g.out.WriteString("    return r;\n}\n")
}

func (g *textGen) static() string {
	if g.hlsl {
		return ""
	}
	return "static "
}

func packoffset(off int) string {
	c := off / 16
	comp := (off % 16) / 4
	if comp == 0 {
		return fmt.Sprintf("c%d", c)
	}
	return fmt.Sprintf("c%d.%c", c, "xyzw"[comp])
}

func (g *textGen) hlslResources() {
	m := g.m
	g.out.WriteString("\n")
	for _, p := range m.Params {
		v := p.V
		b := p.Binding
		name := g.unique(ident(v.Name))
		switch p.Kind {
		case PUniform:
			st := v.T.(*Struct)
			fmt.Fprintf(&g.out, "cbuffer %s_block : register(b%d) {\n", name, b.HLSL)
			for _, f := range st.Fields {
				t := g.decl(f.Type, name+"_"+ident(f.Name))
				if isMatrixish(f.Type) {
					t = "column_major " + t
				}
				fmt.Fprintf(&g.out, "    %s : packoffset(%s);\n", t, packoffset(f.Offset))
			}
			g.out.WriteString("};\n")
			g.cbuf[v] = name
		case PTexture:
			fmt.Fprintf(&g.out, "Texture2D<float4> %s : register(t%d);\n", name, b.HLSL)
			g.global[v] = name
		case PSampler:
			fmt.Fprintf(&g.out, "SamplerState %s : register(s%d);\n", name, b.HLSL)
			g.global[v] = name
		case PStorage:
			bt := v.T.(*Buffer)
			el := g.storageElem(bt)
			if bt.ReadOnly {
				fmt.Fprintf(&g.out, "StructuredBuffer<%s> %s : register(t%d);\n", el, name, b.HLSL)
			} else {
				fmt.Fprintf(&g.out, "RWStructuredBuffer<%s> %s : register(u%d);\n", el, name, b.HLSL)
			}
			g.global[v] = name
		}
	}
}

func isMatrixish(t Type) bool {
	switch v := t.(type) {
	case *Matrix:
		return true
	case *Array:
		return isMatrixish(v.Elem)
	}
	return false
}

func (g *textGen) storageElem(bt *Buffer) string {
	if st, ok := bt.Elem.(*Struct); ok {
		return g.snames[st] + "_layout"
	}
	return g.typeName(bt.Elem)
}

// ---------------------------------------------------------------- functions

func (g *textGen) params(f *Func, main bool) string {
	var ps []string
	for _, p := range f.Params {
		if main && g.hlsl && IsResource(p.T) {
			continue // a global
		}
		if bt, ok := p.T.(*Buffer); ok {
			q := "device "
			if bt.ReadOnly {
				q = "const device "
			}
			ps = append(ps, fmt.Sprintf("%s%s* %s", q, g.storageElem(bt), g.varName(p)))
			continue
		}
		ps = append(ps, g.decl(p.T, g.varName(p)))
	}
	return strings.Join(ps, ", ")
}

func (g *textGen) function(f *Func, main bool) {
	var b strings.Builder
	g.body = &b
	g.main = main
	g.ind = 1
	for _, p := range f.Params {
		g.varName(p)
	}
	g.stmts(f.Body)
	if _, ok := f.Ret.(*Array); ok && g.hlsl {
		g.fail("HLSL functions can't return arrays (%s returns %s)", f.Name, f.Ret)
	}
	fmt.Fprintf(&g.out, "\n%s%s %s(%s) {\n", g.static(), g.typeName(f.Ret), g.fnames[f], g.params(f, main))
	g.out.WriteString(b.String())
	g.out.WriteString("}\n")
	g.body = nil
}

// ---------------------------------------------------------------- statements

func (g *textGen) stmts(list []Stmt) {
	for _, s := range list {
		g.stmt(s)
	}
}

func (g *textGen) block(list []Stmt) {
	g.ind++
	g.stmts(list)
	g.ind--
}

func (g *textGen) stmt(st Stmt) {
	switch v := st.(type) {
	case *Local:
		n := g.varName(v.V)
		if v.Init == nil {
			g.line("%s;", g.decl(v.V.T, n))
			return
		}
		if c, ok := v.Init.(*Construct); ok && g.hlsl {
			if _, isA := c.T.(*Array); isA {
				init := g.arrayInit(c)
				g.flush()
				g.line("%s = %s;", g.decl(v.V.T, n), init)
				return
			}
		}
		x := g.expr(v.Init)
		g.flush()
		g.line("%s = %s;", g.decl(v.V.T, n), x)
	case *Assign:
		r := g.expr(v.R)
		l := g.place(v.L, true, r)
		g.flush()
		g.line("%s", l)
	case *Eval:
		x := g.expr(v.X)
		g.flush()
		g.line("%s;", x)
	case *If:
		c := g.expr(v.C)
		g.flush()
		g.line("if (%s) {", c)
		g.block(v.Then)
		if len(v.Else) > 0 {
			g.line("} else {")
			g.block(v.Else)
		}
		g.line("}")
	case *Loop:
		g.line("for (;;) {")
		g.ind++
		if v.C != nil {
			c := g.expr(v.C)
			g.flush()
			g.line("if (!(%s)) { break; }", c)
		}
		g.conts = append(g.conts, v.Cont)
		g.stmts(v.Body)
		g.conts = g.conts[:len(g.conts)-1]
		g.stmts(v.Cont)
		g.ind--
		g.line("}")
	case *Break:
		g.line("break;")
	case *Continue:
		g.stmts(g.conts[len(g.conts)-1])
		g.line("continue;")
	case *Return:
		if v.X == nil {
			g.line("return;")
			return
		}
		x := g.expr(v.X)
		g.flush()
		g.line("return %s;", x)
	case *Discard:
		if g.hlsl {
			g.line("discard;")
		} else {
			g.line("discard_fragment();")
		}
	default:
		g.fail("statement %T", st)
	}
}

// place renders the place e; with assign set, it renders the assignment
// of the rendered value r to it.
func (g *textGen) place(e Expr, assign bool, r string) string {
	if be, ok := rootBuf(e); ok && assign {
		// writes into a storage buffer element go through its layout
		if _, whole := e.(*BufElem); whole {
			if st, isS := be.Type().(*Struct); isS {
				return fmt.Sprintf("%s = %s_to(%s);", g.bufElem(be), g.snames[st], r)
			}
		}
	}
	return g.lvalue(e) + " = " + r + ";"
}

func rootBuf(e Expr) (*BufElem, bool) {
	switch v := e.(type) {
	case *BufElem:
		return v, true
	case *Member:
		return rootBuf(v.X)
	case *Index:
		return rootBuf(v.X)
	}
	return nil, false
}

func (g *textGen) lvalue(e Expr) string {
	switch v := e.(type) {
	case *Ref:
		return g.varName(v.V)
	case *BufElem:
		return g.bufElem(v)
	case *Member, *Index:
		if g.hlsl {
			if s, ok := g.matElem(e, true); ok {
				return s
			}
		}
		return g.access(e, true)
	}
	g.fail("%T is not a place", e)
	return ""
}

func (g *textGen) bufElem(v *BufElem) string {
	return fmt.Sprintf("%s[%s]", g.varName(v.Buf), g.expr(v.I))
}

// access renders a member or element access, as a place or a value.
func (g *textGen) access(e Expr, place bool) string {
	var x Expr
	var idx string
	switch v := e.(type) {
	case *Member:
		x = v.X
		idx = strconv.Itoa(v.I)
		if st, ok := x.Type().(*Struct); ok {
			return g.sub(x, place) + "." + ident(st.Fields[v.I].Name)
		}
		if _, ok := x.Type().(*Vector); ok {
			return g.sub(x, place) + "." + string("xyzw"[v.I])
		}
	case *Index:
		x = v.X
		idx = g.expr(v.I)
		if _, ok := x.Type().(*Matrix); !ok {
			return g.sub(x, place) + "[" + idx + "]"
		}
	}
	// x is a matrix: e is a column
	if !g.hlsl {
		return g.sub(x, place) + "[" + idx + "]"
	}
	if place {
		g.fail("HLSL: assigning a whole matrix column")
	}
	return "transpose(" + g.expr(x) + ")[" + idx + "]"
}

// sub renders the base of an access.
func (g *textGen) sub(x Expr, place bool) string {
	if place {
		return g.lvalue(x)
	}
	return g.expr(x)
}

// matElem renders element (col, row) of a matrix access chain, which HLSL
// writes as m[row][col].
func (g *textGen) matElem(e Expr, place bool) (string, bool) {
	var outer Expr
	var row string
	switch v := e.(type) {
	case *Member:
		outer, row = v.X, strconv.Itoa(v.I)
	case *Index:
		outer, row = v.X, g.expr(v.I)
	default:
		return "", false
	}
	if _, ok := outer.Type().(*Vector); !ok {
		return "", false
	}
	var m Expr
	var col string
	switch v := outer.(type) {
	case *Member:
		m, col = v.X, strconv.Itoa(v.I)
	case *Index:
		m, col = v.X, g.expr(v.I)
	default:
		return "", false
	}
	if _, ok := m.Type().(*Matrix); !ok {
		return "", false
	}
	return fmt.Sprintf("%s[%s][%s]", g.sub(m, place), row, col), true
}

// ---------------------------------------------------------------- expressions

// pure reports whether evaluating e can't fail or have effects, so HLSL
// may evaluate it eagerly.
func pure(e Expr) bool {
	ok := true
	walkStmts([]Stmt{&Eval{X: e}}, func(x Expr) {
		switch x.(type) {
		case *Call, *Index, *BufElem:
			ok = false
		}
	}, func(Stmt) {})
	return ok
}

func (g *textGen) expr(e Expr) string {
	switch v := e.(type) {
	case *Const:
		return g.constant(v)
	case *Ref:
		if IsResource(v.V.T) || v.V.T == nil {
			return g.varName(v.V)
		}
		return g.varName(v.V)
	case *BufElem:
		s := g.bufElem(v)
		if st, ok := v.Type().(*Struct); ok {
			return fmt.Sprintf("%s_from(%s)", g.snames[st], s)
		}
		return s
	case *Member, *Index:
		if g.hlsl {
			if s, ok := g.matElem(e, false); ok {
				return s
			}
		}
		s := g.access(e, false)
		if _, ok := rootBuf(e); ok && !g.hlsl {
			if vt, isV := e.Type().(*Vector); isV {
				return fmt.Sprintf("%s(%s)", g.typeName(vt), s) // from a packed vector
			}
		}
		return s
	case *Swizzle:
		var c strings.Builder
		for _, i := range v.Comps {
			c.WriteByte("xyzw"[i])
		}
		return "(" + g.expr(v.X) + ")." + c.String()
	case *Unary:
		return "(" + v.Op + g.expr(v.X) + ")"
	case *Binary:
		return g.binary(v)
	case *Call:
		var args []string
		for _, a := range v.Args {
			args = append(args, g.expr(a))
		}
		return g.fnames[v.F] + "(" + strings.Join(args, ", ") + ")"
	case *Builtin:
		return g.builtin(v)
	case *Construct:
		return g.construct(v)
	case *Convert:
		if g.hlsl {
			return "((" + g.typeName(v.T) + ")(" + g.expr(v.X) + "))"
		}
		return g.typeName(v.T) + "(" + g.expr(v.X) + ")"
	case *Select:
		c := g.expr(v.C)
		if !g.hlsl || (pure(v.A) && pure(v.B)) {
			return "(" + c + " ? " + g.expr(v.A) + " : " + g.expr(v.B) + ")"
		}
		return g.hoistIf(v.Type(), c, v.A, v.B)
	}
	g.fail("expression %T", e)
	return ""
}

// hoistIf evaluates c ? a : b as statements (HLSL evaluates both sides of ?:).
func (g *textGen) hoistIf(t Type, c string, a, b Expr) string {
	t0 := g.tmp()
	g.preLine("%s;", g.decl(t, t0))
	g.preLine("if (%s) {", c)
	for _, side := range []Expr{a, b} {
		saved := g.pre
		g.pre = nil
		g.ind++
		x := g.expr(side)
		g.preLine("%s = %s;", t0, x)
		g.ind--
		inner := g.pre
		g.pre = append(saved, inner...)
		if side == a {
			g.preLine("} else {")
		}
	}
	g.preLine("}")
	return t0
}

func (g *textGen) constant(c *Const) string {
	switch c.T.K {
	case Bool:
		if c.Bits != 0 {
			return "true"
		}
		return "false"
	case Int:
		i := int32(c.Bits)
		if i == math.MinInt32 {
			return "(-2147483647 - 1)"
		}
		if i < 0 {
			return fmt.Sprintf("(%d)", i)
		}
		return strconv.Itoa(int(i))
	case Uint:
		return fmt.Sprintf("%du", c.Bits)
	}
	f := math.Float32frombits(c.Bits)
	if math.IsInf(float64(f), 0) || math.IsNaN(float64(f)) {
		if g.hlsl {
			return fmt.Sprintf("asfloat(0x%08xu)", c.Bits)
		}
		return fmt.Sprintf("as_type<float>(0x%08xu)", c.Bits)
	}
	s := strconv.FormatFloat(float64(f), 'g', -1, 32)
	if !strings.ContainsAny(s, ".eEn") {
		s += ".0"
	}
	if f < 0 {
		return "(" + s + ")"
	}
	return s
}

func (g *textGen) binary(v *Binary) string {
	op := v.Op
	sc := ScalarOf(v.L.Type())
	if _, ok := v.L.Type().(*Matrix); ok && op == "*" {
		if g.hlsl {
			return "mul(" + g.expr(v.L) + ", " + g.expr(v.R) + ")"
		}
	}
	if (op == "&&" || op == "||") && g.hlsl && !pure(v.R) {
		l := g.expr(v.L)
		if op == "&&" {
			return g.hoistIf(TBool, l, v.R, &Const{T: TBool, Bits: 0})
		}
		return g.hoistIf(TBool, l, &Const{T: TBool, Bits: 1}, v.R)
	}
	if sc != nil && sc.K == Bool {
		switch op {
		case "&":
			op = "&&"
		case "|":
			op = "||"
		case "^":
			op = "!="
		}
	}
	if op == "%" && sc != nil && sc.K == Float {
		return "fmod(" + g.expr(v.L) + ", " + g.expr(v.R) + ")"
	}
	return "(" + g.expr(v.L) + " " + op + " " + g.expr(v.R) + ")"
}

func (g *textGen) construct(v *Construct) string {
	var args []string
	for _, a := range v.Args {
		args = append(args, g.expr(a))
	}
	switch t := v.T.(type) {
	case *Vector:
		if len(v.Args) == 1 {
			if _, ok := v.Args[0].Type().(*Scalar); ok && g.hlsl {
				return "((" + g.typeName(t) + ")(" + args[0] + "))"
			}
		}
		return g.typeName(t) + "(" + strings.Join(args, ", ") + ")"
	case *Matrix:
		if len(args) != t.N {
			g.fail("a matrix is built from %d columns", t.N)
		}
		if g.hlsl {
			return "transpose(float4x4(" + strings.Join(args, ", ") + "))"
		}
		return "float4x4(" + strings.Join(args, ", ") + ")"
	case *Struct:
		if g.hlsl {
			return "make_" + g.typeName(t) + "(" + strings.Join(args, ", ") + ")"
		}
		return g.typeName(t) + "{" + strings.Join(args, ", ") + "}"
	case *Array:
		if g.hlsl {
			t0 := g.tmp()
			g.preLine("%s = %s;", g.decl(t, t0), g.arrayInitArgs(args))
			return t0
		}
		return g.typeName(t) + "{" + strings.Join(args, ", ") + "}"
	}
	g.fail("construct %s", v.T)
	return ""
}

func (g *textGen) arrayInit(c *Construct) string {
	var args []string
	for _, a := range c.Args {
		args = append(args, g.expr(a))
	}
	return g.arrayInitArgs(args)
}

func (g *textGen) arrayInitArgs(args []string) string { return "{" + strings.Join(args, ", ") + "}" }

func (g *textGen) builtin(v *Builtin) string {
	var args []string
	if v.Op != BTexSize {
		for _, a := range v.Args {
			args = append(args, g.expr(a))
		}
	}
	call := func(n string) string { return n + "(" + strings.Join(args, ", ") + ")" }
	frag := g.m.Stage == Fragment
	switch v.Op {
	case BAbs:
		if ScalarOf(v.Args[0].Type()).K == Uint {
			return args[0]
		}
	case BMix:
		if g.hlsl {
			return call("lerp")
		}
	case BFract:
		if g.hlsl {
			return call("frac")
		}
	case BInverseSqrt:
		return call("rsqrt")
	case BDdx:
		if !g.hlsl {
			return call("dfdx")
		}
	case BDdy:
		if !g.hlsl {
			return call("dfdy")
		}
	case BSample:
		if g.hlsl {
			if frag {
				return fmt.Sprintf("%s.Sample(%s, %s)", args[0], args[1], args[2])
			}
			return fmt.Sprintf("%s.SampleLevel(%s, %s, 0.0)", args[0], args[1], args[2])
		}
		if frag {
			return fmt.Sprintf("%s.sample(%s, %s)", args[0], args[1], args[2])
		}
		return fmt.Sprintf("%s.sample(%s, %s, level(0.0))", args[0], args[1], args[2])
	case BSampleLevel:
		if g.hlsl {
			return fmt.Sprintf("%s.SampleLevel(%s, %s, %s)", args[0], args[1], args[2], args[3])
		}
		return fmt.Sprintf("%s.sample(%s, %s, level(%s))", args[0], args[1], args[2], args[3])
	case BLoad:
		if g.hlsl {
			return fmt.Sprintf("%s.Load(int3(%s, 0))", args[0], args[1])
		}
		return fmt.Sprintf("%s.read(uint2(%s))", args[0], args[1])
	case BTexSize:
		t := g.expr(v.Args[0])
		if g.hlsl {
			w, h := g.tmp(), g.tmp()
			g.preLine("uint %s, %s;", w, h)
			g.preLine("%s.GetDimensions(%s, %s);", t, w, h)
			return fmt.Sprintf("int2(int(%s), int(%s))", w, h)
		}
		return fmt.Sprintf("int2(int(%s.get_width()), int(%s.get_height()))", t, t)
	}
	return call(v.Op.String())
}

// ---------------------------------------------------------------- entry point

// builtinInfo is each system value's HLSL semantic, MSL attribute and
// type in both languages.
var builtinInfo = map[BuiltinVar][3]string{
	BVertexIndex:   {"SV_VertexID", "[[vertex_id]]", "uint"},
	BInstanceIndex: {"SV_InstanceID", "[[instance_id]]", "uint"},
	BFrontFacing:   {"SV_IsFrontFace", "[[front_facing]]", "bool"},
	BGlobalID:      {"SV_DispatchThreadID", "[[thread_position_in_grid]]", "uint3"},
	BLocalID:       {"SV_GroupThreadID", "[[thread_position_in_threadgroup]]", "uint3"},
	BGroupID:       {"SV_GroupID", "[[threadgroup_position_in_grid]]", "uint3"},
	BLocalIndex:    {"SV_GroupIndex", "[[thread_index_in_threadgroup]]", "uint"},
}

func (g *textGen) entry() {
	m := g.m
	var b strings.Builder
	g.body = &b
	g.ind = 1
	en := m.EntryName()
	inName, outName := g.unique(en+"_in"), g.unique(en+"_out")
	var inFields, params, args []string
	semantic := func(hl, ms string) string {
		if g.hlsl {
			return " : " + hl
		}
		return " " + ms
	}
	loc := 0
	for _, p := range m.Params {
		v := p.V
		pn := g.varName(v)
		switch p.Kind {
		case PVertex:
			st := v.T.(*Struct)
			var parts []string
			for _, f := range st.Fields {
				fn := fmt.Sprintf("a%d", loc)
				inFields = append(inFields, g.decl(f.Type, fn)+semantic(fmt.Sprintf("TEXCOORD%d", loc), fmt.Sprintf("[[attribute(%d)]]", loc)))
				parts = append(parts, "bi_in."+fn)
				loc++
			}
			g.line("%s = %s;", g.decl(st, pn), g.structOf(st, parts))
			args = append(args, pn)
		case PVaryings:
			st := v.T.(*Struct)
			fields, parts := g.varyings(st, "bi_in", false)
			inFields = append(inFields, fields...)
			g.line("%s = %s;", g.decl(st, pn), g.structOf(st, parts))
			args = append(args, pn)
		case PUniform:
			st := v.T.(*Struct)
			if g.hlsl {
				var parts []string
				for _, f := range st.Fields {
					parts = append(parts, g.cbuf[v]+"_"+ident(f.Name))
				}
				g.line("%s = %s;", g.decl(st, pn), g.structOf(st, parts))
				args = append(args, pn)
			} else {
				params = append(params, fmt.Sprintf("constant %s_layout& %s_block [[buffer(%d)]]", g.snames[st], pn, p.Binding.Metal))
				args = append(args, fmt.Sprintf("%s_from(%s_block)", g.snames[st], pn))
			}
		case PTexture:
			if !g.hlsl {
				params = append(params, fmt.Sprintf("texture2d<float> %s [[texture(%d)]]", pn, p.Binding.Metal))
				args = append(args, pn)
			}
		case PSampler:
			if !g.hlsl {
				params = append(params, fmt.Sprintf("sampler %s [[sampler(%d)]]", pn, p.Binding.Metal))
				args = append(args, pn)
			}
		case PStorage:
			if !g.hlsl {
				bt := v.T.(*Buffer)
				q := "device"
				if bt.ReadOnly {
					q = "const device"
				}
				params = append(params, fmt.Sprintf("%s %s* %s [[buffer(%d)]]", q, g.storageElem(bt), pn, p.Binding.Metal))
				args = append(args, pn)
			}
		case PBuiltin:
			info := builtinInfo[p.Builtin]
			hl, ms, t := info[0], info[1], info[2]
			raw := "bi_" + Sanitize(p.Builtin.String())
			conv := g.typeName(BuiltinVarType(p.Builtin))
			src := raw
			if m.Stage == Compute || !g.hlsl {
				params = append(params, t+" "+raw+semantic(hl, ms))
			} else {
				inFields = append(inFields, t+" "+raw+semantic(hl, ms))
				src = "bi_in." + raw
			}
			if g.hlsl {
				args = append(args, "(("+conv+")("+src+"))")
			} else {
				args = append(args, conv+"("+src+")")
			}
		}
	}
	// outputs
	var outFields []string
	result := ""
	switch out := m.Out.(type) {
	case *Struct:
		if m.Stage == Vertex {
			fields, _ := g.varyings(out, "", true)
			outFields = fields
		} else {
			n := 0
			for _, f := range out.Fields {
				if f.Depth {
					outFields = append(outFields, "float "+ident(f.Name)+semantic("SV_Depth", "[[depth(any)]]"))
					continue
				}
				outFields = append(outFields, g.decl(f.Type, ident(f.Name))+semantic(fmt.Sprintf("SV_Target%d", n), fmt.Sprintf("[[color(%d)]]", n)))
				n++
			}
		}
		result = outName
	case *Vector:
		result = "float4"
	default:
		result = "void"
	}
	call := fmt.Sprintf("%s(%s)", g.fnames[m.Main], strings.Join(args, ", "))
	switch out := m.Out.(type) {
	case *Struct:
		g.line("%s = %s;", g.decl(out, "r"), call)
		g.line("%s o;", outName)
		for _, f := range out.Fields {
			g.line("o.%s = r.%s;", ident(f.Name), ident(f.Name))
		}
		g.line("return o;")
	case *Vector:
		g.line("return %s;", call)
	default:
		g.line("%s;", call)
	}
	// declarations
	if len(inFields) > 0 {
		fmt.Fprintf(&g.out, "\nstruct %s {\n", inName)
		for _, f := range inFields {
			fmt.Fprintf(&g.out, "    %s;\n", f)
		}
		g.out.WriteString("};\n")
	}
	if len(outFields) > 0 {
		fmt.Fprintf(&g.out, "\nstruct %s {\n", outName)
		for _, f := range outFields {
			fmt.Fprintf(&g.out, "    %s;\n", f)
		}
		g.out.WriteString("};\n")
	}
	var all []string
	if len(inFields) > 0 {
		if g.hlsl {
			all = append(all, inName+" bi_in")
		} else {
			all = append(all, inName+" bi_in [[stage_in]]")
		}
	}
	all = append(all, params...)
	g.out.WriteString("\n")
	ret := result
	if g.hlsl {
		if m.Stage == Compute {
			w := m.Workgroup
			fmt.Fprintf(&g.out, "[numthreads(%d, %d, %d)]\n", w[0], w[1], w[2])
		}
		if _, ok := m.Out.(*Vector); ok {
			fmt.Fprintf(&g.out, "%s %s(%s) : SV_Target0 {\n", ret, en, strings.Join(all, ", "))
		} else {
			fmt.Fprintf(&g.out, "%s %s(%s) {\n", ret, en, strings.Join(all, ", "))
		}
	} else {
		kw := map[Stage]string{Vertex: "vertex", Fragment: "fragment", Compute: "kernel"}[m.Stage]
		fmt.Fprintf(&g.out, "%s %s %s(%s) {\n", kw, ret, en, strings.Join(all, ", "))
	}
	g.out.WriteString(b.String())
	g.out.WriteString("}\n")
}

// varyings returns the interface fields of a varyings struct and, for
// inputs, the expressions that read them from prefix.
func (g *textGen) varyings(st *Struct, prefix string, out bool) ([]string, []string) {
	var fields, parts []string
	n := 0
	for _, f := range st.Fields {
		fn := ident(f.Name)
		var sem string
		if f.Position {
			if g.hlsl {
				sem = " : SV_Position"
			} else {
				sem = " [[position]]"
			}
		} else {
			flat := f.Flat || isIntTyped(f.Type)
			if g.hlsl {
				sem = fmt.Sprintf(" : TEXCOORD%d", n)
				if flat {
					fn = "nointerpolation " + g.typeName(f.Type) + " " + fn
				}
			} else {
				sem = fmt.Sprintf(" [[user(locn%d)", n)
				if flat {
					sem += ", flat"
				}
				sem += "]]"
			}
			n++
		}
		if strings.HasPrefix(fn, "nointerpolation ") {
			fields = append(fields, fn+sem)
		} else {
			fields = append(fields, g.decl(f.Type, fn)+sem)
		}
		parts = append(parts, prefix+"."+ident(f.Name))
	}
	return fields, parts
}

func (g *textGen) structOf(st *Struct, parts []string) string {
	if g.hlsl {
		return "make_" + g.snames[st] + "(" + strings.Join(parts, ", ") + ")"
	}
	return g.snames[st] + "{" + strings.Join(parts, ", ") + "}"
}
