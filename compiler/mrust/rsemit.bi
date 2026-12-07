// mrust.rsemit: writes one Rust module as a Bismuth module.
//
// Items map to Bismuth declarations (structs, enums with fields, impl
// blocks, traits used as `dyn` to a base struct with virtual methods, plain
// traits to duck-typed generics), statements and expressions to their
// Bismuth forms with a light type inference that decides `ref` at call
// sites, `List`/`Map`/`T?`/`T ! E` operations, Rust's float display and
// the like. Anything it can't translate is kept as a comment and noted.

import mrust.rsast as ast;
import mrust.rstypes as types;
import mrust.symbols as sy;
import mrust.fmtstr;

struct Local {
    str rname = "";
    str bname = "";
    str ty = "";
    bool mutable = false;
    int mode = 0;            // 0 owned, 1 view param, 2 ref param
    bool isIter = false;     // bound to an RsIter
}

struct LoopCtx {
    str label = "";
    str brk = "";            // flag variable set by `break 'label`
    str cont = "";           // flag variable set by `continue 'label`
    str result = "";         // variable receiving `break value`
    str resultTy = "";
    bool usedBrk = false;
    bool usedCont = false;
}

struct FnCtx {
    str ret = "()";
    str selfType = "";
    bool inFormat = false;   // inside a Display/Debug fmt body
    str fmtVar = "f";
    bool isMain = false;
    str name = "";
}

struct EmitResult {
    str source = "";
    List<str> notes = List<str>();
    List<str> helpers = List<str>();
}

// Expression context flags
const CX_NONE = 0;
const CX_RET = 1;            // the value is the function's result (tail / return)

// Ctx is what every module's emitter reads: the crate's modules and symbols.
struct Ctx {
    List<sy.ModUnit> mods;
    sy.Syms syms;
}

struct Em {
    Shared<Ctx> ctx;
    int cur = 0;
    int ti = 0;              // module whose tree the current code comes from
    str wantTy = "";         // the type the value being written should have
    List<str> liftedNames = List<str>();
    List<str> buf = List<str>();
    List<Local> locals = List<Local>();
    List<int> scopeMarks = List<int>();
    List<str> notes = List<str>();
    List<str> helpers = List<str>();
    Map<str, str> imports = Map<str, str>();     // bismuth module path -> alias
    List<str> stdImports = List<str>();
    FnCtx fc = FnCtx {};
    List<LoopCtx> loops = List<LoopCtx>();
    int tmp = 0;
    Map<str, int> nameUse = Map<str, int>();
    List<str> lifted = List<str>();
    bool projectMode = false;
    List<str> valueEnums = List<str>();          // enums needing value()
    Map<str, str> extraImpl = Map<str, str>();   // type -> extra methods text
    Map<str, str> rangeHint = Map<str, str>();   // "tree:expr" of a literal range -> its element type
    str implSelf = "";                           // `Self` of the generic impl being written (Stack<T>)
    bool typedLambda = false;                    // the next closure is stored: write its parameter types
    Map<str, str> assoc = Map<str, str>();       // associated types of the impl being written
}

fn newEm(Shared<Ctx> ctx, int cur, bool projectMode) : Em {
    Em { ctx: ctx, cur: cur, ti: cur, projectMode: projectMode }
}

// ---------------------------------------------------------------- tree access

impl Em {
    fn ex(view self, int id) : ast.Expr { self.ctx.mods[self.ti].tree.exprs[id] }
    fn pt(view self, int id) : ast.Pat { self.ctx.mods[self.ti].tree.pats[id] }
    fn ty(view self, int id) : ast.RType { self.ctx.mods[self.ti].tree.types[id] }
    fn item(view self, int id) : ast.Item { self.ctx.mods[self.ti].tree.items[id] }
    fn arm(view self, int id) : ast.Arm { self.ctx.mods[self.ti].tree.arms[id] }
    fn canon(view self, int tid) : str { types.canon(self.ctx.mods[self.ti].tree, tid, self.fc.selfType) }
    fn modKey(view self) : str { self.ctx.mods[self.cur].key }

    fn note(ref self, int line, view str msg) {
        let f = self.ctx.mods[self.ti].file;
        let n = "{f}:{line}: {msg}";
        if !self.notes.contains(n) { ref self.notes.push(n); }
    }

    fn line(ref self, view str s) { ref self.buf.push(s); }

    fn newTmp(ref self, view str base) : str {
        self.tmp += 1;
        "{base}{self.tmp}"
    }

    // helper returns the name to call a support helper by (which helpers
    // and std modules a module uses is read off its text at the end).
    fn helper(view self, view str h) : str { self.projectMode ? "rsrt.{h}" : h }

    // ------------------------------------------------------------ scopes

    fn pushScope(ref self) { ref self.scopeMarks.push(self.locals.len()); }

    fn popScope(ref self) {
        let m = ref self.scopeMarks.pop() ?? 0;
        ref self.locals.truncate(m);
    }

    fn lookup(view self, view str name) : Local? {
        var i = self.locals.len() - 1;
        while i >= 0 {
            if self.locals[i].rname == name { return self.locals[i]; }
            i -= 1;
        }
        null
    }

    // declare adds a local and returns its Bismuth name, renaming a shadow
    // in the same function (`x`, then `x2`).
    fn declare(ref self, view str rname, view str ty, bool mutable, int mode) : str {
        var bn = sy.camel(rname);
        if rname == "self" { bn = "self"; }
        let used = self.nameUse.get(bn) ?? 0;
        if used > 0 && self.lookup(rname) != null {
            var k = used + 1;
            while self.nameUse.has("{bn}{k}") { k += 1; }
            ref self.nameUse.set(bn, k);
            bn = "{bn}{k}";
        }
        ref self.nameUse.set(bn, (self.nameUse.get(bn) ?? 0) + 1);
        ref self.locals.push(Local { rname: rname, bname: bn, ty: ty, mutable: mutable, mode: mode });
        bn
    }

    // alias binds a Rust name to an arbitrary Bismuth expression (pattern
    // bindings used in guards).
    fn alias(ref self, view str rname, view str expr, view str ty) {
        ref self.locals.push(Local { rname: rname, bname: expr, ty: ty });
    }

    fn setLocalTy(ref self, view str rname, view str ty) {
        var i = self.locals.len() - 1;
        while i >= 0 {
            if self.locals[i].rname == rname {
                self.locals[i].ty = ty;
                return;
            }
            i -= 1;
        }
    }

    // ------------------------------------------------------------ buffers

    fn mark(view self) : int { self.buf.len() }

    // takeFrom removes the lines from mark on and returns them.
    fn takeFrom(ref self, int m) : List<str> {
        var out = List<str>();
        for i in m..self.buf.len() { ref out.push(self.buf[i]); }
        ref self.buf.truncate(m);
        out
    }

    fn joinBlock(view self, view List<str> lines) : str {
        if lines.len() == 0 { return "\{ \}"; }
        "\{\n{lines.join("\n")}\n\}"
    }
}

// ---------------------------------------------------------------- types

impl Em {
    fn typeDef(view self, view str name) : sy.TypeDef? { self.ctx.syms.types.get(name) }

    fn isUserEnum(view self, view str t) : bool {
        let d = self.ctx.syms.types.get(types.head(t));
        d != null && d.kind == sy.TK_ENUM
    }

    fn isUserStruct(view self, view str t) : bool {
        let d = self.ctx.syms.types.get(types.head(t));
        d != null && d.kind == sy.TK_STRUCT
    }

    fn isDynTrait(view self, view str t) : bool {
        let d = self.ctx.syms.types.get(types.head(t));
        d != null && d.kind == sy.TK_TRAIT && d.dynUsed
    }

    // resolveAlias follows `type X = Y;`
    fn resolveAlias(view self, view str t) : str {
        let d = self.ctx.syms.types.get(types.head(t));
        if d != null && d.kind == sy.TK_ALIAS && d.aliasOf != "" { return d.aliasOf; }
        t
    }

    // bty spells a canonical Rust type in Bismuth.
    fn bty(view self, view str t0) : str {
        let t = self.resolveAlias(t0);
        if t == "" || t == "_" { return "int"; }
        if types.isIntName(t) { return types.intName(t); }
        if t == "f64" || t == "f32" || t == "bool" || t == "char" || t == "str" { return t; }
        if t == "()" { return "void"; }
        if t == "!" { return "void"; }
        if t == "Ordering" { return "int"; }
        if t == "fmt::Result" { return "void"; }
        if t == "ParseIntError" || t == "ParseFloatError" || t == "ParseBoolError" || t == "ParseCharError" { return "ParseError"; }
        let h = types.head(t);
        let a = types.args(t);
        if h == "()" {
            var parts = List<str>();
            for x in a { ref parts.push(self.bty(x)); }
            return "({parts.join(", ")})";
        }
        if h == "fn" {
            var parts = List<str>();
            for i in 0..a.len() - 1 { ref parts.push(self.bty(a[i])); }
            let r = a.len() > 0 ? a[a.len() - 1] : "()";
            if r == "()" { return "fn({parts.join(", ")})"; }
            return "fn({parts.join(", ")}) : {self.bty(r)}";
        }
        if h == "Vec" || h == "LinkedList" { return "List<{self.bty(types.arg(t, 0))}>"; }
        if h == "VecDeque" {
            return "collections.Deque<{self.bty(types.arg(t, 0))}>";
        }
        if h == "HashMap" { return "Map<{self.bty(types.arg(t, 0))}, {self.bty(types.arg(t, 1))}>"; }
        if h == "BTreeMap" {
            return "collections.SortedMap<{self.bty(types.arg(t, 0))}, {self.bty(types.arg(t, 1))}>";
        }
        if h == "HashSet" {
            return "collections.Set<{self.bty(types.arg(t, 0))}>";
        }
        if h == "BTreeSet" {
            return "collections.SortedSet<{self.bty(types.arg(t, 0))}>";
        }
        if h == "BinaryHeap" {
            return "collections.PriorityQueue<{self.bty(types.arg(t, 0))}>";
        }
        if h == "Option" {
            let inner = self.bty(types.arg(t, 0));
            if inner.endsWith("?") { return inner; }
            return "{inner}?";
        }
        if h == "Result" {
            let ok = types.arg(t, 0);
            let er = types.arg(t, 1);
            return "{self.bty(ok)} ! {self.errTy(er)}";
        }
        if h == "Box" || h == "Rc" || h == "Arc" {
            let inner = self.resolveAlias(types.arg(t, 0));
            let ih = types.head(inner);
            if ih == "Mutex" || ih == "RwLock" { return self.bty(inner); }
            if ih == "RefCell" || ih == "Cell" { return "Shared<{self.bty(types.arg(inner, 0))}>"; }
            if ih == "AtomicUsize" || ih == "AtomicU64" || ih == "AtomicI64" || ih == "AtomicI32" || ih == "AtomicU32" || ih == "AtomicBool" { return self.bty(inner); }
            if inner == "str" { return "str"; }
            if types.head(inner) == "dyn Error" || inner == "dyn Error" { return "str"; }
            if inner.startsWith("dyn ") { return "Shared<{inner.sub(4, inner.len())}>"; }
            if inner.startsWith("fn(") { return self.bty(inner); }
            if self.isUserStruct(inner) { return "Shared<{self.bty(inner)}>"; }
            return "Shared<Boxed<{self.bty(inner)}>>";
        }
        if h == "RefCell" || h == "Cell" { return self.bty(types.arg(t, 0)); }
        if h == "Mutex" || h == "RwLock" { return "Mutex<{self.bty(types.arg(t, 0))}>"; }
        if h == "AtomicUsize" || h == "AtomicU64" || h == "AtomicI64" || h == "AtomicI32" || h == "AtomicIsize" { return "Atomic<int>"; }
        if h == "AtomicU32" { return "Atomic<u32>"; }
        if h == "AtomicBool" { return "Atomic<bool>"; }
        if h == "JoinHandle" { return "Task<{self.bty(types.arg(t, 0))}>"; }
        if h == "Sender" || h == "SyncSender" { return "Sender<{self.bty(types.arg(t, 0))}>"; }
        if h == "Receiver" { return "Chan<{self.bty(types.arg(t, 0))}>"; }
        if h == "Iter" { return "List<{self.bty(types.arg(t, 0))}>"; }
        if h == "Duration" { return "Duration"; }
        if t.startsWith("dyn ") { return t.sub(4, t.len()); }
        if t.startsWith("impl ") {
            let tn = t.sub(5, t.len());
            if tn == "Display" || tn == "Debug" || tn == "ToString" { return "str"; }
            return tn;
        }
        // user type, possibly generic
        let bn = sy.typeName(h);
        if a.len() == 0 { return bn; }
        var parts = List<str>();
        for x in a { ref parts.push(self.bty(x)); }
        "{bn}<{parts.join(", ")}>"
    }

    fn errTy(view self, view str e) : str {
        if e == "ParseIntError" || e == "ParseFloatError" || e == "ParseBoolError" || e == "ParseCharError" { return "ParseError"; }
        if e == "" || e == "str" || e == "dyn Error" || e == "Box<dyn Error>" || types.head(e) == "Box" || e == "io::Error" || e == "Error" { return "str"; }
        self.bty(e)
    }

    // zeroOf: a default value of a Bismuth-spelled Rust type.
    fn zeroOf(view self, view str t) : str {
        if types.isIntName(t) {
            let b = types.intName(t);
            return b == "int" ? "0" : "{b}(0)";
        }
        if t == "f64" { return "0.0"; }
        if t == "f32" { return "0.0f32"; }
        if t == "bool" { return "false"; }
        if t == "char" { return "'\\0'"; }
        if t == "str" { return "\"\""; }
        let h = types.head(t);
        if h == "Option" { return "null"; }
        if h == "Vec" || h == "HashMap" || h == "VecDeque" || h == "HashSet" || h == "BTreeMap" || h == "BTreeSet" { return "{self.bty(t)}()"; }
        if self.isUserStruct(t) { return "{self.bty(t)} \{\}"; }
        "{self.bty(t)}()"
    }
}

// ---------------------------------------------------------------- module

fn emitModule(Shared<Ctx> ctx, int cur, bool projectMode) : EmitResult {
    var em = newEm(ctx, cur, projectMode);
    let mods = ctx.mods;
    let body0 = ref em.emitItems(mods[cur].items);
    var code = StrBuf.new();
    ref code.write(body0);
    for l in em.lifted { ref code.write("\n\n{l}"); }
    let body = code.str();
    // the helpers and std modules the text uses
    let helpers = usedHelpers(body);
    var imps = List<str>();
    if body.contains("collections.") { ref imps.push("import std.collections;"); }
    if body.contains("os.exit(") || body.contains("os.args(") || body.contains("os.env(") { ref imps.push("import std.os;"); }
    if body.contains("fs.readText(") || body.contains("fs.write(") { ref imps.push("import std.io.fs;"); }
    for k, v in em.imports {
        let last = k.contains(".") ? k.sub(k.rfind(".")! + 1, k.len()) : k;
        if last == v {
            ref imps.push("import {k};");
        } else {
            ref imps.push("import {k} as {v};");
        }
    }
    if projectMode && helpers.len() > 0 { ref imps.push("import rsrt;"); }
    if !projectMode && helperSource(helpers, true).contains("collections.") && !imps.contains("import std.collections;") { ref imps.push("import std.collections;"); }
    var b = StrBuf.new();
    ref b.write("// Transpiled from Rust ({mods[cur].file}) by bic rs2bi.\n\n");
    let sorted = imps.sorted();
    for i in sorted { ref b.write("{i}\n"); }
    if sorted.len() > 0 { ref b.write("\n"); }
    ref b.write(body);
    ref b.write("\n");
    if !projectMode && helpers.len() > 0 {
        ref b.write("\n// ---- rs2bi support\n\n");
        ref b.write(helperSource(helpers, true));
    }
    EmitResult { source: reindent(b.str()), notes: em.notes, helpers: helpers }
}

const ALL_HELPERS = ["Boxed", "rsF64", "rsF64Debug", "rsOpt", "rsOptList", "rsRange", "rsRepeat", "rsWords", "rsChars", "rsCharIndices", "rsCollectStr", "rsEnumerate", "rsZip", "rsTake", "rsSkip", "rsStepBy", "rsChain", "rsTakeWhile", "rsSkipWhile", "rsFlatten", "rsFilterMap", "rsWindows", "rsChunks", "rsCmp", "rsThen", "rsMaxBy", "rsMinBy", "rsMaxByKey", "rsMinByKey", "rsSwap", "rsNext", "rsParseErrMsg", "rsPad", "rsCheckedI64", "rsCheckedU64", "rsBinarySearch", "rsTrimBy", "rsTrimStr", "rsToSortedMap", "rsToSortedSet", "rsDedup", "rsCollectChan", "rsToDigit", "rsFromDigit", "rsIsPunct", "rsMap", "rsAndThen", "rsFilterOpt", "rsOkOr", "rsEntries", "rsToMap", "rsToSet", "rsSplitOnce", "rsStripPrefix", "rsStripSuffix", "rsSignum", "rsCountOnes", "rsParseBool", "rsParseChar", "rsParseStr", "rsParseF32", "rsParseU8", "rsParseU16", "rsParseU32", "rsParseU64", "rsParseI8", "rsParseI16", "rsSin", "rsCos", "rsTan", "rsAsin", "rsAcos", "rsAtan", "rsAtan2", "rsToRadians", "rsToDegrees", "rsFract", "rsHypot"];

// usedHelpers lists the support helpers a module's text calls.
fn usedHelpers(view str body) : List<str> {
    var out = List<str>();
    for h in ALL_HELPERS {
        if body.contains("{h}(") || body.contains("{h}<") { ref out.push(h); }
    }
    out
}

impl Em {
    fn emitItems(ref self, view List<int> items) : str {
        var parts = List<str>();
        for ix in items {
            let it = self.item(ix);
            if it.isTest { continue; }
            let s = ref self.emitItem(ix);
            if s != "" { ref parts.push(s); }
        }
        parts.join("\n\n")
    }

    fn docComment(view self, view str doc) : str {
        if doc == "" { return ""; }
        var b = StrBuf.new();
        for l in doc.trimEnd().lines() { ref b.write("// {l}\n"); }
        b.str()
    }

    fn emitItem(ref self, int ix) : str {
        let it = self.item(ix);
        let doc = self.docComment(it.doc);
        match it.kind {
            ast.IK_FN => "{doc}{ref self.emitFn(ix, "", false, false)}",
            ast.IK_STRUCT => "{doc}{ref self.emitStruct(ix)}",
            ast.IK_ENUM => "{doc}{ref self.emitEnum(ix)}",
            ast.IK_IMPL => ref self.emitImpl(ix),
            ast.IK_TRAIT => "{doc}{ref self.emitTrait(ix)}",
            ast.IK_CONST | ast.IK_STATIC => "{doc}{ref self.emitConst(ix)}",
            ast.IK_MOD => {
                if it.external { return ""; }
                ref self.note(it.line, "inline module `{it.name}` flattened into its parent");
                ref self.emitItems(it.items)
            },
            ast.IK_USE => "",
            ast.IK_TYPE => {
                let t = self.canon(it.ty);
                "type {it.name} = {self.bty(t)};"
            },
            ast.IK_MACRO_RULES => {
                ref self.note(it.line, "macro_rules! {it.name} is not translated");
                "// macro_rules! {it.name} (not translated)"
            },
            _ => {
                if it.raw != "" {
                    ref self.note(it.line, "item `{it.raw.sub(0, min(it.raw.len(), 40))}` is not translated");
                    return "// {it.raw.replace("\n", " ")}";
                }
                ""
            },
        }
    }

    fn emitConst(ref self, int ix) : str {
        let it = self.item(ix);
        let t = self.canon(it.ty);
        self.fc = FnCtx {};
        let v = ref self.emitExpr(it.init, t, CX_NONE);
        if it.kind == ast.IK_STATIC {
            ref self.note(it.line, "static {it.name} became a const; a `static mut` needs a Mutex or Atomic");
        }
        let bt = self.bty(t);
        if t == "str" || types.isPrim(t) { return "const {bt} {sy.constName(it.name)} = {v};"; }
        "const {bt} {sy.constName(it.name)} = {v};"
    }

    fn genericList(view self, view List<ast.Generic> gs) : str {
        var names = List<str>();
        for g in gs {
            if g.isLifetime || g.isConst { continue; }
            var isFn = false;
            for bd in g.bounds {
                if bd.startsWith("Fn#") { isFn = true; }
            }
            if isFn { continue; }
            var b = "";
            for bd in g.bounds {
                if bd == "Ord" || bd == "PartialOrd" { b = ": Ord"; }
            }
            ref names.push("{g.name}{b}");
        }
        names.len() == 0 ? "" : "<{names.join(", ")}>"
    }

    fn emitStruct(ref self, int ix) : str {
        let it = self.item(ix);
        let td = self.ctx.syms.types.get(it.name) ?? sy.TypeDef {};
        let isDefault = it.derives.contains("Default");
        var b = StrBuf.new();
        let base = td.base != "" ? " : {td.base}" : "";
        ref b.write("struct {sy.typeName(it.name)}{self.genericList(it.generics)}{base} \{\n");
        for i in 0..it.fieldNames.len() {
            let ft = td.fieldTypes[i];
            let bt = self.bty(ft);
            var dflt = "";
            if isDefault { dflt = " = {self.zeroOf(ft)}"; }
            else if types.head(ft) == "Option" { dflt = " = null"; }
            ref b.write("    {bt} {sy.camel(it.fieldNames[i])}{dflt};\n");
        }
        ref b.write("\}");
        var extras = List<str>();
        if isDefault { ref extras.push("    fn default() : {sy.typeName(it.name)} \{ {sy.typeName(it.name)} \{\} \}"); }
        if (it.derives.contains("PartialOrd") || it.derives.contains("Ord")) && it.fieldNames.len() > 0 {
            var body = StrBuf.new();
            ref body.write("    fn opCmp(view self, view {sy.typeName(it.name)} o) : int \{\n");
            for f in it.fieldNames {
                let fnm = sy.camel(f);
                ref body.write("        if self.{fnm} < o.{fnm} \{ return -1; \}\n        if self.{fnm} > o.{fnm} \{ return 1; \}\n");
            }
            ref body.write("        0\n    \}");
            ref extras.push(body.str());
        }
        if td.hasDisplay && it.derives.contains("Debug") {
            // the Display impl's format handles `{:?}` too: write the debug form here
            ref self.debugStructHook(it.name, td);
        }
        if extras.len() > 0 { ref b.write("\n\nimpl {sy.typeName(it.name)} \{\n{extras.join("\n")}\n\}"); }
        b.str()
    }

    fn debugStructHook(ref self, view str name, view sy.TypeDef td) {
        // recorded for the Display impl to use
    }

    fn emitEnum(ref self, int ix) : str {
        let it = self.item(ix);
        let td = self.ctx.syms.types.get(it.name) ?? sy.TypeDef {};
        var b = StrBuf.new();
        let tn = sy.typeName(it.name);
        ref b.write("enum {tn}{self.genericList(it.generics)} \{\n");
        var hasDisc = false;
        var allUnit = true;
        for vi in 0..it.variants.len() {
            let v = it.variants[vi];
            let vd = td.variants[vi];
            if v.disc >= 0 { hasDisc = true; }
            if v.doc != "" { ref b.write(self.docComment(v.doc)); }
            if v.kind == 0 {
                ref b.write("    {v.name},\n");
                continue;
            }
            allUnit = false;
            var fs = List<str>();
            for i in 0..vd.fieldTypes.len() {
                let fnm = v.kind == 2 ? sy.camel(vd.fieldNames[i]) : "v{i}";
                ref fs.push("{self.bty(vd.fieldTypes[i])} {fnm}");
            }
            ref b.write("    {v.name}({fs.join(", ")}),\n");
            if v.kind == 2 { ref self.note(v.disc >= 0 ? it.line : it.line, "enum {it.name}: struct variant {v.name} became positional ({vd.fieldNames.join(", ")})"); }
        }
        ref b.write("\}");
        var methods = List<str>();
        if hasDisc || allUnit && it.derives.contains("PartialOrd") {
            var mb = StrBuf.new();
            ref mb.write("    fn value(view self) : int \{\n        match self \{\n");
            var next = 0;
            for v in it.variants {
                var val = "{next}";
                if v.disc >= 0 {
                    self.fc = FnCtx {};
                    val = ref self.emitExpr(v.disc, "i64", CX_NONE);
                    let n = val.parseInt();
                    if n.isOk() { next = n.or(0); }
                }
                ref mb.write("            {v.name} => {val},\n");
                next += 1;
            }
            ref mb.write("        \}\n    \}");
            ref methods.push(mb.str());
            if !self.valueEnums.contains(it.name) { ref self.valueEnums.push(it.name); }
        }
        if allUnit && (it.derives.contains("PartialOrd") || it.derives.contains("Ord")) {
            ref methods.push("    fn opCmp(view self, view {tn} o) : int \{ self.value() - o.value() \}");
        }
        // Rust's Debug of a variant with data: `Num(2.0)`, `Bin \{ op: '+', .. \}`
        if !allUnit && it.derives.contains("Debug") && !td.hasDisplay {
            ref methods.push(ref self.enumDebug(it, td, false));
        }
        if methods.len() > 0 { ref b.write("\n\nimpl {tn} \{\n{methods.join("\n\n")}\n\}"); }
        b.str()
    }

    // enumDebug writes a format method printing Rust's Debug form of an
    // enum. With display, it only writes the match (for a Display impl's
    // `spec == "?"` branch).
    fn enumDebug(ref self, view ast.Item it, view sy.TypeDef td, bool onlyMatch) : str {
        var b = StrBuf.new();
        if !onlyMatch { ref b.write("    fn format(view self, ref StrBuf b, str spec) \{\n"); }
        ref b.write("        match self \{\n");
        for vi in 0..it.variants.len() {
            let v = it.variants[vi];
            let vd = td.variants[vi];
            if v.kind == 0 {
                ref b.write("            {v.name} => ref b.write(\"{v.name}\"),\n");
                continue;
            }
            var binds = List<str>();
            var shows = List<str>();
            for i in 0..vd.fieldTypes.len() {
                let fnm = v.kind == 2 ? sy.camel(vd.fieldNames[i]) : "v{i}";
                ref binds.push(fnm);
                let ft = vd.fieldTypes[i];
                var shown = "\{{fnm}:?\}";
                if types.head(ft) == "Box" && !self.isUserStruct(types.arg(ft, 0)) { shown = "\{{fnm}.v:?\}"; }
                if types.head(ft) == "Option" { shown = "\{{self.helper("rsOpt")}({fnm})\}"; }
                if v.kind == 2 {
                    ref shows.push("{vd.fieldNames[i]}: {shown}");
                } else {
                    ref shows.push(shown);
                }
            }
            let text = v.kind == 2 ? "{v.name} \\\{ {shows.join(", ")} \\\}" : "{v.name}({shows.join(", ")})";
            ref b.write("            {v.name}({binds.join(", ")}) => ref b.write(\"{text}\"),\n");
        }
        ref b.write("        \}\n");
        if !onlyMatch { ref b.write("    \}"); }
        b.str()
    }

    fn emitTrait(ref self, int ix) : str {
        let it = self.item(ix);
        let td = self.ctx.syms.types.get(it.name) ?? sy.TypeDef {};
        if !td.dynUsed {
            // static dispatch: implementing types carry the methods (defaults copied in)
            var names = List<str>();
            for sub in it.items {
                let f = self.item(sub);
                if f.kind == ast.IK_FN { ref names.push(sy.camel(f.name)); }
            }
            return "// trait {it.name}: implemented by {(self.ctx.syms.traitImpls.get(it.name) ?? List<str>()).join(", ")} ({names.join(", ")})";
        }
        var b = StrBuf.new();
        ref b.write("struct {it.name} \{\n");
        for sub in it.items {
            let f = self.item(sub);
            if f.kind != ast.IK_FN { continue; }
            if f.generics.len() > 0 { ref self.note(f.line, "trait {it.name}: generic method {f.name} can't be virtual"); }
            let text = ref self.emitFn(sub, it.name, true, f.body < 0);
            ref b.write("    virtual {text.replace("\n", "\n    ")}\n");
        }
        ref b.write("\}");
        b.str()
    }

    fn emitImpl(ref self, int ix) : str {
        let it = self.item(ix);
        let tn = sy.selfTypeName(self.ctx.mods[self.ti].tree, it.selfTy);
        let trait = it.traitSegs.len() > 0 ? it.traitSegs[it.traitSegs.len() - 1] : "";
        let td = self.ctx.syms.types.get(tn);
        var methods = List<str>();
        let btn = sy.typeName(tn);
        var gl = self.genericList(it.generics);
        var selfTyText = btn;
        self.implSelf = "";
        self.assoc = Map<str, str>();
        for sub in it.items {
            let f = self.item(sub);
            if f.kind == ast.IK_TYPE && f.ty >= 0 { ref self.assoc.set(f.name, self.canon(f.ty)); }
        }
        if it.selfTy >= 0 {
            let st = self.canon(it.selfTy);
            if types.args(st).len() > 0 {
                selfTyText = self.bty(st);
                self.implSelf = st;
            }
        }
        if trait == "Display" || trait == "Debug" {
            return ref self.emitFormatImpl(ix, tn, trait);
        }
        if trait == "Error" || trait == "Clone" || trait == "Copy" || trait == "Eq" || trait == "Hash" || trait == "Send" || trait == "Sync" {
            if it.items.len() > 0 && trait != "Clone" { ref self.note(it.line, "impl {trait} for {tn} dropped"); }
            return "";
        }
        if trait == "PartialEq" {
            ref self.note(it.line, "impl PartialEq for {tn} dropped: Bismuth generates == from the fields");
            return "";
        }
        for sub in it.items {
            let f = self.item(sub);
            if f.kind == ast.IK_FN {
                var text = ref self.emitFnAs(sub, tn, trait);
                ref methods.push("    {text.replace("\n", "\n    ")}");
            } else if f.kind == ast.IK_CONST {
                let t = self.canon(f.ty);
                self.fc = FnCtx { selfType: tn };
                let v = ref self.emitExpr(f.init, t, CX_NONE);
                ref methods.push("    fn {sy.camel(f.name.toAsciiLower())}() : {self.bty(t)} \{ {v} \}");
                ref self.note(f.line, "associated const {tn}::{f.name} became a static function {sy.camel(f.name.toAsciiLower())}()");
            } else if f.kind == ast.IK_TYPE {
                // associated type: dropped
            }
        }
        // trait default methods the impl doesn't override (static dispatch)
        if trait != "" {
            let tdef = self.ctx.syms.types.get(trait);
            if tdef != null && tdef.kind == sy.TK_TRAIT && !tdef.dynUsed {
                ref self.copyDefaults(trait, tn, it.items, ref methods);
            }
        }
        if methods.len() == 0 { return ""; }
        "impl{gl} {selfTyText} \{\n{methods.join("\n\n")}\n\}"
    }

    // copyDefaults emits the trait's default methods that the impl lacks.
    fn copyDefaults(ref self, view str trait, view str tn, view List<int> implItems, ref List<str> methods) {
        var have = List<str>();
        for sub in implItems {
            let f = self.item(sub);
            if f.kind == ast.IK_FN { ref have.push(f.name); }
        }
        // find the trait's module and item
        for mi in 0..self.ctx.mods.len() {
            for tix in self.ctx.mods[mi].items {
                let ti = self.ctx.mods[mi].tree.items[tix];
                if ti.kind != ast.IK_TRAIT || ti.name != trait { continue; }
                let saveTi = self.ti;
                self.ti = mi;
                for sub in ti.items {
                    let f = self.item(sub);
                    if f.kind != ast.IK_FN || f.body < 0 || have.contains(f.name) { continue; }
                    let text = ref self.emitFnAs(sub, tn, trait);
                    ref methods.push("    {text.replace("\n", "\n    ")}");
                    if mi != self.cur { ref self.useModuleOf(self.ctx.mods[mi].key); }
                }
                self.ti = saveTi;
            }
        }
    }

    // emitFnAs emits a method of type tn, mapping operator traits to Bismuth's operator methods.
    fn emitFnAs(ref self, int sub, view str tn, view str trait) : str {
        let f = self.item(sub);
        var rename = "";
        if trait == "Add" && f.name == "add" { rename = "opAdd"; }
        if trait == "Sub" && f.name == "sub" { rename = "opSub"; }
        if trait == "Mul" && f.name == "mul" { rename = "opMul"; }
        if trait == "Div" && f.name == "div" { rename = "opDiv"; }
        if trait == "Rem" && f.name == "rem" { rename = "opMod"; }
        if trait == "Neg" && f.name == "neg" { rename = "opNeg"; }
        if (trait == "Ord" || trait == "PartialOrd") && (f.name == "cmp" || f.name == "partial_cmp") {
            if trait == "PartialOrd" && self.ctx.syms.traitImpls.get("Ord") != null && (self.ctx.syms.traitImpls.get("Ord") ?? List<str>()).contains(tn) { return "// partial_cmp: see opCmp"; }
            rename = "opCmp";
        }
        if trait == "From" && f.name == "from" && f.params.len() == 1 { rename = self.fromName(types.canon(self.ctx.mods[self.ti].tree, f.params[0].ty, tn)); }
        if trait == "Iterator" && f.name == "next" { rename = "next"; }
        if trait == "Drop" && f.name == "drop" { rename = "drop"; }
        if trait == "FromStr" && f.name == "from_str" { rename = "fromStr"; }
        if trait == "Default" && f.name == "default" { rename = "default"; }
        ref self.emitFnNamed(sub, tn, rename, false, false)
    }

