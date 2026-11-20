package compiler

// ---------- type syntax ----------

type TypeExpr interface{ tpos() Pos }

type TyName struct {
	Pos  Pos
	Mod  string // optional qualifier: rl.Color, net.Server
	Name string
	Args []TypeExpr
}
type TyNullable struct {
	Pos  Pos
	Elem TypeExpr
}
type TyResult struct {
	Pos     Pos
	Ok, Err TypeExpr
}
type TyPtr struct {
	Pos  Pos
	Elem TypeExpr
}
type TyTuple struct {
	Pos   Pos
	Elems []TypeExpr
}
type TyFn struct {
	Pos    Pos
	Params []TyParam
	Ret    TypeExpr
	C      bool // extern c fn(...): a C function pointer
	// Variadic: a C function pointer type ending in `...`
	// (extern c fn(*u8, ...) : i32), as printf and wl_proxy_marshal_flags.
	Variadic bool
	COM      bool // extern com fn(...): a COM method pointer (C is set too)
}
type TyParam struct {
	Mode ParamMode
	Type TypeExpr
}
type TyArray struct {
	Pos  Pos
	N    Expr
	Elem TypeExpr
}

func (t *TyName) tpos() Pos     { return t.Pos }
func (t *TyNullable) tpos() Pos { return t.Pos }
func (t *TyResult) tpos() Pos   { return t.Pos }
func (t *TyPtr) tpos() Pos      { return t.Pos }
func (t *TyTuple) tpos() Pos    { return t.Pos }
func (t *TyFn) tpos() Pos       { return t.Pos }
func (t *TyArray) tpos() Pos    { return t.Pos }

// ---------- expressions ----------

type Expr interface {
	P() Pos
	Ty() Type
	setTy(Type)
	Conv() Type
	setConv(Type)
}

// EB is embedded in every expression. T is the expression's own type; To,
// when set, is the type the context converts it to (T -> T?, ranged ->
// base, T -> T ! E, E -> T ! E).
type EB struct {
	Pos Pos
	T   Type
	To  Type
}

func (e *EB) P() Pos         { return e.Pos }
func (e *EB) Ty() Type       { return e.T }
func (e *EB) setTy(t Type)   { e.T = t }
func (e *EB) Conv() Type     { return e.To }
func (e *EB) setConv(t Type) { e.To = t }

type IntLit struct {
	EB
	Text   string
	Val    uint64
	Suffix string
}
type FloatLit struct {
	EB
	Text   string
	Val    float64
	Suffix string
}
type StrLit struct {
	EB
	Parts []StrSeg
	Raw   bool
}
type StrSeg struct {
	Lit  string
	X    Expr // nil for literal text
	Spec string
}
type CharLit struct {
	EB
	Val rune
}
type BoolLit struct {
	EB
	Val bool
}
type NullLit struct{ EB }

type Ident struct {
	EB
	Name string
	Sym  *Symbol
	// for references to generic functions used as values / calls
	Inst *FuncInst
}

type SelfExpr struct {
	EB
	Sym *Symbol
}

// MemberKind says what a resolved member access denotes.
type MemberKind int

const (
	MUnresolved MemberKind = iota
	MField                 // struct field
	MTupleField            // tuple .0 .1
	MSwizzle               // vector swizzle / component
	MMethod                // bound method (only valid as callee)
	MProp                  // zero-arg method auto-called (x.len)
	MModule                // module member (fn, const, type)
	MVariant               // Enum.Variant
	MStatic                // Type.method (static or associated)
	MRcField               // field through Rc<T>
	MCField                // field of imported C struct
	MCMember               // C module member
	MBuiltin               // builtin property (len of arrays etc.)
)

type Member struct {
	EB
	X     Expr
	Name  string
	Safe  bool // ?.
	Kind  MemberKind
	Field *Field
	Index int
	// resolved method for MMethod / MProp / MStatic
	Method *FuncInst
	Sym    *Symbol // for module members
	// set when X is accessed through a nullable (?.) or Rc
	ThroughRc bool
	// builtin names: e.g. "len" on arrays
	Builtin string
	// enum variant
	Variant *Variant
	// C member
	CSym *CSym
	// smart-pointer access through X.deref()
	Deref *FuncInst
	// VSlot is set when Method is a virtual method: the call may dispatch
	// through the receiver's vtable (lowering decides; see Lower.dispatch).
	// VRecv is the receiver's static struct type.
	VSlot *VSlot
	VRecv *StructT
}

