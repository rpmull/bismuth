package shader

import (
	"encoding/binary"
	"fmt"
	"math"
)

// SPIR-V 1.3 (Vulkan 1.1), logical addressing, GLSL450 memory model.

const (
	opName                = 5
	opMemberName          = 6
	opExtInstImport       = 11
	opExtInst             = 12
	opMemoryModel         = 14
	opEntryPoint          = 15
	opExecutionMode       = 16
	opCapability          = 17
	opTypeVoid            = 19
	opTypeBool            = 20
	opTypeInt             = 21
	opTypeFloat           = 22
	opTypeVector          = 23
	opTypeMatrix          = 24
	opTypeImage           = 25
	opTypeSampler         = 26
	opTypeSampledImage    = 27
	opTypeArray           = 28
	opTypeRuntimeArray    = 29
	opTypeStruct          = 30
	opTypePointer         = 32
	opTypeFunction        = 33
	opConstantTrue        = 41
	opConstantFalse       = 42
	opConstant            = 43
	opConstantNull        = 46
	opFunction            = 54
	opFunctionParameter   = 55
	opFunctionEnd         = 56
	opFunctionCall        = 57
	opVariable            = 59
	opLoad                = 61
	opStore               = 62
	opAccessChain         = 65
	opDecorate            = 71
	opMemberDecorate      = 72
	opVectorExtractDyn    = 77
	opVectorShuffle       = 79
	opCompositeConstruct  = 80
	opCompositeExtract    = 81
	opCompositeInsert     = 82
	opTranspose           = 84
	opSampledImage        = 86
	opImageSampleImplicit = 87
	opImageSampleExplicit = 88
	opImageFetch          = 95
	opImage               = 100
	opImageQuerySizeLod   = 103
	opConvertFToU         = 109
	opConvertFToS         = 110
	opConvertSToF         = 111
	opConvertUToF         = 112
	opBitcast             = 124
	opSNegate             = 126
	opFNegate             = 127
	opIAdd                = 128
	opFAdd                = 129
	opISub                = 130
	opFSub                = 131
	opIMul                = 132
	opFMul                = 133
	opUDiv                = 134
	opSDiv                = 135
	opFDiv                = 136
	opUMod                = 137
	opSRem                = 138
	opFRem                = 140
	opMatrixTimesVector   = 145
	opMatrixTimesMatrix   = 146
	opDot                 = 148
	opAny                 = 154
	opAll                 = 155
	opLogicalEqual        = 164
	opLogicalNotEqual     = 165
	opLogicalOr           = 166
	opLogicalAnd          = 167
	opLogicalNot          = 168
	opSelect              = 169
	opIEqual              = 170
	opINotEqual           = 171
	opUGreaterThan        = 172
	opSGreaterThan        = 173
	opUGreaterThanEqual   = 174
	opSGreaterThanEqual   = 175
	opULessThan           = 176
	opSLessThan           = 177
	opULessThanEqual      = 178
	opSLessThanEqual      = 179
	opFOrdEqual           = 180
	opFUnordNotEqual      = 183
	opFOrdLessThan        = 184
	opFOrdGreaterThan     = 186
	opFOrdLessThanEqual   = 188
	opFOrdGreaterThanEq   = 190
	opShiftRightLogical   = 194
	opShiftRightArith     = 195
	opShiftLeftLogical    = 196
	opBitwiseOr           = 197
	opBitwiseXor          = 198
	opBitwiseAnd          = 199
	opNot                 = 200
	opDPdx                = 207
	opDPdy                = 208
	opFwidth              = 209
	opPhi                 = 245
	opLoopMerge           = 246
	opSelectionMerge      = 247
	opLabel               = 248
	opBranch              = 249
	opBranchConditional   = 250
	opKill                = 252
	opReturn              = 253
	opReturnValue         = 254
	opUnreachable         = 255
)

const (
	scUniformConstant = 0
	scInput           = 1
	scUniform         = 2
	scOutput          = 3
	scFunction        = 7
	scStorageBuffer   = 12
)

const (
	decBlock         = 2
	decColMajor      = 5
	decArrayStride   = 6
	decMatrixStride  = 7
	decBuiltIn       = 11
	decFlat          = 14
	decNonWritable   = 24
	decLocation      = 30
	decBinding       = 33
	decDescriptorSet = 34
	decOffset        = 35
)

const (
	biPosition           = 0
	biFragCoord          = 15
	biFrontFacing        = 17
	biFragDepth          = 22
	biWorkgroupID        = 26
	biLocalInvocationID  = 27
	biGlobalInvocationID = 28
	biLocalInvocationIdx = 29
	biVertexIndex        = 42
	biInstanceIndex      = 43
)

// GLSL.std.450 instruction numbers.
const (
	glslRound       = 1
	glslTrunc       = 3
	glslFAbs        = 4
	glslSAbs        = 5
	glslFloor       = 8
	glslCeil        = 9
	glslFract       = 10
	glslSin         = 13
	glslCos         = 14
	glslTan         = 15
	glslAsin        = 16
	glslAcos        = 17
	glslAtan        = 18
	glslAtan2       = 25
	glslPow         = 26
	glslExp         = 27
	glslLog         = 28
	glslExp2        = 29
	glslLog2        = 30
	glslSqrt        = 31
	glslInverseSqrt = 32
	glslFMin        = 37
	glslUMin        = 38
	glslSMin        = 39
	glslFMax        = 40
	glslUMax        = 41
	glslSMax        = 42
	glslFClamp      = 43
	glslUClamp      = 44
	glslSClamp      = 45
	glslFMix        = 46
	glslStep        = 48
	glslSmoothStep  = 49
	glslLength      = 66
	glslDistance    = 67
	glslCross       = 68
	glslNormalize   = 69
	glslReflect     = 71
)

type words []uint32

