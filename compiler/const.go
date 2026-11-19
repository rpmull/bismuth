package compiler

import (
	"math"
	"strings"
)

type ConstKind int

const (
	CInt ConstKind = iota
	CFloat
	CBool
	CStr
	CChar
	// CAgg is a struct value whose fields are all constants
	// (const RED = Color { r: 230, g: 41, b: 55, a: 255 }). X is the checked
	// literal, which every use lowers in place.
	CAgg
)

type ConstVal struct {
	Kind ConstKind
	I    int64
	U    bool // value is an unsigned 64-bit quantity stored in I
	F    float64
	B    bool
	S    string
	X    *StructLit // CAgg
}

func (v *ConstVal) asFloat() float64 {
	if v.Kind == CFloat {
		return v.F
	}
	if v.U {
		return float64(uint64(v.I))
	}
	return float64(v.I)
}

// constOf evaluates (once) the value and type of a const symbol.
func (c *Checker) constOf(s *Symbol) *ConstVal {
	if s.Const != nil || s.ConstDecl == nil {
		return s.Const
	}
	cd := s.ConstDecl
	if s.Type == Type(tNever) {
		c.errf(cd.Pos, "constant %s depends on itself", cd.Name)
		return nil
	}
	s.Type = tNever // cycle marker
	saveMod, saveScope, saveEnv, saveCur := c.mod, c.scope, c.env, c.cur
	c.mod, c.scope, c.env, c.cur = cd.Mod, nil, nil, nil
	defer func() { c.mod, c.scope, c.env, c.cur = saveMod, saveScope, saveEnv, saveCur }()
	var want Type
	if cd.Type != nil {
		want = c.resolveType(cd.Type)
	}
	t := c.check(cd.X, want)
	if want != nil {
		c.coerce(cd.X, want, false)
		t = want
	}
	v, ok := c.constEval(cd.X)
	if !ok {
		c.errf(cd.X.P(), "const %s must be a compile-time constant", cd.Name)
		s.Type = tVoid
		return nil
	}
	if want == nil && (t == Type(tUInt) || t == Type(tUFlt)) {
		s.Untyped = true
	}
	if t == Type(tUInt) {
		t = tI64
	} else if t == Type(tUFlt) {
		t = tF32
	}
	s.Type = t
	s.Const = v
	return v
}

