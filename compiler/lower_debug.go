package compiler

// Debug information from lowering: every IR value carries the source
// position of the statement or expression it was lowered from (setPos),
// functions carry their declaration's position, and with Config.Debug the
// variables a debugger can show are recorded on the function (addVar) with
// a description of their types (dbgType). The backend turns these into
// DWARF or CodeView; none of it changes the generated code.

import (
	"git.philab.io/ryan/bismuth/compiler/ir"
)

// irPos converts a source position, caching the file's index.
func (L *Lower) irPos(p Pos) ir.Pos {
	if p.Line <= 0 {
		return ir.Pos{}
	}
	if p.File != L.posFile || L.posIdx == 0 {
		L.posFile, L.posIdx = p.File, ir.FileIndex(p.File)
	}
	return ir.Pos{File: L.posIdx, Line: int32(p.Line), Col: int32(p.Col)}
}

// setPos makes p the position of the values lowered next in the current
// function, and returns the previous one.
func (L *Lower) setPos(p Pos) ir.Pos {
	old := L.fs.pos
	if p.Line > 0 {
		L.fs.pos = L.irPos(p)
	}
	return old
}

// addVar records a source variable of the current function. storage is
// its stack slot (an Alloca) or, with ref, a pointer value that holds its
// address. param is the 1-based parameter number, or 0 for a local.
func (L *Lower) addVar(s *Symbol, t Type, storage *ir.Value, ref bool, param int) {
	if !L.Debug || s == nil || s.Name == "" || s.Name == "_" || storage == nil {
		return
	}
	f := L.fs.f
	dv := &ir.DbgVar{Name: s.Name, Type: L.dbgType(t), Pos: L.irPos(s.Pos), Param: param, Ref: ref}
	if storage.Op == ir.OpAlloca && !ref {
		dv.Slot = storage
	}
	f.Vars = append(f.Vars, dv)
	if dv.Slot == nil {
		// the address (or a parameter's value) is an SSA value: it holds
		// the variable from its definition on
		f.DbgVals = append(f.DbgVals, ir.DbgVal{Var: int32(len(f.Vars) - 1), V: storage})
	}
}

// dbgType describes t for the debugger (cached per type).
func (L *Lower) dbgType(t Type) *ir.DbgType {
	if t == nil {
		return nil
	}
	if L.dbgTypes == nil {
		L.dbgTypes = map[Type]*ir.DbgType{}
	}
	if d, ok := L.dbgTypes[t]; ok {
		return d
	}
	size, _ := L.sizeOf(t)
	d := &ir.DbgType{Name: t.String(), Size: size}
	L.dbgTypes[t] = d // before recursing: types may refer to themselves through pointers
	switch v := t.(type) {
	case *Prim:
		switch v.K {
		case KBool:
			d.Kind = ir.DbgBool
		case KI8, KI16, KI32, KI64, KUntypedInt:
			d.Kind = ir.DbgSigned
		case KU8, KU16, KU32, KU64:
			d.Kind = ir.DbgUnsigned
		case KF32, KF64, KUntypedFloat:
			d.Kind = ir.DbgFloat
		case KChar:
			d.Kind = ir.DbgChar
		case KStr:
			d.Kind = ir.DbgStruct
			u8 := L.dbgType(tU8)
			d.Fields = []ir.DbgField{
				{Name: "ptr", Off: 0, Type: &ir.DbgType{Kind: ir.DbgPointer, Name: "*u8", Size: 8, Elem: u8}},
				{Name: "len", Off: 8, Type: L.dbgType(tI64)},
				{Name: "buf", Off: 16, Type: &ir.DbgType{Kind: ir.DbgPointer, Name: "*void", Size: 8}},
			}
		case KVec2, KVec3, KVec4, KQuat, KIVec2, KIVec3:
			d.Kind = ir.DbgStruct
			et := L.dbgType(tF32)
			if v.K == KIVec2 || v.K == KIVec3 {
				et = L.dbgType(tI32)
			}
			for i := int64(0); i*4 < size; i++ {
				d.Fields = append(d.Fields, ir.DbgField{Name: string("xyzw"[i]), Off: i * 4, Type: et})
			}
		case KMat3, KMat4:
			d.Kind = ir.DbgArray
			d.Elem, d.Len = L.dbgType(tF32), size/4
		default:
			d.Kind = ir.DbgStruct
		}
	case *RangedT:
		*d = *L.dbgType(v.Base)
		d.Name = v.Name
	case *DistinctT:
		*d = *L.dbgType(v.Base)
		d.Name = v.Name
	case *PtrT:
		d.Kind, d.Elem = ir.DbgPointer, L.dbgType(v.Elem)
	case *CFnT:
		d.Kind = ir.DbgPointer
	case *EnumT:
		L.c.resolveEnum(v)
		if !v.HasPayload() {
			d.Kind = ir.DbgSigned
			break
		}
		d.Kind = ir.DbgStruct
		d.Fields = []ir.DbgField{{Name: "tag", Off: 0, Type: L.dbgType(tI32)}}
	case *StructT:
		d.Kind = ir.DbgStruct
		for _, f := range v.Fields {
			d.Fields = append(d.Fields, ir.DbgField{Name: f.Name, Off: L.fieldOffset(v, f), Type: L.dbgType(f.Type)})
		}
	case *CNamedT:
		if s, ok := L.scalarOf(v); ok && s.IsInt() {
			d.Kind = ir.DbgSigned
			break
		}
		d.Kind = ir.DbgStruct
		for _, f := range v.Fields {
			d.Fields = append(d.Fields, ir.DbgField{Name: f.Name, Off: L.fieldOffset(v, f), Type: L.dbgType(f.Type)})
		}
	case *NullableT:
		if nicheNullable(v) {
			*d = *L.dbgType(v.Elem)
			d.Name = t.String()
			break
		}
		d.Kind = ir.DbgStruct
		es, _ := L.sizeOf(v.Elem)
		d.Fields = []ir.DbgField{
			{Name: "value", Off: 0, Type: L.dbgType(v.Elem)},
			{Name: "has", Off: es, Type: L.dbgType(tBool)},
		}
	case *TupleT:
		d.Kind = ir.DbgStruct
		for i, e := range v.Elems {
			d.Fields = append(d.Fields, ir.DbgField{Name: "_" + itoa(int64(i)), Off: L.tupleOffset(v, i), Type: L.dbgType(e)})
		}
	case *ArrayT:
		d.Kind, d.Elem, d.Len = ir.DbgArray, L.dbgType(v.Elem), v.N
	case *BuiltinT:
		if v.Kind == "Slice" {
			d.Kind = ir.DbgStruct
			d.Fields = []ir.DbgField{
				{Name: "ptr", Off: 0, Type: &ir.DbgType{Kind: ir.DbgPointer, Name: "*" + typeName(v.Elem), Size: 8, Elem: L.dbgType(v.Elem)}},
				{Name: "len", Off: 8, Type: L.dbgType(tI64)},
			}
			break
		}
		d.Kind, d.Elem = ir.DbgPointer, nil
	default:
		if s, ok := L.scalarOf(t); ok {
			switch {
			case s == ir.Ptr:
				d.Kind = ir.DbgPointer
			case s.IsFloat():
				d.Kind = ir.DbgFloat
			default:
				d.Kind = ir.DbgSigned
			}
			break
		}
		d.Kind = ir.DbgStruct // opaque: a name and a size
	}
	return d
}

func typeName(t Type) string {
	if t == nil {
		return "void"
	}
	return t.String()
}