func (w *words) op(code int, args ...uint32) {
	*w = append(*w, uint32(len(args)+1)<<16|uint32(code))
	*w = append(*w, args...)
}

func strWords(s string) []uint32 {
	b := append([]byte(s), 0)
	for len(b)%4 != 0 {
		b = append(b, 0)
	}
	r := make([]uint32, len(b)/4)
	for i := range r {
		r[i] = binary.LittleEndian.Uint32(b[i*4:])
	}
	return r
}

type spvPtr struct {
	id     uint32
	sc     int
	t      Type // logical type of the pointee
	layout bool // the pointee has the explicit (block) layout of t
}

type spvFn struct {
	code   words
	vars   words
	cur    uint32 // current block label
	dead   bool
	ret    Type
	main   bool
	loops  []spvLoop
	varPtr map[*Var]spvPtr
}

type spvLoop struct{ merge, cont uint32 }

type spirv struct {
	m      *Module
	next   uint32
	caps   words
	header words // ext import, memory model
	entry  words
	modes  words
	debug  words
	annot  words
	types  words
	funcs  words

	glsl     uint32
	typeIDs  map[string]uint32
	consts   map[string]uint32
	layoutID map[string]uint32
	funcIDs  map[*Func]uint32
	ifaces   []uint32
	capSet   map[int]bool
	blocks   map[uint32]bool

	fn *spvFn

	// entry interface
	globals        map[*Var]spvPtr // resource params of main
	outVars        []uint32        // per output field (or one for a vec4 result)
	posOut         uint32
	depthReplacing bool
	err            error
}

// EmitSPIRV compiles m to a SPIR-V 1.3 module for Vulkan. The entry point
// is m.EntryName().
func EmitSPIRV(m *Module) (b []byte, err error) {
	s := &spirv{m: m, next: 1, typeIDs: map[string]uint32{}, consts: map[string]uint32{}, layoutID: map[string]uint32{},
		funcIDs: map[*Func]uint32{}, globals: map[*Var]spvPtr{}, capSet: map[int]bool{}, blocks: map[uint32]bool{}}
	defer func() {
		if r := recover(); r != nil {
			if e, ok := r.(spvErr); ok {
				b, err = nil, e
				return
			}
			panic(r)
		}
	}()
	s.capability(1) // Shader
	s.glsl = s.id()
	s.header.op(opExtInstImport, append([]uint32{s.glsl}, strWords("GLSL.std.450")...)...)
	s.header.op(opMemoryModel, 0, 1)
	for _, f := range m.Funcs {
		s.funcIDs[f] = s.id()
	}
	s.funcIDs[m.Main] = s.id()
	for _, f := range m.Funcs {
		s.function(f, false)
	}
	s.function(m.Main, true)
	model := map[Stage]uint32{Vertex: 0, Fragment: 4, Compute: 5}[m.Stage]
	ep := []uint32{model, s.funcIDs[m.Main]}
	ep = append(ep, strWords(m.EntryName())...)
	ep = append(ep, s.ifaces...)
	s.entry.op(opEntryPoint, ep...)
	switch m.Stage {
	case Fragment:
		s.modes.op(opExecutionMode, s.funcIDs[m.Main], 7) // OriginUpperLeft
		if s.depthReplacing {
			s.modes.op(opExecutionMode, s.funcIDs[m.Main], 12)
		}
	case Compute:
		w := m.Workgroup
		s.modes.op(opExecutionMode, s.funcIDs[m.Main], 17, uint32(w[0]), uint32(w[1]), uint32(w[2]))
	}
	var all words
	all = append(all, 0x07230203, 0x00010300, 0, s.next, 0)
	for _, sec := range []words{s.caps, s.header, s.entry, s.modes, s.debug, s.annot, s.types, s.funcs} {
		all = append(all, sec...)
	}
	out := make([]byte, len(all)*4)
	for i, w := range all {
		binary.LittleEndian.PutUint32(out[i*4:], w)
	}
	return out, nil
}

type spvErr struct{ error }

func (s *spirv) fail(f string, a ...any) { panic(spvErr{fmt.Errorf(f, a...)}) }

func (s *spirv) id() uint32 { s.next++; return s.next - 1 }

func (s *spirv) capability(c int) {
	if !s.capSet[c] {
		s.capSet[c] = true
		s.caps.op(opCapability, uint32(c))
	}
}

func (s *spirv) name(id uint32, n string) {
	s.debug.op(opName, append([]uint32{id}, strWords(n)...)...)
}

func (s *spirv) decorate(id uint32, d int, args ...uint32) {
	s.annot.op(opDecorate, append([]uint32{id, uint32(d)}, args...)...)
}

func (s *spirv) memberDecorate(id uint32, m, d int, args ...uint32) {
	s.annot.op(opMemberDecorate, append([]uint32{id, uint32(m), uint32(d)}, args...)...)
}

// ---------------------------------------------------------------- types

func (s *spirv) cached(key string, mk func(id uint32)) uint32 {
	if id, ok := s.typeIDs[key]; ok {
		return id
	}
	id := s.id()
	s.typeIDs[key] = id
	mk(id)
	return id
}