type Index struct {
	EB
	X   Expr
	Idx []Expr
	// resolved: slot method or builtin
	Slot    *FuncInst
	Builtin string // "ptr", "array", "str", "slice"
}

type Arg struct {
	Name string
	Ref  bool
	X    Expr
}

// CallKind describes the resolved callee of a call.
type CallKind int

const (
	CUnresolved CallKind = iota
	CFunc                // direct call of a function instance
	CMethod              // method call with receiver
	CClosure             // call of a function-typed value
	CBuiltin             // builtin function (print, sqrt, ...)
	CConvert             // type conversion T(x)
	CVecCtor             // vec3(...)
	CVariant             // Enum.Variant(args)
	CC                   // C function
	CStructCtor          // List<T>() style default construction
	CCFn                 // call through a C function pointer (extern c fn type)
)

type Call struct {
	EB
	Fn        Expr
	TypeArgs  []TypeExpr
	Args      []Arg
	RefMarked bool // wrapped in `ref` at the call site (mutating method call)
	Kind      CallKind
	Inst      *FuncInst
	Recv      Expr // receiver for CMethod
	RecvMode  ParamMode
	RecvDeref bool // receiver accessed through Rc
	Builtin   string
	Variant   *Variant
	ConvTo    Type
	// final argument list in parameter order after named/default resolution
	Final []Expr
	Modes []ParamMode
	CSym  *CSym
	// for C variadic: extra args
	Variadic []Expr
	// receiver reached through deref()/asSlice()
	RecvVia []*FuncInst
	// ?. call on a nullable receiver
	Safe bool
	// call of an async fn that is not awaited: produces a lazy Task
	LazyTask bool
	// callee is a FuncT-typed struct field or other value
	Callee Expr
	// virtual method call: the slot and the receiver's static struct type
	// (nil for super.m(...), which always calls the base's method)
	VSlot *VSlot
	VRecv *StructT
	// Super: super.m(...), the base's own method, called without dispatch
	Super bool
}

// TypeTest is `x is T` (a bool) or `x as T` (an Rc<T>?): x is a struct
// with virtual methods, or a handle to one, and T a struct derived from it.
type TypeTest struct {
	EB
	X      Expr
	Type   TypeExpr
	As     bool
	Target *StructT // resolved T
	Handle bool     // X is an Rc<S> or Rc<S>? handle
	Null   bool     // X is a nullable handle
}

