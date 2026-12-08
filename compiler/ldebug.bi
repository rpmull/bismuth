// ldebug: source positions and debug variables (a port of
// lower_debug.go). Every IR value carries the source position of the
// statement or expression it was lowered from (setPos); with debug
// information the variables a debugger can show are recorded on the
// function (addVar) with a description of their types (dbgType, in the
// module's ir.DbgTypes).

import ast;
import checker;
import types;
import mir.ir;
import lower;

// irPos is the IR position of a node (0 when unknown).
fn irPos(ref lower.Lower L, int node) : int {
    if node < 0 { return 0; }
    let file = L.c.fileOf(node);
    if file != L.posFile || L.posIdx == 0 {
        L.posFile = file;
        L.posIdx = ref L.m.fileIndex(file);
    }
    ir.mkPos(L.posIdx, L.c.lineOf(node), L.c.colOf(node), 0)
}

// setPos makes node's position that of the values lowered next and
// returns the previous one.
fn setPos(ref lower.Lower L, int node) : int {
    let old = L.fs.pos;
    // lowering's own place nodes have no position (Go's placeExpr)
    if node >= 0 && L.c.tr.kind[node] != ast.N_PLACE { L.fs.pos = irPos(ref L, node); }
    old
}

// addVar records a source variable of the current function. storage is
// its stack slot (an Alloca) or, with isRef, a pointer value that holds
// its address. param is the 1-based parameter number, or 0 for a local.
fn addVar(ref lower.Lower L, int s, int t, int storage, bool isRef, int param) {
    if !L.debug || s < 0 || L.c.syName[s] == "" || L.c.syName[s] == "_" || storage < 0 { return; }
    let dt = dbgType(ref L, t);
    let pos = irPos(ref L, L.c.syPos[s]);
    let fi = L.fs.fi;
    var slot = -1;
    if L.m.funcs[fi].vOp[storage] == ir.OP_ALLOCA && !isRef { slot = storage; }
    ref L.m.funcs[fi].dvName.push(L.c.syName[s]);
    ref L.m.funcs[fi].dvType.push(dt);
    ref L.m.funcs[fi].dvPos.push(pos);
    ref L.m.funcs[fi].dvParam.push(param);
    ref L.m.funcs[fi].dvSlot.push(slot);
    ref L.m.funcs[fi].dvRef.push(isRef);
    if slot < 0 {
        // the address (or a parameter's value) is an SSA value: it holds
        // the variable from its definition on
        ref L.m.funcs[fi].dbgVar.push(L.m.funcs[fi].dvName.len() - 1);
        ref L.m.funcs[fi].dbgVal.push(storage);
    }
}

