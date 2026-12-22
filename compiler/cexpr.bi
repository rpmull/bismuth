// cexpr: expression checking (a port of check_expr.go).
import checker;
import types;
import ast;
import lexer;
import parser;
import util;
import ccall;
import cstmt;
import cconst;
import cvirt;
import cnarrow;
import cimport;

// Binary.Special (nKind of an N_BINARY): Go's "" "op" "eq" "cmp", and the
// further specials Go also uses ("null", "strcmp", "fmod").
const BS_NONE = 0;
const BS_OP = 1;
const BS_EQ = 2;
const BS_CMP = 3;
const BS_NULL = 4;
const BS_STRCMP = 5;
const BS_FMOD = 6;

// NF_AWAITDIRECT marks a call directly under await or spawn (Go's
// awaitDirect map), in nFlags.
const NF_AWAITDIRECT = 4096;

// check type-checks e with an optional expected type and records e.T.
fn check(ref checker.Checker c, int e, int want) : int {
    if e >= c.nT.len() { ref c.grow(); }
    if c.nT[e] >= 0 { return c.nT[e]; }
    // pz: whether a part of e failed (see Checker.pz); the parent's own
    // errors about e are then not reported
    let outer = c.pz;
    let errs = c.errors;
    c.pz = false;
    c.pzDepth += 1;
    var t = check1(ref c, e, want);
    c.pzDepth -= 1;
    if t < 0 { t = types.K_VOID; }
    // void after an error, or a local only an earlier error left void
    let failed = t == types.K_VOID && (c.errors > errs || (c.errors > 0 && c.tr.kind[e] == ast.N_NAME));
    c.pz = outer || c.pz || failed;
    ref c.setTy(e, t);
    t
}

// unwrapWant strips nullable/result wrappers to find what a literal or
// contextual expression should become.
fn unwrapWant(view checker.Checker c, int want0) : int {
    var want = want0;
    while want >= 0 {
        let k = c.ty.kind[want];
        if k == types.T_NULLABLE {
            want = c.ty.elem[want];
            continue;
        }
        if k == types.T_ENUM && c.ty.eIsResult[c.ty.info[want]] {
            want = c.ty.resultOk(want);
            continue;
        }
        return want;
    }
    want
}

fn check1(ref checker.Checker c, int e, int want) : int {
    let k = c.tr.kind[e];
    if k == ast.N_INT { return checkIntLit(ref c, e, want); }
    if k == ast.N_FLOAT {
        let suf = floatSuffix(c.tr.s[e]);
        if suf == "f32" {
            checkFloatLitFits(ref c, e, types.K_F32);
            return types.K_F32;
        }
        if suf == "f64" {
            checkFloatLitFits(ref c, e, types.K_F64);
            return types.K_F64;
        }
        let uw = unwrapWant(c, want);
        if uw >= 0 {
            let w = c.ty.numBase(uw);
            if c.ty.isFloat(w) {
                checkFloatLitFits(ref c, e, w);
                checkRangedFloatLit(ref c, e, uw, cconst.floatLitVal(c, e));
                return litTarget(ref c, uw);
            }
        }
        if !(cconst.floatLitVal(c, e) <= 1.7976931348623157e308) { ref c.errf(e, "{c.tr.s[e]} does not fit in f64"); }
        return types.K_UFLOAT;
    }
    if k == ast.N_BOOL { return types.K_BOOL; }
    if k == ast.N_CHAR { return types.K_CHAR; }
    if k == ast.N_NULL {
        if want >= 0 {
            if c.ty.kind[want] == types.T_NULLABLE { return want; }
            if c.ty.kind[want] == types.T_PTR { return want; }
        }
        return types.K_NULL;
    }
    if k == ast.N_STR { return types.K_STR; }
    if k == ast.N_INTERP {
        var i = 0;
        while i < c.tr.count(e) {
            var x = c.tr.kid(e, i);
            i += 1;
            // literal text parts (Go's parts without X) sit at the string's position
            if c.tr.kind[x] == ast.N_STR && c.tr.pos[x] == c.tr.pos[e] { continue; }
            if c.tr.kind[x] == ast.N_FMT { x = c.tr.a[x]; }
            let errsBefore = c.errors;
            let t0 = check(ref c, x, -1);
            let t = cstmt.defaultType(ref c, x, t0);
            let tk = c.ty.kind[t];
            if tk == types.T_MODULE || tk == types.T_TYPEVAL || tk == types.T_CMOD || tk == types.T_INTRMOD {
                ref c.errf(x, "cannot interpolate {c.typeStr(t)}");
            }
            // an expression that failed to check is void too: one error
            // as is a local bound to one (binding a void value is an error itself)
            if t == types.K_VOID && c.errors == errsBefore && c.tr.kind[x] != ast.N_NAME { ref c.errf(x, "cannot interpolate a void expression"); }
            if c.ty.isResult(t) {
                // printing results is allowed (generated formatting)
            }
        }
        return types.K_STR;
    }
    if k == ast.N_PAREN { return check(ref c, c.tr.a[e], want); }
    if k == ast.N_NAME { return checkIdent(ref c, e, want); }
    if k == ast.N_SELF {
        let s = c.lookupIn(c.curScope(), "self");
        if s < 0 {
            ref c.errf(e, "self is only valid inside methods");
            return types.K_VOID;
        }
        c.nSym[e] = s;
        noteUse(ref c, s);
        return c.syType[s];
    }
    if k == ast.N_FIELD {
        let mt = checkMember(ref c, e, want);
        return cnarrow.narrowedPath(ref c, e, mt);
    }
    if k == ast.N_INDEX { return checkIndex(ref c, e); }
    if k == ast.N_CALL { return ccall.checkCall(ref c, e, want); }
    if k == ast.N_UNARY { return checkUnary(ref c, e, want); }
    if k == ast.N_BINARY { return checkBinary(ref c, e, want); }
    if k == ast.N_TRY { return checkTry(ref c, e); }
    if k == ast.N_UNWRAP {
        let t = check(ref c, c.tr.a[e], -1);
        if c.ty.isNullable(t) { return c.ty.elem[t]; }
        if c.ty.isResult(t) { return c.ty.resultOk(t); }
        ref c.errf(e, "! needs a nullable value, got {c.typeStr(t)}");
        return t;
    }
    if k == ast.N_TERNARY {
        let cond = c.tr.a[e];
        let ea = c.tr.b[e];
        let eb = c.tr.c[e];
        check(ref c, cond, types.K_BOOL);
        coerce(ref c, cond, types.K_BOOL, false);
        var ta = -1;
        var tb = -1;
        // ok ? [] : xs: an empty list literal takes the other arm's type
        if want < 0 && isEmptyListLit(c, ea) && !isEmptyListLit(c, eb) {
            tb = ternaryArm(ref c, cond, eb, false, want);
            ta = ternaryArm(ref c, cond, ea, true, tb);
        } else {
            ta = ternaryArm(ref c, cond, ea, true, want);
            let wb = if want < 0 && isEmptyListLit(c, eb) { ta } else { want };
            tb = ternaryArm(ref c, cond, eb, false, wb);
        }
        if (ta == types.K_UINT || ta == types.K_UFLOAT) && tb != ta && tb != types.K_UINT && tb != types.K_UFLOAT {
            coerce(ref c, ea, tb, false);
            return tb;
        }
        if ta == tb { return ta; }
        var es = List<int>();
        ref es.push(ea);
        ref es.push(eb);
        var ts = List<int>();
        ref ts.push(ta);
        ref ts.push(tb);
        return cstmt.joinTypes(ref c, es, ts, want, e);
    }
    if k == ast.N_RANGE {
        let lo = c.tr.a[e];
        let hi = c.tr.b[e];
        var lt = -1;
        var ht = -1;
        if isContextual(c, lo) && !isContextual(c, hi) {
            ht = check(ref c, hi, -1);
            lt = check(ref c, lo, c.ty.underRanged(ht));
        } else {
            lt = check(ref c, lo, -1);
            ht = check(ref c, hi, c.ty.underRanged(lt));
        }
        var et = c.ty.underRanged(lt);
        if et == types.K_UINT {
            et = c.ty.underRanged(ht);
            if et == types.K_UINT { et = types.K_I64; }
        }
        if !c.ty.isInt(et) && c.ty.kindOf(et) != types.K_CHAR && !c.ty.isFloat(et) {
            ref c.errf(e, "range bounds must be integers, got {c.typeStr(et)}");
            et = types.K_I64;
        }
        coerce(ref c, lo, et, false);
        coerce(ref c, hi, et, false);
        return ref c.ty.mkRange(et);
    }
    if k == ast.N_LAMBDA {
        var wf = -1;
        if want >= 0 && c.ty.kind[want] == types.T_FUNC { wf = want; }
        return checkLambda(ref c, e, wf);
    }
    if k == ast.N_STRUCTLIT { return checkStructLit(ref c, e, want); }
    if k == ast.N_ENUMSHORT {
        let name = c.tr.s[e];
        // a bare .Ok is the success of a void ! E (as .Ok(v) is for T ! E, #289)
        if name == "Ok" && want >= 0 {
            var rw = want;
            if c.ty.kind[rw] == types.T_NULLABLE { rw = c.ty.elem[rw]; }
            if c.ty.isResult(rw) && c.ty.resultOk(rw) == types.K_VOID {
                ref c.resolveEnum(rw);
                let vr = c.ty.variant(rw, name);
                if vr >= 0 && c.ty.vFields[vr].len() == 0 {
                    c.nRef[e] = vr;
                    return rw;
                }
            }
        }
        let w = unwrapWant(c, want);
        if w >= 0 && c.ty.kind[w] == types.T_ENUM {
            ref c.resolveEnum(w);
            let vr = c.ty.variant(w, name);
            if vr >= 0 {
                if c.ty.vFields[vr].len() > 0 {
                    ref c.errf(e, "variant {c.ty.vName[vr]} carries data; write .{c.ty.vName[vr]}(...)");
                }
                c.nRef[e] = vr;
                return w;
            }
            ref c.errf(e, "{c.typeStr(w)} has no variant {name}");
            return w;
        }
        if want >= 0 {
            if c.ty.isResult(want) {
                let et = c.ty.resultErr(want);
                if c.ty.kind[et] == types.T_ENUM {
                    ref c.resolveEnum(et);
                    let vr = c.ty.variant(et, name);
                    if vr >= 0 {
                        c.nRef[e] = vr;
                        return et;
                    }
                }
            }
        }
        ref c.errf(e, "cannot infer the enum for .{name} here; write Type.{name}");
        return types.K_VOID;
    }
    if k == ast.N_TUPLE {
        let n = c.tr.count(e);
        if n == 0 { return types.K_VOID; }
        var ts = List<int>();
        let uw = unwrapWant(c, want);
        let wt = if uw >= 0 && c.ty.kind[uw] == types.T_TUPLE { uw } else { -1 };
        var i = 0;
        while i < n {
            let el = c.tr.kid(e, i);
            var w = -1;
            if wt >= 0 && i < c.ty.ll[wt] { w = c.ty.listAt(wt, i); }
            var t = check(ref c, el, w);
            if w >= 0 {
                coerce(ref c, el, w, false);
                t = w;
            } else {
                t = cstmt.defaultType(ref c, el, t);
            }
            ref ts.push(t);
            i += 1;
        }
        return ref c.ty.mkTuple(ts);
    }
    if k == ast.N_LISTLIT { return checkArrayLit(ref c, e, want); }
    if k == ast.N_REPEATLIT { return checkRepeatLit(ref c, e, want); }
    if k == ast.N_BLOCK { return cstmt.checkBlock(ref c, e, want, false); }
    if k == ast.N_IF { return cstmt.checkIf(ref c, e, want); }
    if k == ast.N_MATCH { return cstmt.checkMatch(ref c, e, want); }
    if k == ast.N_UNSAFE {
        c.unsafeN += 1;
        let t = cstmt.checkBlock(ref c, c.tr.a[e], want, false);
        c.unsafeN -= 1;
        return t;
    }
    if k == ast.N_AWAIT { return checkAwait(ref c, e, want); }
    if k == ast.N_SPAWN { return checkSpawn(ref c, e); }
    if k == ast.N_REF {
        let x = c.tr.a[e];
        if c.tr.kind[x] == ast.N_CALL {
            c.tr.f[x] = 1;
            return check(ref c, x, want);
        }
        ref c.errf(e, "`ref` marks a mutating method call (ref x.method()) or a reference argument (f(ref x))");
        return check(ref c, x, want);
    }
    if k == ast.N_SIZEOF {
        let t = ref c.resolveType(c.tr.a[e]);
        let s = ref c.sizeOf(t);
        if s < 0 {
            ref c.errf(e, "size of {c.typeStr(t)} is not known at compile time");
            c.nRef[e] = -1;
        } else {
            c.nRef[e] = s;
        }
        return types.K_UINT;
    }
    if k == ast.N_OFFSETOF {
        let t = ref c.resolveType(c.tr.a[e]);
        c.nRef[e] = -1;
        if c.ty.kind[t] != types.T_STRUCT {
            ref c.errf(e, "offsetof needs a struct type");
            return types.K_UINT;
        }
        ref c.resolveStruct(t);
        let fname = c.tr.s[e];
        let f = c.ty.field(t, fname);
        if f < 0 {
            ref c.errf(e, "{c.typeStr(t)} has no field {fname}");
            return types.K_UINT;
        }
        c.nRef[e] = c.ty.fOffset[f];
        return types.K_UINT;
    }
    if k == ast.N_ALIGNOF {
        // Go parses alignof(T) as a Call with Builtin "alignof"
        return ccall.checkCall(ref c, e, want);
    }
    if k == ast.N_TYPEEXPR {
        let t = ref c.resolveType(c.tr.a[e]);
        return ref c.ty.mkTypeVal(t);
    }
    if k == ast.N_TYPETEST { return cvirt.checkTypeTest(ref c, e); }
    ref c.errf(e, "unsupported expression");
    types.K_VOID
}

fn litTarget(ref checker.Checker c, int w) : int { w }

fn checkIntLit(ref checker.Checker c, int v, int want) : int {
    let suffix = c.tr.s[v];
    let val = c.tr.a[v];
    // a negated literal is checked as the negative value: -128 fits in i8,
    // and -9223372036854775808 in int (its digits wrap to the minimum)
    let neg = c.negLit == v;
    let text = if neg { "-{c.tr.s2.get(v)}" } else { c.tr.s2.get(v) };
    let fv = if neg && val > 0 { -val } else { val };
    let fu = if neg { val < 0 && val != -9223372036854775807 - 1 } else { val < 0 };
    if suffix != "" {
        let s = c.lookupIn(c.universe, suffix);
        if s < 0 || c.syTypeVal[s] < 0 || !c.ty.isInt(c.syTypeVal[s]) {
            ref c.errf(v, "invalid integer suffix {suffix}");
            return types.K_I64;
        }
        let st = c.syTypeVal[s];
        let cv = ref c.constInt(fv, fu);
        if !cconst.fitsInt(c, cv, st) {
            ref c.errf(v, "{text} does not fit in {c.typeStr(st)}");
        }
        return st;
    }
    let w = unwrapWant(c, want);
    if w >= 0 && c.ty.isNumeric(w) {
        if c.ty.isInt(w) {
            let cv = ref c.constInt(fv, fu);
            if !cconst.fitsInt(c, cv, w) {
                ref c.errf(v, "{text} does not fit in {rangeDesc(c, w)}");
            }
        }
        if !c.ty.isInt(w) { checkRangedFloatLit(ref c, v, w, val < 0 ? f64(u64.wrap(val)) : f64(val)); }
        return w;
    }
    types.K_UINT
}

