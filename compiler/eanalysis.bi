// eanalysis: the frontend's view of a program for editor tooling (the
// language server): diagnostics, and an index from source positions to the
// declarations the checker resolved there (a port of compiler/analysis.go).
//
// The checker records what it resolves in its per-node lists (nSym, nInst,
// nRef, ...). Generic function bodies are checked once per instantiation on
// clones that keep the original positions, so the index is built by walking
// every checked body, original or clone, and keying each resolved name by
// its position. Positions are 1-based lines and byte columns.
//
// Go's *Entity, *Occurrence and *FnScope are ids into the Analysis lists
// (e*, o*, sc*); maps keyed by Loc use locKey.

import checker;
import types;
import ast;
import lexer;
import parser;
import util;
import lower;
import sbuild;
import mesp.chip;
import ccall;
import std.io.fs;

// Loc is a position in a source file: 1-based line, 1-based byte column.
struct Loc {
    str file;
    int line;
    int col;
}

fn mkLoc(view str file, int line, int col) : Loc { Loc { file: "{file}", line: line, col: col } }

fn noLoc() : Loc { Loc { file: "", line: 0, col: 0 } }

// Less orders locations within one file.
fn locLess(view Loc l, view Loc o) : bool {
    if l.file != o.file { return strLess(l.file, o.file); }
    if l.line != o.line { return l.line < o.line; }
    l.col < o.col
}

fn locEq(view Loc l, view Loc o) : bool { l.file == o.file && l.line == o.line && l.col == o.col }

fn locStr(view Loc l) : str { "{l.file}:{l.line}:{l.col}" }

fn strLess(view str a, view str b) : bool {
    let n = if a.len() < b.len() { a.len() } else { b.len() };
    var i = 0;
    while i < n {
        let x = int(a.byteAt(i));
        let y = int(b.byteAt(i));
        if x != y { return x < y; }
        i += 1;
    }
    a.len() < b.len()
}

// entity kinds (Go's EntKind)
const EVAR = 0;         // local let/var binding
const EPARAM = 1;       // function or lambda parameter, self
const EFIELD = 2;       // struct field
const EFUNC = 3;        // free function
const EMETHOD = 4;      // function in an impl block
const ETYPE = 5;        // struct, enum, type alias or primitive
const ETYPEPARAM = 6;   // generic type parameter
const ECONST = 7;       // module constant
const EMODULE = 8;      // Bismuth module
const EVARIANT = 9;     // enum variant
const ECSYM = 10;       // C function, variable, macro or type
const EBUILTIN = 11;    // builtin property such as a swizzle or len

fn entKindName(int k) : str {
    match k {
        0 => "variable",
        1 => "parameter",
        2 => "field",
        3 => "function",
        4 => "method",
        5 => "type",
        6 => "type parameter",
        7 => "constant",
        8 => "module",
        9 => "variant",
        10 => "C symbol",
        _ => "builtin",
    }
}

// token kinds of a SrcFile (Go's TokKind, folded)
const TK_EOF = 0;
const TK_IDENT = 1;
const TK_NUM = 2;
const TK_STR = 4;
const TK_CHAR = 5;
const TK_PUNCT = 6;
const TK_KEYWORD = 7;

// SrcFile is one source file with its tokens (string interpolations
// included), for position lookups.
struct SrcFile {
    str path;
    str src;
    bool user;
    List<int> lines;
    List<int> tKind;
    List<str> tS;
    List<int> tLine;
    List<int> tCol;
}

// newSrcFile lexes src. Lexing errors are ignored here; the analysis
// reports them through its own parse.
fn newSrcFile(view str path, view str src) : SrcFile {
    var f = SrcFile {
        path: "{path}", src: "{src}", user: !path.startsWith("std/"), lines: List<int>(), tKind: List<int>(), tS: List<str>(), tLine: List<int>(),
        tCol: List<int>(),
    };
    ref f.lines.push(0);
    var i = 0;
    while i < src.len() {
        if src.byteAt(i) == 10 { ref f.lines.push(i + 1); }
        i += 1;
    }
    var kinds = List<int>();
    var texts = List<str>();
    var lines = List<int>();
    var cols = List<int>();
    lexInto(path, src, 1, 1, 0, ref kinds, ref texts, ref lines, ref cols, true);
    // sort by position (stable): interpolation tokens follow their string
    var order = List<int>();
    var k = 0;
    while k < kinds.len() {
        ref order.push(k);
        k += 1;
    }
    var a = 1;
    while a < order.len() {
        var b = a;
        while b > 0 && posLess(lines[order[b]], cols[order[b]], lines[order[b - 1]], cols[order[b - 1]]) {
            let t = order[b - 1];
            order[b - 1] = order[b];
            order[b] = t;
            b -= 1;
        }
        a += 1;
    }
    for j in order {
        ref f.tKind.push(kinds[j]);
        ref f.tS.push(texts[j]);
        ref f.tLine.push(lines[j]);
        ref f.tCol.push(cols[j]);
    }
    f
}

fn posLess(int l1, int c1, int l2, int c2) : bool { l1 < l2 || (l1 == l2 && c1 < c2) }

// lexInto lexes src as Go's Lex does and appends its tokens, each at line
// baseLine + (its line - 1) and, on its first line, column baseCol + (its
// column - 1) (Go's interpTokens); top is false for interpolation text,
// whose EOF token is dropped.
fn lexInto(view str path, view str src, int baseLine, int baseCol, int depth, ref List<int> kinds, ref List<str> texts, ref List<int> lines,
    ref List<int> cols, bool top) {
    var err = "";
    var errOff = 0;
    let toks = lexer.lexSoft(path, src, false, ref err, ref errOff);
    // line starts of src
    var ls = List<int>();
    ref ls.push(0);
    var i = 0;
    while i < src.len() {
        if src.byteAt(i) == 10 { ref ls.push(i + 1); }
        i += 1;
    }
    var k = 0;
    while k < toks.kind.len() {
        let kind = toks.kind[k];
        let at = toks.at[k];
        // line and column of at within src
        var ln = 0;
        while ln + 1 < ls.len() && ls[ln + 1] <= at { ln += 1; }
        let lline = ln + 1;
        let lcol = at - ls[ln] + 1;
        var line = baseLine + lline - 1;
        var col = lcol;
        if lline == 1 { col = baseCol + lcol - 1; }
        if kind == lexer.T_EOF {
            if top {
                ref kinds.push(TK_EOF);
                ref texts.push("");
                ref lines.push(line);
                ref cols.push(col);
            }
            k += 1;
            continue;
        }
        var tk = TK_PUNCT;
        if kind == lexer.T_IDENT {
            tk = TK_IDENT;
        } else if kind == lexer.T_INT || kind == lexer.T_FLOAT {
            tk = TK_NUM;
        } else if kind == lexer.T_STR || kind == lexer.T_RAW || kind == lexer.T_TICK {
            tk = TK_STR;
        } else if kind == lexer.T_CHAR {
            tk = TK_CHAR;
        } else if kind >= 100 {
            tk = TK_KEYWORD;
        }
        var text = src.sub(toks.start[k], toks.end[k]);
        ref kinds.push(tk);
        ref texts.push(text);
        ref lines.push(line);
        ref cols.push(col);
        if kind == lexer.T_STR {
            // the interpolations, at their real positions
            interpTokens(path, src, toks.start[k], toks.end[k], baseLine, baseCol, ls, depth, ref kinds, ref texts, ref lines, ref cols);
        }
        k += 1;
    }
}

// interpTokens lexes the expressions inside the string literal src[s:e]
// at their positions, as Go's lexer splits its parts.
fn interpTokens(view str path, view str src, int s, int e, int baseLine, int baseCol, view List<int> ls, int depth, ref List<int> kinds,
    ref List<str> texts, ref List<int> lines, ref List<int> cols) {
    var i = s;
    while i < e {
        let c = int(src.byteAt(i));
        if c == 92 {
            i += 2;
            continue;
        }
        if c == 123 && i + 1 < e && src.byteAt(i + 1) == 123 {
            i += 2;
            continue;
        }
        if c != 123 {
            i += 1;
            continue;
        }
        let j = i + 1;
        let k = lexer.interpClose(src, j, e, false);
        let inner = src.sub(j, k);
        let cut = parser.splitSpec(inner);
        var exprText = inner;
        if cut >= 0 { exprText = trimSpace(inner.sub(0, cut)); }
        // ep: the position after '{'
        var ln = 0;
        while ln + 1 < ls.len() && ls[ln + 1] <= j { ln += 1; }
        var pl = baseLine + ln;
        var pc = j - ls[ln] + 1;
        if ln == 0 { pc = baseCol + pc - 1; }
        if depth > 0 {
            // Go keeps the positions of nested strings relative to the
            // enclosing interpolation's text
            pl = ln + 1;
            pc = j - ls[ln] + 1;
        }
        lexInto(path, exprText, pl, pc, depth + 1, ref kinds, ref texts, ref lines, ref cols, false);
        i = k + 1;
    }
}

impl SrcFile {
    // lineCount is the number of lines in the file.
    fn lineCount(view self) : int { self.lines.len() }

    // lineText returns line n (1-based) without its newline.
    fn lineText(view self, int n) : str {
        if n < 1 || n > self.lines.len() { return ""; }
        let start = self.lines[n - 1];
        var end = self.src.len();
        if n < self.lines.len() { end = self.lines[n] - 1; }
        if end > start && self.src.byteAt(end - 1) == 13 { end -= 1; }
        if end < start { return ""; }
        self.src.sub(start, end)
    }

    // offset converts a line and byte column to a byte offset (-1 if outside).
    fn offset(view self, int line, int col) : int {
        if line < 1 || line > self.lines.len() || col < 1 { return -1; }
        let off = self.lines[line - 1] + col - 1;
        if off > self.src.len() { return -1; }
        off
    }

    // locAt converts a byte offset to a location.
    fn locAt(view self, int off) : Loc {
        var i = 0;
        while i + 1 < self.lines.len() && self.lines[i + 1] <= off { i += 1; }
        mkLoc(self.path, i + 1, off - self.lines[i] + 1)
    }

    // tokFrom returns the index of the first token at or after l.
    fn tokFrom(view self, view Loc l) : int {
        var lo = 0;
        var hi = self.tKind.len();
        while lo < hi {
            let mid = (lo + hi) / 2;
            if self.tLine[mid] > l.line || (self.tLine[mid] == l.line && self.tCol[mid] >= l.col) { hi = mid; } else { lo = mid + 1; }
        }
        lo
    }

    // tokenAt returns the index of the token that starts at l, or -1.
    fn tokenAt(view self, view Loc l) : int {
        let i = self.tokFrom(l);
        if i < self.tKind.len() && self.tLine[i] == l.line && self.tCol[i] == l.col { return i; }
        -1
    }

    fn tokLoc(view self, int i) : Loc { mkLoc(self.path, self.tLine[i], self.tCol[i]) }

    // nameAfter finds the first identifier spelled name at or after l
    // (within a few tokens), which is how declarations whose position is
    // their keyword or type map to the location of their name.
    fn nameAfter(view self, view Loc l, view str name) : Loc {
        let i = self.tokFrom(l);
        var k = 0;
        while k < 48 && i + k < self.tKind.len() {
            let t = i + k;
            if (self.tKind[t] == TK_IDENT || self.tKind[t] == TK_KEYWORD) && self.tS[t] == name { return self.tokLoc(t); }
            k += 1;
        }
        mkLoc(l.file, l.line, l.col)
    }

    fn tokOff(view self, int i) : int {
        if i >= self.tKind.len() { return self.src.len(); }
        self.offset(self.tLine[i], self.tCol[i])
    }

    // declStart backs up from a declaration's name over its keywords.
    fn declStart(view self, view Loc l) : Loc {
        var i = self.tokenAt(l);
        if i < 0 { return mkLoc(l.file, l.line, l.col); }
        while i > 0 {
            let k = self.tKind[i - 1];
            let s = self.tS[i - 1];
            if k != TK_KEYWORD && k != TK_IDENT { break; }
            if isDeclWord(s) || (s == "c" && i > 1 && (self.tS[i - 2] == "export" || self.tS[i - 2] == "extern")) {
                i -= 1;
                continue;
            }
            break;
        }
        self.tokLoc(i)
    }

    // textUntil returns the source from l up to (not including) the first
    // token in stops at bracket depth zero.
    fn textUntil(view self, view Loc l, view List<str> stops) : str {
        var i = self.tokFrom(l);
        let start = self.tokOff(i);
        var depth = 0;
        while i < self.tKind.len() {
            let k = self.tKind[i];
            if k == TK_EOF { break; }
            if depth == 0 && (k == TK_PUNCT || k == TK_KEYWORD) {
                for s in stops {
                    if self.tS[i] == s { return trimSpace(self.src.sub(start, self.tokOff(i))); }
                }
            }
            if k == TK_PUNCT {
                let s = self.tS[i];
                if s == "(" || s == "[" || s == "\{" { depth += 1; } else if s == ")" || s == "]" || s == "}" { depth -= 1; }
            }
            i += 1;
        }
        if start < 0 { return ""; }
        trimSpace(self.src.sub(start, self.tokOff(i)))
    }

    // textBlock returns the source from l through the brace block that follows.
    fn textBlock(view self, view Loc l) : str {
        var i = self.tokFrom(l);
        let start = self.tokOff(i);
        var depth = 0;
        while i < self.tKind.len() {
            let k = self.tKind[i];
            if k == TK_EOF { break; }
            if k != TK_PUNCT {
                i += 1;
                continue;
            }
            let s = self.tS[i];
            if s == "(" || s == "[" || s == "\{" {
                depth += 1;
            } else if s == ")" || s == "]" {
                depth -= 1;
            } else if s == "}" {
                depth -= 1;
                if depth == 0 { return self.src.sub(start, self.tokOff(i) + 1); }
            } else if s == ";" {
                if depth == 0 { return self.src.sub(start, self.tokOff(i)); }
            }
            i += 1;
        }
        self.src.sub(start, self.tokOff(i))
    }

