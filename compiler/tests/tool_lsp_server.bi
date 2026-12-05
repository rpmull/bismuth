// tool_lsp_server: lsp/server_test.go — the language server (mlsp),
// driven in-process: requests and notifications go through
// Server.handle, the server's dispatch without the JSON-RPC framing, and
// the diagnostics a document's timer would publish come from
// Server.publishParams.

import tests.t;
import tests.toolutil;
import mlsp.server;
import mlsp.pos;
import mlsp.rpc;
import eanalysis;
import stdpack;
import stddirs;
import std.encoding.json;
import std.io.fs;
import std.os;

fn register(ref t.Suite s) {
    ref s.add("TestDiagnosticsAndEdits");
    ref s.add("TestHoverDefinitionReferences");
    ref s.add("TestCompletionAndSignatures");
    ref s.add("TestSymbolsFormattingRename");
    ref s.add("TestStdDocuments");
    ref s.add("TestPositionsUTF16");
    ref s.add("TestWindowsDriveURIs");
    ref s.add("TestCodeActions");
    ref s.add("TestTypeHoverLinks");
    ref s.add("TestStdFilesEmbedded");
    ref s.add("TestEditsKeepTheBase");
    ref s.add("TestAnalysisOnBaseMatchesWhole");
    ref s.add("TestDocumentsShareABase");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestDiagnosticsAndEdits" { TestDiagnosticsAndEdits(ref tt); return true; }
    if name == "TestHoverDefinitionReferences" { TestHoverDefinitionReferences(ref tt); return true; }
    if name == "TestCompletionAndSignatures" { TestCompletionAndSignatures(ref tt); return true; }
    if name == "TestSymbolsFormattingRename" { TestSymbolsFormattingRename(ref tt); return true; }
    if name == "TestStdDocuments" { TestStdDocuments(ref tt); return true; }
    if name == "TestPositionsUTF16" { TestPositionsUTF16(ref tt); return true; }
    if name == "TestWindowsDriveURIs" { TestWindowsDriveURIs(ref tt); return true; }
    if name == "TestCodeActions" { TestCodeActions(ref tt); return true; }
    if name == "TestTypeHoverLinks" { TestTypeHoverLinks(ref tt); return true; }
    if name == "TestStdFilesEmbedded" { TestStdFilesEmbedded(ref tt); return true; }
    if name == "TestEditsKeepTheBase" { TestEditsKeepTheBase(ref tt); return true; }
    if name == "TestAnalysisOnBaseMatchesWhole" { TestAnalysisOnBaseMatchesWhole(ref tt); return true; }
    if name == "TestDocumentsShareABase" { TestDocumentsShareABase(ref tt); return true; }
    false
}

const SAMPLE = "import math2;

// A player in the arena.
struct Player \{
    str  name;
    int  hp = 100;
\}

impl Player \{
    // Takes damage.
    fn takeHit(ref self, int dmg) \{
        self.hp = self.hp - dmg;
    \}
\}

fn heal(ref Player p, int amount) \{
    p.hp = p.hp + amount;
\}

fn main() \{
    var p = Player \{ name: \"ryan\" \};
    ref p.takeHit(30);
    heal(ref p, 5);
    let total = math2.double(p.hp);
    print(\"\{p.name\} has \{total\}\");
\}
";

const SAMPLE_MATH = "// Small helpers.
fn double(int x) : int \{ x * 2 \}
";

const PRINT_LINE = "    print(\"\{p.name\} has \{total\}\");";

// Client is a server session with its workspace, a temporary directory
// holding main.bi and math2.bi.
struct Client {
    server.Server s;
    str dir;
    bool ok;
}

fn startServer(ref t.T tt) : Client {
    let dir = toolutil.tempDir();
    var c = Client { s: server.newServer(server.Options { delayMs: 10, logPath: "", stdDir: "{dir}/.cache", stdSrc: "", embPaths: List<str>(), embSrcs: List<str>() }), dir: dir, ok: true };
    var k = 0;
    while k < stdpack.count() {
        ref c.s.opt.embPaths.push(stdpack.path(k));
        ref c.s.opt.embSrcs.push(stdpack.source(k));
        k += 1;
    }
    if toolutil.write("{dir}/main.bi", SAMPLE) != "" || toolutil.write("{dir}/math2.bi", SAMPLE_MATH) != "" {
        ref tt.errorf("cannot write the workspace in {dir}");
        c.ok = false;
        return c;
    }
    ref c.call(ref tt, "initialize", "\{\"rootUri\":{rpc.jstr(pos.pathToURI(dir))},\"capabilities\":\{\"textDocument\":\{\"documentSymbol\":\{\"hierarchicalDocumentSymbolSupport\":true\},\"completion\":\{\"completionItem\":\{\"snippetSupport\":true\}\}\}\}\}");
    ref c.notify(ref tt, "initialized", "\{\}");
    c
}

fn parse(ref t.T tt, view str what, view str text) : json.Value {
    match json.parse(text) {
        Ok(v) => v,
        Err(e) => {
            ref tt.errorf("{what}: decoding {text}: {e.message()}");
            json.Value.Null
        },
    }
}

impl Client {
    // send runs a request or notification; known is false for a method
    // the server doesn't handle.
    fn send(ref self, ref t.T tt, view str method, view str params) : server.Result {
        let p = parse(ref tt, method, params);
        var known = false;
        let r = ref self.s.handle(method, p, ref known);
        if !known { return server.fail(rpc.CODE_METHOD_NOT_FOUND, "unsupported method {method}"); }
        r
    }

    fn notify(ref self, ref t.T tt, view str method, view str params) { ref self.send(ref tt, method, params); }

    // call sends a request and decodes its result; isErr in r for an error.
    fn call(ref self, ref t.T tt, view str method, view str params) : json.Value {
        var err = false;
        let r = ref self.callErr(ref tt, method, params, ref err);
        r
    }

    fn callErr(ref self, ref t.T tt, view str method, view str params, ref bool isErr) : json.Value {
        let r = ref self.send(ref tt, method, params);
        isErr = r.isErr;
        if r.isErr { return json.Value.Null; }
        parse(ref tt, method, r.json)
    }

    // diagnostics are what the server publishes for uri.
    fn diagnostics(ref self, ref t.T tt, view str uri) : json.Value {
        var send = false;
        let params = ref self.s.publishParams(uri, ref send);
        if !send {
            ref tt.errorf("no diagnostics for {uri}");
            return json.array();
        }
        let p = parse(ref tt, "publishDiagnostics", params);
        if (p["uri"].str() ?? "") != uri { ref tt.errorf("diagnostics for {p["uri"].str() ?? ""}, not {uri}"); }
        p["diagnostics"]
    }

    fn open(ref self, ref t.T tt, view str path, view str text) : str {
        let uri = pos.pathToURI(path);
        ref self.notify(ref tt, "textDocument/didOpen", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)},\"languageId\":\"bismuth\",\"version\":1,\"text\":{rpc.jstr(text)}\}\}");
        uri
    }

    fn cleanup(view self) { toolutil.removeAll(self.dir); }
}