// checkRangedFloatLit reports the literal e (value f, negated when a
// minus sign is on it) given the ranged float type t when it is outside
// t's range: let Unit u = 1.5 with type Unit = f32 in 0.0..=1.0.
fn checkRangedFloatLit(ref checker.Checker c, int e, int t, f64 f) {
    if c.ty.kind[t] != types.T_RANGED { return; }
    let ri = c.ty.info[t];
    if !c.ty.rIsF[ri] { return; }
    let neg = c.negLit == e;
    let x = neg ? -f : f;
    if x >= c.ty.rFLo[ri] && x <= c.ty.rFHi[ri] { return; }
    let text = c.tr.kind[e] == ast.N_INT ? c.tr.s2.get(e) : c.tr.s[e];
    ref c.errf(e, "{neg ? "-" : ""}{text} does not fit in {c.ty.name[t]} ({goFloatV(c.ty.rFLo[ri])}..={goFloatV(c.ty.rFHi[ri])})");
}

fn rangeDesc(view checker.Checker c, int t) : str {
    if c.ty.kind[t] == types.T_RANGED {
        let ri = c.ty.info[t];
        return "{c.ty.name[t]} ({c.ty.rLo[ri]}..={c.ty.rHi[ri]})";
    }
    c.typeStr(t)
}

// isContextual reports whether an expression's type depends on the
// expected type (so it should be checked after other arguments).
fn isContextual(view checker.Checker c, int e) : bool {
    let k = c.tr.kind[e];
    if k == ast.N_INT || k == ast.N_FLOAT || k == ast.N_NULL || k == ast.N_LAMBDA || k == ast.N_ENUMSHORT || k == ast.N_LISTLIT || k == ast.N_REPEATLIT || k == ast.N_SIZEOF || k == ast.N_OFFSETOF {
        return true;
    }
    if k == ast.N_STRUCTLIT { return c.tr.a[e] < 0; }
    // .Ok(v), .Circle(1.0): the enum comes from the expected type
    if k == ast.N_CALL { return c.tr.a[e] >= 0 && c.tr.kind[c.tr.a[e]] == ast.N_ENUMSHORT; }
    if k == ast.N_UNARY { return c.tr.a[e] == lexer.P_MINUS && isContextual(c, c.tr.b[e]); }
    if k == ast.N_PAREN { return isContextual(c, c.tr.a[e]); }
    if k == ast.N_BINARY { return isContextual(c, c.tr.b[e]) && isContextual(c, c.tr.c[e]); }
    if k == ast.N_IF || k == ast.N_MATCH || k == ast.N_TERNARY { return true; }
    if k == ast.N_BLOCK { return c.tr.a[e] >= 0; }
    if k == ast.N_TUPLE {
        var i = 0;
        while i < c.tr.count(e) {
            if isContextual(c, c.tr.kid(e, i)) { return true; }
            i += 1;
        }
        return false;
    }
    if k == ast.N_NAME {
        let s = if e < c.nSym.len() { c.nSym[e] } else { -1 };
        return s >= 0 && c.syUntyped[s];
    }
    false
}

// checkFloatLitFits reports float literal e when type t (f32 or f64)
// cannot hold it: too large (it would be infinity) or so small that it
// would be zero.
fn checkFloatLitFits(ref checker.Checker c, int e, int t) {
    let v = cconst.floatLitVal(c, e);
    if t == types.K_F32 {
        let txt = c.tr.s[e];
        let hint = if floatSuffix(txt) == "" { "; give it a type, such as f64({txt})" } else { "" };
        if v >= 3.4028235677973366e38 {
            ref c.errf(e, "{txt} does not fit in f32 (it would be infinity){hint}");
        } else if v > 0.0 && v <= 7.006492321624085e-46 {
            ref c.errf(e, "{txt} is too small for f32 (it would be 0.0){hint}");
        }
    } else if t == types.K_F64 && !(v <= 1.7976931348623157e308) {
        ref c.errf(e, "{c.tr.s[e]} does not fit in f64");
    }
}

// setLitType fixes the type of an untyped literal expression tree.

// ternaryArm checks one arm of cond ? a : b, with the variables cond
// proves non-null (when it is truth) narrowed.
fn ternaryArm(ref checker.Checker c, int cond, int arm, bool truth, int want) : int {
    let saveScope = c.scope;
    cstmt.pushScope(ref c);
    let ns = cstmt.nullChecks(ref c, cond, truth);
    for s in ns { cstmt.narrow(ref c, s); }
    var rs = List<int>();
    ref rs.push(arm);
    cnarrow.narrowPaths(ref c, cond, truth, rs);
    let t = check(ref c, arm, want);
    c.scope = saveScope;
    t
}

fn isEmptyListLit(view checker.Checker c, int e) : bool {
    var x = e;
    while x >= 0 && c.tr.kind[x] == ast.N_PAREN { x = c.tr.a[x]; }
    x >= 0 && c.tr.kind[x] == ast.N_LISTLIT && c.tr.count(x) == 0
}

fn setLitType(ref checker.Checker c, int e, int t) {
    if e < 0 { return; }
    let cur = c.nT[e];
    if cur != types.K_UINT && cur != types.K_UFLOAT { return; }
    ref c.setTy(e, t);
    let k = c.tr.kind[e];
    if k == ast.N_FLOAT && cur == types.K_UFLOAT {
        let b = c.ty.numBase(t);
        if b == types.K_F32 { checkFloatLitFits(ref c, e, b); }
    }
    if k == ast.N_UNARY {
        setLitType(ref c, c.tr.b[e], t);
    } else if k == ast.N_PAREN {
        setLitType(ref c, c.tr.a[e], t);
    } else if k == ast.N_BINARY {
        let op = c.tr.a[e];
        if op == lexer.P_SHL || op == parser.OP_SHR {
            setLitType(ref c, c.tr.b[e], t);
            setLitType(ref c, c.tr.c[e], t);
        } else {
            setLitType(ref c, c.tr.b[e], t);
            setLitType(ref c, c.tr.c[e], t);
        }
    } else if k == ast.N_TERNARY {
        setLitType(ref c, c.tr.b[e], t);
        setLitType(ref c, c.tr.c[e], t);
    }
}

// assignable reports whether a value of type from may be used where to is expected.
fn assignable(ref checker.Checker c, int from, int to) : bool {
    if from == to || from == types.K_NEVER { return true; }
    if from < 0 || to < 0 { return false; }
    if c.ty.kind[from] == types.T_RANGED && c.ty.elem[from] == to { return true; }
    if c.ty.kind[to] == types.T_NULLABLE {
        if from == types.K_NULL { return true; }
        return assignable(ref c, from, c.ty.elem[to]);
    }
    if c.ty.kind[to] == types.T_PTR && from == types.K_NULL { return true; }
    if ccall.sliceWidens(c, from, to) { return true; }
    cvirt.handleUpcast(ref c, from, to)
}

// coerce converts e (already checked) to want, recording the conversion.
// allowRes permits wrapping into a Result (return positions).
fn coerce(ref checker.Checker c, int e, int want, bool allowRes) : bool {
    // a value taken where a T is wanted (returned, stored, passed by
    // value) is handed on: a parameter named whole needs its own copy
    cstmt.noteOwnedUse(ref c, e);
    let t = c.nT[e];
    if want < 0 || t < 0 || t == want || t == types.K_NEVER || (want == types.K_VOID && t == types.K_VOID) { return true; }
    if want == types.K_VOID {
        return true; // value discarded
    }
    // untyped literals
    if t == types.K_UINT || t == types.K_UFLOAT {
        let w = unwrapWant(c, want);
        if t == types.K_UFLOAT && w >= 0 && c.ty.isInt(w) {
            ref c.errf(e, "float literal cannot become {c.typeStr(w)} (no implicit conversions)");
            return false;
        }
        if w < 0 || !c.ty.isNumeric(w) {
            ref c.errf(e, "number cannot be used as {c.typeStr(want)}");
            setLitType(ref c, e, types.K_I64);
            return false;
        }
        if c.ty.isInt(w) {
            let cv = cconst.constEval(ref c, e);
            if cv >= 0 && c.cvKind[cv] == checker.CV_INT && !cconst.fitsInt(c, cv, w) {
                ref c.errf(e, "{c.cvI[cv]} does not fit in {rangeDesc(c, w)}");
            }
        }
        if c.ty.kind[w] == types.T_RANGED && c.ty.rIsF[c.ty.info[w]] {
            let cv = cconst.constEval(ref c, e);
            if cv >= 0 && !cconst.fitsInt(c, cv, w) {
                ref c.errf(e, "{goFloatV(c.asFloat(cv))} does not fit in {c.ty.name[w]}");
            }
        }
        setLitType(ref c, e, w);
        if w != want { ref c.setConv(e, want); }
        return true;
    }
    if t == types.K_NULL {
        let wk = c.ty.kind[want];
        if wk == types.T_NULLABLE || wk == types.T_PTR {
            ref c.setTy(e, want);
            return true;
        }
        if c.ty.isResult(want) && allowRes {
            let ok = c.ty.resultOk(want);
            if c.ty.kind[ok] == types.T_NULLABLE {
                ref c.setTy(e, ok);
                ref c.setConv(e, want);
                return true;
            }
        }
        ref c.errf(e, "null cannot be {c.typeStr(want)} (only T? and pointers can be null)");
        return false;
    }
    if c.ty.kind[t] == types.T_RANGED && c.ty.elem[t] == want {
        ref c.setConv(e, want);
        return true;
    }
    if cvirt.handleUpcast(ref c, t, want) || ccall.sliceWidens(c, t, want) {
        ref c.setConv(e, want);
        return true;
    }
    if c.ty.kind[want] == types.T_NULLABLE {
        if assignable(ref c, t, c.ty.elem[want]) {
            ref c.setConv(e, want);
            return true;
        }
    }
    if allowRes {
        if c.ty.isResult(want) {
            if assignable(ref c, t, c.ty.resultOk(want)) {
                // T ! T (or an error type the value also converts to): a bare
                // value is taken as Ok, which reads the same as an error (#278)
                let er = c.ty.resultErr(want);
                if t == er || fromVariant(ref c, er, t) >= 0 {
                    ref c.diag(e, "{c.typeStr(t)} can be the value or the error of {c.typeStr(want)} and is taken as the value; write .Ok(...) or .Err(...) to say which", true);
                }
                ref c.setConv(e, want);
                return true;
            }
            if t == c.ty.resultErr(want) {
                ref c.setConv(e, want);
                return true;
            }
            if fromVariant(ref c, c.ty.resultErr(want), t) >= 0 {
                ref c.setConv(e, want);
                return true;
            }
        }
    }
    ref c.errf(e, "type mismatch: expected {c.typeStr(want)}, got {c.typeStr(t)}{mismatchHint(c, t, want)}");
    false
}

fn mismatchHint(view checker.Checker c, int from, int to) : str {
    if c.ty.isNumeric(from) && c.ty.isNumeric(to) {
        return " (convert explicitly: {c.typeStr(to)}(x))";
    }
    if c.ty.kind[from] == types.T_DISTINCT && c.ty.elem[from] == to {
        return " ({c.ty.name[from]} is distinct; convert with {c.typeStr(to)}(x))";
    }
    if c.ty.kind[to] == types.T_DISTINCT && c.ty.elem[to] == from {
        return " ({c.ty.name[to]} is distinct; convert with {c.ty.name[to]}(x))";
    }
    if c.ty.kind[to] == types.T_RANGED && c.ty.elem[to] == from {
        let n = c.ty.name[to];
        return " (use {n}.clamp(x), {n}.check(x)? or {n}(x))";
    }
    if c.ty.kind[from] == types.T_NULLABLE && c.ty.elem[from] == to {
        return " (check for null first, or use ?? / !)";
    }
    if c.ty.isResult(from) && c.ty.resultOk(from) == to {
        return " (handle the error with ?, .or(...) or .expect(...))";
    }
    if ccall.sliceWidens(c, to, from) {
        return " (a Slice is read-only; take a MutSlice with asMutSlice() from a list that may change)";
    }
    ""
}

// threadEscapeCheck rejects a lambda given to core.startThread (or
// startThreadStack) that captures anything: lambdas capture by reference,
// and the thread runs on after the frames holding the captured variables
// are gone (#260).
fn threadEscapeCheck(ref checker.Checker c, int e, int at) {
    if e < 0 || c.cur < 0 { return; }
    let x = cnarrow.unparen(c, e);
    if x < 0 { return; }
    let k = c.tr.kind[x];
    if k == ast.N_LAMBDA {
        let ctx = c.nRef3.get(x);
        if ctx < 0 { return; }
        for s in c.cxCaptures[ctx] {
            let n = c.syName[s];
            ref c.errf(at, "this lambda captures {n} by reference and runs on a thread of its own, which can outlive {n}; read what it needs through a global or a static, or start it with a function that captures nothing");
            return;
        }
        return;
    }
    if k == ast.N_NAME {
        var s = c.nSym[x];
        while s >= 0 && c.syNarrowOf[s] >= 0 { s = c.syNarrowOf[s]; }
        if s >= 0 && c.syKind[s] == checker.S_VAR && cstmt.stateGet(c, "cexpr:lamseen{s}") == 0 {
            cstmt.stateSet(ref c, "cexpr:lamseen{s}", 1);
            for l in cstmt.lamLinks(c, s) { threadEscapeCheck(ref c, l, at); }
            cstmt.stateSet(ref c, "cexpr:lamseen{s}", 0);
        }
        return;
    }
    if k == ast.N_BLOCK { threadEscapeCheck(ref c, c.tr.a[x], at); return; }
    if k == ast.N_IF || k == ast.N_TERNARY {
        threadEscapeCheck(ref c, c.tr.b[x], at);
        threadEscapeCheck(ref c, c.tr.c[x], at);
    }
}

// escapeCheck rejects a returned value that holds a lambda capturing a
// local of the function returning it: lambdas capture by reference, so
// the lambda would read the local after its frame is gone.
fn escapeCheck(ref checker.Checker c, int e, int at) { escapeCheckIn(ref c, e, at, ESC_RETURN); }

// detachEscapeCheck rejects detaching a task (spawn f(...).detach()) that
// keeps a lambda capturing a local: the task runs on after this function
// returns, as a returned lambda would (#518: a route lambda in an
// http.Server served by a detached task).
fn detachEscapeCheck(ref checker.Checker c, int e, int at) { escapeCheckIn(ref c, e, at, ESC_DETACH); }

// escapeCheckIn's modes: what e escapes into. A mode of 0 or more is a
// callee, the function whose parameter e is passed to and which keeps
// that parameter in a detached task.
const ESC_RETURN = -1; // returned
const ESC_DETACH = -2; // kept by a task detached here
const ESC_MARK = -3; // passed to a parameter kept by a detached task: mark only