    // declExtent returns the start of the declaration whose first token is
    // at l, and leaves its end (exclusive) in end.
    fn declExtent(view self, view Loc l, ref Loc end) : Loc {
        var i = self.tokFrom(l);
        if i >= self.tKind.len() {
            end = mkLoc(l.file, l.line, l.col);
            return mkLoc(l.file, l.line, l.col);
        }
        let start = self.tokLoc(i);
        var depth = 0;
        while i < self.tKind.len() {
            let k = self.tKind[i];
            if k == TK_EOF { break; }
            if k != TK_PUNCT {
                i += 1;
                continue;
            }
            let s = self.tS[i];
            if s == "(" || s == "[" || s == "\{" {
                depth += 1;
            } else if s == ")" || s == "]" {
                depth -= 1;
            } else if s == "}" {
                depth -= 1;
                if depth == 0 {
                    var ni = i + 1;
                    if ni > self.tKind.len() - 1 { ni = self.tKind.len() - 1; }
                    if self.tKind[ni] == TK_PUNCT && self.tS[ni] == ";" {
                        end = self.locAt(self.tokOff(i + 1) + 1);
                        return start;
                    }
                    if self.tKind[ni] == TK_KEYWORD && self.tS[ni] == "else" {
                        i += 1;
                        continue;
                    }
                    end = self.locAt(self.tokOff(i) + 1);
                    return start;
                }
            } else if s == ";" {
                if depth == 0 {
                    end = self.locAt(self.tokOff(i) + 1);
                    return start;
                }
            }
            i += 1;
        }
        end = self.locAt(self.src.len());
        start
    }
}

fn isDeclWord(view str s) : bool {
    s == "struct" || s == "enum" || s == "type" || s == "distinct" || s == "const" || s == "priv" || s == "virtual" || s == "fn" ||
        s == "async" || s == "unsafe" || s == "impl" || s == "export" || s == "extern"
}

fn isIdentByte(int c) : bool { c == 95 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c >= 128 }

// ---------------------------------------------------------------- the analysis

// AnalyzeOptions configures analyze.
struct AnalyzeOptions {
    str stdDir;                 // the std sources ("": embPaths and embSrcs)
    List<str> embPaths;         // the embedded std: paths relative to std/
    List<str> embSrcs;
    str target;                 // the OS whose std the program is checked against
    str arch = "";              // and its CPU (amd64 for "")
    bool noLint;
    // the editor's text for files it has open (paths and texts)
    List<str> overlayPaths;
    List<str> overlayTexts;
    // force type-checks even when the file has syntax errors. Completion
    // uses it; diagnostics then include errors that follow from the bad
    // syntax.
    bool force;
    // stdModule names a std module (std.net.http, say) that is checked
    // and indexed whole as if it were the user's, so positions in its
    // files have occurrences: the language server showing a std file
    str stdModule = "";
    // more folders the program's own imports are looked up in, after the
    // file's own (bic's -I; the language server gives a bimake project's)
    List<str> includes = List<str>();
}

// Analysis is the result of analyzing one file and everything it imports.
struct Analysis {
    str path;
    str src;
    // diags holds every diagnostic, for this file and the modules it loads
    List<str> dFile;
    List<int> dLine;
    List<int> dCol;
    List<str> dMsg;
    List<bool> dWarn;
    // parsed reports that the file parsed without syntax errors
    bool parsed;
    // checked reports that type checking ran
    bool checked;
    util.StrMap files;          // path -> index in fileList, or -1 in fileIdx for a missing one
    List<SrcFile> fileList;
    List<bool> fileMissing;
    List<int> fileAst;          // the N_MODULE node of each file, or -1

    // occurrences
    util.StrMap occs;           // loc key -> occurrence
    List<Loc> oLoc;
    List<int> oLen;
    List<int> oEnt;
    List<str> oType;
    List<int> oTypeId;          // the checker's type of oType, -1 for none
    List<bool> oDef;

    // entities
    util.StrMap ents;           // key -> entity
    List<str> eKey;
    List<int> eKind;
    List<str> eName;
    List<Loc> eDef;
    List<str> eSig;
    List<str> eDoc;
    List<str> eType;
    List<str> eParent;
    List<str> eTypeKind;
    List<bool> eMutable;
    List<bool> eStd;
    List<int> eFn;
    // eModule is the module that declares a type, function or constant
    // (std.window, game.world), "" for other entities
    List<str> eModule;

    // hints: inferred types to show before bindings written without one
    List<Loc> hAt;
    List<str> hLabel;

    // function scopes: extent and the locals and parameters declared in it
    List<str> scFile;
    List<Loc> scStart;
    List<Loc> scEnd;
    List<List<int>> scLocals;

    // imports: each loaded user module file -> the import declaration in
    // this file that (transitively) brought it in
    util.StrMap imports;
    List<int> importNodes;

    checker.Checker c;
    int main;
    util.StrMap members;        // loc key of a '.' -> the receiver's type
    List<int> memberTypes;
    util.IntMap insts;          // fn decl -> index in instLists
    List<List<int>> instLists;
    util.IntMap symPos;         // positions the analysis gave symbols the checker made without one
    // line starts of each parsed file, by file index
    List<List<int>> lineStarts;
    str stdDir;
    List<str> embPaths;
    List<str> embSrcs;
    str target;
    // the module of AnalyzeOptions.stdModule, -1 for none
    int stdMod = -1;
    // onBase: analyzed on a Base (analyzeOn); baseNew lists the user files
    // it loaded that the base doesn't have, the main file left out
    bool onBase = false;
    List<str> baseNew = List<str>();
    // how long each step of analyzeOn took, and all of it (ms), for the log
    str timing = "";
    int ms = 0;
}

fn locKey(view Loc l) : str { "{l.file}:{l.line}:{l.col}" }

// analyze parses, checks and indexes the file at path with contents src.
fn analyze(str path, str src, view AnalyzeOptions o) : Analysis {
    var a = newAnalysis(path, src, o);
    a.c = newAnalysisChecker(o);
    setOverlay(ref a.c, path, src);
    a.main = ref a.c.loadMain(path, src);
    if o.stdModule != "" {
        a.stdMod = ref a.c.loadStd(o.stdModule);
        if a.stdMod >= 0 { ref a.c.alsoChecked.push(a.stdMod); }
    }
    a.parsed = !a.c.hasErrors();
    if a.parsed || o.force {
        a.checked = true;
        ref a.c.checkAll();
        if !a.c.hasErrors() { sbuildCheckShaders(ref a.c); }
        if !a.c.hasErrors() { ccall.checkAllocator(ref a.c); }
    }
    ref a.index();
    if a.checked && !o.force && !a.c.hasErrors() && a.stdMod < 0 {
        // lowering reports a few errors of its own (copying drop-only types)
        var L = lower.newLower(ref a.c);
        ref L.lowerModule();
        a.c = mem.take(L.c);
    }
    a.dFile = a.c.dFile;
    a.dLine = a.c.dLine;
    a.dCol = a.c.dCol;
    a.dMsg = a.c.dMsg;
    a.dWarn = a.c.dWarn;
    a
}

// newAnalysisChecker is a checker set up as o says, with the editor's
// open files as overlays.
fn newAnalysisChecker(view AnalyzeOptions o) : checker.Checker {
    // an ESP32 chip, "-idf" after it for code in an ESP-IDF project
    let idf = o.target.endsWith("-idf");
    let board = chip.find(if idf { o.target.sub(0, o.target.len() - 4) } else { o.target });
    var c = checker.newChecker(ast.newAst(), o.stdDir, if board != null { "esp" } else { o.target });
    c.arch = o.arch;
    if board != null {
        c.arch = chip.archOf(board);
        c.chip = board.name;
        c.library = idf;
    }
    if o.stdDir == "" { ref c.useEmbeddedStd(o.embPaths, o.embSrcs); }
    c.noLint = o.noLint;
    c.soft = true;
    for d in o.includes { ref c.userPath.push(d); }
    var k = 0;
    while k < o.overlayPaths.len() {
        setOverlay(ref c, o.overlayPaths[k], o.overlayTexts[k]);
        k += 1;
    }
    c
}

// setOverlay makes the checker read text for the file at path.
fn setOverlay(ref checker.Checker c, view str path, view str text) {
    let i = c.overlay.get(path);
    if i >= 0 {
        c.overlayText[i] = text;
        return;
    }
    ref c.overlay.put(path, c.overlayText.len());
    ref c.overlayText.push(text);
}

// noAnalysis is an empty analysis of no file.
fn noAnalysis() : Analysis {
    newAnalysis("", "", AnalyzeOptions { stdDir: "", embPaths: List<str>(), embSrcs: List<str>(), target: "", noLint: true, overlayPaths: List<str>(), overlayTexts: List<str>(), force: false })
}

// newAnalysis is an empty analysis of the file at path (its checker too).
fn newAnalysis(view str path, view str src, view AnalyzeOptions o) : Analysis {
    Analysis {
        path: path, src: src, dFile: List<str>(), dLine: List<int>(), dCol: List<int>(), dMsg: List<str>(), dWarn: List<bool>(),
        parsed: false, checked: false, files: util.StrMap.new(), fileList: List<SrcFile>(), fileMissing: List<bool>(), fileAst: List<int>(),
        occs: util.StrMap.new(), oLoc: List<Loc>(), oLen: List<int>(), oEnt: List<int>(), oType: List<str>(), oTypeId: List<int>(), oDef: List<bool>(),
        ents: util.StrMap.new(), eKey: List<str>(), eKind: List<int>(), eName: List<str>(), eDef: List<Loc>(), eSig: List<str>(), eDoc: List<str>(),
        eType: List<str>(), eParent: List<str>(), eTypeKind: List<str>(), eMutable: List<bool>(), eStd: List<bool>(), eFn: List<int>(), eModule: List<str>(),
        hAt: List<Loc>(), hLabel: List<str>(), scFile: List<str>(), scStart: List<Loc>(), scEnd: List<Loc>(), scLocals: List<List<int>>(),
        imports: util.StrMap.new(), importNodes: List<int>(), c: checker.newChecker(ast.newAst(), "", ""), main: -1, members: util.StrMap.new(), memberTypes: List<int>(),
        insts: util.IntMap.new(), instLists: List<List<int>>(), symPos: util.IntMap.new(), lineStarts: List<List<int>>(),
        stdDir: o.stdDir, embPaths: o.embPaths, embSrcs: o.embSrcs, target: o.target,
    }
}

fn sbuildCheckShaders(ref checker.Checker c) { sbuild.checkShaders(ref c); }

impl Analysis {
    // nodeLoc is the location of a node's position (Go's locOf(n.Pos)).
    fn nodeLoc(ref self, int n) : Loc {
        if n < 0 || n >= self.c.tr.pos.len() { return noLoc(); }
        let p = self.c.tr.pos[n];
        let f = p / 4294967296;
        let off = p % 4294967296;
        if f < 0 || f >= self.c.tr.fileNames.len() { return noLoc(); }
        let file = self.c.tr.fileNames[f];
        if off >= ast.REL_POS { return mkLoc(file, (off - ast.REL_POS) / 65536 + 1, (off - ast.REL_POS) % 65536 + 1); }
        if off >= ast.VIRTUAL_POS { return mkLoc(file, 1, off - ast.VIRTUAL_POS + 1); }
        while self.lineStarts.len() <= f { ref self.lineStarts.push(List<int>()); }
        if self.lineStarts[f].len() == 0 {
            var ls = List<int>();
            ref ls.push(0);
            let src = self.c.tr.fileSrcs[f];
            var i = 0;
            while i < src.len() {
                if src.byteAt(i) == 10 { ref ls.push(i + 1); }
                i += 1;
            }
            self.lineStarts[f] = ls;
        }
        var lo = 0;
        var hi = self.lineStarts[f].len() - 1;
        while lo < hi {
            let mid = (lo + hi + 1) / 2;
            if self.lineStarts[f][mid] <= off { lo = mid; } else { hi = mid - 1; }
        }
        mkLoc(file, lo + 1, off - self.lineStarts[f][lo] + 1)
    }

    // read returns a file's text: the analyzed source, an open editor's
    // text, a std file or the file on disk.
    fn read(view self, view str p, ref bool ok) : str {
        ok = true;
        if p == self.path { return "{self.src}"; }
        if p.startsWith("std/") && self.stdDir == "" {
            let rel = p.sub(4, p.len());
            var i = 0;
            while i < self.embPaths.len() {
                if self.embPaths[i] == rel { return "{self.embSrcs[i]}"; }
                i += 1;
            }
            ok = false;
            return "";
        }
        if p.startsWith("std/") {
            match fs.readText("{self.stdDir}/{p.sub(4, p.len())}") {
                Ok(t) => { return t; },
                Err(e) => {
                    ok = false;
                    return "";
                },
            }
        }
        let i = self.c.overlay.get(p);
        if i >= 0 { return self.c.overlayText[i]; }
        match fs.readText(p) {
            Ok(t) => { return t; },
            Err(e) => {
                ok = false;
                return "";
            },
        }
    }

    // file returns the index of the indexed source file for path (-1 if
    // it cannot be read), loading std and imported files on demand.
    fn file(ref self, view str path) : int {
        let have = self.files.get(path);
        if have >= 0 {
            if self.fileMissing[have] { return -1; }
            return have;
        }
        var ok = false;
        let src = self.read(path, ref ok);
        let id = self.fileList.len();
        ref self.files.put("{path}", id);
        ref self.fileList.push(newSrcFile(path, src));
        ref self.fileMissing.push(!ok);
        ref self.fileAst.push(-1);
        if !ok { return -1; }
        id
    }

    // occAt returns the occurrence whose name covers l, or -1.
    fn occAt(ref self, view Loc l) : int {
        let f = ref self.file(l.file);
        if f < 0 { return -1; }
        let line = self.fileList[f].lineText(l.line);
        var start = l.col - 1;
        if start > line.len() { return -1; }
        while start > 0 && isIdentByte(int(line.byteAt(start - 1))) { start -= 1; }
        let o = self.occs.get(locKey(mkLoc(l.file, l.line, start + 1)));
        if o >= 0 && l.col - 1 <= start + self.oLen[o] { return o; }
        -1
    }