type Unary struct {
	EB
	Op     string
	X      Expr
	Method *FuncInst
}
type Binary struct {
	EB
	Op   string
	L, R Expr
	// "op": operator method call; "eq": generated equality; "cmp": opCmp
	Special string
	Method  *FuncInst
	Swap    bool // reversed operator method (opRMul): R.method(L)
	// narrowing for && (symbols narrowed while evaluating R)
}
type Try struct {
	EB
	X Expr
	// conversion of error: variant of the function error enum wrapping it
	Wrap *Variant
	// nullable try
	Nullable bool
}
type Unwrap struct {
	EB
	X Expr
}
type Ternary struct {
	EB
	C, A, B Expr
}
type RangeExpr struct {
	EB
	Lo, Hi    Expr
	Inclusive bool
}
type Param struct {
	Pos     Pos
	Name    string
	Type    TypeExpr
	Mode    ParamMode
	Default Expr
	Sym     *Symbol
	Attrs   []Attr // @uniform, @vertexIndex, ... on shader entry parameters
}
type Lambda struct {
	EB
	Params []Param
	Body   Expr
	Ctx    *FnCtx
	Ret    Type
	ID     int
}
type FieldInit struct {
	Pos  Pos
	Name string
	X    Expr
}
type StructLit struct {
	EB
	Type   TypeExpr // nil when anonymous { a: 1 }
	Fields []FieldInit
	New    bool // new T { } → Rc<T>
	// resolved: struct type and field values in declaration order
	ST    Type
	Final []Expr
	// for `new T {}`: Rc<T>.new
	NewFn *FuncInst
}
type EnumShort struct {
	EB
	Name    string
	Variant *Variant
}
type TupleLit struct {
	EB
	Elems []Expr
}
type Block struct {
	EB
	Stmts []Stmt
	Tail  Expr
	// filled by checker: whether control can fall off the end
	Diverges bool
}
type IfExpr struct {
	EB
	Cond Expr
	Then *Block
	Else Expr // *Block or *IfExpr or nil
	// narrowing: variable narrowed from T? to T inside Then
	Narrow     *Symbol
	NarrowElse *Symbol
}
type Arm struct {
	Pos   Pos
	Pats  []Pattern
	Guard Expr
	Body  Expr
}
type MatchExpr struct {
	EB
	X    Expr
	Arms []Arm
}
type UnsafeExpr struct {
	EB
	Body *Block
}
type Await struct {
	EB
	X Expr
	// task await vs direct await of a call
	OnTask bool
	// all(...) / race(...)
}
type Spawn struct {
	EB
	X  Expr
	ID int
}
type RefExpr struct {
	EB
	X Expr
}
type SizeofExpr struct {
	EB
	Type TypeExpr
	Val  int64
}
type OffsetofExpr struct {
	EB
	Type  TypeExpr
	Field string
	Val   int64
}

// ---------- patterns ----------

type Pattern interface{ ppos() Pos }

type PWild struct{ Pos Pos }
type PLit struct {
	Pos Pos
	X   Expr
}
type PRange struct {
	Pos       Pos
	Lo, Hi    Expr
	Inclusive bool
}
type PVariant struct {
	Pos   Pos
	Qual  string // optional Type qualifier
	Name  string
	Binds []string // "_" for ignored
	HasParens bool
	// resolved
	Variant *Variant
	Syms    []*Symbol
	// when the pattern is just an identifier that binds the whole value
	BindAll *Symbol
}
type PNull struct{ Pos Pos }

func (p *PWild) ppos() Pos    { return p.Pos }
func (p *PLit) ppos() Pos     { return p.Pos }
func (p *PRange) ppos() Pos   { return p.Pos }
func (p *PVariant) ppos() Pos { return p.Pos }
func (p *PNull) ppos() Pos    { return p.Pos }

// ---------- statements ----------

type Stmt interface{ spos() Pos }

type SB struct{ Pos Pos }

func (s *SB) spos() Pos { return s.Pos }

type LetStmt struct {
	SB
	Var   bool
	Type  TypeExpr
	Name  string
	Names []string // tuple destructuring
	X     Expr
	Sym   *Symbol
	Syms  []*Symbol
}
type AssignStmt struct {
	SB
	Op   string // "=", "+=", ...
	L, R Expr
}
type ExprStmt struct {
	SB
	X Expr
}
type ReturnStmt struct {
	SB
	X Expr
	// error return: value is the error type of a result
	AsErr bool
	Wrap  *Variant
}
type BreakStmt struct{ SB }
type ContinueStmt struct{ SB }
type DeferStmt struct {
	SB
	S Stmt
}
type WhileStmt struct {
	SB
	Cond Expr
	Body *Block
}
type ForIter struct {
	Name string
	X    Expr
	Sym  *Symbol
}
type ReduceSpec struct {
	Op   string
	Name string
	Init Expr
	Sym  *Symbol
}
type ForStmt struct {
	SB
	Iters    []ForIter
	Index    string // optional second var: for i, x in list
	IndexSym *Symbol
	Ref      bool
	Await    bool
	Parallel bool
	ParOpts  []FieldInit // chunk: 256, tile: 16x16
	TileW    int
	TileH    int
	Chunk    Expr
	Reduce   []ReduceSpec
	Body     *Block
	// resolved iteration strategy: "range", "index", "iter", "array"
	How   string
	Len   *FuncInst
	Slot  *FuncInst
	Next  *FuncInst
	IterFn *FuncInst
	Ctx   *FnCtx // body context for parallel loops
	ID    int
	Elem  Type
	Elem2 Type
}
type AssertStmt struct {
	SB
	X        Expr
	Msg      Expr
	Comptime bool
}

