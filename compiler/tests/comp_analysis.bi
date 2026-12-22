// comp_analysis: compiler/analysis_test.go, against eanalysis and
// complete. The std is the embedded one (stdpack), as Go's std.Source{}.
// Paths are relative to compiler/, where the unit tests run.

import tests.t;
import tests.be_help as h;
import eanalysis;
import complete;
import stdpack;
import std.io.fs;
import std.os;

fn options(bool noLint, bool force) : eanalysis.AnalyzeOptions {
    var o = eanalysis.AnalyzeOptions {
        stdDir: "", embPaths: List<str>(), embSrcs: List<str>(), target: "linux", noLint: noLint,
        overlayPaths: List<str>(), overlayTexts: List<str>(), force: force,
    };
    var k = 0;
    while k < stdpack.count() {
        ref o.embPaths.push(stdpack.path(k));
        ref o.embSrcs.push(stdpack.source(k));
        k += 1;
    }
    o
}

// absDir is the absolute form of a directory relative to the working
// directory (filepath.Abs).
fn absDir(view str rel) : str {
    let pwd = os.env("PWD") ?? "";
    if pwd == "" { return rel; }
    "{pwd}/{rel}"
}

// glob lists dir/*.bi, sorted (filepath.Glob).
fn glob(view str dir) : List<str> {
    var out = List<str>();
    let names = fs.listDir(dir).or(List<str>());
    for n in sortStrs(names) {
        if n.endsWith(".bi") { ref out.push("{dir}/{n}"); }
    }
    out
}

fn sortStrs(view List<str> xs) : List<str> {
    var out = List<str>();
    for x in xs {
        var j = out.len();
        ref out.push(x);
        while j > 0 && less(x, out[j - 1]) {
            out[j] = out[j - 1];
            j -= 1;
        }
        out[j] = x;
    }
    out
}

fn less(view str a, view str b) : bool {
    var i = 0;
    while i < a.len() && i < b.len() {
        if a.byteAt(i) != b.byteAt(i) { return a.byteAt(i) < b.byteAt(i); }
        i += 1;
    }
    a.len() < b.len()
}

fn analyzeFile(ref t.T tt, view str path, ref bool ok) : eanalysis.Analysis {
    let src = match fs.readText(path) {
        Ok(s) => s,
        Err(_) => {
            ok = false;
            ref tt.errorf("cannot read {path}");
            ""
        },
    };
    ok = true;
    eanalysis.analyze(path, src, options(true, false))
}

// The test programs check cleanly, every resolved name points at a
// declaration that spells it, and analyzing again gives the same index.
fn TestAnalyzeTestPrograms(ref t.T tt) {
    let files = glob(absDir("../tests/run"));
    if files.len() == 0 {
        ref tt.skip("no test programs");
        return;
    }
    let host = h.hostOS();
    for f in files {
        // a program named for another OS (name_windows.bi) is analyzed
        // there, as check-programs.sh runs it only there
        var other = false;
        for o in ["linux", "windows", "darwin", "esp"] {
            if o != host && f.endsWith("_{o}.bi") { other = true; }
        }
        if other { continue; }
        var ok = false;
        var a = analyzeFile(ref tt, f, ref ok);
        if !ok { return; }
        if !a.parsed || !a.checked { ref tt.errorf("{f}: parsed={a.parsed} checked={a.checked}"); }
        var i = 0;
        while i < a.dMsg.len() {
            if !a.dWarn[i] { ref tt.errorf("{f}: unexpected error {a.dFile[i]}:{a.dLine[i]}:{a.dCol[i]}: {a.dMsg[i]}"); }
            i += 1;
        }
        if a.oLoc.len() == 0 { ref tt.errorf("{f}: empty index"); }
        i = 0;
        while i < a.oLoc.len() {
            let e = a.oEnt[i];
            let def = a.eDef[e];
            let name = a.eName[e];
            if def.file != "" {
                let df = ref a.file(def.file);
                if df < 0 {
                    ref tt.errorf("{f}: {name} defined in unreadable {def.file}");
                } else {
                    let src = a.fileList[df].src;
                    let off = a.fileList[df].offset(def.line, def.col);
                    if a.eKind[e] != eanalysis.EMODULE && (off < 0 || off + name.len() > src.len() || src.sub(off, off + name.len()) != name) {
                        ref tt.errorf("{f}: {name} at {eanalysis.locStr(a.oLoc[i])}: definition {eanalysis.locStr(def)} does not spell the name");
                    }
                }
            }
            i += 1;
        }
        let b = analyzeFile(ref tt, f, ref ok);
        if a.oLoc.len() != b.oLoc.len() || a.dMsg.len() != b.dMsg.len() {
            ref tt.errorf("{f}: second analysis differs: {a.oLoc.len()}/{b.oLoc.len()} occurrences, {a.dMsg.len()}/{b.dMsg.len()} diagnostics");
        }
    }
}

