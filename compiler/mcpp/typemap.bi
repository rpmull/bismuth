// mcpp.typemap: naming normalization, C++ -> Bismuth type mapping,
// stdlib/GLM mappings, and synthesized enum definitions for std::variant.

import mcpp.cppast;

struct VariantArm {
    str name = "";
    str biType = "";
}

struct VariantEnumDef {
    str name = "";
    List<VariantArm> arms = List<VariantArm>();
}

fn isBismuthKeyword(view str s) : bool {
    if s == "fn" || s == "let" || s == "var" || s == "ref" || s == "view" || s == "struct" || s == "enum" || s == "impl" { return true; }
    if s == "type" || s == "distinct" || s == "trait" || s == "import" || s == "as" || s == "is" || s == "in" || s == "from" { return true; }
    if s == "if" || s == "else" || s == "for" || s == "while" || s == "loop" || s == "match" || s == "return" || s == "break" { return true; }
    if s == "continue" || s == "defer" || s == "spawn" || s == "await" || s == "async" || s == "parallel" || s == "reduce" { return true; }
    if s == "true" || s == "false" || s == "null" || s == "self" || s == "super" || s == "new" || s == "priv" || s == "const" { return true; }
    if s == "unsafe" || s == "extern" || s == "virtual" || s == "packed" || s == "comptime" || s == "never" { return true; }
    if s == "int" || s == "byte" || s == "float" || s == "bool" || s == "char" || s == "str" || s == "void" { return true; }
    if s == "i8" || s == "i16" || s == "i32" || s == "i64" || s == "u8" || s == "u16" || s == "u32" || s == "u64" { return true; }
    if s == "f32" || s == "f64" || s == "vec2" || s == "vec3" || s == "vec4" || s == "ivec2" || s == "ivec3" || s == "mat3" || s == "mat4" || s == "quat" { return true; }
    false
}

fn escapeKeyword(view str s) : str {
    if isBismuthKeyword(s) { return "{s}Val"; }
    "{s}"
}

fn isUpperByte(u8 c) : bool { c >= 65 && c <= 90 }
fn isLowerByte(u8 c) : bool { c >= 97 && c <= 122 }
fn isDigitByte(u8 c) : bool { c >= 48 && c <= 57 }

fn toLowerAscii(u8 c) : u8 { isUpperByte(c) ? u8(int(c) + 32) : c }
fn toUpperAscii(u8 c) : u8 { isLowerByte(c) ? u8(int(c) - 32) : c }

fn splitWords(view str s0) : List<str> {
    var s = "{s0}";
    if s.startsWith("m_") || s.startsWith("s_") || s.startsWith("g_") { s = s.sub(2, s.len()); }
    while s.startsWith("_") && s.len() > 1 { s = s.sub(1, s.len()); }
    var words = List<str>();
    var cur = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 95 || c == 45 {
            if cur.len() > 0 {
                ref words.push(ref cur.take());
            }
            i += 1;
            continue;
        }
        // Split camelCase boundary: lower -> Upper, or acronym -> Upper+lower
        if cur.len() > 0 && isUpperByte(c) {
            let prev = s.byteAt(i - 1);
            let nextLower = i + 1 < s.len() && isLowerByte(s.byteAt(i + 1));
            if isLowerByte(prev) || isDigitByte(prev) || (isUpperByte(prev) && nextLower) {
                ref words.push(ref cur.take());
            }
        }
        ref cur.writeByte(c);
        i += 1;
    }
    if cur.len() > 0 { ref words.push(ref cur.take()); }
    words
}

fn lowerWord(view str w) : str {
    var b = StrBuf.new();
    for i in 0..w.len() { ref b.writeByte(toLowerAscii(w.byteAt(i))); }
    b.str()
}

fn capWord(view str w) : str {
    if w == "" { return ""; }
    var b = StrBuf.new();
    ref b.writeByte(toUpperAscii(w.byteAt(0)));
    for i in 1..w.len() { ref b.writeByte(toLowerAscii(w.byteAt(i))); }
    b.str()
}

fn toCamelCase(view str s) : str {
    if s == "" { return "v"; }
    let ws = splitWords(s);
    if ws.len() == 0 { return "v"; }
    var b = StrBuf.new();
    ref b.write(lowerWord(ws[0]));
    for i in 1..ws.len() { ref b.write(capWord(ws[i])); }
    escapeKeyword(b.str())
}

