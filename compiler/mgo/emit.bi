// mgo.emit: Go syntax trees -> idiomatic Bismuth source, one package
// (module) at a time. It infers enough of Go's types to pick Bismuth's
// forms: `let` or `var`, `view`/`ref` receivers and `ref` at call sites,
// `T ! str` results with `?`, interpolated strings for fmt and +, ranges for
// counting loops, enums for interfaces (a closed world) and Shared<T> for
// pointers.

import mgo.analyze;
import mgo.goast;
import mgo.gotypes;
import mgo.model;
import mgo.runtime;

struct Local {
    str name = "";
    str ty = "";
    str bi = "";
    bool nullable = false;
}

struct LoopCtx {
    str label = "";
    str post = "";
    str brkFlag = "";
    str contFlag = "";
    bool isSwitch = false;
}

struct Emitter {
    model.Program p;
    int file = -1;
    model.FileCtx fc = model.FileCtx {};
    str pkg = "";
    StrBuf out = StrBuf.new();
    int ind = 0;
    List<Map<str, Local>> scopes = List<Map<str, Local>>();
    Map<str, bool> mutated = Map<str, bool>();
    Map<str, bool> addressed = Map<str, bool>();
    List<str> narrowed = List<str>();
    str resKind = "void";
    List<str> results = List<str>();
    List<str> resNames = List<str>();
    str recvName = "";
    str recvType = "";
    List<LoopCtx> loops = List<LoopCtx>();
    List<str> helpers = List<str>();
    List<str> notes = List<str>();
    List<str> lifted = List<str>();
    List<str> imports = List<str>();
    int tmp = 0;
    bool usesGlobals = false;
    bool fnUsesGlobals = false;
    List<str> tparams = List<str>();
    int iota = 0;
    int curFunc = -1;
    analyze.Facts facts = analyze.Facts {};
    int initCount = 0;
    bool keepResult = false;
    bool inMain = false;
    str recoverVar = "";  // what recover() reads inside a deferred handler
    bool inTrap = false;  // emitting a panicTrap body: returns assign the results
    int calleeNode = -1;  // the expression being called, so a method there is no method value

    // ---- output ----

    fn line(ref self, view str s) {
        for i in 0..self.ind { ref self.out.write("    "); }
        ref self.out.write(s);
        ref self.out.write("\n");
    }

    fn comment(ref self, view str doc) {
        if doc == "" { return; }
        for l in doc.lines() {
            var t = l;
            if t.startsWith(" ") { t = t.sub(1, t.len()); }
            if t.trim() == "" {
                ref self.line("//");
            } else {
                ref self.line("// {t.trimEnd()}");
            }
        }
    }

    fn note(ref self, view str s) {
        let f = self.p.files[self.file].path;
        let msg = "{f}: {s}";
        for n in self.notes {
            if n == msg { return; }
        }
        ref self.notes.push(msg);
    }

    fn use(ref self, view str h) {
        for x in self.helpers {
            if x == h { return; }
        }
        ref self.helpers.push(h);
    }

    fn need(ref self, view str imp) {
        for x in self.imports {
            if x == imp { return; }
        }
        ref self.imports.push(imp);
    }

    fn fresh(ref self, view str base) : str {
        self.tmp += 1;
        "{base}{self.tmp}"
    }

    // ---- scopes ----

    fn push(ref self) { ref self.scopes.push(Map<str, Local>()); }

    fn pop(ref self) { ref self.scopes.pop(); }

    fn declare(ref self, view str name, view str ty, bool nullable) : str {
        if name == "_" { return "_"; }
        let bi = gotypes.safeName(name);
        if self.scopes.len() == 0 { ref self.push(); }
        let k = self.scopes.len() - 1;
        ref self.scopes[k].set(name, Local { name: name, ty: ty, bi: bi, nullable: nullable });
        bi
    }

    fn lookup(view self, view str name) : Local? {
        var k = self.scopes.len() - 1;
        while k >= 0 {
            let l = self.scopes[k].get(name);
            if l != null { return l; }
            k -= 1;
        }
        null
    }

    fn setLocalType(ref self, view str name, view str ty) {
        var k = self.scopes.len() - 1;
        while k >= 0 {
            let l = self.scopes[k].get(name);
            if l != null {
                var l2 = l;
                l2.ty = ty;
                ref self.scopes[k].set(name, l2);
                return;
            }
            k -= 1;
        }
    }

    fn isNarrowed(view self, view str name) : bool {
        for n in self.narrowed {
            if n == name { return true; }
        }
        false
    }

    // ---- tree access ----

    fn kind(view self, int n) : int { self.p.tree.kindOf(n) }

    fn text(view self, int n) : str { self.p.tree.textOf(n) }

    fn kid(view self, int n, int i) : int { self.p.tree.kid(n, i) }

    fn kids(view self, int n) : List<int> {
        if n < 0 { return List<int>(); }
        self.p.tree.nodes[n].kids
    }

    fn typeOfNode(view self, int n) : str { model.typeStr(self.p, self.fc, n) }

    // ---- names ----

    fn isLocalPkg(view self, view str name) : bool { self.p.pkgByName.has(name) }

    fn typeRef(view self, view str goT) : str {
        // a named type as Bismuth spells it here
        let q = gotypes.qualifier(goT);
        let base = gotypes.upperFirst(gotypes.baseName(goT));
        if q == "" || q == self.pkg { return base; }
        if self.isLocalPkg(q) { return "{self.modName(q)}.{base}"; }
        base
    }

    fn modName(view self, view str pkgName) : str {
        let pi = self.p.pkgByName.get(pkgName) ?? -1;
        if pi < 0 { return pkgName; }
        let mp = self.p.pkgs[pi].modPath;
        let i = mp.rfind(".");
        if i == null { return mp; }
        mp.sub(i + 1, mp.len())
    }

    fn constName(view self, view str pkg, view str name) : str {
        let n = gotypes.screaming(name);
        if pkg == self.pkg { return n; }
        "{self.modName(pkg)}.{n}"
    }

    fn funcName(view self, view str pkg, view str name) : str {
        var n = gotypes.safeName(gotypes.lowerFirst(name));
        if name == "New" {
            // New in package store making a *Store reads as newStore
            let fi = self.p.funcInfo("{pkg}.New");
            if fi >= 0 && self.p.funcs[fi].rtypes.len() > 0 {
                var r = self.p.funcs[fi].rtypes[0];
                if gotypes.isPtr(r) { r = gotypes.elem(r); }
                let b = gotypes.baseName(gotypes.stripTypeArgs(r));
                if gotypes.qualifier(r) == pkg && b != "" { n = "new{gotypes.upperFirst(b)}"; }
            }
        }
        if pkg == self.pkg { return n; }
        "{self.modName(pkg)}.{n}"
    }

    fn fieldName(view self, view str name) : str { gotypes.safeName(gotypes.lowerFirst(name)) }

    fn methodName(view self, view str name) : str {
        if name == "String" { return "toString"; }
        gotypes.safeName(gotypes.lowerFirst(name))
    }

    // ---- types ----

    fn typeInfoOf(view self, view str goT) : int {
        var t = goT;
        if gotypes.isPtr(t) { t = gotypes.elem(t); }
        self.p.typeInfo(gotypes.stripTypeArgs(t))
    }

    fn isStruct(view self, view str goT) : bool {
        let ti = self.p.typeInfo(gotypes.stripTypeArgs(goT));
        ti >= 0 && self.p.types[ti].kind == "struct"
    }

    fn isIface(view self, view str goT) : bool {
        let ti = self.p.typeInfo(gotypes.stripTypeArgs(goT));
        ti >= 0 && self.p.types[ti].kind == "interface" && !self.p.types[ti].isConstraint && self.p.types[ti].implementors.len() > 0
    }

    // under resolves named non-struct types to their underlying type.
    fn under(view self, view str goT) : str {
        var t = goT;
        var guard = 0;
        while guard < 10 {
            let ti = self.p.typeInfo(gotypes.stripTypeArgs(t));
            if ti < 0 || self.p.types[ti].kind != "named" { return t; }
            t = self.p.types[ti].under;
            guard += 1;
        }
        t
    }

    fn isErrorT(view self, view str t) : bool { t == "error" }

    fn isStringT(view self, view str t) : bool { gotypes.isStringName(self.under(t)) }

    fn isFloatT(view self, view str t) : bool { gotypes.isFloatName(self.under(t)) }

    fn isIntT(view self, view str t) : bool { gotypes.isIntegerName(self.under(t)) }

    fn isRuneT(view self, view str t) : bool { t == "rune" || t == "int32" || t == "untyped rune" }

    fn isNumT(view self, view str t) : bool { self.isIntT(t) || self.isFloatT(t) || self.isRuneT(t) }

    fn bt(ref self, view str goT) : str {
        let t = goT;
        if t == "" { return "int"; }
        match t {
            "int" | "int64" | "untyped int" => { return "int"; },
            "int32" => { return "i32"; },
            "int16" => { return "i16"; },
            "int8" => { return "i8"; },
            "uint" | "uint64" | "uintptr" => { return "u64"; },
            "uint32" => { return "u32"; },
            "uint16" => { return "u16"; },
            "uint8" | "byte" => { return "u8"; },
            "rune" | "untyped rune" => { return "char"; },
            "float64" | "untyped float" => { return "f64"; },
            "float32" => { return "f32"; },
            "string" | "untyped string" => { return "str"; },
            "bool" | "untyped bool" | "struct\{\}" => { return "bool"; },
            "error" => { return "str"; },
            "any" | "interface\{\}" => {
                ref self.note("interface\{\}/any values are mapped to str: review the uses");
                return "str";
            },
            "complex128" | "complex64" => {
                ref self.note("complex numbers are not supported");
                return "vec2";
            },
            "sync.WaitGroup" => {
                ref self.need("std.sync");
                return "sync.WaitGroup";
            },
            "strings.Builder" | "bytes.Buffer" => { return "StrBuf"; },
            "time.Duration" => { return "Duration"; },
            "time.Time" => {
                ref self.need("std.time");
                return "time.Instant";
            },
            _ => {},
        }
        if gotypes.isSlice(t) || gotypes.isArray(t) { return "List<{ref self.bt(gotypes.elem(t))}>"; }
        if gotypes.isMap(t) { return "Map<{ref self.bt(gotypes.mapKey(t))}, {ref self.bt(gotypes.mapVal(t))}>"; }
        if gotypes.isPtr(t) {
            let e = gotypes.elem(t);
            if e == "sync.WaitGroup" { return ref self.bt(e); }
            if self.isStruct(e) || self.typeInfoOf(e) >= 0 { return "Shared<{ref self.bt(e)}>"; }
            ref self.note("pointer to {e} is mapped to the value type");
            return ref self.bt(e);
        }
        if gotypes.isChan(t) { return "Chan<{ref self.bt(gotypes.elem(t))}>"; }
        if gotypes.isFunc(t) {
            var ps = List<str>();
            for q in gotypes.funcParams(t) {
                if q.startsWith("...") {
                    ref ps.push("List<{ref self.bt(q.sub(3, q.len()))}>");
                } else {
                    ref ps.push(ref self.bt(q));
                }
            }
            let rs = gotypes.funcResults(t);
            let r = ref self.resultType(rs);
            if r == "void" { return "fn({ps.join(", ")})"; }
            return "fn({ps.join(", ")}) : {r}";
        }
        if gotypes.isTuple(t) {
            var ps = List<str>();
            for q in gotypes.tupleParts(t) { ref ps.push(ref self.bt(q)); }
            return "({ps.join(", ")})";
        }
        for tp in self.tparams {
            if tp == t { return t; }
        }
        let args = gotypes.typeArgs(t);
        let base = gotypes.stripTypeArgs(t);
        let ti = self.p.typeInfo(base);
        if ti >= 0 {
            var name = self.typeRef(base);
            if args.len() > 0 {
                var bs = List<str>();
                for a in args { ref bs.push(ref self.bt(a)); }
                name = "{name}<{bs.join(", ")}>";
            }
            return name;
        }
        if gotypes.qualifier(t) != "" {
            ref self.note("type {t} from an outside package is kept by name");
            return gotypes.baseName(t);
        }
        t
    }

    // btStore is the type of storage that starts out as Go's zero value:
    // pointers, errors and interfaces may be nil there.
    fn btStore(ref self, view str goT) : str {
        let b = ref self.bt(goT);
        if self.nilable(goT) { return "{b}?"; }
        b
    }

    fn nilable(view self, view str goT) : bool {
        if goT == "error" { return true; }
        if gotypes.isPtr(goT) && gotypes.elem(goT) != "sync.WaitGroup" { return true; }
        if gotypes.isChan(goT) || gotypes.isFunc(goT) { return false; }
        self.isIface(goT)
    }

    fn resultType(ref self, view List<str> rs) : str {
        var vals = List<str>();
        var hasErr = false;
        for i, r in rs {
            if r == "error" && i == rs.len() - 1 {
                hasErr = true;
            } else {
                ref vals.push(ref self.bt(r));
            }
        }
        var v = "void";
        if vals.len() == 1 { v = vals[0]; }
        if vals.len() > 1 { v = "({vals.join(", ")})"; }
        if hasErr { return "{v} ! str"; }
        v
    }

    fn zero(ref self, view str goT) : str {
        let u = self.under(goT);
        if gotypes.isIntegerName(u) { return "0"; }
        if gotypes.isFloatName(u) { return "0.0"; }
        if u == "rune" || u == "int32" {
            return u == "rune" ? "char(0)" : "0";
        }
        if gotypes.isStringName(u) { return "\"\""; }
        if u == "bool" || u == "struct\{\}" { return "false"; }
        if self.nilable(goT) { return "null"; }
        if gotypes.isSlice(u) || gotypes.isArray(u) {
            if gotypes.isArray(u) {
                let n = gotypes.arrayLen(u);
                if n != "" && n != "N" {
                    ref self.use("goMake");
                    let nn = n.parseInt().isOk() ? n : self.constName(self.pkg, n);
                    return "goMake({nn}, {ref self.zero(gotypes.elem(u))})";
                }
            }
            return "{ref self.bt(goT)}()";
        }
        if gotypes.isMap(u) { return "{ref self.bt(goT)}()"; }
        if u == "sync.WaitGroup" {
            ref self.need("std.sync");
            return "sync.WaitGroup.new()";
        }
        if u == "strings.Builder" || u == "bytes.Buffer" { return "StrBuf.new()"; }
        if gotypes.isChan(u) { return "Chan<{ref self.bt(gotypes.elem(u))}>(0)"; }
        if self.isStruct(goT) { return "{ref self.bt(goT)} \{\}"; }
        if u == "time.Duration" { return "0.ms"; }
        "\{\}"
    }

    // ---- literals ----

    fn strLit(view self, view str s) : str {
        var b = StrBuf.new();
        ref b.writeByte(34);
        ref b.write(self.strBody(s));
        ref b.writeByte(34);
        b.str()
    }

    // strBody escapes text for inside a Bismuth string literal.
    fn strBody(view self, view str s) : str {
        var b = StrBuf.new();
        for i in 0..s.len() {
            let c = s.byteAt(i);
            match c {
                34 => { ref b.write("\\\""); },
                92 => { ref b.write("\\\\"); },
                123 => { ref b.write("\\\{"); },
                125 => { ref b.write("\\\}"); },
                10 => { ref b.write("\\n"); },
                13 => { ref b.write("\\r"); },
                9 => { ref b.write("\\t"); },
                0 => { ref b.write("\\0"); },
                _ => {
                    if c < 32 {
                        ref b.write("\{\"\\u\{{c:x}\}\"\}");
                    } else {
                        ref b.writeByte(c);
                    }
                },
            }
        }
        b.str()
    }

    fn charLit(view self, view str s) : str {
        match s {
            "'" => "'\\''",
            "\\" => "'\\\\'",
            "\n" => "'\\n'",
            "\t" => "'\\t'",
            "\r" => "'\\r'",
            "\0" => "'\\0'",
            _ => {
                if s.len() == 1 && s.byteAt(0) < 32 { return "char({s.byteAt(0)})"; }
                "'{s}'"
            },
        }
    }

    // ---- expression types ----

    fn identType(ref self, view str name) : str {
        let l = self.lookup(name);
        if l != null { return l.ty; }
        match name {
            "true" | "false" => { return "untyped bool"; },
            "nil" => { return "nil"; },
            "iota" => { return "untyped int"; },
            _ => {},
        }
        let ci = self.p.constIdx.get("{self.pkg}.{name}") ?? -1;
        if ci >= 0 { return ref self.constType(ci); }
        let vi = self.p.varIdx.get("{self.pkg}.{name}") ?? -1;
        if vi >= 0 { return ref self.varType(vi); }
        let fi = self.p.funcInfo("{self.pkg}.{name}");
        if fi >= 0 { return self.funcType(fi); }
        if self.p.typeInfo("{self.pkg}.{name}") >= 0 { return "type:{self.pkg}.{name}"; }
        if gotypes.isBasic(name) { return "type:{name == "byte" ? "uint8" : name}"; }
        for tp in self.tparams {
            if tp == name { return "type:{name}"; }
        }
        ""
    }

    fn constType(ref self, int ci) : str {
        let c = self.p.consts[ci];
        if c.ty != "" { return c.ty; }
        if c.value < 0 { return "untyped int"; }
        let saved = self.pkg;
        let v = ref self.ty(c.value);
        if gotypes.isUntyped(v) || v == "" { return v == "" ? "untyped int" : v; }
        v
    }

    fn varType(ref self, int vi) : str {
        let v = self.p.vars[vi];
        if v.ty != "" { return v.ty; }
        if v.value < 0 { return ""; }
        gotypes.defaultType(ref self.ty(v.value))
    }

    fn funcType(view self, int fi) : str {
        let f = self.p.funcs[fi];
        var ps = List<str>();
        for i, t in f.ptypes {
            if f.variadic && i == f.ptypes.len() - 1 {
                ref ps.push("...{gotypes.elem(t)}");
            } else {
                ref ps.push(t);
            }
        }
        gotypes.makeFunc(ps, f.rtypes)
    }

    fn fieldType(ref self, view str goT, view str name) : str {
        var t = goT;
        if gotypes.isPtr(t) { t = gotypes.elem(t); }
        let args = gotypes.typeArgs(t);
        let ti = self.p.typeInfo(gotypes.stripTypeArgs(t));
        if ti < 0 { return ""; }
        let info = self.p.types[ti];
        for f in info.fields {
            if f.name == name { return self.substTP(f.ty, info.tparams, args); }
        }
        for f in info.fields {
            if f.embedded {
                let r = ref self.fieldType(f.ty, name);
                if r != "" { return r; }
            }
        }
        ""
    }

    // substTP replaces type parameters by type arguments in a type string.
    fn substTP(view self, view str t, view List<str> tps, view List<str> args) : str {
        if tps.len() == 0 || args.len() == 0 { return t; }
        var out = t;
        for i, tp in tps {
            if i >= args.len() { break; }
            out = self.replaceWord(out, tp, args[i]);
        }
        out
    }

    fn replaceWord(view self, view str s, view str w, view str r) : str {
        var b = StrBuf.new();
        var i = 0;
        while i < s.len() {
            if i + w.len() <= s.len() && s.sub(i, i + w.len()) == w {
                let before = i == 0 || !isWordByte(s.byteAt(i - 1));
                let after = i + w.len() >= s.len() || !isWordByte(s.byteAt(i + w.len()));
                if before && after {
                    ref b.write(r);
                    i += w.len();
                    continue;
                }
            }
            ref b.writeByte(s.byteAt(i));
            i += 1;
        }
        b.str()
    }

    fn methodOf(view self, view str goT, view str name) : int {
        var t = goT;
        if gotypes.isPtr(t) { t = gotypes.elem(t); }
        model.findMethod(self.p, t, name)
    }

    // ty infers the Go type of an expression ("" when unknown).
    fn ty(ref self, int n) : str {
        if n < 0 { return ""; }
        let node = self.p.tree.nodes[n];
        match node.kind {
            goast.E_INT => "untyped int",
            goast.E_FLOAT => "untyped float",
            goast.E_IMAG => "complex128",
            goast.E_STR => "untyped string",
            goast.E_CHAR => "untyped rune",
            goast.E_IDENT => ref self.identType(node.text),
            goast.E_PAREN => ref self.ty(node.kids[0]),
            goast.E_BINARY => {
                let op = node.text;
                if op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" || op == "&&" || op == "||" { return "untyped bool"; }
                let a = ref self.ty(node.kids[0]);
                if op == "<<" || op == ">>" { return a; }
                let b = ref self.ty(node.kids[1]);
                if gotypes.isUntyped(a) && !gotypes.isUntyped(b) && b != "" { return b; }
                if gotypes.isUntyped(a) && gotypes.isUntyped(b) {
                    if a == "untyped float" || b == "untyped float" { return "untyped float"; }
                    if a == "untyped rune" || b == "untyped rune" { return "untyped rune"; }
                    if a == "untyped string" { return a; }
                }
                a
            },
            goast.E_UNARY => {
                let x = ref self.ty(node.kids[0]);
                match node.text {
                    "!" => "untyped bool",
                    "&" => "*{x}",
                    "<-" => gotypes.elem(x),
                    _ => x,
                }
            },
            goast.E_STAR => {
                let x = ref self.ty(node.kids[0]);
                if x.startsWith("type:") { return "type:*{x.sub(5, x.len())}"; }
                gotypes.elem(x)
            },
            goast.E_SEL => ref self.selType(n),
            goast.E_INDEX => {
                let x = ref self.ty(node.kids[0]);
                if x.startsWith("type:") {
                    // generic type instantiation used as a type
                    var args = List<str>();
                    var k = 1;
                    while k < node.kids.len() {
                        ref args.push(self.typeOfNode(node.kids[k]));
                        k += 1;
                    }
                    return "{x}[{args.join(", ")}]";
                }
                if gotypes.isFunc(x) { return x; }
                let u = self.under(x);
                if gotypes.isMap(u) { return gotypes.mapVal(u); }
                if gotypes.isStringName(u) { return "uint8"; }
                gotypes.elem(u)
            },
            goast.E_SLICE => {
                let x = ref self.ty(node.kids[0]);
                if x == "untyped string" { return "string"; }
                if gotypes.isArray(x) { return "[]{gotypes.elem(x)}"; }
                x
            },
            goast.E_COMPOSITE => {
                let tn = node.kids[0];
                if tn < 0 { return ""; }
                self.typeOfNode(tn)
            },
            goast.E_FUNCLIT => self.typeOfNode(node.kids[0]),
            goast.E_TYPEASSERT => self.typeOfNode(node.kids[1]),
            goast.E_CALL => ref self.callType(n),
            goast.T_NAME | goast.T_SLICE | goast.T_MAP | goast.T_ARRAY | goast.T_PTR | goast.T_CHAN | goast.T_FUNC => "type:{self.typeOfNode(n)}",
            _ => "",
        }
    }

    fn selType(ref self, int n) : str {
        let node = self.p.tree.nodes[n];
        let x = node.kids[0];
        let name = node.text;
        if self.kind(x) == goast.E_IDENT && self.lookup(self.text(x)) == null {
            let alias = self.text(x);
            let pk = self.fc.aliases.get(alias);
            if pk != null {
                if self.isLocalPkg(pk) {
                    let ci = self.p.constIdx.get("{pk}.{name}") ?? -1;
                    if ci >= 0 { return ref self.constType(ci); }
                    let vi = self.p.varIdx.get("{pk}.{name}") ?? -1;
                    if vi >= 0 { return ref self.varType(vi); }
                    let fi = self.p.funcInfo("{pk}.{name}");
                    if fi >= 0 { return self.funcType(fi); }
                    if self.p.typeInfo("{pk}.{name}") >= 0 { return "type:{pk}.{name}"; }
                    return "";
                }
                return stdMemberType(pk, name);
            }
        }
        let xt = ref self.ty(x);
        if xt.startsWith("type:") {
            // method expression T.Method
            return "";
        }
        let ft = ref self.fieldType(xt, name);
        if ft != "" { return ft; }
        let mi = self.methodOf(xt, name);
        if mi >= 0 {
            let f = self.p.funcs[mi];
            let args = gotypes.typeArgs(gotypes.isPtr(xt) ? gotypes.elem(xt) : xt);
            let ti = self.typeInfoOf(xt);
            let tps = ti >= 0 ? self.p.types[ti].tparams : List<str>();
            var ps = List<str>();
            for t in f.ptypes { ref ps.push(self.substTP(t, tps, args)); }
            var rs = List<str>();
            for t in f.rtypes { ref rs.push(self.substTP(t, tps, args)); }
            return gotypes.makeFunc(ps, rs);
        }
        // interface methods
        let ti = self.typeInfoOf(xt);
        if ti >= 0 && self.p.types[ti].kind == "interface" {
            var names = List<str>();
            var sigs = List<str>();
            model.methodSet(self.p, ti, ref names, ref sigs);
            for i, m in names {
                if m == name { return sigs[i]; }
            }
        }
        stdMethodType(self.under(xt), name)
    }