// Position is an LSP position.
struct Position {
    int line;
    int character;
}

fn jpos(view Position p) : str { "\{\"line\":{p.line},\"character\":{p.character}\}" }

fn posStr(view Position p) : str { "\{{p.line} {p.character}\}" }

// posOf finds the n-th (0-based) occurrence of needle in text and returns
// its LSP position plus off bytes.
fn posOf(view str text, view str needle, int n, int off) : Position {
    var i = -1;
    var k = 0;
    while k <= n {
        let j = text.find(needle, i + 1);
        if j == null { panic("needle not found: {needle}"); }
        i = j;
        k += 1;
    }
    i += off;
    var line = 0;
    var lineStart = 0;
    var x = 0;
    while x < i {
        if text.byteAt(x) == 10 {
            line += 1;
            lineStart = x + 1;
        }
        x += 1;
    }
    Position { line: line, character: i - lineStart }
}

fn at(view str uri, view Position p) : str { "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\},\"position\":{jpos(p)}\}" }

fn startOf(view json.Value r) : Position {
    Position { line: r["start"]["line"].int() ?? -1, character: r["start"]["character"].int() ?? -1 }
}

fn labels(view json.Value list) : List<str> {
    var out = List<str>();
    for it in list["items"] { ref out.push(it["label"].str() ?? ""); }
    out
}

fn TestDiagnosticsAndEdits(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    let uri = ref c.open(ref tt, "{c.dir}/main.bi", SAMPLE);
    let ds0 = ref c.diagnostics(ref tt, uri);
    if ds0.len() != 0 {
        ref tt.errorf("expected no diagnostics, got {ds0.toJson()}");
        c.cleanup();
        return;
    }
    // introduce a type error with an incremental edit
    let p = posOf(SAMPLE, "heal(ref p, 5)", 0, 12);
    let end = Position { line: p.line, character: p.character + 1 };
    ref c.notify(ref tt, "textDocument/didChange", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)},\"version\":2\},\"contentChanges\":[\{\"range\":\{\"start\":{jpos(p)},\"end\":{jpos(end)}\},\"text\":\"\\\"five\\\"\"\}]\}");
    var ds = ref c.diagnostics(ref tt, uri);
    if ds.len() == 0 || (ds[0]["severity"].int() ?? 0) != 1 || startOf(ds[0]["range"]).line != p.line {
        ref tt.errorf("expected an error on line {p.line}, got {ds.toJson()}");
        c.cleanup();
        return;
    }
    // an error in an imported module shows at the import
    ref c.open(ref tt, "{c.dir}/math2.bi", "fn double(int x) : int \{ x * \"2\" \}\n");
    ds = ref c.diagnostics(ref tt, uri);
    if ds.len() < 2 { ref tt.errorf("expected the edit's error and the import's, got {ds.toJson()}"); }
    var found = false;
    for d in ds {
        if startOf(d["range"]).line == 0 && (d["message"].str() ?? "").contains("math2.bi:1:") { found = true; }
    }
    if !found { ref tt.errorf("expected the imported module's error at the import, got {ds.toJson()}"); }
    c.cleanup();
}

fn TestHoverDefinitionReferences(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    let uri = ref c.open(ref tt, "{c.dir}/main.bi", SAMPLE);
    ref c.diagnostics(ref tt, uri);

    var h = ref c.call(ref tt, "textDocument/hover", at(uri, posOf(SAMPLE, "takeHit(30)", 0, 2)));
    var hv = h["contents"]["value"].str() ?? "";
    if !hv.contains("fn takeHit(ref self, int dmg)") || !hv.contains("Takes damage.") { ref tt.errorf("method hover: {rpc.goQuote(hv)}"); }
    h = ref c.call(ref tt, "textDocument/hover", at(uri, posOf(SAMPLE, "total", 0, 1)));
    hv = h["contents"]["value"].str() ?? "";
    if !hv.contains("let i64 total") { ref tt.errorf("variable hover: {rpc.goQuote(hv)}"); }
    h = ref c.call(ref tt, "textDocument/hover", at(uri, posOf(SAMPLE, "Player \{", 1, 0)));
    hv = h["contents"]["value"].str() ?? "";
    if !hv.contains("struct Player \{") || !hv.contains("A player in the arena.") { ref tt.errorf("type hover: {rpc.goQuote(hv)}"); }

    var locs = ref c.call(ref tt, "textDocument/definition", at(uri, posOf(SAMPLE, "heal(ref p", 0, 1)));
    let healAt = posOf(SAMPLE, "heal", 0, 0);
    if locs.len() != 1 || posStr(startOf(locs[0]["range"])) != posStr(healAt) { ref tt.errorf("definition of heal: {locs.toJson()}"); }
    locs = ref c.call(ref tt, "textDocument/definition", at(uri, posOf(SAMPLE, "math2.double", 0, 7)));
    if locs.len() != 1 || !(locs[0]["uri"].str() ?? "").endsWith("/math2.bi") || startOf(locs[0]["range"]).line != 1 {
        ref tt.errorf("definition in another module: {locs.toJson()}");
    }
    locs = ref c.call(ref tt, "textDocument/definition", at(uri, posOf(SAMPLE, "print(", 0, 1)));
    if locs.len() != 1 || !(locs[0]["uri"].str() ?? "").contains("/.cache/") || !(locs[0]["uri"].str() ?? "").endsWith("core/core.bi") {
        ref tt.errorf("definition in std: {locs.toJson()}");
    }
    // an editor that opens only project files reads the std file from the server
    let stdUri = locs[0]["uri"].str() ?? "";
    let src = ref c.call(ref tt, "bismuth/source", "\{\"textDocument\":\{\"uri\":{rpc.jstr(stdUri)}\}\}");
    if (src["path"].str() ?? "") != "std/core/core.bi" || !(src["source"].str() ?? "").contains("fn print(") {
        ref tt.errorf("bismuth/source of {stdUri}: {src["path"].toJson()}");
    }
    let mainSrc = ref c.call(ref tt, "bismuth/source", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\}\}");
    if !mainSrc.isNull() { ref tt.errorf("bismuth/source of a project file: {mainSrc.toJson()}"); }
    let escape = "{stdUri.sub(0, stdUri.len() - 12)}../../../main.bi";
    let escSrc = ref c.call(ref tt, "bismuth/source", "\{\"textDocument\":\{\"uri\":{rpc.jstr(escape)}\}\}");
    if !escSrc.isNull() { ref tt.errorf("bismuth/source outside the std folder: {escSrc.toJson()}"); }

    let refs = ref c.call(ref tt, "textDocument/references", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\},\"position\":{jpos(posOf(SAMPLE, "hp = 100", 0, 0))},\"context\":\{\"includeDeclaration\":true\}\}");
    // declaration, self.hp twice, p.hp twice, p.hp in main
    if refs.len() != 6 { ref tt.errorf("references to hp: {refs.len()} {refs.toJson()}"); }
    c.cleanup();
}

