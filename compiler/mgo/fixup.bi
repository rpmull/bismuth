// mgo.fixup: a checker-driven repair loop for what the emitter cannot see
// without full type checking: a `let` that is reassigned after all, a `!` on
// a value that cannot be null, a nullable value used where a plain one is
// needed. It runs the in-process checker on each root, turns each known
// diagnostic into a text edit, and repeats until nothing changes.

import std.io.fs;
import mcpp.autofix;

struct Diag {
    str file = "";
    int line = 0;
    int col = 0;
    str msg = "";
}

fn isIdentByte(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95 }

// wordAt finds name as a whole word in s from position from.
fn wordAt(view str s, view str name, int from) : int {
    var i = from;
    while i + name.len() <= s.len() {
        let j = s.find(name, i);
        if j == null { return -1; }
        let before = j == 0 || !isIdentByte(s.byteAt(j - 1));
        let after = j + name.len() >= s.len() || !isIdentByte(s.byteAt(j + name.len()));
        if before && after { return j; }
        i = j + 1;
    }
    -1
}

// letToVar turns the `let` that declares name (at or above line) into `var`.
fn letToVar(view str text, view List<int> ls, int line, view str name) : autofix.TextEdit? {
    var l = line - 1;
    while l >= 0 {
        let start = ls[l];
        let end = l + 1 < ls.len() ? ls[l + 1] : text.len();
        let lt = text.sub(start, end);
        let k = lt.find("let ");
        if k != null {
            let w = wordAt(lt, name, k + 4);
            let eq = lt.find(" = ", k);
            if w >= 0 && (eq == null || w < eq) {
                return autofix.TextEdit { start: start + k, end: start + k + 3, repl: "var" };
            }
        }
        l -= 1;
    }
    null
}

fn offsetOf(view List<int> ls, int line, int col) : int {
    if line - 1 < 0 || line - 1 >= ls.len() { return -1; }
    ls[line - 1] + col - 1
}

// exprEnd finds the end of the postfix expression starting at i.
fn exprEnd(view str text, int i) : int {
    var k = i;
    var depth = 0;
    while k < text.len() {
        let c = text.byteAt(k);
        if c == 40 || c == 91 {
            depth += 1;
        } else if c == 41 || c == 93 {
            if depth == 0 { return k; }
            depth -= 1;
        } else if depth == 0 && !(isIdentByte(c) || c == 46) {
            return k;
        }
        k += 1;
    }
    k
}

fn editsFor(view str text, view List<Diag> ds) : List<autofix.TextEdit> {
    let ls = autofix.lineStartsOf(text);
    var out = List<autofix.TextEdit>();
    for d in ds {
        let m = d.msg;
        if m.startsWith("cannot assign to ") && m.contains(": it is a let binding") {
            let rest = m.sub(17, m.len());
            let c = rest.find(":") ?? rest.len();
            var name = rest.sub(0, c);
            let dot = name.find(".");
            if dot != null { name = name.sub(0, dot); }
            let lb = name.find("[");
            if lb != null { name = name.sub(0, lb); }
            let e = letToVar(text, ls, d.line, name);
            if e != null { ref out.push(e); }
            continue;
        }
        if m.contains("mutates") && m.contains("its receiver") && m.contains("var") {
            continue;
        }
        if m.startsWith("! needs a nullable value") {
            // drop the `!` after the expression the column points at
            let at = offsetOf(ls, d.line, d.col);
            if at < 0 { continue; }
            var k = at;
            if k < text.len() && text.byteAt(k) != 33 { k = exprEnd(text, at); }
            if k < text.len() && text.byteAt(k) == 33 { ref out.push(autofix.TextEdit { start: k, end: k + 1, repl: "" }); }
            continue;
        }
    }
    out
}

// fixLoop repairs the files under roots; it returns how many edits it made.
fn fixLoop(view List<str> roots, int maxPasses) : int {
    var total = 0;
    for pass in 0..maxPasses {
        var byFile = Map<str, List<Diag>>();
        for r in roots {
            let c = autofix.runCheckerOnFile(r);
            for k in 0..c.dMsg.len() {
                if c.dWarn[k] { continue; }
                var ds = byFile.get(c.dFile[k]) ?? List<Diag>();
                ref ds.push(Diag { file: c.dFile[k], line: c.dLine[k], col: c.dCol[k], msg: c.dMsg[k] });
                ref byFile.set(c.dFile[k], ds);
            }
        }
        var applied = 0;
        for f, ds in byFile {
            let text = fs.readText(f).or("");
            if text == "" { continue; }
            let edits = editsFor(text, ds);
            if edits.len() == 0 { continue; }
            var n = 0;
            let out = autofix.applyNonOverlappingEdits(text, edits, ref n);
            if n > 0 && fs.write(f, out).isOk() { applied += n; }
        }
        total += applied;
        if applied == 0 { break; }
    }
    total
}
