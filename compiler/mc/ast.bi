// mc.ast: the typed C program `bic transpile --lang c` reads (arena-indexed:
// types, records, nodes and objects are indexes into Prog's lists).

// Type kinds
const TY_VOID = 1;
const TY_BOOL = 2;
const TY_CHAR = 3;
const TY_SHORT = 4;
const TY_INT = 5;
const TY_LONG = 6;
const TY_INT128 = 7;
const TY_FLOAT = 8;
const TY_DOUBLE = 9;
const TY_PTR = 11;
const TY_FUNC = 12;
const TY_ARRAY = 13;
const TY_STRUCT = 14;
const TY_UNION = 15;
const TY_VALIST = 16;       // __builtin_va_list

struct CType {
    int kind = 0;
    int size = 0;
    int align = 1;
    bool isUnsigned = false;
    bool isConst = false;
    int base = -1;          // pointer target, array element
    int arrayLen = -1;      // -1: incomplete (flexible member, extern [])
    int ret = -1;           // function result
    List<int> params = List<int>();
    bool variadic = false;
    bool oldStyle = false;  // f() without a prototype
    int rec = -1;           // struct or union: index into Prog.recs
    bool isEnum = false;
    bool isVector = false;  // GCC vector_size: a struct with one array member
    bool raised = false;    // a member's type with more alignment from _Alignas
}

struct Member {
    str name = "";
    int ty = -1;
    int offset = 0;
    bool isBitfield = false;
    int bitOffset = 0;      // within the storage unit at offset
    int bitWidth = 0;
    bool packed = false;    // its own __attribute__((packed))
    int align = 0;          // its own __attribute__((aligned(n))) or _Alignas
    int unitSize = 0;       // the storage unit of a bit-field: 1, 2, 4 or 8 bytes
    str biName = "";        // the field's Bismuth name ("" for bit-fields: they live in a unit field)
}

struct Record {
    str tag = "";
    bool isUnion = false;
    bool complete = false;
    List<Member> members = List<Member>();
    int size = 0;
    int align = 1;
    str biName = "";
    bool packed = false;
    // bit-field storage units: Bismuth field name and its byte offset and size
    List<str> unitNames = List<str>();
    List<int> unitOffsets = List<int>();
    List<int> unitSizes = List<int>();
    bool emitted = false;
    int alias = -1;             // the same struct from another C file: that record is emitted instead
}

// Node kinds: expressions
const ND_NUM = 1;           // ival (integers) or fval (floats), of type ty
const ND_STR = 2;           // a string literal: sval index into Prog.strs; type char[n]
const ND_VAR = 3;           // obj
const ND_MEMBER = 4;        // lhs . member (member index into the record)
const ND_DEREF = 5;         // *lhs
const ND_ADDR = 6;          // &lhs
const ND_CAST = 7;          // (ty) lhs
const ND_NEG = 8;
const ND_NOT = 9;           // !lhs
const ND_BITNOT = 10;
const ND_ADD = 11;
const ND_SUB = 12;
const ND_MUL = 13;
const ND_DIV = 14;
const ND_MOD = 15;
const ND_BITAND = 16;
const ND_BITOR = 17;
const ND_BITXOR = 18;
const ND_SHL = 19;
const ND_SHR = 20;
const ND_EQ = 21;
const ND_NE = 22;
const ND_LT = 23;
const ND_LE = 24;
const ND_LOGAND = 25;
const ND_LOGOR = 26;
const ND_ASSIGN = 27;       // lhs = rhs
const ND_OPASSIGN = 28;     // lhs op= rhs: op in ival (an ND_ kind); rhs already converted to the operation's type
const ND_PREINC = 29;       // ++lhs / --lhs: ival is +1 or -1
const ND_POSTINC = 30;      // lhs++ / lhs--
const ND_COND = 31;         // cond ? then : els
const ND_COMMA = 32;        // lhs, rhs
const ND_CALL = 33;         // lhs (args in kids); fnTy: the function's type
const ND_STMT_EXPR = 34;    // ({ ... }): body
const ND_INDEX = 35;        // lhs[rhs]: lhs is a pointer or an array
const ND_PTRADD = 36;       // pointer lhs + integer rhs
const ND_PTRSUB = 37;       // pointer lhs - integer rhs
const ND_PTRDIFF = 38;      // pointer lhs - pointer rhs
const ND_VA_START = 39;     // va_start(lhs)
const ND_VA_ARG = 40;       // va_arg(lhs, ty)
const ND_VA_END = 41;
const ND_VA_COPY = 42;      // va_copy(lhs, rhs)
const ND_BUILTIN = 43;      // sval: name, args in kids
const ND_ZERO = 44;         // the zero value of ty (initializers)
const ND_COMPOUND = 45;     // a compound literal: obj (a hidden local), init statements in kids

