// mc.parse: a C11 parser (with the GNU extensions system and library code
// uses) that builds Prog: typed nodes, with C's implicit conversions made
// explicit as ND_CAST nodes. After chibicc's design: types are computed as
// the nodes are made, local variables belong to their function, and local
// initializers become assignments.

import mc.lex;
import mc.ast;

struct VarScope {
    int obj = -1;
    int typedefTy = -1;
    bool isEnumConst = false;
    i64 enumVal = 0;
}

struct Scope {
    Map<str, VarScope> vars = Map<str, VarScope>();
    Map<str, int> tags = Map<str, int>();
    Map<str, str> labels = Map<str, str>();   // GNU __label__: a block's own labels, and the names they get
}

// Cleanup: a local with __attribute__((cleanup(f))): f(&var) runs where the
// local's scope ends.
struct Cleanup {
    int local = 0;
    int func = 0;
}

// DISPATCH is the label of the switch that every goto *e of a function goes to.
const DISPATCH = "goto_dispatch";

// Jump: a goto with cleanups around it: a block that gets the ones to run
// when the function's labels are known.
struct Jump {
    int block = 0;
    str label = "";
    List<Cleanup> active = List<Cleanup>();
}

struct VarAttr {
    str cleanup = "";
    bool isTypedef = false;
    bool isStatic = false;
    bool isExtern = false;
    bool isInline = false;
    // __attribute__((noinline))
    bool noInline = false;
    // __attribute__((weak))
    bool isWeak = false;
    // __attribute__((constructor)) and ((destructor)): the priority, or -1
    int ctor = -1;
    int dtor = -1;
    int align = 0;
    bool autoType = false;     // __auto_type: the type comes from the initializer
    int vectorSize = 0;        // __attribute__((vector_size(n))): the vector's bytes
}

// PutOff is a header's static function whose body is parsed only when the
// file uses the function: a program of many C files would otherwise hold
// every inline function of every header once for each file.
struct PutOff {
    int obj = -1;
    int ty = -1;
    int start = 0;                         // the definition's first token
    int body = 0;                          // its "{"
    List<str> names = List<str>();         // the parameters
    bool wanted = false;
}

struct Parser {
    List<lex.Token> toks;
    List<lex.PackAt> packs = List<lex.PackAt>();
    int sawAlign = 0;                      // from an aligned attribute that was skipped, as sawCleanup
    bool sawPacked = false;
    int pos = 0;
    ast.Prog prog;
    List<Scope> scopes = List<Scope>();
    int curFn = -1;
    List<int> curSwitch = List<int>();  // stack of ND_SWITCH nodes
    int fileOfFn = 0;
    int anon = 0;
    bool failed = false;
    List<str> lastParamNames = List<str>();
    int paramDepth = 0;                    // > 0 while parsing a parameter list
    Map<str, int> vectorTypes = Map<str, int>();   // vectorOf's types, by element and size
    int innerDims = 0;                     // > 0 after an array's first dimension
    bool vlaOk = false;                    // a local's declarator: its first dimension may be known at run time
    bool staticInit = false;               // in a static local's initializer: a compound literal there is static too
    List<Cleanup> cleanups = List<Cleanup>();   // of the scopes that are open, the innermost last
    int breakBase = 0;                     // how many of them a break and a continue leave alone
    int contBase = 0;
    List<Jump> jumps = List<Jump>();       // this function's gotos, and the cleanups open at its labels
    Map<str, int> labelIds = Map<str, int>();   // this function's labels whose address is taken (&&label), numbered from 1
    List<str> labelOrder = List<str>();         // those labels in the order of their numbers
    int gotoVar = -1;                           // the local that holds the number a goto *e goes to
    Map<str, List<Cleanup>> labelCleanups = Map<str, List<Cleanup>>();
    str sawCleanup = "";                   // the function of a cleanup attribute that was skipped
    bool valueBlock = false;               // the next block is a statement expression's
    int vlaLen = -1;                       // the node of that dimension
    Map<int, int> vlas = Map<int, int>();  // such a local: the local with its length
    int tu = 0;
    // an __attribute__((weak)) was skipped (a declarator skips the ones
    // after a function's parameters)
    bool sawWeak = false;
    // so were a constructor and a destructor
    int sawCtor = -1;
    int sawDtor = -1;
    int mainFile = 0;                      // the C file itself, among prog.files
    int declStart = 0;                     // the top-level declaration's first token
    List<PutOff> putOff = List<PutOff>();
    Map<int, int> putOffOf = Map<int, int>();   // by object
    List<int> wanted = List<int>();        // the ones of putOff to parse
    Map<int, bool> usedEarly = Map<int, bool>();   // functions used before their definition
}

// mainFileOf: the C file among a lexer's files: the first that a line
// marker names, or the input itself when there are no markers.
fn mainFileOf(view lex.Lexer lx) : int { lx.files.len() > 1 ? 1 : 0 }

fn newParser(view lex.Lexer lx) : Parser {
    var p = Parser { toks: lx.toks, packs: lx.packs, prog: ast.newProg() };
    p.prog.files = lx.files;
    p.mainFile = mainFileOf(lx);
    ref p.scopes.push(Scope {});
    p
}

// newParserWith parses another translation unit into prog (its objects
// carry tu): one program of several C files.
fn newParserWith(view lex.Lexer lx, ast.Prog prog, int tu) : Parser {
    var p = Parser { toks: lx.toks, packs: lx.packs, prog: mem.take(prog) };
    let off = p.prog.files.len();
    for f in lx.files { ref p.prog.files.push(f); }
    for i in 0..p.toks.len() { p.toks[i].file += off; }
    p.mainFile = off + mainFileOf(lx);
    p.tu = tu;
    ref p.scopes.push(Scope {});
    p
}

// parseProgram parses a whole translation unit into p.prog.
// An error stops only the declaration it is in: the parser records it,
// skips to the declaration's end and goes on with the next one, so one
// construct it cannot translate costs one declaration, not the rest of
// the file.
fn parseProgram(ref Parser p) {
    let firstObj = p.prog.objs.len();
    while p.tok().kind != lex.TK_EOF {
        let start = p.pos;
        let globals0 = p.prog.globals.len();
        p.declStart = start;
        ref p.topLevel();
        if p.failed { ref p.recover(start, globals0); }
    }
    ref p.parsePutOff();
    for i in firstObj..p.prog.objs.len() { p.prog.objs[i].tu = p.tu; }
}

impl Parser {
    fn topLevel(ref self) {
        if ref self.consume(";") { return; }
        if self.isWord("_Static_assert") { ref self.skipStaticAssert(); return; }
        if self.isWord("asm") || self.isWord("__asm__") || self.isWord("__asm") {
            ref self.next();
            ref self.skipParens();
            ref self.consume(";");
            return;
        }
        var attr = VarAttr {};
        let base = ref self.declspec(ref attr);
        if attr.isTypedef {
            ref self.parseTypedef(base);
            return;
        }
        if ref self.isFunctionDecl() {
            ref self.function(base, attr);
            return;
        }
        ref self.globalVariable(base, attr);
    }

    // parsePutOff parses the bodies put off that the file uses, and the ones
    // those use, and forgets the others. A body sees all of the file's
    // declarations here, which changes nothing in a file that is C.
    fn parsePutOff(ref self) {
        var i = 0;
        while i < self.wanted.len() {
            let d = self.putOff[self.wanted[i]];
            i += 1;
            let globals0 = self.prog.globals.len();
            self.pos = d.body;
            ref self.functionBody(d.obj, d.ty, d.names);
            if self.failed { ref self.recover(d.start, globals0); }
        }
        if self.wanted.len() == self.putOff.len() { return; }
        for d in self.putOff {
            if !d.wanted { self.prog.objs[d.obj].isDefinition = false; }
        }
        var List<int> kept = List<int>();
        for o in self.prog.globals {
            let d = self.putOffOf.get(o);
            if d == null || self.putOff[d].wanted { ref kept.push(o); }
        }
        self.prog.globals = kept;
    }

    // recover after an error in the top-level declaration that starts at
    // start: a function whose body failed stays declared (it panics when
    // called), the variables the declaration added (static locals, string
    // literals, a global whose initializer failed) are dropped, and parsing
    // goes on after the declaration's end.
    fn recover(ref self, int start, int globals0) {
        var List<int> kept = List<int>();
        for i in globals0..self.prog.globals.len() {
            let o = self.prog.globals[i];
            if self.prog.objs[o].isFunction {
                ref kept.push(o);
                continue;
            }
            // a file-scope variable later code may name: kept, as zero storage
            let v = self.scopes[0].vars.get(self.prog.objs[o].name);
            if v != null && v.obj == o {
                self.prog.objs[o].init = -1;
                ref self.prog.notes.push("variable {self.prog.objs[o].name} was not translated (see the error above): it is zero storage here");
                ref kept.push(o);
            }
        }
        ref self.prog.globals.truncate(globals0);
        for o in kept { ref self.prog.globals.push(o); }
        if self.curFn >= 0 {
            let fo = self.curFn;
            self.prog.objs[fo].isDefinition = false;
            self.prog.objs[fo].body = -1;
            self.prog.objs[fo].locals = List<int>();
            ref self.prog.notes.push("function {self.prog.objs[fo].name} was not translated (see the error above): it panics when called");
            self.curFn = -1;
        }
        while self.scopes.len() > 1 { ref self.scopes.pop(); }
        self.curSwitch = List<int>();
        self.staticInit = false;
        self.failed = false;
        self.pos = start;
        ref self.skipDeclaration();
        if self.pos == start { ref self.next(); }
    }

    // skipDeclaration moves past one top-level declaration: to the ';'
    // that ends it, or past the body of a function definition.
    fn skipDeclaration(ref self) {
        var depth = 0;
        var fnBody = false;
        while self.tok().kind != lex.TK_EOF {
            let t = self.tok();
            if t.kind == lex.TK_PUNCT {
                if t.text == "(" || t.text == "[" { depth += 1; }
                else if t.text == ")" || t.text == "]" { depth -= 1; }
                else if t.text == "\{" {
                    if depth == 0 && self.pos > 0 && self.toks[self.pos - 1].text == ")" { fnBody = true; }
                    depth += 1;
                } else if t.text == "\}" {
                    depth -= 1;
                    if depth <= 0 && fnBody {
                        ref self.next();
                        return;
                    }
                } else if t.text == ";" && depth <= 0 {
                    ref self.next();
                    return;
                }
            }
            ref self.next();
        }
    }

    // ------------------------------------------------------------ tokens

    fn tok(view self) : lex.Token { self.toks[self.pos] }
    fn peekText(view self, int k) : str {
        let i = self.pos + k;
        if i < self.toks.len() { return self.toks[i].text; }
        ""
    }
    fn is(view self, view str s) : bool {
        let t = self.toks[self.pos];
        (t.kind == lex.TK_PUNCT || t.kind == lex.TK_IDENT) && t.text == s
    }
    fn isWord(view self, view str s) : bool {
        let t = self.toks[self.pos];
        t.kind == lex.TK_IDENT && t.text == s
    }
    fn next(ref self) {
        if self.pos < self.toks.len() - 1 { self.pos += 1; }
    }
    fn consume(ref self, view str s) : bool {
        if self.is(s) {
            ref self.next();
            return true;
        }
        false
    }
    fn expect(ref self, view str s) {
        if !ref self.consume(s) { ref self.error("expected '{s}', found '{self.tok().text}'"); }
    }
    fn where(view self) : str {
        let t = self.toks[self.pos];
        "{self.prog.files[t.file]}:{t.line}"
    }
    fn error(ref self, view str msg) {
        if self.failed { return; }
        ref self.prog.errors.push("{self.where()}: {msg}");
        self.failed = true;
        // stop parsing: jump to EOF
        self.pos = self.toks.len() - 1;
    }
    fn note(ref self, view str msg) { ref self.prog.notes.push("{self.where()}: {msg}"); }

    fn ident(ref self) : str {
        let t = self.tok();
        if t.kind != lex.TK_IDENT {
            ref self.error("expected an identifier, found '{t.text}'");
            return "";
        }
        ref self.next();
        t.text
    }

    // constBefore tells whether the tokens up to the next close parses as a
    // constant expression, and leaves the position and errors as they were.
    fn constBefore(ref self, view str close) : bool {
        let save = self.pos;
        let saveFailed = self.failed;
        let saveErrs = self.prog.errors.len();
        let n = ref self.conditional();
        var ok = !self.failed && self.prog.errors.len() == saveErrs && self.is(close);
        if ok { let _ = self.eval(n, ref ok); }
        self.pos = save;
        self.failed = saveFailed;
        while self.prog.errors.len() > saveErrs { ref self.prog.errors.pop(); }
        ok
    }

    // skipTo moves to the next close at this nesting depth.
    fn skipTo(ref self, view str close) {
        var depth = 0;
        while self.tok().kind != lex.TK_EOF {
            let t = self.tok().text;
            if depth == 0 && t == close { return; }
            if t == "(" || t == "[" || t == "\{" { depth += 1; }
            if t == ")" || t == "]" || t == "}" { depth -= 1; }
            ref self.next();
        }
    }

    fn skipParens(ref self) {
        if !self.is("(") { return; }
        var depth = 0;
        loop {
            if self.tok().kind == lex.TK_EOF { return; }
            if self.is("(") { depth += 1; }
            if self.is(")") {
                depth -= 1;
                if depth == 0 {
                    ref self.next();
                    return;
                }
            }
            ref self.next();
        }
    }

    fn skipStaticAssert(ref self) {
        ref self.next();
        ref self.skipParens();
        ref self.consume(";");
    }

    // ------------------------------------------------------------ scopes

    fn enterScope(ref self) { ref self.scopes.push(Scope {}); }
    fn leaveScope(ref self) { ref self.scopes.pop(); }

    fn findVar(view self, view str name) : VarScope? {
        var i = self.scopes.len() - 1;
        while i >= 0 {
            let v = self.scopes[i].vars.get(name);
            if v != null { return v; }
            i -= 1;
        }
        null
    }

    fn findTag(view self, view str name) : int {
        var i = self.scopes.len() - 1;
        while i >= 0 {
            let v = self.scopes[i].tags.get(name);
            if v != null { return v; }
            i -= 1;
        }
        -1
    }

    fn pushVar(ref self, str name, VarScope v) {
        let top = self.scopes.len() - 1;
        ref self.scopes[top].vars.set(name, v);
    }

    fn pushTag(ref self, str name, int ty) {
        let top = self.scopes.len() - 1;
        ref self.scopes[top].tags.set(name, ty);
    }

    fn isTypedefName(view self, view str name) : bool {
        let v = self.findVar(name);
        v != null && v.typedefTy >= 0
    }

    fn isTypename(view self) : bool { self.isTypenameAt(self.pos) }

    fn isTypenameAt(view self, int i) : bool {
        let t = self.toks[i];
        if t.kind != lex.TK_IDENT { return false; }
        self.isTypeKeywordAt(i) || self.isTypedefName(t.text)
    }

    // isTypeKeywordAt: a word that starts or continues a declaration's
    // specifiers (not a typedef name, which may also be declared again).
    fn isTypeKeywordAt(view self, int i) : bool {
        let t = self.toks[i];
        if t.kind != lex.TK_IDENT { return false; }
        match t.text {
            "void" | "_Bool" | "char" | "short" | "int" | "long" | "float" | "double" | "signed" | "unsigned" |
                "__signed__" | "__signed" | "struct" | "union" | "enum" | "typedef" | "static" | "extern" | "inline" |
                "__inline" | "__inline__" | "const" | "__const" | "volatile" | "__volatile" | "__volatile__" | "restrict" | "__restrict" |
                "__restrict__" | "register" | "auto" | "_Noreturn" | "_Thread_local" | "__thread" | "_Alignas" |
                "__attribute__" | "__attribute" | "typeof" | "__typeof__" | "__typeof" | "typeof_unqual" | "__typeof_unqual__" |
                "__typeof_unqual" | "__int128" | "__int128_t" |
                "__uint128_t" | "__builtin_va_list" | "__builtin_ms_va_list" | "__extension__" | "_Atomic" | "__auto_type" |
                "_Float32" | "_Float32x" | "_Float64" | "_Float64x" | "_Float128" | "_Float128x" | "__float128" => true,
            _ => false,
        }
    }

    // ------------------------------------------------------------ declarations

    fn skipAttribute(ref self, ref VarAttr attr, ref bool packed) {
        // __attribute__((...)): packed and aligned(n) matter for layout
        ref self.next();
        if !self.is("(") { return; }
        let start = self.pos;
        ref self.skipParens();
        let end = self.pos;
        var i = start;
        while i < end {
            let s = self.toks[i].text;
            if s == "packed" || s == "__packed__" {
                packed = true;
                self.sawPacked = true;
            }
            if (s == "cleanup" || s == "__cleanup__") && i + 2 < end && self.toks[i + 1].text == "(" {
                attr.cleanup = self.toks[i + 2].text;
                self.sawCleanup = attr.cleanup;
            }
            if s == "noinline" || s == "__noinline__" { attr.noInline = true; }
            if s == "weak" || s == "__weak__" {
                attr.isWeak = true;
                self.sawWeak = true;
            }
            if s == "constructor" || s == "__constructor__" || s == "destructor" || s == "__destructor__" {
                var priority = ast.NO_PRIORITY;
                if i + 2 < end && self.toks[i + 1].text == "(" && self.toks[i + 2].kind == lex.TK_NUM {
                    priority = int(self.toks[i + 2].ival);
                }
                if s.contains("constructor") {
                    attr.ctor = priority;
                    self.sawCtor = priority;
                } else {
                    attr.dtor = priority;
                    self.sawDtor = priority;
                }
            }
            if s == "always_inline" || s == "__always_inline__" { attr.isInline = true; }
            if (s == "vector_size" || s == "__vector_size__") && i + 2 < end && self.toks[i + 1].text == "(" && self.toks[i + 2].kind == lex.TK_NUM {
                attr.vectorSize = int(self.toks[i + 2].ival);
            }
            if s == "aligned" || s == "__aligned__" {
                var n = 16;     // GCC's largest useful alignment on x86-64 and AArch64
                if self.toks[i + 1].text == "(" {
                    self.pos = i + 2;
                    n = int(ref self.constExpr());
                    if self.failed { return; }
                    i = self.pos;
                    self.pos = end;
                }
                attr.align = n;
                self.sawAlign = n;
            }
            i += 1;
        }
    }

