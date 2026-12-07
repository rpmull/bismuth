// cconst: compile-time constants (a port of const.go).

import ast;
import lexer;
import util;
import types;
import checker;
import cexpr;
import cimport;

// constOf evaluates (once) the value and type of a const symbol.
fn constOf(ref checker.Checker c, int s) : int {
    if s < 0 { return -1; }
    if c.syConst[s] >= 0 || c.syConstDecl[s] < 0 { return c.syConst[s]; }
    let cd = c.syConstDecl[s];
    let name = c.tr.s[cd];
    if c.syType[s] == types.K_NEVER {
        ref c.errf(cd, "constant {name} depends on itself");
        return -1;
    }
    c.syType[s] = types.K_NEVER;
    let saveMod = c.mod;
    let saveScope = c.scope;
    let saveEnv = c.env;
    let saveCur = c.cur;
    c.mod = c.modOf(cd);
    c.scope = -1;
    c.env = -1;
    c.cur = -1;
    var want = -1;
    if c.tr.a[cd] >= 0 { want = ref c.resolveType(c.tr.a[cd]); }
    let x = c.tr.b[cd];
    var t = cexpr.check(ref c, x, want);
    if want >= 0 {
        cexpr.coerce(ref c, x, want, false);
        t = want;
    }
    let v = constEval(ref c, x);
    if v < 0 {
        var hint = "";
        if c.tr.kind[x] == ast.N_LISTLIT && t >= 0 && c.ty.kind[t] != types.T_ARRAY {
            hint = " (a List is built at run time; a fixed array of constants is one: const [{c.tr.count(x)}]T {name} = [...])";
        }
        ref c.errf(x, "const {name} must be a compile-time constant{hint}");
        c.syType[s] = types.K_VOID;
        c.mod = saveMod;
        c.scope = saveScope;
        c.env = saveEnv;
        c.cur = saveCur;
        return -1;
    }
    if want < 0 && (t == types.K_UINT || t == types.K_UFLOAT) { c.syUntyped[s] = true; }
    if t == types.K_UINT { t = types.K_I64; } else if t == types.K_UFLOAT { t = types.K_F32; }
    c.syType[s] = t;
    c.syConst[s] = v;
    c.mod = saveMod;
    c.scope = saveScope;
    c.env = saveEnv;
    c.cur = saveCur;
    v
}

// floatLitVal is a float literal's value; floatLitSuffix its suffix.
fn floatLitVal(view checker.Checker c, int n) : f64 {
    let s = c.tr.s[n];
    var k = 0;
    while k < s.len() && s.byteAt(k) != 102 { k += 1; }
    core.bitcast<f64>(util.parseFloat(s.sub(0, k), false))
}

fn floatLitSuffix(view checker.Checker c, int n) : str {
    let s = c.tr.s[n];
    var k = 0;
    while k < s.len() && s.byteAt(k) != 102 { k += 1; }
    s.sub(k, s.len())
}

// argExpr is the expression of a call argument (inside a name or ref mark).
fn argExpr(view checker.Checker c, int a) : int {
    let k = c.tr.kind[a];
    if k == ast.N_NAMEDARG { return argExpr(c, c.tr.a[a]); }
    if k == ast.N_REF { return c.tr.a[a]; }
    a
}

// litFloatKind is K_F32 or K_F64 when the checker gave the literal e a
// float type, else 0 (an integer, or not checked yet).
fn litFloatKind(view checker.Checker c, int e) : int {
    if e >= c.nT.len() { return 0; }
    let t = c.nT[e];
    if t < 0 || !c.ty.isFloat(t) { return 0; }
    let k = c.ty.kindOf(c.ty.numBase(t));
    k == types.K_F32 || k == types.K_F64 ? k : 0
}

