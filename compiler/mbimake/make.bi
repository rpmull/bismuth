// make: the bimake command. Like cmake it configures a build folder from a
// project's BiMakeLists.txt (bimake -S . -B build), builds it (bimake
// --build build), installs it (--install) and runs its tests (--test, as
// ctest), with bic as the compiler: each executable or shared library is
// one bic build of its main file, with the import folders (-I) and flags
// its BiMakeLists.txt gives it and the ones of the libraries it links.
// docs/bimake.md is the manual.

import mbimake.eval;
import mbimake.lists;
import minstall.fpath;
import std.io.fs;
import std.os;
import std.os.process;

const CACHE_FILE = "BiMakeCache.txt";
const TARGETS_FILE = "bimake_targets.json";
const STAMP_DIR = ".bimake";

const USAGE = "bimake — the Bismuth build tool (a CMake for bic)

usage:
  bimake                         configure . into ./build and build it
  bimake [-S src] [-B build] [-D NAME=VALUE]... [--fresh] [path]
                                 configure: read src/BiMakeLists.txt, write
                                 build/BiMakeCache.txt (path: a source folder,
                                 or a build folder to configure again)
  bimake --build build [--target t]... [--config c] [-j [n]] [--clean-first]
                       [-v] [-- bic flags]
                                 build the targets (all, or the ones named;
                                 clean removes what was built)
  bimake --install build [--prefix dir] [--config c]
                                 copy what install() names under the prefix
  bimake --test build [-R text] [-V]   build, then run the add_test() tests
  bimake --targets build-or-src [--json]   list the targets
  bimake --version | --help

  -D NAME=VALUE   set a cache entry (NAME:TYPE=VALUE gives its type), such as
                  -D BIMAKE_BUILD_TYPE=Release or -D BIMAKE_SYSTEM_NAME=Windows
  --config c      Debug (bic --debug), Release (--release), RelWithDebInfo
                  (--release -g) or MinSizeRel (-Os); the default is the
                  cache's BIMAKE_BUILD_TYPE, Debug unless set
  -j [n]          build n targets at once (no n: one per CPU)

bimake runs the bic beside it (bic make runs that bic), else $BIMAKE_BIC,
else the one on PATH. docs/bimake.md lists the BiMakeLists.txt commands.
";

struct Cli {
    str mode = "configure";     // configure, build, install, test, targets, auto
    str src = "";
    str bin = "";
    str path = "";
    Map<str, str> defines = Map<str, str>();
    Map<str, str> defineTypes = Map<str, str>();
    List<str> targets = List<str>();
    str config = "";
    int jobs = 1;
    bool cleanFirst = false;
    bool verbose = false;
    bool fresh = false;
    bool json = false;
    bool quiet = false;         // no progress lines (errors still print)
    str prefix = "";
    str filter = "";
    List<str> bicFlags = List<str>();
}

fn ew(view str s) { eprint(s); }

// say prints a progress line, unless --quiet
fn say(view Cli cli, view str s) { if !cli.quiet { print(s); } }

fn die(view str msg) : int {
    ew("bimake: {msg}");
    1
}

fn hostOS() : str { eval.hostOSName() }

fn cwd() : str {
    var err = "";
    let d = fpath.abs(".", ref err);
    eval.norm(d)
}

fn absPath(view str p) : str { eval.absUnder(cwd(), p) }

// ---------------------------------------------------------------- the cache

// readCache reads build/BiMakeCache.txt: NAME:TYPE=VALUE lines
fn readCache(view str bin, ref Map<str, str> vals, ref Map<str, str> types) : bool { eval.readCacheFile("{bin}/{CACHE_FILE}", ref vals, ref types) }

fn writeCache(view eval.Project p) : bool {
    var b = StrBuf.new();
    ref b.write("# The BiMakeCache file of {p.srcRoot}, written by bimake.\n");
    ref b.write("# Edit a value here, or set it with bimake -D NAME=VALUE, and configure again.\n");
    ref b.write("# NAME:TYPE=VALUE; TYPE is BOOL, STRING, PATH, FILEPATH, INTERNAL or UNINITIALIZED.\n\n");
    var names = p.cache.keys();
    ref names.sort();
    for n in names {
        let doc = p.cacheDocs.get(n) ?? "";
        if doc != "" { ref b.write("// {doc}\n"); }
        ref b.write("{n}:{p.cacheTypes.get(n) ?? "STRING"}={p.cache.get(n) ?? ""}\n");
    }
    fs.makeDirAll(p.binRoot).or({});
    fs.write("{p.binRoot}/{CACHE_FILE}", b.str()).isOk()
}

// ---------------------------------------------------------------- the plan

// Plan is what building a target runs.
struct Plan {
    int target = 0;
    List<str> argv = List<str>();     // the bic command
    str output = "";                  // what it writes ("" for none)
    str stamp = "";                   // the file that records the command
    List<str> inputs = List<str>();   // folders and files whose change rebuilds it
    List<str> copies = List<str>();   // shared libraries put beside the output
    List<int> deps = List<int>();     // targets built first
}

