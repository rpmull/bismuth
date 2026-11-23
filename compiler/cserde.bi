// cserde: checks for core.serialize and core.deserialize (a port of
// check_serde.go; the generated code is in lower_serde), and the
// @serde(...) attributes that shape it.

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

// ---------------------------------------------------------------- @serde attributes

// SerdeAttrs is what the @serde(...) attributes of a struct, field, enum
// or variant ask for:
//
//   struct:  renameAll: "snake_case", denyUnknownFields, default
//   field:   rename: "name", alias: "other" (repeatable), skip, skipIfNull,
//            skipIfEmpty, flatten, default
//   enum:    renameAll: "...", tag: "type", content: "data", untagged
//   variant: rename: "name", alias: "other", other
//   a variant's named value: a field's, but flatten
//
// renameAll takes lowercase, UPPERCASE, PascalCase, camelCase,
// snake_case, SCREAMING_SNAKE_CASE, kebab-case or SCREAMING-KEBAB-CASE.
struct SerdeAttrs {
    str rename = "";
    bool hasRename = false;
    List<str> aliases = List<str>();
    str renameAll = "";
    bool skip = false;
    bool skipIfNull = false;
    bool skipIfEmpty = false;
    bool flatten = false;
    bool dflt = false;
    bool deny = false;
    bool untagged = false;
    bool other = false;
    str tag = "";
    str content = "";
    List<int> optNodes = List<int>();   // each option's node, for errors
    List<str> optNames = List<str>();
    int bad = -1;                       // an option that is not a name or name: "string"
}

// serdeAttrs reads the @serde attributes in node's second list (an
// N_STRUCT, N_FIELDDECL, N_ENUM or N_VARIANT; -1 for none).
fn serdeAttrs(view checker.Checker c, int node) : SerdeAttrs {
    var a = SerdeAttrs {};
    if node < 0 { return a; }
    var i = 0;
    while i < c.tr.count2(node) {
        let at = c.tr.kid2(node, i);
        i += 1;
        if c.tr.s[at] != "serde" { continue; }
        var j = 0;
        while j < c.tr.count(at) {
            let o = c.tr.kid(at, j);
            j += 1;
            let k = c.tr.kind[o];
            if k == ast.N_NAME {
                let n = c.tr.s[o];
                ref a.optNodes.push(o);
                ref a.optNames.push(n);
                if n == "skip" { a.skip = true; }
                if n == "skipIfNull" { a.skipIfNull = true; }
                if n == "skipIfEmpty" { a.skipIfEmpty = true; }
                if n == "flatten" { a.flatten = true; }
                if n == "default" { a.dflt = true; }
                if n == "denyUnknownFields" { a.deny = true; }
                if n == "untagged" { a.untagged = true; }
                if n == "other" { a.other = true; }
                continue;
            }
            if k == ast.N_FIELDINIT && c.tr.a[o] >= 0 && c.tr.kind[c.tr.a[o]] == ast.N_STR {
                let n = c.tr.s[o];
                let v = c.tr.s[c.tr.a[o]];
                ref a.optNodes.push(o);
                ref a.optNames.push("{n}:");
                if n == "rename" {
                    a.rename = v;
                    a.hasRename = true;
                }
                if n == "alias" { ref a.aliases.push(v); }
                if n == "renameAll" { a.renameAll = v; }
                if n == "tag" { a.tag = v; }
                if n == "content" { a.content = v; }
                continue;
            }
            if a.bad < 0 { a.bad = o; }
        }
    }
    a
}