// constEval folds e to a constant if possible (-1 if not). e must already
// be checked for nodes that need type information (sizeof, consts).
fn constEval(ref checker.Checker c, int e) : int {
    if e < 0 { return -1; }
    let k = c.tr.kind[e];
    if k == ast.N_INT {
        let v = c.tr.a[e];
        // an integer literal given a float type is a float, as at run
        // time: const f64 THIRD = 1 / 3 is 0.333..., not 0
        let ft = litFloatKind(c, e);
        if ft != 0 {
            let f = v < 0 ? f64(u64.wrap(v)) : f64(v);
            return ref c.constFloat(ft == types.K_F32 ? f64(f32(f)) : f);
        }
        return ref c.constInt(v, v < 0);
    }
    if k == ast.N_FLOAT {
        // an f32 literal is rounded to f32 before it is used, so f32
        // constant arithmetic rounds at each step as at run time
        let f = floatLitVal(c, e);
        return ref c.constFloat(litFloatKind(c, e) == types.K_F32 ? f64(f32(f)) : f);
    }
    if k == ast.N_BOOL { return ref c.constBool(c.tr.a[e] == 1); }
    if k == ast.N_CHAR {
        let v = ref c.newConst(checker.CV_CHAR);
        c.cvI[v] = c.tr.a[e];
        return v;
    }
    if k == ast.N_STR { return ref c.constStr(c.tr.s[e]); }
    if k == ast.N_INTERP {
        var sb = StrBuf.new();
        var i = 0;
        while i < c.tr.count(e) {
            let p = c.tr.kid(e, i);
            if c.tr.kind[p] != ast.N_STR { return -1; }
            ref sb.write(c.tr.s[p]);
            i += 1;
        }
        return ref c.constStr(sb.str());
    }
    if k == ast.N_PAREN { return constEval(ref c, c.tr.a[e]); }
    // core.includeStr("path"): the file's text, read when it was checked
    if k == ast.N_CALL && e < c.nKind.len() && c.nKind[e] == checker.CK_BUILTIN && c.nStr.get(e) == "core.includeStr" { return c.includeStrs.get(e); }
    if k == ast.N_STRUCTLIT {
        let st = c.nRef[e];
        if st < 0 || c.ty.kind[st] != types.T_STRUCT || c.tr.f[e] == 1 { return -1; }
        if c.lCount(e, 0) == 0 && c.ty.sFields[c.ty.info[st]].len() > 0 { return -1; }
        for f in c.l1(e) {
            if f < 0 { return -1; }
            if constEval(ref c, f) < 0 { return -1; }
        }
        let v = ref c.newConst(checker.CV_AGG);
        c.cvX[v] = e;
        return v;
    }
    if k == ast.N_LISTLIT {
        // a fixed array of constants: const NAMES = ["x", "y"]; lowered
        // where it is used, like a struct literal (a List literal builds
        // a heap list, so it is not a constant)
        if e >= c.nT.len() || c.nT[e] < 0 || c.ty.kind[c.nT[e]] != types.T_ARRAY { return -1; }
        var i = 0;
        while i < c.tr.count(e) {
            if constEval(ref c, c.tr.kid(e, i)) < 0 { return -1; }
            i += 1;
        }
        let v = ref c.newConst(checker.CV_AGG);
        c.cvX[v] = e;
        return v;
    }
    if k == ast.N_REPEATLIT {
        // [value; count] of a constant value is a constant fixed array
        if e >= c.nT.len() || c.nT[e] < 0 || c.ty.kind[c.nT[e]] != types.T_ARRAY { return -1; }
        if constEval(ref c, c.tr.a[e]) < 0 { return -1; }
        let v = ref c.newConst(checker.CV_AGG);
        c.cvX[v] = e;
        return v;
    }
    if k == ast.N_SIZEOF || k == ast.N_OFFSETOF || k == ast.N_ALIGNOF {
        if c.nT[e] < 0 { cexpr.check(ref c, e, -1); }
        let val = c.nRef[e];
        if val < 0 { return -1; }
        return ref c.constInt(val, false);
    }
    if k == ast.N_NAME {
        var s = c.nSym[e];
        if s < 0 { s = c.lookupIn(c.curScope(), c.tr.s[e]); }
        if s >= 0 && c.syKind[s] == checker.S_CONST { return constOf(ref c, s); }
        return -1;
    }
    if k == ast.N_FIELD {
        let s = c.nSym[e];
        if s >= 0 && c.syKind[s] == checker.S_CONST { return constOf(ref c, s); }
        let cs = c.nRef3.get(e);
        let mk = c.nKind[e];
        if cs >= 0 && (mk == checker.MK_CMEMBER || mk == checker.MK_CFIELD) {
            let cv = cimport.cSymConst(ref c, cs);
            if cv >= 0 { return cv; }
        }
        if mk == checker.MK_STATIC && c.nStr.get(e) != "" && c.nT[e] >= 0 {
            let cv = cexpr.builtinTypeConst(ref c, e);
            if cv >= 0 { return cv; }
        }
        if mk == checker.MK_PROP { return unitConst(ref c, e); }
        if mk == checker.MK_VARIANT && e < c.nT.len() && c.nT[e] >= 0 && c.ty.kind[c.nT[e]] == types.T_ENUM {
            // const DEFAULT = Team.Red: a variant without fields, lowered
            // where the constant is used
            let v = ref c.newConst(checker.CV_AGG);
            c.cvX[v] = e;
            return v;
        }
        return -1;
    }
    if k == ast.N_UNARY {
        let x = constEval(ref c, c.tr.b[e]);
        if x < 0 { return -1; }
        let op = c.tr.a[e];
        if c.cvKind[x] == checker.CV_AGG {
            if op == lexer.P_MINUS && e < c.nT.len() && isCoreUnitType(c, c.nT[e]) {
                let v = ref c.newConst(checker.CV_AGG);
                c.cvX[v] = e;
                return v;
            }
            return -1;
        }
        if op == lexer.P_MINUS {
            if c.cvKind[x] == checker.CV_INT {
                let v = ref c.constInt(-c.cvI[x], false);
                return wrapTo(ref c, v, e);
            }
            if c.cvKind[x] == checker.CV_FLOAT { return ref c.constFloat(-c.cvF[x]); }
        } else if op == lexer.P_BANG {
            if c.cvKind[x] == checker.CV_BOOL { return ref c.constBool(!c.cvB[x]); }
        } else if op == lexer.P_TILDE {
            if c.cvKind[x] == checker.CV_INT {
                let uns = c.cvU[x] || isU64(c, c.nT[c.tr.a[e]]);
                let r = c.cvI[x] ^ -1;
                let v = ref c.constInt(r, uns && r < 0);
                return wrapTo(ref c, v, e);
            }
        }
        return -1;
    }
    if k == ast.N_BINARY {
        let l = constEval(ref c, c.tr.b[e]);
        let r = constEval(ref c, c.tr.c[e]);
        if l < 0 || r < 0 { return -1; }
        if c.cvKind[l] == checker.CV_AGG || c.cvKind[r] == checker.CV_AGG {
            // 250.ms * 4, 1.s + 500.ms: core's unit types are folded by
            // lowering the whole expression where the constant is used
            if e < c.nT.len() && isCoreUnitType(c, c.nT[e]) {
                let v = ref c.newConst(checker.CV_AGG);
                c.cvX[v] = e;
                return v;
            }
            return -1;
        }
        // u64 operands too large for int are held as negative ints (cvU):
        // they divide, compare and shift right as unsigned, as at run time
        let lU64 = isU64(c, c.nT[c.tr.b[e]]);
        let uns = c.cvU[l] || c.cvU[r] || lU64 || isU64(c, c.nT[c.tr.c[e]]);
        let op = checker.opStr(c.tr.a[e]);
        var rr = r;
        if (op == "<<" || op == ">>") && c.cvKind[r] == checker.CV_INT {
            // the count is taken modulo the width of the shifted type, as
            // at run time: const u8 C = 1 << 9 is 2
            let bits = intWidth(c, c.nT[c.tr.b[e]]);
            if bits > 0 && bits < 64 { rr = ref c.constInt(c.cvI[r] & (bits - 1), false); }
        }
        let v = constBinary(ref c, op, l, rr, uns, lU64);
        return roundF32(ref c, wrapTo(ref c, v, e), e);
    }
    if k == ast.N_TERNARY {
        let cv = constEval(ref c, c.tr.a[e]);
        if cv < 0 || c.cvKind[cv] != checker.CV_BOOL { return -1; }
        if c.cvB[cv] { return constEval(ref c, c.tr.b[e]); }
        return constEval(ref c, c.tr.c[e]);
    }
    if k == ast.N_CALL {
        // explicit numeric conversions of constants: f32(3), u8(200)
        if c.nKind[e] == checker.CK_CONVERT && c.tr.count(e) == 1 {
            let x = constEval(ref c, argExpr(c, c.tr.kid(e, 0)));
            if x < 0 { return -1; }
            let to = c.nRef[e];
            if c.ty.isFloat(to) {
                var f = c.asFloat(x);
                // f32(x) rounds to f32, as at run time
                if c.ty.kindOf(c.ty.numBase(to)) == types.K_F32 { f = f64(f32(f)); }
                return ref c.constFloat(f);
            }
            if c.ty.isInt(to) {
                // a float that does not fit is reported by ccall.conversion
                if c.cvKind[x] == checker.CV_FLOAT { return ref floatToInt(ref c, c.cvF[x], to); }
                if c.cvKind[x] == checker.CV_BOOL { return ref c.constInt(c.cvB[x] ? 1 : 0, false); }
                return ref c.constInt(c.cvI[x], c.cvU[x]);
            }
        }
    }
    -1
}

