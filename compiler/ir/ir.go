// Package ir is Bismuth's mid-level intermediate representation: a typed
// SSA form over machine scalars with explicit memory, modelled on the Go
// compiler's SSA. The frontend lowers checked Bismuth into an ir.Module;
// package opt optimizes it; package backend turns it into x86-64 machine
// code and an ELF executable.
//
// Conventions
//
//   - Values are SSA: each *Value is defined once by its Op and Args.
//   - Aggregates (structs, enums, strings, ...) never appear as values; they
//     live in memory (Alloca / heap / globals) and are accessed with Load,
//     Store, PtrAdd, Memcpy and Memset.
//   - Side effects (Store, Call, Memcpy, atomics, ...) are ordered by their
//     position in Block.Values. Pure values may be reordered freely.
//   - Phi values appear first in a block; Phi.Args[i] flows in from Preds[i].
//   - Every block ends with exactly one control kind (Block.Kind).
//   - Bismuth-internal functions take and return scalars only; aggregates
//     are passed by pointer and returned through an explicit sret pointer
//     parameter. Functions with ABI == ABIC follow the SysV x86-64 C ABI,
//     with struct-by-value arguments/returns described by Sig.
package ir

import (
	"fmt"
	"strings"
	"math"
)

// Type is a machine scalar type.
type Type uint8

const (
	Void Type = iota
	I1        // boolean; stored in memory as one byte (0 or 1)
	I8
	I16
	I32
	I64
	F32
	F64
	Ptr // 64-bit address
)

var typeNames = [...]string{"void", "i1", "i8", "i16", "i32", "i64", "f32", "f64", "ptr"}

func (t Type) String() string { return typeNames[t] }

// Size is the size in bytes when stored in memory.
func (t Type) Size() int64 {
	switch t {
	case I1, I8:
		return 1
	case I16:
		return 2
	case I32, F32:
		return 4
	case I64, F64, Ptr:
		return 8
	}
	return 0
}

func (t Type) IsInt() bool   { return t >= I1 && t <= I64 || t == Ptr }
func (t Type) IsFloat() bool { return t == F32 || t == F64 }
func (t Type) Bits() int     { return int(t.Size() * 8) }

// Op is an operation.
type Op uint8

const (
	OpInvalid Op = iota

	// leaves
	OpConst      // AuxInt (ints, ptr) or AuxFloat (floats)
	OpParam      // AuxInt = parameter index
	OpGlobalAddr // Sym = global data symbol; Type Ptr
	OpFuncAddr   // Sym = function symbol (internal or imported); Type Ptr
	OpUndef      // any value

	// integer arithmetic (both args and result have Type)
	OpAdd
	OpSub
	OpMul
	OpSDiv // division by zero / overflow is undefined; the frontend emits checks
	OpUDiv
	OpSRem
	OpURem
	OpAnd
	OpOr
	OpXor
	OpShl  // shift count is Args[1] (any int type), taken modulo Bits
	OpLShr // logical right shift
	OpAShr // arithmetic right shift
	OpNeg
	OpNot // bitwise not (for I1: logical not)

	// floating point
	OpFAdd
	OpFSub
	OpFMul
	OpFDiv
	OpFNeg
	OpFSqrt
	OpFAbs
	OpFMin // like C fmin
	OpFMax

	// comparisons produce I1; AuxInt holds a Pred
	OpICmp
	OpFCmp

	// conversions (Type is the destination)
	OpSExt
	OpZExt
	OpTrunc
	OpSIToFP
	OpUIToFP
	OpFPToSI // truncates toward zero; out-of-range is undefined
	OpFPToUI
	OpFPExt
	OpFPTrunc
	OpBitcast // same-size int <-> float, or ptr <-> i64

	OpSelect // Args: cond(I1), a, b

	// memory
	OpAlloca  // stack slot: AuxInt = size, Aux2 = align; Type Ptr. Only in the entry block.
	OpLoad    // Args: ptr; Type = loaded type
	OpStore   // Args: ptr, value; Type Void
	OpPtrAdd  // Args: ptr, offset(I64); Type Ptr
	OpMemcpy  // Args: dst, src, size(I64); non-overlapping
	OpMemmove // Args: dst, src, size(I64)
	OpMemset  // Args: dst, byte(I8), size(I64)

	// calls. Args are the call arguments (after the callee for CallInd).
	OpCall    // Sym = callee; Sig describes the signature
	OpCallInd // Args[0] = function pointer, rest = arguments

	// atomics (sequentially consistent)
	OpAtomicLoad  // Args: ptr
	OpAtomicStore // Args: ptr, value
	OpAtomicAdd   // Args: ptr, delta; result: old value
	OpAtomicXchg  // Args: ptr, value; result: old value
	OpAtomicCAS   // Args: ptr, expected, new; result I1 (true if swapped)
	OpFence

	OpPhi
	OpCopy // identity; used by passes and the register allocator

	opCount
)

