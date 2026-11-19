package compiler

import (
	"fmt"
	"strings"
)

// Type is a resolved, canonical (interned) Bismuth type. Two types are the
// same iff their pointers are equal.
type Type interface {
	String() string
}

type Kind int

const (
	KVoid Kind = iota
	KBool
	KI8
	KI16
	KI32
	KI64
	KU8
	KU16
	KU32
	KU64
	KF32
	KF64
	KChar
	KStr
	KVec2
	KVec3
	KVec4
	KIVec2
	KIVec3
	KMat3
	KMat4
	KQuat
	KNever
	KNull
	KUntypedInt
	KUntypedFloat
)

var primNames = map[Kind]string{
	KVoid: "void", KBool: "bool", KI8: "i8", KI16: "i16", KI32: "i32", KI64: "i64",
	KU8: "u8", KU16: "u16", KU32: "u32", KU64: "u64", KF32: "f32", KF64: "f64",
	KChar: "char", KStr: "str", KVec2: "vec2", KVec3: "vec3", KVec4: "vec4",
	KIVec2: "ivec2", KIVec3: "ivec3", KMat3: "mat3", KMat4: "mat4", KQuat: "quat",
	KNever: "never", KNull: "null", KUntypedInt: "integer literal", KUntypedFloat: "float literal",
}

type Prim struct{ K Kind }

func (p *Prim) String() string { return primNames[p.K] }

var prims = map[Kind]*Prim{}

func prim(k Kind) *Prim {
	if p, ok := prims[k]; ok {
		return p
	}
	p := &Prim{K: k}
	prims[k] = p
	return p
}

var (
	tVoid  = prim(KVoid)
	tBool  = prim(KBool)
	tI8    = prim(KI8)
	tI16   = prim(KI16)
	tI32   = prim(KI32)
	tI64   = prim(KI64)
	tU8    = prim(KU8)
	tU16   = prim(KU16)
	tU32   = prim(KU32)
	tU64   = prim(KU64)
	tF32   = prim(KF32)
	tF64   = prim(KF64)
	tChar  = prim(KChar)
	tStr   = prim(KStr)
	tVec2  = prim(KVec2)
	tVec3  = prim(KVec3)
	tVec4  = prim(KVec4)
	tIVec2 = prim(KIVec2)
	tIVec3 = prim(KIVec3)
	tMat3  = prim(KMat3)
	tMat4  = prim(KMat4)
	tQuat  = prim(KQuat)
	tNever = prim(KNever)
	tNull  = prim(KNull)
	tUInt  = prim(KUntypedInt)
	tUFlt  = prim(KUntypedFloat)
)

type Field struct {
	Name    string
	Type    Type
	Priv    bool
	Default Expr
	Align   int
	PadPre  int // explicit @pad bytes before this field
	Index   int
	Offset  int64
	Pos     Pos
	Attrs   []Attr // @position, @depth, @flat on shader interface structs
	Owner   *StructT // the struct that declares the field (a base, for inherited ones)
}

// StructT is a concrete struct type (generic structs are instantiated).
type StructT struct {
	Decl     *StructDecl
	Args     []Type
	Name     string
	CName    string
	Fields   []*Field
	resolved bool
	resolving bool
	Packed   bool
	Endian   string
	TailPad  int
	Size     int64
	AlignV   int64
	Mod      *Module
	// user hooks
	DropHook   *FuncInst
	CloneHook  *FuncInst
	FormatHook *FuncInst
	hooksDone  bool

	// Inheritance. Base is the struct this one extends: its fields come
	// first, at the same offsets, so a pointer to this struct is a pointer
	// to its Base. Subs are the structs that extend this one directly.
	Base *StructT
	Subs []*StructT
	// Poly: the struct has virtual methods (its own or inherited), and so
	// a vtable pointer at offset 0.
	Poly bool
	// Slots are the virtual methods, the root's first; Impls[i] is the
	// method this struct uses for Slots[i] (its own, an inherited one, or
	// nil while required and missing). Abstract: some Impls[i] is nil or
	// required, so the struct can't be built.
	Slots    []*VSlot
	Impls    []*VImpl
	Abstract bool
	virtDone bool
}