fn TestCompletionAndSignatures(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    let text = SAMPLE.replace(PRINT_LINE, "    p.\n");
    let uri = ref c.open(ref tt, "{c.dir}/main.bi", text);
    ref c.diagnostics(ref tt, uri);

    var list = ref c.call(ref tt, "textDocument/completion", at(uri, posOf(text, "    p.\n", 0, 6)));
    var ls = labels(list);
    for want in ["name", "hp", "takeHit"] {
        if !ls.contains(want) { ref tt.errorf("member completion lacks {want}: {ls.join(" ")}"); }
    }
    list = ref c.call(ref tt, "textDocument/completion", at(uri, posOf(text, "math2.double", 0, 6)));
    ls = labels(list);
    if !ls.contains("double") { ref tt.errorf("module completion lacks double: {ls.join(" ")}"); }
    list = ref c.call(ref tt, "textDocument/completion", at(uri, posOf(text, "let total", 0, 4)));
    ls = labels(list);
    for want in ["p", "heal", "Player", "print", "List", "while"] {
        if !ls.contains(want) { ref tt.errorf("scope completion lacks {want}"); }
    }

    let text2 = SAMPLE.replace(PRINT_LINE, "    heal(ref p, ");
    let uri2 = ref c.open(ref tt, "{c.dir}/other.bi", text2);
    var sh = ref c.call(ref tt, "textDocument/signatureHelp", at(uri2, posOf(text2, "heal(ref p, \n", 0, 12)));
    if sh["signatures"].len() != 1 || (sh["activeParameter"].int() ?? -1) != 1 || sh["signatures"][0]["parameters"].len() != 2 {
        ref tt.errorf("signature help: {sh.toJson()}");
    }
    sh = ref c.call(ref tt, "textDocument/signatureHelp", at(uri2, posOf(text2, "takeHit(30)", 0, 8)));
    if sh["signatures"].len() != 1 || sh["signatures"][0]["parameters"].len() != 1 || (sh["signatures"][0]["parameters"][0]["label"].str() ?? "") != "int dmg" {
        ref tt.errorf("method signature help: {sh.toJson()}");
    }
    c.cleanup();
}

fn TestSymbolsFormattingRename(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    let messy = SAMPLE.replace("        self.hp = self.hp - dmg;", "  self.hp = self.hp - dmg;   ");
    let uri = ref c.open(ref tt, "{c.dir}/main.bi", messy);
    ref c.diagnostics(ref tt, uri);
    let td = "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\}\}";

    let syms = ref c.call(ref tt, "textDocument/documentSymbol", td);
    var names = List<str>();
    for s in syms { ref names.push(s["name"].str() ?? ""); }
    if names.join(",") != "Player,impl Player,heal,main" { ref tt.errorf("document symbols: {names.join(" ")}"); }

    let edits = ref c.call(ref tt, "textDocument/formatting", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\},\"options\":\{\"tabSize\":4,\"insertSpaces\":true\}\}");
    if edits.len() != 1 || (edits[0]["newText"].str() ?? "") != "        self.hp = self.hp - dmg;\n" { ref tt.errorf("formatting: {edits.toJson()}"); }

    var isErr = false;
    let we = ref c.callErr(ref tt, "textDocument/rename", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\},\"position\":{jpos(posOf(messy, "amount", 0, 0))},\"newName\":\"healing\"\}", ref isErr);
    if isErr {
        ref tt.errorf("rename refused");
        c.cleanup();
        return;
    }
    let n = we["changes"][uri].len();
    if n != 2 { ref tt.errorf("rename amount: {n} edits {we.toJson()}"); }
    ref c.callErr(ref tt, "textDocument/prepareRename", at(uri, posOf(messy, "print(", 0, 0)), ref isErr);
    if !isErr { ref tt.errorf("renaming a std function should be refused"); }

    let ws = ref c.call(ref tt, "workspace/symbol", "\{\"query\":\"dbl\"\}");
    if ws.len() != 1 || (ws[0]["name"].str() ?? "") != "double" { ref tt.errorf("workspace symbols: {ws.toJson()}"); }

    let hints = ref c.call(ref tt, "textDocument/inlayHint", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\},\"range\":\{\"start\":\{\"line\":0,\"character\":0\},\"end\":\{\"line\":100,\"character\":0\}\}\}");
    if hints.len() != 2 || (hints[0]["label"].str() ?? "") != "Player" || (hints[1]["label"].str() ?? "") != "i64" { ref tt.errorf("inlay hints: {hints.toJson()}"); }

    let toks = ref c.call(ref tt, "textDocument/semanticTokens/full", td);
    let nd = toks["data"].len();
    if nd == 0 || nd % 5 != 0 { ref tt.errorf("semantic tokens: {toks["data"].toJson()}"); }
    c.cleanup();
}

// stdText is the std file a uri names, as bismuth/source serves it.
fn stdText(ref t.T tt, ref Client c, view str uri) : str {
    let src = ref c.call(ref tt, "bismuth/source", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\}\}");
    let text = src["source"].str() ?? "";
    if text == "" { ref tt.errorf("bismuth/source of {uri}: {src.toJson()}"); }
    text
}

