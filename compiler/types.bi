// types: the checker's types, interned in one table and named by id (a
// port of types.go). Two types are the same exactly when their ids are.
// Primitive types come first, so a primitive's id is its kind (K_*).

import util;

// primitive kinds (the ids of the primitive types)
const K_VOID = 0;
const K_BOOL = 1;
const K_I8 = 2;
const K_I16 = 3;
const K_I32 = 4;
const K_I64 = 5;
const K_U8 = 6;
const K_U16 = 7;
const K_U32 = 8;
const K_U64 = 9;
const K_F32 = 10;
const K_F64 = 11;
const K_CHAR = 12;
const K_STR = 13;
const K_VEC2 = 14;
const K_VEC3 = 15;
const K_VEC4 = 16;
const K_IVEC2 = 17;
const K_IVEC3 = 18;
const K_MAT3 = 19;
const K_MAT4 = 20;
const K_QUAT = 21;
const K_NEVER = 22;
const K_NULL = 23;
const K_UINT = 24;
const K_UFLOAT = 25;
const NPRIMS = 26;

// type kinds
const T_PRIM = 0;
const T_STRUCT = 1;
const T_ENUM = 2;
const T_NULLABLE = 3;
const T_TUPLE = 4;
const T_FUNC = 5;
const T_CFN = 6;
const T_PTR = 7;
const T_ARRAY = 8;
const T_RANGED = 9;
const T_DISTINCT = 10;
const T_BUILTIN = 11;
const T_TPARAM = 12;
const T_MODULE = 13;
const T_CMOD = 14;
const T_TYPEVAL = 15;
const T_RANGE = 16;
const T_INTRMOD = 17;
const T_CNAMED = 18;

// CFn flags
const CF_VARIADIC = 1;
const CF_COM = 2;

fn primName(int k) : str {
    match k {
        0 => "void",
        1 => "bool",
        2 => "i8",
        3 => "i16",
        4 => "i32",
        5 => "i64",
        6 => "u8",
        7 => "u16",
        8 => "u32",
        9 => "u64",
        10 => "f32",
        11 => "f64",
        12 => "char",
        13 => "str",
        14 => "vec2",
        15 => "vec3",
        16 => "vec4",
        17 => "ivec2",
        18 => "ivec3",
        19 => "mat3",
        20 => "mat4",
        21 => "quat",
        22 => "never",
        23 => "null",
        24 => "integer literal",
        _ => "float literal",
    }
}

// Types holds every type. Per type: its kind, a primitive kind, an element
// (the element, base, result or wrapped type, by kind), an integer n (an
// array's length, a type parameter's id, a module's id), a name, flags, a
// list in the pool (tuple elements, type arguments, function parameters as
// mode/type pairs) and info (the index of a struct, enum, field set or
// ranged record).
struct Types {
    List<int> kind;
    List<int> elem;
    List<int> n;
    List<str> name;
    List<int> flags;
    List<int> ls;
    List<int> ll;
    List<int> info;
    List<int> pool;
    util.StrMap intern;

    // structs (by info)
    List<int> sType;
    List<int> sDecl;
    List<int> sMod;
    List<str> sCName;
    List<List<int>> sFields;
    List<int> sState;
    List<bool> sPacked;
    List<str> sEndian;
    List<int> sTailPad;
    // sLive is the offset of the hidden live byte (-1: none). A struct with
    // a drop or clone hook (and no vtable, which serves instead) has one:
    // making the value sets it to 1, and moving it out zeroes it with the
    // rest, so the hooks run on every live value, whatever its bytes.
    List<int> sLive;
    List<int> sSize;
    List<int> sAlign;
    List<int> sDropHook;
    List<int> sCloneHook;
    List<int> sFormatHook;
    List<bool> sHooksDone;
    List<int> sBase;
    List<List<int>> sSubs;
    List<bool> sPoly;
    List<List<int>> sSlots;
    List<List<int>> sImpls;
    List<bool> sAbstract;
    List<bool> sVirtDone;
    List<bool> sResolving;

    // fields
    List<str> fName;
    List<int> fType;
    List<bool> fPriv;
    List<int> fDefault;
    List<int> fAlign;
    List<int> fPadPre;
    List<int> fIndex;
    List<int> fOffset;
    List<int> fPos;
    List<int> fAttrs;
    List<int> fOwner;

