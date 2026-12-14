// mcpp.emit: emits optimized, idiomatic Bismuth (.bi) source code from a
// merged C++ ModuleUnit, SymbolIndex, and ModuleOpt analysis.

import mcpp.cppast;
import mcpp.typemap;
import mcpp.project;
import mcpp.opt;

struct EmitResult {
    str source = "";
    List<str> notes = List<str>();
    List<str> imports = List<str>();
}

struct Emitter {
    cppast.CppAst tree = cppast.CppAst.new();
    project.ModuleUnit unit = project.ModuleUnit {};
    project.SymbolIndex sym = project.SymbolIndex {};
    opt.ModuleOpt mopt = opt.ModuleOpt {};
    bool optEnabled = true;

    List<str> stdImports = List<str>();
    List<str> projImports = List<str>();
    Map<str, str> modAliases = Map<str, str>(); // modPath -> short alias
    List<typemap.VariantEnumDef> variants = List<typemap.VariantEnumDef>();
    List<str> notes = List<str>();

    // Per-function / per-class emission context
    str curStructCpp = "";
    str curStructBi = "";
    Map<str, str> curFields = Map<str, str>();   // cppFieldName -> biFieldName
    Map<str, str> curMethods = Map<str, str>();  // cppMethodName -> biMethodName
    Map<str, int> curMutVars = Map<str, int>();
    Map<str, str> curVarTypes = Map<str, str>(); // biVarName -> biType
    Map<int, int> curSkipStmts = Map<int, int>();
    Map<int, int> curReserveCap = Map<int, int>();
    str curRetType = "void";
    bool curIsMethod = false;
    bool curIsCtor = false;
    bool curIsMain = false;
    bool curDropLastReturn = false;
    Map<str, int> usedFuncNames = Map<str, int>();
    Map<str, int> usedMethodNames = Map<str, int>();
    str curElemList = "";
    str curElemIdx = "";
    str curElemVar = "";

    StrBuf out = StrBuf.new();
    int indent = 0;

    // C expression semantics: `++x`, `x--` and `a = b` used as values
    bool topExpr = false;
    Map<str, bool> helpers = Map<str, bool>();
}

impl Emitter {
    fn line(ref self, view str s) {
        if s == "" {
            ref self.out.write("\n");
            return;
        }
        for _ in 0..self.indent { ref self.out.write("    "); }
        ref self.out.write(s);
        ref self.out.write("\n");
    }

    fn note(ref self, int ln, view str msg) {
        let src = self.unit.sourcePath != "" ? self.unit.sourcePath : self.unit.headerPath;
        ref self.notes.push("{src}:{ln}: {msg}");
    }

    fn addProjImport(ref self, view str modPath) {
        if modPath == "" || modPath == self.unit.modPath { return; }
        for m in self.projImports {
            if m == modPath { return; }
        }
        ref self.projImports.push("{modPath}");
        let dot = modPath.rfind(".");
        let short = dot != null ? modPath.sub(dot + 1, modPath.len()) : "{modPath}";
        ref self.modAliases.set(modPath, short);
    }

    fn aliasOf(view self, view str modPath) : str {
        self.modAliases.get(modPath) ?? modPath
    }
}

fn escapeBiStr(view str raw) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < raw.len() {
        let c = raw.byteAt(i);
        if c == 123 || c == 125 {
            // Escape `{` and `}` so Bismuth does not treat them as interpolation
            ref b.writeByte(92);
            ref b.writeByte(c);
        } else {
            ref b.writeByte(c);
        }
        i += 1;
    }
    b.str()
}

// printfLine turns printf's format (args[at], a string literal) and the
// arguments after it into one interpolated Bismuth string. It returns
// whether the format ended in a newline (dropped: print adds one) and the
// string, or null when the format isn't a literal or uses a conversion
// this can't express (`*` widths, %n).
fn printfLine(ref Emitter em, view List<int> args, int at) : (bool, str)? {
    let f = em.tree.exprs[args[at]];
    if f.kind != cppast.EK_STR { return null; }
    var fmt = f.text;
    let nl = fmt.endsWith("\\n");
    if nl { fmt = fmt.sub(0, fmt.len() - 2); }
    var b = StrBuf.new();
    ref b.writeByte(34);
    var next = at + 1;
    var i = 0;
    while i < fmt.len() {
        let c = fmt.byteAt(i);
        if c == 123 || c == 125 {
            ref b.writeByte(92);
            ref b.writeByte(c);
            i += 1;
            continue;
        }
        if c != 37 {
            ref b.writeByte(c);
            i += 1;
            continue;
        }
        i += 1;
        if i >= fmt.len() { return null; }
        if fmt.byteAt(i) == 37 {
            ref b.writeByte(37);
            i += 1;
            continue;
        }
        var left = false;
        var zero = false;
        var plus = false;
        var alt = false;
        while i < fmt.len() {
            let g = fmt.byteAt(i);
            if g == 45 { left = true; } else if g == 48 { zero = true; } else if g == 43 { plus = true; } else if g == 35 { alt = true; } else if g != 32 { break; }
            i += 1;
        }
        var width = "";
        while i < fmt.len() && fmt.byteAt(i) >= 48 && fmt.byteAt(i) <= 57 {
            width = "{width}{fmt.sub(i, i + 1)}";
            i += 1;
        }
        var prec = "";
        var hasPrec = false;
        if i < fmt.len() && fmt.byteAt(i) == 46 {
            hasPrec = true;
            i += 1;
            while i < fmt.len() && fmt.byteAt(i) >= 48 && fmt.byteAt(i) <= 57 {
                prec = "{prec}{fmt.sub(i, i + 1)}";
                i += 1;
            }
            if prec == "" { prec = "0"; }
        }
        // length modifiers say nothing in Bismuth: every integer prints whole
        while i < fmt.len() && "hljztLq".contains(fmt.sub(i, i + 1)) { i += 1; }
        if i >= fmt.len() || next >= args.len() { return null; }
        let conv = fmt.sub(i, i + 1);
        i += 1;
        var kind = "";
        var arg = printfArg(ref em, args[next]);
        next += 1;
        match conv {
            "d" => {},
            "i" => {},
            "u" => {},
            "s" => {},
            "p" => {},
            "x" => { kind = "x"; },
            "X" => { kind = "X"; },
            "o" => { kind = "o"; },
            "f" => { if !hasPrec { hasPrec = true; prec = "6"; } },
            "F" => { if !hasPrec { hasPrec = true; prec = "6"; } },
            "e" => { kind = "e"; },
            "E" => { kind = "e"; },
            "g" => { kind = "g"; },
            "G" => { kind = "g"; },
            "c" => {
                let a = em.tree.exprs[args[next - 1]];
                if a.kind != cppast.EK_CHAR { arg = "char(u32({arg}))"; }
            },
            _ => { return null; },
        }
        if conv == "s" { hasPrec = false; }
        var spec = StrBuf.new();
        if width != "" {
            if left { ref spec.write("<"); } else if !zero { ref spec.write(">"); }
        }
        if plus { ref spec.write("+"); }
        if alt { ref spec.write("#"); }
        if zero && !left && width != "" { ref spec.write("0"); }
        ref spec.write(width);
        if hasPrec { ref spec.write(".{prec}"); }
        ref spec.write(kind);
        let sp = spec.str();
        ref b.write("\{{arg}{sp == "" ? "" : ":{sp}"}\}");
    }
    if next != args.len() { return null; }
    ref b.writeByte(34);
    (nl, b.str())
}