    // emitFormatImpl turns `impl Display/Debug for T` into Bismuth's format method.
    fn emitFormatImpl(ref self, int ix, view str tn, view str trait) : str {
        let it = self.item(ix);
        let td = self.ctx.syms.types.get(tn) ?? sy.TypeDef {};
        // Display alongside derive(Debug): the Debug form handles spec "?"
        if trait == "Debug" && td.hasDisplay {
            ref self.note(it.line, "impl Debug for {tn} dropped: its Display impl writes the format method");
            return "";
        }
        var fnIx = -1;
        for sub in it.items {
            if self.item(sub).kind == ast.IK_FN { fnIx = sub; }
        }
        if fnIx < 0 { return ""; }
        let f = self.item(fnIx);
        let saveFc = self.fc;
        self.fc = FnCtx { selfType: tn, inFormat: true, ret: "()", name: "format" };
        if f.params.len() > 0 { self.fc.fmtVar = sy.patName(self.ctx.mods[self.ti].tree, f.params[0].pat); }
        self.nameUse = Map<str, int>();
        ref self.pushScope();
        ref self.declare("self", tn, false, 1);
        ref self.alias(self.fc.fmtVar, "b", "Formatter");
        let m = self.mark();
        ref self.emitBodyStmts(f.body);
        let lines = ref self.takeFrom(m);
        ref self.popScope();
        self.fc = saveFc;
        var b = StrBuf.new();
        ref b.write("impl {sy.typeName(tn)} \{\n    fn format(view self, ref StrBuf b, str spec) \{\n");
        if trait == "Display" && td.derives.contains("Debug") {
            // `{:?}` keeps Rust's derived Debug form
            ref b.write("        if spec == \"?\" \{\n");
            ref b.write(ref self.debugBody(tn, td));
            ref b.write("            return;\n        \}\n");
        }
        for l in lines { ref b.write("        {l}\n"); }
        ref b.write("    \}\n\}");
        b.str()
    }

    fn debugBody(ref self, view str tn, view sy.TypeDef td) : str {
        if td.kind == sy.TK_ENUM {
            // find the enum item
            for mi in 0..self.ctx.mods.len() {
                for tix in self.ctx.mods[mi].items {
                    let ei = self.ctx.mods[mi].tree.items[tix];
                    if ei.kind == ast.IK_ENUM && ei.name == tn {
                        return ref self.enumDebug(ei, td, true);
                    }
                }
            }
            return "";
        }
        var shows = List<str>();
        for i in 0..td.fieldNames.len() {
            let fnm = sy.camel(td.fieldNames[i]);
            ref shows.push("{td.fieldNames[i]}: \{self.{fnm}:?\}");
        }
        "            ref b.write(\"{tn} \\\{ {shows.join(", ")} \\\}\");\n"
    }
}

// ---------------------------------------------------------------- functions

impl Em {
    fn emitFn(ref self, int ix, view str owner, bool isVirtual, bool required) : str {
        ref self.emitFnNamed(ix, owner, "", isVirtual, required)
    }

    fn paramText(ref self, view str ty, int mode, view str name, bool mutable) : str {
        let bt = self.bty(ty);
        if mode == 2 { return "ref {bt} {name}"; }
        if mode == 1 {
            if types.isPrim(ty) || bt == "str" || ty.startsWith("fn(") || types.head(ty) == "Box" || types.head(ty) == "Rc" || types.head(ty) == "Arc" { return "{bt} {name}"; }
            return "view {bt} {name}";
        }
        "{bt} {name}"
    }

    fn emitFnNamed(ref self, int ix, view str owner, view str rename, bool isVirtual, bool required) : str {
        let it = self.item(ix);
        let saveFc = self.fc;
        let saveLoops = self.loops;
        let saveNames = self.nameUse;
        self.loops = List<LoopCtx>();
        self.nameUse = Map<str, int>();
        let selfName = self.implSelf != "" && types.head(self.implSelf) == owner ? "{self.implSelf}" : owner;
        let ret = it.ret >= 0 ? self.substAssoc(types.canon(self.ctx.mods[self.ti].tree, it.ret, selfName)) : "()";
        self.fc = FnCtx { ret: ret, selfType: owner, isMain: owner == "" && it.name == "main", name: it.name };
        ref self.pushScope();
        var params = List<str>();
        if it.selfKind == ast.SELF_REF { ref params.push("view self"); }
        if it.selfKind == ast.SELF_MUT { ref params.push("ref self"); }
        if it.selfKind == ast.SELF_VALUE { ref params.push("self"); }
        if it.selfKind != ast.SELF_NONE {
            ref self.declare("self", owner, it.selfKind == ast.SELF_MUT || it.selfMut, it.selfKind == ast.SELF_REF ? 1 : (it.selfKind == ast.SELF_MUT ? 2 : 0));
        }
        var destructure = List<str>();
        var pi = 0;
        // impl Trait arguments become generic parameters
        var extraGenerics = List<str>();
        for p in it.params {
            var pty = self.substAssoc(types.canon(self.ctx.mods[self.ti].tree, p.ty, selfName));
            let fb = types.fnBound(self.ctx.mods[self.ti].tree, it.generics, pty, owner);
            if fb != "" { pty = fb; }
            let mode = sy.modeOf(self.ctx.mods[self.ti].tree, p.ty);
            let pp = self.pt(p.pat);
            var useTy = pty;
            if pty.startsWith("impl ") {
                let g = "T{extraGenerics.len()}";
                ref extraGenerics.push(g);
                useTy = g;
            }
            if pp.kind == ast.PK_IDENT || (pp.kind == ast.PK_REF && pp.subs.len() > 0 && self.pt(pp.subs[0]).kind == ast.PK_IDENT) {
                let nm = sy.patName(self.ctx.mods[self.ti].tree, p.pat);
                let bn = ref self.declare(nm, useTy, pp.mutable, mode);
                ref params.push(ref self.paramText(useTy, mode, bn, pp.mutable));
            } else if pp.kind == ast.PK_WILD {
                ref params.push(ref self.paramText(useTy, mode, "unused{pi}", false));
            } else {
                let pn = "p{pi}";
                ref params.push(ref self.paramText(useTy, mode, pn, false));
                ref destructure.push(pn);
                ref destructure.push("{p.pat}");
                ref destructure.push(useTy);
            }
            pi += 1;
        }
        var name = rename != "" ? rename : sy.camel(it.name);
        if owner == "" && it.name == "main" { name = "main"; }
        var gl = self.genericList(it.generics);
        if extraGenerics.len() > 0 {
            let inner = gl == "" ? extraGenerics.join(", ") : "{gl.sub(1, gl.len() - 1)}, {extraGenerics.join(", ")}";
            gl = "<{inner}>";
        }
        var retText = "";
        if ret != "()" && ret != "!" {
            if self.fc.isMain && types.head(ret) == "Result" {
                retText = " : void ! {self.errTy(types.arg(ret, 1))}";
            } else {
                retText = " : {self.bty(ret)}";
            }
        }
        if it.isAsync { name = "async fn {name}"; } else { name = "fn {name}"; }
        if required || it.body < 0 {
            ref self.popScope();
            self.fc = saveFc;
            self.loops = saveLoops;
            self.nameUse = saveNames;
            return "{name}{gl}({params.join(", ")}){retText};";
        }
        let m = self.mark();
        var k = 0;
        while k + 2 < destructure.len() + 1 && k < destructure.len() {
            let pid = destructure[k + 1].parseInt().or(-1);
            ref self.bindPatStmt(pid, destructure[k], destructure[k + 2], false);
            k += 3;
        }
        ref self.emitBodyStmts(it.body);
        let lines = ref self.takeFrom(m);
        ref self.popScope();
        self.fc = saveFc;
        self.loops = saveLoops;
        self.nameUse = saveNames;
        var b = StrBuf.new();
        let doc = self.docComment(it.doc);
        ref b.write("{doc}{name}{gl}({params.join(", ")}){retText} \{\n");
        for l in lines { ref b.write("    {l}\n"); }
        ref b.write("\}");
        b.str()
    }

    // emitBodyStmts emits a function body: its statements, then the tail as
    // the function's result.
    fn emitBodyStmts(ref self, int blockId) {
        if blockId < 0 { return; }
        let blk = self.ex(blockId);
        let r = self.fc.ret;
        var mode = M_VALUE;
        if self.unitRet() {
            mode = M_STMT;
        } else if blk.a >= 0 && types.head(r) == "Result" {
            let k = self.ex(blk.a).kind;
            if k == ast.EK_IF || k == ast.EK_IF_LET || k == ast.EK_MATCH || k == ast.EK_BLOCK { mode = M_RET; }
        }
        ref self.emitBlock(blockId, mode);
    }

    // unitRet: the function returns nothing (or `Result<(), E>`, whose
    // success carries nothing).
    fn unitRet(view self) : bool {
        let r = self.fc.ret;
        if r == "()" || r == "fmt::Result" || r == "!" || r == "" { return true; }
        types.head(r) == "Result" && types.arg(r, 0) == "()"
    }

    fn isRetResult(view self) : bool { types.head(self.fc.ret) == "Result" }

    fn callName(view self, int callee) : str {
        if callee < 0 { return ""; }
        let c = self.ex(callee);
        if c.kind == ast.EK_PATH && c.segs.len() > 0 { return c.segs[c.segs.len() - 1]; }
        ""
    }

    fn isOkUnit(view self, int e) : bool {
        let x = self.ex(e);
        if x.kind == ast.EK_CALL && self.callName(x.a) == "Ok" && x.list.len() == 1 {
            let a = self.ex(x.list[0]);
            return a.kind == ast.EK_TUPLE && a.list.len() == 0;
        }
        false
    }
}

// ---------------------------------------------------------------- statements

const M_STMT = 0;     // a block run for its effects
const M_VALUE = 1;    // a block whose tail is its value
const M_RET = 2;      // a block whose tail is returned

fn isBlockLike(int k) : bool {
    k == ast.EK_IF || k == ast.EK_IF_LET || k == ast.EK_MATCH || k == ast.EK_BLOCK || k == ast.EK_LOOP || k == ast.EK_WHILE || k == ast.EK_WHILE_LET || k == ast.EK_FOR
}

impl Em {
    // emitBlock writes a block's statements and tail in a scope of its own.
    fn emitBlock(ref self, int blk, int mode) {
        if blk < 0 {
            if mode == M_VALUE { ref self.line("unreachable()"); }
            return;
        }
        let b = self.ex(blk);
        if b.kind != ast.EK_BLOCK {
            ref self.pushScope();
            ref self.emitTail(blk, mode);
            ref self.popScope();
            return;
        }
        ref self.pushScope();
        ref self.emitStmtList(b.list, b.a, mode);
        ref self.popScope();
    }

    fn emitStmtList(ref self, view List<int> stmts, int tail, int mode) {
        var i = 0;
        while i < stmts.len() {
            let n = ref self.emitStmtAt(stmts, i, tail, mode);
            if n < 0 { return; }
            i += n;
        }
        if tail >= 0 { ref self.emitTail(tail, mode); }
    }

    // emitStmtAt writes stmts[i] and says how many statements it used, or
    // -1 when it wrote the rest of the block, tail included.
    fn emitStmtAt(ref self, view List<int> stmts, int i, int tail, int mode) : int {
        let s = stmts[i];
        let x = self.ex(s);
        if x.kind == ast.EK_LET {
            let init = x.a >= 0 ? self.ex(x.a) : ast.Expr {};
            let pp = self.pt(x.pat);
            // let (tx, rx) = mpsc::channel();
            if x.a >= 0 && init.kind == ast.EK_CALL && self.callName(init.a) == "channel" || x.a >= 0 && init.kind == ast.EK_CALL && self.callName(init.a) == "sync_channel" {
                return ref self.emitChannel(stmts, i, x);
            }
            // let mut n = m.lock().unwrap();  -> m.lock(n => { rest });
            if pp.kind == ast.PK_IDENT && x.a >= 0 && self.isLockGuard(x.a) {
                let m = self.ex(self.ex(x.a).a).a;
                let mt = self.typeOf(m);
                let mx = ref self.emitExpr(m, "", CX_NONE);
                ref self.pushScope();
                let bn = ref self.declare(pp.name, types.arg(self.stripShared(mt), 0), true, 2);
                ref self.line("{mx}.lock({bn} => \{");
                var rest = List<int>();
                for k in i + 1..stmts.len() { ref rest.push(stmts[k]); }
                ref self.emitStmtList(rest, tail, mode == M_VALUE ? M_STMT : mode);
                ref self.line("\});");
                ref self.popScope();
                if mode == M_VALUE && tail >= 0 { ref self.note(x.line, "a value computed while holding a Mutex lock is not returned"); }
                return -1;
            }
            ref self.emitLet(x);
            return 1;
        }
        if x.kind == ast.EK_ITEM {
            let it = self.item(x.c);
            if it.kind == ast.IK_FN {
                let text = ref self.emitFn(x.c, "", false, false);
                ref self.lifted.push(text);
                ref self.note(x.line, "nested fn {it.name} moved to the top level");
            } else if it.kind != ast.IK_USE {
                ref self.lifted.push(ref self.emitItem(x.c));
            }
            return 1;
        }
        if x.kind == ast.EK_SEMI {
            ref self.emitStmtExpr(x.a);
            return 1;
        }
        ref self.emitStmtExpr(s);
        1
    }

    fn isLockGuard(view self, int e) : bool {
        let x = self.ex(e);
        if x.kind != ast.EK_METHOD || (x.text != "unwrap" && x.text != "expect") { return false; }
        let l = self.ex(x.a);
        l.kind == ast.EK_METHOD && (l.text == "lock" || l.text == "write" || l.text == "read") && l.list.len() == 0
    }

    // emitChannel: `let (tx, rx) = mpsc::channel();` becomes a channel and
    // a sender; a later `drop(tx)` closes the sender's block.
    fn emitChannel(ref self, view List<int> stmts, int i, view ast.Expr x) : int {
        let pp = self.pt(x.pat);
        if pp.kind != ast.PK_TUPLE || pp.subs.len() != 2 {
            ref self.note(x.line, "channel binding not understood");
            return 1;
        }
        let txName = sy.patName(self.ctx.mods[self.ti].tree, pp.subs[0]);
        let rxName = sy.patName(self.ctx.mods[self.ti].tree, pp.subs[1]);
        var et = "";
        if x.ty >= 0 { et = types.arg(types.arg(self.canon(x.ty), 0), 0); }
        if et == "" || et == "_" { et = ref self.sentType(txName); }
        if et == "" { et = "i32"; }
        let bt = self.bty(et);
        let rxB = ref self.declare(rxName, "Receiver<{et}>", false, 0);
        ref self.line("let {rxB} = Chan<{bt}>.unbounded();");
        // a later drop(tx) ends the sender's scope
        var dropAt = -1;
        for k in i + 1..stmts.len() {
            let sx = self.ex(stmts[k]);
            let inner = sx.kind == ast.EK_SEMI ? self.ex(sx.a) : sx;
            if inner.kind == ast.EK_CALL && self.callName(inner.a) == "drop" && inner.list.len() == 1 {
                let arg = self.ex(inner.list[0]);
                if arg.kind == ast.EK_PATH && arg.segs.len() == 1 && arg.segs[0] == txName { dropAt = k; break; }
            }
        }
        if dropAt < 0 {
            let txB = ref self.declare(txName, "Sender<{et}>", false, 0);
            ref self.line("let {txB} = {rxB}.sender();");
            return 1;
        }
        ref self.line("\{");
        ref self.pushScope();
        let txB = ref self.declare(txName, "Sender<{et}>", false, 0);
        ref self.line("let {txB} = {rxB}.sender();");
        var body = List<int>();
        for k in i + 1..dropAt { ref body.push(stmts[k]); }
        ref self.emitStmtList(body, -1, M_STMT);
        ref self.popScope();
        ref self.line("\}");
        dropAt - i + 1
    }

    // sentType finds what `tx.send(v)` sends in the current function.
    fn sentType(ref self, view str txName) : str {
        let tree = self.ctx.mods[self.ti].tree;
        for x in tree.exprs {
            if x.kind == ast.EK_METHOD && x.text == "send" && x.list.len() == 1 {
                let r = tree.exprs[x.a];
                if r.kind == ast.EK_PATH && r.segs.len() == 1 {
                    let t = self.typeOf(x.list[0]);
                    if t != "" { return t; }
                }
            }
        }
        ""
    }

    // emitTail writes a block's final expression for the given mode.
    fn emitTail(ref self, int e, int mode) {
        let x = self.ex(e);
        if x.kind == ast.EK_RETURN || x.kind == ast.EK_BREAK || x.kind == ast.EK_CONTINUE || x.kind == ast.EK_ASSIGN {
            ref self.emitStmtExpr(e);
            return;
        }
        if x.kind == ast.EK_MACRO && (x.text == "panic" || x.text == "unreachable" || x.text == "todo" || x.text == "unimplemented") && mode != M_VALUE {
            ref self.emitStmtExpr(e);
            return;
        }
        if mode == M_STMT {
            if self.isOkUnit(e) { return; }
            if x.kind == ast.EK_CALL && self.callName(x.a) == "Err" && x.list.len() == 1 && self.isRetResult() {
                let v = ref self.emitExpr(x.list[0], types.arg(self.fc.ret, 1), CX_RET);
                ref self.line("return {v};");
                return;
            }
            ref self.emitStmtExpr(e);
            return;
        }
        if isBlockLike(x.kind) && x.kind != ast.EK_WHILE && x.kind != ast.EK_FOR && x.kind != ast.EK_WHILE_LET {
            if x.kind == ast.EK_LOOP {
                let v = ref self.emitExpr(e, "", CX_NONE);
                ref self.line(mode == M_RET ? "return {v};" : v);
                return;
            }
            ref self.emitControl(e, mode);
            return;
        }
        if mode == M_RET {
            if self.isOkUnit(e) {
                ref self.line("return;");
                return;
            }
            let rt = "{self.fc.ret}";
            let v = ref self.emitExpr(e, rt, CX_RET);
            ref self.line(v == "" ? "return;" : "return {v};");
            return;
        }
        let wt = self.wantTy != "" ? "{self.wantTy}" : "{self.fc.ret}";
        let v = ref self.emitExpr(e, wt, CX_RET);
        if v != "" { ref self.line(v); }
    }

    // emitControl writes if / if let / match / block as statements, with
    // the branches' tails per mode.
    fn emitControl(ref self, int e, int mode) {
        let x = self.ex(e);
        match x.kind {
            ast.EK_IF => ref self.emitIf(e, mode),
            ast.EK_IF_LET => ref self.emitIfLet(e, mode),
            ast.EK_MATCH => ref self.emitMatch(e, mode),
            ast.EK_BLOCK => {
                if mode == M_STMT {
                    ref self.line("\{");
                    ref self.emitBlock(e, mode);
                    ref self.line("\}");
                } else {
                    ref self.emitBlock(e, mode);
                }
            },
            _ => ref self.emitStmtExpr(e),
        }
    }

    // emitStmtExpr writes an expression used as a statement.
    fn emitStmtExpr(ref self, int e) {
        let x = self.ex(e);
        match x.kind {
            ast.EK_IF | ast.EK_IF_LET | ast.EK_MATCH => {
                ref self.emitControl(e, M_STMT);
                return;
            },
            ast.EK_BLOCK => {
                ref self.line("\{");
                ref self.emitBlock(e, M_STMT);
                ref self.line("\}");
                return;
            },
            ast.EK_WHILE => { ref self.emitWhile(e); return; },
            ast.EK_WHILE_LET => { ref self.emitWhileLet(e); return; },
            ast.EK_LOOP => { ref self.emitLoop(e, ""); return; },
            ast.EK_FOR => { ref self.emitFor(e); return; },
            ast.EK_ASSIGN => { ref self.emitAssign(e); return; },
            ast.EK_RETURN => { ref self.emitReturn(e); return; },
            ast.EK_BREAK | ast.EK_CONTINUE => { ref self.emitBreak(e); return; },
            ast.EK_TUPLE => {
                if x.list.len() == 0 { return; }
            },
            _ => {},
        }
        if x.kind == ast.EK_MACRO {
            let s = ref self.emitMacro(e, "", true);
            if s != "" { ref self.line("{s};"); }
            return;
        }
        if x.kind == ast.EK_CALL {
            let cn = self.callName(x.a);
            if cn == "drop" {
                ref self.note(x.line, "drop(..) removed: values are freed at the end of their scope");
                return;
            }
            if cn == "spawn" && self.isThreadPath(x.a) {
                let t = ref self.emitSpawn(e);
                ref self.line("({t}).detach();");
                return;
            }
        }
        if x.kind == ast.EK_METHOD {
            if ref self.emitMethodStmt(e) { return; }
        }
        let v = ref self.emitExpr(e, "", CX_NONE);
        if v != "" { ref self.line("{v};"); }
    }

    fn isThreadPath(view self, int callee) : bool {
        let c = self.ex(callee);
        c.kind == ast.EK_PATH && (c.segs.len() == 1 || c.segs[c.segs.len() - 2] == "thread")
    }

    // emitMethodStmt handles calls whose Bismuth form is a statement
    // (string appends, retain, map entries, joins).
    fn emitMethodStmt(ref self, int e) : bool {
        let x = self.ex(e);
        let rt = self.derefTy(self.typeOf(x.a));
        let name = x.text;
        if rt == "str" && (name == "push_str" || name == "push") && x.list.len() == 1 {
            let r = ref self.emitPlace(x.a);
            let v = ref self.emitExpr(x.list[0], "str", CX_NONE);
            ref self.line("{r} = \"\{{r}\}{self.interp(v)}\";");
            return true;
        }
        if name == "retain" && x.list.len() == 1 {
            let r = ref self.emitPlace(x.a);
            let f = ref self.emitClosure(x.list[0], [types.iterElem(rt)], "bool");
            ref self.line("{r} = {r}.filter({f});");
            return true;
        }
        if (name == "unwrap" || name == "expect") && self.ex(x.a).kind == ast.EK_METHOD && self.ex(x.a).text == "join" {
            let h = ref self.emitExpr(self.ex(x.a).a, "", CX_NONE);
            ref self.line("await {h};");
            return true;
        }
        // m.entry(k).or_insert_with(Vec::new).push(v) / .or_default().push(v)
        if (name == "push" || name == "insert" || name == "push_str") && self.isEntryChain(x.a) {
            let ent = self.ex(self.ex(x.a).a);
            let mapE = ent.a;
            let mt = self.derefTy(self.typeOf(mapE));
            let m = ref self.emitPlace(mapE);
            let k = ref self.emitExpr(ent.list[0], types.arg(mt, 0), CX_NONE);
            let vt = types.arg(mt, 1);
            let dflt = ref self.entryDefault(x.a, vt);
            let tmp = ref self.newTmp("entry");
            ref self.line("var {tmp} = {m}.get({k}) ?? {dflt};");
            ref self.pushScope();
            ref self.alias("__entry", tmp, vt);
            var args = List<str>();
            for a in x.list { ref args.push(ref self.emitExpr(a, types.iterElem(vt), CX_NONE)); }
            ref self.popScope();
            if vt == "str" {
                ref self.line("{tmp} = \"\{{tmp}\}{self.interp(args[0])}\";");
            } else if types.head(vt) == "HashSet" || types.head(vt) == "BTreeSet" {
                ref self.line("ref {tmp}.add({args.join(", ")});");
            } else {
                ref self.line("ref {tmp}.push({args.join(", ")});");
            }
            ref self.line("ref {m}.set({k}, {tmp});");
            return true;
        }
        false
    }

    fn isEntryChain(view self, int e) : bool {
        let x = self.ex(e);
        if x.kind != ast.EK_METHOD { return false; }
        if x.text != "or_insert" && x.text != "or_insert_with" && x.text != "or_default" { return false; }
        let en = self.ex(x.a);
        en.kind == ast.EK_METHOD && en.text == "entry" && en.list.len() == 1
    }

    fn entryDefault(ref self, int orCall, view str vt) : str {
        let x = self.ex(orCall);
        if x.text == "or_insert" && x.list.len() == 1 { return ref self.emitExpr(x.list[0], vt, CX_NONE); }
        self.zeroOf(vt)
    }

    // interp wraps an expression for a string interpolation.
    fn interp(view self, view str v) : str {
        if v.startsWith("\"") && v.endsWith("\"") && !v.sub(1, v.len() - 1).contains("\"") { return v.sub(1, v.len() - 1); }
        if v.contains(" ? ") || v.contains(":") && !v.startsWith("\"") { return "\{({v})\}"; }
        "\{{v}\}"
    }

    // emitPlace writes an assignable expression (no `ref`/deref noise).
    fn emitPlace(ref self, int e) : str {
        let x = self.ex(e);
        if x.kind == ast.EK_UNARY && x.op == "*" { return ref self.emitPlace(x.a); }
        if x.kind == ast.EK_PAREN { return ref self.emitPlace(x.a); }
        ref self.emitExpr(e, "", CX_NONE)
    }

    fn emitLet(ref self, view ast.Expr x) {
        let pp = self.pt(x.pat);
        var annot = x.ty >= 0 ? self.canon(x.ty) : "";
        if annot.contains("_") { annot = ""; }
        // let x = <no init>;
        if x.a < 0 {
            var t = annot != "" ? annot : "i32";
            let bn = ref self.declare(sy.patName(self.ctx.mods[self.ti].tree, x.pat), t, true, 0);
            ref self.line("var {self.bty(t)} {bn} = {self.zeroOf(t)};");
            return;
        }
        // let-else
        if x.b >= 0 {
            ref self.emitLetElse(x, annot);
            return;
        }
        ref self.hintRanges(x.a, annot);
        var t = annot != "" ? annot : self.typeOf(x.a);
        if annot == "" && t.contains("_") && pp.kind == ast.PK_IDENT {
            let ut = ref self.useType(sy.patName(self.ctx.mods[self.ti].tree, x.pat), x.line, t);
            if ut != "" { t = ut; }
        }
        if pp.kind == ast.PK_IDENT && pp.sub < 0 || pp.kind == ast.PK_REF && self.pt(pp.subs[0]).kind == ast.PK_IDENT {
            let name = sy.patName(self.ctx.mods[self.ti].tree, x.pat);
            let mutable = pp.kind == ast.PK_IDENT ? pp.mutable : self.pt(pp.subs[0]).mutable;
            let init = self.ex(x.a);
            // untyped literal: take the type its uses give it
            if annot == "" && (init.kind == ast.EK_INT && init.suffix == "" || init.kind == ast.EK_UNARY && init.op == "-" && self.ex(init.a).kind == ast.EK_INT && self.ex(init.a).suffix == "") {
                let peer = ref self.peerType(name, x.line);
                if peer != "" && types.isIntName(peer) { t = peer; }
            }
            if annot == "" && t == "f64" && self.isLiteralish(x.a) {
                let peer = ref self.peerType(name, x.line);
                if peer == "f32" { t = "f32"; }
            }
            // spawned closures, thread handles: keep the type
            let saveWant = self.wantTy;
            self.wantTy = t;
            if init.kind == ast.EK_CLOSURE { self.typedLambda = true; }
            var v = ref self.emitExpr(x.a, t, CX_NONE);
            self.wantTy = saveWant;
            if init.kind == ast.EK_CLOSURE { t = self.typeOf(x.a); }
            var typed = annot != "";
            let k = init.kind;
            if (k == ast.EK_ARRAY || k == ast.EK_ARRAY_REPEAT || k == ast.EK_MACRO && init.text == "vec") && (!v.contains("(") || v.startsWith("[")) { typed = true; }
            if k == ast.EK_ARRAY && types.head(t) == "Vec" { typed = true; }
            if self.isLiteralish(x.a) && t != "i32" && t != "bool" && t != "str" && t != "char" { typed = true; }
            if v == "null" { typed = true; }
            if t == "" || t == "_" || t.contains("_") { typed = false; }
            if self.isLiteralish(x.a) && (t == "i32" || t == "i64" || t == "usize" || t == "isize") { typed = false; }
            if t == "()" {
                ref self.line("{v};");
                return;
            }
            let bn = ref self.declare(name, t, mutable, 0);
            let kw = mutable ? "var" : "let";
            if typed {
                ref self.line("{kw} {self.bty(t)} {bn} = {v};");
            } else {
                ref self.line("{kw} {bn} = {v};");
            }
            return;
        }
        if pp.kind == ast.PK_WILD {
            let v = ref self.emitExpr(x.a, t, CX_NONE);
            if v != "" { ref self.line("{v};"); }
            return;
        }
        // tuple of names
        if pp.kind == ast.PK_TUPLE && self.allIdents(pp.subs) {
            let v = ref self.emitExpr(x.a, t, CX_NONE);
            var names = List<str>();
            var anyMut = false;
            for i in 0..pp.subs.len() {
                let sp = self.pt(pp.subs[i]);
                if sp.kind == ast.PK_WILD {
                    ref names.push("_");
                    continue;
                }
                if sp.mutable { anyMut = true; }
                ref names.push(ref self.declare(sp.name, types.arg(t, i), sp.mutable, 0));
            }
            ref self.line("{anyMut ? "var" : "let"} ({names.join(", ")}) = {v};");
            return;
        }
        // other patterns: bind through a temporary
        let v = ref self.emitExpr(x.a, t, CX_NONE);
        let tmp = ref self.newTmp("tmp");
        ref self.line("let {tmp} = {v};");
        ref self.bindPatStmt(x.pat, tmp, t, false);
    }

    fn allIdents(view self, view List<int> subs) : bool {
        for s in subs {
            let p = self.pt(s);
            if p.kind != ast.PK_IDENT && p.kind != ast.PK_WILD { return false; }
            if p.kind == ast.PK_IDENT && p.sub >= 0 { return false; }
        }
        true
    }

    // bindPatStmt binds an irrefutable pattern against the value in `src`.
    fn bindPatStmt(ref self, int pid, view str src, view str ty, bool mutable) {
        if pid < 0 { return; }
        let p = self.pt(pid);
        match p.kind {
            ast.PK_IDENT => {
                let bn = ref self.declare(p.name, ty, p.mutable, 0);
                if bn != src { ref self.line("{p.mutable ? "var" : "let"} {bn} = {src};"); }
            },
            ast.PK_REF => ref self.bindPatStmt(p.subs[0], src, ty, mutable),
            ast.PK_TUPLE => {
                for i in 0..p.subs.len() { ref self.bindPatStmt(p.subs[i], "{src}.{i}", types.arg(ty, i), mutable); }
            },
            ast.PK_STRUCT | ast.PK_TUPLE_STRUCT => {
                let td = self.ctx.syms.types.get(types.head(ty));
                if td != null && td.kind == sy.TK_STRUCT {
                    for i in 0..p.subs.len() {
                        var fname = p.kind == ast.PK_STRUCT ? p.names[i] : "f{i}";
                        var fty = "";
                        for j in 0..td.fieldNames.len() {
                            if td.fieldNames[j] == fname { fty = td.fieldTypes[j]; }
                        }
                        ref self.bindPatStmt(p.subs[i], "{src}.{sy.camel(fname)}", fty, mutable);
                    }
                } else {
                    ref self.note(0, "refutable pattern in a let binding");
                }
            },
            _ => {},
        }
    }

    fn emitLetElse(ref self, view ast.Expr x, view str annot) {
        let pp = self.pt(x.pat);
        let t = annot != "" ? annot : self.typeOf(x.a);
        // let Some(v) = e else { ... };  ->  let v = e ?? { ... };
        if pp.kind == ast.PK_TUPLE_STRUCT && pp.segs.len() > 0 && pp.segs[pp.segs.len() - 1] == "Some" && pp.subs.len() == 1 && self.pt(pp.subs[0]).kind == ast.PK_IDENT {
            let v = ref self.emitExpr(x.a, t, CX_NONE);
            let m = self.mark();
            ref self.emitBlock(x.b, M_STMT);
            let lines = ref self.takeFrom(m);
            let sp = self.pt(pp.subs[0]);
            let bn = ref self.declare(sp.name, types.arg(t, 0), sp.mutable, 0);
            ref self.line("{sp.mutable ? "var" : "let"} {bn} = {v} ?? \{\n{lines.join("\n")}\n\};");
            return;
        }
        let v = ref self.emitExpr(x.a, t, CX_NONE);
        let tmp = ref self.newTmp("tmp");
        ref self.line("let {tmp} = {v};");
        ref self.note(x.line, "let-else with a complex pattern");
        ref self.bindPatStmt(x.pat, tmp, t, false);
    }

    // hintRanges gives a range of untyped integer literals at the root of an
    // iterator chain the element type Rust would infer: from the type the
    // chain is collected into, or from a closure that passes the element to
    // a function taking a sized integer.
    fn hintRanges(ref self, int e, view str want) {
        if e < 0 { return; }
        var cur = e;
        var et = "";
        let w = types.iterElem(want);
        if w != "" && types.isIntName(w) { et = w; }
        var closures = List<int>();
        loop {
            let x = self.ex(cur);
            if x.kind == ast.EK_PAREN {
                cur = x.a;
                continue;
            }
            if x.kind == ast.EK_METHOD {
                let List<str> pres = ["filter", "rev", "take", "skip", "step_by", "collect", "cloned", "copied", "into_iter", "iter", "take_while", "skip_while", "peekable", "for_each", "any", "all", "find", "position", "count", "sum", "product", "max", "min", "last"];
                if !pres.contains(x.text) { return; }
                for a in x.list {
                    if self.ex(a).kind == ast.EK_CLOSURE { ref closures.push(a); }
                }
                cur = x.a;
                continue;
            }
            if x.kind != ast.EK_RANGE { return; }
            if x.a >= 0 && !self.isLiteralish(x.a) || x.b >= 0 && !self.isLiteralish(x.b) { return; }
            if et == "" {
                for c in closures {
                    let cx = self.ex(c);
                    if cx.pats.len() == 0 { continue; }
                    let pn = sy.patName(self.ctx.mods[self.ti].tree, cx.pats[0]);
                    let t = self.paramUseType(cx.a, pn);
                    if t != "" {
                        et = t;
                        break;
                    }
                }
            }
            if et != "" && types.isIntName(et) && et != "i32" { ref self.rangeHint.set("{self.ti}:{cur}", et); }
            return;
        }
    }