    fn callType(ref self, int n) : str {
        let node = self.p.tree.nodes[n];
        let fnode = node.kids[0];
        let fk = self.kind(fnode);
        if fk == goast.E_IDENT && self.lookup(self.text(fnode)) == null {
            let name = self.text(fnode);
            match name {
                "len" | "cap" | "copy" => { return "int"; },
                "append" => { return node.kids.len() > 1 ? gotypes.defaultType(ref self.ty(node.kids[1])) : ""; },
                "make" => { return self.typeOfNode(node.kids[1]); },
                "new" => { return "*{self.typeOfNode(node.kids[1])}"; },
                "string" => { return "string"; },
                "min" | "max" => { return node.kids.len() > 1 ? ref self.ty(node.kids[1]) : ""; },
                "recover" => { return "error"; },
                "complex" => { return "complex128"; },
                "real" | "imag" => { return "float64"; },
                _ => {},
            }
        }
        let ft = ref self.ty(fnode);
        if ft.startsWith("type:") { return ft.sub(5, ft.len()); }
        if gotypes.isFunc(ft) {
            var rs = gotypes.funcResults(ft);
            // generic functions: substitute type parameters from arguments
            let fi = ref self.calleeIndex(fnode);
            if fi >= 0 && self.p.funcs[fi].tparams.len() > 0 {
                let f = self.p.funcs[fi];
                var binds = Map<str, str>();
                for i, pt in f.ptypes {
                    if i + 1 < node.kids.len() {
                        let at = gotypes.defaultType(ref self.ty(node.kids[i + 1]));
                        self.bindTP(pt, at, f.tparams, ref binds);
                    }
                }
                var rs2 = List<str>();
                for r in rs {
                    var rr = r;
                    for tp in f.tparams {
                        let b = binds.get(tp);
                        if b != null { rr = self.replaceWord(rr, tp, b); }
                    }
                    ref rs2.push(rr);
                }
                rs = rs2;
            }
            return gotypes.makeTuple(rs);
        }
        ""
    }

    fn bindTP(view self, view str pt, view str at, view List<str> tps, ref Map<str, str> binds) {
        for tp in tps {
            if pt == tp && at != "" {
                ref binds.set(tp, at);
                return;
            }
        }
        if gotypes.isSlice(pt) && gotypes.isSlice(at) { self.bindTP(gotypes.elem(pt), gotypes.elem(at), tps, ref binds); }
        if gotypes.isMap(pt) && gotypes.isMap(at) {
            self.bindTP(gotypes.mapKey(pt), gotypes.mapKey(at), tps, ref binds);
            self.bindTP(gotypes.mapVal(pt), gotypes.mapVal(at), tps, ref binds);
        }
    }

    // calleeIndex finds the model function a call target names, or -1.
    fn calleeIndex(ref self, int fnode) : int {
        let k = self.kind(fnode);
        if k == goast.E_IDENT && self.lookup(self.text(fnode)) == null { return self.p.funcInfo("{self.pkg}.{self.text(fnode)}"); }
        if k == goast.E_INDEX { return ref self.calleeIndex(self.kid(fnode, 0)); }
        if k == goast.E_SEL {
            let x = self.kid(fnode, 0);
            if self.kind(x) == goast.E_IDENT && self.lookup(self.text(x)) == null {
                let pk = self.fc.aliases.get(self.text(x));
                if pk != null { return self.p.funcInfo("{pk}.{self.text(fnode)}"); }
            }
            let xt = ref self.ty(x);
            return self.methodOf(xt, self.text(fnode));
        }
        -1
    }

    // ---- nullability ----

    fn exprNullable(ref self, int n) : bool {
        let k = self.kind(n);
        if k == goast.E_IDENT {
            let name = self.text(n);
            if name == "nil" { return true; }
            let l = self.lookup(name);
            if l != null { return l.nullable && !self.isNarrowed(name); }
            let vi = self.p.varIdx.get("{self.pkg}.{name}") ?? -1;
            if vi >= 0 { return self.p.vars[vi].kind == "global" && self.nilable(ref self.varType(vi)); }
            return false;
        }
        if k == goast.E_PAREN { return ref self.exprNullable(self.kid(n, 0)); }
        if k == goast.E_SEL {
            let t = ref self.ty(n);
            if ref self.selIsField(n) { return self.nilable(t); }
            return false;
        }
        if k == goast.E_CALL {
            if ref self.errOnlyCall(n) { return true; }
            let fi = ref self.calleeIndex(self.kid(n, 0));
            if fi >= 0 { return self.p.funcs[fi].returnsNil; }
            return false;
        }
        if k == goast.E_INDEX {
            let xt = self.under(ref self.ty(self.kid(n, 0)));
            if gotypes.isMap(xt) { return false; }
            return self.nilable(ref self.ty(n)) && false;
        }
        false
    }

    fn selIsField(ref self, int n) : bool {
        let x = self.kid(n, 0);
        if self.kind(x) == goast.E_IDENT && self.lookup(self.text(x)) == null && self.fc.aliases.has(self.text(x)) { return false; }
        ref self.fieldType(ref self.ty(x), self.text(n)) != ""
    }

    // ---- expressions ----

    fn exList(ref self, view List<int> ns, view str want) : List<str> {
        var out = List<str>();
        for n in ns { ref out.push(ref self.ex(n, want)); }
        out
    }

    // ex emits an expression; want is the Go type the context expects.
    fn ex(ref self, int n, view str want) : str {
        if n < 0 { return ""; }
        let node = self.p.tree.nodes[n];
        let keep = self.keepResult;
        self.keepResult = false;
        var raw = ref self.exRaw(n, want);
        // a call to a function that only returns an error, used as a value
        if node.kind == goast.E_CALL && !keep && ref self.errOnlyCall(n) { raw = raw.startsWith("ref ") ? "({raw}).err()" : "{raw}.err()"; }
        // interface and error conversions
        if want != "" && self.isIface(want) {
            let from = ref self.ty(n);
            if from != want && from != "" && from != "nil" && !self.isIface(from) { return ref self.wrapIface(raw, from, want, n); }
        }
        if want == "error" {
            let from = ref self.ty(n);
            let ti = self.typeInfoOf(from);
            if from != "error" && from != "nil" && ti >= 0 && self.p.types[ti].hasError {
                return "{raw}.error()";
            }
        }
        raw
    }

    fn wrapIface(ref self, view str code, view str from, view str iface, int n) : str {
        let ii = self.p.typeInfo(gotypes.stripTypeArgs(iface));
        let info = self.p.types[ii];
        var concrete = from;
        var isPtr = false;
        if gotypes.isPtr(concrete) {
            concrete = gotypes.elem(concrete);
            isPtr = true;
        }
        let variant = gotypes.upperFirst(gotypes.baseName(concrete));
        let en = ref self.bt(iface);
        if info.payloadShared && !isPtr {
            if self.kind(n) == goast.E_COMPOSITE { return "{en}.{variant}(new {code})"; }
            ref self.note("a {variant} value is put in interface {info.name} whose methods need a pointer: it is shared, not copied");
        }
        if !info.payloadShared && isPtr {
            ref self.note("a *{variant} is put in interface {info.name}: the value is copied");
        }
        "{en}.{variant}({code})"
    }

    // errOnlyCall: a call to user code whose only result is an error (a
    // `void ! str` in Bismuth).
    // exKeep emits a call keeping its Bismuth result (`T ! str`) whole.
    fn exKeep(ref self, int n) : str {
        self.keepResult = true;
        ref self.ex(n, "")
    }

    fn errOnlyCall(ref self, int n) : bool {
        let fi = ref self.calleeIndex(self.kid(n, 0));
        if fi >= 0 { return self.p.funcs[fi].rtypes.len() == 1 && self.p.funcs[fi].rtypes[0] == "error"; }
        let f = self.kid(n, 0);
        if self.kind(f) == goast.E_IDENT && self.lookup(self.text(f)) != null {
            let ft = ref self.ty(f);
            let rs = gotypes.funcResults(ft);
            return rs.len() == 1 && rs[0] == "error";
        }
        false
    }

    fn exRaw(ref self, int n, view str want) : str {
        let node = self.p.tree.nodes[n];
        match node.kind {
            goast.E_INT => {
                let u = self.under(want);
                if gotypes.isFloatName(u) {
                    if node.text.startsWith("0x") || node.text.startsWith("0b") || node.text.startsWith("0o") { return "f64({node.text})"; }
                    return "{node.text}.0";
                }
                if u == "rune" { return "char({node.text})"; }
                node.text
            },
            goast.E_FLOAT => {
                let u = self.under(want);
                if gotypes.isIntegerName(u) {
                    let v = node.text.parseFloat().or(0.0);
                    return "{int(v)}";
                }
                node.text
            },
            goast.E_IMAG => {
                ref self.note("imaginary literal {node.text} is not supported");
                "0.0"
            },
            goast.E_STR => self.strLit(node.text),
            goast.E_CHAR => {
                let u = self.under(want);
                let lit = self.charLit(node.text);
                if u == "uint8" || u == "byte" { return "u8({lit})"; }
                if u == "int" || u == "int64" { return "int({lit})"; }
                if u == "int32" { return "i32({lit})"; }
                if u == "uint32" { return "u32({lit})"; }
                lit
            },
            goast.E_IDENT => ref self.exIdent(n, want),
            goast.E_PAREN => "({ref self.ex(node.kids[0], want)})",
            goast.E_BINARY => ref self.exBinary(n, want),
            goast.E_UNARY => ref self.exUnary(n, want),
            goast.E_STAR => {
                ref self.note("pointer dereference *x is mapped to the shared value itself");
                ref self.ex(node.kids[0], "")
            },
            goast.E_SEL => ref self.exSel(n),
            goast.E_INDEX => ref self.exIndex(n),
            goast.E_SLICE => ref self.exSlice(n),
            goast.E_COMPOSITE => ref self.exComposite(n, want),
            goast.E_FUNCLIT => ref self.exFuncLit(n),
            goast.E_TYPEASSERT => ref self.exTypeAssert(n),
            goast.E_CALL => ref self.exCall(n, want),
            goast.E_KV => ref self.ex(node.kids[1], want),
            _ => {
                if node.kind >= goast.T_NAME && node.kind <= goast.T_UNION { return ref self.bt(self.typeOfNode(n)); }
                "todo()"
            },
        }
    }

    fn exIdent(ref self, int n, view str want) : str {
        let name = self.text(n);
        match name {
            "nil" => { return "null"; },
            "true" | "false" => { return name; },
            "iota" => { return "{self.iota}"; },
            _ => {},
        }
        let l = self.lookup(name);
        if l != null {
            if name == self.recvName && self.recvName != "" { return "self"; }
            return l.bi;
        }
        let ci = self.p.constIdx.get("{self.pkg}.{name}") ?? -1;
        if ci >= 0 { return ref self.constRef(ci, want); }
        let vi = self.p.varIdx.get("{self.pkg}.{name}") ?? -1;
        if vi >= 0 { return ref self.varRef(vi); }
        let fi = self.p.funcInfo("{self.pkg}.{name}");
        if fi >= 0 { return self.funcName(self.pkg, name); }
        if self.p.typeInfo("{self.pkg}.{name}") >= 0 { return gotypes.upperFirst(name); }
        if gotypes.isBasic(name) { return ref self.bt(name); }
        gotypes.safeName(name)
    }

    fn constRef(ref self, int ci, view str want) : str {
        let c = self.p.consts[ci];
        let nm = self.constName(c.pkg, c.name);
        let ct = ref self.constType(ci);
        if gotypes.isUntyped(ct) {
            let u = self.under(want);
            if ct == "untyped int" && gotypes.isFloatName(u) { return "f64({nm})"; }
            if ct == "untyped int" && gotypes.isIntegerName(u) && u != "int" && u != "int64" && u != "untyped int" { return "{ref self.bt(want)}({nm})"; }
        }
        nm
    }

    fn varRef(ref self, int vi) : str {
        let v = self.p.vars[vi];
        if v.kind == "const" { return self.constName(v.pkg, v.name); }
        if v.kind == "fn" {
            let nm = self.funcName(v.pkg, v.name);
            return "{nm}()";
        }
        self.usesGlobals = true;
        self.fnUsesGlobals = true;
        let acc = v.pkg == self.pkg ? "globals()" : "{self.modName(v.pkg)}.globals()";
        "{acc}[0].{self.fieldName(v.name)}"
    }

    fn precOf(view self, view str op) : int {
        match op {
            "||" => 1,
            "&&" => 2,
            "==" | "!=" | "<" | "<=" | ">" | ">=" => 3,
            "+" | "-" | "|" | "^" => 4,
            _ => 5,
        }
    }

    fn needParens(view self, int child, view str parentOp, bool left) : bool {
        if self.kind(child) != goast.E_BINARY { return false; }
        let cop = self.text(child);
        let cp = self.precOf(cop);
        let pp = self.precOf(parentOp);
        let plainC = cop == "+" || cop == "-" || cop == "*" || cop == "/" || cop == "%" || cp <= 3;
        let plainP = parentOp == "+" || parentOp == "-" || parentOp == "*" || parentOp == "/" || parentOp == "%" || pp <= 3;
        if plainC && plainP && cp > pp { return false; }
        if plainC && plainP && cp == pp && left && cp > 3 { return false; }
        if cp == pp && cop == parentOp && (cop == "+" || cop == "*" || cop == "&&" || cop == "||") { return false; }
        true
    }

    fn exBinary(ref self, int n, view str want) : str {
        let node = self.p.tree.nodes[n];
        let op = node.text;
        let a = node.kids[0];
        let b = node.kids[1];
        let at = ref self.ty(a);
        let bt0 = ref self.ty(b);
        // string concatenation -> interpolation
        if op == "+" && (self.isStringT(at) || self.isStringT(bt0)) {
            var parts = List<int>();
            ref self.flattenConcat(n, ref parts);
            var sb = StrBuf.new();
            ref sb.writeByte(34);
            for p in parts {
                if self.kind(p) == goast.E_STR {
                    ref sb.write(self.strBody(self.text(p)));
                } else {
                    ref sb.write("\{{ref self.ex(p, "string")}\}");
                }
            }
            ref sb.writeByte(34);
            return sb.str();
        }
        // comparisons against nil
        if (op == "==" || op == "!=") && (self.text(b) == "nil" && self.kind(b) == goast.E_IDENT) {
            return "{ref self.ex(a, "")} {op} null";
        }
        var wa = at;
        var wb = bt0;
        if gotypes.isUntyped(at) && !gotypes.isUntyped(bt0) && bt0 != "" { wa = bt0; }
        if gotypes.isUntyped(bt0) && !gotypes.isUntyped(at) && at != "" { wb = at; }
        if gotypes.isUntyped(at) && gotypes.isUntyped(bt0) && want != "" && !(op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=") {
            wa = want;
            wb = want;
        }
        if op == "<<" || op == ">>" { wb = ""; }
        var sa = ref self.ex(a, wa);
        var sb = ref self.ex(b, wb);
        // rune arithmetic happens on i32
        let arith = op == "+" || op == "-" || op == "*" || op == "/" || op == "%";
        if arith && (self.isRuneT(at) || self.isRuneT(bt0)) && (at == "rune" || bt0 == "rune" || at == "untyped rune" || bt0 == "untyped rune") {
            let ra = (at == "rune" || at == "untyped rune") ? "i32({sa})" : sa;
            let rb = (bt0 == "rune" || bt0 == "untyped rune") ? "i32({sb})" : sb;
            return "{ra} {op} {rb}";
        }
        if self.needParens(a, op, true) { sa = "({sa})"; }
        if self.needParens(b, op, false) { sb = "({sb})"; }
        if op == "&^" { return "{sa} & ~{sb}"; }
        "{sa} {op} {sb}"
    }

    fn flattenConcat(ref self, int n, ref List<int> out) {
        let k = self.kind(n);
        if k == goast.E_BINARY && self.text(n) == "+" {
            let at = ref self.ty(self.kid(n, 0));
            let bt0 = ref self.ty(self.kid(n, 1));
            if self.isStringT(at) || self.isStringT(bt0) {
                ref self.flattenConcat(self.kid(n, 0), ref out);
                ref self.flattenConcat(self.kid(n, 1), ref out);
                return;
            }
        }
        if k == goast.E_PAREN {
            ref self.flattenConcat(self.kid(n, 0), ref out);
            return;
        }
        ref out.push(n);
    }

    fn exUnary(ref self, int n, view str want) : str {
        let node = self.p.tree.nodes[n];
        let x = node.kids[0];
        match node.text {
            "&" => {
                if self.kind(x) == goast.E_COMPOSITE { return "new {ref self.exComposite(x, "")}"; }
                if self.kind(x) == goast.E_IDENT { return ref self.ex(x, ""); }
                ref self.note("address-of a non-variable (&x.f, &xs[i]) is mapped to the value");
                ref self.ex(x, "")
            },
            "^" => "~{ref self.ex(x, want)}",
            "<-" => {
                let t = ref self.ty(n);
                "({ref self.ex(x, "")}.recv() ?? {ref self.zero(t)})"
            },
            "-" => {
                let inner = ref self.ex(x, want);
                if self.kind(x) == goast.E_BINARY { return "-({inner})"; }
                "-{inner}"
            },
            "!" => {
                let inner = ref self.ex(x, want);
                if self.kind(x) == goast.E_BINARY { return "!({inner})"; }
                "!{inner}"
            },
            _ => "{node.text}{ref self.ex(x, want)}",
        }
    }

    // deref emits x for a member access, unwrapping a nullable pointer.
    fn recvExpr(ref self, int x) : str {
        var s = ref self.ex(x, "");
        if s.startsWith("ref ") { s = "({s})"; }
        let t = ref self.ty(x);
        if (gotypes.isPtr(t) || self.isIface(t)) && t != "error" && ref self.exprNullable(x) {
            if self.kind(x) == goast.E_BINARY || self.kind(x) == goast.E_UNARY { return "({s})!"; }
            return "{s}!";
        }
        s
    }

    fn exSel(ref self, int n) : str {
        let node = self.p.tree.nodes[n];
        let x = node.kids[0];
        let name = node.text;
        if self.kind(x) == goast.E_IDENT && self.lookup(self.text(x)) == null {
            let alias = self.text(x);
            let pk = self.fc.aliases.get(alias);
            if pk != null {
                if self.isLocalPkg(pk) {
                    let ci = self.p.constIdx.get("{pk}.{name}") ?? -1;
                    if ci >= 0 { return ref self.constRef(ci, ""); }
                    let vi = self.p.varIdx.get("{pk}.{name}") ?? -1;
                    if vi >= 0 { return ref self.varRef(vi); }
                    let fi = self.p.funcInfo("{pk}.{name}");
                    if fi >= 0 { return self.funcName(pk, name); }
                    return "{self.modName(pk)}.{name}";
                }
                return ref self.stdMember(pk, name);
            }
        }
        let xt = ref self.ty(x);
        // embedded struct used as a field: b.Base.f -> b.f
        let ti = self.typeInfoOf(xt);
        if ti >= 0 {
            for f in self.p.types[ti].fields {
                if f.embedded && f.name == name && self.isBaseEmbed(ti, f.name) { return ref self.recvExpr(x); }
            }
        }
        let base = ref self.recvExpr(x);
        if ref self.fieldType(xt, name) != "" { return "{base}.{self.fieldName(name)}"; }
        let mi = self.methodOf(xt, name);
        if mi >= 0 && n != self.calleeNode {
            // a method value: a lambda that calls the method
            let mf = self.p.funcs[mi];
            var ps = List<str>();
            var as = List<str>();
            for j, pn in mf.pnames {
                let an = pn == "" || pn == "_" ? "a{j}" : gotypes.safeName(pn);
                ref ps.push("{ref self.bt(mf.ptypes[j])} {an}");
                ref as.push(an);
            }
            return "({ps.join(", ")}) => {base}.{self.methodName(name)}({as.join(", ")})";
        }
        if mi >= 0 { return "{base}.{self.methodName(name)}"; }
        "{base}.{self.methodName(name)}"
    }

    // isBaseEmbed: the embedded field that became the struct's base.
    fn isBaseEmbed(view self, int ti, view str fname) : bool {
        for f in self.p.types[ti].fields {
            if f.embedded && !gotypes.isPtr(f.ty) && self.isStruct(f.ty) { return f.name == fname; }
        }
        false
    }

    fn intIndex(ref self, int i) : str {
        let it = ref self.ty(i);
        let s = ref self.ex(i, "int");
        let u = self.under(it);
        if (u == "" || u == "int" || u == "untyped int" || u == "int64") && (it == u || self.typeInfoOf(it) < 0) { return s; }
        "int({s})"
    }

    fn exIndex(ref self, int n) : str {
        let node = self.p.tree.nodes[n];
        let x = node.kids[0];
        let xt = ref self.ty(x);
        if xt.startsWith("type:") || gotypes.isFunc(xt) {
            // generic instantiation
            var args = List<str>();
            var k = 1;
            while k < node.kids.len() {
                ref args.push(ref self.bt(self.typeOfNode(node.kids[k])));
                k += 1;
            }
            return "{ref self.ex(x, "")}<{args.join(", ")}>";
        }
        let u = self.under(xt);
        if gotypes.isMap(u) {
            let kt = gotypes.mapKey(u);
            let vt = gotypes.mapVal(u);
            return "({ref self.ex(x, "")}.get({ref self.ex(node.kids[1], kt)}) ?? {ref self.zero(vt)})";
        }
        if gotypes.isStringName(u) { return "{ref self.ex(x, "")}.byteAt({ref self.intIndex(node.kids[1])})"; }
        "{ref self.recvExpr(x)}[{ref self.intIndex(node.kids[1])}]"
    }

    fn exSlice(ref self, int n) : str {
        let node = self.p.tree.nodes[n];
        let x = node.kids[0];
        let lo = node.kids[1];
        let hi = node.kids[2];
        let xs = ref self.ex(x, "");
        let xt = self.under(ref self.ty(x));
        let los = lo >= 0 ? ref self.intIndex(lo) : "0";
        let his = hi >= 0 ? ref self.intIndex(hi) : "{xs}.len()";
        if gotypes.isStringName(xt) {
            if lo < 0 && hi < 0 { return xs; }
            return "{xs}.sub({los}, {his})";
        }
        if lo < 0 && hi < 0 { return xs; }
        "{xs}.sub({los}, {his}).toList()"
    }

    fn structFields(view self, view str goT) : List<model.Field> {
        let ti = self.typeInfoOf(goT);
        if ti < 0 { return List<model.Field>(); }
        self.p.types[ti].fields
    }

    fn exComposite(ref self, int n, view str want) : str {
        let node = self.p.tree.nodes[n];
        var t = node.kids[0] >= 0 ? self.typeOfNode(node.kids[0]) : want;
        if gotypes.isPtr(t) && node.kids[0] < 0 {
            // elided &T{} inside []*T{...}
            return "new {ref self.compositeOf(n, gotypes.elem(t))}";
        }
        ref self.compositeOf(n, t)
    }

    fn compositeOf(ref self, int n, view str t) : str {
        if self.under(t) == "struct\{\}" { return "true"; }
        let node = self.p.tree.nodes[n];
        var elems = List<int>();
        var k = 1;
        while k < node.kids.len() {
            ref elems.push(node.kids[k]);
            k += 1;
        }
        let u = self.under(t);
        if gotypes.isSlice(u) || gotypes.isArray(u) {
            let et = gotypes.elem(u);
            if elems.len() == 0 {
                if gotypes.isArray(u) { return ref self.zero(t); }
                return "{ref self.bt(t)}()";
            }
            var parts = List<str>();
            var keyed = false;
            for e in elems {
                if self.kind(e) == goast.E_KV { keyed = true; }
            }
            if keyed {
                ref self.note("keyed slice/array literal: indexes are ignored");
            }
            for e in elems {
                let v = self.kind(e) == goast.E_KV ? self.kid(e, 1) : e;
                ref parts.push(ref self.elemExpr(v, et));
            }
            return "[{parts.join(", ")}]";
        }
        if gotypes.isMap(u) {
            let kt = gotypes.mapKey(u);
            let vt = gotypes.mapVal(u);
            if elems.len() == 0 { return "{ref self.bt(t)}()"; }
            ref self.use("goMap");
            var parts = List<str>();
            for e in elems {
                ref parts.push("({ref self.elemExpr(self.kid(e, 0), kt)}, {ref self.elemExpr(self.kid(e, 1), vt)})");
            }
            return "goMap<{ref self.bt(kt)}, {ref self.bt(vt)}>([{parts.join(", ")}])";
        }
        // struct literal
        let ti = self.typeInfoOf(t);
        let name = ref self.bt(t);
        if ti < 0 {
            if elems.len() == 0 { return "{name} \{\}"; }
            ref self.note("composite literal of unknown type {t}");
            return "{name} \{ /* {elems.len()} values */ \}";
        }
        let info = self.p.types[ti];
        let args = gotypes.typeArgs(t);
        var fields = List<str>();
        var positional = true;
        for e in elems {
            if self.kind(e) == goast.E_KV { positional = false; }
        }
        for i, e in elems {
            var fname = "";
            var vnode = e;
            if positional {
                if i < info.fields.len() { fname = info.fields[i].name; }
            } else {
                fname = self.text(self.kid(e, 0));
                vnode = self.kid(e, 1);
            }
            var ftype = "";
            var embedded = false;
            for f in info.fields {
                if f.name == fname {
                    ftype = self.substTP(f.ty, info.tparams, args);
                    embedded = f.embedded;
                }
            }
            if embedded && self.isBaseEmbed(ti, fname) && self.kind(vnode) == goast.E_COMPOSITE {
                // flatten the base struct's fields into this literal
                let inner = ref self.compositeOf(vnode, ftype);
                let lb = inner.find("\{");
                if lb != null {
                    let body = inner.sub(lb + 1, inner.len() - 1).trim();
                    if body != "" { ref fields.push(body); }
                }
                continue;
            }
            ref fields.push("{self.fieldName(fname)}: {ref self.elemExpr(vnode, ftype)}");
        }
        if fields.len() == 0 { return "{name} \{\}"; }
        "{name} \{ {fields.join(", ")} \}"
    }