    // references returns every occurrence of entity e in the indexed user
    // files, in position order.
    fn references(view self, int e) : List<int> {
        var out = List<int>();
        var i = 0;
        while i < self.oEnt.len() {
            if self.oEnt[i] == e { ref out.push(i); }
            i += 1;
        }
        sortOccs(self, ref out);
        out
    }

    // occsIn returns the occurrences in one file, in order.
    fn occsIn(view self, view str path) : List<int> {
        var out = List<int>();
        var i = 0;
        while i < self.oLoc.len() {
            if self.oLoc[i].file == path { ref out.push(i); }
            i += 1;
        }
        sortOccs(self, ref out);
        out
    }
}

fn sortOccs(view Analysis a, ref List<int> xs) {
    // merge sort by location
    if xs.len() < 2 { return; }
    var tmp = xs.clone();
    mergeSort(a, ref xs, ref tmp, 0, xs.len());
}

fn mergeSort(view Analysis a, ref List<int> xs, ref List<int> tmp, int lo, int hi) {
    if hi - lo < 2 { return; }
    let mid = (lo + hi) / 2;
    mergeSort(a, ref xs, ref tmp, lo, mid);
    mergeSort(a, ref xs, ref tmp, mid, hi);
    var i = lo;
    var j = mid;
    var k = lo;
    while i < mid || j < hi {
        if j >= hi || (i < mid && !locLess(a.oLoc[xs[j]], a.oLoc[xs[i]])) {
            tmp[k] = xs[i];
            i += 1;
        } else {
            tmp[k] = xs[j];
            j += 1;
        }
        k += 1;
    }
    var m = lo;
    while m < hi {
        xs[m] = tmp[m];
        m += 1;
    }
}

// ---------------------------------------------------------------- index building

// Walker walks the declarations and bodies of one file.
struct Walker {
    int mod;
    str file;
    List<str> tpNames;
    List<Loc> tpDefs;
    int scope;
    util.IntMap seen;
}

impl Analysis {
    fn index(ref self) {
        var mods = userMods(self.c);
        if self.stdMod >= 0 { ref mods.push(self.stdMod); }
        ref self.indexInsts();
        ref self.indexFiles(mods);
        ref self.indexImports();
        ref self.walkMods(mods);
    }

    // indexInsts lists each function declaration's checked instances.
    fn indexInsts(ref self) {
        self.insts = util.IntMap.new();
        self.instLists = List<List<int>>();
        var fi = 0;
        while fi < self.c.fiDecl.len() {
            let fd = self.c.fiDecl[fi];
            var li = self.insts.get(fd);
            if li < 0 {
                li = self.instLists.len();
                ref self.insts.put(fd, li);
                ref self.instLists.push(List<int>());
            }
            ref self.instLists[li].push(fi);
            fi += 1;
        }
    }

    // indexFiles records the parsed module of each file of mods.
    fn indexFiles(ref self, view List<int> mods) {
        for m in mods {
            for f in self.c.mFiles[m] {
                let fp = self.astPath(f);
                let sf = ref self.file(fp);
                if sf >= 0 {
                    self.fileAst[sf] = f;
                    // the std module shown: its occurrences recorded as a user file's
                    if m == self.stdMod { self.fileList[sf].user = true; }
                }
            }
        }
    }

    // indexImports records which import of the main file brought each user
    // module in.
    fn indexImports(ref self) {
        self.imports = util.StrMap.new();
        self.importNodes = List<int>();
        if self.main < 0 { return; }
        for f in self.c.mFiles[self.main] {
            for imp in self.declsOf(f, ast.N_IMPORT) {
                if self.c.tr.f[imp] == 1 { continue; }
                let s = self.c.scopeGet(self.c.mScope[self.main], self.c.tr.s2.get(imp));
                if s >= 0 && self.c.syKind[s] == checker.S_MODULE && self.c.syMod[s] >= 0 && !self.c.mIsStd[self.c.syMod[s]] {
                    var seen = util.IntMap.new();
                    ref self.markImport(self.c.syMod[s], imp, ref seen);
                }
            }
        }
    }

    // walkMods indexes the occurrences in the files of mods.
    fn walkMods(ref self, view List<int> mods) {
        for m in mods {
            for f in self.c.mFiles[m] {
                let sf = ref self.file(self.astPath(f));
                if sf < 0 { continue; }
                var w = Walker {
                    mod: m, file: self.fileList[sf].path, tpNames: List<str>(), tpDefs: List<Loc>(), scope: -1, seen: util.IntMap.new(),
                };
                ref self.fileDecls(ref w, f);
            }
        }
    }

    // astPath is the path of the file a N_MODULE node was parsed from.
    fn astPath(view self, int f) : str { self.c.tr.fileNames[self.c.tr.pos[f] / 4294967296] }

    // declsOf lists a file's top-level declarations of one kind.
    fn declsOf(view self, int f, int kind) : List<int> {
        var out = List<int>();
        var i = 0;
        while i < self.c.tr.count(f) {
            let d = self.c.tr.kid(f, i);
            if self.c.tr.kind[d] == kind { ref out.push(d); }
            i += 1;
        }
        out
    }

    // implsOf lists a file's impl blocks, the bodies of structs with
    // methods included (Go's File.Impls), in order.
    fn implsOf(view self, int f) : List<int> {
        var out = List<int>();
        var i = 0;
        while i < self.c.tr.count(f) {
            let d = self.c.tr.kid(f, i);
            if self.c.tr.kind[d] == ast.N_IMPL {
                ref out.push(d);
            } else if self.c.tr.kind[d] == ast.N_STRUCT && self.structMethods(d).len() > 0 {
                ref out.push(d);
            }
            i += 1;
        }
        out
    }

    fn structMethods(view self, int sd) : List<int> {
        var out = List<int>();
        var i = 0;
        while i < self.c.tr.count(sd) {
            let m = self.c.tr.kid(sd, i);
            if self.c.tr.kind[m] == ast.N_FN { ref out.push(m); }
            i += 1;
        }
        out
    }

    fn structFields(view self, int sd) : List<int> {
        var out = List<int>();
        var i = 0;
        while i < self.c.tr.count(sd) {
            let m = self.c.tr.kid(sd, i);
            if self.c.tr.kind[m] == ast.N_FIELDDECL { ref out.push(m); }
            i += 1;
        }
        out
    }

    // implFns lists an impl's functions (a struct's own methods for a
    // struct).
    fn implFns(view self, int id) : List<int> {
        if self.c.tr.kind[id] == ast.N_STRUCT { return self.structMethods(id); }
        var out = List<int>();
        var i = 0;
        while i < self.c.tr.count(id) {
            ref out.push(self.c.tr.kid(id, i));
            i += 1;
        }
        out
    }

    fn markImport(ref self, int m, int imp, ref util.IntMap seen) {
        if seen.get(m) >= 0 { return; }
        ref seen.put(m, 1);
        for f in self.c.mFiles[m] {
            let fp = self.astPath(f);
            if !self.imports.has(fp) {
                ref self.imports.put(fp, self.importNodes.len());
                ref self.importNodes.push(imp);
            }
            for sub in self.declsOf(f, ast.N_IMPORT) {
                let s = self.c.scopeGet(self.c.mScope[m], self.c.tr.s2.get(sub));
                if s >= 0 && self.c.syKind[s] == checker.S_MODULE && self.c.syMod[s] >= 0 && !self.c.mIsStd[self.c.syMod[s]] {
                    ref self.markImport(self.c.syMod[s], imp, ref seen);
                }
            }
        }
    }

    fn fileDecls(ref self, ref Walker w, int f) {
        for imp in self.declsOf(f, ast.N_IMPORT) {
            let alias = self.c.tr.s2.get(imp);
            if self.c.tr.f[imp] == 1 {
                let s = self.c.scopeGet(self.c.mScope[w.mod], alias);
                if s >= 0 {
                    let l = ref self.nameLocN(imp, alias);
                    let e = ref self.symEnt(s);
                    ref self.occ(l, alias, e, -1, true);
                }
                continue;
            }
            let s = self.c.scopeGet(self.c.mScope[w.mod], alias);
            if s < 0 || self.c.syMod[s] < 0 { continue; }
            let e = ref self.modEnt(self.c.syMod[s]);
            let path = self.c.tr.s[imp];
            var first = path;
            let dot = path.find(".");
            if dot != null { first = path.sub(0, dot); }
            let l1 = ref self.nameLocN(imp, first);
            ref self.occ(l1, first, e, -1, false);
            if alias != path && alias != first {
                let l2 = ref self.nameLocN(imp, alias);
                ref self.occ(l2, alias, e, -1, false);
            }
        }
        for sd in self.declsOf(f, ast.N_STRUCT) {
            let e = ref self.declEnt(sd);
            ref self.occ(self.eDef[e], self.c.tr.s[sd], e, -1, true);
            ref self.setTparams(ref w, sd, self.c.typeParamNames(sd));
            for fd in self.structFields(sd) {
                if self.c.tr.s[fd] == "" { continue; }
                let fe = ref self.fieldDeclEnt(sd, fd);
                ref self.occ(self.eDef[fe], self.c.tr.s[fd], fe, -1, true);
                ref self.walk(ref w, self.c.tr.a[fd]);
                ref self.walk(ref w, self.c.tr.b[fd]);
            }
            w.tpNames = List<str>();
            w.tpDefs = List<Loc>();
        }
        for ed in self.declsOf(f, ast.N_ENUM) {
            let e = ref self.declEnt(ed);
            ref self.occ(self.eDef[e], self.c.tr.s[ed], e, -1, true);
            ref self.setTparams(ref w, ed, self.c.typeParamNames(ed));
            var i = 0;
            while i < self.c.tr.count(ed) {
                let vd = self.c.tr.kid(ed, i);
                i += 1;
                let ve = ref self.variantDeclEnt(ed, vd);
                ref self.occ(self.eDef[ve], self.c.tr.s[vd], ve, -1, true);
                var j = 0;
                while j < self.c.tr.count(vd) {
                    ref self.walk(ref w, self.c.tr.a[self.c.tr.kid(vd, j)]);
                    j += 1;
                }
                ref self.walk(ref w, self.c.tr.a[vd]);
            }
            w.tpNames = List<str>();
            w.tpDefs = List<Loc>();
        }
        for td in self.declsOf(f, ast.N_TYPEDECL) {
            let e = ref self.declEnt(td);
            ref self.occ(self.eDef[e], self.c.tr.s[td], e, -1, true);
            ref self.setTparams(ref w, td, self.c.typeParamNames(td));
            ref self.walk(ref w, self.c.tr.a[td]);
            ref self.walk(ref w, self.c.tr.b[td]);
            ref self.walk(ref w, self.c.tr.c[td]);
            w.tpNames = List<str>();
            w.tpDefs = List<Loc>();
        }
        for cd in self.declsOf(f, ast.N_CONST) {
            let e = ref self.constEnt(cd);
            ref self.occ(self.eDef[e], self.c.tr.s[cd], e, -1, true);
            ref self.walk(ref w, self.c.tr.a[cd]);
            ref self.walk(ref w, self.c.tr.b[cd]);
        }
        for fd in self.declsOf(f, ast.N_FN) {
            ref self.walkFn(ref w, fd, List<str>(), List<Loc>());
        }
        for id in self.implsOf(f) {
            if self.c.tr.kind[id] == ast.N_IMPL {
                ref self.setTparams(ref w, id, self.c.typeParamNames(id));
                ref self.walk(ref w, self.c.tr.a[id]);
            } else {
                // a struct's own methods: an impl of the struct itself
                ref self.setTparams(ref w, id, self.c.typeParamNames(id));
            }
            let baseNames = w.tpNames;
            let baseDefs = w.tpDefs;
            for fd in self.implFns(id) { ref self.walkFn(ref w, fd, baseNames, baseDefs); }
            w.tpNames = List<str>();
            w.tpDefs = List<Loc>();
        }
        for st in self.declsOf(f, ast.N_ASSERT) { ref self.walk(ref w, st); }
    }

    fn setTparams(ref self, ref Walker w, int decl, view List<str> names) {
        w.tpNames = List<str>();
        w.tpDefs = List<Loc>();
        let at = ref self.nodeLoc(decl);
        let fi = ref self.file(w.file);
        for n in names {
            ref w.tpNames.push(n);
            if fi >= 0 { ref w.tpDefs.push(self.fileList[fi].nameAfter(at, n)); } else { ref w.tpDefs.push(at); }
        }
    }

    fn walkFn(ref self, ref Walker w, int fd, view List<str> implNames, view List<Loc> implDefs) {
        let e = ref self.fnEnt(fd);
        ref self.occ(self.eDef[e], self.c.tr.s[fd], e, -1, true);
        ref self.setTparams(ref w, fd, self.c.typeParamNames(fd));
        var names = implNames.clone();
        var defs = implDefs.clone();
        var k = 0;
        while k < w.tpNames.len() {
            ref names.push(w.tpNames[k]);
            ref defs.push(w.tpDefs[k]);
            k += 1;
        }
        w.tpNames = names;
        w.tpDefs = defs;
        let fi = ref self.file(w.file);
        let at = ref self.nodeLoc(fd);
        var end = noLoc();
        var start = at;
        if fi >= 0 { start = self.fileList[fi].declExtent(at, ref end); }
        let sc = self.scFile.len();
        ref self.scFile.push(w.file);
        ref self.scStart.push(start);
        ref self.scEnd.push(end);
        ref self.scLocals.push(List<int>());
        w.scope = sc;
        let li = self.insts.get(fd);
        var insts = List<int>();
        if li >= 0 { insts = self.instLists[li]; }
        var i = 0;
        while i < self.c.tr.count(fd) {
            let p = self.c.tr.kid(fd, i);
            let pe = ref self.paramEnt(fd, i);
            if insts.len() > 0 && 2 * i + 1 < self.c.fiPTypes[insts[0]].len() && self.c.fiPTypes[insts[0]][2 * i + 1] >= 0 {
                if self.eType[pe] == "" { self.eType[pe] = self.c.typeStr(self.c.fiPTypes[insts[0]][2 * i + 1]); }
            }
            ref self.occ(self.eDef[pe], self.c.tr.s[p], pe, -1, true);
            ref self.scLocals[sc].push(pe);
            ref self.walk(ref w, self.c.tr.a[p]);
            ref self.walk(ref w, self.c.tr.c[p]);
            i += 1;
        }
        ref self.walk(ref w, self.c.tr.a[fd]);
        if insts.len() == 0 { ref self.walk(ref w, self.c.tr.b[fd]); }
        for x in insts {
            w.seen = util.IntMap.new();
            ref self.walk(ref w, self.c.fiBody[x]);
        }
        w.scope = -1;
        w.tpNames = implNames.clone();
        w.tpDefs = implDefs.clone();
    }

