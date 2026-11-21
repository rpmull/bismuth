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
        for o in ["linux", "windows", "darwin"] {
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

fn TestAnalyzeErrorPrograms(ref t.T tt) {
    for f in glob(absDir("../tests/errors")) {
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