func (s *spirv) typ(t Type) uint32 {
	switch v := t.(type) {
	case *VoidT:
		return s.cached("void", func(id uint32) { s.types.op(opTypeVoid, id) })
	case *Scalar:
		switch v.K {
		case Bool:
			return s.cached("bool", func(id uint32) { s.types.op(opTypeBool, id) })
		case Int:
			return s.cached("int", func(id uint32) { s.types.op(opTypeInt, id, 32, 1) })
		case Uint:
			return s.cached("uint", func(id uint32) { s.types.op(opTypeInt, id, 32, 0) })
		}
		return s.cached("float", func(id uint32) { s.types.op(opTypeFloat, id, 32) })
	case *Vector:
		e := s.typ(v.Elem)
		return s.cached(fmt.Sprintf("v%d%d", v.Elem.K, v.N), func(id uint32) { s.types.op(opTypeVector, id, e, uint32(v.N)) })
	case *Matrix:
		c := s.typ(v.Column())
		return s.cached(fmt.Sprintf("m%d", v.N), func(id uint32) {
			s.capability(0) // Matrix (implied by Shader)
			s.types.op(opTypeMatrix, id, c, uint32(v.N))
		})
	case *Array:
		e := s.typ(v.Elem)
		n := s.constInt(TInt, uint32(v.N))
		return s.cached(fmt.Sprintf("a%p", v), func(id uint32) { s.types.op(opTypeArray, id, e, n) })
	case *Struct:
		var ms []uint32
		for _, f := range v.Fields {
			ms = append(ms, s.typ(f.Type))
		}
		return s.cached(fmt.Sprintf("s%p", v), func(id uint32) {
			s.types.op(opTypeStruct, append([]uint32{id}, ms...)...)
			s.name(id, Sanitize(v.Name))
			for i, f := range v.Fields {
				s.debug.op(opMemberName, append([]uint32{id, uint32(i)}, strWords(f.Name)...)...)
			}
		})
	case *Texture:
		f := s.typ(TFloat)
		return s.cached("image2d", func(id uint32) { s.types.op(opTypeImage, id, f, 1, 0, 0, 0, 1, 0) })
	case *SamplerT:
		return s.cached("sampler", func(id uint32) { s.types.op(opTypeSampler, id) })
	}
	s.fail("shader: no SPIR-V type for %s", t)
	return 0
}

// layoutTyp returns t with its CPU layout made explicit (Offset,
// ArrayStride, MatrixStride decorations), for uniform and storage blocks.
// Scalars, vectors and matrices are their own layout types.
func (s *spirv) layoutTyp(t Type) uint32 {
	switch v := t.(type) {
	case *Array:
		e := s.layoutTyp(v.Elem)
		n := s.constInt(TInt, uint32(v.N))
		return s.cached(fmt.Sprintf("la%p", v), func(id uint32) {
			s.types.op(opTypeArray, id, e, n)
			s.decorate(id, decArrayStride, uint32(v.Stride))
		})
	case *Struct:
		var ms []uint32
		for _, f := range v.Fields {
			ms = append(ms, s.layoutTyp(f.Type))
		}
		return s.cached(fmt.Sprintf("ls%p", v), func(id uint32) {
			s.types.op(opTypeStruct, append([]uint32{id}, ms...)...)
			s.name(id, Sanitize(v.Name)+"_layout")
			for i, f := range v.Fields {
				s.debug.op(opMemberName, append([]uint32{id, uint32(i)}, strWords(f.Name)...)...)
				s.memberDecorate(id, i, decOffset, uint32(f.Offset))
				if _, ok := f.Type.(*Matrix); ok {
					s.memberDecorate(id, i, decColMajor)
					s.memberDecorate(id, i, decMatrixStride, 16)
				} else if a, ok := f.Type.(*Array); ok {
					if _, ok := a.Elem.(*Matrix); ok {
						s.memberDecorate(id, i, decColMajor)
						s.memberDecorate(id, i, decMatrixStride, 16)
					}
				}
			}
		})
	}
	return s.typ(t)
}

func needsLayout(t Type) bool {
	switch t.(type) {
	case *Array, *Struct:
		return true
	}
	return false
}

func (s *spirv) ptrType(sc int, pointee uint32) uint32 {
	return s.cached(fmt.Sprintf("p%d/%d", sc, pointee), func(id uint32) { s.types.op(opTypePointer, id, uint32(sc), pointee) })
}

func (s *spirv) fnType(ret uint32, params []uint32) uint32 {
	key := fmt.Sprintf("f%d", ret)
	for _, p := range params {
		key += fmt.Sprintf(",%d", p)
	}
	return s.cached(key, func(id uint32) { s.types.op(opTypeFunction, append([]uint32{id, ret}, params...)...) })
}

// ---------------------------------------------------------------- constants

func (s *spirv) constInt(t *Scalar, v uint32) uint32 {
	return s.constant(&Const{T: t, Bits: v})
}

func (s *spirv) constFloat(f float32) uint32 {
	return s.constant(&Const{T: TFloat, Bits: math.Float32bits(f)})
}

func (s *spirv) constant(c *Const) uint32 {
	tid := s.typ(c.T)
	key := fmt.Sprintf("%d:%d", c.T.K, c.Bits)
	if id, ok := s.consts[key]; ok {
		return id
	}
	id := s.id()
	s.consts[key] = id
	if c.T.K == Bool {
		if c.Bits != 0 {
			s.types.op(opConstantTrue, tid, id)
		} else {
			s.types.op(opConstantFalse, tid, id)
		}
	} else {
		s.types.op(opConstant, tid, id, c.Bits)
	}
	return id
}

func (s *spirv) null(t Type) uint32 {
	tid := s.typ(t)
	key := fmt.Sprintf("null%d", tid)
	if id, ok := s.consts[key]; ok {
		return id
	}
	id := s.id()
	s.consts[key] = id
	s.types.op(opConstantNull, tid, id)
	return id
}

// ---------------------------------------------------------------- globals

func (s *spirv) global(t uint32, sc int, name string) uint32 {
	id := s.id()
	s.types.op(opVariable, s.ptrType(sc, t), id, uint32(sc))
	s.name(id, name)
	if sc == scInput || sc == scOutput {
		s.ifaces = append(s.ifaces, id)
	}
	return id
}

func (s *spirv) builtinVar(t Type, sc, bi int, name string) uint32 {
	id := s.global(s.typ(t), sc, name)
	s.decorate(id, decBuiltIn, uint32(bi))
	return id
}