// VSlot is one virtual method of a family of structs.
type VSlot struct {
	Name  string
	Index int
	Decl  *FnDecl  // the declaration that introduced it
	Owner *StructT // the struct that declares it
}

// VImpl is the method a struct uses for a virtual slot: Fn declared on
// Owner (the struct itself or one of its bases). Required (abstract)
// slots without a body have Fn.Body == nil.
type VImpl struct {
	Fn    *FnDecl
	Owner *StructT
}

// fieldMod is the module that declares field f of s (a base's module for
// an inherited field), which priv is relative to.
func fieldMod(f *Field, s *StructT) *Module {
	if f.Owner != nil {
		return f.Owner.Mod
	}
	return s.Mod
}

// Extends reports whether s is b or derives from it.
func (s *StructT) Extends(b *StructT) bool {
	for x := s; x != nil; x = x.Base {
		if x == b {
			return true
		}
	}
	return false
}

// Root is the first struct of s's family.
func (s *StructT) Root() *StructT {
	r := s
	for r.Base != nil {
		r = r.Base
	}
	return r
}

// Slot finds the virtual slot named name.
func (s *StructT) Slot(name string) *VSlot {
	for _, sl := range s.Slots {
		if sl.Name == name {
			return sl
		}
	}
	return nil
}

// HeaderSize is the room the struct's own layout starts after: the vtable
// pointer of a root with virtual methods, or the whole base.
func (s *StructT) HeaderSize() int64 {
	if s.Base != nil {
		return s.Base.Size
	}
	if s.Poly {
		return 8
	}
	return 0
}

func (s *StructT) String() string { return s.Name }

type Variant struct {
	Name   string
	Index  int
	Fields []*Field
	From   Type
	Enum   *EnumT
}

type EnumT struct {
	Decl     *EnumDecl
	Args     []Type
	Name     string
	CName    string
	Variants []*Variant
	resolved bool
	Mod      *Module
	IsResult bool
}

func (e *EnumT) String() string {
	if e.IsResult && len(e.Args) == 2 {
		return fmt.Sprintf("%s ! %s", e.Args[0], e.Args[1])
	}
	return e.Name
}

func (e *EnumT) HasPayload() bool {
	for _, v := range e.Variants {
		if len(v.Fields) > 0 {
			return true
		}
	}
	return false
}

func (e *EnumT) Variant(name string) *Variant {
	for _, v := range e.Variants {
		if v.Name == name {
			return v
		}
	}
	return nil
}

type NullableT struct{ Elem Type }

func (n *NullableT) String() string { return n.Elem.String() + "?" }

type TupleT struct{ Elems []Type }

func (t *TupleT) String() string {
	var s []string
	for _, e := range t.Elems {
		s = append(s, e.String())
	}
	return "(" + strings.Join(s, ", ") + ")"
}

type FParam struct {
	Mode ParamMode
	Type Type
}

type FuncT struct {
	Params []FParam
	Ret    Type
}

func (f *FuncT) String() string {
	var s []string
	for _, p := range f.Params {
		s = append(s, p.Mode.String()+p.Type.String())
	}
	r := "fn(" + strings.Join(s, ", ") + ")"
	if f.Ret != nil && f.Ret != Type(tVoid) {
		r += " : " + f.Ret.String()
	}
	return r
}

// CFnT is a pointer to a C function (`extern c fn(i32, *u8) : i32`): one
// machine word, called with the target's C calling convention. Values come
// from raw addresses (dlsym, GetProcAddress, COM vtables) through
// core.bitcast, and calls through one need unsafe. A variadic one
// (`extern c fn(*u8, ...) : i32`) takes more arguments after Params, with
// C's default promotions, as a variadic `extern c fn` declaration does.
//
// With COM set (`extern com fn(*T, ...) : R`) it points to a COM method,
// a C++ member function whose first parameter is the object (this). On
// Windows such a method returns every struct through a hidden pointer
// passed after this, not first or in RAX as a C function does; elsewhere
// it is called as a C function. A COM method is never variadic.
type CFnT struct {
	Params   []Type
	Ret      Type
	Variadic bool
	COM      bool
}