    // enums (by info)
    List<int> eType;
    List<int> eDecl;
    List<int> eMod;
    List<str> eCName;
    List<List<int>> eVariants;
    List<bool> eResolved;
    List<bool> eIsResult;

    // variants
    List<str> vName;
    List<int> vIndex;
    List<List<int>> vFields;
    List<int> vFrom;
    List<int> vEnum;

    // ranged and distinct types, C named types (by info)
    List<int> rLo;
    List<int> rHi;
    List<f64> rFLo;
    List<f64> rFHi;
    List<bool> rIsF;
    List<int> rMod;
    List<int> rDecl;
    List<str> rCKind;
    List<List<int>> rFields;
    List<str> rQual;        // a C named type's display name (alias.Name)

    // virtual slots and implementations
    List<str> slName;
    List<int> slIndex;
    List<int> slDecl;
    List<int> slOwner;
    List<int> viFn;
    List<int> viOwner;

    int tparamCount;
}

fn newTypes() : Types {
    var t = Types {
        kind: List<int>(), elem: List<int>(), n: List<int>(), name: List<str>(), flags: List<int>(), ls: List<int>(), ll: List<int>(),
        info: List<int>(), pool: List<int>(), intern: util.StrMap.new(),
        sType: List<int>(), sDecl: List<int>(), sMod: List<int>(), sCName: List<str>(), sFields: List<List<int>>(), sState: List<int>(),
        sPacked: List<bool>(), sEndian: List<str>(), sTailPad: List<int>(), sLive: List<int>(), sSize: List<int>(), sAlign: List<int>(),
        sDropHook: List<int>(), sCloneHook: List<int>(), sFormatHook: List<int>(), sHooksDone: List<bool>(), sBase: List<int>(),
        sSubs: List<List<int>>(), sPoly: List<bool>(), sSlots: List<List<int>>(), sImpls: List<List<int>>(), sAbstract: List<bool>(),
        sVirtDone: List<bool>(), sResolving: List<bool>(),
        fName: List<str>(), fType: List<int>(), fPriv: List<bool>(), fDefault: List<int>(), fAlign: List<int>(), fPadPre: List<int>(),
        fIndex: List<int>(), fOffset: List<int>(), fPos: List<int>(), fAttrs: List<int>(), fOwner: List<int>(),
        eType: List<int>(), eDecl: List<int>(), eMod: List<int>(), eCName: List<str>(), eVariants: List<List<int>>(), eResolved: List<bool>(),
        eIsResult: List<bool>(),
        vName: List<str>(), vIndex: List<int>(), vFields: List<List<int>>(), vFrom: List<int>(), vEnum: List<int>(),
        rLo: List<int>(), rHi: List<int>(), rFLo: List<f64>(), rFHi: List<f64>(), rIsF: List<bool>(), rMod: List<int>(), rDecl: List<int>(),
        rCKind: List<str>(), rFields: List<List<int>>(), rQual: List<str>(),
        slName: List<str>(), slIndex: List<int>(), slDecl: List<int>(), slOwner: List<int>(), viFn: List<int>(), viOwner: List<int>(),
        tparamCount: 0,
    };
    var k = 0;
    while k < NPRIMS {
        ref t.add(T_PRIM, -1, k, primName(k));
        k += 1;
    }
    t
}

impl Types {
    fn add(ref self, int kind, int elem, int n, str name) : int {
        let id = self.kind.len();
        ref self.kind.push(kind);
        ref self.elem.push(elem);
        ref self.n.push(n);
        ref self.name.push(name);
        ref self.flags.push(0);
        ref self.ls.push(0);
        ref self.ll.push(0);
        ref self.info.push(-1);
        id
    }

    fn setList(ref self, int t, view List<int> items) {
        self.ls[t] = self.pool.len();
        self.ll[t] = items.len();
        for x in items { ref self.pool.push(x); }
    }

    fn listLen(view self, int t) : int { self.ll[t] }
    fn listAt(view self, int t, int i) : int { self.pool[self.ls[t] + i] }

    fn listOf(view self, int t) : List<int> {
        var out = List<int>.withCapacity(self.ll[t]);
        var i = 0;
        while i < self.ll[t] {
            ref out.push(self.pool[self.ls[t] + i]);
            i += 1;
        }
        out
    }

    // ---------------------------------------------------------------- constructors

