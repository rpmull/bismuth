// items: completion and signature help for the language server (a port
// of lsp/complete.go).

import mlsp.server;
import mlsp.rpc;
import mlsp.pos;
import eanalysis;
import complete;
import std.encoding.json;
import std.io.fs;

fn keywordList() : List<str> {
    ["let", "var", "const", "fn", "struct", "enum", "impl", "type", "match", "if", "else",
        "for", "while", "in", "return", "break", "continue", "defer", "unsafe", "async", "await", "spawn",
        "import", "new", "null", "true", "false", "self", "comptime", "loop", "ref", "view",
        // contextual words
        "priv", "virtual", "super", "packed", "distinct", "parallel", "reduce", "extern", "export", "from", "as", "is", "link"]
}

fn keyword(view str s) : bool {
    let ks = keywordList();
    var i = 0;
    while i < 32 {
        if ks[i] == s { return true; }
        i += 1;
    }
    false
}

// snippets offered at the start of a statement or declaration
fn snippetLabels() : List<str> { ["fn", "fnr", "struct", "enum", "impl", "match", "for", "pfor", "while", "if", "main"] }

fn snippetBodies() : List<str> {
    ["fn $\{1:name}($\{2}) \{\n\t$0\n}", "fn $\{1:name}($\{2}) : $\{3:int} \{\n\t$0\n}", "struct $\{1:Name} \{\n\t$\{2:int} $\{3:field};\n}",
        "enum $\{1:Name} \{ $\{2:A}, $\{3:B} }", "impl $\{1:Type} \{\n\t$0\n}", "match $\{1:value} \{\n\t$\{2:_} => $\{3:expr},\n}",
        "for $\{1:x} in $\{2:items} \{\n\t$0\n}", "parallel for $\{1:x} in ref $\{2:items} \{\n\t$0\n}", "while $\{1:cond} \{\n\t$0\n}",
        "if $\{1:cond} \{\n\t$0\n}", "fn main() \{\n\t$0\n}"]
}

fn snippetDetails() : List<str> {
    ["function", "function with a return type", "struct", "enum", "impl block", "match expression", "for loop", "parallel for", "while loop",
        "if", "program entry point"]
}

fn completionKind(view complete.Completion c) : int {
    let k = c.kind;
    if k == eanalysis.EVAR || k == eanalysis.EPARAM { return 6; }
    if k == eanalysis.EFIELD { return 5; }
    if k == eanalysis.EFUNC { return 3; }
    if k == eanalysis.EMETHOD { return 2; }
    if k == eanalysis.ETYPE {
        if c.detail.startsWith("struct") { return 22; }
        if c.detail.startsWith("enum") { return 13; }
        return 7;
    }
    if k == eanalysis.ETYPEPARAM { return 25; }
    if k == eanalysis.ECONST { return 21; }
    if k == eanalysis.EMODULE { return 9; }
    if k == eanalysis.EVARIANT { return 20; }
    if k == eanalysis.ECSYM {
        if c.detail.contains("function") || c.detail.startsWith("extern c fn") { return 3; }
        return 6;
    }
    if k == eanalysis.EBUILTIN { return 10; }
    6
}

// Item is a CompletionItem: its JSON and its sort text.
struct Item {
    str json;
    str sortText;
}

fn itemJson(view str label, int kind, view str detail, view str doc, view str sortText, view str filterText, view str insertText,
    int insertTextFormat) : str {
    var b = StrBuf.new();
    ref b.write("\{\"label\":{rpc.jstr(label)}");
    if kind != 0 { ref b.write(",\"kind\":{kind}"); }
    if detail != "" { ref b.write(",\"detail\":{rpc.jstr(detail)}"); }
    if doc != "" { ref b.write(",\"documentation\":\{\"kind\":\"markdown\",\"value\":{rpc.jstr(doc)}}"); }
    if sortText != "" { ref b.write(",\"sortText\":{rpc.jstr(sortText)}"); }
    if filterText != "" { ref b.write(",\"filterText\":{rpc.jstr(filterText)}"); }
    if insertText != "" { ref b.write(",\"insertText\":{rpc.jstr(insertText)}"); }
    if insertTextFormat != 0 { ref b.write(",\"insertTextFormat\":{insertTextFormat}"); }
    ref b.write("}");
    b.str()
}

fn toItem(view complete.Completion c, view str sort) : Item {
    let st = "{sort}{c.label}";
    Item { json: itemJson(c.label, completionKind(c), c.detail, c.doc, st, "", "", 0), sortText: st }
}

