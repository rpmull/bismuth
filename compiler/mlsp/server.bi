// server: bils, the Bismuth language server (a port of lsp/server.go and
// lsp/main.go). It speaks the Language Server Protocol over stdio and
// answers from the frontend: the same parser and checker as `bic check`,
// so editor diagnostics are exactly the compiler's.
//
// Go's server runs diagnostics on timers in goroutines; this one is a
// single loop that runs due diagnostics whenever it is waiting for input.

import mesp.chip;
import version as bicversion;
import mlsp.rpc;
import mlsp.pos;
import mlsp.items;
import mlsp.actions;
import eanalysis;
import mbimake.eval as bimake;
import outline;
import complete;
import srcfmt;
import stddirs;
import stdpack;
import util;
import std.encoding.json;
import std.encoding.hex;
import std.crypto;
import std.io.fs;
import std.os;

// Options configure a Server.
struct Options {
    int delayMs;        // how long diagnostics wait after the last edit (default 250ms)
    str logPath;        // "" discards logs, "-" is stderr
    // stdDir is where std sources are written for go-to-definition into
    // the standard library (default: the user cache directory)
    str stdDir;
    // stdSrc is the std sources the checker reads ("": the embedded std,
    // embPaths and embSrcs, as bic carries it)
    str stdSrc;
    List<str> embPaths;
    List<str> embSrcs;
}

struct Doc {
    str uri;
    str path;
    str text;
    int version;
}

// Result is a handler's answer: JSON text, or an error.
struct Result {
    str json;
    bool isErr;
    int code;
    str msg;
}

fn noDoc() : Doc { Doc { uri: "", path: "", text: "", version: 0 } }

// STD_MAIN is the empty program a std document is analysed with (as the
// main file beside its module); no file is read from this path.
const STD_MAIN = "bils-std-document.bi";

fn ok(str j) : Result { Result { json: j, isErr: false, code: 0, msg: "" } }
fn fail(int code, str msg) : Result { Result { json: "", isErr: true, code: code, msg: msg } }
fn none() : Result { ok("null") }

// Server is one language server session.
struct Server {
    Options opt;
    rpc.Reader input;
    List<Doc> docs;
    // analyses cached by uri: version, text and the analysis
    List<str> cUri;
    List<bool> cForced;
    List<int> cVersion;
    List<str> cText;
    List<eanalysis.Analysis> cA;
    // diagnostics timers: uri and deadline (ns)
    List<str> tUri;
    List<int> tAt;
    List<str> roots;
    bool utf8;
    bool noLint;
    str target;
    bool hierSyms;
    bool snippets;
    bool inited;
    bool shutdown;
    str stdDir;
    bool stdDone;
    str runErr;
    // bases (#725): analyses of the modules a program imports that the
    // editor isn't changing, which its analyses continue (eanalysis.analyzeOn)
    // instead of checking the whole program again. A base is kept by its
    // configuration and imports (baseKey), and shared by every document
    // whose program wants that base (baseUsers): the scripts of a game that
    // all import its engine share one.
    // (held by handle: a background task copies one while it is used)
    List<Shared<eanalysis.Base>> bases = List<Shared<eanalysis.Base>>();
    List<str> baseKey = List<str>();
    List<List<str>> baseUsers = List<List<str>>();
    List<List<str>> baseImports = List<List<str>>();
    // each base's id, to find it again when its background job is done
    List<int> baseId = List<int>();
    int nextBaseId = 1;
    // the background job doing a base's later work (eanalysis.completeBase)
    // on a copy of it, and the id of that base
    Task<*eanalysis.Base>? job = null;
    int jobBase = -1;
    int jobStart = 0;
    // a copy of the most recently used base, made in a background task for
    // the next analysis on it (eanalysis.spareOf), and that base's id
    Task<*eanalysis.Analysis>? spare = null;
    int spareBase = -1;
    // files edited in this session: no base keeps one
    util.StrMap volatile = util.StrMap.new();
    // each document's module graph, from its last analysis
    util.StrMap graphIdx = util.StrMap.new();
    List<eanalysis.Graph> graphs = List<eanalysis.Graph>();
    // analyses run: of whole programs, of bases, and on a base
    int nWhole = 0;
    int nBases = 0;
    int nOnBase = 0;
}

// MAX_BASES is how many bases the server keeps (each holds a checked
// program); the least recently used goes first.
const MAX_BASES = 4;

fn newServer(view Options o) : Server {
    var opt = o;
    if opt.delayMs == 0 { opt.delayMs = 250; }
    Server {
        opt: opt, input: rpc.newReader(0), docs: List<Doc>(), cUri: List<str>(), cForced: List<bool>(), cVersion: List<int>(), cText: List<str>(),
        cA: List<eanalysis.Analysis>(), tUri: List<str>(), tAt: List<int>(), roots: List<str>(), utf8: false, noLint: false, target: "",
        hierSyms: false, snippets: false, inited: false, shutdown: false, stdDir: "", stdDone: false, runErr: "",
    }
}

// lspMain runs the server on stdio with command-line flags and returns the
// process exit code (Go's lsp.Main); stdSrc is where the std sources are,
// "" for the std embedded in the executable (stdpack).
fn lspMain(view List<str> args, str stdSrc) : int {
    var version = false;
    var logPath = "";
    var delay = 250;
    var i = 0;
    while i < args.len() {
        let a = args[i];
        i += 1;
        if a == "--" { break; }
        if !a.startsWith("-") || a == "-" { break; }
        var name = a.sub(1, a.len());
        if name.startsWith("-") { name = name.sub(1, name.len()); }
        var value = "";
        var hasValue = false;
        let eq = name.find("=");
        if eq != null {
            value = name.sub(eq + 1, name.len());
            name = name.sub(0, eq);
            hasValue = true;
        }
        if name == "version" || name == "stdio" { continue; }
        if name == "log" || name == "delay" {
            if !hasValue {
                if i >= args.len() {
                    eprint("flag needs an argument: -{name}");
                    return 2;
                }
                value = args[i];
                i += 1;
            }
            if name == "log" { logPath = value; } else {
                var okd = false;
                delay = parseDurationMs(value, ref okd);
                if !okd {
                    eprint("invalid value {rpc.goQuote(value)} for flag -delay: parse error");
                    return 2;
                }
            }
            continue;
        }
        eprint("flag provided but not defined: -{name}");
        return 2;
    }
    for a in args {
        if a == "-version" || a == "--version" { version = true; }
    }
    if version {
        print("bils {bicversion.VERSION}");
        return 0;
    }
    var s = newServer(Options { delayMs: delay, logPath: logPath, stdDir: "", stdSrc: stdSrc, embPaths: List<str>(), embSrcs: List<str>() });
    if stdSrc == "" {
        var k = 0;
        while k < stdpack.count() {
            ref s.opt.embPaths.push(stdpack.path(k));
            ref s.opt.embSrcs.push(stdpack.source(k));
            k += 1;
        }
    }
    if delay == 0 { s.opt.delayMs = 0; }
    if !ref s.run() {
        eprint("bils: {s.runErr}");
        return 1;
    }
    0
}

// parseDurationMs is time.ParseDuration in milliseconds.
fn parseDurationMs(view str s, ref bool okd) : int {
    okd = false;
    if s == "0" {
        okd = true;
        return 0;
    }
    var i = 0;
    var total = 0.0;
    var f64 sum = 0.0;
    var any = false;
    while i < s.len() {
        var j = i;
        while j < s.len() && ((s.byteAt(j) >= 48 && s.byteAt(j) <= 57) || s.byteAt(j) == 46) { j += 1; }
        if j == i { return 0; }
        let num = util.parseFloat(s.sub(i, j), false);
        let v = core.bitcast<f64>(num);
        var k = j;
        while k < s.len() && !((s.byteAt(k) >= 48 && s.byteAt(k) <= 57) || s.byteAt(k) == 46) { k += 1; }
        let unit = s.sub(j, k);
        var f64 ms = 0.0;
        if unit == "ns" { ms = v / 1000000.0; }
        else if unit == "us" || unit == "µs" { ms = v / 1000.0; }
        else if unit == "ms" { ms = v; }
        else if unit == "s" { ms = v * 1000.0; }
        else if unit == "m" { ms = v * 60000.0; }
        else if unit == "h" { ms = v * 3600000.0; }
        else { return 0; }
        sum = sum + ms;
        any = true;
        i = k;
    }
    if !any { return 0; }
    okd = true;
    int(sum)
}

impl Server {
    fn logf(view self, view str msg) {
        if self.opt.logPath == "" { return; }
        if self.opt.logPath == "-" {
            eprint("bils: {msg}");
            return;
        }
        match fs.append(self.opt.logPath, "bils: {msg}\n") {
            Ok(x) => {},
            Err(e) => {},
        }
    }

    // run serves until the client sends exit or closes the input; false
    // (the error in runErr) when that is not a clean shutdown.
    //
    // Input comes first: each turn of the loop with none waiting publishes
    // one document whose timer ran out, so a request or an edit waits for at
    // most one analysis. The work a base leaves for later runs in a
    // background task (startJob), taken in when it is done (pollJob).
    fn run(ref self) : bool {
        let ok = ref self.serve();
        // a background job left running is not waited for
        if self.job != null { unsafe { (self.job ?? panic("job")).detach(); } }
        ref self.dropSpare(true);
        ok
    }

    fn serve(ref self) : bool {
        loop {
            ref self.pollJob();
            if !self.input.buffered() && !ref self.input.waitReadable(0) {
                if ref self.fireOne() { continue; }
                ref self.startJob();
                let wait = self.nextWait();
                if !ref self.input.waitReadable(wait) { continue; }
            }
            var m = rpc.Message { v: json.Value.Null, id: "", method: "", parseError: false, errMsg: "" };
            let r = rpc.readMessage(ref self.input, ref m);
            if r == 1 {
                if self.shutdown { return true; }
                self.runErr = "client closed the connection without shutdown";
                return false;
            }
            if r == 2 {
                self.runErr = m.errMsg;
                return false;
            }
            if m.parseError {
                self.reply("", fail(rpc.CODE_PARSE_ERROR, m.errMsg));
                continue;
            }
            if m.method == "exit" {
                if self.shutdown { return true; }
                self.runErr = "exit without shutdown";
                return false;
            }
            ref self.dispatch(m);
        }
        true
    }

    // nextWait is how long the loop may wait for input (ms, -1: forever):
    // until the next timer, and while a background job runs, a moment.
    fn nextWait(view self) : int {
        var best = -1;
        for t in self.tAt {
            if best < 0 || t < best { best = t; }
        }
        var ms = -1;
        if best >= 0 {
            let now = unsafe { core.nowNanos() };
            ms = (best - now + 999999) / 1000000;
            if ms < 0 { ms = 0; }
        }
        if self.job != null && (ms < 0 || ms > 20) { ms = 20; }
        ms
    }