    // ---- the walk (Go walks the AST fields by reflection, in declaration
    // order; children are visited here in that order)

    fn walk(ref self, ref Walker w, int n) {
        if n < 0 { return; }
        if w.seen.get(n) >= 0 { return; }
        ref w.seen.put(n, 1);
        ref self.visit(ref w, n);
        let k = self.c.tr.kind[n];
        if k == ast.N_NAME || k == ast.N_SELF || k == ast.N_INT || k == ast.N_FLOAT || k == ast.N_STR || k == ast.N_CHAR || k == ast.N_BOOL ||
            k == ast.N_NULL || k == ast.N_ENUMSHORT || k == ast.N_PWILD || k == ast.N_PNULL || k == ast.N_PINT || k == ast.N_PSTR ||
            k == ast.N_BREAK || k == ast.N_CONTINUE || k == ast.N_GOTO {
            return;
        }
        if k == ast.N_FIELD {
            ref self.walk(ref w, self.c.tr.a[n]);
            return;
        }
        if k == ast.N_INDEX {
            ref self.walk(ref w, self.c.tr.a[n]);
            ref self.walkList(ref w, n);
            return;
        }
        if k == ast.N_CALL {
            ref self.walk(ref w, self.c.tr.a[n]);
            ref self.walkList2(ref w, n);
            ref self.walkList(ref w, n);
            ref self.walk(ref w, self.c.nRecv.get(n));
            for x in self.c.l1(n) { ref self.walk(ref w, x); }
            for x in self.c.l4(n) { ref self.walk(ref w, x); }
            let ck = self.c.nKind[n];
            if ck == checker.CK_CFN || ck == checker.CK_CLOSURE { ref self.walk(ref w, self.c.nRef3.get(n)); }
            return;
        }
        if k == ast.N_NAMEDARG || k == ast.N_REF || k == ast.N_PAREN || k == ast.N_FMT || k == ast.N_TRY || k == ast.N_UNWRAP ||
            k == ast.N_AWAIT || k == ast.N_SPAWN || k == ast.N_EXPRSTMT || k == ast.N_RETURN || k == ast.N_DEFER || k == ast.N_TYPEEXPR ||
            k == ast.N_SIZEOF || k == ast.N_OFFSETOF || k == ast.N_ALIGNOF || k == ast.N_TNULL || k == ast.N_TPTR || k == ast.N_UNSAFE ||
            k == ast.N_PLIT || k == ast.N_TLIST {
            ref self.walk(ref w, self.c.tr.a[n]);
            return;
        }
        if k == ast.N_TYPETEST {
            ref self.walk(ref w, self.c.tr.a[n]);
            ref self.walk(ref w, self.c.tr.b[n]);
            return;
        }
        if k == ast.N_UNARY {
            ref self.walk(ref w, self.c.tr.b[n]);
            return;
        }
        if k == ast.N_BINARY || k == ast.N_ASSIGN {
            ref self.walk(ref w, self.c.tr.b[n]);
            ref self.walk(ref w, self.c.tr.c[n]);
            return;
        }
        if k == ast.N_TERNARY || k == ast.N_IF {
            ref self.walk(ref w, self.c.tr.a[n]);
            ref self.walk(ref w, self.c.tr.b[n]);
            ref self.walk(ref w, self.c.tr.c[n]);
            return;
        }
        if k == ast.N_PRANGE { return; }
        if k == ast.N_RANGE || k == ast.N_TRESULT || k == ast.N_TARRAY || k == ast.N_WHILE || k == ast.N_ASSERT || k == ast.N_REPEATLIT {
            ref self.walk(ref w, self.c.tr.a[n]);
            ref self.walk(ref w, self.c.tr.b[n]);
            return;
        }
        if k == ast.N_LAMBDA {
            var i = 0;
            while i < self.c.tr.count(n) {
                let p = self.c.tr.kid(n, i);
                ref self.walk(ref w, self.c.tr.a[p]);
                ref self.walk(ref w, self.c.tr.c[p]);
                i += 1;
            }
            ref self.walk(ref w, self.c.tr.a[n]);
            return;
        }
        if k == ast.N_STRUCTLIT {
            ref self.walk(ref w, self.c.tr.a[n]);
            var i = 0;
            while i < self.c.tr.count(n) {
                ref self.walk(ref w, self.c.tr.a[self.c.tr.kid(n, i)]);
                i += 1;
            }
            for x in self.c.l1(n) { ref self.walk(ref w, x); }
            return;
        }
        if k == ast.N_TUPLE || k == ast.N_LISTLIT || k == ast.N_INTERP || k == ast.N_TTUPLE || k == ast.N_NEWLIST {
            ref self.walkList(ref w, n);
            return;
        }
        if k == ast.N_BLOCK {
            ref self.walkList(ref w, n);
            ref self.walk(ref w, self.c.tr.a[n]);
            return;
        }
        if k == ast.N_MATCH {
            ref self.walk(ref w, self.c.tr.a[n]);
            var i = 0;
            while i < self.c.tr.count(n) {
                let arm = self.c.tr.kid(n, i);
                ref self.walkList(ref w, arm);
                ref self.walk(ref w, self.c.tr.e.get(arm));
                ref self.walk(ref w, self.c.tr.a[arm]);
                i += 1;
            }
            return;
        }
        if k == ast.N_PNAME { return; }
        if k == ast.N_LET {
            ref self.walk(ref w, self.c.tr.a[n]);
            ref self.walk(ref w, self.c.tr.b[n]);
            return;
        }
        if k == ast.N_FORRANGE || k == ast.N_FORIN {
            // Iters (the first, then the others), ParOpts, Chunk, Reduce, Body
            if k == ast.N_FORRANGE {
                ref self.walk(ref w, self.c.tr.a[n]);
                ref self.walk(ref w, self.c.tr.b[n]);
            } else {
                ref self.walk(ref w, self.c.tr.a[n]);
            }
            ref self.walkList(ref w, n);
            var i = 0;
            while i < self.c.tr.count2(n) {
                let r = self.c.tr.kid2(n, i);
                if self.c.tr.kind[r] == ast.N_FIELDINIT { ref self.walk(ref w, self.c.tr.a[r]); }
                i += 1;
            }
            i = 0;
            while i < self.c.tr.count2(n) {
                let r = self.c.tr.kid2(n, i);
                if self.c.tr.kind[r] == ast.N_REDUCE { ref self.walk(ref w, self.c.tr.b[r]); }
                i += 1;
            }
            if k == ast.N_FORRANGE { ref self.walk(ref w, self.c.tr.c[n]); } else { ref self.walk(ref w, self.c.tr.b[n]); }
            return;
        }
        if k == ast.N_FORITER {
            ref self.walk(ref w, self.c.tr.a[n]);
            return;
        }
        if k == ast.N_TNAME {
            ref self.walkList2(ref w, n);
            return;
        }
        if k == ast.N_TFN {
            var i = 0;
            while i < self.c.tr.count(n) {
                ref self.walk(ref w, self.c.tr.a[self.c.tr.kid(n, i)]);
                i += 1;
            }
            ref self.walk(ref w, self.c.tr.a[n]);
            return;
        }
    }

    fn walkList(ref self, ref Walker w, int n) {
        var i = 0;
        while i < self.c.tr.count(n) {
            ref self.walk(ref w, self.c.tr.kid(n, i));
            i += 1;
        }
    }

    fn walkList2(ref self, ref Walker w, int n) {
        var i = 0;
        while i < self.c.tr.count2(n) {
            ref self.walk(ref w, self.c.tr.kid2(n, i));
            i += 1;
        }
    }

    fn visit(ref self, ref Walker w, int n) {
        let k = self.c.tr.kind[n];
        if k == ast.N_NAME {
            var e = -1;
            let s = self.c.nSym[n];
            let inst = self.c.nInst[n];
            if s >= 0 {
                e = ref self.symEnt(s);
            } else if inst >= 0 {
                e = ref self.fnEnt(self.c.fiDecl[inst]);
            } else {
                e = ref self.lookupGlobal(w, self.c.tr.s[n]);
            }
            if e >= 0 {
                let l = ref self.nodeLoc(n);
                ref self.occ(l, self.c.tr.s[n], e, self.c.nT[n], false);
            }
            return;
        }
        if k == ast.N_SELF {
            let s = self.c.nSym[n];
            if s >= 0 {
                let l = ref self.nodeLoc(n);
                let e = ref self.symEnt(s);
                ref self.occ(l, "self", e, self.c.nT[n], false);
            }
            return;
        }
        if k == ast.N_FIELD {
            let x = self.c.tr.a[n];
            if x >= 0 {
                let xt = self.c.nT[x];
                if xt >= 0 {
                    let key = locKey(ref self.nodeLoc(n));
                    if !self.members.has(key) {
                        ref self.members.put(key, self.memberTypes.len());
                        ref self.memberTypes.push(xt);
                    }
                }
            }
            let e = ref self.memberEnt(n);
            if e >= 0 {
                let l = ref self.afterDot(n);
                ref self.occ(l, self.c.tr.s[n], e, self.c.nT[n], false);
            }
            return;
        }
        if k == ast.N_CALL {
            let fnx = self.c.tr.a[n];
            if fnx < 0 { return; }
            let fk = self.c.tr.kind[fnx];
            if fk == ast.N_FIELD {
                if self.c.nKind[n] == checker.CK_VARIANT && self.c.nRef[n] >= 0 {
                    let l = ref self.afterDot(fnx);
                    let e = ref self.variantEnt(self.c.nRef[n]);
                    ref self.occ(l, self.c.tr.s[fnx], e, -1, false);
                } else if self.c.nInst[n] >= 0 {
                    let l = ref self.afterDot(fnx);
                    let e = ref self.fnEnt(self.c.fiDecl[self.c.nInst[n]]);
                    ref self.occ(l, self.c.tr.s[fnx], e, -1, false);
                }
            } else if fk == ast.N_NAME {
                if self.c.nSym[fnx] < 0 && self.c.nInst[n] >= 0 {
                    let l = ref self.nodeLoc(fnx);
                    let e = ref self.fnEnt(self.c.fiDecl[self.c.nInst[n]]);
                    ref self.occ(l, self.c.tr.s[fnx], e, -1, false);
                } else if self.c.nSym[fnx] < 0 {
                    let e = ref self.lookupGlobal(w, self.c.tr.s[fnx]);
                    if e >= 0 {
                        let l = ref self.nodeLoc(fnx);
                        ref self.occ(l, self.c.tr.s[fnx], e, -1, false);
                    }
                }
            }
            return;
        }
        if k == ast.N_STRUCTLIT {
            let st = self.c.nRef[n];
            if st < 0 || self.c.ty.kind[st] != types.T_STRUCT { return; }
            var i = 0;
            while i < self.c.tr.count(n) {
                let fi = self.c.tr.kid(n, i);
                i += 1;
                let f = self.c.ty.field(st, self.c.tr.s[fi]);
                if f >= 0 {
                    let l = ref self.nodeLoc(fi);
                    let e = ref self.fieldEnt(st, f);
                    ref self.occ(l, self.c.tr.s[fi], e, self.c.ty.fType[f], false);
                }
            }
            return;
        }
        if k == ast.N_LET {
            let s = self.c.nSym[n];
            if self.c.tr.f[n] != 1 && s >= 0 {
                let e = ref self.local(w, s, n);
                if self.c.tr.a[n] < 0 && e >= 0 && self.c.syType[s] >= 0 && self.eDef[e].file != "" {
                    let tt = self.typeText(self.c.syType[s]);
                    if tt != "" && tt != "void" { ref self.addHint(self.eDef[e], "{tt} "); }
                }
            }
            if self.c.tr.f[n] == 1 {
                for s2 in self.c.l1(n) {
                    if s2 < 0 { continue; }
                    let e = ref self.local(w, s2, n);
                    if e >= 0 && self.c.syType[s2] >= 0 && self.eDef[e].file != "" {
                        let tt = self.typeText(self.c.syType[s2]);
                        if tt != "" && tt != "void" { ref self.addHint(self.eDef[e], "{tt} "); }
                    }
                }
            }
            return;
        }
        if k == ast.N_FORRANGE || k == ast.N_FORIN {
            if self.c.nSym2.get(n) >= 0 { ref self.local(w, self.c.nSym2.get(n), n); }
            if self.c.nSym[n] >= 0 { ref self.local(w, self.c.nSym[n], n); }
            var i = 0;
            while i < self.c.tr.count(n) {
                let it = self.c.tr.kid(n, i);
                if self.c.nSym[it] >= 0 { ref self.local(w, self.c.nSym[it], n); }
                i += 1;
            }
            i = 0;
            while i < self.c.tr.count2(n) {
                let r = self.c.tr.kid2(n, i);
                if self.c.tr.kind[r] == ast.N_REDUCE && self.c.nSym[r] >= 0 { ref self.local(w, self.c.nSym[r], n); }
                i += 1;
            }
            return;
        }
        if k == ast.N_LAMBDA {
            var i = 0;
            while i < self.c.tr.count(n) {
                let p = self.c.tr.kid(n, i);
                if self.c.nSym[p] >= 0 { ref self.local(w, self.c.nSym[p], p); }
                i += 1;
            }
            return;
        }
        if k == ast.N_PNAME {
            let name = lastName(self.c.tr.s[n]);
            if self.c.nRef[n] >= 0 {
                let l = ref self.nameLocN(n, name);
                let e = ref self.variantEnt(self.c.nRef[n]);
                ref self.occ(l, name, e, -1, false);
            }
            for s in self.c.l1(n) {
                if s >= 0 { ref self.local(w, s, n); }
            }
            if self.c.nSym2.get(n) >= 0 { ref self.local(w, self.c.nSym2.get(n), n); }
            return;
        }
        if k == ast.N_ENUMSHORT {
            if self.c.nRef[n] >= 0 {
                let l = ref self.nameLocN(n, self.c.tr.s[n]);
                let e = ref self.variantEnt(self.c.nRef[n]);
                ref self.occ(l, self.c.tr.s[n], e, -1, false);
            }
            return;
        }
        if k == ast.N_TNAME || k == ast.N_TLIST {
            ref self.tyName(w, n);
            return;
        }
    }