    // paramUseType finds a call in e that passes `name` straight to a crate
    // function, and gives that parameter's type.
    fn paramUseType(view self, int e, view str name) : str {
        if e < 0 { return ""; }
        let x = self.ex(e);
        if x.kind == ast.EK_CALL {
            let f = self.fnDefOf(x.a);
            if f != null {
                for i, a in x.list {
                    var ax = self.ex(a);
                    if ax.kind == ast.EK_UNARY && (ax.op == "*" || ax.op == "&") { ax = self.ex(ax.a); }
                    if ax.kind == ast.EK_PATH && ax.segs.len() == 1 && ax.segs[0] == name && i < f.paramTypes.len() {
                        let pt = f.paramTypes[i].startsWith("&") ? f.paramTypes[i].sub(1, f.paramTypes[i].len()) : f.paramTypes[i];
                        if types.isIntName(pt) { return pt; }
                    }
                }
            }
        }
        for k in [x.a, x.b, x.c] {
            let t = self.paramUseType(k, name);
            if t != "" { return t; }
        }
        for k in x.list {
            let t = self.paramUseType(k, name);
            if t != "" { return t; }
        }
        ""
    }

    fn isLiteralish(view self, int e) : bool {
        if e < 0 { return false; }
        let x = self.ex(e);
        if x.kind == ast.EK_INT || x.kind == ast.EK_FLOAT || x.kind == ast.EK_BOOL || x.kind == ast.EK_CHAR || x.kind == ast.EK_STR { return true; }
        if x.kind == ast.EK_UNARY && x.op == "-" { return self.isLiteralish(x.a); }
        if x.kind == ast.EK_PAREN { return self.isLiteralish(x.a); }
        if x.kind == ast.EK_BINARY { return self.isLiteralish(x.a) && self.isLiteralish(x.b); }
        false
    }

    // peerType looks for the integer/float type a fresh variable is used
    // with later in the function (`let mut i = 2; ... i * i <= n` with n: u32).
    // useType finds the element type of an empty collection from what the
    // code later puts in it (push, insert), or from the function's result.
    fn useType(ref self, view str name, int fromLine, view str t) : str {
        let h = types.head(t);
        let tree = self.ctx.mods[self.ti].tree;
        for i in 0..tree.exprs.len() {
            let x = tree.exprs[i];
            if x.line < fromLine || x.kind != ast.EK_METHOD || x.a < 0 { continue; }
            let r = tree.exprs[x.a];
            if r.kind != ast.EK_PATH || r.segs.len() != 1 || r.segs[0] != name { continue; }
            var cand = "";
            if (x.text == "push" || x.text == "push_back" || x.text == "push_front") && x.list.len() == 1 {
                cand = "{h}<{self.laterType(x.list[0])}>";
            } else if x.text == "insert" && (h == "HashSet" || h == "BTreeSet") && x.list.len() == 1 {
                cand = "{h}<{self.laterType(x.list[0])}>";
            } else if x.text == "insert" && h == "Vec" && x.list.len() == 2 {
                cand = "{h}<{self.laterType(x.list[1])}>";
            } else if x.text == "insert" && (h == "HashMap" || h == "BTreeMap") && x.list.len() == 2 {
                cand = "{h}<{self.laterType(x.list[0])},{self.laterType(x.list[1])}>";
            } else if x.text == "entry" && (h == "HashMap" || h == "BTreeMap") && x.list.len() == 1 {
                // m.entry(k).or_insert(v)
                for j in 0..tree.exprs.len() {
                    let y = tree.exprs[j];
                    if y.kind == ast.EK_METHOD && y.a == i && (y.text == "or_insert" || y.text == "or_default") {
                        var vt = y.list.len() > 0 ? self.typeOf(y.list[0]) : "";
                        if y.text == "or_default" {
                            // `*m.entry(k).or_default() += n` counts
                            vt = "i32";
                            for z in tree.exprs {
                                if z.kind == ast.EK_METHOD && z.a == j && z.text == "push" && z.list.len() == 1 { vt = "Vec<{self.typeOf(z.list[0])}>"; }
                            }
                        }
                        cand = "{h}<{self.laterType(x.list[0])},{vt}>";
                    }
                }
            }
            if cand != "" && !cand.contains("_") && !cand.contains("<>") && !cand.contains(",>") && !cand.contains("<,") { return cand; }
        }
        let rt = "{self.fc.ret}";
        if types.head(rt) == h && !rt.contains("_") { return rt; }
        ""
    }

    // laterType types an expression that may name a variable not declared
    // yet (a later for-loop variable or let).
    fn laterType(view self, int e) : str {
        let x = self.ex(e);
        if x.kind == ast.EK_PATH && x.segs.len() == 1 && self.lookup(x.segs[0]) == null {
            let n = x.segs[0];
            let tree = self.ctx.mods[self.ti].tree;
            // the binding nearest before the use
            var best = -1;
            var bestLine = -1;
            for i, y in tree.exprs {
                if (y.kind == ast.EK_FOR || y.kind == ast.EK_LET) && y.pat >= 0 && y.line <= x.line && y.line > bestLine && sy.patName(tree, y.pat) == n {
                    best = i;
                    bestLine = y.line;
                }
            }
            if best < 0 { return "_"; }
            let y = tree.exprs[best];
            if y.kind == ast.EK_FOR {
                var it = y.a;
                var ix = self.ex(it);
                while ix.kind == ast.EK_METHOD && ix.list.len() == 0 && (ix.text == "iter" || ix.text == "into_iter" || ix.text == "copied" || ix.text == "cloned") {
                    it = ix.a;
                    ix = self.ex(it);
                }
                if ix.kind == ast.EK_REF { it = ix.a; }
                let et = self.elemOf(self.derefTy(self.typeOf(it)));
                return et != "" ? et : "_";
            }
            if y.ty >= 0 { return self.canon(y.ty); }
            if y.a >= 0 { return self.typeOf(y.a); }
            return "_";
        }
        self.typeOf(e)
    }

    fn peerType(ref self, view str name, int fromLine) : str {
        let tree = self.ctx.mods[self.ti].tree;
        for i in 0..tree.exprs.len() {
            let x = tree.exprs[i];
            if x.line < fromLine { continue; }
            if x.kind == ast.EK_BINARY || x.kind == ast.EK_ASSIGN {
                if x.op == "&&" || x.op == "||" || x.op == "<<" || x.op == ">>" { continue; }
                let a = tree.exprs[x.a];
                let b = tree.exprs[x.b];
                var other = -1;
                if a.kind == ast.EK_PATH && a.segs.len() == 1 && a.segs[0] == name { other = x.b; }
                else if b.kind == ast.EK_PATH && b.segs.len() == 1 && b.segs[0] == name { other = x.a; }
                if other >= 0 && !self.isLiteralish(other) {
                    let ot = self.laterType(other);
                    if types.isNumName(ot) && ot != "i32" { return ot; }
                }
            }
            if x.kind == ast.EK_CALL {
                let fd = self.fnDefOf(x.a);
                if fd != null {
                    for j in 0..x.list.len() {
                        let a = tree.exprs[x.list[j]];
                        if a.kind == ast.EK_PATH && a.segs.len() == 1 && a.segs[0] == name && j < fd.paramTypes.len() {
                            let pt = fd.paramTypes[j];
                            if types.isNumName(pt) && pt != "i32" { return pt; }
                        }
                    }
                }
            }
        }
        ""
    }

    fn emitAssign(ref self, int e) {
        let x = self.ex(e);
        let lhsX = self.ex(x.a);
        // *map.entry(k).or_insert(0) += n
        if lhsX.kind == ast.EK_UNARY && lhsX.op == "*" && self.isEntryChain(lhsX.a) {
            let ent = self.ex(self.ex(lhsX.a).a);
            let mt = self.derefTy(self.typeOf(ent.a));
            let m = ref self.emitPlace(ent.a);
            let k = ref self.emitExpr(ent.list[0], types.arg(mt, 0), CX_NONE);
            let d = ref self.entryDefault(lhsX.a, types.arg(mt, 1));
            let v = ref self.emitExpr(x.b, types.arg(mt, 1), CX_NONE);
            if x.op == "=" {
                ref self.line("ref {m}.set({k}, {v});");
            } else {
                let op = x.op.sub(0, x.op.len() - 1);
                ref self.line("ref {m}.set({k}, ({m}.get({k}) ?? {d}) {op} {v});");
            }
            return;
        }
        // *m.lock().unwrap() += n
        if lhsX.kind == ast.EK_UNARY && lhsX.op == "*" && self.isLockGuard(lhsX.a) {
            let m = ref self.emitExpr(self.ex(self.ex(lhsX.a).a).a, "", CX_NONE);
            let v = ref self.emitExpr(x.b, "", CX_NONE);
            ref self.line("{m}.lock(v => \{ v {x.op} {v}; \});");
            return;
        }
        // map[key] = v is not Rust; vec[i] = v is
        let lt = self.typeOf(x.a);
        let l = ref self.emitPlace(x.a);
        if lt == "str" && x.op == "+=" {
            let v = ref self.emitExpr(x.b, "str", CX_NONE);
            ref self.line("{l} = \"\{{l}\}{self.interp(v)}\";");
            return;
        }
        let v = ref self.emitExpr(x.b, lt, CX_NONE);
        ref self.line("{l} {x.op} {v};");
    }

    fn emitReturn(ref self, int e) {
        let x = self.ex(e);
        if x.a < 0 || self.isOkUnit(x.a) {
            ref self.line("return;");
            return;
        }
        let rt = "{self.fc.ret}";
        let v = ref self.emitExpr(x.a, rt, CX_RET);
        ref self.line(v == "" ? "return;" : "return {v};");
    }

    // ------------------------------------------------------------ loops

    fn pushLoop(ref self, view str label) {
        ref self.loops.push(LoopCtx { label: label });
    }

    // emitBreak handles labeled break/continue through flag variables.
    fn emitBreak(ref self, int e) {
        let x = self.ex(e);
        let isBreak = x.kind == ast.EK_BREAK;
        let n = self.loops.len();
        if n == 0 {
            ref self.line(isBreak ? "break;" : "continue;");
            return;
        }
        var target = n - 1;
        if x.text != "" {
            var i = n - 1;
            while i >= 0 {
                if self.loops[i].label == x.text { target = i; break; }
                i -= 1;
            }
        }
        if isBreak && x.a >= 0 {
            // break with a value: store it in the loop's result
            let lc = self.loops[target];
            if lc.result != "" {
                let v = ref self.emitExpr(x.a, lc.resultTy, CX_NONE);
                ref self.line("{lc.result} = {v};");
            }
        }
        if target == n - 1 {
            ref self.line(isBreak ? "break;" : "continue;");
            return;
        }
        // leave inner loops: set the flag, break out; outer loops check it
        var lbl = x.text.startsWith("'") ? x.text.sub(1, x.text.len()) : x.text;
        lbl = sy.camel(lbl);
        if lbl.len() > 0 { lbl = "{lbl.sub(0, 1).toUpper()}{lbl.sub(1, lbl.len())}"; }
        if isBreak {
            if self.loops[target].brk == "" { self.loops[target].brk = ref self.newTmp("brk{lbl}"); }
            self.loops[target].usedBrk = true;
            ref self.line("{self.loops[target].brk} = true;");
        } else {
            if self.loops[target].cont == "" { self.loops[target].cont = ref self.newTmp("cont{lbl}"); }
            self.loops[target].usedCont = true;
            ref self.line("{self.loops[target].cont} = true;");
        }
        ref self.line("break;");
    }

    // loopBody emits a loop's body and returns the lines, with the flags
    // its labeled exits need.
    fn loopBody(ref self, int body, view str label) : (List<str>, LoopCtx) {
        ref self.pushLoop(label);
        let m = self.mark();
        ref self.emitBlock(body, M_STMT);
        let lines = ref self.takeFrom(m);
        let lc = ref self.loops.pop() ?? LoopCtx {};
        (lines, lc)
    }

    // afterInnerLoop: after a loop nested in a labeled one, forward a flag
    // set inside it.
    fn finishLoop(ref self, view LoopCtx lc, view str head, view List<str> lines) {
        if lc.usedBrk { ref self.line("var {lc.brk} = false;"); }
        ref self.line(head);
        if lc.usedCont { ref self.line("var {lc.cont} = false;"); }
        for l in lines { ref self.line(l); }
        ref self.line("\}");
        // a labeled exit of an enclosing loop taken inside this one: keep
        // leaving until that loop is reached
        let all = lines.join("\n");
        let n = self.loops.len();
        for i in 0..n {
            let o = self.loops[i];
            if o.brk != "" && all.contains("{o.brk} = true") { ref self.line("if {o.brk} \{ break; \}"); }
            if o.cont != "" && all.contains("{o.cont} = true") {
                ref self.line(i == n - 1 ? "if {o.cont} \{ continue; \}" : "if {o.cont} \{ break; \}");
            }
        }
    }

    fn emitWhile(ref self, int e) {
        let x = self.ex(e);
        let m = self.mark();
        let c = ref self.emitExpr(x.a, "bool", CX_NONE);
        let pre = ref self.takeFrom(m);
        let (lines, lc) = ref self.loopBody(x.b, x.text);
        if pre.len() > 0 {
            // the condition needs statements: loop { pre; if !c { break; } body }
            var all = List<str>();
            for p in pre { ref all.push(p); }
            ref all.push("if !({c}) \{ break; \}");
            for l in lines { ref all.push(l); }
            ref self.finishLoop(lc, "loop \{", all);
            return;
        }
        ref self.finishLoop(lc, "while {c} \{", lines);
    }

    fn emitLoop(ref self, int e, view str resultVar) {
        let x = self.ex(e);
        let (lines, lc) = ref self.loopBody(x.b, x.text);
        ref self.finishLoop(lc, "loop \{", lines);
    }

    fn emitWhileLet(ref self, int e) {
        let x = self.ex(e);
        let pp = self.pt(x.pat);
        let st = self.typeOf(x.a);
        // while let Some(v) = e { .. }  ->  loop { let v = e ?? { break; }; .. }
        if pp.kind == ast.PK_TUPLE_STRUCT && pp.segs.len() > 0 && pp.segs[pp.segs.len() - 1] == "Some" && pp.subs.len() == 1 && self.isSimpleBind(pp.subs[0]) {
            ref self.pushLoop(x.text);
            let m = self.mark();
            ref self.pushScope();
            let v = ref self.emitExpr(x.a, st, CX_NONE);
            let sp = self.subIdent(pp.subs[0]);
            if sp.kind == ast.PK_IDENT {
                let bn = ref self.declare(sp.name, types.arg(st, 0), sp.mutable, 0);
                ref self.line("{sp.mutable ? "var" : "let"} {bn} = {v} ?? \{ break; \};");
            } else {
                ref self.line("if {v} == null \{ break; \}");
            }
            ref self.emitBlock(x.b, M_STMT);
            ref self.popScope();
            let lines = ref self.takeFrom(m);
            let lc = ref self.loops.pop() ?? LoopCtx {};
            ref self.finishLoop(lc, "loop \{", lines);
            return;
        }
        ref self.pushLoop(x.text);
        let m = self.mark();
        let v = ref self.emitExpr(x.a, st, CX_NONE);
        var rows = List<Row>();
        ref rows.push(Row { tests: [Test { expr: v, ty: st, pat: x.pat }], body: x.b });
        ref rows.push(Row { body: -2 });
        ref self.compileRows(rows, M_STMT);
        let lines = ref self.takeFrom(m);
        let lc = ref self.loops.pop() ?? LoopCtx {};
        ref self.finishLoop(lc, "loop \{", lines);
    }

    fn isSimpleBind(view self, int p) : bool {
        let sp = self.subIdent(p);
        sp.kind == ast.PK_WILD || sp.kind == ast.PK_IDENT && sp.sub < 0
    }

    fn subIdent(view self, int p) : ast.Pat {
        var sp = self.pt(p);
        while sp.kind == ast.PK_REF && sp.subs.len() > 0 { sp = self.pt(sp.subs[0]); }
        sp
    }

    // emitFor maps Rust's iterator loops to Bismuth's for forms.
    fn emitFor(ref self, int e) {
        let x = self.ex(e);
        ref self.pushScope();
        var it = x.a;
        var itX = self.ex(it);
        // strip &xs, &mut xs, .iter(), .into_iter(), .iter_mut()
        var byRef = false;
        loop {
            if itX.kind == ast.EK_REF {
                if itX.flag { byRef = true; }
                it = itX.a;
                itX = self.ex(it);
                continue;
            }
            if itX.kind == ast.EK_METHOD && itX.list.len() == 0 && (itX.text == "iter" || itX.text == "into_iter" || itX.text == "iter_mut" || itX.text == "copied" || itX.text == "cloned" || itX.text == "drain" && false) {
                if itX.text == "iter_mut" { byRef = true; }
                let rt = self.derefTy(self.typeOf(itX.a));
                if rt == "str" { break; }
                it = itX.a;
                itX = self.ex(it);
                continue;
            }
            break;
        }
        let pp = self.pt(x.pat);
        var head = "";
        // for (i, x) in xs.iter().enumerate()
        if itX.kind == ast.EK_METHOD && itX.text == "enumerate" && itX.list.len() == 0 && pp.kind == ast.PK_TUPLE && pp.subs.len() == 2 {
            var src = itX.a;
            var sx = self.ex(src);
            while sx.kind == ast.EK_METHOD && sx.list.len() == 0 && (sx.text == "iter" || sx.text == "into_iter" || sx.text == "iter_mut" || sx.text == "copied" || sx.text == "cloned") {
                if sx.text == "iter_mut" { byRef = true; }
                src = sx.a;
                sx = self.ex(src);
            }
            let st = self.derefTy(self.typeOf(src));
            var srcText = ref self.emitIterable(src);
            let iName = ref self.loopBind(pp.subs[0], "usize");
            let xName = ref self.loopBind(pp.subs[1], types.iterElem(st) == "" ? "i32" : types.iterElem(st));
            head = "for {iName}, {xName} in {byRef ? "ref " : ""}{srcText} \{";
        } else if itX.kind == ast.EK_RANGE {
            let rt = self.typeOf(it);
            var et = types.arg(rt, 0);
            var a = itX.a >= 0 ? ref self.emitExpr(itX.a, et, CX_NONE) : "0";
            var b = itX.b >= 0 ? ref self.emitExpr(itX.b, et, CX_NONE) : "int.max";
            // literal bounds: the type the body's uses give the variable
            if (et == "i32" || et == "") && (itX.a < 0 || self.isLiteralish(itX.a)) && (itX.b < 0 || self.isLiteralish(itX.b)) && pp.kind == ast.PK_IDENT {
                let ut = self.paramUseType(x.b, pp.name);
                if ut != "" && ut != "i32" {
                    et = ut;
                    let sfx = types.intName(ut);
                    if sfx != "int" {
                        if isNumText(a) { a = "{a}{sfx}"; }
                        if isNumText(b) { b = "{b}{sfx}"; }
                    }
                }
            }
            let name = ref self.loopBind(x.pat, et);
            head = "for {name} in {a}{itX.flag ? "..=" : ".."}{b} \{";
        } else {
            let st = self.derefTy(self.typeOf(it));
            var et = types.iterElem(st);
            let h = types.head(st);
            if h == "HashMap" || h == "BTreeMap" {
                let srcText = ref self.emitIterable(it);
                if pp.kind == ast.PK_TUPLE && pp.subs.len() == 2 {
                    let k = ref self.loopBind(pp.subs[0], types.arg(st, 0));
                    let v = ref self.loopBind(pp.subs[1], types.arg(st, 1));
                    head = "for {k}, {v} in {srcText} \{";
                } else {
                    let name = ref self.loopBind(x.pat, et);
                    head = "for {name} in {srcText} \{";
                }
            } else {
                let srcText = ref self.emitIterable(it);
                if et == "" && st == "str" { et = "char"; }
                if pp.kind == ast.PK_TUPLE && self.allIdents(pp.subs) {
                    var names = List<str>();
                    for i in 0..pp.subs.len() { ref names.push(ref self.loopBind(pp.subs[i], types.arg(et, i))); }
                    head = "for ({names.join(", ")}) in {srcText} \{";
                } else if self.isSimpleBind(x.pat) {
                    let name = ref self.loopBind(x.pat, et);
                    head = "for {name} in {byRef ? "ref " : ""}{srcText} \{";
                } else {
                    let tmp = ref self.newTmp("item");
                    head = "for {tmp} in {srcText} \{";
                    let m = self.mark();
                    ref self.bindPatStmt(x.pat, tmp, et, false);
                    let binds = ref self.takeFrom(m);
                    let (lines, lc) = ref self.loopBody(x.b, x.text);
                    var all = binds;
                    for l in lines { ref all.push(l); }
                    ref self.finishLoop(lc, head, all);
                    ref self.popScope();
                    return;
                }
            }
        }
        let (lines, lc) = ref self.loopBody(x.b, x.text);
        ref self.finishLoop(lc, head, lines);
        ref self.popScope();
    }

    fn loopBind(ref self, int pid, view str ty) : str {
        let p = self.subIdent(pid);
        if p.kind == ast.PK_IDENT { return ref self.declare(p.name, ty, p.mutable, 0); }
        "_"
    }

    // emitIterable writes what a for loop walks.
    fn emitIterable(ref self, int e) : str {
        let x = self.ex(e);
        let t = self.derefTy(self.typeOf(e));
        if x.kind == ast.EK_METHOD && x.text == "chars" && x.list.len() == 0 {
            let r = ref self.emitExpr(x.a, "str", CX_NONE);
            return "{r}.chars()";
        }
        if x.kind == ast.EK_METHOD && x.text == "lines" && x.list.len() == 0 {
            let r = ref self.emitExpr(x.a, "str", CX_NONE);
            return "{r}.lines()";
        }
        if x.kind == ast.EK_METHOD && x.text == "iter" && types.head(t) == "Receiver" {
            return ref self.emitExpr(x.a, "", CX_NONE);
        }
        ref self.emitExpr(e, "", CX_NONE)
    }

    // ------------------------------------------------------------ if / match

    fn emitIf(ref self, int e, int mode) {
        let x = self.ex(e);
        let m0 = mode;
        let branchMode = x.c < 0 && mode == M_VALUE ? M_STMT : m0;
        let c = ref self.emitExpr(x.a, "bool", CX_NONE);
        ref self.line("if {c} \{");
        ref self.emitBlock(x.b, branchMode);
        var els = x.c;
        while els >= 0 {
            let cx = self.ex(els);
            if cx.kind == ast.EK_IF {
                let m = self.mark();
                let c2 = ref self.emitExpr(cx.a, "bool", CX_NONE);
                if self.mark() > m {
                    let pre = ref self.takeFrom(m);
                    ref self.line("\} else \{");
                    for p in pre { ref self.line(p); }
                    ref self.emitIf(els, mode);
                    ref self.line("\}");
                    return;
                }
                ref self.line("\} else if {c2} \{");
                ref self.emitBlock(cx.b, cx.c < 0 && mode == M_VALUE ? M_STMT : mode);
                els = cx.c;
                continue;
            }
            ref self.line("\} else \{");
            if cx.kind == ast.EK_IF_LET {
                ref self.emitIfLet(els, mode);
            } else {
                ref self.emitBlock(els, mode);
            }
            break;
        }
        ref self.line("\}");
    }

    fn emitIfLet(ref self, int e, int mode) {
        let x = self.ex(e);
        let st = self.typeOf(x.a);
        let m0 = x.c < 0 && mode == M_VALUE ? M_STMT : mode;
        let v = ref self.emitExpr(x.a, st, CX_NONE);
        var rows = List<Row>();
        ref rows.push(Row { tests: [Test { expr: v, ty: st, pat: x.pat }], body: x.b });
        ref rows.push(Row { body: x.c });
        ref self.compileRows(rows, m0);
    }

    fn emitMatch(ref self, int e, int mode) {
        let x = self.ex(e);
        let st = self.derefTy(self.typeOf(x.a));
        if self.canNative(x.list, st) {
            ref self.emitNativeMatch(e, st, mode);
            return;
        }
        let v = ref self.emitExpr(x.a, st, CX_NONE);
        var rows = List<Row>();
        for ai in x.list {
            let a = self.arm(ai);
            ref rows.push(Row { tests: [Test { expr: v, ty: st, pat: a.pat }], guard: a.guard, body: a.body });
        }
        ref self.compileRows(rows, mode);
    }

    // canNative: every arm pattern is one Bismuth's match takes as it is.
    fn canNative(view self, view List<int> arms, view str st) : bool {
        for ai in arms {
            let a = self.arm(ai);
            if !self.nativePat(a.pat, st, true) { return false; }
        }
        true
    }

    fn nativePat(view self, int pid, view str st, bool top) : bool {
        let p = self.pt(pid);
        let h = types.head(st);
        match p.kind {
            ast.PK_WILD => true,
            ast.PK_IDENT => p.sub < 0,
            ast.PK_LIT | ast.PK_RANGE => h != "Option",
            ast.PK_REF => self.nativePat(p.subs[0], st, top),
            ast.PK_OR => {
                for s in p.subs {
                    let sp = self.subIdent(s);
                    if sp.kind == ast.PK_IDENT { return false; }
                    if !self.nativePat(s, st, top) { return false; }
                }
                true
            },
            ast.PK_PATH => {
                let last = p.segs[p.segs.len() - 1];
                if last == "None" { return h == "Option"; }
                h != "Option"
            },
            ast.PK_TUPLE_STRUCT | ast.PK_STRUCT => {
                if !top { return false; }
                let last = p.segs[p.segs.len() - 1];
                if last == "Some" { return h == "Option" && p.subs.len() == 1 && self.isSimpleBind(p.subs[0]); }
                if last == "Ok" || last == "Err" { return h == "Result" && p.subs.len() == 1 && self.isSimpleBind(p.subs[0]); }
                if !self.isUserEnum(st) { return false; }
                for s in p.subs {
                    if !self.isSimpleBind(s) { return false; }
                }
                true
            },
            _ => false,
        }
    }

    fn emitNativeMatch(ref self, int e, view str st, int mode) {
        let x = self.ex(e);
        let h = types.head(st);
        let v = ref self.emitExpr(x.a, st, CX_NONE);
        ref self.line("match {v} \{");
        // Option: the `null` arms go first, so a binding arm doesn't catch null
        var order = List<int>();
        if h == "Option" {
            for ai in x.list {
                let p = self.subIdent(self.arm(ai).pat);
                if p.kind == ast.PK_PATH { ref order.push(ai); }
            }
            for ai in x.list {
                let p = self.subIdent(self.arm(ai).pat);
                if p.kind != ast.PK_PATH { ref order.push(ai); }
            }
        } else {
            order = x.list;
        }
        for ai in order {
            let a = self.arm(ai);
            ref self.pushScope();
            let pat = ref self.nativePatText(a.pat, st);
            var guard = "";
            if a.guard >= 0 { guard = " if {ref self.emitExpr(a.guard, "bool", CX_NONE)}"; }
            let m = self.mark();
            ref self.emitArmBody(a.body, mode);
            let lines = ref self.takeFrom(m);
            ref self.popScope();
            ref self.line(self.armText("{pat}{guard}", lines, mode));
        }
        ref self.line("\}");
    }

    // armText puts a match arm's body after its pattern: one line inline,
    // more in a block.
    fn armText(view self, view str head, view List<str> lines, int mode) : str {
        if lines.len() == 0 { return "{head} => \{\},"; }
        if lines.len() == 1 && !lines[0].contains("\n") {
            let l = lines[0];
            if mode == M_VALUE && !l.endsWith(";") && !l.endsWith("\}") { return "{head} => {l},"; }
            if l.endsWith(";") && !l.startsWith("let ") && !l.startsWith("var ") && !l.startsWith("return") && !l.startsWith("break") && !l.startsWith("continue") && !l.contains(" = ") && !l.contains(" += ") && !l.contains(" -= ") {
                return "{head} => {l.sub(0, l.len() - 1)},";
            }
        }
        "{head} => \{\n{lines.join("\n")}\n\},"
    }

    fn emitArmBody(ref self, int body, int mode) {
        if body == -1 {
            if mode == M_VALUE { ref self.line("unreachable()"); }
            return;
        }
        if body == -2 {
            ref self.line("break;");
            return;
        }
        if body == -3 || body == -4 {
            ref self.line(body == -3 ? "true" : "false");
            return;
        }
        let b = self.ex(body);
        if b.kind == ast.EK_BLOCK {
            ref self.emitBlock(body, mode);
            return;
        }
        ref self.emitTail(body, mode);
    }

    // nativePatText writes a pattern Bismuth matches directly, declaring
    // its bindings.
    fn nativePatText(ref self, int pid, view str st) : str {
        let p = self.pt(pid);
        match p.kind {
            ast.PK_WILD => "_",
            ast.PK_IDENT => {
                // a unit variant or a constant named bare
                let td = self.ctx.syms.types.get(types.head(st));
                if td != null && td.kind == sy.TK_ENUM {
                    for v in td.variants {
                        if v.name == p.name { return v.name; }
                    }
                }
                if self.isConstName(p.name) { return ref self.constRef([p.name]); }
                var t = st;
                if types.head(st) == "Option" { t = types.arg(st, 0); }
                ref self.declare(p.name, t, p.mutable, 0)
            },
            ast.PK_REF => ref self.nativePatText(p.subs[0], st),
            ast.PK_LIT => ref self.emitExpr(p.expr, st, CX_NONE),
            ast.PK_RANGE => {
                let lo = p.lo >= 0 ? ref self.emitExpr(p.lo, st, CX_NONE) : "{self.bty(st)}.min";
                let hi = p.hi >= 0 ? ref self.emitExpr(p.hi, st, CX_NONE) : "{self.bty(st)}.max";
                if p.hi < 0 { return "{lo}..={hi}"; }
                p.inclusive ? "{lo}..={hi}" : "{lo}..{hi}"
            },
            ast.PK_OR => {
                var parts = List<str>();
                for s in p.subs { ref parts.push(ref self.nativePatText(s, st)); }
                parts.join(" | ")
            },
            ast.PK_PATH => {
                let last = p.segs[p.segs.len() - 1];
                if last == "None" { return "null"; }
                if self.isUserEnum(st) || p.segs.len() >= 2 && self.isUserEnum(p.segs[p.segs.len() - 2]) { return last; }
                ref self.constRef(p.segs)
            },
            ast.PK_TUPLE_STRUCT | ast.PK_STRUCT => {
                let last = p.segs[p.segs.len() - 1];
                if last == "Some" {
                    let sp = self.subIdent(p.subs[0]);
                    if sp.kind == ast.PK_WILD { return ref self.declare("_some", types.arg(st, 0), false, 0); }
                    return ref self.declare(sp.name, types.arg(st, 0), sp.mutable, 0);
                }
                if last == "Ok" || last == "Err" {
                    let sp = self.subIdent(p.subs[0]);
                    let t = last == "Ok" ? types.arg(st, 0) : types.arg(st, 1);
                    let n = sp.kind == ast.PK_IDENT ? ref self.declare(sp.name, t, sp.mutable, 0) : "_";
                    return "{last}({n})";
                }
                let vd = self.variantDef(st, last);
                var names = List<str>();
                let nf = vd.fieldTypes.len();
                for i in 0..nf { ref names.push("_"); }
                for i in 0..p.subs.len() {
                    var idx = i;
                    if p.kind == ast.PK_STRUCT {
                        idx = -1;
                        for j in 0..vd.fieldNames.len() {
                            if vd.fieldNames[j] == p.names[i] { idx = j; }
                        }
                        if idx < 0 { continue; }
                    }
                    if idx >= nf { continue; }
                    let sp = self.subIdent(p.subs[i]);
                    if sp.kind == ast.PK_IDENT { names[idx] = ref self.declare(sp.name, vd.fieldTypes[idx], sp.mutable, 0); }
                }
                if nf == 0 { return last; }
                "{last}({names.join(", ")})"
            },
            _ => "_",
        }
    }

    fn variantDef(view self, view str st, view str vname) : sy.VariantDef {
        let td = self.ctx.syms.types.get(types.head(st));
        if td != null {
            for v in td.variants {
                if v.name == vname { return v; }
            }
        }
        // a variant named without its enum's type known: search
        for k, d in self.ctx.syms.types {
            if d.kind != sy.TK_ENUM { continue; }
            for v in d.variants {
                if v.name == vname { return v; }
            }
        }
        sy.VariantDef { name: vname }
    }

    fn enumOfVariant(view self, view str vname) : str {
        for k, d in self.ctx.syms.types {
            if d.kind != sy.TK_ENUM { continue; }
            for v in d.variants {
                if v.name == vname { return k; }
            }
        }
        ""
    }

    // ------------------------------------------------------------ decision trees