var opNames = [...]string{
	OpInvalid: "Invalid", OpConst: "Const", OpParam: "Param", OpGlobalAddr: "GlobalAddr", OpFuncAddr: "FuncAddr", OpUndef: "Undef",
	OpAdd: "Add", OpSub: "Sub", OpMul: "Mul", OpSDiv: "SDiv", OpUDiv: "UDiv", OpSRem: "SRem", OpURem: "URem",
	OpAnd: "And", OpOr: "Or", OpXor: "Xor", OpShl: "Shl", OpLShr: "LShr", OpAShr: "AShr", OpNeg: "Neg", OpNot: "Not",
	OpFAdd: "FAdd", OpFSub: "FSub", OpFMul: "FMul", OpFDiv: "FDiv", OpFNeg: "FNeg", OpFSqrt: "FSqrt", OpFAbs: "FAbs", OpFMin: "FMin", OpFMax: "FMax",
	OpICmp: "ICmp", OpFCmp: "FCmp",
	OpSExt: "SExt", OpZExt: "ZExt", OpTrunc: "Trunc", OpSIToFP: "SIToFP", OpUIToFP: "UIToFP", OpFPToSI: "FPToSI", OpFPToUI: "FPToUI",
	OpFPExt: "FPExt", OpFPTrunc: "FPTrunc", OpBitcast: "Bitcast",
	OpSelect: "Select",
	OpAlloca: "Alloca", OpLoad: "Load", OpStore: "Store", OpPtrAdd: "PtrAdd", OpMemcpy: "Memcpy", OpMemmove: "Memmove", OpMemset: "Memset",
	OpCall: "Call", OpCallInd: "CallInd",
	OpAtomicLoad: "AtomicLoad", OpAtomicStore: "AtomicStore", OpAtomicAdd: "AtomicAdd", OpAtomicXchg: "AtomicXchg", OpAtomicCAS: "AtomicCAS", OpFence: "Fence",
	OpPhi: "Phi", OpCopy: "Copy",
}

func (o Op) String() string {
	if int(o) < len(opNames) && opNames[o] != "" {
		return opNames[o]
	}
	return fmt.Sprintf("Op(%d)", o)
}

// OpByName maps a printed op name back to the Op.
func OpByName(s string) (Op, bool) {
	for i, n := range opNames {
		if n == s {
			return Op(i), true
		}
	}
	return OpInvalid, false
}

// HasSideEffects reports whether a value must not be removed or reordered
// across other side-effecting values even if unused.
func (o Op) HasSideEffects() bool {
	switch o {
	case OpStore, OpMemcpy, OpMemmove, OpMemset, OpCall, OpCallInd,
		OpAtomicLoad, OpAtomicStore, OpAtomicAdd, OpAtomicXchg, OpAtomicCAS, OpFence:
		return true
	}
	return false
}

// ReadsMemory reports whether the op's result depends on memory contents.
func (o Op) ReadsMemory() bool {
	switch o {
	case OpLoad, OpCall, OpCallInd, OpAtomicLoad, OpAtomicAdd, OpAtomicXchg, OpAtomicCAS, OpMemcpy, OpMemmove:
		return true
	}
	return false
}