// intWidth is the width in bits of integer type t (prim, ranged or
// distinct), 0 when t is not a concrete integer type.
fn intWidth(view checker.Checker c, int t) : int {
    if t < 0 || !c.ty.isInt(t) { return 0; }
    let k = c.ty.kindOf(c.ty.numBase(t));
    if k < types.K_I8 || k > types.K_U64 { return 0; }
    types.intBits(k)
}

// roundF32 rounds the float constant v, the value of the arithmetic node
// e, to f32 when e's type is f32, so each step of a constant of type f32
// rounds as it does at run time. Untyped float arithmetic keeps v exact
// until it gets a type where it is used.
fn roundF32(ref checker.Checker c, int v, int e) : int {
    if v < 0 || c.cvKind[v] != checker.CV_FLOAT || e >= c.nT.len() { return v; }
    let t = c.nT[e];
    if t < 0 || !c.ty.isFloat(t) || c.ty.kindOf(c.ty.numBase(t)) != types.K_F32 { return v; }
    let f = f64(f32(c.cvF[v]));
    if f == c.cvF[v] || f != f { return v; }
    ref c.constFloat(f)
}

// unitConst folds a unit property of a constant number, std.core's
// 4.kb, 4.mb, 1.gb (ints) and 10.s, 250.ms, 90.deg (Duration, Angle:
// lowered as the expression itself where the constant is used). -1 for
// any other property.
fn unitConst(ref checker.Checker c, int e) : int {
    let fi = c.nInst[e];
    if fi < 0 { return -1; }
    let fd = c.fiDecl[fi];
    let m = c.modOf(fd);
    if m < 0 || c.mName[m] != "std.core" { return -1; }
    let x = constEval(ref c, c.tr.a[e]);
    if x < 0 { return -1; }
    let xk = c.cvKind[x];
    if xk != checker.CV_INT && xk != checker.CV_FLOAT { return -1; }
    let name = c.tr.s[e];
    if xk == checker.CV_INT && !c.cvU[x] {
        var mul = 0;
        if name == "kb" { mul = 1024; }
        if name == "mb" { mul = 1024 * 1024; }
        if name == "gb" { mul = 1024 * 1024 * 1024; }
        if mul > 0 { return ref c.constInt(c.cvI[x] * mul, false); }
    }
    if isCoreUnitType(c, c.fiRet[fi]) {
        let v = ref c.newConst(checker.CV_AGG);
        c.cvX[v] = e;
        return v;
    }
    -1
}

