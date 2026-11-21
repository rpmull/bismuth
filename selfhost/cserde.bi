// cserde: checks for core.serialize and core.deserialize (a port of
// check_serde.go; the generated code is in lower_serde).

import ast;
import util;
import types;
import checker;
import cexpr;
import ccall;

fn serializeMethods() : List<str> {
    var out = List<str>();
    for m in ["writeNull", "writeBool", "writeInt", "writeUint", "writeFloat", "writeStr", "writeChar", "beginArray", "endArray", "beginObject", "endObject", "key"] { ref out.push(m); }
    out
}

fn deserializeMethods() : List<str> {
    var out = List<str>();
    for m in ["readNull", "readBool", "readInt", "readUint", "readFloat", "readStr", "readChar", "beginArray", "more", "wrongLen", "beginObject",
        "nextKey", "keyIs", "key", "skipValue", "missing", "duplicate", "readTag", "badTag", "ok"] { ref out.push(m); }
    out
}

// checkSerde checks that t can be written to w (or read from r when dec)
// and records the default values of the struct fields a reader may find
// missing.
fn checkSerde(ref checker.Checker c, int t, int rw, bool dec, int p) {
    let name = if dec { "core.deserialize" } else { "core.serialize" };
    let methods = if dec { deserializeMethods() } else { serializeMethods() };
    if c.ty.kind[rw] != types.T_STRUCT {
        ref c.errf(p, "{name} needs a {if dec { "reader" } else { "writer" }} struct, got {c.typeStr(rw)}");
        return;
    }
    for m in methods {
        if ccall.findMethodQuiet(ref c, rw, m) < 0 {
            ref c.errf(p, "{name}: {c.typeStr(rw)} has no method {m}");
            return;
        }
    }
    var seen = util.IntMap.new();
    checkSerdeType(ref c, t, dec, p, ref seen);
}

fn checkSerdeType(ref checker.Checker c, int t, bool dec, int p, ref util.IntMap seen) {
    if seen.get(t) >= 0 { return; }
    ref seen.put(t, 1);
    let k = c.ty.kind[t];
    if k == types.T_PRIM {
        if t == types.K_BOOL || (t >= types.K_I8 && t <= types.K_F64) || t == types.K_CHAR || t == types.K_STR { return; }
        ref c.errf(p, "{c.typeStr(t)} cannot be serialized");
        return;
    }
    if k == types.T_RANGED {
        if dec && c.ty.rIsF[c.ty.info[t]] {
            ref c.errf(p, "{c.typeStr(t)} cannot be serialized: a ranged float is not range-checked when read yet");
            return;
        }
        checkSerdeType(ref c, c.ty.elem[t], dec, p, ref seen);
        return;
    }
    if k == types.T_DISTINCT {
        checkSerdeType(ref c, c.ty.elem[t], dec, p, ref seen);
        return;
    }
    if k == types.T_STRUCT {
        let si = c.ty.info[t];
        let d = c.ty.sDecl[si];
        if d == c.listDecl {
            checkSerdeType(ref c, c.ty.listAt(t, 0), dec, p, ref seen);
            return;
        }
        if d == c.mapDecl {
            if c.ty.listAt(t, 0) != types.K_STR {
                ref c.errf(p, "{c.typeStr(t)} cannot be serialized: map keys must be str");
                return;
            }
            checkSerdeType(ref c, c.ty.listAt(t, 1), dec, p, ref seen);
            return;
        }
        if isMathStruct(c, t) { return; }
        let m = c.ty.sMod[si];
        if m >= 0 && c.mIsStd[m] {
            ref c.errf(p, "{c.typeStr(t)} cannot be serialized");
            return;
        }
        ref c.resolveStruct(t);
        let fList1 = c.ty.sFields[si];
        for f in fList1 {
            if c.ty.fPriv[f] {
                // not written; read back as its default
                if dec && c.ty.fDefault[f] >= 0 { serdeDefault(ref c, t, f); }
                continue;
            }
            let ft = c.ty.fType[f];
            if c.ty.kind[ft] == types.T_PTR {
                ref c.errf(p, "{c.typeStr(t)} cannot be serialized: field {c.ty.fName[f]} is a raw pointer");
                return;
            }
            checkSerdeType(ref c, ft, dec, p, ref seen);
            if dec && c.ty.fDefault[f] >= 0 { serdeDefault(ref c, t, f); }
        }
        return;
    }
    if k == types.T_ENUM {
        ref c.resolveEnum(t);
        if c.ty.hasPayload(t) { ref c.errf(p, "{c.typeStr(t)} cannot be serialized: only enums without data are written, as their variant's name"); }
        return;
    }
    if k == types.T_NULLABLE {
        if c.nicheNullable(t) {
            ref c.errf(p, "{c.typeStr(t)} cannot be serialized");
            return;
        }
        checkSerdeType(ref c, c.ty.elem[t], dec, p, ref seen);
        return;
    }
    if k == types.T_TUPLE {
        for e in c.ty.listOf(t) { checkSerdeType(ref c, e, dec, p, ref seen); }
        return;
    }
    if k == types.T_ARRAY {
        checkSerdeType(ref c, c.ty.elem[t], dec, p, ref seen);
        return;
    }
    ref c.errf(p, "{c.typeStr(t)} cannot be serialized");
}

// serdeDefault checks field f's default value once, for the reader to
// fill a missing field with, as a struct literal would.
fn serdeDefault(ref checker.Checker c, int st, int f) {
    if c.serdeDefaults.get(f) >= 0 { return; }
    let d = ref c.cloneExpr(c.ty.fDefault[f]);
    let saveMod = c.mod;
    let saveScope = c.scope;
    let saveEnv = c.env;
    let owner = if c.ty.fOwner[f] >= 0 { c.ty.fOwner[f] } else { st };
    c.mod = c.ty.sMod[c.ty.info[owner]];
    c.scope = -1;
    let si = c.ty.info[st];
    c.env = ref c.declEnv(c.ty.sDecl[si], c.ty.listOf(st));
    cexpr.check(ref c, d, c.ty.fType[f]);
    cexpr.coerce(ref c, d, c.ty.fType[f], false);
    c.mod = saveMod;
    c.scope = saveScope;
    c.env = saveEnv;
    ref c.serdeDefaults.put(f, d);
}

// isMathStruct reports whether st is one of std's vectors, quat or mat4,
// which serialize as a flat array of their components.
fn isMathStruct(view checker.Checker c, int st) : bool {
    let si = c.ty.info[st];
    let m = c.ty.sMod[si];
    let d = c.ty.sDecl[si];
    if m < 0 || !c.mIsStd[m] || d < 0 || c.ty.ll[st] > 0 { return false; }
    let n = c.tr.s[d];
    n == "vec2" || n == "vec3" || n == "vec4" || n == "ivec2" || n == "ivec3" || n == "quat" || n == "mat4"
}