    fn mkNullable(ref self, int t) : int {
        if self.kind[t] == T_NULLABLE { return t; }
        let key = "N{t}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_NULLABLE, t, 0, "");
        ref self.intern.put(key, id);
        id
    }

    fn mkPtr(ref self, int t) : int {
        let key = "P{t}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_PTR, t, 0, "");
        ref self.intern.put(key, id);
        id
    }

    fn mkArray(ref self, int n, int e) : int {
        let key = "A{n}:{e}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_ARRAY, e, n, "");
        ref self.intern.put(key, id);
        id
    }

    fn mkTuple(ref self, view List<int> ts) : int {
        let key = "T{keyOf(ts)}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_TUPLE, -1, 0, "");
        ref self.setList(id, ts);
        ref self.intern.put(key, id);
        id
    }

    // mkFunc makes fn(params) : ret; params holds mode, type pairs.
    fn mkFunc(ref self, view List<int> params, int ret) : int {
        let key = "F{keyOf(params)}>{ret}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_FUNC, ret, 0, "");
        ref self.setList(id, params);
        ref self.intern.put(key, id);
        id
    }

    fn mkCFn(ref self, view List<int> params, int ret, bool variadic) : int {
        let key = "C{keyOf(params)}{if variadic { "..." } else { "" }}>{ret}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_CFN, ret, 0, "");
        ref self.setList(id, params);
        if variadic { self.flags[id] = CF_VARIADIC; }
        ref self.intern.put(key, id);
        id
    }

    fn mkComFn(ref self, view List<int> params, int ret) : int {
        let key = "M{keyOf(params)}>{ret}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_CFN, ret, 0, "");
        ref self.setList(id, params);
        self.flags[id] = CF_COM;
        ref self.intern.put(key, id);
        id
    }

    // mkBuiltin makes a builtin type of the kind ("Shared", "Slice", ...)
    // over e (-1 for none).
    fn mkBuiltin(ref self, str kind, int e) : int {
        let key = "B{kind}:{e}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_BUILTIN, e, 0, kind);
        ref self.intern.put(key, id);
        id
    }

    fn mkTypeVal(ref self, int t) : int {
        let key = "V{t}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_TYPEVAL, t, 0, "");
        ref self.intern.put(key, id);
        id
    }

    fn mkRange(ref self, int e) : int {
        let key = "R{e}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_RANGE, e, 0, "");
        ref self.intern.put(key, id);
        id
    }

    fn mkModule(ref self, int m) : int {
        let key = "D{m}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_MODULE, -1, m, "");
        ref self.intern.put(key, id);
        id
    }

    fn mkCMod(ref self, int m) : int {
        let key = "X{m}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_CMOD, -1, m, "");
        ref self.intern.put(key, id);
        id
    }

    fn mkIntrMod(ref self, str name) : int {
        let key = "I{name}";
        let have = self.intern.get(key);
        if have >= 0 { return have; }
        let id = ref self.add(T_INTRMOD, -1, 0, name);
        ref self.intern.put(key, id);
        id
    }

    fn newTParam(ref self, str name) : int {
        self.tparamCount += 1;
        ref self.add(T_TPARAM, -1, self.tparamCount, name)
    }

    // newStruct makes the struct type for decl (a node) with type arguments
    // args, which the caller has checked is not interned yet.
    fn newStruct(ref self, int decl, int mod, str name, view List<int> args) : int {
        let id = ref self.add(T_STRUCT, -1, decl, name);
        ref self.setList(id, args);
        self.info[id] = self.sType.len();
        ref self.sType.push(id);
        ref self.sDecl.push(decl);
        ref self.sMod.push(mod);
        ref self.sCName.push("");
        ref self.sFields.push(List<int>());
        ref self.sState.push(0);
        ref self.sPacked.push(false);
        ref self.sEndian.push("");
        ref self.sTailPad.push(0);
        ref self.sLive.push(-1);
        ref self.sSize.push(0);
        ref self.sAlign.push(1);
        ref self.sDropHook.push(-1);
        ref self.sCloneHook.push(-1);
        ref self.sFormatHook.push(-1);
        ref self.sHooksDone.push(false);
        ref self.sBase.push(-1);
        ref self.sSubs.push(List<int>());
        ref self.sPoly.push(false);
        ref self.sSlots.push(List<int>());
        ref self.sImpls.push(List<int>());
        ref self.sAbstract.push(false);
        ref self.sVirtDone.push(false);
        ref self.sResolving.push(false);
        id
    }