    // compileRows writes first-match semantics for rows of pattern tests
    // as nested ifs and matches: Bismuth's match takes no nested patterns.
    fn compileRows(ref self, view List<Row> rowsIn, int mode) {
        if rowsIn.len() == 0 {
            if mode == M_VALUE { ref self.line("unreachable()"); }
            return;
        }
        var rows0 = List<Row>();
        for rr in rowsIn { ref rows0.push(ref self.simplifyRow(rr)); }
        let r = rows0[0];
        if r.tests.len() == 0 {
            ref self.pushScope();
            for i in 0..r.bindNames.len() {
                let bn = ref self.declare(r.bindNames[i], r.bindTys[i], r.bindMut[i], 0);
                if bn != r.bindExprs[i] { ref self.line("{r.bindMut[i] ? "var" : "let"} {bn} = {r.bindExprs[i]};"); }
            }
            if r.guard < 0 {
                ref self.emitArmBody(r.body, mode);
                ref self.popScope();
                return;
            }
            let g = ref self.emitExpr(r.guard, "bool", CX_NONE);
            ref self.line("if {g} \{");
            ref self.emitArmBody(r.body, mode);
            let rest = self.restRows(rows0);
            ref self.elseRows(rest, mode);
            ref self.popScope();
            return;
        }
        let t = r.tests[0];
        let p = self.subIdent(t.pat);
        let h = types.head(t.ty);
        let last = p.segs.len() > 0 ? p.segs[p.segs.len() - 1] : "";
        // Option layer
        if h == "Option" && (last == "Some" || last == "None") {
            var x = t.expr;
            if !isIdent(x) {
                var tn = "opt";
                if last == "Some" && p.subs.len() == 1 {
                    let sp = self.subIdent(p.subs[0]);
                    if sp.kind == ast.PK_IDENT && self.lookup(sp.name) == null { tn = sy.camel(sp.name); }
                }
                if tn == "opt" { tn = ref self.newTmp("opt"); }
                ref self.line("let {tn} = {x};");
                x = tn;
                for j in 0..rows0.len() {
                    for k in 0..rows0[j].bindExprs.len() {
                        if rows0[j].bindExprs[k] == t.expr { rows0[j].bindExprs[k] = x; }
                    }
                }
            }
            var some = List<Row>();
            var none = List<Row>();
            for row0 in rows0 {
                var row = row0;
                if row.tests.len() > 0 && row.tests[0].expr == t.expr {
                    let q = self.subIdent(row.tests[0].pat);
                    let ql = q.segs.len() > 0 ? q.segs[q.segs.len() - 1] : "";
                    if q.kind == ast.PK_WILD || q.kind == ast.PK_IDENT && q.sub < 0 && ql == "" {
                        var a = row;
                        a.tests[0] = Test { expr: x, ty: t.ty, pat: a.tests[0].pat };
                        ref some.push(a);
                        ref none.push(a);
                        continue;
                    }
                    if ql == "Some" && q.subs.len() == 1 {
                        var a = row;
                        a.tests[0] = Test { expr: x, ty: types.arg(t.ty, 0), pat: q.subs[0] };
                        ref some.push(a);
                        continue;
                    }
                    if ql == "None" {
                        var a = row;
                        ref a.tests.remove(0);
                        ref none.push(a);
                        continue;
                    }
                }
                ref some.push(row);
                ref none.push(row);
            }
            ref self.line("if {x} != null \{");
            ref self.compileRows(some, mode);
            ref self.elseRows(none, mode);
            return;
        }
        // enum variants / Ok / Err: one match on the scrutinee
        let isVariant = (p.kind == ast.PK_TUPLE_STRUCT || p.kind == ast.PK_STRUCT || p.kind == ast.PK_PATH || p.kind == ast.PK_IDENT) && (self.isUserEnum(t.ty) || last == "Ok" || last == "Err");
        if isVariant {
            ref self.compileVariantLayer(rows0, t, mode);
            return;
        }
        // literal, range, constant: a condition
        let c = ref self.condOf(t.expr, t.ty, t.pat);
        var yes = List<Row>();
        var no = List<Row>();
        for row in rows0 {
            if row.tests.len() > 0 && row.tests[0].expr == t.expr && self.samePat(row.tests[0].pat, t.pat) {
                var a = row;
                ref a.tests.remove(0);
                ref yes.push(a);
                continue;
            }
            ref yes.push(row);
            ref no.push(row);
        }
        ref self.line("if {c} \{");
        ref self.compileRows(yes, mode);
        ref self.elseRows(no, mode);
    }

    fn restRows(view self, view List<Row> rows) : List<Row> {
        var out = List<Row>();
        for i in 1..rows.len() { ref out.push(rows[i]); }
        out
    }

    // elseRows closes an `if` with the rows that remain, dropping an empty
    // else in statement code.
    fn elseRows(ref self, view List<Row> rows, int mode) {
        let m = self.mark();
        ref self.line("\} else \{");
        let m2 = self.mark();
        ref self.compileRows(rows, mode);
        if self.mark() == m2 {
            ref self.takeFrom(m);
        } else {
            // `} else { if ... }` reads better as `} else if ...`
            let body = ref self.takeFrom(m2);
            ref self.takeFrom(m);
            if body.len() >= 2 && body[0].startsWith("if ") && body[body.len() - 1] == "\}" && self.singleIf(body) {
                ref self.line("\} else {body[0]}");
                for i in 1..body.len() - 1 { ref self.line(body[i]); }
            } else {
                ref self.line("\} else \{");
                for l in body { ref self.line(l); }
            }
        }
        ref self.line("\}");
    }

    // singleIf: the lines are one if/else chain at their top level.
    fn singleIf(view self, view List<str> lines) : bool {
        var depth = 0;
        for i in 0..lines.len() {
            let l = lines[i];
            if depth == 0 && i > 0 && !l.startsWith("\}") { return false; }
            depth += braceDelta(l);
            if depth == 0 && i < lines.len() - 1 && !lines[i + 1].startsWith("\}") && l == "\}" { return false; }
        }
        true
    }

    fn samePat(view self, int a, int b) : bool {
        if a == b { return true; }
        let pa = self.pt(a);
        let pb = self.pt(b);
        if pa.kind != pb.kind { return false; }
        if pa.kind == ast.PK_LIT { return self.ex(pa.expr).text == self.ex(pb.expr).text && self.ex(pa.expr).kind == self.ex(pb.expr).kind; }
        if pa.kind == ast.PK_PATH { return pa.segs.join("::") == pb.segs.join("::"); }
        false
    }

    // condOf: a boolean test of a refutable, binding-free pattern.
    fn condOf(ref self, view str x, view str ty, int pid) : str {
        let p = self.subIdent(pid);
        match p.kind {
            ast.PK_LIT => "{x} == {ref self.emitExpr(p.expr, ty, CX_NONE)}",
            ast.PK_RANGE => {
                var parts = List<str>();
                if p.lo >= 0 { ref parts.push("{x} >= {ref self.emitExpr(p.lo, ty, CX_NONE)}"); }
                if p.hi >= 0 { ref parts.push("{x} {p.inclusive ? "<=" : "<"} {ref self.emitExpr(p.hi, ty, CX_NONE)}"); }
                parts.join(" && ")
            },
            ast.PK_OR => {
                var parts = List<str>();
                for s in p.subs {
                    let c = ref self.condOf(x, ty, s);
                    ref parts.push(c.contains("&&") ? "({c})" : c);
                }
                parts.join(" || ")
            },
            ast.PK_PATH => "{x} == {ref self.constRef(p.segs)}",
            ast.PK_IDENT => isAllCapsName(p.name) ? "{x} == {ref self.constRef([p.name])}" : "true",
            ast.PK_WILD | ast.PK_REST => "true",
            ast.PK_REF => p.subs.len() > 0 ? ref self.condOf(x, ty, p.subs[0]) : "true",
            ast.PK_TUPLE => {
                var parts = List<str>();
                for i, sp in p.subs {
                    let c = ref self.condOf("{x}.{i}", types.arg(ty, i), sp);
                    if c != "true" { ref parts.push(c.contains("||") ? "({c})" : c); }
                }
                parts.len() == 0 ? "true" : parts.join(" && ")
            },
            _ => {
                ref self.note(0, "pattern not translated");
                "true"
            },
        }
    }

    // simplifyRow turns irrefutable tests (bindings, tuples, structs) into
    // bindings and element tests, leaving refutable ones.
    fn simplifyRow(ref self, view Row r0) : Row {
        var r = r0;
        var out = List<Test>();
        var work = r.tests;
        var i = 0;
        while i < work.len() {
            let t = work[i];
            i += 1;
            let p = self.pt(t.pat);
            if p.kind == ast.PK_WILD || p.kind == ast.PK_REST { continue; }
            if p.kind == ast.PK_REF {
                ref work.push(Test { expr: t.expr, ty: t.ty, pat: p.subs[0] });
                continue;
            }
            if p.kind == ast.PK_IDENT {
                if self.isVariantName(t.ty, p.name) || self.isConstName(p.name) {
                    ref out.push(t);
                    continue;
                }
                ref r.bindNames.push(p.name);
                ref r.bindExprs.push(t.expr);
                ref r.bindTys.push(t.ty);
                ref r.bindMut.push(p.mutable);
                if p.sub >= 0 { ref work.push(Test { expr: t.expr, ty: t.ty, pat: p.sub }); }
                continue;
            }
            if p.kind == ast.PK_TUPLE {
                for k in 0..p.subs.len() { ref work.push(Test { expr: "{t.expr}.{k}", ty: types.arg(t.ty, k), pat: p.subs[k] }); }
                continue;
            }
            if (p.kind == ast.PK_STRUCT || p.kind == ast.PK_TUPLE_STRUCT) && self.isUserStruct(t.ty) {
                let td = self.ctx.syms.types.get(types.head(t.ty))!;
                for k in 0..p.subs.len() {
                    let fname = p.kind == ast.PK_STRUCT ? p.names[k] : "f{k}";
                    var fty = "";
                    for j in 0..td.fieldNames.len() {
                        if td.fieldNames[j] == fname { fty = td.fieldTypes[j]; }
                    }
                    ref work.push(Test { expr: "{t.expr}.{sy.camel(fname)}", ty: fty, pat: p.subs[k] });
                }
                continue;
            }
            // Box<T> scrutinee: test the boxed value
            if types.head(t.ty) == "Box" && !self.isUserStruct(types.arg(t.ty, 0)) {
                ref out.push(Test { expr: "{t.expr}.v", ty: types.arg(t.ty, 0), pat: t.pat });
                continue;
            }
            ref out.push(t);
        }
        r.tests = out;
        r
    }

    fn isVariantName(view self, view str ty, view str name) : bool {
        let td = self.ctx.syms.types.get(types.head(ty));
        if td == null || td.kind != sy.TK_ENUM { return false; }
        for v in td.variants {
            if v.name == name { return true; }
        }
        false
    }

    fn isConstName(view self, view str name) : bool {
        if !isAllCapsName(name) { return false; }
        for k, v in self.ctx.syms.consts {
            if k.endsWith("::{name}") { return true; }
        }
        false
    }

    // compileVariantLayer: a match on an enum (or result) scrutinee whose
    // arms continue with the rows of each variant.
    fn compileVariantLayer(ref self, view List<Row> rows0, view Test t, int mode) {
        let h = types.head(t.ty);
        var x = t.expr;
        var variants = List<str>();
        for row in rows0 {
            if row.tests.len() == 0 || row.tests[0].expr != t.expr { continue; }
            let q = self.subIdent(row.tests[0].pat);
            let ql = q.kind == ast.PK_IDENT ? q.name : (q.segs.len() > 0 ? q.segs[q.segs.len() - 1] : "");
            if ql != "" && !variants.contains(ql) && (q.kind != ast.PK_IDENT || self.isVariantName(t.ty, ql)) { ref variants.push(ql); }
        }
        ref self.line("match {x} \{");
        var all = List<str>();
        if h == "Result" {
            all = ["Ok", "Err"];
        } else {
            let td = self.ctx.syms.types.get(h);
            if td != null {
                for v in td.variants { ref all.push(v.name); }
            }
        }
        for vn in variants {
            var vd = sy.VariantDef { name: vn };
            if h == "Result" {
                vd.kind = 1;
                ref vd.fieldTypes.push(vn == "Ok" ? types.arg(t.ty, 0) : types.arg(t.ty, 1));
                ref vd.fieldNames.push("v0");
            } else {
                vd = self.variantDef(t.ty, vn);
            }
            let nf = vd.fieldTypes.len();
            // field names: the first row's binding names where it binds one
            var fnames = List<str>();
            var used = List<bool>();
            for k in 0..nf {
                ref fnames.push("");
                ref used.push(false);
            }
            var sub = List<Row>();
            for row in rows0 {
                if row.tests.len() == 0 || row.tests[0].expr != t.expr {
                    ref sub.push(row);
                    continue;
                }
                let q = self.subIdent(row.tests[0].pat);
                if q.kind == ast.PK_WILD {
                    var a = row;
                    ref a.tests.remove(0);
                    ref sub.push(a);
                    continue;
                }
                let ql = q.kind == ast.PK_IDENT ? q.name : (q.segs.len() > 0 ? q.segs[q.segs.len() - 1] : "");
                if q.kind == ast.PK_IDENT && !self.isVariantName(t.ty, ql) {
                    ref sub.push(row);
                    continue;
                }
                if ql != vn { continue; }
                var a = row;
                ref a.tests.remove(0);
                for i in 0..q.subs.len() {
                    var idx = i;
                    if q.kind == ast.PK_STRUCT {
                        idx = -1;
                        for j in 0..vd.fieldNames.len() {
                            if vd.fieldNames[j] == q.names[i] { idx = j; }
                        }
                    }
                    if idx < 0 || idx >= nf { continue; }
                    let sp = self.subIdent(q.subs[i]);
                    if sp.kind == ast.PK_WILD { continue; }
                    used[idx] = true;
                    if fnames[idx] == "" && sp.kind == ast.PK_IDENT && sp.sub < 0 && self.lookup(sp.name) == null { fnames[idx] = sy.camel(sp.name); }
                    ref a.tests.insert(0, Test { expr: "#{idx}", ty: vd.fieldTypes[idx], pat: q.subs[i] });
                }
                ref sub.push(a);
            }
            ref self.pushScope();
            var binds = List<str>();
            for k in 0..nf {
                if !used[k] {
                    ref binds.push("_");
                    continue;
                }
                if fnames[k] == "" { fnames[k] = ref self.newTmp("f"); }
                ref binds.push(fnames[k]);
            }
            // field placeholders "#k" -> the bound name
            var sub2 = List<Row>();
            for row in sub {
                var a = row;
                for j in 0..a.tests.len() {
                    if a.tests[j].expr.startsWith("#") {
                        let k = a.tests[j].expr.sub(1, a.tests[j].expr.len()).parseInt().or(0);
                        a.tests[j].expr = fnames[k];
                    }
                }
                ref sub2.push(a);
            }
            let head = nf == 0 ? vn : "{vn}({binds.join(", ")})";
            let m = self.mark();
            ref self.compileRows(sub2, mode);
            let lines = ref self.takeFrom(m);
            ref self.popScope();
            ref self.line(self.armText(head, lines, mode));
        }
        if variants.len() < all.len() || all.len() == 0 {
            var rest = List<Row>();
            for row in rows0 {
                if row.tests.len() == 0 || row.tests[0].expr != t.expr {
                    ref rest.push(row);
                    continue;
                }
                let q = self.subIdent(row.tests[0].pat);
                if q.kind == ast.PK_WILD || q.kind == ast.PK_IDENT && !self.isVariantName(t.ty, q.name) { ref rest.push(row); }
            }
            let m = self.mark();
            ref self.compileRows(rest, mode);
            let lines = ref self.takeFrom(m);
            ref self.line(self.armText("_", lines, mode));
        }
        ref self.line("\}");
    }
}

struct Test {
    str expr = "";
    str ty = "";
    int pat = -1;
}

struct Row {
    List<Test> tests = List<Test>();
    List<str> bindNames = List<str>();
    List<str> bindExprs = List<str>();
    List<str> bindTys = List<str>();
    List<bool> bindMut = List<bool>();
    int guard = -1;
    int body = -1;          // -1: nothing, -2: break
}

fn isIdent(view str s) : bool {
    if s == "" { return false; }
    for i in 0..s.len() {
        let c = s.byteAt(i);
        let ok = c == 95 || c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122;
        if !ok { return false; }
    }
    !(s.byteAt(0) >= 48 && s.byteAt(0) <= 57)
}

fn isAllCapsName(view str s) : bool {
    if s.len() < 2 { return false; }
    for i in 0..s.len() {
        let c = s.byteAt(i);
        if c >= 97 && c <= 122 { return false; }
    }
    true
}

// braceDelta counts `{` minus `}` outside string and char literals.
fn braceDelta(view str l) : int {
    var d = 0;
    var inStr = false;
    var i = 0;
    while i < l.len() {
        let c = l.byteAt(i);
        if inStr {
            if c == 92 { i += 2; continue; }
            if c == 34 { inStr = false; }
            i += 1;
            continue;
        }
        if c == 34 { inStr = true; }
        else if c == 39 && i + 2 < l.len() && (l.byteAt(i + 2) == 39 || l.byteAt(i + 1) == 92) {
            // char literal
            i += l.byteAt(i + 1) == 92 ? 4 : 3;
            continue;
        }
        else if c == 47 && i + 1 < l.len() && l.byteAt(i + 1) == 47 { break; }
        else if c == 123 || c == 40 || c == 91 { d += 1; }
        else if c == 125 || c == 41 || c == 93 { d -= 1; }
        i += 1;
    }
    d
}

// reindent lays out generated lines by their bracket depth.
fn reindent(view str src) : str {
    var b = StrBuf.new();
    var depth = 0;
    for raw in src.split("\n") {
        let l = raw.trim();
        if l == "" {
            ref b.write("\n");
            continue;
        }
        var lead = 0;
        var i = 0;
        while i < l.len() && (l.byteAt(i) == 125 || l.byteAt(i) == 41 || l.byteAt(i) == 93) {
            lead += 1;
            i += 1;
        }
        var ind = depth - lead;
        if ind < 0 { ind = 0; }
        ref b.write("    ".repeat(ind));
        ref b.write(l);
        ref b.write("\n");
        depth += braceDelta(l);
        if depth < 0 { depth = 0; }
    }
    b.str()
}

// ---------------------------------------------------------------- expressions

fn binPrec(view str op) : int {
    if op == "||" { return 1; }
    if op == "&&" { return 2; }
    if op == "==" || op == "!=" || op == "<" || op == ">" || op == "<=" || op == ">=" { return 3; }
    if op == "|" { return 4; }
    if op == "^" { return 5; }
    if op == "&" { return 6; }
    if op == "<<" || op == ">>" { return 7; }
    if op == "+" || op == "-" { return 8; }
    if op == "*" || op == "/" || op == "%" { return 9; }
    10
}

impl Em {
    fn emitExpr(ref self, int e, view str want, int cx) : str {
        if e < 0 { return ""; }
        let x = self.ex(e);
        match x.kind {
            ast.EK_INT => {
                var t = x.text.replace("_", "");
                let suf = x.suffix;
                if suf == "f64" || suf == "f32" { return "{t}.0"; }
                if suf != "" && suf != "i32" && suf != "i64" && suf != "isize" && suf != "usize" && suf != "i128" { return "{t}{types.intName(suf)}"; }
                if types.isFloatName(want) { return "{t}.0"; }
                t
            },
            ast.EK_FLOAT => {
                var t = x.text.replace("_", "");
                if t.endsWith(".") { t = "{t}0"; }
                if x.suffix == "f32" { return "{t}f32"; }
                if x.suffix == "f64" {
                    if !t.contains(".") && !t.contains("e") { t = "{t}.0"; }
                    return "f64({t})";
                }
                if !t.contains(".") && !t.contains("e") { t = "{t}.0"; }
                t
            },
            ast.EK_STR => fmtstr.quote(x.text),
            ast.EK_BYTE_STR => "{fmtstr.quote(x.text)}.bytes()",
            ast.EK_CHAR => {
                if x.suffix == "u8" {
                    let code = x.text.len() > 0 ? x.text.byteAt(0) : 0;
                    return "{code}u8";
                }
                charLit(x.text)
            },
            ast.EK_BOOL => x.text,
            ast.EK_PATH => ref self.emitPath(e, want),
            ast.EK_PAREN => {
                let inner = ref self.emitExpr(x.a, want, cx);
                let ik = self.ex(x.a).kind;
                if ik == ast.EK_BINARY || ik == ast.EK_CAST || ik == ast.EK_UNARY || ik == ast.EK_RANGE { return "({inner})"; }
                inner
            },
            ast.EK_UNARY => ref self.emitUnary(e, want),
            ast.EK_REF => ref self.emitExpr(x.a, want, cx),
            ast.EK_BINARY => ref self.emitBinary(e, want),
            ast.EK_ASSIGN => {
                ref self.emitAssign(e);
                ""
            },
            ast.EK_CALL => ref self.emitCall(e, want, cx),
            ast.EK_METHOD => ref self.emitMethod(e, want),
            ast.EK_FIELD => ref self.emitField(e),
            ast.EK_INDEX => ref self.emitIndex(e, want),
            ast.EK_STRUCT => ref self.emitStructLit(e, want),
            ast.EK_TUPLE => {
                if x.list.len() == 0 { return ""; }
                var parts = List<str>();
                for i in 0..x.list.len() { ref parts.push(ref self.emitExpr(x.list[i], types.arg(want, i), CX_NONE)); }
                "({parts.join(", ")})"
            },
            ast.EK_ARRAY => {
                var et = types.iterElem(want);
                if et == "" { et = types.iterElem(self.typeOf(e)); }
                if x.list.len() == 0 { return "List<{self.bty(et == "" ? "i32" : et)}>()"; }
                var parts = List<str>();
                for a in x.list { ref parts.push(ref self.emitExpr(a, et, CX_NONE)); }
                "[{parts.join(", ")}]"
            },
            ast.EK_ARRAY_REPEAT => {
                let et = types.iterElem(want);
                let v = ref self.emitExpr(x.a, et, CX_NONE);
                let n = ref self.emitExpr(x.b, "usize", CX_NONE);
                "{self.helper("rsRepeat")}({v}, {n})"
            },
            ast.EK_RANGE => {
                // a range used as a value: a list
                let rt = self.typeOf(e);
                var et = types.arg(rt, 0);
                let wt = types.iterElem(want);
                if wt != "" && types.isIntName(wt) { et = wt; }
                let a = x.a >= 0 ? ref self.emitExpr(x.a, et, CX_NONE) : "0";
                var b = x.b >= 0 ? ref self.emitExpr(x.b, et, CX_NONE) : "int.max";
                if x.flag { b = "{b} + 1"; }
                ref self.rangeList(a, b, et)
            },
            ast.EK_BLOCK | ast.EK_IF | ast.EK_IF_LET | ast.EK_MATCH => ref self.exprFromControl(e, want),
            ast.EK_LOOP => {
                // loop with break value
                let t = want != "" ? want : ref self.loopValueType(e);
                let res = ref self.newTmp("result");
                ref self.line("var {self.bty(t)} {res} = {self.zeroOf(t)};");
                ref self.loops.push(LoopCtx { label: x.text, result: res, resultTy: t });
                let m = self.mark();
                ref self.emitBlock(x.b, M_STMT);
                let lines = ref self.takeFrom(m);
                let lc = ref self.loops.pop() ?? LoopCtx {};
                ref self.finishLoop(lc, "loop \{", lines);
                res
            },
            ast.EK_WHILE | ast.EK_WHILE_LET | ast.EK_FOR => {
                ref self.emitStmtExpr(e);
                ""
            },
            ast.EK_CLOSURE => {
                var pts = List<str>();
                if types.head(want) == "fn" {
                    let a = types.args(want);
                    for i in 0..a.len() - 1 { ref pts.push(a[i]); }
                }
                ref self.emitClosure(e, pts, types.head(want) == "fn" ? types.args(want)[types.args(want).len() - 1] : "")
            },
            ast.EK_RETURN => {
                ref self.emitReturn(e);
                ""
            },
            ast.EK_BREAK | ast.EK_CONTINUE => {
                ref self.emitBreak(e);
                ""
            },
            ast.EK_CAST => ref self.emitCast(e),
            ast.EK_TRY => ref self.emitTry(e, want),
            ast.EK_MACRO => ref self.emitMacro(e, want, false),
            ast.EK_AWAIT => "await {ref self.emitExpr(x.a, want, cx)}",
            ast.EK_LET => {
                ref self.note(x.line, "`let` inside a condition is not translated");
                "false"
            },
            _ => {
                ref self.note(x.line, "expression `{x.text}` not translated");
                "todo()"
            },
        }
    }

    fn loopValueType(ref self, int e) : str {
        let tree = self.ctx.mods[self.ti].tree;
        for i in e..tree.exprs.len() {
            let x = tree.exprs[i];
            if x.kind == ast.EK_BREAK && x.a >= 0 { return self.typeOf(x.a); }
        }
        for i in 0..e {
            let x = tree.exprs[i];
            if x.kind == ast.EK_BREAK && x.a >= 0 { return self.typeOf(x.a); }
        }
        "i32"
    }

    fn rangeList(ref self, view str a, view str b, view str et) : str {
        var aa = a;
        var bb = b;
        if types.isIntName(et) && types.intName(et) != "int" {
            if isNumText(aa) { aa = "{aa}{types.intName(et)}"; }
            if isNumText(bb) { bb = "{bb}{types.intName(et)}"; }
        }
        "{self.helper("rsRange")}({aa}, {bb})"
    }

    // exprFromControl writes if / match / block in value position: the
    // lines of the statement form, as one expression.
    fn exprFromControl(ref self, int e, view str want) : str {
        let saveWant = self.wantTy;
        self.wantTy = want;
        let m = self.mark();
        let x = self.ex(e);
        if x.kind == ast.EK_BLOCK {
            ref self.emitBlock(e, M_VALUE);
        } else {
            ref self.emitControl(e, M_VALUE);
        }
        let lines = ref self.takeFrom(m);
        self.wantTy = saveWant;
        if lines.len() == 1 { return lines[0]; }
        let first = lines.len() > 0 ? lines[0] : "";
        if x.kind != ast.EK_BLOCK && (first.startsWith("if ") || first.startsWith("match ")) && self.oneConstruct(lines) {
            return lines.join("\n");
        }
        // statements before the value: a block expression
        "\{\n{lines.join("\n")}\n\}"
    }

    fn oneConstruct(view self, view List<str> lines) : bool {
        var depth = 0;
        for i in 0..lines.len() {
            depth += braceDelta(lines[i]);
            if depth == 0 && i < lines.len() - 1 { return false; }
        }
        true
    }

    fn emitUnary(ref self, int e, view str want) : str {
        let x = self.ex(e);
        if x.op == "*" {
            let t = self.typeOf(x.a);
            let inner = ref self.emitExpr(x.a, want, CX_NONE);
            if types.head(t) == "Box" && !self.isUserStruct(types.arg(t, 0)) && !self.isDynTrait(types.arg(t, 0)) { return "{inner}.v"; }
            if self.isLockGuard(x.a) {
                let m = ref self.emitExpr(self.ex(self.ex(x.a).a).a, "", CX_NONE);
                return "{m}.get()";
            }
            return inner;
        }
        let inner = ref self.emitExpr(x.a, want, CX_NONE);
        let ik = self.ex(x.a).kind;
        let wrap = ik == ast.EK_BINARY || ik == ast.EK_CAST || ik == ast.EK_RANGE;
        let v = wrap ? "({inner})" : inner;
        if x.op == "!" {
            let t = self.typeOf(x.a);
            if types.isIntName(t) { return "~{v}"; }
            return "!{v}";
        }
        "{x.op}{v}"
    }

    fn emitBinary(ref self, int e, view str want) : str {
        let x = self.ex(e);
        let op = x.op;
        let lt = self.derefTy(self.typeOf(x.a));
        let rt = self.derefTy(self.typeOf(x.b));
        // String + &str
        if op == "+" && lt == "str" {
            let l = ref self.emitExpr(x.a, "str", CX_NONE);
            let r = ref self.emitExpr(x.b, "str", CX_NONE);
            return "\"{self.interp(l)}{self.interp(r)}\"";
        }
        let isCmp = op == "==" || op == "!=" || op == "<" || op == ">" || op == "<=" || op == ">=";
        var lw = isCmp || op == "&&" || op == "||" ? "" : want;
        var rw = lw;
        if isCmp || op == "+" || op == "-" || op == "*" || op == "/" || op == "%" {
            // a literal takes the other side's type
            if self.isLiteralish(x.a) && !self.isLiteralish(x.b) { lw = rt; rw = rt; }
            else if self.isLiteralish(x.b) && !self.isLiteralish(x.a) { rw = lt; lw = lt; }
        }
        // x == None
        if (op == "==" || op == "!=") && self.isNonePath(x.b) {
            let l = ref self.emitExpr(x.a, lw, CX_NONE);
            return "{l} {op} null";
        }
        var l = ref self.emitExpr(x.a, lw, CX_NONE);
        var r = ref self.emitExpr(x.b, rw, CX_NONE);
        // Box<T> compared/added with T
        if types.head(lt) == "Box" && !self.isUserStruct(types.arg(lt, 0)) && types.head(rt) != "Box" { l = "{l}.v"; }
        if types.head(rt) == "Box" && !self.isUserStruct(types.arg(rt, 0)) && types.head(lt) != "Box" { r = "{r}.v"; }
        let p = binPrec(op);
        let la = self.ex(x.a);
        let rb = self.ex(x.b);
        if la.kind == ast.EK_BINARY && binPrec(la.op) < p || la.kind == ast.EK_CAST && false { l = "({l})"; }
        if rb.kind == ast.EK_BINARY && binPrec(rb.op) <= p { r = "({r})"; }
        if la.kind == ast.EK_RANGE { l = "({l})"; }
        // `a < b` where a is a generic call can parse as type arguments: keep it plain
        "{l} {op} {r}"
    }

    fn isNonePath(view self, int e) : bool {
        let x = self.ex(e);
        x.kind == ast.EK_PATH && x.segs.len() > 0 && x.segs[x.segs.len() - 1] == "None"
    }

    fn emitField(ref self, int e) : str {
        let x = self.ex(e);
        let t = self.typeOf(x.a);
        var r = ref self.emitExpr(x.a, "", CX_NONE);
        let ak = self.ex(x.a).kind;
        if ak == ast.EK_BINARY || ak == ast.EK_UNARY || ak == ast.EK_CAST { r = "({r})"; }
        let f = x.text;
        if f.len() > 0 && f.byteAt(0) >= 48 && f.byteAt(0) <= 57 {
            // tuple index, or a tuple struct's field
            let bt = self.derefTy(t);
            if self.isUserStruct(bt) { return "{r}.f{f}"; }
            return "{r}.{f}";
        }
        let bt = self.derefTy(t);
        if types.head(t) == "Box" && !self.isUserStruct(bt) && !self.isDynTrait(bt) { r = "{r}.v"; }
        "{r}.{sy.camel(f)}"
    }

    fn emitIndex(ref self, int e, view str want) : str {
        let x = self.ex(e);
        let t = self.derefTy(self.typeOf(x.a));
        let r = ref self.emitExpr(x.a, "", CX_NONE);
        let ix = self.ex(x.b);
        if ix.kind == ast.EK_RANGE {
            let a = ix.a >= 0 ? ref self.emitExpr(ix.a, "usize", CX_NONE) : "0";
            var b = ix.b >= 0 ? ref self.emitExpr(ix.b, "usize", CX_NONE) : "{r}.len()";
            if ix.flag { b = "{b} + 1"; }
            if t == "str" { return "{r}.sub({a}, {b})"; }
            return "{r}.sub({a}, {b}).toList()";
        }
        let h = types.head(t);
        if h == "HashMap" || h == "BTreeMap" {
            let k = ref self.emitExpr(x.b, types.arg(t, 0), CX_NONE);
            return "{r}.get({k})!";
        }
        if t == "str" {
            let i = ref self.emitExpr(x.b, "usize", CX_NONE);
            return "{r}.byteAt({i})";
        }
        let i = ref self.emitExpr(x.b, "usize", CX_NONE);
        "{r}[{i}]"
    }

    fn emitStructLit(ref self, int e, view str want) : str {
        let x = self.ex(e);
        var name = x.segs[x.segs.len() - 1];
        if name == "Self" { name = self.fc.selfType; }
        // enum struct variant: Expr::Bin { op, lhs, rhs }
        if x.segs.len() >= 2 {
            var en = x.segs[x.segs.len() - 2];
            if en == "Self" { en = self.fc.selfType; }
            if self.isUserEnum(en) {
                let vd = self.variantDef(en, name);
                var vals = List<str>();
                for i in 0..vd.fieldNames.len() {
                    var v = "";
                    for j in 0..x.names.len() {
                        if x.names[j] == vd.fieldNames[i] { v = ref self.emitExpr(x.list[j], vd.fieldTypes[i], CX_NONE); }
                    }
                    if v == "" { v = self.zeroOf(vd.fieldTypes[i]); }
                    ref vals.push(v);
                }
                ref self.useTypeModule(en);
                return "{sy.typeName(en)}.{name}({vals.join(", ")})";
            }
        }
        let td = self.ctx.syms.types.get(name);
        var parts = List<str>();
        for i in 0..x.names.len() {
            var ft = "";
            if td != null {
                for j in 0..td.fieldNames.len() {
                    if td.fieldNames[j] == x.names[i] { ft = td.fieldTypes[j]; }
                }
            }
            let v = ref self.emitExpr(x.list[i], ft, CX_NONE);
            ref parts.push("{sy.camel(x.names[i])}: {v}");
        }
        if x.b >= 0 {
            let bx = self.ex(x.b);
            let isDefault = bx.kind == ast.EK_CALL && (self.callName(bx.a) == "default");
            if !isDefault {
                // ..base: copy the other fields from it
                let base = ref self.emitExpr(x.b, name, CX_NONE);
                if td != null {
                    for f in td.fieldNames {
                        if !x.names.contains(f) { ref parts.push("{sy.camel(f)}: {base}.{sy.camel(f)}"); }
                    }
                }
            }
        }
        ref self.useTypeModule(name);
        var tn = sy.typeName(name);
        let wa = types.args(self.resolveAlias(want));
        if td != null && td.generics.len() > 0 && types.head(want) == name && wa.len() > 0 { tn = self.bty(want); }
        if parts.len() == 0 { return "{tn} \{\}"; }
        "{tn} \{ {parts.join(", ")} \}"
    }