    // fireOne publishes the diagnostics of one document whose timer ran
    // out, the earliest (the edited document's comes before those of the
    // documents that import it), and reports whether there was one.
    fn fireOne(ref self) : bool {
        let now = unsafe { core.nowNanos() };
        var pick = -1;
        var i = 0;
        while i < self.tUri.len() {
            if self.tAt[i] <= now && (pick < 0 || self.tAt[i] < self.tAt[pick] || (self.tAt[i] == self.tAt[pick] && eanalysis.strLess(self.tUri[i], self.tUri[pick]))) { pick = i; }
            i += 1;
        }
        if pick < 0 { return false; }
        let uri = self.tUri[pick];
        ref self.tUri.remove(pick);
        ref self.tAt.remove(pick);
        ref self.publish(uri);
        true
    }

    // startJob starts the background job of the most recently used base
    // that has work left for later, when none is running.
    fn startJob(ref self) {
        if self.job != null || self.shutdown { return; }
        var i = self.bases.len() - 1;
        while i >= 0 {
            if self.bases[i].usable && (!self.bases[i].indexed || !self.bases[i].lowerDone) { break; }
            i -= 1;
        }
        if i < 0 { return; }
        let t0 = unsafe { core.nowNanos() };
        self.jobBase = self.baseId[i];
        self.jobStart = t0;
        self.job = unsafe { spawn eanalysis.completeBaseOf(self.bases[i].clone()) };
        self.logf("started indexing and lowering a base ({self.bases[i].mods} modules) in the background");
    }

    // pollJob takes in the background job's work when it is done: the
    // base's index makes the analyses on it out of date (references and hover
    // links see the base's files then), and lowering that reports errors
    // republishes the documents on the base.
    fn pollJob(ref self) {
        if self.job == null { return; }
        let t = self.job ?? panic("job");
        if !t.done() { return; }
        var done = unsafe { eanalysis.unbox(await t) };
        self.job = null;
        var i = 0;
        while i < self.bases.len() && self.baseId[i] != self.jobBase { i += 1; }
        if i >= self.bases.len() {
            self.logf("a base's background job finished after it was dropped");
            return;
        }
        // nothing reads the base while it changes
        if self.spareBase == self.jobBase { ref self.dropSpare(false); }
        ref self.bases[i].absorbCompleted(ref done);
        let n = self.bases[i].lMsg.len();
        self.logf("indexed and lowered a base ({self.bases[i].mods} modules) in {msSince(self.jobStart)} ms: {n} diagnostics from lowering");
        ref self.invalidate();
        if n > 0 {
            for u in self.baseUsers[i] { ref self.scheduleFor(u, 0, false); }
        }
    }

    // completeBasesNow does the work every base left for later, here (the
    // tests, which run no loop).
    fn completeBasesNow(ref self) {
        ref self.dropSpare(false);
        var i = 0;
        while i < self.bases.len() {
            ref self.bases[i].completeIndex();
            ref self.bases[i].completeLowering();
            i += 1;
        }
        ref self.invalidate();
    }

    fn send(view self, view str body) { unsafe { rpc.writeMessage(body); } }

    fn reply(view self, view str id0, view Result r) {
        let id = if id0 == "" { "null" } else { "{id0}" };
        if r.isErr {
            self.send("\{\"error\":\{\"code\":{r.code},\"message\":{rpc.jstr(r.msg)}},\"id\":{id},\"jsonrpc\":\"2.0\"}");
        } else {
            self.send("\{\"id\":{id},\"jsonrpc\":\"2.0\",\"result\":{r.json}}");
        }
    }

    fn notify(view self, view str method, view str params) {
        self.send("\{\"jsonrpc\":\"2.0\",\"method\":{rpc.jstr(method)},\"params\":{params}}");
    }

    fn dispatch(ref self, view rpc.Message m) {
        let isReq = m.id != "";
        if !self.inited && m.method != "initialize" {
            if isReq { self.reply(m.id, fail(rpc.CODE_NOT_INITIALIZED, "not initialized")); }
            return;
        }
        var known = false;
        let res = ref self.handle(m.method, m.v["params"], ref known);
        if !known {
            if isReq { self.reply(m.id, fail(rpc.CODE_METHOD_NOT_FOUND, "unsupported method {m.method}")); }
            return;
        }
        if !isReq {
            if res.isErr { self.logf("{m.method}: {res.msg}"); }
            return;
        }
        self.reply(m.id, res);
    }

    // handle runs the handler of method mt with params p and returns its
    // result; known is false for a method the server doesn't handle.
    fn handle(ref self, view str mt, view json.Value p, ref bool known) : Result {
        known = true;
        var res = none();
        if mt == "initialize" { res = ref self.initialize(p); }
        else if mt == "initialized" || mt == "$/cancelRequest" || mt == "$/setTrace" { res = none(); }
        else if mt == "shutdown" { res = ref self.shutdownReq(); }
        else if mt == "workspace/didChangeConfiguration" { res = ref self.didChangeConfiguration(p); }
        else if mt == "workspace/didChangeWatchedFiles" { res = ref self.didChangeWatchedFiles(p); }
        else if mt == "workspace/didChangeWorkspaceFolders" { res = ref self.didChangeWorkspaceFolders(p); }
        else if mt == "workspace/symbol" { res = ref self.workspaceSymbol(p); }
        else if mt == "textDocument/didOpen" { res = ref self.didOpen(p); }
        else if mt == "textDocument/didChange" { res = ref self.didChange(p); }
        else if mt == "textDocument/didSave" { res = ref self.didSave(p); }
        else if mt == "textDocument/didClose" { res = ref self.didClose(p); }
        else if mt == "textDocument/hover" { res = ref self.hover(p); }
        else if mt == "textDocument/definition" { res = ref self.definition(p); }
        else if mt == "textDocument/typeDefinition" { res = ref self.typeDefinition(p); }
        else if mt == "textDocument/references" { res = ref self.references(p); }
        else if mt == "textDocument/documentHighlight" { res = ref self.documentHighlight(p); }
        else if mt == "textDocument/documentSymbol" { res = ref self.documentSymbol(p); }
        else if mt == "textDocument/completion" { res = ref items.completion(ref self, p); }
        else if mt == "textDocument/signatureHelp" { res = ref items.signatureHelp(ref self, p); }
        else if mt == "textDocument/codeAction" { res = ref actions.codeAction(ref self, p); }
        else if mt == "textDocument/formatting" { res = ref self.formatting(p); }
        else if mt == "textDocument/prepareRename" { res = ref self.prepareRename(p); }
        else if mt == "textDocument/rename" { res = ref self.rename(p); }
        else if mt == "textDocument/inlayHint" { res = ref self.inlayHint(p); }
        else if mt == "textDocument/semanticTokens/full" { res = ref self.semanticTokens(p); }
        else if mt == "bismuth/source" { res = ref self.stdFileSource(p); }
        else { known = false; }
        res
    }

    // ---------------------------------------------------------------- lifecycle

    fn initialize(ref self, view json.Value p) : Result {
        for f in p["workspaceFolders"] {
            let path = pos.uriToPath(f["uri"].str() ?? "");
            if path != "" { ref self.roots.push(path); }
        }
        if self.roots.len() == 0 {
            let path = pos.uriToPath(p["rootUri"].str() ?? "");
            if path != "" {
                ref self.roots.push(path);
            } else if (p["rootPath"].str() ?? "") != "" {
                ref self.roots.push(p["rootPath"].str() ?? "");
            }
        }
        for e in p["capabilities"]["general"]["positionEncodings"] {
            if (e.str() ?? "") == "utf-8" { self.utf8 = true; }
        }
        self.hierSyms = p["capabilities"]["textDocument"]["documentSymbol"]["hierarchicalDocumentSymbolSupport"].bool() ?? false;
        self.snippets = p["capabilities"]["textDocument"]["completion"]["completionItem"]["snippetSupport"].bool() ?? false;
        ref self.applySettings(p["initializationOptions"]);
        self.inited = true;
        let enc = if self.utf8 { "utf-8" } else { "utf-16" };
        var semT = List<str>();
        for t in semTypes() { ref semT.push(rpc.jstr(t)); }
        var semM = List<str>();
        for t in semMods() { ref semM.push(rpc.jstr(t)); }
        ok("\{\"capabilities\":\{\"codeActionProvider\":\{\"codeActionKinds\":[\"quickfix\"]\},\"completionProvider\":\{\"resolveProvider\":false,\"triggerCharacters\":[\".\"]},\"definitionProvider\":true,\"documentFormattingProvider\":true,\"documentHighlightProvider\":true,\"documentSymbolProvider\":true,\"hoverProvider\":true,\"inlayHintProvider\":true,\"positionEncoding\":\"{enc}\",\"referencesProvider\":true,\"renameProvider\":\{\"prepareProvider\":true},\"semanticTokensProvider\":\{\"full\":true,\"legend\":\{\"tokenModifiers\":{rpc.jarr(semM)},\"tokenTypes\":{rpc.jarr(semT)}}\},\"signatureHelpProvider\":\{\"retriggerCharacters\":[\",\"],\"triggerCharacters\":[\"(\",\",\"]},\"textDocumentSync\":\{\"change\":2,\"openClose\":true,\"save\":\{\"includeText\":false}\},\"typeDefinitionProvider\":true,\"workspace\":\{\"workspaceFolders\":\{\"changeNotifications\":true,\"supported\":true}\},\"workspaceSymbolProvider\":true,\"experimental\":\{\"bismuthSource\":true\}\},\"serverInfo\":\{\"name\":\"bils\",\"version\":\"{bicversion.VERSION}\"}\}")
    }

    // applySettings reads {"lint": bool} from the bismuth settings section
    // (or the object itself).
    fn applySettings(ref self, view json.Value raw) {
        if !raw.isObject() { return; }
        var set = raw;
        if raw.has("bismuth") && raw["bismuth"].isObject() { set = raw["bismuth"]; }
        let lint = set["lint"];
        if lint.isBool() { self.noLint = !(lint.bool() ?? true); }
        let target = set["target"];
        if target.isStr() {
            var okt = false;
            let t = targetOS(target.str() ?? "", ref okt);
            if okt {
                self.target = t;
            } else {
                self.logf("unknown target {rpc.goQuote(target.str() ?? "")} (linux, windows, macos or an ESP32 chip); keeping {self.targetOS()}");
            }
        }
    }

    // targetOS is the OS programs are checked for: the target setting,
    // else this machine's, as bic builds by default.
    fn targetOS(view self) : str {
        if self.target != "" { return "{self.target}"; }
        hostOS()
    }

    fn shutdownReq(ref self) : Result {
        self.shutdown = true;
        self.tUri = List<str>();
        self.tAt = List<int>();
        none()
    }

    fn didChangeConfiguration(ref self, view json.Value p) : Result {
        ref self.applySettings(p["settings"]);
        ref self.invalidate();
        ref self.dropBases();
        ref self.scheduleAll(0);
        none()
    }

    // didChangeWatchedFiles: a .bi file changed on disk makes the bases
    // holding it out of date (they compare their files' text before each
    // use); a file created or deleted can change what an import finds, and
    // any other file (a C header, a core.includeStr file) what a base
    // checked, so those drop every base.
    fn didChangeWatchedFiles(ref self, view json.Value p) : Result {
        ref self.invalidate();
        var all = !p["changes"].isArray();
        for ch in p["changes"] {
            let path = pos.uriToPath(ch["uri"].str() ?? "");
            if (ch["type"].int() ?? 2) != 2 || !path.endsWith(".bi") { all = true; }
        }
        if all { ref self.dropBases(); }
        ref self.scheduleAll(self.opt.delayMs);
        none()
    }

