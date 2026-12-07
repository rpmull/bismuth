// mrust.rsast: arena-indexed Rust syntax tree. Types, patterns, expressions
// (statements are expressions too) and items each live in their own list and
// refer to each other by index; -1 is "none".

// Type kinds
const TY_PATH = 1;      // path: segs, args (generic args of the last segment)
const TY_REF = 2;       // &T / &mut T: args[0], mutable
const TY_PTR = 3;       // *const T / *mut T
const TY_TUPLE = 4;     // (A, B); () when args is empty
const TY_ARRAY = 5;     // [T; N]: args[0], lenExpr
const TY_SLICE = 6;     // [T]
const TY_FN = 7;        // fn(A) -> R, Fn(A) -> R: args params, ret
const TY_NEVER = 8;     // !
const TY_INFER = 9;     // _
const TY_IMPL = 10;     // impl Trait: segs/args of the (first) trait
const TY_DYN = 11;      // dyn Trait

struct RType {
    int kind = 0;
    List<str> segs = List<str>();
    List<int> args = List<int>();
    bool mutable = false;
    int lenExpr = -1;
    int ret = -1;
}

// Pattern kinds
const PK_WILD = 1;
const PK_IDENT = 2;         // name; byRef, mutable; sub (x @ pat)
const PK_LIT = 3;           // expr
const PK_RANGE = 4;         // lo, hi (exprs, -1 when open), inclusive
const PK_TUPLE = 5;         // subs
const PK_TUPLE_STRUCT = 6;  // segs, subs
const PK_STRUCT = 7;        // segs, names, subs, hasRest
const PK_OR = 8;            // subs
const PK_REF = 9;           // &pat: subs[0]
const PK_REST = 10;         // ..
const PK_PATH = 11;         // segs (unit variant, const)
const PK_SLICE = 12;        // [a, b, rest @ ..]

struct Pat {
    int kind = 0;
    str name = "";
    List<str> segs = List<str>();
    List<int> subs = List<int>();
    List<str> names = List<str>();
    bool byRef = false;
    bool mutable = false;
    bool inclusive = false;
    bool hasRest = false;
    int sub = -1;
    int lo = -1;
    int hi = -1;
    int expr = -1;
}

// Expression kinds
const EK_INT = 1;          // text, suffix
const EK_FLOAT = 2;
const EK_STR = 3;
const EK_CHAR = 4;         // suffix "u8" for b'x'
const EK_BOOL = 5;
const EK_BYTE_STR = 6;
const EK_PATH = 7;         // segs, types (turbofish of the last segment)
const EK_UNARY = 8;        // op (- ! *), a
const EK_REF = 9;          // &a / &mut a (flag)
const EK_BINARY = 10;      // op, a, b
const EK_ASSIGN = 11;      // op ("=" or "+=" ...), a, b
const EK_CALL = 12;        // a (callee), list (args)
const EK_METHOD = 13;      // a (receiver), text (method), list (args), types (turbofish)
const EK_FIELD = 14;       // a, text (field name or tuple index)
const EK_INDEX = 15;       // a, b
const EK_STRUCT = 16;      // segs, names, list (values), b (base ..expr)
const EK_TUPLE = 17;       // list
const EK_ARRAY = 18;       // list
const EK_ARRAY_REPEAT = 19;// a (value), b (count)
const EK_RANGE = 20;       // a, b (-1 when open), flag (inclusive)
const EK_BLOCK = 21;       // list (statements), a (tail expr or -1), flag (unsafe)
const EK_IF = 22;          // a (cond), b (then block), c (else: block or if)
const EK_IF_LET = 23;      // pat, a (scrutinee), b (then), c (else)
const EK_WHILE = 24;       // a (cond), b (body), text (label)
const EK_WHILE_LET = 25;   // pat, a, b, text (label)
const EK_LOOP = 26;        // b (body), text (label)
const EK_FOR = 27;         // pat, a (iter), b (body), text (label)
const EK_MATCH = 28;       // a (scrutinee), list (arm indexes)
const EK_CLOSURE = 29;     // pats (params), types (param types, -1), ty (ret), a (body), flag (move)
const EK_RETURN = 30;      // a or -1
const EK_BREAK = 31;       // text (label), a (value)
const EK_CONTINUE = 32;    // text (label)
const EK_CAST = 33;        // a, ty
const EK_TRY = 34;         // a?
const EK_MACRO = 35;       // text (name), list (args), flag (vec![x; n] repeat), names (raw text when unparsed)
const EK_LET = 36;         // pat, ty, a (init), b (else block)
const EK_ITEM = 37;        // c (item index)
const EK_SEMI = 38;        // a (expression statement ended by `;`)
const EK_PAREN = 39;       // a
const EK_AWAIT = 40;       // a.await
const EK_RAW = 41;         // text: untranslatable source

