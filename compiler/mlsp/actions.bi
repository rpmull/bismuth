// actions: code actions for the language server. Quick fixes are edits
// that fix a diagnostic whose remedy the compiler's message names: the
// missing import, `ref` at a call, `var` for a let binding that changes,
// a conversion, a result left unhandled, a name in the wrong case, the old
// `->` function bodies. Editors offer them on Ctrl+. and on a problem's
// Quick Fix button.

import mlsp.server;
import mlsp.rpc;
import mlsp.pos;
import eanalysis;
import fixarrows;
import util;
import std.encoding.json;

// Fix is one quick fix: a title and either text edits to the document or
// a whole workspace edit (a rename's).
struct Fix {
    str title;
    List<str> edits;
    bool preferred;
    str workspaceEdit = "";
}

// codeAction answers textDocument/codeAction: the quick fixes for the
// problems on the lines of the range asked about.
fn codeAction(ref server.Server s, view json.Value p) : server.Result {
    let uri = p["textDocument"]["uri"].str() ?? "";
    let i = s.docIndex(uri);
    if i < 0 || !wantsQuickFix(p["context"]["only"]) { return server.ok("[]"); }
    let d = s.docs[i];
    if !d.path.endsWith(".bi") || s.isStdPath(d.path) { return server.ok("[]"); }
    let ai = ref s.analysis(d, false);
    let ls = pos.lineStarts(d.text);
    let first = p["range"]["start"]["line"].int() ?? 0;
    let last = p["range"]["end"]["line"].int() ?? first;
    var out = List<str>();
    var seen = util.StrMap.new();
    var k = 0;
    while k < s.cA[ai].dMsg.len() {
        let file = s.cA[ai].dFile[k];
        let line = s.cA[ai].dLine[k];
        let col = s.cA[ai].dCol[k];
        let msg = s.cA[ai].dMsg[k];
        let warn = s.cA[ai].dWarn[k];
        k += 1;
        if file != d.path && file != "" { continue; }
        var sl = 0;
        var sc = 0;
        var el = 0;
        var ec = 0;
        s.diagRange(d.text, ls, line, col, ref sl, ref sc, ref el, ref ec);
        if el < first || sl > last { continue; }
        let sev = if warn { 2 } else { 1 };
        let diag = "\{\"range\":{server.jrange(sl, sc, el, ec)},\"severity\":{sev},\"source\":\"bic\",\"message\":{rpc.jstr(msg)}}";
        let fixes = fixesFor(ref s, d, ls, ai, msg, sl, col - 1);
        for f in fixes {
            var edit = f.workspaceEdit;
            if edit == "" { edit = "\{\"changes\":\{{rpc.jstr(d.uri)}:{rpc.jarr(f.edits)}\}\}"; }
            let key = "{f.title}|{edit}";
            if seen.has(key) { continue; }
            ref seen.put(key, 1);
            ref out.push("\{\"title\":{rpc.jstr(f.title)},\"kind\":\"quickfix\",\"diagnostics\":[{diag}],\"isPreferred\":{rpc.jbool(f.preferred)},\"edit\":{edit}\}");
        }
    }
    server.ok(rpc.jarr(out))
}

// wantsQuickFix reports whether a request's context.only (absent: every
// kind) takes quick fixes.
fn wantsQuickFix(view json.Value only) : bool {
    if !only.isArray() { return true; }
    for k in only {
        let kind = k.str() ?? "";
        if kind == "" || kind == "quickfix" { return true; }
    }
    false
}