fn jesc(view str s) : str {
    var b = StrBuf.new();
    ref b.writeByte(34);
    for c in s.bytes() {
        if c == 34 { ref b.write("\\\""); }
        else if c == 92 { ref b.write("\\\\"); }
        else if c == 10 { ref b.write("\\n"); }
        else if c == 9 { ref b.write("\\t"); }
        else if c < 32 { ref b.write("\\u{"{int(c):04x}"}"); }
        else { ref b.writeByte(c); }
    }
    ref b.writeByte(34);
    b.str()
}

fn jlist(view List<str> xs) : str {
    var b = StrBuf.new();
    ref b.write("[");
    for i, x in xs {
        if i > 0 { ref b.write(","); }
        ref b.write(jesc(x));
    }
    ref b.write("]");
    b.str()
}

struct Builder {
    eval.Project p;
    str config = "Debug";
    str bic = "bic";
    str goos = "linux";         // the system built for
    str arch = "";
    List<str> bicFlags = List<str>();
}

fn addUnique(ref List<str> xs, view str x) { eval.addUnique(ref xs, x); }

impl Builder {
    fn linked(view self, int t, ref List<int> out, ref List<str> files) { self.p.linked(t, ref out, ref files); }

    // includes are the import folders bic gets for t (-I): its own, then
    // those of the libraries it links
    fn includes(view self, int t) : List<str> { self.p.includes(t) }

    fn outputDir(view self, view eval.Target t) : str {
        let lib = t.kind == .Shared || t.kind == .Module;
        // a Windows DLL is a runtime file, as CMake puts it
        let key = lib && self.goos != "windows" ? "LIBRARY_OUTPUT_DIRECTORY" : "RUNTIME_OUTPUT_DIRECTORY";
        let d = t.prop(key);
        if d != "" { return eval.absUnder(t.binDir, d); }
        t.binDir
    }

    fn outputName(view self, view eval.Target t) : str {
        var n = t.prop("OUTPUT_NAME");
        if n == "" { n = t.name; }
        if t.kind == .Executable { return self.goos == "windows" ? "{n}.exe" : n; }
        if t.kind == .Shared || t.kind == .Module {
            if self.goos == "windows" { return "{n}.dll"; }
            let pre = t.prop("PREFIX");
            return "{pre == "" ? "lib" : pre == "\"\"" ? "" : pre}{n}.so";
        }
        ""
    }

    fn output(view self, view eval.Target t) : str {
        let n = self.outputName(t);
        if n == "" { return ""; }
        "{self.outputDir(t)}/{n}"
    }

    fn profileFlags(view self) : List<str> {
        var out = List<str>();
        let c = self.config.toAsciiLower();
        if c == "debug" { ref out.push("--debug"); }
        else if c == "release" { ref out.push("--release"); }
        else if c == "relwithdebinfo" { ref out.push("--release"); ref out.push("-g"); }
        else if c == "minsizerel" { ref out.push("-Os"); }
        out
    }

    fn plan(view self, int t, ref str err) : Plan {
        let tt = self.p.targets[t];
        var pl = Plan { target: t };
        var libs = List<int>();
        var files = List<str>();
        self.linked(t, ref libs, ref files);
        for i in libs { ref pl.deps.push(i); }
        for d in tt.deps {
            let i = self.p.find(d);
            if i >= 0 && !pl.deps.contains(i) { ref pl.deps.push(i); }
        }
        if tt.kind == .Interface { return pl; }
        if (tt.kind == .Shared || tt.kind == .Module) && self.goos == "darwin" {
            err = "{tt.file}:{tt.line}:1: error: {tt.name}: bic builds shared libraries for Linux (.so) and Windows (.dll), not macOS yet";
            return pl;
        }
        let main = tt.main();
        if main == "" {
            err = "{tt.file}:{tt.line}:1: error: {tt.name} has no source file";
            return pl;
        }
        if !fs.exists(main) {
            err = "{tt.file}:{tt.line}:1: error: {tt.name}: no file {main}";
            return pl;
        }
        ref pl.argv.push(self.bic);
        ref pl.argv.push(tt.builds() ? "build" : "check");
        ref pl.argv.append(self.profileFlags());
        if self.goos != hostOS() || self.arch != "" {
            ref pl.argv.push("--target");
            ref pl.argv.push(self.goos == "darwin" ? "macos" : self.goos);
        }
        if self.arch != "" {
            ref pl.argv.push("--arch");
            ref pl.argv.push(self.arch);
        }
        if tt.kind == .Shared || tt.kind == .Module { ref pl.argv.push("--library"); }
        if !eval.isFalse(tt.prop("WIN32_EXECUTABLE")) && self.goos == "windows" { ref pl.argv.push("--gui"); }
        for d in self.includes(t) {
            ref pl.argv.push("-I");
            ref pl.argv.push(d);
        }
        for f in files {
            ref pl.argv.push("--link-static");
            ref pl.argv.push(eval.absUnder(tt.srcDir, f));
        }
        ref pl.argv.append(tt.options);
        for i in libs { ref pl.argv.append(self.p.targets[i].optInterface); }
        ref pl.argv.append(self.bicFlags);
        let stampDir = "{tt.binDir}/{STAMP_DIR}";
        pl.stamp = "{stampDir}/{tt.name}.stamp";
        if tt.builds() {
            pl.output = self.output(tt);
            ref pl.argv.push("-o");
            ref pl.argv.push(pl.output);
            // the shared libraries it links go beside it, where it loads them from
            if tt.kind == .Executable {
                for i in libs {
                    let l = self.p.targets[i];
                    if l.kind == .Shared || l.kind == .Module {
                        let o = self.output(l);
                        if eval.dirOf(o) != eval.dirOf(pl.output) { ref pl.copies.push(o); }
                    }
                }
            }
        }
        ref pl.argv.push(main);
        ref pl.inputs.push(eval.dirOf(main));
        for s in tt.sources { addUnique(ref pl.inputs, eval.dirOf(s)); }
        for d in self.includes(t) { addUnique(ref pl.inputs, d); }
        pl
    }
}