    fn didChangeWorkspaceFolders(ref self, view json.Value p) : Result {
        for r in p["event"]["removed"] {
            let path = pos.uriToPath(r["uri"].str() ?? "");
            var i = 0;
            while i < self.roots.len() {
                if self.roots[i] == path {
                    ref self.roots.remove(i);
                    break;
                }
                i += 1;
            }
        }
        for a in p["event"]["added"] {
            let path = pos.uriToPath(a["uri"].str() ?? "");
            if path != "" { ref self.roots.push(path); }
        }
        none()
    }

    // ---------------------------------------------------------------- documents

    fn docIndex(view self, view str uri) : int {
        var i = 0;
        while i < self.docs.len() {
            if self.docs[i].uri == uri { return i; }
            i += 1;
        }
        -1
    }

    fn didOpen(ref self, view json.Value p) : Result {
        let td = p["textDocument"];
        let uri = td["uri"].str() ?? "";
        let path = pos.uriToPath(uri);
        if path == "" { return none(); }
        let d = Doc { uri: uri, path: path, text: td["text"].str() ?? "", version: td["version"].int() ?? 0 };
        let i = self.docIndex(uri);
        if i >= 0 { self.docs[i] = d; } else { ref self.docs.push(d); }
        // its text replaces its file's in the programs that import it
        ref self.invalidateFor(path);
        ref self.scheduleFor(path, 0, true);
        none()
    }

    fn didChange(ref self, view json.Value p) : Result {
        let uri = p["textDocument"]["uri"].str() ?? "";
        let i = self.docIndex(uri);
        if i < 0 { return none(); }
        for c in p["contentChanges"] {
            let text = c["text"].str() ?? "";
            if c["range"].isObject() {
                let r = c["range"];
                self.docs[i].text = applyChange(self.docs[i].text, r["start"]["line"].int() ?? 0, r["start"]["character"].int() ?? 0,
                    r["end"]["line"].int() ?? 0, r["end"]["character"].int() ?? 0, text, self.utf8);
            } else {
                self.docs[i].text = text;
            }
        }
        self.docs[i].version = p["textDocument"]["version"].int() ?? 0;
        let path = self.docs[i].path;
        ref self.volatile.put(path, 1);
        // the diagnostics wait from the edit, not from dropping the analyses
        ref self.scheduleFor(path, self.opt.delayMs, true);
        ref self.invalidateFor(path);
        none()
    }

    // didSave publishes the document and those that import it again: the
    // text they were checked with is the same (the editor's), so their
    // analyses still hold.
    fn didSave(ref self, view json.Value p) : Result {
        let i = self.docIndex(p["textDocument"]["uri"].str() ?? "");
        if i < 0 {
            ref self.scheduleAll(0);
            return none();
        }
        let path = self.docs[i].path;
        ref self.scheduleFor(path, 0, true);
        none()
    }

    fn didClose(ref self, view json.Value p) : Result {
        let uri = p["textDocument"]["uri"].str() ?? "";
        let i = self.docIndex(uri);
        var path = "";
        if i >= 0 {
            path = self.docs[i].path;
            ref self.docs.remove(i);
            ref self.leaveBases(path);
        }
        // its file on disk replaces its text in the programs that import it
        ref self.invalidateFor(path);
        var k = 0;
        while k < self.tUri.len() {
            if self.tUri[k] == uri {
                ref self.tUri.remove(k);
                ref self.tAt.remove(k);
            } else {
                k += 1;
            }
        }
        self.notify("textDocument/publishDiagnostics", "\{\"diagnostics\":[],\"uri\":{rpc.jstr(uri)}}");
        if path != "" { ref self.scheduleFor(path, self.opt.delayMs, true); }
        none()
    }

    // invalidate drops every cached analysis: a change to one file can
    // change the analysis of any file that imports it. The bases stay: each
    // checks its files' text before it is used.
    fn invalidate(ref self) {
        self.cUri = List<str>();
        self.cForced = List<bool>();
        self.cVersion = List<int>();
        self.cText = List<str>();
        self.cA = List<eanalysis.Analysis>();
    }

    // invalidateFor drops the cached analyses that a change to the file
    // at path can change: the document's own and those of the documents
    // whose program loads it (or whose program isn't known yet). The others
    // stay: a file their program doesn't load cannot change them.
    fn invalidateFor(ref self, view str path) {
        var i = 0;
        while i < self.cUri.len() {
            let di = self.docIndex(self.cUri[i]);
            if di < 0 || self.dependsOn(self.docs[di].path, path) {
                ref self.cUri.remove(i);
                ref self.cForced.remove(i);
                ref self.cVersion.remove(i);
                ref self.cText.remove(i);
                ref self.cA.remove(i);
            } else {
                i += 1;
            }
        }
    }

    // dependsOn reports whether the program of the document at doc may load
    // the file at path: it is that document, its last analysis loaded the
    // file, or it has not been analysed yet.
    fn dependsOn(view self, view str doc, view str path) : bool {
        if doc == path { return true; }
        let gi = self.graphIdx.get(doc);
        if gi < 0 { return true; }
        for fs0 in self.graphs[gi].files {
            for f in fs0 {
                if f == path { return true; }
            }
        }
        false
    }

    // scheduleAll (re)starts the diagnostics timer of every open document.
    fn scheduleAll(ref self, int delayMs) {
        if self.shutdown { return; }
        let at = unsafe { core.nowNanos() } + delayMs * 1000000;
        for d in self.docs { ref self.setTimer(d.uri, at); }
    }

    // scheduleFor (re)starts the diagnostics timer of the document at path
    // and, with deps, those of the documents whose program loads it, a
    // moment later, so the edited document is published first.
    fn scheduleFor(ref self, view str path, int delayMs, bool deps) {
        if self.shutdown { return; }
        let at = unsafe { core.nowNanos() } + delayMs * 1000000;
        for d in self.docs {
            if d.path == path {
                ref self.setTimer(d.uri, at);
            } else if deps && self.dependsOn(d.path, path) {
                // a document not analysed yet that is due already stays so:
                // its analysis reads every open document's text then
                if self.graphIdx.get(d.path) < 0 && self.hasTimer(d.uri) { continue; }
                ref self.setTimer(d.uri, at + 1);
            }
        }
    }

    fn hasTimer(view self, view str uri) : bool { self.tUri.contains(uri) }

    fn setTimer(ref self, view str uri, int at) {
        var k = 0;
        while k < self.tUri.len() {
            if self.tUri[k] == uri {
                self.tAt[k] = at;
                return;
            }
            k += 1;
        }
        ref self.tUri.push(uri);
        ref self.tAt.push(at);
    }

    // analysis returns the index of an up-to-date analysis of the document
    // (forced: checked even with syntax errors, for completion and
    // signature help).
    fn analysis(ref self, view Doc d, bool force) : int {
        var i = 0;
        while i < self.cUri.len() {
            if self.cUri[i] == d.uri && self.cForced[i] == force {
                if self.cVersion[i] == d.version && self.cText[i] == d.text { return i; }
                ref self.cUri.remove(i);
                ref self.cForced.remove(i);
                ref self.cVersion.remove(i);
                ref self.cText.remove(i);
                ref self.cA.remove(i);
                break;
            }
            i += 1;
        }
        // a std document (path std/<rel>) is analysed as the std module it belongs to
        let a = if d.path.startsWith("std/") { ref self.analyzeStd(d.path, force) } else { ref self.analyzeText(d.path, d.text, self.noLint, force) };
        ref self.cUri.push(d.uri);
        ref self.cForced.push(force);
        ref self.cVersion.push(d.version);
        ref self.cText.push(d.text);
        ref self.cA.push(a);
        self.cA.len() - 1
    }

    // analyzeText analyzes the program whose main file is at path with
    // contents text: on the base its program wants when there is one that
    // is up to date (built first for a document's own text), else whole.
    fn analyzeText(ref self, view str path, view str text, bool noLint, bool force) : eanalysis.Analysis {
        let o = self.optionsFor(path, noLint, force);
        let cfg = "{o.target}|{o.stdDir}|{o.includes.join(";")}";
        let t0 = unsafe { core.nowNanos() };
        let imps = self.wantedImports(path, text);
        var bi = ref self.baseOf(path, cfg, imps);
        var why = "no base";
        if bi < 0 {
            // a base of some of the modules it wants: the program checks the
            // others itself, which beats building a base of its own
            let sub = ref self.subsetBase(path, cfg, imps);
            if sub >= 0 {
                let a = ref self.analyzeOnBase(sub, path, text, o, ref why);
                if why == "" {
                    self.nOnBase += 1;
                    self.logf("analyzed {path} on a base of some of its imports ({self.bases[sub].mods} modules kept) for {self.targetOS()} (force={force}) in {msSince(t0)} ms");
                    if !force { ref self.noteGraph(path, a); }
                    return a;
                }
                self.logf("cannot analyze {path} on a base of some of its imports: {why}");
            }
        }
        if bi < 0 && !force && self.isOpen(path) { bi = ref self.buildBase(path, text, cfg, imps, o); }
        if bi >= 0 {
            let t1 = unsafe { core.nowNanos() };
            let a = ref self.analyzeOnBase(bi, path, text, o, ref why);
            if why == "" {
                self.nOnBase += 1;
                self.logf("analyzed {path} on a base ({self.bases[bi].mods} modules kept) for {self.targetOS()} (force={force}) in {msSince(t0)} ms ({msSince(t1)} ms on the base: {a.timing})");
                if !force { ref self.noteGraph(path, a); }
                return a;
            }
        }
        let a = eanalysis.analyze("{path}", "{text}", o);
        self.nWhole += 1;
        self.logf("analyzed {path} for {self.targetOS()} (force={force}) in {msSince(t0)} ms, whole: {why}");
        if !force { ref self.noteGraph(path, a); }
        a
    }

    // analyzeOnBase analyzes the program on base i: from the copy of it a
    // background task made, when that is of this base (waiting for it if it
    // is still being made: it is no slower than copying here), else a copy
    // made now. It then starts the next copy of the base.
    fn analyzeOnBase(ref self, int i, view str path, view str text, view eanalysis.AnalyzeOptions o, ref str why) : eanalysis.Analysis {
        let id = self.baseId[i];
        var a = eanalysis.noAnalysis();
        if self.spare != null && self.spareBase == id {
            let t0 = unsafe { core.nowNanos() };
            let t = self.spare ?? panic("spare");
            let start = unsafe { eanalysis.unbox(await t) };
            self.spare = null;
            let waited = msSince(t0);
            a = eanalysis.analyzeOnCopy(self.bases[i], start, "{path}", "{text}", o, ref why);
            a.timing = "spare copy (waited {waited} ms), {a.timing}";
        } else {
            a = eanalysis.analyzeOn(self.bases[i], "{path}", "{text}", o, ref why);
        }
        if self.spareBase != id { ref self.dropSpare(false); }
        if self.spare == null && !self.shutdown {
            self.spare = unsafe { spawn eanalysis.spareOf(self.bases[i].clone()) };
            self.spareBase = id;
        }
        a
    }