    fn emitCast(ref self, int e) : str {
        let x = self.ex(e);
        let to = self.canon(x.ty);
        let from = self.derefTy(self.typeOf(x.a));
        var v = ref self.emitExpr(x.a, from, CX_NONE);
        let ak = self.ex(x.a).kind;
        if from == to { return v; }
        let bto = self.bty(to);
        let bfrom = types.isIntName(from) ? types.intName(from) : from;
        if bto == bfrom { return v; }
        if self.isLiteralish(x.a) && types.isNumName(to) && self.ex(x.a).kind == ast.EK_INT && types.isIntName(to) {
            return "{bto}({v})";
        }
        if from == "char" && types.isIntName(to) {
            if bto == "u32" || bto == "int" || bto == "u64" { return "{bto}(u32({v}))"; }
            return "{bto}.wrap(u32({v}))";
        }
        if to == "char" {
            if bfrom == "u32" { return "char({v})"; }
            return "char(u32({v}))";
        }
        if self.isUserEnum(from) {
            return "{bto}({v}.value())";
        }
        if to == "bool" { return "{v} != 0"; }
        if types.isIntName(from) && types.isIntName(to) {
            // narrowing or changing sign wraps, as `as` does
            if intWidth(bto) < intWidth(bfrom) || isSigned(bto) != isSigned(bfrom) { return "{bto}.wrap({v})"; }
            return "{bto}({v})";
        }
        if types.isFloatName(from) && types.isIntName(to) {
            if ak == ast.EK_CALL || ak == ast.EK_METHOD || ak == ast.EK_PATH || ak == ast.EK_FIELD || ak == ast.EK_PAREN { return "{bto}({v})"; }
            return "{bto}({v})";
        }
        "{bto}({v})"
    }

    // emitTry: Rust's `?`.
    fn emitTry(ref self, int e, view str want) : str {
        let x = self.ex(e);
        let inner = self.ex(x.a);
        let it = self.typeOf(x.a);
        let fr = self.fc.ret;
        // x.map_err(|e| ...)?  ->  match x { Ok(v) => v, Err(e) => { return ...; } }
        if inner.kind == ast.EK_METHOD && inner.text == "map_err" && inner.list.len() == 1 {
            let src = ref self.emitExpr(inner.a, "", CX_NONE);
            let st = self.typeOf(inner.a);
            let cl = self.ex(inner.list[0]);
            ref self.pushScope();
            var en = "e";
            if cl.kind == ast.EK_CLOSURE && cl.pats.len() == 1 {
                let p = self.subIdent(cl.pats[0]);
                if p.kind == ast.PK_IDENT { en = ref self.declare(p.name, self.errOf(st), false, 0); } else { en = "_"; }
            }
            let body = cl.kind == ast.EK_CLOSURE ? ref self.emitExpr(cl.a, types.arg(fr, 1), CX_NONE) : "\"error\"";
            ref self.popScope();
            let tmp = ref self.newTmp("v");
            ref self.line("let {tmp} = match {src} \{\nOk(ok) => ok,\nErr({en}) => \{ return {body}; \},\n\};");
            return tmp;
        }
        let v = ref self.emitExpr(x.a, "", CX_NONE);
        if types.head(it) == "Option" { return "{v}?"; }
        if types.head(it) == "Result" && types.head(fr) == "Result" {
            let ie = self.errTy(types.arg(it, 1));
            let fe = self.errTy(types.arg(fr, 1));
            if ie == fe || it == "" { return "{v}?"; }
            if fe == "str" {
                let tmp = ref self.newTmp("v");
                ref self.line("let {tmp} = match {v} \{\nOk(ok) => ok,\nErr(err) => \{ return \"\{err\}\"; \},\n\};");
                return tmp;
            }
            // impl From<ie> for fe
            let conv = self.findFrom(fe, ie);
            if conv != "" {
                let tmp = ref self.newTmp("v");
                ref self.line("let {tmp} = match {v} \{\nOk(ok) => ok,\nErr(err) => \{ return {fe}.{conv}(err); \},\n\};");
                return tmp;
            }
            ref self.note(x.line, "`?` converts {ie} into {fe}: give {fe} a `from {ie}` variant");
        }
        "{v}?"
    }

    fn errOf(view self, view str t) : str {
        if types.head(t) == "Result" { return types.arg(t, 1); }
        "str"
    }

    // ------------------------------------------------------------ paths

    fn emitPath(ref self, int e, view str want) : str {
        let x = self.ex(e);
        let segs = x.segs;
        let n = segs.len();
        let last = segs[n - 1];
        if n == 1 {
            if last == "None" { return "null"; }
            if last == "self" { return "self"; }
            let l = self.lookup(last);
            if l != null { return l.bname; }
            if last == "Self" { return sy.typeName(self.fc.selfType); }
            // unit struct value
            let td = self.ctx.syms.types.get(last);
            if td != null && td.kind == sy.TK_STRUCT {
                ref self.useTypeModule(last);
                return "{sy.typeName(last)} \{\}";
            }
            // unit variant brought in by `use Enum::*`
            let en = self.enumOfVariant(last);
            if en != "" && !self.isConstName(last) { return "{sy.typeName(en)}.{last}"; }
            return ref self.itemRef(segs);
        }
        let prev = segs[n - 2];
        // numeric constants
        if prev == "consts" {
            let isF32 = n >= 3 && segs[n - 3] == "f32";
            if last == "PI" { return isF32 ? "PI" : "3.141592653589793"; }
            if last == "E" { return isF32 ? "E" : "2.718281828459045"; }
            if last == "TAU" { return isF32 ? "TAU" : "6.283185307179586"; }
            if last == "SQRT_2" { return "1.4142135623730951"; }
            if last == "LN_2" { return "0.6931471805599453"; }
            if last == "FRAC_PI_2" { return "1.5707963267948966"; }
        }
        if types.isNumName(prev) {
            let bt = types.isIntName(prev) ? types.intName(prev) : prev;
            if prev == "i32" && (last == "MAX" || last == "MIN") { return last == "MAX" ? "2147483647" : "-2147483648"; }
            if last == "MAX" { return "{bt}.max"; }
            if last == "MIN" { return "{bt}.min"; }
            if last == "INFINITY" { return "(1.0 / 0.0)"; }
            if last == "NEG_INFINITY" { return "(-1.0 / 0.0)"; }
            if last == "NAN" { return "(0.0 / 0.0)"; }
            if last == "EPSILON" { return prev == "f32" ? "1.1920929e-7f32" : "2.220446049250313e-16"; }
            if last == "BITS" { return "{intWidth(bt)}"; }
        }
        if prev == "Ordering" {
            if last == "Less" { return "-1"; }
            if last == "Equal" { return "0"; }
            if last == "Greater" { return "1"; }
        }
        var tn = prev;
        if tn == "Self" { tn = self.fc.selfType; }
        // Enum::Variant (unit) or as a constructor function
        if self.isUserEnum(tn) {
            ref self.useTypeModule(tn);
            return "{sy.typeName(tn)}.{last}";
        }
        // Type::method used as a value
        let td = self.ctx.syms.types.get(tn);
        if td != null {
            ref self.useTypeModule(tn);
            return "{sy.typeName(tn)}.{sy.camel(last)}";
        }
        if last == "new" && (tn == "String" || tn == "Vec") { return "List<int>.new"; }
        ref self.itemRef(segs)
    }

    // itemRef names a module-level function or constant, qualified when it
    // lives in another module.
    fn itemRef(ref self, view List<str> segs) : str {
        let n = segs.len();
        let name = segs[n - 1];
        let key = self.resolveItem(segs);
        let isConst = self.ctx.syms.consts.has(key);
        let bname = isConst ? sy.constName(name) : sy.camel(name);
        let modKey = key.contains("::") ? key.sub(0, key.rfind("::")!) : "";
        if modKey == "" || modKey == self.modKey() || !self.isModule(modKey) { return bname; }
        let alias = ref self.useModuleOf(modKey);
        alias == "" ? bname : "{alias}.{bname}"
    }

    fn constRef(ref self, view List<str> segs) : str {
        if segs.len() >= 2 {
            var tn = segs[segs.len() - 2];
            if tn == "Self" { tn = self.fc.selfType; }
            if self.isUserEnum(tn) { return segs[segs.len() - 1]; }
        }
        ref self.itemRef(segs)
    }

    fn isModule(view self, view str key) : bool {
        for m in self.ctx.mods {
            if m.key == key { return true; }
        }
        false
    }

    // useModuleOf imports a module of this crate and gives its alias.
    fn useModuleOf(ref self, view str key) : str {
        if key == self.modKey() { return ""; }
        for m in self.ctx.mods {
            if m.key == key {
                if m.bpath == "" { return ""; }
                let alias = m.bpath.contains(".") ? m.bpath.sub(m.bpath.rfind(".")! + 1, m.bpath.len()) : m.bpath;
                ref self.imports.set(m.bpath, alias);
                return alias;
            }
        }
        ""
    }

    fn useTypeModule(ref self, view str tn) {
        let td = self.ctx.syms.types.get(tn);
        if td != null && td.mod != self.modKey() && self.isModule(td.mod) { ref self.useModuleOf(td.mod); }
    }

    // resolveItem gives the crate key ("mod::name") a path names.
    fn resolveItem(view self, view List<str> segs) : str {
        let n = segs.len();
        let name = segs[n - 1];
        if n == 1 {
            let local = "{self.modKey()}::{name}";
            if self.ctx.syms.fns.has(local) || self.ctx.syms.consts.has(local) { return local; }
            // brought in by `use`
            let u = self.useTarget(name);
            if u != "" { return u; }
            // an inline module's item, flattened here
            for k, v in self.ctx.syms.fns {
                if k.endsWith("::{name}") && k.startsWith(self.modKey()) { return k; }
            }
            return local;
        }
        var prefix = List<str>();
        for i in 0..n - 1 { ref prefix.push(segs[i]); }
        let mk = self.resolveMod(prefix);
        if mk == "" { return "{self.modKey()}::{name}"; }
        "{mk}::{name}"
    }

    // useTarget follows the current module's `use` items for a name.
    fn useTarget(view self, view str name) : str {
        let tree = self.ctx.mods[self.ti].tree;
        for ix in self.ctx.mods[self.ti].items {
            let it = tree.items[ix];
            if it.kind != ast.IK_USE { continue; }
            for u in it.uses {
                if u.path.len() == 0 { continue; }
                let last = u.path[u.path.len() - 1];
                if u.glob {
                    let mk = self.resolveMod(u.path);
                    if mk != "" && (self.ctx.syms.fns.has("{mk}::{name}") || self.ctx.syms.consts.has("{mk}::{name}")) { return "{mk}::{name}"; }
                    continue;
                }
                let local = u.alias != "" ? u.alias : last;
                if local != name { continue; }
                var prefix = List<str>();
                for i in 0..u.path.len() - 1 { ref prefix.push(u.path[i]); }
                let mk = self.resolveMod(prefix);
                if mk != "" { return "{mk}::{last}"; }
            }
        }
        ""
    }

    // resolveMod turns a module path (crate::a::b, super::x, a lib name, a
    // `use`d module) into a module key.
    fn resolveMod(view self, view List<str> segs) : str {
        if segs.len() == 0 { return ""; }
        let me = self.ctx.mods[self.ti];
        var cur = "";
        var i = 0;
        let first = segs[0];
        if first == "crate" {
            cur = me.crateRoot;
            i = 1;
        } else if first == "self" {
            cur = me.key;
            i = 1;
        } else if first == "super" {
            cur = me.parentKey != "" ? me.parentKey : me.key;
            i = 1;
            while i < segs.len() && segs[i] == "super" {
                cur = self.parentOf(cur);
                i += 1;
            }
        } else if self.isModule(first) {
            cur = first;
            i = 1;
        } else if self.isModule("{me.key}::{first}") {
            cur = "{me.key}::{first}";
            i = 1;
        } else if self.isModule("{me.crateRoot}::{first}") {
            cur = "{me.crateRoot}::{first}";
            i = 1;
        } else {
            // a `use`d module name
            let tree = me.tree;
            for ix in me.items {
                let it = tree.items[ix];
                if it.kind != ast.IK_USE { continue; }
                for u in it.uses {
                    if u.glob || u.path.len() == 0 { continue; }
                    let local = u.alias != "" ? u.alias : u.path[u.path.len() - 1];
                    if local == first {
                        let mk = self.resolveMod(u.path);
                        if mk != "" {
                            cur = mk;
                            i = 1;
                        }
                    }
                }
            }
            if cur == "" { return ""; }
        }
        while i < segs.len() {
            let next = "{cur}::{segs[i]}";
            if !self.isModule(next) { return ""; }
            cur = next;
            i += 1;
        }
        cur
    }

    fn parentOf(view self, view str key) : str {
        for m in self.ctx.mods {
            if m.key == key { return m.parentKey != "" ? m.parentKey : key; }
        }
        key
    }

    fn fnDefOf(view self, int callee) : sy.FnDef? {
        let c = self.ex(callee);
        if c.kind != ast.EK_PATH { return null; }
        let segs = c.segs;
        if segs.len() >= 2 {
            var tn = segs[segs.len() - 2];
            if tn == "Self" { tn = self.fc.selfType; }
            let m = self.ctx.syms.methods.get("{tn}::{segs[segs.len() - 1]}");
            if m != null { return m; }
        }
        let key = self.resolveItem(segs);
        let f = self.ctx.syms.fns.get(key);
        if f != null { return f; }
        // anywhere in the crate by name
        let name = segs[segs.len() - 1];
        for k, v in self.ctx.syms.fns {
            if v.name == name { return v; }
        }
        null
    }

    // ------------------------------------------------------------ calls

    fn emitArgs(ref self, view List<int> args, view List<str> ptys, view List<int> modes) : str {
        var parts = List<str>();
        for i in 0..args.len() {
            let pt = i < ptys.len() ? ptys[i] : "";
            let mode = i < modes.len() ? modes[i] : 0;
            ref parts.push(ref self.emitArg(args[i], pt, mode));
        }
        parts.join(", ")
    }

    fn emitArg(ref self, int a, view str pt, int mode) : str {
        let ax = self.ex(a);
        let at = self.typeOf(a);
        var v = ref self.emitExpr(a, pt, CX_NONE);
        // Box<T> passed where a T is taken
        if types.head(at) == "Box" && types.head(pt) != "Box" && pt != "" && !self.isUserStruct(types.arg(at, 0)) && !self.isDynTrait(types.arg(at, 0)) { v = "{v}.v"; }
        if mode == 2 {
            if ax.kind == ast.EK_REF || self.isRefLocal(a) { return "ref {v}"; }
        }
        v
    }

    fn isRefLocal(view self, int e) : bool {
        let x = self.ex(e);
        if x.kind != ast.EK_PATH || x.segs.len() != 1 { return false; }
        let l = self.lookup(x.segs[0]);
        l != null && l.mode == 2
    }

    fn emitCall(ref self, int e, view str want, int cx) : str {
        let x = self.ex(e);
        let callee = self.ex(x.a);
        if callee.kind != ast.EK_PATH {
            // calling a closure value or a field
            let f = ref self.emitExpr(x.a, "", CX_NONE);
            var parts = List<str>();
            for a in x.list { ref parts.push(ref self.emitExpr(a, "", CX_NONE)); }
            return "{f}({parts.join(", ")})";
        }
        let segs = callee.segs;
        let n = segs.len();
        let name = segs[n - 1];
        // cmp::Reverse(k): the sort that asked for it compares the other way
        if name == "Reverse" && x.list.len() == 1 { return ref self.emitExpr(x.list[0], want, cx); }
        let prev = n >= 2 ? segs[n - 2] : "";
        let args = x.list;
        let a0 = args.len() > 0 ? args[0] : -1;
        // Option / Result constructors
        if n == 1 && name == "Some" && args.len() == 1 {
            var it = types.arg(want, 0);
            return ref self.emitExpr(a0, it, CX_NONE);
        }
        if n == 1 && (name == "Ok" || name == "Err") && args.len() == 1 {
            var rt = want;
            if types.head(rt) != "Result" { rt = self.fc.ret; }
            let okT = types.arg(rt, 0);
            let errT = types.arg(rt, 1);
            let v = ref self.emitExpr(a0, name == "Ok" ? okT : errT, CX_NONE);
            if self.isOkUnit(e) { return ""; }
            if types.head(rt) == "Result" && okT != "()" && self.bty(okT) == self.errTy(errT) { return ".{name}({v})"; }
            return v;
        }
        // smart pointers
        if (name == "new" || name == "from") && (prev == "Box" || prev == "Rc" || prev == "Arc") && args.len() == 1 {
            return ref self.emitBoxNew(a0, want);
        }
        if (prev == "Rc" || prev == "Arc") && name == "clone" && args.len() == 1 { return ref self.emitExpr(a0, want, CX_NONE); }
        if (prev == "RefCell" || prev == "Cell") && name == "new" && args.len() == 1 { return ref self.emitExpr(a0, types.arg(want, 0), CX_NONE); }
        if (prev == "Mutex" || prev == "RwLock") && name == "new" && args.len() == 1 {
            var it = self.typeOf(a0);
            let wt = self.stripShared(want);
            if types.head(wt) == "Mutex" || types.head(wt) == "RwLock" { it = types.arg(wt, 0); }
            let v = ref self.emitExpr(a0, it, CX_NONE);
            return "Mutex<{self.bty(it)}>({v})";
        }
        if prev.startsWith("Atomic") && name == "new" && args.len() == 1 {
            let v = ref self.emitExpr(a0, "", CX_NONE);
            let bt = self.bty(prev);
            return "{bt}({v})";
        }
        // strings
        if prev == "String" && (name == "new" || name == "with_capacity") { return "\"\""; }
        if prev == "String" && (name == "from" || name == "from_str") && args.len() == 1 { return ref self.emitExpr(a0, "str", CX_NONE); }
        if prev == "String" && name == "from_utf8" && args.len() == 1 { return "str.fromBytes({ref self.emitExpr(a0, "", CX_NONE)})"; }
        // collections
        if (name == "new" || name == "with_capacity" || name == "default") && (prev == "Vec" || prev == "HashMap" || prev == "HashSet" || prev == "BTreeMap" || prev == "BTreeSet" || prev == "VecDeque" || prev == "BinaryHeap") {
            var t = self.resolveAlias(self.stripShared(want));
            if types.head(t) != prev { t = "{prev}<_>"; }
            if t.contains("_") {
                ref self.note(x.line, "{prev}::new(): element type not known here");
            }
            return "{self.bty(t)}()";
        }
        if name == "default" && (prev == "Default" || n == 1 || self.ctx.syms.types.has(prev)) {
            var t = prev != "" && prev != "Default" ? prev : want;
            if t == "Self" { t = self.fc.selfType; }
            if self.isUserStruct(t) { return "{sy.typeName(types.head(t))}.default()"; }
            return self.zeroOf(t);
        }
        if (name == "from" || name == "try_from") && types.isNumName(prev) && args.len() == 1 {
            let v = ref self.emitExpr(a0, "", CX_NONE);
            let bt = self.bty(prev);
            if self.typeOf(a0) == "char" { return "{bt}(u32({v}))"; }
            return "{bt}({v})";
        }
        if prev == "char" && name == "from_u32" && args.len() == 1 { return "char({ref self.emitExpr(a0, "u32", CX_NONE)})"; }
        if prev == "char" && name == "from" && args.len() == 1 { return "char(u32({ref self.emitExpr(a0, "", CX_NONE)}))"; }
        if prev == "char" && name == "from_digit" && args.len() == 2 { return "{self.helper("rsFromDigit")}({ref self.emitExpr(a0, "u32", CX_NONE)})"; }
        // threads, channels, time, process
        if name == "spawn" && (prev == "thread" || n == 1) && args.len() == 1 { return ref self.emitSpawn(e); }
        if name == "sleep" && args.len() == 1 { return "sleep({ref self.emitExpr(a0, "Duration", CX_NONE)})"; }
        if prev == "Duration" {
            let v = ref self.emitExpr(a0, "", CX_NONE);
            if name == "from_millis" { return "{self.interpNum(v)}.ms"; }
            if name == "from_secs" { return "{self.interpNum(v)}.s"; }
            if name == "from_micros" { return "{self.interpNum(v)}.us"; }
            if name == "from_secs_f64" { return "{self.interpNum(v)}.s"; }
        }
        if name == "exit" && prev == "process" && args.len() == 1 {
            return "os.exit({ref self.emitExpr(a0, "i32", CX_NONE)})";
        }
        if (name == "max" || name == "min") && (prev == "cmp" || n == 1) && args.len() == 2 && self.fnDefOf(x.a) == null {
            let l = ref self.emitExpr(args[0], "", CX_NONE);
            let r = ref self.emitExpr(args[1], "", CX_NONE);
            return "{name}({l}, {r})";
        }
        if name == "swap" && prev == "mem" && args.len() == 2 {
            let l = ref self.emitExpr(args[0], "", CX_NONE);
            let r = ref self.emitExpr(args[1], "", CX_NONE);
            return "swap(ref {l}, ref {r})";
        }
        if name == "take" && prev == "mem" && args.len() == 1 {
            let l = ref self.emitExpr(args[0], "", CX_NONE);
            let t = self.typeOf(args[0]);
            let tmp = ref self.newTmp("taken");
            ref self.line("let {tmp} = {l};");
            ref self.line("{l} = {self.zeroOf(t)};");
            return tmp;
        }
        if name == "replace" && prev == "mem" && args.len() == 2 {
            let l = ref self.emitExpr(args[0], "", CX_NONE);
            let r = ref self.emitExpr(args[1], "", CX_NONE);
            let tmp = ref self.newTmp("old");
            ref self.line("let {tmp} = {l};");
            ref self.line("{l} = {r};");
            return tmp;
        }
        if name == "args" && prev == "env" {
            return "os.args()";
        }
        if name == "var" && prev == "env" && args.len() == 1 {
            return "os.env({ref self.emitExpr(a0, "str", CX_NONE)})";
        }
        if name == "read_to_string" && prev == "fs" && args.len() == 1 {
            return "fs.readText({ref self.emitExpr(a0, "str", CX_NONE)})";
        }
        if name == "write" && prev == "fs" && args.len() == 2 {
            return "fs.write({ref self.emitExpr(args[0], "str", CX_NONE)}, {ref self.emitExpr(args[1], "str", CX_NONE)})";
        }
        // enum tuple variants
        var en = prev;
        if en == "Self" { en = self.fc.selfType; }
        if n >= 2 && self.isUserEnum(en) {
            let vd = self.variantDef(en, name);
            var parts = List<str>();
            for i in 0..args.len() {
                let ft = i < vd.fieldTypes.len() ? vd.fieldTypes[i] : "";
                ref parts.push(ref self.emitArg(args[i], ft, 0));
            }
            ref self.useTypeModule(en);
            return "{sy.typeName(en)}.{name}({parts.join(", ")})";
        }
        if n == 1 {
            let ven = self.enumOfVariant(name);
            if ven != "" && self.lookup(name) == null && self.fnDefOf(x.a) == null {
                let vd = self.variantDef(ven, name);
                var parts = List<str>();
                for i in 0..args.len() { ref parts.push(ref self.emitArg(args[i], i < vd.fieldTypes.len() ? vd.fieldTypes[i] : "", 0)); }
                return "{sy.typeName(ven)}.{name}({parts.join(", ")})";
            }
            // a closure stored in a local
            let l = self.lookup(name);
            if l != null {
                var parts = List<str>();
                let fa = types.args(l.ty);
                for i in 0..args.len() { ref parts.push(ref self.emitExpr(args[i], i < fa.len() ? fa[i] : "", CX_NONE)); }
                return "{l.bname}({parts.join(", ")})";
            }
        }
        // tuple struct constructor
        let sd = self.ctx.syms.types.get(name);
        if sd != null && sd.kind == sy.TK_STRUCT && sd.structKind == 1 {
            var parts = List<str>();
            for i in 0..args.len() {
                let ft = i < sd.fieldTypes.len() ? sd.fieldTypes[i] : "";
                ref parts.push("f{i}: {ref self.emitExpr(args[i], ft, CX_NONE)}");
            }
            ref self.useTypeModule(name);
            return "{sy.typeName(name)} \{ {parts.join(", ")} \}";
        }
        // Type::assoc(..)
        if n >= 2 {
            var tn = prev;
            if tn == "Self" { tn = self.fc.selfType; }
            let md = self.ctx.syms.methods.get("{tn}::{name}");
            if md != null {
                ref self.useTypeModule(tn);
                if md.selfKind != ast.SELF_NONE && args.len() > 0 {
                    // Type::method(obj, ..) called as a function
                    let recv = ref self.emitExpr(a0, tn, CX_NONE);
                    var rest = List<int>();
                    for i in 1..args.len() { ref rest.push(args[i]); }
                    let a = ref self.emitArgs(rest, md.paramTypes, md.paramModes);
                    let r = md.selfKind == ast.SELF_MUT ? "ref " : "";
                    return "{r}{recv}.{self.methodName(md)}({a})";
                }
                let a = ref self.emitArgs(args, md.paramTypes, md.paramModes);
                var tt = sy.typeName(tn);
                let td = self.ctx.syms.types.get(tn);
                if td != null && td.generics.len() > 0 && types.head(want) == tn { tt = self.bty(want); }
                return "{tt}.{self.methodName(md)}({a})";
            }
            if self.ctx.syms.types.has(tn) {
                var parts = List<str>();
                for a in args { ref parts.push(ref self.emitExpr(a, "", CX_NONE)); }
                ref self.useTypeModule(tn);
                return "{sy.typeName(tn)}.{sy.camel(name)}({parts.join(", ")})";
            }
        }
        // a crate function
        let fd = self.fnDefOf(x.a);
        let fname = ref self.itemRef(segs);
        if fd != null {
            let a = ref self.emitArgs(args, fd.paramTypes, fd.paramModes);
            if fd.isAsync { return "await {fname}({a})"; }
            return "{fname}({a})";
        }
        var parts = List<str>();
        for a in args { ref parts.push(ref self.emitExpr(a, "", CX_NONE)); }
        if n >= 2 { ref self.note(x.line, "call to {segs.join("::")} kept as it is"); }
        "{fname}({parts.join(", ")})"
    }

    fn interpNum(view self, view str v) : str {
        if isNumText(v) || isIdent(v) { return v; }
        "({v})"
    }

    // substAssoc puts the impl's associated types (`type Err = String;`)
    // in place of their names.
    fn substAssoc(view self, view str t) : str {
        if self.assoc.len() == 0 { return t; }
        let direct = self.assoc.get(t);
        if direct != null { return direct; }
        var out = t;
        for k, v in self.assoc {
            out = out.replace("<{k}>", "<{v}>").replace("<{k},", "<{v},").replace(",{k}>", ",{v}>").replace(",{k},", ",{v},");
        }
        out
    }

    // fromName names a `From<T>` conversion after T: fromParseError.
    fn fromName(view self, view str t) : str {
        let b = self.errTy(t);
        var out = StrBuf.new();
        var up = true;
        for c in b.chars() {
            if c.isAlnum() {
                ref out.writeChar(up ? c.toUpper() : c);
                up = false;
            } else {
                up = true;
            }
        }
        "from{out.str()}"
    }

    // findFrom finds the `impl From<ie> for fe` conversion, by name.
    fn findFrom(view self, view str fe, view str ie) : str {
        for m in self.ctx.mods {
            for ix in m.items {
                let it = m.tree.items[ix];
                if it.kind != ast.IK_IMPL || it.traitSegs.len() == 0 || it.traitSegs[it.traitSegs.len() - 1] != "From" { continue; }
                if sy.typeName(sy.selfTypeName(m.tree, it.selfTy)) != fe { continue; }
                for sub in it.items {
                    let f = m.tree.items[sub];
                    if f.kind == ast.IK_FN && f.name == "from" && f.params.len() == 1 {
                        let pt = types.canon(m.tree, f.params[0].ty, "");
                        if self.errTy(pt) == ie { return self.fromName(pt); }
                    }
                }
            }
        }
        ""
    }

    fn methodName(view self, view sy.FnDef md) : str {
        let t = md.traitName;
        let n = md.name;
        if t == "Add" && n == "add" { return "opAdd"; }
        if t == "Sub" && n == "sub" { return "opSub"; }
        if t == "Mul" && n == "mul" { return "opMul"; }
        if t == "Div" && n == "div" { return "opDiv"; }
        if t == "Neg" && n == "neg" { return "opNeg"; }
        if (t == "Ord" || t == "PartialOrd") && (n == "cmp" || n == "partial_cmp") { return "opCmp"; }
        if t == "From" && n == "from" && md.paramTypes.len() == 1 { return self.fromName(md.paramTypes[0]); }
        if t == "FromStr" && n == "from_str" { return "fromStr"; }
        sy.camel(n)
    }

    // emitBoxNew: Box::new / Rc::new / Arc::new.
    fn emitBoxNew(ref self, int a, view str want) : str {
        var ax = self.ex(a);
        var src = a;
        // Rc::new(RefCell::new(x))
        if ax.kind == ast.EK_CALL {
            let c = self.ex(ax.a);
            if c.kind == ast.EK_PATH && c.segs.len() >= 2 && (c.segs[c.segs.len() - 2] == "RefCell" || c.segs[c.segs.len() - 2] == "Cell") && ax.list.len() == 1 {
                src = ax.list[0];
                ax = self.ex(src);
            }
        }
        let t = self.typeOf(src);
        let h = types.head(t);
        if h == "Mutex" || h == "RwLock" || h.startsWith("Atomic") || t == "str" || h == "fn" { return ref self.emitExpr(src, t, CX_NONE); }
        if ax.kind == ast.EK_CLOSURE { return ref self.emitExpr(src, want, CX_NONE); }
        if self.isUserStruct(t) {
            let v = ref self.emitExpr(src, t, CX_NONE);
            if ax.kind == ast.EK_STRUCT || v.endsWith("\}") && v.contains(" \{") { return "new {v}"; }
            // a struct value: copy its fields into a new object
            let td = self.ctx.syms.types.get(types.head(t))!;
            let tmp = ref self.newTmp("boxed");
            ref self.line("let {tmp} = {v};");
            var parts = List<str>();
            for f in td.fieldNames { ref parts.push("{sy.camel(f)}: {tmp}.{sy.camel(f)}"); }
            return "new {sy.typeName(types.head(t))} \{ {parts.join(", ")} \}";
        }
        let v = ref self.emitExpr(src, t, CX_NONE);
        let bt = self.bty(t);
        let boxed = self.projectMode ? "Boxed" : "Boxed";
        "new {boxed}<{bt}> \{ v: {v} \}"
    }

    // emitSpawn: thread::spawn(closure). A closure whose body is one call
    // spawns that call; any other is lifted into a function of its own.
    fn emitSpawn(ref self, int e) : str {
        let x = self.ex(e);
        let cl = self.ex(x.list[0]);
        if cl.kind != ast.EK_CLOSURE {
            let f = ref self.emitExpr(x.list[0], "", CX_NONE);
            return "spawn {f}()";
        }
        var body = self.ex(cl.a);
        var bodyId = cl.a;
        if body.kind == ast.EK_BLOCK && body.list.len() == 0 && body.a >= 0 {
            bodyId = body.a;
            body = self.ex(bodyId);
        }
        if body.kind == ast.EK_CALL && self.ex(body.a).kind == ast.EK_PATH {
            let c = ref self.emitExpr(bodyId, "", CX_NONE);
            if !c.contains("\n") && !c.startsWith("await") { return "spawn {c}"; }
        }
        // lift the closure: its captures become parameters
        let caps = self.captures(cl.a);
        let base = self.fc.name == "" ? "task" : "{sy.camel(self.fc.name)}Task";
        var k = 1;
        while self.liftedNames.contains("{base}{k}") { k += 1; }
        let fname = "{base}{k}";
        ref self.liftedNames.push(fname);
        let rt = self.typeOf(cl.a);
        var params = List<str>();
        var callArgs = List<str>();
        let saveFc = self.fc;
        let saveLoops = self.loops;
        let saveLocals = self.locals;
        let saveMarks = self.scopeMarks;
        self.loops = List<LoopCtx>();
        var newLocals = List<Local>();
        for c in caps {
            let l = self.lookup(c)!;
            ref params.push("{self.bty(l.ty)} {l.bname}");
            ref callArgs.push(l.bname);
            ref newLocals.push(Local { rname: l.rname, bname: l.bname, ty: l.ty, mutable: true });
        }
        self.locals = newLocals;
        self.scopeMarks = List<int>();
        self.fc = FnCtx { ret: rt == "" ? "()" : rt, name: fname };
        let m = self.mark();
        let unit = rt == "()" || rt == "";
        ref self.emitBlock(cl.a, unit ? M_STMT : M_VALUE);
        let lines = ref self.takeFrom(m);
        self.fc = saveFc;
        self.loops = saveLoops;
        self.locals = saveLocals;
        self.scopeMarks = saveMarks;
        let retText = unit ? "" : " : {self.bty(rt)}";
        ref self.lifted.push("fn {fname}({params.join(", ")}){retText} \{\n{lines.join("\n")}\n\}");
        "spawn {fname}({callArgs.join(", ")})"
    }

    // captures lists the locals a closure body uses from outside it.
    fn captures(view self, int body) : List<str> {
        var out = List<str>();
        var declared = List<str>();
        self.walkCaptures(body, ref out, ref declared);
        out
    }