// Node kinds: statements
const ND_BLOCK = 60;        // kids
const ND_EXPR_STMT = 61;    // lhs
const ND_RETURN = 62;       // lhs (or -1)
const ND_IF = 63;           // cond, then, els
const ND_FOR = 64;          // init (statement or -1), cond, inc, body; while loops too
const ND_DO = 65;           // body, cond
const ND_SWITCH = 66;       // cond, body; kids: the case statements
const ND_CASE = 67;         // ival..ival2 (GNU ranges), isDefault; body
const ND_BREAK = 68;
const ND_CONTINUE = 69;
const ND_GOTO = 70;         // label
const ND_LABEL = 71;        // label, body
const ND_EMPTY = 72;

struct Node {
    int kind = 0;
    int ty = -1;
    int lhs = -1;
    int rhs = -1;
    int cond = -1;
    int then = -1;
    int els = -1;
    int init = -1;
    int inc = -1;
    int body = -1;
    List<int> kids = List<int>();
    i64 ival = 0;
    i64 ival2 = 0;
    f64 fval = 0.0;
    int sval = -1;
    str name = "";          // labels, builtins
    int obj = -1;
    int member = -1;
    int fnTy = -1;
    bool isDefault = false;
    int file = 0;
    int line = 0;
}

// An object: a variable or a function.
// NO_PRIORITY is the priority of a constructor that gives none: after all
// that give one.
const NO_PRIORITY = 65535;

struct Obj {
    str name = "";
    str biName = "";
    int ty = -1;
    bool isLocal = false;
    bool isFunction = false;
    bool isStatic = false;
    bool isStaticLocal = false;  // a static local: a global of its own, whatever its name
    bool isExtern = false;
    bool isDefinition = false;
    bool isInline = false;
    bool noInline = false;      // __attribute__((noinline))
    bool isWeak = false;        // __attribute__((weak)): with no definition, its address is null
    int ctor = -1;              // __attribute__((constructor)): its priority
    int dtor = -1;              // __attribute__((destructor))
    bool isConst = false;       // const-qualified object (read-only data)
    int file = 0;
    // variables
    int init = -1;              // global initializer: index into Prog.inits
    bool addrTaken = false;
    // functions
    List<int> params = List<int>();
    List<int> locals = List<int>();
    int body = -1;
    bool usesFrame = false;     // calls __builtin_frame_address
    bool used = false;          // referenced from code that is emitted
    bool fnAddrTaken = false;   // used as a value (not only called)
    bool isBuiltin = false;     // provided by the runtime (crt)
    int tu = 0;                 // the translation unit (C file) it was declared in
    bool dup = false;           // a second definition of a name already defined (not emitted)
    bool linked = false;        // a declaration whose definition is in this program
    int def = -1;               // that definition
}

// A global initializer: a scalar expression, or the elements of an aggregate.
struct Init {
    int ty = -1;
    int expr = -1;              // scalar
    List<int> kids = List<int>();   // aggregate elements / members (-1: zero)
    int strBytes = -1;          // char array from a string literal (Prog.strs)
}

struct Prog {
    List<CType> types = List<CType>();
    List<Record> recs = List<Record>();
    List<Node> nodes = List<Node>();
    List<Obj> objs = List<Obj>();
    List<Init> inits = List<Init>();
    List<List<u8>> strs = List<List<u8>>();
    List<int> globals = List<int>();    // objs in declaration order (variables and functions)
    List<str> files = List<str>();
    List<str> errors = List<str>();
    List<str> notes = List<str>();
    // the struct and union type entries of each record (its const copies
    // share its layout), by record
    List<List<int>> recTypes = List<List<int>>();
}

// The basic types, created first by newProg so that their ids are fixed.
const T_VOID = 0;
const T_BOOL = 1;
const T_CHAR = 2;           // plain char: signed
const T_UCHAR = 3;
const T_SHORT = 4;
const T_USHORT = 5;
const T_INT = 6;
const T_UINT = 7;
const T_LONG = 8;
const T_ULONG = 9;
const T_INT128 = 10;
const T_UINT128 = 11;
const T_FLOAT = 12;
const T_DOUBLE = 13;
const T_VALIST = 14;
const T_VOIDPTR = 15;
const T_CHARPTR = 16;