    // dropSpare lets the spare copy go, waiting for it if it is still being
    // made (at most a copy's time); at exit one still being made is left.
    fn dropSpare(ref self, bool exiting) {
        if self.spare != null {
            let t = self.spare ?? panic("spare");
            if exiting && !t.done() {
                unsafe { t.detach(); }
            } else {
                let a = unsafe { eanalysis.unbox(await t) };
            }
        }
        self.spare = null;
        self.spareBase = -1;
    }

    // optionsFor are the options a program with its main file at path is
    // analyzed with: the open documents' text in place of their files.
    fn optionsFor(view self, view str path, bool noLint, bool force) : eanalysis.AnalyzeOptions {
        var o = eanalysis.AnalyzeOptions {
            stdDir: self.opt.stdSrc, embPaths: self.opt.embPaths, embSrcs: self.opt.embSrcs, target: self.targetOS(), noLint: noLint,
            overlayPaths: List<str>(), overlayTexts: List<str>(), force: force,
            // a bimake project's import folders, as bimake gives them to bic (#616)
            includes: bimake.importDirs(path),
        };
        for d in self.docs {
            if d.path != path {
                ref o.overlayPaths.push(d.path);
                ref o.overlayTexts.push(d.text);
            }
        }
        o
    }

    // noteGraph keeps the module graph of a document's program from its
    // analysis: the base it wants next (wantedImports), and which documents
    // a change to a file affects (dependsOn).
    fn noteGraph(ref self, view str path, view eanalysis.Analysis a) {
        let g = eanalysis.graphOf(a.c);
        let gi = self.graphIdx.get(path);
        if gi >= 0 {
            self.graphs[gi] = g;
        } else {
            ref self.graphIdx.put(path, self.graphs.len());
            ref self.graphs.push(g);
        }
    }

    // wantedImports are the imports of the base for the program whose main
    // file is at path: the modules it loads that neither are an edited file
    // (or the main file) nor import one, from the graph of its last
    // analysis, else the file's own imports.
    fn wantedImports(view self, view str path, view str text) : List<str> {
        var vol = self.volatile;
        ref vol.put(path, 1);
        let gi = self.graphIdx.get(path);
        if gi >= 0 { return eanalysis.baseImports(self.graphs[gi], vol); }
        eanalysis.directImports(path, text)
    }

    // baseOf finds the base for configuration cfg holding the modules imps,
    // dropping one that is out of date: a file changed since it was built,
    // or edited at all (an edited file is analyzed with the program, never
    // kept in a base). The document at path becomes one of its users. -1
    // when there is none.
    fn baseOf(ref self, view str path, view str cfg, view List<str> imps) : int {
        let key = "{cfg}#{imps.join(";")}";
        var found = -1;
        var i = 0;
        while i < self.bases.len() {
            if self.baseKey[i] != key {
                i += 1;
                continue;
            }
            let stale = self.staleFile(i);
            if stale != "" {
                self.logf("dropped a base: {stale} changed");
                ref self.removeBase(i);
                continue;
            }
            found = i;
            i += 1;
        }
        if found >= 0 {
            // most recently used last
            let b = mem.take(self.bases[found]);
            let k = self.baseKey[found];
            var us = self.baseUsers[found];
            let im = self.baseImports[found];
            let id = self.baseId[found];
            ref self.removeBase(found);
            if !us.contains(path) { ref us.push(path); }
            ref self.bases.push(b);
            ref self.baseKey.push(k);
            ref self.baseUsers.push(us);
            ref self.baseImports.push(im);
            ref self.baseId.push(id);
            found = self.bases.len() - 1;
        }
        found
    }

    // subsetBase finds the base for configuration cfg with the most modules
    // that holds only modules of imps (none an edited file: those are not
    // in imps), up to date, and makes the document at path one of its
    // users; -1 for none.
    fn subsetBase(ref self, view str path, view str cfg, view List<str> imps) : int {
        let pre = "{cfg}#";
        var best = -1;
        var i = 0;
        while i < self.bases.len() {
            var fits = self.baseKey[i].startsWith(pre) && self.bases[i].usable && self.baseImports[i].len() > 0;
            for m in self.baseImports[i] {
                if !imps.contains(m) { fits = false; }
            }
            if fits {
                let stale = self.staleFile(i);
                if stale != "" {
                    self.logf("dropped a base: {stale} changed");
                    ref self.removeBase(i);
                    continue;
                }
            }
            if fits && (best < 0 || self.bases[i].mods > self.bases[best].mods) { best = i; }
            i += 1;
        }
        if best >= 0 {
            let im = self.baseImports[best];
            return ref self.baseOf(path, cfg, im);
        }
        -1
    }

    // staleFile names a file of base i that was edited or no longer has
    // the text the base checked; "" when none does.
    fn staleFile(view self, int i) : str {
        var k = 0;
        while k < self.bases[i].files.len() {
            let f = self.bases[i].files[k];
            if self.volatile.has(f) { return "{f}"; }
            var text = "";
            var open = false;
            for d in self.docs {
                if d.path == f {
                    text = d.text;
                    open = true;
                }
            }
            if !open {
                match fs.readText(f) {
                    Ok(t) => { text = t; },
                    Err(e) => { return "{f}"; },
                }
            }
            if text != self.bases[i].texts[k] { return "{f}"; }
            k += 1;
        }
        ""
    }

    // buildBase builds the base of modules imps for the document at path
    // (wantedImports): when the document is new and one of its imports is
    // an edited file or imports one, the base's own graph says which
    // modules to keep, and the base is built again with those.
    fn buildBase(ref self, view str path, view str text, view str cfg, view List<str> imps0, view eanalysis.AnalyzeOptions o) : int {
        let t0 = unsafe { core.nowNanos() };
        var vol = self.volatile;
        ref vol.put(path, 1);
        let gi = self.graphIdx.get(path);
        var imps = imps0;
        let stub = "{pos.dirOf(path)}/{eanalysis.BASE_FILE}";
        var o2 = o;
        o2.noLint = self.noLint;
        o2.force = false;
        var b = eanalysis.analyzeBase(stub, eanalysis.baseStub(imps), o2);
        if gi < 0 && baseHas(b, vol) {
            imps = eanalysis.baseImports(eanalysis.graphOf(b.c), vol);
            let again = ref self.baseOf(path, cfg, imps);
            if again >= 0 { return again; }
            b = eanalysis.analyzeBase(stub, eanalysis.baseStub(imps), o2);
        }
        if baseHas(b, vol) { b.why = "it holds an edited file"; }
        b.usable = b.why == "";
        self.nBases += 1;
        self.logf("built a base for {path}: {b.mods} modules, {b.files.len()} files, in {msSince(t0)} ms ({b.timing}){if b.usable { "" } else { ", not usable: {b.why}" }}");
        while self.bases.len() >= MAX_BASES { ref self.removeBase(0); }
        ref self.bases.push(Shared<eanalysis.Base>.new(b));
        ref self.baseKey.push("{cfg}#{imps.join(";")}");
        var us = List<str>();
        ref us.push(path);
        ref self.baseUsers.push(us);
        ref self.baseImports.push(imps);
        ref self.baseId.push(self.nextBaseId);
        self.nextBaseId += 1;
        self.bases.len() - 1
    }

    fn isOpen(view self, view str path) : bool {
        for d in self.docs {
            if d.path == path { return true; }
        }
        false
    }

    fn removeBase(ref self, int i) {
        ref self.bases.remove(i);
        ref self.baseKey.remove(i);
        ref self.baseUsers.remove(i);
        ref self.baseImports.remove(i);
        ref self.baseId.remove(i);
    }

    // dropBases drops every base.
    fn dropBases(ref self) {
        while self.bases.len() > 0 { ref self.removeBase(0); }
    }

    // leaveBases takes the closed document at path off the bases' users,
    // dropping the bases no open document uses.
    fn leaveBases(ref self, view str path) {
        var i = 0;
        while i < self.bases.len() {
            var us = List<str>();
            for u in self.baseUsers[i] {
                if u != path && self.isOpen(u) { ref us.push(u); }
            }
            if us.len() == 0 {
                ref self.removeBase(i);
            } else {
                self.baseUsers[i] = us;
                i += 1;
            }
        }
    }

    // analyzeStd analyzes the std file at path (std/<rel>) as part of its
    // module: the whole module checked and indexed, for a target the file
    // is built for (fs_windows.bi is checked for windows), with an empty
    // program as the main file.
    fn analyzeStd(ref self, view str path, bool force) : eanalysis.Analysis {
        let rel = path.sub(4, path.len());
        let slash = util.lastByte(rel, 47);
        let modName = if slash > 0 { "std.{rel.sub(0, slash).replace("/", ".")}" } else { "" };
        var o = eanalysis.AnalyzeOptions {
            stdDir: self.opt.stdSrc, embPaths: self.opt.embPaths, embSrcs: self.opt.embSrcs, target: stdTarget(rel, self.targetOS()), noLint: true,
            overlayPaths: List<str>(), overlayTexts: List<str>(), force: force, stdModule: modName,
        };
        o.arch = stdArch(rel);
        let a = eanalysis.analyze(STD_MAIN, "", o);
        self.logf("analyzed {path} as {modName} for {o.target} (force={force})");
        a
    }

    // isStdPath reports whether path is one of the std files written out
    // for go-to-definition.
    fn isStdPath(view self, view str path) : bool {
        if self.opt.stdDir != "" && path.startsWith("{self.opt.stdDir}/") { return true; }
        path.contains("/bismuth/std-")
    }

    // publish analyzes one document and sends its diagnostics.
    fn publish(ref self, view str uri) {
        var send = false;
        let params = ref self.publishParams(uri, ref send);
        if send { self.notify("textDocument/publishDiagnostics", params); }
    }

    // publishParams are the params of the publishDiagnostics notification
    // for one document; send is false when it has none to send (not open,
    // not a .bi file, or a std file).
    fn publishParams(ref self, view str uri, ref bool send) : str {
        send = false;
        let i = self.docIndex(uri);
        if i < 0 { return ""; }
        let d = self.docs[i];
        if !d.path.endsWith(".bi") || self.isStdPath(d.path) { return ""; }
        let ai = ref self.analysis(d, false);
        let diags = self.diagnostics(d, ai);
        send = true;
        "\{\"diagnostics\":{diags},\"uri\":{rpc.jstr(uri)},\"version\":{d.version}}"
    }

    fn diagnostics(view self, view Doc d, int ai) : str { self.diagnosticsOf(d, self.cA[ai]) }