fn listJson(view List<Item> its, bool nilIfEmpty) : str {
    var parts = List<str>();
    for it in its { ref parts.push(it.json); }
    var arr = rpc.jarr(parts);
    if nilIfEmpty && its.len() == 0 { arr = "null"; }
    "\{\"isIncomplete\":false,\"items\":{arr}}"
}

fn completion(ref server.Server s, view json.Value p) : server.Result {
    var l = eanalysis.noLoc();
    let di = s.at(p, ref l);
    if di < 0 { return server.none(); }
    let d = s.docs[di];
    let ls = pos.lineStarts(d.text);
    let lt = pos.lineAt(d.text, ls, l.line - 1);
    var b = l.col - 1;
    if b > lt.len() { b = lt.len(); }
    let before = lt.sub(0, b);
    // the identifier being typed
    var ps = b;
    while ps > 0 && pos.isIdentByte(int(before.byteAt(ps - 1))) { ps -= 1; }
    let prefix = before.sub(ps, before.len());
    let head = trimRightBlank(before.sub(0, ps));
    if inStringOrComment(before) { return server.ok(listJson(List<Item>(), false)); }
    // import <module>
    let fields = eanalysis.collapse(before).split(" ");
    var nf = fields.len();
    if eanalysis.collapse(before) == "" { nf = 0; }
    if nf >= 1 && fields[0] == "import" && !before.contains("\"") && (nf == 1 || (nf == 2 && prefix != "")) {
        return server.ok(listJson(importItems(ref s, d), true));
    }
    // member access: recv.<prefix> or recv?.<prefix>
    if head.endsWith(".") && !head.endsWith("..") {
        var dotCol = head.len() - 1;
        if head.endsWith("?.") { dotCol -= 1; }
        var okm = false;
        let its = memberItems(ref s, d, l, ps, prefix, dotCol, ref okm);
        if okm { return server.ok(listJson(its, true)); }
        return server.ok(listJson(List<Item>(), false));
    }
    if prefix.len() > 0 && prefix.byteAt(0) >= 48 && prefix.byteAt(0) <= 57 { return server.ok(listJson(List<Item>(), false)); }
    // names in scope
    let ai = ref s.analysis(d, true);
    var items = List<Item>();
    for c in complete.scopeCompletions(ref s.cA[ai], l) {
        var rank = "2";
        if c.kind == eanalysis.EVAR || c.kind == eanalysis.EPARAM { rank = "0"; }
        else if c.kind == eanalysis.EFUNC || c.kind == eanalysis.ECONST || c.kind == eanalysis.ETYPE || c.kind == eanalysis.EMODULE { rank = "1"; }
        ref items.push(toItem(c, rank));
    }
    for k in keywordList() { ref items.push(Item { json: itemJson(k, 14, "", "", "3{k}", "", "", 0), sortText: "3{k}" }); }
    let snip = s.snippets;
    let th = eanalysis.trimSpace(head);
    if snip && th == "" || snip && head.endsWith("\{") || snip && head.endsWith(";") || snip && head.endsWith("}") {
        let labels = snippetLabels();
        let bodies = snippetBodies();
        let details = snippetDetails();
        var i = 0;
        while i < labels.len() {
            ref items.push(Item { json: itemJson(labels[i], 15, details[i], "", "4{labels[i]}", labels[i], bodies[i], 2), sortText: "4{labels[i]}" });
            i += 1;
        }
    }
    server.ok(listJson(items, true))
}

fn trimRightBlank(view str s) : str {
    var e = s.len();
    while e > 0 && (s.byteAt(e - 1) == 32 || s.byteAt(e - 1) == 9) { e -= 1; }
    s.sub(0, e)
}

// memberItems completes after a dot at byte column dotCol (0-based) of the
// cursor's line. The text is patched with a placeholder name when nothing
// follows the dot yet, so the receiver parses and gets a type.
fn memberItems(ref server.Server s, view server.Doc d, view eanalysis.Loc l, int prefixStart, view str prefix, int dotCol, ref bool okm) : List<Item> {
    let dot = eanalysis.mkLoc(d.path, l.line, dotCol + 1);
    var cs = List<complete.Completion>();
    okm = false;
    if prefix != "" {
        // the forced analysis of the real text has the member already
        let ai = ref s.analysis(d, true);
        cs = complete.memberCompletions(ref s.cA[ai], dot, ref okm);
    }
    if !okm {
        let ls = pos.lineStarts(d.text);
        let off = ls[l.line - 1] + prefixStart;
        let end = off + prefix.len();
        let ph = "bilsCompletionMarker";
        var a = ref s.analyzeText(d.path, "{d.text.sub(0, off)}{ph}{d.text.sub(end, d.text.len())}", true, true);
        cs = complete.memberCompletions(ref a, dot, ref okm);
        if !okm {
            var a2 = ref s.analyzeText(d.path, "{d.text.sub(0, off)}{ph};{d.text.sub(end, d.text.len())}", true, true);
            cs = complete.memberCompletions(ref a2, dot, ref okm);
        }
    }
    var items = List<Item>();
    if !okm { return items; }
    var i = 0;
    while i < cs.len() {
        ref items.push(toItem(cs[i], pad4(i)));
        i += 1;
    }
    items
}

