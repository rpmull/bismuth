// mgo.gotypes: Go types as canonical strings ("int", "[]main.Point",
// "map[string][]int", "*geom.Vec", "func(int, string) bool", "(int, error)"),
// helpers to take them apart, and their Bismuth spellings.

fn isBasic(view str t) : bool {
    match t {
        "int" | "int8" | "int16" | "int32" | "int64" | "uint" | "uint8" | "uint16" | "uint32" | "uint64" | "uintptr" | "byte" | "rune" | "float32" | "float64" | "string" | "bool" | "error" | "any" | "complex128" | "complex64" => true,
        _ => false,
    }
}

fn isUntyped(view str t) : bool { t.startsWith("untyped ") }

// defaultType is the type an untyped constant takes.
fn defaultType(view str t) : str {
    match t {
        "untyped int" => "int",
        "untyped float" => "float64",
        "untyped rune" => "rune",
        "untyped string" => "string",
        "untyped bool" => "bool",
        _ => t,
    }
}

fn isIntegerName(view str t) : bool {
    match t {
        "int" | "int8" | "int16" | "int32" | "int64" | "uint" | "uint8" | "uint16" | "uint32" | "uint64" | "uintptr" | "byte" | "untyped int" => true,
        _ => false,
    }
}

fn isFloatName(view str t) : bool { t == "float64" || t == "float32" || t == "untyped float" }

fn isRuneName(view str t) : bool { t == "rune" || t == "int32" || t == "untyped rune" }

fn isStringName(view str t) : bool { t == "string" || t == "untyped string" }

fn isSlice(view str t) : bool { t.startsWith("[]") }

fn isArray(view str t) : bool { t.startsWith("[") && !t.startsWith("[]") }

fn isMap(view str t) : bool { t.startsWith("map[") }

fn isPtr(view str t) : bool { t.startsWith("*") }

fn isChan(view str t) : bool { t.startsWith("chan ") || t.startsWith("<-chan ") || t.startsWith("chan<- ") }

fn isFunc(view str t) : bool { t.startsWith("func(") }

fn isTuple(view str t) : bool { t.startsWith("(") }

// matchClose finds the index of the bracket closing the one at i.
fn matchClose(view str s, int i) : int {
    var depth = 0;
    var k = i;
    while k < s.len() {
        let c = s.byteAt(k);
        if c == 40 || c == 91 || c == 123 { depth += 1; }
        if c == 41 || c == 93 || c == 125 {
            depth -= 1;
            if depth == 0 { return k; }
        }
        k += 1;
    }
    s.len() - 1
}

// elem is the element type of a slice, array, pointer or channel.
fn elem(view str t) : str {
    if t.startsWith("[]") { return t.sub(2, t.len()); }
    if t.startsWith("[") {
        let c = matchClose(t, 0);
        return t.sub(c + 1, t.len());
    }
    if t.startsWith("*") { return t.sub(1, t.len()); }
    if t.startsWith("chan<- ") { return t.sub(7, t.len()); }
    if t.startsWith("<-chan ") { return t.sub(7, t.len()); }
    if t.startsWith("chan ") { return t.sub(5, t.len()); }
    if t == "string" || t == "untyped string" { return "byte"; }
    ""
}

fn arrayLen(view str t) : str {
    if !isArray(t) { return ""; }
    let c = matchClose(t, 0);
    t.sub(1, c)
}

fn mapKey(view str t) : str {
    if !isMap(t) { return ""; }
    let c = matchClose(t, 3);
    t.sub(4, c)
}

fn mapVal(view str t) : str {
    if !isMap(t) { return ""; }
    let c = matchClose(t, 3);
    t.sub(c + 1, t.len())
}

// splitTop splits s at commas outside brackets.
fn splitTop(view str s) : List<str> {
    var out = List<str>();
    var depth = 0;
    var start = 0;
    var k = 0;
    while k < s.len() {
        let c = s.byteAt(k);
        if c == 40 || c == 91 || c == 123 { depth += 1; }
        if c == 41 || c == 93 || c == 125 { depth -= 1; }
        if c == 44 && depth == 0 {
            ref out.push(s.sub(start, k).trim());
            start = k + 1;
        }
        k += 1;
    }
    let last = s.sub(start, s.len()).trim();
    if last != "" || out.len() > 0 { ref out.push(last); }
    out
}

fn tupleParts(view str t) : List<str> {
    if !isTuple(t) { var one = List<str>(); ref one.push(t); return one; }
    splitTop(t.sub(1, t.len() - 1))
}

fn funcParams(view str t) : List<str> {
    if !isFunc(t) { return List<str>(); }
    let c = matchClose(t, 4);
    splitTop(t.sub(5, c))
}

fn funcResults(view str t) : List<str> {
    if !isFunc(t) { return List<str>(); }
    let c = matchClose(t, 4);
    let rest = t.sub(c + 1, t.len()).trim();
    if rest == "" { return List<str>(); }
    tupleParts(rest)
}

fn makeTuple(view List<str> parts) : str {
    if parts.len() == 0 { return ""; }
    if parts.len() == 1 { return parts[0]; }
    "({parts.join(", ")})"
}