    // elemExpr emits a value going into storage of Go type t (elided
    // composite types filled in).
    fn elemExpr(ref self, int v, view str t) : str {
        if self.kind(v) == goast.E_COMPOSITE && self.kid(v, 0) < 0 {
            if gotypes.isPtr(t) { return "new {ref self.compositeOf(v, gotypes.elem(t))}"; }
            return ref self.compositeOf(v, t);
        }
        if gotypes.isPtr(t) && self.kind(v) == goast.E_UNARY && self.text(v) == "&" {
            return ref self.ex(v, t);
        }
        ref self.ex(v, t)
    }

    fn lambdaParams(ref self, int sig) : str {
        let params = self.kid(sig, 0);
        var ps = List<str>();
        for q in self.kids(params) {
            let qt = self.typeOfNode(self.kid(q, 0));
            let nm = ref self.declare(self.text(q), qt, false);
            ref ps.push("{ref self.bt(qt)} {nm}");
        }
        ps.join(", ")
    }

    fn exFuncLit(ref self, int n) : str {
        let node = self.p.tree.nodes[n];
        let sig = node.kids[0];
        let body = node.kids[1];
        ref self.push();
        let ps = ref self.lambdaParams(sig);
        // a lambda body is emitted into its own buffer
        let saved = self.out;
        let savedInd = self.ind;
        let savedRes = self.resKind;
        let savedResults = self.results;
        let savedNames = self.resNames;
        self.out = StrBuf.new();
        self.ind = 1;
        var rs = List<str>();
        for q in self.kids(self.kid(sig, 1)) { ref rs.push(self.typeOfNode(self.kid(q, 0))); }
        ref self.setResults(rs, List<str>());
        ref self.stmts(self.kids(body));
        let text = self.out.str();
        self.out = saved;
        self.ind = savedInd;
        self.resKind = savedRes;
        self.results = savedResults;
        self.resNames = savedNames;
        ref self.pop();
        let one = text.trim();
        if !one.contains("\n") {
            if one.startsWith("return ") && one.endsWith(";") { return "({ps}) => {one.sub(7, one.len() - 1)}"; }
            if one == "" { return "({ps}) => \{\}"; }
            if !one.startsWith("return") && !one.startsWith("let ") && !one.startsWith("var ") { return "({ps}) => \{ {one} \}"; }
        }
        // indent the body to the current level
        var b = StrBuf.new();
        for l in tailExpr(text).lines() {
            if l.trim() == "" { continue; }
            ref b.write("\n");
            for i in 0..self.ind { ref b.write("    "); }
            ref b.write(l);
        }
        ref b.write("\n");
        for i in 0..self.ind { ref b.write("    "); }
        "({ps}) => \{{b.str()}\}"
    }

    fn exTypeAssert(ref self, int n) : str {
        let node = self.p.tree.nodes[n];
        let x = node.kids[0];
        let t = self.typeOfNode(node.kids[1]);
        let xt = ref self.ty(x);
        if self.isIface(xt) {
            let v = gotypes.upperFirst(gotypes.baseName(gotypes.isPtr(t) ? gotypes.elem(t) : t));
            return "match {ref self.ex(x, "")} \{ {v}(v) => v, _ => panic(\"interface conversion: not {v}\") \}";
        }
        ref self.note("type assertion x.({t}) on a non-interface value is dropped");
        ref self.ex(x, "")
    }

    // ---- calls ----

    fn exCall(ref self, int n, view str want) : str {
        let node = self.p.tree.nodes[n];
        let fnode = node.kids[0];
        var args = List<int>();
        var k = 1;
        while k < node.kids.len() {
            ref args.push(node.kids[k]);
            k += 1;
        }
        let spread = node.text == "...";
        let fk = self.kind(fnode);
        if fk == goast.E_IDENT && self.lookup(self.text(fnode)) == null {
            let name = self.text(fnode);
            let b = ref self.builtinCall(name, args, spread, n);
            if b != "" { return b; }
        }
        let ft = ref self.ty(fnode);
        if ft.startsWith("type:") { return ref self.conversion(ft.sub(5, ft.len()), args); }
        if fk == goast.E_PAREN || fk == goast.T_SLICE || fk == goast.T_MAP || fk == goast.T_ARRAY || fk == goast.T_NAME || fk == goast.T_PTR || fk == goast.T_FUNC || fk == goast.T_CHAN {
            if ft.startsWith("type:") || fk != goast.E_PAREN { return ref self.conversion(self.typeOfNode(fk == goast.E_PAREN ? self.kid(fnode, 0) : fnode), args); }
        }
        if fk == goast.E_SEL {
            let x = self.kid(fnode, 0);
            let mname = self.text(fnode);
            if self.kind(x) == goast.E_IDENT && self.lookup(self.text(x)) == null {
                let pk = self.fc.aliases.get(self.text(x));
                if pk != null && !self.isLocalPkg(pk) {
                    let s = ref self.stdCall(pk, mname, args, spread, n);
                    return s;
                }
            }
            let xt = ref self.ty(x);
            if !(self.kind(x) == goast.E_IDENT && self.lookup(self.text(x)) == null && self.fc.aliases.has(self.text(x))) {
                let mi = self.methodOf(xt, mname);
                if mi < 0 && ref self.fieldType(xt, mname) == "" {
                    let ti = self.typeInfoOf(xt);
                    let isIfaceT = ti >= 0 && self.p.types[ti].kind == "interface";
                    if !isIfaceT {
                        let s = ref self.stdMethodCall(x, xt, mname, args, n);
                        if s != "" { return s; }
                    }
                }
            }
        }
        // user function / method / function value
        let fi = ref self.calleeIndex(fnode);
        self.calleeNode = fnode;
        var callee = ref self.ex(fnode, "");
        var ptypes = List<str>();
        var variadic = false;
        var mutates = false;
        if fi >= 0 {
            let f = self.p.funcs[fi];
            ptypes = f.ptypes;
            variadic = f.variadic;
            mutates = f.mutates && f.recv != "";
            if f.recv != "" {
                // generic receiver substitution
                let xt = ref self.ty(self.kid(fnode, 0));
                let targs = gotypes.typeArgs(gotypes.isPtr(xt) ? gotypes.elem(xt) : xt);
                let ti = self.typeInfoOf(xt);
                if ti >= 0 && targs.len() > 0 {
                    var ps2 = List<str>();
                    for t in ptypes { ref ps2.push(self.substTP(t, self.p.types[ti].tparams, targs)); }
                    ptypes = ps2;
                }
            }
        } else if gotypes.isFunc(ft) {
            for q in gotypes.funcParams(ft) {
                if q.startsWith("...") {
                    variadic = true;
                    ref ptypes.push("[]{q.sub(3, q.len())}");
                } else {
                    ref ptypes.push(q);
                }
            }
        }
        var parts = List<str>();
        for i, a in args {
            var pt = "";
            if i < ptypes.len() { pt = ptypes[i]; }
            if variadic && i >= ptypes.len() - 1 {
                pt = ptypes.len() > 0 ? ptypes[ptypes.len() - 1] : "";
                if !spread { pt = gotypes.elem(pt); }
            }
            if self.isWaitGroupPtr(pt) && false { continue; }
            var s = ref self.ex(a, pt);
            if fi >= 0 && i < self.p.funcs[fi].pnames.len() {
                let key = "{fi}:{i}";
                if self.facts.refParams.has(key) { s = "ref {s}"; }
            }
            ref parts.push(s);
        }
        if variadic && !spread {
            let fixed = ptypes.len() - 1;
            var head = List<str>();
            var tail = List<str>();
            for i, s in parts {
                if i < fixed { ref head.push(s); } else { ref tail.push(s); }
            }
            if tail.len() == 0 {
                ref head.push("{ref self.bt(ptypes[ptypes.len() - 1])}()");
            } else {
                ref head.push("[{tail.join(", ")}]");
            }
            parts = head;
        }
        let call = "{callee}({parts.join(", ")})";
        if mutates { return "ref {call}"; }
        call
    }

    fn isWaitGroupPtr(view self, view str t) : bool { t == "*sync.WaitGroup" }

    fn conversion(ref self, view str t, view List<int> args) : str {
        if args.len() == 0 { return ref self.zero(t); }
        let a = args[0];
        let at = ref self.ty(a);
        let u = self.under(t);
        let au = self.under(at);
        let s = ref self.ex(a, t);
        if gotypes.isStringName(u) {
            if gotypes.isSlice(au) && (gotypes.elem(au) == "uint8" || gotypes.elem(au) == "byte") {
                ref self.use("goBytesStr");
                return "goBytesStr({s})";
            }
            if gotypes.isSlice(au) && gotypes.elem(au) == "rune" {
                ref self.use("goRunesStr");
                return "goRunesStr({s})";
            }
            if au == "rune" || au == "untyped rune" { return "\"\{{s}\}\""; }
            if gotypes.isIntegerName(au) { return "\"\{char(i32({s}))\}\""; }
            return s;
        }
        if gotypes.isSlice(u) && gotypes.isStringName(au) {
            let e = gotypes.elem(u);
            if e == "uint8" || e == "byte" { return "{s}.bytes()"; }
            if e == "rune" {
                ref self.use("goRunes");
                return "goRunes({s})";
            }
        }
        if gotypes.isUntyped(at) {
            // constant conversion: the context type is enough
            if self.kind(a) == goast.E_INT || self.kind(a) == goast.E_FLOAT || self.kind(a) == goast.E_CHAR {
                let ti = self.typeInfoOf(t);
                if ti < 0 { return s; }
            }
        }
        if at == t { return s; }
        if u == "rune" { return "char({ref self.ex(a, "")})"; }
        if gotypes.isIntegerName(u) || gotypes.isFloatName(u) || u == "int32" {
            let ti = self.typeInfoOf(t);
            if ti >= 0 {
                // conversion to a named numeric type (a distinct type)
                return "{ref self.bt(t)}({ref self.ex(a, "")})";
            }
            if self.isRuneT(au) && au != "int32" { return "{ref self.bt(t)}({ref self.ex(a, "")})"; }
            return "{ref self.bt(t)}({ref self.ex(a, "")})";
        }
        let ti = self.typeInfoOf(t);
        if ti >= 0 && self.p.types[ti].kind == "named" { return "{ref self.bt(t)}({ref self.ex(a, "")})"; }
        s
    }

    fn builtinCall(ref self, view str name, view List<int> args, bool spread, int n) : str {
        match name {
            "len" => {
                let a = args[0];
                let at = self.under(ref self.ty(a));
                if gotypes.isChan(at) {
                    ref self.note("len(chan) is not supported");
                    return "0";
                }
                return "{ref self.recvExpr(a)}.len()";
            },
            "cap" => { return "{ref self.ex(args[0], "")}.capacity()"; },
            "append" => {
                // an append whose result is not assigned back to its first argument
                let xt = ref self.ty(args[0]);
                if spread {
                    ref self.use("goConcat");
                    return "goConcat({ref self.ex(args[0], "")}, {ref self.ex(args[1], xt)})";
                }
                if args.len() == 2 {
                    ref self.use("goAppend");
                    return "goAppend({ref self.ex(args[0], "")}, {ref self.ex(args[1], gotypes.elem(xt))})";
                }
                ref self.use("goConcat");
                var parts = List<str>();
                var k = 1;
                while k < args.len() {
                    ref parts.push(ref self.ex(args[k], gotypes.elem(xt)));
                    k += 1;
                }
                return "goConcat({ref self.ex(args[0], "")}, [{parts.join(", ")}])";
            },
            "make" => {
                let t = self.typeOfNode(args[0]);
                let u = self.under(t);
                if gotypes.isSlice(u) {
                    if args.len() >= 2 {
                        let ln = args[1];
                        if self.kind(ln) == goast.E_INT && self.text(ln) == "0" {
                            if args.len() >= 3 { return "{ref self.bt(t)}.withCapacity({ref self.intIndex(args[2])})"; }
                            return "{ref self.bt(t)}()";
                        }
                        ref self.use("goMake");
                        return "goMake({ref self.intIndex(ln)}, {ref self.zero(gotypes.elem(u))})";
                    }
                    return "{ref self.bt(t)}()";
                }
                if gotypes.isMap(u) { return "{ref self.bt(t)}()"; }
                if gotypes.isChan(u) {
                    let cap = args.len() >= 2 ? ref self.intIndex(args[1]) : "0";
                    if cap == "0" { return "Chan<{ref self.bt(gotypes.elem(u))}>.unbuffered()"; }
                    return "Chan<{ref self.bt(gotypes.elem(u))}>({cap})";
                }
                return ref self.zero(t);
            },
            "new" => {
                let t = self.typeOfNode(args[0]);
                if self.isStruct(t) { return "new {ref self.bt(t)} \{\}"; }
                ref self.note("new({t}) of a non-struct type is mapped to its zero value");
                return ref self.zero(t);
            },
            "panic" => {
                let a = args[0];
                let at = ref self.ty(a);
                if self.isStringT(at) { return "panic({ref self.ex(a, "string")})"; }
                return "panic(\"{ref self.fmtFrag(a, at, "v")}\")";
            },
            "print" | "println" => {
                var parts = List<str>();
                for a in args { ref parts.push(ref self.fmtFrag(a, ref self.ty(a), "v")); }
                return "eprint(\"{parts.join(name == "println" ? " " : "")}\")";
            },
            "min" | "max" => {
                var t = "";
                for a in args {
                    let at = ref self.ty(a);
                    if !gotypes.isUntyped(at) { t = at; }
                }
                var s = ref self.ex(args[0], t);
                var k = 1;
                while k < args.len() {
                    s = "{name}({s}, {ref self.ex(args[k], t)})";
                    k += 1;
                }
                return s;
            },
            "delete" => { return "ref {ref self.ex(args[0], "")}.remove({ref self.ex(args[1], gotypes.mapKey(self.under(ref self.ty(args[0]))))})"; },
            "copy" => {
                ref self.use("goCopy");
                return "goCopy(ref {ref self.ex(args[0], "")}, {ref self.ex(args[1], "")})";
            },
            "close" => { return "{ref self.ex(args[0], "")}.close()"; },
            "recover" => {
                if self.recoverVar != "" { return self.recoverVar; }
                ref self.note("recover() outside a deferred function is always nil here");
                return "null";
            },
            _ => { return ""; },
        }
    }

    // ---- fmt ----

    // fmtFrag renders a value as text for inside an interpolated string,
    // following Go's fmt verb (v, +v, d, s, ...).
    fn fmtFrag(ref self, int a, view str t0, view str verb) : str {
        if self.kind(a) == goast.E_STR && (verb == "v" || verb == "s") { return self.strBody(self.text(a)); }
        let code = ref self.ex(a, "");
        ref self.fmtCode(code, t0, verb, a)
    }

    fn fmtCode(ref self, view str code, view str t0, view str verb, int node) : str {
        let t = gotypes.defaultType(t0);
        let u = self.under(t);
        if t == "" { return "\{{code}\}"; }
        if (verb == "v" || verb == "s") && isPlainStrLit(code) { return code.sub(1, code.len() - 1); }
        let ti = self.typeInfoOf(t);
        if ti >= 0 && (verb == "v" || verb == "s") {
            let info = self.p.types[ti];
            if info.hasString && !gotypes.isPtr(t) { return "\{{code}.toString()\}"; }
            if info.hasError { return "\{{code}.error()\}"; }
            if info.hasString && gotypes.isPtr(t) { return "\{{code}.toString()\}"; }
        }
        if t == "error" {
            if node >= 0 && ref self.exprNullable(node) { return "\{{code} ?? \"<nil>\"\}"; }
            return "\{{code}\}";
        }
        if gotypes.isFloatName(u) && (verb == "v" || verb == "g") {
            if u == "float32" {
                ref self.use("goFmtFloat32");
                return "\{goFmtFloat32({code})\}";
            }
            ref self.use("goFmtFloat");
            return "\{goFmtFloat({code})\}";
        }
        if u == "rune" && verb == "v" { return "\{i32({code})\}"; }
        if gotypes.isSlice(u) || gotypes.isArray(u) {
            let et = gotypes.elem(u);
            if (et == "uint8" || et == "byte") && verb == "s" {
                ref self.use("goBytesStr");
                return "\{goBytesStr({code})\}";
            }
            let xs = code.startsWith("[") ? "goList<{ref self.bt(et)}>({code})" : code;
            if code.startsWith("[") { ref self.use("goList"); }
            let inner = ref self.fmtCode("v", et, verb == "+v" ? "+v" : "v", -1);
            if inner == "\{v\}" && et == "string" { return "[\{{xs}.join(\" \")\}]"; }
            if inner == "\{v\}" { return "[\{{xs}.map(v => \"\{v\}\").join(\" \")\}]"; }
            return "[\{{xs}.map(v => \"{inner}\").join(\" \")\}]";
        }
        if gotypes.isMap(u) {
            ref self.use("goFmtMap");
            let fk = ref self.fmtCode("k", gotypes.mapKey(u), "v", -1);
            let fv = ref self.fmtCode("v", gotypes.mapVal(u), "v", -1);
            return "\{goFmtMap({code}, k => \"{fk}\", v => \"{fv}\")\}";
        }
        if gotypes.isPtr(t) && self.isStruct(gotypes.elem(t)) {
            let inner = ref self.fmtStruct(code, gotypes.elem(t), verb);
            if node >= 0 && ref self.exprNullable(node) {
                ref self.note("printing a possibly nil pointer: <nil> is not printed for nil");
            }
            return "&{inner}";
        }
        if self.isStruct(t) { return ref self.fmtStruct(code, t, verb); }
        if self.isIface(t) {
            // the enum's variants print as their payloads would
            return "\{{code}\}";
        }
        if u == "bool" || gotypes.isIntegerName(u) || gotypes.isStringName(u) { return "\{{code}\}"; }
        "\{{code}\}"
    }

    fn fmtStruct(ref self, view str code, view str t, view str verb) : str {
        let ti = self.typeInfoOf(t);
        let info = self.p.types[ti];
        var parts = List<str>();
        for f in info.fields {
            let fcode = f.embedded && self.isBaseEmbed(ti, f.name) ? code : "{code}.{self.fieldName(f.name)}";
            var frag = "";
            if f.embedded && self.isBaseEmbed(ti, f.name) {
                frag = ref self.fmtStruct(code, f.ty, verb);
            } else {
                frag = ref self.fmtCode(fcode, f.ty, verb == "+v" ? "+v" : "v", -1);
            }
            if verb == "+v" {
                ref parts.push("{f.name}:{frag}");
            } else {
                ref parts.push(frag);
            }
        }
        "\\\{{parts.join(" ")}\\\}"
    }

    // fmtFormat translates a Printf format string and its arguments into the
    // body of a Bismuth interpolated string.
    fn fmtFormat(ref self, int fmtNode, view List<int> args) : str {
        if self.kind(fmtNode) != goast.E_STR {
            // a format that is not a literal: print it and the values
            var parts = List<str>();
            ref parts.push("\{{ref self.ex(fmtNode, "string")}\}");
            for a in args { ref parts.push(ref self.fmtFrag(a, ref self.ty(a), "v")); }
            ref self.note("fmt format string is not a literal: arguments are appended");
            return parts.join(" ");
        }
        let f = self.text(fmtNode);
        var b = StrBuf.new();
        var ai = 0;
        var i = 0;
        while i < f.len() {
            let c = f.byteAt(i);
            if c != 37 {
                // copy a run of plain text
                var j = i;
                while j < f.len() && f.byteAt(j) != 37 { j += 1; }
                ref b.write(self.strBody(f.sub(i, j)));
                i = j;
                continue;
            }
            i += 1;
            if i >= f.len() { break; }
            if f.byteAt(i) == 37 {
                ref b.write("%");
                i += 1;
                continue;
            }
            var flags = "";
            while i < f.len() && (f.byteAt(i) == 45 || f.byteAt(i) == 43 || f.byteAt(i) == 48 || f.byteAt(i) == 32 || f.byteAt(i) == 35) {
                flags = "{flags}{f.sub(i, i + 1)}";
                i += 1;
            }
            var width = "";
            while i < f.len() && f.byteAt(i) >= 48 && f.byteAt(i) <= 57 {
                width = "{width}{f.sub(i, i + 1)}";
                i += 1;
            }
            var prec = "";
            var hasPrec = false;
            if i < f.len() && f.byteAt(i) == 46 {
                hasPrec = true;
                i += 1;
                while i < f.len() && f.byteAt(i) >= 48 && f.byteAt(i) <= 57 {
                    prec = "{prec}{f.sub(i, i + 1)}";
                    i += 1;
                }
                if prec == "" { prec = "0"; }
            }
            var starW = "";
            if i < f.len() && f.byteAt(i) == 42 {
                // the width comes from an argument
                if ai < args.len() { starW = ref self.ex(args[ai], "int"); }
                i += 1;
                ai += 1;
            }
            if i >= f.len() { break; }
            var verb = f.sub(i, i + 1);
            i += 1;
            if verb == "+" && i < f.len() && f.byteAt(i) == 118 {
                verb = "+v";
                i += 1;
            }
            if flags.contains("+") && verb == "v" { verb = "+v"; }
            if verb == "w" { verb = "v"; }
            if ai >= args.len() {
                ref b.write("%!{verb}(MISSING)");
                continue;
            }
            let a = args[ai];
            ai += 1;
            let piece = ref self.fmtVerb(a, verb, flags, width, prec, hasPrec);
            if starW != "" {
                ref self.use("goPad");
                ref b.write("\{goPad(\"{piece}\", {starW}, {flags.contains("-") ? "true" : "false"})\}");
            } else {
                ref b.write(piece);
            }
        }
        b.str()
    }