    fn newEnum(ref self, int decl, int mod, str name, view List<int> args) : int {
        let id = ref self.add(T_ENUM, -1, decl, name);
        ref self.setList(id, args);
        self.info[id] = self.eType.len();
        ref self.eType.push(id);
        ref self.eDecl.push(decl);
        ref self.eMod.push(mod);
        ref self.eCName.push("");
        ref self.eVariants.push(List<int>());
        ref self.eResolved.push(false);
        ref self.eIsResult.push(false);
        id
    }

    fn newRanged(ref self, int kind, str name, int base, int mod, int decl) : int {
        let id = ref self.add(kind, base, 0, name);
        self.info[id] = self.rLo.len();
        ref self.rLo.push(0);
        ref self.rHi.push(0);
        ref self.rFLo.push(0.0);
        ref self.rFHi.push(0.0);
        ref self.rIsF.push(false);
        ref self.rMod.push(mod);
        ref self.rDecl.push(decl);
        ref self.rCKind.push("");
        ref self.rFields.push(List<int>());
        ref self.rQual.push("");
        id
    }

    fn newField(ref self, str name, int t, int owner) : int {
        let id = self.fName.len();
        ref self.fName.push(name);
        ref self.fType.push(t);
        ref self.fPriv.push(false);
        ref self.fDefault.push(-1);
        ref self.fAlign.push(0);
        ref self.fPadPre.push(0);
        ref self.fIndex.push(0);
        ref self.fOffset.push(0);
        ref self.fPos.push(-1);
        ref self.fAttrs.push(-1);
        ref self.fOwner.push(owner);
        id
    }

    fn newVariant(ref self, str name, int index, int e) : int {
        let id = self.vName.len();
        ref self.vName.push(name);
        ref self.vIndex.push(index);
        ref self.vFields.push(List<int>());
        ref self.vFrom.push(-1);
        ref self.vEnum.push(e);
        id
    }

    // ---------------------------------------------------------------- queries

    fn isPrim(view self, int t, int k) : bool { t == k }
    fn kindOf(view self, int t) : int { if t >= 0 && t < NPRIMS { t } else { -1 } }

    fn structInfo(view self, int t) : int { if self.kind[t] == T_STRUCT { self.info[t] } else { -1 } }
    fn enumInfo(view self, int t) : int { if self.kind[t] == T_ENUM { self.info[t] } else { -1 } }

    fn structFields(view self, int t) : List<int> { self.sFields[self.info[t]] }
    fn enumVariants(view self, int t) : List<int> { self.eVariants[self.info[t]] }

    fn isResult(view self, int t) : bool { self.kind[t] == T_ENUM && self.eIsResult[self.info[t]] }
    fn resultOk(view self, int t) : int { self.listAt(t, 0) }
    fn resultErr(view self, int t) : int { self.listAt(t, 1) }
    fn isNullable(view self, int t) : bool { self.kind[t] == T_NULLABLE }
    fn isBuiltin(view self, int t, view str kind) : bool { self.kind[t] == T_BUILTIN && self.name[t] == kind }

    fn hasPayload(view self, int e) : bool {
        let ei = self.info[e];
        var i = 0;
        while i < self.eVariants[ei].len() {
            if self.vFields[self.eVariants[ei][i]].len() > 0 { return true; }
            i += 1;
        }
        false
    }

    fn variant(view self, int e, view str name) : int {
        let ei = self.info[e];
        var i = 0;
        while i < self.eVariants[ei].len() {
            let v = self.eVariants[ei][i];
            if self.vName[v] == name { return v; }
            i += 1;
        }
        -1
    }

    fn field(view self, int s, view str name) : int {
        let si = self.info[s];
        var i = 0;
        while i < self.sFields[si].len() {
            let f = self.sFields[si][i];
            if self.fName[f] == name { return f; }
            i += 1;
        }
        -1
    }

    fn underRanged(view self, int t) : int { if self.kind[t] == T_RANGED { self.elem[t] } else { t } }

    fn numBase(view self, int t0) : int {
        var t = t0;
        while true {
            let k = self.kind[t];
            if k == T_RANGED || k == T_DISTINCT {
                t = self.elem[t];
            } else if k == T_CNAMED && self.elem[t] >= 0 {
                t = self.elem[t];
            } else {
                return t;
            }
        }
        t
    }