    // local records the declaring occurrence of a local symbol. at is the
    // node of the declaring construct, for symbols the checker made
    // without a position (lambda parameters, loop indices).
    fn local(ref self, view Walker w, int s, int at) : int {
        if self.c.syName[s] == "_" { return -1; }
        if self.symPosOf(s) < 0 && at >= 0 { ref self.symPos.put(s, at); }
        let e = ref self.symEnt(s);
        if e < 0 || self.eDef[e].file == "" { return e; }
        ref self.occ(self.eDef[e], self.c.syName[s], e, self.c.syType[s], true);
        if w.scope >= 0 {
            for x in self.scLocals[w.scope] {
                if x == e { return e; }
            }
            ref self.scLocals[w.scope].push(e);
        }
        e
    }

    // symPosOf is a symbol's position node (-1 for none).
    fn symPosOf(view self, int s) : int {
        let p = self.c.syPos[s];
        if p >= 0 { return p; }
        self.symPos.get(s)
    }

    fn lookupGlobal(ref self, view Walker w, view str name) : int {
        if w.mod < 0 || self.c.mScope[w.mod] < 0 { return -1; }
        var s = self.c.lookupIn(self.c.mScope[w.mod], name);
        if s < 0 { s = self.c.importedType(w.mod, name); }
        if s < 0 || self.c.syKind[s] == checker.S_VAR { return -1; }
        ref self.symEnt(s)
    }

    fn tyName(ref self, view Walker w, int t) {
        let name = self.c.tnName(t);
        let mod = self.c.tnMod(t);
        if name == "_error" || name == "Self" || w.mod < 0 { return; }
        if mod != "" {
            let ms = self.c.lookupIn(self.c.mScope[w.mod], mod);
            if ms < 0 { return; }
            let l = ref self.nodeLoc(t);
            let me = ref self.symEnt(ms);
            ref self.occ(l, mod, me, -1, false);
            let nl = ref self.nameLoc(mkLoc(l.file, l.line, l.col + mod.len()), name);
            if self.c.syKind[ms] == checker.S_MODULE {
                let s = self.c.scopeGet(self.c.mScope[self.c.syMod[ms]], name);
                if s >= 0 {
                    let e = ref self.symEnt(s);
                    ref self.occ(nl, name, e, -1, false);
                }
            } else if self.c.syKind[ms] == checker.S_CMOD {
                let key = "{ECSYM}|{name}";
                var e = self.ents.get(key);
                if e < 0 {
                    e = ref self.newEnt(key, ECSYM, name, noLoc());
                    self.eSig[e] = "C type {mod}.{name}";
                    self.eParent[e] = mod;
                    self.eTypeKind[e] = "type";
                }
                ref self.occ(nl, name, e, -1, false);
            }
            return;
        }
        var i = w.tpNames.len() - 1;
        while i >= 0 {
            if w.tpNames[i] == name {
                let def = w.tpDefs[i];
                var e = self.ents.get(entKeyFor(ETYPEPARAM, name, def));
                if e < 0 {
                    e = ref self.newEnt(entKeyFor(ETYPEPARAM, name, def), ETYPEPARAM, name, def);
                    self.eSig[e] = "type parameter {name}";
                }
                ref self.occ(def, name, e, -1, true);
                let l = ref self.nodeLoc(t);
                ref self.occ(l, name, e, -1, false);
                return;
            }
            i -= 1;
        }
        var s = self.c.lookupIn(self.c.mScope[w.mod], name);
        if s < 0 { s = self.c.importedType(w.mod, name); }
        if s >= 0 && self.c.syKind[s] == checker.S_TYPE {
            let l = ref self.nodeLoc(t);
            let e = ref self.symEnt(s);
            ref self.occ(l, name, e, -1, false);
        }
    }

    // afterDot returns the location of the name following the '.' or '?.'
    // token at the member node's position.
    fn afterDot(ref self, int m) : Loc {
        let p = ref self.nodeLoc(m);
        let f = ref self.file(p.file);
        if f < 0 { return p; }
        let i = self.fileList[f].tokenAt(p);
        if i < 0 || i + 1 >= self.fileList[f].tKind.len() { return p; }
        let s = self.fileList[f].tS[i];
        if s != "." && s != "?." { return p; }
        self.fileList[f].tokLoc(i + 1)
    }

    fn occ(ref self, view Loc l, view str name, int e, int t, bool def) {
        if e < 0 || l.file == "" { return; }
        let f = ref self.file(l.file);
        if f < 0 || !self.fileList[f].user { return; }
        // only positions that really spell the name (desugared nodes may
        // carry the position of the construct they came from)
        let off = self.fileList[f].offset(l.line, l.col);
        let src = self.fileList[f].src;
        if off < 0 || off + name.len() > src.len() || src.sub(off, off + name.len()) != name { return; }
        let end = off + name.len();
        if end < src.len() && isIdentByte(int(src.byteAt(end))) { return; }
        if off > 0 && isIdentByte(int(src.byteAt(off - 1))) { return; }
        let key = locKey(l);
        let old = self.occs.get(key);
        if old >= 0 {
            if self.oType[old] == "" {
                self.oType[old] = self.typeText(t);
                if self.oType[old] != "" { self.oTypeId[old] = t; }
            }
            if def { self.oDef[old] = true; }
            return;
        }
        ref self.occs.put(key, self.oLoc.len());
        ref self.oLoc.push(mkLoc(l.file, l.line, l.col));
        ref self.oLen.push(name.len());
        ref self.oEnt.push(e);
        let tt = self.typeText(t);
        ref self.oType.push(tt);
        ref self.oTypeId.push(if tt == "" { -1 } else { t });
        ref self.oDef.push(def);
    }

    // typeDecls adds to out the entities of the declared types (structs,
    // enums, type declarations) type t is made of, outermost first:
    // List<Event>? gives List, then Event.
    fn typeDecls(ref self, int t, ref List<int> out, int depth) {
        if t < 0 || t >= self.c.ty.kind.len() || depth > 8 { return; }
        let k = self.c.ty.kind[t];
        var d = -1;
        if k == types.T_STRUCT {
            d = self.c.ty.sDecl[self.c.ty.info[t]];
        } else if k == types.T_ENUM {
            d = self.c.ty.eDecl[self.c.ty.info[t]];
        } else if k == types.T_RANGED || k == types.T_DISTINCT {
            d = self.c.ty.rDecl[self.c.ty.info[t]];
        }
        if d >= 0 && d < self.c.tr.kind.len() {
            let e = ref self.declEnt(d);
            if e >= 0 && !out.contains(e) { ref out.push(e); }
        }
        if k == types.T_NULLABLE || k == types.T_ARRAY || k == types.T_PTR {
            ref self.typeDecls(self.c.ty.elem[t], ref out, depth + 1);
        } else if k == types.T_STRUCT || k == types.T_ENUM || k == types.T_TUPLE {
            // type arguments, tuple elements
            var i = 0;
            while i < self.c.ty.listLen(t) {
                ref self.typeDecls(self.c.ty.listAt(t, i), ref out, depth + 1);
                i += 1;
            }
        }
    }

    fn addHint(ref self, view Loc at, str label) {
        for h in self.hAt {
            if locEq(h, at) { return; }
        }
        ref self.hAt.push(mkLoc(at.file, at.line, at.col));
        ref self.hLabel.push(label);
    }

    fn typeText(view self, int t) : str {
        if t < 0 { return ""; }
        let k = self.c.ty.kind[t];
        if k == types.T_TYPEVAL || k == types.T_MODULE || k == types.T_CMOD || k == types.T_INTRMOD { return ""; }
        self.c.typeStr(t)
    }

    // ---------------------------------------------------------------- entities

    fn newEnt(ref self, str key, int k, str name, view Loc def) : int {
        let e = self.eKind.len();
        ref self.ents.put(key, e);
        ref self.eKey.push(key);
        ref self.eKind.push(k);
        ref self.eName.push(name);
        ref self.eDef.push(mkLoc(def.file, def.line, def.col));
        ref self.eSig.push("");
        ref self.eDoc.push("");
        ref self.eType.push("");
        ref self.eParent.push("");
        ref self.eTypeKind.push("");
        ref self.eMutable.push(false);
        ref self.eStd.push(def.file.startsWith("std/"));
        ref self.eFn.push(-1);
        ref self.eModule.push("");
        e
    }

    // setModule records the module that declares d as entity e's.
    fn setModule(ref self, int e, int d) {
        let m = self.c.modOf(d);
        if m >= 0 { self.eModule[e] = "{self.c.mName[m]}"; }
    }

    fn nameLoc(ref self, view Loc p, view str name) : Loc {
        let f = ref self.file(p.file);
        if f >= 0 { return self.fileList[f].nameAfter(p, name); }
        mkLoc(p.file, p.line, p.col)
    }

    fn nameLocN(ref self, int n, view str name) : Loc {
        let p = ref self.nodeLoc(n);
        ref self.nameLoc(p, name)
    }

    fn symEnt(ref self, int s0) : int {
        var s = s0;
        while self.c.syNarrowOf[s] >= 0 { s = self.c.syNarrowOf[s]; }
        let k = self.c.syKind[s];
        if k == checker.S_VAR {
            if self.c.syIsSelf[s] {
                let tt = self.typeText(self.c.syType[s]);
                let key = "{EPARAM}|self:{tt}";
                let have = self.ents.get(key);
                if have >= 0 { return have; }
                let e = ref self.newEnt(key, EPARAM, "self", noLoc());
                self.eType[e] = tt;
                self.eSig[e] = "{trimSpace("{types.modePrefix(self.c.syMode[s])}self")} : {tt}";
                self.eMutable[e] = self.c.syMode[s] == ast.M_REF;
                return e;
            }
            var def = noLoc();
            let sp = self.symPosOf(s);
            if sp >= 0 {
                let pl = ref self.nodeLoc(sp);
                if pl.file != "" { def = ref self.nameLoc(pl, self.c.syName[s]); }
            }
            var kind = EVAR;
            if self.c.syIsParam[s] { kind = EPARAM; }
            if def.file == "" {
                let key = "{kind}|{self.c.syName[s]}#{s}";
                let have = self.ents.get(key);
                if have >= 0 { return have; }
                let e = ref self.newEnt(key, kind, self.c.syName[s], def);
                ref self.fillVar(e, s);
                return e;
            }
            let key = locKey(def);
            let have = self.ents.get(key);
            if have >= 0 { return have; }
            let e = ref self.newEnt(key, kind, self.c.syName[s], def);
            ref self.fillVar(e, s);
            return e;
        }
        if k == checker.S_CONST {
            if self.c.syConstDecl[s] >= 0 { return ref self.constEnt(self.c.syConstDecl[s]); }
            let key = "{ECONST}|{self.c.syName[s]}";
            let have = self.ents.get(key);
            if have >= 0 { return have; }
            let e = ref self.newEnt(key, ECONST, self.c.syName[s], noLoc());
            self.eType[e] = self.typeText(self.c.syType[s]);
            self.eSig[e] = "const {self.c.syName[s]}";
            return e;
        }
        if k == checker.S_FUNC {
            if self.c.syFn[s] >= 0 { return ref self.fnEnt(self.c.syFn[s]); }
            return -1;
        }
        if k == checker.S_TYPE {
            if self.c.syTypeDecl[s] >= 0 { return ref self.declEnt(self.c.syTypeDecl[s]); }
            let key = "{ETYPE}|{self.c.syName[s]}";
            let have = self.ents.get(key);
            if have >= 0 { return have; }
            let e = ref self.newEnt(key, ETYPE, self.c.syName[s], noLoc());
            self.eTypeKind[e] = "prim";
            self.eSig[e] = "type {self.c.syName[s]}";
            let tv = self.c.syTypeVal[s];
            if tv >= 0 && self.c.typeStr(tv) != self.c.syName[s] { self.eSig[e] = "{self.eSig[e]} = {self.c.typeStr(tv)}"; }
            return e;
        }
        if k == checker.S_MODULE {
            if self.c.syMod[s] >= 0 { return ref self.modEnt(self.c.syMod[s]); }
            return -1;
        }
        if k == checker.S_CMOD {
            var def = noLoc();
            let sp = self.symPosOf(s);
            if sp >= 0 {
                let pl = ref self.nodeLoc(sp);
                if pl.file != "" { def = ref self.nameLoc(pl, self.c.syName[s]); }
            }
            let key = entKeyFor(EMODULE, self.c.syName[s], def);
            let have = self.ents.get(key);
            if have >= 0 { return have; }
            let e = ref self.newEnt(key, EMODULE, self.c.syName[s], def);
            self.eTypeKind[e] = "c";
            let cm = self.c.syCMod[s];
            if cm >= 0 { self.eSig[e] = "import c {checker.quote(self.c.cst.mods[cm].header)} as {self.c.syName[s]}"; }
            return e;
        }
        if k == checker.S_BUILTIN {
            let key = "{EMODULE}|{self.c.syName[s]}";
            let have = self.ents.get(key);
            if have >= 0 { return have; }
            let e = ref self.newEnt(key, EMODULE, self.c.syName[s], noLoc());
            self.eSig[e] = "builtin module {self.c.syName[s]}";
            return e;
        }
        -1
    }

