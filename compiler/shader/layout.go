package shader

import "fmt"

// BindingKind is the class of a resource binding.
type BindingKind int

const (
	BindUniform BindingKind = iota
	BindTexture
	BindSampler
	BindStorage         // read-write storage buffer
	BindStorageReadOnly // read-only storage buffer (view Slice<T>)
)

// Binding is where one resource parameter is bound, for every backend.
//
//   - Vulkan: descriptor set Set (0 for vertex and compute stages, 1 for
//     fragment stages) and binding Binding (the resource's position among
//     the entry's resource parameters). Textures are SAMPLED_IMAGE and
//     samplers SAMPLER descriptors; uniform blocks UNIFORM_BUFFER; storage
//     buffers STORAGE_BUFFER.
//   - Metal: index Metal in the stage's buffer, texture or sampler table.
//     Uniform and storage buffers share the buffer table from 0; vertex
//     buffers are at MetalVertexBufferBase + slot.
//   - D3D: register HLSL of its class: b (uniform), t (texture, read-only
//     storage), s (sampler), u (read-write storage), in space0.
type Binding struct {
	Kind    BindingKind
	Slot    int // index among the stage's bindings of the same kind
	Size    int // uniform block size, or storage element stride, in bytes
	Set     int
	Binding int
	Metal   int
	HLSL    int
}

// MetalVertexBufferBase is the Metal buffer index of vertex buffer 0.
const MetalVertexBufferBase = 16

// AssignBindings numbers the module's resource parameters.
func AssignBindings(m *Module) {
	set := 0
	if m.Stage == Fragment {
		set = 1
	}
	var nb, nUniform, nTex, nSmp, nRW, nRO, metalBuf, hlslT int
	for _, p := range m.Params {
		b := &p.Binding
		switch p.Kind {
		case PUniform:
			*b = Binding{Kind: BindUniform, Slot: nUniform, Size: p.V.T.(*Struct).Size, Metal: metalBuf, HLSL: nUniform}
			nUniform++
			metalBuf++
		case PTexture:
			*b = Binding{Kind: BindTexture, Slot: nTex, Metal: nTex, HLSL: hlslT}
			nTex++
			hlslT++
		case PSampler:
			*b = Binding{Kind: BindSampler, Slot: nSmp, Metal: nSmp, HLSL: nSmp}
			nSmp++
		case PStorage:
			bt := p.V.T.(*Buffer)
			if bt.ReadOnly {
				*b = Binding{Kind: BindStorageReadOnly, Slot: nRO, Size: bt.Stride, Metal: metalBuf, HLSL: hlslT}
				nRO++
				hlslT++
			} else {
				*b = Binding{Kind: BindStorage, Slot: nRW, Size: bt.Stride, Metal: metalBuf, HLSL: nRW}
				nRW++
			}
			metalBuf++
		default:
			continue
		}
		b.Set, b.Binding = set, nb
		p.Slot = b.Slot
		nb++
	}
}

// VertexAttr is one vertex attribute: Location in the shader, read from
// vertex buffer Buffer at byte Offset.
type VertexAttr struct {
	Location int
	Buffer   int
	Offset   int
	Format   VertexFormat
}

// VertexBuffer is the layout of one vertex buffer slot.
type VertexBuffer struct {
	Stride   int
	Instance bool
}

// VertexLayout returns a vertex stage's buffers and attributes, taken from
// its vertex parameters' struct types: one buffer per parameter, one
// attribute per field, locations numbered across parameters in order.
func VertexLayout(m *Module) ([]VertexBuffer, []VertexAttr) {
	var bufs []VertexBuffer
	var attrs []VertexAttr
	loc := 0
	for _, p := range m.ParamsOf(PVertex) {
		s := p.V.T.(*Struct)
		bufs = append(bufs, VertexBuffer{Stride: s.Size, Instance: p.Instance})
		for _, f := range s.Fields {
			attrs = append(attrs, VertexAttr{Location: loc, Buffer: p.Slot, Offset: f.Offset, Format: f.Format})
			loc++
		}
	}
	return bufs, attrs
}