func (s *spirv) locVar(t Type, sc, loc int, flat bool, name string) uint32 {
	id := s.global(s.typ(t), sc, name)
	s.decorate(id, decLocation, uint32(loc))
	if flat {
		s.decorate(id, decFlat)
	}
	return id
}

func isIntTyped(t Type) bool {
	sc := ScalarOf(t)
	return sc != nil && (sc.K == Int || sc.K == Uint)
}

// ---------------------------------------------------------------- functions

func (s *spirv) emit(code int, args ...uint32) { s.fn.code.op(code, args...) }

// value emits an instruction producing a value of type t and returns its id.
func (s *spirv) value(code int, t Type, args ...uint32) uint32 {
	id := s.id()
	s.emit(code, append([]uint32{s.typ(t), id}, args...)...)
	return id
}

func (s *spirv) valueT(code int, tid uint32, args ...uint32) uint32 {
	id := s.id()
	s.emit(code, append([]uint32{tid, id}, args...)...)
	return id
}

func (s *spirv) label(id uint32) {
	s.emit(opLabel, id)
	s.fn.cur = id
	s.fn.dead = false
}

func (s *spirv) terminate(code int, args ...uint32) {
	if s.fn.dead {
		return
	}
	s.emit(code, args...)
	s.fn.dead = true
}

func (s *spirv) localVar(t uint32, name string) uint32 {
	id := s.id()
	s.fn.vars.op(opVariable, s.ptrType(scFunction, t), id, scFunction)
	if name != "" {
		s.name(id, name)
	}
	return id
}

func (s *spirv) function(f *Func, main bool) {
	fid := s.funcIDs[f]
	s.fn = &spvFn{ret: f.Ret, main: main, varPtr: map[*Var]spvPtr{}}
	ret := s.typ(f.Ret)
	if main {
		ret = s.typ(TVoid)
	}
	var ptypes []uint32
	if !main {
		for _, p := range f.Params {
			if IsResource(p.T) {
				ptypes = append(ptypes, s.ptrType(scUniformConstant, s.typ(p.T)))
			} else {
				ptypes = append(ptypes, s.typ(p.T))
			}
		}
	}
	ft := s.fnType(ret, ptypes)
	var head words
	head.op(opFunction, ret, fid, 0, ft)
	s.name(fid, Sanitize(f.Name))
	var paramIDs []uint32
	if !main {
		for i := range f.Params {
			pid := s.id()
			head.op(opFunctionParameter, ptypes[i], pid)
			paramIDs = append(paramIDs, pid)
		}
	}
	entryLabel := s.id()
	s.label(entryLabel)
	if main {
		s.entryInputs()
	} else {
		for i, p := range f.Params {
			if IsResource(p.T) {
				s.fn.varPtr[p] = spvPtr{id: paramIDs[i], sc: scUniformConstant, t: p.T}
				continue
			}
			v := s.localVar(s.typ(p.T), Sanitize(p.Name))
			s.emit(opStore, v, paramIDs[i])
			s.fn.varPtr[p] = spvPtr{id: v, sc: scFunction, t: p.T}
		}
	}
	s.stmts(f.Body)
	if !s.fn.dead {
		if _, ok := f.Ret.(*VoidT); ok || main {
			s.ret(nil)
		} else {
			s.terminate(opUnreachable)
		}
	}
	// the variables go at the start of the first block, after its label
	code := s.fn.code
	s.funcs = append(s.funcs, head...)
	s.funcs = append(s.funcs, code[:2]...) // OpLabel
	s.funcs = append(s.funcs, s.fn.vars...)
	s.funcs = append(s.funcs, code[2:]...)
	s.funcs.op(opFunctionEnd)
	s.fn = nil
}