// A program marked "// run: bic shader" gets its error from bic shader,
// not from checking, as tests/rt_run.bi runs it (#737).
fn TestAnalyzeErrorPrograms(ref t.T tt) {
    for f in glob(absDir("../tests/errors")) {
        if fs.readText(f).or("").contains("// run: bic shader") { continue; }
        var ok = false;
        let a = analyzeFile(ref tt, f, ref ok);
        if !ok { return; }
        var errs = 0;
        for w in a.dWarn {
            if !w { errs += 1; }
        }
        if errs == 0 { ref tt.errorf("{f}: expected errors"); }
    }
}

fn TestMemberCompletions(ref t.T tt) {
    let src = "struct P \{ int hp; str name; \}\nimpl P \{ fn heal(ref self) \{ self.hp = 1; \} \}\nfn main() \{\n    var p = P \{ hp: 1, name: \"x\" \};\n    p.bilsCompletionMarker;\n\}\n";
    var a = eanalysis.analyze("/tmp/x.bi", src, options(false, true));
    var ok = false;
    let cs = complete.memberCompletions(ref a, eanalysis.mkLoc("/tmp/x.bi", 5, 6), ref ok);
    if !ok {
        ref tt.errorf("no receiver type at the dot");
        return;
    }
    for w in ["hp", "name", "heal"] {
        var found = false;
        for c in cs {
            if c.label == w { found = true; }
        }
        if !found { ref tt.errorf("missing {w}"); }
    }
}

// The big-copy hint is not given for a function that is spawned (spawn
// refuses view arguments), with spawn or as an async call passed where a
// Task is expected (join), and still is for one called plainly (#279,
// #289).
fn TestCopyHintSpawned(ref t.T tt) {
    let src = "struct Big \{ int a; int b; int c; int d; int e; int f; int g; int h; int i; \}\nasync fn spawned(Big b) : int \{ b.a \}\nasync fn lazy(Big d) : int \{ d.b \}\nfn plain(Big c) : int \{ c.c \}\nfn main() \{\n    let big = Big \{ a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9 \};\n    let t = spawn spawned(big);\n    let (x, y) = await join(lazy(big), lazy(big));\n    print(\"\{await t\} \{x + y\} \{plain(big)\}\");\n\}\n";
    let a = eanalysis.analyze("/tmp/copyhint.bi", src, options(true, true));
    var hints = List<str>();
    var i = 0;
    while i < a.dMsg.len() {
        if !a.dWarn[i] { ref tt.errorf("unexpected error {a.dLine[i]}:{a.dCol[i]}: {a.dMsg[i]}"); }
        if a.dMsg[i].contains("bytes; consider `view") { ref hints.push(a.dMsg[i]); }
        i += 1;
    }
    if hints.len() != 1 || !hints[0].startsWith("parameter c copies") { ref tt.errorf("copy hints {hints}, want only plain's parameter c"); }
}

