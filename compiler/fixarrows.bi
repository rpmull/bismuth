// fixarrows: rewrites old syntax for `bic fmt --fix` (a port of
// compiler/fixarrows.go).

import ast;
import lexer;
import parser;
import util;

// fixArrows rewrites function bodies written the old way, after `->`, into
// the current form, and returns the new source; how many it rewrote is
// left in n and an error in err:
//
//	fn f() : T -> { ... }          fn f() : T { ... }
//	fn f() : T -> unsafe { ... };  fn f() : T unsafe { ... }
//	fn f() : T -> expr;            fn f() : T { expr }
//
// An expression body over several lines gets its braces on lines of their
// own; running the formatter afterwards indents it (bic fmt --fix does).
// Source with other syntax errors is left alone, as the positions of its
// bodies can't be trusted.
fn fixArrows(str path, str src, ref int n, ref str err) : str {
    n = 0;
    err = "";
    var tr = ast.newAst();
    var pe = parser.newParseErrors();
    parser.parseFileE(ref tr, "main", path, src, false, true, ref pe);
    if pe.arrows == 0 { return src; }
    if pe.bad {
        err = "{path} has syntax errors besides old function bodies; fix those first:\n{diagsText(path, src, pe)}";
        return src;
    }
    // edits: replace src[from:to] with with
    var eFrom = List<int>();
    var eTo = List<int>();
    var eWith = List<str>();
    var k = 0;
    while k < pe.arrowAt.len() {
        let from = pe.arrowAt[k];
        // the arrow and the blanks after it on its line
        var to = from + 2;
        while to < src.len() && (src.byteAt(to) == 32 || src.byteAt(to) == 9) { to += 1; }
        let kind = pe.arrowKind[k];
        let semi = pe.arrowSemi[k];
        if kind == parser.ARROW_BLOCK {
            addEdit(ref eFrom, ref eTo, ref eWith, from, to, "");
        } else if kind == parser.ARROW_UNSAFE {
            addEdit(ref eFrom, ref eTo, ref eWith, from, to, "");
            if semi >= 0 { addEdit(ref eFrom, ref eTo, ref eWith, semi, semi + 1, ""); }
        } else {
            var open = "\{ ";
            var close = " }";
            if pe.arrowMulti[k] {
                open = "\{\n";
                close = "\n}";
            }
            addEdit(ref eFrom, ref eTo, ref eWith, from, to, open);
            if semi >= 0 {
                addEdit(ref eFrom, ref eTo, ref eWith, semi, semi + 1, close);
            } else {
                let e = pe.arrowEnd[k] + 1; // after the body's closing brace
                addEdit(ref eFrom, ref eTo, ref eWith, e, e, close);
            }
        }
        k += 1;
    }
    // apply from the last edit back (sort.Slice by from, descending)
    var order = List<int>();
    var i = 0;
    while i < eFrom.len() {
        ref order.push(i);
        i += 1;
    }
    var a = 1;
    while a < order.len() {
        var b = a;
        while b > 0 && eFrom[order[b - 1]] < eFrom[order[b]] {
            let t = order[b - 1];
            order[b - 1] = order[b];
            order[b] = t;
            b -= 1;
        }
        a += 1;
    }
    var out = src;
    for j in order { out = "{out.sub(0, eFrom[j])}{eWith[j]}{out.sub(eTo[j], out.len())}"; }
    // a fixed file must parse with no errors at all
    var tr2 = ast.newAst();
    var pe2 = parser.newParseErrors();
    parser.parseFileE(ref tr2, "main", path, out, false, true, ref pe2);
    if pe2.bad || pe2.arrows > 0 {
        err = "{path}: rewriting old function bodies went wrong (please report it):\n{diagsText(path, out, pe2).trim()}";
        return src;
    }
    n = pe.arrowAt.len();
    out
}

fn addEdit(ref List<int> eFrom, ref List<int> eTo, ref List<str> eWith, int from, int to, str with) {
    ref eFrom.push(from);
    ref eTo.push(to);
    ref eWith.push(with);
}