    fn fillVar(ref self, int e, int s) {
        let tt = self.typeText(self.c.syType[s]);
        self.eType[e] = tt;
        self.eMutable[e] = self.c.syMutable[s];
        let name = self.c.syName[s];
        if self.c.syIsParam[s] {
            self.eSig[e] = "{types.modePrefix(self.c.syMode[s])}{tt} {name}";
        } else if self.c.syBinding[s] {
            self.eSig[e] = "{tt} {name}";
        } else if self.c.syMutable[s] {
            self.eSig[e] = "var {tt} {name}";
        } else {
            self.eSig[e] = "let {tt} {name}";
        }
    }

    fn modEnt(ref self, int m) : int {
        var def = noLoc();
        if self.c.mFiles[m].len() > 0 { def = mkLoc(self.astPath(self.c.mFiles[m][0]), 1, 1); }
        let key = "module:{self.c.mName[m]}";
        let have = self.ents.get(key);
        if have >= 0 { return have; }
        let e = ref self.newEnt(key, EMODULE, self.c.mName[m], def);
        self.eStd[e] = self.c.mIsStd[m];
        self.eSig[e] = "import {self.c.mName[m]}";
        if self.c.mIsStd[m] { self.eSig[e] = "std module {self.c.mName[m]}"; }
        if self.c.mFiles[m].len() > 0 {
            let f = ref self.file(self.astPath(self.c.mFiles[m][0]));
            if f >= 0 { self.eDoc[e] = docAt(self.fileList[f], 1, true); }
        }
        e
    }

    fn fnEnt(ref self, int fd) : int {
        var k = EFUNC;
        let im = self.c.fnImpl.get(fd);
        if im >= 0 { k = EMETHOD; }
        let name = self.c.tr.s[fd];
        let def = ref self.nameLocN(fd, name);
        let key = entKeyFor(k, name, def);
        let have = self.ents.get(key);
        if have >= 0 { return have; }
        let e = ref self.newEnt(key, k, name, def);
        self.eFn[e] = fd;
        ref self.setModule(e, fd);
        let p = ref self.nodeLoc(fd);
        let f = ref self.file(p.file);
        if f < 0 {
            self.eSig[e] = "fn {name}";
            return e;
        }
        var stops = List<str>();
        ref stops.push("->");
        ref stops.push(";");
        ref stops.push("\{");
        self.eSig[e] = trimSuffix(collapse(self.fileList[f].textUntil(self.fileList[f].declStart(def), stops)), " unsafe");
        if im >= 0 { self.eParent[e] = collapse(self.implTargetText(im)); }
        self.eDoc[e] = ref self.docFor(f, p, self.attrsOf(fd));
        e
    }

    // implTargetText is TypeExprString of an impl's target (a struct's
    // own methods: the struct with its type parameters).
    fn implTargetText(view self, int im) : str {
        if self.c.tr.kind[im] == ast.N_STRUCT {
            let tps = self.c.typeParamNames(im);
            if tps.len() == 0 { return "{self.c.tr.s[im]}"; }
            return "{self.c.tr.s[im]}<{joinStrs(tps, ", ")}>";
        }
        typeExprString(self.c, self.c.tr.a[im])
    }

    // attrsOf lists a declaration's attribute nodes.
    fn attrsOf(view self, int d) : List<int> {
        var out = List<int>();
        var i = 0;
        while i < self.c.tr.count2(d) {
            ref out.push(self.c.tr.kid2(d, i));
            i += 1;
        }
        out
    }

    fn paramEnt(ref self, int fd, int i) : int {
        let p = self.c.tr.kid(fd, i);
        let name = self.c.tr.s[p];
        let def = ref self.nameLocN(p, name);
        let key = entKeyFor(EPARAM, name, def);
        let have = self.ents.get(key);
        if have >= 0 { return have; }
        let e = ref self.newEnt(key, EPARAM, name, def);
        self.eMutable[e] = self.c.tr.b[p] == ast.M_REF;
        let pl = ref self.nodeLoc(p);
        let f = ref self.file(pl.file);
        if f >= 0 { self.eSig[e] = "{types.modePrefix(self.c.tr.b[p])}{collapse(typeExprString(self.c, self.c.tr.a[p]))} {name}"; }
        e
    }

    fn constEnt(ref self, int cd) : int {
        let name = self.c.tr.s[cd];
        let def = ref self.nameLocN(cd, name);
        let key = entKeyFor(ECONST, name, def);
        let have = self.ents.get(key);
        if have >= 0 { return have; }
        let e = ref self.newEnt(key, ECONST, name, def);
        ref self.setModule(e, cd);
        let p = ref self.nodeLoc(cd);
        let f = ref self.file(p.file);
        if f >= 0 {
            var stops = List<str>();
            ref stops.push(";");
            self.eSig[e] = collapse(self.fileList[f].textUntil(self.fileList[f].declStart(def), stops));
            self.eDoc[e] = ref self.docFor(f, p, List<int>());
        }
        let m = self.c.modOf(cd);
        if m >= 0 {
            let s = self.c.scopeGet(self.c.mScope[m], name);
            if s >= 0 && self.c.syType[s] >= 0 { self.eType[e] = self.typeText(self.c.syType[s]); }
        }
        e
    }

    // declEnt returns the entity of a struct, enum or type declaration.
    fn declEnt(ref self, int d) : int {
        let dk = self.c.tr.kind[d];
        var kind = "";
        var attrs = List<int>();
        if dk == ast.N_STRUCT {
            kind = "struct";
            attrs = self.attrsOf(d);
        } else if dk == ast.N_ENUM {
            kind = "enum";
        } else if dk == ast.N_TYPEDECL {
            kind = "type";
            if self.c.tr.f[d] == 1 { kind = "distinct"; }
        } else {
            return -1;
        }
        let name = self.c.tr.s[d];
        let def = ref self.nameLocN(d, name);
        let key = entKeyFor(ETYPE, name, def);
        let have = self.ents.get(key);
        if have >= 0 { return have; }
        let e = ref self.newEnt(key, ETYPE, name, def);
        self.eTypeKind[e] = kind;
        ref self.setModule(e, d);
        let p = ref self.nodeLoc(d);
        let f = ref self.file(p.file);
        if f < 0 {
            self.eSig[e] = "{kind} {name}";
            return e;
        }
        let start = self.fileList[f].declStart(def);
        if kind == "struct" || kind == "enum" {
            let full = self.fileList[f].textBlock(start);
            if countNL(full) <= 24 {
                self.eSig[e] = dedent(full);
            } else {
                var stops = List<str>();
                ref stops.push("\{");
                self.eSig[e] = "{collapse(self.fileList[f].textUntil(start, stops))} \{ … }";
            }
        } else {
            var stops = List<str>();
            ref stops.push(";");
            self.eSig[e] = collapse(self.fileList[f].textUntil(start, stops));
        }
        self.eDoc[e] = ref self.docFor(f, start, attrs);
        e
    }

    fn fieldDeclEnt(ref self, int sd, int fd) : int {
        let name = self.c.tr.s[fd];
        let def = ref self.nameLocN(fd, name);
        let key = entKeyFor(EFIELD, name, def);
        let have = self.ents.get(key);
        if have >= 0 { return have; }
        let e = ref self.newEnt(key, EFIELD, name, def);
        self.eParent[e] = self.c.tr.s[sd];
        let p = ref self.nodeLoc(fd);
        let f = ref self.file(p.file);
        if f >= 0 {
            self.eSig[e] = "{collapse(typeExprString(self.c, self.c.tr.a[fd]))} {name}";
            self.eDoc[e] = ref self.docFor(f, p, List<int>());
        }
        e
    }

    fn fieldEnt(ref self, int owner, int f) : int {
        let name = self.c.ty.fName[f];
        let fp = self.c.ty.fPos[f];
        var floc = noLoc();
        if fp >= 0 { floc = ref self.nodeLoc(fp); }
        if floc.file == "" {
            let key = "{EFIELD}|{self.typeText(owner)}.{name}";
            let have = self.ents.get(key);
            if have >= 0 { return have; }
            let e = ref self.newEnt(key, EFIELD, name, noLoc());
            self.eType[e] = self.typeText(self.c.ty.fType[f]);
            self.eParent[e] = self.typeText(owner);
            self.eSig[e] = "{self.eType[e]} {name}";
            return e;
        }
        let def = ref self.nameLoc(floc, name);
        let key = entKeyFor(EFIELD, name, def);
        let have = self.ents.get(key);
        if have >= 0 {
            // made from the declaration (fieldDeclEnt), which has no type:
            // the same whichever the index met first
            if self.eType[have] == "" { self.eType[have] = self.typeText(self.c.ty.fType[f]); }
            return have;
        }
        let e = ref self.newEnt(key, EFIELD, name, def);
        self.eType[e] = self.typeText(self.c.ty.fType[f]);
        self.eParent[e] = trimSuffix(self.typeText(owner), "?");
        self.eSig[e] = "{self.eType[e]} {name}";
        let sf = ref self.file(floc.file);
        if sf >= 0 { self.eDoc[e] = ref self.docFor(sf, floc, List<int>()); }
        e
    }

    fn variantDeclEnt(ref self, int ed, int vd) : int {
        let name = self.c.tr.s[vd];
        let def = ref self.nameLocN(vd, name);
        let key = entKeyFor(EVARIANT, name, def);
        let have = self.ents.get(key);
        if have >= 0 { return have; }
        let e = ref self.newEnt(key, EVARIANT, name, def);
        self.eParent[e] = self.c.tr.s[ed];
        let p = ref self.nodeLoc(vd);
        let f = ref self.file(p.file);
        if f >= 0 {
            var stops = List<str>();
            ref stops.push(",");
            ref stops.push("}");
            self.eSig[e] = "{self.c.tr.s[ed]}.{collapse(self.fileList[f].textUntil(p, stops))}";
            self.eDoc[e] = ref self.docFor(f, p, List<int>());
        }
        e
    }

    fn variantEnt(ref self, int v) : int {
        let en = self.c.ty.vEnum[v];
        if en >= 0 {
            let ed = self.c.ty.eDecl[self.c.ty.info[en]];
            if ed >= 0 {
                var i = 0;
                while i < self.c.tr.count(ed) {
                    let vd = self.c.tr.kid(ed, i);
                    if self.c.tr.s[vd] == self.c.ty.vName[v] { return ref self.variantDeclEnt(ed, vd); }
                    i += 1;
                }
            }
        }
        let key = "{EVARIANT}|{self.c.ty.vName[v]}";
        let have = self.ents.get(key);
        if have >= 0 { return have; }
        ref self.newEnt(key, EVARIANT, self.c.ty.vName[v], noLoc())
    }

    fn memberEnt(ref self, int m) : int {
        var owner = -1;
        let x = self.c.tr.a[m];
        if x >= 0 { owner = self.c.nT[x]; }
        let mk = self.c.nKind[m];
        let name = self.c.tr.s[m];
        if mk == checker.MK_FIELD || mk == checker.MK_RCFIELD {
            if self.c.nRef[m] >= 0 { return ref self.fieldEnt(owner, self.c.nRef[m]); }
        } else if mk == checker.MK_CFIELD {
            let f = self.c.nRef[m];
            if f >= 0 {
                let key = "{ECSYM}|{self.typeText(owner)}.{name}";
                let have = self.ents.get(key);
                if have >= 0 { return have; }
                let e = ref self.newEnt(key, ECSYM, name, noLoc());
                self.eType[e] = self.typeText(self.c.ty.fType[f]);
                self.eParent[e] = self.typeText(owner);
                self.eSig[e] = "{self.eType[e]} {name}";
                return e;
            }
        } else if mk == checker.MK_METHOD || mk == checker.MK_PROP || mk == checker.MK_STATIC {
            if self.c.nInst[m] >= 0 { return ref self.fnEnt(self.c.fiDecl[self.c.nInst[m]]); }
        } else if mk == checker.MK_MODULE {
            if self.c.nSym[m] >= 0 { return ref self.symEnt(self.c.nSym[m]); }
        } else if mk == checker.MK_VARIANT {
            if self.c.nRef[m] >= 0 { return ref self.variantEnt(self.c.nRef[m]); }
        } else if mk == checker.MK_CMEMBER {
            let cs = self.c.nRef3.get(m);
            if cs >= 0 {
                let key = "{ECSYM}|{self.typeText(owner)}.{self.c.cst.sName[cs]}";
                let have = self.ents.get(key);
                if have >= 0 { return have; }
                let e = ref self.newEnt(key, ECSYM, self.c.cst.sName[cs], noLoc());
                self.eParent[e] = trimPrefix(self.typeText(owner), "C module ");
                self.eTypeKind[e] = self.c.cst.sKind[cs];
                self.eSig[e] = self.cSig(cs);
                if self.c.cst.sType[cs] >= 0 { self.eType[e] = self.typeText(self.c.cst.sType[cs]); }
                return e;
            }
        } else if mk == checker.MK_SWIZZLE || mk == checker.MK_TUPLEFIELD || mk == checker.MK_BUILTIN {
            let key = "{EBUILTIN}|{self.typeText(owner)}.{name}";
            let have = self.ents.get(key);
            if have >= 0 { return have; }
            let e = ref self.newEnt(key, EBUILTIN, name, noLoc());
            self.eParent[e] = self.typeText(owner);
            self.eType[e] = self.typeText(self.c.nT[m]);
            self.eSig[e] = "{self.eType[e]} {name}";
            return e;
        }
        -1
    }