fn makeFunc(view List<str> params, view List<str> results) : str {
    var r = "";
    if results.len() == 1 { r = " {results[0]}"; }
    if results.len() > 1 { r = " ({results.join(", ")})"; }
    "func({params.join(", ")}){r}"
}

// qualifier returns the package of a named type ("geom" for "geom.Vec").
fn qualifier(view str t) : str {
    if t.startsWith("[") || t.startsWith("*") || t.startsWith("map[") || t.startsWith("func(") || t.startsWith("(") || t.startsWith("chan") || t.startsWith("<-") { return ""; }
    let i = t.find(".");
    if i == null { return ""; }
    t.sub(0, i)
}

fn baseName(view str t) : str {
    let q = qualifier(t);
    if q == "" { return t; }
    var rest = t.sub(q.len() + 1, t.len());
    let lb = rest.find("[");
    if lb != null { rest = rest.sub(0, lb); }
    rest
}

// typeArgs of an instantiated generic named type "main.Pair[int, string]".
fn typeArgs(view str t) : List<str> {
    if !t.endsWith("]") || t.startsWith("[") || t.startsWith("map[") { return List<str>(); }
    let i = t.find("[");
    if i == null { return List<str>(); }
    splitTop(t.sub(i + 1, t.len() - 1))
}

fn stripTypeArgs(view str t) : str {
    if t.startsWith("[") || t.startsWith("map[") { return t; }
    let i = t.find("[");
    if i == null { return t; }
    t.sub(0, i)
}

fn isNamed(view str t) : bool {
    if t == "" || isBasic(t) || isUntyped(t) { return false; }
    !(t.startsWith("[") || t.startsWith("*") || t.startsWith("map[") || t.startsWith("func(") || t.startsWith("(") || t.startsWith("chan") || t.startsWith("<-"))
}

// lowerFirst makes a Go exported name a Bismuth camelCase one: Name -> name,
// HTTPServer -> httpServer, ID -> id.
fn lowerFirst(view str s) : str {
    if s.len() == 0 { return s; }
    let c0 = s.byteAt(0);
    if !(c0 >= 65 && c0 <= 90) { return s; }
    var n = 0;
    while n < s.len() && s.byteAt(n) >= 65 && s.byteAt(n) <= 90 { n += 1; }
    if n == s.len() { return s.toLower(); }
    if n == 1 { return "{s.sub(0, 1).toLower()}{s.sub(1, s.len())}"; }
    // an acronym run: keep its last capital for the next word, unless a digit/underscore follows
    let nx = s.byteAt(n);
    if nx >= 97 && nx <= 122 {
        return "{s.sub(0, n - 1).toLower()}{s.sub(n - 1, s.len())}";
    }
    "{s.sub(0, n).toLower()}{s.sub(n, s.len())}"
}

fn upperFirst(view str s) : str {
    if s.len() == 0 { return s; }
    "{s.sub(0, 1).toUpper()}{s.sub(1, s.len())}"
}

// screaming turns maxSize / MaxSize / HTTPPort into MAX_SIZE / HTTP_PORT.
fn screaming(view str s) : str {
    var b = StrBuf.new();
    var k = 0;
    while k < s.len() {
        let c = s.byteAt(k);
        let isUp = c >= 65 && c <= 90;
        if isUp && k > 0 {
            let prev = s.byteAt(k - 1);
            let prevLower = (prev >= 97 && prev <= 122) || (prev >= 48 && prev <= 57);
            let nextLower = k + 1 < s.len() && s.byteAt(k + 1) >= 97 && s.byteAt(k + 1) <= 122;
            let prevUp = prev >= 65 && prev <= 90;
            if prevLower || (prevUp && nextLower) { ref b.writeByte(95); }
        }
        if c >= 97 && c <= 122 {
            ref b.writeByte(c - 32);
        } else {
            ref b.writeByte(c);
        }
        k += 1;
    }
    b.str()
}

fn isBiKeyword(view str s) : bool {
    match s {
        "let" | "var" | "fn" | "struct" | "enum" | "impl" | "type" | "const" | "import" | "match" | "if" | "else" | "for" | "while" | "loop" | "break" | "continue" | "return" | "defer" | "spawn" | "await" | "async" | "parallel" | "unsafe" | "ref" | "view" | "self" | "new" | "null" | "true" | "false" | "in" | "is" | "as" | "priv" | "virtual" | "super" | "extern" | "export" | "distinct" | "reduce" | "str" | "int" | "float" | "char" | "byte" | "bool" | "void" | "i8" | "i16" | "i32" | "i64" | "u8" | "u16" | "u32" | "u64" | "f32" | "f64" | "vec2" | "vec3" | "vec4" | "mat4" | "core" | "comptime" | "sizeof" | "packed" | "where" | "yield" | "static" | "Self" | "List" | "Map" | "Slice" | "Shared" | "Result" => true,
        _ => false,
    }
}

fn safeName(view str s) : str {
    if isBiKeyword(s) { return "{s}V"; }
    s
}