// fixesFor are the fixes for one diagnostic, at 0-based line l and byte
// column b of the document.
fn fixesFor(ref server.Server s, view server.Doc d, view List<int> ls, int ai, view str msg, int l, int b) : List<Fix> {
    var out = List<Fix>();
    let lt = pos.lineAt(d.text, ls, l);
    if msg.contains("(the standard library's is ") {
        importFixes(d.text, ls, msg, ref out);
    } else if msg.contains(" takes a reference: pass `ref ") {
        let name = between(msg, "pass `ref ", "`");
        if name != "" && b <= lt.len() && lt.sub(b, lt.len()).startsWith(name) {
            ref out.push(insertAt(s, lt, l, b, "ref ", "Pass `ref {name}`", true));
        }
    } else if msg.contains(": mark the call with ref (`ref ") {
        let call = between(msg, "(`ref ", "(...)`)");
        let at = nearest(lt, "{call}(", b);
        if call != "" && at >= 0 && !lt.sub(0, at).endsWith("ref ") {
            ref out.push(insertAt(s, lt, l, at, "ref ", "Mark the call with `ref`", true));
        }
    } else if msg.endsWith(": it is a let binding (use var)") {
        letToVar(ref s, d, ls, ai, msg, l, b, ref out);
    } else if msg.contains(" (convert explicitly: ") {
        convertFix(s, lt, l, b, between(msg, "(convert explicitly: ", "(x))"), ref out);
    } else if msg.startsWith("unhandled result of type ") {
        resultFixes(s, d, ls, ai, l, b, ref out);
    } else if msg.contains(" should be camelCase") || msg.contains(" should be PascalCase") || msg.contains(" should be SCREAMING_CASE") {
        renameFix(ref s, d, lt, msg, l, b, ref out);
    } else if msg.contains("functions no longer use ->") {
        var n = 0;
        var err = "";
        let fixed = fixarrows.fixArrows(d.path, d.text, ref n, ref err);
        if err == "" && n > 0 && fixed != d.text {
            var edits = List<str>();
            ref edits.push(server.minimalEdit(d.text, fixed, s.utf8));
            ref out.push(Fix { title: "Rewrite the `->` functions with braces", edits: edits, preferred: true });
        }
    }
    out
}

// importFixes offers `import <module>;` for each module the message names.
fn importFixes(view str text, view List<int> ls, view str msg, ref List<Fix> out) {
    let names = between(msg, "(the standard library's is ", ": import ");
    if names == "" { return; }
    // after the last import at the top level, else after the leading comments
    var lastImport = -1;
    var firstCode = -1;
    var l = 0;
    while l < ls.len() {
        let lt = pos.lineAt(text, ls, l);
        if lt.startsWith("import ") { lastImport = l; }
        if firstCode < 0 && !lt.startsWith("//") { firstCode = l; }
        l += 1;
    }
    if firstCode < 0 { firstCode = ls.len(); }
    var first = true;
    for name in names.split(" or ") {
        var line = lastImport + 1;
        var ins = "import {name};\n";
        if lastImport < 0 {
            line = firstCode;
            let blank = line >= ls.len() || pos.lineAt(text, ls, line).trim() == "";
            ins = if blank { "\nimport {name};\n" } else { "import {name};\n\n" };
            if line >= ls.len() {
                // a file of comments only: append
                line = ls.len() - 1;
                let lt = pos.lineAt(text, ls, line);
                var edits = List<str>();
                ref edits.push(edit(line, lt.len(), line, lt.len(), "\n{ins}"));
                ref out.push(Fix { title: "Import {name}", edits: edits, preferred: first });
                first = false;
                continue;
            }
        }
        var edits = List<str>();
        ref edits.push(edit(line, 0, line, 0, ins));
        ref out.push(Fix { title: "Import {name}", edits: edits, preferred: first });
        first = false;
    }
}