// checkAttrs reports options not allowed on `what` (allowed lists them,
// a trailing ':' marking those that take a string).
fn checkAttrs(ref checker.Checker c, view SerdeAttrs a, int pos, view str what, view List<str> allowed) {
    if a.bad >= 0 {
        ref c.errf(a.bad, "@serde options are names (skip) or name: \"string\" (rename: \"id\")");
    }
    var i = 0;
    while i < a.optNames.len() {
        var ok = false;
        for n in allowed { if n == a.optNames[i] { ok = true; } }
        if !ok {
            var list = StrBuf.new();
            for n in allowed {
                if list.len() > 0 { ref list.write(", "); }
                if n.endsWith(":") { ref list.write("{n} \"...\""); } else { ref list.write(n); }
            }
            let takes = if list.len() == 0 { "no options" } else { list.str() };
            ref c.errf(a.optNodes[i], "@serde({a.optNames[i]}) is not an option for {what} (it takes {takes})");
        }
        i += 1;
    }
    if a.renameAll != "" && caseStyle(a.renameAll) < 0 {
        ref c.errf(pos, "@serde(renameAll: \"{a.renameAll}\"): use lowercase, UPPERCASE, PascalCase, camelCase, snake_case, SCREAMING_SNAKE_CASE, kebab-case or SCREAMING-KEBAB-CASE");
    }
}

fn strs(view str s) : List<str> {
    var out = List<str>();
    for x in s.split(" ") { ref out.push(x); }
    out
}

// caseStyle numbers a renameAll style (-1 for none of them).
fn caseStyle(view str style) : int {
    match style {
        "lowercase" => 0,
        "UPPERCASE" => 1,
        "PascalCase" => 2,
        "camelCase" => 3,
        "snake_case" => 4,
        "SCREAMING_SNAKE_CASE" => 5,
        "kebab-case" => 6,
        "SCREAMING-KEBAB-CASE" => 7,
        _ => -1,
    }
}

// splitWords splits a camelCase, PascalCase or snake_case name into
// words: "parseHTTPReply2" is parse, HTTP, Reply2.
fn splitWords(view str name) : List<str> {
    var out = List<str>();
    var cur = StrBuf.new();
    let n = name.len();
    var i = 0;
    while i < n {
        let ch = name.byteAt(i);
        if ch == 95 || ch == 45 {
            if cur.len() > 0 { ref out.push(ref cur.take()); }
            i += 1;
            continue;
        }
        let up = ch >= 65 && ch <= 90;
        if up && cur.len() > 0 {
            let prev = name.byteAt(i - 1);
            let prevLow = (prev >= 97 && prev <= 122) || (prev >= 48 && prev <= 57);
            let nextLow = i + 1 < n && name.byteAt(i + 1) >= 97 && name.byteAt(i + 1) <= 122;
            let prevUp = prev >= 65 && prev <= 90;
            if prevLow || (prevUp && nextLow) { ref out.push(ref cur.take()); }
        }
        ref cur.writeByte(ch);
        i += 1;
    }
    if cur.len() > 0 { ref out.push(ref cur.take()); }
    out
}

fn capitalized(view str w) : str {
    if w.isEmpty() { return w; }
    "{w.sub(0, 1).toUpper()}{w.sub(1, w.len()).toLower()}"
}

// applyCase renames a field or variant name to a renameAll style.
fn applyCase(view str name, view str style) : str {
    let k = caseStyle(style);
    if k < 0 { return name; }
    let ws = splitWords(name);
    var b = StrBuf.new();
    var i = 0;
    for w in ws {
        if k == 0 { ref b.write(w.toLower()); }
        if k == 1 { ref b.write(w.toUpper()); }
        if k == 2 { ref b.write(capitalized(w)); }
        if k == 3 {
            if i == 0 { ref b.write(w.toLower()); } else { ref b.write(capitalized(w)); }
        }
        if k >= 4 {
            if i > 0 { ref b.write(if k == 4 || k == 5 { "_" } else { "-" }); }
            if k == 4 || k == 6 { ref b.write(w.toLower()); } else { ref b.write(w.toUpper()); }
        }
        i += 1;
    }
    b.str()
}

// structAttrs, fieldAttrs, enumAttrs and variantAttrs read the attributes
// of a type's declaration.
fn structAttrs(view checker.Checker c, int t) : SerdeAttrs { serdeAttrs(c, c.ty.sDecl[c.ty.info[t]]) }
fn fieldAttrs(view checker.Checker c, int f) : SerdeAttrs { serdeAttrs(c, c.ty.fAttrs[f]) }
fn enumAttrs(view checker.Checker c, int t) : SerdeAttrs { serdeAttrs(c, c.ty.eDecl[c.ty.info[t]]) }