// constEval folds e to a constant if possible. e must already be checked
// for nodes that need type info (sizeof, consts).
func (c *Checker) constEval(e Expr) (*ConstVal, bool) {
	switch v := e.(type) {
	case *IntLit:
		return &ConstVal{Kind: CInt, I: int64(v.Val), U: v.Val > math.MaxInt64}, true
	case *FloatLit:
		return &ConstVal{Kind: CFloat, F: v.Val}, true
	case *BoolLit:
		return &ConstVal{Kind: CBool, B: v.Val}, true
	case *CharLit:
		return &ConstVal{Kind: CChar, I: int64(v.Val)}, true
	case *StrLit:
		var sb strings.Builder
		for _, p := range v.Parts {
			if p.X != nil {
				return nil, false
			}
			sb.WriteString(p.Lit)
		}
		return &ConstVal{Kind: CStr, S: sb.String()}, true
	case *Paren:
		return c.constEval(v.X)
	case *StructLit:
		if _, ok := v.ST.(*StructT); !ok || v.New || v.Final == nil {
			return nil, false
		}
		for _, f := range v.Final {
			if f == nil {
				return nil, false
			}
			if _, ok := c.constEval(f); !ok {
				return nil, false
			}
		}
		return &ConstVal{Kind: CAgg, X: v}, true
	case *SizeofExpr:
		if v.T == nil {
			c.check(v, nil)
		}
		return &ConstVal{Kind: CInt, I: v.Val}, v.Val >= 0
	case *OffsetofExpr:
		if v.T == nil {
			c.check(v, nil)
		}
		return &ConstVal{Kind: CInt, I: v.Val}, v.Val >= 0
	case *Ident:
		var s *Symbol
		if v.Sym != nil {
			s = v.Sym
		} else {
			s = c.curScope().lookup(v.Name)
		}
		if s != nil && s.Kind == SConst {
			cv := c.constOf(s)
			return cv, cv != nil
		}
		return nil, false
	case *Member:
		if v.Sym != nil && v.Sym.Kind == SConst {
			cv := c.constOf(v.Sym)
			return cv, cv != nil
		}
		if v.CSym != nil && v.CSym.HasConst {
			return v.CSym.Const, true
		}
		if v.Kind == MStatic && v.Builtin != "" {
			// u8.max etc.
			if v.T != nil {
				if cv, ok := c.builtinTypeConst(v); ok {
					return cv, true
				}
			}
		}
		return nil, false
	case *Unary:
		x, ok := c.constEval(v.X)
		if !ok {
			return nil, false
		}
		switch v.Op {
		case "-":
			if x.Kind == CInt {
				return &ConstVal{Kind: CInt, I: -x.I}, true
			}
			if x.Kind == CFloat {
				return &ConstVal{Kind: CFloat, F: -x.F}, true
			}
		case "!":
			if x.Kind == CBool {
				return &ConstVal{Kind: CBool, B: !x.B}, true
			}
		case "~":
			if x.Kind == CInt {
				return &ConstVal{Kind: CInt, I: ^x.I}, true
			}
		}
		return nil, false
	case *Binary:
		l, ok1 := c.constEval(v.L)
		r, ok2 := c.constEval(v.R)
		if !ok1 || !ok2 || l.Kind == CAgg || r.Kind == CAgg {
			return nil, false
		}
		return constBinary(v.Op, l, r)
	case *Ternary:
		cv, ok := c.constEval(v.C)
		if !ok || cv.Kind != CBool {
			return nil, false
		}
		if cv.B {
			return c.constEval(v.A)
		}
		return c.constEval(v.B)
	case *Call:
		// explicit numeric conversions of constants: f32(3), u8(200)
		if v.Kind == CConvert && len(v.Args) == 1 {
			x, ok := c.constEval(v.Args[0].X)
			if !ok {
				return nil, false
			}
			if isFloat(v.ConvTo) {
				return &ConstVal{Kind: CFloat, F: x.asFloat()}, true
			}
			if isInt(v.ConvTo) {
				if x.Kind == CFloat {
					return &ConstVal{Kind: CInt, I: int64(x.F)}, true
				}
				return &ConstVal{Kind: CInt, I: x.I, U: x.U}, true
			}
		}
	}
	return nil, false
}