// entryInputs creates the entry's interface variables and initializes
// main's parameters from them.
func (s *spirv) entryInputs() {
	m := s.m
	loc := 0
	for _, p := range m.Params {
		v := p.V
		switch p.Kind {
		case PVertex:
			st := v.T.(*Struct)
			var parts []uint32
			for _, f := range st.Fields {
				g := s.locVar(f.Type, scInput, loc, false, fmt.Sprintf("in_%s_%s", Sanitize(v.Name), Sanitize(f.Name)))
				loc++
				parts = append(parts, s.value(opLoad, f.Type, g))
			}
			s.initParam(v, s.value(opCompositeConstruct, st, parts...))
		case PVaryings:
			st := v.T.(*Struct)
			var parts []uint32
			n := 0
			for _, f := range st.Fields {
				var g uint32
				if f.Position {
					g = s.builtinVar(Vec(TFloat, 4), scInput, biFragCoord, "frag_coord")
				} else {
					g = s.locVar(f.Type, scInput, n, f.Flat || isIntTyped(f.Type), "in_"+Sanitize(f.Name))
					n++
				}
				parts = append(parts, s.value(opLoad, f.Type, g))
			}
			s.initParam(v, s.value(opCompositeConstruct, st, parts...))
		case PUniform:
			st := v.T.(*Struct)
			lt := s.layoutTyp(st)
			if !s.blocks[lt] {
				s.blocks[lt] = true
				s.decorate(lt, decBlock)
			}
			g := s.global(lt, scUniform, "u_"+Sanitize(v.Name))
			s.bind(g, p)
			raw := s.valueT(opLoad, lt, g)
			s.initParam(v, s.toLogical(raw, st))
		case PTexture, PSampler:
			g := s.global(s.typ(v.T), scUniformConstant, Sanitize(v.Name))
			s.bind(g, p)
			s.fn.varPtr[v] = spvPtr{id: g, sc: scUniformConstant, t: v.T}
		case PStorage:
			bt := v.T.(*Buffer)
			el := s.layoutTyp(bt.Elem)
			arr := s.cached(fmt.Sprintf("rt%d/%d", el, bt.Stride), func(id uint32) {
				s.types.op(opTypeRuntimeArray, id, el)
				s.decorate(id, decArrayStride, uint32(bt.Stride))
			})
			blk := s.id()
			s.types.op(opTypeStruct, blk, arr)
			s.name(blk, Sanitize(v.Name)+"_block")
			s.decorate(blk, decBlock)
			s.memberDecorate(blk, 0, decOffset, 0)
			if bt.ReadOnly {
				s.memberDecorate(blk, 0, decNonWritable)
			}
			g := s.global(blk, scStorageBuffer, Sanitize(v.Name))
			s.bind(g, p)
			s.fn.varPtr[v] = spvPtr{id: g, sc: scStorageBuffer, t: v.T}
		case PBuiltin:
			var g uint32
			var raw uint32
			switch p.Builtin {
			case BVertexIndex:
				g = s.builtinVar(TInt, scInput, biVertexIndex, "vertex_index")
				raw = s.value(opLoad, TInt, g)
			case BInstanceIndex:
				g = s.builtinVar(TInt, scInput, biInstanceIndex, "instance_index")
				raw = s.value(opLoad, TInt, g)
			case BFrontFacing:
				g = s.builtinVar(TBool, scInput, biFrontFacing, "front_facing")
				raw = s.value(opLoad, TBool, g)
			case BLocalIndex:
				g = s.builtinVar(TUint, scInput, biLocalInvocationIdx, "local_index")
				raw = s.value(opBitcast, TInt, s.value(opLoad, TUint, g))
			default:
				bi := map[BuiltinVar]int{BGlobalID: biGlobalInvocationID, BLocalID: biLocalInvocationID, BGroupID: biWorkgroupID}[p.Builtin]
				u3 := Vec(TUint, 3)
				g = s.builtinVar(u3, scInput, bi, Sanitize(p.Builtin.String()))
				raw = s.value(opBitcast, Vec(TInt, 3), s.value(opLoad, u3, g))
			}
			s.initParam(v, raw)
		}
	}
	// outputs
	switch out := m.Out.(type) {
	case *Struct:
		n := 0
		for _, f := range out.Fields {
			switch {
			case f.Position:
				s.posOut = s.builtinVar(Vec(TFloat, 4), scOutput, biPosition, "position")
				s.outVars = append(s.outVars, s.posOut)
			case f.Depth:
				s.outVars = append(s.outVars, s.builtinVar(TFloat, scOutput, biFragDepth, "frag_depth"))
				s.depthReplacing = true
			default:
				flat := m.Stage == Vertex && (f.Flat || isIntTyped(f.Type))
				s.outVars = append(s.outVars, s.locVar(f.Type, scOutput, n, flat, "out_"+Sanitize(f.Name)))
				n++
			}
		}
	case *Vector:
		s.outVars = append(s.outVars, s.locVar(out, scOutput, 0, false, "out_color"))
	}
}

func (s *spirv) bind(g uint32, p *Param) {
	s.decorate(g, decDescriptorSet, uint32(p.Binding.Set))
	s.decorate(g, decBinding, uint32(p.Binding.Binding))
}

func (s *spirv) initParam(v *Var, val uint32) {
	pv := s.localVar(s.typ(v.T), Sanitize(v.Name))
	s.emit(opStore, pv, val)
	s.fn.varPtr[v] = spvPtr{id: pv, sc: scFunction, t: v.T}
}

// toLogical converts a value of t's layout type to t.
func (s *spirv) toLogical(id uint32, t Type) uint32 {
	return s.convertLayout(id, t, true)
}

func (s *spirv) toLayout(id uint32, t Type) uint32 {
	return s.convertLayout(id, t, false)
}

func (s *spirv) convertLayout(id uint32, t Type, toLogical bool) uint32 {
	if !needsLayout(t) {
		return id
	}
	src, dst := s.layoutTyp, s.typ
	if !toLogical {
		src, dst = s.typ, s.layoutTyp
	}
	var parts []uint32
	switch v := t.(type) {
	case *Struct:
		for i, f := range v.Fields {
			e := s.valueT(opCompositeExtract, src(f.Type), id, uint32(i))
			parts = append(parts, s.convertLayout(e, f.Type, toLogical))
		}
	case *Array:
		for i := 0; i < v.N; i++ {
			e := s.valueT(opCompositeExtract, src(v.Elem), id, uint32(i))
			parts = append(parts, s.convertLayout(e, v.Elem, toLogical))
		}
	}
	return s.valueT(opCompositeConstruct, dst(t), parts...)
}

// ---------------------------------------------------------------- statements

func (s *spirv) stmts(list []Stmt) {
	for _, st := range list {
		if s.fn.dead {
			return
		}
		s.stmt(st)
	}
}