// isCoreUnitType reports whether t is std.core's Duration or Angle, whose
// unit properties and operators are pure and so fold into constants.
fn isCoreUnitType(view checker.Checker c, int t) : bool {
    if t < 0 || c.ty.kind[t] != types.T_STRUCT { return false; }
    let si = c.ty.info[t];
    let m = c.ty.sMod[si];
    if m < 0 || c.mName[m] != "std.core" { return false; }
    let n = c.typeStr(t);
    n == "Duration" || n == "Angle"
}

// wrapTo wraps the integer constant v, the value of the arithmetic node
// e, to the width of e's type, as the arithmetic does at run time: with
// const u8 B = 200, B * 2 is 144 and ~B is 55. Untyped arithmetic (whose
// fit is checked where it gets its type), 64-bit and ranged types keep v.
fn wrapTo(ref checker.Checker c, int v, int e) : int {
    if v < 0 || c.cvKind[v] != checker.CV_INT || e >= c.nT.len() { return v; }
    let t = c.nT[e];
    if t < 0 || c.ty.kind[t] == types.T_RANGED { return v; }
    let k = c.ty.kindOf(c.ty.numBase(t));
    if k < types.K_I8 || k > types.K_U64 { return v; }
    let bits = types.intBits(k);
    if bits >= 64 { return v; }
    let x = c.cvI[v];
    var w = x & ((1 << bits) - 1);
    if k <= types.K_I64 && w >= 1 << (bits - 1) { w -= 1 << bits; }
    if w == x { return v; }
    ref c.constInt(w, false)
}