func (f *CFnT) String() string {
	var s []string
	for _, p := range f.Params {
		s = append(s, p.String())
	}
	if f.Variadic {
		s = append(s, "...")
	}
	kw := "extern c fn("
	if f.COM {
		kw = "extern com fn("
	}
	r := kw + strings.Join(s, ", ") + ")"
	if f.Ret != nil && f.Ret != Type(tVoid) {
		r += " : " + f.Ret.String()
	}
	return r
}

func mkCFn(ps []Type, ret Type, variadic bool) *CFnT {
	var b strings.Builder
	for _, p := range ps {
		b.WriteString(typeKey(p) + ",")
	}
	if variadic {
		b.WriteString("...")
	}
	b.WriteString("->" + typeKey(ret))
	k := b.String()
	if f, ok := tt.cfn[k]; ok {
		return f
	}
	f := &CFnT{Params: append([]Type(nil), ps...), Ret: ret, Variadic: variadic}
	tt.cfn[k] = f
	return f
}

// mkComFn returns the COM method pointer type extern com fn(ps) : ret.
func mkComFn(ps []Type, ret Type) *CFnT {
	c := mkCFn(ps, ret, false)
	k := "com:" + typeKey(c)
	if f, ok := tt.cfn[k]; ok {
		return f
	}
	f := &CFnT{Params: c.Params, Ret: ret, COM: true}
	tt.cfn[k] = f
	return f
}

type PtrT struct{ Elem Type }

func (p *PtrT) String() string { return "*" + p.Elem.String() }

type ArrayT struct {
	N    int64
	Elem Type
}

func (a *ArrayT) String() string { return fmt.Sprintf("[%d]%s", a.N, a.Elem) }

// RangedT: type Hp = int in 0..=100
type RangedT struct {
	Name   string
	Base   Type
	Lo, Hi int64 // inclusive bounds (integers)
	FLo    float64
	FHi    float64
	IsF    bool
	Mod    *Module
	Decl   *TypeDecl
}

func (r *RangedT) String() string { return r.Name }

// DistinctT: distinct type EntityId = u16
type DistinctT struct {
	Name string
	Base Type
	Mod  *Module
	Decl *TypeDecl
}

func (d *DistinctT) String() string { return d.Name }

// BuiltinT covers the runtime-provided generic handle types.
type BuiltinT struct {
	Kind string // "Shared", "Weak", "Task", "Slice", "Arena", "Atomic", "Mutex", "Chan"
	Elem Type
}

func (b *BuiltinT) String() string {
	if b.Elem == nil {
		return b.Kind
	}
	return b.Kind + "<" + b.Elem.String() + ">"
}

// TypeParamT is a placeholder during generic signature inference.
type TypeParamT struct {
	Name string
	ID   int
}

func (t *TypeParamT) String() string { return t.Name }

// ModuleT is the type of an identifier naming a module.
type ModuleT struct{ Mod *Module }

func (m *ModuleT) String() string { return "module " + m.Mod.Name }

// CModT names an imported C header (import c "x.h" as rl).
type CModT struct{ C *CModule }

func (m *CModT) String() string { return "C module " + m.C.Alias }

// TypeValT is the type of an expression that names a type (Hp, vec3, List<int>).
type TypeValT struct{ T Type }

func (t *TypeValT) String() string { return "type " + t.T.String() }

// RangeT is the type of a range expression lo..hi. Ranges are used by for
// loops, match patterns and slicing; they compile to plain counters.
type RangeT struct{ Elem Type }

func (r *RangeT) String() string { return "range of " + r.Elem.String() }

var rangeTypes = map[Type]*RangeT{}

func mkRange(e Type) *RangeT {
	if r, ok := rangeTypes[e]; ok {
		return r
	}
	r := &RangeT{Elem: e}
	rangeTypes[e] = r
	return r
}

// IntrinsicModT is the type of the compiler-provided modules mem and core.
type IntrinsicModT struct{ Name string }