fn variantDecl(view checker.Checker c, int vr) : int {
    let e = c.ty.vEnum[vr];
    let d = c.ty.eDecl[c.ty.info[e]];
    let i = c.ty.vIndex[vr];
    if d < 0 || i >= c.tr.count(d) { return -1; }
    c.tr.kid(d, i)
}

fn variantAttrs(view checker.Checker c, int vr) : SerdeAttrs { serdeAttrs(c, variantDecl(c, vr)) }

// fieldKey is the name field f is written under in struct t.
fn fieldKey(view checker.Checker c, int t, int f) : str {
    let fa = fieldAttrs(c, f);
    if fa.hasRename { return fa.rename; }
    let sa = structAttrs(c, t);
    if sa.renameAll != "" { return applyCase(c.ty.fName[f], sa.renameAll); }
    c.ty.fName[f]
}

// variantFieldKey is the name a variant's named value f is written under.
fn variantFieldKey(view checker.Checker c, int f) : str {
    let fa = fieldAttrs(c, f);
    if fa.hasRename { return fa.rename; }
    c.ty.fName[f]
}

// checkVariantField reports @serde options a variant's value f (of shape
// shape) can't take: a named value takes a field's, but flatten; unnamed
// ones take none.
fn checkVariantField(ref checker.Checker c, int f, int shape) {
    let fd = c.ty.fAttrs[f];
    if fd < 0 { return; }
    let fa = fieldAttrs(c, f);
    if shape != V_NAMED {
        checkAttrs(ref c, fa, fd, "an unnamed value", List<str>());
        return;
    }
    checkAttrs(ref c, fa, fd, "a variant's value", strs("rename: alias: skip skipIfNull skipIfEmpty default"));
    let ft = c.ty.fType[f];
    if fa.skipIfNull && c.ty.kind[ft] != types.T_NULLABLE {
        ref c.errf(fd, "@serde(skipIfNull) needs a nullable field, not {c.typeStr(ft)}");
    }
    if fa.skipIfEmpty && !(ft == types.K_STR || c.ty.kind[ft] == types.T_NULLABLE || isList(c, ft) || isStrMap(c, ft)) {
        ref c.errf(fd, "@serde(skipIfEmpty) needs a str, List, Map or nullable field, not {c.typeStr(ft)}");
    }
}

// variantKey is the name variant vr of enum t is written as.
fn variantKey(view checker.Checker c, int t, int vr) : str {
    let va = variantAttrs(c, vr);
    if va.hasRename { return va.rename; }
    let ea = enumAttrs(c, t);
    if ea.renameAll != "" { return applyCase(c.ty.vName[vr], ea.renameAll); }
    c.ty.vName[vr]
}

// The shapes of a variant's data: none, one unnamed value (written as
// itself), named values (an object), or several unnamed ones (an array).
const V_UNIT = 0;
const V_NEWTYPE = 1;
const V_NAMED = 2;
const V_TUPLE = 3;

fn isUnnamed(view str n) : bool { n.len() >= 2 && n.byteAt(0) == 95 && n.byteAt(1) >= 48 && n.byteAt(1) <= 57 }

fn variantShape(view checker.Checker c, int vr) : int {
    let fs = c.ty.vFields[vr];
    if fs.len() == 0 { return V_UNIT; }
    if c.ty.vFrom[vr] >= 0 { return V_NEWTYPE; }
    var unnamed = 0;
    for f in fs { if isUnnamed(c.ty.fName[f]) { unnamed += 1; } }
    if unnamed == 0 { return V_NAMED; }
    if fs.len() == 1 { return V_NEWTYPE; }
    V_TUPLE
}