// f64ToInt truncates toward zero as Go's int64(f) does for values in range.
fn f64ToInt(f64 f) : int { lexprGoInt(f) }

// floatToInt converts the float constant f to integer type t as T(f)
// does at run time, truncating toward zero: -1 when NaN or the result
// does not fit in t (run time panics). u64 values of 2^63 and above are
// held as negative ints with cvU set.
fn floatToInt(ref checker.Checker c, f64 f, int t) : int {
    if f != f { return -1; }
    if isU64(c, t) && f >= 9223372036854775808.0 {
        if f >= 18446744073709551616.0 { return -1; }
        let v = ref c.constInt(core.bitcast<int>(u64(f)), true);
        if !fitsInt(c, v, t) { return -1; }
        return v;
    }
    if f < -9223372036854775808.0 || f >= 9223372036854775808.0 { return -1; }
    let v = ref c.constInt(int(f), false);
    if !fitsInt(c, v, t) { return -1; }
    v
}

fn lexprGoInt(f64 f) : int {
    let f64 lim = 9223372036854775807.0;
    if f != f || f >= lim || f < -lim { return -9223372036854775807 - 1; }
    int(f)
}

// isU64 reports whether t (-1: unknown) is u64, or a type based on it.
fn isU64(view checker.Checker c, int t) : bool {
    t >= 0 && c.ty.isInt(t) && c.ty.kindOf(c.ty.numBase(t)) == types.K_U64
}

fn ultConst(int a, int b) : bool { (a ^ (-9223372036854775807 - 1)) < (b ^ (-9223372036854775807 - 1)) }

fn constBinary(ref checker.Checker c, view str op, int l, int r, bool uns, bool lU64) : int {
    let lk = c.cvKind[l];
    let rk = c.cvKind[r];
    if lk == checker.CV_STR && rk == checker.CV_STR {
        if op == "==" { return ref c.constBool(c.cvS[l] == c.cvS[r]); }
        if op == "!=" { return ref c.constBool(c.cvS[l] != c.cvS[r]); }
        return -1;
    }
    if lk == checker.CV_BOOL && rk == checker.CV_BOOL {
        let a = c.cvB[l];
        let b = c.cvB[r];
        if op == "&&" { return ref c.constBool(a && b); }
        if op == "||" { return ref c.constBool(a || b); }
        if op == "==" { return ref c.constBool(a == b); }
        if op == "!=" { return ref c.constBool(a != b); }
        return -1;
    }
    if lk == checker.CV_FLOAT || rk == checker.CV_FLOAT {
        let a = c.asFloat(l);
        let b = c.asFloat(r);
        if op == "+" { return ref c.constFloat(a + b); }
        if op == "-" { return ref c.constFloat(a - b); }
        if op == "*" { return ref c.constFloat(a * b); }
        if op == "/" { return ref c.constFloat(a / b); }
        if op == "%" { return ref c.constFloat(a % b); }
        if op == "==" { return ref c.constBool(a == b); }
        if op == "!=" { return ref c.constBool(a != b); }
        if op == "<" { return ref c.constBool(a < b); }
        if op == "<=" { return ref c.constBool(a <= b); }
        if op == ">" { return ref c.constBool(a > b); }
        if op == ">=" { return ref c.constBool(a >= b); }
        return -1;
    }
    let a = c.cvI[l];
    let b = c.cvI[r];
    if uns {
        if op == "+" { return ref c.constInt(a + b, a + b < 0); }
        if op == "-" { return ref c.constInt(a - b, a - b < 0); }
        if op == "*" { return ref c.constInt(a * b, a * b < 0); }
        if op == "/" || op == "%" {
            if b == 0 { return -1; }
            let q = if op == "/" { core.bitcast<u64>(a) / core.bitcast<u64>(b) } else { core.bitcast<u64>(a) % core.bitcast<u64>(b) };
            let v = core.bitcast<int>(q);
            return ref c.constInt(v, v < 0);
        }
        if op == ">>" && (c.cvU[l] || lU64) {
            let v = core.bitcast<int>(core.bitcast<u64>(a) >> core.bitcast<u64>(b & 63));
            return ref c.constInt(v, v < 0);
        }
        if op == "<" { return ref c.constBool(ultConst(a, b)); }
        if op == "<=" { return ref c.constBool(!ultConst(b, a)); }
        if op == ">" { return ref c.constBool(ultConst(b, a)); }
        if op == ">=" { return ref c.constBool(!ultConst(a, b)); }
        if op == "&" || op == "|" || op == "^" || op == "<<" {
            let v = if op == "&" { a & b } else if op == "|" { a | b } else if op == "^" { a ^ b } else { shiftLeft(a, b) };
            return ref c.constInt(v, v < 0);
        }
    }
    if op == "+" { return ref c.constInt(a + b, false); }
    if op == "-" { return ref c.constInt(a - b, false); }
    if op == "*" { return ref c.constInt(a * b, false); }
    if op == "/" {
        if b == 0 { return -1; }
        return ref c.constInt(a / b, false);
    }
    if op == "%" {
        if b == 0 { return -1; }
        return ref c.constInt(a % b, false);
    }
    if op == "&" { return ref c.constInt(a & b, false); }
    if op == "|" { return ref c.constInt(a | b, false); }
    if op == "^" { return ref c.constInt(a ^ b, false); }
    if op == "<<" { return ref c.constInt(shiftLeft(a, b), false); }
    if op == ">>" { return ref c.constInt(shiftRight(a, b), false); }
    if op == "==" { return ref c.constBool(a == b); }
    if op == "!=" { return ref c.constBool(a != b); }
    if op == "<" { return ref c.constBool(a < b); }
    if op == "<=" { return ref c.constBool(a <= b); }
    if op == ">" { return ref c.constBool(a > b); }
    if op == ">=" { return ref c.constBool(a >= b); }
    -1
}