fn escapeCheckIn(ref checker.Checker c, int e, int at, int mode) {
    if e < 0 || c.cur < 0 { return; }
    let x = cnarrow.unparen(c, e);
    if x < 0 { return; }
    if mode == ESC_RETURN && cstmt.sliceEscapes(ref c, x, at) { return; }
    let k = c.tr.kind[x];
    if k == ast.N_LAMBDA {
        let ctx = c.nRef3.get(x);
        if ctx < 0 { return; }
        for s in c.cxCaptures[ctx] {
            if c.syCtx[s] == c.cur {
                let n = c.syName[s];
                if mode >= 0 {
                    let fname = c.tr.s[c.fiDecl[mode]];
                    ref c.errf(at, "this lambda captures {n} by reference and {fname} keeps it in a detached task, which runs on after {n} is gone; pass a lambda that captures nothing, or reach what it needs through a global");
                } else if mode == ESC_DETACH {
                    ref c.errf(at, "this task keeps a lambda that captures {n} by reference, and detached it runs on after {n} is gone; await the task in this function instead of detaching it, or reach what the lambda needs through a global");
                } else if mode == ESC_RETURN {
                    ref c.errf(at, "this lambda captures {n} by reference and is returned, so it would outlive {n}; pass {n} as a parameter of the lambda or keep it in a Shared");
                }
                return;
            }
        }
        return;
    }
    if k == ast.N_NAME {
        var s = c.nSym[x];
        while s >= 0 && c.syNarrowOf[s] >= 0 { s = c.syNarrowOf[s]; }
        if s >= 0 && c.syKind[s] == checker.S_VAR && c.syCtx[s] == c.cur && cstmt.stateGet(c, "cexpr:lamseen{s}") == 0 {
            // a local may be stored into itself (h = h): followed once
            cstmt.stateSet(ref c, "cexpr:lamseen{s}", 1);
            for l in cstmt.lamLinks(c, s) { escapeCheckIn(ref c, l, at, mode); }
            cstmt.stateSet(ref c, "cexpr:lamseen{s}", 0);
            // a parameter kept by a detached task: what callers pass for it
            // must not capture their locals either (#533)
            if mode != ESC_RETURN && c.syIsParam[s] { escMarkParam(ref c, s); }
        }
        return;
    }
    if k == ast.N_BLOCK {
        escapeCheckIn(ref c, c.tr.a[x], at, mode);
        return;
    }
    if k == ast.N_SPAWN {
        // the task keeps its arguments and may run after this returns
        let call = c.tr.a[x];
        if call >= 0 && c.tr.kind[call] == ast.N_CALL {
            // and a method's receiver (srv in spawn srv.serve(l))
            let fnx = c.tr.a[call];
            if fnx >= 0 && c.tr.kind[fnx] == ast.N_FIELD { escapeCheckIn(ref c, c.tr.a[fnx], at, mode); }
            var i = 0;
            while i < c.tr.count(call) {
                escapeCheckIn(ref c, ccall.callArg(c, call, i), at, mode);
                i += 1;
            }
        }
        return;
    }
    if k == ast.N_CALL {
        // a call whose result can hold an argument may return it inside
        // (an enum variant, a struct a helper builds)
        let rt = c.tyOf(x);
        var i = 0;
        while rt >= 0 && i < c.tr.count(x) {
            let a = ccall.callArg(c, x, i);
            i += 1;
            if a >= 0 && c.tyOf(a) >= 0 && holdsType(ref c, rt, c.tyOf(a), 0) { escapeCheckIn(ref c, a, at, mode); }
        }
        return;
    }
    if k == ast.N_IF || k == ast.N_TERNARY {
        escapeCheckIn(ref c, c.tr.b[x], at, mode);
        escapeCheckIn(ref c, c.tr.c[x], at, mode);
        return;
    }
    if k == ast.N_REPEATLIT {
        escapeCheckIn(ref c, c.tr.a[x], at, mode);
        return;
    }
    if k == ast.N_MATCH || k == ast.N_LISTLIT || k == ast.N_STRUCTLIT || k == ast.N_TUPLE {
        var i = 0;
        while i < c.tr.count(x) {
            let kid = c.tr.kid(x, i);
            i += 1;
            if k == ast.N_MATCH {
                escapeCheckIn(ref c, c.tr.a[kid], at, mode);
            } else if k == ast.N_STRUCTLIT {
                escapeCheckIn(ref c, c.tr.a[kid], at, mode);
            } else {
                escapeCheckIn(ref c, kid, at, mode);
            }
        }
    }
}

// escMarkParam records that parameter s of the function being checked is
// kept by a detached task, so checkEscapingParams checks its arguments.
fn escMarkParam(ref checker.Checker c, int s) {
    let fi = c.cxInst[c.cur];
    if fi < 0 { return; }
    let idx = c.fiParams[fi].indexOf(s) ?? -1;
    if idx < 0 || !holdsFunc(ref c, c.syType[s], 0) || cstmt.stateGet(c, "cexpr:escp{fi}:{idx}") != 0 { return; }
    cstmt.stateSet(ref c, "cexpr:escp{fi}:{idx}", 1);
    cstmt.stateSet(ref c, "cexpr:escChanged", 1);
}

// escRecord remembers call, just checked, when it passes a value that may
// hold a lambda to a parameter whose type can hold a function: the callee
// may keep that parameter in a detached task, which is only known once
// every body is checked (checkEscapingParams).
fn escRecord(ref checker.Checker c, int call) {
    let fi = c.nInst[call];
    if fi < 0 || c.cur < 0 || c.tr.kind[call] != ast.N_CALL { return; }
    let slots = c.l1(call);
    var i = 0;
    while i < slots.len() {
        let a = cnarrow.unparen(c, slots[i]);
        if a >= 0 && cstmt.lamLinkable(c, a) && escFnParam(ref c, fi, i) {
            ref c.escCalls.push(call);
            ref c.escCallee.push(fi);
            ref c.escCtx.push(c.cur);
            ref c.escFi.push(c.checkingFi);
            return;
        }
        i += 1;
    }
}

// escFnParam reports whether parameter i of fi can hold a function.
fn escFnParam(ref checker.Checker c, int fi, int i) : bool {
    if i >= c.fiPTypes[fi].len() / 2 { return false; }
    var v = cstmt.stateGet(c, "cexpr:fnp{fi}:{i}");
    if v == 0 {
        v = holdsFunc(ref c, c.fiPTypes[fi][2 * i + 1], 0) ? 2 : 1;
        cstmt.stateSet(ref c, "cexpr:fnp{fi}:{i}", v);
    }
    v == 2
}

// checkEscapingParams rejects passing a lambda that captures a local of
// the caller to a parameter its callee keeps in a detached task (spawn
// each(f) then detach, as std.stream.buffered does): the task calls the
// lambda after the caller's frame is gone (#533). A parameter passed on to
// such a parameter is kept too, so the marks are spread to a fixed point
// first.
fn checkEscapingParams(ref checker.Checker c) {
    let saveCur = c.cur;
    let saveFi = c.checkingFi;
    var round = 0;
    while round < 32 {
        cstmt.stateSet(ref c, "cexpr:escChanged", 0);
        escWalkCalls(ref c, false);
        if cstmt.stateGet(c, "cexpr:escChanged") == 0 { break; }
        round += 1;
    }
    escWalkCalls(ref c, true);
    c.cur = saveCur;
    c.checkingFi = saveFi;
}

fn escWalkCalls(ref checker.Checker c, bool report) {
    var j = 0;
    while j < c.escCalls.len() {
        let call = c.escCalls[j];
        let fi = c.escCallee[j];
        c.cur = c.escCtx[j];
        c.checkingFi = c.escFi[j];
        j += 1;
        let slots = c.l1(call);
        var i = 0;
        while i < slots.len() {
            let a = slots[i];
            if a >= 0 && cstmt.stateGet(c, "cexpr:escp{fi}:{i}") != 0 { escapeCheckIn(ref c, a, a, report ? fi : ESC_MARK); }
            i += 1;
        }
    }
}

// scopeDepth is how many scopes out from the current one local s was
// declared (-1 when it is not visible from here).
fn scopeDepth(view checker.Checker c, int s) : int {
    var sc = c.scope;
    var d = 0;
    while sc >= 0 {
        if c.scSyms[sc].get(c.syName[s]) == s { return d; }
        if sc == c.scParent[sc] { break; }
        sc = c.scParent[sc];
        d += 1;
    }
    -1
}

// holdsFunc reports whether a value of type t can hold a function value
// (t is a function type, or holds one through fields, elements, payloads
// and pointers).
fn holdsFunc(ref checker.Checker c, int t, int depth) : bool {
    if t < 0 || depth > 8 { return false; }
    let k = c.ty.kind[t];
    if k == types.T_FUNC { return true; }
    if k == types.T_NULLABLE || k == types.T_PTR || k == types.T_ARRAY || k == types.T_RANGED || k == types.T_DISTINCT {
        return holdsFunc(ref c, c.ty.elem[t], depth + 1);
    }
    if k == types.T_TUPLE {
        var i = 0;
        while i < c.ty.ll[t] {
            if holdsFunc(ref c, c.ty.listAt(t, i), depth + 1) { return true; }
            i += 1;
        }
        return false;
    }
    // the field lists are copied: resolving a field's struct type adds
    // to the tables they live in
    if k == types.T_STRUCT {
        ref c.resolveStruct(t);
        let fs = c.ty.sFields[c.ty.info[t]];
        for f in fs {
            if holdsFunc(ref c, c.ty.fType[f], depth + 1) { return true; }
        }
        return false;
    }
    if k == types.T_ENUM {
        let vs = c.ty.eVariants[c.ty.info[t]];
        for v in vs {
            let fs = c.ty.vFields[v];
            for f in fs {
                if holdsFunc(ref c, c.ty.fType[f], depth + 1) { return true; }
            }
        }
    }
    false
}

// holdsType reports whether a value of type t can hold a value of type
// want: t itself, or through fields, elements, payloads and pointers (a
// List<T> holds T through its data pointer).
fn holdsType(ref checker.Checker c, int t, int want, int depth) : bool {
    if t < 0 || depth > 8 { return false; }
    if t == want { return true; }
    let k = c.ty.kind[t];
    // function types are not all interned: compare them by what they are
    if k == types.T_FUNC { return c.ty.kind[want] == types.T_FUNC && c.typeStr(t) == c.typeStr(want); }
    if k == types.T_NULLABLE || k == types.T_PTR || k == types.T_ARRAY || k == types.T_RANGED || k == types.T_DISTINCT {
        return holdsType(ref c, c.ty.elem[t], want, depth + 1);
    }
    if k == types.T_TUPLE {
        var i = 0;
        while i < c.ty.ll[t] {
            if holdsType(ref c, c.ty.listAt(t, i), want, depth + 1) { return true; }
            i += 1;
        }
        return false;
    }
    if k == types.T_STRUCT {
        // an instance's fields are filled in when it is first resolved
        ref c.resolveStruct(t);
        let fs = c.ty.sFields[c.ty.info[t]];
        for f in fs {
            if holdsType(ref c, c.ty.fType[f], want, depth + 1) { return true; }
        }
        return false;
    }
    if k == types.T_ENUM {
        let vs = c.ty.eVariants[c.ty.info[t]];
        for v in vs {
            let fs = c.ty.vFields[v];
            for f in fs {
                if holdsType(ref c, c.ty.fType[f], want, depth + 1) { return true; }
            }
        }
    }
    false
}

// storeCheck rejects storing a lambda e (or a local holding one) into the
// variable root, of type into (by assignment or a mutating method call),
// when the lambda captures a local declared in a scope inside root's and
// into can hold it: lambdas capture by reference, so the stored lambda
// would read the local after its scope ended (a loop body's local, shared
// by every lambda stored from it).
fn storeCheck(ref checker.Checker c, int e, int root, int at, int into) {
    if e < 0 || root < 0 || c.cur < 0 || c.syKind[root] != checker.S_VAR { return; }
    let x = cnarrow.unparen(c, e);
    if x < 0 { return; }
    let k = c.tr.kind[x];
    if k == ast.N_NAME {
        let s = c.nSym[x];
        if s >= 0 && c.syKind[s] == checker.S_VAR && c.syCtx[s] == c.cur && cstmt.stateGet(c, "cexpr:lamseen{s}") == 0 {
            cstmt.stateSet(ref c, "cexpr:lamseen{s}", 1);
            for l in cstmt.lamLinks(c, s) { storeCheck(ref c, l, root, at, into); }
            cstmt.stateSet(ref c, "cexpr:lamseen{s}", 0);
        }
        return;
    }
    // a lambda stored inside what is stored: a struct, tuple or list
    // literal, a branch's value, or what a call builds around it (#194)
    if k == ast.N_BLOCK {
        storeCheck(ref c, c.tr.a[x], root, at, into);
        return;
    }
    if k == ast.N_IF {
        storeCheck(ref c, c.tr.b[x], root, at, into);
        storeCheck(ref c, c.tr.c[x], root, at, into);
        return;
    }
    if k == ast.N_TERNARY {
        storeCheck(ref c, c.tr.b[x], root, at, into);
        storeCheck(ref c, c.tr.c[x], root, at, into);
        return;
    }
    if k == ast.N_REPEATLIT {
        storeCheck(ref c, c.tr.a[x], root, at, into);
        return;
    }
    if k == ast.N_MATCH || k == ast.N_LISTLIT || k == ast.N_STRUCTLIT || k == ast.N_TUPLE {
        var i = 0;
        while i < c.tr.count(x) {
            let kid = c.tr.kid(x, i);
            i += 1;
            if k == ast.N_MATCH || k == ast.N_STRUCTLIT {
                storeCheck(ref c, c.tr.a[kid], root, at, into);
            } else {
                storeCheck(ref c, kid, root, at, into);
            }
        }
        return;
    }
    if k == ast.N_CALL {
        let rt = c.tyOf(x);
        var i = 0;
        while rt >= 0 && i < c.tr.count(x) {
            let a = ccall.callArg(c, x, i);
            i += 1;
            if a >= 0 && c.tyOf(a) >= 0 && holdsType(ref c, rt, c.tyOf(a), 0) { storeCheck(ref c, a, root, at, into); }
        }
        return;
    }
    if k != ast.N_LAMBDA { return; }
    let ctx = c.nRef3.get(x);
    if ctx < 0 || !holdsType(ref c, into, c.nT[x], 0) { return; }
    let dr = scopeDepth(c, root);
    if dr < 0 { return; }
    // a ref parameter (ref self included) is the caller's: what is stored
    // through it outlives every local and parameter of this function
    let outward = c.syIsParam[root] && c.syMode[root] == ast.M_REF;
    for s in c.cxCaptures[ctx] {
        if c.syCtx[s] != c.cur {
            // through a lambda's ref parameter (Mutex.lock's callback) the
            // store reaches what its caller passed, which can outlive the
            // frames of every function enclosing the lambda (#355)
            if outward && c.syCtx[root] == c.cur && encloses(c, c.syCtx[s], c.cur) {
                let n = c.syName[s];
                ref c.errf(at, "this lambda captures {n} by reference and is stored in {c.syName[root]}, which outlives {n}; pass {n} as a parameter of the lambda or keep it in a Shared");
                return;
            }
            continue;
        }
        let ds = scopeDepth(c, s);
        if outward || ds >= 0 && ds < dr {
            let n = c.syName[s];
            ref c.errf(at, "this lambda captures {n} by reference and is stored in {c.syName[root]}, which outlives {n}; pass {n} as a parameter of the lambda or keep it in a Shared");
            return;
        }
    }
    // a narrowing ends with its scope, after which the variable may be set
    // to null while the stored lambda still reads it as non-null (#226)
    let nn = cstmt.stateGet(c, "cexpr:lamnarrowN{ctx}");
    var i = 0;
    while i < nn {
        let u = cstmt.stateGet(c, "cexpr:lamnarrow{ctx}#{i}") - 1;
        i += 1;
        let du = scopeDepth(c, u);
        if outward || du >= 0 && du < dr {
            let n = c.syName[u];
            ref c.errf(at, "this lambda uses {n} as non-null and is stored in {c.syName[root]}, which outlives the null check of {n}; check {n} for null inside the lambda");
            return;
        }
    }
}