// printfArg is one printf argument as Bismuth: a C string from c_str()
// is the str itself, and anything but a plain name or field goes in
// parentheses so a `:` in it can't start a format spec.
fn printfArg(ref Emitter em, int eid) : str {
    var a = emitExpr(ref em, eid);
    if a.endsWith(".cstr()") { a = a.sub(0, a.len() - 7); }
    for k in 0..a.len() {
        let c = a.byteAt(k);
        let plain = (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 46;
        if !plain { return "({a})"; }
    }
    a
}

fn escapeRawStr(view str raw) : str {
    var b = StrBuf.new();
    for i in 0..raw.len() {
        let c = raw.byteAt(i);
        if c == 92 {
            ref b.write("\\\\");
        } else if c == 34 {
            ref b.write("\\\"");
        } else if c == 10 {
            ref b.write("\\n");
        } else if c == 13 {
            ref b.write("\\r");
        } else if c == 9 {
            ref b.write("\\t");
        } else if c == 123 || c == 125 {
            ref b.writeByte(92);
            ref b.writeByte(c);
        } else {
            ref b.writeByte(c);
        }
    }
    b.str()
}

fn emitDoc(ref Emitter em, view str doc) {
    if doc == "" { return; }
    for l in doc.split("\n") {
        let t = l.trim();
        if t == "" {
            ref em.line("//");
        } else {
            ref em.line("// {t}");
        }
    }
}

fn mapTypeInEm(ref Emitter em, int tid) : str {
    let bt = typemap.mapType(em.tree, tid, ref em.stdImports, ref em.variants);
    if tid >= 0 && tid < em.tree.types.len() {
        let q = typemap.stripLeadingColon(em.tree.types[tid].name);
        let bname = typemap.baseTypeName(q);
        let teOpt = em.sym.typeByCpp.get(bname);
        if teOpt != null {
            let te = em.sym.types[teOpt];
            if te.modulePath != em.unit.modPath {
                ref em.addProjImport(te.modulePath);
                let al = em.aliasOf(te.modulePath);
                // Replace base type name with `alias.TypeName`
                if bt == te.biName { return "{al}.{te.biName}"; }
                if bt.endsWith("?") && bt.sub(0, bt.len() - 1) == te.biName { return "{al}.{te.biName}?"; }
                if bt.startsWith("List<") { return bt.replace("<{te.biName}>", "<{al}.{te.biName}>"); }
                if bt.startsWith("Shared<") { return bt.replace("<{te.biName}>", "<{al}.{te.biName}>"); }
                if bt.startsWith("Weak<") { return bt.replace("<{te.biName}>", "<{al}.{te.biName}>"); }
            }
        }
    }
    bt
}

fn defaultValForTypeInEm(view Emitter em, view str biType) : str {
    for v in em.variants {
        if v.name == biType && v.arms.len() > 0 {
            return ".{v.arms[0].name}({defaultValForType(v.arms[0].biType)})";
        }
    }
    defaultValForType(biType)
}

fn defaultValForType(view str biType) : str {
    if biType == "bool" { return "false"; }
    if biType == "int" || biType == "i8" || biType == "i16" || biType == "i32" || biType == "i64" ||
        biType == "u8" || biType == "u16" || biType == "u32" || biType == "u64" || biType == "byte" { return "0"; }
    if biType == "f32" || biType == "f64" || biType == "float" { return "0.0"; }
    if biType == "char" { return "'\\0'"; }
    if biType == "str" { return "\"\""; }
    if biType == "vec2" { return "vec2(0.0)"; }
    if biType == "vec3" { return "vec3(0.0)"; }
    if biType == "vec4" { return "vec4(0.0)"; }
    if biType == "ivec2" { return "ivec2(0, 0)"; }
    if biType == "ivec3" { return "ivec3(0, 0, 0)"; }
    if biType == "quat" { return "quat.identity()"; }
    if biType == "mat3" { return "mat3.identity()"; }
    if biType == "mat4" { return "mat4.identity()"; }
    if biType == "StrBuf" { return "StrBuf.new()"; }
    if biType.endsWith("?") { return "null"; }
    if biType.startsWith("List<") || biType.startsWith("Map<") || biType.startsWith("collections.") {
        return "{biType}()";
    }
    if biType.startsWith("[") {
        let rb = biType.find("]");
        if rb != null {
            let sz = biType.sub(1, rb);
            let elem = biType.sub(rb + 1, biType.len());
            return "[{defaultValForType(elem)}; {sz}]";
        }
    }
    if biType == "json.Value" {
        return "json.parse(\"null\").expect(\"json\")";
    }
    "{biType} \{\}"
}

fn resolveCallRefFlags(view Emitter em, int calleeEid, ref bool isMutCall, ref List<bool> argRefFlags) {
    if calleeEid < 0 || calleeEid >= em.tree.exprs.len() { return; }
    let c = em.tree.exprs[calleeEid];
    if c.kind == cppast.EK_MEMBER {
        let biName = typemap.toCamelCase(c.text);
        if opt.isKnownMutatingCppMethod(c.text) || opt.isKnownMutatingBiMethod(biName) {
            isMutCall = true;
            return;
        }
        // Check receiver type in SymbolIndex or current class methods
        if em.curIsMethod && (c.lhs >= 0 && em.tree.exprs[c.lhs].kind == cppast.EK_THIS) {
            let mOpt = em.curMethods.get(c.text);
            if mOpt != null {
                let teOpt = em.sym.typeByCpp.get(em.curStructCpp);
                if teOpt != null {
                    for ms in em.sym.types[teOpt].methods {
                        if ms.cppName == c.text {
                            isMutCall = ms.isRefSelf;
                            for pr in ms.params { ref argRefFlags.push(pr.isRef); }
                            return;
                        }
                    }
                }
            }
        }
        let recvRoot = opt.rootVarOfExpr(em.tree, c.lhs);
        let rType = em.curVarTypes.get(typemap.toCamelCase(recvRoot)) ?? em.curVarTypes.get(recvRoot) ?? "";
        let cleanType = typemap.baseTypeName(rType.replace("?", ""));
        for te in em.sym.types {
            if te.biName == cleanType || te.cppName == cleanType {
                for ms in te.methods {
                    if ms.cppName == c.text || ms.biName == biName {
                        isMutCall = ms.isRefSelf;
                        for pr in ms.params { ref argRefFlags.push(pr.isRef); }
                        return;
                    }
                }
            }
        }
    } else if c.kind == cppast.EK_IDENT {
        let base = typemap.baseTypeName(c.text);
        let fOpt = em.sym.funcByCpp.get(base);
        if fOpt != null {
            for pr in em.sym.funcs[fOpt].params { ref argRefFlags.push(pr.isRef); }
        }
    }
}

fn isNposExpr(view cppast.CppAst tree, int eid) : bool {
    if eid < 0 || eid >= tree.exprs.len() { return false; }
    let e = tree.exprs[eid];
    e.kind == cppast.EK_IDENT && (e.text == "std::string::npos" || e.text == "string::npos" || e.text == "npos")
}

fn isFindCallExpr(view cppast.CppAst tree, int eid) : bool {
    if eid < 0 || eid >= tree.exprs.len() { return false; }
    let e = tree.exprs[eid];
    e.kind == cppast.EK_CALL && e.lhs >= 0 && tree.exprs[e.lhs].kind == cppast.EK_MEMBER &&
        (tree.exprs[e.lhs].text == "find" || tree.exprs[e.lhs].text == "rfind")
}

fn formatStreamInterpolated(ref Emitter em, view List<int> parts) : (str, bool) {
    var b = StrBuf.new();
    var hasNl = false;
    ref b.write("\"");
    for pi, eid in parts {
        let e = em.tree.exprs[eid];
        if e.kind == cppast.EK_IDENT && (e.text == "std::endl" || e.text == "endl") {
            hasNl = true;
            continue;
        }
        if e.kind == cppast.EK_STR {
            var s = e.text;
            if pi == parts.len() - 1 && s.endsWith("\\n") {
                s = s.sub(0, s.len() - 2);
                hasNl = true;
            }
            ref b.write(escapeBiStr(s));
        } else if e.kind == cppast.EK_CHAR && e.text == "\\n" && pi == parts.len() - 1 {
            hasNl = true;
        } else {
            let ex = emitExpr(ref em, eid);
            ref b.write("\{{ex}\}");
        }
    }
    ref b.write("\"");
    (b.str(), hasNl)
}

fn emitArgList(ref Emitter em, view List<int> args, view List<bool> refFlags) : str {
    var parts = List<str>();
    for i, a in args {
        let s = emitExpr(ref em, a);
        let isR = i < refFlags.len() && refFlags[i];
        ref parts.push(isR && !s.startsWith("ref ") ? "ref {s}" : s);
    }
    parts.join(", ")
}

fn emitQualifiedIdent(ref Emitter em, view str rawName) : str {
    let q = typemap.stripLeadingColon(rawName);
    if q == "std::nullopt" || q == "nullopt" { return "null"; }
    if q == "M_PI" { return "PI"; }
    if q == "FLT_MAX" { return "f32.max"; }
    if q == "DBL_MAX" { return "f64.max"; }
    if q == "INT_MAX" || q == "INT32_MAX" { return "i32.max"; }
    if q == "INT64_MAX" { return "int.max"; }
    if q == "UINT32_MAX" { return "u32.max"; }
    if q == "UINT64_MAX" { return "u64.max"; }

    // Inside a struct method or constructor, qualify member field / method access
    if (em.curIsMethod || em.curIsCtor) && !q.contains("::") {
        let recv = em.curIsCtor ? "res" : "self";
        let fOpt = em.curFields.get(q);
        if fOpt != null { return "{recv}.{fOpt}"; }
        let mOpt = em.curMethods.get(q);
        if mOpt != null && !em.curIsCtor { return "self.{mOpt}"; }
    }

    // Check `EnumType::Variant`
    let sep = q.rfind("::");
    if sep != null {
        let lhs = q.sub(0, sep);
        let rhs = q.sub(sep + 2, q.len());
        // `std::numeric_limits<T>::max`
        if lhs.startsWith("std::numeric_limits") || lhs.startsWith("numeric_limits") {
            return rhs;
        }
        let teOpt = em.sym.typeByCpp.get(typemap.baseTypeName(lhs));
        if teOpt != null {
            let te = em.sym.types[teOpt];
            let memberBi = te.isEnum ? typemap.toPascalCase(rhs) : typemap.toCamelCase(rhs);
            if te.modulePath != em.unit.modPath {
                ref em.addProjImport(te.modulePath);
                return "{em.aliasOf(te.modulePath)}.{te.biName}.{memberBi}";
            }
            return "{te.biName}.{memberBi}";
        }
        // Namespace-qualified function or constant
        let fOpt = em.sym.funcByCpp.get(rhs);
        if fOpt != null {
            let fe = em.sym.funcs[fOpt];
            if fe.modulePath != em.unit.modPath {
                ref em.addProjImport(fe.modulePath);
                return "{em.aliasOf(fe.modulePath)}.{fe.biName}";
            }
            return fe.biName;
        }
        return typemap.toCamelCase(rhs);
    }

    // Unqualified cross-module type or function
    let teOpt = em.sym.typeByCpp.get(q);
    if teOpt != null {
        let te = em.sym.types[teOpt];
        if te.modulePath != em.unit.modPath {
            ref em.addProjImport(te.modulePath);
            return "{em.aliasOf(te.modulePath)}.{te.biName}";
        }
        return te.biName;
    }
    let fOpt = em.sym.funcByCpp.get(q);
    if fOpt != null {
        let fe = em.sym.funcs[fOpt];
        if fe.modulePath != em.unit.modPath {
            ref em.addProjImport(fe.modulePath);
            return "{em.aliasOf(fe.modulePath)}.{fe.biName}";
        }
        return fe.biName;
    }

    // `FONT_SANS`, `JS_MAX_SCRIPT`: a C constant keeps the name its `const` was emitted under
    if isCConstName(q) { return typemap.toScreamingCase(q); }
    typemap.toCamelCase(q)
}

fn emitSpecialCall(ref Emitter em, view cppast.CppExpr e) : str? {
    if e.lhs < 0 || e.lhs >= em.tree.exprs.len() { return null; }
    let c = em.tree.exprs[e.lhs];

    // Free std/glm/math function calls
    if c.kind == cppast.EK_IDENT {
        let q = typemap.stripLeadingColon(c.text);

        if q == "std::move" || q == "std::forward" || q == "move" {
            if e.args.len() == 1 { return emitExpr(ref em, e.args[0]); }
        }
        if q == "std::to_string" || q == "to_string" {
            if e.args.len() == 1 { return "\"\{{emitExpr(ref em, e.args[0])}\}\""; }
        }
        if q == "std::make_shared" || q == "make_shared" {
            let bt = c.templateArgs.len() > 0 ? mapTypeInEm(ref em, c.templateArgs[0]) : "Item";
            if e.args.len() == 0 { return "new {bt} \{\}"; }
            return "new {bt}.new({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::make_unique" || q == "make_unique" {
            let bt = c.templateArgs.len() > 0 ? mapTypeInEm(ref em, c.templateArgs[0]) : "Item";
            if e.args.len() == 0 { return "{bt} \{\}"; }
            return "{bt}.new({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::make_pair" || q == "std::make_tuple" {
            return "({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::clamp" || q == "glm::clamp" {
            return "clamp({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::min" || q == "glm::min" {
            return "min({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::max" || q == "glm::max" {
            return "max({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::swap" && e.args.len() == 2 {
            let a = emitExpr(ref em, e.args[0]);
            let b = emitExpr(ref em, e.args[1]);
            return "swap(ref {a}, ref {b})";
        }
        if q == "std::abs" || q == "std::fabs" || q == "glm::abs" {
            return "abs({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::sqrt" || q == "glm::sqrt" {
            return "sqrt({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::floor" || q == "glm::floor" {
            return "floor({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::ceil" || q == "glm::ceil" {
            return "ceil({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::round" || q == "glm::round" {
            return "round({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "std::sin" || q == "std::cos" || q == "std::tan" || q == "std::atan2" || q == "std::pow" {
            let fnName = q.sub(5, q.len());
            return "{fnName}({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "glm::dot" { return "dot({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::cross" { return "cross({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::length" { return "length({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::normalize" {
            if e.args.len() == 1 { return "{emitExpr(ref em, e.args[0])}.normalized()"; }
        }
        if q == "glm::distance" { return "distance({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::mix" || q == "std::lerp" { return "lerp({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::radians" && e.args.len() == 1 { return "({emitExpr(ref em, e.args[0])}).deg.rad"; }
        if q == "glm::degrees" && e.args.len() == 1 { return "({emitExpr(ref em, e.args[0])}).rad.deg"; }
        if q == "glm::inverse" && e.args.len() == 1 { return "{emitExpr(ref em, e.args[0])}.inverse()"; }
        if q == "glm::vec2" || q == "vec2" { return "vec2({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::vec3" || q == "vec3" { return "vec3({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::vec4" || q == "vec4" { return "vec4({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::ivec2" || q == "ivec2" { return "ivec2({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::ivec3" || q == "ivec3" { return "ivec3({emitArgList(ref em, e.args, List<bool>())})"; }
        if q == "glm::mat3" || q == "mat3" {
            if e.args.len() == 1 { return "mat3.identity()"; }
            return "mat3({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "glm::mat4" || q == "mat4" {
            if e.args.len() == 1 { return "mat4.identity()"; }
            return "mat4({emitArgList(ref em, e.args, List<bool>())})";
        }
        if q == "glm::quat" || q == "quat" {
            if e.args.len() == 0 { return "quat.identity()"; }
            if e.args.len() == 4 {
                // glm::quat(w, x, y, z) -> quat.new(x, y, z, w)
                let w = emitExpr(ref em, e.args[0]);
                let x = emitExpr(ref em, e.args[1]);
                let y = emitExpr(ref em, e.args[2]);
                let z = emitExpr(ref em, e.args[3]);
                return "quat.new({x}, {y}, {z}, {w})";
            }
        }
        if q == "assert" {
            let cond = e.args.len() > 0 ? emitExpr(ref em, e.args[0]) : "true";
            return "assert({cond}, \"assertion failed\")";
        }
        if q == "std::sort" && e.args.len() >= 2 {
            // std::sort(xs.begin(), xs.end(), ...)
            let a0 = em.tree.exprs[e.args[0]];
            if a0.kind == cppast.EK_CALL && a0.lhs >= 0 && em.tree.exprs[a0.lhs].kind == cppast.EK_MEMBER {
                let target = emitExpr(ref em, em.tree.exprs[a0.lhs].lhs);
                if e.args.len() == 3 {
                    let cmp = emitExpr(ref em, e.args[2]);
                    return "ref {target}.sortByInPlace({cmp})";
                }
                return "ref {target}.sort()";
            }
        }
        if q == "std::reverse" && e.args.len() == 2 {
            let a0 = em.tree.exprs[e.args[0]];
            if a0.kind == cppast.EK_CALL && a0.lhs >= 0 && em.tree.exprs[a0.lhs].kind == cppast.EK_MEMBER {
                let target = emitExpr(ref em, em.tree.exprs[a0.lhs].lhs);
                return "ref {target}.reverse()";
            }
        }
        if q == "std::numeric_limits::max" || q == "std::numeric_limits::min" {
            let bt = c.templateArgs.len() > 0 ? mapTypeInEm(ref em, c.templateArgs[0]) : "int";
            return q.endsWith("::max") ? "{bt}.max" : "{bt}.min";
        }
        if (q == "printf" || q == "std::printf") && e.args.len() >= 1 {
            let line = printfLine(ref em, e.args, 0);
            if line != null { return line.0 ? "print({line.1})" : "printRaw({line.1})"; }
            return "print({emitArgList(ref em, e.args, List<bool>())})";
        }
        if (q == "fprintf" || q == "std::fprintf") && e.args.len() >= 2 {
            let target = emitExpr(ref em, e.args[0]);
            let line = printfLine(ref em, e.args, 1);
            if line != null {
                if target == "stderr" && line.0 { return "eprint({line.1})"; }
                if target == "stdout" { return line.0 ? "print({line.1})" : "printRaw({line.1})"; }
            }
        }
        if (q == "puts" || q == "std::puts") && e.args.len() == 1 {
            let a = emitExpr(ref em, e.args[0]);
            return "print({a.endsWith(".cstr()") ? a.sub(0, a.len() - 7) : a})";
        }
        if (q == "std::filesystem::exists" || q == "fs::exists") && e.args.len() == 1 {
            typemap.addImport(ref em.stdImports, "std.io.fs");
            return "fs.exists({emitExpr(ref em, e.args[0])})";
        }
        if q == "std::get" && e.args.len() == 1 && c.templateArgs.len() == 1 {
            let inner = emitExpr(ref em, e.args[0]);
            return "{inner}";
        }
        if q == "std::holds_alternative" && e.args.len() == 1 && c.templateArgs.len() == 1 {
            let inner = emitExpr(ref em, e.args[0]);
            let bt = mapTypeInEm(ref em, c.templateArgs[0]);
            return "({inner} is {typemap.variantArmName(bt, 0)})";
        }
    }

    // Member STL calls
    if c.kind == cppast.EK_MEMBER {
        let recv = emitExpr(ref em, c.lhs);
        let m = c.text;
        if (m == "push_back" || m == "emplace_back") && e.args.len() == 1 {
            return "ref {recv}.push({emitExpr(ref em, e.args[0])})";
        }
        if m == "pop_back" && e.args.len() == 0 {
            return "ref {recv}.pop()";
        }
        if (m == "size" || m == "length") && e.args.len() == 0 {
            return "{recv}.len()";
        }
        if m == "empty" && e.args.len() == 0 {
            let rType = em.curVarTypes.get(recv) ?? "";
            if rType == "str" { return "{recv}.isEmpty()"; }
            return "({recv}.len() == 0)";
        }
        if m == "front" && e.args.len() == 0 {
            return "{recv}[0]";
        }
        if m == "back" && e.args.len() == 0 {
            return "{recv}[{recv}.len() - 1]";
        }
        if m == "at" && e.args.len() == 1 {
            return "{recv}[{emitExpr(ref em, e.args[0])}]";
        }
        if m == "data" && e.args.len() == 0 {
            return "{recv}.asSlice().data()";
        }
        if m == "c_str" && e.args.len() == 0 {
            return "{recv}.cstr()";
        }
        if m == "substr" {
            if e.args.len() == 1 {
                let start = emitExpr(ref em, e.args[0]);
                return "{recv}.sub({start}, {recv}.len())";
            }
            if e.args.len() == 2 {
                let start = emitExpr(ref em, e.args[0]);
                let len = emitExpr(ref em, e.args[1]);
                return "{recv}.sub({start}, {start} + {len})";
            }
        }
        if m == "has_value" && e.args.len() == 0 {
            return "({recv} != null)";
        }
        if m == "value_or" && e.args.len() == 1 {
            return "({recv} ?? {emitExpr(ref em, e.args[0])})";
        }
        if m == "value" && e.args.len() == 0 {
            return "{recv}!";
        }
        if m == "lock" && e.args.len() == 0 {
            return "{recv}?.get()";
        }
        if m == "expired" && e.args.len() == 0 {
            return "({recv}?.get() == null)";
        }
        if (m == "count" || m == "contains") && e.args.len() == 1 {
            return "{recv}.has({emitExpr(ref em, e.args[0])})";
        }
        if m == "erase" && e.args.len() == 1 {
            return "ref {recv}.remove({emitExpr(ref em, e.args[0])})";
        }
        if m == "str" && e.args.len() == 0 {
            return "{recv}.str()";
        }
        if m == "dump" {
            typemap.addImport(ref em.stdImports, "std.encoding.json");
            return "json.encode({recv})";
        }
    }
    null
}

// sizeofTypeName maps the type written in `sizeof(T)` to its Bismuth name.
fn sizeofTypeName(str t) : str {
    let c = t.replace("const ", "").replace("struct ", "").trim();
    if c.endsWith("*") { return "int"; }  // a pointer is one machine word
    for row in [
        "i8=char|signed char|int8_t",
        "u8=unsigned char|uint8_t",
        "i16=short|int16_t",
        "u16=unsigned short|uint16_t",
        "i32=int|int32_t",
        "u32=unsigned|unsigned int|uint32_t",
        "i64=long|long long|int64_t|ssize_t|ptrdiff_t|intptr_t",
        "u64=unsigned long|unsigned long long|uint64_t|size_t|uintptr_t",
        "f32=float",
        "f64=double",
        "bool=bool",
    ] {
        let eq = row.find("=") ?? 0;
        for n in row.sub(eq + 1, row.len()).split("|") {
            if n == c { return row.sub(0, eq); }
        }
    }
    typemap.toPascalCase(c)
}

fn isAssignOp(str op) : bool {
    op == "=" || op == "+=" || op == "-=" || op == "*=" || op == "/=" || op == "%=" ||
        op == "&=" || op == "|=" || op == "^=" || op == "<<=" || op == ">>="
}

fn emitExpr(ref Emitter em, int eid) : str {
    if eid < 0 || eid >= em.tree.exprs.len() { return ""; }
    let e = em.tree.exprs[eid];
    let top = em.topExpr;
    em.topExpr = false;

    if e.kind == cppast.EK_INT { return e.text; }
    if e.kind == cppast.EK_FLOAT { return e.text; }
    if e.kind == cppast.EK_BOOL { return e.text; }
    if e.kind == cppast.EK_NULL { return "null"; }
    if e.kind == cppast.EK_THIS { return "self"; }
    if e.kind == cppast.EK_CHAR { return "'{e.text}'"; }
    if e.kind == cppast.EK_STR { return "\"{escapeBiStr(e.text)}\""; }
    if e.kind == cppast.EK_RAW_STR {
        if !e.text.contains("\"") { return "r\"{e.text}\""; }
        return "\"{escapeRawStr(e.text)}\"";
    }
    if e.kind == cppast.EK_IDENT { return emitQualifiedIdent(ref em, e.text); }
    if e.kind == cppast.EK_PAREN { return "({emitExpr(ref em, e.rhs)})"; }

    if e.kind == cppast.EK_UNARY {
        if e.isPostfix {
            let l = emitExpr(ref em, e.lhs);
            if !top && (e.op == "++" || e.op == "--") {
                let h = e.op == "++" ? "cPostInc" : "cPostDec";
                ref em.helpers.set(h, true);
                return "{h}(ref {l})";
            }
            if e.op == "++" { return "{l} += 1"; }
            if e.op == "--" { return "{l} -= 1"; }
            return "{l}{e.op}";
        }
        let r = emitExpr(ref em, e.rhs);
        if !top && (e.op == "++" || e.op == "--") {
            let h = e.op == "++" ? "cPreInc" : "cPreDec";
            ref em.helpers.set(h, true);
            return "{h}(ref {r})";
        }
        if e.op == "++" { return "{r} += 1"; }
        if e.op == "--" { return "{r} -= 1"; }
        if e.op == "*" { return r; }
        if e.op == "&" { return "ref {r}"; }
        return "{e.op}{r}";
    }

    if e.kind == cppast.EK_BINARY {
        // `a = 1, b = 2;` as a statement: each side is a statement of its own
        if top && e.op == "," {
            em.topExpr = true;
            let l = emitExpr(ref em, e.lhs);
            em.topExpr = true;
            let r = emitExpr(ref em, e.rhs);
            return "{l}; {r}";
        }
        if !top && isAssignOp(e.op) {
            ref em.helpers.set("cSet", true);
            let l = emitExpr(ref em, e.lhs);
            let r = emitExpr(ref em, e.rhs);
            if e.op == "=" { return "cSet(ref {l}, {r})"; }
            let bop = e.op.sub(0, e.op.len() - 1);
            return "cSet(ref {l}, {l} {bop} ({r}))";
        }
        // String + / to_string interpolation chain
        if em.optEnabled && e.op == "+" {
            var parts = List<int>();
            var hasStr = false;
            opt.collectStringPlusParts(em.tree, eid, ref parts, ref hasStr);
            if hasStr && parts.len() >= 2 {
                var sb = StrBuf.new();
                ref sb.write("\"");
                for pid in parts {
                    let pe = em.tree.exprs[pid];
                    if pe.kind == cppast.EK_STR {
                        ref sb.write(escapeBiStr(pe.text));
                    } else if pe.kind == cppast.EK_CALL && pe.lhs >= 0 && em.tree.exprs[pe.lhs].kind == cppast.EK_IDENT &&
                        (em.tree.exprs[pe.lhs].text == "std::to_string" || em.tree.exprs[pe.lhs].text == "to_string") && pe.args.len() == 1 {
                        ref sb.write("\{{emitExpr(ref em, pe.args[0])}\}");
                    } else {
                        ref sb.write("\{{emitExpr(ref em, pid)}\}");
                    }
                }
                ref sb.write("\"");
                return sb.str();
            }
        }

        // `s.find(x) != std::string::npos` -> `s.contains(x)` / `s.find(x) != null`
        if (e.op == "!=" || e.op == "==") && (isNposExpr(em.tree, e.rhs) || isNposExpr(em.tree, e.lhs)) {
            let other = isNposExpr(em.tree, e.rhs) ? e.lhs : e.rhs;
            let ex = emitExpr(ref em, other);
            return e.op == "!=" ? "({ex} != null)" : "({ex} == null)";
        }

        // `m.find(k) != m.end()` -> `m.has(k)`
        if (e.op == "!=" || e.op == "==") && isFindCallExpr(em.tree, e.lhs) {
            let rhsE = em.tree.exprs[e.rhs];
            if rhsE.kind == cppast.EK_CALL && rhsE.lhs >= 0 && em.tree.exprs[rhsE.lhs].kind == cppast.EK_MEMBER && em.tree.exprs[rhsE.lhs].text == "end" {
                let fc = em.tree.exprs[e.lhs];
                let recv = emitExpr(ref em, em.tree.exprs[fc.lhs].lhs);
                let key = fc.args.len() > 0 ? emitExpr(ref em, fc.args[0]) : "";
                return e.op == "!=" ? "{recv}.has({key})" : "!{recv}.has({key})";
            }
        }

        var l = emitExpr(ref em, e.lhs);
        var r = emitExpr(ref em, e.rhs);
        // Normalize `float_expr / 2` -> `float_expr / 2.0` when one side is float literal or float expression
        if em.tree.exprs[e.lhs].kind == cppast.EK_FLOAT && em.tree.exprs[e.rhs].kind == cppast.EK_INT {
            r = "{r}.0";
        } else if em.tree.exprs[e.rhs].kind == cppast.EK_FLOAT && em.tree.exprs[e.lhs].kind == cppast.EK_INT {
            l = "{l}.0";
        }
        return "{l} {e.op} {r}";
    }

    if e.kind == cppast.EK_TERNARY {
        return "{emitExpr(ref em, e.cond)} ? {emitExpr(ref em, e.lhs)} : {emitExpr(ref em, e.rhs)}";
    }

    if e.kind == cppast.EK_MEMBER {
        let recv = emitExpr(ref em, e.lhs);
        // `it->second` / `p.first` / `p.second` -> `.0` / `.1`
        if e.text == "first" { return "{recv}.0"; }
        if e.text == "second" { return "{recv}.1"; }
        let memBi = typemap.toCamelCase(e.text);
        return "{recv}.{memBi}";
    }

    if e.kind == cppast.EK_INDEX {
        let lhsStr = emitExpr(ref em, e.lhs);
        let rhsStr = emitExpr(ref em, e.rhs);
        if em.curElemVar != "" && lhsStr == em.curElemList && rhsStr == em.curElemIdx {
            return em.curElemVar;
        }
        return "{lhsStr}[{rhsStr}]";
    }

    if e.kind == cppast.EK_CALL {
        let sp = emitSpecialCall(ref em, e);
        if sp != null { return sp; }
        var isMut = false;
        var argRefs = List<bool>();
        resolveCallRefFlags(em, e.lhs, ref isMut, ref argRefs);
        let calleeStr = emitExpr(ref em, e.lhs);
        let argsStr = emitArgList(ref em, e.args, argRefs);
        let callStr = "{calleeStr}({argsStr})";
        return isMut ? "ref {callStr}" : callStr;
    }

    if e.kind == cppast.EK_INIT_LIST {
        if e.lhs >= 0 {
            let tyName = emitExpr(ref em, e.lhs);
            if e.args.len() == 0 { return "{tyName} \{\}"; }
            // Check designated initializers or positional fields from SymbolIndex
            var hasNames = false;
            for fn0 in e.fieldNames {
                if fn0 != "" { hasNames = true; }
            }
            if hasNames {
                var fparts = List<str>();
                for i, a in e.args {
                    let fn0 = i < e.fieldNames.len() ? e.fieldNames[i] : "";
                    let fv = emitExpr(ref em, a);
                    if fn0 != "" {
                        ref fparts.push("{typemap.toCamelCase(fn0)}: {fv}");
                    } else {
                        ref fparts.push(fv);
                    }
                }
                return "{tyName} \{ {fparts.join(", ")} \}";
            }
            // Match positional fields via SymbolIndex
            let cleanT = typemap.baseTypeName(tyName);
            for te in em.sym.types {
                if (te.biName == cleanT || te.cppName == cleanT) && te.fields.len() >= e.args.len() {
                    var fparts = List<str>();
                    for i, a in e.args {
                        ref fparts.push("{te.fields[i].biName}: {emitExpr(ref em, a)}");
                    }
                    return "{tyName} \{ {fparts.join(", ")} \}";
                }
            }
            return "{tyName}({emitArgList(ref em, e.args, List<bool>())})";
        }
        return "[{emitArgList(ref em, e.args, List<bool>())}]";
    }

    if e.kind == cppast.EK_CAST {
        let bt = mapTypeInEm(ref em, e.typeId);
        let inner = emitExpr(ref em, e.rhs);
        if em.optEnabled && e.rhs >= 0 {
            let rk = em.tree.exprs[e.rhs].kind;
            if rk == cppast.EK_INT && (bt == "int" || bt == "i64") { return inner; }
            if rk == cppast.EK_FLOAT && bt == "f32" { return inner; }
        }
        // A pointer cast (`(T *)p`) has no Bismuth form: references keep their type
        if bt.endsWith("?") || bt.startsWith("ref ") || bt.startsWith("*") {
            ref em.note(e.line, "pointer cast to {bt} dropped");
            return inner;
        }
        return "{bt}({inner})";
    }

    if e.kind == cppast.EK_LAMBDA {
        var ps = List<str>();
        for pr in e.lambdaParams {
            let bt = mapTypeInEm(ref em, pr.typeId);
            let pn = typemap.toCamelCase(pr.name);
            let pm = pr.typeId >= 0 ? typemap.paramMode(em.tree.types[pr.typeId], bt) : "";
            if bt == "" {
                ref ps.push(pn);
            } else if pm != "" {
                ref ps.push("{pm} {bt} {pn}");
            } else {
                ref ps.push("{bt} {pn}");
            }
        }
        let head = ps.len() == 1 && !ps[0].contains(" ") ? ps[0] : "({ps.join(", ")})";
        if e.lambdaBody >= 0 && e.lambdaBody < em.tree.stmts.len() {
            let bs = em.tree.stmts[e.lambdaBody];
            if bs.kind == cppast.SK_BLOCK && bs.stmts.len() == 1 {
                let s0 = em.tree.stmts[bs.stmts[0]];
                if s0.kind == cppast.SK_RETURN && s0.expr >= 0 {
                    return "{head} => {emitExpr(ref em, s0.expr)}";
                }
                if s0.kind == cppast.SK_EXPR && s0.expr >= 0 {
                    return "{head} => \{ {emitExpr(ref em, s0.expr)}; \}";
                }
            }
        }
        return "{head} => \{ /* TODO(cpp2bi): lambda body */ \}";
    }

    if e.kind == cppast.EK_NEW {
        let bt = mapTypeInEm(ref em, e.typeId);
        ref em.note(e.line, "C++ `new {bt}` converted to `new {bt} \{\}` (Shared<{bt}>)");
        if e.args.len() == 0 { return "new {bt} \{\}"; }
        return "new {bt}.new({emitArgList(ref em, e.args, List<bool>())})";
    }

    if e.kind == cppast.EK_DELETE {
        return "/* delete {emitExpr(ref em, e.rhs)} (managed by Bismuth) */";
    }

    if e.kind == cppast.EK_SIZEOF {
        if e.text != "" { return "sizeof({sizeofTypeName(e.text)})"; }
        // sizeof of an expression: in C code that is almost always a char buffer, whose size is its length
        ref em.note(e.line, "sizeof(expression) emitted as .len: exact for byte arrays, check others");
        return "{emitExpr(ref em, e.rhs)}.len";
    }

    e.text
}

fn emitStmt(ref Emitter em, int sid) {
    if sid < 0 || sid >= em.tree.stmts.len() { return; }
    if em.curSkipStmts.has(sid) { return; }
    let s = em.tree.stmts[sid];

    if s.kind == cppast.SK_EMPTY { return; }

    if s.kind == cppast.SK_BLOCK {
        if s.isFlat {
            for ch in s.stmts { emitStmt(ref em, ch); }
            return;
        }
        ref em.line("\{");
        em.indent += 1;
        for ch in s.stmts { emitStmt(ref em, ch); }
        em.indent -= 1;
        ref em.line("\}");
        return;
    }

    if s.kind == cppast.SK_BREAK { ref em.line("break;"); return; }
    if s.kind == cppast.SK_CONTINUE { ref em.line("continue;"); return; }

    if s.kind == cppast.SK_RETURN {
        if em.curIsMain {
            if s.expr >= 0 {
                let rv = emitExpr(ref em, s.expr);
                if rv != "0" {
                    typemap.addImport(ref em.stdImports, "std.os");
                    ref em.line("os.exit(i32({rv}));");
                    return;
                }
            }
            ref em.line("return;");
            return;
        }
        if s.expr < 0 {
            ref em.line("return;");
        } else {
            ref em.line("return {emitExpr(ref em, s.expr)};");
        }
        return;
    }

    if s.kind == cppast.SK_VAR {
        // Structured binding `auto [a, b] = expr;`
        if s.varNames.len() > 0 {
            var bnames = List<str>();
            for vn in s.varNames { ref bnames.push(typemap.toCamelCase(vn)); }
            let rhs = s.expr >= 0 ? emitExpr(ref em, s.expr) : "()";
            ref em.line("let ({bnames.join(", ")}) = {rhs};");
            return;
        }
        let vname = typemap.toCamelCase(s.varName);
        let isMut = !em.optEnabled || em.curMutVars.has(s.varName) || em.curMutVars.has(vname);
        let kw = isMut ? "var" : "let";
        var bt = s.varType >= 0 ? mapTypeInEm(ref em, s.varType) : "";
        if bt != "" { ref em.curVarTypes.set(vname, bt); }

        // Check `List<T>.withCapacity(n)` pattern from opt.bi
        let capOpt = em.curReserveCap.get(sid);
        if capOpt != null && bt.startsWith("List<") {
            let capExpr = emitExpr(ref em, capOpt);
            ref em.line("{kw} {vname} = {bt}.withCapacity({capExpr});");
            return;
        }

        if s.expr >= 0 {
            var rhs = emitExpr(ref em, s.expr);
            // If type was explicit numeric like f64 and rhs is int literal or float, keep annotation when needed
            if bt != "" && (bt == "f64" || bt == "i8" || bt == "i16" || bt == "i32" || bt == "u8" || bt == "u16" || bt == "u32" || bt == "u64" || bt.startsWith("List<") || bt.startsWith("Map<") || bt.endsWith("?")) {
                ref em.line("{kw} {bt} {vname} = {rhs};");
            } else {
                ref em.line("{kw} {vname} = {rhs};");
            }
        } else {
            if bt == "" { bt = "int"; }
            ref em.line("{kw} {vname} = {defaultValForTypeInEm(em, bt)};");
        }
        return;
    }

    if s.kind == cppast.SK_EXPR {
        if s.expr < 0 { return; }
        // Check `std::cout << ...` / `std::cerr << ...`
        var target = "";
        var parts = List<int>();
        if opt.collectStreamParts(em.tree, s.expr, ref target, ref parts) {
            let (interp, _) = formatStreamInterpolated(ref em, parts);
            let fnName = (target == "std::cerr" || target == "cerr") ? "eprint" : "print";
            ref em.line("{fnName}({interp});");
            return;
        }
        em.topExpr = true;
        ref em.line("{emitExpr(ref em, s.expr)};");
        return;
    }

    if s.kind == cppast.SK_IF {
        if s.initStmt >= 0 { emitStmt(ref em, s.initStmt); }
        let cond = emitExpr(ref em, s.cond);
        ref em.line("if {cond} \{");
        em.indent += 1;
        emitBodyInsideBlock(ref em, s.thenStmt);
        em.indent -= 1;
        if s.elseStmt >= 0 {
            let es = em.tree.stmts[s.elseStmt];
            if es.kind == cppast.SK_IF {
                // `else if ...`
                var sub = StrBuf.new();
                let savedOut = em.out;
                em.out = sub;
                let savedInd = em.indent;
                em.indent = 0;
                emitStmt(ref em, s.elseStmt);
                let elseText = em.out.str().trim();
                em.out = savedOut;
                em.indent = savedInd;
                ref em.line("\} else {elseText}");
                return;
            }
            ref em.line("\} else \{");
            em.indent += 1;
            emitBodyInsideBlock(ref em, s.elseStmt);
            em.indent -= 1;
        }
        ref em.line("\}");
        return;
    }

    if s.kind == cppast.SK_WHILE {
        let lo = em.mopt.loopOpts.get(sid);
        if lo != null && lo.kind == opt.LOOP_INF {
            ref em.line("loop \{");
        } else {
            ref em.line("while {emitExpr(ref em, s.cond)} \{");
        }
        em.indent += 1;
        emitBodyInsideBlock(ref em, s.bodyStmt);
        em.indent -= 1;
        ref em.line("\}");
        return;
    }

    if s.kind == cppast.SK_DOWHILE {
        ref em.line("loop \{");
        em.indent += 1;
        emitBodyInsideBlock(ref em, s.bodyStmt);
        ref em.line("if !({emitExpr(ref em, s.cond)}) \{ break; \}");
        em.indent -= 1;
        ref em.line("\}");
        return;
    }

    if s.kind == cppast.SK_RANGE_FOR {
        var iterStr = "item";
        var isRefIter = false;
        if s.initStmt >= 0 && s.initStmt < em.tree.stmts.len() {
            let is = em.tree.stmts[s.initStmt];
            if is.varNames.len() >= 2 {
                iterStr = "{typemap.toCamelCase(is.varNames[0])}, {typemap.toCamelCase(is.varNames[1])}";
            } else if is.varName != "" {
                iterStr = typemap.toCamelCase(is.varName);
                isRefIter = is.isRef && !is.isConst;
            }
        }
        let rng = emitExpr(ref em, s.expr);
        let refKw = isRefIter ? "ref " : "";
        ref em.line("for {iterStr} in {refKw}{rng} \{");
        em.indent += 1;
        emitBodyInsideBlock(ref em, s.bodyStmt);
        em.indent -= 1;
        ref em.line("\}");
        return;
    }

    if s.kind == cppast.SK_FOR {
        let lo = em.mopt.loopOpts.get(sid);
        if lo != null {
            if lo.kind == opt.LOOP_INF {
                ref em.line("loop \{");
                em.indent += 1;
                emitBodyInsideBlock(ref em, s.bodyStmt);
                em.indent -= 1;
                ref em.line("\}");
                return;
            }
            if lo.kind == opt.LOOP_RANGE_EXCL || lo.kind == opt.LOOP_RANGE_INCL {
                let op = lo.kind == opt.LOOP_RANGE_INCL ? "..=" : "..";
                let iv = typemap.toCamelCase(lo.iterVar);
                let a = emitExpr(ref em, lo.startExpr);
                let b = emitExpr(ref em, lo.endExpr);
                ref em.line("for {iv} in {a}{op}{b} \{");
                em.indent += 1;
                emitBodyInsideBlock(ref em, s.bodyStmt);
                em.indent -= 1;
                ref em.line("\}");
                return;
            }
            if lo.kind == opt.LOOP_ELEM || lo.kind == opt.LOOP_ELEM_REF {
                let lst = emitExpr(ref em, lo.listExpr);
                let refKw = lo.kind == opt.LOOP_ELEM_REF ? "ref " : "";
                let prevList = em.curElemList;
                let prevIdx = em.curElemIdx;
                let prevVar = em.curElemVar;
                em.curElemList = lst;
                em.curElemIdx = typemap.toCamelCase(lo.iterVar);
                em.curElemVar = lo.elemVar;
                ref em.line("for {lo.elemVar} in {refKw}{lst} \{");
                em.indent += 1;
                emitBodyInsideBlock(ref em, s.bodyStmt);
                em.indent -= 1;
                ref em.line("\}");
                em.curElemList = prevList;
                em.curElemIdx = prevIdx;
                em.curElemVar = prevVar;
                return;
            }
        }
        // General C for -> init + while
        if s.initStmt >= 0 { emitStmt(ref em, s.initStmt); }
        let cond = s.cond >= 0 ? emitExpr(ref em, s.cond) : "true";
        ref em.line("while {cond} \{");
        em.indent += 1;
        emitBodyInsideBlock(ref em, s.bodyStmt);
        if s.step >= 0 {
            em.topExpr = true;
            ref em.line("{emitExpr(ref em, s.step)};");
        }
        em.indent -= 1;
        ref em.line("\}");
        return;
    }

    if s.kind == cppast.SK_SWITCH {
        let sel = emitExpr(ref em, s.expr);
        ref em.line("match {sel} \{");
        em.indent += 1;
        var hasDefault = false;
        for c in s.cases {
            if c.isDefault { hasDefault = true; }
            var pats = List<str>();
            for v in c.values { ref pats.push(emitExpr(ref em, v)); }
            if c.isDefault { ref pats.push("_"); }
            if pats.len() == 0 { continue; }
            // Check if all stmts are just a single stmt + optional break
            var bodyStmts = List<int>();
            for cs in c.stmts {
                if em.tree.stmts[cs].kind != cppast.SK_BREAK { ref bodyStmts.push(cs); }
            }
            let pat = pats.join(" | ");
            if bodyStmts.len() == 0 {
                ref em.line("{pat} => \{\},");
            } else {
                ref em.line("{pat} => \{");
                em.indent += 1;
                for cs in bodyStmts { emitStmt(ref em, cs); }
                em.indent -= 1;
                ref em.line("\},");
            }
        }
        if !hasDefault { ref em.line("_ => \{\},"); }
        em.indent -= 1;
        ref em.line("\}");
        return;
    }

    if s.kind == cppast.SK_TRY {
        ref em.note(s.line, "C++ try/catch block emitted as body; migrate error paths to Bismuth `T ! E`");
        ref em.line("// TODO(cpp2bi): migrate try/catch to Bismuth Result (`T ! E`)");
        emitBodyInsideBlock(ref em, s.bodyStmt);
        return;
    }

    if s.kind == cppast.SK_THROW {
        ref em.note(s.line, "C++ `throw` converted to `panic(...)`");
        let msg = s.expr >= 0 ? emitExpr(ref em, s.expr) : "\"error\"";
        ref em.line("panic(\"\{ {msg} \}\");");
        return;
    }

    if s.kind == cppast.SK_RAW {
        ref em.note(s.line, "unparsed C++ statement preserved as comment");
        ref em.line("// TODO(cpp2bi): {s.rawText}");
    }
}

fn emitBodyInsideBlock(ref Emitter em, int sid) {
    emitBlockStatements(ref em, sid, false);
}

fn emitBlockStatements(ref Emitter em, int sid, bool isFnBody) {
    if sid < 0 || sid >= em.tree.stmts.len() { return; }
    let s = em.tree.stmts[sid];
    if s.kind == cppast.SK_BLOCK {
        let n = s.stmts.len();
        for i, ch in s.stmts {
            if isFnBody && em.curDropLastReturn && i == n - 1 {
                let last = em.tree.stmts[ch];
                if last.kind == cppast.SK_RETURN && last.expr >= 0 {
                    ref em.line(emitExpr(ref em, last.expr));
                    continue;
                }
            }
            emitStmt(ref em, ch);
        }
        return;
    }
    emitStmt(ref em, sid);
}

fn emitFuncDecl(ref Emitter em, int did, bool inStruct) {
    let d = em.tree.decls[did];
    if d.kind != cppast.DK_FUNC { return; }

    // Skip boilerplate `operator==`/`operator!=` when optimization is on
    if em.optEnabled && d.isOperator && (d.opSym == "==" || d.opSym == "!=") { return; }
    if em.optEnabled && d.isDtor && d.bodyStmt < 0 { return; }
    // Non-virtual prototype with no body cannot exist in Bismuth (skip bodyless forward prototypes)
    if d.bodyStmt < 0 && !d.isPureVirtual && !d.isVirtual { return; }

    emitDoc(ref em, d.doc);

    var fnName = typemap.toCamelCase(d.name);
    var retType = d.retTypeId >= 0 ? mapTypeInEm(ref em, d.retTypeId) : "void";
    if d.isCtor {
        fnName = "new";
        retType = em.curStructBi;
    } else if d.isDtor {
        fnName = "drop";
        retType = "void";
    } else if d.isOperator {
        if d.opSym == "+" { fnName = "opAdd"; } else if d.opSym == "-" { fnName = d.params.len() == 0 ? "opNeg" : "opSub"; } else if d.opSym == "*" { fnName = "opMul"; } else if d.opSym == "/" { fnName = "opDiv"; } else if d.opSym == "%" { fnName = "opMod"; } else if d.opSym == "<" { fnName = "opCmp"; retType = "int"; } else {
            ref em.note(d.line, "C++ operator `{d.opSym}` needs manual Bismuth method mapping");
            fnName = "opCustom";
        }
    }
    if d.name == "main" && !inStruct {
        fnName = "main";
        retType = "void";
    }
    // Disambiguate C++ overloaded function/method names (Bismuth has no overloading)
    if inStruct {
        let cnt = em.usedMethodNames.get(fnName) ?? 0;
        ref em.usedMethodNames.set(fnName, cnt + 1);
        if cnt > 0 { fnName = "{fnName}{cnt + 1}"; }
    } else {
        let cnt = em.usedFuncNames.get(fnName) ?? 0;
        ref em.usedFuncNames.set(fnName, cnt + 1);
        if cnt > 0 { fnName = "{fnName}{cnt + 1}"; }
    }

    var sigParams = List<str>();
    em.curVarTypes = Map<str, str>();

    if inStruct && !d.isStatic && !d.isCtor && !d.isFriend {
        if d.isDtor {
            ref sigParams.push("ref self");
        } else if d.isOperator {
            ref sigParams.push("self");
        } else {
            let mutOpt = em.mopt.methodRefSelf.get(did);
            let isMut = mutOpt != null ? mutOpt == 1 : !d.isConst;
            ref sigParams.push(isMut ? "ref self" : "view self");
        }
    }

    for i, pr in d.params {
        if pr.isVariadic { continue; }
        let bt = mapTypeInEm(ref em, pr.typeId);
        let pn = pr.name != "" ? typemap.toCamelCase(pr.name) : "p{i}";
        let pm = pr.typeId >= 0 ? typemap.paramMode(em.tree.types[pr.typeId], bt) : "";
        ref em.curVarTypes.set(pn, bt);
        var pstr = pm != "" ? "{pm} {bt} {pn}" : "{bt} {pn}";
        if pr.defaultExpr >= 0 {
            pstr = "{pstr} = {emitExpr(ref em, pr.defaultExpr)}";
        }
        ref sigParams.push(pstr);
    }

    var prefix = "";
    if d.isPriv && !inStruct { prefix = "priv "; }
    if inStruct && d.isVirtual { prefix = "{prefix}virtual "; }
    var tpStr = "";
    if d.templateParams.len() > 0 { tpStr = "<{d.templateParams.join(", ")}>"; }
    let retSuffix = (retType != "" && retType != "void") ? " : {retType}" : "";

    // Pure virtual signature with no body inside struct
    if d.isPureVirtual || d.bodyStmt < 0 {
        ref em.line("{prefix}fn {fnName}{tpStr}({sigParams.join(", ")}){retSuffix};");
        return;
    }

    // Set function context
    let fOpt = em.mopt.funcOpts.get(did);
    if fOpt != null {
        em.curMutVars = fOpt.mutatedVars;
        em.curSkipStmts = fOpt.skipStmts;
        em.curReserveCap = fOpt.reserveCapByStmt;
        em.curDropLastReturn = em.optEnabled && fOpt.dropLastReturn && retType != "void" && !d.isCtor;
    } else {
        em.curMutVars = Map<str, int>();
        em.curSkipStmts = Map<int, int>();
        em.curReserveCap = Map<int, int>();
        em.curDropLastReturn = false;
    }
    em.curRetType = retType;
    em.curIsMethod = inStruct && !d.isStatic && !d.isCtor;
    em.curIsCtor = d.isCtor;
    em.curIsMain = d.name == "main" && !inStruct;

    ref em.line("{prefix}fn {fnName}{tpStr}({sigParams.join(", ")}){retSuffix} \{");
    em.indent += 1;

    if d.isCtor {
        // Construct `var instance = Struct { field: val, ... };` from member initializer list
        var initFields = List<str>();
        for it in d.inits {
            let fn0 = em.curFields.get(it.fieldName) ?? typemap.toCamelCase(it.fieldName);
            if it.args.len() == 1 {
                ref initFields.push("{fn0}: {emitExpr(ref em, it.args[0])}");
            } else if it.args.len() > 1 {
                ref initFields.push("{fn0}: ({emitArgList(ref em, it.args, List<bool>())})");
            }
        }
        let bodyEmpty = d.bodyStmt < 0 || em.tree.stmts[d.bodyStmt].stmts.len() == 0;
        if bodyEmpty {
            ref em.line("{em.curStructBi} \{ {initFields.join(", ")} \}");
        } else {
            ref em.line("var res = {em.curStructBi} \{ {initFields.join(", ")} \};");
            // Temporarily treat fields as `res.field`? Simpler: emit body and return `res`
            emitBodyInsideBlock(ref em, d.bodyStmt);
            ref em.line("res");
        }
    } else {
        emitBlockStatements(ref em, d.bodyStmt, true);
    }

    em.indent -= 1;
    ref em.line("\}");
    em.curIsMethod = false;
    em.curIsCtor = false;
    em.curIsMain = false;
    em.curDropLastReturn = false;
}

fn emitStructDecl(ref Emitter em, int did) {
    let d = em.tree.decls[did];
    let biName = typemap.toPascalCase(d.name);
    if biName == "" { return; }

    // Drop C++ Hasher structs (`struct TypeIdHasher { size_t operator()(...) }`)
    if em.optEnabled && d.name.endsWith("Hasher") && d.children.len() == 1 {
        let ch = em.tree.decls[d.children[0]];
        if ch.kind == cppast.DK_FUNC && ch.isOperator && ch.opSym == "()" { return; }
    }

    emitDoc(ref em, d.doc);
    var tpStr = "";
    if d.templateParams.len() > 0 { tpStr = "<{d.templateParams.join(", ")}>"; }
    var baseStr = "";
    if d.baseClasses.len() > 0 {
        let baseBi = typemap.toPascalCase(typemap.baseTypeName(d.baseClasses[0]));
        baseStr = " : {baseBi}";
        if d.baseClasses.len() > 1 {
            ref em.note(d.line, "{d.name} has multiple bases; Bismuth supports single inheritance (kept `{baseBi}`)");
        }
    }
    let privStr = d.isPriv ? "priv " : "";

    em.curStructCpp = d.name;
    em.curStructBi = biName;
    em.curFields = Map<str, str>();
    em.curMethods = Map<str, str>();
    em.usedMethodNames = Map<str, int>();

    var fields = List<int>();
    var virtualMethods = List<int>();
    var implMethods = List<int>();

    for ch in d.children {
        let cd = em.tree.decls[ch];
        if cd.kind == cppast.DK_VAR {
            ref fields.push(ch);
            ref em.curFields.set(cd.name, typemap.toCamelCase(cd.name));
        } else if cd.kind == cppast.DK_FUNC {
            ref em.curMethods.set(cd.name, typemap.toCamelCase(cd.name));
            if cd.isVirtual || cd.isPureVirtual {
                ref virtualMethods.push(ch);
            } else {
                ref implMethods.push(ch);
            }
        }
    }

    ref em.line("{privStr}struct {biName}{tpStr}{baseStr} \{");
    em.indent += 1;
    for fid in fields {
        let fd = em.tree.decls[fid];
        emitDoc(ref em, fd.doc);
        let bt = mapTypeInEm(ref em, fd.typeId);
        let fnBi = typemap.toCamelCase(fd.name);
        let fpriv = fd.isPriv ? "priv " : "";
        let defVal = fd.initExpr >= 0 ? emitExpr(ref em, fd.initExpr) : defaultValForTypeInEm(em, bt);
        ref em.line("{fpriv}{bt} {fnBi} = {defVal};");
    }
    for vid in virtualMethods {
        if fields.len() > 0 { ref em.line(""); }
        emitFuncDecl(ref em, vid, true);
    }
    em.indent -= 1;
    ref em.line("\}");

    if implMethods.len() > 0 {
        ref em.line("");
        ref em.line("impl{tpStr} {biName}{tpStr} \{");
        em.indent += 1;
        for i, mid in implMethods {
            if i > 0 { ref em.line(""); }
            emitFuncDecl(ref em, mid, true);
        }
        em.indent -= 1;
        ref em.line("\}");
    }

    em.curStructCpp = "";
    em.curStructBi = "";
    em.curFields = Map<str, str>();
    em.curMethods = Map<str, str>();
    em.usedMethodNames = Map<str, int>();
}

// isCConstName: an all-caps C name such as `MAX_LINES` or `PAINT_TEXT2`.
fn isCConstName(view str q) : bool {
    if q.len() < 2 { return false; }
    var letters = 0;
    for b in q.bytes() {
        if b >= 65 && b <= 90 { letters += 1; } else if !(b == 95 || (b >= 48 && b <= 57)) { return false; }
    }
    letters > 0
}

fn emitEnumDecl(ref Emitter em, int did) {
    let d = em.tree.decls[did];
    if d.name == "" {
        // C's `enum { A, B = 4, C };` names integer constants: one `const` each
        emitDoc(ref em, d.doc);
        var base = "0";
        var off = 0;
        for i, v in d.enumNames {
            let ve = i < d.enumVals.len() ? d.enumVals[i] : -1;
            if ve >= 0 {
                base = emitExpr(ref em, ve);
                off = 0;
            }
            let val = off == 0 ? base : (base == "0" ? "{off}" : "{base} + {off}");
            ref em.line("const {typemap.toScreamingCase(v)} = {val};");
            off += 1;
        }
        return;
    }
    let biName = typemap.toPascalCase(d.name);
    if biName == "" { return; }
    emitDoc(ref em, d.doc);
    var items = List<str>();
    for v in d.enumNames { ref items.push(typemap.toPascalCase(v)); }
    let privStr = d.isPriv ? "priv " : "";
    ref em.line("{privStr}enum {biName} \{ {items.join(", ")} \}");
}

fn emitModule(view project.ModuleUnit u, view project.SymbolIndex sym, view opt.ModuleOpt mopt, bool optEnabled) : EmitResult {
    var em = Emitter {
        tree: u.tree,
        unit: u,
        sym: sym,
        mopt: mopt,
        optEnabled: optEnabled,
    };
    for imp in u.imports { ref em.addProjImport(imp); }

    // Emit declarations into a body buffer first so `stdImports`, `projImports`,
    // and `variants` are all populated before writing the module header.
    let bodyBuf = StrBuf.new();
    em.out = bodyBuf;

    for did in u.decls {
        let d = u.tree.decls[did];
        if d.kind == cppast.DK_USING_NS { continue; }
        if d.kind == cppast.DK_STRUCT || d.kind == cppast.DK_CLASS {
            emitStructDecl(ref em, did);
            ref em.line("");
        } else if d.kind == cppast.DK_ENUM {
            emitEnumDecl(ref em, did);
            ref em.line("");
        } else if d.kind == cppast.DK_USING || d.kind == cppast.DK_TYPEDEF {
            let alias = typemap.toPascalCase(d.name);
            let target = mapTypeInEm(ref em, d.typeId);
            if alias != "" && target != "" && alias != target {
                emitDoc(ref em, d.doc);
                ref em.line("type {alias} = {target};");
                ref em.line("");
            }
        } else if d.kind == cppast.DK_VAR || d.kind == cppast.DK_MACRO_CONST {
            let cname = typemap.toScreamingCase(d.name);
            let val = d.initExpr >= 0 ? emitExpr(ref em, d.initExpr) : "0";
            emitDoc(ref em, d.doc);
            if d.isConst || d.isConstexpr || d.kind == cppast.DK_MACRO_CONST {
                ref em.line("const {cname} = {val};");
            } else {
                let bt = mapTypeInEm(ref em, d.typeId);
                ref em.line("const {cname} = {val}; // global {bt}");
            }
            ref em.line("");
        } else if d.kind == cppast.DK_FUNC {
            emitFuncDecl(ref em, did, false);
            ref em.line("");
        } else if d.kind == cppast.DK_RAW {
            ref em.note(d.line, "unparsed declaration preserved as comment");
            ref em.line("// TODO(cpp2bi): {d.rawText}");
        }
    }

    let bodyStr = em.out.str();

    // Assemble final file: header comment + imports + synthesized variants + body
    var full = StrBuf.new();
    var origins = List<str>();
    if u.headerPath != "" { ref origins.push(u.headerPath); }
    if u.sourcePath != "" { ref origins.push(u.sourcePath); }
    ref full.write("// {u.modPath}: transpiled from {origins.join(", ")}\n\n");

    var stdSorted = em.stdImports.clone();
    ref stdSorted.sort();
    for si in stdSorted { ref full.write("import {si};\n"); }
    var projSorted = em.projImports.clone();
    ref projSorted.sort();
    for pi in projSorted { ref full.write("import {pi};\n"); }
    if stdSorted.len() > 0 || projSorted.len() > 0 { ref full.write("\n"); }

    for v in em.variants {
        var armStrs = List<str>();
        for arm in v.arms { ref armStrs.push("{arm.name}({arm.biType} val)"); }
        ref full.write("enum {v.name} \{ {armStrs.join(", ")} \}\n\n");
    }

    ref full.write(bodyStr);
    if em.helpers.len() > 0 {
        ref full.write("\n// C expression helpers (value of ++, -- and = inside expressions)\n");
        if em.helpers.has("cPreInc") { ref full.write("priv fn cPreInc<T>(ref T x) : T \{ x += 1; x \}\n"); }
        if em.helpers.has("cPostInc") { ref full.write("priv fn cPostInc<T>(ref T x) : T \{ let v = x; x += 1; v \}\n"); }
        if em.helpers.has("cPreDec") { ref full.write("priv fn cPreDec<T>(ref T x) : T \{ x -= 1; x \}\n"); }
        if em.helpers.has("cPostDec") { ref full.write("priv fn cPostDec<T>(ref T x) : T \{ let v = x; x -= 1; v \}\n"); }
        if em.helpers.has("cSet") { ref full.write("priv fn cSet<T>(ref T x, T v) : T \{ x = v; v \}\n"); }
    }

    var allImps = List<str>();
    for s in stdSorted { ref allImps.push(s); }
    for p in projSorted { ref allImps.push(p); }

    EmitResult {
        source: full.str(),
        notes: em.notes,
        imports: allImps,
    }
}
