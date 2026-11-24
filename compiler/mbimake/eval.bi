// eval: runs a BiMakeLists.txt (lists.bi parses it) the way CMake runs a
// CMakeLists.txt, and gives the project it describes: its targets, their
// sources, include directories, links and bic flags, its tests and what
// install copies. Nothing is built here; make.bi does that.
//
// The commands are CMake's, with bic in the C compiler's place: see
// docs/bimake.md. CMAKE_* variables read as their BIMAKE_* names, and
// cmake_minimum_required is bimake_minimum_required, so a CMakeLists.txt
// habit carries over.

import mbimake.lists;
import minstall.fpath;
import std.io.fs;
import std.os;
import std.text.regex;

const LISTS_FILE = "BiMakeLists.txt";
const VERSION = "1.0";

enum Kind { Executable, Shared, Module, Static, Interface }

fn kindName(Kind k) : str {
    match k {
        Executable => "EXECUTABLE",
        Shared => "SHARED_LIBRARY",
        Module => "MODULE_LIBRARY",
        Static => "STATIC_LIBRARY",
        Interface => "INTERFACE_LIBRARY",
    }
}

struct Target {
    str name = "";
    Kind kind = .Executable;
    List<str> sources = List<str>();          // absolute; the first is the file bic builds
    str srcDir = "";                 // the BiMakeLists.txt folder that made it
    str binDir = "";                 // its build folder
    List<str> incPublic = List<str>();        // its own and its users' import folders
    List<str> incPrivate = List<str>();       // its own alone
    List<str> incInterface = List<str>();     // its users' alone
    List<str> linkPublic = List<str>();       // targets or files
    List<str> linkPrivate = List<str>();
    List<str> linkInterface = List<str>();
    List<str> options = List<str>();          // bic flags
    List<str> optInterface = List<str>();     // flags its users get
    List<str> deps = List<str>();             // add_dependencies
    Map<str, str> props = Map<str, str>();
    bool all = true;            // built by the default target
    str file = "";                   // where it was made, for messages
    int line = 0;
}

impl Target {
    fn main(view self) : str { self.sources.len() > 0 ? self.sources[0] : "" }
    fn prop(view self, view str name) : str { self.props.get("{name}") ?? "" }
    fn isLibrary(view self) : bool { self.kind != .Executable }
    // builds is whether bic writes a file for it (a module library is only checked)
    fn builds(view self) : bool { self.kind == .Executable || self.kind == .Shared || self.kind == .Module }
}

struct Test {
    str name = "";
    List<str> command = List<str>();          // the first word may name an executable target
    str workDir = "";
    str file = "";
    int line = 0;
}

struct Install {
    str what = "";                   // TARGETS, FILES, PROGRAMS or DIRECTORY
    List<str> items = List<str>();
    str dest = "";
    str libDest = "";                // TARGETS: LIBRARY DESTINATION
}

struct Project {
    str name = "";
    str version = "";
    str srcRoot = "";
    str binRoot = "";
    List<Target> targets = List<Target>();
    List<Test> tests = List<Test>();
    List<Install> installs = List<Install>();
    List<str> listFiles = List<str>();        // every file read, so a build sees them change
    List<lists.Diag> diags = List<lists.Diag>();
    Map<str, str> cache = Map<str, str>();        // the cache after the run
    Map<str, str> cacheTypes = Map<str, str>();
    Map<str, str> cacheDocs = Map<str, str>();
    bool fatal = false;                 // a FATAL_ERROR or an error that stopped the run
}

impl Project {
    fn find(view self, view str name) : int {
        for i, t in self.targets { if t.name == name { return i; } }
        -1
    }

    fn errors(view self) : int { self.diags.countWhere(d => !d.warn) }

    // linked is every target t links, through the PUBLIC and INTERFACE
    // links of those it links, in link order; files gets the links that
    // name no target (.a, .o and .lib files)
    fn linked(view self, int t, ref List<int> out, ref List<str> files) {
        var seen = List<int>();
        var todo = List<str>();
        let tt = self.targets[t];
        ref todo.append(tt.linkPublic);
        ref todo.append(tt.linkPrivate);
        ref todo.append(tt.linkInterface);
        var k = 0;
        while k < todo.len() {
            let name = todo[k];
            k += 1;
            let i = self.find(name);
            if i < 0 {
                addUnique(ref files, name);
                continue;
            }
            if i == t || seen.contains(i) { continue; }
            ref seen.push(i);
            ref out.push(i);
            let l = self.targets[i];
            ref todo.append(l.linkPublic);
            ref todo.append(l.linkInterface);
        }
    }

    // includes are the import folders bic gets for t (-I): its own, then
    // those of the libraries it links, less its main file's folder, which
    // is bic's own first one
    fn includes(view self, int t) : List<str> {
        var out = List<str>();
        let tt = self.targets[t];
        for d in tt.incPublic { addUnique(ref out, d); }
        for d in tt.incPrivate { addUnique(ref out, d); }
        var libs = List<int>();
        var files = List<str>();
        self.linked(t, ref libs, ref files);
        for i in libs {
            let l = self.targets[i];
            for d in l.incPublic { addUnique(ref out, d); }
            for d in l.incInterface { addUnique(ref out, d); }
        }
        let main = tt.main();
        if main == "" { return out; }
        let md = dirOf(main);
        var rest = List<str>();
        for d in out { if d != md { ref rest.push(d); } }
        rest
    }
}

fn addUnique(ref List<str> xs, view str x) { if !xs.contains(x) { ref xs.push("{x}"); } }

// isUnder reports whether path is dir or in it
fn isUnder(view str path, view str dir) : bool {
    if path == dir { return true; }
    let d = dir.endsWith("/") ? "{dir}" : "{dir}/";
    if hostOSName() == "windows" { return path.toAsciiLower().startsWith(d.toAsciiLower()); }
    path.startsWith(d)
}

// projectRoot is the top BiMakeLists.txt folder of the project file is
// in: the nearest folder above it with one, then up while the parent has
// one too (as add_subdirectory nests them); "" when it is in no project
fn projectRoot(view str file) : str {
    var dir = dirOf(norm(file));
    var found = "";
    var steps = 0;
    loop {
        let has = fs.exists("{dir}/{LISTS_FILE}");
        if has { found = dir; } else if found != "" { break; }
        let up = dirOf(dir);
        steps += 1;
        if up == dir || up == "" || up == "." || steps > 64 { break; }
        dir = up;
    }
    found
}

// importDirs are the folders an editor checks file's imports in, as the
// build does: for each target whose sources hold it, or whose main
// file's folder holds it, that folder and the target's -I folders. The
// language server calls it for the file it analyzes; it is empty outside
// a bimake project.
fn importDirs(view str file) : List<str> {
    var out = List<str>();
    let path = norm(file);
    let root = projectRoot(path);
    if root == "" { return out; }
    var vals = Map<str, str>();
    var types = Map<str, str>();
    // the options a configured build folder chose: build/, else the first folder with a cache
    if !readCacheFile("{root}/build/BiMakeCache.txt", ref vals, ref types) {
        for n in fs.listDir("{root}").or(List<str>()) {
            if !n.startsWith(".") && readCacheFile("{root}/{n}/BiMakeCache.txt", ref vals, ref types) { break; }
        }
    }
    let p = evaluate(Options { srcDir: root, binDir: "{root}/build", cache: vals, cacheTypes: types, quiet: true });
    var hits = List<int>();
    for i, t in p.targets {
        if t.sources.contains(path) { ref hits.push(i); }
    }
    if hits.len() == 0 {
        for i, t in p.targets {
            let m = t.main();
            if m != "" && isUnder(path, dirOf(m)) { ref hits.push(i); continue; }
            for d in p.includes(i) { if isUnder(path, d) && !hits.contains(i) { ref hits.push(i); } }
        }
    }
    let own = dirOf(path);
    for i in hits {
        let m = p.targets[i].main();
        if m != "" && dirOf(m) != own { addUnique(ref out, dirOf(m)); }
        for d in p.includes(i) { if d != own { addUnique(ref out, d); } }
    }
    out
}

// readCacheFile reads a BiMakeCache.txt's NAME:TYPE=VALUE lines
fn readCacheFile(view str path, ref Map<str, str> vals, ref Map<str, str> types) : bool {
    let text = fs.readText("{path}");
    if text.isErr() { return false; }
    for line0 in text.or("").lines() {
        let line = line0.trimEnd();
        if line == "" || line.startsWith("#") || line.startsWith("//") { continue; }
        let eq = line.find("=");
        if eq == null { continue; }
        let key = line.sub(0, eq);
        let colon = key.find(":");
        let name = colon == null ? key : key.sub(0, colon);
        let typ = colon == null ? "UNINITIALIZED" : key.sub(colon + 1, key.len());
        ref vals.set(name, line.sub(eq + 1, line.len()));
        ref types.set(name, typ);
    }
    true
}