func (m *IntrinsicModT) String() string { return "module " + m.Name }

// CNamedT is a C struct/union/enum/typedef imported from a header.
type CNamedT struct {
	CName  string // spelling in C
	Name   string // display name
	Kind   string // "struct", "union", "enum", "opaque"
	Fields []*Field
	Under  Type // for typedefs of primitives/enums
	Mod    *CModule
}

func (c *CNamedT) String() string { return c.Mod.Alias + "." + c.Name }

// ---------- interning ----------

type typeTable struct {
	nullable map[Type]*NullableT
	ptr      map[Type]*PtrT
	tuple    map[string]*TupleT
	fn       map[string]*FuncT
	cfn      map[string]*CFnT
	array    map[string]*ArrayT
	builtin  map[string]*BuiltinT
	structs  map[*StructDecl]map[string]*StructT
	enums    map[*EnumDecl]map[string]*EnumT
	typeVal  map[Type]*TypeValT
}

var tt = newTypeTable()

func newTypeTable() *typeTable {
	return &typeTable{
		nullable: map[Type]*NullableT{}, ptr: map[Type]*PtrT{}, tuple: map[string]*TupleT{},
		fn: map[string]*FuncT{}, cfn: map[string]*CFnT{}, array: map[string]*ArrayT{}, builtin: map[string]*BuiltinT{},
		structs: map[*StructDecl]map[string]*StructT{}, enums: map[*EnumDecl]map[string]*EnumT{},
		typeVal: map[Type]*TypeValT{},
	}
}

func typeKey(t Type) string {
	// pointer identity makes this unique per canonical type
	return fmt.Sprintf("%p", t)
}

func typesKey(ts []Type) string {
	var b strings.Builder
	for _, t := range ts {
		b.WriteString(typeKey(t))
		b.WriteByte(',')
	}
	return b.String()
}

func mkNullable(t Type) Type {
	if n, ok := t.(*NullableT); ok {
		return n // T?? == T?
	}
	if n, ok := tt.nullable[t]; ok {
		return n
	}
	n := &NullableT{Elem: t}
	tt.nullable[t] = n
	return n
}

func mkPtr(t Type) *PtrT {
	if p, ok := tt.ptr[t]; ok {
		return p
	}
	p := &PtrT{Elem: t}
	tt.ptr[t] = p
	return p
}

func mkTuple(ts []Type) *TupleT {
	k := typesKey(ts)
	if t, ok := tt.tuple[k]; ok {
		return t
	}
	t := &TupleT{Elems: append([]Type(nil), ts...)}
	tt.tuple[k] = t
	return t
}

func mkFunc(ps []FParam, ret Type) *FuncT {
	var b strings.Builder
	for _, p := range ps {
		fmt.Fprintf(&b, "%d:%s,", p.Mode, typeKey(p.Type))
	}
	b.WriteString("->" + typeKey(ret))
	k := b.String()
	if f, ok := tt.fn[k]; ok {
		return f
	}
	f := &FuncT{Params: append([]FParam(nil), ps...), Ret: ret}
	tt.fn[k] = f
	return f
}

func mkArray(n int64, e Type) *ArrayT {
	k := fmt.Sprintf("%d:%s", n, typeKey(e))
	if a, ok := tt.array[k]; ok {
		return a
	}
	a := &ArrayT{N: n, Elem: e}
	tt.array[k] = a
	return a
}

func mkBuiltin(kind string, e Type) *BuiltinT {
	k := kind
	if e != nil {
		k += ":" + typeKey(e)
	}
	if b, ok := tt.builtin[k]; ok {
		return b
	}
	b := &BuiltinT{Kind: kind, Elem: e}
	tt.builtin[k] = b
	return b
}

func mkTypeVal(t Type) *TypeValT {
	if v, ok := tt.typeVal[t]; ok {
		return v
	}
	v := &TypeValT{T: t}
	tt.typeVal[t] = v
	return v
}

// ---------- predicates ----------

func isPrim(t Type, ks ...Kind) bool {
	p, ok := t.(*Prim)
	if !ok {
		return false
	}
	for _, k := range ks {
		if p.K == k {
			return true
		}
	}
	return false
}

