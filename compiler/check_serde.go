package compiler

// core.serialize(view T v, ref W w) and core.deserialize<T>(ref R r)
// walk a value's type with generated code (lower_serde.go), calling
// methods of a writer or reader struct for each part: std.encoding.json's
// Writer and Reader are the ones std has. These checks say which types
// have such a form and that the writer or reader has the methods.

var serializeMethods = []string{"writeNull", "writeBool", "writeInt", "writeUint", "writeFloat", "writeStr",
	"writeChar", "beginArray", "endArray", "beginObject", "endObject", "key"}

var deserializeMethods = []string{"readNull", "readBool", "readInt", "readUint", "readFloat", "readStr",
	"readChar", "beginArray", "more", "wrongLen", "beginObject", "nextKey", "keyIs", "key", "skipValue",
	"missing", "duplicate", "readTag", "badTag", "ok"}

// checkSerde checks that t can be written to w (or read from r when dec)
// and records the default values of the struct fields a reader may find
// missing.
func (c *Checker) checkSerde(t, rw Type, dec bool, p Pos) {
	name := "core.serialize"
	methods := serializeMethods
	if dec {
		name = "core.deserialize"
		methods = deserializeMethods
	}
	if _, ok := rw.(*StructT); !ok {
		c.errf(p, "%s needs a %s struct, got %s", name, map[bool]string{false: "writer", true: "reader"}[dec], rw)
		return
	}
	for _, m := range methods {
		if c.findMethodQuiet(rw, m) == nil {
			c.errf(p, "%s: %s has no method %s", name, rw, m)
			return
		}
	}
	c.checkSerdeType(t, dec, p, map[Type]bool{})
}

func (c *Checker) checkSerdeType(t Type, dec bool, p Pos, seen map[Type]bool) {
	if seen[t] {
		return
	}
	seen[t] = true
	bad := func(why string) {
		c.errf(p, "%s cannot be serialized%s", t, why)
	}
	switch v := t.(type) {
	case *Prim:
		switch v.K {
		case KBool, KI8, KI16, KI32, KI64, KU8, KU16, KU32, KU64, KF32, KF64, KChar, KStr:
			return
		}
		bad("")
	case *RangedT:
		if dec && v.IsF {
			bad(": a ranged float is not range-checked when read yet")
			return
		}
		c.checkSerdeType(v.Base, dec, p, seen)
	case *DistinctT:
		c.checkSerdeType(v.Base, dec, p, seen)
	case *StructT:
		if v.Decl == c.listDecl {
			c.checkSerdeType(v.Args[0], dec, p, seen)
			return
		}
		if v.Decl == c.mapDecl {
			if !isStr(v.Args[0]) {
				bad(": map keys must be str")
				return
			}
			c.checkSerdeType(v.Args[1], dec, p, seen)
			return
		}
		if isMathStruct(v) {
			return // an array of its components
		}
		if v.Mod != nil && v.Mod.IsStd {
			bad("")
			return
		}
		c.resolveStruct(v)
		for _, f := range v.Fields {
			if f.Priv {
				// not written; read back as its default
				if dec && f.Default != nil {
					c.serdeDefault(v, f)
				}
				continue
			}
			if _, isPtr := f.Type.(*PtrT); isPtr {
				bad(": field " + f.Name + " is a raw pointer")
				return
			}
			c.checkSerdeType(f.Type, dec, p, seen)
			if dec && f.Default != nil {
				c.serdeDefault(v, f)
			}
		}
	case *EnumT:
		c.resolveEnum(v)
		if v.HasPayload() {
			bad(": only enums without data are written, as their variant's name")
		}
	case *NullableT:
		if nicheNullable(t) {
			bad("")
			return
		}
		c.checkSerdeType(v.Elem, dec, p, seen)
	case *TupleT:
		for _, e := range v.Elems {
			c.checkSerdeType(e, dec, p, seen)
		}
	case *ArrayT:
		c.checkSerdeType(v.Elem, dec, p, seen)
	default:
		bad("")
	}
}

// serdeDefault checks field f's default value once, for the reader to
// fill a missing field with, as a struct literal would.
func (c *Checker) serdeDefault(st *StructT, f *Field) {
	if c.serdeDefaults == nil {
		c.serdeDefaults = map[*Field]Expr{}
	}
	if _, done := c.serdeDefaults[f]; done {
		return
	}
	d := cloneExpr(f.Default)
	saveMod, saveScope, saveEnv := c.mod, c.scope, c.env
	c.mod, c.scope = fieldMod(f, st), nil
	c.env = map[string]Type{}
	if st.Decl != nil {
		for i, tp := range st.Decl.TypeParams {
			if i < len(st.Args) {
				c.env[tp.Name] = st.Args[i]
			}
		}
	}
	c.check(d, f.Type)
	c.coerce(d, f.Type, false)
	c.mod, c.scope, c.env = saveMod, saveScope, saveEnv
	c.serdeDefaults[f] = d
}

// isMathStruct reports whether st is one of std's vectors, quat or mat4,
// which serialize as a flat array of their components.
func isMathStruct(st *StructT) bool {
	if st.Mod == nil || !st.Mod.IsStd || st.Decl == nil || len(st.Args) > 0 {
		return false
	}
	switch st.Decl.Name {
	case "vec2", "vec3", "vec4", "ivec2", "ivec3", "quat", "mat4":
		return true
	}
	return false
}