    fn fmtVerb(ref self, int a, view str verb, view str flags, view str width, view str prec, bool hasPrec) : str {
        let t = gotypes.defaultType(ref self.ty(a));
        let u = self.under(t);
        var code = ref self.ex(a, "");
        var align = "";
        if flags.contains("-") { align = "<"; }
        var zeroPad = flags.contains("0") && !flags.contains("-");
        var plus = flags.contains("+") && verb != "+v" ? "+" : "";
        var spec = "";
        match verb {
            "d" => {
                if u == "rune" { code = "i32({code})"; }
                if width != "" && align == "" && !zeroPad { align = ">"; }
                spec = "{align}{plus}{zeroPad ? "0" : ""}{width}";
            },
            "s" | "v" | "+v" => {
                if verb == "s" && (u == "rune" || gotypes.isIntegerName(u)) {
                    spec = "";
                } else if width == "" && !hasPrec {
                    return ref self.fmtCode(code, t, verb, a);
                }
                let frag = ref self.fmtCode(code, t, verb, a);
                if gotypes.isFloatName(u) && hasPrec {
                    spec = "{align}{width}.{prec}";
                } else {
                    // pad the formatted text
                    if align == "" { align = ">"; }
                    if hasPrec && self.isStringT(t) {
                        return "\{{code}.sub(0, min({prec}, {code}.len())):{align}{width}\}";
                    }
                    let inner = frag.sub(1, frag.len() - 1);
                    if frag.startsWith("\{") && frag.endsWith("\}") && !inner.contains("\{") {
                        return "\{{inner}:{align}{width}\}";
                    }
                    return "\{\"{frag}\":{align}{width}\}";
                }
            },
            "f" | "F" => {
                if width != "" && align == "" && !zeroPad { align = ">"; }
                let p = hasPrec ? prec : "6";
                spec = "{align}{plus}{zeroPad ? "0" : ""}{width}.{p}";
                if !gotypes.isFloatName(u) { code = "f64({code})"; }
            },
            "e" | "E" => {
                let p = hasPrec ? prec : "6";
                spec = "{align}{width}.{p}{verb}";
            },
            "g" | "G" => {
                if !hasPrec && width == "" { return ref self.fmtCode(code, t, "v", a); }
                spec = "{align}{width}{hasPrec ? ".{prec}" : ""}g";
            },
            "x" | "X" | "o" | "b" => {
                if self.isStringT(t) {
                    ref self.use("goHex");
                    let h = "goHex({code})";
                    return verb == "X" ? "\{{h}.toUpper()\}" : "\{{h}\}";
                }
                if u == "rune" { code = "i32({code})"; }
                if width != "" && align == "" && !zeroPad { align = ">"; }
                spec = "{align}{flags.contains("#") ? "#" : ""}{zeroPad ? "0" : ""}{width}{verb}";
            },
            "q" => {
                if u == "rune" || u == "untyped rune" { return "'\{{code}\}'"; }
                spec = "?";
            },
            "c" => {
                if u == "rune" { return "\{{code}\}"; }
                return "\{char(i32({code}))\}";
            },
            "t" => { spec = width != "" ? "{align == "" ? ">" : align}{width}" : ""; },
            "T" => { return self.strBody(goTypeName(t)); },
            "U" => { return "U+\{i32({code}):04X\}"; },
            "p" => {
                ref self.note("%p is not supported");
                return "0x0";
            },
            _ => {
                ref self.note("fmt verb %{verb} is printed with \{\}");
            },
        }
        if spec == "" { return "\{{code}\}"; }
        "\{{code}:{spec}\}"
    }

    // fmtJoin is Println/Sprintln/Print/Sprint's operand text.
    fn fmtJoin(ref self, view List<int> args, bool ln) : str {
        var b = StrBuf.new();
        var prevString = false;
        for i, a in args {
            let t = ref self.ty(a);
            let isStr = self.isStringT(t);
            if i > 0 && (ln || (!isStr && !prevString)) { ref b.write(" "); }
            if self.kind(a) == goast.E_STR {
                ref b.write(self.strBody(self.text(a)));
            } else {
                ref b.write(ref self.fmtFrag(a, t, "v"));
            }
            prevString = isStr;
        }
        b.str()
    }

    // ---- std library ----

    fn stdMember(ref self, view str pk, view str name) : str {
        match "{pk}.{name}" {
            "math.Pi" => "3.141592653589793",
            "math.E" => "2.718281828459045",
            "math.Sqrt2" => "1.4142135623730951",
            "math.MaxInt" | "math.MaxInt64" => "int.max",
            "math.MinInt" | "math.MinInt64" => "int.min",
            "math.MaxInt32" => "i32.max",
            "math.MinInt32" => "i32.min",
            "math.MaxUint32" => "u32.max",
            "math.MaxInt16" => "i16.max",
            "math.MaxInt8" => "i8.max",
            "math.MaxUint8" => "u8.max",
            "math.MaxFloat64" => "1.7976931348623157e308",
            "math.SmallestNonzeroFloat64" => "4.9406564584124654e-324",
            "os.Args" => {
                ref self.need("std.os");
                "os.args()"
            },
            "os.Stdout" | "os.Stderr" | "os.Stdin" => name,
            "time.Millisecond" => "1.ms",
            "time.Microsecond" => "1.us",
            "time.Nanosecond" => "1.ns",
            "time.Second" => "1.s",
            "time.Minute" => "1.minutes",
            _ => {
                ref self.note("{pk}.{name} is not mapped");
                "{pk}.{name}"
            },
        }
    }

    fn stdCall(ref self, view str pk, view str name, view List<int> args, bool spread, int n) : str {
        let key = "{pk}.{name}";
        var a = List<str>();
        // most mappings take their arguments as is
        match key {
            "fmt.Println" => { return "print(\"{ref self.fmtJoin(args, true)}\")"; },
            "fmt.Print" => { return "printRaw(\"{ref self.fmtJoin(args, false)}\")"; },
            "fmt.Printf" => {
                if args.len() == 0 { return "printRaw(\"\")"; }
                var rest = List<int>();
                var k = 1;
                while k < args.len() {
                    ref rest.push(args[k]);
                    k += 1;
                }
                let body = ref self.fmtFormat(args[0], rest);
                if body.endsWith("\\n") && !body.sub(0, body.len() - 2).contains("\\n") { return "print(\"{body.sub(0, body.len() - 2)}\")"; }
                return "printRaw(\"{body}\")";
            },
            "fmt.Sprintf" | "fmt.Errorf" => {
                var rest = List<int>();
                var k = 1;
                while k < args.len() {
                    ref rest.push(args[k]);
                    k += 1;
                }
                if args.len() == 0 { return "\"\""; }
                if key == "fmt.Errorf" { return "\"{(ref self.fmtFormat(args[0], rest)).replace("%w", "%v")}\""; }
                return "\"{ref self.fmtFormat(args[0], rest)}\"";
            },
            "fmt.Sprint" => { return "\"{ref self.fmtJoin(args, false)}\""; },
            "fmt.Sprintln" => { return "\"{ref self.fmtJoin(args, true)}\\n\""; },
            "fmt.Fprintf" | "fmt.Fprintln" | "fmt.Fprint" => {
                let w = self.text(self.kid(args[0], 1));
                var rest = List<int>();
                var k = 1;
                while k < args.len() {
                    ref rest.push(args[k]);
                    k += 1;
                }
                var body = "";
                if key == "fmt.Fprintf" {
                    var r2 = List<int>();
                    var j = 1;
                    while j < rest.len() {
                        ref r2.push(rest[j]);
                        j += 1;
                    }
                    body = rest.len() > 0 ? ref self.fmtFormat(rest[0], r2) : "";
                } else {
                    body = ref self.fmtJoin(rest, key == "fmt.Fprintln");
                    if key == "fmt.Fprintln" { body = "{body}\\n"; }
                }
                let isErr = self.kind(args[0]) == goast.E_SEL && self.text(args[0]) == "Stderr";
                if !isErr && !(self.kind(args[0]) == goast.E_SEL && self.text(args[0]) == "Stdout") {
                    ref self.note("fmt.{name} to a writer other than os.Stdout/os.Stderr is printed to stdout");
                }
                if body.endsWith("\\n") && !body.sub(0, body.len() - 2).contains("\\n") {
                    return "{isErr ? "eprint" : "print"}(\"{body.sub(0, body.len() - 2)}\")";
                }
                if isErr { return "eprint(\"{body}\")"; }
                return "printRaw(\"{body}\")";
            },
            "errors.New" => { return ref self.ex(args[0], "string"); },
            "errors.Is" => {
                ref self.use("goErrIs");
                return "goErrIs({ref self.ex(args[0], "")}, {ref self.ex(args[1], "")})";
            },
            "errors.Unwrap" => { return ref self.ex(args[0], ""); },
            "strings.Contains" => { return "{ref self.ex(args[0], "")}.contains({ref self.ex(args[1], "string")})"; },
            "strings.ContainsRune" => { return "{ref self.ex(args[0], "")}.contains(\"\{{ref self.ex(args[1], "")}\}\")"; },
            "strings.ContainsAny" => {
                return "{ref self.ex(args[1], "")}.chars().any(c => {ref self.ex(args[0], "")}.contains(\"\{c\}\"))";
            },
            "strings.HasPrefix" => { return "{ref self.ex(args[0], "")}.startsWith({ref self.ex(args[1], "string")})"; },
            "strings.HasSuffix" => { return "{ref self.ex(args[0], "")}.endsWith({ref self.ex(args[1], "string")})"; },
            "strings.Index" => { return "({ref self.ex(args[0], "")}.find({ref self.ex(args[1], "string")}) ?? -1)"; },
            "strings.LastIndex" => { return "({ref self.ex(args[0], "")}.rfind({ref self.ex(args[1], "string")}) ?? -1)"; },
            "strings.IndexByte" | "strings.IndexRune" => { return "({ref self.ex(args[0], "")}.find(\"\{{ref self.ex(args[1], "")}\}\") ?? -1)"; },
            "strings.Split" => { return "{ref self.ex(args[0], "")}.split({ref self.ex(args[1], "string")})"; },
            "strings.SplitN" => {
                ref self.use("goSplitN");
                return "goSplitN({ref self.ex(args[0], "")}, {ref self.ex(args[1], "")}, {ref self.ex(args[2], "int")})";
            },
            "strings.Join" => { return "{ref self.ex(args[0], "")}.join({ref self.ex(args[1], "string")})"; },
            "strings.Fields" => {
                ref self.use("goFields");
                return "goFields({ref self.ex(args[0], "")})";
            },
            "strings.TrimSpace" => { return "{ref self.ex(args[0], "")}.trim()"; },
            "strings.Trim" | "strings.TrimLeft" | "strings.TrimRight" | "strings.TrimPrefix" | "strings.TrimSuffix" | "strings.Count" | "strings.Title" => {
                let h = "go{name}";
                ref self.use(h);
                for x in args { ref a.push(ref self.ex(x, "string")); }
                return "{h}({a.join(", ")})";
            },
            "strings.ToUpper" => { return "{ref self.ex(args[0], "")}.toUpper()"; },
            "strings.ToLower" => { return "{ref self.ex(args[0], "")}.toLower()"; },
            "strings.Repeat" => { return "{ref self.ex(args[0], "")}.repeat({ref self.ex(args[1], "int")})"; },
            "strings.ReplaceAll" => { return "{ref self.ex(args[0], "")}.replace({ref self.ex(args[1], "string")}, {ref self.ex(args[2], "string")})"; },
            "strings.Replace" => {
                if self.kind(args[3]) == goast.E_UNARY && self.text(args[3]) == "-" { return "{ref self.ex(args[0], "")}.replace({ref self.ex(args[1], "string")}, {ref self.ex(args[2], "string")})"; }
                ref self.use("goReplaceN");
                return "goReplaceN({ref self.ex(args[0], "")}, {ref self.ex(args[1], "")}, {ref self.ex(args[2], "")}, {ref self.ex(args[3], "int")})";
            },
            "strings.EqualFold" => { return "{ref self.ex(args[0], "")}.toLower() == {ref self.ex(args[1], "")}.toLower()"; },
            "strings.NewReplacer" => {
                ref self.note("strings.NewReplacer is not mapped");
                return "todo()";
            },
            "strconv.Itoa" => { return "\"\{{ref self.ex(args[0], "")}\}\""; },
            "strconv.FormatInt" => {
                ref self.use("goFormatInt");
                return "goFormatInt({ref self.ex(args[0], "")}, {ref self.ex(args[1], "int")})";
            },
            "strconv.Atoi" => {
                ref self.use("goAtoi");
                return "goAtoi({ref self.ex(args[0], "")})";
            },
            "strconv.ParseInt" => {
                ref self.use("goAtoi");
                ref self.note("strconv.ParseInt is mapped to Atoi (base 10)");
                return "goAtoi({ref self.ex(args[0], "")})";
            },
            "strconv.ParseFloat" => {
                ref self.use("goParseFloat");
                return "goParseFloat({ref self.ex(args[0], "")})";
            },
            "strconv.ParseBool" => {
                ref self.use("goParseBool");
                return "goParseBool({ref self.ex(args[0], "")})";
            },
            "strconv.Quote" => { return "\"\{{ref self.ex(args[0], "")}:?\}\""; },
            "strconv.FormatFloat" => {
                ref self.use("goFmtFloat");
                return "goFmtFloat({ref self.ex(args[0], "float64")})";
            },
            "strconv.FormatBool" => { return "\"\{{ref self.ex(args[0], "")}\}\""; },
            "math.Sqrt" | "math.Abs" | "math.Floor" | "math.Ceil" | "math.Round" | "math.Trunc" | "math.Exp" | "math.Log2" | "math.Log10" => {
                let m = name == "Log2" ? "log2" : (name == "Log10" ? "log10" : name.toLower());
                let x = ref self.ex(args[0], "float64");
                return "{self.wrapRecv(x, args[0])}.{m}()";
            },
            "math.Log" => { return "{self.wrapRecv(ref self.ex(args[0], "float64"), args[0])}.ln()"; },
            "math.Pow" => { return "{self.wrapRecv(ref self.ex(args[0], "float64"), args[0])}.pow({ref self.ex(args[1], "float64")})"; },
            "math.Max" | "math.Min" => { return "{name.toLower()}({ref self.ex(args[0], "float64")}, {ref self.ex(args[1], "float64")})"; },
            "math.Hypot" => {
                let x = ref self.ex(args[0], "float64");
                let y = ref self.ex(args[1], "float64");
                return "({x} * {x} + {y} * {y}).sqrt()";
            },
            "math.Mod" | "math.Sin" | "math.Cos" | "math.Tan" | "math.Atan" | "math.Atan2" | "math.Asin" | "math.Acos" => {
                let h = "go{name}";
                ref self.use(h);
                for x in args { ref a.push(ref self.ex(x, "float64")); }
                return "{h}({a.join(", ")})";
            },
            "math.Inf" => {
                ref self.use("goInf");
                return "goInf({ref self.ex(args[0], "int")})";
            },
            "math.IsNaN" => { return "{ref self.ex(args[0], "float64")}.isNan()"; },
            "math.MaxInt" => { return "int.max"; },
            "sort.Ints" | "sort.Strings" | "sort.Float64s" | "slices.Sort" => { return "ref {ref self.ex(args[0], "")}.sort()"; },
            "sort.Slice" | "sort.SliceStable" | "slices.SortFunc" | "slices.SortStableFunc" => { return ref self.sortSlice(key, args); },
            "slices.Contains" => { return "{ref self.ex(args[0], "")}.contains({ref self.ex(args[1], gotypes.elem(ref self.ty(args[0])))})"; },
            "slices.Index" => { return "({ref self.ex(args[0], "")}.indexOf({ref self.ex(args[1], gotypes.elem(ref self.ty(args[0])))}) ?? -1)"; },
            "slices.Reverse" => { return "ref {ref self.ex(args[0], "")}.reverse()"; },
            "slices.Max" => { return "{ref self.ex(args[0], "")}.max()!"; },
            "slices.Min" => { return "{ref self.ex(args[0], "")}.min()!"; },
            "os.Exit" => {
                ref self.need("std.os");
                return "os.exit({ref self.ex(args[0], "int")})";
            },
            "os.Getenv" => {
                ref self.need("std.os");
                return "(os.env({ref self.ex(args[0], "")}) ?? \"\")";
            },
            "time.Sleep" => { return "sleep({ref self.ex(args[0], "time.Duration")})"; },
            "time.Now" => {
                ref self.need("std.time");
                return "time.now()";
            },
            "time.Since" => { return "{ref self.ex(args[0], "")}.elapsed()"; },
            "unicode.IsUpper" | "unicode.IsLower" | "unicode.IsDigit" | "unicode.IsLetter" | "unicode.IsSpace" | "unicode.ToUpper" | "unicode.ToLower" | "unicode.IsPunct" => {
                let m = match name {
                    "IsDigit" => "isDigit",
                    "IsSpace" => "isWhitespace",
                    "IsPunct" => "isPunct",
                    _ => gotypes.lowerFirst(name),
                };
                return "{ref self.ex(args[0], "rune")}.{m}()";
            },
            "utf8.RuneCountInString" => { return "{ref self.ex(args[0], "")}.charCount()"; },
            _ => {},
        }
        ref self.note("{key} is not mapped: review the call");
        for x in args { ref a.push(ref self.ex(x, "")); }
        "{pk}.{gotypes.lowerFirst(name)}({a.join(", ")})"
    }

    fn wrapRecv(view self, view str code, int node) : str {
        let k = self.kind(node);
        if k == goast.E_IDENT || k == goast.E_SEL || k == goast.E_CALL || k == goast.E_INDEX || k == goast.E_PAREN { return code; }
        "({code})"
    }

    // sortSlice maps sort.Slice(xs, func(i, j int) bool { return xs[i] < xs[j] })
    // to xs.sortByInPlace((a, b) => a < b) when the body only reads xs[i], xs[j].
    fn sortSlice(ref self, view str key, view List<int> args) : str {
        let xs = args[0];
        let lit = args[1];
        let xsCode = ref self.ex(xs, "");
        let stable = key.contains("Stable");
        let m = stable ? "stableSortByInPlace" : "sortByInPlace";
        if self.kind(lit) == goast.E_FUNCLIT {
            let sig = self.kid(lit, 0);
            let ps = self.kids(self.kid(sig, 0));
            let body = self.kid(lit, 1);
            let stmts = self.kids(body);
            if ps.len() == 2 && stmts.len() == 1 && self.kind(stmts[0]) == goast.S_RETURN {
                let pi = self.text(ps[0]);
                let pj = self.text(ps[1]);
                let ret = self.kid(stmts[0], 0);
                if key.startsWith("slices.") {
                    // SortFunc(xs, func(a, b T) int): a negative result sorts a first
                    ref self.push();
                    let et = gotypes.elem(ref self.ty(xs));
                    ref self.declare(pi, et, false);
                    ref self.declare(pj, et, false);
                    let cmp = ref self.ex(ret, "int");
                    ref self.pop();
                    return "ref {xsCode}.{m}(({ref self.bt(et)} {pi}, {ref self.bt(et)} {pj}) => {cmp} < 0)";
                }
                if self.onlyIndexes(ret, self.text(xs), pi, pj) {
                    ref self.push();
                    let et = gotypes.elem(ref self.ty(xs));
                    ref self.declare("a", et, false);
                    ref self.declare("b", et, false);
                    let saved = self.p.tree.nodes;
                    ref self.rewriteIndexes(ret, self.text(xs), pi, pj);
                    let cmp = ref self.ex(ret, "");
                    self.p.tree.nodes = saved;
                    ref self.pop();
                    return "ref {xsCode}.{m}((a, b) => {cmp})";
                }
            }
        }
        ref self.note("{key} with a comparator that does more than compare xs[i] and xs[j] is not mapped");
        "todo()"
    }

    fn onlyIndexes(view self, int n, view str xs, view str i, view str j) : bool {
        if n < 0 { return true; }
        let k = self.kind(n);
        if k == goast.E_IDENT {
            let t = self.text(n);
            return t != i && t != j;
        }
        if k == goast.E_INDEX {
            let x = self.kid(n, 0);
            let idx = self.kid(n, 1);
            if self.kind(x) == goast.E_IDENT && self.text(x) == xs && self.kind(idx) == goast.E_IDENT && (self.text(idx) == i || self.text(idx) == j) { return true; }
        }
        for c in self.kids(n) {
            if !self.onlyIndexes(c, xs, i, j) { return false; }
        }
        true
    }

    fn rewriteIndexes(ref self, int n, view str xs, view str i, view str j) {
        if n < 0 { return; }
        let k = self.kind(n);
        if k == goast.E_INDEX {
            let x = self.kid(n, 0);
            let idx = self.kid(n, 1);
            if self.kind(x) == goast.E_IDENT && self.text(x) == xs && self.kind(idx) == goast.E_IDENT {
                let t = self.text(idx);
                if t == i || t == j {
                    self.p.tree.nodes[n].kind = goast.E_IDENT;
                    self.p.tree.nodes[n].text = t == i ? "a" : "b";
                    self.p.tree.nodes[n].kids = List<int>();
                    return;
                }
            }
        }
        for c in self.kids(n) { ref self.rewriteIndexes(c, xs, i, j); }
    }

    // stdMethodCall maps methods of std types (strings.Builder, WaitGroup,
    // Mutex, time values) and of Go's built-in kinds.
    fn stdMethodCall(ref self, int x, view str xt, view str name, view List<int> args, int n) : str {
        let u = self.under(xt);
        let base = gotypes.isPtr(u) ? gotypes.elem(u) : u;
        let xs = ref self.ex(x, "");
        match base {
            "strings.Builder" | "bytes.Buffer" => {
                return match name {
                    "WriteString" | "Write" => "ref {xs}.write({ref self.ex(args[0], "string")})",
                    "WriteByte" => "ref {xs}.writeByte({ref self.ex(args[0], "uint8")})",
                    "WriteRune" => "ref {xs}.writeChar({ref self.ex(args[0], "rune")})",
                    "String" => "{xs}.str()",
                    "Len" => "{xs}.len()",
                    "Reset" => "ref {xs}.clear()",
                    "Grow" => "\{\}",
                    _ => "{xs}.{gotypes.lowerFirst(name)}()",
                };
            },
            "sync.WaitGroup" => {
                return match name {
                    "Add" => "{xs}.add({ref self.ex(args[0], "int")})",
                    "Done" => "{xs}.done()",
                    "Wait" => "{xs}.wait()",
                    _ => "{xs}.{gotypes.lowerFirst(name)}()",
                };
            },
            "sync.Mutex" | "sync.RWMutex" => {
                ref self.note("sync.Mutex Lock/Unlock calls are dropped: guard the shared data with Mutex<T>, Atomic<T> or a channel");
                return "\{\}";
            },
            "time.Time" => {
                if name == "Sub" { return "{xs}.elapsed()"; }
                return "{xs}.{gotypes.lowerFirst(name)}()";
            },
            "time.Duration" => {
                return match name {
                    "Seconds" => "f64({xs}.millis()) / 1000.0",
                    "Milliseconds" => "{xs}.millis()",
                    _ => "{xs}.{gotypes.lowerFirst(name)}()",
                };
            },
            _ => {},
        }
        if gotypes.isFunc(ref self.ty(n)) { return ""; }
        ""
    }

    // ---- function bodies ----

    fn setResults(ref self, view List<str> rs, view List<str> names) {
        self.results = rs;
        self.resNames = names;
        let hasErr = rs.len() > 0 && rs[rs.len() - 1] == "error";
        let nv = hasErr ? rs.len() - 1 : rs.len();
        if hasErr {
            self.resKind = nv == 0 ? "voidres" : (nv == 1 ? "res" : "tupleres");
        } else {
            self.resKind = nv == 0 ? "void" : (nv == 1 ? "value" : "tuple");
        }
    }

    fn stmts(ref self, view List<int> ss) {
        var i = 0;
        while i < ss.len() {
            let consumed = ref self.stmtAt(ss, i);
            i += consumed;
        }
    }

    // stmtAt emits ss[i], possibly together with the statement after it
    // (the `x, err := f(); if err != nil { return ..., err }` idiom), and
    // returns how many statements it took.
    fn stmtAt(ref self, view List<int> ss, int i) : int {
        let s = ss[i];
        let doc = self.p.tree.nodes[s].doc;
        ref self.comment(doc);
        let nx = i + 1 < ss.len() ? ss[i + 1] : -1;
        if self.kind(s) == goast.S_DEFER && self.isRecoverDefer(s) {
            ref self.recoverDefer(ss, i);
            return ss.len() - i;
        }
        if self.kind(s) == goast.S_ASSIGN && nx >= 0 && ref self.tryErrIdiom(s, nx) { return 2; }
        ref self.stmt(s);
        // narrowing after `if x == nil { return }`
        if self.kind(s) == goast.S_IF && self.kid(s, 0) < 0 && self.kid(s, 3) < 0 {
            let cond = self.kid(s, 1);
            if self.kind(cond) == goast.E_BINARY && self.text(cond) == "==" && self.text(self.kid(cond, 1)) == "nil" && self.kind(self.kid(cond, 0)) == goast.E_IDENT {
                if self.endsFlow(self.kid(s, 2)) { ref self.narrowed.push(self.text(self.kid(cond, 0))); }
            }
        }
        1
    }

    fn endsFlow(view self, int block) : bool {
        let ks = self.kids(block);
        if ks.len() == 0 { return false; }
        let last = ks[ks.len() - 1];
        let k = self.kind(last);
        if k == goast.S_RETURN || k == goast.S_BREAK || k == goast.S_CONTINUE { return true; }
        if k == goast.S_EXPR {
            let c = self.kid(last, 0);
            if self.kind(c) == goast.E_CALL && self.text(self.kid(c, 0)) == "panic" { return true; }
        }
        false
    }

    // isErrReturn: `if err != nil { return <zeros>, err }` for this function.
    fn isErrReturn(ref self, int ifs, view str errName) : bool {
        if self.kind(ifs) != goast.S_IF || self.kid(ifs, 0) >= 0 || self.kid(ifs, 3) >= 0 { return false; }
        let cond = self.kid(ifs, 1);
        if !(self.kind(cond) == goast.E_BINARY && self.text(cond) == "!=" && self.text(self.kid(cond, 0)) == errName && self.text(self.kid(cond, 1)) == "nil") { return false; }
        let body = self.kids(self.kid(ifs, 2));
        if body.len() != 1 || self.kind(body[0]) != goast.S_RETURN { return false; }
        if !(self.resKind == "res" || self.resKind == "voidres" || self.resKind == "tupleres") { return false; }
        let rets = self.kids(body[0]);
        if rets.len() == 0 { return self.resNames.len() > 0 && false; }
        let last = rets[rets.len() - 1];
        if !(self.kind(last) == goast.E_IDENT && self.text(last) == errName) { return false; }
        true
    }