func kindOf(t Type) Kind {
	if p, ok := t.(*Prim); ok {
		return p.K
	}
	return -1
}

func isIntKind(k Kind) bool  { return k >= KI8 && k <= KU64 }
func isFloatKind(k Kind) bool { return k == KF32 || k == KF64 }

// base strips ranged types (not distinct ones).
func underRanged(t Type) Type {
	if r, ok := t.(*RangedT); ok {
		return r.Base
	}
	return t
}

// numBase returns the underlying primitive of numeric-like types
// (primitive, ranged, distinct).
func numBase(t Type) Type {
	for {
		switch v := t.(type) {
		case *RangedT:
			t = v.Base
		case *DistinctT:
			t = v.Base
		case *CNamedT:
			if v.Under != nil {
				t = v.Under
			} else {
				return t
			}
		default:
			return t
		}
	}
}

func isInt(t Type) bool     { return isIntKind(kindOf(numBase(t))) }
func isFloat(t Type) bool   { return isFloatKind(kindOf(numBase(t))) }
func isNumeric(t Type) bool { return isInt(t) || isFloat(t) }
func isSigned(t Type) bool {
	k := kindOf(numBase(t))
	return k >= KI8 && k <= KI64
}
func isVecKind(k Kind) bool { return k >= KVec2 && k <= KQuat }
func isVec(t Type) bool     { return isVecKind(kindOf(t)) }
func isStr(t Type) bool     { return kindOf(t) == KStr }
func isVoid(t Type) bool    { return t == Type(tVoid) }
func isNever(t Type) bool   { return t == Type(tNever) }

func intBits(k Kind) int {
	switch k {
	case KI8, KU8:
		return 8
	case KI16, KU16:
		return 16
	case KI32, KU32:
		return 32
	}
	return 64
}

func intRange(k Kind) (lo int64, hi uint64) {
	switch k {
	case KI8:
		return -128, 127
	case KI16:
		return -32768, 32767
	case KI32:
		return -2147483648, 2147483647
	case KI64:
		return -9223372036854775808, 9223372036854775807
	case KU8:
		return 0, 255
	case KU16:
		return 0, 65535
	case KU32:
		return 0, 4294967295
	case KU64:
		return 0, 18446744073709551615
	}
	return 0, 0
}

func isResult(t Type) (*EnumT, bool) {
	if e, ok := t.(*EnumT); ok && e.IsResult {
		return e, true
	}
	return nil, false
}

func resultOk(e *EnumT) Type  { return e.Args[0] }
func resultErr(e *EnumT) Type { return e.Args[1] }

func isNullable(t Type) (*NullableT, bool) {
	n, ok := t.(*NullableT)
	return n, ok
}

func isBuiltin(t Type, kind string) (*BuiltinT, bool) {
	b, ok := t.(*BuiltinT)
	if ok && b.Kind == kind {
		return b, true
	}
	return nil, false
}

// vecInfo: element kind and count for vector-like primitives.
func vecInfo(k Kind) (elem Kind, n int) {
	switch k {
	case KVec2:
		return KF32, 2
	case KVec3:
		return KF32, 3
	case KVec4, KQuat:
		return KF32, 4
	case KIVec2:
		return KI32, 2
	case KIVec3:
		return KI32, 3
	case KMat3:
		return KF32, 9
	case KMat4:
		return KF32, 16
	}
	return -1, 0
}

// ---------- layout ----------

func primSize(k Kind) (int64, int64) {
	switch k {
	case KBool, KI8, KU8:
		return 1, 1
	case KI16, KU16:
		return 2, 2
	case KI32, KU32, KF32, KChar:
		return 4, 4
	case KI64, KU64, KF64:
		return 8, 8
	case KStr:
		return 24, 8
	case KVec2, KIVec2:
		return 8, 4
	case KVec3, KIVec3:
		return 12, 4
	case KVec4, KQuat:
		return 16, 4
	case KMat3:
		return 36, 4
	case KMat4:
		return 64, 4
	}
	return 0, 1
}