// encloses reports whether context outer is a strict ancestor of inner.
fn encloses(view checker.Checker c, int outer, int inner) : bool {
    if outer < 0 || inner < 0 { return false; }
    var x = c.cxParent[inner];
    var n = 0;
    while x >= 0 && n < 64 {
        if x == outer { return true; }
        x = c.cxParent[x];
        n += 1;
    }
    false
}

// coerceReturn coerces a returned value to the function's return type.
fn coerceReturn(ref checker.Checker c, int e, int ret) {
    escapeCheck(ref c, e, e);
    let et = c.nT[e];
    if ret == types.K_VOID {
        if et >= 0 && et != types.K_VOID && et != types.K_NEVER {
            if c.ty.isResult(et) {
                ref c.errf(e, "unhandled result of type {c.typeStr(et)}");
            }
        }
        return;
    }
    if c.ty.isResult(ret) && c.ty.resultOk(ret) == types.K_VOID && et == types.K_VOID { return; }
    coerce(ref c, e, ret, true);
}

// fromVariant finds the `from E` variant of enum t that wraps type e.
fn fromVariant(ref checker.Checker c, int t, int e) : int {
    if t < 0 || c.ty.kind[t] != types.T_ENUM { return -1; }
    ref c.resolveEnum(t);
    for v in c.ty.enumVariants(t) {
        if c.ty.vFrom[v] >= 0 && c.ty.vFrom[v] == e { return v; }
    }
    -1
}

// countUse counts a use (at name v, or -1) of local s for last-use moves:
// lowering moves a local out at the name whose count is the last one.
// Uses inside a lambda or defer, which may run later, rule moves out.
fn countUse(ref checker.Checker c, int s0, int v) {
    var s = s0;
    while c.syNarrowOf[s] >= 0 { s = c.syNarrowOf[s]; }
    let t = c.syType[s];
    if t < 0 { return; }
    if t != types.K_STR {
        let k = c.ty.kind[t];
        if k != types.T_STRUCT && k != types.T_TUPLE && k != types.T_ARRAY && k != types.T_NULLABLE && k != types.T_ENUM { return; }
    }
    if c.syCtx[s] != c.cur || cstmt.inDefer(c) > 0 { ref c.useNoMove.put(s, 1); }
    let n = max(c.useCount.get(s), 0) + 1;
    ref c.useCount.put(s, n);
    // the statement of s's own block level that holds this use: evaluation
    // order inside one statement is not source order (a struct literal's
    // fields go in declaration order), so a use only moves when it is the
    // one use of s in that statement (#344, #348)
    let lvl = c.declLevel.get(s);
    var top = -1;
    if lvl >= 0 && lvl < c.moveStmts.len() { top = c.moveStmts[lvl]; }
    if top >= 0 && c.stmtUse.get(s) == top {
        ref c.stmtCount.put(s, c.stmtCount.get(s) + 1);
    } else {
        ref c.stmtUse.put(s, top);
        ref c.stmtCount.put(s, 1);
    }
    // only a let local or by-value parameter, used in the same loops as its
    // declaration (a use in a loop that doesn't hold the declaration runs again)
    if v >= 0 && top >= 0 && c.declLoops.get(s) == c.moveLoops { ref c.nameUse.put(v, n); }
}

// lastUseMoves reports whether name v is the last use of local s and the
// only one in its statement (countUse), so lowering may move s out there.
fn lastUseMoves(view checker.Checker c, int s, int v) : bool {
    let n = c.nameUse.get(v);
    n >= 0 && n == c.useCount.get(s) && c.useNoMove.get(s) < 0 && c.stmtCount.get(s) == 1
}

fn noteUse(ref checker.Checker c, int s) {
    c.syUsed[s] = true;
    if c.cur < 0 || c.syKind[s] != checker.S_VAR { return; }
    if c.syNarrowOf[s] >= 0 && (c.syNarrowCtx[s] != c.cur || cstmt.inDefer(c) > cstmt.stateGet(c, "cnarrow:defer{s}")) {
        // a lambda or defer reading x as non-null can run after a later
        // x = maybeNull in the checked region (cnarrow.assignNarrowed)
        cstmt.stateSet(ref c, "cnarrow:late{s}", 1);
        // and each lambda between here and the narrowing remembers it, for
        // storeCheck: stored where it outlives the narrowing, it could run
        // after the variable is set to null outside it (#226)
        var k = c.cur;
        while k >= 0 && k != c.syNarrowCtx[s] {
            if c.cxKind[k] == checker.CX_LAMBDA && cstmt.stateGet(c, "cexpr:lamnarrow{k}:{s}") == 0 {
                cstmt.stateSet(ref c, "cexpr:lamnarrow{k}:{s}", 1);
                let n = cstmt.stateGet(c, "cexpr:lamnarrowN{k}");
                cstmt.stateSet(ref c, "cexpr:lamnarrow{k}#{n}", s + 1);
                cstmt.stateSet(ref c, "cexpr:lamnarrowN{k}", n + 1);
            }
            k = c.cxParent[k];
        }
    }
    var root = s;
    while c.syNarrowOf[root] >= 0 { root = c.syNarrowOf[root]; }
    let rc = c.syCtx[root];
    if rc < 0 || rc == c.cur { return; }
    var k = c.cur;
    while k >= 0 && k != rc {
        ref c.addCapture(k, root);
        k = c.cxParent[k];
    }
}

fn checkIdent(ref checker.Checker c, int v, int want) : int {
    let name = c.tr.s[v];
    let tp = c.envGet(c.env, name);
    if tp >= 0 { return ref c.ty.mkTypeVal(tp); }
    var s = c.lookupIn(c.curScope(), name);
    // a type of an imported module may be named without its prefix
    if s < 0 { s = c.importedType(c.mod, name); }
    if s == checker.AMBIGUOUS_TYPE {
        ref c.errAmbiguousType(v, c.mod, name);
        return types.K_VOID;
    }
    if s < 0 {
        ref c.errf(v, "undefined: {name}{c.stdHint(name)}");
        return types.K_VOID;
    }
    c.nSym[v] = s;
    let sk = c.syKind[s];
    if sk == checker.S_VAR {
        noteUse(ref c, s);
        countUse(ref c, s, v);
        if c.sySlice[s] >= 0 { cstmt.sliceUsed(ref c, s, v); }
        if reduceInnerOuter(c, s) {
            // the outer reduce var is not visible inside the body
        }
        return c.syType[s];
    }
    if sk == checker.S_CONST {
        let cv = cconst.constOf(ref c, s);
        if cv < 0 { return types.K_VOID; }
        if c.syUntyped[s] {
            if c.cvKind[cv] == checker.CV_FLOAT {
                let uw = unwrapWant(c, want);
                if uw >= 0 && c.ty.isFloat(c.ty.numBase(uw)) { return uw; }
                return types.K_UFLOAT;
            }
            let w = unwrapWant(c, want);
            if w >= 0 && c.ty.isNumeric(w) {
                if c.ty.isInt(w) && !cconst.fitsInt(c, cv, w) {
                    ref c.errf(v, "{name} ({c.cvI[cv]}) does not fit in {c.typeStr(w)}");
                }
                return w;
            }
            return types.K_UINT;
        }
        return c.syType[s];
    }
    if sk == checker.S_FUNC {
        let fd = c.syFn[s];
        cstmt.stateSet(ref c, "cexpr:fnval{fd}", 1);
        var inst = -1;
        if c.typeParamCount(fd) > 0 {
            if want < 0 || c.ty.kind[want] != types.T_FUNC {
                ref c.errf(v, "cannot use generic function {name} as a value without a known function type");
                return types.K_VOID;
            }
            let wf = want;
            let env = ref c.newEnv();
            let pe = placeholderEnv(ref c, c.typeParamNames(fd), -1);
            let ps = ref c.fnSigParams(fd, pe, -1);
            let ret = c.lastRet;
            var i = 0;
            while 2 * i < ps.len() {
                if 2 * i < c.ty.ll[wf] { ref c.unify(ps[2 * i + 1], c.ty.listAt(wf, 2 * i + 1), env); }
                i += 1;
            }
            ref c.unify(ret, c.ty.elem[wf], env);
            inst = ref c.instFn(fd, env, -1, v);
        } else {
            let env = ref c.newEnv();
            inst = ref c.instFn(fd, env, -1, v);
        }
        c.nInst[v] = inst;
        if c.tr.f[fd] & ast.FN_ASYNC != 0 {
            ref c.errf(v, "async function {name} cannot be used as a value");
        }
        return funcTypeOf(ref c, inst);
    }
    if sk == checker.S_TYPE {
        let t = ref c.typeFromSym(s, List<int>(), v);
        return ref c.ty.mkTypeVal(t);
    }
    if sk == checker.S_MODULE { return ref c.ty.mkModule(c.syMod[s]); }
    if sk == checker.S_CMOD { return ref c.ty.mkCMod(c.syCMod[s]); }
    if sk == checker.S_BUILTIN { return ref c.ty.mkIntrMod(c.syBuiltin[s]); }
    types.K_VOID
}

fn reduceInnerOuter(view checker.Checker c, int s) : bool { false }

// placeholderEnv maps type params to fresh placeholders, keeping base bindings.
fn placeholderEnv(ref checker.Checker c, view List<str> tps, int base) : int {
    let env = ref c.copyEnv(base);
    for tp in tps {
        let p = ref c.ty.newTParam(tp);
        ref c.envSet(env, tp, p);
    }
    env
}

// ---------------- members ----------------

fn checkMember(ref checker.Checker c, int m, int want) : int {
    let x = c.tr.a[m];
    let name = c.tr.s[m];
    var xt = check(ref c, x, -1);
    let xk = c.ty.kind[xt];
    if xk == types.T_MODULE { return moduleMember(ref c, m, c.ty.n[xt], want); }
    if xk == types.T_CMOD { return cimport.cMember(ref c, m, c.ty.n[xt], want); }
    if xk == types.T_INTRMOD {
        let iname = c.ty.name[xt];
        if iname == "core" && !ccall.isCoreIntrinsic(name) {
            let cm = ref c.loadStd("{checker.STD_ROOT}.core");
            if cm >= 0 && c.scopeGet(c.mScope[cm], name) >= 0 {
                let mt = ref c.ty.mkModule(cm);
                ref c.setTy(x, mt);
                return moduleMember(ref c, m, cm, want);
            }
        }
        ref c.errf(m, "{iname}.{name} must be called");
        return types.K_VOID;
    }
    if xk == types.T_TYPEVAL { return staticMember(ref c, m, c.ty.elem[xt], want); }
    if memberSafe(c, m) {
        if !c.ty.isNullable(xt) {
            ref c.errf(m, "?. needs a nullable value; {c.typeStr(xt)} is never null");
            return valueMember(ref c, m, xt);
        }
        let t = valueMember(ref c, m, c.ty.elem[xt]);
        if t == types.K_VOID { return types.K_VOID; }
        return ref c.ty.mkNullable(t);
    }
    if c.ty.isNullable(xt) {
        // members of a nullable need ?. unless null-checked
        let t = valueMemberQuiet(ref c, m, c.ty.elem[xt]);
        if t >= 0 {
            ref c.errf(m, "{exprName(c, x)} may be null: use ?.{name} or check it against null first");
            return t;
        }
    }
    if xt == types.K_UINT || xt == types.K_UFLOAT {
        xt = cstmt.defaultType(ref c, x, xt);
    }
    valueMember(ref c, m, xt)
}

// derefHas reports whether t is a smart pointer (a zero-argument deref
// returning a pointer) to a struct with a field or method named name.
fn derefHas(ref checker.Checker c, int t, str name, bool fieldOnly) : bool {
    let d = ccall.findMethodQuiet(ref c, t, "deref");
    if d < 0 || c.fiPTypes[d].len() != 0 { return false; }
    let dr = c.fiRet[d];
    if c.ty.kind[dr] != types.T_PTR { return false; }
    let et = c.ty.elem[dr];
    if c.ty.kind[et] != types.T_STRUCT { return false; }
    ref c.resolveStruct(et);
    let f = c.ty.field(et, name);
    if f >= 0 && !(c.ty.fPriv[f] && fieldMod(c, f, et) != c.mod) { return true; }
    !fieldOnly && ccall.findMethodQuiet(ref c, et, name) >= 0
}

fn exprName(view checker.Checker c, int e) : str {
    let k = c.tr.kind[e];
    if k == ast.N_NAME { return c.tr.s[e]; }
    if k == ast.N_SELF { return "self"; }
    if k == ast.N_FIELD { return "{exprName(c, c.tr.a[e])}.{c.tr.s[e]}"; }
    "value"
}

fn valueMemberQuiet(ref checker.Checker c, int m, int t) : int {
    let saveN = c.dMsg.len();
    let saveE = c.errors;
    let r = valueMember(ref c, m, t);
    if c.errors != saveE {
        ref c.dFile.truncate(saveN);
        ref c.dLine.truncate(saveN);
        ref c.dCol.truncate(saveN);
        ref c.dMsg.truncate(saveN);
        ref c.dWarn.truncate(saveN);
        c.errors = saveE;
        return -1;
    }
    r
}