// letToVar turns the let binding a message names into a var: the nearest
// declaration of that name before the problem, in this file.
fn letToVar(ref server.Server s, view server.Doc d, view List<int> ls, int ai, view str msg, int l, int b, ref List<Fix> out) {
    let head = msg.sub(0, msg.len() - ": it is a let binding (use var)".len());
    let sp = util.lastByte(head, 32);
    if sp < 0 { return; }
    let name = head.sub(sp + 1, head.len());
    var best = -1;
    var e = 0;
    while e < s.cA[ai].eKind.len() {
        let def = s.cA[ai].eDef[e];
        if s.cA[ai].eKind[e] == eanalysis.EVAR && s.cA[ai].eName[e] == name && def.file == d.path && s.cA[ai].eSig[e].startsWith("let ") {
            let before = def.line - 1 < l || (def.line - 1 == l && def.col - 1 <= b);
            if before && (best < 0 || eanalysis.locLess(s.cA[ai].eDef[best], def)) { best = e; }
        }
        e += 1;
    }
    if best < 0 { return; }
    let def = s.cA[ai].eDef[best];
    let dl = def.line - 1;
    let lt = pos.lineAt(d.text, ls, dl);
    // the `let` before the name on its line
    var at = -1;
    var i = 0;
    while i + 3 <= def.col - 1 && i + 3 <= lt.len() {
        if lt.sub(i, i + 3) == "let" && (i == 0 || !pos.isIdentByte(int(lt.byteAt(i - 1)))) && (i + 3 == lt.len() || !pos.isIdentByte(int(lt.byteAt(i + 3)))) { at = i; }
        i += 1;
    }
    if at < 0 { return; }
    var edits = List<str>();
    ref edits.push(edit(dl, pos.byteToUnits(lt, at, s.utf8), dl, pos.byteToUnits(lt, at + 3, s.utf8), "var"));
    ref out.push(Fix { title: "Make `{name}` a var", edits: edits, preferred: true });
}

// convertFix wraps the name or number at b in a conversion, when it is a
// whole expression: between `=`, `(`, `,`, `[`, `\{`, `:` or `return` and
// `;`, `,`, `)`, `]` or `\}`.
fn convertFix(view server.Server s, view str lt, int l, int b, view str to, ref List<Fix> out) {
    if to == "" || b >= lt.len() { return; }
    var e = b;
    if pos.isIdentStartByte(int(lt.byteAt(b))) {
        while e < lt.len() && pos.isIdentByte(int(lt.byteAt(e))) { e += 1; }
    } else {
        while e < lt.len() && (isDigit(int(lt.byteAt(e))) || lt.byteAt(e) == 46 || lt.byteAt(e) == 95) { e += 1; }
    }
    if e == b { return; }
    var n = e;
    while n < lt.len() && lt.byteAt(n) == 32 { n += 1; }
    if n < lt.len() && !";,)]\}".contains(lt.sub(n, n + 1)) { return; }
    let before = lt.sub(0, b).trimEnd();
    let ok = before != "" && ("=(,[\{:".contains(before.sub(before.len() - 1, before.len())) || before.endsWith(" return") || before == "return");
    if !ok { return; }
    let tok = lt.sub(b, e);
    var edits = List<str>();
    ref edits.push(edit(l, pos.byteToUnits(lt, b, s.utf8), l, pos.byteToUnits(lt, e, s.utf8), "{to}({tok})"));
    ref out.push(Fix { title: "Convert with `{to}({tok})`", edits: edits, preferred: true });
}