// FormatOf returns the vertex format that reads t from 32-bit components.
func FormatOf(t Type) VertexFormat {
	switch v := t.(type) {
	case *Scalar:
		switch v.K {
		case Float:
			return FFloat
		case Int:
			return FInt
		case Uint:
			return FUint
		}
	case *Vector:
		base := map[ScalarKind]VertexFormat{Float: FFloat, Int: FInt, Uint: FUint}[v.Elem.K]
		if base == FNone {
			return FNone
		}
		return base + VertexFormat(v.N-1)
	}
	return FNone
}

// ---------------------------------------------------------------- GPU layout rules

// sizeAlign140 returns the size and base alignment of t in a std140
// (uniform) or std430 (storage) block.
func sizeAlignStd(t Type, std140 bool) (int, int) {
	switch v := t.(type) {
	case *Scalar:
		return 4, 4
	case *Vector:
		switch v.N {
		case 2:
			return 8, 8
		case 3:
			return 12, 16
		}
		return 16, 16
	case *Matrix:
		return 16 * v.N, 16
	case *Array:
		es, ea := sizeAlignStd(v.Elem, std140)
		stride := alignUp(es, ea)
		if std140 {
			stride = alignUp(stride, 16)
			ea = alignUp(ea, 16)
		}
		return stride * v.N, ea
	case *Struct:
		a := 4
		for _, f := range v.Fields {
			_, fa := sizeAlignStd(f.Type, std140)
			if fa > a {
				a = fa
			}
		}
		if std140 {
			a = alignUp(a, 16)
		}
		return alignUp(v.Size, a), a
	}
	return 4, 4
}

func alignUp(n, a int) int { return (n + a - 1) / a * a }

// CheckBlockLayout checks that the CPU layout of struct s (its field
// offsets and sizes) is also a valid std140 (uniform) or std430 (storage)
// layout, so the GPU reads the bytes the CPU wrote with no repacking. It
// returns a message for the first field that does not fit. A uniform
// block holds scalars, vectors, mat4 and arrays of 16-byte elements;
// storage elements hold scalars and vectors.
func CheckBlockLayout(s *Struct, uniform bool) error {
	what := "a storage buffer element"
	if uniform {
		what = "a uniform block"
	}
	for _, f := range s.Fields {
		switch ft := f.Type.(type) {
		case *Scalar:
			if ft.K == Bool {
				return fmt.Errorf("field %s: bool has no fixed size on the GPU; use u32 in %s", f.Name, what)
			}
		case *Vector:
			if ft.Elem.K == Bool {
				return fmt.Errorf("field %s: bool vectors can't be in %s", f.Name, what)
			}
		case *Matrix:
			if !uniform {
				return fmt.Errorf("field %s: %s can't hold a matrix yet", f.Name, what)
			}
		case *Array:
			if !uniform {
				return fmt.Errorf("field %s: %s can't hold an array yet", f.Name, what)
			}
			switch et := ft.Elem.(type) {
			case *Vector:
				if et.N != 4 || et.Elem.K == Bool {
					return fmt.Errorf("field %s: arrays in uniform blocks have a 16-byte element stride on the GPU; use an array of vec4 (or ivec4-sized elements) or mat4, not %s", f.Name, ft)
				}
			case *Matrix:
			default:
				return fmt.Errorf("field %s: arrays in uniform blocks have a 16-byte element stride on the GPU; use an array of vec4 or mat4, not %s", f.Name, ft)
			}
			if ft.Stride%16 != 0 {
				return fmt.Errorf("field %s: array stride %d is not a multiple of 16", f.Name, ft.Stride)
			}
		case *Struct:
			return fmt.Errorf("field %s: structs inside %s are not supported yet; put the fields in the block itself", f.Name, what)
		default:
			return fmt.Errorf("field %s: %s can't be in %s", f.Name, f.Type, what)
		}
		_, a := sizeAlignStd(f.Type, uniform)
		if f.Offset%a != 0 {
			return fmt.Errorf("field %s (%s) is at byte offset %d, but the GPU aligns it to %d bytes; add @align(%d) to the field or reorder the fields", f.Name, f.Type, f.Offset, a, a)
		}
	}
	if !uniform {
		_, a := sizeAlignStd(s, false)
		if s.Size%a != 0 {
			return fmt.Errorf("%s is %d bytes, but the GPU rounds its elements up to a multiple of %d; add padding (@pad) to make the size a multiple of %d", s.Name, s.Size, a, a)
		}
	}
	return nil
}