// Options are what configuring is given: the folders, the cache it had
// and the -D values.
struct Options {
    str srcDir = "";
    str binDir = "";
    Map<str, str> cache = Map<str, str>();
    Map<str, str> cacheTypes = Map<str, str>();
    Map<str, str> defines = Map<str, str>();      // -D NAME=VALUE, kept in the cache
    str hostOS = "";            // linux, windows or darwin ("": this machine's)
    bool quiet = false;                 // no message() output (the language server)
}

struct Scope {
    Map<str, str> vars = Map<str, str>();
    str srcDir = "";
    str binDir = "";
    str listFile = "";
}

struct Fn {
    str name = "";
    List<str> params = List<str>();
    List<lists.Command> body = List<lists.Command>();
    bool macro = false;
}

// Flow is how a block of commands ended.
enum Flow { Normal, Break, Continue, Return }

struct Interp {
    Project p;
    List<Scope> scopes = List<Scope>();
    Map<str, Fn> fns = Map<str, Fn>();
    bool quiet = false;
    str hostOS = "";
    int depth = 0;
}

fn hostOSName() : str {
    if (os.env("OS") ?? "") == "Windows_NT" { return "windows"; }
    if fs.exists("/System/Library/CoreServices") { return "darwin"; }
    "linux"
}

fn systemName(view str goos) : str {
    if goos == "windows" { return "Windows"; }
    if goos == "darwin" { return "Darwin"; }
    "Linux"
}

// isFalse is CMake's false constant test: 0, OFF, NO, FALSE, N, IGNORE,
// NOTFOUND, the empty string, or a name ending in -NOTFOUND.
fn isFalse(view str v) : bool {
    let u = v.toAsciiUpper();
    if u == "" || u == "0" || u == "OFF" || u == "NO" || u == "FALSE" || u == "N" || u == "IGNORE" || u == "NOTFOUND" || u.endsWith("-NOTFOUND") { return true; }
    false
}

fn isTrueConst(view str v) : bool {
    let u = v.toAsciiUpper();
    if u == "1" || u == "ON" || u == "YES" || u == "TRUE" || u == "Y" { return true; }
    match v.parseInt() { Ok(n) => n != 0, Err(_) => false }
}

fn splitList(view str v) : List<str> {
    var out = List<str>();
    if v == "" { return out; }
    for e in v.split(";") { ref out.push(e); }
    out
}

fn joinList(view List<str> xs) : str { xs.join(";") }

// norm writes a path with forward slashes, the form every path here takes
fn norm(view str p) : str { fpath.toSlash(fpath.clean(p)) }

fn absUnder(view str base, view str p) : str {
    if p == "" { return norm(base); }
    if fpath.isAbs(p) || (p.len() > 0 && p.byteAt(0) == 47) { return norm(p); }
    norm(fpath.join(base, p))
}

fn dirOf(view str p) : str { fpath.toSlash(fpath.dir(p)) }

// versionLess compares dotted versions part by part as numbers
fn versionCmp(view str a, view str b) : int {
    let xs = a.split(".");
    let ys = b.split(".");
    let n = max(xs.len(), ys.len());
    for i in 0..n {
        let x = i < xs.len() ? xs[i].parseInt().or(0) : 0;
        let y = i < ys.len() ? ys[i].parseInt().or(0) : 0;
        if x < y { return -1; }
        if x > y { return 1; }
    }
    0
}

// globMatch matches a file name against a pattern with * and ?
fn globMatch(view str pat, view str name) : bool {
    var p = 0;
    var n = 0;
    var star = -1;
    var mark = 0;
    while n < name.len() {
        if p < pat.len() && (pat.byteAt(p) == 63 || pat.byteAt(p) == name.byteAt(n)) {
            p += 1;
            n += 1;
        } else if p < pat.len() && pat.byteAt(p) == 42 {
            star = p;
            mark = n;
            p += 1;
        } else if star >= 0 {
            p = star + 1;
            mark += 1;
            n = mark;
        } else {
            return false;
        }
    }
    while p < pat.len() && pat.byteAt(p) == 42 { p += 1; }
    p == pat.len()
}

fn hasGlob(view str s) : bool { s.contains("*") || s.contains("?") }

// glob lists the files a pattern names (a pattern in its last part only,
// or anywhere under the folder with recurse), sorted
fn glob(view str pattern, bool recurse) : List<str> {
    var out = List<str>();
    let dir = dirOf(pattern);
    let pat = fpath.base(pattern);
    globInto(dir, pat, recurse, ref out);
    ref out.sort();
    out
}

fn globInto(view str dir, view str pat, bool recurse, ref List<str> out) {
    let names = fs.listDir("{dir}").or(List<str>());
    for n in names {
        if n == "." || n == ".." { continue; }
        let full = "{dir}/{n}";
        let isDir = fs.isDirPath(full);
        if isDir {
            if recurse && !n.startsWith(".") { globInto(full, pat, true, ref out); }
        } else if globMatch(pat, n) {
            ref out.push(full);
        }
    }
}

impl Interp {
    fn diag(ref self, view lists.Command c, view str msg) {
        ref self.p.diags.push(lists.Diag { file: c.file, line: c.line, col: c.col, msg: "{c.name}: {msg}" });
    }

    fn warn(ref self, view lists.Command c, view str msg) {
        ref self.p.diags.push(lists.Diag { file: c.file, line: c.line, col: c.col, msg: "{c.name}: {msg}", warn: true });
    }

    // get is a variable's value: the scope's, else the cache's; CMAKE_X
    // falls back to BIMAKE_X
    fn get(view self, view str name) : str? {
        let s = self.scopes[self.scopes.len() - 1];
        let v = s.vars.get("{name}");
        if v != null { return v; }
        let c = self.p.cache.get("{name}");
        if c != null { return c; }
        if name.startsWith("CMAKE_") { return self.get("BIMAKE_{name.sub(6, name.len())}"); }
        null
    }

    fn defined(view self, view str name) : bool { self.get(name) != null }

    fn set(ref self, view str name, view str value) {
        let n = name.startsWith("CMAKE_") ? "BIMAKE_{name.sub(6, name.len())}" : "{name}";
        let last = self.scopes.len() - 1;
        ref self.scopes[last].vars.set(n, "{value}");
    }

    fn unset(ref self, view str name) {
        let n = name.startsWith("CMAKE_") ? "BIMAKE_{name.sub(6, name.len())}" : "{name}";
        let last = self.scopes.len() - 1;
        ref self.scopes[last].vars.remove(n);
    }

    fn setParent(ref self, view str name, view str value) {
        let n = name.startsWith("CMAKE_") ? "BIMAKE_{name.sub(6, name.len())}" : "{name}";
        if self.scopes.len() >= 2 { ref self.scopes[self.scopes.len() - 2].vars.set(n, "{value}"); }
    }

    fn setCache(ref self, view str name, view str value, view str typ, view str doc, bool force) {
        let n = name.startsWith("CMAKE_") ? "BIMAKE_{name.sub(6, name.len())}" : "{name}";
        if !force && self.p.cache.has(n) {
            // a value given before (-D, or an earlier configure) wins; it gets the type
            if (self.p.cacheTypes.get(n) ?? "UNINITIALIZED") == "UNINITIALIZED" { ref self.p.cacheTypes.set(n, "{typ}"); }
        } else {
            ref self.p.cache.set(n, "{value}");
            ref self.p.cacheTypes.set(n, "{typ}");
        }
        if doc != "" { ref self.p.cacheDocs.set(n, "{doc}"); }
        // a normal variable of the name would hide the cache entry
        let last = self.scopes.len() - 1;
        ref self.scopes[last].vars.remove(n);
    }

    // expand replaces ${var} and $ENV{var} and the escapes in an argument
    fn expand(view self, view str s, bool escapes) : str {
        var b = StrBuf.new();
        var i = 0;
        while i < s.len() {
            let c = s.byteAt(i);
            if escapes && c == 92 && i + 1 < s.len() {
                let e = s.byteAt(i + 1);
                if e == 110 { ref b.writeByte(10); }
                else if e == 116 { ref b.writeByte(9); }
                else if e == 114 { ref b.writeByte(13); }
                else if e == 48 { ref b.writeByte(0); }
                else if e == 59 { ref b.writeByte(1); }    // \; : a semicolon that does not split
                else { ref b.writeByte(e); }
                i += 2;
                continue;
            }
            if c == 36 && i + 1 < s.len() {
                var j = i + 1;
                var env = false;
                if s.sub(j, min(j + 3, s.len())) == "ENV" && j + 3 < s.len() && s.byteAt(j + 3) == 123 {
                    env = true;
                    j += 3;
                }
                if s.byteAt(j) == 123 {
                    // the closing brace, past any nested reference
                    var depth = 1;
                    var k = j + 1;
                    while k < s.len() && depth > 0 {
                        if s.byteAt(k) == 123 { depth += 1; }
                        if s.byteAt(k) == 125 { depth -= 1; }
                        if depth > 0 { k += 1; }
                    }
                    if depth == 0 {
                        let name = self.expand(s.sub(j + 1, k), escapes);
                        let v = env ? (os.env(name) ?? "") : (self.get(name) ?? "");
                        ref b.write(v);
                        i = k + 1;
                        continue;
                    }
                }
            }
            ref b.writeByte(c);
            i += 1;
        }
        b.str()
    }