// newest is the newest modification time of the .bi files under the
// folders and of the files named (skipping hidden folders and the build
// folder), in nanoseconds
fn newest(view List<str> inputs, view str skip) : int {
    var t = 0;
    var seen = 0;
    for p in inputs {
        if fs.isDirPath(p) {
            newestIn(p, skip, ref t, ref seen);
        } else {
            match fs.stat(p) {
                Ok(fi) => { if fi.mtimeNanos > t { t = fi.mtimeNanos; } },
                Err(_) => {},
            }
        }
    }
    t
}

fn newestIn(view str dir, view str skip, ref int t, ref int seen) {
    if dir == skip || seen > 20000 { return; }
    for n in fs.listDir("{dir}").or(List<str>()) {
        if n.startsWith(".") { continue; }
        let full = "{dir}/{n}";
        seen += 1;
        if fs.isDirPath(full) {
            newestIn(full, skip, ref t, ref seen);
        } else if n.endsWith(".bi") || n.endsWith(".txt") || n.endsWith(".png") || n.endsWith(".ico") {
            match fs.stat(full) {
                Ok(fi) => { if fi.mtimeNanos > t { t = fi.mtimeNanos; } },
                Err(_) => {},
            }
        }
    }
}

fn mtime(view str p) : int {
    match fs.stat("{p}") {
        Ok(fi) => fi.mtimeNanos,
        Err(_) => -1,
    }
}

fn copyFile(view str from, view str to, bool exec) : bool {
    let data = fs.read("{from}");
    if data.isErr() { return false; }
    fs.makeDirAll(eval.dirOf(to)).or({});
    // replace the file whole: a running program keeps its old one
    let tmp = "{to}.bimake-new";
    if fs.writeBytes(tmp, data.or(List<u8>())).isErr() { return false; }
    if exec { fs.chmod(tmp, 493).or({}); }
    if fs.rename(tmp, "{to}").isErr() {
        fs.remove(tmp).or({});
        return fs.writeBytes("{to}", fs.read("{from}").or(List<u8>())).isOk();
    }
    true
}

fn quoteArg(view str a) : str {
    if a == "" || a.contains(" ") || a.contains("\"") { return "\"{a.replace("\"", "\\\"")}\""; }
    "{a}"
}

fn cmdLine(view List<str> argv) : str { argv.map(a => quoteArg(a)).join(" ") }

// ---------------------------------------------------------------- loading

// findBic is the bic bimake runs: $BIMAKE_BIC, the bic beside this
// program (bic make is bic itself), else bic on PATH
fn findBic() : str {
    let env = os.env("BIMAKE_BIC") ?? "";
    if env != "" { return env; }
    let x = hostOS() == "windows" ? ".exe" : "";
    match os.exePath() {
        Ok(me) => {
            let dir = eval.dirOf(fpath.toSlash(me));
            let beside = "{dir}/bic{x}";
            if fs.exists(beside) { return beside; }
        },
        Err(_) => {},
    }
    let p = eval.findOnPath("bic", hostOS());
    p == "" ? "bic" : p
}

fn printDiags(view eval.Project p) {
    for d in p.diags { ew(d.text()); }
}

// load evaluates a configured build folder's project, with its cache
fn load(view str bin, ref eval.Project p, view Cli cli) : bool {
    var vals = Map<str, str>();
    var types = Map<str, str>();
    if !readCache(bin, ref vals, ref types) {
        ew("bimake: {bin} is not a configured build folder (no {CACHE_FILE}): configure it with bimake -S <source> -B {bin}");
        return false;
    }
    let src = vals.get("BIMAKE_HOME_DIRECTORY") ?? "";
    if src == "" {
        ew("bimake: {bin}/{CACHE_FILE} names no source folder (BIMAKE_HOME_DIRECTORY)");
        return false;
    }
    p = eval.evaluate(eval.Options { srcDir: src, binDir: bin, cache: vals, cacheTypes: types, defines: cli.defines, quiet: true });
    printDiags(p);
    if p.fatal || p.errors() > 0 {
        ew("-- Configuring incomplete, errors occurred!");
        return false;
    }
    // the cache keeps what this run learned (a new option's default)
    writeCache(p);
    true
}