    fn declspec(ref self, ref VarAttr attr) : int {
        // counts of the basic type words, as chibicc does
        var void_ = 0;
        var bool_ = 0;
        var char_ = 0;
        var short_ = 0;
        var int_ = 0;
        var long_ = 0;
        var float_ = 0;
        var double_ = 0;
        var signed_ = 0;
        var unsigned_ = 0;
        var i128 = 0;
        var ty = -1;
        var isConst = false;
        var packed = false;
        loop {
            if !self.isTypename() { break; }
            let w = self.tok().text;
            if w == "typedef" { attr.isTypedef = true; ref self.next(); continue; }
            if w == "static" { attr.isStatic = true; ref self.next(); continue; }
            if w == "extern" { attr.isExtern = true; ref self.next(); continue; }
            if w == "inline" || w == "__inline" || w == "__inline__" { attr.isInline = true; ref self.next(); continue; }
            if w == "const" || w == "__const" { isConst = true; ref self.next(); continue; }
            if w == "volatile" || w == "__volatile" || w == "__volatile__" || w == "restrict" || w == "__restrict" || w == "__restrict__" ||
                w == "register" || w == "auto" || w == "_Noreturn" || w == "_Thread_local" || w == "__thread" ||
                w == "__extension__" || w == "_Atomic" && self.peekText(1) != "(" {
                ref self.next();
                continue;
            }
            if w == "_Atomic" {
                // C11's _Atomic(T): the type T, as the qualifier gives it
                if ty >= 0 { break; }
                ref self.next();
                ref self.expect("(");
                ty = ref self.typename();
                ref self.expect(")");
                continue;
            }
            if w == "__attribute__" || w == "__attribute" {
                ref self.skipAttribute(ref attr, ref packed);
                continue;
            }
            if w == "_Alignas" {
                ref self.next();
                ref self.expect("(");
                if self.isTypename() {
                    let t = ref self.typename();
                    attr.align = self.prog.types[t].align;
                } else {
                    attr.align = int(ref self.constExpr());
                }
                ref self.expect(")");
                continue;
            }
            if ty >= 0 && !(w == "long" || w == "short" || w == "signed" || w == "unsigned" || w == "int" || w == "char") {
                break;
            }
            if w == "struct" || w == "union" {
                if ty >= 0 { break; }
                ref self.next();
                ty = ref self.structDecl(w == "union");
                continue;
            }
            if w == "enum" {
                if ty >= 0 { break; }
                ref self.next();
                ty = ref self.enumDecl();
                continue;
            }
            let unqual = w == "typeof_unqual" || w == "__typeof_unqual__" || w == "__typeof_unqual";
            if unqual || w == "typeof" || w == "__typeof__" || w == "__typeof" {
                if ty >= 0 { break; }
                ref self.next();
                ref self.expect("(");
                if self.isTypename() {
                    ty = ref self.typename();
                } else {
                    let e = ref self.expr();
                    ty = self.prog.nodes[e].ty;
                }
                if unqual { ty = ref self.prog.unqual(ty); }
                ref self.expect(")");
                continue;
            }
            // the Microsoft x64 va_list (Wine, MinGW): a translated program passes
            // its variadic arguments one way whatever the C calling convention
            if w == "__builtin_va_list" || w == "__builtin_ms_va_list" { ty = ast.T_VALIST; ref self.next(); continue; }
            if w == "__auto_type" {
                // GNU: the type comes from the initializer (declaration)
                if ty >= 0 { break; }
                attr.autoType = true;
                ty = ast.T_INT;
                ref self.next();
                continue;
            }
            let total = void_ + bool_ + char_ + short_ + int_ + long_ + float_ + double_ + signed_ + unsigned_ + i128;
            match w {
                "void" => { void_ += 1; },
                "_Bool" => { bool_ += 1; },
                "char" => { char_ += 1; },
                "short" => { short_ += 1; },
                "int" => { int_ += 1; },
                "long" => { long_ += 1; },
                "float" => { float_ += 1; },
                "double" => { double_ += 1; },
                // ISO/IEC TS 18661-3 types (glibc's headers): _Float32 is float,
                // _Float64 and _Float32x double, and the wider ones double, as
                // long double is
                "_Float32" => { float_ += 1; },
                "_Float32x" | "_Float64" | "_Float64x" | "_Float128" | "_Float128x" | "__float128" => { double_ += 1; },
                "signed" | "__signed__" | "__signed" => { signed_ += 1; },
                "unsigned" => { unsigned_ += 1; },
                "__int128" | "__int128_t" => { i128 += 1; },
                "__uint128_t" => { i128 += 1; unsigned_ += 1; },
                _ => {
                    // a typedef name: only when no other type word came first
                    if total > 0 || ty >= 0 { break; }
                    let v = self.findVar(w);
                    ty = v!.typedefTy;
                    ref self.next();
                    continue;
                },
            }
            ref self.next();
        }
        if ty < 0 {
            if void_ > 0 { ty = ast.T_VOID; }
            else if bool_ > 0 { ty = ast.T_BOOL; }
            else if char_ > 0 { ty = unsigned_ > 0 ? ast.T_UCHAR : ast.T_CHAR; }
            else if short_ > 0 { ty = unsigned_ > 0 ? ast.T_USHORT : ast.T_SHORT; }
            else if long_ > 0 && double_ > 0 { ty = ast.T_DOUBLE; }
            else if long_ > 0 { ty = unsigned_ > 0 ? ast.T_ULONG : ast.T_LONG; }
            else if i128 > 0 { ty = unsigned_ > 0 ? ast.T_UINT128 : ast.T_INT128; }
            else if float_ > 0 { ty = ast.T_FLOAT; }
            else if double_ > 0 { ty = ast.T_DOUBLE; }
            else if int_ > 0 || signed_ > 0 || unsigned_ > 0 { ty = unsigned_ > 0 ? ast.T_UINT : ast.T_INT; }
            else {
                ref self.error("expected a type, found '{self.tok().text}'");
                return ast.T_INT;
            }
        }
        if attr.vectorSize > 0 {
            ty = ref self.vectorOf(ty, attr.vectorSize);
            attr.vectorSize = 0;
        }
        if isConst { ty = ref self.prog.withConst(ty); }
        ty
    }

    // vectorOf is GCC's vector of elem, n bytes long: a struct with one
    // array member, so that it is copied, passed and returned by value; a
    // subscript reads the array. One type for each element type and size.
    fn vectorOf(ref self, int elem, int n) : int {
        let esize = self.prog.types[elem].size;
        if esize <= 0 || n % esize != 0 || n <= 0 {
            ref self.error("vector_size({n}) does not fit its element type");
            return elem;
        }
        let key = "{elem}:{n}";
        let known = self.vectorTypes.get(key);
        if known != null { return known; }
        let r = self.prog.recs.len();
        ref self.prog.recs.push(ast.Record { tag: "", isUnion: false });
        let at = ref self.prog.arrayOf(elem, n / esize);
        var List<ast.Member> members = List<ast.Member>();
        ref members.push(ast.Member { name: "mc_v", ty: at });
        layoutRecord(ref self.prog, r, members, false, false, 0);
        let align = min(n, 16);
        self.prog.recs[r].align = max(align, self.prog.recs[r].align);
        let ty = ref self.prog.addType(ast.CType { kind: ast.TY_STRUCT, size: self.prog.recs[r].size, align: self.prog.recs[r].align, rec: r, isVector: true });
        ref self.vectorTypes.set(key, ty);
        ty
    }

    fn qualifiers(ref self, ref bool isConst) {
        loop {
            if self.isWord("const") || self.isWord("__const") { isConst = true; ref self.next(); continue; }
            if self.isWord("volatile") || self.isWord("__volatile") || self.isWord("__volatile__") || self.isWord("restrict") || self.isWord("__restrict") ||
                self.isWord("__restrict__") || self.isWord("_Atomic") || self.isWord("__extension__") {
                ref self.next();
                continue;
            }
            if self.isWord("__attribute__") || self.isWord("__attribute") {
                var a = VarAttr {};
                var pk = false;
                ref self.skipAttribute(ref a, ref pk);
                continue;
            }
            if self.isWord("__asm__") || self.isWord("__asm") || self.isWord("asm") {
                ref self.next();
                ref self.skipParens();
                continue;
            }
            break;
        }
    }

    fn pointers(ref self, int ty0) : int {
        var ty = ty0;
        loop {
            ref self.skipAttrsOnly();
            if !ref self.consume("*") { break; }
            ty = ref self.prog.pointerTo(ty);
            var c = false;
            ref self.qualifiers(ref c);
            if c { ty = ref self.prog.withConst(ty); }
        }
        ty
    }

    fn skipAttrsOnly(ref self) {
        while self.isWord("__attribute__") || self.isWord("__attribute") || self.isWord("__extension__") {
            if self.isWord("__extension__") { ref self.next(); continue; }
            var a = VarAttr {};
            var pk = false;
            ref self.skipAttribute(ref a, ref pk);
        }
    }

    // declarator: pointers, then a name or a parenthesized declarator, then suffixes.
    fn declarator(ref self, int ty0, ref str name) : int {
        var ty = ref self.pointers(ty0);
        if self.is("(") && !self.parenStartsParams() {
            // nested declarator: parse the suffix first, then come back
            let start = self.pos;
            ref self.skipParens();
            ty = ref self.typeSuffix(ty);
            let after = self.pos;
            self.pos = start + 1;
            let inner = ref self.declarator(ty, ref name);
            ref self.expect(")");
            self.pos = after;
            return inner;
        }
        // after the specifiers a typedef name is the name declared: C lets a
        // typedef be declared again, and a member or variable take its name
        // (Wine: `typedef HANDLE HMODULE;`, `HANDLE HDC;`)
        if self.tok().kind == lex.TK_IDENT && !self.isTypeKeywordAt(self.pos) {
            name = self.tok().text;
            ref self.next();
        }
        var c = false;
        ref self.qualifiers(ref c);
        ty = ref self.typeSuffix(ty);
        ref self.qualifiers(ref c);
        ty
    }

    // parenStartsParams: "(" begins a parameter list (false: a nested declarator).
    fn parenStartsParams(view self) : bool {
        let t = self.toks[self.pos + 1];
        if t.kind == lex.TK_PUNCT && t.text == ")" { return true; }
        if t.kind == lex.TK_PUNCT && t.text == "..." { return true; }
        if t.kind != lex.TK_IDENT { return false; }
        if t.text == "__attribute__" { return false; }
        // isTypename looks at the current token; emulate for pos+1
        match t.text {
            "void" | "_Bool" | "char" | "short" | "int" | "long" | "float" | "double" | "signed" | "unsigned" |
                "struct" | "union" | "enum" | "const" | "volatile" | "register" | "__int128" | "__builtin_va_list" |
                "__builtin_ms_va_list" | "typeof" | "__typeof__" | "typeof_unqual" | "__typeof_unqual__" | "restrict" | "__restrict" | "_Bool" | "__extension__" |
                "__signed__" | "_Float32" | "_Float32x" | "_Float64" | "_Float64x" | "_Float128" | "_Float128x" |
                "__float128" => true,
            _ => self.isTypedefName(t.text),
        }
    }

    fn abstractDeclarator(ref self, int ty0) : int {
        var name = "";
        ref self.declarator(ty0, ref name)
    }

    fn typename(ref self) : int {
        var attr = VarAttr {};
        let base = ref self.declspec(ref attr);
        ref self.abstractDeclarator(base)
    }

    fn typeSuffix(ref self, int ty) : int {
        if self.is("(") {
            ref self.next();
            return ref self.funcParams(ty);
        }
        if self.is("[") {
            ref self.next();
            while self.isWord("static") || self.isWord("const") || self.isWord("restrict") || self.isWord("__restrict") { ref self.next(); }
            if ref self.consume("]") {
                let inner = ref self.arrayInner(ty);
                return ref self.prog.arrayOf(inner, -1);
            }
            // a parameter's array size may name earlier parameters (C99
            // variably modified types); the outer array is a pointer anyway,
            // but an inner one would need a stride known only at run time
            if self.paramDepth > 0 && !ref self.constBefore("]") {
                if self.innerDims > 0 {
                    ref self.error("an array parameter with a run-time inner size is not supported");
                }
                ref self.skipTo("]");
                ref self.expect("]");
                let inner = ref self.arrayInner(ty);
                return ref self.prog.arrayOf(inner, -1);
            }
            if self.vlaOk && self.paramDepth == 0 && self.innerDims == 0 && !ref self.constBefore("]") {
                self.vlaOk = false;
                self.vlaLen = ref self.expr();
                ref self.expect("]");
                let inner = ref self.arrayInner(ty);
                return ref self.prog.arrayOf(inner, -1);
            }
            let n = ref self.constExpr();
            ref self.expect("]");
            let inner = ref self.arrayInner(ty);
            return ref self.prog.arrayOf(inner, int(n));
        }
        ty
    }

    // arrayInner parses the dimensions after an array's first one.
    fn arrayInner(ref self, int ty) : int {
        self.innerDims += 1;
        defer self.innerDims -= 1;
        ref self.typeSuffix(ty)
    }

    fn funcParams(ref self, int ret) : int {
        let ft = ref self.prog.funcType(ret);
        if self.isWord("void") && self.peekText(1) == ")" {
            ref self.next();
            ref self.next();
            return ft;
        }
        if ref self.consume(")") {
            self.prog.types[ft].oldStyle = true;
            return ft;
        }
        var List<int> params = List<int>();
        var List<str> names = List<str>();
        var variadic = false;
        self.paramDepth += 1;
        let savedInner = self.innerDims;
        self.innerDims = 0;
        defer {
            self.paramDepth -= 1;
            self.innerDims = savedInner;
        }
        loop {
            if ref self.consume("...") {
                variadic = true;
                ref self.expect(")");
                break;
            }
            var attr = VarAttr {};
            let base = ref self.declspec(ref attr);
            var name = "";
            var pt = ref self.declarator(base, ref name);
            // arrays and functions as parameters are pointers
            let k = self.prog.types[pt].kind;
            if k == ast.TY_ARRAY {
                pt = ref self.prog.pointerTo(self.prog.types[pt].base);
            } else if k == ast.TY_FUNC {
                pt = ref self.prog.pointerTo(pt);
            }
            ref params.push(pt);
            ref names.push(name);
            if ref self.consume(")") { break; }
            ref self.expect(",");
            if self.failed { break; }
        }
        self.prog.types[ft].params = params;
        self.prog.types[ft].variadic = variadic;
        ref self.lastParamNames.clear();
        for nm in names { ref self.lastParamNames.push(nm); }
        ft
    }

    // ------------------------------------------------------------ struct, union, enum

    // packAt: the limit that #pragma pack sets at token i (0: none)
    fn packAt(view self, int i) : int {
        var lo = 0;
        var hi = self.packs.len();      // the first one after i
        while lo < hi {
            let m = (lo + hi) / 2;
            if self.packs[m].tok <= i { lo = m + 1; } else { hi = m; }
        }
        lo == 0 ? 0 : self.packs[lo - 1].align
    }

    fn structDecl(ref self, bool isUnion) : int {
        var attr = VarAttr {};
        var packed = false;
        while self.isWord("__attribute__") || self.isWord("__attribute") { ref self.skipAttribute(ref attr, ref packed); }
        var tag = "";
        if self.tok().kind == lex.TK_IDENT {
            tag = self.tok().text;
            ref self.next();
        }
        if tag != "" && !self.is("\{") {
            let t = self.findTag(tag);
            if t >= 0 { return t; }
            // a forward declaration
            let r = self.prog.recs.len();
            ref self.prog.recs.push(ast.Record { tag: tag, isUnion: isUnion });
            let ty = ref self.prog.addType(ast.CType { kind: isUnion ? ast.TY_UNION : ast.TY_STRUCT, size: 0, align: 1, rec: r });
            ref self.pushTag(tag, ty);
            return ty;
        }
        ref self.expect("\{");
        // a definition: complete an earlier declaration of the same scope, or make a new one
        var ty = -1;
        if tag != "" {
            let top = self.scopes.len() - 1;
            let t = self.scopes[top].tags.get(tag);
            if t != null && !self.prog.recs[self.prog.types[t].rec].complete { ty = t; }
        }
        if ty < 0 {
            let r = self.prog.recs.len();
            ref self.prog.recs.push(ast.Record { tag: tag, isUnion: isUnion });
            ty = ref self.prog.addType(ast.CType { kind: isUnion ? ast.TY_UNION : ast.TY_STRUCT, size: 0, align: 1, rec: r });
            if tag != "" { ref self.pushTag(tag, ty); }
        }
        let r = self.prog.types[ty].rec;
        var List<ast.Member> members = List<ast.Member>();
        while !ref self.consume("}") {
            if self.failed { return ty; }
            if self.isWord("_Static_assert") { ref self.skipStaticAssert(); continue; }
            // one ';' too many, which GCC and Clang take
            if ref self.consume(";") { continue; }
            var mattr = VarAttr {};
            self.sawPacked = false;
            let base = ref self.declspec(ref mattr);
            // an attribute after a struct's braces is the struct's
            let mpacked = self.sawPacked && self.prog.kind(base) != ast.TY_STRUCT && self.prog.kind(base) != ast.TY_UNION;
            if self.is(";") {
                // an anonymous struct or union member
                ref self.next();
                ref members.push(ast.Member { name: "", ty: base });
                continue;
            }
            loop {
                var name = "";
                var mt = base;
                self.sawAlign = 0;
                self.sawPacked = false;
                if !self.is(":") { mt = ref self.declarator(base, ref name); }
                var m = ast.Member { name: name, ty: mt };
                if ref self.consume(":") {
                    m.isBitfield = true;
                    m.bitWidth = int(ref self.constExpr());
                }
                var c = false;
                ref self.qualifiers(ref c);
                // _Alignas on a member aligns that member only: it gets its own
                // copy of the type, as the type (unsigned int, a struct) is
                // shared with every other use of it
                m.packed = self.sawPacked || mpacked;
                let own = max(mattr.align, self.sawAlign);
                m.align = own;
                if own > self.prog.types[m.ty].align {
                    var ct = self.prog.types[m.ty];
                    ct.align = own;
                    ct.raised = true;
                    m.ty = ref self.prog.addType(ct);
                }
                ref members.push(m);
                if ref self.consume(";") { break; }
                ref self.expect(",");
                if self.failed { return ty; }
            }
        }
        while self.isWord("__attribute__") || self.isWord("__attribute") { ref self.skipAttribute(ref attr, ref packed); }
        layoutRecord(ref self.prog, r, members, isUnion, packed, self.packAt(self.pos - 1));
        if attr.align > self.prog.recs[r].align { self.prog.recs[r].size = alignTo(self.prog.recs[r].size, attr.align); }
        self.prog.types[ty].size = self.prog.recs[r].size;
        self.prog.types[ty].align = attr.align > 0 ? max(attr.align, self.prog.recs[r].align) : self.prog.recs[r].align;
        self.prog.recs[r].align = self.prog.types[ty].align;
        // other type entries of the same record (const copies) share the layout
        if r < self.prog.recTypes.len() {
            let size = self.prog.types[ty].size;
            let align = self.prog.types[ty].align;
            for i in self.prog.recTypes[r] {
                if (self.prog.types[i].kind == ast.TY_STRUCT || self.prog.types[i].kind == ast.TY_UNION) && self.prog.types[i].rec == r {
                    self.prog.types[i].size = size;
                    self.prog.types[i].align = align;
                }
            }
        }
        ty
    }