// An editor that shows a std file read only (by bismuth/source) without
// opening it asks about it by its uri in the std folder: tokens, hover,
// symbols and definitions answer as for the std module the file is in.
fn TestStdDocuments(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    let uri = ref c.open(ref tt, "{c.dir}/main.bi", SAMPLE);
    let locs = ref c.call(ref tt, "textDocument/definition", at(uri, posOf(SAMPLE, "print(", 0, 1)));
    let core = locs[0]["uri"].str() ?? "";
    if !core.endsWith("/core/core.bi") {
        ref tt.errorf("definition in std: {locs.toJson()}");
        c.cleanup();
        return;
    }
    let coreText = ref stdText(ref tt, ref c, core);
    let td = "\{\"textDocument\":\{\"uri\":{rpc.jstr(core)}\}\}";

    let toks = ref c.call(ref tt, "textDocument/semanticTokens/full", td);
    let nd = toks["data"].len();
    if nd < 50 || nd % 5 != 0 { ref tt.errorf("semantic tokens of core.bi: {nd} numbers"); }

    let h = ref c.call(ref tt, "textDocument/hover", at(core, posOf(coreText, "fn print(", 0, 3)));
    let hv = h["contents"]["value"].str() ?? "";
    if !hv.contains("fn print(str s)") { ref tt.errorf("hover in core.bi: {rpc.goQuote(hv)}"); }

    let syms = ref c.call(ref tt, "textDocument/documentSymbol", td);
    var names = List<str>();
    for sy in syms { ref names.push(sy["name"].str() ?? ""); }
    if !names.contains("print") || !names.contains("eprint") { ref tt.errorf("document symbols of core.bi: {names.join(" ")}"); }

    // into another file of the same module
    var d = ref c.call(ref tt, "textDocument/definition", at(core, posOf(coreText, "stdoutWrite(s)", 0, 2)));
    if d.len() != 1 || (d[0]["uri"].str() ?? "") != "{core.sub(0, core.len() - 7)}str.bi" { ref tt.errorf("definition of stdoutWrite from core.bi: {d.toJson()}"); } else {
        let strText = ref stdText(ref tt, ref c, d[0]["uri"].str() ?? "");
        if posStr(startOf(d[0]["range"])) != posStr(posOf(strText, "fn stdoutWrite", 0, 3)) { ref tt.errorf("stdoutWrite at {d[0]["range"].toJson()}"); }
    }

    // a module outside the prelude, into a file for this OS only
    let root = core.sub(0, core.len() - 12);
    let fsUri = "{root}io/fs/fs.bi";
    let fsText = ref stdText(ref tt, ref c, fsUri);
    d = ref c.call(ref tt, "textDocument/definition", at(fsUri, posOf(fsText, "sysOpen(path, flags", 0, 1)));
    let want = if (os.env("OS") ?? "") == "Windows_NT" { "fs_windows.bi" } else { "fs_unix.bi" };
    if d.len() != 1 || !(d[0]["uri"].str() ?? "").endsWith("/io/fs/{want}") { ref tt.errorf("definition of sysOpen from fs.bi: {d.toJson()}"); }
    // a file for another OS is checked for that OS
    let winToks = ref c.call(ref tt, "textDocument/semanticTokens/full", "\{\"textDocument\":\{\"uri\":{rpc.jstr("{root}io/fs/fs_windows.bi")}\}\}");
    if winToks["data"].len() < 50 { ref tt.errorf("semantic tokens of fs_windows.bi: {winToks["data"].len()} numbers"); }

    // the project's own documents are still theirs, and nothing past the std folder is read
    let mainToks = ref c.call(ref tt, "textDocument/semanticTokens/full", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\}\}");
    if mainToks["data"].len() == 0 { ref tt.errorf("semantic tokens of main.bi went missing"); }
    let escape = "{root}../../main.bi";
    let esc = ref c.call(ref tt, "textDocument/semanticTokens/full", "\{\"textDocument\":\{\"uri\":{rpc.jstr(escape)}\}\}");
    if !esc.isNull() { ref tt.errorf("semantic tokens past the std folder: {esc.toJson()}"); }
    c.cleanup();
}

fn TestPositionsUTF16(ref t.T tt) {
    let line = "let s = \"é😀\"; x";
    let b = line.find("x") ?? -1;
    let u = pos.byteToUnits(line, b, false);
    if u != 15 {
        ref tt.errorf("utf-16 units: {u}");
        return;
    }
    if pos.unitsToByte(line, u, false) != b { ref tt.errorf("round trip"); }
}

// TestWindowsDriveURIs: a Windows file URI's path starts at its drive, C:/dir,
// not /C:/dir, which Windows reads as relative to the working directory, so
// bils looked for the imports beside a file in the wrong folder (#617).
fn TestWindowsDriveURIs(ref t.T tt) {
    let List<str> uris = ["file:///C:/Projects/lib_test/main.bi", "file:///c%3A/Projects/lib%20test/main.bi", "file:///D:/", "file:///home/ryan/main.bi", "file:///C:dir/x.bi"];
    let List<str> wants = ["C:/Projects/lib_test/main.bi", "c:/Projects/lib test/main.bi", "D:", "/home/ryan/main.bi", "/C:dir/x.bi"];
    for i in 0..uris.len() {
        let got = pos.uriToPath(uris[i]);
        if got != wants[i] { ref tt.errorf("uriToPath({uris[i]}) = {got}, want {wants[i]}"); }
    }
    let back = pos.pathToURI("C:/Projects/lib_test/main.bi");
    if back != "file:///C:/Projects/lib_test/main.bi" { ref tt.errorf("pathToURI = {back}"); }
    if pos.uriToPath(back) != "C:/Projects/lib_test/main.bi" { ref tt.errorf("round trip: {pos.uriToPath(back)}"); }
}

const FIXES = "// Problems with quick fixes.

fn needsRef(ref int x) \{ x += 1; \}

fn mayFail() : int ! str \{ 1 \}

fn tryIt() : void ! str \{
    mayFail();
\}

fn Bad_name() \{ \}

