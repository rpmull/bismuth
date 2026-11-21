// comp_stdfamily: compiler/stdfamily_test.go. The std gets an extra
// module, std.fam, whose structs extend one another (Go's famSource).

import tests.t;
import tests.be_help as h;
import tests.comp_help as ch;

// A std module's struct families are known before calls are compiled, so
// Derived's vtable holds its slots. (tests/run/audio_mix.bi runs calls
// through std.audio's Backend family end to end.)
fn TestStdFamilies(ref t.T tt) {
    let dir = ch.writeFiles(tt, ["main.bi"], ["import std.fam;\nfn main() \{\n    let b = fam.make();\n    print(\"\{b.name()\} \{b.loud()\}\");\n\}\n"]);
    var cfg = ch.noLint();
    ref cfg.stdPaths.push("fam/fam.bi");
    ref cfg.stdSrcs.push("struct Base \{
    virtual fn name(view self) : str;
    virtual fn loud(view self) : bool \{ false \}
\}
fn make() : Shared<Base> \{ new Derived \{ n: 1 \} \}
");
    ref cfg.stdPaths.push("fam/derived.bi");
    ref cfg.stdSrcs.push("struct Derived : Base \{
    int n;
    fn name(view self) : str \{ \"derived\" \}
    fn loud(view self) : bool \{ true \}
\}
");
    let res = ch.compileFile("{dir}/main.bi", "linux", cfg);
    h.cleanup(dir);
    if res.hasErrors() {
        ref tt.errorf(res.diags());
        return;
    }
    let ir = res.irText();
    // Derived's vtable: parent, drop, then its two slots
    if !hasVtable(ir) { ref tt.errorf("Derived's vtable lacks its slots:\n{ir}"); }
}

// hasVtable matches `global @\.vt\.Derived\S* size=32 `.
fn hasVtable(view str ir) : bool {
    let key = "global @.vt.Derived";
    var from = 0;
    loop {
        let f = ir.find(key, from);
        if f == null { return false; }
        var i = f + key.len();
        while i < ir.len() && !isSpace(int(ir.byteAt(i))) { i += 1; }
        if i + 9 <= ir.len() && ir.sub(i, i + 9) == " size=32 " { return true; }
        from = f + 1;
    }
    false
}

fn isSpace(int c) : bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12 }
