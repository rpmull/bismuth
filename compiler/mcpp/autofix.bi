// mcpp.autofix: runs `bic` checker in-process on transpiled Bismuth files
// and iteratively repairs common diagnostics (missing imports, `ref` calls/args,
// `let` -> `var`, explicit numeric casts, unhandled `T ! E` results).

import std.io.fs;
import ast;
import checker;
import stdpack;
import srcfmt;
import minstall.osys;

struct RemainDiag {
    str file = "";
    int line = 0;
    int col = 0;
    str msg = "";
    bool warn = false;
}

struct FixResult {
    int fixesApplied = 0;
    int passesRun = 0;
    List<RemainDiag> remaining = List<RemainDiag>();
}

struct TextEdit {
    int start = 0;
    int end = 0;
    str repl = "";
}

fn lineStartsOf(view str text) : List<int> {
    var ls = List<int>();
    ref ls.push(0);
    var i = 0;
    while i < text.len() {
        if text.byteAt(i) == 10 { ref ls.push(i + 1); }
        i += 1;
    }
    ls
}

fn lineAtOffset(view str text, view List<int> ls, int l0) : str {
    if l0 < 0 || l0 >= ls.len() { return ""; }
    let s = ls[l0];
    let e = l0 + 1 < ls.len() ? ls[l0 + 1] - 1 : text.len();
    var end = e;
    if end > s && text.byteAt(end - 1) == 13 { end -= 1; }
    text.sub(s, end)
}

fn betweenStr(view str s, view str a, view str b) : str {
    let i = s.find(a);
    if i == null { return ""; }
    let start = i + a.len();
    let j = s.find(b, start);
    if j == null { return ""; }
    s.sub(start, j)
}