// IsCommutative reports whether Args[0] and Args[1] may be swapped.
func (o Op) IsCommutative() bool {
	switch o {
	case OpAdd, OpMul, OpAnd, OpOr, OpXor, OpFAdd, OpFMul, OpFMin, OpFMax:
		return true
	}
	return false
}

// Pred is a comparison predicate (stored in Value.AuxInt for ICmp/FCmp).
type Pred int64

const (
	PredEQ Pred = iota
	PredNE
	PredSLT
	PredSLE
	PredSGT
	PredSGE
	PredULT
	PredULE
	PredUGT
	PredUGE
	// float predicates: ordered comparisons are false if either is NaN,
	// except FNE which is true if either is NaN ("unordered or not equal").
	PredFEQ
	PredFNE
	PredFLT
	PredFLE
	PredFGT
	PredFGE
	PredFUNO // either is NaN
	PredFORD // neither is NaN
)

var predNames = [...]string{"eq", "ne", "slt", "sle", "sgt", "sge", "ult", "ule", "ugt", "uge",
	"feq", "fne", "flt", "fle", "fgt", "fge", "funo", "ford"}

func (p Pred) String() string {
	if p >= 0 && int(p) < len(predNames) {
		return predNames[p]
	}
	return fmt.Sprintf("pred(%d)", int64(p))
}

func PredByName(s string) (Pred, bool) {
	for i, n := range predNames {
		if n == s {
			return Pred(i), true
		}
	}
	return 0, false
}

// Swapped returns the predicate with operands exchanged (a<b == b>a).
func (p Pred) Swapped() Pred {
	switch p {
	case PredSLT:
		return PredSGT
	case PredSLE:
		return PredSGE
	case PredSGT:
		return PredSLT
	case PredSGE:
		return PredSLE
	case PredULT:
		return PredUGT
	case PredULE:
		return PredUGE
	case PredUGT:
		return PredULT
	case PredUGE:
		return PredULE
	case PredFLT:
		return PredFGT
	case PredFLE:
		return PredFGE
	case PredFGT:
		return PredFLT
	case PredFGE:
		return PredFLE
	}
	return p
}

// Inverted returns the logical negation for integer predicates.
func (p Pred) Inverted() Pred {
	switch p {
	case PredEQ:
		return PredNE
	case PredNE:
		return PredEQ
	case PredSLT:
		return PredSGE
	case PredSLE:
		return PredSGT
	case PredSGT:
		return PredSLE
	case PredSGE:
		return PredSLT
	case PredULT:
		return PredUGE
	case PredULE:
		return PredUGT
	case PredUGT:
		return PredULE
	case PredUGE:
		return PredULT
	case PredFUNO:
		return PredFORD
	case PredFORD:
		return PredFUNO
	}
	return p // float predicates other than uno/ord have no simple inverse
}

// ArgClass describes how a C-ABI argument is passed.
type ArgClass uint8

const (
	ArgScalar   ArgClass = iota // the IR value is passed as-is (int/ptr in GPR, float in XMM)
	ArgStructRegs               // the IR value is a pointer to a struct <= 16 bytes passed in registers; Classes says how
	ArgStructMem                // the IR value is a pointer to a struct passed by value on the stack (copied)
)

// EightClass is the SysV class of one eightbyte of a small struct.
type EightClass uint8

const (
	ClassInt EightClass = iota
	ClassSSE
)

// HFA describes a homogeneous floating-point aggregate (AAPCS64): a
// struct whose scalar members, through nested structs and arrays, are one
// to four values of the same float type. AArch64 passes and returns one in
// consecutive V registers, one member each, whatever its size; the x86-64
// conventions ignore it.
type HFA struct {
	N    uint8     // number of members, 0 when the struct is not an HFA
	Elem Type      // F32 or F64
	Off  [4]uint16 // byte offset of each member
}