// valueMember resolves x.name for a value of type t (not a call).
fn valueMember(ref checker.Checker c, int m, int t) : int {
    let name = c.tr.s[m];
    let tk = c.ty.kind[t];
    if tk == types.T_STRUCT {
        ref c.resolveStruct(t);
        let f = c.ty.field(t, name);
        if f >= 0 {
            if !(c.ty.fPriv[f] && fieldMod(c, f, t) != c.mod) {
                c.nKind[m] = checker.MK_FIELD;
                c.nRef[m] = f;
                return c.ty.fType[f];
            }
            let fi = ccall.findMethodQuiet(ref c, t, name);
            // a handle's private field (Shared's p) doesn't hide the
            // field of that name in the object it dereferences to
            if (fi < 0 || c.fiPTypes[fi].len() != 0) && !derefHas(ref c, t, name, false) {
                ref c.errf(m, "field {name} of {c.typeStr(t)} is private");
                c.nKind[m] = checker.MK_FIELD;
                c.nRef[m] = f;
                return c.ty.fType[f];
            }
        }
    } else if tk == types.T_TUPLE {
        let idx = scanInt(name);
        if idx >= 0 && idx < c.ty.ll[t] {
            c.nKind[m] = checker.MK_TUPLEFIELD;
            ref c.nRef2.set(m, idx);
            return c.ty.listAt(t, idx);
        }
    } else if tk == types.T_CNAMED {
        let fs = c.ty.rFields[c.ty.info[t]];
        for f in fs {
            if c.ty.fName[f] == name {
                c.nKind[m] = checker.MK_CFIELD;
                c.nRef[m] = f;
                return c.ty.fType[f];
            }
        }
    } else if tk == types.T_ARRAY {
        if name == "len" {
            c.nKind[m] = checker.MK_BUILTIN;
            ref c.nStr.set(m, "len");
            return types.K_I64;
        }
    } else if tk == types.T_PTR {
        // field access through a raw pointer requires unsafe
        if c.unsafeN == 0 {
            ref c.errf(m, "field access through a raw pointer requires unsafe");
        }
        let pe = c.ty.elem[t];
        if c.ty.kind[pe] == types.T_STRUCT {
            ref c.resolveStruct(pe);
            let f = c.ty.field(pe, name);
            if f >= 0 {
                c.nKind[m] = checker.MK_FIELD;
                c.nRef[m] = f;
                ref c.nStr.set(m, "ptr");
                return c.ty.fType[f];
            }
        }
        if c.ty.kind[pe] == types.T_CNAMED {
            let fs = c.ty.rFields[c.ty.info[pe]];
            for f in fs {
                if c.ty.fName[f] == name {
                    c.nKind[m] = checker.MK_CFIELD;
                    c.nRef[m] = f;
                    ref c.nStr.set(m, "ptr");
                    return c.ty.fType[f];
                }
            }
        }
    }
    // zero-argument method used as a property: x.len, v.normalized, 90.deg
    // (a field of the object a handle points to wins over the handle's
    // own methods: a.refCount reads At's refCount through Shared<At>)
    let fi = if tk == types.T_STRUCT && derefHas(ref c, t, name, true) { -1 } else { ccall.findMethodQuiet(ref c, t, name) };
    if fi >= 0 && c.fiPTypes[fi].len() == 0 && c.typeParamCount(c.fiDecl[fi]) == 0 {
        let fd = c.fiDecl[fi];
        ccall.checkPrivMethod(ref c, fd, t, m);
        if c.tr.c[fd] == ast.M_REF {
            ref c.errf(m, "{name} mutates its receiver; call it as `ref x.{name}()`");
        }
        if c.tr.f[fd] & ast.FN_ASYNC != 0 {
            ref c.errf(m, "{name} is async; call it with await");
        }
        c.nKind[m] = checker.MK_PROP;
        c.nInst[m] = fi;
        if tk == types.T_STRUCT {
            let x = c.tr.a[m];
            if c.fiSelf[fi] != t && c.nInst2.get(m) < 0 && c.nT[x] == t {
                ref c.setConv(x, c.fiSelf[fi]); // inherited: the receiver as its base
            }
            let sl = ccall.virtualSlot(ref c, t, fd);
            if sl >= 0 {
                ref c.nRef3.set(m, sl);
                ref c.nRef2.set(m, t);
            }
        }
        return c.fiRet[fi];
    }
    // smart pointer deref
    let d = ccall.findMethodQuiet(ref c, t, "deref");
    if d >= 0 {
        let dr = c.fiRet[d];
        if c.ty.kind[dr] == types.T_PTR && c.fiPTypes[d].len() == 0 {
            ref c.nInst2.set(m, d);
            return valueMember(ref c, m, c.ty.elem[dr]);
        }
    }
    if ccall.hasMethodNamed(ref c, t, name) {
        ref c.errf(m, "{c.typeStr(t)}.{name} is a method; call it with ()");
        return types.K_VOID;
    }
    ref c.errf(m, "{c.typeStr(t)} has no field or property {name}");
    types.K_VOID
}

fn moduleMember(ref checker.Checker c, int m, int mod, int want) : int {
    let name = c.tr.s[m];
    let s = c.scopeGet(c.mScope[mod], name);
    if s < 0 || (c.syPriv[s] && mod != c.mod) || c.syKind[s] == checker.S_CMOD {
        ref c.errf(m, "module {c.mName[mod]} has no public member {name}");
        return types.K_VOID;
    }
    c.nKind[m] = checker.MK_MODULE;
    c.nSym[m] = s;
    let sk = c.syKind[s];
    if sk == checker.S_CONST {
        let cv = cconst.constOf(ref c, s);
        if cv < 0 { return types.K_VOID; }
        if c.syUntyped[s] {
            if c.cvKind[cv] == checker.CV_FLOAT {
                let uw = unwrapWant(c, want);
                if uw >= 0 && c.ty.isFloat(c.ty.numBase(uw)) { return uw; }
                return types.K_UFLOAT;
            }
            let w = unwrapWant(c, want);
            if w >= 0 && c.ty.isNumeric(w) {
                if c.ty.isInt(w) && !cconst.fitsInt(c, cv, w) {
                    ref c.errf(m, "{c.mName[mod]}.{name} ({c.cvI[cv]}) does not fit in {c.typeStr(w)}");
                }
                return w;
            }
            return types.K_UINT;
        }
        return c.syType[s];
    }
    if sk == checker.S_FUNC {
        let fd = c.syFn[s];
        cstmt.stateSet(ref c, "cexpr:fnval{fd}", 1);
        if c.typeParamCount(fd) > 0 {
            ref c.errf(m, "generic function {c.mName[mod]}.{name} must be called");
            return types.K_VOID;
        }
        let env = ref c.newEnv();
        let fi = ref c.instFn(fd, env, -1, m);
        c.nInst[m] = fi;
        return funcTypeOf(ref c, fi);
    }
    if sk == checker.S_TYPE {
        let t = ref c.typeFromSym(s, List<int>(), m);
        return ref c.ty.mkTypeVal(t);
    }
    if sk == checker.S_MODULE { return ref c.ty.mkModule(c.syMod[s]); }
    types.K_VOID
}

fn staticMember(ref checker.Checker c, int m, int t, int want) : int {
    let name = c.tr.s[m];
    // enum variant
    if c.ty.kind[t] == types.T_ENUM {
        ref c.resolveEnum(t);
        let vr = c.ty.variant(t, name);
        if vr >= 0 {
            c.nKind[m] = checker.MK_VARIANT;
            c.nRef[m] = vr;
            if c.ty.vFields[vr].len() > 0 {
                let dn = c.tr.s[c.ty.eDecl[c.ty.info[t]]];
                ref c.errf(m, "variant {c.ty.vName[vr]} carries data; write {dn}.{c.ty.vName[vr]}(...)");
            }
            return t;
        }
    }
    // builtin type constants: u8.max, i32.min, Hp.min
    let bt = builtinStaticProp(ref c, t, name);
    if c.outOk {
        c.nKind[m] = checker.MK_STATIC;
        ref c.nStr.set(m, name);
        return bt;
    }
    // static zero-arg function used as constant-like property is not allowed
    if ccall.hasMethodNamed(ref c, t, name) {
        ref c.errf(m, "{c.typeStr(t)}.{name} is a function; call it with ()");
        return types.K_VOID;
    }
    ref c.errf(m, "{c.typeStr(t)} has no member {name}");
    types.K_VOID
}

// builtinStaticProp is the type of t.name for a builtin static property
// (c.outOk reports whether there is one).
fn builtinStaticProp(ref checker.Checker c, int t, str name) : int {
    if name == "min" || name == "max" {
        if c.ty.isInt(t) || c.ty.isFloat(t) {
            c.outOk = true;
            return t;
        }
    } else if name == "inf" || name == "nan" || name == "epsilon" {
        if c.ty.isFloat(t) && c.ty.kindOf(t) >= 0 {
            c.outOk = true;
            return t;
        }
    } else if name == "bits" {
        if c.ty.isInt(t) {
            c.outOk = true;
            return types.K_I64;
        }
    }
    c.outOk = false;
    -1
}

// builtinTypeConst is the constant value of a builtin static property
// member (c.outOk reports whether it has one).
fn builtinTypeConst(ref checker.Checker c, int m) : int {
    let xt = c.nT[c.tr.a[m]];
    if xt < 0 || c.ty.kind[xt] != types.T_TYPEVAL {
        c.outOk = false;
        return -1;
    }
    let t = c.ty.elem[xt];
    let b = c.nStr.get(m);
    if b == "min" || b == "max" {
        if c.ty.kind[t] == types.T_RANGED {
            let ri = c.ty.info[t];
            if c.ty.rIsF[ri] {
                if b == "min" {
                    let cv = ref c.constFloat(c.ty.rFLo[ri]);
                    c.outOk = true;
                    return cv;
                }
                let cv = ref c.constFloat(c.ty.rFHi[ri]);
                c.outOk = true;
                return cv;
            }
            if b == "min" {
                let cv = ref c.constInt(c.ty.rLo[ri], false);
                c.outOk = true;
                return cv;
            }
            let cv = ref c.constInt(c.ty.rHi[ri], false);
            c.outOk = true;
            return cv;
        }
        if c.ty.isInt(t) {
            let k = c.ty.kindOf(c.ty.numBase(t));
            if b == "min" {
                let cv = ref c.constInt(types.intLo(k), false);
                c.outOk = true;
                return cv;
            }
            let cv = ref c.constInt(types.intHi(k), k == types.K_U64);
            c.outOk = true;
            return cv;
        }
        if c.ty.isFloat(t) {
            // the largest finite value, and min its negative (as Rust's
            // and C#'s MIN): lowering had no value for these and crashed
            let f64 hi = if c.ty.kindOf(c.ty.numBase(t)) == types.K_F32 { 3.4028234663852886e38 } else { 1.7976931348623157e308 };
            let cv = ref c.constFloat(if b == "min" { -hi } else { hi });
            c.outOk = true;
            return cv;
        }
    } else if b == "bits" {
        let cv = ref c.constInt(types.intBits(c.ty.kindOf(c.ty.numBase(t))), false);
        c.outOk = true;
        return cv;
    }
    c.outOk = false;
    -1
}

// ---------------- index ----------------

fn checkIndex(ref checker.Checker c, int ix) : int {
    let x = c.tr.a[ix];
    let idx = indexArgs(c, ix);
    if idx.len() == 1 && c.tr.kind[idx[0]] == ast.N_RANGE {
        return checkRangeIndex(ref c, ix, idx[0]);
    }
    let xt = check(ref c, x, -1);
    let xk = c.ty.kind[xt];
    if xk == types.T_PTR {
        if c.unsafeN == 0 {
            ref c.errf(ix, "indexing a raw pointer requires unsafe");
        }
        if idx.len() != 1 {
            ref c.errf(ix, "pointer index takes one integer");
        }
        for i in idx { checkIntArg(ref c, i); }
        ref c.nStr.set(ix, "ptr");
        return c.ty.elem[xt];
    }
    if xk == types.T_ARRAY {
        if idx.len() != 1 {
            ref c.errf(ix, "array index takes one integer");
        }
        for i in idx { checkIntArg(ref c, i); }
        ref c.nStr.set(ix, "array");
        return c.ty.elem[xt];
    }
    if c.ty.isNullable(xt) {
        ref c.errf(ix, "{c.typeStr(xt)} may be null");
        return types.K_VOID;
    }
    let slot = pickSlot(ref c, xt, ix);
    let pre = c.outOk;
    if slot < 0 {
        // through deref (Rc<List<T>>)
        let d = ccall.findMethodQuiet(ref c, xt, "deref");
        if d >= 0 {
            ref c.errf(ix, "index through a smart pointer: write ({exprName(c, x)}.deref())[...] or use a method");
        }
        ref c.errf(ix, "{c.typeStr(xt)} cannot be indexed (it has no slot method)");
        return types.K_VOID;
    }
    let ret = c.fiRet[slot];
    if c.ty.kind[ret] != types.T_PTR {
        ref c.errf(ix, "slot must return a pointer");
        return types.K_VOID;
    }
    let pts = c.fiPTypes[slot];
    let np = pts.len() / 2;
    if idx.len() != np {
        ref c.errf(ix, "{c.typeStr(xt)} takes {np} index value(s)");
    }
    var i = 0;
    while i < idx.len() {
        if i < np {
            let pt = pts[2 * i + 1];
            if !(pre && i == 0) {
                check(ref c, idx[i], pt);
            }
            coerce(ref c, idx[i], pt, false);
        }
        i += 1;
    }
    c.nInst[ix] = slot;
    c.ty.elem[ret]
}

// checkRangeIndex checks x[a..b] (a List, Slice, MutSlice or str): it
// rewrites the node into the call x.sub(a, b), x.sub(a, b + 1) for a..=b,
// so the slice is the one sub gives and tracked as sub's is (#260).
fn checkRangeIndex(ref checker.Checker c, int ix, int r) : int {
    let x = c.tr.a[ix];
    let pos = c.tr.pos[ix];
    var hi = c.tr.b[r];
    if c.tr.c[r] == 1 {
        let one = ref c.tr.node(ast.N_INT, c.tr.pos[hi]);
        c.tr.a[one] = 1;
        ref c.tr.s2.set(one, "1");
        let sum = ref c.tr.node(ast.N_BINARY, c.tr.pos[hi]);
        c.tr.a[sum] = lexer.P_PLUS;
        c.tr.b[sum] = hi;
        c.tr.c[sum] = one;
        hi = sum;
    }
    let callee = ref c.tr.node(ast.N_FIELD, pos);
    c.tr.a[callee] = x;
    c.tr.s[callee] = "sub";
    var args = List<int>();
    ref args.push(c.tr.a[r]);
    ref args.push(hi);
    c.tr.kind[ix] = ast.N_CALL;
    c.tr.a[ix] = callee;
    c.tr.b[ix] = -1;
    c.tr.f[ix] = 0;
    ref c.tr.setList(ix, args);
    ref c.tr.lcount2.set(ix, 0);
    ref c.grow();
    ccall.checkCall(ref c, ix, -1)
}

// pickSlot finds the slot method that x[i] calls. A type may declare
// several, such as v[0] and v["key"] on a JSON value: then the type of the
// first index picks one, and pre (c.outOk) reports that it is already checked.
fn pickSlot(ref checker.Checker c, int xt, int ix) : int {
    let all = ccall.candsFlat(ccall.methodCandidates(ref c, xt, "slot"));
    var cands = List<int>();
    var j = 0;
    while j < all.len() {
        let fd = all[j];
        if c.typeParamCount(fd) == 0 && c.hasSelf(fd) {
            ref cands.push(all[j]);
            ref cands.push(all[j + 1]);
            ref cands.push(all[j + 2]);
        }
        j += 3;
    }
    if cands.len() == 0 {
        c.outOk = false;
        return -1;
    }
    let idx = indexArgs(c, ix);
    if cands.len() == 3 || idx.len() == 0 {
        let fd = cands[0];
        let fi = ref c.instFn(fd, cands[1], candSelf(cands[2], xt), fd);
        c.outOk = false;
        return fi;
    }
    let t = check(ref c, idx[0], -1);
    var first = -1;
    j = 0;
    while j < cands.len() {
        let fd = cands[j];
        let fi = ref c.instFn(fd, cands[j + 1], candSelf(cands[j + 2], xt), fd);
        j += 3;
        if first < 0 { first = fi; }
        if c.fiPTypes[fi].len() / 2 != idx.len() { continue; }
        let pt = c.fiPTypes[fi][1];
        if t == pt || (t == types.K_UINT || c.ty.isInt(t)) && c.ty.isInt(pt) {
            c.outOk = true;
            return fi;
        }
    }
    c.outOk = true;
    first
}

fn checkIntArg(ref checker.Checker c, int e) {
    var t = check(ref c, e, types.K_I64);
    if t == types.K_UINT {
        // an untyped constant expression (N - 1 for a const N) is an int
        setLitType(ref c, e, types.K_I64);
        t = types.K_I64;
    }
    if !c.ty.isInt(t) {
        ref c.errf(e, "index must be an integer, got {c.typeStr(t)}");
        return;
    }
    if t != types.K_I64 {
        ref c.setConv(e, -1);
    }
}

// ---------------- operators ----------------

// opMethods and opRMethods (Go's maps): the operator method for op, or "".
fn opMethods(int op) : str {
    if op == lexer.P_PLUS { return "opAdd"; }
    if op == lexer.P_MINUS { return "opSub"; }
    if op == lexer.P_STAR { return "opMul"; }
    if op == lexer.P_SLASH { return "opDiv"; }
    if op == lexer.P_PERCENT { return "opMod"; }
    ""
}