    fn walkCaptures(view self, int e, ref List<str> out, ref List<str> declared) {
        if e < 0 { return; }
        let x = self.ex(e);
        if x.kind == ast.EK_PATH && x.segs.len() == 1 {
            let n = x.segs[0];
            if !declared.contains(n) && !out.contains(n) && self.lookup(n) != null && n != "self" { ref out.push(n); }
            return;
        }
        if x.kind == ast.EK_LET {
            self.walkCaptures(x.a, ref out, ref declared);
            self.patNames(x.pat, ref declared);
            self.walkCaptures(x.b, ref out, ref declared);
            return;
        }
        if x.kind == ast.EK_CLOSURE {
            for p in x.pats { self.patNames(p, ref declared); }
        }
        if x.kind == ast.EK_FOR || x.kind == ast.EK_IF_LET || x.kind == ast.EK_WHILE_LET {
            self.patNames(x.pat, ref declared);
        }
        if x.kind == ast.EK_MATCH {
            self.walkCaptures(x.a, ref out, ref declared);
            for ai in x.list {
                let a = self.arm(ai);
                self.patNames(a.pat, ref declared);
                self.walkCaptures(a.guard, ref out, ref declared);
                self.walkCaptures(a.body, ref out, ref declared);
            }
            return;
        }
        if x.kind == ast.EK_MACRO {
            // inline format arguments: `{name}`
            if x.list.len() > 0 && self.ex(x.list[0]).kind == ast.EK_STR {
                for p in fmtstr.parse(self.ex(x.list[0]).text) {
                    if p.isArg && p.argName != "" && !declared.contains(p.argName) && !out.contains(p.argName) && self.lookup(p.argName) != null { ref out.push(p.argName); }
                }
            }
        }
        self.walkCaptures(x.a, ref out, ref declared);
        self.walkCaptures(x.b, ref out, ref declared);
        self.walkCaptures(x.c, ref out, ref declared);
        for s in x.list { self.walkCaptures(s, ref out, ref declared); }
    }

    fn patNames(view self, int p, ref List<str> out) {
        if p < 0 { return; }
        let pp = self.pt(p);
        if pp.kind == ast.PK_IDENT { ref out.push(pp.name); }
        for s in pp.subs { self.patNames(s, ref out); }
        if pp.sub >= 0 { self.patNames(pp.sub, ref out); }
    }

    // emitClosure writes a lambda; paramTys are the parameter types the
    // call site gives (element types of the receiver).
    fn emitClosure(ref self, int e, view List<str> paramTys, view str retWant) : str {
        let x = self.ex(e);
        if x.kind != ast.EK_CLOSURE {
            // a function passed by name
            return ref self.emitExpr(e, "", CX_NONE);
        }
        ref self.pushScope();
        let typedAll = self.typedLambda;
        self.typedLambda = false;
        var names = List<str>();
        var destructure = List<str>();
        for i in 0..x.pats.len() {
            var t = i < paramTys.len() ? paramTys[i] : "";
            let explicit = i < x.types.len() && x.types[i] >= 0;
            if explicit { t = self.canon(x.types[i]); }
            let p = self.subIdent(x.pats[i]);
            if p.kind == ast.PK_IDENT {
                let bn = ref self.declare(p.name, t, p.mutable, 0);
                if (explicit || typedAll) && t != "" && !t.contains("_") {
                    ref names.push("{self.bty(t)} {bn}");
                } else {
                    ref names.push(bn);
                }
            } else if p.kind == ast.PK_WILD {
                ref names.push("_");
            } else {
                let pn = ref self.newTmp("p");
                ref names.push((explicit || typedAll) && t != "" && !t.contains("_") ? "{self.bty(t)} {pn}" : pn);
                ref destructure.push("{i}");
                ref destructure.push(pn);
                ref destructure.push(t);
            }
        }
        let m = self.mark();
        var k = 0;
        while k < destructure.len() {
            let idx = destructure[k].parseInt().or(0);
            ref self.bindPatStmt(x.pats[idx], destructure[k + 1], destructure[k + 2], false);
            k += 3;
        }
        let saveWant = self.wantTy;
        self.wantTy = retWant;
        let saveFc = self.fc;
        // `return` in a closure returns from the closure
        self.fc = FnCtx { ret: retWant == "" ? self.typeOf(x.a) : retWant, selfType: saveFc.selfType, name: saveFc.name };
        let bx = self.ex(x.a);
        var bodyText = "";
        if bx.kind == ast.EK_BLOCK || self.mark() > m {
            let unit = self.fc.ret == "()" || self.fc.ret == "";
            if bx.kind == ast.EK_BLOCK {
                ref self.emitBlock(x.a, unit ? M_STMT : M_VALUE);
            } else {
                ref self.emitTail(x.a, unit ? M_STMT : M_VALUE);
            }
            let lines = ref self.takeFrom(m);
            if lines.len() == 1 && !lines[0].endsWith(";") && !lines[0].contains("\n") && !unit {
                bodyText = lines[0];
            } else {
                bodyText = "\{\n{lines.join("\n")}\n\}";
            }
        } else {
            bodyText = ref self.emitExpr(x.a, retWant, CX_NONE);
            if self.mark() > m {
                let lines = ref self.takeFrom(m);
                bodyText = "\{\n{lines.join("\n")}\n{bodyText}\n\}";
            }
            if bodyText == "" { bodyText = "\{\}"; }
        }
        self.fc = saveFc;
        self.wantTy = saveWant;
        ref self.popScope();
        let ps = names.len() == 1 && !names[0].contains(" ") ? names[0] : "({names.join(", ")})";
        "{ps} => {bodyText}"
    }
}

fn isNumText(view str s) : bool {
    if s == "" { return false; }
    for i in 0..s.len() {
        let c = s.byteAt(i);
        if !(c >= 48 && c <= 57) && c != 45 { return false; }
    }
    true
}

fn intWidth(view str t) : int {
    if t == "i8" || t == "u8" { return 8; }
    if t == "i16" || t == "u16" { return 16; }
    if t == "i32" || t == "u32" { return 32; }
    64
}

fn isSigned(view str t) : bool { t == "i8" || t == "i16" || t == "i32" || t == "i64" || t == "int" }

// charLit writes a char literal.
fn charLit(view str c) : str {
    if c == "\n" { return "'\\n'"; }
    if c == "\t" { return "'\\t'"; }
    if c == "\r" { return "'\\r'"; }
    if c == "\\" { return "'\\\\'"; }
    if c == "'" { return "'\\''"; }
    if c == "\0" { return "'\\0'"; }
    "'{c}'"
}

// ---------------------------------------------------------------- types of expressions

impl Em {
    // derefTy looks through Box / Rc / Arc / RefCell / Cell.
    fn derefTy(view self, view str t0) : str {
        var t = self.resolveAlias(t0);
        loop {
            let h = types.head(t);
            if h == "Box" || h == "Rc" || h == "Arc" || h == "RefCell" || h == "Cell" || h == "Ref" || h == "RefMut" || h == "MutexGuard" {
                t = types.arg(t, 0);
                continue;
            }
            break;
        }
        if t.startsWith("dyn ") { return t.sub(4, t.len()); }
        if t.startsWith("impl ") { return t.sub(5, t.len()); }
        t
    }

    fn stripShared(view self, view str t0) : str {
        var t = self.resolveAlias(t0);
        while types.head(t) == "Arc" || types.head(t) == "Rc" { t = types.arg(t, 0); }
        t
    }

    // typeOf gives the canonical Rust type of an expression, "" when unknown.
    fn typeOf(view self, int e) : str {
        if e < 0 { return ""; }
        let x = self.ex(e);
        match x.kind {
            ast.EK_INT => {
                if x.suffix != "" { return x.suffix; }
                "i32"
            },
            ast.EK_FLOAT => x.suffix != "" ? x.suffix : "f64",
            ast.EK_STR => "str",
            ast.EK_BYTE_STR => "Vec<u8>",
            ast.EK_CHAR => x.suffix == "u8" ? "u8" : "char",
            ast.EK_BOOL => "bool",
            ast.EK_PATH => self.pathType(x),
            ast.EK_PAREN => self.typeOf(x.a),
            ast.EK_UNARY => {
                let t = self.typeOf(x.a);
                if x.op == "*" { return self.derefOnce(t); }
                if x.op == "!" && t == "" { return "bool"; }
                t
            },
            ast.EK_REF => self.typeOf(x.a),
            ast.EK_BINARY => {
                let op = x.op;
                if op == "==" || op == "!=" || op == "<" || op == ">" || op == "<=" || op == ">=" || op == "&&" || op == "||" { return "bool"; }
                let l = self.derefTy(self.typeOf(x.a));
                let r = self.derefTy(self.typeOf(x.b));
                if op == "<<" || op == ">>" { return l; }
                if self.isLiteralish(x.a) && r != "" { return r; }
                if l == "" { return r; }
                l
            },
            ast.EK_ASSIGN => "()",
            ast.EK_CALL => self.callType(e),
            ast.EK_METHOD => self.methodType(e),
            ast.EK_FIELD => {
                let t = self.derefTy(self.typeOf(x.a));
                let f = x.text;
                if f.len() > 0 && f.byteAt(0) >= 48 && f.byteAt(0) <= 57 {
                    let i = f.parseInt().or(0);
                    if self.isUserStruct(t) { return self.fieldType(t, "f{i}"); }
                    return types.arg(t, i);
                }
                self.fieldType(t, f)
            },
            ast.EK_INDEX => {
                let t = self.derefTy(self.typeOf(x.a));
                if self.ex(x.b).kind == ast.EK_RANGE { return t; }
                let h = types.head(t);
                if h == "HashMap" || h == "BTreeMap" { return types.arg(t, 1); }
                if t == "str" { return "u8"; }
                types.iterElem(t)
            },
            ast.EK_STRUCT => {
                var name = x.segs[x.segs.len() - 1];
                if name == "Self" { name = self.fc.selfType; }
                if x.segs.len() >= 2 {
                    var en = x.segs[x.segs.len() - 2];
                    if en == "Self" { en = self.fc.selfType; }
                    if self.isUserEnum(en) { return en; }
                }
                name
            },
            ast.EK_TUPLE => {
                if x.list.len() == 0 { return "()"; }
                var parts = List<str>();
                for a in x.list { ref parts.push(self.typeOf(a)); }
                types.tupleOf(parts)
            },
            ast.EK_ARRAY => x.list.len() > 0 ? "Vec<{self.typeOf(x.list[0])}>" : "Vec<_>",
            ast.EK_ARRAY_REPEAT => "Vec<{self.typeOf(x.a)}>",
            ast.EK_RANGE => {
                let hint = self.rangeHint.get("{self.ti}:{e}");
                if hint != null { return "Range<{hint}>"; }
                var t = x.a >= 0 ? self.typeOf(x.a) : self.typeOf(x.b);
                if x.a >= 0 && x.b >= 0 && self.isLiteralish(x.a) { t = self.typeOf(x.b); }
                "Range<{t == "" ? "i32" : t}>"
            },
            ast.EK_BLOCK => x.a >= 0 ? self.typeOf(x.a) : "()",
            ast.EK_IF => {
                let t = self.typeOf(x.b);
                if (t == "" || t == "!") && x.c >= 0 { return self.typeOf(x.c); }
                t
            },
            ast.EK_IF_LET => self.typeOf(x.b),
            ast.EK_MATCH => {
                for ai in x.list {
                    let b = self.arm(ai).body;
                    let bk = self.ex(b).kind;
                    if bk == ast.EK_RETURN || bk == ast.EK_BREAK || bk == ast.EK_CONTINUE || bk == ast.EK_MACRO && self.ex(b).text == "panic" { continue; }
                    let t = self.typeOf(b);
                    if t != "" && t != "!" && !t.contains("_") { return t; }
                }
                ""
            },
            ast.EK_CLOSURE => {
                var ps = List<str>();
                for i in 0..x.pats.len() { ref ps.push(i < x.types.len() && x.types[i] >= 0 ? self.canon(x.types[i]) : "_"); }
                let r = x.ty >= 0 ? self.canon(x.ty) : self.typeOf(x.a);
                "fn({ps.join(",")})->{r == "" ? "()" : r}"
            },
            ast.EK_CAST => self.canon(x.ty),
            ast.EK_TRY => {
                let t = self.typeOf(x.a);
                if types.head(t) == "Option" || types.head(t) == "Result" { return types.arg(t, 0); }
                if x.a >= 0 && self.ex(x.a).kind == ast.EK_METHOD && self.ex(x.a).text == "map_err" { return types.arg(self.typeOf(self.ex(x.a).a), 0); }
                t
            },
            ast.EK_MACRO => {
                let n = x.text;
                if n == "format" { return "str"; }
                if n == "vec" {
                    if x.list.len() == 0 { return "Vec<_>"; }
                    return "Vec<{self.typeOf(x.list[0])}>";
                }
                if n == "matches" { return "bool"; }
                if n == "panic" || n == "unreachable" || n == "todo" || n == "unimplemented" { return "!"; }
                if n == "dbg" && x.list.len() > 0 { return self.typeOf(x.list[0]); }
                "()"
            },
            ast.EK_AWAIT => self.typeOf(x.a),
            ast.EK_RETURN | ast.EK_BREAK | ast.EK_CONTINUE => "!",
            ast.EK_LOOP => "",
            _ => "",
        }
    }

    fn derefOnce(view self, view str t) : str {
        let h = types.head(t);
        if h == "Box" || h == "Rc" || h == "Arc" || h == "MutexGuard" { return types.arg(t, 0); }
        t
    }

    fn fieldType(view self, view str t, view str f) : str {
        let td = self.ctx.syms.types.get(types.head(t));
        if td == null { return ""; }
        for i in 0..td.fieldNames.len() {
            if td.fieldNames[i] == f {
                var ft = td.fieldTypes[i];
                // generic struct: substitute the type arguments
                let targs = types.args(t);
                for gi in 0..td.generics.len() {
                    if gi < targs.len() && ft == td.generics[gi] { ft = targs[gi]; }
                }
                return ft;
            }
        }
        ""
    }

    fn pathType(view self, view ast.Expr x) : str {
        let segs = x.segs;
        let n = segs.len();
        let last = segs[n - 1];
        if n == 1 {
            if last == "None" { return "Option<_>"; }
            let l = self.lookup(last);
            if l != null { return l.ty; }
            if last == "self" { return self.fc.selfType; }
        }
        if n >= 2 {
            let prev = segs[n - 2];
            if prev == "consts" { return n >= 3 && segs[n - 3] == "f32" ? "f32" : "f64"; }
            if types.isNumName(prev) { return prev; }
            if prev == "Ordering" { return "Ordering"; }
            var tn = prev;
            if tn == "Self" { tn = self.fc.selfType; }
            if self.isUserEnum(tn) { return tn; }
        }
        let en = self.enumOfVariant(last);
        if en != "" && n == 1 { return en; }
        let key = self.resolveItem(segs);
        let c = self.ctx.syms.consts.get(key);
        if c != null { return c; }
        for k, v in self.ctx.syms.consts {
            if k.endsWith("::{last}") { return v; }
        }
        let f = self.ctx.syms.fns.get(key);
        if f != null { return "fn({f.paramTypes.join(",")})->{f.ret}"; }
        // a unit struct used as a value
        if self.isUserStruct(last) { return last; }
        ""
    }

    fn callType(view self, int e) : str {
        let x = self.ex(e);
        let c = self.ex(x.a);
        if c.kind != ast.EK_PATH {
            let ft = self.typeOf(x.a);
            if types.head(ft) == "fn" {
                let a = types.args(ft);
                return a[a.len() - 1];
            }
            return "";
        }
        let segs = c.segs;
        let n = segs.len();
        if segs[n - 1] == "Reverse" && x.list.len() == 1 { return self.typeOf(x.list[0]); }
        let name = segs[n - 1];
        let prev = n >= 2 ? segs[n - 2] : "";
        let a0 = x.list.len() > 0 ? x.list[0] : -1;
        if n == 1 && name == "Some" { return "Option<{self.typeOf(a0)}>"; }
        if n == 1 && name == "Ok" { return "Result<{self.typeOf(a0)},{types.arg(self.fc.ret, 1)}>"; }
        if n == 1 && name == "Err" { return "Result<{types.arg(self.fc.ret, 0)},{self.typeOf(a0)}>"; }
        if (prev == "Box" || prev == "Rc" || prev == "Arc") && name == "new" { return "{prev}<{self.typeOf(a0)}>"; }
        if (prev == "Rc" || prev == "Arc") && name == "clone" { return self.typeOf(a0); }
        if (prev == "RefCell" || prev == "Cell") && name == "new" { return "{prev}<{self.typeOf(a0)}>"; }
        if (prev == "Mutex" || prev == "RwLock") && name == "new" { return "Mutex<{self.typeOf(a0)}>"; }
        if prev.startsWith("Atomic") && name == "new" { return prev; }
        if prev == "String" { return "str"; }
        if (name == "new" || name == "with_capacity") && (prev == "Vec" || prev == "HashMap" || prev == "HashSet" || prev == "BTreeMap" || prev == "BTreeSet" || prev == "VecDeque") {
            let w = self.wantTy;
            if types.head(w) == prev { return w; }
            return prev == "HashMap" || prev == "BTreeMap" ? "{prev}<_,_>" : "{prev}<_>";
        }
        if name == "spawn" {
            if a0 >= 0 && self.ex(a0).kind == ast.EK_CLOSURE { return "JoinHandle<{self.typeOf(self.ex(a0).a)}>"; }
            return "JoinHandle<()>";
        }
        if name == "channel" { return "(Sender<_>,Receiver<_>)"; }
        if (name == "from" || name == "try_from") && types.isNumName(prev) { return prev; }
        if prev == "char" { return "char"; }
        if (name == "max" || name == "min") && (prev == "cmp" || n == 1) && x.list.len() == 2 && self.fnDefOf(x.a) == null { return self.typeOf(a0); }
        if prev == "Duration" { return "Duration"; }
        if name == "args" && prev == "env" { return "Vec<str>"; }
        if name == "read_to_string" { return "Result<str,str>"; }
        var tn = prev;
        if tn == "Self" { tn = self.fc.selfType; }
        if n >= 2 && self.isUserEnum(tn) { return tn; }
        if n == 1 {
            let l = self.lookup(name);
            if l != null && types.head(l.ty) == "fn" {
                let a = types.args(l.ty);
                return a[a.len() - 1];
            }
            let ven = self.enumOfVariant(name);
            if ven != "" && self.fnDefOf(x.a) == null { return ven; }
        }
        let sd = self.ctx.syms.types.get(name);
        if sd != null && sd.kind == sy.TK_STRUCT { return name; }
        if n >= 2 {
            let md = self.ctx.syms.methods.get("{tn}::{name}");
            if md != null { return self.substSelf(md.ret, tn); }
            if name == "default" || name == "new" { return tn; }
        }
        let fd = self.fnDefOf(x.a);
        if fd != null { return fd.ret; }
        ""
    }

    fn substSelf(view self, view str t, view str tn) : str {
        if t == "Self" { return tn; }
        t.replace("Self", tn)
    }

    // methodType: the result type of a method call.
    fn methodType(view self, int e) : str {
        let x = self.ex(e);
        let rt0 = self.typeOf(x.a);
        let rt = self.derefTy(rt0);
        let name = x.text;
        let h = types.head(rt);
        // user methods
        let md = self.userMethod(rt, name);
        if md != null { return self.substSelf(md.ret, types.head(rt)); }
        let el = types.iterElem(rt);
        // common to many
        if name == "clone" || name == "to_owned" || name == "cloned" || name == "copied" || name == "by_ref" || name == "as_ref" || name == "as_mut" || name == "borrow" || name == "borrow_mut" || name == "as_slice" || name == "as_deref" || name == "iter_mut" || name == "into_iter" || name == "iter" || name == "to_vec" || name == "into" || name == "drain" {
            if h == "Option" && (name == "cloned" || name == "copied" || name == "as_ref" || name == "as_deref") { return rt; }
            if name == "iter" && (h == "HashMap" || h == "BTreeMap") { return "Vec<({types.arg(rt, 0)},{types.arg(rt, 1)})>"; }
            if name == "iter" && h == "Receiver" { return "Vec<{types.arg(rt, 0)}>"; }
            if name == "into" && self.wantTy != "" { return self.wantTy; }
            if h == "Range" { return "Vec<{types.arg(rt, 0)}>"; }
            return rt;
        }
        if name == "to_string" || name == "to_uppercase" && rt == "str" || name == "to_lowercase" && rt == "str" || name == "trim" || name == "trim_start" || name == "trim_end" || name == "trim_matches" || name == "trim_start_matches" || name == "trim_end_matches" || name == "replace" || name == "repeat" || name == "join" || name == "concat" || name == "to_ascii_uppercase" && rt == "str" || name == "to_ascii_lowercase" && rt == "str" || name == "as_str" { return "str"; }
        if name == "len" || name == "count" || name == "capacity" { return "usize"; }
        if name == "is_empty" || name == "contains" || name == "starts_with" || name == "ends_with" || name == "contains_key" || name == "any" || name == "all" || name == "is_some" || name == "is_none" || name == "is_ok" || name == "is_err" || name.startsWith("is_") || name == "eq" || name == "ne" { return "bool"; }
        if rt == "str" {
            if name == "chars" { return "Chars"; }
            if name == "bytes" || name == "as_bytes" { return "Vec<u8>"; }
            if name == "split" || name == "split_whitespace" || name == "lines" || name == "rsplit" || name == "splitn" || name == "split_terminator" { return "Vec<str>"; }
            if name == "find" || name == "rfind" { return "Option<usize>"; }
            if name == "parse" {
                var t = x.types.len() > 0 ? self.canon(x.types[0]) : "";
                if t == "" {
                    let w = self.wantTy;
                    t = types.head(w) == "Result" ? types.arg(w, 0) : w;
                }
                if t == "" { t = "i32"; }
                return "Result<{t},ParseError>";
            }
            if name == "char_indices" { return "Vec<(usize,char)>"; }
            if name == "split_once" { return "Option<(str,str)>"; }
            if name == "strip_prefix" || name == "strip_suffix" { return "Option<str>"; }
            if name == "cmp" { return "Ordering"; }
        }
        if rt == "char" {
            if name == "to_digit" { return "Option<u32>"; }
            if name == "to_ascii_uppercase" || name == "to_ascii_lowercase" { return "char"; }
            if name == "to_uppercase" || name == "to_lowercase" { return "char"; }
        }
        if name == "cmp" || name == "partial_cmp" || name == "reverse" && rt == "Ordering" || name == "then" || name == "then_with" { return "Ordering"; }
        if types.isNumName(rt) {
            if name == "sqrt" || name == "abs" || name == "powi" || name == "powf" || name == "pow" || name == "floor" || name == "ceil" || name == "round" || name == "trunc" || name == "min" || name == "max" || name == "exp" || name == "ln" || name == "log10" || name == "log2" || name == "sin" || name == "cos" || name == "tan" || name == "atan2" || name == "signum" || name == "clamp" || name == "wrapping_add" || name == "wrapping_sub" || name == "wrapping_mul" || name == "saturating_sub" || name == "saturating_add" || name == "rem_euclid" || name == "hypot" || name == "to_radians" || name == "to_degrees" || name == "atan" || name == "asin" || name == "acos" || name == "fract" || name == "mul_add" { return rt; }
            if name == "checked_add" || name == "checked_sub" || name == "checked_mul" || name == "checked_div" { return "Option<{rt}>"; }
            if name == "count_ones" || name == "leading_zeros" || name == "trailing_zeros" { return "u32"; }
        }
        if h == "Option" {
            let inner = types.arg(rt, 0);
            if name == "unwrap" || name == "expect" || name == "unwrap_or" || name == "unwrap_or_default" || name == "unwrap_or_else" { return inner; }
            if name == "map" && x.list.len() == 1 { return "Option<{self.closureRet(x.list[0], [inner])}>"; }
            if name == "and_then" && x.list.len() == 1 { return self.closureRet(x.list[0], [inner]); }
            if name == "ok_or" { return "Result<{inner},{self.typeOf(x.list[0])}>"; }
            if name == "ok_or_else" {
                let cl = self.ex(x.list[0]);
                return "Result<{inner},{cl.kind == ast.EK_CLOSURE ? self.typeOf(cl.a) : ""}>";
            }
            if name == "filter" || name == "or" || name == "take" || name == "or_else" { return rt; }
        }
        if h == "Result" {
            let ok = types.arg(rt, 0);
            if name == "unwrap" || name == "expect" || name == "unwrap_or" || name == "unwrap_or_default" || name == "unwrap_or_else" { return ok; }
            if name == "ok" { return "Option<{ok}>"; }
            if name == "err" { return "Option<{types.arg(rt, 1)}>"; }
            if name == "map_err" { return "Result<{ok},{self.closureRet(x.list[0], [types.arg(rt, 1)])}>"; }
            if name == "map" { return "Result<{self.closureRet(x.list[0], [ok])},{types.arg(rt, 1)}>"; }
        }
        if h == "HashMap" || h == "BTreeMap" {
            let k = types.arg(rt, 0);
            let v = types.arg(rt, 1);
            if name == "get" || name == "remove" || name == "get_mut" || name == "insert" { return "Option<{v}>"; }
            if name == "keys" { return "Vec<{k}>"; }
            if name == "values" || name == "values_mut" { return "Vec<{v}>"; }
            if name == "entry" { return "Entry<{k},{v}>"; }
        }
        if h == "Entry" { return types.arg(rt, 1); }
        if h == "HashSet" || h == "BTreeSet" {
            if name == "insert" || name == "remove" { return "bool"; }
            if name == "intersection" || name == "union" || name == "difference" || name == "symmetric_difference" { return rt; }
            if name == "is_subset" || name == "is_superset" || name == "is_disjoint" { return "bool"; }
        }
        if h == "Mutex" || h == "RwLock" {
            if name == "lock" || name == "write" || name == "read" { return "Result<MutexGuard<{types.arg(rt, 0)}>,str>"; }
        }
        if h == "MutexGuard" { return types.arg(rt, 0); }
        if h.startsWith("Atomic") {
            if name == "load" || name == "fetch_add" || name == "fetch_sub" || name == "swap" { return h == "AtomicBool" ? "bool" : "usize"; }
        }
        if h == "Receiver" {
            if name == "recv" || name == "try_recv" { return "Result<{types.arg(rt, 0)},str>"; }
        }
        if h == "Sender" || h == "SyncSender" {
            if name == "send" { return "Result<(),str>"; }
        }
        if h == "JoinHandle" {
            if name == "join" { return "Result<{types.arg(rt, 0)},str>"; }
        }
        // sequences (Vec, slices, iterators, ranges, sets, deques)
        if el != "" || h == "Range" || h == "Chars" {
            var elem = el;
            if h == "Range" { elem = types.arg(rt, 0); }
            if h == "Chars" { elem = "char"; }
            if name == "map" && x.list.len() == 1 { return "Vec<{self.closureRet(x.list[0], [elem])}>"; }
            if name == "filter_map" && x.list.len() == 1 { return "Vec<{types.arg(self.closureRet(x.list[0], [elem]), 0)}>"; }
            if name == "flat_map" && x.list.len() == 1 { return "Vec<{types.iterElem(self.closureRet(x.list[0], [elem]))}>"; }
            if name == "flatten" { return "Vec<{types.iterElem(elem)}>"; }
            if name == "filter" || name == "rev" || name == "take" || name == "skip" || name == "step_by" || name == "take_while" || name == "skip_while" || name == "chain" || name == "sorted" || name == "peekable" || name == "inspect" || name == "dedup" { return "Vec<{elem}>"; }
            if name == "enumerate" { return "Vec<(usize,{elem})>"; }
            if name == "zip" && x.list.len() == 1 { return "Vec<({elem},{types.iterElem(self.seqTy(x.list[0]))})>"; }
            if name == "windows" || name == "chunks" { return "Vec<Vec<{elem}>>"; }
            if name == "sum" || name == "product" {
                if x.types.len() > 0 { return self.canon(x.types[0]); }
                return elem;
            }
            if name == "collect" {
                if x.types.len() > 0 {
                    let t = self.canon(x.types[0]);
                    if !t.contains("_") { return t; }
                    if types.head(t) == "Vec" { return "Vec<{elem}>"; }
                    if t == "str" { return "str"; }
                }
                let w = self.wantTy;
                if w != "" && !w.contains("_") { return w; }
                return "Vec<{elem}>";
            }
            if name == "fold" && x.list.len() == 2 { return self.typeOf(x.list[0]); }
            if name == "max" || name == "min" || name == "max_by" || name == "min_by" || name == "max_by_key" || name == "min_by_key" || name == "last" || name == "first" || name == "next" || name == "nth" || name == "find" || name == "pop" || name == "pop_front" || name == "pop_back" || name == "front" || name == "back" || name == "get" || name == "peek" || name == "last_mut" || name == "first_mut" { return "Option<{elem}>"; }
            if name == "binary_search" { return "Result<usize,usize>"; }
            if name == "position" || name == "rposition" { return "Option<usize>"; }
            if name == "remove" || name == "swap_remove" { return elem; }
            if name == "split_at" { return "(Vec<{elem}>,Vec<{elem}>)"; }
        }
        ""
    }

    fn seqTy(view self, int e) : str {
        let t = self.derefTy(self.typeOf(e));
        if types.head(t) == "Range" { return "Vec<{types.arg(t, 0)}>"; }
        if t == "str" { return "Vec<char>"; }
        t
    }

    // closureRet: the result type of a closure given its parameter types.
    fn closureRet(view self, int e, view List<str> ptys) : str {
        let x = self.ex(e);
        if x.kind != ast.EK_CLOSURE {
            let t = self.typeOf(e);
            if types.head(t) == "fn" {
                let a = types.args(t);
                return a[a.len() - 1];
            }
            return "";
        }
        if x.ty >= 0 { return self.canon(x.ty); }
        // bind the parameters in a scratch scope to type the body
        var tmp = self;
        ref tmp.pushScope();
        for i in 0..x.pats.len() {
            let p = tmp.subIdent(x.pats[i]);
            let t = i < ptys.len() ? ptys[i] : "";
            ref tmp.bindTypes(x.pats[i], t);
        }
        let r = tmp.typeOf(x.a);
        r
    }

    fn bindTypes(ref self, int pid, view str t) {
        let p = self.pt(pid);
        if p.kind == ast.PK_IDENT { ref self.locals.push(Local { rname: p.name, bname: sy.camel(p.name), ty: t }); }
        if p.kind == ast.PK_REF && p.subs.len() > 0 { ref self.bindTypes(p.subs[0], t); }
        if p.kind == ast.PK_TUPLE {
            for i in 0..p.subs.len() { ref self.bindTypes(p.subs[i], types.arg(t, i)); }
        }
    }

    // userMethod finds a crate method for a receiver type (or a trait
    // method for a generic or dyn receiver).
    fn userMethod(view self, view str rt, view str name) : sy.FnDef? {
        let h = types.head(rt);
        let md = self.ctx.syms.methods.get("{h}::{name}");
        if md != null { return md; }
        // generic parameter or dyn trait: any trait declaring it
        for k, v in self.ctx.syms.methods {
            if v.traitName != "" && v.owner == v.traitName && v.name == name && (h.len() <= 2 || self.isDynTrait(h)) { return v; }
        }
        null
    }

    // ------------------------------------------------------------ method calls

    fn emitMethod(ref self, int e, view str want) : str {
        let x = self.ex(e);
        let name = x.text;
        let rx = self.ex(x.a);
        if want != "" && rx.kind == ast.EK_METHOD && rx.text == "parse" && (name == "unwrap" || name == "expect" || name == "unwrap_or" || name == "unwrap_or_default" || name == "ok" && types.head(want) == "Option") {
            let saveWant = self.wantTy;
            self.wantTy = name == "ok" ? types.arg(want, 0) : want;
            let out = ref self.emitMethodInner(e, want);
            self.wantTy = saveWant;
            return out;
        }
        ref self.emitMethodInner(e, want)
    }

    fn emitMethodInner(ref self, int e, view str want) : str {
        let x = self.ex(e);
        let name = x.text;
        let rt0 = self.typeOf(x.a);
        let rt = self.derefTy(rt0);
        let h = types.head(rt);
        let args = x.list;
        let a0 = args.len() > 0 ? args[0] : -1;
        // tx.send(v).unwrap(): send gives a bool
        if (name == "unwrap" || name == "expect" || name == "ok") && self.ex(x.a).kind == ast.EK_METHOD && self.ex(x.a).text == "send" && types.head(self.derefTy(self.typeOf(self.ex(x.a).a))) == "Sender" {
            return ref self.emitExpr(x.a, "", CX_NONE);
        }
        // h.join().unwrap()
        if (name == "unwrap" || name == "expect") && self.ex(x.a).kind == ast.EK_METHOD && self.ex(x.a).text == "join" {
            return "await {ref self.emitExpr(self.ex(x.a).a, "", CX_NONE)}";
        }
        // *m.lock().unwrap()  read
        if (name == "unwrap" || name == "expect") && self.isLockGuard(e) {
            let m = ref self.emitExpr(self.ex(x.a).a, "", CX_NONE);
            return "{m}.get()";
        }
        let md = self.userMethod(rt, name);
        if md != null && !(h == "Option" || h == "Result" || h == "Vec") {
            var r = ref self.emitRecv(x.a);
            let a = ref self.emitArgs(args, md.paramTypes, md.paramModes);
            let mut = md.selfKind == ast.SELF_MUT ? "ref " : "";
            let call = "{r}.{self.methodName(md)}({a})";
            if md.isAsync { return "await {mut}{call}"; }
            return "{mut}{call}";
        }
        let s = ref self.builtinMethod(e, rt, want);
        if s != null { return s; }
        // unknown: keep the call, camelCased
        var r = ref self.emitRecv(x.a);
        var parts = List<str>();
        for a in args { ref parts.push(ref self.emitExpr(a, "", CX_NONE)); }
        ref self.note(x.line, "method `{name}` on `{rt == "" ? "?" : rt}` kept as `{sy.camel(name)}`");
        "{r}.{sy.camel(name)}({parts.join(", ")})"
    }