fn toPascalCase(view str s) : str {
    if s == "" { return "Type"; }
    let ws = splitWords(s);
    if ws.len() == 0 { return "Type"; }
    var b = StrBuf.new();
    for w in ws { ref b.write(capWord(w)); }
    let out = b.str();
    if isBismuthKeyword(out) { return "{out}Type"; }
    out
}

fn toScreamingCase(view str s) : str {
    if s == "" { return "CONST"; }
    let ws = splitWords(s);
    if ws.len() == 0 { return "CONST"; }
    var parts = List<str>();
    for w in ws {
        var b = StrBuf.new();
        for i in 0..w.len() { ref b.writeByte(toUpperAscii(w.byteAt(i))); }
        ref parts.push(b.str());
    }
    let out = parts.join("_");
    if isBismuthKeyword(out) { return "{out}_VAL"; }
    out
}

fn toModuleName(view str s0) : str {
    var b = StrBuf.new();
    for i in 0..s0.len() {
        let c = s0.byteAt(i);
        if isUpperByte(c) {
            ref b.writeByte(toLowerAscii(c));
        } else if isLowerByte(c) || isDigitByte(c) || c == 95 {
            ref b.writeByte(c);
        } else if c == 45 {
            ref b.writeByte(95);
        }
    }
    var out = b.str();
    if out == "" { out = "mod"; }
    if isDigitByte(out.byteAt(0)) { out = "m_{out}"; }
    if isBismuthKeyword(out) { out = "{out}_mod"; }
    out
}

fn addImport(ref List<str> imports, view str modPath) {
    for existing in imports {
        if existing == modPath { return; }
    }
    ref imports.push("{modPath}");
}

// stripLeadingNs drops leading `std::` / `glm::` / `cm::` etc. when checking unqualified names.
fn stripLeadingColon(view str s) : str {
    s.startsWith("::") ? s.sub(2, s.len()) : "{s}"
}

fn baseTypeName(view str qname) : str {
    let idx = qname.rfind("::");
    if idx != null { return qname.sub(idx + 2, qname.len()); }
    "{qname}"
}

fn isSmallCopyType(view str biType) : bool {
    if biType == "bool" || biType == "char" || biType == "byte" || biType == "int" || biType == "float" { return true; }
    if biType == "i8" || biType == "i16" || biType == "i32" || biType == "i64" { return true; }
    if biType == "u8" || biType == "u16" || biType == "u32" || biType == "u64" { return true; }
    if biType == "f32" || biType == "f64" { return true; }
    if biType == "vec2" || biType == "vec3" || biType == "vec4" || biType == "ivec2" || biType == "ivec3" || biType == "quat" { return true; }
    false
}

fn variantArmName(view str biType, int idx) : str {
    if biType == "bool" { return "Bool"; }
    if biType == "int" || biType == "i64" { return "Int"; }
    if biType == "i32" { return "I32"; }
    if biType == "u32" { return "U32"; }
    if biType == "u64" { return "U64"; }
    if biType == "f32" { return "Float"; }
    if biType == "f64" { return "Double"; }
    if biType == "str" { return "Text"; }
    if biType == "vec2" { return "Vec2"; }
    if biType == "vec3" { return "Vec3"; }
    if biType == "vec4" { return "Vec4"; }
    if biType == "quat" { return "Quat"; }
    if biType.startsWith("List<") { return "ListVal"; }
    let clean = toPascalCase(baseTypeName(biType));
    if clean != "" { return clean; }
    "Arm{idx}"
}

fn registerVariantEnum(view cppast.CppAst tree, view cppast.CppType ty, ref List<str> imports, ref List<VariantEnumDef> variants) : str {
    var arms = List<VariantArm>();
    var sigParts = List<str>();
    var used = Map<str, int>();
    for i, tid in ty.templateArgs {
        let bt = tid >= 0 ? mapType(tree, tid, ref imports, ref variants) : "int";
        var aname = variantArmName(bt, i);
        if used.has(aname) { aname = "{aname}{i}"; }
        ref used.set(aname, 1);
        ref arms.push(VariantArm { name: aname, biType: bt });
        ref sigParts.push(aname);
    }
    // Check if an identical variant enum was already synthesized
    let enumName = "Variant{sigParts.join("")}";
    for v in variants {
        if v.name == enumName { return enumName; }
    }
    ref variants.push(VariantEnumDef { name: enumName, arms: arms });
    enumName
}