func (s *spirv) stmt(st Stmt) {
	switch v := st.(type) {
	case *Local:
		p := s.localVar(s.typ(v.V.T), Sanitize(v.V.Name))
		s.fn.varPtr[v.V] = spvPtr{id: p, sc: scFunction, t: v.V.T}
		var val uint32
		if v.Init != nil {
			val = s.expr(v.Init)
		} else {
			val = s.null(v.V.T)
		}
		s.emit(opStore, p, val)
	case *Assign:
		val := s.expr(v.R)
		p := s.place(v.L)
		s.store(p, val)
	case *Eval:
		s.expr(v.X)
	case *If:
		c := s.expr(v.C)
		then, els, merge := s.id(), s.id(), s.id()
		if len(v.Else) == 0 {
			els = merge
		}
		s.emit(opSelectionMerge, merge, 0)
		s.terminate(opBranchConditional, c, then, els)
		s.label(then)
		s.stmts(v.Then)
		s.terminate(opBranch, merge)
		if len(v.Else) > 0 {
			s.label(els)
			s.stmts(v.Else)
			s.terminate(opBranch, merge)
		}
		s.label(merge)
	case *Loop:
		header, body, cont, merge := s.id(), s.id(), s.id(), s.id()
		s.terminate(opBranch, header)
		s.label(header)
		s.emit(opLoopMerge, merge, cont, 0)
		if v.C == nil {
			s.terminate(opBranch, body)
		} else {
			cb := s.id()
			s.terminate(opBranch, cb)
			s.label(cb)
			s.fn.loops = append(s.fn.loops, spvLoop{merge: merge, cont: cont})
			c := s.expr(v.C)
			s.fn.loops = s.fn.loops[:len(s.fn.loops)-1]
			s.terminate(opBranchConditional, c, body, merge)
		}
		s.label(body)
		s.fn.loops = append(s.fn.loops, spvLoop{merge: merge, cont: cont})
		s.stmts(v.Body)
		s.terminate(opBranch, cont)
		s.label(cont)
		s.stmts(v.Cont)
		s.fn.loops = s.fn.loops[:len(s.fn.loops)-1]
		s.terminate(opBranch, header)
		s.label(merge)
	case *Break:
		s.terminate(opBranch, s.fn.loops[len(s.fn.loops)-1].merge)
	case *Continue:
		s.terminate(opBranch, s.fn.loops[len(s.fn.loops)-1].cont)
	case *Return:
		s.ret(v.X)
	case *Discard:
		s.terminate(opKill)
	default:
		s.fail("shader: SPIR-V: statement %T", st)
	}
}

func (s *spirv) ret(x Expr) {
	if !s.fn.main {
		if x == nil {
			s.terminate(opReturn)
			return
		}
		s.terminate(opReturnValue, s.expr(x))
		return
	}
	if x != nil {
		val := s.expr(x)
		switch out := s.m.Out.(type) {
		case *Struct:
			for i, f := range out.Fields {
				e := s.value(opCompositeExtract, f.Type, val, uint32(i))
				if f.Position {
					// Bismuth clip space has y up (D3D, Metal); Vulkan's has y down.
					y := s.value(opCompositeExtract, TFloat, e, 1)
					e = s.value(opCompositeInsert, f.Type, s.value(opFNegate, TFloat, y), e, 1)
				}
				s.emit(opStore, s.outVars[i], e)
			}
		case *Vector:
			s.emit(opStore, s.outVars[0], val)
		}
	}
	s.terminate(opReturn)
}

// ---------------------------------------------------------------- places

// place returns a pointer to the place e (a variable, or a member or
// element chain rooted at one or at a storage buffer element).
func (s *spirv) place(e Expr) spvPtr {
	switch v := e.(type) {
	case *Ref:
		p, ok := s.fn.varPtr[v.V]
		if !ok {
			s.fail("shader: SPIR-V: variable %s used before its declaration", v.V.Name)
		}
		return p
	case *Member:
		b := s.place(v.X)
		mt := v.Type()
		return s.chain(b, mt, s.constInt(TInt, uint32(v.I)))
	case *Index:
		b := s.place(v.X)
		return s.chain(b, v.Type(), s.expr(v.I))
	case *BufElem:
		b := s.place(&Ref{V: v.Buf})
		el := v.Type()
		pt := s.ptrType(scStorageBuffer, s.layoutTyp(el))
		id := s.valueT(opAccessChain, pt, b.id, s.constInt(TInt, 0), s.expr(v.I))
		return spvPtr{id: id, sc: scStorageBuffer, t: el, layout: true}
	}
	s.fail("shader: SPIR-V: %T is not a place", e)
	return spvPtr{}
}

func (s *spirv) chain(b spvPtr, t Type, idx uint32) spvPtr {
	pointee := s.typ(t)
	if b.layout {
		pointee = s.layoutTyp(t)
	}
	id := s.valueT(opAccessChain, s.ptrType(b.sc, pointee), b.id, idx)
	return spvPtr{id: id, sc: b.sc, t: t, layout: b.layout}
}

func (s *spirv) load(p spvPtr) uint32 {
	if p.layout {
		return s.toLogical(s.valueT(opLoad, s.layoutTyp(p.t), p.id), p.t)
	}
	return s.value(opLoad, p.t, p.id)
}

func (s *spirv) store(p spvPtr, val uint32) {
	if p.layout {
		val = s.toLayout(val, p.t)
	}
	s.emit(opStore, p.id, val)
}

// isPlace reports whether e is a place expression whose root is a
// variable this function can address.
func (s *spirv) isPlace(e Expr) bool {
	switch v := e.(type) {
	case *Ref:
		_, ok := s.fn.varPtr[v.V]
		return ok && !IsResource(v.V.T)
	case *Member:
		return s.isPlace(v.X)
	case *Index:
		return s.isPlace(v.X)
	case *BufElem:
		return true
	}
	return false
}

// ---------------------------------------------------------------- expressions

func (s *spirv) exprs(es []Expr) []uint32 {
	var r []uint32
	for _, e := range es {
		r = append(r, s.expr(e))
	}
	return r
}