    fn enumDecl(ref self) : int {
        // attributes may come after enum, after each enumerator and after the body
        var attr = VarAttr {};
        var packed = false;
        ref self.skipEnumAttrs(ref attr, ref packed);
        var tag = "";
        if self.tok().kind == lex.TK_IDENT {
            tag = self.tok().text;
            ref self.next();
        }
        // C23: enum tag : type { ... } fixes the underlying type
        var fixed = -1;
        if ref self.consume(":") { fixed = ref self.typename(); }
        var ty = ref self.prog.addType(ast.CType { kind: ast.TY_INT, size: 4, align: 4, isEnum: true });
        if fixed >= 0 {
            self.prog.types[ty].kind = self.prog.types[fixed].kind;
            self.prog.types[ty].size = self.prog.types[fixed].size;
            self.prog.types[ty].align = self.prog.types[fixed].align;
            self.prog.types[ty].isUnsigned = self.prog.types[fixed].isUnsigned;
        }
        if tag != "" && !self.is("\{") {
            let t = self.findTag(tag);
            if t >= 0 { return t; }
            ref self.pushTag(tag, ty);
            return ty;
        }
        ref self.expect("\{");
        var i64 val = 0;
        var i64 minv = 0;
        var i64 maxv = 0;
        while !ref self.consume("}") {
            if self.failed { break; }
            let name = ref self.ident();
            ref self.skipEnumAttrs(ref attr, ref packed);
            if ref self.consume("=") { val = ref self.constExpr(); }
            if val < minv { minv = val; }
            if val > maxv { maxv = val; }
            ref self.pushVar(name, VarScope { isEnumConst: true, enumVal: val });
            val += 1;
            if ref self.consume("}") { break; }
            ref self.expect(",");
            if self.failed { break; }
        }
        ref self.skipEnumAttrs(ref attr, ref packed);
        if fixed < 0 {
            ref self.sizeEnum(ty, minv, maxv, packed);
        }
        if tag != "" { ref self.pushTag(tag, ty); }
        ty
    }

    fn skipEnumAttrs(ref self, ref VarAttr attr, ref bool packed) {
        while self.isWord("__attribute__") || self.isWord("__attribute") { ref self.skipAttribute(ref attr, ref packed); }
    }

    // sizeEnum gives an enum its integer type as GCC does: int, or unsigned
    // int or long when the values do not fit; a packed enum takes the
    // smallest type that holds its values (unsigned when none is negative).
    fn sizeEnum(ref self, int ty, i64 minv, i64 maxv, bool packed) {
        let anyNeg = minv < 0;
        var kind = ast.TY_INT;
        var size = 4;
        var unsigned_ = false;
        if packed && (anyNeg ? minv >= -128 && maxv <= 127 : maxv <= 0xff) {
            kind = ast.TY_CHAR;
            size = 1;
            unsigned_ = !anyNeg;
        } else if packed && (anyNeg ? minv >= -32768 && maxv <= 32767 : maxv <= 0xffff) {
            kind = ast.TY_SHORT;
            size = 2;
            unsigned_ = !anyNeg;
        } else if anyNeg ? minv < -0x80000000 || maxv > 0x7fffffff : maxv > 0xffffffff {
            kind = ast.TY_LONG;
            size = 8;
            unsigned_ = false;
        } else {
            // a packed enum that needs 4 bytes is unsigned when it can be
            unsigned_ = !anyNeg && (maxv > 0x7fffffff || packed);
        }
        self.prog.types[ty].kind = kind;
        self.prog.types[ty].size = size;
        self.prog.types[ty].align = size;
        self.prog.types[ty].isUnsigned = unsigned_;
    }

    // ------------------------------------------------------------ typedefs, globals, functions

    fn parseTypedef(ref self, int base) {
        var first = true;
        while !ref self.consume(";") {
            if self.failed { break; }
            if !first { ref self.expect(","); }
            first = false;
            var name = "";
            let ty = ref self.declarator(base, ref name);
            if name == "" { ref self.error("typedef without a name"); return; }
            ref self.pushVar(name, VarScope { typedefTy: ty });
            // an anonymous struct named by its typedef
            let k = self.prog.types[ty].kind;
            if k == ast.TY_STRUCT || k == ast.TY_UNION {
                let r = self.prog.types[ty].rec;
                if self.prog.recs[r].tag == "" { self.prog.recs[r].tag = name; }
            }
            if self.failed { return; }
        }
    }

    // isFunctionDecl looks ahead: a declarator of function type, followed by a body or not.
    fn isFunctionDecl(ref self) : bool {
        if self.is(";") { return false; }
        let save = self.pos;
        let saveFailed = self.failed;
        let saveErrs = self.prog.errors.len();
        var name = "";
        let ty = ref self.declarator(ast.T_INT, ref name);
        let isFn = self.prog.types[ty].kind == ast.TY_FUNC;
        self.pos = save;
        self.failed = saveFailed;
        while self.prog.errors.len() > saveErrs { ref self.prog.errors.pop(); }
        isFn
    }

    fn findGlobal(view self, view str name) : int {
        let v = self.scopes[0].vars.get(name);
        if v != null && v.obj >= 0 { return v.obj; }
        -1
    }

    fn function(ref self, int base, VarAttr attr) {
        var name = "";
        self.sawWeak = false;
        self.sawCtor = -1;
        self.sawDtor = -1;
        let ty = ref self.declarator(base, ref name);
        let pnames = self.lastParamNames.clone();
        while self.isWord("__attribute__") || self.isWord("__asm__") || self.isWord("__asm") {
            var a = VarAttr {};
            var pk = false;
            if self.isWord("__attribute__") { ref self.skipAttribute(ref a, ref pk); } else { ref self.next(); ref self.skipParens(); }
            if a.noInline { attr.noInline = true; }
            if a.isInline { attr.isInline = true; }
        }
        if self.sawWeak { attr.isWeak = true; }
        if self.sawCtor >= 0 { attr.ctor = self.sawCtor; }
        if self.sawDtor >= 0 { attr.dtor = self.sawDtor; }
        var fo = self.findGlobal(name);
        if fo < 0 {
            fo = ref self.prog.addObj(ast.Obj { name: name, ty: ty, isFunction: true, isStatic: attr.isStatic, isInline: attr.isInline, noInline: attr.noInline, isWeak: attr.isWeak, file: self.tok().file });
            ref self.pushVar(name, VarScope { obj: fo });
            ref self.prog.globals.push(fo);
        } else {
            // a later declaration may carry the prototype
            if self.prog.types[self.prog.objs[fo].ty].oldStyle && !self.prog.types[ty].oldStyle { self.prog.objs[fo].ty = ty; }
            if attr.isStatic { self.prog.objs[fo].isStatic = true; }
            if attr.isInline { self.prog.objs[fo].isInline = true; }
            if attr.noInline { self.prog.objs[fo].noInline = true; }
            if attr.isWeak { self.prog.objs[fo].isWeak = true; }
        }
        if attr.ctor >= 0 { self.prog.objs[fo].ctor = attr.ctor; }
        if attr.dtor >= 0 { self.prog.objs[fo].dtor = attr.dtor; }
        if ref self.consume(";") { return; }
        if self.is(",") {
            // int f(void), g(void);
            while ref self.consume(",") {
                var n2 = "";
                let t2 = ref self.declarator(base, ref n2);
                if self.findGlobal(n2) < 0 {
                    let o2 = ref self.prog.addObj(ast.Obj { name: n2, ty: t2, isFunction: self.prog.types[t2].kind == ast.TY_FUNC, isStatic: attr.isStatic, isExtern: true });
                    ref self.pushVar(n2, VarScope { obj: o2 });
                    ref self.prog.globals.push(o2);
                }
            }
            ref self.expect(";");
            return;
        }
        // a definition
        if self.prog.objs[fo].isDefinition { ref self.error("redefinition of {name}"); return; }
        self.prog.objs[fo].isDefinition = true;
        self.prog.objs[fo].ty = ty;
        self.prog.objs[fo].file = self.tok().file;
        if self.prog.objs[fo].isStatic && self.tok().file != self.mainFile && self.is("\{") {
            // nothing in the file calls a constructor
            let used = self.usedEarly.has(fo) || self.prog.objs[fo].ctor >= 0 || self.prog.objs[fo].dtor >= 0;
            ref self.putOffOf.set(fo, self.putOff.len());
            ref self.putOff.push(PutOff { obj: fo, ty: ty, start: self.declStart, body: self.pos, names: pnames });
            if used { ref self.want(fo); }
            ref self.skipBraces();
            return;
        }
        ref self.functionBody(fo, ty, pnames);
    }

    // want: the file uses function o. When its body was put off, it is one
    // to parse; when it is not defined yet, it will not be put off for good.
    fn want(ref self, int o) {
        let d = self.putOffOf.get(o);
        if d == null {
            if !self.prog.objs[o].isDefinition { ref self.usedEarly.set(o, true); }
            return;
        }
        if self.putOff[d].wanted { return; }
        self.putOff[d].wanted = true;
        ref self.wanted.push(d);
    }

    // skipBraces moves past the "{" here and what it encloses.
    fn skipBraces(ref self) {
        var depth = 0;
        while self.tok().kind != lex.TK_EOF {
            if self.is("\{") { depth += 1; }
            if self.is("\}") { depth -= 1; }
            ref self.next();
            if depth == 0 { return; }
        }
    }

    // functionBody parses the body of function fo, of type ty.
    fn functionBody(ref self, int fo, int ty, view List<str> pnames) {
        let name = self.prog.objs[fo].name;
        self.curFn = fo;
        self.cleanups = List<Cleanup>();
        self.breakBase = 0;
        self.contBase = 0;
        self.jumps = List<Jump>();
        self.labelCleanups = Map<str, List<Cleanup>>();
        self.labelIds = Map<str, int>();
        self.labelOrder = List<str>();
        self.gotoVar = -1;
        self.valueBlock = false;
        ref self.enterScope();
        let ft = self.prog.types[ty];
        var List<int> params = List<int>();
        for i, pt in ft.params {
            var pn = i < pnames.len() ? pnames[i] : "";
            if pn == "" { pn = "__p{i}"; }
            let po = ref self.newLocal(pn, pt);
            ref params.push(po);
        }
        self.prog.objs[fo].params = params;
        // __func__
        let fname = ref self.stringObj(name);
        ref self.pushVar("__func__", VarScope { obj: fname });
        ref self.pushVar("__FUNCTION__", VarScope { obj: fname });
        ref self.pushVar("__PRETTY_FUNCTION__", VarScope { obj: fname });
        ref self.expect("\{");
        let body = ref self.compoundStmt();
        // a failed body is left to recover, which keeps the function declared
        if self.failed { return; }
        ref self.gotoCleanups();
        self.prog.objs[fo].body = ref self.labelDispatch(body);
        ref self.leaveScope();
        self.curFn = -1;
    }

    fn newLocal(ref self, str name, int ty) : int {
        let o = ref self.prog.addObj(ast.Obj { name: name, ty: ty, isLocal: true });
        ref self.pushVar(name, VarScope { obj: o });
        if self.curFn >= 0 { ref self.prog.objs[self.curFn].locals.push(o); }
        o
    }

    // stringObj makes a hidden static char array holding s.
    fn stringObj(ref self, view str s) : int {
        var List<u8> bytes = List<u8>();
        for b in s.bytes() { ref bytes.push(b); }
        let si = self.prog.strs.len();
        ref self.prog.strs.push(bytes);
        let at = ref self.prog.arrayOf(ast.T_CHAR, s.len() + 1);
        let init = self.prog.inits.len();
        ref self.prog.inits.push(ast.Init { ty: at, strBytes: si });
        self.anon += 1;
        let o = ref self.prog.addObj(ast.Obj { name: "__str{self.anon}", ty: at, isStatic: true, isDefinition: true, isConst: true, init: init });
        ref self.prog.globals.push(o);
        o
    }

    fn globalVariable(ref self, int base, VarAttr attr) {
        var first = true;
        while !ref self.consume(";") {
            if self.failed { break; }
            if !first { ref self.expect(","); }
            first = false;
            var name = "";
            var ty = ref self.declarator(base, ref name);
            ref self.skipAttrsOnly();
            if name == "" { ref self.error("variable without a name"); return; }
            var o = self.findGlobal(name);
            if o < 0 {
                o = ref self.prog.addObj(ast.Obj { name: name, ty: ty, isStatic: attr.isStatic, isExtern: attr.isExtern, isFunction: self.prog.types[ty].kind == ast.TY_FUNC, file: self.tok().file });
                ref self.pushVar(name, VarScope { obj: o });
                ref self.prog.globals.push(o);
            } else if self.prog.types[self.prog.objs[o].ty].kind == ast.TY_ARRAY && self.prog.types[self.prog.objs[o].ty].arrayLen < 0 {
                self.prog.objs[o].ty = ty;
            }
            if self.prog.types[ty].isConst { self.prog.objs[o].isConst = true; }
            if !attr.isExtern { self.prog.objs[o].isDefinition = true; self.prog.objs[o].isExtern = false; }
            if attr.isStatic { self.prog.objs[o].isStatic = true; }
            if ref self.consume("=") {
                let init = ref self.initializer(ref ty);
                self.prog.objs[o].ty = ty;
                self.prog.objs[o].init = init;
                self.prog.objs[o].isDefinition = true;
            }
            if self.failed { return; }
        }
    }

    // ------------------------------------------------------------ initializers

    // initializer parses an initializer for an object of type ty (completing an
    // array of unknown length) into an Init.
    fn initializer(ref self, ref int ty) : int {
        let k = self.prog.types[ty].kind;
        if k == ast.TY_ARRAY {
            let et = self.prog.types[ty].base;
            let ek = self.prog.types[et].kind;
            // char s[] = "abc"   or   = { "abc" }
            var braced = false;
            if self.is("\{") && self.toks[self.pos + 1].kind == lex.TK_STR && self.toks[self.pos + 2].text == "}" { braced = true; }
            if (self.tok().kind == lex.TK_STR || braced) && (ek == ast.TY_CHAR || ek == ast.TY_SHORT || ek == ast.TY_INT) {
                if braced { ref self.next(); }
                let t = self.tok();
                ref self.next();
                if braced { ref self.expect("}"); }
                let si = self.prog.strs.len();
                var List<u8> bytes = t.bytes.clone();
                let w = self.prog.types[et].size;
                ref self.prog.strs.push(bytes);
                if self.prog.types[ty].arrayLen < 0 {
                    ty = ref self.prog.arrayOf(et, t.bytes.len() / w + 1);
                }
                let id = self.prog.inits.len();
                ref self.prog.inits.push(ast.Init { ty: ty, strBytes: si });
                return id;
            }
            if !self.is("\{") {
                // brace elision only happens inside an enclosing initializer
                ref self.error("expected an array initializer");
                return -1;
            }
            ref self.next();
            var List<int> kids = List<int>();
            var idx = 0;
            var maxIdx = 0;
            while !ref self.consume("}") {
                if self.failed { break; }
                if ref self.consume("[") {
                    idx = int(ref self.constExpr());
                    if ref self.consume("...") {
                        let hi = int(ref self.constExpr());
                        ref self.expect("]");
                        ref self.consume("=");
                        var et2 = et;
                        let e = ref self.initializer(ref et2);
                        while idx <= hi {
                            while kids.len() <= idx { ref kids.push(-1); }
                            kids[idx] = e;
                            idx += 1;
                        }
                        if idx > maxIdx { maxIdx = idx; }
                        if ref self.consume("}") { break; }
                        ref self.expect(",");
                        continue;
                    }
                    ref self.expect("]");
                    if self.is(".") || self.is("[") {
                        while kids.len() <= idx { ref kids.push(-1); }
                        kids[idx] = ref self.designatedInit(et, kids[idx]);
                        idx += 1;
                        if idx > maxIdx { maxIdx = idx; }
                        if ref self.consume("}") { break; }
                        ref self.expect(",");
                        continue;
                    }
                    ref self.consume("=");
                }
                var et2 = et;
                let e = ref self.elemInitializer(ref et2);
                while kids.len() <= idx { ref kids.push(-1); }
                kids[idx] = e;
                idx += 1;
                if idx > maxIdx { maxIdx = idx; }
                if ref self.consume("}") { break; }
                ref self.expect(",");
                if self.failed { return -1; }
            }
            if self.prog.types[ty].arrayLen < 0 { ty = ref self.prog.arrayOf(et, maxIdx); }
            let id = self.prog.inits.len();
            ref self.prog.inits.push(ast.Init { ty: ty, kids: kids });
            return id;
        }
        if k == ast.TY_STRUCT || k == ast.TY_UNION {
            if !self.is("\{") {
                // a struct from an expression of the same type
                let e = ref self.assign();
                let id = self.prog.inits.len();
                ref self.prog.inits.push(ast.Init { ty: ty, expr: e });
                return id;
            }
            ref self.next();
            let r = self.prog.types[ty].rec;
            let nm = self.prog.recs[r].members.len();
            var List<int> kids = List<int>();
            for i in 0..nm { ref kids.push(-1); }
            var mi = 0;
            let isUnion = k == ast.TY_UNION;
            while !ref self.consume("}") {
                if self.failed { break; }
                if self.is(".") {
                    let dpos = self.pos;
                    ref self.next();
                    let fname = ref self.ident();
                    mi = self.memberIndex(r, fname);
                    if mi < 0 {
                        // a member of an anonymous struct or union member
                        let ai = self.anonPath(r, fname);
                        if ai < 0 { ref self.error("no member {fname}"); return -1; }
                        self.pos = dpos;
                        kids[ai] = ref self.designatedInit(self.prog.recs[r].members[ai].ty, kids[ai]);
                        mi = ai + 1;
                        if ref self.consume("}") { break; }
                        ref self.expect(",");
                        continue;
                    }
                    if self.is(".") || self.is("[") {
                        kids[mi] = ref self.designatedInit(self.prog.recs[r].members[mi].ty, kids[mi]);
                        mi += 1;
                        if isUnion { mi = nm; }
                        if ref self.consume("}") { break; }
                        ref self.expect(",");
                        continue;
                    }
                    ref self.consume("=");
                }
                if mi >= nm {
                    ref self.error("too many initializers");
                    return -1;
                }
                var mt = self.prog.recs[r].members[mi].ty;
                let e = ref self.elemInitializer(ref mt);
                kids[mi] = e;
                mi += 1;
                if isUnion { mi = nm; }
                if ref self.consume("}") { break; }
                ref self.expect(",");
                if self.failed { return -1; }
            }
            let id = self.prog.inits.len();
            ref self.prog.inits.push(ast.Init { ty: ty, kids: kids });
            return id;
        }
        // a scalar, possibly in braces
        var braces = 0;
        while ref self.consume("\{") { braces += 1; }
        let e0 = ref self.assign();
        let e = ref self.convert(e0, ty);
        while braces > 0 {
            ref self.consume(",");
            ref self.expect("}");
            braces -= 1;
        }
        let id = self.prog.inits.len();
        ref self.prog.inits.push(ast.Init { ty: ty, expr: e });
        id
    }