    // diagnosticsOf lists an analysis's diagnostics for document d, each
    // once, in position order (the order an analysis found them in is the
    // order it checked things in, which an analysis on a base changes).
    fn diagnosticsOf(view self, view Doc d, view eanalysis.Analysis a) : str {
        var out = List<str>();
        var keys = List<str>();
        let ls = pos.lineStarts(d.text);
        var seen = util.StrMap.new();
        var k = 0;
        while k < a.dMsg.len() {
            let file = a.dFile[k];
            let line = a.dLine[k];
            let col = a.dCol[k];
            k += 1;
            var sev = 1;
            if a.dWarn[k - 1] { sev = 2; }
            var msg = a.dMsg[k - 1];
            var sl = 0;
            var sc = 0;
            var el = 0;
            var ec = 0;
            if file == d.path || file == "" {
                self.diagRange(d.text, ls, line, col, ref sl, ref sc, ref el, ref ec);
            } else {
                // a problem in a module this file imports: report it at the import
                let ii = a.imports.get(file);
                if ii < 0 || a.dWarn[k - 1] { continue; }
                let imp = a.importNodes[ii];
                let il = nodeLocOf(a, imp);
                self.diagRange(d.text, ls, il.line, il.col, ref sl, ref sc, ref el, ref ec);
                el = sl;
                let lt = pos.lineAt(d.text, ls, sl);
                ec = pos.byteToUnits(lt, lt.len(), self.utf8);
                var okr = false;
                var rel = pos.relPath(pos.dirOf(d.path), file, ref okr);
                if !okr { rel = file; }
                msg = "{rel}:{line}:{col}: {msg}";
            }
            let key = "\{\{\{sl} {sc}} \{{el} {ec}}\}|{sev}|{msg}";
            if seen.has(key) { continue; }
            ref seen.put(key, 1);
            ref keys.push("{sl:010} {sc:010} {el:010} {ec:010} {sev} {msg}");
            ref out.push("\{\"range\":{jrange(sl, sc, el, ec)},\"severity\":{sev},\"source\":\"bic\",\"message\":{rpc.jstr(msg)}}");
        }
        var order = List<int>();
        for i in 0..keys.len() { ref order.push(i); }
        let sorted = order.stableSortBy((x, y) => eanalysis.strLess(keys[x], keys[y]));
        var res = List<str>();
        for i in sorted { ref res.push(out[i]); }
        rpc.jarr(res)
    }

    // diagRange covers the token at a 1-based line and byte column.
    fn diagRange(view self, view str text, view List<int> ls, int line0, int col0, ref int sl, ref int sc, ref int el, ref int ec) {
        var line = line0;
        var col = col0;
        if line < 1 {
            line = 1;
            col = 1;
        }
        var l = line - 1;
        if l >= ls.len() { l = ls.len() - 1; }
        let lt = pos.lineAt(text, ls, l);
        var b = col - 1;
        if b > lt.len() { b = lt.len(); }
        if b < 0 { b = 0; }
        var e = b;
        if e < lt.len() && pos.isIdentByte(int(lt.byteAt(e))) {
            while e < lt.len() && pos.isIdentByte(int(lt.byteAt(e))) { e += 1; }
        } else if e < lt.len() && lt.byteAt(e) == 34 {
            e += 1;
            while e < lt.len() && lt.byteAt(e) != 34 {
                if lt.byteAt(e) == 92 { e += 1; }
                e += 1;
            }
            if e < lt.len() { e += 1; }
        } else if e < lt.len() {
            e += 1;
        }
        if e > lt.len() { e = lt.len(); }
        sl = l;
        sc = pos.byteToUnits(lt, b, self.utf8);
        el = l;
        ec = pos.byteToUnits(lt, e, self.utf8);
    }

    // ---------------------------------------------------------------- positions

    // atDoc decodes a position request into its document, open or std
    // (docFor), and a location; false for an unknown document.
    fn atDoc(ref self, view json.Value p, ref eanalysis.Loc l, ref Doc d) : bool {
        if !ref self.docFor(p["textDocument"]["uri"].str() ?? "", ref d) { return false; }
        let ls = pos.lineStarts(d.text);
        let line = p["position"]["line"].int() ?? 0;
        let lt = pos.lineAt(d.text, ls, line);
        l = eanalysis.mkLoc(d.path, line + 1, pos.unitsToByte(lt, p["position"]["character"].int() ?? 0, self.utf8) + 1);
        true
    }

    // at decodes a position request into the document and a location.
    fn at(view self, view json.Value p, ref eanalysis.Loc l) : int {
        let i = self.docIndex(p["textDocument"]["uri"].str() ?? "");
        if i < 0 { return -1; }
        let d = self.docs[i];
        let ls = pos.lineStarts(d.text);
        let line = p["position"]["line"].int() ?? 0;
        let lt = pos.lineAt(d.text, ls, line);
        l = eanalysis.mkLoc(d.path, line + 1, pos.unitsToByte(lt, p["position"]["character"].int() ?? 0, self.utf8) + 1);
        i
    }

    // fileText returns the text of any file the server can show positions in.
    fn fileText(ref self, view str path, int ai) : str {
        for d in self.docs {
            if d.path == path { return "{d.text}"; }
        }
        if ai >= 0 {
            let f = ref self.cA[ai].file(path);
            if f >= 0 { return "{self.cA[ai].fileList[f].src}"; }
        }
        fs.readText(path).or("")
    }

    // shownPath is the path an editor opens a file of an analysis by, the
    // std files written out first, and its text in text; "" for none.
    fn shownPath(ref self, view str file, int ai, ref str text) : str {
        if file == "" { return ""; }
        if file.startsWith("std/") {
            let dir = ref self.stdRoot();
            if dir == "" { return ""; }
            var okr = false;
            text = self.stdSource(file.sub(4, file.len()), ref okr);
            if !okr { return ""; }
            return pos.joinPath(dir, file.sub(4, file.len()));
        }
        text = ref self.fileText(file, ai);
        "{file}"
    }

    // location converts a location of a name of n bytes to an LSP
    // location, writing std files out first; "" when it has none.
    fn location(ref self, view eanalysis.Loc l, int n, int ai) : str {
        var text = "";
        let path = ref self.shownPath(l.file, ai, ref text);
        if path == "" { return ""; }
        let ls = pos.lineStarts(text);
        let lt = pos.lineAt(text, ls, l.line - 1);
        let b = l.col - 1;
        "\{\"uri\":{rpc.jstr(pos.pathToURI(path))},\"range\":{jrange(l.line - 1, pos.byteToUnits(lt, b, self.utf8), l.line - 1, pos.byteToUnits(lt, b + n, self.utf8))}}"
    }

    fn rangeOf(view self, view str text, view List<int> ls, view eanalysis.Loc from, view eanalysis.Loc to) : str {
        let lf = pos.lineAt(text, ls, from.line - 1);
        let lt = pos.lineAt(text, ls, to.line - 1);
        jrange(from.line - 1, pos.byteToUnits(lf, from.col - 1, self.utf8), to.line - 1, pos.byteToUnits(lt, to.col - 1, self.utf8))
    }

    // stdRoot writes the std sources to a cache directory once, so
    // definitions inside the standard library open as real files.
    fn stdRoot(ref self) : str {
        if self.stdDone { return "{self.stdDir}"; }
        self.stdDone = true;
        var files = List<str>();
        if self.opt.stdSrc == "" {
            for p in complete.sortWalk(self.opt.embPaths) { ref files.push("std/{p}"); }
        } else {
            files = stdFiles(self.opt.stdSrc);
        }
        var h = crypto.Hasher.new(crypto.Hash.Sha256);
        var srcs = List<str>();
        for f in files {
            var okr = false;
            let src = self.stdSource(f.sub(4, f.len()), ref okr);
            ref srcs.push(src);
            unsafe {
                ref h.updateStr(f);
                ref h.updateStr("\x00");
                ref h.updateStr(src);
                ref h.updateStr("\x00");
            }
        }
        let sum = unsafe { h.finish() };
        var base = self.opt.stdDir;
        if base == "" {
            var cd = os.env("XDG_CACHE_HOME") ?? "";
            if cd == "" || !cd.startsWith("/") {
                let home = os.env("HOME") ?? "";
                if home != "" { cd = "{home}/.cache"; } else { cd = os.env("TMPDIR") ?? "/tmp"; }
            }
            base = pos.joinPath(cd, "bismuth");
        }
        let dir = pos.joinPath(base, "std-{hex.encode(sum).sub(0, 12)}");
        if fs.exists(pos.joinPath(dir, ".complete")) {
            self.stdDir = dir;
            return "{dir}";
        }
        var k = 0;
        while k < files.len() {
            let p = pos.joinPath(dir, files[k].sub(4, files[k].len()));
            mkdirAll(pos.dirOf(p));
            match fs.write(p, srcs[k]) {
                Ok(x) => {},
                Err(e) => {
                    self.logf("std: {e}");
                    return "";
                },
            }
            k += 1;
        }
        match fs.write(pos.joinPath(dir, ".complete"), "") {
            Ok(x) => {},
            Err(e) => {},
        }
        self.stdDir = dir;
        "{dir}"
    }

    // stdFileSource answers bismuth/source: the text of a std file a
    // location points into (one stdRoot wrote out), for editors that open
    // only their project's files and show it read only. null for any file
    // outside the std folder.
    fn stdFileSource(ref self, view json.Value p) : Result {
        let rel = ref self.stdRel(p["textDocument"]["uri"].str() ?? "");
        if rel == "" { return none(); }
        var okr = false;
        let src = self.stdSource(rel, ref okr);
        if !okr { return none(); }
        ok("\{\"source\":{rpc.jstr(src)},\"path\":{rpc.jstr("std/{rel}")}}")
    }

    // stdRel is the path relative to std/ of the std file a uri names in
    // the folder stdRoot writes; "" for any other uri (`..` included).
    fn stdRel(ref self, view str uri) : str {
        let path = pos.uriToPath(uri);
        if path == "" { return ""; }
        let file = slashPath(path);
        // only a path that can be in the std folder writes it out
        if !file.contains("/bismuth/std-") && !(self.opt.stdDir != "" && file.startsWith("{slashPath(self.opt.stdDir)}/")) { return ""; }
        let dir = ref self.stdRoot();
        if dir == "" { return ""; }
        let root = slashPath(dir);
        if !file.startsWith("{root}/") { return ""; }
        let rel = file.sub(root.len() + 1, file.len());
        if rel == "" || rel.contains("..") { return ""; }
        rel
    }

    // docFor is the document a uri names: a std file in the std folder,
    // which an editor may show without opening it (by bismuth/source), as
    // the std file it is (path std/<rel>, the std source as its text);
    // else a document the client opened. False for neither.
    fn docFor(ref self, view str uri, ref Doc d) : bool {
        let rel = ref self.stdRel(uri);
        if rel != "" {
            var okr = false;
            let src = self.stdSource(rel, ref okr);
            if okr {
                d = Doc { uri: "{uri}", path: "std/{rel}", text: src, version: 0 };
                return true;
            }
        }
        let i = self.docIndex(uri);
        if i >= 0 {
            d = self.docs[i];
            return true;
        }
        // a Bismuth file of the workspace the client has not opened, read
        // from disk: a link in a hover (a type's definition) is asked
        // about by its uri
        let path = pos.uriToPath(uri);
        if path == "" || !path.endsWith(".bi") || uri.contains("/../") || self.isStdPath(path) || !self.inWorkspace(path) { return false; }
        match fs.readText(path) {
            Ok(text) => {
                d = Doc { uri: "{uri}", path: path, text: text, version: -1 };
                true
            },
            Err(e) => false,
        }
    }

    // inWorkspace reports whether a path is inside one of the workspace's
    // folders, with no .. in it.
    fn inWorkspace(view self, view str path) : bool {
        let p = slashPath(path);
        if p.contains("/../") || p.endsWith("/..") { return false; }
        for r in self.roots {
            let root = slashPath(r);
            if root != "" && p.startsWith(if root.endsWith("/") { root } else { "{root}/" }) { return true; }
        }
        false
    }