// The big-copy hint is only given for a parameter the body just reads:
// one it changes, passes by ref, calls a ref method on or hands on whole
// (returned, stored in a field or a list, bound to a local) needs its own
// copy, which view would not compile or would make anyway.
fn TestCopyHintOwned(ref t.T tt) {
    let src = "struct Big \{ f32 a; f32 b; f32 c; f32 d; f32 e; f32 f; f32 g; f32 h; f32 i; f32 j; f32 k; f32 l; f32 m; f32 n; f32 o; f32 p; f32 q; f32 r; \}\nstruct Holder \{ Big b; \}\nimpl Big \{\n    fn bump(ref self) \{ self.a = self.a + 1.0; \}\n    fn peek(view self) : f32 \{ self.a \}\n\}\nfn bumpIt(ref Big y) \{ y.a = 2.0; \}\nfn look(view Big y) : f32 \{ y.c \}\nfn readOnly(Big r) : f32 \{ r.a + r.peek() + look(r) \}\nfn mutated(Big x) : f32 \{ x.a = x.a + 1.0; x.a \}\nfn refPassed(Big x) : f32 \{ bumpIt(ref x); x.a \}\nfn refMethod(Big x) : f32 \{ ref x.bump(); x.a \}\nfn moved(Big x) : Holder \{ Holder \{ b: x \} \}\nfn returned(Big x) : Big \{ x \}\nfn pushed(Big x) : int \{ var List<Big> l = List<Big>(); ref l.push(x); l.len() \}\nfn main() \{\n    let b = returned(Big \{ a: 1.0, b: 0.0, c: 0.0, d: 0.0, e: 0.0, f: 0.0, g: 0.0, h: 0.0, i: 0.0, j: 0.0, k: 0.0, l: 0.0, m: 0.0, n: 0.0, o: 0.0, p: 0.0, q: 0.0, r: 0.0 \});\n    print(\"\{readOnly(b)\} \{mutated(b)\} \{refPassed(b)\} \{refMethod(b)\} \{moved(b).b.a\} \{pushed(b)\}\");\n\}\n";
    let a = eanalysis.analyze("/tmp/copyowned.bi", src, options(true, true));
    var hints = List<str>();
    var i = 0;
    while i < a.dMsg.len() {
        if !a.dWarn[i] { ref tt.errorf("unexpected error {a.dLine[i]}:{a.dCol[i]}: {a.dMsg[i]}"); }
        if a.dMsg[i].contains("bytes; consider `view") { ref hints.push(a.dMsg[i]); }
        i += 1;
    }
    if hints.len() != 1 || !hints[0].startsWith("parameter r copies") { ref tt.errorf("copy hints {hints}, want only readOnly's parameter r"); }
}

// One failure gives one error: a call or name that failed to check leaves
// its value void, and neither the expressions built on it nor the lambdas
// passed to it report errors of their own.
fn TestNoFollowOnErrors(ref t.T tt) {
    let src = "fn main() \{\n    let List<int> xs = [1, 2];\n    let y = xs.nosuch(x => x + 1);\n    print(\"\{y\}\");\n    let z = undefinedName;\n    let w = z + 1;\n    print(\"\{w\} \{z.len()\}\");\n    let arr = [1, 2, 3];\n    let q = arr.asSlice().toList();\n    print(\"\{q.filter(x => x % 2 == 0).map(x => x * x)\}\");\n\}\n";
    let a = eanalysis.analyze("/tmp/followon.bi", src, options(true, true));
    var errs = List<str>();
    var i = 0;
    while i < a.dMsg.len() {
        if !a.dWarn[i] { ref errs.push("{a.dLine[i]}: {a.dMsg[i]}"); }
        i += 1;
    }
    if errs.len() != 3 || !errs[0].startsWith("3: ") || !errs[1].startsWith("5: ") || !errs[2].startsWith("9: ") {
        ref tt.errorf("errors {errs}, want one each on lines 3, 5 and 9");
    }
}