    fn isInt(view self, int t) : bool { isIntKind(self.kindOf(self.numBase(t))) }
    fn isFloat(view self, int t) : bool { isFloatKind(self.kindOf(self.numBase(t))) }
    fn isNumeric(view self, int t) : bool { self.isInt(t) || self.isFloat(t) }

    fn isSigned(view self, int t) : bool {
        let k = self.kindOf(self.numBase(t));
        k >= K_I8 && k <= K_I64
    }

    fn isVec(view self, int t) : bool { isVecKind(self.kindOf(t)) }

    // extends reports whether struct s is b or derives from it.
    fn extends(view self, int s, int b) : bool {
        var x = s;
        while x >= 0 {
            if x == b { return true; }
            x = self.sBase[self.info[x]];
        }
        false
    }

    fn root(view self, int s) : int {
        var r = s;
        while self.sBase[self.info[r]] >= 0 { r = self.sBase[self.info[r]]; }
        r
    }

    fn slot(view self, int s, view str name) : int {
        let si = self.info[s];
        var i = 0;
        while i < self.sSlots[si].len() {
            let sl = self.sSlots[si][i];
            if self.slName[sl] == name { return sl; }
            i += 1;
        }
        -1
    }

    fn hasTypeParams(view self, int t) : bool {
        if t < 0 { return false; }
        let k = self.kind[t];
        if k == T_TPARAM { return true; }
        if k == T_NULLABLE || k == T_PTR || k == T_ARRAY { return self.hasTypeParams(self.elem[t]); }
        if k == T_BUILTIN { return self.elem[t] >= 0 && self.hasTypeParams(self.elem[t]); }
        if k == T_TUPLE || k == T_STRUCT || k == T_ENUM {
            var i = 0;
            while i < self.ll[t] {
                if self.hasTypeParams(self.listAt(t, i)) { return true; }
                i += 1;
            }
            return false;
        }
        if k == T_FUNC {
            var i = 1;
            while i < self.ll[t] {
                if self.hasTypeParams(self.listAt(t, i)) { return true; }
                i += 2;
            }
            return self.hasTypeParams(self.elem[t]);
        }
        false
    }

    // ---------------------------------------------------------------- names

    fn show(view self, int t) : str {
        if t < 0 { return "<nil>"; }
        let k = self.kind[t];
        if k == T_PRIM { return primName(t); }
        if k == T_STRUCT || k == T_RANGED || k == T_DISTINCT { return self.name[t]; }
        if k == T_CNAMED && self.rQual[self.info[t]] != "" { return self.rQual[self.info[t]]; }
        if k == T_ENUM {
            if self.eIsResult[self.info[t]] && self.ll[t] == 2 { return "{self.show(self.listAt(t, 0))} ! {self.show(self.listAt(t, 1))}"; }
            return self.name[t];
        }
        if k == T_NULLABLE {
            let ek = self.kind[self.elem[t]];
            if ek == T_FUNC || ek == T_CFN { return "({self.show(self.elem[t])})?"; }
            return "{self.show(self.elem[t])}?";
        }
        if k == T_PTR { return "*{self.show(self.elem[t])}"; }
        if k == T_ARRAY { return "[{self.n[t]}]{self.show(self.elem[t])}"; }
        if k == T_TUPLE {
            var sb = StrBuf.new();
            ref sb.write("(");
            var i = 0;
            while i < self.ll[t] {
                if i > 0 { ref sb.write(", "); }
                ref sb.write(self.show(self.listAt(t, i)));
                i += 1;
            }
            ref sb.write(")");
            return sb.str();
        }
        if k == T_FUNC {
            var sb = StrBuf.new();
            ref sb.write("fn(");
            var i = 0;
            while i < self.ll[t] {
                if i > 0 { ref sb.write(", "); }
                ref sb.write(modePrefix(self.listAt(t, i)));
                ref sb.write(self.show(self.listAt(t, i + 1)));
                i += 2;
            }
            ref sb.write(")");
            let r = self.elem[t];
            if r >= 0 && r != K_VOID {
                ref sb.write(" : ");
                ref sb.write(self.show(r));
            }
            return sb.str();
        }
        if k == T_CFN {
            var sb = StrBuf.new();
            ref sb.write(if self.flags[t] & CF_COM != 0 { "extern com fn(" } else { "extern c fn(" });
            var i = 0;
            while i < self.ll[t] {
                if i > 0 { ref sb.write(", "); }
                ref sb.write(self.show(self.listAt(t, i)));
                i += 1;
            }
            if self.flags[t] & CF_VARIADIC != 0 {
                if self.ll[t] > 0 { ref sb.write(", "); }
                ref sb.write("...");
            }
            ref sb.write(")");
            let r = self.elem[t];
            if r >= 0 && r != K_VOID {
                ref sb.write(" : ");
                ref sb.write(self.show(r));
            }
            return sb.str();
        }
        if k == T_BUILTIN {
            if self.elem[t] < 0 { return self.name[t]; }
            return "{self.name[t]}<{self.show(self.elem[t])}>";
        }
        if k == T_TPARAM { return self.name[t]; }
        if k == T_TYPEVAL { return "type {self.show(self.elem[t])}"; }
        if k == T_RANGE { return "range of {self.show(self.elem[t])}"; }
        if k == T_INTRMOD { return "module {self.name[t]}"; }
        // modules and C names are named by the checker, which knows them
        self.name[t]
    }
}