// Contiguous reports whether the members follow each other without
// padding (Off[i] == i * the element size), as in every C struct whose
// members have no alignment attribute.
func (h HFA) Contiguous() bool {
	for i := 0; i < int(h.N); i++ {
		if int64(h.Off[i]) != int64(i)*h.Elem.Size() {
			return false
		}
	}
	return true
}

// ArgInfo is per-argument C ABI information.
type ArgInfo struct {
	Class   ArgClass
	Size    int64         // struct size for ArgStructRegs / ArgStructMem
	Classes [2]EightClass // for ArgStructRegs
	Align   int64         // struct alignment (AAPCS64 starts a 16-byte aligned one at an even register)
	HFA     HFA           // set when the struct is a homogeneous float aggregate
}

// Sig is a call signature.
type Sig struct {
	Params   []Type
	Ret      Type
	CABI     bool      // SysV C calling convention details apply
	ArgInfo  []ArgInfo // per param when CABI (nil means all scalar)
	Variadic bool      // C variadic: Params are the fixed params; extra args follow
	// RetStruct: a C function returning a struct <= 16 bytes in registers.
	// The call's LAST argument is a pointer to a buffer of RetSize bytes
	// where the backend stores the returned eightbytes; Ret is Void.
	RetStruct  bool
	RetSize    int64
	RetClasses [2]EightClass
	// RetHFA: the struct result (RetStruct or RetMem) is a homogeneous
	// float aggregate, which AAPCS64 returns in V0..V3.
	RetHFA HFA
	// RetMem: a C function returning a large struct through a hidden
	// pointer; the call's FIRST argument is that pointer (passed in RDI).
	// RetSize, when set, is the struct's size here too.
	RetMem bool
}

func (s *Sig) String() string {
	r := "("
	for i, p := range s.Params {
		if i > 0 {
			r += ", "
		}
		r += p.String()
	}
	if s.Variadic {
		r += ", ..."
	}
	r += ") " + s.Ret.String()
	if s.CABI {
		r += " cabi"
	}
	return r
}

// Value is an SSA value (or a side-effecting operation).
type Value struct {
	ID       int
	Op       Op
	Type     Type
	Args     []*Value
	Block    *Block
	AuxInt   int64
	AuxFloat float64
	Aux2     int64
	Sym      string
	Sig      *Sig
	// Pos is the source position the value was lowered from (zero if
	// unknown); see debug.go.
	Pos Pos
	// Uses counts references from Args and block controls; maintained by
	// the helper methods (SetArg, AddArg, ...) and recomputed by
	// Func.ComputeUses.
	Uses int32
}

func (v *Value) String() string { return fmt.Sprintf("v%d", v.ID) }

// IsConst reports whether v is an integer/pointer constant.
func (v *Value) IsConst() bool { return v.Op == OpConst }

// ConstInt returns the constant value normalized to the type's width
// (sign-extended).
func (v *Value) ConstInt() int64 { return NormInt(v.Type, v.AuxInt) }

// NormInt sign-extends x from the width of t.
func NormInt(t Type, x int64) int64 {
	switch t {
	case I1:
		return x & 1
	case I8:
		return int64(int8(x))
	case I16:
		return int64(int16(x))
	case I32:
		return int64(int32(x))
	}
	return x
}

func (v *Value) ConstFloat() float64 {
	if v.Type == F32 {
		return float64(float32(v.AuxFloat))
	}
	return v.AuxFloat
}

func (v *Value) SetArg(i int, a *Value) {
	v.Args[i].Uses--
	v.Args[i] = a
	a.Uses++
}

func (v *Value) AddArg(a *Value) {
	v.Args = append(v.Args, a)
	a.Uses++
}

// ResetArgs drops all args (adjusting use counts).
func (v *Value) ResetArgs() {
	for _, a := range v.Args {
		a.Uses--
	}
	v.Args = v.Args[:0]
}

// BlockKind is how a block ends.
type BlockKind uint8