// mapType converts a CppType node into a Bismuth type string and records any
// required `std.*` imports or synthesized `std::variant` enum definitions.
fn mapType(view cppast.CppAst tree, int typeId, ref List<str> imports, ref List<VariantEnumDef> variants) : str {
    if typeId < 0 || typeId >= tree.types.len() { return "int"; }
    let ty = tree.types[typeId];
    let q = stripLeadingColon(ty.name);

    var base = "";
    // Fixed array `T arr[N]`
    if ty.arraySize != "" {
        var scalar = ty;
        scalar.arraySize = "";
        let elem = mapScalarType(tree, scalar, ref imports, ref variants);
        return "[{ty.arraySize}]{elem}";
    }
    base = mapScalarType(tree, ty, ref imports, ref variants);
    base
}

fn mapScalarType(view cppast.CppAst tree, view cppast.CppType ty, ref List<str> imports, ref List<VariantEnumDef> variants) : str {
    let q = stripLeadingColon(ty.name);

    // Special C string pointer
    if (q == "char" || q == "const char") && ty.ptrDepth == 1 { return "str"; }

    // Primitives & fixed-width integers
    if q == "void" && ty.ptrDepth == 0 { return "void"; }
    if q == "bool" { return "bool"; }
    if q == "int8_t" || q == "std::int8_t" || q == "signed char" { return "i8"; }
    if q == "uint8_t" || q == "std::uint8_t" || q == "unsigned char" || q == "std::byte" || q == "byte" { return "u8"; }
    if q == "int16_t" || q == "std::int16_t" || q == "short" || q == "short int" || q == "signed short" { return "i16"; }
    if q == "uint16_t" || q == "std::uint16_t" || q == "unsigned short" || q == "unsigned short int" { return "u16"; }
    if q == "int32_t" || q == "std::int32_t" { return "i32"; }
    if q == "uint32_t" || q == "std::uint32_t" || q == "unsigned" || q == "unsigned int" { return "u32"; }
    if q == "int" || q == "int64_t" || q == "std::int64_t" || q == "size_t" || q == "std::size_t" ||
        q == "ptrdiff_t" || q == "std::ptrdiff_t" || q == "ssize_t" || q == "long" || q == "long int" ||
        q == "long long" || q == "long long int" || q == "intptr_t" { return "int"; }
    if q == "uint64_t" || q == "std::uint64_t" || q == "unsigned long" || q == "unsigned long long" ||
        q == "unsigned long long int" || q == "uintptr_t" { return "u64"; }
    if q == "float" { return "f32"; }
    if q == "double" || q == "long double" { return "f64"; }
    if q == "char" { return "u8"; }
    if q == "auto" { return ""; }

    // Strings & streams
    if q == "std::string" || q == "string" || q == "std::string_view" || q == "string_view" ||
        q == "std::filesystem::path" || q == "filesystem::path" || q == "fs::path" { return "str"; }
    if q == "std::stringstream" || q == "std::ostringstream" || q == "ostringstream" || q == "stringstream" { return "StrBuf"; }

    // GLM math types
    if q == "glm::vec2" || q == "vec2" { return "vec2"; }
    if q == "glm::vec3" || q == "vec3" { return "vec3"; }
    if q == "glm::vec4" || q == "vec4" { return "vec4"; }
    if q == "glm::ivec2" || q == "ivec2" { return "ivec2"; }
    if q == "glm::ivec3" || q == "ivec3" { return "ivec3"; }
    if q == "glm::mat3" || q == "mat3" { return "mat3"; }
    if q == "glm::mat4" || q == "mat4" { return "mat4"; }
    if q == "glm::quat" || q == "quat" { return "quat"; }

    // JSON (nlohmann::json)
    if q == "nlohmann::json" || q == "json" {
        addImport(ref imports, "std.encoding.json");
        return "json.Value";
    }

    // Regex
    if q == "std::regex" {
        addImport(ref imports, "std.text.regex");
        return "regex.Regex";
    }

    // Sync / Atomics
    if q == "std::mutex" { return "Mutex<int>"; }
    if q == "std::atomic" || q == "std::atomic_int" || q == "std::atomic_bool" {
        if q == "std::atomic_bool" { return "Atomic<bool>"; }
        if ty.templateArgs.len() > 0 {
            let inner = mapType(tree, ty.templateArgs[0], ref imports, ref variants);
            return "Atomic<{inner}>";
        }
        return "Atomic<int>";
    }

    // Containers
    if q == "std::vector" || q == "vector" {
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "List<{elem}>";
    }
    if q == "std::array" || q == "array" {
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        let sz = ty.templateExprArgs.len() > 1 && ty.templateExprArgs[1] != "" ? ty.templateExprArgs[1] : "0";
        return "[{sz}]{elem}";
    }
    if q == "std::span" || q == "span" {
        let tid = ty.templateArgs.len() > 0 ? ty.templateArgs[0] : -1;
        let elem = tid >= 0 ? mapType(tree, tid, ref imports, ref variants) : "int";
        let isConstElem = tid >= 0 && tree.types[tid].isConst;
        return isConstElem ? "Slice<{elem}>" : "MutSlice<{elem}>";
    }
    if q == "std::unordered_map" || q == "std::map" || q == "unordered_map" || q == "map" {
        let k = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "str";
        let v = ty.templateArgs.len() > 1 ? mapType(tree, ty.templateArgs[1], ref imports, ref variants) : "int";
        return "Map<{k}, {v}>";
    }
    if q == "std::unordered_set" || q == "std::set" || q == "unordered_set" || q == "set" {
        addImport(ref imports, "std.collections");
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "str";
        return "collections.Set<{elem}>";
    }
    if q == "std::deque" {
        addImport(ref imports, "std.collections");
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "collections.Deque<{elem}>";
    }
    if q == "std::queue" {
        addImport(ref imports, "std.collections");
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "collections.Queue<{elem}>";
    }
    if q == "std::stack" {
        addImport(ref imports, "std.collections");
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "collections.Stack<{elem}>";
    }
    if q == "std::priority_queue" {
        addImport(ref imports, "std.collections");
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "collections.PriorityQueue<{elem}>";
    }

    // Optional & Variant & Tuple & Pair
    if q == "std::optional" || q == "optional" {
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "{elem}?";
    }
    if q == "std::variant" || q == "variant" {
        return registerVariantEnum(tree, ty, ref imports, ref variants);
    }
    if q == "std::pair" || q == "std::tuple" || q == "pair" || q == "tuple" {
        var elems = List<str>();
        for tid in ty.templateArgs {
            ref elems.push(tid >= 0 ? mapType(tree, tid, ref imports, ref variants) : "int");
        }
        if elems.len() == 0 { return "(int, int)"; }
        if elems.len() == 1 { return elems[0]; }
        return "({elems.join(", ")})";
    }

    // Smart pointers
    if q == "std::shared_ptr" || q == "shared_ptr" {
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "Shared<{elem}>?";
    }
    if q == "std::weak_ptr" || q == "weak_ptr" {
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "Weak<{elem}>?";
    }
    if q == "std::unique_ptr" || q == "unique_ptr" {
        let elem = ty.templateArgs.len() > 0 ? mapType(tree, ty.templateArgs[0], ref imports, ref variants) : "int";
        return "{elem}?";
    }

    // std::function<R(Args...)> -> fn(Args...) : R
    if q == "std::function" || q == "function" {
        return "fn()";
    }

    // Raw pointers -> nullable or raw pointer
    let bname = toPascalCase(baseTypeName(q));
    if ty.ptrDepth > 0 {
        if q == "void" { return "*u8"; }
        return "{bname}?";
    }

    if ty.templateArgs.len() > 0 {
        var args = List<str>();
        for i, tid in ty.templateArgs {
            if tid >= 0 {
                ref args.push(mapType(tree, tid, ref imports, ref variants));
            } else if i < ty.templateExprArgs.len() && ty.templateExprArgs[i] != "" {
                ref args.push(ty.templateExprArgs[i]);
            }
        }
        if args.len() > 0 { return "{bname}<{args.join(", ")}>"; }
    }
    bname
}

// paramMode returns `"ref"`, `"view"`, or `""` for a C++ parameter type.
fn paramMode(view cppast.CppType ty, view str biType) : str {
    if ty.isRef {
        if ty.isConst {
            return isSmallCopyType(biType) ? "" : "view";
        }
        return "ref";
    }
    if ty.ptrDepth > 0 && !biType.endsWith("?") && biType != "str" && !biType.startsWith("*") {
        return ty.isConst ? "view" : "ref";
    }
    ""
}