fn newBuilder(view eval.Project p, view Cli cli) : Builder {
    var b = Builder { p: p };
    b.config = cli.config != "" ? cli.config : (p.cache.get("BIMAKE_BUILD_TYPE") ?? "Debug");
    if b.config == "" { b.config = "Debug"; }
    let bic = p.cache.get("BIMAKE_BIC") ?? "";
    b.bic = bic != "" && (fs.exists(bic) || !bic.contains("/")) ? bic : findBic();
    let sys = (p.cache.get("BIMAKE_SYSTEM_NAME") ?? "").toAsciiLower();
    b.goos = sys == "" ? hostOS() : sys == "darwin" || sys == "macos" ? "darwin" : sys == "windows" ? "windows" : "linux";
    b.arch = p.cache.get("BIMAKE_SYSTEM_PROCESSOR") ?? "";
    b.bicFlags = cli.bicFlags.clone();
    for f in eval.splitList(p.cache.get("BIMAKE_BIC_FLAGS") ?? "") { ref b.bicFlags.push(f); }
    b
}

// ---------------------------------------------------------------- configure

fn configure(view Cli cli) : int {
    var src = cli.src;
    var bin = cli.bin;
    if cli.path != "" {
        let p = absPath(cli.path);
        if fs.exists("{p}/{CACHE_FILE}") {
            if bin == "" { bin = p; }
        } else if fs.exists("{p}/{eval.LISTS_FILE}") {
            if src == "" { src = p; }
        } else {
            return die("{p} has neither a {eval.LISTS_FILE} nor a {CACHE_FILE}");
        }
    }
    if bin == "" { bin = src == "" ? "." : cwd(); }
    bin = absPath(bin);
    var vals = Map<str, str>();
    var types = Map<str, str>();
    if !cli.fresh { readCache(bin, ref vals, ref types); }
    if src == "" { src = vals.get("BIMAKE_HOME_DIRECTORY") ?? cwd(); }
    src = absPath(src);
    let had = vals.get("BIMAKE_HOME_DIRECTORY") ?? "";
    if had != "" && had != src {
        return die("{bin} was configured for {had}, not {src}: use another build folder, or --fresh");
    }
    if !fs.exists("{src}/{eval.LISTS_FILE}") {
        return die("{src} has no {eval.LISTS_FILE}");
    }
    for k, v in cli.defineTypes { ref types.set(k, v); }
    let t0 = core.nowNanos();
    var p = eval.evaluate(eval.Options { srcDir: src, binDir: bin, cache: vals, cacheTypes: types, defines: cli.defines, quiet: cli.quiet });
    printDiags(p);
    if p.fatal || p.errors() > 0 {
        ew("-- Configuring incomplete, errors occurred!");
        return 1;
    }
    ref p.cache.set("BIMAKE_HOME_DIRECTORY", p.srcRoot);
    ref p.cacheTypes.set("BIMAKE_HOME_DIRECTORY", "INTERNAL");
    if !p.cache.has("BIMAKE_BIC") {
        ref p.cache.set("BIMAKE_BIC", findBic());
        ref p.cacheTypes.set("BIMAKE_BIC", "FILEPATH");
        ref p.cacheDocs.set("BIMAKE_BIC", "the bic that builds the targets");
    }
    if !p.cache.has("BIMAKE_INSTALL_PREFIX") {
        let pre = hostOS() == "windows" ? "C:/Program Files/{p.name == "" ? "Project" : p.name}" : "/usr/local";
        ref p.cache.set("BIMAKE_INSTALL_PREFIX", pre);
        ref p.cacheTypes.set("BIMAKE_INSTALL_PREFIX", "PATH");
        ref p.cacheDocs.set("BIMAKE_INSTALL_PREFIX", "where bimake --install copies to");
    }
    say(cli, "-- Configuring done ({(core.nowNanos() - t0) / 1000000} ms)");
    if !writeCache(p) { return die("cannot write {bin}/{CACHE_FILE}"); }
    let b = newBuilder(p, cli);
    writeTargets(b);
    say(cli, "-- Build files have been written to: {bin}");
    0
}

// writeTargets writes bimake_targets.json beside the cache: each target's
// main file, output, import folders and flags, for editors and tools (as
// CMake's compile_commands.json is for C)
fn writeTargets(view Builder b) {
    fs.write("{b.p.binRoot}/{TARGETS_FILE}", targetsJSON(b)).or({});
}

fn targetsJSON(view Builder b) : str {
    var o = StrBuf.new();
    ref o.write("\{\"project\":{jesc(b.p.name)},\"version\":{jesc(b.p.version)},\"source\":{jesc(b.p.srcRoot)},\"build\":{jesc(b.p.binRoot)},\"config\":{jesc(b.config)},\"bic\":{jesc(b.bic)},\"targets\":[");
    for i, t in b.p.targets {
        if i > 0 { ref o.write(","); }
        var err = "";
        let pl = b.plan(i, ref err);
        ref o.write("\{\"name\":{jesc(t.name)},\"type\":{jesc(eval.kindName(t.kind))},\"main\":{jesc(t.main())},\"sources\":{jlist(t.sources)},\"source_dir\":{jesc(t.srcDir)},\"output\":{jesc(b.output(t))},\"includes\":{jlist(b.includes(i))},\"all\":{t.all},\"command\":{jlist(pl.argv)}\}");
    }
    ref o.write("],\"tests\":[");
    for i, t in b.p.tests {
        if i > 0 { ref o.write(","); }
        ref o.write("\{\"name\":{jesc(t.name)},\"command\":{jlist(t.command)}\}");
    }
    ref o.write("]\}\n");
    o.str()
}