// shiftLeft and shiftRight shift as the generated code does: the count
// is taken modulo 64, so a constant shift gives what the same shift of
// values gives at run time.
fn shiftLeft(int a, int b) : int { a << (b & 63) }

fn shiftRight(int a, int b) : int { a >> (b & 63) }

// fitsInt reports whether constant v fits in integer type t (prim, ranged
// or distinct).
fn fitsInt(view checker.Checker c, int v, int t) : bool {
    if c.ty.kind[t] == types.T_RANGED {
        let ri = c.ty.info[t];
        if c.ty.rIsF[ri] {
            let f = c.asFloat(v);
            return f >= c.ty.rFLo[ri] && f <= c.ty.rFHi[ri];
        }
        if c.cvU[v] { return false; }
        return c.cvI[v] >= c.ty.rLo[ri] && c.cvI[v] <= c.ty.rHi[ri];
    }
    let k = c.ty.kindOf(c.ty.numBase(t));
    if c.cvU[v] { return k == types.K_U64; }
    let x = c.cvI[v];
    if x < 0 { return x >= types.intLo(k); }
    let hi = types.intHi(k);
    hi < 0 || x <= hi
}

fn checkComptimeAssert(ref checker.Checker c, int a) {
    let x = c.tr.a[a];
    cexpr.check(ref c, x, types.K_BOOL);
    let v = constEval(ref c, x);
    if v < 0 || c.cvKind[v] != checker.CV_BOOL {
        ref c.errf(a, "comptime assert needs a constant boolean expression");
        return;
    }
    if !c.cvB[v] {
        var msg = "";
        if c.tr.b[a] >= 0 {
            let m = constEval(ref c, c.tr.b[a]);
            if m >= 0 && c.cvKind[m] == checker.CV_STR { msg = ": {c.cvS[m]}"; }
        }
        var detail = "";
        if c.tr.kind[x] == ast.N_BINARY {
            let l = constEval(ref c, c.tr.b[x]);
            let r = constEval(ref c, c.tr.c[x]);
            if l >= 0 && r >= 0 && c.cvKind[l] == checker.CV_INT && c.cvKind[r] == checker.CV_INT {
                detail = " ({c.cvI[l]} {checker.opStr(c.tr.a[x])} {c.cvI[r]})";
            }
        }
        ref c.errf(a, "comptime assert failed{detail}{msg}");
    }
}

fn unparenNode(view checker.Checker c, int e) : int {
    var x = e;
    while x >= 0 && c.tr.kind[x] == ast.N_PAREN { x = c.tr.a[x]; }
    x
}