    fn tryErrIdiom(ref self, int s, int nx) : bool {
        let op = self.text(s);
        let lhs = self.kids(self.kid(s, 0));
        let rhs = self.kids(self.kid(s, 1));
        if rhs.len() != 1 || self.kind(rhs[0]) != goast.E_CALL { return false; }
        let ct = ref self.ty(rhs[0]);
        let parts = gotypes.tupleParts(ct);
        if parts.len() == 0 || parts[parts.len() - 1] != "error" { return false; }
        if lhs.len() != parts.len() { return false; }
        let errNode = lhs[lhs.len() - 1];
        if self.kind(errNode) != goast.E_IDENT { return false; }
        let errName = self.text(errNode);
        if !ref self.isErrReturn(nx, errName) { return false; }
        // is err used again after the if? (then keep the variable)
        let call = ref self.exKeep(rhs[0]);
        if lhs.len() == 1 {
            ref self.line("{call}?;");
            return true;
        }
        if lhs.len() == 2 {
            let v = lhs[0];
            let name = self.text(v);
            if name == "_" {
                ref self.line("{call}?;");
                return true;
            }
            if op == ":=" && self.lookup(name) == null {
                let bi = ref self.declare(name, parts[0], false);
                ref self.line("{self.letOrVar(name)} {bi} = {call}?;");
            } else {
                ref self.line("{ref self.ex(v, "")} = {call}?;");
            }
            return true;
        }
        var names = List<str>();
        for k in 0..lhs.len() - 1 {
            let nm = self.text(lhs[k]);
            if op == ":=" && self.lookup(nm) == null {
                ref names.push(ref self.declare(nm, parts[k], false));
            } else {
                ref names.push(ref self.ex(lhs[k], ""));
            }
        }
        ref self.line("let ({names.join(", ")}) = {call}?;");
        true
    }

    fn letOrVar(view self, view str name) : str { self.mutated.has(name) ? "var" : "let" }

    fn stmt(ref self, int s) {
        let node = self.p.tree.nodes[s];
        match node.kind {
            goast.S_EXPR => ref self.exprStmt(s),
            goast.S_ASSIGN => ref self.assign(s),
            goast.S_INCDEC => {
                let x = node.kids[0];
                let op = node.text == "++" ? "+" : "-";
                ref self.compound(x, op, "1", "untyped int");
            },
            goast.S_VAR => ref self.varDecl(s),
            goast.S_CONST => {
                for sp in node.kids {
                    let spn = self.p.tree.nodes[sp];
                    let names = spn.text.split(",");
                    self.iota = spn.aux.parseInt().or(0);
                    let ty = self.typeOfNode(spn.kids[0]);
                    for i, nm in names {
                        if i + 1 >= spn.kids.len() { continue; }
                        let v = spn.kids[i + 1];
                        var t = ty != "" ? ty : ref self.ty(v);
                        let bi = ref self.declare(nm, t, false);
                        let code = ref self.ex(v, t);
                        if gotypes.isUntyped(t) && t == "untyped float" {
                            ref self.line("let f64 {bi} = {code};");
                        } else {
                            ref self.line("let {bi} = {code};");
                        }
                    }
                }
            },
            goast.S_TYPE => {},
            goast.S_RETURN => ref self.ret(s),
            goast.S_IF => ref self.ifStmt(s, false),
            goast.S_FOR => ref self.forStmt(s, ""),
            goast.S_RANGE => ref self.rangeStmt(s, ""),
            goast.S_SWITCH => ref self.switchStmt(s),
            goast.S_TYPESWITCH => ref self.typeSwitch(s),
            goast.S_SELECT => ref self.selectStmt(s),
            goast.S_GO => ref self.goStmt(s),
            goast.S_DEFER => ref self.deferStmt(s),
            goast.S_BREAK => ref self.breakStmt(node.text, true),
            goast.S_CONTINUE => ref self.breakStmt(node.text, false),
            goast.S_GOTO => {
                ref self.note("goto is not supported");
                ref self.line("todo(); // goto {node.text}");
            },
            goast.S_FALLTHROUGH => {
                ref self.note("fallthrough is not supported: the case bodies were not merged");
            },
            goast.S_LABELED => {
                let inner = node.kids[0];
                let k = self.kind(inner);
                if k == goast.S_FOR {
                    ref self.forStmt(inner, node.text);
                } else if k == goast.S_RANGE {
                    ref self.rangeStmt(inner, node.text);
                } else {
                    ref self.stmt(inner);
                }
            },
            goast.S_SEND => {
                let ch = node.kids[0];
                let et = gotypes.elem(ref self.ty(ch));
                ref self.line("{ref self.ex(ch, "")}.send({ref self.ex(node.kids[1], et)});");
            },
            goast.S_BLOCK => {
                ref self.line("\{");
                self.ind += 1;
                ref self.push();
                ref self.stmts(node.kids);
                ref self.pop();
                self.ind -= 1;
                ref self.line("\}");
            },
            goast.S_EMPTY => {},
            _ => {
                ref self.line("// unsupported statement");
            },
        }
    }

    fn exprStmt(ref self, int s) {
        let x = self.kid(s, 0);
        if self.kind(x) == goast.E_CALL {
            let ct = ref self.ty(x);
            let parts = gotypes.tupleParts(ct);
            // drop wg.Add / mu.Lock style no-ops
            let code = ref self.exKeep(x);
            if code == "\{\}" { return; }
            if parts.len() > 0 && parts[parts.len() - 1] == "error" && ct != "" {
                ref self.line("let _ = {code};");
                return;
            }
            if ct != "" && !code.startsWith("ref ") && !code.startsWith("print") && !code.startsWith("eprint") && !ref self.isVoidish(x) {
                ref self.line("let _ = {code};");
                return;
            }
            ref self.line("{code};");
            return;
        }
        if self.kind(x) == goast.E_UNARY && self.text(x) == "<-" {
            ref self.line("let _ = {ref self.ex(self.kid(x, 0), "")}.recv();");
            return;
        }
        ref self.line("let _ = {ref self.ex(x, "")};");
    }

    // isVoidish: a call whose Bismuth form returns nothing worth binding.
    fn isVoidish(ref self, int call) : bool {
        let f = self.kid(call, 0);
        if self.kind(f) == goast.E_SEL {
            let x = self.kid(f, 0);
            if self.kind(x) == goast.E_IDENT && self.fc.aliases.has(self.text(x)) && self.lookup(self.text(x)) == null { return true; }
            let xt = self.under(ref self.ty(x));
            if xt == "strings.Builder" || xt == "*strings.Builder" || xt == "sync.WaitGroup" || xt == "*sync.WaitGroup" { return true; }
        }
        if self.kind(f) == goast.E_IDENT {
            let n = self.text(f);
            if n == "copy" || n == "delete" || n == "close" || n == "panic" || n == "print" || n == "println" { return true; }
        }
        false
    }

    // lhsRoot is the variable at the root of an assignment target.
    fn lhsRoot(view self, int n) : str {
        let k = self.kind(n);
        if k == goast.E_IDENT { return self.text(n); }
        if k == goast.E_SEL || k == goast.E_INDEX || k == goast.E_PAREN || k == goast.E_STAR || k == goast.E_SLICE { return self.lhsRoot(self.kid(n, 0)); }
        ""
    }

    fn lhsCode(ref self, int n) : str {
        let k = self.kind(n);
        if k == goast.E_IDENT && self.text(n) == "_" { return "_"; }
        if k == goast.E_INDEX {
            let x = self.kid(n, 0);
            let xt = self.under(ref self.ty(x));
            return "{ref self.recvExpr(x)}[{ref self.intIndex(self.kid(n, 1))}]";
        }
        if k == goast.E_STAR { return ref self.ex(self.kid(n, 0), ""); }
        ref self.ex(n, "")
    }

    fn isMapIndex(ref self, int n) : bool {
        if self.kind(n) != goast.E_INDEX { return false; }
        gotypes.isMap(self.under(ref self.ty(self.kid(n, 0))))
    }

    fn compound(ref self, int x, view str op, view str rhsCode, view str rhsT) {
        let xt = ref self.ty(x);
        if ref self.isMapIndex(x) {
            let m = self.kid(x, 0);
            let kt = gotypes.mapKey(self.under(ref self.ty(m)));
            let vt = gotypes.mapVal(self.under(ref self.ty(m)));
            let mc = ref self.ex(m, "");
            let kc = ref self.ex(self.kid(x, 1), kt);
            if self.isStringT(vt) && op == "+" {
                ref self.line("ref {mc}.set({kc}, \"\{{mc}.get({kc}) ?? \"\"\}\{{rhsCode}\}\");");
                return;
            }
            ref self.line("ref {mc}.set({kc}, ({mc}.get({kc}) ?? {ref self.zero(vt)}) {op} {rhsCode});");
            return;
        }
        let lc = ref self.lhsCode(x);
        if self.isStringT(xt) && op == "+" {
            ref self.line("{lc} = \"\{{lc}\}\{{rhsCode}\}\";");
            return;
        }
        if op == "&^" {
            ref self.line("{lc} = {lc} & ~{rhsCode};");
            return;
        }
        ref self.line("{lc} {op}= {rhsCode};");
    }

    fn assign(ref self, int s) {
        let node = self.p.tree.nodes[s];
        let op = node.text;
        let lhs = self.kids(node.kids[0]);
        let rhs = self.kids(node.kids[1]);
        if op != "=" && op != ":=" {
            let bop = op.sub(0, op.len() - 1);
            let x = lhs[0];
            let xt = ref self.ty(x);
            var code = "";
            if self.isStringT(xt) && bop == "+" {
                code = ref self.ex(rhs[0], "string");
            } else {
                code = ref self.ex(rhs[0], bop == "<<" || bop == ">>" ? "" : xt);
            }
            ref self.compound(x, bop, code, ref self.ty(rhs[0]));
            return;
        }
        if lhs.len() == 1 && rhs.len() == 1 {
            ref self.assignOne(lhs[0], rhs[0], op == ":=");
            return;
        }
        if rhs.len() == 1 && lhs.len() >= 2 {
            ref self.assignMulti(lhs, rhs[0], op == ":=");
            return;
        }
        // parallel assignment: assign in order, first saving each right side
        // that reads a variable an earlier target changes
        if op == ":=" {
            for k in 0..lhs.len() { ref self.assignOne(lhs[k], rhs[k], true); }
            return;
        }
        var roots = List<str>();
        for l in lhs { ref roots.push(self.lhsRoot(l)); }
        var saved = List<str>();
        for k in 0..rhs.len() {
            var clobbered = false;
            for m in 0..k {
                if self.mentions(rhs[k], roots[m]) { clobbered = true; }
            }
            if clobbered {
                let t = ref self.fresh("t");
                let lt = ref self.ty(lhs[k]);
                ref self.line("let {t} = {ref self.ex(rhs[k], lt)};");
                ref saved.push(t);
            } else {
                ref saved.push("");
            }
        }
        for k in 0..lhs.len() {
            if saved[k] == "" {
                ref self.assignOne(lhs[k], rhs[k], false);
                continue;
            }
            if ref self.isMapIndex(lhs[k]) {
                let m = self.kid(lhs[k], 0);
                let kt = gotypes.mapKey(self.under(ref self.ty(m)));
                ref self.line("ref {ref self.ex(m, "")}.set({ref self.ex(self.kid(lhs[k], 1), kt)}, {saved[k]});");
            } else {
                ref self.line("{ref self.lhsCode(lhs[k])} = {saved[k]};");
            }
        }
    }

    fn mentions(view self, int n, view str name) : bool {
        if n < 0 || name == "" { return false; }
        if self.kind(n) == goast.E_IDENT && self.text(n) == name { return true; }
        if self.kind(n) == goast.E_SEL {
            // x.f mentions x
            return self.mentions(self.kid(n, 0), name);
        }
        for c in self.kids(n) {
            if self.mentions(c, name) { return true; }
        }
        false
    }

    fn needsAnnot(ref self, int rhs, view str t) : bool {
        let k = self.kind(rhs);
        if t == "untyped float" || t == "untyped rune" { return true; }
        if k == goast.E_COMPOSITE {
            let u = self.under(t);
            return gotypes.isSlice(u) || gotypes.isArray(u);
        }
        if k == goast.E_IDENT && self.text(rhs) == "nil" { return true; }
        if gotypes.isUntyped(t) {
            return false;
        }
        false
    }

    fn assignOne(ref self, int l, int r, bool define) {
        let lname = self.kind(l) == goast.E_IDENT ? self.text(l) : "";
        let rk = self.kind(r);
        // x = append(x, ...)
        if !define && rk == goast.E_CALL && self.kind(self.kid(r, 0)) == goast.E_IDENT && self.text(self.kid(r, 0)) == "append" && self.lookup("append") == null {
            let args = self.kids(r);
            if args.len() >= 2 && self.sameExpr(args[1], l) && !ref self.isMapIndex(l) {
                let target = ref self.lhsCode(l);
                let xt = ref self.ty(l);
                if self.p.tree.nodes[r].text == "..." {
                    ref self.line("ref {target}.append({ref self.ex(args[2], xt)});");
                } else {
                    var k = 2;
                    while k < args.len() {
                        ref self.line("ref {target}.push({ref self.ex(args[k], gotypes.elem(self.under(xt)))});");
                        k += 1;
                    }
                }
                return;
            }
        }
        if lname == "_" {
            ref self.line("let _ = {ref self.ex(r, "")};");
            return;
        }
        if !define && ref self.isMapIndex(l) {
            let m = self.kid(l, 0);
            let mt = self.under(ref self.ty(m));
            ref self.line("ref {ref self.ex(m, "")}.set({ref self.ex(self.kid(l, 1), gotypes.mapKey(mt))}, {ref self.elemExpr(r, gotypes.mapVal(mt))});");
            return;
        }
        if define && (self.lookup(lname) == null || !self.inCurrentScope(lname)) {
            var t = ref self.ty(r);
            if t == "" && rk == goast.E_CALL { t = ""; }
            let rt = gotypes.defaultType(t);
            let nullable = ref self.exprNullable(r) || (rk == goast.E_CALL && ref self.callReturnsNilErr(r));
            let code = ref self.ex(r, rt);
            let bi = ref self.declare(lname, rt, nullable);
            if self.addressed.has(lname) && self.isStruct(rt) && rk == goast.E_COMPOSITE {
                ref self.line("{self.letOrVar(lname)} {bi} = new {code};");
                ref self.setLocalType(lname, "*{rt}");
                return;
            }
            if ref self.needsAnnot(r, t) {
                ref self.line("{self.letOrVar(lname)} {ref self.bt(rt)} {bi} = {code};");
            } else if nullable && rt != "" && self.mutated.has(lname) {
                ref self.line("var {ref self.btStore(rt)} {bi} = {code};");
            } else {
                ref self.line("{self.letOrVar(lname)} {bi} = {code};");
            }
            return;
        }
        let lt = ref self.ty(l);
        if rk == goast.E_BINARY && self.sameExpr(self.kid(r, 0), l) && !self.isStringT(lt) && !ref self.isMapIndex(l) {
            let bop = self.text(r);
            if bop == "+" || bop == "-" || bop == "*" || bop == "/" || bop == "%" || bop == "|" || bop == "&" || bop == "^" || bop == "<<" || bop == ">>" {
                let rc = ref self.ex(self.kid(r, 1), bop == "<<" || bop == ">>" ? "" : lt);
                ref self.compound(l, bop, rc, "");
                return;
            }
        }
        let code = ref self.ex(r, lt);
        if lname != "" {
            // assigning a possibly nil value ends narrowing
            if ref self.exprNullable(r) {
                var k = 0;
                var keep = List<str>();
                for n in self.narrowed {
                    if n != lname { ref keep.push(n); }
                }
                self.narrowed = keep;
            }
        }
        ref self.line("{ref self.lhsCode(l)} = {code};");
    }

    fn callReturnsNilErr(ref self, int call) : bool { false }

    fn inCurrentScope(view self, view str name) : bool {
        if self.scopes.len() == 0 { return false; }
        self.scopes[self.scopes.len() - 1].has(name)
    }

    fn sameExpr(view self, int a, int b) : bool {
        let ka = self.kind(a);
        if ka != self.kind(b) { return false; }
        if self.text(a) != self.text(b) { return false; }
        let ca = self.kids(a);
        let cb = self.kids(b);
        if ca.len() != cb.len() { return false; }
        for i in 0..ca.len() {
            if ca[i] < 0 && cb[i] < 0 { continue; }
            if ca[i] < 0 || cb[i] < 0 { return false; }
            if !self.sameExpr(ca[i], cb[i]) { return false; }
        }
        true
    }

    fn bindName(ref self, int l, view str t, bool define, bool nullable) : str {
        let name = self.text(l);
        if name == "_" { return "_"; }
        if define && (self.lookup(name) == null || !self.inCurrentScope(name)) { return ref self.declare(name, t, nullable); }
        ref self.lhsCode(l)
    }

    fn isNewName(view self, int l, bool define) : bool {
        if self.kind(l) != goast.E_IDENT { return false; }
        let name = self.text(l);
        if name == "_" { return false; }
        define && (self.lookup(name) == null || !self.inCurrentScope(name))
    }

    fn assignMulti(ref self, view List<int> lhs, int r, bool define) {
        let rk = self.kind(r);
        // v, ok := m[k]
        if rk == goast.E_INDEX && ref self.isMapIndex(r) && lhs.len() == 2 {
            let m = self.kid(r, 0);
            let mt = self.under(ref self.ty(m));
            let vt = gotypes.mapVal(mt);
            let mc = ref self.ex(m, "");
            let kc = ref self.ex(self.kid(r, 1), gotypes.mapKey(mt));
            let vNew = self.isNewName(lhs[0], define);
            let okNew = self.isNewName(lhs[1], define);
            let vName = self.text(lhs[0]);
            let okName = self.text(lhs[1]);
            if vName != "_" {
                let v = ref self.bindName(lhs[0], vt, define, false);
                ref self.line("{vNew ? "{self.letOrVar(vName)} " : ""}{v} = {mc}.get({kc}) ?? {ref self.zero(vt)};");
            }
            if okName != "_" {
                let ok = ref self.bindName(lhs[1], "bool", define, false);
                ref self.line("{okNew ? "{self.letOrVar(okName)} " : ""}{ok} = {mc}.has({kc});");
            }
            return;
        }
        // v, ok := x.(T)
        if rk == goast.E_TYPEASSERT && lhs.len() == 2 {
            let x = self.kid(r, 0);
            let t = self.typeOfNode(self.kid(r, 1));
            let vName = self.text(lhs[0]);
            let okName = self.text(lhs[1]);
            let variant = gotypes.upperFirst(gotypes.baseName(gotypes.isPtr(t) ? gotypes.elem(t) : t));
            let xc = ref self.ex(x, "");
            let vNew = self.isNewName(lhs[0], define);
            let okNew = self.isNewName(lhs[1], define);
            let v = ref self.bindName(lhs[0], t, define, false);
            let ok = ref self.bindName(lhs[1], "bool", define, false);
            if vName != "_" { ref self.line("{vNew ? "var " : ""}{v} = {ref self.zero(t)};"); }
            if okName != "_" { ref self.line("{okNew ? "var " : ""}{ok} = false;"); }
            var arm = List<str>();
            if vName != "_" { ref arm.push("{v} = x;"); }
            if okName != "_" { ref arm.push("{ok} = true;"); }
            ref self.line("match {xc} \{ {variant}(x) => \{ {arm.join(" ")} \}, _ => \{\} \}");
            ref self.mutated.set(vName, true);
            ref self.mutated.set(okName, true);
            return;
        }
        // v, ok := <-ch
        if rk == goast.E_UNARY && self.text(r) == "<-" && lhs.len() == 2 {
            let ch = self.kid(r, 0);
            let et = gotypes.elem(ref self.ty(ch));
            let tmp = ref self.fresh("recv");
            ref self.line("let {tmp} = {ref self.ex(ch, "")}.recv();");
            let vNew = self.isNewName(lhs[0], define);
            let okNew = self.isNewName(lhs[1], define);
            let vName = self.text(lhs[0]);
            let okName = self.text(lhs[1]);
            if vName != "_" {
                let v = ref self.bindName(lhs[0], et, define, false);
                ref self.line("{vNew ? "{self.letOrVar(vName)} " : ""}{v} = {tmp} ?? {ref self.zero(et)};");
            }
            if okName != "_" {
                let ok = ref self.bindName(lhs[1], "bool", define, false);
                ref self.line("{okNew ? "{self.letOrVar(okName)} " : ""}{ok} = {tmp} != null;");
            }
            return;
        }
        let ct = ref self.ty(r);
        let parts = gotypes.tupleParts(ct);
        let hasErr = parts.len() > 0 && parts[parts.len() - 1] == "error";
        let call = ref self.exKeep(r);
        if hasErr {
            let errNode = lhs[lhs.len() - 1];
            let errName = self.text(errNode);
            let nv = parts.len() - 1;
            var allBlank = true;
            for k in 0..lhs.len() - 1 {
                if self.text(lhs[k]) != "_" { allBlank = false; }
            }
            if allBlank && errName != "_" {
                let eNew = self.isNewName(errNode, define);
                let e = ref self.bindName(errNode, "error", define, true);
                ref self.line("{eNew ? "{self.letOrVar(errName)} " : ""}{e} = {call}.err();");
                return;
            }
            let res = ref self.fresh("res");
            ref self.line("let {res} = {call};");
            if nv == 1 {
                let vName = self.text(lhs[0]);
                if vName != "_" {
                    let vNew = self.isNewName(lhs[0], define);
                    let v = ref self.bindName(lhs[0], parts[0], define, false);
                    ref self.line("{vNew ? "{self.letOrVar(vName)} " : ""}{v} = {res}.or({ref self.zero(parts[0])});");
                }
            } else if nv > 1 {
                var zs = List<str>();
                for k in 0..nv { ref zs.push(ref self.zero(parts[k])); }
                var names = List<str>();
                var allNew = true;
                for k in 0..nv {
                    if !self.isNewName(lhs[k], define) && self.text(lhs[k]) != "_" { allNew = false; }
                    ref names.push(ref self.bindName(lhs[k], parts[k], define, false));
                }
                if allNew {
                    ref self.line("let ({names.join(", ")}) = {res}.or(({zs.join(", ")}));");
                } else {
                    let tv = ref self.fresh("vals");
                    ref self.line("let {tv} = {res}.or(({zs.join(", ")}));");
                    for k in 0..nv {
                        if names[k] != "_" { ref self.line("{names[k]} = {tv}.{k};"); }
                    }
                }
            }
            if errName != "_" {
                let eNew = self.isNewName(errNode, define);
                let e = ref self.bindName(errNode, "error", define, true);
                ref self.line("{eNew ? "{self.letOrVar(errName)} " : ""}{e} = {res}.err();");
            }
            return;
        }
        // plain tuple result
        var names = List<str>();
        var allNew = true;
        for k in 0..lhs.len() {
            let t = k < parts.len() ? parts[k] : "";
            if !self.isNewName(lhs[k], define) && self.text(lhs[k]) != "_" { allNew = false; }
            ref names.push(ref self.bindName(lhs[k], t, define, false));
        }
        if allNew {
            var anyMut = false;
            for l in lhs {
                if self.mutated.has(self.text(l)) { anyMut = true; }
            }
            ref self.line("{anyMut ? "var" : "let"} ({names.join(", ")}) = {call};");
            return;
        }
        let tv = ref self.fresh("vals");
        ref self.line("let {tv} = {call};");
        for k in 0..names.len() {
            if names[k] != "_" { ref self.line("{names[k]} = {tv}.{k};"); }
        }
    }