fn newProg() : Prog {
    var p = Prog {};
    ref p.types.push(CType { kind: TY_VOID, size: 1, align: 1 });
    ref p.types.push(CType { kind: TY_BOOL, size: 1, align: 1, isUnsigned: true });
    ref p.types.push(CType { kind: TY_CHAR, size: 1, align: 1 });
    ref p.types.push(CType { kind: TY_CHAR, size: 1, align: 1, isUnsigned: true });
    ref p.types.push(CType { kind: TY_SHORT, size: 2, align: 2 });
    ref p.types.push(CType { kind: TY_SHORT, size: 2, align: 2, isUnsigned: true });
    ref p.types.push(CType { kind: TY_INT, size: 4, align: 4 });
    ref p.types.push(CType { kind: TY_INT, size: 4, align: 4, isUnsigned: true });
    ref p.types.push(CType { kind: TY_LONG, size: 8, align: 8 });
    ref p.types.push(CType { kind: TY_LONG, size: 8, align: 8, isUnsigned: true });
    ref p.types.push(CType { kind: TY_INT128, size: 16, align: 16 });
    ref p.types.push(CType { kind: TY_INT128, size: 16, align: 16, isUnsigned: true });
    ref p.types.push(CType { kind: TY_FLOAT, size: 4, align: 4 });
    ref p.types.push(CType { kind: TY_DOUBLE, size: 8, align: 8 });
    ref p.types.push(CType { kind: TY_VALIST, size: 24, align: 8 });
    ref p.types.push(CType { kind: TY_PTR, size: 8, align: 8, base: T_VOID });
    ref p.types.push(CType { kind: TY_PTR, size: 8, align: 8, base: T_CHAR });
    p
}

impl Prog {
    fn ty(view self, int t) : CType { self.types[t] }
    fn kind(view self, int t) : int { self.types[t].kind }

    fn addType(ref self, CType t) : int {
        ref self.types.push(t);
        let i = self.types.len() - 1;
        if (t.kind == TY_STRUCT || t.kind == TY_UNION) && t.rec >= 0 {
            while self.recTypes.len() <= t.rec { ref self.recTypes.push(List<int>()); }
            ref self.recTypes[t.rec].push(i);
        }
        i
    }

    fn pointerTo(ref self, int base) : int {
        // reuse an existing pointer type to the same base
        if base == T_VOID { return T_VOIDPTR; }
        if base == T_CHAR { return T_CHARPTR; }
        ref self.addType(CType { kind: TY_PTR, size: 8, align: 8, base: base })
    }

    fn arrayOf(ref self, int base, int len) : int {
        let b = self.types[base];
        let size = len < 0 ? 0 : b.size * len;
        ref self.addType(CType { kind: TY_ARRAY, size: size, align: b.align, base: base, arrayLen: len })
    }

    fn funcType(ref self, int ret) : int {
        ref self.addType(CType { kind: TY_FUNC, size: 1, align: 1, ret: ret })
    }

    // unqual is t without const (a copy when t is const).
    fn unqual(ref self, int t) : int {
        if !self.types[t].isConst { return t; }
        var c = self.types[t];
        c.isConst = false;
        if t <= T_CHARPTR {
            for i in 0..=T_CHARPTR {
                let b = self.types[i];
                if b.kind == c.kind && b.isUnsigned == c.isUnsigned && b.base == c.base && !b.isConst { return i; }
            }
        }
        ref self.addType(c)
    }

    fn withConst(ref self, int t) : int {
        if self.types[t].isConst { return t; }
        var c = self.types[t];
        c.isConst = true;
        ref self.addType(c)
    }

    fn addNode(ref self, Node n) : int {
        ref self.nodes.push(n);
        self.nodes.len() - 1
    }

    fn addObj(ref self, Obj o) : int {
        ref self.objs.push(o);
        self.objs.len() - 1
    }

    fn isInteger(view self, int t) : bool {
        let k = self.types[t].kind;
        k == TY_BOOL || k == TY_CHAR || k == TY_SHORT || k == TY_INT || k == TY_LONG || k == TY_INT128
    }

    fn isFlonum(view self, int t) : bool {
        let k = self.types[t].kind;
        k == TY_FLOAT || k == TY_DOUBLE
    }

    fn isNumeric(view self, int t) : bool { self.isInteger(t) || self.isFlonum(t) }

    fn isPtr(view self, int t) : bool { self.types[t].kind == TY_PTR }

    // isPtrLike: a pointer, or an array or function that decays to one.
    fn isPtrLike(view self, int t) : bool {
        let k = self.types[t].kind;
        k == TY_PTR || k == TY_ARRAY || k == TY_FUNC
    }