// ---------------------------------------------------------------- build

// order lists the targets to build for the names asked (all: every one
// built by default), each after the ones it needs
fn order(view Builder b, view List<str> want, ref str err) : List<int> {
    var roots = List<int>();
    if want.len() == 0 || want.contains("all") {
        for i, t in b.p.targets { if t.all { ref roots.push(i); } }
    }
    for w in want {
        if w == "all" { continue; }
        let i = b.p.find(w);
        if i < 0 {
            err = "no target {w} (bimake --targets lists them)";
            return List<int>();
        }
        if !roots.contains(i) { ref roots.push(i); }
    }
    var out = List<int>();
    var state = List<int>();       // 0 new, 1 visiting, 2 done
    for _ in b.p.targets { ref state.push(0); }
    for r in roots {
        visit(b, r, ref state, ref out, ref err);
        if err != "" { return List<int>(); }
    }
    out
}

fn visit(view Builder b, int t, ref List<int> state, ref List<int> out, ref str err) {
    if state[t] == 2 { return; }
    if state[t] == 1 {
        err = "{b.p.targets[t].name} needs itself: its links or add_dependencies make a cycle";
        return;
    }
    state[t] = 1;
    var e = "";
    let pl = b.plan(t, ref e);
    for d in pl.deps {
        visit(b, d, ref state, ref out, ref err);
        if err != "" { return; }
    }
    state[t] = 2;
    ref out.push(t);
}

struct Job {
    int plan = 0;
    process.Child? child = null;
}

fn upToDate(view Plan pl, view Builder b, view List<Plan> all) : bool {
    let stampText = fs.readText(pl.stamp).or("");
    if stampText != cmdLine(pl.argv) { return false; }
    let built = pl.output != "" ? mtime(pl.output) : mtime(pl.stamp);
    if built < 0 { return false; }
    var inputs = pl.inputs.clone();
    ref inputs.append(b.p.listFiles);
    ref inputs.push(b.bic);
    if newest(inputs, b.p.binRoot) > built { return false; }
    // and nothing it needs was built after it
    for d in pl.deps {
        for q in all {
            if q.target == d {
                let t = q.output != "" ? mtime(q.output) : mtime(q.stamp);
                if t > built { return false; }
            }
        }
    }
    true
}

fn finish(view Plan pl) : bool {
    fs.makeDirAll(eval.dirOf(pl.stamp)).or({});
    fs.write(pl.stamp, cmdLine(pl.argv)).or({});
    for c in pl.copies {
        let to = "{eval.dirOf(pl.output)}/{fpath.base(c)}";
        if !copyFile(c, to, true) {
            ew("bimake: cannot copy {c} to {to}");
            return false;
        }
    }
    true
}