    // emitRecv writes a method receiver, parenthesized when needed.
    fn emitRecv(ref self, int e) : str {
        let x = self.ex(e);
        var r = ref self.emitExpr(e, "", CX_NONE);
        let k = x.kind;
        // Box<T> of a non-struct is Boxed<T>: reach the value
        let t0 = self.typeOf(e);
        let h0 = types.head(t0);
        if (h0 == "Box" || h0 == "Rc" || h0 == "Arc") && types.args(t0).len() == 1 {
            var inner = types.arg(t0, 0);
            if inner.startsWith("dyn ") { inner = inner.sub(4, inner.len()); }
            let ih = types.head(inner);
            if !self.isUserStruct(inner) && !self.isDynTrait(inner) && ih != "RefCell" && ih != "Mutex" && ih != "RwLock" && !ih.startsWith("Atomic") && !r.endsWith(".v") { r = "{r}.v"; }
        }
        if k == ast.EK_BINARY || k == ast.EK_UNARY && x.op != "*" || k == ast.EK_CAST || k == ast.EK_RANGE || r.startsWith("-") || r.contains("\n") || r.contains(" ?? ") || r.startsWith("await ") || r.startsWith("ref ") || r.endsWith("?") { r = "({r})"; }
        r
    }

    // seq writes a receiver that must be a list (ranges and strings made into one).
    fn seq(ref self, int e) : str {
        let x = self.ex(e);
        let t = self.derefTy(self.typeOf(e));
        if x.kind == ast.EK_PAREN { return ref self.seq(x.a); }
        if x.kind == ast.EK_RANGE {
            return ref self.emitExpr(e, "", CX_NONE);
        }
        if types.head(t) == "Chars" || x.kind == ast.EK_METHOD && x.text == "chars" {
            let r = ref self.emitExpr(x.a, "str", CX_NONE);
            return "{self.helper("rsChars")}({r})";
        }
        ref self.emitRecv(e)
    }

    fn elemOf(view self, view str rt) : str {
        let h = types.head(rt);
        if self.isUserStruct(rt) {
            let nx = self.userMethod(rt, "next");
            if nx != null && types.head(nx.ret) == "Option" { return types.arg(nx.ret, 0); }
        }
        if h == "Range" { return types.arg(rt, 0); }
        if h == "Chars" || rt == "str" { return "char"; }
        types.iterElem(rt)
    }

    // ordExpr writes an Ordering-valued expression as an int (-1, 0, 1).
    fn ordExpr(ref self, int e) : str {
        let x = self.ex(e);
        if x.kind == ast.EK_METHOD {
            if (x.text == "unwrap" || x.text == "expect") { return ref self.ordExpr(x.a); }
            if (x.text == "cmp" || x.text == "partial_cmp" || x.text == "total_cmp") && x.list.len() == 1 {
                let a = ref self.emitExpr(x.a, "", CX_NONE);
                let b = ref self.emitExpr(x.list[0], "", CX_NONE);
                return "{self.helper("rsCmp")}({a}, {b})";
            }
            if x.text == "reverse" && x.list.len() == 0 { return "-{ref self.ordExpr(x.a)}"; }
            if (x.text == "then" || x.text == "then_with") && x.list.len() == 1 {
                let a = ref self.ordExpr(x.a);
                var bx = x.list[0];
                if self.ex(bx).kind == ast.EK_CLOSURE { bx = self.ex(bx).a; }
                let b = ref self.ordExpr(bx);
                return "{self.helper("rsThen")}({a}, {b})";
            }
        }
        if x.kind == ast.EK_BLOCK && x.list.len() == 0 && x.a >= 0 { return ref self.ordExpr(x.a); }
        ref self.emitExpr(e, "Ordering", CX_NONE)
    }

    // lessFromCmp turns a Rust comparator closure into Bismuth's "a before b".
    fn lessFromCmp(ref self, int cl, view str elem) : str {
        let x = self.ex(cl);
        if x.kind != ast.EK_CLOSURE || x.pats.len() != 2 {
            let f = ref self.emitExpr(cl, "", CX_NONE);
            return "(a, b) => {f}(a, b) < 0";
        }
        ref self.pushScope();
        let p0 = self.subIdent(x.pats[0]);
        let p1 = self.subIdent(x.pats[1]);
        let n0 = ref self.declare(p0.kind == ast.PK_IDENT ? p0.name : "a", elem, false, 0);
        let n1 = ref self.declare(p1.kind == ast.PK_IDENT ? p1.name : "b", elem, false, 0);
        var body = x.a;
        while self.ex(body).kind == ast.EK_BLOCK && self.ex(body).list.len() == 0 && self.ex(body).a >= 0 { body = self.ex(body).a; }
        var b = self.ex(body);
        if b.kind == ast.EK_METHOD && (b.text == "unwrap" || b.text == "expect") { b = self.ex(b.a); }
        var out = "";
        if b.kind == ast.EK_METHOD && (b.text == "cmp" || b.text == "partial_cmp" || b.text == "total_cmp") && b.list.len() == 1 {
            let l = ref self.emitExpr(b.a, "", CX_NONE);
            let r = ref self.emitExpr(b.list[0], "", CX_NONE);
            out = "({n0}, {n1}) => {l} < {r}";
        } else {
            let o = ref self.ordExpr(body);
            out = "({n0}, {n1}) => {o} < 0";
        }
        ref self.popScope();
        out
    }

    // cmpLambda: a comparator closure as one returning an int.
    fn cmpLambda(ref self, int cl, view str elem) : str {
        let x = self.ex(cl);
        if x.kind != ast.EK_CLOSURE || x.pats.len() != 2 { return ref self.emitExpr(cl, "", CX_NONE); }
        ref self.pushScope();
        let p0 = self.subIdent(x.pats[0]);
        let p1 = self.subIdent(x.pats[1]);
        let n0 = ref self.declare(p0.kind == ast.PK_IDENT ? p0.name : "a", elem, false, 0);
        let n1 = ref self.declare(p1.kind == ast.PK_IDENT ? p1.name : "b", elem, false, 0);
        let o = ref self.ordExpr(x.a);
        ref self.popScope();
        "({n0}, {n1}) => {o}"
    }