    fn isScalar(view self, int t) : bool { self.isNumeric(t) || self.isPtr(t) }

    fn isAggregate(view self, int t) : bool {
        let k = self.types[t].kind;
        k == TY_STRUCT || k == TY_UNION || k == TY_ARRAY
    }

    fn sameType(view self, int a, int b) : bool {
        if a == b { return true; }
        let x = self.types[a];
        let y = self.types[b];
        if x.kind != y.kind { return false; }
        match x.kind {
            TY_PTR => self.sameType(x.base, y.base),
            TY_ARRAY => x.arrayLen == y.arrayLen && self.sameType(x.base, y.base),
            TY_STRUCT | TY_UNION => x.rec == y.rec,
            TY_FUNC => {
                if !self.sameType(x.ret, y.ret) || x.params.len() != y.params.len() || x.variadic != y.variadic { return false; }
                for i, pa in x.params {
                    if !self.sameType(pa, y.params[i]) { return false; }
                }
                true
            },
            _ => x.isUnsigned == y.isUnsigned,
        }
    }

    // eval is the value of the integer constant expression n; ok turns
    // false when it is none.
    fn eval(view self, int n, ref bool ok) : i64 {
        let nd = self.nodes[n];
        let isU = self.types[nd.ty].isUnsigned;
        let sz = self.types[nd.ty].size;
        match nd.kind {
            ND_NUM => {
                if self.isFlonum(nd.ty) { return i64(nd.fval); }
                return nd.ival;
            },
            ND_ADD => truncInt(self.eval(nd.lhs, ref ok) + self.eval(nd.rhs, ref ok), sz, isU),
            ND_SUB => truncInt(self.eval(nd.lhs, ref ok) - self.eval(nd.rhs, ref ok), sz, isU),
            ND_MUL => truncInt(self.eval(nd.lhs, ref ok) * self.eval(nd.rhs, ref ok), sz, isU),
            ND_DIV => {
                let b = self.eval(nd.rhs, ref ok);
                if b == 0 { ok = false; return 0; }
                let a = self.eval(nd.lhs, ref ok);
                if isU { return truncInt(core.bitcast<i64>(core.bitcast<u64>(a) / core.bitcast<u64>(b)), sz, isU); }
                truncInt(a / b, sz, isU)
            },
            ND_MOD => {
                let b = self.eval(nd.rhs, ref ok);
                if b == 0 { ok = false; return 0; }
                let a = self.eval(nd.lhs, ref ok);
                if isU { return truncInt(core.bitcast<i64>(core.bitcast<u64>(a) % core.bitcast<u64>(b)), sz, isU); }
                truncInt(a % b, sz, isU)
            },
            ND_NEG => truncInt(-self.eval(nd.lhs, ref ok), sz, isU),
            ND_BITAND => self.eval(nd.lhs, ref ok) & self.eval(nd.rhs, ref ok),
            ND_BITOR => self.eval(nd.lhs, ref ok) | self.eval(nd.rhs, ref ok),
            ND_BITXOR => self.eval(nd.lhs, ref ok) ^ self.eval(nd.rhs, ref ok),
            ND_BITNOT => truncInt(~self.eval(nd.lhs, ref ok), sz, isU),
            ND_SHL => truncInt(self.eval(nd.lhs, ref ok) << self.eval(nd.rhs, ref ok), sz, isU),
            ND_SHR => {
                let a = self.eval(nd.lhs, ref ok);
                let b = self.eval(nd.rhs, ref ok);
                if isU {
                    var u = core.bitcast<u64>(a);
                    if sz == 4 { u = u & 0xffffffff; }
                    return core.bitcast<i64>(u >> u64(b));
                }
                a >> b
            },
            ND_EQ => self.eval(nd.lhs, ref ok) == self.eval(nd.rhs, ref ok) ? 1 : 0,
            ND_NE => self.eval(nd.lhs, ref ok) != self.eval(nd.rhs, ref ok) ? 1 : 0,
            ND_LT => {
                let a = self.eval(nd.lhs, ref ok);
                let b = self.eval(nd.rhs, ref ok);
                if self.types[self.nodes[nd.lhs].ty].isUnsigned { return core.bitcast<u64>(a) < core.bitcast<u64>(b) ? 1 : 0; }
                a < b ? 1 : 0
            },
            ND_LE => {
                let a = self.eval(nd.lhs, ref ok);
                let b = self.eval(nd.rhs, ref ok);
                if self.types[self.nodes[nd.lhs].ty].isUnsigned { return core.bitcast<u64>(a) <= core.bitcast<u64>(b) ? 1 : 0; }
                a <= b ? 1 : 0
            },
            ND_LOGAND => (self.eval(nd.lhs, ref ok) != 0 && self.eval(nd.rhs, ref ok) != 0) ? 1 : 0,
            ND_LOGOR => (self.eval(nd.lhs, ref ok) != 0 || self.eval(nd.rhs, ref ok) != 0) ? 1 : 0,
            ND_NOT => self.eval(nd.lhs, ref ok) == 0 ? 1 : 0,
            ND_COND => self.eval(nd.cond, ref ok) != 0 ? self.eval(nd.then, ref ok) : self.eval(nd.els, ref ok),
            ND_COMMA => { self.eval(nd.lhs, ref ok); self.eval(nd.rhs, ref ok) },
            ND_CAST => {
                let inner = self.nodes[nd.lhs];
                if self.isFlonum(inner.ty) && inner.kind == ND_NUM {
                    if self.types[nd.ty].kind == TY_BOOL { return inner.fval != 0.0 ? 1 : 0; }
                    return truncInt(i64(inner.fval), sz, isU);
                }
                let v = self.eval(nd.lhs, ref ok);
                if self.types[nd.ty].kind == TY_BOOL { return v != 0 ? 1 : 0; }
                if self.isInteger(nd.ty) { return truncInt(v, sz, isU); }
                v
            },
            ND_BUILTIN => {
                if nd.kids.len() != 1 { ok = false; return 0; }
                let v = self.eval(nd.kids[0], ref ok);
                match bitBuiltin(nd.name, v) {
                    Ok(r) => r,
                    Err(_) => { ok = false; 0 },
                }
            },
            _ => {
                ok = false;
                0
            },
        }
    }