const (
	BlockPlain       BlockKind = iota // goto Succs[0]
	BlockIf                           // if Controls[0] (I1) goto Succs[0] else Succs[1]
	BlockRet                          // return Controls[0] if the function returns a value
	BlockUnreachable                  // control never reaches the end (after a noreturn call)
	BlockSwitch                       // Controls[0] (int) compared against SwitchVals; Succs[i] for SwitchVals[i], last Succ is default
)

var blockKindNames = [...]string{"Plain", "If", "Ret", "Unreachable", "Switch"}

func (k BlockKind) String() string { return blockKindNames[k] }

type Block struct {
	ID         int
	Kind       BlockKind
	Values     []*Value
	Controls   []*Value
	Succs      []*Block
	Preds      []*Block
	SwitchVals []int64
	Func       *Func
	// Likely: 0 unknown, 1 Succs[0] likely, -1 Succs[1] likely (for If).
	Likely int8
	// Pos is the source position of the block's control transfer (a
	// return statement, a loop's back edge); zero if unknown.
	Pos Pos
}

func (b *Block) String() string { return fmt.Sprintf("b%d", b.ID) }

// Linkage of a function.
type Linkage uint8

const (
	LinkInternal Linkage = iota // only called from this module
	LinkExport                  // exported with its plain name (export c fn)
	LinkImport                  // declared only; resolved from a shared library
)

type Func struct {
	Name    string
	Params  []Type
	Ret     Type
	Sig     *Sig
	Blocks  []*Block // Blocks[0] is the entry
	Linkage Linkage
	ABI     uint8 // 0 = Bismuth, 1 = C
	NoReturn bool
	// Inline hints from the frontend.
	InlineHint bool
	NoInline   bool
	// Lib names the shared library for imports ("" = libc).
	Lib string
	// NoAlias[i] marks parameter i as a pointer to memory that nothing
	// else the function can reach points into: the caller's slot for an
	// aggregate result, or an aggregate argument the caller copied for
	// this call (the frontend sets it; see opt's alias analysis).
	NoAlias []bool

	// Debug information (debug.go): the declaration's position, the
	// inlined-at chains of values copied from other functions, and the
	// variables a debugger can show (Vars and DbgVals are filled only when
	// debug information is requested).
	Pos     Pos
	Inlines []InlineSite
	Vars    []*DbgVar
	DbgVals []DbgVal

	nextValueID int
	nextBlockID int
	// ParamValues[i] is the OpParam value for parameter i (in the entry block).
	ParamValues []*Value
}

const (
	ABIBismuth uint8 = 0
	ABIC       uint8 = 1
)

func (f *Func) Entry() *Block { return f.Blocks[0] }

func (f *Func) NewBlock(kind BlockKind) *Block {
	b := &Block{ID: f.nextBlockID, Kind: kind, Func: f}
	f.nextBlockID++
	f.Blocks = append(f.Blocks, b)
	return b
}

// NewValue creates a value (not yet placed in a block).
func (f *Func) NewValue(op Op, t Type, args ...*Value) *Value {
	v := &Value{ID: f.nextValueID, Op: op, Type: t}
	f.nextValueID++
	for _, a := range args {
		v.AddArg(a)
	}
	return v
}

// NumValues is an upper bound on value IDs (for dense side tables).
func (f *Func) NumValues() int { return f.nextValueID }
func (f *Func) NumBlocks() int { return f.nextBlockID }

// Append creates a value at the end of block b.
func (b *Block) NewValue(op Op, t Type, args ...*Value) *Value {
	v := b.Func.NewValue(op, t, args...)
	v.Block = b
	b.Values = append(b.Values, v)
	return v
}

// InsertBefore inserts a new value before index i in b.
func (b *Block) InsertAt(i int, v *Value) {
	v.Block = b
	b.Values = append(b.Values, nil)
	copy(b.Values[i+1:], b.Values[i:])
	b.Values[i] = v
}

