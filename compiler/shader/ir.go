// Package shader is bic's shader backend: a small typed, structured IR for
// one shader entry point (built by the compiler from the checked AST of a
// function marked @vertex, @fragment or @compute) and three emitters that
// read it: SPIR-V (binary, for Vulkan), MSL (Metal source) and HLSL
// (Direct3D source). See docs/shaders.md.
//
// The IR keeps what GPU languages need and bic's general IR has already
// erased: vector and matrix values, typed struct members instead of byte
// offsets, and structured control flow (if, loop, break, continue), which
// SPIR-V requires and the text languages express directly.
package shader

import (
	"fmt"
	"strings"
)

// Stage is the pipeline stage of an entry point.
type Stage int

const (
	Vertex Stage = iota
	Fragment
	Compute
)

func (s Stage) String() string { return [...]string{"vertex", "fragment", "compute"}[s] }

// ---------------------------------------------------------------- types

// Type is a shader type. Types are interned: two types are equal when
// their pointers are, except structs, which are equal by pointer too and
// are created once per Bismuth struct by the builder.
type Type interface{ String() string }

type ScalarKind int

const (
	Bool  ScalarKind = iota
	Int              // 32-bit signed
	Uint             // 32-bit unsigned
	Float            // 32-bit float
)

type Scalar struct{ K ScalarKind }

func (s *Scalar) String() string { return [...]string{"bool", "i32", "u32", "f32"}[s.K] }

var (
	TBool  = &Scalar{Bool}
	TInt   = &Scalar{Int}
	TUint  = &Scalar{Uint}
	TFloat = &Scalar{Float}
)

// Vector is a 2-, 3- or 4-component vector of a scalar.
type Vector struct {
	Elem *Scalar
	N    int
}

func (v *Vector) String() string {
	return fmt.Sprintf("%svec%d", [...]string{"b", "i", "u", ""}[v.Elem.K], v.N)
}

var vecs = map[[2]int]*Vector{}

// Vec returns the interned vector type.
func Vec(e *Scalar, n int) *Vector {
	k := [2]int{int(e.K), n}
	if v, ok := vecs[k]; ok {
		return v
	}
	v := &Vector{Elem: e, N: n}
	vecs[k] = v
	return v
}

// Matrix is a square float matrix of N columns of N-vectors, stored by
// column (Bismuth's mat4 is column-major: m[col * 4 + row]).
type Matrix struct{ N int }

func (m *Matrix) String() string { return fmt.Sprintf("mat%d", m.N) }

// Column is the type of one column.
func (m *Matrix) Column() *Vector { return Vec(TFloat, m.N) }

var TMat4 = &Matrix{N: 4}

// Array is a fixed-size array. Stride is the element stride in bytes in
// CPU memory, which is what interface blocks must match.
type Array struct {
	Elem   Type
	N      int
	Stride int
}

func (a *Array) String() string { return fmt.Sprintf("[%d]%s", a.N, a.Elem) }

var arrays = map[string]*Array{}

// Arr returns the interned array type.
func Arr(e Type, n, stride int) *Array {
	k := fmt.Sprintf("%p/%d/%d", e, n, stride)
	if a, ok := arrays[k]; ok {
		return a
	}
	a := &Array{Elem: e, N: n, Stride: stride}
	arrays[k] = a
	return a
}

// Struct is a Bismuth struct. Field offsets, Size and Align are its CPU
// layout, which uniform and storage blocks reproduce on the GPU.
type Struct struct {
	Name   string // Bismuth name, for diagnostics and generated names
	Fields []*Field
	Size   int
	Align  int
}

func (s *Struct) String() string { return s.Name }

// Field is a struct member.
type Field struct {
	Name   string
	Type   Type
	Offset int
	// Interface attributes from the Bismuth field (@position, @depth, @flat).
	Position, Depth, Flat bool
	// Format, for vertex attributes: how the CPU bytes become Type (Rgba8
	// is four normalized bytes read as a vec4).
	Format VertexFormat
}