    fn cSig(view self, int cs) : str {
        let kind = self.c.cst.sKind[cs];
        let name = self.c.cst.sName[cs];
        if kind == "func" {
            var ps = List<str>();
            for p in self.c.cst.sParams[cs] { ref ps.push(self.typeText(p)); }
            if self.c.cst.sVariadic[cs] { ref ps.push("..."); }
            var ret = "";
            let r = self.c.cst.sRet[cs];
            if r >= 0 && r != types.K_VOID { ret = " : {self.typeText(r)}"; }
            return "extern c fn {name}({joinStrs(ps, ", ")}){ret}";
        }
        if self.c.cst.sType[cs] >= 0 { return "C {kind} {self.typeText(self.c.cst.sType[cs])} {name}"; }
        "C {kind} {name}"
    }

    fn docFor(ref self, int f, view Loc p, view List<int> attrs) : str {
        var line = p.line;
        for at in attrs {
            let al = ref self.nodeLoc(at);
            if al.file == p.file && al.line < line { line = al.line; }
        }
        // attributes on lines of their own
        while line > 1 && trimSpace(self.fileList[f].lineText(line - 1)).startsWith("@") { line -= 1; }
        docAt(self.fileList[f], line, false)
    }
}

// entKeyFor is Go's ent key: the definition's location, or kind|name for
// an entity without one.
fn entKeyFor(int k, view str name, view Loc def) : str {
    if def.file != "" { return locKey(def); }
    "{k}|{name}"
}

// userMods lists the program's own modules, by name.
fn userMods(view checker.Checker c) : List<int> {
    var names = List<str>();
    var ids = List<int>();
    var i = 0;
    while i <= c.mods.mask {
        if c.mods.used[i] && c.mods.keys[i].startsWith("main:") {
            ref names.push(c.mName[c.mods.vals[i]]);
            ref ids.push(c.mods.vals[i]);
        }
        i += 1;
    }
    // sort by name
    var a = 1;
    while a < ids.len() {
        var b = a;
        while b > 0 && strLess(names[b], names[b - 1]) {
            let tn = names[b - 1];
            names[b - 1] = names[b];
            names[b] = tn;
            let ti = ids[b - 1];
            ids[b - 1] = ids[b];
            ids[b] = ti;
            b -= 1;
        }
        a += 1;
    }
    ids
}

fn lastName(view str s) : str {
    let dot = util.lastByte(s, 46);
    if dot < 0 { return "{s}"; }
    s.sub(dot + 1, s.len())
}

// ---------------------------------------------------------------- source text helpers

// typeExprString prints a type as written in Bismuth source.
fn typeExprString(view checker.Checker c, int te) : str { typeExprText(c.tr, te) }

fn typeExprText(view ast.Ast tr, int te) : str {
    if te < 0 { return ""; }
    let k = tr.kind[te];
    if k == ast.N_TNAME || k == ast.N_TLIST {
        var mod = "";
        var s = "List";
        var args = List<int>();
        if k == ast.N_TNAME {
            let full = tr.s[te];
            let dot = util.lastByte(full, 46);
            if dot < 0 { s = "{full}"; } else {
                mod = full.sub(0, dot);
                s = full.sub(dot + 1, full.len());
            }
            var i = 0;
            while i < tr.count2(te) {
                ref args.push(tr.kid2(te, i));
                i += 1;
            }
        } else {
            ref args.push(tr.a[te]);
        }
        if s == "Self" { s = "self"; }
        if mod != "" { s = "{mod}.{s}"; }
        if args.len() > 0 {
            var as = List<str>();
            for x in args { ref as.push(typeExprText(tr, x)); }
            s = "{s}<{joinStrs(as, ", ")}>";
        }
        return s;
    }
    if k == ast.N_TNULL { return "{typeExprText(tr, tr.a[te])}?"; }
    if k == ast.N_TRESULT { return "{typeExprText(tr, tr.a[te])} ! {typeExprText(tr, tr.b[te])}"; }
    if k == ast.N_TPTR { return "*{typeExprText(tr, tr.a[te])}"; }
    if k == ast.N_TTUPLE {
        var es = List<str>();
        var i = 0;
        while i < tr.count(te) {
            ref es.push(typeExprText(tr, tr.kid(te, i)));
            i += 1;
        }
        return "({joinStrs(es, ", ")})";
    }
    if k == ast.N_TARRAY {
        var n = "_";
        let x = tr.a[te];
        if x >= 0 && tr.kind[x] == ast.N_INT { n = tr.s2.get(x); }
        if x >= 0 && tr.kind[x] == ast.N_NAME { n = tr.s[x]; }
        return "[{n}]{typeExprText(tr, tr.b[te])}";
    }
    if k == ast.N_TFN {
        var ps = List<str>();
        var i = 0;
        while i < tr.count(te) {
            let p = tr.kid(te, i);
            ref ps.push("{types.modePrefix(tr.b[p])}{typeExprText(tr, tr.a[p])}");
            i += 1;
        }
        if tr.f[te] & ast.FT_VARIADIC != 0 { ref ps.push("..."); }
        var s = "fn({joinStrs(ps, ", ")})";
        if tr.f[te] & ast.FT_COM != 0 {
            s = "extern com {s}";
        } else if tr.f[te] & ast.FT_C != 0 {
            s = "extern c {s}";
        }
        if tr.a[te] >= 0 { s = "{s} : {typeExprText(tr, tr.a[te])}"; }
        return s;
    }
    ""
}

// docAt collects the // comment lines directly above line (or, with top,
// at the top of the file).
fn docAt(view SrcFile f, int line, bool top) : str {
    var out = List<str>();
    if top {
        var n = 1;
        while n <= f.lineCount() {
            let t = trimSpace(f.lineText(n));
            if !t.startsWith("//") { break; }
            ref out.push(commentText(t));
            n += 1;
        }
        return trimSpace(joinStrs(out, "\n"));
    }
    var n = line - 1;
    while n >= 1 {
        let t = trimSpace(f.lineText(n));
        if !t.startsWith("//") { break; }
        ref out.insert(0, commentText(t));
        n -= 1;
    }
    trimSpace(joinStrs(out, "\n"))
}

fn commentText(view str t0) : str {
    var i = 0;
    while i < t0.len() && t0.byteAt(i) == 47 { i += 1; }
    var t = t0.sub(i, t0.len());
    if t.startsWith(" ") { t = t.sub(1, t.len()); }
    t
}

// collapse is strings.Join(strings.Fields(s), " ").
fn collapse(view str s) : str {
    var b = StrBuf.new();
    var i = 0;
    let n = s.len();
    var first = true;
    while i < n {
        while i < n && isGoSpace(int(s.byteAt(i))) { i += 1; }
        if i >= n { break; }
        var j = i;
        while j < n && !isGoSpace(int(s.byteAt(j))) { j += 1; }
        if !first { ref b.writeByte(32); }
        ref b.write(s.sub(i, j));
        first = false;
        i = j;
    }
    b.str()
}

fn dedent(view str s) : str {
    var lines = splitNL(s);
    if lines.len() < 2 { return "{s}"; }
    // the closing brace sets the base indentation
    let last = lines[lines.len() - 1];
    let base = last.len() - trimLeftBlank(last).len();
    var i = 1;
    while i < lines.len() {
        if lines[i].len() >= base { lines[i] = lines[i].sub(base, lines[i].len()); }
        i += 1;
    }
    joinStrs(lines, "\n")
}

fn trimLeftBlank(view str s) : str {
    var i = 0;
    while i < s.len() && (s.byteAt(i) == 32 || s.byteAt(i) == 9) { i += 1; }
    s.sub(i, s.len())
}

fn countNL(view str s) : int {
    var n = 0;
    var i = 0;
    while i < s.len() {
        if s.byteAt(i) == 10 { n += 1; }
        i += 1;
    }
    n
}

fn splitNL(view str s) : List<str> {
    var out = List<str>();
    var start = 0;
    var i = 0;
    while i < s.len() {
        if s.byteAt(i) == 10 {
            ref out.push(s.sub(start, i));
            start = i + 1;
        }
        i += 1;
    }
    ref out.push(s.sub(start, s.len()));
    out
}

fn joinStrs(view List<str> xs, view str sep) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < xs.len() {
        if i > 0 { ref b.write(sep); }
        ref b.write(xs[i]);
        i += 1;
    }
    b.str()
}

fn trimPrefix(view str s, view str p) : str {
    if s.startsWith(p) { return s.sub(p.len(), s.len()); }
    "{s}"
}

fn trimSuffix(view str s, view str x) : str {
    if x.len() > 0 && s.endsWith(x) { return s.sub(0, s.len() - x.len()); }
    "{s}"
}

fn isGoSpace(int c) : bool { c == 32 || (c >= 9 && c <= 13) }

// trimSpace is strings.TrimSpace (ASCII white space).
fn trimSpace(view str s) : str {
    var a = 0;
    var e = s.len();
    while a < e && isGoSpace(int(s.byteAt(a))) { a += 1; }
    while e > a && isGoSpace(int(s.byteAt(e - 1))) { e -= 1; }
    s.sub(a, e)
}

// ---------------------------------------------------------------- analyses on a base (#725)
//
// A Base is the analysis of the modules a program imports that the editor
// is not changing (an engine's SDK, the std modules, project files nobody
// edits): loaded, checked and indexed once, from a stub main file that
// imports them. analyzeOn then analyzes the program on a copy of it,
// loading, checking, indexing and lowering only what the base lacks: the
// edited file and the modules that import an edited one. The result is
// what analyze gives: the base's modules don't see the program (they don't
// import it), the checks that need every body (finishChecks) run once over
// the whole program, and lowering skips only the bodies the base lowered.
// analyzeOn refuses (why) where the program could change how the base's
// modules check: an impl of one of their types, a base module the program
// doesn't import, or a base with an error.

// BASE_FILE is the name of a base's main file, in the program's folder (it
// is never read or written).
const BASE_FILE = ".bils-base.bi";

// Base is the checked and indexed modules of a stub main file.
struct Base {
    str stubPath;
    // usable: the base's modules load, check and lower without an error
    bool usable = false;
    str why = "";
    // the checker after checkModules, before finishChecks
    checker.Checker c;
    // the index of the base's files (idx.c is empty)
    Analysis idx;
    int stub = -1;
    int mods = 0;
    int nFiles = 0;
    // the method tables' size: an impl the program adds to a base type
    // changes them
    int heads = 0;
    int headNames = 0;
    int methods = 0;
    int methodImpls = 0;
    // the function instances the base's lowering lowered, and the
    // diagnostics lowering added
    util.IntMap lowered = util.IntMap.new();
    List<str> lFile = List<str>();
    List<int> lLine = List<int>();
    List<int> lCol = List<int>();
    List<str> lMsg = List<str>();
    List<bool> lWarn = List<bool>();
    // the user files the base loaded and their text, to tell when it is out
    // of date
    List<str> files = List<str>();
    List<str> texts = List<str>();
    // how long each step of building it took, for the log
    str timing = "";
    // the function instances it checked
    int nFis = 0;
    // indexed: indexBase ran; lowerDone: lowerBase ran (until then an
    // analysis on the base lowers none of its bodies)
    bool indexed = false;
    bool lowerDone = false;
}

// baseStub is the source of a base's main file: an import of each path.
fn baseStub(view List<str> imports) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < imports.len() {
        ref b.write("import {imports[i]} as baseImport{i};\n");
        i += 1;
    }
    b.str()
}

// directImports lists the Bismuth modules a source file imports, in order.
fn directImports(view str path, view str src) : List<str> {
    var tr = ast.newAst();
    var pe = parser.newParseErrors();
    let f = parser.parseFileE(ref tr, "main", path, src, false, true, ref pe);
    var out = List<str>();
    var i = 0;
    while f >= 0 && i < tr.count(f) {
        let d = tr.kid(f, i);
        i += 1;
        if tr.kind[d] == ast.N_IMPORT && tr.f[d] != 1 && tr.s[d] != "" && !out.contains(tr.s[d]) { ref out.push(tr.s[d]); }
    }
    out
}

// analyzeBase loads and checks the stub main file at stubPath (it is not
// read) importing the base's modules. That is all diagnostics need: the
// index of the base's files (indexBase) and the lowering of its bodies
// (lowerBase), which take most of the time, are left to be done later, and
// an analysis on the base until then skips what they would add.
fn analyzeBase(str stubPath, str stubSrc, view AnalyzeOptions o) : Base {
    var tm = StrBuf.new();
    var t0 = unsafe { core.nowNanos() };
    var a = newAnalysis(stubPath, stubSrc, o);
    a.c = newAnalysisChecker(o);
    setOverlay(ref a.c, stubPath, stubSrc);
    a.main = ref a.c.loadMain(stubPath, stubSrc);
    var b = Base { stubPath: stubPath, c: checker.newChecker(ast.newAst(), "", ""), idx: newAnalysis("", "", o) };
    b.stub = a.main;
    t0 = phaseMs(ref tm, "load", t0);
    if a.c.hasErrors() {
        b.why = "{a.c.dFile[firstError(a.c)]}:{a.c.dLine[firstError(a.c)]}: {a.c.dMsg[firstError(a.c)]}";
    } else {
        ref a.c.checkModules();
        if a.c.hasErrors() { b.why = "{a.c.dFile[firstError(a.c)]}:{a.c.dLine[firstError(a.c)]}: {a.c.dMsg[firstError(a.c)]}"; }
    }
    t0 = phaseMs(ref tm, "check", t0);
    b.mods = a.c.mName.len();
    b.nFiles = a.c.tr.fileNames.len();
    b.nFis = a.c.fiDecl.len();
    b.heads = a.c.headNames.len();
    for h in a.c.headNames { b.headNames += h.len(); }
    b.methods = a.c.methodImpls.len();
    for m in a.c.methodImpls { b.methodImpls += m.len(); }
    var f = 0;
    while f < a.c.tr.fileNames.len() {
        let name = a.c.tr.fileNames[f];
        if !name.startsWith("std/") && name != stubPath {
            ref b.files.push(name);
            ref b.texts.push(a.c.tr.fileSrcs[f]);
        }
        f += 1;
    }
    if b.why == "" {
        // the checks that need every body, for the base's own errors, on a
        // copy: the base keeps the checker as checkModules left it
        var c = a.c;
        ref c.finishChecks();
        if !c.hasErrors() { sbuildCheckShaders(ref c); }
        if !c.hasErrors() { ccall.checkAllocator(ref c); }
        if c.hasErrors() { b.why = "{c.dFile[firstError(c)]}:{c.dLine[firstError(c)]}: {c.dMsg[firstError(c)]}"; }
        t0 = phaseMs(ref tm, "finish", t0);
    }
    b.c = mem.take(a.c);
    a.c = checker.newChecker(ast.newAst(), "", "");
    b.idx = mem.take(a);
    b.usable = b.why == "";
    b.timing = tm.str();
    b
}