func (s *spirv) expr(e Expr) uint32 {
	switch v := e.(type) {
	case *Const:
		return s.constant(v)
	case *Ref:
		if IsResource(v.V.T) {
			s.fail("shader: SPIR-V: %s can't be used as a value", v.V.Name)
		}
		return s.load(s.place(v))
	case *BufElem:
		return s.load(s.place(v))
	case *Member:
		if s.isPlace(v) {
			return s.load(s.place(v))
		}
		x := s.expr(v.X)
		return s.value(opCompositeExtract, v.Type(), x, uint32(v.I))
	case *Index:
		if s.isPlace(v) {
			return s.load(s.place(v))
		}
		x := s.expr(v.X)
		if _, ok := v.X.Type().(*Vector); ok {
			return s.value(opVectorExtractDyn, v.Type(), x, s.expr(v.I))
		}
		// an array or matrix value indexed at run time: through a temporary
		tmp := s.localVar(s.typ(v.X.Type()), "")
		s.emit(opStore, tmp, x)
		p := s.chain(spvPtr{id: tmp, sc: scFunction, t: v.X.Type()}, v.Type(), s.expr(v.I))
		return s.load(p)
	case *Swizzle:
		x := s.expr(v.X)
		args := []uint32{x, x}
		for _, c := range v.Comps {
			args = append(args, uint32(c))
		}
		return s.value(opVectorShuffle, v.Type(), args...)
	case *Unary:
		x := s.expr(v.X)
		sc := ScalarOf(v.X.Type())
		switch v.Op {
		case "-":
			if sc.K == Float {
				return s.value(opFNegate, v.Type(), x)
			}
			return s.value(opSNegate, v.Type(), x)
		case "!":
			return s.value(opLogicalNot, v.Type(), x)
		case "~":
			return s.value(opNot, v.Type(), x)
		}
	case *Binary:
		return s.binary(v)
	case *Call:
		var args []uint32
		for i, a := range v.Args {
			if IsResource(v.F.Params[i].T) {
				args = append(args, s.place(a).id)
			} else {
				args = append(args, s.expr(a))
			}
		}
		return s.value(opFunctionCall, v.F.Ret, append([]uint32{s.funcIDs[v.F]}, args...)...)
	case *Builtin:
		return s.builtin(v)
	case *Construct:
		args := s.exprs(v.Args)
		if vt, ok := v.T.(*Vector); ok && len(args) == 1 {
			if _, isS := v.Args[0].Type().(*Scalar); isS {
				for len(args) < vt.N {
					args = append(args, args[0])
				}
			}
		}
		if mt, ok := v.T.(*Matrix); ok && len(args) == 1 {
			if _, isS := v.Args[0].Type().(*Scalar); isS {
				// a diagonal matrix
				z := s.constFloat(0)
				var cols []uint32
				for c := 0; c < mt.N; c++ {
					var comps []uint32
					for r := 0; r < mt.N; r++ {
						if r == c {
							comps = append(comps, args[0])
						} else {
							comps = append(comps, z)
						}
					}
					cols = append(cols, s.value(opCompositeConstruct, mt.Column(), comps...))
				}
				args = cols
			}
		}
		return s.value(opCompositeConstruct, v.T, args...)
	case *Convert:
		return s.convert(s.expr(v.X), v.X.Type(), v.T)
	case *Select:
		c := s.expr(v.C)
		return s.lazy(c, v.Type(), func() uint32 { return s.expr(v.A) }, func() uint32 { return s.expr(v.B) })
	}
	s.fail("shader: SPIR-V: expression %T", e)
	return 0
}

// lazy evaluates a or b depending on c, through a selection construct
// joined by a phi.
func (s *spirv) lazy(c uint32, t Type, a, b func() uint32) uint32 {
	ta, tb, merge := s.id(), s.id(), s.id()
	s.emit(opSelectionMerge, merge, 0)
	s.terminate(opBranchConditional, c, ta, tb)
	s.label(ta)
	va := a()
	fromA := s.fn.cur
	s.terminate(opBranch, merge)
	s.label(tb)
	vb := b()
	fromB := s.fn.cur
	s.terminate(opBranch, merge)
	s.label(merge)
	return s.value(opPhi, t, va, fromA, vb, fromB)
}

func (s *spirv) binary(v *Binary) uint32 {
	if v.Op == "&&" || v.Op == "||" {
		l := s.expr(v.L)
		short := l
		if v.Op == "&&" {
			return s.lazy(l, TBool, func() uint32 { return s.expr(v.R) }, func() uint32 { return short })
		}
		return s.lazy(l, TBool, func() uint32 { return short }, func() uint32 { return s.expr(v.R) })
	}
	l := s.expr(v.L)
	r := s.expr(v.R)
	t := v.Type()
	lt := v.L.Type()
	sc := ScalarOf(lt)
	if _, ok := lt.(*Matrix); ok && v.Op == "*" {
		if _, rv := v.R.Type().(*Vector); rv {
			return s.value(opMatrixTimesVector, t, l, r)
		}
		return s.value(opMatrixTimesMatrix, t, l, r)
	}
	f, sg := sc.K == Float, sc.K == Int
	pick := func(fo, so, uo int) int {
		switch {
		case f:
			return fo
		case sg:
			return so
		}
		return uo
	}
	var op int
	switch v.Op {
	case "+":
		op = pick(opFAdd, opIAdd, opIAdd)
	case "-":
		op = pick(opFSub, opISub, opISub)
	case "*":
		op = pick(opFMul, opIMul, opIMul)
	case "/":
		op = pick(opFDiv, opSDiv, opUDiv)
	case "%":
		op = pick(opFRem, opSRem, opUMod)
	case "&":
		op = opBitwiseAnd
		if sc.K == Bool {
			op = opLogicalAnd
		}
	case "|":
		op = opBitwiseOr
		if sc.K == Bool {
			op = opLogicalOr
		}
	case "^":
		op = opBitwiseXor
		if sc.K == Bool {
			op = opLogicalNotEqual
		}
	case "<<":
		op = opShiftLeftLogical
	case ">>":
		op = opShiftRightLogical
		if sg {
			op = opShiftRightArith
		}
	case "==":
		op = pick(opFOrdEqual, opIEqual, opIEqual)
		if sc.K == Bool {
			op = opLogicalEqual
		}
	case "!=":
		op = pick(opFUnordNotEqual, opINotEqual, opINotEqual)
		if sc.K == Bool {
			op = opLogicalNotEqual
		}
	case "<":
		op = pick(opFOrdLessThan, opSLessThan, opULessThan)
	case "<=":
		op = pick(opFOrdLessThanEqual, opSLessThanEqual, opULessThanEqual)
	case ">":
		op = pick(opFOrdGreaterThan, opSGreaterThan, opUGreaterThan)
	case ">=":
		op = pick(opFOrdGreaterThanEq, opSGreaterThanEqual, opUGreaterThanEqual)
	default:
		s.fail("shader: SPIR-V: operator %s", v.Op)
	}
	return s.value(op, t, l, r)
}