func alignUp(x, a int64) int64 {
	if a <= 1 {
		return x
	}
	return (x + a - 1) / a * a
}

// sizeAlign computes the layout of a type as the generated C will lay it out.
// ok is false when the size is not known at compile time (C opaque types).
func (c *Checker) sizeAlign(t Type) (int64, int64, bool) {
	switch v := t.(type) {
	case *Prim:
		s, a := primSize(v.K)
		return s, a, true
	case *RangedT:
		return c.sizeAlign(v.Base)
	case *DistinctT:
		return c.sizeAlign(v.Base)
	case *PtrT, *CFnT:
		return 8, 8, true
	case *FuncT:
		return 16, 8, true
	case *BuiltinT:
		switch v.Kind {
		case "Slice":
			return 16, 8, true
		}
		return 8, 8, true
	case *NullableT:
		if nicheNullable(v) {
			return 8, 8, true
		}
		s, a, ok := c.sizeAlign(v.Elem)
		return alignUp(s+1, a), a, ok
	case *ArrayT:
		s, a, ok := c.sizeAlign(v.Elem)
		return s * v.N, a, ok
	case *TupleT:
		var off, maxA int64 = 0, 1
		for _, e := range v.Elems {
			s, a, ok := c.sizeAlign(e)
			if !ok {
				return 0, 0, false
			}
			off = alignUp(off, a) + s
			if a > maxA {
				maxA = a
			}
		}
		return alignUp(off, maxA), maxA, true
	case *StructT:
		c.resolveStruct(v)
		if v.Size < 0 {
			return 0, 0, false
		}
		return v.Size, v.AlignV, true
	case *EnumT:
		c.resolveEnum(v)
		if !v.HasPayload() {
			return 4, 4, true
		}
		var maxS, maxA int64 = 0, 4
		for _, vr := range v.Variants {
			var off, va int64 = 0, 1
			for _, f := range vr.Fields {
				s, a, ok := c.sizeAlign(f.Type)
				if !ok {
					return 0, 0, false
				}
				off = alignUp(off, a) + s
				if a > va {
					va = a
				}
			}
			off = alignUp(off, va)
			if off > maxS {
				maxS = off
			}
			if va > maxA {
				maxA = va
			}
		}
		return alignUp(alignUp(4, maxA)+maxS, maxA), maxA, true
	}
	return 0, 0, false
}

// ---------- substitution & unification ----------

func (c *Checker) subst(t Type, env map[string]Type) Type {
	if t == nil || len(env) == 0 {
		return t
	}
	switch v := t.(type) {
	case *TypeParamT:
		if r, ok := env[v.Name]; ok && r != nil {
			return r
		}
		return t
	case *NullableT:
		return mkNullable(c.subst(v.Elem, env))
	case *PtrT:
		return mkPtr(c.subst(v.Elem, env))
	case *ArrayT:
		return mkArray(v.N, c.subst(v.Elem, env))
	case *TupleT:
		var es []Type
		for _, e := range v.Elems {
			es = append(es, c.subst(e, env))
		}
		return mkTuple(es)
	case *FuncT:
		var ps []FParam
		for _, p := range v.Params {
			ps = append(ps, FParam{p.Mode, c.subst(p.Type, env)})
		}
		return mkFunc(ps, c.subst(v.Ret, env))
	case *BuiltinT:
		if v.Elem == nil {
			return v
		}
		return mkBuiltin(v.Kind, c.subst(v.Elem, env))
	case *StructT:
		if len(v.Args) == 0 {
			return v
		}
		var as []Type
		for _, a := range v.Args {
			as = append(as, c.subst(a, env))
		}
		return c.instStruct(v.Decl, as)
	case *EnumT:
		if len(v.Args) == 0 {
			return v
		}
		var as []Type
		for _, a := range v.Args {
			as = append(as, c.subst(a, env))
		}
		return c.instEnum(v.Decl, as)
	}
	return t
}