    // args expands a command's arguments into words: an unquoted one
    // splits at its semicolons, and one that expands to nothing is gone
    fn args(view self, view lists.Command c) : List<str> {
        var out = List<str>();
        for a in c.args {
            match a.kind {
                Bracket => { ref out.push(a.text); },
                Quoted => { ref out.push(self.expand(a.text, true).replace("\u{1}", ";")); },
                Unquoted => {
                    let v = self.expand(a.text, true);
                    if v == "" { continue; }
                    for e in v.split(";") {
                        if e != "" { ref out.push(e.replace("\u{1}", ";")); }
                    }
                },
            }
        }
        out
    }

    fn srcDir(view self) : str { self.scopes[self.scopes.len() - 1].srcDir }
    fn binDir(view self) : str { self.scopes[self.scopes.len() - 1].binDir }

    fn target(view self, view str name) : int { self.p.find(name) }

    // runFile reads and runs a BiMakeLists.txt (or an include()d file) in
    // the scope on top
    fn runFile(ref self, view str path, view lists.Command? from) : Flow {
        let text = fs.readText("{path}");
        if text.isErr() {
            if from != null { ref self.diag(from, "cannot read {path}"); } else { ref self.p.diags.push(lists.Diag { file: "{path}", msg: "cannot read {path}" }); }
            self.p.fatal = true;
            return .Return;
        }
        ref self.p.listFiles.push("{path}");
        var diags = List<lists.Diag>();
        let cmds = lists.parse(text.or(""), path, ref diags);
        if diags.len() > 0 {
            ref self.p.diags.append(diags);
            self.p.fatal = true;
            return .Return;
        }
        let old = self.get("BIMAKE_CURRENT_LIST_FILE") ?? "";
        let oldDir = self.get("BIMAKE_CURRENT_LIST_DIR") ?? "";
        ref self.set("BIMAKE_CURRENT_LIST_FILE", path);
        ref self.set("BIMAKE_CURRENT_LIST_DIR", dirOf(path));
        let f = ref self.block(cmds, 0, cmds.len());
        ref self.set("BIMAKE_CURRENT_LIST_FILE", old);
        ref self.set("BIMAKE_CURRENT_LIST_DIR", oldDir);
        f == .Return ? .Normal : f
    }

    // blockEnd finds the command that closes the block opened at i
    // (endif for if, and so on), or -1; mids gets the else/elseif between
    fn blockEnd(view self, view List<lists.Command> cmds, int i, int to, ref List<int> mids) : int {
        let open = cmds[i].name;
        let close = "end{open}";
        var depth = 0;
        var k = i + 1;
        while k < to {
            let n = cmds[k].name;
            if n == open { depth += 1; }
            else if n == close {
                if depth == 0 { return k; }
                depth -= 1;
            } else if depth == 0 && open == "if" && (n == "elseif" || n == "else") {
                ref mids.push(k);
            }
            k += 1;
        }
        -1
    }

    fn block(ref self, view List<lists.Command> cmds, int from, int to) : Flow {
        var i = from;
        while i < to {
            if self.p.fatal { return .Return; }
            let c = cmds[i];
            let n = c.name;
            if n == "if" || n == "foreach" || n == "while" || n == "function" || n == "macro" {
                var mids = List<int>();
                let end = self.blockEnd(cmds, i, to, ref mids);
                if end < 0 {
                    ref self.diag(c, "no end{n}() for it");
                    self.p.fatal = true;
                    return .Return;
                }
                var f = Flow.Normal;
                if n == "if" { f = ref self.runIf(cmds, i, mids, end); }
                else if n == "foreach" { f = ref self.runForeach(cmds, i, end); }
                else if n == "while" { f = ref self.runWhile(cmds, i, end); }
                else { ref self.defineFn(cmds, i, end, n == "macro"); }
                if f != .Normal { return f; }
                i = end + 1;
                continue;
            }
            if n == "break" { return .Break; }
            if n == "continue" { return .Continue; }
            if n == "return" { return .Return; }
            if n == "elseif" || n == "else" || n == "endif" || n == "endforeach" || n == "endwhile" || n == "endfunction" || n == "endmacro" {
                ref self.diag(c, "no block open for it to close");
                self.p.fatal = true;
                return .Return;
            }
            let f = ref self.command(c);
            if f != .Normal { return f; }
            i += 1;
        }
        .Normal
    }

    fn runIf(ref self, view List<lists.Command> cmds, int i, view List<int> mids, int end) : Flow {
        var heads = List<int>();
        ref heads.push(i);
        ref heads.append(mids);
        for k, h in heads {
            let stop = k + 1 < heads.len() ? heads[k + 1] : end;
            let c = cmds[h];
            let take = c.name == "else" || ref self.cond(c);
            if take { return ref self.block(cmds, h + 1, stop); }
        }
        .Normal
    }

    fn runForeach(ref self, view List<lists.Command> cmds, int i, int end) : Flow {
        let c = cmds[i];
        let a = self.args(c);
        if a.len() < 1 {
            ref self.diag(c, "needs a loop variable");
            return .Normal;
        }
        let v = a[0];
        var items = List<str>();
        if a.len() >= 2 && a[1] == "RANGE" {
            var lo = 0;
            var hi = 0;
            var step = 1;
            if a.len() == 3 { hi = a[2].parseInt().or(0); }
            else if a.len() >= 4 {
                lo = a[2].parseInt().or(0);
                hi = a[3].parseInt().or(0);
                if a.len() >= 5 { step = a[4].parseInt().or(1); }
            }
            if step <= 0 { step = 1; }
            var x = lo;
            while x <= hi {
                ref items.push("{x}");
                x += step;
            }
        } else if a.len() >= 2 && a[1] == "IN" {
            var mode = "";
            for k in 2..a.len() {
                let w = a[k];
                if w == "LISTS" || w == "ITEMS" { mode = w; continue; }
                if mode == "LISTS" { ref items.append(splitList(self.get(w) ?? "")); } else { ref items.push(w); }
            }
        } else {
            for k in 1..a.len() { ref items.push(a[k]); }
        }
        for it in items {
            ref self.set(v, it);
            let f = ref self.block(cmds, i + 1, end);
            if f == .Break { break; }
            if f == .Return { return f; }
        }
        .Normal
    }

    fn runWhile(ref self, view List<lists.Command> cmds, int i, int end) : Flow {
        var guard = 0;
        while ref self.cond(cmds[i]) {
            guard += 1;
            if guard > 1000000 {
                ref self.diag(cmds[i], "ran a million times; stopped");
                self.p.fatal = true;
                return .Return;
            }
            let f = ref self.block(cmds, i + 1, end);
            if f == .Break { break; }
            if f == .Return { return f; }
        }
        .Normal
    }

    fn defineFn(ref self, view List<lists.Command> cmds, int i, int end, bool macro) {
        let a = self.args(cmds[i]);
        if a.len() < 1 {
            ref self.diag(cmds[i], "needs a name");
            return;
        }
        var body = List<lists.Command>();
        for k in (i + 1)..end { ref body.push(cmds[k]); }
        var params = List<str>();
        for k in 1..a.len() { ref params.push(a[k]); }
        ref self.fns.set(a[0].toAsciiLower(), Fn { name: a[0], params: params, body: body, macro: macro });
    }

    fn callFn(ref self, view Fn f, view lists.Command c) : Flow {
        let a = self.args(c);
        self.depth += 1;
        if self.depth > 200 {
            ref self.diag(c, "calls nest more than 200 deep");
            self.p.fatal = true;
            self.depth -= 1;
            return .Return;
        }
        if !f.macro {
            let s = self.scopes[self.scopes.len() - 1];
            ref self.scopes.push(Scope { vars: s.vars.clone(), srcDir: s.srcDir, binDir: s.binDir, listFile: s.listFile });
        }
        for k, p in f.params { ref self.set(p, k < a.len() ? a[k] : ""); }
        var argn = List<str>();
        for k in f.params.len()..a.len() { ref argn.push(a[k]); }
        ref self.set("ARGC", "{a.len()}");
        ref self.set("ARGV", joinList(a));
        ref self.set("ARGN", joinList(argn));
        for k, x in a { ref self.set("ARGV{k}", x); }
        ref self.block(f.body, 0, f.body.len());
        if !f.macro { ref self.scopes.pop(); }
        self.depth -= 1;
        .Normal
    }

    // ---------------------------------------------------------------- if()