    // stdSource is a std file's text by its path relative to std/.
    fn stdSource(view self, view str rel, ref bool okr) : str {
        okr = true;
        if self.opt.stdSrc == "" {
            var i = 0;
            while i < self.opt.embPaths.len() {
                if self.opt.embPaths[i] == rel { return "{self.opt.embSrcs[i]}"; }
                i += 1;
            }
            okr = false;
            return "";
        }
        match fs.readText("{self.opt.stdSrc}/{rel}") {
            Ok(t) => { return t; },
            Err(e) => {
                okr = false;
                return "";
            },
        }
    }

    // ---------------------------------------------------------------- hover

    // occAt finds the occurrence at a position request: the analysis index
    // and the occurrence (-1 for none); the document in d.
    fn occAt(ref self, view json.Value p, ref Doc d, ref int occ) : int {
        var l = eanalysis.noLoc();
        occ = -1;
        if !ref self.atDoc(p, ref l, ref d) { return -1; }
        var ai = ref self.analysis(d, false);
        occ = ref self.cA[ai].occAt(l);
        if occ < 0 && !self.cA[ai].checked {
            ai = ref self.analysis(d, true);
            occ = ref self.cA[ai].occAt(l);
        }
        ai
    }

    fn hover(ref self, view json.Value p) : Result {
        var d = noDoc();
        var o = -1;
        let ai = ref self.occAt(p, ref d, ref o);
        if o < 0 { return none(); }
        let ls = pos.lineStarts(d.text);
        let ol = self.cA[ai].oLoc[o];
        let rng = self.rangeOf(d.text, ls, ol, eanalysis.mkLoc(ol.file, ol.line, ol.col + self.cA[ai].oLen[o]));
        // a binding's type, its names linked to their definitions: an
        // editor can show their hovers in turn, or go to them
        let e = self.cA[ai].oEnt[o];
        let k = self.cA[ai].eKind[e];
        var typeLine = "";
        if k == eanalysis.EVAR || k == eanalysis.EPARAM || k == eanalysis.EFIELD || k == eanalysis.ECONST {
            var t = self.cA[ai].oType[o];
            if t == "" { t = self.cA[ai].eType[e]; }
            let ents = ref self.typeEnts(ai, o);
            typeLine = ref self.linkedType(t, ai, ents);
        }
        ok("\{\"contents\":\{\"kind\":\"markdown\",\"value\":{rpc.jstr(hoverText(self.cA[ai], o, typeLine))}},\"range\":{rng}}")
    }

    // typeEnts are the entities of the declared types an occurrence's type
    // is made of (List<Event>: List, Event), by the checker's type: the
    // types of a binding written without one are named nowhere in the file.
    fn typeEnts(ref self, int ai, int o) : List<int> {
        var out = List<int>();
        let t = self.cA[ai].oTypeId[o];
        if t >= 0 { ref self.cA[ai].typeDecls(t, ref out, 0); }
        out
    }

    // typeEnt is the entity of the type a name (maybe module-qualified)
    // names, one declared somewhere it can be shown; -1 for none.
    fn typeEnt(view self, int ai, view str name) : int {
        var t = "{name}";
        var qual = "";
        let dot = util.lastByte(t, 46);
        if dot >= 0 {
            qual = t.sub(0, dot);
            t = t.sub(dot + 1, t.len());
        }
        var found = -1;
        var e = 0;
        while e < self.cA[ai].eKind.len() {
            if self.cA[ai].eKind[e] == eanalysis.ETYPE && self.cA[ai].eName[e] == t && self.cA[ai].eDef[e].file != "" {
                // a qualified name prefers the type of that module
                let m = self.cA[ai].eModule[e];
                if qual == "" || m == qual || m.endsWith(".{qual}") { return e; }
                if found < 0 { found = e; }
            }
            e += 1;
        }
        found
    }

    // locLink is a link to a location, as editors open them: the file's
    // uri with #L<line>,<column> (both from 1); "" when it has none.
    fn locLink(ref self, view eanalysis.Loc l, int ai) : str {
        var text = "";
        let path = ref self.shownPath(l.file, ai, ref text);
        if path == "" { return ""; }
        let ls = pos.lineStarts(text);
        let lt = pos.lineAt(text, ls, l.line - 1);
        "{pos.pathToURI(path)}#L{l.line},{pos.byteToUnits(lt, l.col - 1, self.utf8) + 1}"
    }

    // linkedType writes a type as markdown with each type name in it that
    // has a definition linked to it: [`List`](…)`<`[`Event`](…)`>`; "" when
    // no name in it has one.
    fn linkedType(ref self, view str t, int ai, view List<int> ents) : str {
        var b = StrBuf.new();
        var plain = StrBuf.new();
        var links = 0;
        var i = 0;
        while i < t.len() {
            let c = int(t.byteAt(i));
            if pos.isIdentStartByte(c) {
                var j = i;
                while j < t.len() && (pos.isIdentByte(int(t.byteAt(j))) || (t.byteAt(j) == 46 && j + 1 < t.len() && pos.isIdentStartByte(int(t.byteAt(j + 1))))) { j += 1; }
                let name = t.sub(i, j);
                // the type's own declarations first, by name, then any of that name
                let dot = util.lastByte(name, 46);
                let head = if dot >= 0 { name.sub(dot + 1, name.len()) } else { name };
                var e = -1;
                for x in ents {
                    if e < 0 && self.cA[ai].eName[x] == head && self.cA[ai].eDef[x].file != "" { e = x; }
                }
                if e < 0 { e = self.typeEnt(ai, name); }
                var link = "";
                if e >= 0 { link = ref self.locLink(self.cA[ai].eDef[e], ai); }
                if link != "" {
                    if plain.len() > 0 { ref b.write("`{ref plain.take()}`"); }
                    ref b.write("[`{name}`]({link})");
                    links += 1;
                } else {
                    ref plain.write(name);
                }
                i = j;
            } else {
                ref plain.write(t.sub(i, i + 1));
                i += 1;
            }
        }
        if links == 0 { return ""; }
        if plain.len() > 0 { ref b.write("`{ref plain.take()}`"); }
        b.str()
    }

    // ---------------------------------------------------------------- navigation

    fn definition(ref self, view json.Value p) : Result {
        var d = noDoc();
        var o = -1;
        let ai = ref self.occAt(p, ref d, ref o);
        if o < 0 { return none(); }
        let e = self.cA[ai].oEnt[o];
        var n = self.cA[ai].eName[e].len();
        if self.cA[ai].eKind[e] == eanalysis.EMODULE { n = 0; }
        let def = self.cA[ai].eDef[e];
        let loc = ref self.location(def, n, ai);
        if loc == "" { return none(); }
        ok("[{loc}]")
    }

    fn typeDefinition(ref self, view json.Value p) : Result {
        var d = noDoc();
        var o = -1;
        let ai = ref self.occAt(p, ref d, ref o);
        if o < 0 { return none(); }
        var t = self.cA[ai].oType[o];
        let e0 = self.cA[ai].oEnt[o];
        if t == "" { t = self.cA[ai].eType[e0]; }
        // strip nullable, result and generic arguments down to the head type
        if t.endsWith("?") { t = t.sub(0, t.len() - 1); }
        let r = t.find(" ! ");
        if r != null { t = t.sub(0, r); }
        let g = t.find("<");
        if g != null { t = t.sub(0, g); }
        // the type as the checker has it, else as it is written
        let ents = ref self.typeEnts(ai, o);
        var e = -1;
        for x in ents {
            if e < 0 && self.cA[ai].eDef[x].file != "" { e = x; }
        }
        if e < 0 { e = self.typeEnt(ai, t); }
        if e < 0 { return none(); }
        let def = self.cA[ai].eDef[e];
        let loc = ref self.location(def, self.cA[ai].eName[e].len(), ai);
        if loc == "" { return none(); }
        ok("[{loc}]")
    }

    fn references(ref self, view json.Value p) : Result {
        let incl = p["context"]["includeDeclaration"].bool() ?? false;
        var d = noDoc();
        var o = -1;
        let ai = ref self.occAt(p, ref d, ref o);
        if o < 0 { return none(); }
        var out = List<str>();
        let e = self.cA[ai].oEnt[o];
        for r in self.cA[ai].references(e) {
            if self.cA[ai].oDef[r] && !incl { continue; }
            let rl = self.cA[ai].oLoc[r];
            let loc = ref self.location(rl, self.cA[ai].oLen[r], ai);
            if loc != "" { ref out.push(loc); }
        }
        let def = self.cA[ai].eDef[e];
        if incl && def.file != "" && def.file.startsWith("std/") {
            let loc = ref self.location(def, self.cA[ai].eName[e].len(), ai);
            if loc != "" { ref out.insert(0, loc); }
        }
        ok(rpc.jarr(out))
    }

    fn documentHighlight(ref self, view json.Value p) : Result {
        var d = noDoc();
        var o = -1;
        let ai = ref self.occAt(p, ref d, ref o);
        if o < 0 { return none(); }
        let ls = pos.lineStarts(d.text);
        var out = List<str>();
        for r in self.cA[ai].references(self.cA[ai].oEnt[o]) {
            let rl = self.cA[ai].oLoc[r];
            if rl.file != d.path { continue; }
            var kind = 2; // read
            if self.cA[ai].oDef[r] { kind = 3; } // write
            ref out.push("\{\"range\":{self.rangeOf(d.text, ls, rl, eanalysis.mkLoc(rl.file, rl.line, rl.col + self.cA[ai].oLen[r]))},\"kind\":{kind}}");
        }
        ok(rpc.jarr(out))
    }

    // ---------------------------------------------------------------- symbols

    fn documentSymbol(ref self, view json.Value p) : Result {
        var d = noDoc();
        if !ref self.docFor(p["textDocument"]["uri"].str() ?? "", ref d) { return none(); }
        let o = outline.parseOutline(d.path, d.text);
        let ls = pos.lineStarts(d.text);
        if !self.hierSyms {
            var out = List<str>();
            self.flat(d, ls, o, o.top, "", ref out);
            return ok(rpc.jarrNil(out));
        }
        ok(self.conv(d, ls, o, o.top))
    }

    fn flat(view self, view Doc d, view List<int> ls, view outline.Outline o, view List<int> its, view str parent, ref List<str> out) {
        for it in its {
            var cn = "";
            if parent != "" { cn = ",\"containerName\":{rpc.jstr(parent)}"; }
            ref out.push("\{\"name\":{rpc.jstr(o.name[it])},\"kind\":{symbolKind(o, it)},\"location\":\{\"uri\":{rpc.jstr(d.uri)},\"range\":{self.rangeOf(d.text, ls, o.start[it], o.end[it])}}{cn}}");
            self.flat(d, ls, o, o.children[it], o.name[it], ref out);
        }
    }

