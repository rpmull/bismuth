// tool_embed: std/embed_test.go — the standard library embedded in bic
// (stdpack.bi, written by genstd.bi) and how the checker resolves its
// modules per target OS.

import tests.t;
import tests.toolutil;
import ast;
import checker;
import complete;
import stdpack;
import std.io.fs;
import std.encoding.base64;

fn register(ref t.Suite s) {
    ref s.add("TestModules");
    ref s.add("TestModuleParts");
    ref s.add("TestUIFontData");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestModules" { TestModules(ref tt); return true; }
    if name == "TestModuleParts" { TestModuleParts(ref tt); return true; }
    if name == "TestUIFontData" { TestUIFontData(ref tt); return true; }
    false
}

fn embeddedPaths() : List<str> {
    var paths = List<str>();
    var k = 0;
    while k < stdpack.count() {
        ref paths.push(stdpack.path(k));
        k += 1;
    }
    paths
}

fn TestModules(ref t.T tt) {
    let mods = complete.stdModulesEmb(embeddedPaths());
    for want in ["std.core", "std.io.fs", "std.io.stdin", "std.net", "std.net.http", "std.net.tls", "std.os", "std.os.process", "std.time", "std.cli", "std.gfx", "std.gfx.image", "std.gfx.model", "std.io.compression.lz4", "std.ui", "std.gamepad", "std.db.sqlite", "std.rand", "std.noise", "std.collision", "std.io.compression.deflate", "std.io.compression.zlib", "std.io.compression.gzip", "std.crypto", "std.encoding.hex", "std.encoding.base64", "std.uuid", "std.encoding.json", "std.audio", "std.interop.com", "std.encoding.csv", "std.encoding.toml", "std.text.regex", "std.term.vt"] {
        if !mods.contains(want) { ref tt.errorf("missing module {want}"); }
    }
    for not in ["std.io", "std.db", "std.interop", "std.io.compression", "std.io.fs.fs_windows", "net", "fs", "std.encoding", "std.text", "std.term"] {
        if mods.contains(not) { ref tt.errorf("{not} listed as a module"); }
    }
}

// moduleFiles loads a std module as the checker does for a target OS and
// lists its files relative to std/; ok is false when it isn't a module.
fn moduleFiles(view str target, view str name, ref bool ok) : List<str> {
    var c = checker.newChecker(ast.newAst(), "", "{target}");
    toolutil.embeddedStd(ref c);
    c.soft = true;
    var out = List<str>();
    let m = ref c.loadStd("{name}");
    ok = m >= 0;
    if !ok { return out; }
    let dir = "std/{name.sub(4, name.len()).replace(".", "/")}/";
    for f in c.tr.fileNames {
        if f.startsWith(dir) && !f.sub(dir.len(), f.len()).contains("/") { ref out.push(f.sub(4, f.len())); }
    }
    out
}

fn TestModuleParts(ref t.T tt) {
    let cases = [
        ["linux", "io/fs/fs_linux.bi", "in"], ["linux", "io/fs/fs_unix.bi", "in"], ["linux", "io/fs/fs_windows.bi", ""],
        ["windows", "io/fs/fs_windows.bi", "in"], ["windows", "io/fs/fs_unix.bi", ""],
        ["darwin", "io/fs/fs_darwin.bi", "in"], ["darwin", "io/fs/fs_unix.bi", "in"], ["darwin", "io/fs/fs_linux.bi", ""],
    ];
    for c in cases {
        var ok = false;
        let files = moduleFiles(c[0], "std.io.fs", ref ok);
        if !ok {
            ref tt.errorf("{c[0]}: no std.io.fs module");
            return;
        }
        let got = files.contains(c[1]);
        if got != (c[2] == "in") { ref tt.errorf("{c[0]}: std.io.fs has {c[1]} = {got}, want {c[2] == "in"}"); }
    }
    for bad in ["fs", "std.io", "std.io.fs.fs_windows", "std", "std.", "std..net", "std.net/../os"] {
        var ok = false;
        moduleFiles("linux", bad, ref ok);
        if ok { ref tt.errorf("{bad} is importable"); }
    }
    var ok = false;
    let netFiles = moduleFiles("linux", "std.net", ref ok);
    if !ok { ref tt.errorf("no std.net module"); }
    // the module's own files for Linux: none from a sub-namespace
    // (net/http/...) or for another OS
    for k in netFiles {
        let own = k.startsWith("net/") && !k.sub(4, k.len()).contains("/");
        if !own || k.endsWith("_windows.bi") || k.endsWith("_darwin.bi") { ref tt.errorf("std.net has {k}"); }
    }
    for want in ["net/net.bi", "net/net_linux.bi", "net/net_unix.bi"] {
        if !netFiles.contains(want) { ref tt.errorf("std.net lacks {want}"); }
    }
}

// isB64Line matches ^\s+"([A-Za-z0-9+/=]+)",$ and leaves the group in g.
fn isB64Line(view str line, ref str g) : bool {
    var i = 0;
    while i < line.len() && (line.byteAt(i) == 32 || line.byteAt(i) == 9) { i += 1; }
    if i == 0 || i >= line.len() || line.byteAt(i) != 34 { return false; }
    if !line.endsWith("\",") { return false; }
    let body = line.sub(i + 1, line.len() - 2);
    if body.len() == 0 { return false; }
    var j = 0;
    while j < body.len() {
        let c = body.byteAt(j);
        let alnum = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57);
        if !alnum && c != 43 && c != 47 && c != 61 { return false; }
        j += 1;
    }
    g = body;
    true
}

// The built-in font in ui/fontdata.bi must be ui/fonts/InstrumentSans-UI.ttf,
// whose licence (ui/fonts/OFL.txt) it is distributed under.
fn TestUIFontData(ref t.T tt) {
    let src = fs.readText("../std/ui/fontdata.bi");
    if src.isErr() {
        ref tt.errorf("open ../std/ui/fontdata.bi: cannot read");
        return;
    }
    let ttf = fs.read("../std/ui/fonts/InstrumentSans-UI.ttf");
    if ttf.isErr() {
        ref tt.errorf("open ../std/ui/fonts/InstrumentSans-UI.ttf: cannot read");
        return;
    }
    if !fs.exists("../std/ui/fonts/OFL.txt") {
        ref tt.errorf("stat ../std/ui/fonts/OFL.txt: no such file or directory");
        return;
    }
    var b64 = StrBuf.new();
    for line in src.or("").split("\n") {
        var g = "";
        if isB64Line(line, ref g) { ref b64.write(g); }
    }
    let want = ttf.or(List<u8>());
    match base64.decode(b64.str()) {
        Ok(got) => {
            var same = got.len() == want.len();
            var i = 0;
            while same && i < got.len() {
                if got[i] != want[i] { same = false; }
                i += 1;
            }
            if !same { ref tt.errorf("ui/fontdata.bi holds {got.len()} bytes that differ from ui/fonts/InstrumentSans-UI.ttf ({want.len()} bytes)"); }
        },
        Err(e) => { ref tt.errorf("base64: {e}"); },
    }
    // ui/fonts is not compiled into bic
    for p in embeddedPaths() {
        if p == "ui/fonts/OFL.txt" || p.startsWith("ui/fonts/") { ref tt.errorf("ui/fonts is compiled into bic ({p})"); }
    }
}