// diagsText is FormatDiags of a parse: its syntax errors and the
// old-function-body error, in position order, each line once.
fn diagsText(view str path, view str src, view parser.ParseErrors pe) : str {
    var offs = pe.errOffs.clone();
    var msgs = pe.errMsgs.clone();
    if pe.arrows > 0 {
        ref offs.push(pe.arrowOff);
        ref msgs.push(parser.arrowMessage(pe.arrows));
    }
    var lines = List<str>();
    var keys = List<int>();
    var i = 0;
    while i < offs.len() {
        var lc = "";
        var line = 1;
        var col = 1;
        if offs[i] >= ast.REL_POS {
            line = (offs[i] - ast.REL_POS) / 65536 + 1;
            col = (offs[i] - ast.REL_POS) % 65536 + 1;
        } else if offs[i] >= ast.VIRTUAL_POS {
            col = offs[i] - ast.VIRTUAL_POS + 1;
        } else {
            var j = 0;
            while j < offs[i] && j < src.len() {
                if src.byteAt(j) == 10 {
                    line += 1;
                    col = 1;
                } else {
                    col += 1;
                }
                j += 1;
            }
        }
        ref lines.push("{path}:{line}:{col}: error: {msgs[i]}");
        ref keys.push(line * 1000000 + col);
        i += 1;
    }
    // stable sort by position
    var a = 1;
    while a < lines.len() {
        var b = a;
        while b > 0 && keys[b] < keys[b - 1] {
            let tk = keys[b - 1];
            keys[b - 1] = keys[b];
            keys[b] = tk;
            let tl = lines[b - 1];
            lines[b - 1] = lines[b];
            lines[b] = tl;
            b -= 1;
        }
        a += 1;
    }
    var out = StrBuf.new();
    var seen = util.StrMap.new();
    for l in lines {
        if seen.has(l) { continue; }
        ref seen.put(l, 1);
        ref out.write(l);
        ref out.write("\n");
    }
    out.str()
}

// fixRenames rewrites names the language has renamed, and returns the new
// source; how many it rewrote is left in n. Rc<T> is Shared<T> since
// November 2026. Only the type, written with its type argument, is
// renamed; a file that declares a type of its own named Rc is left alone.
fn fixRenames(str path, str src, ref int n) : str {
    n = 0;
    var err = "";
    var errOff = 0;
    let toks = lexer.lexSoft(path, src, false, ref err, ref errOff);
    if err != "" { return src; }
    let nt = toks.kind.len();
    var i = 0;
    while i + 1 < nt {
        let k = toks.kind[i];
        if (k == lexer.K_STRUCT || k == lexer.K_ENUM || k == lexer.K_TYPE) && toks.kind[i + 1] == lexer.T_IDENT && tokText(src, toks, i + 1) == "Rc" {
            return src;
        }
        i += 1;
    }
    var at = List<int>();
    i = 0;
    while i + 1 < nt {
        if toks.kind[i] != lexer.T_IDENT || tokText(src, toks, i) != "Rc" || toks.kind[i + 1] != lexer.P_LT {
            i += 1;
            continue;
        }
        if i > 0 && (toks.kind[i - 1] == lexer.P_DOT || toks.kind[i - 1] == lexer.P_QDOT) {
            i += 1;
            continue; // a member named Rc, or a module's own Rc
        }
        ref at.push(toks.start[i]);
        i += 1;
    }
    var out = src;
    var j = at.len() - 1;
    while j >= 0 {
        let o = at[j];
        if o + 2 <= out.len() && out.sub(o, o + 2) == "Rc" { out = "{out.sub(0, o)}Shared{out.sub(o + 2, out.len())}"; }
        j -= 1;
    }
    n = at.len();
    out
}

fn tokText(view str src, view lexer.Tokens t, int i) : str { src.sub(t.start[i], t.end[i]) }