fn isIdentByte(u8 c) : bool {
    (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95
}

fn nearestSub(view str line, view str needle, int nearCol) : int {
    var best = -1;
    var bestDist = 1000000;
    var i = 0;
    loop {
        let j = line.find(needle, i);
        if j == null { break; }
        let d = j >= nearCol ? j - nearCol : nearCol - j;
        if d < bestDist {
            bestDist = d;
            best = j;
        }
        i = j + 1;
    }
    best
}

fn statementEndOffset(view str text, int start) : int {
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

// runCheckerOnFile runs `checker.Checker` with embedded `stdpack` on `entryFile`.
fn runCheckerOnFile(view str entryFile) : checker.Checker {
    var c = checker.newChecker(ast.newAst(), "", osys.hostOS());
    var paths = List<str>();
    var srcs = List<str>();
    var k = 0;
    while k < stdpack.count() {
        ref paths.push(stdpack.path(k));
        ref srcs.push(stdpack.source(k));
        k += 1;
    }
    ref c.useEmbeddedStd(paths, srcs);
    c.noLint = true;
    c.soft = true;
    let src = fs.readText(entryFile);
    if src.isErr() {
        ref c.errFile("{entryFile}", "cannot open {entryFile}");
        return c;
    }
    ref c.loadMain("{entryFile}", src.or(""));
    if !c.hasErrors() { ref c.checkAll(); }
    c
}

fn findLetBefore(view str text, view List<int> ls, int l0, view str varName) : (int, int) {
    var line = l0;
    while line >= 0 {
        let lt = lineAtOffset(text, ls, line);
        // Look for `let ... <varName>` on this line
        let pat = " {varName}";
        let vi = lt.find(pat);
        if vi != null {
            let after = vi + pat.len();
            if after >= lt.len() || !isIdentByte(lt.byteAt(after)) {
                let letAt = lt.find("let ");
                if letAt != null && letAt < vi && (letAt == 0 || !isIdentByte(lt.byteAt(letAt - 1))) {
                    let off = ls[line] + letAt;
                    return (off, off + 3);
                }
            }
        }
        line -= 1;
    }
    (-1, -1)
}

fn computeEditsForFile(view str text, view List<int> msgs, view List<int> lines, view List<int> cols, view List<str> msgTexts) : List<TextEdit> {
    var edits = List<TextEdit>();
    let ls = lineStartsOf(text);
    var seenImports = Map<str, int>();

    for idx in msgs {
        let l = lines[idx] - 1;
        let b = cols[idx] - 1;
        let msg = msgTexts[idx];
        if l < 0 || l >= ls.len() { continue; }
        let lt = lineAtOffset(text, ls, l);
        let lineStart = ls[l];

        // 1. Missing stdlib import
        if msg.contains("(the standard library's is ") {
            let names = betweenStr(msg, "(the standard library's is ", ": import ");
            if names != "" {
                let firstMod = names.split(" or ")[0];
                if !seenImports.has(firstMod) && !text.contains("import {firstMod};") {
                    ref seenImports.set(firstMod, 1);
                    var insLine = 0;
                    var i = 0;
                    while i < ls.len() {
                        let ltxt = lineAtOffset(text, ls, i);
                        if ltxt.startsWith("import ") { insLine = i + 1; } else if ltxt.startsWith("//") && insLine == i { insLine = i + 1; }
                        i += 1;
                    }
                    let off = insLine < ls.len() ? ls[insLine] : text.len();
                    ref edits.push(TextEdit { start: off, end: off, repl: "import {firstMod};\n" });
                }
            }
            continue;
        }

        // 2. `takes a reference: pass \`ref x\``
        if msg.contains(" takes a reference: pass `ref ") {
            let name = betweenStr(msg, "pass `ref ", "`");
            if name != "" && b >= 0 && b <= lt.len() && lt.sub(b, lt.len()).startsWith(name) {
                let off = lineStart + b;
                ref edits.push(TextEdit { start: off, end: off, repl: "ref " });
            }
            continue;
        }

        // 3. `: mark the call with ref (\`ref call(...)\`)`
        if msg.contains(": mark the call with ref (`ref ") {
            let call = betweenStr(msg, "(`ref ", "(...)`)");
            let at = nearestSub(lt, "{call}(", b);
            if call != "" && at >= 0 && !lt.sub(0, at).endsWith("ref ") {
                // Walk backwards across receiver chain `a.b.` if present
                var pos = at;
                while pos > 0 && lt.byteAt(pos - 1) == 46 {
                    pos -= 1;
                    while pos > 0 && isIdentByte(lt.byteAt(pos - 1)) { pos -= 1; }
                }
                if !lt.sub(0, pos).endsWith("ref ") {
                    let off = lineStart + pos;
                    ref edits.push(TextEdit { start: off, end: off, repl: "ref " });
                }
            }
            continue;
        }

        // 4. `: it is a let binding (use var)`
        if msg.endsWith(": it is a let binding (use var)") {
            let head = msg.sub(0, msg.len() - ": it is a let binding (use var)".len());
            let sp = head.rfind(" ");
            let vname = sp != null ? head.sub(sp + 1, head.len()) : head;
            let (s0, e0) = findLetBefore(text, ls, l, vname);
            if s0 >= 0 {
                ref edits.push(TextEdit { start: s0, end: e0, repl: "var" });
            }
            continue;
        }

        // 5. Explicit numeric conversion `(convert explicitly: T(x))`
        if msg.contains(" (convert explicitly: ") {
            let to = betweenStr(msg, "(convert explicitly: ", "(x))");
            if to != "" && b >= 0 && b < lt.len() {
                var e = b;
                while e < lt.len() && (isIdentByte(lt.byteAt(e)) || lt.byteAt(e) == 46) { e += 1; }
                if e > b {
                    let tok = lt.sub(b, e);
                    ref edits.push(TextEdit { start: lineStart + b, end: lineStart + e, repl: "{to}({tok})" });
                }
            }
            continue;
        }

        // 6. Unhandled result `unhandled result of type ...`
        if msg.startsWith("unhandled result of type ") && b >= 0 {
            let startOff = lineStart + b;
            let endOff = statementEndOffset(text, startOff);
            if endOff > startOff {
                ref edits.push(TextEdit { start: endOff, end: endOff, repl: ".expect(\"unhandled error\")" });
            }
            continue;
        }
    }
    edits
}

// applyNonOverlappingEdits sorts edits descending by offset, skips overlaps,
// and applies them to `text`.
fn applyNonOverlappingEdits(view str text, view List<TextEdit> edits0, ref int applied) : str {
    if edits0.len() == 0 { return "{text}"; }
    var edits = edits0.clone();
    // Insertion sort descending by start
    var i = 1;
    while i < edits.len() {
        let cur = edits[i];
        var j = i - 1;
        while j >= 0 && edits[j].start < cur.start {
            edits[j + 1] = edits[j];
            j -= 1;
        }
        edits[j + 1] = cur;
        i += 1;
    }
    var curText = "{text}";
    var minStart = curText.len() + 1;
    for ed in edits {
        if ed.end > minStart || ed.start < 0 || ed.end > curText.len() { continue; }
        curText = "{curText.sub(0, ed.start)}{ed.repl}{curText.sub(ed.end, curText.len())}";
        minStart = ed.start;
        applied += 1;
    }
    curText
}

fn checkAndFixFiles(view List<str> checkRoots, int maxPasses, bool doFormat) : FixResult {
    var res = FixResult {};
    if checkRoots.len() == 0 { return res; }
    let passes = maxPasses > 0 ? maxPasses : 1;

    for pass in 0..passes {
        res.passesRun = pass + 1;
        var allFiles = List<str>();
        var allLines = List<int>();
        var allCols = List<int>();
        var allMsgs = List<str>();
        var allWarns = List<bool>();
        var seenDiag = Map<str, int>();

        for rootFile in checkRoots {
            let c = runCheckerOnFile(rootFile);
            for k in 0..c.dMsg.len() {
                if c.dWarn[k] { continue; }
                let key = "{c.dFile[k]}:{c.dLine[k]}:{c.dCol[k]}:{c.dMsg[k]}";
                if seenDiag.has(key) { continue; }
                ref seenDiag.set(key, 1);
                ref allFiles.push(c.dFile[k]);
                ref allLines.push(c.dLine[k]);
                ref allCols.push(c.dCol[k]);
                ref allMsgs.push(c.dMsg[k]);
                ref allWarns.push(c.dWarn[k]);
            }
        }

        if allMsgs.len() == 0 {
            res.remaining = List<RemainDiag>();
            return res;
        }

        // Group diagnostics by file
        var byFile = Map<str, List<int>>();
        var fileList = List<str>();
        for k in 0..allMsgs.len() {
            let fp = allFiles[k];
            if fp == "" { continue; }
            let lstOpt = byFile.get(fp);
            if lstOpt == null {
                var lst = List<int>();
                ref lst.push(k);
                ref byFile.set(fp, lst);
                ref fileList.push(fp);
            } else {
                var lst = lstOpt;
                ref lst.push(k);
                ref byFile.set(fp, lst);
            }
        }

        var passFixes = 0;
        for fp in fileList {
            let textOpt = fs.readText(fp);
            if textOpt.isErr() { continue; }
            let orig = textOpt.or("");
            let idxs = byFile.get(fp) ?? List<int>();
            let edits = computeEditsForFile(orig, idxs, allLines, allCols, allMsgs);
            if edits.len() == 0 { continue; }
            var fileApplied = 0;
            var updated = applyNonOverlappingEdits(orig, edits, ref fileApplied);
            if fileApplied > 0 && updated != orig {
                if doFormat {
                    let fr = srcfmt.source(updated);
                    if fr.ok { updated = fr.out; }
                }
                if fs.write(fp, updated).isOk() {
                    passFixes += fileApplied;
                }
            }
        }

        res.fixesApplied += passFixes;
        if passFixes == 0 || pass == passes - 1 {
            // Re-run once if fixes were applied on the final pass, else record current diags
            if passFixes > 0 && pass == passes - 1 {
                var rem = List<RemainDiag>();
                var seen2 = Map<str, int>();
                for rootFile in checkRoots {
                    let c = runCheckerOnFile(rootFile);
                    for k in 0..c.dMsg.len() {
                        if c.dWarn[k] { continue; }
                        let key = "{c.dFile[k]}:{c.dLine[k]}:{c.dCol[k]}:{c.dMsg[k]}";
                        if seen2.has(key) { continue; }
                        ref seen2.set(key, 1);
                        ref rem.push(RemainDiag {
                            file: c.dFile[k], line: c.dLine[k], col: c.dCol[k], msg: c.dMsg[k], warn: c.dWarn[k],
                        });
                    }
                }
                res.remaining = rem;
            } else {
                var rem = List<RemainDiag>();
                for k in 0..allMsgs.len() {
                    ref rem.push(RemainDiag {
                        file: allFiles[k], line: allLines[k], col: allCols[k], msg: allMsgs[k], warn: allWarns[k],
                    });
                }
                res.remaining = rem;
            }
            return res;
        }
    }
    res
}