// ---------- declarations ----------

type ParamMode int

const (
	PCopy ParamMode = iota
	PRef
	PView
)

func (m ParamMode) String() string {
	switch m {
	case PRef:
		return "ref "
	case PView:
		return "view "
	}
	return ""
}

type Attr struct {
	Pos  Pos
	Name string
	Args []FieldInit
	Arg  Expr   // the last positional argument
	All  []Expr // every positional argument, in order
}

type TypeParam struct {
	Name   string
	Bounds []string
}

type FnDecl struct {
	Pos        Pos
	Name       string
	TypeParams []TypeParam
	Params     []Param
	Ret        TypeExpr
	Body       Expr // *Block or expression; nil for extern
	Async      bool
	Unsafe     bool
	Attrs      []Attr
	ExportC    bool
	ExternC    bool
	CName      string
	Lib        string // @link("lib") on an extern c fn: the shared library (DLL) it comes from
	HasSelf    bool
	SelfMode   ParamMode
	Impl       *ImplDecl
	Mod        *Module
	Priv       bool
	Test       bool
	Hot        bool
	HotReload  string
	Variadic   bool // extern c fn f(T a, ...)
	// Virtual marks `virtual fn`: a method derived structs may replace.
	// A virtual fn written with `;` in place of a body is required: every
	// derived struct that is built must give it one.
	Virtual bool
	// InStruct is set for methods written inside a struct's body.
	InStruct bool
}

type FieldDecl struct {
	Pos     Pos
	Name    string
	Type    TypeExpr
	Default Expr
	Priv    bool
	Align   int
	Pad     int // @pad(n) pseudo-field when Name == ""
	Attrs   []Attr
}

type StructDecl struct {
	Pos        Pos
	Name       string
	TypeParams []TypeParam
	// Base is the struct this one extends (`struct Spinner : Component`).
	Base   TypeExpr
	Fields []FieldDecl
	// Methods holds the functions written inside the body, as an impl
	// block of the struct (also listed in File.Impls).
	Methods *ImplDecl
	Packed     bool
	Endian     string // "", "be", "le"
	Mod        *Module
	Attrs      []Attr
}

type VariantDecl struct {
	Pos    Pos
	Name   string
	Fields []Param
	From   TypeExpr
}

type EnumDecl struct {
	Pos        Pos
	Name       string
	TypeParams []TypeParam
	Variants   []VariantDecl
	Mod        *Module
}

type ImplDecl struct {
	Pos        Pos
	TypeParams []TypeParam
	Target     TypeExpr
	Fns        []*FnDecl
	Mod        *Module
}

type TypeDecl struct {
	Pos       Pos
	Name      string
	Distinct  bool
	Type      TypeExpr
	Lo, Hi    Expr
	Inclusive bool
	Mod       *Module
}

type ConstDecl struct {
	Pos  Pos
	Name string
	Type TypeExpr
	X    Expr
	Mod  *Module
}

type ImportDecl struct {
	Pos    Pos
	Path   string // module name for Bismuth imports
	C      bool
	Header string
	Alias  string
	Links  []string
}

type File struct {
	Path    string
	// Generated is set for files that start with a line of the form
	// "// Code generated ... DO NOT EDIT." (bic bindgen writes one): their
	// names come from elsewhere, C headers say, so they are not linted.
	Generated bool
	// Arrows lists function bodies in the old `->` form (see ArrowBody).
	Arrows  []ArrowBody
	Imports []*ImportDecl
	Fns     []*FnDecl
	Structs []*StructDecl
	Enums   []*EnumDecl
	Impls   []*ImplDecl
	Types   []*TypeDecl
	Consts  []*ConstDecl
	Asserts []*AssertStmt
}

// ArrayLit is [a, b, c]; its type is a fixed array or, with an expected
// List type, a List.
type ArrayLit struct {
	EB
	Elems []Expr
	// list literal: List<T>.new and push
	ListNew  *FuncInst
	ListPush *FuncInst
}