    fn conv(view self, view Doc d, view List<int> ls, view outline.Outline o, view List<int> its) : str {
        var out = List<str>();
        for it in its {
            let sl = o.sel[it];
            var sel = self.rangeOf(d.text, ls, sl, eanalysis.mkLoc(sl.file, sl.line, sl.col + o.name[it].len()));
            if o.typeKind[it] == "impl" {
                let st = o.start[it];
                sel = self.rangeOf(d.text, ls, st, eanalysis.mkLoc(st.file, st.line, st.col + 4));
            }
            let full = self.rangeOf(d.text, ls, o.start[it], o.end[it]);
            var detail = "";
            if o.detail[it] != "" { detail = ",\"detail\":{rpc.jstr(o.detail[it])}"; }
            var children = "";
            if o.children[it].len() > 0 { children = ",\"children\":{self.conv(d, ls, o, o.children[it])}"; }
            ref out.push("\{\"name\":{rpc.jstr(o.name[it])}{detail},\"kind\":{symbolKind(o, it)},\"range\":{full},\"selectionRange\":{sel}{children}}");
        }
        rpc.jarr(out)
    }

    fn workspaceSymbol(ref self, view json.Value p) : Result {
        let q = (p["query"].str() ?? "").toLower();
        var files = util.StrMap.new();
        var paths = List<str>();
        for d in self.docs {
            if !files.has(d.path) {
                ref files.put(d.path, 1);
                ref paths.push(d.path);
            }
        }
        for root in self.roots { walkRoot(root, root, ref files, ref paths); }
        let sorted = complete.sortStrs(paths);
        var out = List<str>();
        for path in sorted {
            var text = "";
            var found = false;
            for d in self.docs {
                if d.path == path && !found {
                    text = d.text;
                    found = true;
                }
            }
            if !found {
                match fs.readText(path) {
                    Ok(t) => { text = t; },
                    Err(e) => { continue; },
                }
            }
            let ls = pos.lineStarts(text);
            let o = outline.parseOutline(path, text);
            self.wsWalk(path, text, ls, o, o.top, "", q, ref out);
            if out.len() > 1000 { break; }
        }
        ok(rpc.jarr(out))
    }

    fn wsWalk(view self, view str path, view str text, view List<int> ls, view outline.Outline o, view List<int> its, view str parent, view str q,
        ref List<str> out) {
        for it in its {
            if o.typeKind[it] != "impl" && fuzzy(o.name[it].toLower(), q) {
                let sl = o.sel[it];
                var cn = "";
                if parent != "" { cn = ",\"containerName\":{rpc.jstr(parent)}"; }
                let rng = self.rangeOf(text, ls, sl, eanalysis.mkLoc(path, sl.line, sl.col + o.name[it].len()));
                ref out.push("\{\"name\":{rpc.jstr(o.name[it])},\"kind\":{symbolKind(o, it)},\"location\":\{\"uri\":{rpc.jstr(pos.pathToURI(path))},\"range\":{rng}}{cn}}");
            }
            var parentName = o.name[it];
            if o.typeKind[it] == "impl" { parentName = eanalysis.trimPrefix(o.name[it], "impl "); }
            self.wsWalk(path, text, ls, o, o.children[it], parentName, q, ref out);
        }
    }

    // ---------------------------------------------------------------- formatting

    fn formatting(ref self, view json.Value p) : Result {
        let i = self.docIndex(p["textDocument"]["uri"].str() ?? "");
        if i < 0 { return none(); }
        let d = self.docs[i];
        let tabSize = p["options"]["tabSize"].int() ?? 0;
        let spaces = p["options"]["insertSpaces"].bool() ?? false;
        let r = srcfmt.formatSrc(d.text, srcfmt.FmtOptions { tabSize: tabSize, useTabs: !spaces && tabSize > 0 });
        if !r.ok { return fail(rpc.CODE_REQUEST_FAILED, "bic fmt: {srcfmt.errorText(r)}"); }
        if r.out == d.text { return ok("[]"); }
        ok("[{minimalEdit(d.text, r.out, self.utf8)}]")
    }

    // ---------------------------------------------------------------- rename

    fn prepareRename(ref self, view json.Value p) : Result {
        var d = noDoc();
        var o = -1;
        let ai = ref self.occAt(p, ref d, ref o);
        if o < 0 { return none(); }
        let e = self.cA[ai].oEnt[o];
        if !renamable(self.cA[ai], e) {
            return fail(rpc.CODE_REQUEST_FAILED, "{self.cA[ai].eName[e]} cannot be renamed here (it is not declared in this workspace)");
        }
        let ls = pos.lineStarts(d.text);
        let ol = self.cA[ai].oLoc[o];
        let rng = self.rangeOf(d.text, ls, ol, eanalysis.mkLoc(ol.file, ol.line, ol.col + self.cA[ai].oLen[o]));
        ok("\{\"placeholder\":{rpc.jstr(self.cA[ai].eName[e])},\"range\":{rng}}")
    }

    fn rename(ref self, view json.Value p) : Result {
        let nn = p["newName"].str() ?? "";
        var d = noDoc();
        var o = -1;
        let ai = ref self.occAt(p, ref d, ref o);
        if o < 0 { return none(); }
        let e = self.cA[ai].oEnt[o];
        if !renamable(self.cA[ai], e) { return fail(rpc.CODE_REQUEST_FAILED, "{self.cA[ai].eName[e]} cannot be renamed"); }
        var bad = nn == "" || !pos.isIdentStartByte(int(nn.byteAt(0)));
        var k = 0;
        while !bad && k < nn.len() {
            if !pos.isIdentByte(int(nn.byteAt(k))) { bad = true; }
            k += 1;
        }
        if bad { return fail(rpc.CODE_INVALID_PARAMS, "{rpc.goQuote(nn)} is not an identifier"); }
        if items.keyword(nn) { return fail(rpc.CODE_INVALID_PARAMS, "{nn} is a keyword"); }
        var uris = List<str>();
        var edits = List<List<str>>();
        for r in self.cA[ai].references(e) {
            let rl = self.cA[ai].oLoc[r];
            let text = ref self.fileText(rl.file, ai);
            let ls = pos.lineStarts(text);
            let rng = self.rangeOf(text, ls, rl, eanalysis.mkLoc(rl.file, rl.line, rl.col + self.cA[ai].oLen[r]));
            var uri = pos.pathToURI(rl.file);
            for d in self.docs {
                if d.path == rl.file { uri = d.uri; }
            }
            var ui = -1;
            var j = 0;
            while j < uris.len() {
                if uris[j] == uri { ui = j; }
                j += 1;
            }
            if ui < 0 {
                ui = uris.len();
                ref uris.push(uri);
                ref edits.push(List<str>());
            }
            ref edits[ui].push("\{\"range\":{rng},\"newText\":{rpc.jstr(nn)}}");
        }
        // map keys in order
        let sorted = complete.sortStrs(uris);
        var parts = List<str>();
        for u in sorted {
            var j = 0;
            while j < uris.len() {
                if uris[j] == u { ref parts.push("{rpc.jstr(u)}:{rpc.jarr(edits[j])}"); }
                j += 1;
            }
        }
        ok("\{\"changes\":\{{eanalysis.joinStrs(parts, ",")}}\}")
    }

    // ---------------------------------------------------------------- inlay hints & semantic tokens

    fn inlayHint(ref self, view json.Value p) : Result {
        let i = self.docIndex(p["textDocument"]["uri"].str() ?? "");
        if i < 0 { return none(); }
        let d = self.docs[i];
        let ai = ref self.analysis(d, false);
        let ls = pos.lineStarts(d.text);
        let startLine = p["range"]["start"]["line"].int() ?? 0;
        let endLine = p["range"]["end"]["line"].int() ?? 0;
        var out = List<str>();
        var k = 0;
        while k < self.cA[ai].hAt.len() {
            let h = self.cA[ai].hAt[k];
            let label = self.cA[ai].hLabel[k];
            k += 1;
            if h.file != d.path || h.line - 1 < startLine || h.line - 1 > endLine { continue; }
            let lt = pos.lineAt(d.text, ls, h.line - 1);
            ref out.push("\{\"position\":{jpos(h.line - 1, pos.byteToUnits(lt, h.col - 1, self.utf8))},\"label\":{rpc.jstr(eanalysis.trimSpace(label))},\"kind\":1,\"paddingRight\":true}");
        }
        ok(rpc.jarr(out))
    }

    fn semanticTokens(ref self, view json.Value p) : Result {
        var d = noDoc();
        if !ref self.docFor(p["textDocument"]["uri"].str() ?? "", ref d) { return none(); }
        let ai = ref self.analysis(d, false);
        let ls = pos.lineStarts(d.text);
        var data = List<int>();
        var prevLine = 0;
        var prevChar = 0;
        for o in self.cA[ai].occsIn(d.path) {
            let e = self.cA[ai].oEnt[o];
            let t = semType(self.cA[ai], e);
            if t < 0 { continue; }
            var mods = 0;
            if self.cA[ai].oDef[o] { mods = mods | 1; }
            let ek = self.cA[ai].eKind[e];
            if (ek == eanalysis.EVAR && !self.cA[ai].eMutable[e]) || ek == eanalysis.ECONST { mods = mods | 2; }
            if self.cA[ai].eStd[e] || self.cA[ai].eTypeKind[e] == "prim" { mods = mods | 4; }
            let ol = self.cA[ai].oLoc[o];
            let line = ol.line - 1;
            let lt = pos.lineAt(d.text, ls, line);
            let ch = pos.byteToUnits(lt, ol.col - 1, self.utf8);
            let n = pos.byteToUnits(lt, ol.col - 1 + self.cA[ai].oLen[o], self.utf8) - ch;
            let dl = line - prevLine;
            var dc = ch;
            if dl == 0 { dc = ch - prevChar; }
            ref data.push(dl);
            ref data.push(dc);
            ref data.push(n);
            ref data.push(t);
            ref data.push(mods);
            prevLine = line;
            prevChar = ch;
        }
        ok("\{\"data\":{rpc.jints(data)}}")
    }
}

// msSince is the milliseconds since t0 (core.nowNanos).
fn msSince(int t0) : int { (unsafe { core.nowNanos() } - t0) / 1000000 }

// baseHas reports whether base b holds one of the files in set.
fn baseHas(view eanalysis.Base b, view util.StrMap set) : bool {
    for f in b.files {
        if set.has(f) { return true; }
    }
    false
}

// nodeLocOf is an analysis node's location (Go's imp.Pos).
fn nodeLocOf(view eanalysis.Analysis a, int n) : eanalysis.Loc {
    var b = a;
    ref b.nodeLoc(n)
}

// hostOS is the OS this server runs on (Go's runtime.GOOS, folded to
// linux, windows or darwin).
fn hostOS() : str {
    if (os.env("OS") ?? "") == "Windows_NT" { return "windows"; }
    if fs.exists("/System/Library/CoreServices") { return "darwin"; }
    "linux"
}

// targetOS names a target as std.Source does ("" is this machine's).
fn targetOS(view str name, ref bool okt) : str {
    let n = name.trim().toLower();
    okt = true;
    if n == "" { return ""; }
    if n == "linux" { return "linux"; }
    if n == "windows" { return "windows"; }
    if n == "macos" || n == "darwin" { return "darwin"; }
    if chip.find(if n.endsWith("-idf") { n.sub(0, n.len() - 4) } else { n }) != null { return n; }
    okt = false;
    ""
}