// resultFixes handles a result left unhandled in an expression statement:
// `?` where the function returns a result, `.expect(...)` anywhere.
fn resultFixes(view server.Server s, view server.Doc d, view List<int> ls, int ai, int l, int b, ref List<Fix> out) {
    let start = ls[l] + b;
    let end = statementEnd(d.text, start);
    if end < 0 { return; }
    let el = lineOf(ls, end);
    let elt = pos.lineAt(d.text, ls, el);
    let ec = pos.byteToUnits(elt, end - ls[el], s.utf8);
    // the function the statement is in: the nearest declared before it
    var fnE = -1;
    var e = 0;
    while e < s.cA[ai].eKind.len() {
        let k = s.cA[ai].eKind[e];
        let def = s.cA[ai].eDef[e];
        if (k == eanalysis.EFUNC || k == eanalysis.EMETHOD) && def.file == d.path && def.line - 1 <= l {
            if fnE < 0 || eanalysis.locLess(s.cA[ai].eDef[fnE], def) { fnE = e; }
        }
        e += 1;
    }
    if fnE >= 0 && returnsResult(s.cA[ai].eSig[fnE]) {
        var edits = List<str>();
        ref edits.push(edit(el, ec, el, ec, "?"));
        ref out.push(Fix { title: "Pass the error on with `?`", edits: edits, preferred: true });
    }
    // the message names what was called: fs.write in fs.write(...), the
    // problem being at its (
    var cs = start;
    while cs > 0 && (pos.isIdentByte(int(d.text.byteAt(cs - 1))) || d.text.byteAt(cs - 1) == 46) { cs -= 1; }
    var cend = start;
    while cend < end && (pos.isIdentByte(int(d.text.byteAt(cend))) || d.text.byteAt(cend) == 46) { cend += 1; }
    let callee = d.text.sub(cs, cend);
    let plain = callee != "" && pos.isIdentStartByte(int(callee.byteAt(0))) && !callee.endsWith(".");
    let what = if plain { "{callee} failed" } else { "unexpected error" };
    var edits = List<str>();
    ref edits.push(edit(el, ec, el, ec, ".expect(\"{what}\")"));
    ref out.push(Fix { title: "Unwrap with `.expect(...)`", edits: edits, preferred: fnE < 0 || !returnsResult(s.cA[ai].eSig[fnE]) });
}

// returnsResult reports whether a function signature's return type is a
// result (T ! E).
fn returnsResult(view str sig) : bool {
    let close = util.lastByte(sig, 41);
    if close < 0 { return false; }
    let ret = sig.sub(close + 1, sig.len());
    ret.contains(":") && ret.contains(" ! ")
}

// statementEnd is the offset of the `;` that ends the statement starting
// at start (outside brackets and strings), -1 for none.
fn statementEnd(view str text, int start) : int {
    var depth = 0;
    var i = start;
    while i < text.len() {
        let c = text.byteAt(i);
        if c == 34 {
            i += 1;
            while i < text.len() && text.byteAt(i) != 34 {
                if text.byteAt(i) == 92 { i += 1; }
                i += 1;
            }
        } else if c == 39 {
            i += 1;
            while i < text.len() && text.byteAt(i) != 39 {
                if text.byteAt(i) == 92 { i += 1; }
                i += 1;
            }
        } else if c == 40 || c == 91 || c == 123 {
            depth += 1;
        } else if c == 41 || c == 93 || c == 125 {
            depth -= 1;
            if depth < 0 { return -1; }
        } else if c == 59 && depth == 0 {
            return i;
        }
        i += 1;
    }
    -1
}

// renameFix renames a declaration to the case the naming lint asks for,
// with every reference.
fn renameFix(ref server.Server s, view server.Doc d, view str lt, view str msg, int l, int b, ref List<Fix> out) {
    let name = between(msg, " name ", " should be ");
    if name == "" || name.startsWith("_") { return; }
    var nn = "";
    if msg.endsWith("camelCase") { nn = caseName(name, 0); } else if msg.endsWith("PascalCase") { nn = caseName(name, 1); } else { nn = caseName(name, 2); }
    if nn == "" || nn == name { return; }
    // the name itself, at or after the declaration's start on its line
    var at = wordAt(lt, name, b);
    if at < 0 { at = wordAt(lt, name, 0); }
    if at < 0 { return; }
    let params = "\{\"textDocument\":\{\"uri\":{rpc.jstr(d.uri)}\},\"position\":{server.jpos(l, pos.byteToUnits(lt, at, s.utf8))},\"newName\":{rpc.jstr(nn)}\}";
    let pv = unsafe { json.parse(params) };
    match pv {
        Ok(v) => {
            let r = ref s.rename(v);
            if !r.isErr && r.json != "null" {
                ref out.push(Fix { title: "Rename `{name}` to `{nn}`", edits: List<str>(), preferred: true, workspaceEdit: r.json });
            }
        },
        Err(e) => {},
    }
}