fn build(ref Builder b, view Cli cli) : int {
    var err = "";
    let todo = order(b, cli.targets, ref err);
    if err != "" { return die(err); }
    var plans = List<Plan>();
    for t in todo {
        var e = "";
        let pl = b.plan(t, ref e);
        if e != "" {
            ew(e);
            return 1;
        }
        ref plans.push(pl);
    }
    if cli.cleanFirst {
        for pl in plans {
            if pl.output != "" { fs.remove(pl.output).or({}); }
            if pl.stamp != "" { fs.remove(pl.stamp).or({}); }
        }
    }
    let n = plans.len();
    var done = List<bool>();
    var started = List<bool>();
    for _ in plans { ref done.push(false); ref started.push(false); }
    var running = List<Job>();
    var finished = 0;
    var failed = false;
    let jobs = max(cli.jobs, 1);
    let t0 = core.nowNanos();
    while finished < n {
        // start what is ready
        var k = 0;
        while k < n && running.len() < jobs && !failed {
            if !started[k] && depsDone(plans, k, done) {
                started[k] = true;
                let pl = plans[k];
                let t = b.p.targets[pl.target];
                if pl.argv.len() == 0 {
                    // an interface library: nothing to build
                    done[k] = true;
                    finished += 1;
                    say(cli, "[{(finished * 100) / n:>3}%] Built target {t.name}");
                    k = 0;
                    continue;
                }
                if upToDate(pl, b, plans) {
                    done[k] = true;
                    finished += 1;
                    say(cli, "[{(finished * 100) / n:>3}%] Built target {t.name} (up to date)");
                    k = 0;
                    continue;
                }
                let what = t.kind == .Executable ? "executable" : t.kind == .Static ? "module library" : "shared library";
                let verb = t.builds() ? "Building" : "Checking";
                say(cli, "[{(finished * 100) / n:>3}%] {verb} Bismuth {what} {t.name}");
                if cli.verbose { say(cli, cmdLine(pl.argv)); }
                core.flushStdout();
                if pl.output != "" { fs.makeDirAll(eval.dirOf(pl.output)).or({}); }
                match process.start(pl.argv, process.Options { cwd: t.srcDir }) {
                    Ok(ch) => { ref running.push(Job { plan: k, child: ch }); },
                    Err(e) => {
                        ew("bimake: cannot run {b.bic}: {e} (put bic on PATH, or set BIMAKE_BIC)");
                        failed = true;
                    },
                }
            }
            k += 1;
        }
        if running.len() == 0 {
            if failed { break; }
            if finished < n {
                // nothing runs and nothing can start: a dependency failed
                break;
            }
            continue;
        }
        // wait for one to end
        var ended = -1;
        var code = 0;
        if running.len() == 1 || jobs == 1 {
            let c = running[0].child;
            if c != null {
                match c.wait() {
                    Ok(es) => { code = es.code ?? 255; },
                    Err(_) => { code = 255; },
                }
            }
            ended = 0;
        } else {
            while ended < 0 {
                for ji, j in running {
                    let c = j.child;
                    if c == null { continue; }
                    match c.tryWait() {
                        Ok(es) => {
                            if es != null {
                                code = es.code ?? 255;
                                ended = ji;
                                break;
                            }
                        },
                        Err(_) => {
                            code = 255;
                            ended = ji;
                            break;
                        },
                    }
                }
                if ended < 0 { sleep(10.ms); }
            }
        }
        let pk = running[ended].plan;
        ref running.remove(ended);
        let pl = plans[pk];
        let t = b.p.targets[pl.target];
        if code != 0 {
            ew("bimake: {t.name} failed (bic exited with {code})");
            failed = true;
            continue;
        }
        if !finish(pl) {
            failed = true;
            continue;
        }
        done[pk] = true;
        finished += 1;
        let pct = (finished * 100) / max(n, 1);
        say(cli, "[{pct:>3}%] Built target {t.name}");
    }
    if failed || finished < n {
        ew("bimake: the build stopped: {n - finished} of {n} targets not built");
        return 1;
    }
    let ms = (core.nowNanos() - t0) / 1000000;
    if n == 0 { say(cli, "bimake: no targets to build"); } else if cli.verbose { say(cli, "-- Build done ({ms} ms, {b.config})"); }
    0
}

fn depsDone(view List<Plan> plans, int k, view List<bool> done) : bool {
    for d in plans[k].deps {
        for i, q in plans {
            if q.target == d && !done[i] { return false; }
        }
    }
    true
}

fn clean(view Builder b, view Cli cli) : int {
    var removed = 0;
    for i, t in b.p.targets {
        var e = "";
        let pl = b.plan(i, ref e);
        if pl.output != "" && fs.exists(pl.output) {
            fs.remove(pl.output).or({});
            removed += 1;
            // bic's debug files beside Windows executables
            let pdb = pl.output.endsWith(".exe") || pl.output.endsWith(".dll") ? "{pl.output.sub(0, pl.output.len() - 4)}.pdb" : "";
            if pdb != "" { fs.remove(pdb).or({}); }
        }
        if pl.stamp != "" { fs.remove(pl.stamp).or({}); }
        for c in pl.copies { fs.remove("{eval.dirOf(pl.output)}/{fpath.base(c)}").or({}); }
    }
    say(cli, "-- Cleaned {removed} file(s)");
    0
}

// ---------------------------------------------------------------- install

fn install(view Builder b, view Cli cli) : int {
    var prefix = cli.prefix != "" ? absPath(cli.prefix) : (b.p.cache.get("BIMAKE_INSTALL_PREFIX") ?? "/usr/local");
    prefix = eval.norm(prefix);
    say(cli, "-- Install configuration: \"{b.config}\"");
    var bad = false;
    for ins in b.p.installs {
        if ins.what == "TARGETS" {
            for name in ins.items {
                let i = b.p.find(name);
                if i < 0 { continue; }
                let t = b.p.targets[i];
                let out = b.output(t);
                if out == "" { continue; }
                if !fs.exists(out) {
                    ew("bimake: {name} is not built ({out}): bimake --build {b.p.binRoot} first");
                    bad = true;
                    continue;
                }
                let lib = t.kind != .Executable && b.goos != "windows";
                let to = "{eval.absUnder(prefix, lib ? ins.libDest : ins.dest)}/{fpath.base(out)}";
                say(cli, "-- Installing: {to}");
                if !copyFile(out, to, true) { ew("bimake: cannot write {to}"); bad = true; }
            }
        } else if ins.what == "FILES" || ins.what == "PROGRAMS" {
            for f in ins.items {
                let to = "{eval.absUnder(prefix, ins.dest)}/{fpath.base(f)}";
                say(cli, "-- Installing: {to}");
                if !copyFile(f, to, ins.what == "PROGRAMS") { ew("bimake: cannot copy {f} to {to}"); bad = true; }
            }
        } else {
            for d0 in ins.items {
                // dir/ copies what is in it, dir the folder itself, as CMake does
                let contents = d0.endsWith("/");
                let d = eval.norm(d0);
                let to = contents ? eval.absUnder(prefix, ins.dest) : "{eval.absUnder(prefix, ins.dest)}/{fpath.base(d)}";
                if !copyTree(d, to) { bad = true; }
            }
        }
    }
    bad ? 1 : 0
}