// Texture is a 2D texture of float4 texels, sampled through a Sampler.
type Texture struct{}

func (*Texture) String() string { return "Texture2D" }

// SamplerT is a sampler object.
type SamplerT struct{}

func (*SamplerT) String() string { return "Sampler" }

// Buffer is a storage buffer: a runtime-sized array of Elem with the CPU
// stride, readable and, unless ReadOnly, writable.
type Buffer struct {
	Elem     Type
	Stride   int
	ReadOnly bool
}

func (b *Buffer) String() string { return "Slice<" + b.Elem.String() + ">" }

type VoidT struct{}

func (*VoidT) String() string { return "void" }

var (
	TTexture = &Texture{}
	TSampler = &SamplerT{}
	TVoid    = &VoidT{}
)

// IsResource reports whether t is a texture, sampler or buffer: values
// that only exist as bindings and are never copied.
func IsResource(t Type) bool {
	switch t.(type) {
	case *Texture, *SamplerT, *Buffer:
		return true
	}
	return false
}

// ScalarOf returns the scalar (or element scalar of a vector) of t.
func ScalarOf(t Type) *Scalar {
	switch v := t.(type) {
	case *Scalar:
		return v
	case *Vector:
		return v.Elem
	case *Matrix:
		return TFloat
	}
	return nil
}

// ---------------------------------------------------------------- values

// Var is a parameter or local variable.
type Var struct {
	Name string
	T    Type
	ID   int
}

// Expr is an expression. Expressions have no side effects except calls
// (which can discard) and are evaluated left to right.
type Expr interface{ Type() Type }

// Const is a scalar constant: Bits holds the value (a float's math.Float32bits,
// an integer's two's complement, 0 or 1 for bool).
type Const struct {
	T    *Scalar
	Bits uint32
}

// Ref reads a variable.
type Ref struct{ V *Var }

// Member is a struct field (I = field index) or a vector component (I = 0..3).
type Member struct {
	X Expr
	I int
}

// Index is an array element, a vector component or a matrix column
// selected by a run-time integer.
type Index struct {
	X, I Expr
}

// Swizzle picks vector components (xy, zyx, ...).
type Swizzle struct {
	X     Expr
	Comps []int
}

// Unary: "-" (negate), "!" (not), "~" (bitwise not).
type Unary struct {
	Op string
	X  Expr
}

// Binary is an arithmetic, bitwise, comparison or logical operation.
// Arithmetic operands have the same type, except "*" with a matrix
// (mat * vec, mat * mat). "&&" and "||" evaluate R only when needed.
type Binary struct {
	Op   string
	L, R Expr
}

// Call calls a helper function.
type Call struct {
	F    *Func
	Args []Expr
}

// Builtin is a built-in function of the GPU languages.
type Builtin struct {
	Op   BuiltinOp
	Args []Expr
	T    Type
}

// Construct builds a vector (from scalars and vectors whose components add
// up, or from one scalar, which is splatted), a matrix (from column
// vectors), a struct (one value per field) or an array.
type Construct struct {
	T    Type
	Args []Expr
}

// Convert converts a scalar or vector numerically (int <-> float, signed
// <-> unsigned, bool <-> number) to T of the same shape.
type Convert struct {
	T Type
	X Expr
}

// Select is c ? a : b, evaluating only the chosen side.
type Select struct {
	C, A, B Expr
}

// BufElem is element I of storage buffer Buf (a parameter of the entry's
// main function).
type BufElem struct {
	Buf *Var
	I   Expr
}