    fn builtinMethod(ref self, int e, view str rt, view str want) : str? {
        let x = self.ex(e);
        let name = x.text;
        let h = types.head(rt);
        let args = x.list;
        let n = args.len();
        let a0 = n > 0 ? args[0] : -1;
        let el = self.elemOf(rt);
        // pass-throughs
        if n == 0 && (name == "iter" || name == "into_iter" || name == "iter_mut" || name == "by_ref" || name == "as_ref" || name == "as_mut" || name == "borrow" || name == "borrow_mut" || name == "as_str" || name == "as_slice" || name == "as_deref" || name == "to_owned" || name == "copied" || name == "cloned" || name == "into" || name == "to_vec" || name == "as_mut_slice") {
            if h == "Receiver" && name == "iter" { return ref self.emitExpr(x.a, "", CX_NONE); }
            if (h == "HashMap" || h == "BTreeMap") && name == "iter" { return "{self.helper("rsEntries")}({ref self.emitRecv(x.a)})"; }
            return ref self.emitExpr(x.a, want, CX_NONE);
        }
        if name == "clone" && n == 0 {
            if h == "Vec" || h == "HashMap" || h == "VecDeque" || h == "HashSet" { return "{ref self.emitRecv(x.a)}.clone()"; }
            return ref self.emitExpr(x.a, want, CX_NONE);
        }
        if name == "to_string" && n == 0 {
            let r = ref self.emitExpr(x.a, "", CX_NONE);
            if rt == "str" { return r; }
            if types.isFloatName(rt) { return "{self.helper("rsF64")}({r})"; }
            return "\"{self.interp(r)}\"";
        }
        if name == "len" && n == 0 {
            if h == "Chars" { return "{ref self.emitRecv(self.ex(x.a).a)}.charCount()"; }
            return "{ref self.seq(x.a)}.len()";
        }
        if name == "is_empty" && n == 0 { return "{ref self.seq(x.a)}.isEmpty()"; }
        if name == "count" && n == 0 {
            let rx = self.ex(x.a);
            if rx.kind == ast.EK_METHOD && rx.text == "chars" { return "{ref self.emitRecv(rx.a)}.charCount()"; }
            return "{ref self.seq(x.a)}.len()";
        }
        if name == "eq" && n == 1 { return "{ref self.emitRecv(x.a)} == {ref self.emitExpr(a0, rt, CX_NONE)}"; }
        if name == "ne" && n == 1 { return "{ref self.emitRecv(x.a)} != {ref self.emitExpr(a0, rt, CX_NONE)}"; }
        if (name == "cmp" || name == "partial_cmp" || name == "total_cmp") && n == 1 { return ref self.ordExpr(e); }
        // ---- Option
        if h == "Option" {
            let inner = types.arg(rt, 0);
            let r = ref self.emitRecv(x.a);
            if name == "unwrap" { return "{r}!"; }
            if name == "expect" { return "({r} ?? panic({ref self.emitExpr(a0, "str", CX_NONE)}))"; }
            if name == "unwrap_or" { return "({r} ?? {ref self.emitExpr(a0, inner, CX_NONE)})"; }
            if name == "unwrap_or_default" { return "({r} ?? {self.zeroOf(inner)})"; }
            if name == "unwrap_or_else" {
                let cl = self.ex(a0);
                let v = cl.kind == ast.EK_CLOSURE ? ref self.emitExpr(cl.a, inner, CX_NONE) : "{ref self.emitExpr(a0, "", CX_NONE)}()";
                return "({r} ?? {v})";
            }
            if name == "is_some" { return "{r} != null"; }
            if name == "is_none" { return "{r} == null"; }
            if name == "map" && n == 1 { return "{self.helper("rsMap")}({r}, {ref self.emitClosure(a0, [inner], "")})"; }
            if name == "and_then" && n == 1 { return "{self.helper("rsAndThen")}({r}, {ref self.emitClosure(a0, [inner], "")})"; }
            if name == "filter" && n == 1 { return "{self.helper("rsFilterOpt")}({r}, {ref self.emitClosure(a0, [inner], "bool")})"; }
            if name == "is_some_and" && n == 1 { return "{self.helper("rsFilterOpt")}({r}, {ref self.emitClosure(a0, [inner], "bool")}) != null"; }
            if name == "or" && n == 1 { return "({r} ?? {ref self.emitExpr(a0, rt, CX_NONE)})"; }
            if name == "ok_or" && n == 1 { return "{self.helper("rsOkOr")}({r}, {ref self.emitExpr(a0, "", CX_NONE)})"; }
            if name == "ok_or_else" && n == 1 && self.ex(a0).kind == ast.EK_CLOSURE && self.ex(a0).pats.len() == 0 {
                return "{self.helper("rsOkOr")}({r}, {ref self.emitExpr(self.ex(a0).a, "", CX_NONE)})";
            }
            if name == "take" && n == 0 {
                let tmp = ref self.newTmp("taken");
                ref self.line("let {tmp} = {r};");
                ref self.line("{r} = null;");
                return tmp;
            }
        }
        // ---- Result
        if h == "Result" {
            let r = ref self.emitRecv(x.a);
            if name == "unwrap" { return "{r}.expect(\"called `Result::unwrap()` on an `Err` value\")"; }
            if name == "expect" { return "{r}.expect({ref self.emitExpr(a0, "str", CX_NONE)})"; }
            if name == "unwrap_or" { return "{r}.or({ref self.emitExpr(a0, types.arg(rt, 0), CX_NONE)})"; }
            if name == "unwrap_or_default" { return "{r}.or({self.zeroOf(types.arg(rt, 0))})"; }
            if name == "unwrap_or_else" && n == 1 { return "{r}.orElse({ref self.emitClosure(a0, [types.arg(rt, 1)], types.arg(rt, 0))})"; }
            if name == "is_ok" { return "{r}.isOk()"; }
            if name == "is_err" { return "{r}.isErr()"; }
            if name == "ok" { return "{r}.ok()"; }
            if name == "err" { return "{r}.err()"; }
        }
        // ---- str
        if rt == "str" {
            let r = ref self.emitRecv(x.a);
            if name == "to_uppercase" { return "{r}.toUpper()"; }
            if name == "to_lowercase" { return "{r}.toLower()"; }
            if name == "to_ascii_uppercase" { return "{r}.toAsciiUpper()"; }
            if name == "to_ascii_lowercase" { return "{r}.toAsciiLower()"; }
            if name == "trim" || name == "trim_start" || name == "trim_end" { return "{r}.{sy.camel(name)}()"; }
            if (name == "trim_matches" || name == "trim_start_matches" || name == "trim_end_matches") && n == 1 {
                let mode = name == "trim_matches" ? 0 : (name == "trim_start_matches" ? 1 : 2);
                let ax = self.ex(a0);
                let at = self.typeOf(a0);
                if ax.kind == ast.EK_CLOSURE {
                    return "{self.helper("rsTrimBy")}({r}, {ref self.emitClosure(a0, ["char"], "bool")}, {mode})";
                }
                if at == "char" {
                    let c = ref self.emitExpr(a0, "char", CX_NONE);
                    return "{self.helper("rsTrimBy")}({r}, ch => ch == {c}, {mode})";
                }
                let p = ref self.emitExpr(a0, "str", CX_NONE);
                return "{self.helper("rsTrimStr")}({r}, {p}, {mode})";
            }
            if name == "split_whitespace" { return "{self.helper("rsWords")}({r})"; }
            if name == "lines" { return "{r}.lines()"; }
            if name == "chars" { return "{self.helper("rsChars")}({r})"; }
            if name == "bytes" || name == "as_bytes" { return "{r}.bytes()"; }
            if name == "repeat" && n == 1 { return "{r}.repeat({ref self.emitExpr(a0, "usize", CX_NONE)})"; }
            if name == "char_indices" { return "{self.helper("rsCharIndices")}({r})"; }
            if n >= 1 && (name == "contains" || name == "starts_with" || name == "ends_with" || name == "find" || name == "rfind" || name == "split" || name == "replace" || name == "strip_prefix" || name == "strip_suffix" || name == "split_once" || name == "matches") {
                var parts = List<str>();
                for a in args { ref parts.push(ref self.strArg(a)); }
                if name == "strip_prefix" || name == "strip_suffix" || name == "split_once" { return "{self.helper(name == "split_once" ? "rsSplitOnce" : (name == "strip_prefix" ? "rsStripPrefix" : "rsStripSuffix"))}({r}, {parts.join(", ")})"; }
                if name == "split" && self.typeOf(a0) == "char" && false { }
                return "{r}.{sy.camel(name)}({parts.join(", ")})";
            }
            if name == "parse" { return ref self.emitParse(e, r, want); }
            if name == "eq_ignore_ascii_case" && n == 1 { return "{r}.toAsciiLower() == {ref self.emitRecv(a0)}.toAsciiLower()"; }
            if name == "push_str" || name == "push" {
                let p = ref self.emitPlace(x.a);
                let v = ref self.emitExpr(a0, "str", CX_NONE);
                return "{p} = \"\{{p}\}{self.interp(v)}\"";
            }
        }
        // ---- char
        if rt == "char" {
            let r = ref self.emitRecv(x.a);
            if name == "is_ascii_digit" || name == "is_numeric" || name == "is_digit" { return "{r}.isDigit()"; }
            if name == "is_alphabetic" || name == "is_ascii_alphabetic" { return "{r}.isAlpha()"; }
            if name == "is_alphanumeric" || name == "is_ascii_alphanumeric" { return "{r}.isAlnum()"; }
            if name == "is_whitespace" || name == "is_ascii_whitespace" { return "{r}.isSpace()"; }
            if name == "is_uppercase" || name == "is_ascii_uppercase" { return "{r}.isUpper()"; }
            if name == "is_lowercase" || name == "is_ascii_lowercase" { return "{r}.isLower()"; }
            if name == "to_ascii_uppercase" || name == "to_uppercase" { return "{r}.toAsciiUpper()"; }
            if name == "to_ascii_lowercase" || name == "to_lowercase" { return "{r}.toAsciiLower()"; }
            if name == "to_digit" { return "{self.helper("rsToDigit")}({r})"; }
            if name == "is_ascii_punctuation" { return "{self.helper("rsIsPunct")}({r})"; }
            if name == "len_utf8" { return "\"\{{r}\}\".len()"; }
        }
        // ---- numbers
        if types.isNumName(rt) {
            let r = ref self.emitRecv(x.a);
            if name == "abs" || name == "sqrt" || name == "floor" || name == "ceil" || name == "round" || name == "trunc" || name == "exp" || name == "ln" || name == "log2" || name == "log10" { return "{r}.{name}()"; }
            if (name == "min" || name == "max") && n == 1 { return "{r}.{name}({ref self.emitExpr(a0, rt, CX_NONE)})"; }
            if name == "pow" && n == 1 { return "{r}.pow({ref self.emitExpr(a0, types.isFloatName(rt) ? rt : types.intName(rt), CX_NONE)})"; }
            if name == "powi" && n == 1 { return "{r}.pow({rt}({ref self.emitExpr(a0, "", CX_NONE)}))"; }
            if name == "powf" && n == 1 { return "{r}.pow({ref self.emitExpr(a0, rt, CX_NONE)})"; }
            if name == "clamp" && n == 2 { return "{r}.clampTo({ref self.emitExpr(a0, rt, CX_NONE)}, {ref self.emitExpr(args[1], rt, CX_NONE)})"; }
            if name == "signum" { return "{self.helper("rsSignum")}({r})"; }
            if name == "is_nan" { return "{r}.isNan()"; }
            if name == "leading_zeros" || name == "trailing_zeros" { return "u32({r}.{sy.camel(name)}())"; }
            if name == "count_ones" { return "{self.helper("rsCountOnes")}(u64({r}))"; }
            if (name == "wrapping_add" || name == "overflowing_add") && n == 1 { return "{r} + {ref self.emitExpr(a0, rt, CX_NONE)}"; }
            if name == "wrapping_sub" && n == 1 { return "{r} - {ref self.emitExpr(a0, rt, CX_NONE)}"; }
            if name == "wrapping_mul" && n == 1 { return "{r} * {ref self.emitExpr(a0, rt, CX_NONE)}"; }
            if name == "saturating_sub" && n == 1 {
                let b = ref self.emitExpr(a0, rt, CX_NONE);
                return "({r} > {b} ? {r} - {b} : 0)";
            }
            if name == "rem_euclid" && n == 1 {
                let b = ref self.emitExpr(a0, rt, CX_NONE);
                return "(({r} % {b}) + {b}) % {b}";
            }
            if (name == "checked_add" || name == "checked_sub" || name == "checked_mul" || name == "checked_div") && n == 1 {
                let op = name == "checked_add" ? "+" : (name == "checked_sub" ? "-" : (name == "checked_mul" ? "*" : "/"));
                let b = ref self.emitExpr(a0, rt, CX_NONE);
                let bt = types.intName(rt);
                if bt != "int" && bt != "i64" && bt != "u64" {
                    // compute in 64 bits, then check it fits
                    if op == "/" { return "({b} == 0 ? null : {bt}.check(int({r}) / int({b})).ok())"; }
                    return "{bt}.check(int({r}) {op} int({b})).ok()";
                }
                let hn = bt == "u64" ? "rsCheckedU64" : "rsCheckedI64";
                return "{self.helper(hn)}({r}, {b}, '{op}')";
            }
            if (name == "saturating_add" || name == "saturating_mul") && n == 1 {
                let op = name == "saturating_add" ? "+" : "*";
                let b = ref self.emitExpr(a0, rt, CX_NONE);
                let bt = types.intName(rt);
                if bt != "int" && bt != "i64" && bt != "u64" { return "{bt}.clamp(int({r}) {op} int({b}))"; }
            }
            if name == "sin" || name == "cos" || name == "tan" || name == "atan" || name == "asin" || name == "acos" || name == "to_radians" || name == "to_degrees" || name == "fract" || name == "hypot" || name == "atan2" {
                var parts = List<str>();
                ref parts.push(rt == "f64" ? r : "f64({r})");
                for a in args { ref parts.push(ref self.emitExpr(a, "f64", CX_NONE)); }
                let hn = "rs{name.sub(0, 1).toAsciiUpper()}{sy.camel(name).sub(1, sy.camel(name).len())}";
                let call = "{self.helper(hn)}({parts.join(", ")})";
                return rt == "f64" ? call : "{rt}({call})";
            }
        }
        // ---- maps
        if h == "HashMap" || h == "BTreeMap" {
            let kt = types.arg(rt, 0);
            let vt = types.arg(rt, 1);
            if name == "insert" && n == 2 {
                let r = ref self.emitPlace(x.a);
                return "ref {r}.set({ref self.emitExpr(a0, kt, CX_NONE)}, {ref self.emitExpr(args[1], vt, CX_NONE)})";
            }
            let r = ref self.emitRecv(x.a);
            if (name == "get" || name == "get_mut") && n == 1 { return "{r}.get({ref self.emitExpr(a0, kt, CX_NONE)})"; }
            if name == "contains_key" && n == 1 { return "{r}.has({ref self.emitExpr(a0, kt, CX_NONE)})"; }
            if name == "remove" && n == 1 { return "ref {ref self.emitPlace(x.a)}.remove({ref self.emitExpr(a0, kt, CX_NONE)})"; }
            if name == "keys" || name == "values" { return "{r}.{name}()"; }
            if name == "values_mut" { return "{r}.values()"; }
            if name == "clear" { return "ref {ref self.emitPlace(x.a)}.clear()"; }
            if name == "entry" { return r; }
        }
        // ---- sets
        if h == "HashSet" || h == "BTreeSet" {
            if name == "insert" && n == 1 { return "ref {ref self.emitPlace(x.a)}.add({ref self.emitExpr(a0, el, CX_NONE)})"; }
            if name == "remove" && n == 1 { return "ref {ref self.emitPlace(x.a)}.remove({ref self.emitExpr(a0, el, CX_NONE)})"; }
            if name == "contains" && n == 1 { return "{ref self.emitRecv(x.a)}.has({ref self.emitExpr(a0, el, CX_NONE)})"; }
            if h == "HashSet" && n == 1 {
                let ops = ["intersection", "union", "difference", "symmetric_difference", "is_subset", "is_superset", "is_disjoint"];
                let bis = ["intersect", "union", "difference", "symmetricDifference", "isSubset", "isSuperset", "isDisjoint"];
                for i, o in ops {
                    if name == o { return "{ref self.emitRecv(x.a)}.{bis[i]}({ref self.emitExpr(a0, rt, CX_NONE)})"; }
                }
            }
        }
        // ---- deques
        if h == "VecDeque" {
            let r = ref self.emitPlace(x.a);
            if name == "push_back" { return "ref {r}.pushBack({ref self.emitExpr(a0, el, CX_NONE)})"; }
            if name == "push_front" { return "ref {r}.pushFront({ref self.emitExpr(a0, el, CX_NONE)})"; }
            if name == "pop_front" { return "ref {r}.popFront()"; }
            if name == "pop_back" { return "ref {r}.popBack()"; }
            if name == "front" { return "{r}.front()"; }
            if name == "back" { return "{r}.back()"; }
        }
        // ---- concurrency
        if h == "Mutex" || h == "RwLock" {
            if name == "lock" || name == "read" || name == "write" { return ref self.emitExpr(x.a, "", CX_NONE); }
        }
        if h.startsWith("Atomic") {
            let r = ref self.emitRecv(x.a);
            if name == "load" { return "{r}.load()"; }
            if name == "store" { return "{r}.store({ref self.emitExpr(a0, "", CX_NONE)})"; }
            if name == "fetch_add" { return "{r}.add({ref self.emitExpr(a0, "", CX_NONE)})"; }
            if name == "fetch_sub" { return "{r}.sub({ref self.emitExpr(a0, "", CX_NONE)})"; }
            if name == "swap" { return "{r}.swap({ref self.emitExpr(a0, "", CX_NONE)})"; }
        }
        if h == "Sender" || h == "SyncSender" {
            if name == "send" { return "{ref self.emitRecv(x.a)}.send({ref self.emitExpr(a0, types.arg(rt, 0), CX_NONE)})"; }
        }
        if h == "Receiver" {
            let r = ref self.emitRecv(x.a);
            if name == "recv" { return "{r}.recv()"; }
            if name == "try_recv" { return "{r}.tryRecv()"; }
        }
        if h == "Result" && (name == "unwrap" || name == "expect") { return null; }
        if h == "MutexGuard" { return null; }
        // ---- sequences
        let isSeq = el != "" || h == "Range" || h == "Chars" || h == "Vec";
        if !isSeq { return null; }
        if name == "push" && n == 1 { return "ref {ref self.emitPlace(x.a)}.push({ref self.emitArg(a0, el, 0)})"; }
        if name == "pop" && n == 0 { return "ref {ref self.emitPlace(x.a)}.pop()"; }
        if name == "insert" && n == 2 { return "ref {ref self.emitPlace(x.a)}.insert({ref self.emitExpr(a0, "usize", CX_NONE)}, {ref self.emitExpr(args[1], el, CX_NONE)})"; }
        if (name == "remove" || name == "swap_remove") && n == 1 { return "ref {ref self.emitPlace(x.a)}.{sy.camel(name)}({ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if name == "truncate" && n == 1 { return "ref {ref self.emitPlace(x.a)}.truncate({ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if name == "clear" && n == 0 { return "ref {ref self.emitPlace(x.a)}.clear()"; }
        if name == "reverse" && n == 0 { return "ref {ref self.emitPlace(x.a)}.reverse()"; }
        if (name == "sort" || name == "sort_unstable") && n == 0 { return "ref {ref self.emitPlace(x.a)}.sort()"; }
        if (name == "sort_by" || name == "sort_unstable_by") && n == 1 { return "ref {ref self.emitPlace(x.a)}.stableSortByInPlace({ref self.lessFromCmp(a0, el)})"; }
        if (name == "sort_by_key" || name == "sort_unstable_by_key" || name == "sort_by_cached_key") && n == 1 {
            var rev = false;
            let cx0 = self.ex(a0);
            if cx0.kind == ast.EK_CLOSURE {
                var tail = cx0.a;
                if self.ex(tail).kind == ast.EK_BLOCK { tail = self.ex(tail).a; }
                if tail >= 0 && self.ex(tail).kind == ast.EK_CALL && self.callName(self.ex(tail).a) == "Reverse" { rev = true; }
            }
            self.typedLambda = true;
            let f = ref self.emitClosure(a0, [el], "");
            let tmp = ref self.newTmp("key");
            ref self.line("let {tmp} = {f};");
            return rev ? "ref {ref self.emitPlace(x.a)}.stableSortByInPlace((a, b) => {tmp}(b) < {tmp}(a))" : "ref {ref self.emitPlace(x.a)}.stableSortByInPlace((a, b) => {tmp}(a) < {tmp}(b))";
        }
        if name == "dedup" && n == 0 { return "{self.helper("rsDedup")}(ref {ref self.emitPlace(x.a)})"; }
        if name == "swap" && n == 2 { return "{self.helper("rsSwap")}(ref {ref self.emitPlace(x.a)}, {ref self.emitExpr(a0, "usize", CX_NONE)}, {ref self.emitExpr(args[1], "usize", CX_NONE)})"; }
        if (name == "extend" || name == "extend_from_slice" || name == "append") && n == 1 {
            let other = ref self.seq(self.stripRef(a0));
            return "ref {ref self.emitPlace(x.a)}.append({other})";
        }
        if name == "retain" && n == 1 {
            let p = ref self.emitPlace(x.a);
            return "{p} = {p}.filter({ref self.emitClosure(a0, [el], "bool")})";
        }
        let r = ref self.seq(x.a);
        if name == "contains" && n == 1 { return "{r}.contains({ref self.emitExpr(a0, el, CX_NONE)})"; }
        if name == "binary_search" && n == 1 { return "{self.helper("rsBinarySearch")}({r}, {ref self.emitExpr(a0, el, CX_NONE)})"; }
        if (name == "first" || name == "last") && n == 0 { return "{r}.{name}()"; }
        if name == "get" && n == 1 { return "{r}.get({ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if name == "join" && n == 1 { return "{r}.join({ref self.strArg(a0)})"; }
        if name == "concat" && n == 0 { return "{r}.join(\"\")"; }
        if name == "map" && n == 1 { return "{r}.map({ref self.emitClosure(a0, [el], "")})"; }
        if name == "filter" && n == 1 { return "{r}.filter({ref self.emitClosure(a0, [el], "bool")})"; }
        if name == "for_each" && n == 1 { return "{r}.each({ref self.emitClosure(a0, [el], "()")})"; }
        if name == "fold" && n == 2 {
            let init = ref self.emitExpr(a0, "", CX_NONE);
            let at = self.typeOf(a0);
            return "{r}.fold({init}, {ref self.emitClosure(args[1], [at, el], at)})";
        }
        if (name == "sum" || name == "product") && n == 0 {
            if name == "sum" { return "{r}.sum()"; }
            return "{r}.fold({types.isFloatName(el) ? "1.0" : "1"}, (a, b) => a * b)";
        }
        if (name == "min" || name == "max") && n == 0 { return "{r}.{name}()"; }
        if (name == "any" || name == "all") && n == 1 { return "{r}.{name}({ref self.emitClosure(a0, [el], "bool")})"; }
        if name == "find" && n == 1 { return "{r}.find({ref self.emitClosure(a0, [el], "bool")})"; }
        if name == "position" && n == 1 { return "{r}.findIndex({ref self.emitClosure(a0, [el], "bool")})"; }
        if name == "enumerate" && n == 0 { return "{self.helper("rsEnumerate")}({r})"; }
        if name == "zip" && n == 1 { return "{self.helper("rsZip")}({r}, {ref self.seq(self.stripRef(a0))})"; }
        if name == "rev" && n == 0 { return "{r}.reversed()"; }
        if name == "take" && n == 1 { return "{self.helper("rsTake")}({r}, {ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if name == "skip" && n == 1 { return "{self.helper("rsSkip")}({r}, {ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if name == "step_by" && n == 1 { return "{self.helper("rsStepBy")}({r}, {ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if name == "chain" && n == 1 { return "{self.helper("rsChain")}({r}, {ref self.seq(self.stripRef(a0))})"; }
        if name == "take_while" && n == 1 { return "{self.helper("rsTakeWhile")}({r}, {ref self.emitClosure(a0, [el], "bool")})"; }
        if name == "skip_while" && n == 1 { return "{self.helper("rsSkipWhile")}({r}, {ref self.emitClosure(a0, [el], "bool")})"; }
        if name == "flat_map" && n == 1 { return "{self.helper("rsFlatten")}({r}.map({ref self.emitClosure(a0, [el], "")}))"; }
        if name == "flatten" && n == 0 { return "{self.helper("rsFlatten")}({r})"; }
        if name == "filter_map" && n == 1 {
            let w = want != "" ? want : "{self.wantTy}";
            let rw = types.head(w) == "Vec" ? "Option<{types.iterElem(w)}>" : "";
            return "{self.helper("rsFilterMap")}({r}, {ref self.emitClosure(a0, [el], rw)})";
        }
        if name == "windows" && n == 1 { return "{self.helper("rsWindows")}({r}, {ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if name == "chunks" && n == 1 { return "{self.helper("rsChunks")}({r}, {ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if (name == "max_by" || name == "min_by") && n == 1 { return "{self.helper(name == "max_by" ? "rsMaxBy" : "rsMinBy")}({r}, {ref self.cmpLambda(a0, el)})"; }
        if (name == "max_by_key" || name == "min_by_key") && n == 1 { return "{self.helper(name == "max_by_key" ? "rsMaxByKey" : "rsMinByKey")}({r}, {ref self.emitClosure(a0, [el], "")})"; }
        if (name == "last" || name == "first") && n == 0 { return "{r}.{name}()"; }
        if name == "nth" && n == 1 { return "{r}.get({ref self.emitExpr(a0, "usize", CX_NONE)})"; }
        if name == "next" && n == 0 {
            let rx = self.ex(x.a);
            if rx.kind == ast.EK_PATH && rx.segs.len() == 1 {
                let l = self.lookup(rx.segs[0]);
                if l != null && l.mutable { return "{self.helper("rsNext")}(ref {r})"; }
            }
            return "{r}.first()";
        }
        if name == "peekable" { return r; }
        if name == "collect" { return ref self.emitCollect(e, r, el, want); }
        if name == "to_vec" || name == "clone" { return r; }
        if name == "iter" || name == "into_iter" { return r; }
        null
    }

    fn stripRef(view self, int e) : int {
        var i = e;
        while self.ex(i).kind == ast.EK_REF { i = self.ex(i).a; }
        i
    }

    // strArg writes a pattern argument of a str method: a char becomes a string.
    fn strArg(ref self, int a) : str {
        let t = self.typeOf(a);
        let x = self.ex(self.stripRef(a));
        if x.kind == ast.EK_CHAR { return fmtstr.quote(x.text); }
        let v = ref self.emitExpr(a, "str", CX_NONE);
        if t == "char" { return "\"{self.interp(v)}\""; }
        v
    }

    fn emitCollect(ref self, int e, view str r, view str el, view str want) : str {
        let x = self.ex(e);
        var target = want;
        if x.types.len() > 0 {
            let t = self.canon(x.types[0]);
            if t != "" && !(t.contains("_") && types.head(t) == "Vec") { target = t; }
        }
        let th = types.head(target);
        if target == "str" {
            if el == "char" { return "{self.helper("rsCollectStr")}({r})"; }
            return "{r}.join(\"\")";
        }
        if th == "HashMap" || th == "BTreeMap" { return "{self.helper(th == "HashMap" ? "rsToMap" : "rsToSortedMap")}({r})"; }
        if th == "HashSet" || th == "BTreeSet" { return "{self.helper(th == "HashSet" ? "rsToSet" : "rsToSortedSet")}({r})"; }
        if th == "Result" || th == "Option" {
            ref self.note(x.line, "collect() into {th}<..> keeps the list");
        }
        let rx = self.ex(x.a);
        var src = x.a;
        while self.ex(src).kind == ast.EK_METHOD && self.ex(src).list.len() == 0 && (self.ex(src).text == "into_iter" || self.ex(src).text == "iter" || self.ex(src).text == "cloned" || self.ex(src).text == "drain") { src = self.ex(src).a; }
        let srcH = types.head(self.derefTy(self.typeOf(src)));
        if (srcH == "HashSet" || srcH == "BTreeSet") && (th == "Vec" || th == "") {
            return "{ref self.emitRecv(src)}.toList()";
        }
        if srcH == "HashMap" && (th == "Vec" || th == "") {
            return "{self.helper("rsEntries")}({ref self.emitExpr(src, "", CX_NONE)})";
        }
        if types.head(self.derefTy(self.typeOf(x.a))) == "Receiver" || rx.kind == ast.EK_METHOD && rx.text == "iter" && types.head(self.derefTy(self.typeOf(rx.a))) == "Receiver" {
            let ch = rx.kind == ast.EK_METHOD ? ref self.emitExpr(rx.a, "", CX_NONE) : r;
            return "{self.helper("rsCollectChan")}({ch})";
        }
        r
    }

    // emitParse: str::parse::<T>() by its target type.
    fn emitParse(ref self, int e, view str r, view str want) : str {
        let t = types.arg(self.methodType(e), 0);
        if t == "f64" || t == "f32" {
            if t == "f32" { return "{self.helper("rsParseF32")}({r})"; }
            return "{r}.parseFloat()";
        }
        if t == "bool" { return "{self.helper("rsParseBool")}({r})"; }
        if t == "char" { return "{self.helper("rsParseChar")}({r})"; }
        if t == "str" { return "{self.helper("rsParseStr")}({r})"; }
        if types.isIntName(t) && types.intName(t) == "int" { return "{r}.parseInt()"; }
        if types.isIntName(t) {
            let bt = types.intName(t);
            let hn = "rsParse{bt.sub(0, 1).toAsciiUpper()}{bt.sub(1, bt.len())}";
            return "{self.helper(hn)}({r})";
        }
        if self.isUserStruct(t) || self.isUserEnum(t) { return "{sy.typeName(t)}.fromStr({r})"; }
        "{r}.parseInt()"
    }
}

// ---------------------------------------------------------------- macros

impl Em {
    fn emitMacro(ref self, int e, view str want, bool isStmt) : str {
        let x = self.ex(e);
        let n = x.text;
        let args = x.list;
        if x.names.len() > 0 && args.len() == 0 && n != "vec" {
            ref self.note(x.line, "macro {n}! not translated");
            return "todo()";
        }
        if n == "println" || n == "print" || n == "eprintln" || n == "eprint" {
            var s = args.len() > 0 ? ref self.formatText(args, 0) : "\"\"";
            if n == "println" { return "print({s})"; }
            if n == "eprintln" { return "eprint({s})"; }
            if n == "print" { return "printRaw({s})"; }
            ref self.note(x.line, "eprint! writes a newline in the translation");
            return "eprint({s})";
        }
        if n == "format" { return ref self.formatText(args, 0); }
        if n == "write" || n == "writeln" {
            if args.len() == 0 { return ""; }
            var s = args.len() > 1 ? ref self.formatText(args, 1) : "\"\"";
            if n == "writeln" { s = "{s.sub(0, s.len() - 1)}\\n\""; }
            let target = self.ex(args[0]);
            let tname = target.kind == ast.EK_PATH && target.segs.len() == 1 ? target.segs[0] : "";
            if self.fc.inFormat && tname == self.fc.fmtVar { return "ref b.write({s})"; }
            // a String used as fmt::Write
            let t = self.derefTy(self.typeOf(args[0]));
            if t == "str" {
                let p = ref self.emitPlace(args[0]);
                return "{p} = \"\{{p}\}{self.interp(s)}\"";
            }
            let tv = ref self.emitExpr(args[0], "", CX_NONE);
            ref self.note(x.line, "write! to `{tv}` written as a call to its write method");
            return "ref {tv}.write({s})";
        }
        if n == "panic" {
            if args.len() == 0 { return "panic(\"explicit panic\")"; }
            return "panic({ref self.formatText(args, 0)})";
        }
        if n == "unreachable" { return args.len() == 0 ? "unreachable()" : "panic({ref self.formatText(args, 0)})"; }
        if n == "todo" || n == "unimplemented" { return "todo()"; }
        if n == "assert" || n == "debug_assert" {
            let c = ref self.emitExpr(args[0], "bool", CX_NONE);
            let msg = args.len() > 1 ? ref self.formatText(args, 1) : fmtstr.quote("assertion failed: {self.srcText(args[0])}");
            return "assert({c}, {msg})";
        }
        if n == "assert_eq" || n == "assert_ne" || n == "debug_assert_eq" || n == "debug_assert_ne" {
            let lt = self.typeOf(args[0]);
            let l = ref self.emitExpr(args[0], "", CX_NONE);
            let r = ref self.emitExpr(args[1], lt, CX_NONE);
            let op = n.endsWith("eq") ? "==" : "!=";
            let msg = args.len() > 2 ? ref self.formatText(args, 2) : fmtstr.quote("assertion `left {op} right` failed");
            return "assert({l} {op} {r}, {msg})";
        }
        if n == "vec" {
            var et = types.iterElem(want);
            if et == "" || et.contains("_") { et = types.iterElem(self.typeOf(e)); }
            if x.flag && args.len() == 2 {
                let v = ref self.emitExpr(args[0], et, CX_NONE);
                let c = ref self.emitExpr(args[1], "usize", CX_NONE);
                return "{self.helper("rsRepeat")}({v}, {c})";
            }
            if args.len() == 0 {
                if et == "" || et.contains("_") {
                    ref self.note(x.line, "vec![]: element type not known here");
                    et = "i32";
                }
                return "List<{self.bty(et)}>()";
            }
            var parts = List<str>();
            for a in args { ref parts.push(ref self.emitExpr(a, et, CX_NONE)); }
            return "[{parts.join(", ")}]";
        }
        if n == "matches" {
            let st = self.derefTy(self.typeOf(x.a));
            let v = ref self.emitExpr(x.a, st, CX_NONE);
            let p = self.subIdent(x.pat);
            if x.b < 0 && (p.kind == ast.PK_LIT || p.kind == ast.PK_RANGE || p.kind == ast.PK_OR && self.allLits(p.subs)) {
                let c = ref self.condOf(v, st, x.pat);
                return "({c})";
            }
            // a match giving a bool
            ref self.pushScope();
            var tmp = v;
            if !isIdent(v) {
                tmp = ref self.newTmp("m");
                ref self.line("let {tmp} = {v};");
            }
            var rows = List<Row>();
            ref rows.push(Row { tests: [Test { expr: tmp, ty: st, pat: x.pat }], guard: x.b, body: -3 });
            ref rows.push(Row { body: -4 });
            let m = self.mark();
            ref self.compileRows(rows, M_VALUE);
            let lines = ref self.takeFrom(m);
            ref self.popScope();
            return lines.join("\n");
        }
        if n == "dbg" && args.len() == 1 { return ref self.emitExpr(args[0], want, CX_NONE); }
        if n == "format_args" { return ref self.formatText(args, 0); }
        ref self.note(x.line, "macro {n}! not translated");
        "todo()"
    }

    fn allLits(view self, view List<int> subs) : bool {
        for s in subs {
            let k = self.subIdent(s).kind;
            if k != ast.PK_LIT && k != ast.PK_RANGE { return false; }
        }
        true
    }

    // srcText approximates an expression's Rust text for messages.
    fn srcText(view self, int e) : str {
        let x = self.ex(e);
        match x.kind {
            ast.EK_PATH => x.segs.join("::"),
            ast.EK_INT | ast.EK_FLOAT | ast.EK_BOOL => x.text,
            ast.EK_STR => "\"{x.text}\"",
            ast.EK_BINARY => "{self.srcText(x.a)} {x.op} {self.srcText(x.b)}",
            ast.EK_UNARY => "{x.op}{self.srcText(x.a)}",
            ast.EK_REF => "&{self.srcText(x.a)}",
            ast.EK_FIELD => "{self.srcText(x.a)}.{x.text}",
            ast.EK_METHOD => "{self.srcText(x.a)}.{x.text}(..)",
            ast.EK_CALL => "{self.srcText(x.a)}(..)",
            ast.EK_PAREN => "({self.srcText(x.a)})",
            ast.EK_INDEX => "{self.srcText(x.a)}[{self.srcText(x.b)}]",
            _ => "..",
        }
    }

    // formatText turns a format string and its arguments (from index k)
    // into a Bismuth string with interpolations.
    fn formatText(ref self, view List<int> args, int k) : str {
        if k >= args.len() { return "\"\""; }
        let f = self.ex(args[k]);
        if f.kind != ast.EK_STR {
            let v = ref self.emitExpr(args[k], "str", CX_NONE);
            return v;
        }
        let pieces = fmtstr.parse(f.text);
        // positional and named arguments after the format string
        var pos = List<int>();
        var namedN = List<str>();
        var namedE = List<int>();
        for i in k + 1..args.len() {
            let a = self.ex(args[i]);
            if a.kind == ast.EK_ASSIGN && a.op == "=" && self.ex(a.a).kind == ast.EK_PATH && self.ex(a.a).segs.len() == 1 {
                ref namedN.push(self.ex(a.a).segs[0]);
                ref namedE.push(a.b);
            } else {
                ref pos.push(args[i]);
            }
        }
        var b = StrBuf.new();
        ref b.write("\"");
        for p in pieces {
            if !p.isArg {
                ref b.write(fmtstr.escapeLit(p.text));
                continue;
            }
            var eid = -1;
            var text = "";
            var ty = "";
            if p.argName != "" {
                let ix = namedN.indexOf(p.argName);
                if ix != null {
                    eid = namedE[ix];
                } else {
                    let l = self.lookup(p.argName);
                    if l != null {
                        text = l.bname;
                        ty = l.ty;
                    } else {
                        text = ref self.itemRef([p.argName]);
                        ty = self.pathType(ast.Expr { kind: ast.EK_PATH, segs: [p.argName] });
                    }
                }
            } else if p.argIndex >= 0 && p.argIndex < pos.len() {
                eid = pos[p.argIndex];
            }
            if eid >= 0 {
                text = ref self.emitExpr(eid, "", CX_NONE);
                ty = self.typeOf(eid);
            }
            if p.width != "" {
                // width from an argument: format, then pad
                var wid = -1;
                var wtext = "";
                if p.width.byteAt(0) >= 48 && p.width.byteAt(0) <= 57 {
                    let wi = p.width.parseInt().or(-1);
                    if wi >= 0 && wi < pos.len() { wid = pos[wi]; }
                } else {
                    let ix = namedN.indexOf(p.width);
                    if ix != null {
                        wid = namedE[ix];
                    } else {
                        let l = self.lookup(p.width);
                        wtext = l != null ? l.bname : sy.camel(p.width);
                    }
                }
                if wid >= 0 { wtext = ref self.emitExpr(wid, "usize", CX_NONE); }
                var sp = p.spec;
                var fill = " ";
                var align = types.isNumName(self.derefTy(ty)) ? ">" : "<";
                if sp.len() >= 2 && (sp.sub(1, 2) == "<" || sp.sub(1, 2) == ">" || sp.sub(1, 2) == "^") {
                    fill = sp.sub(0, 1);
                    align = sp.sub(1, 2);
                    sp = sp.sub(2, sp.len());
                } else if sp.len() >= 1 && (sp.sub(0, 1) == "<" || sp.sub(0, 1) == ">" || sp.sub(0, 1) == "^") {
                    align = sp.sub(0, 1);
                    sp = sp.sub(1, sp.len());
                }
                var q = p;
                q.spec = sp;
                q.width = "";
                let inner = ref self.interpArg(text, ty, q);
                let fc = fill == "'" ? "\\'" : fill;
                ref b.write("\{{self.helper("rsPad")}(\"{inner}\", {wtext}, '{align}', '{fc}')\}");
                continue;
            }
            ref b.write(ref self.interpArg(text, ty, p));
        }
        ref b.write("\"");
        b.str()
    }

    // interpArg writes one `{..}` of a format string per the argument's
    // type: Rust's float display, Option's and enums' debug forms.
    fn interpArg(ref self, view str text0, view str ty0, view fmtstr.Piece p) : str {
        let ty = self.derefTy(ty0);
        let h = types.head(ty);
        var text = text0;
        var spec = p.spec;
        if text.contains("\n") {
            // a multi-line value can't sit inside the string: name it first
            let tmp = ref self.newTmp("arg");
            ref self.line("let {tmp} = {text};");
            text = tmp;
        }
        if text.contains(" ? ") || text.contains(" ?? ") || text.contains("\n") || text.contains(": ") || text.startsWith("await ") || text.startsWith("ref ") { text = "({text})"; }
        if types.head(ty0) == "Box" && !self.isUserStruct(ty) && !self.isDynTrait(ty) { text = "{text}.v"; }
        if !p.debug && (ty == "ParseIntError" || ty == "ParseFloatError") {
            // Rust's messages for parse errors
            return "\{{self.helper("rsParseErrMsg")}({text}, {ty == "ParseFloatError"})\}";
        }
        if p.debug {
            if h == "Option" { return "\{{self.helper("rsOpt")}({text})\}"; }
            if h == "Vec" && types.head(types.arg(ty, 0)) == "Option" { return "\{{self.helper("rsOptList")}({text})\}"; }
            if types.isFloatName(ty) && !p.hasPrecision { return "\{{self.helper("rsF64Debug")}({text})\}"; }
            return spec == "" ? "\{{text}:?\}" : "\{{text}:{spec}\}";
        }
        if types.isFloatName(ty) && !p.hasPrecision {
            let v = "{self.helper("rsF64")}({ty == "f32" ? "f64({text})" : text})";
            if spec != "" {
                // a padded number aligns right, as Rust's do
                if spec.len() > 0 && spec.byteAt(0) >= 48 && spec.byteAt(0) <= 57 && !spec.startsWith("0") { spec = ">{spec}"; }
                return "\{{v}:{spec}\}";
            }
            return "\{{v}\}";
        }
        if spec != "" { return "\{{text}:{spec}\}"; }
        "\{{text}\}"
    }
}

// ---------------------------------------------------------------- support code

// helperDeps: helpers that use other helpers.
fn helperDeps(view str h) : List<str> {
    if h == "rsOptList" { return ["rsOpt"]; }
    if h == "rsMaxByKey" || h == "rsMinByKey" { return List<str>(); }
    if h == "rsParseU8" || h == "rsParseU16" || h == "rsParseU32" || h == "rsParseU64" || h == "rsParseI8" || h == "rsParseI16" { return List<str>(); }
    List<str>()
}

// helperSource writes the Rust runtime helpers a translation uses.
fn helperSource(view List<str> names0, bool priv0) : str {
    var names = List<str>();
    for n in names0 {
        if !names.contains(n) { ref names.push(n); }
        for d in helperDeps(n) {
            if !names.contains(d) { ref names.push(d); }
        }
    }
    let sorted = names.sorted();
    var b = StrBuf.new();
    for n in sorted {
        let src = helperText(n);
        if src == "" { continue; }
        ref b.write(src);
        ref b.write("\n");
    }
    b.str()
}

fn helperText(view str n) : str {
    if n == "Boxed" { return "// Boxed holds a Box<T> of a non-struct T (Shared needs a struct).\nstruct Boxed<T> \{\n    T v;\n\}\n"; }
    if n == "rsF64" { return "// rsF64 prints a float as Rust's Display does: no `.0` on whole numbers.\nfn rsF64(f64 x) : str \{\n    if x == x.trunc() && x.abs() < 1e16 \{ return \"\{int(x)\}\"; \}\n    \"\{x\}\"\n\}\n"; }
    if n == "rsF64Debug" { return "fn rsF64Debug(f64 x) : str \{\n    if x == x.trunc() && x.abs() < 1e16 \{ return \"\{int(x)\}.0\"; \}\n    \"\{x\}\"\n\}\n"; }
    if n == "rsOpt" { return "// rsOpt prints an Option as Rust's Debug does.\nfn rsOpt<T>(T? o) : str \{\n    if o != null \{ return \"Some(\{o:?\})\"; \}\n    \"None\"\n\}\n"; }
    if n == "rsOptList" { return "fn rsOptList<T>(view List<T?> xs) : str \{\n    var parts = List<str>();\n    for x in xs \{ ref parts.push(rsOpt(x)); \}\n    \"[\{parts.join(\", \")\}]\"\n\}\n"; }
    if n == "rsRange" { return "fn rsRange<T>(T a, T b) : List<T> \{\n    var out = List<T>();\n    var i = a;\n    while i < b \{\n        ref out.push(i);\n        i += 1;\n    \}\n    out\n\}\n"; }
    if n == "rsRepeat" { return "fn rsRepeat<T>(T v, int n) : List<T> \{\n    var out = List<T>.withCapacity(n);\n    for _ in 0..n \{ ref out.push(v); \}\n    out\n\}\n"; }
    if n == "rsWords" { return "// rsWords is str::split_whitespace.\nfn rsWords(view str s) : List<str> \{\n    var out = List<str>();\n    var start = -1;\n    for i in 0..s.len() \{\n        let c = s.byteAt(i);\n        let sp = c == 32 || c == 9 || c == 10 || c == 13;\n        if sp && start >= 0 \{\n            ref out.push(s.sub(start, i));\n            start = -1;\n        \} else if !sp && start < 0 \{\n            start = i;\n        \}\n    \}\n    if start >= 0 \{ ref out.push(s.sub(start, s.len())); \}\n    out\n\}\n"; }
    if n == "rsChars" { return "fn rsChars(view str s) : List<char> \{\n    var out = List<char>();\n    for c in s.chars() \{ ref out.push(c); \}\n    out\n\}\n"; }
    if n == "rsCharIndices" { return "fn rsCharIndices(view str s) : List<(int, char)> \{\n    var out = List<(int, char)>();\n    var i = 0;\n    for c in s.chars() \{\n        ref out.push((i, c));\n        i += \"\{c\}\".len();\n    \}\n    out\n\}\n"; }
    if n == "rsCollectStr" { return "fn rsCollectStr(view List<char> cs) : str \{\n    var b = StrBuf.new();\n    for c in cs \{ ref b.writeChar(c); \}\n    b.str()\n\}\n"; }
    if n == "rsEnumerate" { return "fn rsEnumerate<T>(view List<T> xs) : List<(int, T)> \{\n    var out = List<(int, T)>();\n    for i, x in xs \{ ref out.push((i, x)); \}\n    out\n\}\n"; }
    if n == "rsZip" { return "fn rsZip<A, B>(view List<A> a, view List<B> b) : List<(A, B)> \{\n    var out = List<(A, B)>();\n    let n = min(a.len(), b.len());\n    for i in 0..n \{ ref out.push((a[i], b[i])); \}\n    out\n\}\n"; }
    if n == "rsTake" { return "fn rsTake<T>(view List<T> xs, int n) : List<T> \{ xs.sub(0, min(n, xs.len())).toList() \}\n"; }
    if n == "rsSkip" { return "fn rsSkip<T>(view List<T> xs, int n) : List<T> \{ xs.sub(min(n, xs.len()), xs.len()).toList() \}\n"; }
    if n == "rsStepBy" { return "fn rsStepBy<T>(view List<T> xs, int step) : List<T> \{\n    var out = List<T>();\n    var i = 0;\n    while i < xs.len() \{\n        ref out.push(xs[i]);\n        i += step;\n    \}\n    out\n\}\n"; }
    if n == "rsChain" { return "fn rsChain<T>(view List<T> a, view List<T> b) : List<T> \{\n    var out = a.clone();\n    ref out.append(b);\n    out\n\}\n"; }
    if n == "rsTakeWhile" { return "fn rsTakeWhile<T>(view List<T> xs, fn(view T) : bool f) : List<T> \{\n    var out = List<T>();\n    for x in xs \{\n        if !f(x) \{ break; \}\n        ref out.push(x);\n    \}\n    out\n\}\n"; }
    if n == "rsSkipWhile" { return "fn rsSkipWhile<T>(view List<T> xs, fn(view T) : bool f) : List<T> \{\n    var out = List<T>();\n    var on = false;\n    for x in xs \{\n        if !on && f(x) \{ continue; \}\n        on = true;\n        ref out.push(x);\n    \}\n    out\n\}\n"; }
    if n == "rsFlatten" { return "fn rsFlatten<T>(view List<List<T>> xss) : List<T> \{\n    var out = List<T>();\n    for xs in xss \{ ref out.append(xs); \}\n    out\n\}\n"; }
    if n == "rsFilterMap" { return "fn rsFilterMap<T, U>(view List<T> xs, fn(view T) : U? f) : List<U> \{\n    var out = List<U>();\n    for x in xs \{\n        let y = f(x);\n        if y != null \{ ref out.push(y); \}\n    \}\n    out\n\}\n"; }
    if n == "rsWindows" { return "fn rsWindows<T>(view List<T> xs, int n) : List<List<T>> \{\n    var out = List<List<T>>();\n    var i = 0;\n    while i + n <= xs.len() \{\n        ref out.push(xs.sub(i, i + n).toList());\n        i += 1;\n    \}\n    out\n\}\n"; }
    if n == "rsChunks" { return "fn rsChunks<T>(view List<T> xs, int n) : List<List<T>> \{\n    var out = List<List<T>>();\n    var i = 0;\n    while i < xs.len() \{\n        ref out.push(xs.sub(i, min(i + n, xs.len())).toList());\n        i += n;\n    \}\n    out\n\}\n"; }
    if n == "rsCmp" { return "// rsCmp is Ord::cmp as an int: -1, 0 or 1.\nfn rsCmp<T>(T a, T b) : int \{\n    if a < b \{ return -1; \}\n    if b < a \{ return 1; \}\n    0\n\}\n"; }
    if n == "rsThen" { return "fn rsThen(int a, int b) : int \{ a != 0 ? a : b \}\n"; }
    if n == "rsMaxBy" { return "// rsMaxBy is Iterator::max_by: the last of equal maxima.\nfn rsMaxBy<T>(view List<T> xs, fn(view T, view T) : int cmp) : T? \{\n    if xs.len() == 0 \{ return null; \}\n    var best = 0;\n    for i in 1..xs.len() \{\n        if cmp(xs[i], xs[best]) >= 0 \{ best = i; \}\n    \}\n    xs[best]\n\}\n"; }
    if n == "rsMinBy" { return "fn rsMinBy<T>(view List<T> xs, fn(view T, view T) : int cmp) : T? \{\n    if xs.len() == 0 \{ return null; \}\n    var best = 0;\n    for i in 1..xs.len() \{\n        if cmp(xs[i], xs[best]) < 0 \{ best = i; \}\n    \}\n    xs[best]\n\}\n"; }
    if n == "rsMaxByKey" { return "fn rsMaxByKey<T, K>(view List<T> xs, fn(view T) : K key) : T? \{\n    if xs.len() == 0 \{ return null; \}\n    var best = 0;\n    for i in 1..xs.len() \{\n        if !(key(xs[i]) < key(xs[best])) \{ best = i; \}\n    \}\n    xs[best]\n\}\n"; }
    if n == "rsMinByKey" { return "fn rsMinByKey<T, K>(view List<T> xs, fn(view T) : K key) : T? \{\n    if xs.len() == 0 \{ return null; \}\n    var best = 0;\n    for i in 1..xs.len() \{\n        if key(xs[i]) < key(xs[best]) \{ best = i; \}\n    \}\n    xs[best]\n\}\n"; }
    if n == "rsTrimBy" { return "fn rsTrimBy(view str s, fn(char) : bool f, int mode) : str \{\n    var cs = List<char>();\n    for c in s.chars() \{ ref cs.push(c); \}\n    var a = 0;\n    var b = cs.len();\n    if mode != 2 \{ while a < b && f(cs[a]) \{ a += 1; \} \}\n    if mode != 1 \{ while b > a && f(cs[b - 1]) \{ b -= 1; \} \}\n    var out = StrBuf.new();\n    for i in a..b \{ ref out.writeChar(cs[i]); \}\n    out.str()\n\}\n"; }
    if n == "rsTrimStr" { return "fn rsTrimStr(view str s, view str p, int mode) : str \{\n    var r = s;\n    if p.len() == 0 \{ return r; \}\n    if mode != 2 \{ while r.startsWith(p) \{ r = r.sub(p.len(), r.len()); \} \}\n    if mode != 1 \{ while r.endsWith(p) \{ r = r.sub(0, r.len() - p.len()); \} \}\n    r\n\}\n"; }
    if n == "rsToSortedMap" { return "fn rsToSortedMap<K, V>(view List<(K, V)> xs) : collections.SortedMap<K, V> \{\n    var m = collections.SortedMap<K, V>.new();\n    for (k, v) in xs \{ ref m.set(k, v); \}\n    m\n\}\n"; }
    if n == "rsToSortedSet" { return "fn rsToSortedSet<T>(view List<T> xs) : collections.SortedSet<T> \{\n    var s = collections.SortedSet<T>.new();\n    for x in xs \{ ref s.add(x); \}\n    s\n\}\n"; }
    if n == "rsBinarySearch" { return "fn rsBinarySearch<T>(view List<T> xs, view T x) : int ! int \{\n    var lo = 0;\n    var hi = xs.len();\n    while lo < hi \{\n        let mid = (lo + hi) / 2;\n        if xs[mid] == x \{ return .Ok(mid); \}\n        if xs[mid] < x \{ lo = mid + 1; \} else \{ hi = mid; \}\n    \}\n    .Err(lo)\n\}\n"; }
    if n == "rsCheckedI64" { return "fn rsCheckedI64(int a, int b, char op) : int? \{\n    if op == '+' \{ let r = a + b; return (b > 0 && r < a) || (b < 0 && r > a) ? null : r; \}\n    if op == '-' \{ let r = a - b; return (b > 0 && r > a) || (b < 0 && r < a) ? null : r; \}\n    if op == '*' \{\n        if a == 0 || b == 0 \{ return 0; \}\n        let r = a * b;\n        return r / b != a || (a == -1 && b == int.min) || (b == -1 && a == int.min) ? null : r;\n    \}\n    b == 0 || (a == int.min && b == -1) ? null : a / b\n\}\n"; }
    if n == "rsCheckedU64" { return "fn rsCheckedU64(u64 a, u64 b, char op) : u64? \{\n    if op == '+' \{ let r = a + b; return r < a ? null : r; \}\n    if op == '-' \{ return b > a ? null : a - b; \}\n    if op == '*' \{\n        if a == 0 || b == 0 \{ return 0; \}\n        let r = a * b;\n        return r / b != a ? null : r;\n    \}\n    b == 0 ? null : a / b\n\}\n"; }
    if n == "rsPad" { return "fn rsPad(view str s, int w, char align, char fill) : str \{\n    let n = s.charCount();\n    if n >= w \{ return s; \}\n    let pad = w - n;\n    let left = align == '>' ? pad : (align == '^' ? pad / 2 : 0);\n    var b = StrBuf.new();\n    for _ in 0..left \{ ref b.writeChar(fill); \}\n    ref b.write(s);\n    for _ in 0..pad - left \{ ref b.writeChar(fill); \}\n    b.str()\n\}\n"; }
    if n == "rsParseErrMsg" { return "fn rsParseErrMsg(ParseError e, bool isFloat) : str \{\n    match e \{\n        Empty => isFloat ? \"cannot parse float from empty string\" : \"cannot parse integer from empty string\",\n        Invalid(_) => isFloat ? \"invalid float literal\" : \"invalid digit found in string\",\n    \}\n\}\n"; }
    if n == "rsNext" { return "fn rsNext<T>(ref List<T> xs) : T? \{\n    if xs.len() == 0 \{ return null; \}\n    ref xs.remove(0)\n\}\n"; }
    if n == "rsSwap" { return "fn rsSwap<T>(ref List<T> xs, int i, int j) \{\n    let t = xs[i];\n    xs[i] = xs[j];\n    xs[j] = t;\n\}\n"; }
    if n == "rsDedup" { return "fn rsDedup<T>(ref List<T> xs) \{\n    var out = List<T>();\n    for x in xs \{\n        let last = out.last();\n        if last == null || last != x \{ ref out.push(x); \}\n    \}\n    xs = out;\n\}\n"; }
    if n == "rsCollectChan" { return "fn rsCollectChan<T>(Chan<T> ch) : List<T> \{\n    var out = List<T>();\n    for v in ch \{ ref out.push(v); \}\n    out\n\}\n"; }
    if n == "rsToDigit" { return "fn rsToDigit(char c) : u32? \{\n    if c.isDigit() \{ return u32(c) - 48; \}\n    null\n\}\n"; }
    if n == "rsFromDigit" { return "fn rsFromDigit(u32 d) : char? \{\n    if d < 10 \{ return char(48 + d); \}\n    null\n\}\n"; }
    if n == "rsIsPunct" { return "fn rsIsPunct(char c) : bool \{\n    let n = u32(c);\n    n >= 33 && n <= 47 || n >= 58 && n <= 64 || n >= 91 && n <= 96 || n >= 123 && n <= 126\n\}\n"; }
    if n == "rsMap" { return "// rsMap is Option::map.\nfn rsMap<T, U>(T? o, fn(view T) : U f) : U? \{\n    if o != null \{ return f(o); \}\n    null\n\}\n"; }
    if n == "rsAndThen" { return "fn rsAndThen<T, U>(T? o, fn(view T) : U? f) : U? \{\n    if o != null \{ return f(o); \}\n    null\n\}\n"; }
    if n == "rsFilterOpt" { return "fn rsFilterOpt<T>(T? o, fn(view T) : bool f) : T? \{\n    if o != null && f(o) \{ return o; \}\n    null\n\}\n"; }
    if n == "rsOkOr" { return "fn rsOkOr<T, E>(T? o, E e) : T ! E \{\n    if o != null \{ return o; \}\n    e\n\}\n"; }
    if n == "rsEntries" { return "fn rsEntries<K, V>(view Map<K, V> m) : List<(K, V)> \{\n    var out = List<(K, V)>();\n    for k, v in m \{ ref out.push((k, v)); \}\n    out\n\}\n"; }
    if n == "rsToMap" { return "fn rsToMap<K, V>(view List<(K, V)> xs) : Map<K, V> \{\n    var m = Map<K, V>();\n    for (k, v) in xs \{ ref m.set(k, v); \}\n    m\n\}\n"; }
    if n == "rsToSet" { return "fn rsToSet<T>(view List<T> xs) : collections.Set<T> \{\n    var s = collections.Set<T>();\n    for x in xs \{ ref s.add(x); \}\n    s\n\}\n"; }
    if n == "rsSplitOnce" { return "fn rsSplitOnce(view str s, view str sep) : (str, str)? \{\n    let i = s.find(sep);\n    if i == null \{ return null; \}\n    (s.sub(0, i), s.sub(i + sep.len(), s.len()))\n\}\n"; }
    if n == "rsStripPrefix" { return "fn rsStripPrefix(view str s, view str p) : str? \{\n    if s.startsWith(p) \{ return s.sub(p.len(), s.len()); \}\n    null\n\}\n"; }
    if n == "rsStripSuffix" { return "fn rsStripSuffix(view str s, view str p) : str? \{\n    if s.endsWith(p) \{ return s.sub(0, s.len() - p.len()); \}\n    null\n\}\n"; }
    if n == "rsSignum" { return "fn rsSignum<T>(T x) : T \{\n    if x > 0 \{ return 1; \}\n    if x < 0 \{ return -1; \}\n    0\n\}\n"; }
    if n == "rsCountOnes" { return "fn rsCountOnes(u64 x) : u32 \{\n    var n = 0u32;\n    var v = x;\n    while v != 0 \{\n        n += u32(v & 1);\n        v >>= 1;\n    \}\n    n\n\}\n"; }
    if n == "rsParseBool" { return "fn rsParseBool(view str s) : bool ! str \{\n    if s == \"true\" \{ return true; \}\n    if s == \"false\" \{ return false; \}\n    .Err(\"provided string was not `true` or `false`\")\n\}\n"; }
    if n == "rsParseChar" { return "fn rsParseChar(view str s) : char ! str \{\n    if s.charCount() != 1 \{ return \"invalid character\"; \}\n    var c = ' ';\n    for ch in s.chars() \{ c = ch; \}\n    c\n\}\n"; }
    if n == "rsParseStr" { return "fn rsParseStr(view str s) : str ! str \{ .Ok(s) \}\n"; }
    if n == "rsParseF32" { return "fn rsParseF32(view str s) : f32 ! ParseError \{ f32(s.parseFloat()?) \}\n"; }
    if n.startsWith("rsParse") {
        let t = n.sub(7, n.len()).toAsciiLower();
        return "fn {n}(view str s) : {t} ! str \{\n    let n = match s.parseInt() \{\n        Ok(v) => v,\n        Err(e) => \{ return \"invalid digit found in string\"; \},\n    \};\n    match {t}.check(n) \{\n        Ok(v) => v,\n        Err(e) => \{ return \"number too large to fit in target type\"; \},\n    \}\n\}\n";
    }
    if n.startsWith("rs") && n.len() > 2 {
        // math through libm
        let f = sy.camel(n.sub(2, n.len()));
        var cname = f.toAsciiLower();
        if f == "toRadians" { return "fn rsToRadians(f64 x) : f64 \{ x * 3.141592653589793 / 180.0 \}\n"; }
        if f == "toDegrees" { return "fn rsToDegrees(f64 x) : f64 \{ x * 180.0 / 3.141592653589793 \}\n"; }
        if f == "fract" { return "fn rsFract(f64 x) : f64 \{ x - x.trunc() \}\n"; }
        if f == "hypot" { return "fn rsHypot(f64 x, f64 y) : f64 \{ (x * x + y * y).sqrt() \}\n"; }
        if f == "atan2" { return "extern c fn atan2(f64 y, f64 x) : f64;\n\nfn rsAtan2(f64 y, f64 x) : f64 \{ atan2(y, x) \}\n"; }
        return "extern c fn {cname}(f64 x) : f64;\n\nfn {n}(f64 x) : f64 \{ {cname}(x) \}\n";
    }
    ""
}