fn copyTree(view str from, view str to) : bool {
    let names = fs.listDir("{from}");
    if names.isErr() {
        ew("bimake: cannot read {from}");
        return false;
    }
    fs.makeDirAll("{to}").or({});
    var ok = true;
    for n in names.or(List<str>()) {
        if n == "." || n == ".." { continue; }
        let a = "{from}/{n}";
        let z = "{to}/{n}";
        if fs.isDirPath(a) {
            if !copyTree(a, z) { ok = false; }
        } else {
            print("-- Installing: {z}");
            if !copyFile(a, z, false) { ew("bimake: cannot copy {a}"); ok = false; }
        }
    }
    ok
}

// ---------------------------------------------------------------- test

fn test(ref Builder b, view Cli cli) : int {
    var tests = List<eval.Test>();
    for t in b.p.tests {
        if cli.filter == "" || t.name.contains(cli.filter) { ref tests.push(t); }
    }
    if tests.len() == 0 {
        say(cli, "No tests were found!!!");
        return 0;
    }
    var failed = List<str>();
    for i, t in tests {
        var argv = t.command.clone();
        let ti = b.p.find(argv[0]);
        if ti >= 0 { argv[0] = b.output(b.p.targets[ti]); }
        let t0 = core.nowNanos();
        var ok = false;
        var out = "";
        fs.makeDirAll(t.workDir).or({});
        if cli.verbose {
            match process.start(argv, process.Options { cwd: t.workDir }) {
                Ok(ch) => {
                    match ch.wait() {
                        Ok(es) => { ok = es.success(); },
                        Err(_) => {},
                    }
                },
                Err(e) => { out = "cannot run {argv[0]}: {e}"; },
            }
        } else {
            match process.run(argv, process.Options { cwd: t.workDir, stdout: .pipe, stderr: .pipe }) {
                Ok(o) => {
                    ok = o.status.success();
                    out = "{o.stdout}{o.stderr}";
                },
                Err(e) => { out = "cannot run {argv[0]}: {e}"; },
            }
        }
        let secs = f64(core.nowNanos() - t0) / 1e9;
        let label = "{i + 1}/{tests.len()} Test #{i + 1}: {t.name} ";
        let dots = ".".repeat(max(3, 44 - label.len()));
        say(cli, "{label}{dots}{ok ? "   Passed" : "***Failed"}  {secs:.2} sec");
        if !ok {
            ref failed.push(t.name);
            if out != "" { printRaw(out.endsWith("\n") ? out : "{out}\n"); }
        }
    }
    let pass = tests.len() - failed.len();
    say(cli, "\n{(pass * 100) / tests.len()}% tests passed, {failed.len()} tests failed out of {tests.len()}");
    if failed.len() > 0 {
        say(cli, "\nThe following tests FAILED:");
        for f in failed { say(cli, "\t{f} (Failed)"); }
        return 8;
    }
    0
}

// ---------------------------------------------------------------- targets

fn listTargets(view Builder b, bool json) : int {
    if json {
        printRaw(targetsJSON(b));
        return 0;
    }
    for i, t in b.p.targets {
        let out = b.output(t);
        print("{t.name}  {eval.kindName(t.kind)}{t.all ? "" : " (not in all)"}  {t.main()}{out == "" ? "" : " -> {out}"}");
    }
    for t in b.p.tests { print("test {t.name}: {cmdLine(t.command)}"); }
    0
}

// ---------------------------------------------------------------- the command line