// How an enum is written: E_PLAIN (no data: the variant's name), or with
// data E_EXTERNAL ({"Name": data}, and "Name" for variants without data),
// E_INTERNAL ({"tag": "Name", ...fields}), E_ADJACENT ({"tag": "Name",
// "content": data}) or E_UNTAGGED (the data alone).
const E_PLAIN = 0;
const E_EXTERNAL = 1;
const E_INTERNAL = 2;
const E_ADJACENT = 3;
const E_UNTAGGED = 4;

fn enumMode(view checker.Checker c, int t) : int {
    let ea = enumAttrs(c, t);
    if ea.untagged { return E_UNTAGGED; }
    if ea.tag != "" && ea.content != "" { return E_ADJACENT; }
    if ea.tag != "" { return E_INTERNAL; }
    if c.ty.hasPayload(t) { return E_EXTERNAL; }
    E_PLAIN
}

// isPlainStruct: a struct written as an object of its fields (not a
// List, Map, vector or other std type).
fn isPlainStruct(view checker.Checker c, int t) : bool {
    if c.ty.kind[t] != types.T_STRUCT { return false; }
    let si = c.ty.info[t];
    let d = c.ty.sDecl[si];
    if d == c.listDecl || d == c.mapDecl || isMathStruct(c, t) { return false; }
    !isStdOpaque(c, t)
}

// isStdOpaque reports whether struct t is declared in std and has a
// private field. std keeps a type's internals in private fields (the
// pointer inside a Shared, a Chan, a StrBuf or a webview.Window, the
// state of a Tracker), so such a type is a handle, not data: writing its
// public fields and reading the rest back as defaults would lose it. A
// std struct of public fields only (a webview.Geometry) is plain data and
// serializes as a user struct does.
fn isStdOpaque(view checker.Checker c, int t) : bool {
    let si = c.ty.info[t];
    let m = c.ty.sMod[si];
    if m < 0 || !c.mIsStd[m] { return false; }
    for f in c.ty.sFields[si] {
        if c.ty.fPriv[f] { return true; }
    }
    false
}

fn isStrMap(view checker.Checker c, int t) : bool {
    c.ty.kind[t] == types.T_STRUCT && c.ty.sDecl[c.ty.info[t]] == c.mapDecl && c.ty.listAt(t, 0) == types.K_STR
}

fn isList(view checker.Checker c, int t) : bool {
    c.ty.kind[t] == types.T_STRUCT && c.ty.sDecl[c.ty.info[t]] == c.listDecl
}

// ---------------------------------------------------------------- hooks

// hookKey names a type's serialize or deserialize hook for a writer or reader.
fn hookKey(bool dec, int rw, int t) : str {
    if dec { return "de:{rw}:{t}"; }
    "ser:{rw}:{t}"
}

// findHook instantiates t's own `fn serialize<W>(view self, ref W w)` (or
// static `fn deserialize<R>(ref R r, ref T out) : bool`) for rw, which
// then (de)serializes t instead of generated code. -1 when t has none.
fn findHook(ref checker.Checker c, int t, int rw, bool dec, int p) : int {
    let key = hookKey(dec, rw, t);
    let have = c.serdeHooks.get(key);
    if have >= 0 { return have; }
    let name = if dec { "deserialize" } else { "serialize" };
    let cs = if dec { ccall.staticCands(ref c, t, name) } else { ccall.selfCands(ref c, t, name) };
    var i = 0;
    while i < cs.fd.len() {
        let fd = cs.fd[i];
        let tps = c.typeParamNodes(fd);
        if tps.len() == 1 {
            let e = ref c.copyEnv(cs.env[i]);
            ref c.envSet(e, c.tr.s[tps[0]], rw);
            let fi = ref c.instFn(fd, e, ccall.selfFor(cs, i, t), p);
            ref c.serdeHooks.put(key, fi);
            return fi;
        }
        i += 1;
    }
    -1
}

// ---------------------------------------------------------------- checks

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
    checkSerdeType(ref c, t, rw, dec, p, ref seen);
}