func hasTypeParams(t Type) bool {
	switch v := t.(type) {
	case *TypeParamT:
		return true
	case *NullableT:
		return hasTypeParams(v.Elem)
	case *PtrT:
		return hasTypeParams(v.Elem)
	case *ArrayT:
		return hasTypeParams(v.Elem)
	case *TupleT:
		for _, e := range v.Elems {
			if hasTypeParams(e) {
				return true
			}
		}
	case *FuncT:
		for _, p := range v.Params {
			if hasTypeParams(p.Type) {
				return true
			}
		}
		return v.Ret != nil && hasTypeParams(v.Ret)
	case *BuiltinT:
		return v.Elem != nil && hasTypeParams(v.Elem)
	case *StructT:
		for _, a := range v.Args {
			if hasTypeParams(a) {
				return true
			}
		}
	case *EnumT:
		for _, a := range v.Args {
			if hasTypeParams(a) {
				return true
			}
		}
	}
	return false
}

// unify matches template pattern p (may contain TypeParamT) against concrete
// type t, recording bindings. Returns false on mismatch.
func unify(p, t Type, env map[string]Type) bool {
	if p == t {
		return true
	}
	switch pv := p.(type) {
	case *TypeParamT:
		if b, ok := env[pv.Name]; ok && b != nil {
			return b == t
		}
		if t == Type(tUInt) || t == Type(tUFlt) || t == Type(tNull) || t == Type(tNever) {
			return true // decided later
		}
		env[pv.Name] = t
		return true
	case *NullableT:
		if tv, ok := t.(*NullableT); ok {
			return unify(pv.Elem, tv.Elem, env)
		}
		return unify(pv.Elem, t, env)
	case *PtrT:
		tv, ok := t.(*PtrT)
		return ok && unify(pv.Elem, tv.Elem, env)
	case *ArrayT:
		tv, ok := t.(*ArrayT)
		return ok && tv.N == pv.N && unify(pv.Elem, tv.Elem, env)
	case *TupleT:
		tv, ok := t.(*TupleT)
		if !ok || len(tv.Elems) != len(pv.Elems) {
			return false
		}
		for i := range pv.Elems {
			if !unify(pv.Elems[i], tv.Elems[i], env) {
				return false
			}
		}
		return true
	case *FuncT:
		tv, ok := t.(*FuncT)
		if !ok || len(tv.Params) != len(pv.Params) {
			return false
		}
		for i := range pv.Params {
			if !unify(pv.Params[i].Type, tv.Params[i].Type, env) {
				return false
			}
		}
		return unify(pv.Ret, tv.Ret, env)
	case *BuiltinT:
		tv, ok := t.(*BuiltinT)
		if !ok || tv.Kind != pv.Kind {
			return false
		}
		if pv.Elem == nil {
			return tv.Elem == nil
		}
		return unify(pv.Elem, tv.Elem, env)
	case *StructT:
		tv, ok := t.(*StructT)
		if !ok || tv.Decl != pv.Decl || len(tv.Args) != len(pv.Args) {
			return false
		}
		for i := range pv.Args {
			if !unify(pv.Args[i], tv.Args[i], env) {
				return false
			}
		}
		return true
	case *EnumT:
		tv, ok := t.(*EnumT)
		if !ok || tv.Decl != pv.Decl || len(tv.Args) != len(pv.Args) {
			return false
		}
		for i := range pv.Args {
			if !unify(pv.Args[i], tv.Args[i], env) {
				return false
			}
		}
		return true
	}
	return false
}

// nicheNullable reports whether t is a nullable whose element is never all
// zero, so null can be the zero pointer instead of a separate flag: Rc<T>?
// and Weak<T>? (std's single non-null pointer to the shared box) are one
// word, as Option<Box<T>> is in Rust.
func nicheNullable(t Type) bool {
	n, ok := t.(*NullableT)
	if !ok {
		return false
	}
	st, ok := n.Elem.(*StructT)
	if !ok || st.Decl == nil || st.Decl.Mod == nil || !st.Decl.Mod.IsStd {
		return false
	}
	return (st.Decl.Name == "Shared" || st.Decl.Name == "Weak") && len(st.Decl.Fields) == 1
}
