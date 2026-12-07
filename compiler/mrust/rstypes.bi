// mrust.rstypes: canonical Rust type text and its Bismuth spelling.
//
// A canonical type is compact text with references stripped (`&T` and
// `&mut T` are `T`), `String`/`&str` as `str`, slices and arrays as `Vec<T>`,
// paths cut to their last segment and no spaces: `HashMap<str,Vec<i32>>`,
// `Option<Box<Expr>>`, `(i32,str)`, `fn(i32,i32)->bool`. Unknown is "".

import mrust.rsast as ast;

// canon turns a type node into canonical text. selfName replaces `Self`.
fn canon(view ast.Ast tree, int id, view str selfName) : str {
    if id < 0 { return ""; }
    let t = tree.types[id];
    match t.kind {
        ast.TY_PATH => {
            var name = t.segs[t.segs.len() - 1];
            if name == "Self" && selfName != "" { name = selfName; }
            if name == "String" || name == "str" || name == "OsString" || name == "PathBuf" || name == "Path" { return "str"; }
            if t.segs.len() >= 2 && t.segs[t.segs.len() - 2] == "fmt" && name == "Result" { return "fmt::Result"; }
            if t.args.len() == 0 {
                if name == "Result" { return "Result<(),str>"; }
                return name;
            }
            var parts = List<str>();
            for a in t.args { ref parts.push(canon(tree, a, selfName)); }
            if name == "Result" && parts.len() == 1 { ref parts.push("str"); }
            "{name}<{parts.join(",")}>"
        },
        ast.TY_REF => canon(tree, t.args[0], selfName),
        ast.TY_PTR => canon(tree, t.args[0], selfName),
        ast.TY_TUPLE => {
            var parts = List<str>();
            for a in t.args { ref parts.push(canon(tree, a, selfName)); }
            "({parts.join(",")})"
        },
        ast.TY_ARRAY => "Vec<{canon(tree, t.args[0], selfName)}>",
        ast.TY_SLICE => "Vec<{canon(tree, t.args[0], selfName)}>",
        ast.TY_FN => fnText(tree, t, selfName),
        ast.TY_NEVER => "!",
        ast.TY_INFER => "_",
        ast.TY_IMPL => {
            if t.segs.len() > 0 && (t.segs[t.segs.len() - 1] == "Fn" || t.segs[t.segs.len() - 1] == "FnMut" || t.segs[t.segs.len() - 1] == "FnOnce") { return fnText(tree, t, selfName); }
            if t.segs.len() > 0 && t.segs[t.segs.len() - 1] == "Iterator" && t.args.len() > 0 { return "Iter<{canon(tree, t.args[0], selfName)}>"; }
            t.segs.len() > 0 ? "impl {t.segs[t.segs.len() - 1]}" : ""
        },
        ast.TY_DYN => {
            if t.segs.len() > 0 && (t.segs[t.segs.len() - 1] == "Fn" || t.segs[t.segs.len() - 1] == "FnMut" || t.segs[t.segs.len() - 1] == "FnOnce") { return fnText(tree, t, selfName); }
            t.segs.len() > 0 ? "dyn {t.segs[t.segs.len() - 1]}" : ""
        },
        _ => "",
    }
}

fn fnText(view ast.Ast tree, view ast.RType t, view str selfName) : str {
    var parts = List<str>();
    for a in t.args { ref parts.push(canon(tree, a, selfName)); }
    let r = t.ret >= 0 ? canon(tree, t.ret, selfName) : "()";
    "fn({parts.join(",")})->{r}"
}

// isMutRef reports whether a parameter type is `&mut T`.
fn isMutRef(view ast.Ast tree, int id) : bool {
    if id < 0 { return false; }
    let t = tree.types[id];
    t.kind == ast.TY_REF && t.mutable
}

fn isRef(view ast.Ast tree, int id) : bool {
    if id < 0 { return false; }
    tree.types[id].kind == ast.TY_REF
}