fn opRMethods(int op) : str {
    if op == lexer.P_PLUS { return "opRAdd"; }
    if op == lexer.P_MINUS { return "opRSub"; }
    if op == lexer.P_STAR { return "opRMul"; }
    if op == lexer.P_SLASH { return "opRDiv"; }
    ""
}

fn checkUnary(ref checker.Checker c, int u, int want) : int {
    let op = c.tr.a[u];
    let x = c.tr.b[u];
    if op == lexer.P_MINUS {
        let lit = c.tr.kind[x] == ast.N_INT || c.tr.kind[x] == ast.N_FLOAT;
        if lit { c.negLit = x; }
        let t = check(ref c, x, want);
        c.negLit = -1;
        if t == types.K_UINT || t == types.K_UFLOAT { return t; }
        // a negative literal enters a ranged type as a positive one does
        // (checked above as the negative value): let Temp cold = -5
        if lit && c.ty.kind[t] == types.T_RANGED { return t; }
        if c.ty.isNumeric(t) {
            if !c.ty.isSigned(t) && !c.ty.isFloat(t) {
                ref c.errf(u, "cannot negate unsigned {c.typeStr(t)}");
            } else if c.tr.kind[x] != ast.N_INT && isContextual(c, x) && c.ty.isInt(t) {
                // -(-128) given i8 folds to 128, which does not fit (#193)
                let k = c.ty.kindOf(c.ty.numBase(t));
                let xv = cconst.constEval(ref c, x);
                if k >= types.K_I8 && k <= types.K_U64 && types.intBits(k) < 64 && xv >= 0 && c.cvKind[xv] == checker.CV_INT {
                    let v = ref c.constInt(-c.cvI[xv], false);
                    if !cconst.fitsInt(c, v, t) { ref c.errf(u, "{c.cvI[v]} does not fit in {rangeDesc(c, t)}"); }
                }
            }
            return c.ty.underRanged(t);
        }
        let fi = ccall.findMethodQuiet(ref c, t, "opNeg");
        if fi >= 0 {
            c.nInst[u] = fi;
            return c.fiRet[fi];
        }
        ref c.errf(u, "cannot negate {c.typeStr(t)}");
        return t;
    }
    if op == lexer.P_BANG {
        check(ref c, x, types.K_BOOL);
        coerce(ref c, x, types.K_BOOL, false);
        return types.K_BOOL;
    }
    if op == lexer.P_TILDE {
        let t = check(ref c, x, want);
        if t == types.K_UINT { return t; }
        if !c.ty.isInt(t) {
            ref c.errf(u, "~ needs an integer, got {c.typeStr(t)}");
        }
        return c.ty.underRanged(t);
    }
    if op == lexer.P_STAR {
        let t = check(ref c, x, -1);
        if c.ty.kind[t] != types.T_PTR {
            ref c.errf(u, "cannot dereference {c.typeStr(t)}");
            return types.K_VOID;
        }
        if c.unsafeN == 0 {
            ref c.errf(u, "dereferencing a raw pointer requires unsafe");
        }
        return c.ty.elem[t];
    }
    if op == lexer.P_AMP {
        var w = -1;
        if want >= 0 && c.ty.kind[want] == types.T_PTR { w = c.ty.elem[want]; }
        let t = check(ref c, x, w);
        if c.unsafeN == 0 {
            ref c.errf(u, "taking an address requires unsafe");
        }
        if !cstmt.isPlaceExpr(c, x) {
            ref c.errf(u, "cannot take the address of this expression");
        }
        return ref c.ty.mkPtr(t);
    }
    types.K_VOID
}

fn checkBinary(ref checker.Checker c, int b, int want) : int {
    let op = c.tr.a[b];
    let l = c.tr.b[b];
    let r = c.tr.c[b];
    if op == lexer.P_ANDAND || op == lexer.P_OROR {
        check(ref c, l, types.K_BOOL);
        coerce(ref c, l, types.K_BOOL, false);
        let saveScope = c.scope;
        cstmt.pushScope(ref c);
        let ns = cstmt.nullChecks(ref c, l, op == lexer.P_ANDAND);
        for s in ns { cstmt.narrow(ref c, s); }
        var region = List<int>();
        ref region.push(r);
        cnarrow.narrowPaths(ref c, l, op == lexer.P_ANDAND, region);
        check(ref c, r, types.K_BOOL);
        coerce(ref c, r, types.K_BOOL, false);
        c.scope = saveScope;
        return types.K_BOOL;
    }
    if op == lexer.P_QQ {
        let lt = check(ref c, l, -1);
        if !c.ty.isNullable(lt) {
            ref c.errf(b, "?? needs a nullable value on the left, got {c.typeStr(lt)}");
            check(ref c, r, lt);
            return lt;
        }
        let ne = c.ty.elem[lt];
        var w = ne;
        if want >= 0 {
            if c.ty.kind[want] == types.T_NULLABLE && c.ty.elem[want] == ne { w = want; }
        }
        let rt = check(ref c, r, w);
        if c.ty.kind[rt] == types.T_NULLABLE && rt == lt { return lt; }
        coerce(ref c, r, ne, false);
        return ne;
    }
    // order: check non-literal side first so literals adapt
    var lt = -1;
    var rt = -1;
    if isContextual(c, l) && !isContextual(c, r) {
        rt = check(ref c, r, -1);
        lt = check(ref c, l, operandWant(ref c, rt, op, true));
    } else {
        var lw = -1;
        if isContextual(c, l) && isContextual(c, r) && want >= 0 && !isCmp(op) {
            let uw = unwrapWant(c, want);
            if uw >= 0 && c.ty.isNumeric(uw) { lw = uw; }
        }
        lt = check(ref c, l, lw);
        rt = check(ref c, r, operandWant(ref c, lt, op, false));
        if lw >= 0 && c.ty.isInt(lw) {
            let res = binaryResult(ref c, op, l, r, lt, rt, b, b);
            if isLitArith(c, l) && isLitArith(c, r) { checkLitArithFits(ref c, b, op, l, r, lw); }
            return res;
        }
    }
    binaryResult(ref c, op, l, r, lt, rt, b, b)
}

// checkLitArithFits reports untyped literal arithmetic whose folded value
// does not fit in the narrow integer type it is given: let i8 x = 100 + 100
// is an error, as let i8 x = 200 is, not a silent wrap to -56 (#193).
// Operands are checked on their own first, so only this node's step is
// folded here; 64-bit types keep the wrapping arithmetic of constBinary.
fn checkLitArithFits(ref checker.Checker c, int b, int op, int l, int r, int t) {
    if isCmp(op) || op == lexer.P_SHL || op == parser.OP_SHR { return; }
    let k = c.ty.kindOf(c.ty.numBase(t));
    if k < types.K_I8 || k > types.K_U64 || types.intBits(k) >= 64 { return; }
    let lv = cconst.constEval(ref c, l);
    let rv = cconst.constEval(ref c, r);
    if lv < 0 || rv < 0 || c.cvKind[lv] != checker.CV_INT || c.cvKind[rv] != checker.CV_INT { return; }
    let v = cconst.constBinary(ref c, checker.opStr(op), lv, rv, false, false);
    if v < 0 || c.cvKind[v] != checker.CV_INT { return; }
    if !cconst.fitsInt(c, v, t) {
        ref c.errf(b, "{c.cvI[v]} does not fit in {rangeDesc(c, t)}");
    }
}

// isLitArith reports whether e is arithmetic on untyped literals alone
// (numbers, untyped constants, and ternaries choosing between them): the
// expressions whose folded value must fit the type they are given. Typed
// operands wrap, as (F ? LO : HI) - (F ? HI : LO) of u8 constants does.
fn isLitArith(view checker.Checker c, int e) : bool {
    let k = c.tr.kind[e];
    if k == ast.N_INT || k == ast.N_FLOAT { return true; }
    if k == ast.N_PAREN { return isLitArith(c, c.tr.a[e]); }
    if k == ast.N_UNARY { return isLitArith(c, c.tr.b[e]); }
    if k == ast.N_BINARY || k == ast.N_TERNARY { return isLitArith(c, c.tr.b[e]) && isLitArith(c, c.tr.c[e]); }
    if k == ast.N_NAME {
        let s = if e < c.nSym.len() { c.nSym[e] } else { -1 };
        return s >= 0 && c.syUntyped[s];
    }
    false
}

fn isCmp(int op) : bool {
    op == lexer.P_EQ || op == lexer.P_NE || op == lexer.P_LT || op == lexer.P_LE || op == lexer.P_GT || op == lexer.P_GE
}

fn operandWant(ref checker.Checker c, int other, int op, bool otherIsRight) : int {
    if other == types.K_UINT || other == types.K_UFLOAT { return -1; }
    if c.ty.kind[other] == types.T_STRUCT {
        return -1; // operator methods decide
    }
    if op == lexer.P_SHL || op == parser.OP_SHR {
        if otherIsRight { return -1; }
        return -1;
    }
    c.ty.underRanged(other)
}

// binaryResult computes the result of l op r (op a binary operator token).
// b is the N_BINARY node, or -1 for a compound assignment, whose operator
// method is recorded on p (the N_ASSIGN node) in nInst.
fn binaryResult(ref checker.Checker c, int op, int le, int re, int lt0, int rt0, int p, int b) : int {
    var lt = lt0;
    var rt = rt0;
    // null comparisons (a null literal typed by the other side counts:
    // it is what makes `f == null` work for a nullable function value)
    if op == lexer.P_EQ || op == lexer.P_NE {
        if le >= 0 && c.tr.kind[le] == ast.N_NULL && c.ty.kind[rt] == types.T_NULLABLE { lt = types.K_NULL; }
        if re >= 0 && c.tr.kind[re] == ast.N_NULL && c.ty.kind[lt] == types.T_NULLABLE { rt = types.K_NULL; }
        if lt == types.K_NULL || rt == types.K_NULL {
            var other = lt;
            var oe = le;
            if lt == types.K_NULL {
                other = rt;
                oe = re;
            }
            let ok = c.ty.kind[other];
            if ok == types.T_NULLABLE || ok == types.T_PTR {
                if lt == types.K_NULL {
                    ref c.setTy(le, other);
                } else {
                    ref c.setTy(re, other);
                }
                if b >= 0 { c.nKind[b] = BS_NULL; }
                return types.K_BOOL;
            }
            ref c.errf(p, "{exprName(c, oe)} is never null");
            return types.K_BOOL;
        }
    }
    // untyped literal on both sides
    if (lt == types.K_UINT || lt == types.K_UFLOAT) && (rt == types.K_UINT || rt == types.K_UFLOAT) {
        if isCmp(op) {
            let ld = cstmt.defaultType(ref c, -1, lt);
            setLitType(ref c, le, ld);
            let rd = cstmt.defaultType(ref c, -1, rt);
            setLitType(ref c, re, rd);
            if lt != rt {
                ref c.errf(p, "cannot compare integer and float literals");
            }
            return types.K_BOOL;
        }
        if lt == types.K_UFLOAT || rt == types.K_UFLOAT {
            if lt == types.K_UINT || rt == types.K_UINT {
                ref c.errf(p, "cannot mix integer and float literals (write 2.0)");
            }
            return types.K_UFLOAT;
        }
        return types.K_UINT;
    }
    // literal op struct (2.0 * v, 1.0 / v): decided by the struct's
    // opRMul/opRDiv/opRAdd/opRSub, which adapts the literal to its scalar
    let litOpStruct = (lt == types.K_UINT || lt == types.K_UFLOAT) && c.ty.kind[rt] == types.T_STRUCT && opRMethods(op) != "";
    if (lt == types.K_UINT || lt == types.K_UFLOAT) && !litOpStruct {
        coerce(ref c, le, c.ty.underRanged(rt), false);
        lt = c.nT[le];
    }
    if rt == types.K_UINT || rt == types.K_UFLOAT {
        if op == lexer.P_SHL || op == parser.OP_SHR {
            setLitType(ref c, re, types.K_I64);
            rt = types.K_I64;
        } else if c.ty.kind[lt] == types.T_STRUCT {
            // struct op literal: decided by operator method
        } else {
            coerce(ref c, re, c.ty.underRanged(lt), false);
            rt = c.nT[re];
        }
    }
    let l0 = lt;
    let r0 = rt;
    lt = c.ty.underRanged(lt);
    rt = c.ty.underRanged(rt);
    if lt == types.K_NEVER || rt == types.K_NEVER { return types.K_NEVER; }
    let os = checker.opStr(op);
    if op == lexer.P_EQ || op == lexer.P_NE {
        if lt != rt {
            ref c.errf(p, "cannot compare {c.typeStr(l0)} with {c.typeStr(r0)}");
            return types.K_BOOL;
        }
        if !hasEq(ref c, lt) {
            ref c.errf(p, "{c.typeStr(lt)} values cannot be compared with ==");
        }
        if b >= 0 && needsEqGlue(c, lt) { c.nKind[b] = BS_EQ; }
        return types.K_BOOL;
    }
    if op == lexer.P_LT || op == lexer.P_LE || op == lexer.P_GT || op == lexer.P_GE {
        if lt != rt {
            ref c.errf(p, "cannot compare {c.typeStr(l0)} with {c.typeStr(r0)}");
            return types.K_BOOL;
        }
        if c.ty.isNumeric(lt) || c.ty.kindOf(lt) == types.K_CHAR { return types.K_BOOL; }
        if lt == types.K_STR {
            if b >= 0 { c.nKind[b] = BS_STRCMP; }
            return types.K_BOOL;
        }
        let fi = ccall.findMethodQuiet(ref c, lt, "opCmp");
        if fi >= 0 && c.fiPTypes[fi].len() == 2 {
            if b >= 0 {
                c.nKind[b] = BS_CMP;
                c.nInst[b] = fi;
            }
            return types.K_BOOL;
        }
        ref c.errf(p, "{c.typeStr(lt)} values are not ordered (define opCmp)");
        return types.K_BOOL;
    }
    if op == lexer.P_AMP || op == lexer.P_PIPE || op == lexer.P_CARET {
        if lt == types.K_BOOL && rt == types.K_BOOL { return types.K_BOOL; }
        if !c.ty.isInt(lt) || lt != rt {
            ref c.errf(p, "{os} needs two integers of the same type, got {c.typeStr(l0)} and {c.typeStr(r0)}");
        }
        return lt;
    }
    if op == lexer.P_SHL || op == parser.OP_SHR {
        if !c.ty.isInt(lt) || !c.ty.isInt(rt) {
            ref c.errf(p, "{os} needs integers, got {c.typeStr(l0)} and {c.typeStr(r0)}");
        }
        return lt;
    }
    if op == lexer.P_PLUS || op == lexer.P_MINUS || op == lexer.P_STAR || op == lexer.P_SLASH || op == lexer.P_PERCENT {
        if c.ty.isNumeric(lt) && lt == rt {
            if op == lexer.P_PERCENT && c.ty.isFloat(lt) {
                if b >= 0 { c.nKind[b] = BS_FMOD; }
            }
            return lt;
        }
        // operator methods: l.opAdd(r), or r.opRMul(l) for scalar * vector
        let name = opMethods(op);
        if name != "" && !litOpStruct {
            let fi = findOpMethod(ref c, lt, name, rt, re);
            if fi >= 0 {
                if b >= 0 {
                    c.nKind[b] = BS_OP;
                    c.nInst[b] = fi;
                } else {
                    c.nInst[p] = fi;
                }
                return c.fiRet[fi];
            }
        }
        let rname = opRMethods(op);
        if rname != "" {
            let fi = findOpMethod(ref c, rt, rname, lt, le);
            if fi >= 0 {
                if b >= 0 {
                    c.nKind[b] = BS_OP;
                    c.nInst[b] = fi;
                    ref c.setFlag(b, checker.NF_SWAP);
                }
                return c.fiRet[fi];
            }
        }
        if c.ty.isNumeric(lt) && c.ty.isNumeric(rt) {
            ref c.errf(p, "mismatched types {c.typeStr(l0)} {os} {c.typeStr(r0)} (no implicit conversions; convert one side explicitly)");
            return lt;
        }
        if lt == types.K_STR && rt == types.K_STR && op == lexer.P_PLUS {
            ref c.errf(p, "strings are not concatenated with +; use interpolation \"\{a}\{b}\"");
            return types.K_STR;
        }
        ref c.errf(p, "operator {os} is not defined for {c.typeStr(l0)} and {c.typeStr(r0)}");
        return lt;
    }
    ref c.errf(p, "unknown operator {os}");
    types.K_VOID
}