struct Expr {
    int kind = 0;
    int line = 0;
    str text = "";
    str op = "";
    str suffix = "";
    List<str> segs = List<str>();
    List<str> names = List<str>();
    List<int> list = List<int>();
    List<int> pats = List<int>();
    List<int> types = List<int>();
    int a = -1;
    int b = -1;
    int c = -1;
    int ty = -1;
    int pat = -1;
    bool flag = false;
}

struct Arm {
    int pat = -1;
    int guard = -1;
    int body = -1;
}

// Item kinds
const IK_FN = 1;
const IK_STRUCT = 2;
const IK_ENUM = 3;
const IK_IMPL = 4;
const IK_TRAIT = 5;
const IK_CONST = 6;
const IK_STATIC = 7;
const IK_MOD = 8;
const IK_USE = 9;
const IK_TYPE = 10;
const IK_MACRO_RULES = 11;
const IK_OTHER = 12;

// fn receivers
const SELF_NONE = 0;
const SELF_VALUE = 1;     // self / mut self
const SELF_REF = 2;       // &self
const SELF_MUT = 3;       // &mut self

struct Param {
    int pat = -1;
    int ty = -1;
}

struct Generic {
    str name = "";
    List<str> bounds = List<str>();
    bool isLifetime = false;
    bool isConst = false;
}

struct Variant {
    str name = "";
    int kind = 0;               // 0 unit, 1 tuple, 2 struct
    List<str> fieldNames = List<str>();
    List<int> fieldTypes = List<int>();
    int disc = -1;
    str doc = "";
}

struct UseEntry {
    List<str> path = List<str>();   // full path; last segment is the name (or "*")
    str alias = "";
    bool glob = false;
}

struct Item {
    int kind = 0;
    str name = "";
    str doc = "";
    int line = 0;
    bool isPub = false;
    bool isTest = false;          // #[test] or #[cfg(test)]
    List<Generic> generics = List<Generic>();
    List<str> derives = List<str>();
    // fn
    List<Param> params = List<Param>();
    int selfKind = 0;
    bool selfMut = false;
    int ret = -1;
    int body = -1;
    bool isAsync = false;
    // struct / enum
    int structKind = 0;           // 0 named, 1 tuple, 2 unit
    List<str> fieldNames = List<str>();
    List<int> fieldTypes = List<int>();
    List<bool> fieldPub = List<bool>();
    List<Variant> variants = List<Variant>();
    // impl / trait / mod
    int selfTy = -1;
    List<str> traitSegs = List<str>();
    List<int> traitArgs = List<int>();
    List<int> items = List<int>();
    bool external = false;        // `mod foo;`
    str pathAttr = "";            // #[path = "..."]
    // const / static / type alias
    int ty = -1;
    int init = -1;
    // use
    List<UseEntry> uses = List<UseEntry>();
    str raw = "";
}

struct Ast {
    List<RType> types = List<RType>();
    List<Pat> pats = List<Pat>();
    List<Expr> exprs = List<Expr>();
    List<Arm> arms = List<Arm>();
    List<Item> items = List<Item>();
}

impl Ast {
    fn addType(ref self, RType t) : int {
        ref self.types.push(t);
        self.types.len() - 1
    }

    fn addPat(ref self, Pat p) : int {
        ref self.pats.push(p);
        self.pats.len() - 1
    }

    fn addExpr(ref self, Expr e) : int {
        ref self.exprs.push(e);
        self.exprs.len() - 1
    }

    fn addArm(ref self, Arm a) : int {
        ref self.arms.push(a);
        self.arms.len() - 1
    }

    fn addItem(ref self, Item it) : int {
        ref self.items.push(it);
        self.items.len() - 1
    }
}

// typeText renders a type back to Rust-like text (for notes and type keys).
fn typeText(view Ast ast, int id) : str {
    if id < 0 { return "_"; }
    let t = ast.types[id];
    match t.kind {
        TY_PATH => {
            var s = t.segs.join("::");
            if t.args.len() > 0 {
                var parts = List<str>();
                for a in t.args { ref parts.push(typeText(ast, a)); }
                s = "{s}<{parts.join(", ")}>";
            }
            s
        },
        TY_REF => t.mutable ? "&mut {typeText(ast, t.args[0])}" : "&{typeText(ast, t.args[0])}",
        TY_PTR => "*{typeText(ast, t.args[0])}",
        TY_TUPLE => {
            var parts = List<str>();
            for a in t.args { ref parts.push(typeText(ast, a)); }
            "({parts.join(", ")})"
        },
        TY_ARRAY => "[{typeText(ast, t.args[0])}; N]",
        TY_SLICE => "[{typeText(ast, t.args[0])}]",
        TY_FN => "fn(..)",
        TY_NEVER => "!",
        TY_INFER => "_",
        TY_IMPL => "impl {t.segs.join("::")}",
        TY_DYN => "dyn {t.segs.join("::")}",
        _ => "?",
    }
}