fn pad4(int i) : str {
    var s = "{i}";
    while s.len() < 4 { s = "0{s}"; }
    s
}

fn importItems(ref server.Server s, view server.Doc d) : List<Item> {
    ref s.analysis(d, false);
    var items = List<Item>();
    var mods = List<str>();
    if s.opt.stdSrc == "" { mods = complete.stdModulesEmb(s.opt.embPaths); } else { mods = complete.stdModules(s.opt.stdSrc); }
    for m in mods {
        if m == "std.core" { continue; }
        ref items.push(Item { json: itemJson(m, 9, "std module", "", "1{m}", "", "", 0), sortText: "1{m}" });
    }
    let dir = pos.dirOf(d.path);
    match fs.listDir(dir) {
        Ok(names) => {
            for n in names {
                if complete.isDir(pos.joinPath(dir, n)) || !n.endsWith(".bi") || pos.joinPath(dir, n) == d.path { continue; }
                let m = n.sub(0, n.len() - 3);
                ref items.push(Item { json: itemJson(m, 9, "module {n}", "", "0{m}", "", "", 0), sortText: "0{m}" });
            }
        },
        Err(e) => {},
    }
    var i = 1;
    while i < items.len() {
        var j = i;
        while j > 0 && eanalysis.strLess(items[j].sortText, items[j - 1].sortText) {
            let t = items[j - 1];
            items[j - 1] = items[j];
            items[j] = t;
            j -= 1;
        }
        i += 1;
    }
    items
}

// inStringOrComment reports whether the end of the line prefix is inside
// a string literal or a // comment (block comments spanning lines are not
// tracked).
fn inStringOrComment(view str s) : bool {
    var inStr = false;
    var raw = false;
    var interp = 0;
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if inStr {
            if interp > 0 {
                if c == 39 {
                    // a char literal: its braces are not the interpolation's
                    var j = i + 1;
                    if j < s.len() && s.byteAt(j) == 92 { j += 2; }
                    while j < s.len() && s.byteAt(j) != 39 { j += 1; }
                    if j < s.len() { i = j; }
                } else if c == 123 { interp += 1; } else if c == 125 { interp -= 1; }
            } else if c == 92 && !raw {
                i += 1;
            } else if c == 34 {
                inStr = false;
            } else if c == 123 && !raw {
                if i + 1 < s.len() && s.byteAt(i + 1) == 123 { i += 1; } else { interp = 1; }
            }
            i += 1;
            continue;
        }
        if c == 47 && i + 1 < s.len() && s.byteAt(i + 1) == 47 { return true; }
        if c == 34 {
            inStr = true;
            interp = 0;
            raw = i > 0 && s.byteAt(i - 1) == 114 && (i < 2 || !pos.isIdentByte(int(s.byteAt(i - 2))));
        }
        i += 1;
    }
    // inside an interpolation counts as code
    inStr && interp == 0
}

// ---------------------------------------------------------------- signature help