// findOpMethod finds an operator method on t taking an argument of type at.
fn findOpMethod(ref checker.Checker c, int t, str name, int at, int ae) : int {
    let cands = ccall.candsFlat(ccall.methodCandidates(ref c, t, name));
    if cands.len() == 0 { return -1; }
    // exact match first
    var j = 0;
    while j < cands.len() {
        let fd = cands[j];
        let env = cands[j + 1];
        j += 3;
        if c.typeParamCount(fd) > 0 || c.tr.count(fd) != 1 { continue; }
        let fi = ref c.instFn(fd, env, t, ae);
        let pt = c.fiPTypes[fi][1];
        if pt == at { return fi; }
    }
    // literal argument adapting to the parameter
    if at == types.K_UINT || at == types.K_UFLOAT {
        j = 0;
        while j < cands.len() {
            let fd = cands[j];
            let env = cands[j + 1];
            j += 3;
            if c.typeParamCount(fd) > 0 || c.tr.count(fd) != 1 { continue; }
            let fi = ref c.instFn(fd, env, t, ae);
            let pt = c.fiPTypes[fi][1];
            if c.ty.isNumeric(pt) && !(at == types.K_UFLOAT && c.ty.isInt(pt)) {
                coerce(ref c, ae, pt, false);
                return fi;
            }
        }
    }
    -1
}

fn needsEqGlue(view checker.Checker c, int t) : bool {
    let k = c.ty.kind[t];
    if k == types.T_PRIM { return t == types.K_STR; }
    if k == types.T_DISTINCT || k == types.T_RANGED || k == types.T_PTR || k == types.T_CFN { return false; }
    true
}

fn isListT(view checker.Checker c, int t) : bool {
    c.ty.kind[t] == types.T_STRUCT && c.listDecl >= 0 && c.ty.sDecl[c.ty.info[t]] == c.listDecl && c.ty.ll[t] == 1
}

fn isMapT(view checker.Checker c, int t) : bool {
    c.ty.kind[t] == types.T_STRUCT && c.mapDecl >= 0 && c.ty.sDecl[c.ty.info[t]] == c.mapDecl && c.ty.ll[t] == 2
}

fn hasEq(ref checker.Checker c, int t) : bool {
    var seen = List<int>();
    hasEqIn(ref c, t, ref seen)
}

// hasEqIn is hasEq for t inside the structs and enums in seen: a type that
// holds itself (enum E { A, L(List<E> xs) }) has == when the rest of it does
fn hasEqIn(ref checker.Checker c, int t, ref List<int> seen) : bool {
    let k = c.ty.kind[t];
    if k == types.T_PRIM { return t != types.K_VOID; }
    if k == types.T_STRUCT {
        // a List compares its elements
        if isListT(c, t) { return hasEqIn(ref c, c.ty.listAt(t, 0), ref seen); }
        // a Map compares its entries (keys already need ==)
        if isMapT(c, t) { return hasEqIn(ref c, c.ty.listAt(t, 1), ref seen); }
        if seen.contains(t) { return true; }
        ref seen.push(t);
        ref c.resolveStruct(t);
        let fs = c.ty.sFields[c.ty.info[t]];
        for f in fs {
            if !hasEqIn(ref c, c.ty.fType[f], ref seen) { return false; }
        }
        return true;
    }
    if k == types.T_ENUM {
        if seen.contains(t) { return true; }
        ref seen.push(t);
        ref c.resolveEnum(t);
        let vs = c.ty.enumVariants(t);
        for v in vs {
            let fs = c.ty.vFields[v];
            for f in fs {
                if !hasEqIn(ref c, c.ty.fType[f], ref seen) { return false; }
            }
        }
        return true;
    }
    if k == types.T_NULLABLE { return hasEqIn(ref c, c.ty.elem[t], ref seen); }
    if k == types.T_TUPLE {
        let es = c.ty.listOf(t);
        for e in es {
            if !hasEqIn(ref c, e, ref seen) { return false; }
        }
        return true;
    }
    if k == types.T_ARRAY { return hasEqIn(ref c, c.ty.elem[t], ref seen); }
    if k == types.T_RANGED || k == types.T_DISTINCT || k == types.T_PTR || k == types.T_CFN { return true; }
    if k == types.T_FUNC { return false; }
    if k == types.T_CNAMED { return c.ty.rCKind[c.ty.info[t]] == "enum" || c.ty.elem[t] >= 0; }
    false
}

// ---------------- try, await, spawn ----------------

fn checkTry(ref checker.Checker c, int v) : int {
    let t = check(ref c, c.tr.a[v], -1);
    if cstmt.inDefer(c) > 0 {
        ref c.errf(v, "? is not allowed inside defer");
    }
    if c.cur < 0 || c.cxKind[c.cur] == checker.CX_PAR {
        ref c.errf(v, "? cannot be used here");
        return types.K_VOID;
    }
    let ret = c.cxRet[c.cur];
    if c.ty.isNullable(t) {
        ref c.setFlag(v, checker.NF_NULLABLE);
        if ret >= 0 && !c.ty.isNullable(ret) {
            ref c.errf(v, "? on a nullable value needs the function to return a nullable type, not {c.typeStr(ret)}");
        }
        return c.ty.elem[t];
    }
    if !c.ty.isResult(t) {
        ref c.errf(v, "? needs a result (T ! E) or nullable value, got {c.typeStr(t)}");
        return t;
    }
    if ret < 0 {
        ref c.errf(v, "? inside a lambda needs an explicit result return type");
        return c.ty.resultOk(t);
    }
    if !c.ty.isResult(ret) {
        let rs = c.typeStr(ret);
        ref c.errf(v, "? passes the error up, but this function returns {rs}; change it to {rs} ! {c.typeStr(c.ty.resultErr(t))}, or handle the error with .or(...)/.expect(...)/match");
        return c.ty.resultOk(t);
    }
    let fe = c.ty.resultErr(ret);
    let te = c.ty.resultErr(t);
    if fe != te {
        let vr = fromVariant(ref c, fe, te);
        if vr < 0 {
            let es = c.typeStr(te);
            let fs = c.typeStr(fe);
            ref c.errf(v, "error type {es} does not convert to {fs} (declare `from {es}` in {fs})");
        }
        c.nRef[v] = vr;
    }
    c.ty.resultOk(t)
}

// isAsyncCall returns e when it is a call (-1 otherwise); c.outOk reports
// whether it is a lazy task call.
fn isAsyncCall(ref checker.Checker c, int e) : int {
    if c.tr.kind[e] != ast.N_CALL {
        c.outOk = false;
        return -1;
    }
    c.outOk = c.hasFlag(e, checker.NF_LAZYTASK);
    e
}

fn checkAwait(ref checker.Checker c, int v, int want) : int {
    let x = c.tr.a[v];
    let isCall = c.tr.kind[x] == ast.N_CALL;
    if isCall { ref c.setFlag(x, NF_AWAITDIRECT); }
    let t = check(ref c, x, -1);
    if isCall && c.nInst[x] >= 0 && c.tr.f[c.fiDecl[c.nInst[x]]] & ast.FN_ASYNC != 0 {
        // await f(x) of an async fn runs it inline
        return t;
    }
    if isCall && c.nKind[x] == checker.CK_METHOD && c.nInst[x] >= 0 && c.tr.f[c.fiDecl[c.nInst[x]]] & ast.FN_ASYNC != 0 {
        return t;
    }
    let el = taskElem(ref c, t);
    if el >= 0 {
        ref c.setFlag(v, checker.NF_ONTASK);
        if !cstmt.isPlaceExpr(c, x) {
            // awaiting a temporary task is fine
        }
        return el;
    }
    ref c.errf(v, "nothing to await: {c.typeStr(t)} is not a Task or an async call");
    t
}

fn taskElem(ref checker.Checker c, int t) : int {
    if c.ty.kind[t] == types.T_STRUCT {
        let si = c.ty.info[t];
        let d = c.ty.sDecl[si];
        let m = c.ty.sMod[si];
        if d >= 0 && c.tr.s[d] == "Task" && m >= 0 && c.mIsStd[m] && c.ty.ll[t] == 1 {
            return c.ty.listAt(t, 0);
        }
    }
    -1
}

fn taskType(ref checker.Checker c, int el, int p) : int {
    let s = c.lookupIn(c.prelude, "Task");
    if s < 0 {
        ref c.errf(p, "Task is not available (std task not loaded)");
        return types.K_VOID;
    }
    var args = List<int>();
    ref args.push(el);
    ref c.typeFromSym(s, args, p)
}

fn checkSpawn(ref checker.Checker c, int v) : int {
    let call = c.tr.a[v];
    if c.tr.kind[call] != ast.N_CALL {
        ref c.errf(v, "spawn needs a function call");
        return types.K_VOID;
    }
    ref c.setFlag(call, NF_AWAITDIRECT);
    let t = check(ref c, call, -1);
    if c.tr.f[call] & 1 != 0 {
        ref c.errf(v, "a spawned task cannot take references to the caller's data");
    }
    let modes = c.l2(call);
    let fin = c.l1(call);
    var i = 0;
    while i < modes.len() {
        let m = modes[i];
        if m == ast.M_REF || m == ast.M_VIEW {
            let at = if i < fin.len() && fin[i] >= 0 { fin[i] } else { v };
            ref c.errf(at, "a spawned call cannot take ref/view arguments; pass a copy");
        }
        i += 1;
    }
    if c.nKind[call] == checker.CK_METHOD && c.nMode.get(call) != ast.M_VALUE {
        ref c.errf(v, "a spawned method call needs a `self` (copy) receiver");
    }
    if c.nKind[call] == checker.CK_CLOSURE {
        ref c.errf(v, "spawn needs a direct function call, not a closure");
    }
    // a spawned function must take its parameters by value: no view advice for it
    if (c.nKind[call] == checker.CK_FUNC || c.nKind[call] == checker.CK_METHOD) && c.nInst[call] >= 0 {
        cstmt.stateSet(ref c, "cexpr:fnval{c.fiDecl[c.nInst[call]]}", 1);
    }
    ref c.spawns.push(v);
    taskType(ref c, t, v)
}

// ---------------- lambdas ----------------

// checkLambda checks a lambda; want is the expected function type (-1 for none).
fn checkLambda(ref checker.Checker c, int l, int want) : int {
    if c.nRef3.get(l) >= 0 { return c.nT[l]; }
    let ctx = ref c.newCtx(checker.CX_LAMBDA, c.cur, -1);
    c.cxLambda[ctx] = l;
    c.cxUnsafe[ctx] = c.cur >= 0 && c.cxUnsafe[c.cur];
    if want >= 0 && !c.ty.hasTypeParams(c.ty.elem[want]) {
        c.cxRet[ctx] = c.ty.elem[want];
    }
    ref c.nRef3.set(l, ctx);
    let saveScope = c.scope;
    let saveCur = c.cur;
    let parent = c.curScope();
    c.scope = ref c.newScope(parent);
    c.cur = ctx;
    var ps = List<int>();
    let np = c.tr.count(l);
    let wn = if want >= 0 { c.ty.ll[want] / 2 } else { 0 };
    var i = 0;
    while i < np {
        let p = c.tr.kid(l, i);
        let pname = c.tr.s[p];
        var pt = -1;
        var mode = c.tr.b[p];
        if c.tr.a[p] >= 0 {
            pt = ref c.resolveType(c.tr.a[p]);
        } else if want >= 0 && i < wn && !c.ty.hasTypeParams(c.ty.listAt(want, 2 * i + 1)) {
            pt = c.ty.listAt(want, 2 * i + 1);
            if mode == ast.M_VALUE {
                mode = c.ty.listAt(want, 2 * i);
            }
        } else {
            // in the arguments of a call that failed, the call's error is the one to see
            if c.looseArgs == 0 {
                ref c.errf(p, "cannot infer the type of lambda parameter {pname}; write it: (T {pname}) => ...");
            }
            pt = types.K_VOID;
        }
        if want >= 0 && i < wn && c.ty.listAt(want, 2 * i) != mode && c.tr.a[p] >= 0 {
            mode = c.ty.listAt(want, 2 * i);
        }
        c.tr.b[p] = mode;
        let s = ref c.newSym(pname, checker.S_VAR, pt);
        c.syIsParam[s] = true;
        c.syMode[s] = mode;
        c.syMutable[s] = mode != ast.M_VIEW;
        c.nSym[p] = s;
        if mode == ast.M_VALUE { cstmt.paramMoves(ref c, s); }
        if pname != "_" {
            ref c.scopePut(c.scope, pname, s);
        }
        ref ps.push(mode);
        ref ps.push(pt);
        i += 1;
    }
    if want >= 0 && wn != np {
        ref c.errf(l, "lambda takes {np} parameter(s), expected {wn}");
    }
    var ret = -1;
    let body = c.tr.a[l];
    if c.tr.kind[body] == ast.N_BLOCK {
        let bt = cstmt.checkBlock(ref c, body, c.cxRet[ctx], true);
        let tail = c.tr.a[body];
        if c.cxRet[ctx] >= 0 {
            ret = c.cxRet[ctx];
            if tail >= 0 {
                coerceReturn(ref c, tail, ret);
            } else if ret != types.K_VOID && !c.hasFlag(body, checker.NF_DIVERGES) {
                if !(c.ty.isResult(ret) && c.ty.resultOk(ret) == types.K_VOID) {
                    ref c.errf(l, "lambda must return {c.typeStr(ret)}");
                }
            }
        } else if tail >= 0 {
            ret = cstmt.defaultType(ref c, tail, bt);
        } else if c.cxRet[ctx] >= 0 {
            ret = c.cxRet[ctx];
        } else {
            ret = types.K_VOID;
        }
    } else {
        ref c.moveStmts.push(body);
        let bt = check(ref c, body, c.cxRet[ctx]);
        ref c.moveStmts.pop();
        if c.cxRet[ctx] >= 0 {
            ret = c.cxRet[ctx];
            coerceReturn(ref c, body, ret);
        } else {
            ret = cstmt.defaultType(ref c, body, bt);
        }
    }
    if ret == types.K_NEVER {
        ret = types.K_VOID;
        if want >= 0 && c.ty.elem[want] >= 0 && !c.ty.hasTypeParams(c.ty.elem[want]) {
            ret = c.ty.elem[want];
        }
    }
    c.cxRet[ctx] = ret;
    c.nRef[l] = ret;
    c.scope = saveScope;
    c.cur = saveCur;
    ref c.lambdas.push(l);
    let ft = ref c.ty.mkFunc(ps, ret);
    ref c.setTy(l, ft);
    ft
}