    fn varDecl(ref self, int s) {
        for sp in self.kids(s) {
            let spn = self.p.tree.nodes[sp];
            let names = spn.text.split(",");
            let tyNode = spn.kids[0];
            let ty = self.typeOfNode(tyNode);
            ref self.comment(spn.doc);
            if spn.kids.len() == 2 && names.len() > 1 {
                // var a, b = f()
                var lhs = List<int>();
                for nm in names { ref lhs.push(ref self.p.tree.add(goast.E_IDENT, nm, spn.line)); }
                ref self.assignMulti(lhs, spn.kids[1], true);
                continue;
            }
            for i, nm in names {
                if nm == "_" { continue; }
                if i + 1 < spn.kids.len() {
                    let v = spn.kids[i + 1];
                    let t = ty != "" ? ty : gotypes.defaultType(ref self.ty(v));
                    let code = ref self.ex(v, t);
                    // a let bound to a value that cannot be nil stays non-null
                    let nullable = self.nilable(t) && (self.mutated.has(nm) || ref self.exprNullable(v));
                    let bi = ref self.declare(nm, t, nullable);
                    if ty != "" {
                        ref self.line("{self.letOrVar(nm)} {nullable ? ref self.btStore(t) : ref self.bt(t)} {bi} = {code};");
                    } else if ref self.needsAnnot(v, ref self.ty(v)) {
                        ref self.line("{self.letOrVar(nm)} {ref self.bt(t)} {bi} = {code};");
                    } else {
                        ref self.line("{self.letOrVar(nm)} {bi} = {code};");
                    }
                } else {
                    let nullable = self.nilable(ty);
                    let bi = ref self.declare(nm, ty, nullable);
                    if self.addressed.has(nm) && self.isStruct(ty) {
                        ref self.line("var {bi} = new {ref self.zero(ty)};");
                        ref self.setLocalType(nm, "*{ty}");
                        continue;
                    }
                    var isTP = false;
                    for tp in self.tparams {
                        if tp == ty { isTP = true; }
                    }
                    if isTP {
                        ref self.line("var {ty} {bi};");
                        continue;
                    }
                    let z = ref self.zero(ty);
                    let bty = ref self.btStore(ty);
                    let selfTyped = (z.endsWith("()") && !z.startsWith("goMake")) || z.endsWith("\{\}") || z == "\"\"" || z == "false" || (z == "0" && bty == "int");
                    if selfTyped {
                        ref self.line("{self.letOrVar(nm)} {bi} = {z};");
                    } else {
                        ref self.line("{self.letOrVar(nm)} {bty} {bi} = {z};");
                    }
                }
            }
        }
    }

    fn ret(ref self, int s) {
        if self.inTrap {
            ref self.trapReturn(s);
            return;
        }
        let vals = self.kids(s);
        if vals.len() == 0 && self.resNames.len() > 0 && self.resNames[0] != "" {
            ref self.bareReturn();
            return;
        }
        let results = self.results;
        let rk = self.resKind;
        if vals.len() == 0 {
            ref self.line("return;");
            return;
        }
        if rk == "void" {
            ref self.line("return;");
            return;
        }
        ref self.retValues(s, vals, results, rk);
    }

    // bareReturn returns the named results.
    fn bareReturn(ref self) {
        let results = self.results;
        var names = List<str>();
        var errName = "";
        for i, nm in self.resNames {
            if i == self.results.len() - 1 && results[i] == "error" {
                errName = nm;
            } else {
                ref names.push(gotypes.safeName(nm));
            }
        }
        let v = names.len() == 1 ? names[0] : "({names.join(", ")})";
        if errName != "" {
            ref self.line("if {gotypes.safeName(errName)} != null \{ return {gotypes.safeName(errName)}; \}");
        }
        if names.len() == 0 {
            ref self.line("return;");
        } else {
            ref self.line("return {v};");
        }
    }

    fn retValues(ref self, int s, view List<int> vals, view List<str> results, view str rk) {
        if rk == "value" {
            if self.kind(vals[0]) == goast.E_FUNCLIT {
                var caps = List<str>();
                var bound = List<str>();
                for q in self.kids(self.kid(self.kid(vals[0], 0), 0)) { ref bound.push(self.text(q)); }
                self.freeVars(self.kid(vals[0], 1), bound, ref caps);
                if caps.len() > 0 { ref self.note("a returned closure captures {caps.join(", ")}: a Bismuth lambda cannot outlive what it captures; rewrite it as a struct with a method"); }
            }
            ref self.line("return {ref self.ex(vals[0], results[0])};");
            return;
        }
        if rk == "tuple" {
            if vals.len() == 1 {
                ref self.line("return {ref self.ex(vals[0], "")};");
                return;
            }
            var parts = List<str>();
            for i, v in vals { ref parts.push(ref self.ex(v, results[i])); }
            ref self.line("return ({parts.join(", ")});");
            return;
        }
        // result kinds: the last value is the error
        if vals.len() == 1 && rk == "voidres" && self.kind(vals[0]) == goast.E_CALL && ref self.errOnlyCall(vals[0]) {
            ref self.line("return {ref self.exKeep(vals[0])};");
            return;
        }
        if vals.len() == 1 && vals.len() < self.results.len() {
            // return f() passing a whole result through
            let ct = ref self.ty(vals[0]);
            if gotypes.tupleParts(ct).len() == self.results.len() {
                ref self.line("return {ref self.exKeep(vals[0])};");
                return;
            }
        }
        let errV = vals[vals.len() - 1];
        let isNil = self.kind(errV) == goast.E_IDENT && self.text(errV) == "nil";
        let valIsStr = rk == "res" && self.isStringT(results[0]);
        if isNil {
            if rk == "voidres" {
                ref self.line("return;");
                return;
            }
            if rk == "res" {
                let v = ref self.ex(vals[0], results[0]);
                if valIsStr {
                    ref self.line("return .Ok({v});");
                } else {
                    ref self.line("return {v};");
                }
                return;
            }
            var parts = List<str>();
            for i in 0..vals.len() - 1 { ref parts.push(ref self.ex(vals[i], results[i])); }
            ref self.line("return ({parts.join(", ")});");
            return;
        }
        var e = ref self.ex(errV, "error");
        let errNullable = ref self.exprNullable(errV);
        if errNullable {
            // return v, err where err may be nil
            let tmp = ref self.fresh("e");
            ref self.line("let {tmp} = {e};");
            ref self.line("if {tmp} != null \{ return {valIsStr || rk == "voidres" ? ".Err({tmp})" : tmp}; \}");
            if rk == "voidres" {
                ref self.line("return;");
            } else if rk == "res" {
                let v = ref self.ex(vals[0], results[0]);
                ref self.line("return {valIsStr ? ".Ok({v})" : v};");
            } else {
                var parts = List<str>();
                for i in 0..vals.len() - 1 { ref parts.push(ref self.ex(vals[i], results[i])); }
                ref self.line("return ({parts.join(", ")});");
            }
            return;
        }
        if valIsStr {
            ref self.line("return .Err({e});");
            return;
        }
        ref self.line("return {e};");
    }

    fn block(ref self, int b) {
        ref self.push();
        let savedN = self.narrowed.len();
        self.ind += 1;
        ref self.stmts(self.kids(b));
        self.ind -= 1;
        while self.narrowed.len() > savedN { ref self.narrowed.pop(); }
        ref self.pop();
    }

    fn condNarrows(view self, int cond) : str {
        if self.kind(cond) == goast.E_BINARY && self.text(cond) == "!=" && self.text(self.kid(cond, 1)) == "nil" && self.kind(self.kid(cond, 0)) == goast.E_IDENT {
            return self.text(self.kid(cond, 0));
        }
        if self.kind(cond) == goast.E_BINARY && self.text(cond) == "&&" { return self.condNarrows(self.kid(cond, 0)); }
        ""
    }

    fn ifStmt(ref self, int s, bool isElse) {
        let init = self.kid(s, 0);
        let cond = self.kid(s, 1);
        let body = self.kid(s, 2);
        let els = self.kid(s, 3);
        var wrapped = false;
        var isElseWrap = false;
        if init >= 0 {
            // if err := f(); err != nil { ... } -> match or ?
            if ref self.ifErrMatch(s) { return; }
            if isElse || (self.kind(init) == goast.S_ASSIGN && self.text(init) == ":=") {
                isElseWrap = true;
                ref self.line("\{");
                self.ind += 1;
            }
            ref self.push();
            wrapped = true;
            ref self.stmt(init);
        }
        let c = ref self.ex(cond, "bool");
        let kw = "if {c} \{";
        ref self.line(kw);
        let nn = self.condNarrows(cond);
        if nn != "" { ref self.narrowed.push(nn); }
        ref self.block(body);
        if nn != "" { ref self.narrowed.pop(); }
        if els >= 0 {
            if self.kind(els) == goast.S_IF && self.kid(els, 0) < 0 {
                ref self.lineAppendElseIf(els);
            } else if self.kind(els) == goast.S_IF {
                ref self.line("\} else \{");
                self.ind += 1;
                ref self.ifStmt(els, false);
                self.ind -= 1;
                ref self.line("\}");
            } else {
                ref self.line("\} else \{");
                ref self.block(els);
                ref self.line("\}");
            }
        } else {
            ref self.line("\}");
        }
        if wrapped {
            ref self.pop();
            if isElseWrap {
                self.ind -= 1;
                ref self.line("\}");
            }
        }
    }

    fn lineAppendElseIf(ref self, int els) {
        let cond = self.kid(els, 1);
        let c = ref self.ex(cond, "bool");
        ref self.line("\} else if {c} \{");
        let nn = self.condNarrows(cond);
        if nn != "" { ref self.narrowed.push(nn); }
        ref self.block(self.kid(els, 2));
        if nn != "" { ref self.narrowed.pop(); }
        let e2 = self.kid(els, 3);
        if e2 < 0 {
            ref self.line("\}");
            return;
        }
        if self.kind(e2) == goast.S_IF && self.kid(e2, 0) < 0 {
            ref self.lineAppendElseIf(e2);
            return;
        }
        ref self.line("\} else \{");
        if self.kind(e2) == goast.S_IF {
            self.ind += 1;
            ref self.ifStmt(e2, false);
            self.ind -= 1;
        } else {
            ref self.block(e2);
        }
        ref self.line("\}");
    }

    // ifErrMatch handles `if [v,] err := f(); err != nil { A } [else { B }]`.
    fn ifErrMatch(ref self, int s) : bool {
        let init = self.kid(s, 0);
        let cond = self.kid(s, 1);
        if self.kind(init) != goast.S_ASSIGN || self.text(init) != ":=" { return false; }
        let lhs = self.kids(self.kid(init, 0));
        let rhs = self.kids(self.kid(init, 1));
        if rhs.len() != 1 || self.kind(rhs[0]) != goast.E_CALL { return false; }
        let callee = self.kid(rhs[0], 0);
        if self.kind(callee) == goast.E_IDENT && self.text(callee) == "recover" { return false; }
        let ct = ref self.ty(rhs[0]);
        let parts = gotypes.tupleParts(ct);
        if parts.len() == 0 || parts[parts.len() - 1] != "error" || parts.len() != lhs.len() || parts.len() > 2 { return false; }
        let errName = self.text(lhs[lhs.len() - 1]);
        if !(self.kind(cond) == goast.E_BINARY && (self.text(cond) == "!=" || self.text(cond) == "==") && self.text(self.kid(cond, 0)) == errName && self.text(self.kid(cond, 1)) == "nil") { return false; }
        let isErr = self.text(cond) == "!=";
        let body = self.kid(s, 2);
        let els = self.kid(s, 3);
        let errArm = isErr ? body : els;
        let okArm = isErr ? els : body;
        let call = ref self.exKeep(rhs[0]);
        // if err := f(); err != nil { return err } -> f()?
        if isErr && els < 0 && lhs.len() == 1 && ref self.isErrReturn(ref self.synthIf(cond, body), errName) {
            ref self.line("{call}?;");
            return true;
        }
        ref self.line("match {call} \{");
        self.ind += 1;
        for arm in 0..2 {
            let wantOk = (arm == 0) != isErr;
            let a = wantOk ? okArm : errArm;
            if a < 0 { continue; }
            ref self.push();
            var head = "";
            if wantOk {
                var bind = "_";
                if lhs.len() == 2 && self.text(lhs[0]) != "_" { bind = ref self.declare(self.text(lhs[0]), parts[0], false); }
                head = "Ok({bind})";
            } else {
                head = "Err({ref self.declare(errName, "error", false)})";
            }
            ref self.line("{head} => \{");
            if self.kind(a) == goast.S_BLOCK {
                ref self.block(a);
            } else {
                self.ind += 1;
                ref self.stmt(a);
                self.ind -= 1;
            }
            ref self.line("\},");
            ref self.pop();
        }
        if okArm < 0 || errArm < 0 { ref self.line("_ => \{\},"); }
        self.ind -= 1;
        ref self.line("\}");
        true
    }

    fn synthIf(ref self, int cond, int body) : int {
        let n = ref self.p.tree.add(goast.S_IF, "", 0);
        ref self.p.tree.nodes[n].kids.push(-1);
        ref self.p.tree.nodes[n].kids.push(cond);
        ref self.p.tree.nodes[n].kids.push(body);
        ref self.p.tree.nodes[n].kids.push(-1);
        n
    }

    // ---- loops ----

    fn loopBody(ref self, int body, view LoopCtx lc) {
        ref self.loops.push(lc);
        ref self.push();
        let savedN = self.narrowed.len();
        self.ind += 1;
        if lc.contFlag != "" { ref self.line("{lc.contFlag} = false;"); }
        ref self.stmts(self.kids(body));
        if lc.post != "" { ref self.line(lc.post); }
        self.ind -= 1;
        while self.narrowed.len() > savedN { ref self.narrowed.pop(); }
        ref self.pop();
        ref self.loops.pop();
    }

    // labelFlags declares the flags a labeled loop needs when an inner loop
    // breaks or continues it.
    fn labelFlags(ref self, int body, view str label, ref LoopCtx lc) {
        if label == "" { return; }
        if self.usesLabel(body, label, true, 0) {
            lc.brkFlag = "{gotypes.lowerFirst(label)}Break";
            ref self.line("var {lc.brkFlag} = false;");
        }
        if self.usesLabel(body, label, false, 0) {
            lc.contFlag = "{gotypes.lowerFirst(label)}Continue";
            ref self.line("var {lc.contFlag} = false;");
        }
    }

    fn usesLabel(view self, int n, view str label, bool brk, int depth) : bool {
        if n < 0 { return false; }
        let k = self.kind(n);
        if (k == goast.S_BREAK && brk) || (k == goast.S_CONTINUE && !brk) {
            return self.text(n) == label && depth > 0;
        }
        var d = depth;
        if k == goast.S_FOR || k == goast.S_RANGE || k == goast.S_SELECT { d += 1; }
        if k == goast.E_FUNCLIT { return false; }
        for c in self.kids(n) {
            if self.usesLabel(c, label, brk, d) { return true; }
        }
        false
    }

    fn afterInnerLoop(ref self) {
        // an inner loop ended: pass on labeled breaks/continues
        var k = self.loops.len() - 1;
        while k >= 0 {
            let lc = self.loops[k];
            if lc.brkFlag != "" { ref self.line("if {lc.brkFlag} \{ break; \}"); }
            if lc.contFlag != "" {
                if k == self.loops.len() - 1 {
                    ref self.line("if {lc.contFlag} \{ continue; \}");
                } else {
                    ref self.line("if {lc.contFlag} \{ break; \}");
                }
            }
            k -= 1;
        }
    }

    fn breakStmt(ref self, view str label, bool brk) {
        let kw = brk ? "break" : "continue";
        if label == "" && !brk && self.loops.len() > 0 && self.loops[self.loops.len() - 1].isSwitch {
            // continue inside a select: leave the select loop, then continue
            ref self.line("{self.loops[self.loops.len() - 1].contFlag} = true;");
            ref self.line("break;");
            return;
        }
        if label == "" {
            if !brk && self.loops.len() > 0 {
                let lc = self.loops[self.loops.len() - 1];
                if lc.post != "" {
                    ref self.line(lc.post);
                }
            }
            ref self.line("{kw};");
            return;
        }
        // the innermost loop with this label
        var k = self.loops.len() - 1;
        while k >= 0 && self.loops[k].label != label { k -= 1; }
        if k == self.loops.len() - 1 {
            if !brk && self.loops[k].post != "" { ref self.line(self.loops[k].post); }
            ref self.line("{kw};");
            return;
        }
        if k < 0 {
            ref self.line("{kw};");
            return;
        }
        let lc = self.loops[k];
        if brk {
            ref self.line("{lc.brkFlag} = true;");
        } else {
            ref self.line("{lc.contFlag} = true;");
        }
        ref self.line("break;");
    }

    fn hasPlainContinue(view self, int n) : bool {
        if n < 0 { return false; }
        let k = self.kind(n);
        if k == goast.S_CONTINUE && self.text(n) == "" { return true; }
        if k == goast.S_FOR || k == goast.S_RANGE || k == goast.E_FUNCLIT || k == goast.S_SELECT { return false; }
        for c in self.kids(n) {
            if self.hasPlainContinue(c) { return true; }
        }
        false
    }

    // selectStmt turns select into a loop over the cases that tries each
    // channel without blocking (tryRecv/trySend) and yields between rounds;
    // a default case ends the first round. One case and a default without
    // a break become a plain if/else.
    fn selectStmt(ref self, int s) {
        let cases = self.kids(s);
        let inLoop = self.loops.len() > 0;
        var hasDefault = false;
        var needCont = false;
        var anyBreak = false;
        for c in cases {
            if self.kid(c, 0) < 0 { hasDefault = true; }
            if self.hasPlainContinue(c) { needCont = true; }
            if self.hasBreak(c) { anyBreak = true; }
        }
        if hasDefault && cases.len() == 2 && !anyBreak {
            let c = self.kid(cases[0], 0) < 0 ? cases[1] : cases[0];
            let d = c == cases[0] ? cases[1] : cases[0];
            ref self.push();
            ref self.selectHead(c);
            ref self.caseBodyLoop(c);
            ref self.pop();
            ref self.line("\} else \{");
            ref self.push();
            ref self.caseBodyLoop(d);
            ref self.pop();
            ref self.line("\}");
            return;
        }
        var lc = LoopCtx { isSwitch: true };
        if needCont && inLoop {
            lc.contFlag = ref self.fresh("selectContinue");
            ref self.line("var {lc.contFlag} = false;");
        }
        ref self.loops.push(lc);
        ref self.line("loop \{");
        self.ind += 1;
        var defaultCase = -1;
        for c in cases {
            if self.kid(c, 0) < 0 {
                defaultCase = c;
                continue;
            }
            ref self.push();
            ref self.selectHead(c);
            ref self.caseBodyLoop(c);
            if !self.caseEndsFlow(c) {
                self.ind += 1;
                ref self.line("break;");
                self.ind -= 1;
            }
            ref self.line("\}");
            ref self.pop();
        }
        if defaultCase >= 0 {
            ref self.push();
            ref self.caseBodyLoop(defaultCase);
            ref self.pop();
            if !self.caseEndsFlow(defaultCase) { ref self.line("break;"); }
        } else {
            ref self.line("yieldNow();");
        }
        self.ind -= 1;
        ref self.line("\}");
        ref self.loops.pop();
        if lc.contFlag != "" {
            var post = "";
            if self.loops.len() > 0 { post = self.loops[self.loops.len() - 1].post; }
            ref self.line("if {lc.contFlag} \{ {post == "" ? "" : "{post} "}continue; \}");
        }
        if inLoop { ref self.afterInnerLoop(); }
    }

    // selectHead opens a select case: `if ch.trySend(v) {`, or a tryRecv
    // and `if r != null || ch.isClosed() {` with the case's bindings.
    fn selectHead(ref self, int c) {
        let comm = self.kid(c, 0);
        let ck = self.kind(comm);
        if ck == goast.S_SEND {
            let ch = self.kid(comm, 0);
            let et = gotypes.elem(self.under(ref self.ty(ch)));
            ref self.line("if {ref self.ex(ch, "")}.trySend({ref self.ex(self.kid(comm, 1), et)}) \{");
            return;
        }
        var recv = -1;
        var lhs = List<int>();
        var define = false;
        if ck == goast.S_EXPR {
            recv = self.kid(comm, 0);
        } else if ck == goast.S_ASSIGN {
            lhs = self.kids(self.kid(comm, 0));
            recv = self.kids(self.kid(comm, 1))[0];
            define = self.text(comm) == ":=";
        }
        let ch = self.kid(recv, 0);
        let et = gotypes.elem(self.under(ref self.ty(ch)));
        let chs = ref self.ex(ch, "");
        let r = ref self.fresh("recv");
        ref self.line("let {r} = {chs}.tryRecv();");
        ref self.line("if {r} != null || {chs}.isClosed() \{");
        self.ind += 1;
        if lhs.len() >= 1 && self.text(lhs[0]) != "_" {
            let isNew = self.isNewName(lhs[0], define);
            let v = ref self.bindName(lhs[0], et, define, false);
            ref self.line("{isNew ? "let " : ""}{v} = {r} ?? {ref self.zero(et)};");
        }
        if lhs.len() == 2 && self.text(lhs[1]) != "_" {
            let isNew = self.isNewName(lhs[1], define);
            let ok = ref self.bindName(lhs[1], "bool", define, false);
            ref self.line("{isNew ? "let " : ""}{ok} = {r} != null;");
        }
        self.ind -= 1;
    }

    // caseEndsFlow: a select case whose last statement leaves it.
    fn caseEndsFlow(view self, int c) : bool {
        let ks = self.kids(c);
        if ks.len() < 2 { return false; }
        let k = self.kind(ks[ks.len() - 1]);
        k == goast.S_BREAK || k == goast.S_CONTINUE || k == goast.S_RETURN
    }

    // caseBodyLoop emits a select case's statements one level in.
    fn caseBodyLoop(ref self, int c) {
        let ks = self.kids(c);
        var body = List<int>();
        var k = 1;
        while k < ks.len() {
            ref body.push(ks[k]);
            k += 1;
        }
        self.ind += 1;
        ref self.stmts(body);
        self.ind -= 1;
    }

    fn forStmt(ref self, int s, view str label) {
        let init = self.kid(s, 0);
        let cond = self.kid(s, 1);
        let post = self.kid(s, 2);
        let body = self.kid(s, 3);
        var lc = LoopCtx { label: label };
        let inLoop = self.loops.len() > 0;
        // counting loop -> range
        let r = ref self.rangeForm(init, cond, post, body);
        if r != "" {
            ref self.push();
            let v = self.text(self.kid(self.kid(init, 0), 0));
            let bi = ref self.declare(v, "int", false);
            ref self.labelFlags(body, label, ref lc);
            ref self.line("for {bi} in {r} \{");
            ref self.loopBody(body, lc);
            ref self.line("\}");
            ref self.pop();
            if inLoop { ref self.afterInnerLoop(); }
            return;
        }
        ref self.push();
        if init >= 0 { ref self.stmt(init); }
        ref self.labelFlags(body, label, ref lc);
        let nn = cond >= 0 ? self.condNarrows(cond) : "";
        if nn != "" { ref self.narrowed.push(nn); }
        if post >= 0 {
            // the post statement runs at the end of the body and before each continue
            let saved = self.out;
            let savedInd = self.ind;
            self.out = StrBuf.new();
            self.ind = 0;
            ref self.stmt(post);
            lc.post = self.out.str().trim().replace("\n", " ");
            self.out = saved;
            self.ind = savedInd;
        }
        if cond < 0 {
            ref self.line("loop \{");
        } else {
            if nn != "" { ref self.narrowed.pop(); }
            ref self.line("while {ref self.ex(cond, "bool")} \{");
            if nn != "" { ref self.narrowed.push(nn); }
        }
        ref self.loopBody(body, lc);
        if nn != "" { ref self.narrowed.pop(); }
        ref self.line("\}");
        ref self.pop();
        if inLoop { ref self.afterInnerLoop(); }
    }

    // rangeForm turns `for i := a; i < b; i++` into "a..b" when the body
    // leaves i and b alone.
    fn rangeForm(ref self, int init, int cond, int post, int body) : str {
        if init < 0 || cond < 0 || post < 0 { return ""; }
        if self.kind(init) != goast.S_ASSIGN || self.text(init) != ":=" { return ""; }
        let il = self.kids(self.kid(init, 0));
        let ir = self.kids(self.kid(init, 1));
        if il.len() != 1 || ir.len() != 1 { return ""; }
        let v = self.text(il[0]);
        let it = ref self.ty(ir[0]);
        if !(it == "untyped int" || it == "int") { return ""; }
        // post: i++ or i += 1
        var up = false;
        if self.kind(post) == goast.S_INCDEC && self.text(self.kid(post, 0)) == v {
            up = self.text(post) == "++";
            if !up { return ""; }
        } else {
            return "";
        }
        if self.kind(cond) != goast.E_BINARY { return ""; }
        let cop = self.text(cond);
        if self.text(self.kid(cond, 0)) != v || self.kind(self.kid(cond, 0)) != goast.E_IDENT { return ""; }
        if cop != "<" && cop != "<=" { return ""; }
        let bound = self.kid(cond, 1);
        // the body must not change i or what the bound reads
        if self.assignsName(body, v) { return ""; }
        var names = List<str>();
        self.identsOf(bound, ref names);
        for nm in names {
            if self.assignsName(body, nm) { return ""; }
        }
        if self.hasCall(bound) { return ""; }
        let a = ref self.ex(ir[0], "int");
        let b = ref self.ex(bound, "int");
        if cop == "<" { return "{a}..{b}"; }
        "{a}..={b}"
    }