func (b *Block) SetControl(v *Value) {
	for _, c := range b.Controls {
		c.Uses--
	}
	b.Controls = b.Controls[:0]
	if v != nil {
		b.Controls = append(b.Controls, v)
		v.Uses++
	}
}

// AddEdge links b -> c (appending to Succs and Preds).
func (b *Block) AddEdge(c *Block) {
	b.Succs = append(b.Succs, c)
	c.Preds = append(c.Preds, b)
}

// ComputeUses recomputes Value.Uses from scratch.
func (f *Func) ComputeUses() {
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			v.Uses = 0
		}
	}
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			for _, a := range v.Args {
				a.Uses++
			}
		}
		for _, c := range b.Controls {
			c.Uses++
		}
	}
}

// Global is a data object.
type Global struct {
	Name     string
	Data     []byte // initial contents; nil with Size > 0 means zero-filled (bss)
	Size     int64
	Align    int64
	ReadOnly bool
	Relocs   []Reloc // absolute 8-byte addresses patched in at load time
	Linkage  Linkage // LinkImport for data imported from a shared library (e.g. stderr)
	Lib      string
}

// Reloc writes the address of Sym (+Addend) into Data[Off:Off+8].
type Reloc struct {
	Off    int64
	Sym    string
	Addend int64
}

type Module struct {
	Funcs   []*Func
	Globals []*Global
	// Libs are shared libraries to link (DT_NEEDED), e.g. "libc.so.6", "libm.so.6".
	Libs []string
	// Entry is the Bismuth main function's symbol (called after runtime init
	// by the generated entry point).
	Entry string
}

func (m *Module) Func(name string) *Func {
	for _, f := range m.Funcs {
		if f.Name == name {
			return f
		}
	}
	return nil
}

func (m *Module) Global(name string) *Global {
	for _, g := range m.Globals {
		if g.Name == name {
			return g
		}
	}
	return nil
}

// NewFunc adds a function definition with the given signature. Its entry
// block holds one OpParam per parameter.
func (m *Module) NewFunc(name string, params []Type, ret Type) *Func {
	f := &Func{Name: name, Params: params, Ret: ret}
	f.Sig = &Sig{Params: params, Ret: ret}
	m.Funcs = append(m.Funcs, f)
	entry := f.NewBlock(BlockPlain)
	for i, t := range params {
		p := entry.NewValue(OpParam, t)
		p.AuxInt = int64(i)
		f.ParamValues = append(f.ParamValues, p)
	}
	return f
}

// Import declares an external function from a shared library.
func (m *Module) Import(name string, sig *Sig, lib string) *Func {
	if f := m.Func(name); f != nil {
		return f
	}
	f := &Func{Name: name, Params: sig.Params, Ret: sig.Ret, Sig: sig, Linkage: LinkImport, ABI: ABIC, Lib: lib}
	m.Funcs = append(m.Funcs, f)
	return f
}

// Float helpers for constants.
func Float32Bits(f float64) int64 { return int64(math.Float32bits(float32(f))) }
func Float64Bits(f float64) int64 { return int64(math.Float64bits(f)) }

// LibFile is the file a library named without an extension stands for on
// the target OS (linux, windows or darwin): "gfx" is libgfx.so on Linux,
// gfx.dll on Windows and libgfx.dylib on macOS, and "c" and "m" are the C
// library. Names with an extension or a directory are files already and are
// returned as they are.
func LibFile(os, lib string) string {
	if lib == "" || strings.ContainsAny(lib, "./\\") {
		return lib
	}
	switch os {
	case "windows":
		if lib == "c" || lib == "m" {
			return "ucrtbase.dll"
		}
		return strings.ToLower(lib) + ".dll"
	case "darwin":
		if lib == "c" || lib == "m" || lib == "System" {
			return "/usr/lib/libSystem.B.dylib"
		}
		return "lib" + lib + ".dylib"
	}
	switch lib {
	case "c":
		return "libc.so.6"
	case "m":
		return "libm.so.6"
	}
	return "lib" + lib + ".so"
}