    fn cond(ref self, view lists.Command c) : bool {
        // the words, and which were quoted (a quoted word is never a variable name)
        var words = List<str>();
        var quoted = List<bool>();
        for a in c.args {
            match a.kind {
                Unquoted => {
                    let v = self.expand(a.text, true);
                    if v == "" && a.text != "" { ref words.push(""); ref quoted.push(true); continue; }
                    ref words.push(v.replace("\u{1}", ";"));
                    ref quoted.push(a.text.contains("$\{"));
                },
                _ => {
                    ref words.push(a.kind == .Bracket ? a.text : self.expand(a.text, true).replace("\u{1}", ";"));
                    ref quoted.push(true);
                },
            }
        }
        var k = 0;
        let r = ref self.condOr(c, words, quoted, ref k);
        if k < words.len() { ref self.diag(c, "unexpected {words[k]} in the condition"); }
        r
    }

    fn condOr(ref self, view lists.Command c, view List<str> w, view List<bool> q, ref int k) : bool {
        var r = ref self.condAnd(c, w, q, ref k);
        while k < w.len() && w[k] == "OR" && !q[k] {
            k += 1;
            let rhs = ref self.condAnd(c, w, q, ref k);
            r = r || rhs;
        }
        r
    }

    fn condAnd(ref self, view lists.Command c, view List<str> w, view List<bool> q, ref int k) : bool {
        var r = ref self.condNot(c, w, q, ref k);
        while k < w.len() && w[k] == "AND" && !q[k] {
            k += 1;
            let rhs = ref self.condNot(c, w, q, ref k);
            r = r && rhs;
        }
        r
    }

    fn condNot(ref self, view lists.Command c, view List<str> w, view List<bool> q, ref int k) : bool {
        if k < w.len() && w[k] == "NOT" && !q[k] {
            k += 1;
            return !(ref self.condNot(c, w, q, ref k));
        }
        ref self.condCmp(c, w, q, ref k)
    }

    // value is a word as an operand: an unquoted variable name reads as its value
    fn value(view self, view str w, bool q) : str {
        if q { return "{w}"; }
        self.get(w) ?? "{w}"
    }

    fn truthy(view self, view str w, bool q) : bool {
        if isTrueConst(w) { return true; }
        if isFalse(w) { return false; }
        if q { return false; }
        let v = self.get(w);
        v != null && !isFalse(v)
    }

    fn condCmp(ref self, view lists.Command c, view List<str> w, view List<bool> q, ref int k) : bool {
        if k >= w.len() {
            ref self.diag(c, "the condition ends early");
            return false;
        }
        let x = w[k];
        if x == "(" && !q[k] {
            k += 1;
            let r = ref self.condOr(c, w, q, ref k);
            if k < w.len() && w[k] == ")" { k += 1; } else { ref self.diag(c, "no ) for a ( in the condition"); }
            return r;
        }
        if !q[k] && k + 1 < w.len() {
            let a = w[k + 1];
            if x == "DEFINED" { k += 2; return a.startsWith("ENV\{") ? os.env(a.sub(4, a.len() - 1)) != null : self.defined(a); }
            if x == "EXISTS" { k += 2; return fs.exists(a); }
            if x == "IS_DIRECTORY" { k += 2; return fs.isDirPath(a); }
            if x == "IS_ABSOLUTE" { k += 2; return fpath.isAbs(a) || a.startsWith("/"); }
            if x == "TARGET" { k += 2; return self.target(a) >= 0; }
            if x == "COMMAND" { k += 2; return self.fns.has(a.toAsciiLower()) || isBuiltin(a.toAsciiLower()); }
        }
        if k + 2 < w.len() && !q[k + 1] {
            let op = w[k + 1];
            let l = self.value(x, q[k]);
            let r = self.value(w[k + 2], q[k + 2]);
            var done = true;
            var res = false;
            if op == "EQUAL" || op == "LESS" || op == "GREATER" || op == "LESS_EQUAL" || op == "GREATER_EQUAL" {
                let a = l.parseInt();
                let b = r.parseInt();
                if a.isErr() || b.isErr() {
                    res = false;
                } else {
                    let d = a.or(0) - b.or(0);
                    res = op == "EQUAL" ? d == 0 : op == "LESS" ? d < 0 : op == "GREATER" ? d > 0 : op == "LESS_EQUAL" ? d <= 0 : d >= 0;
                }
            } else if op == "STREQUAL" { res = l == r; }
            else if op == "STRLESS" { res = l < r; }
            else if op == "STRGREATER" { res = l > r; }
            else if op == "STRLESS_EQUAL" { res = l <= r; }
            else if op == "STRGREATER_EQUAL" { res = l >= r; }
            else if op == "VERSION_EQUAL" { res = versionCmp(l, r) == 0; }
            else if op == "VERSION_LESS" { res = versionCmp(l, r) < 0; }
            else if op == "VERSION_GREATER" { res = versionCmp(l, r) > 0; }
            else if op == "VERSION_LESS_EQUAL" { res = versionCmp(l, r) <= 0; }
            else if op == "VERSION_GREATER_EQUAL" { res = versionCmp(l, r) >= 0; }
            else if op == "IN_LIST" { res = splitList(self.get(w[k + 2]) ?? "").contains(l); }
            else if op == "MATCHES" {
                match regex.compile(w[k + 2]) {
                    Ok(re) => { res = re.isMatch(l); },
                    Err(_) => {
                        ref self.diag(c, "bad regular expression {w[k + 2]}");
                        res = false;
                    },
                }
            } else { done = false; }
            if done {
                k += 3;
                return res;
            }
        }
        k += 1;
        self.truthy(x, q[k - 1])
    }

    // ---------------------------------------------------------------- commands

    fn command(ref self, view lists.Command c) : Flow {
        let n = c.name;
        let user = self.fns.get(n);
        if user != null { return ref self.callFn(user, c); }
        let a = self.args(c);
        if n == "bimake_minimum_required" || n == "cmake_minimum_required" {
            for i, x in a {
                if x == "VERSION" && i + 1 < a.len() {
                    let want = a[i + 1].split("...")[0];
                    if versionCmp(VERSION, want) < 0 && versionCmp(want, "3.0") < 0 {
                        ref self.diag(c, "this project wants bimake {want}; this is bimake {VERSION}");
                        self.p.fatal = true;
                    }
                }
            }
            return .Normal;
        }
        if n == "cmake_policy" || n == "enable_testing" || n == "enable_language" || n == "include_guard" { return .Normal; }
        if n == "project" { ref self.cmdProject(c, a); return .Normal; }
        if n == "set" { ref self.cmdSet(c, a); return .Normal; }
        if n == "unset" {
            if a.len() >= 1 {
                if a.contains("CACHE") { ref self.p.cache.remove(a[0]); } else if a.contains("PARENT_SCOPE") { ref self.setParent(a[0], ""); } else { ref self.unset(a[0]); }
            }
            return .Normal;
        }
        if n == "option" {
            if a.len() < 2 { ref self.diag(c, "needs a name and a description"); return .Normal; }
            let v = a.len() >= 3 ? a[2] : "OFF";
            ref self.setCache(a[0], isFalse(v) ? "OFF" : "ON", "BOOL", a[1], false);
            return .Normal;
        }
        if n == "message" { ref self.cmdMessage(c, a); return .Normal; }
        if n == "list" { ref self.cmdList(c, a); return .Normal; }
        if n == "string" { ref self.cmdString(c, a); return .Normal; }
        if n == "math" { ref self.cmdMath(c, a); return .Normal; }
        if n == "file" { ref self.cmdFile(c, a); return .Normal; }
        if n == "get_filename_component" || n == "cmake_path" { ref self.cmdFilename(c, a); return .Normal; }
        if n == "include" {
            if a.len() < 1 { ref self.diag(c, "needs a file"); return .Normal; }
            let path = absUnder(self.srcDir(), a[0]);
            if !fs.exists(path) {
                if !a.contains("OPTIONAL") { ref self.diag(c, "no file {path}"); }
                return .Normal;
            }
            ref self.runFile(path, c);
            return .Normal;
        }
        if n == "add_subdirectory" { ref self.cmdSubdir(c, a); return .Normal; }
        if n == "add_executable" { ref self.cmdAdd(c, a, false); return .Normal; }
        if n == "add_library" { ref self.cmdAdd(c, a, true); return .Normal; }
        if n == "target_sources" { ref self.cmdTargetList(c, a, "sources"); return .Normal; }
        if n == "target_include_directories" { ref self.cmdTargetList(c, a, "include"); return .Normal; }
        if n == "target_link_libraries" { ref self.cmdTargetList(c, a, "link"); return .Normal; }
        if n == "target_compile_options" || n == "target_link_options" { ref self.cmdTargetList(c, a, "options"); return .Normal; }
        if n == "include_directories" {
            var dirs = splitList(self.get("__BIMAKE_INCLUDES") ?? "");
            for x in a {
                if x == "BEFORE" || x == "AFTER" || x == "SYSTEM" { continue; }
                ref dirs.push(absUnder(self.srcDir(), x));
            }
            ref self.set("__BIMAKE_INCLUDES", joinList(dirs));
            return .Normal;
        }
        if n == "add_compile_options" || n == "add_link_options" {
            var opts = splitList(self.get("__BIMAKE_OPTIONS") ?? "");
            ref opts.append(a);
            ref self.set("__BIMAKE_OPTIONS", joinList(opts));
            return .Normal;
        }
        if n == "link_libraries" {
            var libs = splitList(self.get("__BIMAKE_LINKS") ?? "");
            ref libs.append(a);
            ref self.set("__BIMAKE_LINKS", joinList(libs));
            return .Normal;
        }
        if n == "add_dependencies" {
            if a.len() < 1 { return .Normal; }
            let t = self.target(a[0]);
            if t < 0 { ref self.diag(c, "no target {a[0]}"); return .Normal; }
            for k in 1..a.len() { ref self.p.targets[t].deps.push(a[k]); }
            return .Normal;
        }
        if n == "set_target_properties" { ref self.cmdSetProps(c, a); return .Normal; }
        if n == "set_property" { ref self.cmdSetProperty(c, a); return .Normal; }
        if n == "get_target_property" {
            if a.len() < 3 { ref self.diag(c, "needs a variable, a target and a property"); return .Normal; }
            let t = self.target(a[1]);
            if t < 0 { ref self.diag(c, "no target {a[1]}"); return .Normal; }
            let v = self.targetProp(self.p.targets[t], a[2]);
            ref self.set(a[0], v == "" ? "{a[0]}-NOTFOUND" : v);
            return .Normal;
        }
        if n == "add_test" { ref self.cmdTest(c, a); return .Normal; }
        if n == "install" { ref self.cmdInstall(c, a); return .Normal; }
        if n == "find_program" {
            if a.len() < 2 { return .Normal; }
            if self.defined(a[0]) && !isFalse(self.get(a[0]) ?? "") { return .Normal; }
            var found = "";
            for k in 1..a.len() {
                if a[k] == "NAMES" || a[k] == "REQUIRED" { continue; }
                let p = findOnPath(a[k], self.hostOS);
                if p != "" { found = p; break; }
            }
            ref self.setCache(a[0], found == "" ? "{a[0]}-NOTFOUND" : found, "FILEPATH", "", true);
            if found == "" && a.contains("REQUIRED") { ref self.diag(c, "{a[1]} was not found"); self.p.fatal = true; }
            return .Normal;
        }
        ref self.diag(c, "unknown command (docs/bimake.md lists the ones bimake has)");
        self.p.fatal = true;
        .Normal
    }