    // designatedInit: a designator chain (".a.b[2] = v") into an object of
    // type ty, merged with the elements already set in init (or -1).
    fn designatedInit(ref self, int ty, int init) : int {
        let k = self.prog.types[ty].kind;
        var List<int> kids = List<int>();
        if init >= 0 && self.prog.inits[init].expr < 0 && self.prog.inits[init].strBytes < 0 { kids = self.prog.inits[init].kids.clone(); }
        var slot = -1;
        var et = -1;
        if k == ast.TY_STRUCT || k == ast.TY_UNION {
            let r = self.prog.types[ty].rec;
            let nm = self.prog.recs[r].members.len();
            while kids.len() < nm { ref kids.push(-1); }
            let dpos = self.pos;
            ref self.expect(".");
            let fname = ref self.ident();
            slot = self.memberIndex(r, fname);
            if slot < 0 {
                let ai = self.anonPath(r, fname);
                if ai < 0 { ref self.error("no member {fname}"); return -1; }
                self.pos = dpos;
                kids[ai] = ref self.designatedInit(self.prog.recs[r].members[ai].ty, kids[ai]);
                let id = self.prog.inits.len();
                ref self.prog.inits.push(ast.Init { ty: ty, kids: kids });
                return id;
            }
            et = self.prog.recs[r].members[slot].ty;
            if k == ast.TY_UNION {
                // one member of a union at a time
                for i in 0..nm { if i != slot { kids[i] = -1; } }
            }
        } else if k == ast.TY_ARRAY {
            ref self.expect("[");
            slot = int(ref self.constExpr());
            ref self.expect("]");
            et = self.prog.types[ty].base;
            while kids.len() <= slot { ref kids.push(-1); }
        } else {
            ref self.error("designator into a scalar");
            return -1;
        }
        if self.is(".") || self.is("[") {
            kids[slot] = ref self.designatedInit(et, kids[slot]);
        } else {
            ref self.consume("=");
            var et2 = et;
            kids[slot] = ref self.elemInitializer(ref et2);
        }
        // a value without a designator goes to the next element of the same
        // object: { .mux.a = 1, 2 } sets mux.b
        if k != ast.TY_UNION {
            let n = k == ast.TY_ARRAY ? self.prog.types[ty].arrayLen : kids.len();
            while slot + 1 < n && self.is(",") && self.peekText(1) != "}" && self.peekText(1) != "." && self.peekText(1) != "[" {
                ref self.next();
                slot += 1;
                while kids.len() <= slot { ref kids.push(-1); }
                var et2 = k == ast.TY_ARRAY ? et : self.prog.recs[self.prog.types[ty].rec].members[slot].ty;
                kids[slot] = ref self.elemInitializer(ref et2);
                if self.failed { return -1; }
            }
        }
        let id = self.prog.inits.len();
        ref self.prog.inits.push(ast.Init { ty: ty, kids: kids });
        id
    }

    // elemInitializer: an element of an aggregate initializer, with brace elision.
    fn elemInitializer(ref self, ref int ty) : int {
        let k = self.prog.types[ty].kind;
        if self.is("\{") || (k != ast.TY_ARRAY && k != ast.TY_STRUCT && k != ast.TY_UNION) {
            return ref self.initializer(ref ty);
        }
        if k == ast.TY_ARRAY && self.tok().kind == lex.TK_STR { return ref self.initializer(ref ty); }
        if k == ast.TY_STRUCT || k == ast.TY_UNION {
            // a struct-valued expression, or brace-elided members
            let save = self.pos;
            let e = ref self.assign();
            let et = self.prog.nodes[e].ty;
            if self.prog.types[et].kind == k && self.prog.types[et].rec == self.prog.types[ty].rec {
                let id = self.prog.inits.len();
                ref self.prog.inits.push(ast.Init { ty: ty, expr: e });
                return id;
            }
            self.pos = save;
            let r = self.prog.types[ty].rec;
            let nm = self.prog.recs[r].members.len();
            var List<int> kids = List<int>();
            for i in 0..nm { ref kids.push(-1); }
            var mi = 0;
            while mi < nm {
                var mt = self.prog.recs[r].members[mi].ty;
                kids[mi] = ref self.elemInitializer(ref mt);
                mi += 1;
                if k == ast.TY_UNION { break; }
                if mi < nm {
                    if self.is(",") && !(self.peekText(1) == "}") && !(self.peekText(1) == ".") && !(self.peekText(1) == "[") {
                        ref self.next();
                    } else {
                        break;
                    }
                }
            }
            let id = self.prog.inits.len();
            ref self.prog.inits.push(ast.Init { ty: ty, kids: kids });
            return id;
        }
        // brace-elided array
        let et = self.prog.types[ty].base;
        let n = self.prog.types[ty].arrayLen;
        var List<int> kids = List<int>();
        var i = 0;
        while n < 0 || i < n {
            var et2 = et;
            ref kids.push(ref self.elemInitializer(ref et2));
            i += 1;
            if (n < 0 || i < n) && self.is(",") && !(self.peekText(1) == "}") && !(self.peekText(1) == ".") && !(self.peekText(1) == "[") {
                ref self.next();
            } else {
                break;
            }
        }
        let id = self.prog.inits.len();
        ref self.prog.inits.push(ast.Init { ty: ty, kids: kids });
        id
    }

    fn memberIndex(view self, int r, view str name) : int {
        for i, m in self.prog.recs[r].members {
            if m.name == name { return i; }
        }
        -1
    }

    // anonPath: the index of the anonymous member of r that holds name, or -1.
    fn anonPath(view self, int r, view str name) : int {
        for i, m in self.prog.recs[r].members {
            if m.name == "" {
                let k = self.prog.types[m.ty].kind;
                if k == ast.TY_STRUCT || k == ast.TY_UNION {
                    let r2 = self.prog.types[m.ty].rec;
                    if self.memberIndex(r2, name) >= 0 || self.anonPath(r2, name) >= 0 { return i; }
                }
            }
        }
        -1
    }

    // localInit turns an initializer of local o into assignment statements.
    fn localInit(ref self, int o, int init, ref List<int> stmts) {
        let ty = self.prog.objs[o].ty;
        let v = ref self.varNode(o);
        // zero the whole object first for aggregates (C zero-fills the rest)
        if self.prog.isAggregate(ty) {
            let z = ref self.prog.addNode(ast.Node { kind: ast.ND_ZERO, ty: ty });
            let a = ref self.prog.addNode(ast.Node { kind: ast.ND_ASSIGN, ty: ty, lhs: v, rhs: z });
            ref stmts.push(ref self.exprStmt(a));
        }
        ref self.initAssign(v, init, ref stmts);
    }

    fn initAssign(ref self, int place, int init, ref List<int> stmts) {
        if init < 0 { return; }
        let it = self.prog.inits[init];
        let ty = self.prog.nodes[place].ty;
        if it.expr >= 0 {
            let e = ref self.convert(it.expr, ty);
            let a = ref self.prog.addNode(ast.Node { kind: ast.ND_ASSIGN, ty: ty, lhs: place, rhs: e });
            ref stmts.push(ref self.exprStmt(a));
            return;
        }
        if it.strBytes >= 0 {
            // copy the string's bytes and its terminator
            let et = self.prog.types[ty].base;
            let bytes = self.prog.strs[it.strBytes];
            let w = self.prog.types[et].size;
            let n = self.prog.types[ty].arrayLen;
            var i = 0;
            while i < n {
                var i64 v = 0;
                if i * w < bytes.len() {
                    var k = w - 1;
                    while k >= 0 {
                        if i * w + k < bytes.len() { v = (v << 8) | i64(bytes[i * w + k]); }
                        k -= 1;
                    }
                }
                if v != 0 {
                    let idx = ref self.numNode(i64(i), ast.T_LONG);
                    let el = ref self.prog.addNode(ast.Node { kind: ast.ND_INDEX, ty: et, lhs: place, rhs: idx });
                    let num = ref self.numNode(w == 1 && v >= 128 ? v - 256 : v, et);
                    let a = ref self.prog.addNode(ast.Node { kind: ast.ND_ASSIGN, ty: et, lhs: el, rhs: num });
                    ref stmts.push(ref self.exprStmt(a));
                }
                i += 1;
            }
            return;
        }
        let k = self.prog.types[ty].kind;
        if k == ast.TY_ARRAY {
            let et = self.prog.types[ty].base;
            for i, kid in it.kids {
                if kid < 0 { continue; }
                let idx = ref self.numNode(i64(i), ast.T_LONG);
                let el = ref self.prog.addNode(ast.Node { kind: ast.ND_INDEX, ty: et, lhs: place, rhs: idx });
                ref self.initAssign(el, kid, ref stmts);
            }
            return;
        }
        let r = self.prog.types[ty].rec;
        for i, kid in it.kids {
            if kid < 0 { continue; }
            let m = ref self.prog.addNode(ast.Node { kind: ast.ND_MEMBER, ty: self.prog.recs[r].members[i].ty, lhs: place, member: i });
            ref self.initAssign(m, kid, ref stmts);
        }
    }

    // labelName: the name that the label written as name gets. The labels of
    // a function share one space, but __label__ makes one that is its block's
    // own (a macro's label, when the function uses the macro twice).
    fn labelName(view self, view str name) : str {
        var i = self.scopes.len() - 1;
        while i > 0 {
            let l = self.scopes[i].labels.get(name);
            if l != null { return l; }
            i -= 1;
        }
        name
    }

    // localLabels: __label__ a, b;
    fn localLabels(ref self) {
        ref self.next();
        loop {
            let name = ref self.ident();
            if self.failed { return; }
            self.anon += 1;
            let top = self.scopes.len() - 1;
            ref self.scopes[top].labels.set(name, "{name}__{self.anon}");
            if !ref self.consume(",") { break; }
        }
        ref self.expect(";");
    }

    // ------------------------------------------------------------ cleanups

    // addCleanup: the local o was declared with cleanup(name)
    fn addCleanup(ref self, view str name, int o) {
        if name == "" { return; }
        let v = self.findVar(name);
        if v == null || v.obj < 0 || !self.prog.objs[v.obj].isFunction || self.prog.types[self.prog.objs[v.obj].ty].params.len() != 1 {
            ref self.error("cleanup({name}): not a function with one parameter");
            return;
        }
        ref self.cleanups.push(Cleanup { local: o, func: v.obj });
    }

    // ------------------------------------------------------------ labels as values

    // labelValue: GNU's &&label, a number of its own for each label of the
    // function (never 0), as a void *.
    fn labelValue(ref self) : int {
        let name = ref self.ident();
        if self.curFn < 0 { ref self.error("&&{name} outside a function"); }
        let l = self.labelName(name);
        var k = self.labelIds.get(l) ?? 0;
        if k == 0 {
            ref self.labelOrder.push(l);
            k = self.labelOrder.len();
            ref self.labelIds.set(l, k);
        }
        ref self.convert(ref self.numNode(k, ast.T_LONG), ast.T_VOIDPTR)
    }