// ---------------- struct / array literals ----------------

fn checkStructLit(ref checker.Checker c, int sl, int want) : int {
    let isNew = c.tr.f[sl] & 1 != 0;
    var st = -1;
    if c.tr.a[sl] >= 0 {
        st = ref c.resolveType(c.tr.a[sl]);
    } else {
        var w = unwrapWant(c, want);
        if isNew && w >= 0 {
            let inner = derefTarget(ref c, w);
            if inner >= 0 { w = inner; }
        }
        st = w;
        if st < 0 {
            ref c.errf(sl, "cannot infer the type of this struct literal; write Type \{ ... }");
            return types.K_VOID;
        }
    }
    c.nRef[sl] = st;
    let sk = c.ty.kind[st];
    if sk == types.T_STRUCT {
        ref c.resolveStruct(st);
        ref c.structHooks(st);
        let why = cvirt.abstractReason(ref c, st);
        if why != "" {
            ref c.errf(sl, "cannot build a {c.typeStr(st)}: {why}");
        }
        let fields = c.ty.sFields[c.ty.info[st]];
        var final = util.ints(fields.len(), -1);
        var i = 0;
        while i < c.tr.count(sl) {
            let fi = c.tr.kid(sl, i);
            i += 1;
            let fname = c.tr.s[fi];
            let fx = c.tr.a[fi];
            let f = c.ty.field(st, fname);
            if f < 0 {
                ref c.errf(fi, "{c.typeStr(st)} has no field {fname}");
                check(ref c, fx, -1);
                continue;
            }
            if c.ty.fPriv[f] && fieldMod(c, f, st) != c.mod {
                ref c.errf(fi, "field {c.ty.fName[f]} of {c.typeStr(st)} is private");
            }
            if final[c.ty.fIndex[f]] >= 0 {
                ref c.errf(fi, "field {fname} set twice");
            }
            check(ref c, fx, c.ty.fType[f]);
            coerce(ref c, fx, c.ty.fType[f], false);
            final[c.ty.fIndex[f]] = fx;
        }
        var missing = List<str>();
        i = 0;
        while i < fields.len() {
            let f = fields[i];
            if final[i] >= 0 {
                i += 1;
                continue;
            }
            if c.ty.fDefault[f] < 0 {
                if c.ty.kind[c.ty.fType[f]] == types.T_NULLABLE {
                    // nullable fields default to null
                    let ps = c.tr.pos[sl];
                    let nl = ref c.tr.node(ast.N_NULL, ps);
                    ref c.grow();
                    ref c.setTy(nl, c.ty.fType[f]);
                    final[i] = nl;
                    i += 1;
                    continue;
                }
                ref missing.push(c.ty.fName[f]);
                i += 1;
                continue;
            }
            let d = ref c.cloneExpr(c.ty.fDefault[f]);
            let saveMod = c.mod;
            let saveScope = c.scope;
            let saveEnv = c.env;
            c.mod = fieldMod(c, f, st);
            c.scope = -1;
            c.env = ref c.newEnv();
            let names = c.typeParamNames(c.ty.sDecl[c.ty.info[st]]);
            var j = 0;
            while j < names.len() {
                ref c.envSet(c.env, names[j], c.ty.listAt(st, j));
                j += 1;
            }
            check(ref c, d, c.ty.fType[f]);
            coerce(ref c, d, c.ty.fType[f], false);
            c.mod = saveMod;
            c.scope = saveScope;
            c.env = saveEnv;
            final[i] = d;
            i += 1;
        }
        if missing.len() > 0 {
            ref c.errf(sl, "missing field(s) {checker.joinStrs(missing, ", ")} in {c.typeStr(st)} literal");
        }
        ref c.setL1(sl, final);
        if isNew {
            let rt = rcOf(ref c, st, sl);
            let cands = ccall.candsFlat(ccall.staticCands(ref c, rt, "new"));
            var j = 0;
            while j < cands.len() {
                let fd = cands[j];
                if c.tr.count(fd) == 1 && c.typeParamCount(fd) == 0 {
                    c.nInst[sl] = ref c.instFn(fd, cands[j + 1], rt, sl);
                }
                j += 3;
            }
            if c.nInst[sl] < 0 {
                ref c.errf(sl, "Shared has no new(T) constructor");
            }
            return rt;
        }
        return st;
    }
    if sk == types.T_CNAMED {
        let cf = c.ty.rFields[c.ty.info[st]];
        var final = util.ints(cf.len(), -1);
        var i = 0;
        while i < c.tr.count(sl) {
            let fi = c.tr.kid(sl, i);
            i += 1;
            let fname = c.tr.s[fi];
            let fx = c.tr.a[fi];
            var idx = -1;
            var j = 0;
            while j < cf.len() {
                if c.ty.fName[cf[j]] == fname { idx = j; }
                j += 1;
            }
            if idx < 0 {
                ref c.errf(fi, "{c.typeStr(st)} has no field {fname}");
                check(ref c, fx, -1);
                continue;
            }
            check(ref c, fx, c.ty.fType[cf[idx]]);
            coerce(ref c, fx, c.ty.fType[cf[idx]], false);
            final[idx] = fx;
        }
        ref c.setL1(sl, final);
        return st;
    }
    if c.tr.count(sl) == 0 && (want < 0 || want == types.K_VOID) { return types.K_VOID; }
    ref c.errf(sl, "{c.typeStr(st)} is not a struct");
    types.K_VOID
}

// derefTarget returns T for a smart pointer type (one with deref() : *T).
fn derefTarget(ref checker.Checker c, int t) : int {
    let d = ccall.findMethodQuiet(ref c, t, "deref");
    if d >= 0 {
        let r = c.fiRet[d];
        if c.ty.kind[r] == types.T_PTR { return c.ty.elem[r]; }
    }
    -1
}

fn rcOf(ref checker.Checker c, int t, int p) : int {
    let s = c.lookupIn(c.prelude, "Shared");
    if s < 0 {
        ref c.errf(p, "new needs std Shared");
        return types.K_VOID;
    }
    var args = List<int>();
    ref args.push(t);
    ref c.typeFromSym(s, args, p)
}

fn checkArrayLit(ref checker.Checker c, int a, int want) : int {
    let w = unwrapWant(c, want);
    var et = -1;
    var isList = false;
    let n = c.tr.count(a);
    if w >= 0 && c.ty.kind[w] == types.T_ARRAY {
        et = c.ty.elem[w];
        if n != c.ty.n[w] {
            ref c.errf(a, "array literal has {n} elements, {c.typeStr(w)} needs {c.ty.n[w]}");
        }
    } else if w >= 0 && c.ty.kind[w] == types.T_STRUCT && c.ty.sDecl[c.ty.info[w]] == c.listDecl && c.ty.ll[w] == 1 {
        et = c.ty.listAt(w, 0);
        isList = true;
    }
    var i = 0;
    while i < n {
        let el = c.tr.kid(a, i);
        let t = check(ref c, el, et);
        if et < 0 {
            et = cstmt.defaultType(ref c, el, t);
        } else {
            coerce(ref c, el, et, false);
        }
        i += 1;
    }
    if et < 0 {
        ref c.errf(a, "cannot infer the element type of an empty array literal");
        return types.K_VOID;
    }
    if isList {
        // a literal with elements allocates exactly their room up front
        // (List.withCapacity(n)), not List.new()'s growth from 4 slots
        if n > 0 {
            let wc = ccall.candsFlat(ccall.staticCands(ref c, w, "withCapacity"));
            var j = 0;
            while j < wc.len() {
                let fd = wc[j];
                if c.tr.count(fd) == 1 {
                    c.nInst[a] = ref c.instFn(fd, wc[j + 1], w, a);
                }
                j += 3;
            }
        }
        let cands = ccall.candsFlat(ccall.staticCands(ref c, w, "new"));
        var j = 0;
        while j < cands.len() && c.nInst[a] < 0 {
            let fd = cands[j];
            if c.tr.count(fd) == 0 {
                c.nInst[a] = ref c.instFn(fd, cands[j + 1], w, a);
            }
            j += 3;
        }
        ref c.nInst2.set(a, ccall.findMethodQuiet(ref c, w, "push"));
        if c.nInst[a] < 0 || c.nInst2.get(a) < 0 {
            ref c.errf(a, "List literal needs List.new() and push");
        }
        return w;
    }
    ref c.ty.mkArray(n, et)
}

// checkRepeatLit checks [value; count]: a fixed array [count]T of count
// copies of value, which is evaluated once. count is a constant integer.
fn checkRepeatLit(ref checker.Checker c, int a, int want) : int {
    let w = unwrapWant(c, want);
    var et = -1;
    if w >= 0 && c.ty.kind[w] == types.T_ARRAY {
        et = c.ty.elem[w];
    } else if w >= 0 && c.ty.kind[w] == types.T_STRUCT && c.ty.sDecl[c.ty.info[w]] == c.listDecl {
        ref c.errf(a, "[value; count] makes a fixed array [count]T, not a {c.typeStr(w)}");
        check(ref c, c.tr.a[a], -1);
        check(ref c, c.tr.b[a], -1);
        return w;
    }
    let cnt = c.tr.b[a];
    cstmt.defaultType(ref c, cnt, check(ref c, cnt, -1));
    let cv = cconst.constEval(ref c, cnt);
    var n = 0;
    if cv < 0 || c.cvKind[cv] != checker.CV_INT {
        ref c.errf(cnt, "the count in [value; count] must be a constant integer");
    } else if c.cvI[cv] < 0 {
        ref c.errf(cnt, "the count in [value; count] is {c.cvI[cv]}; it must not be negative");
    } else {
        n = c.cvI[cv];
    }
    if et >= 0 && c.ty.kind[w] == types.T_ARRAY && n != c.ty.n[w] {
        ref c.errf(a, "array literal has {n} elements, {c.typeStr(w)} needs {c.ty.n[w]}");
    }
    let x = c.tr.a[a];
    let t = check(ref c, x, et);
    if et < 0 {
        et = cstmt.defaultType(ref c, x, t);
    } else {
        coerce(ref c, x, et, false);
    }
    ref c.ty.mkArray(n, et)
}

// satisfiesStruct belongs to check_virtual.go (ported separately).

// ---------------- private helpers (no Go counterpart) ----------------

// funcTypeOf is FuncInst.FuncType: the function type of an instance.
fn funcTypeOf(ref checker.Checker c, int fi) : int {
    let ps = c.fiPTypes[fi];
    let r = c.fiRet[fi];
    ref c.ty.mkFunc(ps, r)
}

// fieldMod is the module that declares field f of s (a base's module for
// an inherited field), which priv is relative to (types.go's fieldMod).
fn fieldMod(view checker.Checker c, int f, int s) : int {
    let o = c.ty.fOwner[f];
    if o >= 0 { return c.ty.sMod[c.ty.info[o]]; }
    c.ty.sMod[c.ty.info[s]]
}

// memberSafe is Member.Safe: written x?.f, or marked by the checker.
fn memberSafe(view checker.Checker c, int m) : bool {
    c.tr.f[m] & 1 != 0 || c.hasFlag(m, checker.NF_SAFE)
}

// candSelf is mcand.selfFor: the base declaring an inherited method, else t.
fn candSelf(int owner, int t) : int { if owner >= 0 { owner } else { t } }

// indexArgs are an N_INDEX node's index expressions (Go's Index.Idx).
fn indexArgs(view checker.Checker c, int ix) : List<int> {
    var out = List<int>();
    let n = c.tr.count(ix);
    let b = c.tr.b[ix];
    if !(n > 0 && c.tr.kid(ix, 0) == b) && b >= 0 { ref out.push(b); }
    var i = 0;
    while i < n {
        ref out.push(c.tr.kid(ix, i));
        i += 1;
    }
    out
}

// floatSuffix is a float literal's type suffix ("f32", "f64" or "").
fn floatSuffix(view str text) : str {
    if checker.endsWith(text, "f32") { return "f32"; }
    if checker.endsWith(text, "f64") { return "f64"; }
    ""
}

// scanInt reads a leading decimal integer as fmt.Sscanf("%d") does
// (-1 when there is none).
fn scanInt(view str s) : int {
    var i = 0;
    var neg = false;
    if i < s.len() && (s.byteAt(i) == 45 || s.byteAt(i) == 43) {
        neg = s.byteAt(i) == 45;
        i += 1;
    }
    let start = i;
    var v = 0;
    while i < s.len() && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 {
        v = v * 10 + (int(s.byteAt(i)) - 48);
        i += 1;
    }
    if i == start { return -1; }
    if neg { return -v; }
    v
}

// goFloatV formats a float as Go's %v does (shortest digits, an exponent
// below 1e-4 and from 1e21 on).
fn goFloatV(f64 v) : str {
    let s = "{v}";
    if s == "nan" { return "NaN"; }
    if s == "inf" { return "+Inf"; }
    if s == "-inf" { return "-Inf"; }
    var i = 0;
    var neg = false;
    if s.len() > 0 && s.byteAt(0) == 45 {
        neg = true;
        i = 1;
    }
    var digits = StrBuf.new();
    var point = 0;
    var seenDot = false;
    var exp = 0;
    while i < s.len() {
        let b = int(s.byteAt(i));
        if b == 46 {
            seenDot = true;
        } else if b == 101 || b == 69 {
            var j = i + 1;
            var eneg = false;
            if j < s.len() && (s.byteAt(j) == 45 || s.byteAt(j) == 43) {
                eneg = s.byteAt(j) == 45;
                j += 1;
            }
            while j < s.len() {
                exp = exp * 10 + (int(s.byteAt(j)) - 48);
                j += 1;
            }
            if eneg { exp = -exp; }
            break;
        } else {
            ref digits.writeByte(u8(b));
            if !seenDot { point += 1; }
        }
        i += 1;
    }
    var d = digits.str();
    point += exp;
    var lead = 0;
    while lead < d.len() && d.byteAt(lead) == 48 {
        lead += 1;
        point -= 1;
    }
    d = d.sub(lead, d.len());
    var end = d.len();
    while end > 0 && d.byteAt(end - 1) == 48 { end -= 1; }
    d = d.sub(0, end);
    let sign = if neg { "-" } else { "" };
    if d.len() == 0 { return "{sign}0"; }
    let x = point - 1;
    var sb = StrBuf.new();
    ref sb.write(sign);
    if x < -4 || x >= 21 {
        ref sb.write(d.sub(0, 1));
        if d.len() > 1 {
            ref sb.write(".");
            ref sb.write(d.sub(1, d.len()));
        }
        ref sb.write("e");
        var ax = x;
        if x < 0 {
            ref sb.write("-");
            ax = -x;
        } else {
            ref sb.write("+");
        }
        if ax < 10 { ref sb.write("0"); }
        ref sb.write("{ax}");
        return sb.str();
    }
    if point <= 0 {
        ref sb.write("0.");
        var z = 0;
        while z < -point {
            ref sb.write("0");
            z += 1;
        }
        ref sb.write(d);
    } else if point >= d.len() {
        ref sb.write(d);
        var z = d.len();
        while z < point {
            ref sb.write("0");
            z += 1;
        }
    } else {
        ref sb.write(d.sub(0, point));
        ref sb.write(".");
        ref sb.write(d.sub(point, d.len()));
    }
    sb.str()
}