    fn cmdProject(ref self, view lists.Command c, view List<str> a) {
        if a.len() < 1 { ref self.diag(c, "needs a name"); return; }
        let name = a[0];
        var version = "";
        var desc = "";
        for i in 1..a.len() {
            if a[i] == "VERSION" && i + 1 < a.len() { version = a[i + 1]; }
            if a[i] == "DESCRIPTION" && i + 1 < a.len() { desc = a[i + 1]; }
        }
        ref self.set("PROJECT_NAME", name);
        ref self.set("PROJECT_VERSION", version);
        ref self.set("PROJECT_DESCRIPTION", desc);
        ref self.set("PROJECT_SOURCE_DIR", self.srcDir());
        ref self.set("PROJECT_BINARY_DIR", self.binDir());
        ref self.set("{name}_SOURCE_DIR", self.srcDir());
        ref self.set("{name}_BINARY_DIR", self.binDir());
        ref self.set("{name}_VERSION", version);
        let parts = version.split(".");
        let names = ["MAJOR", "MINOR", "PATCH", "TWEAK"];
        for i in 0..4 {
            let v = version != "" && i < parts.len() ? parts[i] : "";
            ref self.set("PROJECT_VERSION_{names[i]}", v);
        }
        if self.scopes.len() == 1 {
            ref self.set("BIMAKE_PROJECT_NAME", name);
            self.p.name = name;
            self.p.version = version;
        }
    }

    fn cmdSet(ref self, view lists.Command c, view List<str> a) {
        if a.len() < 1 { ref self.diag(c, "needs a variable"); return; }
        let name = a[0];
        var vals = List<str>();
        var i = 1;
        var cache = false;
        var parent = false;
        var typ = "STRING";
        var doc = "";
        var force = false;
        while i < a.len() {
            if a[i] == "PARENT_SCOPE" { parent = true; i += 1; continue; }
            if a[i] == "CACHE" {
                cache = true;
                if i + 1 < a.len() { typ = a[i + 1]; }
                if i + 2 < a.len() { doc = a[i + 2]; }
                force = a.contains("FORCE");
                break;
            }
            ref vals.push(a[i]);
            i += 1;
        }
        let v = joinList(vals);
        if cache { ref self.setCache(name, v, typ, doc, force); }
        else if parent { ref self.setParent(name, v); }
        else if vals.len() == 0 { ref self.unset(name); }
        else { ref self.set(name, v); }
    }

    fn cmdMessage(ref self, view lists.Command c, view List<str> a) {
        var mode = "";
        var from = 0;
        let modes = ["STATUS", "WARNING", "AUTHOR_WARNING", "SEND_ERROR", "FATAL_ERROR", "NOTICE", "VERBOSE", "DEBUG", "TRACE", "DEPRECATION", "CHECK_START", "CHECK_PASS", "CHECK_FAIL"];
        if a.len() > 0 {
            for m in modes { if a[0] == m { mode = m; from = 1; } }
        }
        var b = StrBuf.new();
        for i in from..a.len() { ref b.write(a[i]); }
        let text = b.str();
        if mode == "FATAL_ERROR" || mode == "SEND_ERROR" {
            ref self.p.diags.push(lists.Diag { file: c.file, line: c.line, col: c.col, msg: text });
            if mode == "FATAL_ERROR" { self.p.fatal = true; }
            return;
        }
        if mode == "WARNING" || mode == "AUTHOR_WARNING" || mode == "DEPRECATION" {
            ref self.p.diags.push(lists.Diag { file: c.file, line: c.line, col: c.col, msg: text, warn: true });
            return;
        }
        if self.quiet || mode == "VERBOSE" || mode == "DEBUG" || mode == "TRACE" { return; }
        if mode == "STATUS" || mode.startsWith("CHECK_") { print("-- {text}"); } else { eprint(text); }
    }

    fn cmdList(ref self, view lists.Command c, view List<str> a) {
        if a.len() < 2 { ref self.diag(c, "needs a subcommand and a list"); return; }
        let sub = a[0];
        let name = a[1];
        var xs = splitList(self.get(name) ?? "");
        if sub == "APPEND" { for i in 2..a.len() { ref xs.push(a[i]); } ref self.set(name, joinList(xs)); }
        else if sub == "PREPEND" {
            var ys = List<str>();
            for i in 2..a.len() { ref ys.push(a[i]); }
            ref ys.append(xs);
            ref self.set(name, joinList(ys));
        }
        else if sub == "LENGTH" && a.len() >= 3 { ref self.set(a[2], "{xs.len()}"); }
        else if sub == "GET" && a.len() >= 4 {
            var out = List<str>();
            for i in 2..(a.len() - 1) {
                var k = a[i].parseInt().or(0);
                if k < 0 { k += xs.len(); }
                if k >= 0 && k < xs.len() { ref out.push(xs[k]); } else { ref self.diag(c, "index {a[i]} is outside the list of {xs.len()}"); }
            }
            ref self.set(a[a.len() - 1], joinList(out));
        }
        else if sub == "FIND" && a.len() >= 4 { ref self.set(a[3], "{xs.indexOf(a[2]) ?? -1}"); }
        else if sub == "JOIN" && a.len() >= 4 { ref self.set(a[3], xs.join(a[2])); }
        else if sub == "REMOVE_ITEM" {
            var out = List<str>();
            for x in xs { if !a.sub(2, a.len()).contains(x) { ref out.push(x); } }
            ref self.set(name, joinList(out));
        }
        else if sub == "REMOVE_DUPLICATES" {
            var out = List<str>();
            for x in xs { if !out.contains(x) { ref out.push(x); } }
            ref self.set(name, joinList(out));
        }
        else if sub == "SORT" { ref xs.sort(); ref self.set(name, joinList(xs)); }
        else if sub == "REVERSE" { ref xs.reverse(); ref self.set(name, joinList(xs)); }
        else { ref self.diag(c, "unknown subcommand {sub}"); }
    }