func (e *Const) Type() Type { return e.T }
func (e *Ref) Type() Type   { return e.V.T }
func (e *Member) Type() Type {
	switch t := e.X.Type().(type) {
	case *Struct:
		return t.Fields[e.I].Type
	case *Vector:
		return t.Elem
	case *Matrix:
		return t.Column()
	}
	panic("shader: member of " + e.X.Type().String())
}
func (e *Index) Type() Type {
	switch t := e.X.Type().(type) {
	case *Array:
		return t.Elem
	case *Vector:
		return t.Elem
	case *Matrix:
		return t.Column()
	}
	panic("shader: index of " + e.X.Type().String())
}
func (e *Swizzle) Type() Type {
	return Vec(ScalarOf(e.X.Type()), len(e.Comps))
}
func (e *Unary) Type() Type { return e.X.Type() }
func (e *Binary) Type() Type {
	switch e.Op {
	case "==", "!=", "<", "<=", ">", ">=", "&&", "||":
		if v, ok := e.L.Type().(*Vector); ok && e.Op != "&&" && e.Op != "||" {
			return Vec(TBool, v.N)
		}
		return TBool
	case "*":
		lm, lok := e.L.Type().(*Matrix)
		if lok {
			if _, rv := e.R.Type().(*Vector); rv {
				return lm.Column()
			}
		}
	}
	return e.L.Type()
}
func (e *Call) Type() Type      { return e.F.Ret }
func (e *Builtin) Type() Type   { return e.T }
func (e *Construct) Type() Type { return e.T }
func (e *Convert) Type() Type   { return e.T }
func (e *Select) Type() Type    { return e.A.Type() }
func (e *BufElem) Type() Type   { return e.Buf.T.(*Buffer).Elem }

// BuiltinOp names a built-in function.
type BuiltinOp int

const (
	BAbs BuiltinOp = iota
	BMin
	BMax
	BClamp
	BMix // mix(a, b, t) with t of a's type
	BStep
	BSmoothstep
	BFloor
	BCeil
	BRound
	BTrunc
	BFract
	BSqrt
	BInverseSqrt
	BPow
	BExp
	BExp2
	BLog
	BLog2
	BSin
	BCos
	BTan
	BAsin
	BAcos
	BAtan
	BAtan2
	BDot
	BCross
	BLength
	BDistance
	BNormalize
	BReflect
	BTranspose
	BSample      // sample(tex, smp, uv): implicit level of detail (fragment)
	BSampleLevel // sampleLevel(tex, smp, uv, lod)
	BLoad        // load(tex, ivec2): one texel, level 0
	BTexSize     // textureSize(tex): ivec2 of level 0
	BDdx
	BDdy
	BFwidth
	BAll // all components of a bool vector
	BAny
)

var builtinNames = [...]string{"abs", "min", "max", "clamp", "mix", "step", "smoothstep", "floor", "ceil",
	"round", "trunc", "fract", "sqrt", "inverseSqrt", "pow", "exp", "exp2", "log", "log2", "sin", "cos",
	"tan", "asin", "acos", "atan", "atan2", "dot", "cross", "length", "distance", "normalize", "reflect",
	"transpose", "sample", "sampleLevel", "load", "textureSize", "ddx", "ddy", "fwidth", "all", "any"}

func (b BuiltinOp) String() string { return builtinNames[b] }

// ---------------------------------------------------------------- statements

type Stmt interface{ stmt() }

// Local declares V, initialized to Init (zero when nil).
type Local struct {
	V    *Var
	Init Expr
}

// Assign stores R into the place L: a Ref, or a Member, Index or BufElem
// chain rooted at one.
type Assign struct {
	L, R Expr
}

type If struct {
	C          Expr
	Then, Else []Stmt
}

// Loop runs Body while C is true (C nil: forever), running Cont after
// each iteration and on continue.
type Loop struct {
	C    Expr
	Body []Stmt
	Cont []Stmt
}

type Break struct{}
type Continue struct{}

// Return leaves the function with X (nil for void).
type Return struct{ X Expr }

// Discard ends a fragment invocation without writing its outputs.
type Discard struct{}