fn main() \{
    let t = fs.readText(\"x\").or(\"\");
    var List<int> xs = [1];
    xs.push(2);
    let n = 1;
    n = 2;
    var k = 0;
    needsRef(k);
    mayFail();
    let int a = 1;
    let i32 b = a;
    Bad_name();
    print(\"\{t\}\{xs\}\{n\}\{k\}\{b\}\");
\}
";

// applyAction applies a quick fix's edits to text, for one document.
fn applyAction(ref t.T tt, view json.Value action, view str uri, view str text) : str {
    var edits = action["edit"]["changes"][uri];
    var out = "{text}";
    // last edit first, so earlier positions stay put
    var k = edits.len() - 1;
    while k >= 0 {
        let e = edits[k];
        let ls = pos.lineStarts(out);
        let s = startOf(e["range"]);
        let en = Position { line: e["range"]["end"]["line"].int() ?? -1, character: e["range"]["end"]["character"].int() ?? -1 };
        let a = ls[s.line] + s.character;
        let b = ls[en.line] + en.character;
        out = "{out.sub(0, a)}{e["newText"].str() ?? ""}{out.sub(b, out.len())}";
        k -= 1;
    }
    out
}

fn TestCodeActions(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    let uri = ref c.open(ref tt, "{c.dir}/fixes.bi", FIXES);
    let last = posOf(FIXES, "print(", 0, 0).line + 1;
    let all = ref c.call(ref tt, "textDocument/codeAction", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\},\"range\":\{\"start\":\{\"line\":0,\"character\":0\},\"end\":\{\"line\":{last},\"character\":0\}\},\"context\":\{\"diagnostics\":[]\}\}");
    // each fix by its title, with a line the fixed text must contain
    let List<str> titles = ["Import std.io.fs", "Mark the call with `ref`", "Make `n` a var", "Pass `ref k`", "Pass the error on with `?`", "Unwrap with `.expect(...)`",
        "Convert with `i32(a)`", "Rename `Bad_name` to `badName`"];
    let List<str> wants = ["import std.io.fs;\n", "    ref xs.push(2);\n", "    var n = 1;\n", "    needsRef(ref k);\n", "    mayFail()?;\n", "    mayFail().expect(\"mayFail failed\");\n",
        "    let i32 b = i32(a);\n", "    badName();\n"];
    var i = 0;
    while i < titles.len() {
        var found = false;
        for a in all {
            if (a["title"].str() ?? "") != titles[i] { continue; }
            found = true;
            if (a["kind"].str() ?? "") != "quickfix" || a["diagnostics"].len() != 1 { ref tt.errorf("{titles[i]}: {a.toJson()}"); }
            let fixed = applyAction(ref tt, a, uri, FIXES);
            if !fixed.contains(wants[i]) { ref tt.errorf("{titles[i]} gives:\n{fixed}"); }
        }
        if !found { ref tt.errorf("no quick fix {rpc.goQuote(titles[i])} in {all.toJson()}"); }
        i += 1;
    }
    // ? only where the function returns a result: in tryIt, not in main
    var q = 0;
    for a in all {
        if (a["title"].str() ?? "") == "Pass the error on with `?`" { q += 1; }
    }
    if q != 1 { ref tt.errorf("{q} fixes with ?, want 1 (tryIt's)"); }
    // only the fixes for the lines asked about, and none when other kinds are asked for
    let line = posOf(FIXES, "n = 2", 0, 0).line;
    let one = ref c.call(ref tt, "textDocument/codeAction", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\},\"range\":\{\"start\":\{\"line\":{line},\"character\":4\},\"end\":\{\"line\":{line},\"character\":4\}\},\"context\":\{\"diagnostics\":[]\}\}");
    if one.len() != 1 || (one[0]["title"].str() ?? "") != "Make `n` a var" { ref tt.errorf("fixes on the line of n = 2: {one.toJson()}"); }
    let none = ref c.call(ref tt, "textDocument/codeAction", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)}\},\"range\":\{\"start\":\{\"line\":{line},\"character\":4\},\"end\":\{\"line\":{line},\"character\":4\}\},\"context\":\{\"diagnostics\":[],\"only\":[\"source.organizeImports\"]\}\}");
    if none.len() != 0 { ref tt.errorf("quick fixes for only source.organizeImports: {none.toJson()}"); }
    c.cleanup();
}

const SHAPES = "// Shapes to draw.

// A rectangle, in pixels.
struct Rect \{
    f32 w;
    f32 h = 1.0;
\}

fn unit() : Rect \{ Rect \{ w: 1.0 \} \}
";

// INFERRED names Rect nowhere: its binding's type comes from the checker
const INFERRED = "import shapes;