fn parseCli(view List<str> args, ref Cli cli, ref str err) {
    var i = 0;
    var modeSet = false;
    while i < args.len() {
        let a = args[i];
        let next = i + 1 < args.len() ? args[i + 1] : "";
        let has = i + 1 < args.len();
        if a == "--" {
            for k in (i + 1)..args.len() { ref cli.bicFlags.push(args[k]); }
            break;
        }
        if a == "--build" || a == "--install" || a == "--test" || a == "--targets" {
            if !has { err = "{a} needs a build folder"; return; }
            cli.mode = a.sub(2, a.len());
            cli.bin = next;
            modeSet = true;
            i += 2;
            continue;
        }
        if a == "-S" || a == "-B" || a == "--target" || a == "-t" || a == "--config" || a == "--prefix" || a == "-R" || a == "--parallel" || a == "-G" || a == "--preset" {
            if !has { err = "{a} needs a value"; return; }
            if a == "-S" { cli.src = next; }
            else if a == "-B" { cli.bin = next; }
            else if a == "--target" || a == "-t" { for x in next.split(",") { ref cli.targets.push(x); } }
            else if a == "--config" { cli.config = next; }
            else if a == "--prefix" { cli.prefix = next; }
            else if a == "-R" { cli.filter = next; }
            else if a == "--parallel" { cli.jobs = next.parseInt().or(1); }
            else if a == "--preset" { err = "bimake has no presets; give -S and -B"; return; }
            i += 2;
            continue;
        }
        if a.startsWith("-S") && a.len() > 2 { cli.src = a.sub(2, a.len()); i += 1; continue; }
        if a.startsWith("-B") && a.len() > 2 { cli.bin = a.sub(2, a.len()); i += 1; continue; }
        if a == "-D" || (a.startsWith("-D") && a.len() > 2) {
            var d = a.sub(2, a.len());
            if d == "" {
                if !has { err = "-D needs NAME=VALUE"; return; }
                d = next;
                i += 1;
            }
            let eq = d.find("=");
            if eq == null { err = "-D {d}: give NAME=VALUE"; return; }
            var name = d.sub(0, eq);
            let colon = name.find(":");
            if colon != null {
                ref cli.defineTypes.set(name.sub(0, colon), name.sub(colon + 1, name.len()));
                name = name.sub(0, colon);
            }
            if name.startsWith("CMAKE_") { name = "BIMAKE_{name.sub(6, name.len())}"; }
            ref cli.defines.set(name, d.sub(eq + 1, d.len()));
            i += 1;
            continue;
        }
        if a == "-j" || a.startsWith("-j") {
            if a.len() > 2 { cli.jobs = a.sub(2, a.len()).parseInt().or(1); }
            else if has && next.parseInt().isOk() { cli.jobs = next.parseInt().or(1); i += 1; }
            else { cli.jobs = os.cpuCount(); }
            i += 1;
            continue;
        }
        if a == "--clean-first" { cli.cleanFirst = true; i += 1; continue; }
        if a == "-v" || a == "--verbose" || a == "-V" { cli.verbose = true; i += 1; continue; }
        if a == "--fresh" { cli.fresh = true; i += 1; continue; }
        if a == "--json" { cli.json = true; i += 1; continue; }
        if a == "--quiet" || a == "-q" { cli.quiet = true; i += 1; continue; }
        if a == "-h" || a == "--help" || a == "help" { cli.mode = "help"; return; }
        if a == "--version" || a == "version" { cli.mode = "version"; return; }
        if a.startsWith("-") { err = "unknown flag {a} (bimake --help)"; return; }
        if cli.mode == "build" || cli.mode == "test" {
            // bimake --build build all: the targets
            ref cli.targets.push(a);
        } else {
            cli.path = a;
        }
        i += 1;
    }
    if !modeSet && args.len() == 0 { cli.mode = "auto"; }
}

// bimakeMain is the bimake command, with args after the program's name.
fn bimakeMain(view List<str> args) : int {
    var cli = Cli {};
    var err = "";
    parseCli(args, ref cli, ref err);
    if err != "" {
        ew("bimake: {err}");
        return 2;
    }
    if cli.mode == "help" {
        printRaw(USAGE);
        return 0;
    }
    if cli.mode == "version" {
        print("bimake version {eval.VERSION}");
        return 0;
    }
    if cli.mode == "auto" {
        // bimake in a project folder: configure ./build (once) and build it
        if !fs.exists(eval.LISTS_FILE) {
            ew("bimake: no {eval.LISTS_FILE} here; give a source folder (bimake -S src -B build), or --help");
            return 2;
        }
        var c = Cli { src: ".", bin: "build", jobs: cli.jobs };
        if !fs.exists("build/{CACHE_FILE}") {
            let rc = configure(c);
            if rc != 0 { return rc; }
        }
        c.mode = "build";
        c.bin = "build";
        return runBuildMode(c);
    }
    if cli.mode == "configure" { return configure(cli); }
    runBuildMode(cli)
}

fn runBuildMode(view Cli cli) : int {
    var bin = absPath(cli.bin);
    // --targets on a source folder evaluates it without a build folder
    if cli.mode == "targets" && !fs.exists("{bin}/{CACHE_FILE}") && fs.exists("{bin}/{eval.LISTS_FILE}") {
        let p = eval.evaluate(eval.Options { srcDir: bin, binDir: "{bin}/build", defines: cli.defines, quiet: true });
        printDiags(p);
        if p.fatal { return 1; }
        return listTargets(newBuilder(p, cli), cli.json);
    }
    var p = eval.Project {};
    if !load(bin, ref p, cli) { return 1; }
    var b = newBuilder(p, cli);
    writeTargets(b);
    if cli.mode == "targets" { return listTargets(b, cli.json); }
    if cli.mode == "install" { return install(b, cli); }
    if cli.mode == "test" {
        let rc = build(ref b, cli);
        if rc != 0 { return rc; }
        return test(ref b, cli);
    }
    if cli.targets.contains("clean") {
        clean(b, cli);
        var rest = List<str>();
        for t in cli.targets { if t != "clean" { ref rest.push(t); } }
        if rest.len() == 0 { return 0; }
        var c2 = cli;
        c2.targets = rest;
        return build(ref b, c2);
    }
    build(ref b, cli)
}