    fn hasCall(view self, int n) : bool {
        if n < 0 { return false; }
        if self.kind(n) == goast.E_CALL {
            let f = self.kid(n, 0);
            if self.kind(f) == goast.E_IDENT && self.text(f) == "len" { return false; }
            return true;
        }
        for c in self.kids(n) {
            if self.hasCall(c) { return true; }
        }
        false
    }

    fn identsOf(view self, int n, ref List<str> out) {
        if n < 0 { return; }
        if self.kind(n) == goast.E_IDENT { ref out.push(self.text(n)); }
        for c in self.kids(n) { self.identsOf(c, ref out); }
    }

    // assignsName: does the subtree assign (or append to, or change) name?
    fn assignsName(view self, int n, view str name) : bool {
        if n < 0 { return false; }
        let k = self.kind(n);
        if k == goast.S_ASSIGN {
            for l in self.kids(self.kid(n, 0)) {
                if self.lhsRoot(l) == name && self.text(n) != ":=" { return true; }
            }
        }
        if k == goast.S_INCDEC && self.lhsRoot(self.kid(n, 0)) == name { return true; }
        if k == goast.E_UNARY && self.text(n) == "&" && self.lhsRoot(self.kid(n, 0)) == name { return true; }
        if k == goast.E_CALL {
            let f = self.kid(n, 0);
            if self.kind(f) == goast.E_IDENT && (self.text(f) == "delete" || self.text(f) == "copy") && self.lhsRoot(self.kid(n, 1)) == name { return true; }
        }
        for c in self.kids(n) {
            if self.assignsName(c, name) { return true; }
        }
        false
    }

    fn rangeStmt(ref self, int s, view str label) {
        let key = self.kid(s, 0);
        let val = self.kid(s, 1);
        let x = self.kid(s, 2);
        let body = self.kid(s, 3);
        let define = self.text(s) == ":=";
        let xt = ref self.ty(x);
        let u = self.under(xt);
        var lc = LoopCtx { label: label };
        let inLoop = self.loops.len() > 0;
        let kn = key >= 0 ? self.text(key) : "_";
        let vn = val >= 0 ? self.text(val) : "_";
        ref self.push();
        ref self.labelFlags(body, label, ref lc);
        let xs = ref self.ex(x, "");
        var head = "";
        if gotypes.isIntegerName(u) {
            let k = kn == "_" ? "_" : ref self.declare(kn, "int", false);
            head = "for {k} in 0..{xs}";
        } else if gotypes.isMap(u) {
            let kt = gotypes.mapKey(u);
            let vt = gotypes.mapVal(u);
            if vn == "_" {
                let k = kn == "_" ? "_" : ref self.declare(kn, kt, false);
                head = "for {k} in {xs}.keys()";
            } else {
                let k = kn == "_" ? "_" : ref self.declare(kn, kt, false);
                let v = ref self.declare(vn, vt, false);
                head = "for {k}, {v} in {xs}";
            }
        } else if gotypes.isStringName(u) {
            if kn == "_" || vn == "_" && kn == "_" {
                let v = vn == "_" ? "_" : ref self.declare(vn, "rune", false);
                head = "for {v} in {xs}.chars()";
            } else if vn == "_" {
                let k = ref self.declare(kn, "int", false);
                head = "for {k} in 0..{xs}.len()";
            } else {
                ref self.note("range over a string with both index and rune: the index counts runes, not bytes");
                let k = ref self.declare(kn, "int", false);
                let v = ref self.declare(vn, "rune", false);
                ref self.use("goRunes");
                head = "for {k}, {v} in goRunes({xs})";
            }
        } else if gotypes.isChan(u) {
            let et = gotypes.elem(u);
            let v = kn == "_" ? "_" : ref self.declare(kn, et, false);
            head = "for {v} in {xs}";
        } else {
            let et = gotypes.elem(u);
            var src = xs;
            if self.kind(x) == goast.E_SLICE {
                // range over xs[a:b] needs no copy
                if src.endsWith(".toList()") { src = src.sub(0, src.len() - 9); }
            }
            if vn == "_" {
                let k = kn == "_" ? "_" : ref self.declare(kn, "int", false);
                head = "for {k} in 0..{src}.len()";
            } else if kn == "_" {
                let v = ref self.declare(vn, et, false);
                head = "for {v} in {src}";
            } else {
                let k = ref self.declare(kn, "int", false);
                let v = ref self.declare(vn, et, false);
                head = "for {k}, {v} in {src}";
            }
        }
        if !define && (kn != "_" || vn != "_") {
            ref self.note("range with = (assigning existing variables) declares new loop variables");
        }
        ref self.line("{head} \{");
        ref self.loopBody(body, lc);
        ref self.line("\}");
        ref self.pop();
        if inLoop { ref self.afterInnerLoop(); }
    }

    // ---- switch ----

    fn isConstExpr(ref self, int n) : bool {
        let k = self.kind(n);
        if k == goast.E_INT || k == goast.E_STR || k == goast.E_CHAR || k == goast.E_FLOAT { return true; }
        if k == goast.E_UNARY && self.text(n) == "-" { return ref self.isConstExpr(self.kid(n, 0)); }
        if k == goast.E_IDENT {
            let nm = self.text(n);
            if nm == "true" || nm == "false" { return true; }
            if self.lookup(nm) != null { return false; }
            return self.p.constIdx.has("{self.pkg}.{nm}");
        }
        if k == goast.E_SEL {
            let x = self.kid(n, 0);
            if self.kind(x) == goast.E_IDENT && self.lookup(self.text(x)) == null {
                let pk = self.fc.aliases.get(self.text(x));
                if pk != null { return self.p.constIdx.has("{pk}.{self.text(n)}"); }
            }
        }
        false
    }

    fn hasBreak(view self, int n) : bool {
        if n < 0 { return false; }
        let k = self.kind(n);
        if k == goast.S_BREAK && self.text(n) == "" { return true; }
        if k == goast.S_FOR || k == goast.S_RANGE || k == goast.S_SWITCH || k == goast.S_TYPESWITCH || k == goast.S_SELECT || k == goast.E_FUNCLIT { return false; }
        for c in self.kids(n) {
            if self.hasBreak(c) { return true; }
        }
        false
    }

    fn caseBody(ref self, int c) {
        let ks = self.kids(c);
        var body = List<int>();
        var k = 1;
        while k < ks.len() {
            // a trailing plain break ends the case anyway
            let isLastBreak = k == ks.len() - 1 && self.kind(ks[k]) == goast.S_BREAK && self.text(ks[k]) == "";
            if !isLastBreak { ref body.push(ks[k]); }
            k += 1;
        }
        for b in body {
            if self.hasBreak(b) { ref self.note("break inside a switch case leaves the enclosing loop in Bismuth: review"); }
        }
        ref self.push();
        self.ind += 1;
        ref self.stmts(body);
        self.ind -= 1;
        ref self.pop();
    }

    fn switchStmt(ref self, int s) {
        let init = self.kid(s, 0);
        let tag = self.kid(s, 1);
        let cases = self.kids(s);
        var wrapped = false;
        if init >= 0 {
            ref self.line("\{");
            self.ind += 1;
            ref self.push();
            wrapped = true;
            ref self.stmt(init);
        }
        var allConst = tag >= 0;
        var k = 2;
        while k < cases.len() {
            for e in self.kids(self.kid(cases[k], 0)) {
                if !ref self.isConstExpr(e) { allConst = false; }
            }
            k += 1;
        }
        let tt = tag >= 0 ? ref self.ty(tag) : "";
        if allConst && !self.isFloatT(tt) {
            ref self.line("match {ref self.ex(tag, "")} \{");
            self.ind += 1;
            var hasDefault = false;
            k = 2;
            var defaultCase = -1;
            while k < cases.len() {
                let c = cases[k];
                if self.text(c) == "default" {
                    defaultCase = c;
                    k += 1;
                    continue;
                }
                var pats = List<str>();
                for e in self.kids(self.kid(c, 0)) { ref pats.push(ref self.ex(e, tt)); }
                ref self.line("{pats.join(" | ")} => \{");
                ref self.caseBody(c);
                ref self.line("\},");
                k += 1;
            }
            if defaultCase >= 0 {
                ref self.line("_ => \{");
                ref self.caseBody(defaultCase);
                ref self.line("\},");
            } else {
                ref self.line("_ => \{\},");
            }
            self.ind -= 1;
            ref self.line("\}");
        } else {
            var subj = "";
            if tag >= 0 {
                subj = ref self.ex(tag, "");
                if self.kind(tag) != goast.E_IDENT {
                    let t = ref self.fresh("sw");
                    ref self.line("let {t} = {subj};");
                    subj = t;
                }
            }
            var first = true;
            var defaultCase = -1;
            k = 2;
            while k < cases.len() {
                let c = cases[k];
                if self.text(c) == "default" {
                    defaultCase = c;
                    k += 1;
                    continue;
                }
                var conds = List<str>();
                for e in self.kids(self.kid(c, 0)) {
                    if tag >= 0 {
                        ref conds.push("{subj} == {ref self.ex(e, tt)}");
                    } else {
                        let ce = ref self.ex(e, "bool");
                        ref conds.push(self.kind(e) == goast.E_BINARY && self.text(e) == "||" && self.kids(self.kid(c, 0)).len() > 1 ? "({ce})" : ce);
                    }
                }
                let cond = conds.join(" || ");
                if first {
                    ref self.line("if {cond} \{");
                } else {
                    ref self.line("\} else if {cond} \{");
                }
                first = false;
                ref self.caseBody(c);
                k += 1;
            }
            if defaultCase >= 0 {
                if first {
                    ref self.line("\{");
                } else {
                    ref self.line("\} else \{");
                }
                ref self.caseBody(defaultCase);
                ref self.line("\}");
            } else if !first {
                ref self.line("\}");
            }
        }
        if wrapped {
            ref self.pop();
            self.ind -= 1;
            ref self.line("\}");
        }
    }

    fn typeSwitch(ref self, int s) {
        let bind = self.text(s);
        let init = self.kid(s, 0);
        let x = self.kid(s, 1);
        let cases = self.kids(s);
        if init >= 0 { ref self.stmt(init); }
        let xt = ref self.ty(x);
        if !self.isIface(xt) {
            ref self.note("type switch over a value that is not a closed-world interface is not supported");
            ref self.line("todo(); // type switch");
            return;
        }
        ref self.line("match {ref self.ex(x, "")} \{");
        self.ind += 1;
        var k = 2;
        var defaultCase = -1;
        var covered = 0;
        let ii = self.typeInfoOf(xt);
        while k < cases.len() {
            let c = cases[k];
            if self.text(c) == "default" {
                defaultCase = c;
                k += 1;
                continue;
            }
            let types = self.kids(self.kid(c, 0));
            for tn in types {
                let t = self.typeOfNode(tn);
                if t == "nil" || self.text(tn) == "nil" { continue; }
                let variant = gotypes.upperFirst(gotypes.baseName(gotypes.isPtr(t) ? gotypes.elem(t) : t));
                ref self.push();
                var b = "_";
                if bind != "" && types.len() == 1 { b = ref self.declare(bind, t, false); }
                ref self.line("{variant}({b}) => \{");
                ref self.caseBody(c);
                ref self.line("\},");
                ref self.pop();
                covered += 1;
            }
            k += 1;
        }
        let total = ii >= 0 ? self.p.types[ii].implementors.len() : 0;
        if defaultCase >= 0 {
            ref self.line("_ => \{");
            ref self.caseBody(defaultCase);
            ref self.line("\},");
        } else if covered < total {
            ref self.line("_ => \{\},");
        }
        self.ind -= 1;
        ref self.line("\}");
    }

    // ---- go and defer ----

    fn goStmt(ref self, int s) {
        let call = self.kid(s, 0);
        let f = self.kid(call, 0);
        if self.kind(f) == goast.E_FUNCLIT {
            // lift the closure into a function taking what it captures
            let name = ref self.fresh("goroutine");
            let lit = f;
            let sig = self.kid(lit, 0);
            let body = self.kid(lit, 1);
            var captured = List<str>();
            var params = List<str>();
            for q in self.kids(self.kid(sig, 0)) { ref params.push(self.text(q)); }
            self.freeVars(body, params, ref captured);
            var decl = List<str>();
            var args = List<str>();
            for cv in captured {
                let l = self.lookup(cv);
                if l == null { continue; }
                ref decl.push("{ref self.bt(l.ty)} {l.bi}");
                ref args.push(l.bi);
            }
            var cargs = List<int>();
            var k = 1;
            for a in self.kids(call) {
                if k > 1 { ref cargs.push(a); }
                k += 1;
            }
            // emit the lifted function
            let saved = self.out;
            let savedInd = self.ind;
            let savedScopes = self.scopes;
            let savedRes = self.resKind;
            self.out = StrBuf.new();
            self.ind = 0;
            self.scopes = List<Map<str, Local>>();
            ref self.push();
            for cv in captured {
                let l = savedScopes.len() > 0 ? self.lookupIn(savedScopes, cv) : null;
                if l != null { ref self.declare(cv, l.ty, false); }
            }
            var ps = List<str>();
            for q in self.kids(self.kid(sig, 0)) {
                let qt = self.typeOfNode(self.kid(q, 0));
                let nm = ref self.declare(self.text(q), qt, false);
                ref ps.push("{ref self.bt(qt)} {nm}");
            }
            for d in decl { ref ps.insert(ps.len(), d); }
            var all = List<str>();
            for d in decl { ref all.push(d); }
            for q in ps {
                var dup = false;
                for d in decl {
                    if d == q { dup = true; }
                }
                if !dup { ref all.push(q); }
            }
            ref self.line("fn {name}({all.join(", ")}) \{");
            self.resKind = "void";
            self.ind = 1;
            ref self.stmts(self.kids(body));
            self.ind = 0;
            ref self.line("\}");
            ref self.lifted.push(self.out.str());
            self.out = saved;
            self.ind = savedInd;
            self.scopes = savedScopes;
            self.resKind = savedRes;
            var allArgs = List<str>();
            for a in args { ref allArgs.push(a); }
            for a in cargs { ref allArgs.push(ref self.ex(a, "")); }
            ref self.line("(spawn {name}({allArgs.join(", ")})).detach();");
            return;
        }
        let code = ref self.ex(call, "");
        let c = code.startsWith("ref ") ? code.sub(4, code.len()) : code;
        ref self.line("(spawn {c}).detach();");
    }

    fn lookupIn(view self, view List<Map<str, Local>> scopes, view str name) : Local? {
        var k = scopes.len() - 1;
        while k >= 0 {
            let l = scopes[k].get(name);
            if l != null { return l; }
            k -= 1;
        }
        null
    }

    fn freeVars(view self, int n, view List<str> bound, ref List<str> out) {
        if n < 0 { return; }
        if self.kind(n) == goast.E_IDENT {
            let nm = self.text(n);
            for b in bound {
                if b == nm { return; }
            }
            if self.lookup(nm) != null {
                for o in out {
                    if o == nm { return; }
                }
                ref out.push(nm);
            }
            return;
        }
        if self.kind(n) == goast.E_SEL {
            self.freeVars(self.kid(n, 0), bound, ref out);
            return;
        }
        for c in self.kids(n) { self.freeVars(c, bound, ref out); }
    }

    fn hasRecover(view self, int n) : bool {
        if n < 0 { return false; }
        if self.kind(n) == goast.E_CALL {
            let f = self.kid(n, 0);
            if self.kind(f) == goast.E_IDENT && self.text(f) == "recover" { return true; }
        }
        for c in self.kids(n) {
            if self.hasRecover(c) { return true; }
        }
        false
    }

    // isRecoverDefer: `defer func() { ... recover() ... }()`
    fn isRecoverDefer(view self, int s) : bool {
        let call = self.kid(s, 0);
        let f = self.kid(call, 0);
        self.kind(f) == goast.E_FUNCLIT && self.hasRecover(self.kid(f, 1))
    }

    // recoverDefer turns `defer func() { ... recover() ... }()` and the
    // statements after it into a core.panicTrap call over those statements,
    // then the handler with recover() reading the trap's message, then the
    // function's (named) results. Results without names get hidden ones,
    // since a return inside the trap can only assign them.
    fn recoverDefer(ref self, view List<int> ss, int i) {
        let savedNames = self.resNames;
        if self.results.len() > 0 && (self.resNames.len() == 0 || self.resNames[0] == "") {
            var names = List<str>();
            for j, rt in self.results {
                let nm = ref self.fresh("result");
                let bi = ref self.declare(nm, rt, self.nilable(rt));
                ref self.line("var {ref self.btStore(rt)} {bi} = {ref self.zero(rt)};");
                ref names.push(nm);
            }
            self.resNames = names;
        }
        let msg = ref self.fresh("panicMsg");
        ref self.line("let {msg} = core.panicTrap(() => \{");
        self.ind += 1;
        let savedTrap = self.inTrap;
        self.inTrap = true;
        var rest = List<int>();
        for k in i + 1..ss.len() { ref rest.push(ss[k]); }
        ref self.push();
        ref self.stmts(rest);
        ref self.pop();
        self.inTrap = savedTrap;
        self.ind -= 1;
        ref self.line("\});");
        let savedVar = self.recoverVar;
        self.recoverVar = msg;
        let f = self.kid(self.kid(ss[i], 0), 0);
        ref self.push();
        ref self.stmts(self.kids(self.kid(f, 1)));
        ref self.pop();
        self.recoverVar = savedVar;
        if self.results.len() > 0 { ref self.bareReturn(); }
        self.resNames = savedNames;
    }

    // trapReturn: a return inside a panicTrap body assigns the results.
    fn trapReturn(ref self, int s) {
        let vals = self.kids(s);
        if vals.len() > 0 {
            if vals.len() != self.resNames.len() {
                ref self.note("a return of a multi-value call inside a recovered function is not translated");
            } else {
                var codes = List<str>();
                let results = self.results;
                for j, v in vals { ref codes.push(ref self.ex(v, results[j])); }
                if codes.len() == 1 {
                    ref self.line("{gotypes.safeName(self.resNames[0])} = {codes[0]};");
                } else {
                    var tmps = List<str>();
                    for c in codes {
                        let t = ref self.fresh("r");
                        ref self.line("let {t} = {c};");
                        ref tmps.push(t);
                    }
                    for j, t in tmps { ref self.line("{gotypes.safeName(self.resNames[j])} = {t};"); }
                }
            }
        }
        ref self.line("return;");
    }

    fn deferStmt(ref self, int s) {
        let call = self.kid(s, 0);
        let f = self.kid(call, 0);
        if self.kind(f) == goast.E_FUNCLIT {
            let body = self.kid(f, 1);
            ref self.line("defer \{");
            ref self.block(body);
            ref self.line("\}");
            return;
        }
        let code = ref self.ex(call, "");
        if code == "\{\}" { return; }
        ref self.line("defer {code};");
    }
}

// tailExpr turns a body's final `return x;` into the tail expression x
// and drops a final bare `return;`.
fn tailExpr(view str body) : str {
    var lines = body.trimEnd().split("\n");
    if lines.len() == 0 { return body; }
    let last = lines[lines.len() - 1];
    if !last.startsWith("    return") || last.startsWith("     ") { return body; }
    let t = last.trim();
    if t == "return;" {
        ref lines.pop();
    } else if t.startsWith("return ") && t.endsWith(";") {
        lines[lines.len() - 1] = "    {t.sub(7, t.len() - 1)}";
    }
    "{lines.join("\n")}\n"
}

// foldInt folds `a op b` over integer literals (what iota arithmetic
// leaves): `0 + 1` -> `1`, `1 << 3` -> `8`.
fn foldInt(view str code) : str {
    let parts = code.split(" ");
    if parts.len() != 3 { return code; }
    let a = parts[0].parseInt();
    let b = parts[2].parseInt();
    if a.isErr() || b.isErr() { return code; }
    let x = a.or(0);
    let y = b.or(0);
    match parts[1] {
        "+" => "{x + y}",
        "-" => "{x - y}",
        "*" => "{x * y}",
        "<<" => y >= 0 && y < 63 ? "{x << y}" : code,
        _ => code,
    }
}

// isPlainStrLit: a string literal without interpolation, whose body can
// be spliced into another literal as it is.
fn isPlainStrLit(view str code) : bool {
    if code.len() < 2 || code.byteAt(0) != 34 || code.byteAt(code.len() - 1) != 34 { return false; }
    var i = 1;
    while i < code.len() - 1 {
        let c = code.byteAt(i);
        if c == 92 {
            i += 2;
            continue;
        }
        if c == 34 || c == 123 { return false; }
        i += 1;
    }
    true
}

fn isWordByte(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95 || c == 46 }

// goTypeName is what %T prints for a type.
fn goTypeName(view str t) : str {
    match t {
        "untyped int" => "int",
        "untyped float" => "float64",
        "untyped string" => "string",
        "untyped rune" => "int32",
        "untyped bool" => "bool",
        "rune" => "int32",
        "uint8" => "uint8",
        _ => t,
    }
}

// stdMemberType: the type of a std package member (a value, not a call).
fn stdMemberType(view str pk, view str name) : str {
    match "{pk}.{name}" {
        "math.Pi" | "math.E" | "math.Sqrt2" | "math.MaxFloat64" | "math.SmallestNonzeroFloat64" => "untyped float",
        "math.MaxInt" | "math.MinInt" | "math.MaxInt64" | "math.MinInt64" | "math.MaxInt32" | "math.MinInt32" | "math.MaxUint32" | "math.MaxInt16" | "math.MaxInt8" | "math.MaxUint8" => "untyped int",
        "os.Args" => "[]string",
        "time.Millisecond" | "time.Second" | "time.Microsecond" | "time.Nanosecond" | "time.Minute" => "time.Duration",
        "fmt.Println" | "fmt.Printf" | "fmt.Print" => "func(...any)",
        "fmt.Sprintf" | "fmt.Sprint" | "fmt.Sprintln" => "func(...any) string",
        "fmt.Errorf" => "func(string, ...any) error",
        "errors.New" => "func(string) error",
        "errors.Is" => "func(error, error) bool",
        "strings.Contains" | "strings.HasPrefix" | "strings.HasSuffix" | "strings.EqualFold" | "strings.ContainsRune" | "strings.ContainsAny" => "func(string, string) bool",
        "strings.Index" | "strings.LastIndex" | "strings.Count" | "strings.IndexByte" | "strings.IndexRune" => "func(string, string) int",
        "strings.Split" | "strings.SplitN" => "func(string, string) []string",
        "strings.Fields" => "func(string) []string",
        "strings.Join" => "func([]string, string) string",
        "strings.ToUpper" | "strings.ToLower" | "strings.TrimSpace" | "strings.Title" => "func(string) string",
        "strings.Trim" | "strings.TrimLeft" | "strings.TrimRight" | "strings.TrimPrefix" | "strings.TrimSuffix" | "strings.Repeat" | "strings.ReplaceAll" | "strings.Replace" => "func(string, string) string",
        "strconv.Itoa" | "strconv.FormatInt" | "strconv.Quote" | "strconv.FormatFloat" | "strconv.FormatBool" => "func(int) string",
        "strconv.Atoi" | "strconv.ParseInt" => "func(string) (int, error)",
        "strconv.ParseFloat" => "func(string) (float64, error)",
        "strconv.ParseBool" => "func(string) (bool, error)",
        "math.Sqrt" | "math.Abs" | "math.Floor" | "math.Ceil" | "math.Round" | "math.Trunc" | "math.Exp" | "math.Log" | "math.Log2" | "math.Log10" | "math.Pow" | "math.Max" | "math.Min" | "math.Hypot" | "math.Mod" | "math.Sin" | "math.Cos" | "math.Tan" | "math.Atan" | "math.Atan2" | "math.Asin" | "math.Acos" | "math.Inf" => "func(float64) float64",
        "math.IsNaN" => "func(float64) bool",
        "sort.Ints" | "sort.Strings" | "sort.Float64s" | "sort.Slice" | "sort.SliceStable" | "slices.Sort" | "slices.SortFunc" | "slices.Reverse" => "func(any)",
        "slices.Contains" => "func(any, any) bool",
        "slices.Index" => "func(any, any) int",
        "os.Exit" => "func(int)",
        "os.Getenv" => "func(string) string",
        "time.Sleep" => "func(time.Duration)",
        "time.Now" => "func() time.Time",
        "time.Since" => "func(time.Time) time.Duration",
        "unicode.IsUpper" | "unicode.IsLower" | "unicode.IsDigit" | "unicode.IsLetter" | "unicode.IsSpace" | "unicode.IsPunct" => "func(rune) bool",
        "unicode.ToUpper" | "unicode.ToLower" => "func(rune) rune",
        "utf8.RuneCountInString" => "func(string) int",
        _ => "",
    }
}