// dbgType describes t for the debugger (cached per type; -1 for none).
fn dbgType(ref lower.Lower L, int t) : int {
    if t < 0 { return -1; }
    let have = L.dbgTypes.get(t);
    if have >= 0 { return have; }
    let size = ref L.sizeOf(t);
    let d = ref L.m.dbgTypes.add(ir.DBG_STRUCT, L.c.typeStr(t), size, -1, 0);
    // before recursing: types may refer to themselves through pointers
    ref L.dbgTypes.put(t, d);
    let k = L.c.ty.kind[t];
    if k == types.T_PRIM {
        var kind = ir.DBG_STRUCT;
        if t == types.K_BOOL {
            kind = ir.DBG_BOOL;
        } else if t == types.K_I8 || t == types.K_I16 || t == types.K_I32 || t == types.K_I64 || t == types.K_UINT {
            kind = ir.DBG_SIGNED;
        } else if t == types.K_U8 || t == types.K_U16 || t == types.K_U32 || t == types.K_U64 {
            kind = ir.DBG_UNSIGNED;
        } else if t == types.K_F32 || t == types.K_F64 || t == types.K_UFLOAT {
            kind = ir.DBG_FLOAT;
        } else if t == types.K_CHAR {
            kind = ir.DBG_CHAR;
        } else if t == types.K_STR {
            let u8t = dbgType(ref L, types.K_U8);
            let p1 = ref L.m.dbgTypes.add(ir.DBG_POINTER, "*u8", 8, u8t, 0);
            ref L.m.dbgTypes.addField(d, "ptr", 0, p1);
            let i64t = dbgType(ref L, types.K_I64);
            ref L.m.dbgTypes.addField(d, "len", 8, i64t);
            let p2 = ref L.m.dbgTypes.add(ir.DBG_POINTER, "*void", 8, -1, 0);
            ref L.m.dbgTypes.addField(d, "buf", 16, p2);
        } else if t >= types.K_VEC2 && t <= types.K_IVEC3 || t == types.K_QUAT {
            var et = dbgType(ref L, types.K_F32);
            if t == types.K_IVEC2 || t == types.K_IVEC3 { et = dbgType(ref L, types.K_I32); }
            let names = ["x", "y", "z", "w"];
            var i = 0;
            while i * 4 < size {
                ref L.m.dbgTypes.addField(d, names[i], i * 4, et);
                i += 1;
            }
        } else if t == types.K_MAT3 || t == types.K_MAT4 {
            kind = ir.DBG_ARRAY;
            let et = dbgType(ref L, types.K_F32);
            L.m.dbgTypes.elem[d] = et;
            L.m.dbgTypes.len[d] = size / 4;
        }
        L.m.dbgTypes.kind[d] = kind;
    } else if k == types.T_RANGED || k == types.T_DISTINCT {
        let b = dbgType(ref L, L.c.ty.elem[t]);
        ref L.m.dbgTypes.assign(d, b);
        L.m.dbgTypes.name[d] = L.c.ty.name[t];
    } else if k == types.T_PTR {
        let e = dbgType(ref L, L.c.ty.elem[t]);
        L.m.dbgTypes.kind[d] = ir.DBG_POINTER;
        L.m.dbgTypes.elem[d] = e;
    } else if k == types.T_CFN {
        L.m.dbgTypes.kind[d] = ir.DBG_POINTER;
    } else if k == types.T_ENUM {
        ref L.c.resolveEnum(t);
        if !L.c.ty.hasPayload(t) {
            L.m.dbgTypes.kind[d] = ir.DBG_SIGNED;
        } else {
            let i32t = dbgType(ref L, types.K_I32);
            ref L.m.dbgTypes.addField(d, "tag", 0, i32t);
        }
    } else if k == types.T_STRUCT {
        let fs = L.c.ty.structFields(t);
        for f in fs {
            let off = ref L.fieldOffset(t, f);
            let ft = dbgType(ref L, L.c.ty.fType[f]);
            ref L.m.dbgTypes.addField(d, L.c.ty.fName[f], off, ft);
        }
    } else if k == types.T_CNAMED {
        let sc = ref L.scalarOf(t);
        if sc >= 0 && ir.isInt(sc) {
            L.m.dbgTypes.kind[d] = ir.DBG_SIGNED;
        } else {
            let fs = L.c.ty.rFields[L.c.ty.info[t]];
            for f in fs {
                let off = ref L.fieldOffset(t, f);
                let ft = dbgType(ref L, L.c.ty.fType[f]);
                ref L.m.dbgTypes.addField(d, L.c.ty.fName[f], off, ft);
            }
        }
    } else if k == types.T_NULLABLE {
        let e = L.c.ty.elem[t];
        if L.c.nicheNullable(t) {
            let ed = dbgType(ref L, e);
            ref L.m.dbgTypes.assign(d, ed);
            L.m.dbgTypes.name[d] = L.c.typeStr(t);
        } else {
            let es = ref L.sizeOf(e);
            let ed = dbgType(ref L, e);
            ref L.m.dbgTypes.addField(d, "value", 0, ed);
            let bt = dbgType(ref L, types.K_BOOL);
            ref L.m.dbgTypes.addField(d, "has", es, bt);
        }
    } else if k == types.T_TUPLE {
        let es = L.c.ty.listOf(t);
        var i = 0;
        while i < es.len() {
            let off = ref L.tupleOffset(t, i);
            let et = dbgType(ref L, es[i]);
            ref L.m.dbgTypes.addField(d, "_{i}", off, et);
            i += 1;
        }
    } else if k == types.T_ARRAY {
        let et = dbgType(ref L, L.c.ty.elem[t]);
        L.m.dbgTypes.kind[d] = ir.DBG_ARRAY;
        L.m.dbgTypes.elem[d] = et;
        L.m.dbgTypes.len[d] = L.c.ty.n[t];
    } else if k == types.T_BUILTIN {
        if L.c.ty.name[t] == "Slice" {
            let e = L.c.ty.elem[t];
            let ed = dbgType(ref L, e);
            var en = "void";
            if e >= 0 { en = L.c.typeStr(e); }
            let p1 = ref L.m.dbgTypes.add(ir.DBG_POINTER, "*{en}", 8, ed, 0);
            ref L.m.dbgTypes.addField(d, "ptr", 0, p1);
            let i64t = dbgType(ref L, types.K_I64);
            ref L.m.dbgTypes.addField(d, "len", 8, i64t);
        } else {
            L.m.dbgTypes.kind[d] = ir.DBG_POINTER;
            L.m.dbgTypes.elem[d] = -1;
        }
    } else {
        let sc = ref L.scalarOf(t);
        if sc >= 0 {
            if sc == ir.PTR {
                L.m.dbgTypes.kind[d] = ir.DBG_POINTER;
            } else if ir.isFloat(sc) {
                L.m.dbgTypes.kind[d] = ir.DBG_FLOAT;
            } else {
                L.m.dbgTypes.kind[d] = ir.DBG_SIGNED;
            }
        }
    }
    d
}