fn modePrefix(int m) : str {
    match m {
        1 => "ref ",
        2 => "view ",
        _ => "",
    }
}

fn keyOf(view List<int> ts) : str {
    var sb = StrBuf.new();
    for t in ts { ref sb.write("{t},"); }
    sb.str()
}

fn isIntKind(int k) : bool { k >= K_I8 && k <= K_U64 }
fn isFloatKind(int k) : bool { k == K_F32 || k == K_F64 }
fn isVecKind(int k) : bool { k >= K_VEC2 && k <= K_QUAT }

fn intBits(int k) : int {
    if k == K_I8 || k == K_U8 { return 8; }
    if k == K_I16 || k == K_U16 { return 16; }
    if k == K_I32 || k == K_U32 { return 32; }
    64
}

// intLo and intHi are the bounds of an integer kind; intHi of u64 is -1
// (2^64 - 1, read as unsigned).
fn intLo(int k) : int {
    match k {
        2 => -128,
        3 => -32768,
        4 => -2147483648,
        5 => -9223372036854775807 - 1,
        _ => 0,
    }
}

fn intHi(int k) : int {
    match k {
        2 => 127,
        3 => 32767,
        4 => 2147483647,
        5 => 9223372036854775807,
        6 => 255,
        7 => 65535,
        8 => 4294967295,
        9 => -1,
        _ => 0,
    }
}

// vecElem and vecLen describe a vector or matrix kind.
fn vecElem(int k) : int {
    if k == K_IVEC2 || k == K_IVEC3 { return K_I32; }
    if isVecKind(k) { return K_F32; }
    -1
}

fn vecLen(int k) : int {
    match k {
        14 => 2,
        15 => 3,
        16 => 4,
        21 => 4,
        17 => 2,
        18 => 3,
        19 => 9,
        20 => 16,
        _ => 0,
    }
}

fn primSize(int k) : int {
    if k == K_BOOL || k == K_I8 || k == K_U8 { return 1; }
    if k == K_I16 || k == K_U16 { return 2; }
    if k == K_I32 || k == K_U32 || k == K_F32 || k == K_CHAR { return 4; }
    if k == K_I64 || k == K_U64 || k == K_F64 { return 8; }
    if k == K_STR { return 24; }
    if k == K_VEC2 || k == K_IVEC2 { return 8; }
    if k == K_VEC3 || k == K_IVEC3 { return 12; }
    if k == K_VEC4 || k == K_QUAT { return 16; }
    if k == K_MAT3 { return 36; }
    if k == K_MAT4 { return 64; }
    0
}

fn primAlign(int k) : int {
    if k == K_BOOL || k == K_I8 || k == K_U8 { return 1; }
    if k == K_I16 || k == K_U16 { return 2; }
    if k == K_I64 || k == K_U64 || k == K_F64 || k == K_STR { return 8; }
    if k == K_VOID || k == K_NEVER || k == K_NULL || k == K_UINT || k == K_UFLOAT { return 1; }
    4
}

fn alignUp(int x, int a) : int {
    if a <= 1 { return x; }
    (x + a - 1) / a * a
}