// needMethod checks that the reader or writer has a method a feature uses.
fn needMethod(ref checker.Checker c, int rw, view str m, int t, view str why, int p) {
    if ccall.findMethodQuiet(ref c, rw, m) < 0 {
        ref c.errf(p, "{c.typeStr(t)} cannot be serialized with {c.typeStr(rw)}: {why} needs a method {m}");
    }
}

fn checkSerdeType(ref checker.Checker c, int t, int rw, bool dec, int p, ref util.IntMap seen) {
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
        checkSerdeType(ref c, c.ty.elem[t], rw, dec, p, ref seen);
        return;
    }
    if k == types.T_DISTINCT {
        checkSerdeType(ref c, c.ty.elem[t], rw, dec, p, ref seen);
        return;
    }
    if (k == types.T_STRUCT || k == types.T_ENUM) && findHook(ref c, t, rw, dec, p) >= 0 { return; }
    if k == types.T_STRUCT {
        let si = c.ty.info[t];
        let d = c.ty.sDecl[si];
        if d == c.listDecl {
            checkSerdeType(ref c, c.ty.listAt(t, 0), rw, dec, p, ref seen);
            return;
        }
        if d == c.mapDecl {
            if c.ty.listAt(t, 0) != types.K_STR {
                ref c.errf(p, "{c.typeStr(t)} cannot be serialized: map keys must be str");
                return;
            }
            checkSerdeType(ref c, c.ty.listAt(t, 1), rw, dec, p, ref seen);
            return;
        }
        if isMathStruct(c, t) { return; }
        ref c.resolveStruct(t);
        if isStdOpaque(c, t) {
            ref c.errf(p, "{c.typeStr(t)} cannot be serialized: it is a std handle with private state, not plain data");
            return;
        }
        let sa = structAttrs(c, t);
        checkAttrs(ref c, sa, d, "a struct", strs("renameAll: denyUnknownFields default"));
        if sa.deny && dec { needMethod(ref c, rw, "unknownField", t, "@serde(denyUnknownFields)", p); }
        var flatMaps = 0;
        let fList1 = c.ty.sFields[si];
        for f in fList1 {
            if c.ty.fPriv[f] {
                // not written; read back as its default
                if dec && c.ty.fDefault[f] >= 0 { serdeDefault(ref c, t, f); }
                continue;
            }
            let fa = fieldAttrs(c, f);
            let fd = c.ty.fAttrs[f];
            let at = if fd >= 0 { fd } else { p };
            checkAttrs(ref c, fa, at, "a field", strs("rename: alias: skip skipIfNull skipIfEmpty flatten default"));
            if dec && c.ty.fDefault[f] >= 0 { serdeDefault(ref c, t, f); }
            if fa.skip { continue; }
            let ft = c.ty.fType[f];
            if c.ty.kind[ft] == types.T_PTR {
                ref c.errf(p, "{c.typeStr(t)} cannot be serialized: field {c.ty.fName[f]} is a raw pointer");
                return;
            }
            if fa.flatten {
                if c.ty.kind[ft] == types.T_STRUCT { ref c.resolveStruct(ft); }
                if isStrMap(c, ft) {
                    flatMaps += 1;
                    if flatMaps > 1 { ref c.errf(at, "@serde(flatten): a struct can flatten one Map<str, V>"); }
                } else if !isPlainStruct(c, ft) {
                    ref c.errf(at, "@serde(flatten) needs a struct or a Map<str, V> field, not {c.typeStr(ft)}");
                }
                if fa.hasRename || fa.skipIfNull || fa.skipIfEmpty { ref c.errf(at, "@serde(flatten) takes no rename or skipIf"); }
            }
            if fa.skipIfNull && c.ty.kind[ft] != types.T_NULLABLE {
                ref c.errf(at, "@serde(skipIfNull) needs a nullable field, not {c.typeStr(ft)}");
            }
            if fa.skipIfEmpty && !(ft == types.K_STR || c.ty.kind[ft] == types.T_NULLABLE || isList(c, ft) || isStrMap(c, ft)) {
                ref c.errf(at, "@serde(skipIfEmpty) needs a str, List, Map or nullable field, not {c.typeStr(ft)}");
            }
            checkSerdeType(ref c, ft, rw, dec, p, ref seen);
        }
        return;
    }
    if k == types.T_ENUM {
        ref c.resolveEnum(t);
        let ed = c.ty.eDecl[c.ty.info[t]];
        let ea = enumAttrs(c, t);
        checkAttrs(ref c, ea, ed, "an enum", strs("renameAll: tag: content: untagged"));
        if ea.untagged && ea.tag != "" { ref c.errf(ed, "@serde(untagged) and @serde(tag: ...) don't go together"); }
        if ea.content != "" && ea.tag == "" { ref c.errf(ed, "@serde(content: ...) needs tag: too"); }
        let mode = enumMode(c, t);
        var units = 0;
        var datas = 0;
        var others = 0;
        for vr in c.ty.enumVariants(t) {
            let va = variantAttrs(c, vr);
            let vd = variantDecl(c, vr);
            let at = if vd >= 0 { vd } else { p };
            checkAttrs(ref c, va, at, "a variant", strs("rename: alias: other"));
            let shape = variantShape(c, vr);
            if shape == V_UNIT { units += 1; } else { datas += 1; }
            if va.other {
                others += 1;
                if shape != V_UNIT { ref c.errf(at, "@serde(other) goes on a variant without data"); }
                if mode == E_UNTAGGED { ref c.errf(at, "@serde(other) has no meaning in an untagged enum"); }
            }
            if mode == E_INTERNAL {
                if shape == V_TUPLE {
                    ref c.errf(at, "variant {c.ty.vName[vr]} of an enum with @serde(tag: ...) can't hold several unnamed values (name them, or use one struct)");
                }
                if shape == V_NEWTYPE {
                    let ft = c.ty.fType[c.ty.vFields[vr][0]];
                    if c.ty.kind[ft] == types.T_STRUCT { ref c.resolveStruct(ft); }
                    if !isPlainStruct(c, ft) && !isStrMap(c, ft) {
                        ref c.errf(at, "variant {c.ty.vName[vr]} of an enum with @serde(tag: ...) holds {c.typeStr(ft)}: it needs named values, one struct or one Map<str, V>");
                    }
                }
            }
            for f in c.ty.vFields[vr].clone() {
                checkVariantField(ref c, f, shape);
                if fieldAttrs(c, f).skip { continue; }
                let ft = c.ty.fType[f];
                if c.ty.kind[ft] == types.T_PTR {
                    ref c.errf(p, "{c.typeStr(t)} cannot be serialized: variant {c.ty.vName[vr]} holds a raw pointer");
                    return;
                }
                checkSerdeType(ref c, ft, rw, dec, p, ref seen);
            }
        }
        if others > 1 { ref c.errf(ed, "only one variant can be @serde(other)"); }
        if dec {
            let why = "reading {c.typeStr(t)}";
            if mode != E_PLAIN { needMethod(ref c, rw, "mismatched", t, why, p); }
            if mode == E_EXTERNAL && units > 0 && datas > 0 { needMethod(ref c, rw, "peekKind", t, why, p); }
            if mode == E_INTERNAL || mode == E_ADJACENT { needMethod(ref c, rw, "findTag", t, why, p); }
            if mode == E_UNTAGGED {
                needMethod(ref c, rw, "mark", t, why, p);
                needMethod(ref c, rw, "reset", t, why, p);
            }
        }
        return;
    }
    if k == types.T_NULLABLE {
        if c.nicheNullable(t) {
            ref c.errf(p, "{c.typeStr(t)} cannot be serialized");
            return;
        }
        checkSerdeType(ref c, c.ty.elem[t], rw, dec, p, ref seen);
        return;
    }
    if k == types.T_TUPLE {
        for e in c.ty.listOf(t) { checkSerdeType(ref c, e, rw, dec, p, ref seen); }
        return;
    }
    if k == types.T_ARRAY {
        checkSerdeType(ref c, c.ty.elem[t], rw, dec, p, ref seen);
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