// caseName writes a name's words in camelCase (0), PascalCase (1) or
// SCREAMING_CASE (2).
fn caseName(view str name, int style) : str {
    var words = List<str>();
    var cur = StrBuf.new();
    var i = 0;
    while i < name.len() {
        let c = int(name.byteAt(i));
        if c == 95 {
            if cur.len() > 0 { ref words.push(ref cur.take()); }
        } else {
            // a word starts at an upper-case letter after a lower-case one or a
            // digit, or before a lower-case one at the end of a run (HTTPServer)
            let up = isUpper(c);
            if up && cur.len() > 0 && i > 0 {
                let prev = int(name.byteAt(i - 1));
                let nextLower = i + 1 < name.len() && isLower(int(name.byteAt(i + 1)));
                if isLower(prev) || isDigit(prev) || (isUpper(prev) && nextLower) { ref words.push(ref cur.take()); }
            }
            ref cur.write(name.sub(i, i + 1));
        }
        i += 1;
    }
    if cur.len() > 0 { ref words.push(ref cur.take()); }
    if words.len() == 0 { return ""; }
    var b = StrBuf.new();
    var k = 0;
    while k < words.len() {
        let w = words[k];
        if style == 2 {
            if k > 0 { ref b.write("_"); }
            ref b.write(w.toUpper());
        } else if k == 0 && style == 0 {
            ref b.write(w.toLower());
        } else {
            ref b.write(w.sub(0, 1).toUpper());
            ref b.write(w.sub(1, w.len()).toLower());
        }
        k += 1;
    }
    b.str()
}

fn isUpper(int c) : bool { c >= 65 && c <= 90 }
fn isLower(int c) : bool { c >= 97 && c <= 122 }
fn isDigit(int c) : bool { c >= 48 && c <= 57 }

// insertAt is a fix inserting text at byte b of line l.
fn insertAt(view server.Server s, view str lt, int l, int b, view str text, view str title, bool preferred) : Fix {
    let c = pos.byteToUnits(lt, b, s.utf8);
    var edits = List<str>();
    ref edits.push(edit(l, c, l, c, text));
    Fix { title: "{title}", edits: edits, preferred: preferred }
}

fn edit(int sl, int sc, int el, int ec, view str text) : str {
    "\{\"range\":{server.jrange(sl, sc, el, ec)},\"newText\":{rpc.jstr(text)}\}"
}

// between is the text of s after the first a and before the next z.
fn between(view str s, view str a, view str z) : str {
    let i = s.find(a);
    if i == null { return ""; }
    let rest = s.sub(i + a.len(), s.len());
    let j = rest.find(z);
    if j == null { return ""; }
    rest.sub(0, j)
}

// nearest is the start of the occurrence of needle in line closest to
// byte b (one spanning b first), -1 for none.
fn nearest(view str line, view str needle, int b) : int {
    var best = -1;
    var bestD = 0;
    var i = 0;
    while i + needle.len() <= line.len() {
        if line.sub(i, i + needle.len()) == needle && (i == 0 || !pos.isIdentByte(int(line.byteAt(i - 1)))) {
            var dist = 0;
            if b < i { dist = i - b; } else if b > i + needle.len() { dist = b - i - needle.len(); }
            if best < 0 || dist < bestD {
                best = i;
                bestD = dist;
            }
        }
        i += 1;
    }
    best
}

// wordAt is the first occurrence of name as a whole word in line at or
// after byte from, -1 for none.
fn wordAt(view str line, view str name, int from) : int {
    var i = from;
    while i + name.len() <= line.len() {
        if line.sub(i, i + name.len()) == name && (i == 0 || !pos.isIdentByte(int(line.byteAt(i - 1))))
            && (i + name.len() == line.len() || !pos.isIdentByte(int(line.byteAt(i + name.len())))) {
            return i;
        }
        i += 1;
    }
    -1
}

// lineOf is the 0-based line of a byte offset.
fn lineOf(view List<int> ls, int off) : int {
    var l = 0;
    while l + 1 < ls.len() && ls[l + 1] <= off { l += 1; }
    l
}