    fn cmdString(ref self, view lists.Command c, view List<str> a) {
        if a.len() < 2 { ref self.diag(c, "needs a subcommand"); return; }
        let sub = a[0];
        if sub == "TOUPPER" && a.len() >= 3 { ref self.set(a[2], a[1].toAsciiUpper()); }
        else if sub == "TOLOWER" && a.len() >= 3 { ref self.set(a[2], a[1].toAsciiLower()); }
        else if sub == "LENGTH" && a.len() >= 3 { ref self.set(a[2], "{a[1].len()}"); }
        else if sub == "STRIP" && a.len() >= 3 { ref self.set(a[2], a[1].trim()); }
        else if sub == "APPEND" {
            var b = StrBuf.new();
            ref b.write(self.get(a[1]) ?? "");
            for i in 2..a.len() { ref b.write(a[i]); }
            ref self.set(a[1], b.str());
        }
        else if sub == "CONCAT" {
            var b = StrBuf.new();
            for i in 2..a.len() { ref b.write(a[i]); }
            ref self.set(a[1], b.str());
        }
        else if sub == "REPLACE" && a.len() >= 4 {
            var b = StrBuf.new();
            for i in 4..a.len() { ref b.write(a[i]); }
            ref self.set(a[3], b.str().replace(a[1], a[2]));
        }
        else if sub == "FIND" && a.len() >= 4 { ref self.set(a[3], "{a[1].find(a[2]) ?? -1}"); }
        else if sub == "SUBSTRING" && a.len() >= 5 {
            let s = a[1];
            let b = clamp(a[2].parseInt().or(0), 0, s.len());
            var n = a[3].parseInt().or(-1);
            let e = n < 0 ? s.len() : clamp(b + n, b, s.len());
            ref self.set(a[4], s.sub(b, e));
        }
        else if sub == "COMPARE" && a.len() >= 5 {
            let op = a[1];
            let r = op == "EQUAL" ? a[2] == a[3] : op == "NOTEQUAL" ? a[2] != a[3] : op == "LESS" ? a[2] < a[3] : op == "GREATER" ? a[2] > a[3] : false;
            ref self.set(a[4], r ? "1" : "0");
        }
        else { ref self.diag(c, "unknown subcommand {sub}"); }
    }

    fn cmdMath(ref self, view lists.Command c, view List<str> a) {
        if a.len() < 3 || a[0] != "EXPR" { ref self.diag(c, "math(EXPR <variable> <expression>)"); return; }
        var b = StrBuf.new();
        for i in 2..a.len() { if a[i] != "OUTPUT_FORMAT" && a[i] != "DECIMAL" && a[i] != "HEXADECIMAL" { ref b.write(a[i]); } }
        var p = MathParser { s: b.str() };
        let v = ref p.expr();
        if !p.ok || p.i < p.s.len() { ref self.diag(c, "cannot evaluate {b.str()}"); return; }
        ref self.set(a[1], "{v}");
    }

    fn cmdFile(ref self, view lists.Command c, view List<str> a) {
        if a.len() < 2 { ref self.diag(c, "needs a subcommand"); return; }
        let sub = a[0];
        if sub == "GLOB" || sub == "GLOB_RECURSE" {
            var out = List<str>();
            var rel = "";
            var i = 2;
            while i < a.len() {
                if a[i] == "RELATIVE" && i + 1 < a.len() { rel = a[i + 1]; i += 2; continue; }
                if a[i] == "CONFIGURE_DEPENDS" || a[i] == "LIST_DIRECTORIES" || a[i] == "FOLLOW_SYMLINKS" { i += 1; continue; }
                for f in glob(absUnder(self.srcDir(), a[i]), sub == "GLOB_RECURSE") {
                    if rel != "" {
                        var err = "";
                        let r = fpath.rel(rel, f, ref err);
                        ref out.push(err == "" ? fpath.toSlash(r) : f);
                    } else {
                        ref out.push(f);
                    }
                }
                i += 1;
            }
            ref self.set(a[1], joinList(out));
        } else if sub == "READ" && a.len() >= 3 {
            ref self.set(a[2], fs.readText(absUnder(self.srcDir(), a[1])).or(""));
        } else if (sub == "WRITE" || sub == "APPEND") && a.len() >= 2 {
            let path = absUnder(self.binDir(), a[1]);
            var b = StrBuf.new();
            for i in 2..a.len() { ref b.write(a[i]); }
            fs.makeDirAll(dirOf(path)).or({});
            let r = sub == "WRITE" ? fs.write(path, b.str()) : fs.append(path, b.str());
            if r.isErr() { ref self.diag(c, "cannot write {path}"); }
        } else if sub == "MAKE_DIRECTORY" {
            for i in 1..a.len() { fs.makeDirAll(absUnder(self.binDir(), a[i])).or({}); }
        } else {
            ref self.diag(c, "unknown subcommand {sub}");
        }
    }

    fn cmdFilename(ref self, view lists.Command c, view List<str> a) {
        if c.name == "cmake_path" {
            // cmake_path(GET <var> <part> <out>) of a variable holding a path
            if a.len() >= 4 && a[0] == "GET" {
                let p = self.get(a[1]) ?? "";
                let part = a[2] == "FILENAME" ? "NAME" : a[2] == "STEM" ? "NAME_WE" : a[2] == "EXTENSION" ? "EXT" : a[2] == "PARENT_PATH" ? "DIRECTORY" : a[2];
                ref self.set(a[3], filePart(p, part, self.srcDir()));
            } else {
                ref self.diag(c, "bimake has cmake_path(GET <variable> FILENAME|STEM|EXTENSION|PARENT_PATH <out>)");
            }
            return;
        }
        if a.len() < 3 { ref self.diag(c, "needs a variable, a file and a part"); return; }
        ref self.set(a[0], filePart(a[1], a[2], self.srcDir()));
    }

    fn cmdSubdir(ref self, view lists.Command c, view List<str> a) {
        if a.len() < 1 { ref self.diag(c, "needs a folder"); return; }
        let src = absUnder(self.srcDir(), a[0]);
        var bin = absUnder(self.binDir(), a[0]);
        if a.len() >= 2 && a[1] != "EXCLUDE_FROM_ALL" && a[1] != "SYSTEM" { bin = absUnder(self.binDir(), a[1]); }
        let lf = "{src}/{LISTS_FILE}";
        if !fs.exists(lf) {
            ref self.diag(c, "{src} has no {LISTS_FILE}");
            return;
        }
        let s = self.scopes[self.scopes.len() - 1];
        ref self.scopes.push(Scope { vars: s.vars.clone(), srcDir: src, binDir: bin, listFile: lf });
        ref self.set("BIMAKE_CURRENT_SOURCE_DIR", src);
        ref self.set("BIMAKE_CURRENT_BINARY_DIR", bin);
        let first = self.p.targets.len();
        ref self.runFile(lf, c);
        if a.contains("EXCLUDE_FROM_ALL") {
            for k in first..self.p.targets.len() { self.p.targets[k].all = false; }
        }
        ref self.scopes.pop();
    }

    fn cmdAdd(ref self, view lists.Command c, view List<str> a, bool lib) {
        if a.len() < 1 { ref self.diag(c, "needs a target name"); return; }
        let name = a[0];
        if self.target(name) >= 0 {
            ref self.diag(c, "a target named {name} already exists");
            return;
        }
        if name.contains("/") || name.contains("\\") || name.contains(" ") || name == "all" || name == "clean" || name == "install" || name == "test" {
            ref self.diag(c, "{name} cannot name a target");
            return;
        }
        var t = Target { name: name, srcDir: self.srcDir(), binDir: self.binDir(), file: c.file, line: c.line };
        t.kind = lib ? .Static : .Executable;
        var i = 1;
        while i < a.len() {
            let w = a[i];
            if !lib && (w == "WIN32" || w == "MACOSX_BUNDLE") {
                ref t.props.set(w == "WIN32" ? "WIN32_EXECUTABLE" : "MACOSX_BUNDLE", "ON");
            } else if w == "EXCLUDE_FROM_ALL" {
                t.all = false;
            } else if lib && w == "SHARED" {
                t.kind = .Shared;
            } else if lib && w == "MODULE" {
                t.kind = .Module;
            } else if lib && (w == "STATIC" || w == "OBJECT") {
                t.kind = .Static;
            } else if lib && w == "INTERFACE" {
                t.kind = .Interface;
            } else if w == "IMPORTED" || w == "ALIAS" || w == "GLOBAL" {
                ref self.diag(c, "{w} libraries are not supported: name the library's folder with target_include_directories, or its file in target_link_libraries");
                return;
            } else {
                ref t.sources.push(absUnder(self.srcDir(), w));
            }
            i += 1;
        }
        if lib && t.kind == .Static && (self.get("BUILD_SHARED_LIBS") ?? "") != "" && !isFalse(self.get("BUILD_SHARED_LIBS") ?? "") && !a.contains("STATIC") && !a.contains("OBJECT") { t.kind = .Shared; }
        if t.kind != .Interface && t.sources.len() == 0 {
            ref self.diag(c, "{name} has no source file: name the .bi file bic builds it from");
        }
        // a library's own folder is where its users import it from
        if lib { ref t.incInterface.push(self.srcDir()); }
        for d in splitList(self.get("__BIMAKE_INCLUDES") ?? "") { ref t.incPrivate.push(d); }
        for o in splitList(self.get("__BIMAKE_OPTIONS") ?? "") { ref t.options.push(o); }
        for l in splitList(self.get("__BIMAKE_LINKS") ?? "") { ref t.linkPrivate.push(l); }
        ref self.p.targets.push(t);
    }