func (s *spirv) convert(x uint32, from, to Type) uint32 {
	fs, ts := ScalarOf(from), ScalarOf(to)
	if fs.K == ts.K {
		return x
	}
	switch {
	case ts.K == Bool:
		return s.value(opINotEqualOrF(fs), to, x, s.zeroOf(from))
	case fs.K == Bool:
		one, zero := s.oneOf(to), s.zeroOf(to)
		return s.value(opSelect, to, x, one, zero)
	case fs.K == Float && ts.K == Int:
		return s.value(opConvertFToS, to, x)
	case fs.K == Float && ts.K == Uint:
		return s.value(opConvertFToU, to, x)
	case fs.K == Int && ts.K == Float:
		return s.value(opConvertSToF, to, x)
	case fs.K == Uint && ts.K == Float:
		return s.value(opConvertUToF, to, x)
	}
	return s.value(opBitcast, to, x) // int <-> uint
}

func opINotEqualOrF(s *Scalar) int {
	if s.K == Float {
		return opFUnordNotEqual
	}
	return opINotEqual
}

func (s *spirv) splat(t Type, c uint32) uint32 {
	if v, ok := t.(*Vector); ok {
		var a []uint32
		for i := 0; i < v.N; i++ {
			a = append(a, c)
		}
		return s.value(opCompositeConstruct, t, a...)
	}
	return c
}

func (s *spirv) zeroOf(t Type) uint32 {
	sc := ScalarOf(t)
	return s.splat(t, s.constInt(sc, 0))
}

func (s *spirv) oneOf(t Type) uint32 {
	sc := ScalarOf(t)
	if sc.K == Float {
		return s.splat(t, s.constFloat(1))
	}
	return s.splat(t, s.constInt(sc, 1))
}

func (s *spirv) ext(t Type, inst int, args ...uint32) uint32 {
	return s.value(opExtInst, t, append([]uint32{s.glsl, uint32(inst)}, args...)...)
}

func (s *spirv) builtin(v *Builtin) uint32 {
	switch v.Op {
	case BSample, BSampleLevel, BLoad, BTexSize:
		return s.texture(v)
	}
	args := s.exprs(v.Args)
	var sc *Scalar
	if len(v.Args) > 0 {
		sc = ScalarOf(v.Args[0].Type())
	}
	byKind := func(fo, so, uo int) int {
		switch sc.K {
		case Float:
			return fo
		case Int:
			return so
		}
		return uo
	}
	switch v.Op {
	case BAbs:
		if sc.K == Uint {
			return args[0]
		}
		return s.ext(v.T, byKind(glslFAbs, glslSAbs, glslSAbs), args...)
	case BMin:
		return s.ext(v.T, byKind(glslFMin, glslSMin, glslUMin), args...)
	case BMax:
		return s.ext(v.T, byKind(glslFMax, glslSMax, glslUMax), args...)
	case BClamp:
		return s.ext(v.T, byKind(glslFClamp, glslSClamp, glslUClamp), args...)
	case BDot:
		return s.value(opDot, v.T, args...)
	case BTranspose:
		return s.value(opTranspose, v.T, args...)
	case BDdx:
		return s.value(opDPdx, v.T, args...)
	case BDdy:
		return s.value(opDPdy, v.T, args...)
	case BFwidth:
		return s.value(opFwidth, v.T, args...)
	case BAll:
		return s.value(opAll, v.T, args...)
	case BAny:
		return s.value(opAny, v.T, args...)
	}
	inst, ok := map[BuiltinOp]int{BMix: glslFMix, BStep: glslStep, BSmoothstep: glslSmoothStep, BFloor: glslFloor,
		BCeil: glslCeil, BRound: glslRound, BTrunc: glslTrunc, BFract: glslFract, BSqrt: glslSqrt,
		BInverseSqrt: glslInverseSqrt, BPow: glslPow, BExp: glslExp, BExp2: glslExp2, BLog: glslLog, BLog2: glslLog2,
		BSin: glslSin, BCos: glslCos, BTan: glslTan, BAsin: glslAsin, BAcos: glslAcos, BAtan: glslAtan,
		BAtan2: glslAtan2, BCross: glslCross, BLength: glslLength, BDistance: glslDistance,
		BNormalize: glslNormalize, BReflect: glslReflect}[v.Op]
	if !ok {
		s.fail("shader: SPIR-V: builtin %s", v.Op)
	}
	return s.ext(v.T, inst, args...)
}

func (s *spirv) texture(v *Builtin) uint32 {
	img := s.value(opLoad, TTexture, s.place(v.Args[0]).id)
	switch v.Op {
	case BLoad:
		return s.value(opImageFetch, v.T, img, s.expr(v.Args[1]), 2, s.constInt(TInt, 0))
	case BTexSize:
		s.capability(50) // ImageQuery
		return s.value(opImageQuerySizeLod, v.T, img, s.constInt(TInt, 0))
	}
	smp := s.value(opLoad, TSampler, s.place(v.Args[1]).id)
	sit := s.cached("sampledimage", func(id uint32) { s.types.op(opTypeSampledImage, id, s.typ(TTexture)) })
	si := s.valueT(opSampledImage, sit, img, smp)
	uv := s.expr(v.Args[2])
	if v.Op == BSample && s.m.Stage == Fragment {
		return s.value(opImageSampleImplicit, v.T, si, uv)
	}
	lod := s.constFloat(0)
	if v.Op == BSampleLevel {
		lod = s.expr(v.Args[3])
	}
	return s.value(opImageSampleExplicit, v.T, si, uv, 2, lod)
}