// head is the part of a canonical type before its arguments: `Vec` of
// `Vec<i32>`, `()` of a tuple, `fn` of a function type.
fn head(view str t) : str {
    if t.startsWith("(") { return "()"; }
    if t.startsWith("fn(") { return "fn"; }
    let i = t.find("<");
    if i == null { return t; }
    t.sub(0, i)
}

// args splits the top-level arguments of a canonical type. For a function
// type the parameters come first and the result last.
fn args(view str t) : List<str> {
    var out = List<str>();
    var s = "";
    var close = "";
    if t.startsWith("fn(") {
        let arrow = t.rfind(")->");
        if arrow == null { return out; }
        let ps = splitTop(t.sub(3, arrow));
        for p in ps { ref out.push(p); }
        ref out.push(t.sub(arrow + 3, t.len()));
        return out;
    }
    if t.startsWith("(") {
        s = t.sub(1, t.len() - 1);
    } else {
        let i = t.find("<");
        if i == null || !t.endsWith(">") { return out; }
        s = t.sub(i + 1, t.len() - 1);
    }
    splitTop(s)
}

fn splitTop(view str s) : List<str> {
    var out = List<str>();
    if s == "" { return out; }
    var depth = 0;
    var start = 0;
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 60 || c == 40 { depth += 1; }
        if c == 62 || c == 41 {
            // `->` is not a closer
            if !(c == 62 && i > 0 && s.byteAt(i - 1) == 45) { depth -= 1; }
        }
        if c == 44 && depth == 0 {
            ref out.push(s.sub(start, i));
            start = i + 1;
        }
        i += 1;
    }
    ref out.push(s.sub(start, s.len()));
    out
}

fn arg(view str t, int i) : str {
    let a = args(t);
    i < a.len() ? a[i] : ""
}

fn isIntName(view str t) : bool {
    t == "i8" || t == "i16" || t == "i32" || t == "i64" || t == "i128" || t == "isize" || t == "u8" || t == "u16" || t == "u32" || t == "u64" || t == "u128" || t == "usize"
}

fn isFloatName(view str t) : bool { t == "f32" || t == "f64" }

fn isNumName(view str t) : bool { isIntName(t) || isFloatName(t) }

// isCopyPrim: a primitive Rust copies (no clone needed, passed by value).
fn isPrim(view str t) : bool { isNumName(t) || t == "bool" || t == "char" }

// intName maps a Rust integer type to Bismuth's: i32, i64, isize and usize
// are all `int`, the others keep their width.
fn intName(view str t) : str {
    if t == "i32" || t == "i64" || t == "isize" || t == "usize" || t == "i128" { return "int"; }
    if t == "u128" { return "u64"; }
    t
}

// iterElem gives the element type an iteration over `t` yields.
fn iterElem(view str t) : str {
    let h = head(t);
    if h == "Vec" || h == "VecDeque" || h == "HashSet" || h == "BTreeSet" || h == "Iter" || h == "Option" || h == "BinaryHeap" || h == "LinkedList" || h == "Receiver" { return arg(t, 0); }
    if h == "HashMap" || h == "BTreeMap" { return "({arg(t, 0)},{arg(t, 1)})"; }
    if h == "Range" { return arg(t, 0); }
    if t == "str" { return "char"; }
    if h == "Chars" { return "char"; }
    ""
}

fn tupleOf(view List<str> parts) : str { "({parts.join(",")})" }

// fnBound gives the function type a generic parameter is bounded by
// (`F: Fn(i32) -> i32` gives "fn(i32)->i32"), or "".
fn fnBound(view ast.Ast tree, view List<ast.Generic> gs, view str name, view str selfName) : str {
    for g in gs {
        if g.name != name { continue; }
        for b in g.bounds {
            if b.startsWith("Fn#") {
                let id = b.sub(3, b.len()).parseInt().or(-1);
                if id >= 0 { return canon(tree, id, selfName); }
            }
        }
    }
    ""
}