    // cmdTargetList is target_sources, target_include_directories,
    // target_link_libraries and target_compile_options: a target, then
    // values under PUBLIC, PRIVATE and INTERFACE
    fn cmdTargetList(ref self, view lists.Command c, view List<str> a, view str what) {
        if a.len() < 1 { ref self.diag(c, "needs a target"); return; }
        let ti = self.target(a[0]);
        if ti < 0 { ref self.diag(c, "no target {a[0]}"); return; }
        let iface = self.p.targets[ti].kind == .Interface;
        var scope = iface ? "INTERFACE" : what == "link" ? "PUBLIC" : "PRIVATE";
        if what == "include" { scope = iface ? "INTERFACE" : "PUBLIC"; }
        var t = self.p.targets[ti];
        for k in 1..a.len() {
            let w = a[k];
            if w == "PUBLIC" || w == "PRIVATE" || w == "INTERFACE" { scope = w; continue; }
            if w == "SYSTEM" || w == "BEFORE" || w == "AFTER" { continue; }
            if what == "sources" {
                ref t.sources.push(absUnder(self.srcDir(), w));
            } else if what == "include" {
                let d = absUnder(self.srcDir(), w);
                if scope == "PUBLIC" { ref t.incPublic.push(d); } else if scope == "PRIVATE" { ref t.incPrivate.push(d); } else { ref t.incInterface.push(d); }
            } else if what == "link" {
                if scope == "PUBLIC" { ref t.linkPublic.push(w); } else if scope == "PRIVATE" { ref t.linkPrivate.push(w); } else { ref t.linkInterface.push(w); }
            } else {
                if scope == "INTERFACE" { ref t.optInterface.push(w); }
                else if scope == "PUBLIC" { ref t.options.push(w); ref t.optInterface.push(w); }
                else { ref t.options.push(w); }
            }
        }
        self.p.targets[ti] = t;
    }

    fn cmdSetProps(ref self, view lists.Command c, view List<str> a) {
        let at = a.indexOf("PROPERTIES") ?? -1;
        if at < 1 { ref self.diag(c, "set_target_properties(<targets> PROPERTIES <name> <value> ...)"); return; }
        for k in 0..at {
            let ti = self.target(a[k]);
            if ti < 0 { ref self.diag(c, "no target {a[k]}"); continue; }
            var j = at + 1;
            while j + 1 < a.len() {
                ref self.setProp(ti, a[j], a[j + 1]);
                j += 2;
            }
        }
    }

    fn cmdSetProperty(ref self, view lists.Command c, view List<str> a) {
        // set_property(TARGET <targets> [APPEND] PROPERTY <name> <values>)
        if a.len() < 1 || a[0] != "TARGET" { ref self.diag(c, "bimake has set_property(TARGET <targets> [APPEND] PROPERTY <name> <values>)"); return; }
        let at = a.indexOf("PROPERTY") ?? -1;
        if at < 0 || at + 1 >= a.len() { ref self.diag(c, "needs PROPERTY <name>"); return; }
        var vals = List<str>();
        for k in (at + 2)..a.len() { ref vals.push(a[k]); }
        for k in 1..at {
            if a[k] == "APPEND" || a[k] == "APPEND_STRING" { continue; }
            let ti = self.target(a[k]);
            if ti < 0 { ref self.diag(c, "no target {a[k]}"); continue; }
            var v = joinList(vals);
            if a.contains("APPEND") {
                let old = self.p.targets[ti].prop(a[at + 1]);
                if old != "" { v = "{old};{v}"; }
            }
            ref self.setProp(ti, a[at + 1], v);
        }
    }

    fn setProp(ref self, int ti, view str name, view str value) {
        var t = self.p.targets[ti];
        let dir = t.srcDir;
        // the properties that are lists elsewhere are kept there
        if name == "INCLUDE_DIRECTORIES" { t.incPrivate = splitList(value).map(d => absUnder(dir, d)); }
        else if name == "INTERFACE_INCLUDE_DIRECTORIES" { t.incInterface = splitList(value).map(d => absUnder(dir, d)); }
        else if name == "COMPILE_OPTIONS" { t.options = splitList(value); }
        else if name == "LINK_LIBRARIES" { t.linkPrivate = splitList(value); }
        else if name == "EXCLUDE_FROM_ALL" { t.all = isFalse(value); }
        else { ref t.props.set("{name}", "{value}"); }
        self.p.targets[ti] = t;
    }

    fn targetProp(view self, view Target t, view str name) : str {
        if name == "NAME" { return t.name; }
        if name == "TYPE" { return kindName(t.kind); }
        if name == "SOURCES" { return joinList(t.sources); }
        if name == "SOURCE_DIR" { return t.srcDir; }
        if name == "BINARY_DIR" { return t.binDir; }
        if name == "INCLUDE_DIRECTORIES" {
            var xs = t.incPublic.clone();
            ref xs.append(t.incPrivate);
            return joinList(xs);
        }
        if name == "INTERFACE_INCLUDE_DIRECTORIES" {
            var xs = t.incPublic.clone();
            ref xs.append(t.incInterface);
            return joinList(xs);
        }
        if name == "COMPILE_OPTIONS" { return joinList(t.options); }
        if name == "LINK_LIBRARIES" {
            var xs = t.linkPublic.clone();
            ref xs.append(t.linkPrivate);
            return joinList(xs);
        }
        t.prop(name)
    }

    fn cmdTest(ref self, view lists.Command c, view List<str> a) {
        var t = Test { workDir: self.binDir(), file: c.file, line: c.line };
        if a.len() >= 1 && a[0] == "NAME" {
            var mode = "";
            for k in 1..a.len() {
                let w = a[k];
                if w == "COMMAND" || w == "WORKING_DIRECTORY" || w == "CONFIGURATIONS" || w == "COMMAND_EXPAND_LISTS" { mode = w; continue; }
                if mode == "" { t.name = w; }
                else if mode == "COMMAND" { ref t.command.push(w); }
                else if mode == "WORKING_DIRECTORY" { t.workDir = absUnder(self.binDir(), w); }
            }
        } else if a.len() >= 2 {
            t.name = a[0];
            for k in 1..a.len() { ref t.command.push(a[k]); }
        }
        if t.name == "" || t.command.len() == 0 { ref self.diag(c, "add_test(NAME <name> COMMAND <command> [<arg>...])"); return; }
        ref self.p.tests.push(t);
    }

    fn cmdInstall(ref self, view lists.Command c, view List<str> a) {
        if a.len() < 1 { ref self.diag(c, "needs TARGETS, FILES, PROGRAMS or DIRECTORY"); return; }
        var ins = Install { what: a[0] };
        let what = a[0];
        if what != "TARGETS" && what != "FILES" && what != "PROGRAMS" && what != "DIRECTORY" {
            ref self.diag(c, "bimake installs TARGETS, FILES, PROGRAMS and DIRECTORY");
            return;
        }
        var mode = "";
        var kind = "";
        for k in 1..a.len() {
            let w = a[k];
            if w == "RUNTIME" || w == "LIBRARY" || w == "ARCHIVE" { kind = w; continue; }
            if w == "DESTINATION" { mode = w; continue; }
            if w == "COMPONENT" || w == "PERMISSIONS" || w == "CONFIGURATIONS" || w == "RENAME" || w == "EXPORT" { mode = "skip"; continue; }
            if w == "OPTIONAL" { continue; }
            if mode == "DESTINATION" {
                if kind == "LIBRARY" { ins.libDest = w; } else { ins.dest = w; }
                mode = "";
                continue;
            }
            if mode == "skip" { mode = ""; continue; }
            if what == "TARGETS" { ref ins.items.push(w); } else { ref ins.items.push(absUnder(self.srcDir(), w)); }
        }
        if what == "TARGETS" {
            for x in ins.items {
                if self.target(x) < 0 { ref self.diag(c, "no target {x}"); }
            }
            if ins.dest == "" { ins.dest = "bin"; }
            if ins.libDest == "" { ins.libDest = "lib"; }
        } else if ins.dest == "" {
            ref self.diag(c, "needs a DESTINATION");
            return;
        }
        ref self.p.installs.push(ins);
    }
}

fn filePart(view str p, view str part, view str base) : str {
    let name = fpath.base(p);
    if part == "NAME" { return name; }
    if part == "DIRECTORY" || part == "PATH" { return dirOf(p); }
    if part == "EXT" || part == "LAST_EXT" {
        let at = part == "EXT" ? name.find(".") : name.rfind(".");
        return at == null ? "" : name.sub(at, name.len());
    }
    if part == "NAME_WE" || part == "NAME_WLE" {
        let at = part == "NAME_WE" ? name.find(".") : name.rfind(".");
        return at == null ? name : name.sub(0, at);
    }
    if part == "ABSOLUTE" || part == "REALPATH" { return absUnder(base, p); }
    ""
}