    // sameQualType is sameType that also compares the const of the types
    // themselves and of what pointers point to: _Generic tells them apart.
    fn sameQualType(view self, int a, int b) : bool {
        let x = self.types[a];
        let y = self.types[b];
        if x.isConst != y.isConst { return false; }
        if x.kind == TY_PTR && y.kind == TY_PTR { return self.sameQualType(x.base, y.base); }
        self.sameType(a, b)
    }

    // sameScalar: the same Bismuth representation (ignores const and pointee types).
    fn sameRepr(view self, int a, int b) : bool {
        let x = self.types[a];
        let y = self.types[b];
        if x.kind == TY_PTR && y.kind == TY_PTR { return self.sameType(x.base, y.base) || (x.base == y.base); }
        if x.kind != y.kind { return false; }
        if x.kind == TY_STRUCT || x.kind == TY_UNION { return x.rec == y.rec; }
        x.isUnsigned == y.isUnsigned
    }
}

// bitBuiltin: GCC's builtin on the bits of the constant v, as a case label or
// an enumerator can have it. An error for another function, or for the leading
// or trailing zeros of 0, which C leaves open.
fn bitBuiltin(view str name, i64 v) : i64 ! str {
    let wide = name.endsWith("l");
    let u = wide ? core.bitcast<u64>(v) : core.bitcast<u64>(v) & 0xffffffff;
    let bits = wide ? 64 : 32;
    var ones = 0;
    var low = bits;         // the first bit that is set
    var high = -1;          // the last
    for i in 0..bits {
        if (u >> u64(i)) & 1 == 0 { continue; }
        ones += 1;
        low = min(low, i);
        high = i;
    }
    match name {
        "__builtin_ctz" | "__builtin_ctzl" | "__builtin_ctzll" => { if u != 0 { return low; } },
        "__builtin_clz" | "__builtin_clzl" | "__builtin_clzll" => { if u != 0 { return bits - 1 - high; } },
        "__builtin_ffs" | "__builtin_ffsl" | "__builtin_ffsll" => { return u == 0 ? 0 : low + 1; },
        "__builtin_popcount" | "__builtin_popcountl" | "__builtin_popcountll" => { return ones; },
        "__builtin_parity" | "__builtin_parityl" | "__builtin_parityll" => { return ones & 1; },
        _ => {},
    }
    return "not a constant";
}

// truncInt wraps v to an integer of size bytes.
fn truncInt(i64 v, int size, bool isUnsigned) : i64 {
    if size >= 8 { return v; }
    let bits = size * 8;
    let mask = (i64(1) << i64(bits)) - 1;
    var r = v & mask;
    if !isUnsigned && (r >> i64(bits - 1)) != 0 { r = r - (i64(1) << i64(bits)); }
    r
}