fn jpos(int line, int ch) : str { "\{\"line\":{line},\"character\":{ch}}" }

fn jrange(int sl, int sc, int el, int ec) : str { "\{\"start\":{jpos(sl, sc)},\"end\":{jpos(el, ec)}}" }

// applyChange applies one contentChange with a range to text.
fn applyChange(view str text, int sl, int sc, int el, int ec, view str newText, bool utf8) : str {
    let ls = pos.lineStarts(text);
    var a = offAt(text, ls, sl, sc, utf8);
    var b = offAt(text, ls, el, ec, utf8);
    if b < a {
        let t = a;
        a = b;
        b = t;
    }
    "{text.sub(0, a)}{newText}{text.sub(b, text.len())}"
}

fn offAt(view str text, view List<int> ls, int line, int ch, bool utf8) : int {
    if line >= ls.len() { return text.len(); }
    if line < 0 { return 0; }
    ls[line] + pos.unitsToByte(pos.lineAt(text, ls, line), ch, utf8)
}

fn hoverText(view eanalysis.Analysis a, int o, view str typeLine) : str {
    let e = a.oEnt[o];
    var b = StrBuf.new();
    var sig = a.eSig[e];
    if sig == "" { sig = a.eName[e]; }
    ref b.write("```bismuth\n{sig}\n```\n");
    var notes = List<str>();
    let k = a.eKind[e];
    let parent = a.eParent[e];
    if k == eanalysis.EFIELD {
        if parent != "" { ref notes.push("field of `{parent}`"); }
    } else if k == eanalysis.EMETHOD {
        if parent != "" { ref notes.push("method of `{parent}`"); }
    } else if k == eanalysis.EVARIANT {
        if parent != "" { ref notes.push("variant of `{parent}`"); }
    } else if k == eanalysis.EPARAM {
        if a.eMutable[e] { ref notes.push("parameter, passed by `ref`"); } else { ref notes.push("parameter"); }
    } else if k == eanalysis.EVAR {
        if a.eMutable[e] { ref notes.push("local variable (`var`)"); } else { ref notes.push("local binding (`let`)"); }
    } else if k == eanalysis.ECSYM {
        if parent != "" { ref notes.push("from C module `{parent}`"); }
    }
    let ot = a.oType[o];
    if ot != "" && ot != a.eType[e] && (k == eanalysis.EVAR || k == eanalysis.EPARAM || k == eanalysis.EFIELD) { ref notes.push("type here: `{ot}`"); }
    // where a declaration comes from: the standard library or a module
    // other than this file
    let mod = a.eModule[e];
    if mod != "" && a.eDef[e].file != a.path {
        if a.eStd[e] { ref notes.push("from the standard library, `{mod}`"); } else { ref notes.push("from module `{mod}`"); }
    }
    if a.eStd[e] && a.eDef[e].file != "" { ref notes.push("defined in `{a.eDef[e].file}`"); }
    if notes.len() > 0 { ref b.write("\n{eanalysis.joinStrs(notes, " · ")}\n"); }
    if typeLine != "" { ref b.write("\ntype: {typeLine}\n"); }
    if a.eDoc[e] != "" { ref b.write("\n---\n\n{a.eDoc[e]}\n"); }
    b.str()
}

fn symbolKind(view outline.Outline o, int it) : int {
    let k = o.kind[it];
    if k == eanalysis.ETYPE {
        let tk = o.typeKind[it];
        if tk == "struct" { return 23; }
        if tk == "enum" { return 10; }
        if tk == "impl" { return 3; }
        return 5;
    }
    if k == eanalysis.EFIELD { return 8; }
    if k == eanalysis.EVARIANT { return 22; }
    if k == eanalysis.ECONST { return 14; }
    if k == eanalysis.EMETHOD { return 6; }
    if k == eanalysis.EFUNC { return 12; }
    13
}

// fuzzy reports whether every rune of q appears in s in order.
fn fuzzy(view str s0, view str q) : bool {
    var s = "{s0}";
    var i = 0;
    while i < q.len() {
        var w = 0;
        pos.runeAt(q, i, ref w);
        let r = q.sub(i, i + w);
        let at = s.find(r);
        if at == null { return false; }
        s = s.sub(at + r.len(), s.len());
        i += w;
    }
    true
}

// minimalEdit replaces only the lines that differ between old and new.
fn minimalEdit(view str old, view str new2, bool utf8) : str {
    let ol = splitAfterNL(old);
    let nl = splitAfterNL(new2);
    var pre = 0;
    while pre < ol.len() && pre < nl.len() && ol[pre] == nl[pre] { pre += 1; }
    var suf = 0;
    while suf < ol.len() - pre && suf < nl.len() - pre && ol[ol.len() - 1 - suf] == nl[nl.len() - 1 - suf] { suf += 1; }
    let ls = pos.lineStarts(old);
    let endLine = ol.len() - suf;
    var el = 0;
    var ec = 0;
    if endLine >= ls.len() {
        let last = ls.len() - 1;
        el = last;
        ec = pos.byteToUnits(pos.lineAt(old, ls, last), old.len() - ls[last], utf8);
    } else {
        el = endLine;
        ec = 0;
    }
    var b = StrBuf.new();
    var i = pre;
    while i < nl.len() - suf {
        ref b.write(nl[i]);
        i += 1;
    }
    "\{\"range\":{jrange(pre, 0, el, ec)},\"newText\":{rpc.jstr(b.str())}}"
}

// splitAfterNL is strings.SplitAfter(s, "\n").
fn splitAfterNL(view str s) : List<str> {
    var out = List<str>();
    var start = 0;
    var i = 0;
    while i < s.len() {
        if s.byteAt(i) == 10 {
            ref out.push(s.sub(start, i + 1));
            start = i + 1;
        }
        i += 1;
    }
    ref out.push(s.sub(start, s.len()));
    out
}

fn renamable(view eanalysis.Analysis a, int e) : bool {
    let def = a.eDef[e];
    if def.file == "" || def.file.startsWith("std/") || a.eStd[e] { return false; }
    let k = a.eKind[e];
    if k == eanalysis.EMODULE || k == eanalysis.ECSYM || k == eanalysis.EBUILTIN { return false; }
    true
}

fn semTypes() : List<str> {
    ["namespace", "type", "struct", "enum", "typeParameter", "parameter", "variable", "property", "enumMember", "function", "method"]
}

fn semMods() : List<str> { ["declaration", "readonly", "defaultLibrary"] }

fn semType(view eanalysis.Analysis a, int e) : int {
    let k = a.eKind[e];
    if k == eanalysis.EMODULE { return 0; }
    if k == eanalysis.ETYPE {
        let tk = a.eTypeKind[e];
        if tk == "struct" { return 2; }
        if tk == "enum" { return 3; }
        return 1;
    }
    if k == eanalysis.ETYPEPARAM { return 4; }
    if k == eanalysis.EPARAM { return 5; }
    if k == eanalysis.EVAR || k == eanalysis.ECONST { return 6; }
    if k == eanalysis.EFIELD || k == eanalysis.EBUILTIN { return 7; }
    if k == eanalysis.EVARIANT { return 8; }
    if k == eanalysis.EFUNC { return 9; }
    if k == eanalysis.EMETHOD { return 10; }
    if k == eanalysis.ECSYM {
        if a.eTypeKind[e] == "func" || a.eSig[e].startsWith("extern c fn") { return 9; }
        if a.eTypeKind[e] == "type" { return 1; }
        return 6;
    }
    -1
}

// stdTarget is the OS a std file (rel to std/) is checked for: the one its
// name is for (name_windows.bi), else the server's target.
fn stdTarget(view str rel, view str target) : str {
    if !rel.endsWith(".bi") { return "{target}"; }
    var base = rel.sub(0, rel.len() - 3);
    if base.endsWith("_amd64") || base.endsWith("_arm64") { base = base.sub(0, base.len() - 6); }
    if base.endsWith("_windows") { return "windows"; }
    let esp = target.startsWith("esp");
    if base.endsWith("_espidf") { return esp && target.endsWith("-idf") ? "{target}" : "esp32c3-idf"; }
    if base.endsWith("_espbare") { return esp && !target.endsWith("-idf") ? "{target}" : "esp32c3"; }
    if !esp && (rel.startsWith("esp/") || base.endsWith("_esp")) { return "esp32c3"; }
    if base.endsWith("_linux") { return "linux"; }
    if base.endsWith("_darwin") { return "darwin"; }
    if base.endsWith("_unix") && target == "windows" { return "linux"; }
    "{target}"
}

// stdArch is the CPU a std file is for (name_arm64.bi, name_darwin_arm64.bi),
// "" for any.
fn stdArch(view str rel) : str {
    if rel.endsWith("_arm64.bi") { return "arm64"; }
    if rel.endsWith("_amd64.bi") { return "amd64"; }
    ""
}

// stdFiles lists the std files bic embeds (the folders stddirs.bi names,
// as genstd.bi walks them), as "std/<path>", in the order fs.WalkDir visits
// them.
fn stdFiles(view str root) : List<str> {
    var out = List<str>();
    walkStdFiles(root, "", ref out);
    out
}

fn walkStdFiles(view str root, view str rel, ref List<str> out) {
    let dir = if rel == "" { "{root}" } else { "{root}/{rel}" };
    match fs.listDir(dir) {
        Ok(names) => {
            for n in names {
                if n.startsWith(".") { continue; }
                let sub = if rel == "" { "{n}" } else { "{rel}/{n}" };
                if complete.isDir("{root}/{sub}") {
                    if rel == "" && !stddirs.embedded(n) { continue; }
                    if stddirs.shallow(rel) { continue; } // only ui/*.bi is embedded
                    walkStdFiles(root, sub, ref out);
                } else if rel != "" && n.endsWith(".bi") {
                    ref out.push("std/{sub}");
                }
            }
        },
        Err(e) => {},
    }
}

// slashPath is a path with forward slashes and no slash before a drive
// letter ("/C:/x" is "C:/x"), so a path read back from a file URI compares
// with the one the URI was made from.
fn slashPath(view str p) : str {
    var s = p.replace("\\", "/");
    if s.len() >= 3 && s.byteAt(0) == 47 && s.byteAt(2) == 58 { s = s.sub(1, s.len()); }
    s
}

fn mkdirAll(view str dir) {
    if dir == "" || dir == "/" || dir == "." || fs.exists(dir) { return; }
    mkdirAll(pos.dirOf(dir));
    match fs.makeDir(dir) {
        Ok(x) => {},
        Err(e) => {},
    }
}

// walkRoot collects the .bi files under root for workspace symbols.
fn walkRoot(view str root, view str dir, ref util.StrMap files, ref List<str> paths) {
    if paths.len() >= 5000 { return; }
    match fs.listDir(dir) {
        Ok(names) => {
            for n in names {
                if paths.len() >= 5000 { return; }
                let p = pos.joinPath(dir, n);
                if complete.isDir(p) {
                    if n.startsWith(".") || n == "node_modules" || n == "target" || n == "vendor" { continue; }
                    walkRoot(root, p, ref files, ref paths);
                } else if n.endsWith(".bi") && !files.has(p) {
                    ref files.put(p, 1);
                    ref paths.push(p);
                }
            }
        },
        Err(e) => {},
    }
}