fn isBuiltin(view str n) : bool {
    let names = ["bimake_minimum_required", "cmake_minimum_required", "cmake_policy", "project", "set", "unset", "option", "message", "list", "string", "math", "file",
        "get_filename_component", "cmake_path", "include", "add_subdirectory", "add_executable", "add_library", "target_sources", "target_include_directories",
        "target_link_libraries", "target_compile_options", "target_link_options", "include_directories", "add_compile_options", "add_link_options", "link_libraries",
        "add_dependencies", "set_target_properties", "set_property", "get_target_property", "add_test", "enable_testing", "install", "find_program",
        "if", "elseif", "else", "endif", "foreach", "endforeach", "while", "endwhile", "function", "endfunction", "macro", "endmacro", "break", "continue", "return"];
    for x in names { if x == n { return true; } }
    false
}

// findOnPath is where a program is on PATH, or ""
fn findOnPath(view str name, view str goos) : str {
    let win = goos == "windows";
    let sep = win ? ";" : ":";
    let List<str> exts = win && !name.toAsciiLower().endsWith(".exe") ? [".exe", ".cmd", ".bat", ""] : [""];
    if name.contains("/") || name.contains("\\") {
        for e in exts { if fs.exists("{name}{e}") { return "{name}{e}"; } }
        return "";
    }
    for d in (os.env("PATH") ?? "").split(sep) {
        if d == "" { continue; }
        for e in exts {
            let p = "{fpath.toSlash(d)}/{name}{e}";
            if fs.exists(p) && !fs.isDirPath(p) { return p; }
        }
    }
    ""
}

// MathParser is math(EXPR): integers, + - * / % << >> & | ^ ~ and ( )
struct MathParser {
    str s = "";
    int i = 0;
    bool ok = true;

    fn space(ref self) { while self.i < self.s.len() && (self.s.byteAt(self.i) == 32 || self.s.byteAt(self.i) == 9) { self.i += 1; } }
    fn peek(ref self) : int {
        ref self.space();
        self.i < self.s.len() ? int(self.s.byteAt(self.i)) : -1
    }

    fn expr(ref self) : int {
        var v = ref self.bitAnd();
        loop {
            let c = ref self.peek();
            if c == 124 { self.i += 1; v = v | ref self.bitAnd(); }
            else if c == 94 { self.i += 1; v = v ^ ref self.bitAnd(); }
            else { return v; }
        }
    }

    fn bitAnd(ref self) : int {
        var v = ref self.shift();
        while ref self.peek() == 38 { self.i += 1; v = v & ref self.shift(); }
        v
    }

    fn shift(ref self) : int {
        var v = ref self.sum();
        loop {
            let c = ref self.peek();
            if c == 60 && self.i + 1 < self.s.len() && self.s.byteAt(self.i + 1) == 60 { self.i += 2; v = v << ref self.sum(); }
            else if c == 62 && self.i + 1 < self.s.len() && self.s.byteAt(self.i + 1) == 62 { self.i += 2; v = v >> ref self.sum(); }
            else { return v; }
        }
    }

    fn sum(ref self) : int {
        var v = ref self.product();
        loop {
            let c = ref self.peek();
            if c == 43 { self.i += 1; v += ref self.product(); }
            else if c == 45 { self.i += 1; v -= ref self.product(); }
            else { return v; }
        }
    }

    fn product(ref self) : int {
        var v = ref self.unary();
        loop {
            let c = ref self.peek();
            if c == 42 { self.i += 1; v *= ref self.unary(); }
            else if c == 47 || c == 37 {
                self.i += 1;
                let d = ref self.unary();
                if d == 0 { self.ok = false; return 0; }
                v = c == 47 ? v / d : v % d;
            }
            else { return v; }
        }
    }

    fn unary(ref self) : int {
        let c = ref self.peek();
        if c == 45 { self.i += 1; return -(ref self.unary()); }
        if c == 43 { self.i += 1; return ref self.unary(); }
        if c == 126 { self.i += 1; return ~(ref self.unary()); }
        if c == 40 {
            self.i += 1;
            let v = ref self.expr();
            if ref self.peek() != 41 { self.ok = false; return 0; }
            self.i += 1;
            return v;
        }
        let start = self.i;
        if self.s.sub(self.i, min(self.i + 2, self.s.len())).toAsciiLower() == "0x" {
            self.i += 2;
            var v = 0;
            while self.i < self.s.len() {
                let h = int(self.s.byteAt(self.i));
                let d = h >= 48 && h <= 57 ? h - 48 : h >= 97 && h <= 102 ? h - 87 : h >= 65 && h <= 70 ? h - 55 : -1;
                if d < 0 { break; }
                v = v * 16 + d;
                self.i += 1;
            }
            return v;
        }
        while self.i < self.s.len() && self.s.byteAt(self.i) >= 48 && self.s.byteAt(self.i) <= 57 { self.i += 1; }
        if self.i == start { self.ok = false; return 0; }
        self.s.sub(start, self.i).parseInt().or(0)
    }
}

// evaluate runs the project's BiMakeLists.txt with the options' cache and
// -D values, and gives the project it declares.
fn evaluate(view Options o) : Project {
    let src = norm(o.srcDir);
    let bin = norm(o.binDir);
    let goos = o.hostOS == "" ? hostOSName() : o.hostOS;
    var it = Interp {
        p: Project { srcRoot: src, binRoot: bin, cache: o.cache.clone(), cacheTypes: o.cacheTypes.clone() },
        quiet: o.quiet,
        hostOS: goos,
    };
    for k, v in o.defines {
        ref it.p.cache.set(k, v);
        if !it.p.cacheTypes.has(k) { ref it.p.cacheTypes.set(k, "UNINITIALIZED"); }
    }
    var root = Scope { srcDir: src, binDir: bin, listFile: "{src}/{LISTS_FILE}" };
    ref root.vars.set("BIMAKE_SOURCE_DIR", src);
    ref root.vars.set("BIMAKE_BINARY_DIR", bin);
    ref root.vars.set("BIMAKE_CURRENT_SOURCE_DIR", src);
    ref root.vars.set("BIMAKE_CURRENT_BINARY_DIR", bin);
    ref root.vars.set("BIMAKE_VERSION", VERSION);
    ref root.vars.set("BIMAKE_COMMAND", "bimake");
    // the system built for: BIMAKE_SYSTEM_NAME given in the cache, else this one
    let sys = it.p.cache.get("BIMAKE_SYSTEM_NAME") ?? systemName(goos);
    ref root.vars.set("BIMAKE_HOST_SYSTEM_NAME", systemName(goos));
    ref root.vars.set("BIMAKE_SYSTEM_NAME", sys);
    let s = sys.toAsciiLower();
    if s == "windows" { ref root.vars.set("WIN32", "1"); }
    if s != "windows" { ref root.vars.set("UNIX", "1"); }
    if s == "darwin" || s == "macos" { ref root.vars.set("APPLE", "1"); }
    if s == "linux" { ref root.vars.set("LINUX", "1"); }
    ref it.scopes.push(root);
    if !it.p.cache.has("BIMAKE_BUILD_TYPE") || (it.p.cache.get("BIMAKE_BUILD_TYPE") ?? "") == "" {
        ref it.p.cache.set("BIMAKE_BUILD_TYPE", "Debug");
        ref it.p.cacheTypes.set("BIMAKE_BUILD_TYPE", "STRING");
    }
    ref it.p.cacheDocs.set("BIMAKE_BUILD_TYPE", "Debug, Release, RelWithDebInfo or MinSizeRel");
    let lf = "{src}/{LISTS_FILE}";
    if !fs.exists(lf) {
        ref it.p.diags.push(lists.Diag { file: lf, msg: "{src} has no {LISTS_FILE}" });
        it.p.fatal = true;
        return mem.take(it.p);
    }
    ref it.runFile(lf, null);
    if it.p.name == "" && !it.p.fatal {
        ref it.p.diags.push(lists.Diag { file: lf, line: 1, col: 1, msg: "no project() command: name the project first, project(<name>)", warn: true });
    }
    // a link to a name that is neither a target nor a file is an error now,
    // not when bic fails to find it
    var bad = List<lists.Diag>();
    for t in it.p.targets {
        var links = t.linkPublic.clone();
        ref links.append(t.linkPrivate);
        ref links.append(t.linkInterface);
        ref links.append(t.deps);
        for l in links {
            if it.p.find(l) >= 0 { continue; }
            if l.endsWith(".a") || l.endsWith(".o") || l.endsWith(".lib") || l.endsWith(".obj") { continue; }
            ref bad.push(lists.Diag { file: t.file, line: t.line, col: 1, msg: "{t.name} links {l}, which is no target here and no .a, .o or .lib file" });
        }
    }
    ref it.p.diags.append(bad);
    mem.take(it.p)
}