// indexBase indexes the base's own files, as analyze does (the stub's
// left out), for what an analysis on it shows of them: their occurrences
// (references, rename) and types by name (hover links).
fn indexBase(ref Base b) {
    if b.indexed { return; }
    var a = mem.take(b.idx);
    // on a copy of the checker, as the base keeps it for its analyses
    a.c = b.c;
    var mods = List<int>();
    for m in userMods(a.c) {
        if m != b.stub { ref mods.push(m); }
    }
    ref a.indexInsts();
    ref a.indexFiles(mods);
    ref a.walkMods(mods);
    a.c = checker.newChecker(ast.newAst(), "", "");
    b.idx = mem.take(a);
    b.indexed = true;
}

// lowerBase lowers the base's bodies, on a copy of its checker, for the
// errors lowering reports in them (copying a drop-only type) and so that
// analyses on the base skip only the bodies it lowered, as bic would.
fn lowerBase(ref Base b) {
    if b.lowerDone { return; }
    b.lowerDone = true;
    if !b.usable { return; }
    var c = b.c;
    ref c.finishChecks();
    if !c.hasErrors() { sbuildCheckShaders(ref c); }
    if !c.hasErrors() { ccall.checkAllocator(ref c); }
    if c.hasErrors() { return; }
    let n0 = c.dMsg.len();
    var L = lower.newLower(ref c);
    ref L.lowerModule();
    var fi = 0;
    while fi < b.nFis {
        if L.fnIR.get(fi) != -1 { ref b.lowered.put(fi, 1); }
        fi += 1;
    }
    let lc = mem.take(L.c);
    var k = n0;
    while k < lc.dMsg.len() {
        ref b.lFile.push(lc.dFile[k]);
        ref b.lLine.push(lc.dLine[k]);
        ref b.lCol.push(lc.dCol[k]);
        ref b.lMsg.push(lc.dMsg[k]);
        ref b.lWarn.push(lc.dWarn[k]);
        k += 1;
    }
}

// completeBase is base b with the work it left for later done (indexBase,
// lowerBase) and its checker emptied: what a language server's background
// task hands back, for takeCompleted to move into the base it copied.
fn completeBase(Base b) : Base {
    ref indexBase(ref b);
    ref lowerBase(ref b);
    b.c = checker.newChecker(ast.newAst(), "", "");
    b
}

impl Base {
    // as methods, for a base held by handle
    fn completeIndex(ref self) { indexBase(ref self); }
    fn completeLowering(ref self) { lowerBase(ref self); }
    fn absorbCompleted(ref self, ref Base done) { takeCompleted(ref self, ref done); }
}

// takeCompleted moves what completeBase did into base b.
fn takeCompleted(ref Base b, ref Base done) {
    b.idx = mem.take(done.idx);
    b.indexed = true;
    b.lowered = mem.take(done.lowered);
    b.lFile = mem.take(done.lFile);
    b.lLine = mem.take(done.lLine);
    b.lCol = mem.take(done.lCol);
    b.lMsg = mem.take(done.lMsg);
    b.lWarn = mem.take(done.lWarn);
    b.lowerDone = true;
}

// phaseMs notes in tm how long a step that began at t0 took, and returns now.
fn phaseMs(ref StrBuf tm, view str name, int t0) : int {
    let now = unsafe { core.nowNanos() };
    if tm.len() > 0 { ref tm.write(", "); }
    ref tm.write("{name} {(now - t0) / 1000000} ms");
    now
}

fn firstError(view checker.Checker c) : int {
    var k = 0;
    while k < c.dWarn.len() {
        if !c.dWarn[k] { return k; }
        k += 1;
    }
    0
}

// analyzeOn analyzes the file at path with contents src as analyze does,
// on base b; why is set, and the analysis is not to be used, when the
// program could change how the base's modules check.
fn analyzeOn(view Base b, str path, str src, view AnalyzeOptions o, ref str why) : Analysis {
    let t0 = unsafe { core.nowNanos() };
    let start = copyOfBase(b);
    var a = analyzeOnCopy(b, start, path, src, o, ref why);
    a.timing = "copy {(unsafe { core.nowNanos() } - t0) / 1000000 - a.ms} ms, {a.timing}";
    a
}

// copyOfBase is the start of an analysis on base b: a copy of its index and
// checker, for analyzeOnCopy (the copying takes most of the time of an
// analysis on a base; a language server makes the next one in a background
// task, with spareOf).
fn copyOfBase(view Base b) : Analysis {
    var a = b.idx;
    a.c = b.c;
    a
}

// spareOf is copyOfBase of the base a handle holds: what a background task
// copies while the base is used. It hands it back in a box of its own, for
// unbox to move out of: awaiting a task copies its result, which here would
// cost what the task saved.
fn spareOf(Shared<Base> h) : *Analysis unsafe { boxed(copyOfBase(h)) }

// completeBaseOf is completeBase of a copy of the base a handle holds, made
// in the background task, in a box (as spareOf).
fn completeBaseOf(Shared<Base> h) : *Base unsafe { boxed(completeBase(copyBase(h))) }

fn boxed<T>(T v) : *T unsafe {
    let p = mem.alloc<T>(1);
    mem.write(p, 0, mem.take(v));
    p
}

// unbox moves the value out of a box spareOf or completeBaseOf made, and
// frees the box.
fn unbox<T>(*T p) : T unsafe {
    let v = mem.read(p, 0);
    mem.free(p);
    v
}

fn copyBase(view Base b) : Base { b }

// analyzeOnCopy is analyzeOn starting from start, a copyOfBase(b).
fn analyzeOnCopy(view Base b, Analysis start, str path, str src, view AnalyzeOptions o, ref str why) : Analysis {
    why = "";
    var tm = StrBuf.new();
    let tStart = unsafe { core.nowNanos() };
    var t0 = tStart;
    var a = mem.take(start);
    a.c.noLint = o.noLint;
    var k = 0;
    while k < o.overlayPaths.len() {
        setOverlay(ref a.c, o.overlayPaths[k], o.overlayTexts[k]);
        k += 1;
    }
    setOverlay(ref a.c, path, src);
    a.c.baseMods = b.mods;
    a.path = path;
    a.src = src;
    a.onBase = true;
    a.dFile = List<str>();
    a.dLine = List<int>();
    a.dCol = List<int>();
    a.dMsg = List<str>();
    a.dWarn = List<bool>();
    if !b.usable {
        why = "the base has an error: {b.why}";
        return a;
    }
    if b.files.contains(path) {
        why = "the base has {path}";
        return a;
    }
    a.main = ref a.c.loadMain(path, src);
    // every base module is the program's: one it doesn't import could have
    // impls or subtypes it would otherwise not see
    let reach = reachableMods(a.c, a.main);
    var m = 0;
    while m < b.mods {
        if m != b.stub && !a.c.mIsStd[m] && !reach[m] {
            why = "it doesn't import {a.c.mName[m]}";
            return a;
        }
        m += 1;
    }
    for s in a.c.mImports[b.stub] {
        let t = a.c.syMod[s];
        if t >= 0 && !reach[t] {
            why = "it doesn't import {a.c.mName[t]}";
            return a;
        }
    }
    let f0 = b.nFiles;
    var f = f0;
    while f < a.c.tr.fileNames.len() {
        let name = a.c.tr.fileNames[f];
        if !name.startsWith("std/") && name != path { ref a.baseNew.push(name); }
        f += 1;
    }
    a.parsed = !a.c.hasErrors();
    t0 = phaseMs(ref tm, "load", t0);
    if a.parsed || o.force {
        a.checked = true;
        ref a.c.checkModules();
        t0 = phaseMs(ref tm, "check", t0);
        // an impl of a base type (a method the base's bodies could call)
        var n = 0;
        var h = 0;
        while h < b.heads {
            n += a.c.headNames[h].len();
            h += 1;
        }
        var n2 = 0;
        var mi = 0;
        while mi < b.methods {
            n2 += a.c.methodImpls[mi].len();
            mi += 1;
        }
        if n != b.headNames || n2 != b.methodImpls {
            why = "it adds methods to a type of the base";
            return a;
        }
        ref a.c.finishChecks();
        if !a.c.hasErrors() { sbuildCheckShaders(ref a.c); }
        if !a.c.hasErrors() { ccall.checkAllocator(ref a.c); }
        t0 = phaseMs(ref tm, "finish", t0);
    }
    var mods = List<int>();
    for um in userMods(a.c) {
        if um >= b.mods { ref mods.push(um); }
    }
    ref a.indexInsts();
    ref a.indexFiles(mods);
    ref a.indexImports();
    ref a.walkMods(mods);
    t0 = phaseMs(ref tm, "index", t0);
    var lowered = false;
    if a.checked && !o.force && !a.c.hasErrors() {
        var L = lower.newLower(ref a.c);
        if b.lowerDone { L.skipBodies = b.lowered; } else { L.skipBelow = b.nFis; }
        ref L.lowerModule();
        a.c = mem.take(L.c);
        lowered = true;
        t0 = phaseMs(ref tm, "lower", t0);
    }
    // the diagnostics, each once
    var seen = util.StrMap.new();
    k = 0;
    while k < a.c.dMsg.len() {
        ref a.addDiag(ref seen, a.c.dFile[k], a.c.dLine[k], a.c.dCol[k], a.c.dMsg[k], a.c.dWarn[k]);
        k += 1;
    }
    if lowered {
        k = 0;
        while k < b.lMsg.len() {
            ref a.addDiag(ref seen, b.lFile[k], b.lLine[k], b.lCol[k], b.lMsg[k], b.lWarn[k]);
            k += 1;
        }
    }
    a.timing = tm.str();
    a.ms = (unsafe { core.nowNanos() } - tStart) / 1000000;
    a
}

impl Analysis {
    fn addDiag(ref self, ref util.StrMap seen, view str file, int line, int col, view str msg, bool warn) {
        let key = "{file}:{line}:{col}:{warn}:{msg}";
        if seen.has(key) { return; }
        ref seen.put(key, 1);
        ref self.dFile.push(file);
        ref self.dLine.push(line);
        ref self.dCol.push(col);
        ref self.dMsg.push(msg);
        ref self.dWarn.push(warn);
    }
}

// reachableMods marks the modules module m imports, directly or not.
fn reachableMods(view checker.Checker c, int m) : List<bool> {
    var out = List<bool>();
    for x in c.mName { ref out.push(false); }
    if m < 0 { return out; }
    var stack = List<int>();
    ref stack.push(m);
    out[m] = true;
    while stack.len() > 0 {
        let x = ref stack.pop() ?? -1;
        for s in c.mImports[x] {
            let t = c.syMod[s];
            if t >= 0 && !out[t] {
                out[t] = true;
                ref stack.push(t);
            }
        }
    }
    out
}

// Graph is a program's modules and their imports, to pick the modules a
// base holds.
struct Graph {
    int main = -1;
    List<List<str>> files = List<List<str>>();
    List<List<str>> impPaths = List<List<str>>();
    List<List<int>> impMods = List<List<int>>();
}

fn graphOf(view checker.Checker c) : Graph {
    var g = Graph { main: c.main };
    var m = 0;
    while m < c.mName.len() {
        var fs = List<str>();
        if !c.mIsStd[m] {
            for f in c.mFiles[m] { ref fs.push(c.tr.fileNames[c.tr.pos[f] / 4294967296]); }
        }
        var ps = List<str>();
        var ms = List<int>();
        for s in c.mImports[m] {
            let p = c.syPos[s];
            if c.syMod[s] >= 0 && p >= 0 {
                ref ps.push(c.tr.s[p]);
                ref ms.push(c.syMod[s]);
            }
        }
        ref g.files.push(fs);
        ref g.impPaths.push(ps);
        ref g.impMods.push(ms);
        m += 1;
    }
    g
}

// baseImports lists the imports of a base for the program of graph g, in
// the order the program loads them: the modules that neither are nor
// import one of the files that change (volatile), as the main file and the
// modules that do import them.
fn baseImports(view Graph g, view util.StrMap volatile) : List<str> {
    let n = g.files.len();
    var dep = List<bool>();
    var m = 0;
    while m < n {
        var d = m == g.main;
        for f in g.files[m] {
            if volatile.has(f) { d = true; }
        }
        ref dep.push(d);
        m += 1;
    }
    var changed = true;
    while changed {
        changed = false;
        m = 0;
        while m < n {
            if !dep[m] {
                for t in g.impMods[m] {
                    if t < n && dep[t] && !dep[m] {
                        dep[m] = true;
                        changed = true;
                    }
                }
            }
            m += 1;
        }
    }
    var out = List<str>();
    var visited = List<bool>();
    for x in g.files { ref visited.push(false); }
    if g.main >= 0 && g.main < n { baseImportsFrom(g, dep, g.main, ref visited, ref out); }
    out
}

fn baseImportsFrom(view Graph g, view List<bool> dep, int m, ref List<bool> visited, ref List<str> out) {
    visited[m] = true;
    var i = 0;
    while i < g.impMods[m].len() {
        let t = g.impMods[m][i];
        let p = g.impPaths[m][i];
        i += 1;
        if t >= dep.len() { continue; }
        if dep[t] {
            if !visited[t] { baseImportsFrom(g, dep, t, ref visited, ref out); }
        } else if !out.contains(p) {
            ref out.push(p);
        }
    }
}