    // computedGoto: goto *e; keeps e's number and goes to the function's one
    // dispatch, which labelDispatch writes once every label is known.
    fn computedGoto(ref self, int file, int line) : int {
        let e = ref self.convert(ref self.decay(ref self.expr()), ast.T_LONG);
        ref self.expect(";");
        if self.gotoVar < 0 { self.gotoVar = ref self.newLocal("goto_to", ast.T_LONG); }
        let set = ref self.exprStmt(ref self.assignNode(ref self.varNode(self.gotoVar), e));
        let go = ref self.prog.addNode(ast.Node { kind: ast.ND_GOTO, name: DISPATCH, file: file, line: line });
        ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: [set, go] })
    }

    // labelDispatch puts the dispatch before the function's body, where only
    // a goto reaches it: if (0) { dispatch: switch (goto_to) { case 1: goto
    // the first label; ... } }
    fn labelDispatch(ref self, int body) : int {
        if self.gotoVar < 0 { return body; }
        var List<int> cases = List<int>();
        for i, l in self.labelOrder {
            let go = ref self.prog.addNode(ast.Node { kind: ast.ND_GOTO, name: l });
            ref cases.push(ref self.prog.addNode(ast.Node { kind: ast.ND_CASE, ival: i + 1, ival2: i + 1, body: go }));
        }
        let sb = ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: cases });
        let sw = ref self.prog.addNode(ast.Node { kind: ast.ND_SWITCH, cond: ref self.varNode(self.gotoVar), body: sb, kids: cases });
        let lab = ref self.prog.addNode(ast.Node { kind: ast.ND_LABEL, name: DISPATCH, body: sw });
        let never = ref self.numNode(0, ast.T_INT);
        let top = ref self.prog.addNode(ast.Node { kind: ast.ND_IF, cond: never, then: ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: [lab] }) });
        ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: [top, body] })
    }

    // cleanupCalls: the calls of list's cleanups from index from on, the last first
    fn cleanupCalls(ref self, view List<Cleanup> list, int from, ref List<int> out) {
        var i = list.len() - 1;
        while i >= from {
            let c = list[i];
            let ft = self.prog.objs[c.func].ty;
            let pt = ref self.prog.pointerTo(self.prog.objs[c.local].ty);
            let a = ref self.prog.addNode(ast.Node { kind: ast.ND_ADDR, ty: pt, lhs: ref self.varNode(c.local) });
            let arg = ref self.convert(a, self.prog.types[ft].params[0]);
            self.prog.objs[c.func].used = true;
            let call = ref self.prog.addNode(ast.Node {
                kind: ast.ND_CALL,
                ty: self.prog.types[ft].ret,
                lhs: ref self.varNode(c.func),
                kids: [arg],
                fnTy: ft,
                line: self.tok().line,
            });
            ref out.push(ref self.exprStmt(call));
            i -= 1;
        }
    }

    // jumpOut: the statement n, which leaves the scopes whose cleanups start
    // at from
    fn jumpOut(ref self, int n, int from) : int {
        if self.cleanups.len() <= from { return n; }
        var List<int> kids = List<int>();
        ref self.cleanupCalls(self.cleanups.clone(), from, ref kids);
        ref kids.push(n);
        ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: kids })
    }

    // returnStmt: return e (e < 0: nothing); the value is taken before the
    // cleanups
    fn returnStmt(ref self, int e, int file, int line) : int {
        if self.cleanups.len() == 0 { return ref self.prog.addNode(ast.Node { kind: ast.ND_RETURN, lhs: e, file: file, line: line }); }
        var List<int> kids = List<int>();
        var v = e;
        if e >= 0 && self.prog.kind(self.ty(e)) == ast.TY_VOID {
            ref kids.push(ref self.exprStmt(e));
            v = -1;
        } else if e >= 0 {
            self.anon += 1;
            let o = ref self.newLocal("__ret{self.anon}", ref self.prog.unqual(self.ty(e)));
            ref kids.push(ref self.exprStmt(ref self.assignNode(ref self.varNode(o), e)));
            v = ref self.varNode(o);
        }
        ref self.cleanupCalls(self.cleanups.clone(), 0, ref kids);
        ref kids.push(ref self.prog.addNode(ast.Node { kind: ast.ND_RETURN, lhs: v, file: file, line: line }));
        ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: kids })
    }

    // gotoCleanups: each goto runs the cleanups that are open at it and not
    // at its label
    fn gotoCleanups(ref self) {
        let jumps = self.jumps;
        for j in jumps {
            let at = self.labelCleanups.get(j.label) ?? List<Cleanup>();
            var k = 0;
            while k < at.len() && k < j.active.len() && at[k].local == j.active[k].local { k += 1; }
            if k == j.active.len() { continue; }
            var List<int> kids = List<int>();
            ref self.cleanupCalls(j.active, k, ref kids);
            ref kids.push(self.prog.nodes[j.block].kids[0]);
            self.prog.nodes[j.block].kids = kids;
        }
    }

    // endsInJump: control does not reach what follows the statement n
    fn endsInJump(view self, int n) : bool {
        let nd = self.prog.nodes[n];
        if nd.kind == ast.ND_BLOCK { return nd.kids.len() > 0 && self.endsInJump(nd.kids[nd.kids.len() - 1]); }
        nd.kind == ast.ND_RETURN || nd.kind == ast.ND_BREAK || nd.kind == ast.ND_CONTINUE || nd.kind == ast.ND_GOTO
    }

    // endCleanups closes a scope: the cleanups from base on run after the
    // statements kids, whose last one's value a statement expression has
    fn endCleanups(ref self, int base, bool value, ref List<int> kids) {
        if self.cleanups.len() <= base { return; }
        let list = self.cleanups.clone();
        ref self.cleanups.truncate(base);
        if kids.len() > 0 && self.endsInJump(kids[kids.len() - 1]) { return; }
        var v = -1;
        if value && kids.len() > 0 {
            let last = self.prog.nodes[kids[kids.len() - 1]];
            if last.kind == ast.ND_EXPR_STMT && self.prog.kind(self.ty(last.lhs)) != ast.TY_VOID {
                let e = ref self.decay(last.lhs);
                self.anon += 1;
                v = ref self.newLocal("__val{self.anon}", ref self.prog.unqual(self.ty(e)));
                kids[kids.len() - 1] = ref self.exprStmt(ref self.assignNode(ref self.varNode(v), e));
            }
        }
        ref self.cleanupCalls(list, base, ref kids);
        if v >= 0 { ref kids.push(ref self.exprStmt(ref self.varNode(v))); }
    }

    // loopBody: the statement that a loop repeats
    fn loopBody(ref self) : int {
        let b = self.breakBase;
        let c = self.contBase;
        self.breakBase = self.cleanups.len();
        self.contBase = self.cleanups.len();
        let n = ref self.stmt();
        self.breakBase = b;
        self.contBase = c;
        n
    }

    // ------------------------------------------------------------ statements

    fn exprStmt(ref self, int e) : int {
        ref self.prog.addNode(ast.Node { kind: ast.ND_EXPR_STMT, lhs: e, file: self.tok().file, line: self.tok().line })
    }

    fn compoundStmt(ref self) : int {
        var List<int> kids = List<int>();
        let value = self.valueBlock;
        self.valueBlock = false;
        let base = self.cleanups.len();
        ref self.enterScope();
        while !ref self.consume("}") {
            if self.failed { break; }
            if self.isWord("_Static_assert") { ref self.skipStaticAssert(); continue; }
            if self.isWord("__label__") { ref self.localLabels(); continue; }
            if self.isAttrStmt() {
                ref self.skipAttrsOnly();
                ref self.expect(";");
                continue;
            }
            if self.isTypename() && !(self.peekText(1) == ":") {
                var attr = VarAttr {};
                let base = ref self.declspec(ref attr);
                if attr.isTypedef {
                    ref self.parseTypedef(base);
                    continue;
                }
                if ref self.isFunctionDecl() && !attr.isStatic {
                    // a local function declaration
                    var name = "";
                    let ft = ref self.declarator(base, ref name);
                    let g = self.findGlobal(name);
                    if g >= 0 {
                        ref self.pushVar(name, VarScope { obj: g });
                    } else {
                        let o = ref self.prog.addObj(ast.Obj { name: name, ty: ft, isFunction: true, isExtern: true });
                        ref self.scopes[0].vars.set(name, VarScope { obj: o });
                        ref self.prog.globals.push(o);
                        ref self.pushVar(name, VarScope { obj: o });
                    }
                    while ref self.consume(",") {
                        var n2 = "";
                        ref self.declarator(base, ref n2);
                    }
                    ref self.expect(";");
                    continue;
                }
                ref self.declaration(base, attr, ref kids);
                continue;
            }
            ref kids.push(ref self.stmt());
        }
        if value {
            // ({ ...; out: x; }) has the value x: the label stands alone
            while kids.len() > 0 {
                let l = kids[kids.len() - 1];
                let inner = self.prog.nodes[l].body;
                if self.prog.nodes[l].kind != ast.ND_LABEL || self.prog.nodes[inner].kind == ast.ND_EMPTY { break; }
                self.prog.nodes[l].body = ref self.prog.addNode(ast.Node { kind: ast.ND_EMPTY });
                ref kids.push(inner);
            }
        }
        ref self.endCleanups(base, value, ref kids);
        ref self.leaveScope();
        ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: kids })
    }

    fn declaration(ref self, int base, VarAttr attr, ref List<int> stmts) {
        var first = true;
        while !ref self.consume(";") {
            if self.failed { break; }
            if !first { ref self.expect(","); }
            first = false;
            var name = "";
            self.vlaLen = -1;
            self.vlaOk = !attr.isStatic && !attr.isExtern;
            self.sawCleanup = "";
            var ty = ref self.declarator(base, ref name);
            self.vlaOk = false;
            ref self.skipAttrsOnly();
            let cleanup = self.sawCleanup != "" ? self.sawCleanup : attr.cleanup;
            if self.vlaLen >= 0 {
                if self.is("=") || self.prog.kind(ty) != ast.TY_ARRAY {
                    ref self.error("{name}: this use of an array length known at run time is not supported");
                    return;
                }
                ref self.vla(name, self.prog.types[ty].base, self.vlaLen, ref stmts);
                continue;
            }
            if attr.autoType {
                // __auto_type x = e: x takes e's type, decayed
                if attr.isStatic || attr.isExtern || !self.is("=") {
                    ref self.error("__auto_type is supported only on a local with an initializer");
                    return;
                }
                ref self.next();
                let e = ref self.decay(ref self.assign());
                let vt = ref self.prog.unqual(self.ty(e));
                let o = ref self.newLocal(name, vt);
                let a = ref self.prog.addNode(ast.Node { kind: ast.ND_ASSIGN, ty: vt, lhs: ref self.varNode(o), rhs: ref self.convert(e, vt) });
                ref stmts.push(ref self.exprStmt(a));
                ref self.addCleanup(cleanup, o);
                if self.failed { return; }
                continue;
            }
            if self.prog.types[ty].kind == ast.TY_VOID { ref self.error("variable declared void"); return; }
            if attr.isStatic || attr.isExtern {
                // a static local is a global with a hidden name
                if attr.isExtern {
                    let g = self.findGlobal(name);
                    if g >= 0 { ref self.pushVar(name, VarScope { obj: g }); continue; }
                    let o = ref self.prog.addObj(ast.Obj { name: name, ty: ty, isExtern: true });
                    ref self.scopes[0].vars.set(name, VarScope { obj: o });
                    ref self.prog.globals.push(o);
                    ref self.pushVar(name, VarScope { obj: o });
                    continue;
                }
                let fname = self.curFn >= 0 ? self.prog.objs[self.curFn].name : "";
                self.anon += 1;
                let o = ref self.prog.addObj(ast.Obj { name: "{fname}_{name}", ty: ty, isStatic: true, isStaticLocal: true, isDefinition: true, file: self.tok().file });
                if self.prog.types[ty].isConst { self.prog.objs[o].isConst = true; }
                ref self.pushVar(name, VarScope { obj: o });
                if ref self.consume("=") {
                    let outer = self.staticInit;
                    self.staticInit = true;
                    let init = ref self.initializer(ref ty);
                    self.staticInit = outer;
                    self.prog.objs[o].ty = ty;
                    self.prog.objs[o].init = init;
                }
                ref self.prog.globals.push(o);
                continue;
            }
            if ref self.consume("=") {
                // the variable is in scope in its own initializer
                let o = ref self.newLocal(name, ty);
                let init = ref self.initializer(ref ty);
                self.prog.objs[o].ty = ty;
                ref self.localInit(o, init, ref stmts);
                ref self.addCleanup(cleanup, o);
            } else {
                let o = ref self.newLocal(name, ty);
                ref self.addCleanup(cleanup, o);
                // a fresh local each time its block is entered: zero is fine (C leaves it undefined)
            }
            if self.failed { return; }
        }
    }

    // vla declares T name[len] with a length known at run time: a pointer to
    // memory of the function's stack frame. The memory stays until the
    // function returns, so a declaration in a loop takes new memory only for
    // more elements than it has (locals keep their values between the
    // rounds of a loop, and begin as zero).
    fn vla(ref self, view str name, int elem, int len, ref List<int> stmts) {
        let n = ref self.convert(ref self.decay(len), ast.T_ULONG);
        let lenVar = ref self.newLocal("{name}_len", ast.T_ULONG);
        let capVar = ref self.newLocal("{name}_cap", ast.T_ULONG);
        let pt = ref self.prog.pointerTo(elem);
        let p = ref self.newLocal(name, pt);
        ref self.vlas.set(p, lenVar);
        ref stmts.push(ref self.exprStmt(ref self.assignNode(ref self.varNode(lenVar), n)));
        let size = ref self.prog.addNode(ast.Node {
            kind: ast.ND_MUL,
            ty: ast.T_ULONG,
            lhs: ref self.varNode(lenVar),
            rhs: ref self.numNode(i64(self.prog.types[elem].size), ast.T_ULONG),
        });
        let mem = ref self.prog.addNode(ast.Node { kind: ast.ND_BUILTIN, ty: ast.T_VOIDPTR, name: "__builtin_alloca", kids: [size] });
        let c = ref self.compare(ast.ND_LT, ref self.varNode(capVar), ref self.varNode(lenVar));
        let List<int> grow = [
            ref self.exprStmt(ref self.assignNode(ref self.varNode(p), mem)),
            ref self.exprStmt(ref self.assignNode(ref self.varNode(capVar), ref self.varNode(lenVar))),
        ];
        let then = ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: grow });
        ref stmts.push(ref self.prog.addNode(ast.Node { kind: ast.ND_IF, cond: c, then: then, file: self.tok().file, line: self.tok().line }));
    }

    fn stmt(ref self) : int {
        let t = self.tok();
        let file = t.file;
        let line = t.line;
        if ref self.consume("\{") { return ref self.compoundStmt(); }
        if ref self.consume(";") { return ref self.prog.addNode(ast.Node { kind: ast.ND_EMPTY }); }
        if t.kind == lex.TK_IDENT {
            match t.text {
                "return" => {
                    ref self.next();
                    if ref self.consume(";") { return ref self.returnStmt(-1, file, line); }
                    let e0 = ref self.expr();
                    ref self.expect(";");
                    let rt = self.prog.types[self.prog.objs[self.curFn].ty].ret;
                    var e = e0;
                    if self.prog.types[rt].kind != ast.TY_VOID { e = ref self.convert(e0, rt); }
                    return ref self.returnStmt(e, file, line);
                },
                "if" => {
                    ref self.next();
                    ref self.expect("(");
                    let c = ref self.expr();
                    ref self.expect(")");
                    let th = ref self.stmt();
                    var el = -1;
                    if self.isWord("else") {
                        ref self.next();
                        el = ref self.stmt();
                    }
                    return ref self.prog.addNode(ast.Node { kind: ast.ND_IF, cond: c, then: th, els: el, file: file, line: line });
                },
                "while" => {
                    ref self.next();
                    ref self.expect("(");
                    let c = ref self.expr();
                    ref self.expect(")");
                    let b = ref self.loopBody();
                    return ref self.prog.addNode(ast.Node { kind: ast.ND_FOR, cond: c, body: b, file: file, line: line });
                },
                "do" => {
                    ref self.next();
                    let b = ref self.loopBody();
                    if !self.isWord("while") { ref self.error("expected while"); return -1; }
                    ref self.next();
                    ref self.expect("(");
                    let c = ref self.expr();
                    ref self.expect(")");
                    ref self.expect(";");
                    return ref self.prog.addNode(ast.Node { kind: ast.ND_DO, cond: c, body: b, file: file, line: line });
                },
                "for" => {
                    ref self.next();
                    ref self.expect("(");
                    ref self.enterScope();
                    let cleanBase = self.cleanups.len();
                    var init = -1;
                    if self.isTypename() {
                        var attr = VarAttr {};
                        let base = ref self.declspec(ref attr);
                        var List<int> st = List<int>();
                        ref self.declaration(base, attr, ref st);
                        init = ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: st });
                    } else if !ref self.consume(";") {
                        let e = ref self.expr();
                        ref self.expect(";");
                        init = ref self.exprStmt(e);
                    }
                    var c = -1;
                    if !self.is(";") { c = ref self.expr(); }
                    ref self.expect(";");
                    var inc = -1;
                    if !self.is(")") { inc = ref self.expr(); }
                    ref self.expect(")");
                    let b = ref self.loopBody();
                    let n = ref self.prog.addNode(ast.Node { kind: ast.ND_FOR, init: init, cond: c, inc: inc, body: b, file: file, line: line });
                    var List<int> all = [n];
                    ref self.endCleanups(cleanBase, false, ref all);
                    ref self.leaveScope();
                    return all.len() == 1 ? n : ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: all });
                },
                "switch" => {
                    ref self.next();
                    ref self.expect("(");
                    var c = ref self.expr();
                    ref self.expect(")");
                    // the controlling expression is promoted
                    c = ref self.convert(c, self.promote(self.valTy(c)));
                    let sw = ref self.prog.addNode(ast.Node { kind: ast.ND_SWITCH, cond: c, file: file, line: line });
                    ref self.curSwitch.push(sw);
                    let base = self.breakBase;
                    self.breakBase = self.cleanups.len();
                    let b = ref self.stmt();
                    self.breakBase = base;
                    ref self.curSwitch.pop();
                    self.prog.nodes[sw].body = b;
                    return sw;
                },
                "case" => {
                    ref self.next();
                    let lo = ref self.constExpr();
                    var hi = lo;
                    if ref self.consume("...") { hi = ref self.constExpr(); }
                    ref self.expect(":");
                    let n = ref self.prog.addNode(ast.Node { kind: ast.ND_CASE, ival: lo, ival2: hi, file: file, line: line });
                    if self.curSwitch.len() == 0 { ref self.error("case outside switch"); return n; }
                    let sw = self.curSwitch[self.curSwitch.len() - 1];
                    ref self.prog.nodes[sw].kids.push(n);
                    let b = ref self.caseBody();
                    self.prog.nodes[n].body = b;
                    return n;
                },
                "default" => {
                    if self.peekText(1) == ":" {
                        ref self.next();
                        ref self.next();
                        let n = ref self.prog.addNode(ast.Node { kind: ast.ND_CASE, isDefault: true, file: file, line: line });
                        if self.curSwitch.len() == 0 { ref self.error("default outside switch"); return n; }
                        let sw = self.curSwitch[self.curSwitch.len() - 1];
                        ref self.prog.nodes[sw].kids.push(n);
                        let b = ref self.caseBody();
                        self.prog.nodes[n].body = b;
                        return n;
                    }
                },
                "break" => {
                    ref self.next();
                    ref self.expect(";");
                    let n = ref self.prog.addNode(ast.Node { kind: ast.ND_BREAK, file: file, line: line });
                    return ref self.jumpOut(n, self.breakBase);
                },
                "continue" => {
                    ref self.next();
                    ref self.expect(";");
                    let n = ref self.prog.addNode(ast.Node { kind: ast.ND_CONTINUE, file: file, line: line });
                    return ref self.jumpOut(n, self.contBase);
                },
                "goto" => {
                    ref self.next();
                    if ref self.consume("*") {
                        return ref self.computedGoto(file, line);
                    }
                    let lbl = ref self.ident();
                    ref self.expect(";");
                    let to = self.labelName(lbl);
                    let n = ref self.prog.addNode(ast.Node { kind: ast.ND_GOTO, name: to, file: file, line: line });
                    if self.cleanups.len() == 0 { return n; }
                    let b = ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: [n] });
                    ref self.jumps.push(Jump { block: b, label: to, active: self.cleanups.clone() });
                    return b;
                },
                "__asm__" | "asm" | "__asm" => {
                    ref self.next();
                    while self.isWord("volatile") || self.isWord("__volatile") || self.isWord("__volatile__") || self.isWord("goto") { ref self.next(); }
                    ref self.skipParens();
                    ref self.expect(";");
                    ref self.note("inline assembly dropped");
                    return ref self.prog.addNode(ast.Node { kind: ast.ND_EMPTY });
                },
                _ => {},
            }
            // a label
            if self.peekText(1) == ":" && !self.isTypedefName(t.text) {
                ref self.next();
                ref self.next();
                ref self.skipAttrsOnly();
                if self.cleanups.len() > 0 { ref self.labelCleanups.set(self.labelName(t.text), self.cleanups.clone()); }
                var b = -1;
                if self.is("}") {
                    b = ref self.prog.addNode(ast.Node { kind: ast.ND_EMPTY });
                } else {
                    b = ref self.caseBody();
                }
                return ref self.prog.addNode(ast.Node { kind: ast.ND_LABEL, name: self.labelName(t.text), body: b, file: file, line: line });
            }
        }
        let e = ref self.expr();
        ref self.expect(";");
        let n = ref self.exprStmt(e);
        self.prog.nodes[n].file = file;
        self.prog.nodes[n].line = line;
        n
    }

    // isAttrStmt: an attribute alone as a statement, such as
    // __attribute__((fallthrough));
    fn isAttrStmt(view self) : bool {
        if !(self.isWord("__attribute__") || self.isWord("__attribute")) { return false; }
        var i = self.pos + 1;
        var depth = 0;
        while i < self.toks.len() {
            let t = self.toks[i];
            if t.kind == lex.TK_PUNCT && t.text == "(" { depth += 1; }
            if t.kind == lex.TK_PUNCT && t.text == ")" {
                depth -= 1;
                if depth == 0 { return i + 1 < self.toks.len() && self.toks[i + 1].text == ";"; }
            }
            if depth == 0 { return false; }
            i += 1;
        }
        false
    }

    // caseBody: the statement after a label; a declaration there (C23) is allowed too.
    fn caseBody(ref self) : int {
        if self.is("}") { return ref self.prog.addNode(ast.Node { kind: ast.ND_EMPTY }); }
        if self.isAttrStmt() {
            ref self.skipAttrsOnly();
            ref self.expect(";");
            return ref self.prog.addNode(ast.Node { kind: ast.ND_EMPTY });
        }
        if self.isTypename() && !(self.peekText(1) == ":") {
            var attr = VarAttr {};
            let base = ref self.declspec(ref attr);
            var List<int> st = List<int>();
            ref self.declaration(base, attr, ref st);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_BLOCK, kids: st });
        }
        ref self.stmt()
    }

    // ------------------------------------------------------------ expressions: helpers

    fn numNode(ref self, i64 v, int ty) : int {
        ref self.prog.addNode(ast.Node { kind: ast.ND_NUM, ty: ty, ival: v })
    }

    fn varNode(ref self, int o) : int {
        if self.prog.objs[o].isFunction { ref self.want(o); }
        ref self.prog.addNode(ast.Node { kind: ast.ND_VAR, ty: self.prog.objs[o].ty, obj: o })
    }

    fn ty(view self, int n) : int { self.prog.nodes[n].ty }
    fn kindOf(view self, int n) : int { self.prog.types[self.prog.nodes[n].ty].kind }

    // promote: C's integer promotions.
    fn promote(view self, int t) : int {
        let c = self.prog.types[t];
        if c.kind == ast.TY_BOOL || c.kind == ast.TY_CHAR || c.kind == ast.TY_SHORT { return ast.T_INT; }
        if c.kind == ast.TY_INT && !c.isUnsigned { return ast.T_INT; }
        if c.kind == ast.TY_INT && c.isUnsigned { return ast.T_UINT; }
        if c.kind == ast.TY_LONG { return c.isUnsigned ? ast.T_ULONG : ast.T_LONG; }
        if c.kind == ast.TY_INT128 { return c.isUnsigned ? ast.T_UINT128 : ast.T_INT128; }
        t
    }

    // valTy is the type of node n's value in arithmetic. A bit-field that is
    // narrower than int, unsigned too, is an int there (C11 6.3.1.1): with
    // unsigned a : 3, s.a - 5 is negative.
    fn valTy(view self, int n) : int {
        let nd = self.prog.nodes[n];
        if nd.kind != ast.ND_MEMBER { return nd.ty; }
        let m = self.prog.recs[self.prog.types[self.prog.nodes[nd.lhs].ty].rec].members[nd.member];
        if !m.isBitfield || !self.prog.isInteger(nd.ty) || m.bitWidth > 32 { return nd.ty; }
        if m.bitWidth < 32 { return ast.T_INT; }
        self.prog.types[nd.ty].isUnsigned ? ast.T_UINT : ast.T_INT
    }

    // commonType: the usual arithmetic conversions.
    fn commonType(view self, int a, int b) : int {
        let x = self.prog.types[a];
        let y = self.prog.types[b];
        if x.kind == ast.TY_DOUBLE || y.kind == ast.TY_DOUBLE { return ast.T_DOUBLE; }
        if x.kind == ast.TY_FLOAT || y.kind == ast.TY_FLOAT { return ast.T_FLOAT; }
        let pa = self.promote(a);
        let pb = self.promote(b);
        let px = self.prog.types[pa];
        let py = self.prog.types[pb];
        if px.size != py.size { return px.size > py.size ? pa : pb; }
        if px.isUnsigned { return pa; }
        if py.isUnsigned { return pb; }
        pa
    }

    // convert makes node n's value of type ty (an ND_CAST when they differ).
    fn convert(ref self, int n, int ty) : int {
        let from = self.prog.nodes[n].ty;
        let fk = self.prog.types[from].kind;
        let tk = self.prog.types[ty].kind;
        if tk == ast.TY_VOID { return ref self.prog.addNode(ast.Node { kind: ast.ND_CAST, ty: ty, lhs: n }); }
        if self.prog.sameRepr(from, ty) && fk != ast.TY_ARRAY && fk != ast.TY_FUNC && !self.prog.types[from].isEnum && !self.prog.types[ty].isEnum {
            return n;
        }
        if (tk == ast.TY_STRUCT || tk == ast.TY_UNION) && (fk == tk) { return n; }
        // a number just made becomes one of type ty itself: tables have
        // millions of them
        if n == self.prog.nodes.len() - 1 && self.prog.nodes[n].kind == ast.ND_NUM &&
            fk >= ast.TY_CHAR && fk <= ast.TY_LONG && tk >= ast.TY_CHAR && tk <= ast.TY_LONG {
            self.prog.nodes[n].ival = ast.truncInt(self.prog.nodes[n].ival, self.prog.types[ty].size, self.prog.types[ty].isUnsigned);
            self.prog.nodes[n].ty = ty;
            return n;
        }
        ref self.prog.addNode(ast.Node { kind: ast.ND_CAST, ty: ty, lhs: n })
    }

    // decay: arrays and functions as values are pointers.
    fn decay(ref self, int n) : int {
        let t = self.ty(n);
        let k = self.prog.types[t].kind;
        if k == ast.TY_ARRAY {
            let pt = ref self.prog.pointerTo(self.prog.types[t].base);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_CAST, ty: pt, lhs: n });
        }
        if k == ast.TY_FUNC {
            let pt = ref self.prog.pointerTo(t);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_ADDR, ty: pt, lhs: n });
        }
        n
    }

    fn arith(ref self, int kind, int a0, int b0) : int {
        let a = ref self.decay(a0);
        let b = ref self.decay(b0);
        let ct = self.commonType(self.valTy(a), self.valTy(b));
        let ca = ref self.convert(a, ct);
        let cb = ref self.convert(b, ct);
        ref self.prog.addNode(ast.Node { kind: kind, ty: ct, lhs: ca, rhs: cb })
    }

    fn compare(ref self, int kind, int a0, int b0) : int {
        let a = ref self.decay(a0);
        let b = ref self.decay(b0);
        let ta = self.ty(a);
        let tb = self.ty(b);
        if self.prog.isPtr(ta) || self.prog.isPtr(tb) {
            // pointers compare as pointers; a null constant becomes the other's type
            var ca = a;
            var cb = b;
            if !self.prog.isPtr(ta) { ca = ref self.convert(a, tb); }
            if !self.prog.isPtr(tb) { cb = ref self.convert(b, ta); }
            if self.prog.isPtr(ta) && self.prog.isPtr(tb) && !self.prog.sameType(ta, tb) {
                cb = ref self.prog.addNode(ast.Node { kind: ast.ND_CAST, ty: ta, lhs: b });
            }
            return ref self.prog.addNode(ast.Node { kind: kind, ty: ast.T_INT, lhs: ca, rhs: cb });
        }
        let ct = self.commonType(self.valTy(a), self.valTy(b));
        let ca = ref self.convert(a, ct);
        let cb = ref self.convert(b, ct);
        ref self.prog.addNode(ast.Node { kind: kind, ty: ast.T_INT, lhs: ca, rhs: cb })
    }

    fn shift(ref self, int kind, int a0, int b0) : int {
        let a = ref self.decay(a0);
        let b = ref self.decay(b0);
        let pt = self.promote(self.valTy(a));
        let ca = ref self.convert(a, pt);
        let cb = ref self.convert(b, self.promote(self.valTy(b)));
        ref self.prog.addNode(ast.Node { kind: kind, ty: pt, lhs: ca, rhs: cb })
    }

    fn add(ref self, int a0, int b0) : int {
        let a = ref self.decay(a0);
        let b = ref self.decay(b0);
        let ta = self.ty(a);
        let tb = self.ty(b);
        if self.prog.isNumeric(ta) && self.prog.isNumeric(tb) { return ref self.arith(ast.ND_ADD, a, b); }
        if self.prog.isPtr(tb) && !self.prog.isPtr(ta) { return ref self.add(b, a); }
        let ib = ref self.convert(b, ast.T_LONG);
        ref self.prog.addNode(ast.Node { kind: ast.ND_PTRADD, ty: ta, lhs: a, rhs: ib })
    }

    fn sub(ref self, int a0, int b0) : int {
        let a = ref self.decay(a0);
        let b = ref self.decay(b0);
        let ta = self.ty(a);
        let tb = self.ty(b);
        if self.prog.isNumeric(ta) && self.prog.isNumeric(tb) { return ref self.arith(ast.ND_SUB, a, b); }
        if self.prog.isPtr(ta) && self.prog.isPtr(tb) {
            return ref self.prog.addNode(ast.Node { kind: ast.ND_PTRDIFF, ty: ast.T_LONG, lhs: a, rhs: b });
        }
        let ib = ref self.convert(b, ast.T_LONG);
        ref self.prog.addNode(ast.Node { kind: ast.ND_PTRSUB, ty: ta, lhs: a, rhs: ib })
    }

    fn assignNode(ref self, int lhs, int rhs0) : int {
        let lt = self.ty(lhs);
        let rhs = ref self.decay(rhs0);
        let ut = ref self.prog.unqual(lt);
        let r = ref self.convert(rhs, ut);
        ref self.prog.addNode(ast.Node { kind: ast.ND_ASSIGN, ty: ut, lhs: lhs, rhs: r })
    }

    // opAssign: lhs op= rhs. The operation's type is computed as for lhs op rhs.
    fn opAssign(ref self, int kind, int lhs, int rhs0) : int {
        let lt = self.ty(lhs);
        let rhs = ref self.decay(rhs0);
        if self.prog.isPtr(lt) {
            let ib = ref self.convert(rhs, ast.T_LONG);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_OPASSIGN, ty: lt, lhs: lhs, rhs: ib, ival: i64(kind == ast.ND_ADD ? ast.ND_PTRADD : ast.ND_PTRSUB) });
        }
        var opTy = -1;
        if kind == ast.ND_SHL || kind == ast.ND_SHR {
            opTy = self.promote(self.valTy(lhs));
            let rb = ref self.convert(rhs, self.promote(self.valTy(rhs)));
            let n = ref self.prog.addNode(ast.Node { kind: ast.ND_OPASSIGN, ty: lt, lhs: lhs, rhs: rb, ival: i64(kind) });
            self.prog.nodes[n].fnTy = opTy;
            return n;
        }
        opTy = self.commonType(self.valTy(lhs), self.valTy(rhs));
        let rb = ref self.convert(rhs, opTy);
        let n = ref self.prog.addNode(ast.Node { kind: ast.ND_OPASSIGN, ty: lt, lhs: lhs, rhs: rb, ival: i64(kind) });
        self.prog.nodes[n].fnTy = opTy;    // the type the operation is computed in
        n
    }

    // ------------------------------------------------------------ expressions

    fn expr(ref self) : int {
        var n = ref self.assign();
        while ref self.consume(",") {
            let r = ref self.assign();
            n = ref self.prog.addNode(ast.Node { kind: ast.ND_COMMA, ty: self.ty(r), lhs: n, rhs: r });
        }
        n
    }

    fn constExpr(ref self) : i64 {
        let n = ref self.conditional();
        var ok = true;
        let v = self.eval(n, ref ok);
        if !ok { ref self.error("not a constant expression"); }
        v
    }

    fn assign(ref self) : int {
        let lhs = ref self.conditional();
        let t = self.tok().text;
        if self.tok().kind != lex.TK_PUNCT { return lhs; }
        match t {
            "=" => { ref self.next(); let r = ref self.assign(); return ref self.assignNode(lhs, r); },
            "+=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_ADD, lhs, r); },
            "-=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_SUB, lhs, r); },
            "*=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_MUL, lhs, r); },
            "/=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_DIV, lhs, r); },
            "%=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_MOD, lhs, r); },
            "&=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_BITAND, lhs, r); },
            "|=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_BITOR, lhs, r); },
            "^=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_BITXOR, lhs, r); },
            "<<=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_SHL, lhs, r); },
            ">>=" => { ref self.next(); let r = ref self.assign(); return ref self.opAssign(ast.ND_SHR, lhs, r); },
            _ => {},
        }
        lhs
    }

    fn conditional(ref self) : int {
        let c = ref self.logor();
        if !ref self.consume("?") { return c; }
        if ref self.consume(":") {
            // GNU a ?: b
            let e = ref self.conditional();
            return ref self.condNode(c, c, e);
        }
        let th = ref self.expr();
        ref self.expect(":");
        let el = ref self.conditional();
        ref self.condNode(c, th, el)
    }

    fn condNode(ref self, int c, int th0, int el0) : int {
        let th = ref self.decay(th0);
        let el = ref self.decay(el0);
        let tt = self.ty(th);
        let et = self.ty(el);
        var rt = tt;
        var a = th;
        var b = el;
        if self.prog.kind(tt) == ast.TY_VOID || self.prog.kind(et) == ast.TY_VOID {
            rt = ast.T_VOID;
        } else if self.prog.isNumeric(tt) && self.prog.isNumeric(et) {
            rt = self.commonType(self.valTy(th), self.valTy(el));
            a = ref self.convert(th, rt);
            b = ref self.convert(el, rt);
        } else if self.prog.isPtr(tt) && !self.prog.isPtr(et) {
            b = ref self.convert(el, tt);
        } else if self.prog.isPtr(et) && !self.prog.isPtr(tt) {
            rt = et;
            a = ref self.convert(th, et);
        } else if self.prog.isPtr(tt) && self.prog.isPtr(et) && !self.prog.sameType(tt, et) {
            // void* and T*: T*
            if self.prog.types[self.prog.types[tt].base].kind == ast.TY_VOID {
                rt = et;
                a = ref self.prog.addNode(ast.Node { kind: ast.ND_CAST, ty: et, lhs: th });
            } else {
                b = ref self.prog.addNode(ast.Node { kind: ast.ND_CAST, ty: tt, lhs: el });
            }
        }
        ref self.prog.addNode(ast.Node { kind: ast.ND_COND, ty: rt, cond: c, then: a, els: b })
    }

    fn logor(ref self) : int {
        var n = ref self.logand();
        while ref self.consume("||") {
            let r = ref self.logand();
            n = ref self.prog.addNode(ast.Node { kind: ast.ND_LOGOR, ty: ast.T_INT, lhs: n, rhs: r });
        }
        n
    }

    fn logand(ref self) : int {
        var n = ref self.bitor();
        while ref self.consume("&&") {
            let r = ref self.bitor();
            n = ref self.prog.addNode(ast.Node { kind: ast.ND_LOGAND, ty: ast.T_INT, lhs: n, rhs: r });
        }
        n
    }

    fn bitor(ref self) : int {
        var n = ref self.bitxor();
        while ref self.consume("|") {
            let r = ref self.bitxor();
            n = ref self.arith(ast.ND_BITOR, n, r);
        }
        n
    }

    fn bitxor(ref self) : int {
        var n = ref self.bitand();
        while ref self.consume("^") {
            let r = ref self.bitand();
            n = ref self.arith(ast.ND_BITXOR, n, r);
        }
        n
    }

    fn bitand(ref self) : int {
        var n = ref self.equality();
        while ref self.consume("&") {
            let r = ref self.equality();
            n = ref self.arith(ast.ND_BITAND, n, r);
        }
        n
    }

    fn equality(ref self) : int {
        var n = ref self.relational();
        loop {
            if ref self.consume("==") { let r = ref self.relational(); n = ref self.compare(ast.ND_EQ, n, r); continue; }
            if ref self.consume("!=") { let r = ref self.relational(); n = ref self.compare(ast.ND_NE, n, r); continue; }
            break;
        }
        n
    }

    fn relational(ref self) : int {
        var n = ref self.shiftExpr();
        loop {
            if ref self.consume("<") { let r = ref self.shiftExpr(); n = ref self.compare(ast.ND_LT, n, r); continue; }
            if ref self.consume("<=") { let r = ref self.shiftExpr(); n = ref self.compare(ast.ND_LE, n, r); continue; }
            if ref self.consume(">") {
                let r = ref self.shiftExpr();
                n = ref self.compare(ast.ND_LT, r, n);
                self.prog.nodes[n].ival2 = 1;    // swapped: evaluate rhs after lhs when emitting
                continue;
            }
            if ref self.consume(">=") {
                let r = ref self.shiftExpr();
                n = ref self.compare(ast.ND_LE, r, n);
                self.prog.nodes[n].ival2 = 1;
                continue;
            }
            break;
        }
        n
    }

    fn shiftExpr(ref self) : int {
        var n = ref self.additive();
        loop {
            if ref self.consume("<<") { let r = ref self.additive(); n = ref self.shift(ast.ND_SHL, n, r); continue; }
            if ref self.consume(">>") { let r = ref self.additive(); n = ref self.shift(ast.ND_SHR, n, r); continue; }
            break;
        }
        n
    }

    fn additive(ref self) : int {
        var n = ref self.multiplicative();
        loop {
            if ref self.consume("+") { let r = ref self.multiplicative(); n = ref self.add(n, r); continue; }
            if ref self.consume("-") { let r = ref self.multiplicative(); n = ref self.sub(n, r); continue; }
            break;
        }
        n
    }

    fn multiplicative(ref self) : int {
        var n = ref self.castExpr();
        loop {
            if ref self.consume("*") { let r = ref self.castExpr(); n = ref self.arith(ast.ND_MUL, n, r); continue; }
            if ref self.consume("/") { let r = ref self.castExpr(); n = ref self.arith(ast.ND_DIV, n, r); continue; }
            if ref self.consume("%") { let r = ref self.castExpr(); n = ref self.arith(ast.ND_MOD, n, r); continue; }
            break;
        }
        n
    }

    fn castExpr(ref self) : int {
        if self.is("(") && self.isTypenameAt(self.pos + 1) {
            let save = self.pos;
            ref self.next();
            let ty = ref self.typename();
            ref self.expect(")");
            if self.is("\{") {
                // a compound literal
                self.pos = save;
                return ref self.unary();
            }
            let e0 = ref self.castExpr();
            let e = ref self.decay(e0);
            if self.prog.types[ty].kind == ast.TY_VOID {
                return ref self.prog.addNode(ast.Node { kind: ast.ND_CAST, ty: ast.T_VOID, lhs: e });
            }
            return ref self.prog.addNode(ast.Node { kind: ast.ND_CAST, ty: ref self.prog.unqual(ty), lhs: e });
        }
        ref self.unary()
    }

    fn unary(ref self) : int {
        if ref self.consume("+") { let e = ref self.castExpr(); let d = ref self.decay(e); return ref self.convert(d, self.promote(self.valTy(d))); }
        if ref self.consume("-") {
            let e = ref self.castExpr();
            let d = ref self.decay(e);
            let pt = self.promote(self.valTy(d));
            let c = ref self.convert(d, pt);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_NEG, ty: pt, lhs: c });
        }
        if ref self.consume("&&") { return ref self.labelValue(); }
        if ref self.consume("&") {
            let e = ref self.castExpr();
            if self.prog.nodes[e].kind == ast.ND_VAR { self.prog.objs[self.prog.nodes[e].obj].addrTaken = true; }
            let et = self.ty(e);
            let pt = ref self.prog.pointerTo(et);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_ADDR, ty: pt, lhs: e });
        }
        if ref self.consume("*") {
            let e0 = ref self.castExpr();
            let e = ref self.decay(e0);
            let t = self.ty(e);
            if self.prog.types[t].kind != ast.TY_PTR { ref self.error("dereferencing a non-pointer"); return e; }
            let bt = self.prog.types[t].base;
            if self.prog.types[bt].kind == ast.TY_FUNC { return e; }
            return ref self.prog.addNode(ast.Node { kind: ast.ND_DEREF, ty: bt, lhs: e });
        }
        if ref self.consume("!") {
            let e = ref self.castExpr();
            let d = ref self.decay(e);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_NOT, ty: ast.T_INT, lhs: d });
        }
        if ref self.consume("~") {
            let e = ref self.castExpr();
            let pt = self.promote(self.valTy(e));
            let c = ref self.convert(e, pt);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_BITNOT, ty: pt, lhs: c });
        }
        if ref self.consume("++") {
            let e = ref self.unary();
            return ref self.prog.addNode(ast.Node { kind: ast.ND_PREINC, ty: self.ty(e), lhs: e, ival: 1 });
        }
        if ref self.consume("--") {
            let e = ref self.unary();
            return ref self.prog.addNode(ast.Node { kind: ast.ND_PREINC, ty: self.ty(e), lhs: e, ival: -1 });
        }
        if self.isWord("sizeof") || self.isWord("_Alignof") || self.isWord("__alignof__") || self.isWord("alignof") {
            let isSize = self.isWord("sizeof");
            ref self.next();
            var ty = -1;
            if self.is("(") && self.isTypenameAt(self.pos + 1) {
                let save = self.pos;
                ref self.next();
                ty = ref self.typename();
                ref self.expect(")");
                if self.is("\{") {
                    // sizeof (T){...}
                    self.pos = save;
                    let e = ref self.unary();
                    ty = self.ty(e);
                }
            } else {
                let e = ref self.unary();
                ty = self.ty(e);
                let nd = self.prog.nodes[e];
                let len = nd.kind == ast.ND_VAR ? self.vlas.get(nd.obj) ?? -1 : -1;
                if isSize && len >= 0 {
                    let es = ref self.numNode(i64(self.prog.types[self.prog.types[ty].base].size), ast.T_ULONG);
                    return ref self.arith(ast.ND_MUL, ref self.varNode(len), es);
                }
            }
            let c = self.prog.types[ty];
            return ref self.numNode(i64(isSize ? c.size : c.align), ast.T_ULONG);
        }
        if self.isWord("__extension__") { ref self.next(); return ref self.castExpr(); }
        ref self.postfix()
    }

    fn memberAccess(ref self, int base, view str name) : int {
        let t = self.ty(base);
        let k = self.prog.types[t].kind;
        if k != ast.TY_STRUCT && k != ast.TY_UNION { ref self.error("member access on a non-struct ({name})"); return base; }
        let r = self.prog.types[t].rec;
        let mi = self.memberIndex(r, name);
        if mi >= 0 {
            var mt = self.prog.recs[r].members[mi].ty;
            if self.prog.types[t].isConst { mt = ref self.prog.withConst(mt); }
            return ref self.prog.addNode(ast.Node { kind: ast.ND_MEMBER, ty: mt, lhs: base, member: mi });
        }
        let ai = self.anonPath(r, name);
        if ai < 0 { ref self.error("no member named {name}"); return base; }
        let inner = ref self.prog.addNode(ast.Node { kind: ast.ND_MEMBER, ty: self.prog.recs[r].members[ai].ty, lhs: base, member: ai });
        ref self.memberAccess(inner, name)
    }

    fn postfix(ref self) : int {
        var n = -1;
        if self.is("(") && self.isTypenameAt(self.pos + 1) {
            // compound literal: a hidden local (or static at file scope)
            ref self.next();
            var ty = ref self.typename();
            ref self.expect(")");
            if self.curFn < 0 || self.staticInit {
                let init = ref self.initializer(ref ty);
                self.anon += 1;
                let o = ref self.prog.addObj(ast.Obj { name: "__lit{self.anon}", ty: ty, isStatic: true, isDefinition: true, init: init });
                ref self.prog.globals.push(o);
                n = ref self.varNode(o);
            } else {
                self.anon += 1;
                let o = ref self.newLocal("__lit{self.anon}", ty);
                let init = ref self.initializer(ref ty);
                self.prog.objs[o].ty = ty;
                var List<int> st = List<int>();
                ref self.localInit(o, init, ref st);
                n = ref self.prog.addNode(ast.Node { kind: ast.ND_COMPOUND, ty: ty, obj: o, kids: st });
            }
        } else {
            n = ref self.primary();
        }
        loop {
            if self.failed { return n; }
            if ref self.consume("[") {
                let idx = ref self.expr();
                ref self.expect("]");
                var base = n;
                var ix = idx;
                // i[a] is a[i]
                if !self.prog.isPtrLike(self.ty(base)) && self.prog.isPtrLike(self.ty(idx)) {
                    base = idx;
                    ix = n;
                }
                if self.prog.types[self.ty(base)].isVector {
                    // v[i] is the vector's array member, indexed
                    let vt = self.ty(base);
                    var mt = self.prog.recs[self.prog.types[vt].rec].members[0].ty;
                    if self.prog.types[vt].isConst { mt = ref self.prog.withConst(mt); }
                    base = ref self.prog.addNode(ast.Node { kind: ast.ND_MEMBER, ty: mt, lhs: base, member: 0 });
                }
                let bt = self.ty(base);
                let k = self.prog.types[bt].kind;
                if k != ast.TY_PTR && k != ast.TY_ARRAY { ref self.error("subscript of a non-pointer"); return n; }
                let ci = ref self.convert(ix, ast.T_LONG);
                n = ref self.prog.addNode(ast.Node { kind: ast.ND_INDEX, ty: self.prog.types[bt].base, lhs: base, rhs: ci });
                continue;
            }
            if ref self.consume(".") {
                let name = ref self.ident();
                n = ref self.memberAccess(n, name);
                continue;
            }
            if ref self.consume("->") {
                let name = ref self.ident();
                let p = ref self.decay(n);
                let pt = self.ty(p);
                if self.prog.types[pt].kind != ast.TY_PTR { ref self.error("-> on a non-pointer"); return n; }
                let d = ref self.prog.addNode(ast.Node { kind: ast.ND_DEREF, ty: self.prog.types[pt].base, lhs: p });
                n = ref self.memberAccess(d, name);
                continue;
            }
            if ref self.consume("++") {
                n = ref self.prog.addNode(ast.Node { kind: ast.ND_POSTINC, ty: self.ty(n), lhs: n, ival: 1 });
                continue;
            }
            if ref self.consume("--") {
                n = ref self.prog.addNode(ast.Node { kind: ast.ND_POSTINC, ty: self.ty(n), lhs: n, ival: -1 });
                continue;
            }
            if ref self.consume("(") {
                n = ref self.call(n);
                continue;
            }
            break;
        }
        n
    }

    fn call(ref self, int fnExpr) : int {
        var ft = self.ty(fnExpr);
        if self.prog.types[ft].kind == ast.TY_PTR { ft = self.prog.types[ft].base; }
        if self.prog.types[ft].kind != ast.TY_FUNC { ref self.error("call of a non-function"); return fnExpr; }
        if self.prog.nodes[fnExpr].kind == ast.ND_VAR {
            let o = self.prog.nodes[fnExpr].obj;
            if self.prog.objs[o].isFunction { self.prog.objs[o].used = true; }
        }
        let fty = self.prog.types[ft];
        var List<int> args = List<int>();
        var i = 0;
        while !ref self.consume(")") {
            if self.failed { break; }
            if i > 0 { ref self.expect(","); }
            let a0 = ref self.assign();
            let a = ref self.decay(a0);
            if i < fty.params.len() {
                ref args.push(ref self.convert(a, fty.params[i]));
            } else {
                // default argument promotions
                let at = self.ty(a);
                if self.prog.types[at].kind == ast.TY_FLOAT {
                    ref args.push(ref self.convert(a, ast.T_DOUBLE));
                } else if self.prog.isInteger(at) {
                    ref args.push(ref self.convert(a, self.promote(self.valTy(a))));
                } else {
                    ref args.push(a);
                }
            }
            i += 1;
            if self.failed { break; }
        }
        ref self.prog.addNode(ast.Node { kind: ast.ND_CALL, ty: fty.ret, lhs: fnExpr, kids: args, fnTy: ft, line: self.tok().line })
    }

    fn builtinCall(ref self, str name, int retTy) : int {
        ref self.expect("(");
        var List<int> args = List<int>();
        while !ref self.consume(")") {
            if self.failed { break; }
            if args.len() > 0 { ref self.expect(","); }
            let a = ref self.assign();
            ref args.push(ref self.decay(a));
            if self.failed { break; }
        }
        ref self.prog.addNode(ast.Node { kind: ast.ND_BUILTIN, ty: retTy, name: name, kids: args })
    }

    // builtinArgs converts the arguments of the libc-like builtins to their
    // parameters' types, as a call of the declared function would.
    fn builtinArgs(ref self, int n) {
        let name = self.prog.nodes[n].name;
        var List<int> want = List<int>();
        let cp = ref self.prog.pointerTo(ast.T_CHAR);
        match name {
            "__builtin_memcpy" | "__builtin_memmove" => { want = [ast.T_VOIDPTR, ast.T_VOIDPTR, ast.T_ULONG]; },
            "__builtin_memset" => { want = [ast.T_VOIDPTR, ast.T_INT, ast.T_ULONG]; },
            "__builtin_memcmp" => { want = [ast.T_VOIDPTR, ast.T_VOIDPTR, ast.T_ULONG]; },
            "__builtin_strcmp" => { want = [cp, cp]; },
            "__builtin_strlen" => { want = [cp]; },
            "__builtin_add_overflow" | "__builtin_sub_overflow" | "__builtin_mul_overflow" | "__builtin_add_overflow_p" |
                "__builtin_sub_overflow_p" | "__builtin_mul_overflow_p" => {
                    // the operands as 64 bits of their own signedness; std.crt
                    // works out the exact result and whether *res holds it (_p:
                    // whether the type of the third operand does)
                    let ks = self.prog.nodes[n].kids.clone();
                    let onlyType = name.endsWith("_p");
                    if ks.len() != 3 || (onlyType ? !self.prog.isInteger(self.ty(ks[2])) : self.kindOf(ks[2]) != ast.TY_PTR) {
                        ref self.error("{name} needs two integers and {onlyType ? "a third" : "a pointer"}");
                        return;
                    }
                    for i in 0..2 {
                        let t = self.ty(ks[i]);
                        if !self.prog.isInteger(t) || self.prog.types[t].size > 8 {
                            ref self.error("{name}: operands must be integers of up to 64 bits");
                            return;
                        }
                        ref want.push(self.prog.types[t].isUnsigned ? ast.T_ULONG : ast.T_LONG);
                    }
                    let rt = onlyType ? self.ty(ks[2]) : self.prog.types[self.ty(ks[2])].base;
                    if !self.prog.isInteger(rt) || self.prog.types[rt].size > 8 {
                        ref self.error("{name}: the result must be an integer of up to 64 bits");
                        return;
                    }
                },
            _ => { return; },
        }
        let kids = self.prog.nodes[n].kids.clone();
        for i, k in kids {
            if i < want.len() { self.prog.nodes[n].kids[i] = ref self.convert(k, want[i]); }
        }
    }

    // atomicBuiltin parses a GCC __atomic_ or __sync_ builtin (the name is
    // read) into an ND_BUILTIN that the emitter writes as a std.crt atomic
    // call: its name is "atomic.<op>", its kids the object pointer and the
    // values, converted to the object's type. Memory orders are dropped:
    // every operation is sequentially consistent, which C allows.
    fn atomicBuiltin(ref self, str name) : int {
        let n = ref self.builtinCall(name, ast.T_VOID);
        let args = self.prog.nodes[n].kids.clone();
        if name == "__sync_synchronize" || name == "__atomic_thread_fence" || name == "__atomic_signal_fence" {
            return ref self.atomicNode("fence", List<int>(), ast.T_VOID);
        }
        if name == "__atomic_always_lock_free" || name == "__atomic_is_lock_free" {
            if args.len() < 1 { ref self.error("{name} needs a size"); return ref self.numNode(0, ast.T_INT); }
            var ok = true;
            let sz = self.eval(args[0], ref ok);
            if ok { return ref self.numNode(sz <= 8 ? 1 : 0, ast.T_BOOL); }
            return ref self.atomicNode("lockfree", [ref self.convert(args[0], ast.T_ULONG)], ast.T_BOOL);
        }
        if args.len() < 1 {
            ref self.error("{name} needs a pointer");
            return ref self.numNode(0, ast.T_INT);
        }
        var p = args[0];
        let pk = self.kindOf(p);
        if pk != ast.TY_PTR {
            ref self.error("{name}: the first argument is not a pointer");
            return ref self.numNode(0, ast.T_INT);
        }
        var elem = self.prog.types[self.ty(p)].base;
        if name == "__atomic_test_and_set" || name == "__atomic_clear" {
            // on a byte (bool or char)
            elem = ast.T_BOOL;
            p = ref self.convert(p, ref self.prog.pointerTo(ast.T_BOOL));
            let one = ref self.numNode(name == "__atomic_clear" ? 0 : 1, ast.T_BOOL);
            if name == "__atomic_clear" { return ref self.atomicNode("store", [p, one], ast.T_VOID); }
            return ref self.atomicNode("exchange", [p, one], ast.T_BOOL);
        }
        let ek = self.prog.types[elem].kind;
        if ek == ast.TY_VOID || ek == ast.TY_STRUCT || ek == ast.TY_UNION || ek == ast.TY_ARRAY || self.prog.types[elem].size > 8 {
            ref self.error("{name}: atomics on objects of more than 8 bytes, or on records, are not supported");
            return ref self.numNode(0, ast.T_INT);
        }
        let pe = ref self.prog.pointerTo(elem);
        p = ref self.convert(p, pe);
        // arg i converted to the object's type, or to a pointer to it
        var List<int> a = List<int>();
        for i in 1..args.len() { ref a.push(args[i]); }
        match name {
            "__atomic_load_n" => { return ref self.atomicNode("load", [p], elem); },
            "__atomic_load" => {
                if a.len() < 1 { ref self.error("{name} needs 3 arguments"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("loadInto", [p, ref self.convert(a[0], pe)], ast.T_VOID);
            },
            "__atomic_store_n" => {
                if a.len() < 1 { ref self.error("{name} needs 3 arguments"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("store", [p, ref self.convert(a[0], elem)], ast.T_VOID);
            },
            "__atomic_store" => {
                if a.len() < 1 { ref self.error("{name} needs 3 arguments"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("storeFrom", [p, ref self.convert(a[0], pe)], ast.T_VOID);
            },
            "__sync_lock_release" => {
                return ref self.atomicNode("store", [p, ref self.convert(ref self.numNode(0, ast.T_INT), elem)], ast.T_VOID);
            },
            "__atomic_exchange_n" | "__sync_lock_test_and_set" => {
                if a.len() < 1 { ref self.error("{name} needs a value"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("exchange", [p, ref self.convert(a[0], elem)], elem);
            },
            "__atomic_exchange" => {
                if a.len() < 2 { ref self.error("{name} needs 4 arguments"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("exchangeInto", [p, ref self.convert(a[0], pe), ref self.convert(a[1], pe)], ast.T_VOID);
            },
            "__atomic_compare_exchange_n" => {
                if a.len() < 2 { ref self.error("{name} needs 6 arguments"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("compareExchange", [p, ref self.convert(a[0], pe), ref self.convert(a[1], elem)], ast.T_BOOL);
            },
            "__atomic_compare_exchange" => {
                if a.len() < 2 { ref self.error("{name} needs 6 arguments"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("compareExchangeFrom", [p, ref self.convert(a[0], pe), ref self.convert(a[1], pe)], ast.T_BOOL);
            },
            "__sync_bool_compare_and_swap" => {
                if a.len() < 2 { ref self.error("{name} needs 3 arguments"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("casBool", [p, ref self.convert(a[0], elem), ref self.convert(a[1], elem)], ast.T_BOOL);
            },
            "__sync_val_compare_and_swap" => {
                if a.len() < 2 { ref self.error("{name} needs 3 arguments"); return ref self.numNode(0, ast.T_INT); }
                return ref self.atomicNode("casVal", [p, ref self.convert(a[0], elem), ref self.convert(a[1], elem)], elem);
            },
            _ => {},
        }
        // read-modify-write: __atomic_fetch_OP, __atomic_OP_fetch,
        // __sync_fetch_and_OP, __sync_OP_and_fetch
        var op = "";
        var after = false;
        for o in ["add", "sub", "and", "or", "xor", "nand"] {
            if name == "__atomic_fetch_{o}" || name == "__sync_fetch_and_{o}" { op = o; }
            if name == "__atomic_{o}_fetch" || name == "__sync_{o}_and_fetch" {
                op = o;
                after = true;
            }
        }
        if op == "" {
            ref self.error("unsupported builtin {name}");
            return ref self.numNode(0, ast.T_INT);
        }
        if a.len() < 1 { ref self.error("{name} needs a value"); return ref self.numNode(0, ast.T_INT); }
        // the operand as 64 bits: pointers are not scaled (GCC's rule)
        let v = ref self.convert(a[0], ast.T_ULONG);
        ref self.atomicNode(after ? "opFetch.{op}" : "fetchOp.{op}", [p, v], elem)
    }

    fn atomicNode(ref self, str op, List<int> kids, int ty) : int {
        ref self.prog.addNode(ast.Node { kind: ast.ND_BUILTIN, ty: ty, name: "atomic.{op}", kids: kids })
    }

    fn primary(ref self) : int {
        let t = self.tok();
        if ref self.consume("(") {
            if self.is("\{") {
                // GNU statement expression
                ref self.next();
                self.valueBlock = true;
                let b = ref self.compoundStmt();
                ref self.expect(")");
                var ty = ast.T_VOID;
                let kids = self.prog.nodes[b].kids;
                if kids.len() > 0 {
                    let last = kids[kids.len() - 1];
                    if self.prog.nodes[last].kind == ast.ND_EXPR_STMT { ty = self.ty(self.prog.nodes[last].lhs); }
                }
                return ref self.prog.addNode(ast.Node { kind: ast.ND_STMT_EXPR, ty: ty, body: b });
            }
            let e = ref self.expr();
            ref self.expect(")");
            return e;
        }
        if t.kind == lex.TK_NUM {
            ref self.next();
            if t.isFloat {
                return ref self.prog.addNode(ast.Node { kind: ast.ND_NUM, ty: t.numKind == 8 ? ast.T_FLOAT : ast.T_DOUBLE, fval: t.fval });
            }
            var ty = ast.T_INT;
            if t.numKind == 6 { ty = t.numUnsigned ? ast.T_ULONG : ast.T_LONG; } else { ty = t.numUnsigned ? ast.T_UINT : ast.T_INT; }
            return ref self.numNode(t.ival, ty);
        }
        if t.kind == lex.TK_CHAR {
            ref self.next();
            return ref self.numNode(t.ival, ast.T_INT);
        }
        if t.kind == lex.TK_STR {
            ref self.next();
            let si = self.prog.strs.len();
            ref self.prog.strs.push(t.bytes.clone());
            var et = ast.T_CHAR;
            if t.charWidth == 2 { et = ast.T_USHORT; }
            if t.charWidth == 4 { et = ast.T_INT; }
            let at = ref self.prog.arrayOf(et, t.bytes.len() / t.charWidth + 1);
            return ref self.prog.addNode(ast.Node { kind: ast.ND_STR, ty: at, sval: si });
        }
        if t.kind == lex.TK_IDENT {
            let name = t.text;
            // builtins
            match name {
                "__builtin_va_start" | "__builtin_ms_va_start" => {
                    ref self.next();
                    ref self.expect("(");
                    let ap = ref self.assign();
                    ref self.expect(",");
                    ref self.assign();
                    ref self.expect(")");
                    return ref self.prog.addNode(ast.Node { kind: ast.ND_VA_START, ty: ast.T_VOID, lhs: ap });
                },
                "__builtin_va_end" | "__builtin_ms_va_end" => {
                    ref self.next();
                    ref self.expect("(");
                    let ap = ref self.assign();
                    ref self.expect(")");
                    return ref self.prog.addNode(ast.Node { kind: ast.ND_VA_END, ty: ast.T_VOID, lhs: ap });
                },
                "__builtin_va_copy" | "__builtin_ms_va_copy" => {
                    ref self.next();
                    ref self.expect("(");
                    let d = ref self.assign();
                    ref self.expect(",");
                    let s = ref self.assign();
                    ref self.expect(")");
                    return ref self.prog.addNode(ast.Node { kind: ast.ND_VA_COPY, ty: ast.T_VOID, lhs: d, rhs: s });
                },
                "__builtin_va_arg" => {
                    ref self.next();
                    ref self.expect("(");
                    let ap = ref self.assign();
                    ref self.expect(",");
                    let ty = ref self.typename();
                    ref self.expect(")");
                    return ref self.prog.addNode(ast.Node { kind: ast.ND_VA_ARG, ty: ty, lhs: ap });
                },
                "__builtin_offsetof" => {
                    ref self.next();
                    ref self.expect("(");
                    let ty = ref self.typename();
                    ref self.expect(",");
                    // the offset is a constant unless an index is not (GCC
                    // allows offsetof(T, a[n]) with a run-time n)
                    var off = 0;
                    var dyn = -1;   // the part of the offset known only at run time
                    var cur = ty;
                    loop {
                        let mname = ref self.ident();
                        var r = self.prog.types[cur].rec;
                        var mi = self.memberIndex(r, mname);
                        while mi < 0 {
                            let ai = self.anonPath(r, mname);
                            if ai < 0 { ref self.error("no member {mname}"); return ref self.numNode(0, ast.T_ULONG); }
                            off += self.prog.recs[r].members[ai].offset;
                            r = self.prog.types[self.prog.recs[r].members[ai].ty].rec;
                            mi = self.memberIndex(r, mname);
                        }
                        off += self.prog.recs[r].members[mi].offset;
                        cur = self.prog.recs[r].members[mi].ty;
                        // GCC takes a subscript computed at run time
                        // (Wine: offsetof(SID, SubAuthority[sid->SubAuthorityCount]))
                        while ref self.consume("[") {
                            let ixn = ref self.assign();
                            ref self.expect("]");
                            let et = self.prog.types[cur].base;
                            let esz = self.prog.types[et].size;
                            var ok = true;
                            let ix = self.eval(ixn, ref ok);
                            if ok {
                                off += int(ix) * esz;
                            } else {
                                let sz = ref self.numNode(i64(esz), ast.T_ULONG);
                                let cix = ref self.convert(ixn, ast.T_ULONG);
                                let term = ref self.arith(ast.ND_MUL, cix, sz);
                                dyn = dyn < 0 ? term : ref self.arith(ast.ND_ADD, dyn, term);
                            }
                            cur = et;
                        }
                        if !ref self.consume(".") { break; }
                    }
                    ref self.expect(")");
                    let base = ref self.numNode(i64(off), ast.T_ULONG);
                    if dyn < 0 { return base; }
                    return ref self.arith(ast.ND_ADD, base, dyn);
                },
                "__builtin_types_compatible_p" => {
                    ref self.next();
                    ref self.expect("(");
                    let a = ref self.typename();
                    ref self.expect(",");
                    let b = ref self.typename();
                    ref self.expect(")");
                    return ref self.numNode(self.prog.sameType(a, b) ? 1 : 0, ast.T_INT);
                },
                "_Generic" => {
                    ref self.next();
                    return ref self.genericSelection();
                },
                "__builtin_constant_p" => {
                    ref self.next();
                    ref self.expect("(");
                    let e = ref self.assign();
                    ref self.expect(")");
                    var ok = true;
                    self.eval(e, ref ok);
                    return ref self.numNode(ok ? 1 : 0, ast.T_INT);
                },
                "__builtin_object_size" | "__builtin_dynamic_object_size" => {
                    // GCC's answer when it can't tell: the most, or for a
                    // type with bit 1 set the least. The pointer is not evaluated
                    ref self.next();
                    ref self.expect("(");
                    ref self.assign();
                    ref self.expect(",");
                    let k = ref self.constExpr();
                    ref self.expect(")");
                    return ref self.numNode((k & 2) != 0 ? 0 : -1, ast.T_ULONG);
                },
                "__builtin_expect" | "__builtin_expect_with_probability" => {
                    ref self.next();
                    ref self.expect("(");
                    let e = ref self.assign();
                    while ref self.consume(",") { ref self.assign(); }
                    ref self.expect(")");
                    return e;
                },
                "__builtin_choose_expr" => {
                    ref self.next();
                    ref self.expect("(");
                    let c = ref self.constExpr();
                    ref self.expect(",");
                    let a = ref self.assign();
                    ref self.expect(",");
                    let b = ref self.assign();
                    ref self.expect(")");
                    return c != 0 ? a : b;
                },
                _ => {},
            }
            if name.startsWith("__atomic_") || name.startsWith("__sync_") {
                ref self.next();
                return ref self.atomicBuiltin(name);
            }
            if name.startsWith("__builtin_") {
                ref self.next();
                if name == "__builtin_frame_address" && self.curFn >= 0 { self.prog.objs[self.curFn].usesFrame = true; }
                let rt = builtinResult(name);
                if rt == -2 { ref self.error("unsupported builtin {name}"); return ref self.numNode(0, ast.T_INT); }
                var retTy = rt;
                if retTy == -1 {
                    // the type of the first argument (e.g. __builtin_bswap*)
                    let save = self.pos;
                    let n = ref self.builtinCall(name, ast.T_INT);
                    if self.prog.nodes[n].kids.len() > 0 { self.prog.nodes[n].ty = self.promote(self.ty(self.prog.nodes[n].kids[0])); }
                    return n;
                }
                let n = ref self.builtinCall(name, retTy);
                ref self.builtinArgs(n);
                return n;
            }
            ref self.next();
            let v = self.findVar(name);
            if v != null {
                if v.isEnumConst {
                    // int when it fits, else the type GCC gives the enum (C23 6.7.2.2)
                    let ev = v.enumVal;
                    var et = ast.T_INT;
                    if ev > 2147483647 || ev < -2147483648 { et = ev >= 0 && ev <= 4294967295 ? ast.T_UINT : ast.T_LONG; }
                    return ref self.numNode(ev, et);
                }
                if v.obj >= 0 { return ref self.varNode(v.obj); }
            }
            if self.is("(") {
                // C99 has no implicit declarations (GCC 14 refuses them too):
                // the call is an error, and f is taken as int f() so the rest parses
                let ft = ref self.prog.funcType(ast.T_INT);
                self.prog.types[ft].oldStyle = true;
                let o = ref self.prog.addObj(ast.Obj { name: name, ty: ft, isFunction: true, isExtern: true });
                ref self.scopes[0].vars.set(name, VarScope { obj: o });
                ref self.prog.globals.push(o);
                ref self.error("implicit declaration of function {name}");
                return ref self.varNode(o);
            }
            ref self.error("undefined: {name}");
            return ref self.numNode(0, ast.T_INT);
        }
        ref self.error("expected an expression, found '{t.text}'");
        ref self.numNode(0, ast.T_INT)
    }

    // genericSelection: _Generic(control, type: value, ..., default: value)
    // (C11 6.5.1.1). The control is not evaluated; its type is taken as a
    // value's (an array is a pointer, an object's own const is gone), and
    // what a pointer points to keeps its const.
    fn genericSelection(ref self) : int {
        ref self.expect("(");
        let c = ref self.assign();
        var ct = self.ty(c);
        let k = self.prog.types[ct];
        if k.kind == ast.TY_ARRAY { ct = ref self.prog.pointerTo(k.base); }
        if k.kind == ast.TY_FUNC { ct = ref self.prog.pointerTo(ct); }
        ct = ref self.prog.unqual(ct);
        var chosen = -1;
        var dflt = -1;
        while ref self.consume(",") {
            var hit = false;
            var isDefault = false;
            if self.isWord("default") {
                ref self.next();
                isDefault = true;
            } else {
                let t = ref self.typename();
                hit = self.prog.sameQualType(ct, t);
            }
            ref self.expect(":");
            let e = ref self.assign();
            if isDefault { dflt = e; } else if hit && chosen < 0 { chosen = e; }
        }
        ref self.expect(")");
        if chosen < 0 { chosen = dflt; }
        if chosen < 0 {
            ref self.error("_Generic: no association for the type of its first operand, and no default");
            return ref self.numNode(0, ast.T_INT);
        }
        chosen
    }

    // ------------------------------------------------------------ constant evaluation

    fn eval(view self, int n, ref bool ok) : i64 { self.prog.eval(n, ref ok) }
}

// builtinResult: the result type of a __builtin_ function, -1 when it is the
// promoted type of the first argument, -2 when it is not supported.
fn builtinResult(view str name) : int {
    match name {
        "__builtin_clz" | "__builtin_ctz" | "__builtin_clzl" | "__builtin_ctzl" | "__builtin_clzll" | "__builtin_ctzll" |
            "__builtin_popcount" | "__builtin_popcountl" | "__builtin_popcountll" | "__builtin_ffs" | "__builtin_ffsl" |
            "__builtin_ffsll" | "__builtin_parity" | "__builtin_parityl" | "__builtin_parityll" | "__builtin_clrsb" => ast.T_INT,
        "__builtin_bswap16" => ast.T_USHORT,
        "__builtin_bswap32" => ast.T_UINT,
        "__builtin_bswap64" => ast.T_ULONG,
        "__builtin_unreachable" | "__builtin_trap" | "__builtin_abort" | "__sync_synchronize" | "__builtin_prefetch" => ast.T_VOID,
        "__builtin_ia32_clflush" | "__builtin_ia32_clflushopt" | "__builtin_ia32_mfence" | "__builtin_ia32_lfence" |
            "__builtin_ia32_sfence" | "__builtin_ia32_pause" => ast.T_VOID,
        "__builtin_frame_address" | "__builtin_return_address" | "__builtin_alloca" => ast.T_VOIDPTR,
        "__builtin_inf" | "__builtin_huge_val" | "__builtin_nan" | "__builtin_fabs" | "__builtin_isnan" => ast.T_DOUBLE,
        "__builtin_inff" | "__builtin_huge_valf" | "__builtin_nanf" | "__builtin_fabsf" => ast.T_FLOAT,
        "__builtin_memcpy" | "__builtin_memmove" | "__builtin_memset" => ast.T_VOIDPTR,
        "__builtin_memcmp" | "__builtin_strcmp" => ast.T_INT,
        "__builtin_isdigit" | "__builtin_isalpha" | "__builtin_isalnum" | "__builtin_isspace" | "__builtin_isxdigit" |
            "__builtin_isupper" | "__builtin_islower" | "__builtin_toupper" | "__builtin_tolower" => ast.T_INT,
        "__builtin_strlen" => ast.T_ULONG,
        "__builtin_add_overflow" | "__builtin_sub_overflow" | "__builtin_mul_overflow" => ast.T_BOOL,
        "__builtin_add_overflow_p" | "__builtin_sub_overflow_p" | "__builtin_mul_overflow_p" => ast.T_BOOL,
        _ => -2,
    }
}

// layoutRecord places the members of a struct or union (SysV rules,
// bit-fields included) and records them in prog.recs[r].
fn layoutRecord(ref ast.Prog prog, int r, List<ast.Member> members0, bool isUnion, bool packed, int limit) {
    var members = members0;
    var bits = 0;           // the next free bit of a struct
    var align = 1;
    var size = 0;
    var tight = packed;     // a member is where its type's alignment does not allow it
    for i in 0..members.len() {
        let mt = prog.types[members[i].ty];
        let own = packed || members[i].packed;
        var malign = own ? max(members[i].align, 1) : mt.align;
        if limit > 0 { malign = min(malign, limit); }
        if malign < mt.align { tight = true; }
        if members[i].isBitfield {
            let usz = mt.size;
            members[i].unitSize = usz;
            let w = members[i].bitWidth;
            if isUnion {
                members[i].offset = 0;
                members[i].bitOffset = 0;
                size = max(size, malign < mt.align ? (w + 7) / 8 : usz);
                align = max(align, malign);
                continue;
            }
            if w == 0 {
                bits = alignTo(bits, usz * 8);
                continue;
            }
            // it stays inside one unit of its type, but packed or under
            // #pragma pack (of any n) it follows the last bit
            let free = own || limit > 0;
            if !free && bits / (usz * 8) != (bits + w - 1) / (usz * 8) { bits = alignTo(bits, usz * 8); }
            var off = (bits / 8) / usz * usz;
            if free {
                off = bits / 8;
                let need = bits - off * 8 + w;
                members[i].unitSize = need <= 8 ? 1 : need <= 16 ? 2 : need <= 32 ? 4 : 8;
            }
            members[i].offset = off;
            members[i].bitOffset = bits - off * 8;
            bits += w;
            align = max(align, malign);
            continue;
        }
        if isUnion {
            members[i].offset = 0;
            if mt.size > size { size = mt.size; }
        } else {
            bits = alignTo(bits, malign * 8);
            members[i].offset = bits / 8;
            bits += mt.size * 8;
        }
        if malign > align { align = malign; }
    }
    if (tight || limit > 0) && !isUnion {
        // a unit stays inside the struct
        let end = alignTo(alignTo(bits, 8) / 8, align);
        for i in 0..members.len() {
            let m = members[i];
            if !m.isBitfield || m.bitWidth == 0 || m.offset + m.unitSize <= end || m.unitSize > end { continue; }
            members[i].offset = end - m.unitSize;
            members[i].bitOffset = m.bitOffset + (m.offset - members[i].offset) * 8;
        }
    }
    // bit-fields whose storage units overlap are read and written through
    // the widest of them. A 1-bit `uint8_t` flag declared after a 31-bit
    // `uint32_t` length shares the length's four bytes: written with a byte
    // store, it kept the length's 4-byte load that follows from being taken
    // from the store buffer (QuickJS's JSString, on every string it makes).
    if !isUnion {
        for i in 0..members.len() {
            if !members[i].isBitfield || members[i].bitWidth == 0 { continue; }
            for j in 0..members.len() {
                let a = members[i];
                let b = members[j];
                if j == i || !b.isBitfield || b.bitWidth == 0 || b.unitSize <= a.unitSize { continue; }
                if b.offset <= a.offset && a.offset + a.unitSize <= b.offset + b.unitSize {
                    members[i].bitOffset = a.bitOffset + (a.offset - b.offset) * 8;
                    members[i].offset = b.offset;
                    members[i].unitSize = b.unitSize;
                }
            }
        }
    }
    if isUnion {
        prog.recs[r].size = alignTo(size, align);
    } else {
        prog.recs[r].size = alignTo(alignTo(bits, 8) / 8, align);
    }
    prog.recs[r].align = align;
    prog.recs[r].members = members;
    prog.recs[r].isUnion = isUnion;
    prog.recs[r].complete = true;
    prog.recs[r].packed = tight;
}

fn alignTo(int n, int a) : int {
    if a <= 1 { return n; }
    (n + a - 1) / a * a
}