// Eval evaluates X for its effects (a call).
type Eval struct{ X Expr }

func (*Local) stmt()    {}
func (*Assign) stmt()   {}
func (*If) stmt()       {}
func (*Loop) stmt()     {}
func (*Break) stmt()    {}
func (*Continue) stmt() {}
func (*Return) stmt()   {}
func (*Discard) stmt()  {}
func (*Eval) stmt()     {}

// Func is a function. The entry's main function receives the entry
// parameters; helpers receive ordinary values, and textures and samplers.
type Func struct {
	Name   string // Bismuth name, for diagnostics and generated names
	Params []*Var
	Ret    Type
	Body   []Stmt
	// Discards is set when the function or a callee can discard.
	Discards bool
}

// ---------------------------------------------------------------- entry points

// ParamKind says how an entry parameter is fed.
type ParamKind int

const (
	PVertex   ParamKind = iota // a vertex buffer: a struct of attributes
	PVaryings                  // fragment input: the vertex stage's output struct
	PUniform                   // a uniform block
	PTexture
	PSampler
	PStorage // a storage buffer (Slice<T>)
	PBuiltin
)

// BuiltinVar is a system value.
type BuiltinVar int

const (
	BVertexIndex BuiltinVar = iota
	BInstanceIndex
	BFrontFacing
	BGlobalID
	BLocalID
	BGroupID
	BLocalIndex
)

var builtinVarNames = [...]string{"vertexIndex", "instanceIndex", "frontFacing", "globalId", "localId", "groupId", "localIndex"}

func (b BuiltinVar) String() string { return builtinVarNames[b] }

// BuiltinVarType is the Bismuth-side type of a system value.
func BuiltinVarType(b BuiltinVar) Type {
	switch b {
	case BFrontFacing:
		return TBool
	case BGlobalID, BLocalID, BGroupID:
		return Vec(TInt, 3)
	}
	return TInt
}

// Param is an entry parameter. V is the matching parameter of Main.
type Param struct {
	Kind     ParamKind
	V        *Var
	Slot     int // vertex buffer index, or index among the stage's bindings of its class
	Instance bool
	Builtin  BuiltinVar
	// Binding is where the resource is bound (bindings only).
	Binding Binding
}

// VertexFormat is how a vertex attribute's bytes are read.
type VertexFormat int

const (
	FNone VertexFormat = iota
	FFloat
	FFloat2
	FFloat3
	FFloat4
	FInt
	FInt2
	FInt3
	FInt4
	FUint
	FUint2
	FUint3
	FUint4
	FUnorm8x4 // Rgba8: four bytes, normalized to 0..1
)

// Module is one compiled entry point.
type Module struct {
	Stage     Stage
	Name      string // the Bismuth function's name
	Workgroup [3]int // compute only
	Funcs     []*Func
	Main      *Func
	Params    []*Param
	// Out is Main's return type: for a vertex stage the varyings struct
	// (one field is @position), for a fragment stage a vec4 (target 0) or a
	// struct of vec4 targets and an optional @depth f32; void for compute.
	Out Type
}

// EntryName is the name of the entry point in every output language.
func (m *Module) EntryName() string { return Sanitize(m.Name) + "_main" }

// Sanitize turns a Bismuth name into an identifier valid in every output
// language (letters, digits and '_').
func Sanitize(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
			b.WriteRune(r)
		default:
			b.WriteByte('_')
		}
	}
	return b.String()
}

// VertexInputs returns the vertex buffer params in slot order.
func (m *Module) ParamsOf(k ParamKind) []*Param {
	var r []*Param
	for _, p := range m.Params {
		if p.Kind == k {
			r = append(r, p)
		}
	}
	return r
}

// PositionField returns the index of the @position field of a varyings
// struct, or -1.
func PositionField(s *Struct) int {
	for i, f := range s.Fields {
		if f.Position {
			return i
		}
	}
	return -1
}