fn main() \{
    let u = shapes.unit();
    print(\"\{u.w\}\");
\}
";

const USES = "import shapes;
import std.collections;

fn main() \{
    let r = shapes.Rect \{ w: 2.0 \};
    var seen = collections.Set<str>();
    ref seen.add(\"x\");
    print(\"\{r.w\} \{seen.has(\"x\")\}\");
\}
";

// linkAt is the link a hover gives a variable's type, as a uri and the
// position its #L<line>,<column> names; "" when it has none.
fn linkAt(ref t.T tt, view str hv, view str name, ref Position p) : str {
    let marker = "[`{name}`](";
    let i = hv.find(marker);
    if i == null {
        ref tt.errorf("no link for {name} in {rpc.goQuote(hv)}");
        return "";
    }
    let rest = hv.sub(i + marker.len(), hv.len());
    let close = rest.find(")") ?? rest.len();
    let link = rest.sub(0, close);
    let hash = link.find("#L");
    if hash == null {
        ref tt.errorf("no #L in {link}");
        return "";
    }
    let lc = link.sub(hash + 2, link.len()).split(",");
    p = Position { line: lc[0].parseInt().or(0) - 1, character: lc[1].parseInt().or(0) - 1 };
    link.sub(0, hash)
}

fn TestTypeHoverLinks(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    if toolutil.write("{c.dir}/shapes.bi", SHAPES) != "" {
        ref tt.errorf("cannot write shapes.bi");
        c.cleanup();
        return;
    }
    // shapes.bi stays closed: the server reads it to answer about it
    let uri = ref c.open(ref tt, "{c.dir}/uses.bi", USES);
    ref c.diagnostics(ref tt, uri);
    var h = ref c.call(ref tt, "textDocument/hover", at(uri, posOf(USES, "r = ", 0, 0)));
    var hv = h["contents"]["value"].str() ?? "";
    var p = Position { line: 0, character: 0 };
    var link = linkAt(ref tt, hv, "Rect", ref p);
    if !link.endsWith("/shapes.bi") || posStr(p) != posStr(posOf(SHAPES, "Rect", 0, 0)) { ref tt.errorf("Rect's link: {link} {posStr(p)}"); }
    if link != "" {
        h = ref c.call(ref tt, "textDocument/hover", at(link, p));
        hv = h["contents"]["value"].str() ?? "";
        if !hv.contains("struct Rect \{") || !hv.contains("f32 h = 1.0;") || !hv.contains("A rectangle, in pixels.") { ref tt.errorf("hover at Rect's link: {rpc.goQuote(hv)}"); }
    }
    // a type of another module says which
    h = ref c.call(ref tt, "textDocument/hover", at(uri, posOf(USES, "Rect \{", 0, 0)));
    hv = h["contents"]["value"].str() ?? "";
    if !hv.contains("struct Rect \{") || !hv.contains("from module `shapes`") { ref tt.errorf("hover on shapes.Rect: {rpc.goQuote(hv)}"); }
    // a std type links into the std folder, and says it is the standard library's
    h = ref c.call(ref tt, "textDocument/hover", at(uri, posOf(USES, "seen", 0, 0)));
    hv = h["contents"]["value"].str() ?? "";
    link = linkAt(ref tt, hv, "Set", ref p);
    if !link.contains("/.cache/") { ref tt.errorf("Set's link: {link}"); }
    if link != "" {
        h = ref c.call(ref tt, "textDocument/hover", at(link, p));
        hv = h["contents"]["value"].str() ?? "";
        if !hv.contains("struct Set") { ref tt.errorf("hover at Set's link: {rpc.goQuote(hv)}"); }
    }
    h = ref c.call(ref tt, "textDocument/hover", at(uri, posOf(USES, "Set<", 0, 0)));
    hv = h["contents"]["value"].str() ?? "";
    if !hv.contains("from the standard library, `std.collections`") { ref tt.errorf("hover on collections.Set: {rpc.goQuote(hv)}"); }
    // a type the file never names is linked, and gone to, all the same
    let iuri = ref c.open(ref tt, "{c.dir}/inferred.bi", INFERRED);
    ref c.diagnostics(ref tt, iuri);
    h = ref c.call(ref tt, "textDocument/hover", at(iuri, posOf(INFERRED, "u = ", 0, 0)));
    hv = h["contents"]["value"].str() ?? "";
    link = linkAt(ref tt, hv, "Rect", ref p);
    if !link.endsWith("/shapes.bi") || posStr(p) != posStr(posOf(SHAPES, "Rect", 0, 0)) { ref tt.errorf("inferred Rect's link: {link} {posStr(p)}"); }
    let td = ref c.call(ref tt, "textDocument/typeDefinition", at(iuri, posOf(INFERRED, "u.w", 0, 0)));
    if td.len() != 1 || !(td[0]["uri"].str() ?? "").endsWith("/shapes.bi") || posStr(startOf(td[0]["range"])) != posStr(posOf(SHAPES, "Rect", 0, 0)) {
        ref tt.errorf("type definition of u: {td.toJson()}");
    }
    c.cleanup();
}

// The std files the server walks in a std checkout (Options.stdSrc) are the
// ones genstd.bi embeds in bic (stdpack, written from this checkout's std),
// and every top-level std folder is one stddirs.bi lists for both.
fn TestStdFilesEmbedded(ref t.T tt) {
    for n in fs.listDir("../std").or(List<str>()) {
        if n.startsWith(".") || !toolutil.isDir("../std/{n}") { continue; }
        if !stddirs.embedded(n) { ref tt.errorf("std/{n} is not in stddirs.bi, so bic doesn't embed it"); }
    }
    let walked = server.stdFiles("../std");
    if walked.len() == 0 {
        ref tt.errorf("no std files walked in ../std");
        return;
    }
    var embedded = Map<str, bool>();
    var k = 0;
    while k < stdpack.count() {
        ref embedded.set("std/{stdpack.path(k)}", true);
        k += 1;
    }
    var seen = Map<str, bool>();
    for f in walked {
        ref seen.set(f, true);
        if !embedded.has(f) { ref tt.errorf("the server walks {f}, which bic doesn't embed"); }
    }
    for f in embedded.keys() {
        if !seen.has(f) { ref tt.errorf("bic embeds {f}, which the server doesn't walk"); }
    }
}

const BASE_SHAPES = "// Shapes, for the base.
struct Shape \{
    str name = \"\";

    virtual fn area(view self) : f32 \{ 0.0 \}
\}

struct Square : Shape \{
    f32 side = 1.0;

    fn area(view self) : f32 \{ self.side * self.side \}
\}

enum Kind \{ Round, Flat \}

// biggest is the largest of xs.
fn biggest<T: Ord>(view List<T> xs) : T? \{
    var T? best = null;
    for x in xs \{
        if best == null \{
            best = x;
        \} else if x > best \{
            best = x;
        \}
    \}
    best
\}

fn describe(view Shape s) : str \{ \"\{s.name\}: \{s.area():.1\}\" \}
";

const BASE_MAIN = "import lib.shapes;
import math2;

fn main() \{
    let List<int> xs = [3, 1, 2];
    let b = shapes.biggest(xs) ?? 0;
    let sq = shapes.Square \{ name: \"sq\", side: 2.0 \};
    let k = shapes.Kind.Flat;
    print(\"\{shapes.describe(sq)\} \{math2.double(b)\} \{k\}\");
\}
";

// BASE_EDITS are edits of BASE_MAIN, each added at its end: an error, a
// struct extending a base struct with a new instance of a base generic
// function, a use of a module the base doesn't hold.
const BASE_EDITS = [
    "fn bad() : int \{ math2.double(\"x\") \}\n",
    "\nstruct Circle : shapes.Shape \{\n    f32 r = 1.0;\n\n    fn area(view self) : f32 \{ 3.0 * self.r * self.r \}\n\}\n\nfn more() : str \{\n    let List<str> names = [\"a\", \"b\"];\n    let c = Circle \{ name: \"c\" \};\n    \"\{shapes.biggest(names) ?? \"\"\} \{shapes.describe(c)\}\"\n\}\n",
    "fn sizes(view List<shapes.Shape> xs) : int \{ xs.len() \}\n",
    "",
];

// change replaces the whole text of the open document uri.
fn change(ref Client c, ref t.T tt, view str uri, int version, view str text) {
    ref c.notify(ref tt, "textDocument/didChange", "\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)},\"version\":{version}\},\"contentChanges\":[\{\"text\":{rpc.jstr(text)}\}]\}");
}

// sameAsWhole checks that the diagnostics the server publishes for the open
// document at path are those of analyzing its whole program afresh.
fn sameAsWhole(ref Client c, ref t.T tt, view str path0, view str what) {
    var send = false;
    let params = ref c.s.publishParams(pos.pathToURI(path0), ref send);
    // the document's path as the server has it (C:/... on Windows)
    let path = pos.uriToPath(pos.pathToURI(path0));
    for d in c.s.docs {
        if d.path == path {
            let a = eanalysis.analyze(d.path, d.text, c.s.optionsFor(d.path, c.s.noLint, false));
            let want = c.s.diagnosticsOf(d, a);
            if !send || !params.startsWith("\{\"diagnostics\":{want},") { ref tt.errorf("{what}: published {params}, analyzing the whole program gives {want}"); }
            return;
        }
    }
    ref tt.errorf("{what}: {path} is not open");
}

fn counts(view Client c) : str { "{c.s.nWhole} whole, {c.s.nBases} bases, {c.s.nOnBase} on a base" }

// TestEditsKeepTheBase: edits analyze the edited file on the base of
// modules it imports, checked once, and publish what analyzing the whole
// program does; editing an imported file, changing one on disk and closing
// one with unsaved changes rebuild the base, or leave it, as they must.
fn TestEditsKeepTheBase(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    toolutil.subDir(c.dir, "lib");
    if toolutil.write("{c.dir}/lib/shapes.bi", BASE_SHAPES) != "" || toolutil.write("{c.dir}/main.bi", BASE_MAIN) != "" {
        ref tt.errorf("cannot write the workspace in {c.dir}");
        c.cleanup();
        return;
    }
    let main = "{c.dir}/main.bi";
    let uri = ref c.open(ref tt, main, BASE_MAIN);
    sameAsWhole(ref c, ref tt, main, "opened");
    if c.s.nWhole != 0 || c.s.nBases != 1 || c.s.nOnBase != 1 { ref tt.errorf("opening main.bi: {counts(c)}, want 0 whole, 1 base, 1 on a base"); }
    var v = 1;
    for e in BASE_EDITS {
        v += 1;
        change(ref c, ref tt, uri, v, "{BASE_MAIN}{e}");
        sameAsWhole(ref c, ref tt, main, "edit {v}");
    }
    if c.s.nWhole != 0 || c.s.nBases != 1 || c.s.nOnBase != 1 + BASE_EDITS.len {
        ref tt.errorf("editing main.bi: {counts(c)}, want 0 whole, 1 base, {1 + BASE_EDITS.len} on a base");
    }
    // an impl of a base type could change how the base checks: whole
    v += 1;
    change(ref c, ref tt, uri, v, "{BASE_MAIN}impl shapes.Square \{\n    fn twice(view self) : f32 \{ self.side * 2.0 \}\n\}\n");
    sameAsWhole(ref c, ref tt, main, "an impl of a base type");
    if c.s.nWhole != 1 || c.s.nBases != 1 { ref tt.errorf("an impl of a base type: {counts(c)}, want 1 whole, 1 base"); }
    v += 1;
    change(ref c, ref tt, uri, v, BASE_MAIN);
    sameAsWhole(ref c, ref tt, main, "back");

    // opening an imported file as it is on disk keeps the base; editing it
    // builds the base again, without it, once
    let muri = ref c.open(ref tt, "{c.dir}/math2.bi", SAMPLE_MATH);
    sameAsWhole(ref c, ref tt, main, "math2.bi opened");
    if c.s.nBases != 1 { ref tt.errorf("math2.bi opened: {counts(c)}, want 1 base"); }
    change(ref c, ref tt, muri, 2, "fn double(int x) : int \{ x * \"2\" \}\n");
    sameAsWhole(ref c, ref tt, main, "math2.bi edited");
    let built = c.s.nBases;
    if built != 2 { ref tt.errorf("math2.bi edited: {counts(c)}, want 2 bases"); }
    change(ref c, ref tt, muri, 3, "// Small helpers.\nfn double(int x) : int \{ x + x \}\n");
    sameAsWhole(ref c, ref tt, main, "math2.bi edited again");
    v += 1;
    change(ref c, ref tt, uri, v, "{BASE_MAIN}{BASE_EDITS[1]}");
    sameAsWhole(ref c, ref tt, main, "main.bi edited after math2.bi");
    if c.s.nBases != built { ref tt.errorf("math2.bi and main.bi edited again: {counts(c)}, want {built} bases"); }

    // a base file changed on disk: the base is built again from it
    let shapes = "{c.dir}/lib/shapes.bi";
    if toolutil.write(shapes, "{BASE_SHAPES}fn broken() : int \{ \"s\" \}\n") != "" { ref tt.errorf("cannot write {shapes}"); }
    ref c.notify(ref tt, "workspace/didChangeWatchedFiles", "\{\"changes\":[\{\"uri\":{rpc.jstr(pos.pathToURI(shapes))},\"type\":2\}]\}");
    sameAsWhole(ref c, ref tt, main, "shapes.bi broken on disk");
    if toolutil.write(shapes, BASE_SHAPES) != "" { ref tt.errorf("cannot write {shapes}"); }
    ref c.notify(ref tt, "workspace/didChangeWatchedFiles", "\{\"changes\":[\{\"uri\":{rpc.jstr(pos.pathToURI(shapes))},\"type\":2\}]\}");
    sameAsWhole(ref c, ref tt, main, "shapes.bi fixed on disk");
    // closing math2.bi with unsaved changes: its file on disk counts again
    ref c.notify(ref tt, "textDocument/didClose", "\{\"textDocument\":\{\"uri\":{rpc.jstr(muri)}\}\}");
    sameAsWhole(ref c, ref tt, main, "math2.bi closed");
    v += 1;
    change(ref c, ref tt, uri, v, "{BASE_MAIN}{BASE_EDITS[0]}");
    sameAsWhole(ref c, ref tt, main, "main.bi edited after math2.bi closed");
    c.cleanup();
}

// diagSet is an analysis's diagnostics, each once, sorted.
fn diagSet(view eanalysis.Analysis a) : List<str> {
    var out = List<str>();
    var k = 0;
    while k < a.dMsg.len() {
        let x = "{a.dFile[k]}:{a.dLine[k]}:{a.dCol[k]}:{a.dWarn[k]}:{a.dMsg[k]}";
        if !out.contains(x) { ref out.push(x); }
        k += 1;
    }
    out.sortBy((x, y) => eanalysis.strLess(x, y))
}

// TestAnalysisOnBaseMatchesWhole: for each program of the error tests and
// a program of several modules, an analysis on a base of the modules it
// imports finds the diagnostics (errors and warnings, in every file) that
// analyzing the whole program does, checked as for diagnostics and forced
// as for completion; or it refuses.
fn TestAnalysisOnBaseMatchesWhole(ref t.T tt) {
    var o = eanalysis.AnalyzeOptions {
        stdDir: "", embPaths: List<str>(), embSrcs: List<str>(), target: "linux", noLint: false, overlayPaths: List<str>(), overlayTexts: List<str>(),
        force: false,
    };
    var k = 0;
    while k < stdpack.count() {
        ref o.embPaths.push(stdpack.path(k));
        ref o.embSrcs.push(stdpack.source(k));
        k += 1;
    }
    let cwd = os.currentDir().or(".");
    var files = List<str>();
    ref files.push("{cwd}/testdata/modules/main.bi");
    for n in fs.listDir("../tests/errors").or(List<str>()) {
        if n.endsWith(".bi") { ref files.push("{pos.dirOf(cwd)}/tests/errors/{n}"); }
    }
    var on = 0;
    for path in files.sortBy((x, y) => eanalysis.strLess(x, y)) {
        let src = fs.readText(path).or("");
        var b = eanalysis.analyzeBase("{pos.dirOf(path)}/{eanalysis.BASE_FILE}", eanalysis.baseStub(eanalysis.directImports(path, src)), o);
        // as the base is built (not indexed or lowered: an analysis on it
        // finds no errors lowering the base's bodies would), then completed
        for complete in [false, true] {
            if complete {
                ref eanalysis.indexBase(ref b);
                ref eanalysis.lowerBase(ref b);
            }
            for force in [false, true] {
                var o2 = o;
                o2.force = force;
                var why = "";
                let a = eanalysis.analyzeOn(b, path, src, o2, ref why);
                if why != "" { continue; }
                if complete { on += 1; }
                let want = diagSet(eanalysis.analyze(path, src, o2));
                let got = diagSet(a);
                if complete {
                    for x in want {
                        if !got.contains(x) { ref tt.errorf("{path} (force={force}): on a base, missing {x}"); }
                    }
                }
                for x in got {
                    if !want.contains(x) { ref tt.errorf("{path} (force={force}, complete={complete}): on a base, extra {x}"); }
                }
            }
        }
    }
    if on < files.len() { ref tt.errorf("only {on} analyses on a base of {files.len()} programs"); }
}

const SHARE_OTHER = "import lib.shapes;
import math2;

fn other() : str \{ shapes.describe(shapes.Square \{ name: \"o\", side: 1.0 \}) \}
";

const SHARE_EXTRA = "import lib.shapes;
import math2;
import helper;

fn extra() : int \{ helper.twice(math2.double(1)) \}
";

const SHARE_HELPER = "fn twice(int x) : int \{ x + x \}
";

// TestDocumentsShareABase: documents whose programs import the same modules
// share one base, a program importing more is analyzed on it too, an edit
// leaves the analyses of the documents whose program doesn't load the
// edited file alone, and what is published is what analyzing each whole
// program gives, before and after the base's later work (its index and
// lowering) is done.
fn TestDocumentsShareABase(ref t.T tt) {
    var c = startServer(ref tt);
    if !c.ok { return; }
    toolutil.subDir(c.dir, "lib");
    if toolutil.write("{c.dir}/lib/shapes.bi", BASE_SHAPES) != "" || toolutil.write("{c.dir}/main.bi", BASE_MAIN) != ""
        || toolutil.write("{c.dir}/other.bi", SHARE_OTHER) != "" || toolutil.write("{c.dir}/extra.bi", SHARE_EXTRA) != ""
        || toolutil.write("{c.dir}/helper.bi", SHARE_HELPER) != "" {
        ref tt.errorf("cannot write the workspace in {c.dir}");
        c.cleanup();
        return;
    }
    let main = "{c.dir}/main.bi";
    let other = "{c.dir}/other.bi";
    let extra = "{c.dir}/extra.bi";
    ref c.open(ref tt, main, BASE_MAIN);
    let ouri = ref c.open(ref tt, other, SHARE_OTHER);
    ref c.open(ref tt, extra, SHARE_EXTRA);
    sameAsWhole(ref c, ref tt, main, "main.bi opened");
    sameAsWhole(ref c, ref tt, other, "other.bi opened");
    sameAsWhole(ref c, ref tt, extra, "extra.bi opened");
    if c.s.nWhole != 0 || c.s.nBases != 1 || c.s.nOnBase != 3 { ref tt.errorf("three documents opened: {counts(c)}, want 0 whole, 1 base, 3 on a base"); }

    // other.bi edited: main.bi's analysis still holds
    change(ref c, ref tt, ouri, 2, "{SHARE_OTHER}fn bad() : int \{ \"x\" \}
");
    var send = false;
    let before = c.s.nOnBase;
    ref c.s.publishParams(pos.pathToURI(main), ref send);
    if c.s.nOnBase != before { ref tt.errorf("other.bi edited: main.bi analyzed again ({counts(c)})"); }
    sameAsWhole(ref c, ref tt, other, "other.bi edited");
    if c.s.nOnBase != before + 1 { ref tt.errorf("other.bi edited: {counts(c)}, want {before + 1} on a base"); }

    // the base's index and lowering done: the same diagnostics
    ref c.s.completeBasesNow();
    sameAsWhole(ref c, ref tt, main, "main.bi on the completed base");
    sameAsWhole(ref c, ref tt, other, "other.bi on the completed base");
    sameAsWhole(ref c, ref tt, extra, "extra.bi on the completed base");
    if c.s.nWhole != 0 || c.s.nBases != 1 { ref tt.errorf("on the completed base: {counts(c)}, want 0 whole, 1 base"); }
    c.cleanup();
}