// attrArg is the string argument of attribute name on a declaration ("").
fn attrArg(view lower.Lower L, int fd, view str name) : str {
    var i = 0;
    while i < L.c.tr.count2(fd) {
        let a = L.c.tr.kid2(fd, i);
        if L.c.tr.s[a] == name && L.c.tr.count(a) > 0 {
            let x = L.c.tr.kid(a, L.c.tr.count(a) - 1);
            if L.c.tr.kind[x] == ast.N_STR { return L.c.tr.s[x]; }
        }
        i += 1;
    }
    ""
}

// cNameOf is an extern or export function's @cname("...").
fn cNameOf(ref lower.Lower L, int fd) : str { attrArg(L, fd, "cname") }

// libOf is an extern function's library: @link("name"), or for
// @link(static: "...") "static:" and either a bundled library's name
// (@link(static: "sqlite3"), built by cbuild) or the archive or object
// file, relative to the directory of the file declaring it; for
// @link(js: "file.js") (web builds) "js:" and the file, relative the same way.
fn libOf(ref lower.Lower L, int fd) : str {
    var i = 0;
    while i < L.c.tr.count2(fd) {
        let a = L.c.tr.kid2(fd, i);
        if L.c.tr.s[a] == "link" && L.c.tr.count(a) > 0 {
            let x = L.c.tr.kid(a, L.c.tr.count(a) - 1);
            if L.c.tr.kind[x] == ast.N_STR { return L.c.tr.s[x]; }
            if L.c.tr.kind[x] == ast.N_FIELDINIT {
                let v = L.c.tr.a[x];
                let key = L.c.tr.s[x];
                if (key != "static" && key != "js") || v < 0 || L.c.tr.kind[v] != ast.N_STR || L.c.tr.s[v] == "" {
                    ref L.c.errf(a, "@link takes a library name, @link(\"gfx\"), a static library, @link(static: \"libgfx.a\"), or a JavaScript file for the web, @link(js: \"gfx.js\")");
                    return "";
                }
                let s = L.c.tr.s[v];
                if key == "static" && !s.contains("/") && !s.contains("\\") && !s.contains(".") { return "static:{s}"; }
                if s.startsWith("/") || (s.len() > 2 && s.byteAt(1) == u8(58)) { return "{key}:{s}"; }
                // relative to the declaring file
                let f = L.c.fileOf(fd);
                var dir = ".";
                var k = f.len() - 1;
                while k >= 0 && f.byteAt(k) != u8(47) && f.byteAt(k) != u8(92) { k -= 1; }
                if k > 0 { dir = f.sub(0, k); } else if k == 0 { dir = "/"; }
                return "{key}:{dir}/{s}";
            }
        }
        i += 1;
    }
    ""
}