fn signatureHelp(ref server.Server s, view json.Value p) : server.Result {
    var l = eanalysis.noLoc();
    let di = s.at(p, ref l);
    if di < 0 { return server.none(); }
    let d = s.docs[di];
    let ls = pos.lineStarts(d.text);
    var cur = ls[l.line - 1] + l.col - 1;
    if cur > d.text.len() { cur = d.text.len(); }
    // find the unclosed '(' before the cursor (same statement), counting
    // top-level commas
    var depth = 0;
    var commas = 0;
    var open = -1;
    var i = cur - 1;
    while i >= 0 && cur - i < 4000 {
        let c = int(d.text.byteAt(i));
        if c == 41 || c == 93 || c == 125 {
            depth += 1;
        } else if c == 91 || c == 123 {
            if depth == 0 {
                i = -1;
                i -= 1;
                continue;
            }
            depth -= 1;
        } else if c == 40 {
            if depth == 0 {
                open = i;
                i = -1;
                i -= 1;
                continue;
            }
            depth -= 1;
        } else if c == 44 {
            if depth == 0 { commas += 1; }
        } else if c == 59 {
            if depth == 0 { i = -1; }
        } else if c == 34 {
            // skip back over a string literal
            i -= 1;
            while i >= 0 && !(d.text.byteAt(i) == 34 && (i == 0 || d.text.byteAt(i - 1) != 92)) { i -= 1; }
        }
        i -= 1;
    }
    if open < 0 { return server.none(); }
    // the callee name right before '(' (skipping generic arguments)
    var e = open;
    while e > 0 && (d.text.byteAt(e - 1) == 32 || d.text.byteAt(e - 1) == 9) { e -= 1; }
    if e > 0 && d.text.byteAt(e - 1) == 62 {
        var gd = 0;
        while e > 0 {
            e -= 1;
            if d.text.byteAt(e) == 62 {
                gd += 1;
            } else if d.text.byteAt(e) == 60 {
                gd -= 1;
                if gd == 0 { break; }
            }
        }
    }
    var st = e;
    while st > 0 && pos.isIdentByte(int(d.text.byteAt(st - 1))) { st -= 1; }
    if st == e { return server.none(); }
    let isMethod = st > 0 && d.text.byteAt(st - 1) == 46;
    let nameLoc = locOfOffset(d, st);
    var ai = ref s.analysis(d, true);
    var o = ref s.cA[ai].occAt(nameLoc);
    var a = s.cA[ai];
    // an unfinished call may not parse: close it and look again
    for closing in [")", ");"] {
        if o >= 0 { break; }
        a = ref s.analyzeText(d.path, "{d.text.sub(0, cur)}{closing}{d.text.sub(cur, d.text.len())}", true, true);
        o = ref a.occAt(nameLoc);
    }
    if o < 0 { return server.none(); }
    let ent = a.oEnt[o];
    var params = List<str>();
    var label = sigParams(a.eSig[ent], ref params);
    if label == "" { return server.none(); }
    if isMethod && params.len() > 0 && params[0].endsWith("self") {
        ref params.remove(0);
        let fp = firstParamText(label);
        if fp != "" {
            let at = label.find(fp);
            if at != null { label = "{label.sub(0, at)}{label.sub(at + fp.len(), label.len())}"; }
        }
    }
    var ps = List<str>();
    for x in params { ref ps.push("\{\"label\":{rpc.jstr(x)}}"); }
    var doc = "";
    if a.eDoc[ent] != "" { doc = ",\"documentation\":\{\"kind\":\"markdown\",\"value\":{rpc.jstr(a.eDoc[ent])}}"; }
    var active = commas;
    if active >= params.len() && params.len() > 0 { active = params.len() - 1; }
    let info = "\{\"label\":{rpc.jstr(label)}{doc},\"parameters\":{rpc.jarr(ps)},\"activeParameter\":{active}}";
    server.ok("\{\"signatures\":[{info}],\"activeSignature\":0,\"activeParameter\":{active}}")
}

fn locOfOffset(view server.Doc d, int off) : eanalysis.Loc {
    let ls = pos.lineStarts(d.text);
    var i = 0;
    while i + 1 < ls.len() && ls[i + 1] <= off { i += 1; }
    eanalysis.mkLoc(d.path, i + 1, off - ls[i] + 1)
}

// sigParams splits a signature's parameter list ("fn f(int a, str b) :
// T"): it returns the signature's first line, or "", and the parameters.
fn sigParams(view str sig0, ref List<str> params) : str {
    var sig = "{sig0}";
    let nl = sig.find("\n");
    if nl != null { sig = sig.sub(0, nl); }
    let i0 = sig.find("(");
    if i0 == null { return ""; }
    let i = i0;
    var depth = 0;
    var start = i + 1;
    var j = i;
    while j < sig.len() {
        let c = sig.byteAt(j);
        if c == 40 || c == 60 || c == 91 || c == 123 {
            depth += 1;
        } else if c == 41 || c == 62 || c == 93 || c == 125 {
            depth -= 1;
            if depth == 0 && c == 41 {
                let p = eanalysis.trimSpace(sig.sub(start, j));
                if p != "" { ref params.push(p); }
                return sig;
            }
        } else if c == 44 {
            if depth == 1 {
                ref params.push(eanalysis.trimSpace(sig.sub(start, j)));
                start = j + 1;
            }
        }
        j += 1;
    }
    sig
}

// firstParamText returns "ref self, " style text of the first parameter.
fn firstParamText(view str label) : str {
    let i = label.find("(");
    if i == null { return ""; }
    let rest = label.sub(i + 1, label.len());
    let j = rest.find(",");
    if j != null && rest.sub(0, j).contains("self") {
        var k = j + 1;
        while k < rest.len() && rest.byteAt(k) == 32 { k += 1; }
        return rest.sub(0, k);
    }
    let r = rest.find(")");
    if r != null && rest.sub(0, r).contains("self") { return rest.sub(0, r); }
    ""
}