func constBinary(op string, l, r *ConstVal) (*ConstVal, bool) {
	if l.Kind == CStr && r.Kind == CStr {
		switch op {
		case "==":
			return &ConstVal{Kind: CBool, B: l.S == r.S}, true
		case "!=":
			return &ConstVal{Kind: CBool, B: l.S != r.S}, true
		}
		return nil, false
	}
	if l.Kind == CBool && r.Kind == CBool {
		switch op {
		case "&&":
			return &ConstVal{Kind: CBool, B: l.B && r.B}, true
		case "||":
			return &ConstVal{Kind: CBool, B: l.B || r.B}, true
		case "==":
			return &ConstVal{Kind: CBool, B: l.B == r.B}, true
		case "!=":
			return &ConstVal{Kind: CBool, B: l.B != r.B}, true
		}
		return nil, false
	}
	if l.Kind == CFloat || r.Kind == CFloat {
		a, b := l.asFloat(), r.asFloat()
		switch op {
		case "+":
			return &ConstVal{Kind: CFloat, F: a + b}, true
		case "-":
			return &ConstVal{Kind: CFloat, F: a - b}, true
		case "*":
			return &ConstVal{Kind: CFloat, F: a * b}, true
		case "/":
			return &ConstVal{Kind: CFloat, F: a / b}, true
		case "==":
			return &ConstVal{Kind: CBool, B: a == b}, true
		case "!=":
			return &ConstVal{Kind: CBool, B: a != b}, true
		case "<":
			return &ConstVal{Kind: CBool, B: a < b}, true
		case "<=":
			return &ConstVal{Kind: CBool, B: a <= b}, true
		case ">":
			return &ConstVal{Kind: CBool, B: a > b}, true
		case ">=":
			return &ConstVal{Kind: CBool, B: a >= b}, true
		}
		return nil, false
	}
	a, b := l.I, r.I
	switch op {
	case "+":
		return &ConstVal{Kind: CInt, I: a + b}, true
	case "-":
		return &ConstVal{Kind: CInt, I: a - b}, true
	case "*":
		return &ConstVal{Kind: CInt, I: a * b}, true
	case "/":
		if b == 0 {
			return nil, false
		}
		return &ConstVal{Kind: CInt, I: a / b}, true
	case "%":
		if b == 0 {
			return nil, false
		}
		return &ConstVal{Kind: CInt, I: a % b}, true
	case "&":
		return &ConstVal{Kind: CInt, I: a & b}, true
	case "|":
		return &ConstVal{Kind: CInt, I: a | b}, true
	case "^":
		return &ConstVal{Kind: CInt, I: a ^ b}, true
	case "<<":
		return &ConstVal{Kind: CInt, I: a << uint(b)}, true
	case ">>":
		return &ConstVal{Kind: CInt, I: a >> uint(b)}, true
	case "==":
		return &ConstVal{Kind: CBool, B: a == b}, true
	case "!=":
		return &ConstVal{Kind: CBool, B: a != b}, true
	case "<":
		return &ConstVal{Kind: CBool, B: a < b}, true
	case "<=":
		return &ConstVal{Kind: CBool, B: a <= b}, true
	case ">":
		return &ConstVal{Kind: CBool, B: a > b}, true
	case ">=":
		return &ConstVal{Kind: CBool, B: a >= b}, true
	}
	return nil, false
}

// fitsInt reports whether constant v fits in integer type t (prim/ranged/distinct).
func fitsInt(v *ConstVal, t Type) bool {
	if r, ok := t.(*RangedT); ok {
		if r.IsF {
			f := v.asFloat()
			return f >= r.FLo && f <= r.FHi
		}
		if v.U {
			return false
		}
		return v.I >= r.Lo && v.I <= r.Hi
	}
	k := kindOf(numBase(t))
	lo, hi := intRange(k)
	if v.U {
		return k == KU64
	}
	if v.I < 0 {
		return v.I >= lo
	}
	return uint64(v.I) <= hi
}

func (c *Checker) checkComptimeAssert(a *AssertStmt) {
	c.check(a.X, tBool)
	v, ok := c.constEval(a.X)
	if !ok || v.Kind != CBool {
		c.errf(a.Pos, "comptime assert needs a constant boolean expression")
		return
	}
	if !v.B {
		msg := ""
		if a.Msg != nil {
			if m, ok := c.constEval(a.Msg); ok && m.Kind == CStr {
				msg = ": " + m.S
			}
		}
		detail := ""
		if b, ok := a.X.(*Binary); ok {
			l, ok1 := c.constEval(b.L)
			r, ok2 := c.constEval(b.R)
			if ok1 && ok2 && l.Kind == CInt && r.Kind == CInt {
				detail = " (" + itoa(l.I) + " " + b.Op + " " + itoa(r.I) + ")"
			}
		}
		c.errf(a.Pos, "comptime assert failed%s%s", detail, msg)
	}
}

func itoa(i int64) string {
	return strings.TrimSpace(strings.Replace(strings.Repeat(" ", 0)+formatInt(i), " ", "", -1))
}

func formatInt(i int64) string {
	neg := i < 0
	u := uint64(i)
	if neg {
		u = uint64(-i)
	}
	var b []byte
	if u == 0 {
		b = []byte{'0'}
	}
	for u > 0 {
		b = append([]byte{byte('0' + u%10)}, b...)
		u /= 10
	}
	if neg {
		b = append([]byte{'-'}, b...)
	}
	return string(b)
}