// stdMethodType: result types of methods on std types.
fn stdMethodType(view str t, view str name) : str {
    let base = t.startsWith("*") ? t.sub(1, t.len()) : t;
    match "{base}.{name}" {
        "strings.Builder.String" | "bytes.Buffer.String" => "func() string",
        "strings.Builder.Len" | "bytes.Buffer.Len" => "func() int",
        "strings.Builder.WriteString" | "strings.Builder.WriteByte" | "strings.Builder.WriteRune" => "func(string)",
        "sync.WaitGroup.Add" | "sync.WaitGroup.Done" | "sync.WaitGroup.Wait" => "func()",
        "time.Time.Sub" => "func(time.Time) time.Duration",
        "time.Duration.Seconds" => "func() float64",
        "time.Duration.Milliseconds" => "func() int64",
        _ => "",
    }
}

// ---- declarations ----

impl Emitter {
    fn setFile(ref self, int fi) {
        self.file = fi;
        self.fc = self.p.fctx[fi];
        self.pkg = self.fc.pkg;
    }

    // capture runs an emit step into its own buffer and returns the text.
    fn swapOut(ref self) : StrBuf {
        let saved = self.out;
        self.out = StrBuf.new();
        saved
    }

    fn takeOut(ref self, StrBuf saved) : str {
        let text = self.out.str();
        self.out = saved;
        text
    }

    fn boundOf(view self, view str b) : str {
        match b {
            "cmp.Ordered" | "constraints.Ordered" | "Num" | "union" | "constraints.Integer" | "constraints.Float" | "constraints.Signed" | "constraints.Unsigned" => "Ord",
            _ => "",
        }
    }

    fn tparamDecl(view self, view List<str> names, view List<str> bounds) : str {
        if names.len() == 0 { return ""; }
        var parts = List<str>();
        for i, n in names {
            let b = i < bounds.len() ? self.boundOf(bounds[i]) : "";
            ref parts.push(b == "" ? n : "{n}: {b}");
        }
        "<{parts.join(", ")}>"
    }

    // paramMode picks how a parameter is passed: ref when the callee writes
    // through a slice or map, a copy when it changes the value itself or the
    // function runs as a goroutine, view for read-only aggregates.
    fn paramDecl(ref self, int fi, int j, view str goT, view str bi, bool variadic) : str {
        var bt = "";
        if variadic {
            bt = "List<{ref self.bt(gotypes.elem(goT))}>";
        } else {
            bt = gotypes.isPtr(goT) ? ref self.btStore(goT) : ref self.bt(goT);
        }
        let key = "{fi}:{j}";
        if self.facts.refParams.has(key) { return "ref {bt} {bi}"; }
        if self.facts.ownParams.has(key) || self.facts.goTargets.has(fi) { return "{bt} {bi}"; }
        let u = self.under(goT);
        let agg = variadic || gotypes.isSlice(u) || gotypes.isArray(u) || gotypes.isMap(u) || gotypes.isStringName(u) || (self.isStruct(goT) && !gotypes.isPtr(goT)) || (self.isIface(goT) && !self.nilable(goT));
        if agg { return "view {bt} {bi}"; }
        "{bt} {bi}"
    }

    // collectMutated records the locals a body assigns after declaring them.
    fn collectMutated(ref self, int n, ref List<Map<str, int>> declared) {
        if n < 0 { return; }
        let k = self.kind(n);
        let scoped = k == goast.S_BLOCK || k == goast.S_IF || k == goast.S_FOR || k == goast.S_RANGE || k == goast.S_SWITCH || k == goast.S_TYPESWITCH || k == goast.P_CASE || k == goast.E_FUNCLIT;
        if scoped { ref declared.push(Map<str, int>()); }
        if k == goast.S_ASSIGN {
            let op = self.text(n);
            for l in self.kids(self.kid(n, 0)) {
                let r = analyze.rootName(self.p.tree, l);
                if r == "" { continue; }
                if op == ":=" && self.kind(l) == goast.E_IDENT {
                    let top = declared.len() - 1;
                    if declared[top].has(r) { ref self.mutated.set(r, true); }
                    ref declared[top].set(r, 1);
                } else {
                    ref self.mutated.set(r, true);
                }
            }
        }
        if k == goast.S_INCDEC { ref self.mutated.set(analyze.rootName(self.p.tree, self.kid(n, 0)), true); }
        if k == goast.S_RANGE && self.text(n) == "=" {
            ref self.mutated.set(analyze.rootName(self.p.tree, self.kid(n, 0)), true);
            ref self.mutated.set(analyze.rootName(self.p.tree, self.kid(n, 1)), true);
        }
        if k == goast.E_UNARY && self.text(n) == "&" {
            let r = analyze.rootName(self.p.tree, self.kid(n, 0));
            ref self.addressed.set(r, true);
            ref self.mutated.set(r, true);
        }
        if k == goast.E_CALL {
            let r = analyze.callMutatesRecv(self.p, self.fc, n);
            if r != "" { ref self.mutated.set(r, true); }
            let f = self.kid(n, 0);
            let args = self.kids(n);
            if self.kind(f) == goast.E_IDENT && (self.text(f) == "delete" || self.text(f) == "copy" || self.text(f) == "clear") && args.len() > 1 {
                ref self.mutated.set(analyze.rootName(self.p.tree, args[1]), true);
            }
            if self.kind(f) == goast.E_SEL && (self.text(self.kid(f, 0)) == "sort" || self.text(self.kid(f, 0)) == "slices") && args.len() > 1 {
                ref self.mutated.set(analyze.rootName(self.p.tree, args[1]), true);
            }
            // a slice passed to a parameter the callee writes through
            let fi = self.calleeIndexStatic(f);
            if fi >= 0 {
                var j = 1;
                while j < args.len() {
                    if self.facts.refParams.has("{fi}:{j - 1}") { ref self.mutated.set(analyze.rootName(self.p.tree, args[j]), true); }
                    j += 1;
                }
            }
        }
        for c in self.kids(n) { ref self.collectMutated(c, ref declared); }
        if scoped { ref declared.pop(); }
    }

    // calleeIndexStatic resolves plain and package-qualified function names
    // without type information.
    fn calleeIndexStatic(view self, int f) : int {
        let k = self.kind(f);
        if k == goast.E_IDENT { return self.p.funcInfo("{self.pkg}.{self.text(f)}"); }
        if k == goast.E_SEL {
            let x = self.kid(f, 0);
            if self.kind(x) == goast.E_IDENT {
                let pk = self.fc.aliases.get(self.text(x));
                if pk != null { return self.p.funcInfo("{pk}.{self.text(f)}"); }
            }
        }
        -1
    }

    // emitFunc writes one function or method.
    fn emitFunc(ref self, int fi) {
        let f = self.p.funcs[fi];
        let node = self.p.tree.nodes[f.node];
        let body = node.kids[3];
        self.curFunc = fi;
        self.scopes = List<Map<str, Local>>();
        self.mutated = Map<str, bool>();
        self.addressed = Map<str, bool>();
        self.narrowed = List<str>();
        self.loops = List<LoopCtx>();
        self.fnUsesGlobals = false;
        self.recvName = "";
        self.recvType = "";
        // type parameters: the function's and its receiver type's
        var tps = List<str>();
        if f.recv != "" {
            let ti = self.p.typeInfo(f.recv);
            if ti >= 0 {
                for tp in self.p.types[ti].tparams { ref tps.push(tp); }
            }
        }
        for tp in f.tparams { ref tps.push(tp); }
        self.tparams = tps;
        self.fc.tparams = tps;
        var top = Map<str, int>();
        for pn in f.pnames { ref top.set(pn, 1); }
        for rn in f.rnames { ref top.set(rn, 1); }
        var declared = List<Map<str, int>>();
        ref declared.push(top);
        for st in self.kids(body) { ref self.collectMutated(st, ref declared); }
        ref self.push();
        var params = List<str>();
        var recvDecl = "";
        if f.recv != "" {
            self.recvName = f.recvName;
            var rt = f.recv;
            let ti = self.p.typeInfo(f.recv);
            if ti >= 0 && self.p.types[ti].tparams.len() > 0 { rt = "{rt}[{self.p.types[ti].tparams.join(", ")}]"; }
            self.recvType = f.ptrRecv ? "*{rt}" : rt;
            if f.recvName != "" && f.recvName != "_" {
                ref self.scopes[0].set(f.recvName, Local { name: f.recvName, ty: self.recvType, bi: "self", nullable: false });
            }
            if f.ptrRecv && f.mutates {
                recvDecl = "ref self";
            } else if !f.ptrRecv && self.mutated.has(f.recvName) {
                recvDecl = "self";
            } else {
                recvDecl = "view self";
            }
            ref params.push(recvDecl);
        }
        for j, pn in f.pnames {
            let pt = f.ptypes[j];
            let variadic = f.variadic && j == f.pnames.len() - 1;
            var nm = pn;
            if nm == "" || nm == "_" { nm = "_{j}"; }
            let bi = ref self.declare(nm, pt, gotypes.isPtr(pt) && self.nilable(pt) && !variadic);
            ref params.push(ref self.paramDecl(fi, j, pt, bi, variadic));
        }
        var rs = f.rtypes;
        ref self.setResults(rs, f.rnames);
        let res = ref self.resultType(rs);
        // the body, into a buffer: whether it touches globals decides `unsafe`
        let saved = ref self.swapOut();
        let savedInd = self.ind;
        self.ind = 1;
        // named results start at their zero values
        for j, rn in f.rnames {
            if rn == "" || rn == "_" { continue; }
            let rt = rs[j];
            let bi = ref self.declare(rn, rt, self.nilable(rt));
            ref self.line("var {ref self.btStore(rt)} {bi} = {ref self.zero(rt)};");
        }
        let isMain = f.recv == "" && f.name == "main" && self.p.pkgs[self.p.pkgByName.get(self.pkg) ?? 0].isMain;
        if isMain && self.initCount > 0 {
            for i in 0..self.initCount { ref self.line("goInit{i + 1}();"); }
        }
        ref self.stmts(self.kids(body));
        let text = tailExpr(ref self.takeOut(saved));
        self.ind = savedInd;
        ref self.pop();
        var name = "";
        if f.recv != "" {
            name = self.methodName(f.name);
        } else if f.name == "init" {
            self.initCount += 1;
            name = "goInit{self.initCount}";
        } else if f.name == "main" {
            name = "main";
        } else {
            name = self.funcName(self.pkg, f.name);
        }
        let ftps = self.tparamDecl(f.tparams, f.tbounds);
        var head = "fn {name}{ftps}({params.join(", ")})";
        if res != "void" { head = "{head} : {res}"; }
        if self.fnUsesGlobals { head = "{head} unsafe"; }
        ref self.comment(node.doc);
        ref self.line("{head} \{");
        for l in text.lines() {
            if l.trim() == "" {
                ref self.out.write("\n");
            } else {
                for i in 0..self.ind { ref self.out.write("    "); }
                ref self.out.write(l);
                ref self.out.write("\n");
            }
        }
        ref self.line("\}");
    }

    fn fieldDecl(ref self, view model.Field f, view List<str> tps) {
        ref self.comment(f.doc);
        var t = f.ty;
        let bt = ref self.btStore(t);
        ref self.line("{bt} {self.fieldName(f.name)} = {ref self.zero(t)};");
    }

    fn methodsOf(view self, view str key) : List<int> {
        var out = List<int>();
        for i, f in self.p.funcs {
            if f.recv == key && f.file >= 0 && self.p.fctx[f.file].pkg == self.pkg { ref out.push(i); }
        }
        out
    }

    fn emitMethods(ref self, view str key) {
        let ms = self.methodsOf(key);
        let savedFile = self.file;
        for i, m in ms {
            if i > 0 || !self.out.str().endsWith("\{\n") { ref self.out.write("\n"); }
            ref self.setFile(self.p.funcs[m].file);
            ref self.emitFunc(m);
        }
        ref self.setFile(savedFile);
    }

    fn emitType(ref self, int ti) {
        let info = self.p.types[ti];
        let key = "{info.pkg}.{info.name}";
        self.tparams = info.tparams;
        self.fc.tparams = info.tparams;
        let tps = self.tparamDecl(info.tparams, info.tbounds);
        ref self.comment(info.doc);
        if info.isAlias {
            ref self.line("type {gotypes.upperFirst(info.name)}{tps} = {ref self.bt(info.under)};");
            return;
        }
        if info.kind == "struct" {
            var base = "";
            for f in info.fields {
                if f.embedded && self.isBaseEmbed(ti, f.name) { base = " : {ref self.bt(f.ty)}"; }
            }
            ref self.line("struct {gotypes.upperFirst(info.name)}{tps}{base} \{");
            self.ind += 1;
            for f in info.fields {
                if f.embedded && self.isBaseEmbed(ti, f.name) { continue; }
                if f.embedded { ref self.note("embedded field {f.ty} in {info.name} is a plain field: its fields and methods are not promoted"); }
                ref self.fieldDecl(f, info.tparams);
            }
            ref self.emitMethods(key);
            self.ind -= 1;
            ref self.line("\}");
            return;
        }
        if info.kind == "interface" {
            if info.isConstraint { return; }
            ref self.emitIface(ti);
            return;
        }
        // a named non-struct type
        let u = info.under;
        if gotypes.isFunc(u) || gotypes.isSlice(u) || gotypes.isMap(u) {
            ref self.line("type {gotypes.upperFirst(info.name)}{tps} = {ref self.bt(u)};");
            if self.methodsOf(key).len() > 0 { ref self.note("methods on {info.name} (a {u}) are not supported: an alias cannot have methods"); }
            return;
        }
        ref self.line("distinct type {gotypes.upperFirst(info.name)} = {ref self.bt(u)};");
        if self.methodsOf(key).len() > 0 {
            ref self.out.write("\n");
            ref self.line("impl {gotypes.upperFirst(info.name)} \{");
            self.ind += 1;
            ref self.emitMethods(key);
            self.ind -= 1;
            ref self.line("\}");
        }
    }

    // emitIface writes a closed-world interface as an enum over the types
    // that implement it, with methods that dispatch on the variant.
    fn emitIface(ref self, int ti) {
        let info = self.p.types[ti];
        if info.implementors.len() == 0 {
            ref self.note("interface {info.name} has no implementing types in the program: it is left out");
            ref self.line("// interface {info.name}: no implementing types");
            return;
        }
        ref self.line("enum {gotypes.upperFirst(info.name)} \{");
        self.ind += 1;
        for im in info.implementors {
            let payload = info.payloadShared ? "Shared<{ref self.bt(im)}>" : ref self.bt(im);
            ref self.line("{gotypes.upperFirst(gotypes.baseName(im))}({payload} v),");
        }
        self.ind -= 1;
        ref self.line("\}");
        var names = List<str>();
        var sigs = List<str>();
        model.methodSet(self.p, ti, ref names, ref sigs);
        ref self.out.write("\n");
        ref self.line("impl {gotypes.upperFirst(info.name)} \{");
        self.ind += 1;
        for i, m in names {
            let sig = sigs[i];
            var ps = List<str>();
            var args = List<str>();
            // parameter names from an implementation, when it names them
            var pnames = List<str>();
            let first = model.findMethod(self.p, info.implementors[0], m);
            if first >= 0 { pnames = self.p.funcs[first].pnames; }
            for j, q in gotypes.funcParams(sig) {
                var bi = j < pnames.len() && pnames[j] != "" && pnames[j] != "_" ? gotypes.safeName(pnames[j]) : "a{j}";
                let u = self.under(q);
                let agg = gotypes.isSlice(u) || gotypes.isMap(u) || gotypes.isStringName(u) || (self.isStruct(q) && !gotypes.isPtr(q));
                ref ps.push("{agg ? "view " : ""}{ref self.bt(q)} {bi}");
                ref args.push(bi);
            }
            let res = ref self.resultType(gotypes.funcResults(sig));
            var mutates = false;
            for im in info.implementors {
                let mi = model.findMethod(self.p, im, m);
                if mi >= 0 && self.p.funcs[mi].mutates { mutates = true; }
            }
            let mname = self.methodName(m);
            if i > 0 { ref self.out.write("\n"); }
            ref self.line("fn {mname}(view self{ps.len() > 0 ? ", " : ""}{ps.join(", ")}){res == "void" ? "" : " : {res}"} \{");
            self.ind += 1;
            ref self.line("match self \{");
            self.ind += 1;
            for im in info.implementors {
                let v = gotypes.upperFirst(gotypes.baseName(im));
                if mutates && info.payloadShared {
                    ref self.line("{v}(v) => \{");
                    ref self.line("    var h = v;");
                    let mi = model.findMethod(self.p, im, m);
                    let r = mi >= 0 && self.p.funcs[mi].mutates ? "ref " : "";
                    ref self.line("    {r}h.{mname}({args.join(", ")})");
                    ref self.line("\},");
                } else {
                    ref self.line("{v}(v) => v.{mname}({args.join(", ")}),");
                }
            }
            self.ind -= 1;
            ref self.line("\}");
            self.ind -= 1;
            ref self.line("\}");
        }
        self.ind -= 1;
        ref self.line("\}");
    }

    fn emitConstSpec(ref self, int sp, view str doc) {
        let spn = self.p.tree.nodes[sp];
        let names = spn.text.split(",");
        self.iota = spn.aux.parseInt().or(0);
        let ty = self.typeOfNode(spn.kids[0]);
        ref self.comment(doc);
        for i, nm in names {
            if nm == "_" || i + 1 >= spn.kids.len() { continue; }
            let v = spn.kids[i + 1];
            let name = gotypes.screaming(nm);
            if ty != "" {
                let code = foldInt(ref self.ex(v, ty));
                ref self.line("const {ref self.bt(ty)} {name} = {code};");
                continue;
            }
            let t = ref self.ty(v);
            let code = foldInt(ref self.ex(v, t));
            if t == "untyped float" {
                ref self.line("const f64 {name} = {code};");
            } else {
                ref self.line("const {name} = {code};");
            }
        }
    }

    fn emitVarSpec(ref self, int sp, view str doc, ref StrBuf globalFields, ref StrBuf fns) {
        let spn = self.p.tree.nodes[sp];
        let names = spn.text.split(",");
        let tyN = spn.kids[0];
        for i, nm in names {
            if nm == "_" { continue; }
            let vi = self.p.varIdx.get("{self.pkg}.{nm}") ?? -1;
            if vi < 0 { continue; }
            let v = self.p.vars[vi];
            let t = ref self.varType(vi);
            let value = v.value;
            if v.kind == "const" {
                ref self.comment(doc);
                let code = ref self.ex(value, t);
                if t == "float64" && self.kind(value) == goast.E_FLOAT {
                    ref self.line("const f64 {gotypes.screaming(nm)} = {code};");
                } else {
                    ref self.line("const {gotypes.screaming(nm)} = {code};");
                }
                continue;
            }
            if v.kind == "fn" {
                let saved = ref self.swapOut();
                ref self.comment(doc);
                ref self.push();
                self.fnUsesGlobals = false;
                let code = ref self.elemExpr(value, t);
                ref self.pop();
                ref self.line("fn {self.funcName(self.pkg, nm)}() : {ref self.bt(t)}{self.fnUsesGlobals ? " unsafe" : ""} \{ {code} \}");
                ref fns.write(ref self.takeOut(saved));
                ref fns.write("\n");
                continue;
            }
            // a variable some code changes: a field of the package's globals
            let saved = ref self.swapOut();
            self.ind = 1;
            ref self.comment(doc);
            ref self.push();
            let init = value >= 0 ? ref self.elemExpr(value, t) : ref self.zero(t);
            ref self.pop();
            ref self.line("{ref self.btStore(t)} {self.fieldName(nm)} = {init};");
            self.ind = 0;
            ref globalFields.write(ref self.takeOut(saved));
        }
    }

    // emitPackage writes one Go package as a Bismuth module.
    fn emitPackage(ref self, int pi) : str {
        let pk = self.p.pkgs[pi];
        self.pkg = pk.name;
        var consts = StrBuf.new();
        var types = StrBuf.new();
        var funcs = StrBuf.new();
        var vfns = StrBuf.new();
        var globalFields = StrBuf.new();
        var paths = List<str>();
        for fi in pk.files { ref paths.push(self.p.files[fi].path); }
        // pass 1: consts, types, variables
        for fi in pk.files {
            ref self.setFile(fi);
            let f = self.p.files[fi];
            for d in f.decls {
                let node = self.p.tree.nodes[d];
                if node.kind == goast.S_CONST {
                    let saved = ref self.swapOut();
                    self.tparams = List<str>();
                    for sp in node.kids {
                        ref self.emitConstSpec(sp, node.text == "group" ? self.p.tree.nodes[sp].doc : node.doc);
                    }
                    ref consts.write(ref self.takeOut(saved));
                    ref consts.write("\n");
                } else if node.kind == goast.S_TYPE {
                    for sp in node.kids {
                        let ti = self.p.typeInfo("{self.pkg}.{self.text(sp)}");
                        if ti < 0 { continue; }
                        let saved = ref self.swapOut();
                        ref self.emitType(ti);
                        ref types.write(ref self.takeOut(saved));
                        ref types.write("\n");
                    }
                } else if node.kind == goast.S_VAR {
                    let saved = ref self.swapOut();
                    for sp in node.kids {
                        ref self.emitVarSpec(sp, node.text == "group" ? self.p.tree.nodes[sp].doc : node.doc, ref globalFields, ref vfns);
                    }
                    let text = ref self.takeOut(saved);
                    if text != "" {
                        ref consts.write(text);
                        ref consts.write("\n");
                    }
                }
            }
        }
        // pass 2: functions (init functions first so main can call them)
        var order = List<int>();
        for fi in pk.files {
            for d in self.p.files[fi].decls {
                if self.kind(d) == goast.D_FUNC && self.text(d) == "init" { ref order.push(d); }
            }
        }
        for fi in pk.files {
            for d in self.p.files[fi].decls {
                if self.kind(d) == goast.D_FUNC && self.text(d) != "init" { ref order.push(d); }
            }
        }
        for d in order {
            var fIdx = -1;
            for i, fs in self.p.funcs {
                if fs.node == d { fIdx = i; }
            }
            if fIdx < 0 || self.p.funcs[fIdx].recv != "" { continue; }
            ref self.setFile(self.p.funcs[fIdx].file);
            let saved = ref self.swapOut();
            ref self.emitFunc(fIdx);
            ref funcs.write(ref self.takeOut(saved));
            ref funcs.write("\n");
        }
        // methods on types declared nowhere in this package are dropped
        var b = StrBuf.new();
        ref b.write("// Translated from Go by bic go2bi ({paths.join(", ")}).\n");
        ref b.write("\n");
        // imports: local packages, then std modules
        var imps = List<str>();
        for fi in pk.files {
            for alias, target in self.p.fctx[fi].aliases {
                let li = self.p.pkgByName.get(target) ?? -1;
                if li >= 0 && li != pi {
                    let m = self.p.pkgs[li].modPath;
                    var dup = false;
                    for x in imps {
                        if x == m { dup = true; }
                    }
                    if !dup { ref imps.push(m); }
                }
            }
        }
        for x in self.imports { ref imps.push(x); }
        ref imps.sort();
        for x in imps { ref b.write("import {x};\n"); }
        if imps.len() > 0 { ref b.write("\n"); }
        ref b.write(consts.str());
        ref b.write(types.str());
        if globalFields.len() > 0 {
            ref b.write("// Globals holds the package's variables that code changes.\n");
            ref b.write("struct Globals \{\n");
            ref b.write(globalFields.str());
            ref b.write("\}\n\n");
            ref b.write("fn globals() : *Globals unsafe \{\n");
            ref b.write("    let p = core.static<Globals>(\"{pk.modPath}.globals\");\n");
            ref b.write("    let ready = core.static<bool>(\"{pk.modPath}.globals.ready\");\n");
            ref b.write("    if !ready[0] \{\n");
            ref b.write("        ready[0] = true;\n");
            ref b.write("        p[0] = Globals \{\};\n");
            ref b.write("    \}\n");
            ref b.write("    p\n");
            ref b.write("\}\n\n");
        }
        ref b.write(vfns.str());
        ref b.write(funcs.str());
        for l in self.lifted {
            ref b.write(l);
            ref b.write("\n");
        }
        let hs = runtime.codeFor(self.helpers);
        if hs != "" {
            ref b.write("// Go runtime helpers.\n");
            ref b.write(hs);
        }
        var out = b.str().trimEnd();
        // collapse runs of blank lines
        while out.contains("\n\n\n") { out = out.replace("\n\n\n", "\n\n"); }
        "{out}\n"
    }
}

// emitModule translates package pi of p.
fn emitModule(model.Program p, view analyze.Facts facts, int pi) : (str, List<str>) {
    var e = Emitter { p: p, facts: facts };
    let code = ref e.emitPackage(pi);
    var notes = e.notes;
    (code, notes)
}
