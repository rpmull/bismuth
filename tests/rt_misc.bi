// rt_misc: arenas (tests/arena_test.go), the allocator options, SQLite
// without its library (sqlite_test.go), TLS over loopback (tls_test.go),
// QUIC against aioquic, D-Bus through a private dbus-daemon and X11
// capture and input on Xvfb.

import std.os;
import std.io.fs;
import rt;
import rt_bin;

// ---------------------------------------------------------------- arenas

// An ArenaSlice used after its arena's reset() or free() panics instead of
// reading reused or freed memory; --unchecked builds leave the check out.
const ARENA_STALE = r"struct Particle { vec3 pos; f32 life; }
fn main() {
    let frame = Arena(1.kb);
    defer frame.free();
    var old = frame.alloc<Particle>(1);
    old[0].life = 1.0;
    print(`before {old[0].life}`);
    frame.%s();
    var fresh = frame.alloc<Particle>(1);
    fresh[0].life = 42.0;
    print(`{old[0].life}`);
}
";

// after free(): the check reads the arena's bookkeeping, which free()
// keeps, so it panics before touching the freed block
const ARENA_FREED = r"fn main() {
    let a = Arena(256);
    var xs = a.alloc<int>(4);
    xs[1] = 7;
    a.free();
    print(`{xs[1]}`);
}
";

// alloc after free() is refused too
const ARENA_ALLOC_FREED = r"fn main() {
    let a = Arena(256);
    a.free();
    var xs = a.alloc<int>(4);
    print(`{xs.len()}`);
}
";

fn src(str s) : str { s.replace("`", "\"") }

fn testArenaSliceStale(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    let ops = ["reset", "reset", "reset", "reset"];
    let flags = ["", "-O0", "--interp", "--unchecked"];
    let wantErr = [true, true, true, false];
    let wants = ["panic: arena slice used after reset/free", "panic: arena slice used after reset/free",
        "arena slice used after reset/free", "before 1.0\n42.0\n"];
    for i in 0..4 {
        let f = "{dir}/stale.bi";
        if !rt.writeText(ref t, f, src(ARENA_STALE).replace("%s", ops[i])) { return; }
        var fl = List<str>();
        if flags[i] != "" { ref fl.push(flags[i]); }
        let r = rt.bicRun(c, dir, fl, f, [], []);
        if !r.started {
            ref t.fatal(r.err);
            return;
        }
        if (r.code != 0) != wantErr[i] || !r.out.contains(wants[i]) {
            ref t.errorf("{ops[i]} [{flags[i]}]: err={r.code == 0 ? "<nil>" : r.status()}, output:\n{r.out}\nwant {rt.quote(wants[i])}");
        }
    }
    let f = "{dir}/freed.bi";
    if !rt.writeText(ref t, f, src(ARENA_FREED)) { return; }
    let r = rt.bicRun(c, dir, [], f, [], []);
    if r.code == 0 || !r.out.contains("panic: arena slice used after reset/free") {
        ref t.errorf("use after free: err={r.status()}, output:\n{r.out}");
    }
    if !rt.writeText(ref t, f, src(ARENA_ALLOC_FREED)) { return; }
    let r2 = rt.bicRun(c, dir, [], f, [], []);
    if r2.code == 0 || !r2.out.contains("panic: arena: alloc after free()") {
        ref t.errorf("alloc after free: err={r2.status()}, output:\n{r2.out}");
    }
}

// ---------------------------------------------------------------- no main

// A file with no fn main is reported, not a backend panic, by build and
// run (natively and interpreted).
// testRunArgs: bic run passes what follows the file to the program, both
// natively and in the interpreter (which once gave main no argv at all).
fn testRunArgs(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    let f = "{dir}/args.bi";
    let src = "import std.os;\nfn main() \{ let a = os.args(); print(\"\{a.len()\} \{a[1]\} \{a[2]\}\"); \}\n";
    if !rt.writeText(ref t, f, src) { return; }
    for interp in [false, true] {
        var a = List<str>();
        ref a.push(c.bic);
        ref a.push("run");
        if interp { ref a.push("--interp"); }
        for x in [f, "one", "two words"] { ref a.push(x); }
        let r = rt.combined(rt.cmd(a));
        if !r.started {
            ref t.fatal(r.err);
            return;
        }
        if r.code != 0 || r.out != "3 one two words\n" {
            ref t.errorf("interp {interp}: {r.status()}, output:\n{r.out}");
        }
    }
}

// testSourcesFormatted fails when a checked-in .bi file's layout differs
// from what bic fmt writes (#674).
fn testSourcesFormatted(ref rt.Ctx c, ref rt.T t) {
    var cm = rt.cmd([c.bic, "fmt", "-l", "std", "tests", "examples", "samples", "compiler", "tools", "wiki", "bench"]);
    cm.dir = c.root;
    let r = rt.combined(cm);
    if !r.started {
        ref t.fatal(r.err);
        return;
    }
    if r.code != 0 || r.out != "" {
        ref t.errorf("{r.status()}; run bic fmt -w on:\n{r.out}");
    }
}

fn testNoMain(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    let srcs = ["", r"fn helper() {}", r"struct main { int x; }"];
    for i in 0..3 {
        let f = "{dir}/nomain{i}.bi";
        if !rt.writeText(ref t, f, srcs[i]) { return; }
        for mode in 0..3 {
            var a = List<str>();
            ref a.push(c.bic);
            if mode == 0 {
                for x in ["build", "-o", "{dir}/nomain{i}"] { ref a.push(x); }
            } else {
                ref a.push("run");
                if mode == 2 { ref a.push("--interp"); }
            }
            ref a.push(f);
            let r = rt.combined(rt.cmd(a));
            if !r.started {
                ref t.fatal(r.err);
                return;
            }
            if r.code != 1 || !r.out.contains("nomain{i}.bi:1:1: error: no fn main") || r.out.contains("panic") {
                ref t.errorf("{a[1]} {rt.quote(srcs[i])}: {r.status()}, output:\n{r.out}");
            }
        }
    }
}

// ---------------------------------------------------------------- libraries

// testLibrary builds tests/library/mylib.bi as a shared library
// (--library: libNAME.so, NAME.dll), which imports a module from an -I
// directory, and runs host.bi, which loads it and calls its export.
fn testLibrary(ref rt.Ctx c, ref rt.T t) {
    if c.goos == "darwin" {
        ref t.skip("--library writes no .dylib yet");
        return;
    }
    let dir = rt.tempDir(ref c);
    let src = "{c.tests}/library";
    let lib = if c.goos == "windows" { "{dir}/mylib.dll" } else { "{dir}/libmylib.so" };
    let b = rt.combined(rt.cmd([c.bic, "build", "--library", "-I", "{src}/sdk", "-o", lib, "{src}/mylib.bi"]));
    if !b.ok() {
        ref t.fatal("build --library: {b.status()}\n{b.out}");
        return;
    }
    let r = rt.combined(rt.cmd([c.bic, "run", "{src}/host.bi", lib]));
    if !r.ok() || r.out.trim() != "42 10" {
        ref t.errorf("host: {r.status()}, output:\n{r.out}");
    }
    // a library is loaded, not run
    let run = rt.combined(rt.cmd([c.bic, "run", "--library", "-I", "{src}/sdk", "{src}/mylib.bi"]));
    if run.code == 0 || !run.out.contains("--library") {
        ref t.errorf("run --library: {run.status()}, output:\n{run.out}");
    }
}

// A library's panic, forwarded to its host (core.panicForward), is caught
// by the host's core.panicTrap from deep inside the library; without a
// trap it still ends the host with the message.
fn testPanicForward(ref rt.Ctx c, ref rt.T t) {
    if c.goos == "darwin" {
        ref t.skip("--library writes no .dylib yet");
        return;
    }
    let dir = rt.tempDir(ref c);
    let src = "{c.tests}/library";
    let lib = if c.goos == "windows" { "{dir}/panicky.dll" } else { "{dir}/libpanicky.so" };
    let b = rt.combined(rt.cmd([c.bic, "build", "--library", "-o", lib, "{src}/panicky.bi"]));
    if !b.ok() {
        ref t.fatal("build --library: {b.status()}\n{b.out}");
        return;
    }
    let r = rt.combined(rt.cmd([c.bic, "run", "{src}/panichost.bi", lib]));
    let want = "library: index 4 out of range for length 2; 22\n1000\npanic: library: index 3 out of range for length 2";
    if r.ok() || r.out.trim() != want {
        ref t.errorf("host: {r.status()}, output:\n{r.out}");
    }
}

// ---------------------------------------------------------------- allocators

const ALLOC_PROG = r"fn main() {
    var xs = List<str>();
    for i in 0..1000 { ref xs.push(`item {i}`); }
    print(`{count(xs)}`);
}

fn count(List<str> xs) : int {
    var n = 0;
    for x in xs { n += x.len; }
    n
}
";

// The job pool's workers allocate, the main thread frees what they made
// and allocates more, round after round: the main thread's new segments
// give back the idle workers' emptied pages, and the blocks still out
// keep their contents.
const ALLOC_XFREE = r"fn main() {
    var kept = List<str>();
    var total = 0;
    for round in 0..6 {
        var work = List<List<str>>();
        for i in 0..32 { ref work.push(List<str>()); }
        parallel for l in ref work {
            for k in 0..4000 { ref l.push(`worker {k} of a list made on a pool thread`); }
        }
        // one block of each list stays out
        ref kept.push(work[round % 32][round]);
        work = List<List<str>>();
        var mine = List<str>();
        for k in 0..60000 { ref mine.push(`main {k} of a list made on the main thread`); }
        for s in mine { total += s.len; }
    }
    for s in kept { total += s.len; }
    print(`{kept.len()} {total} {kept[5]}`);
}
";

const ALLOC_OWN = r"@allocator
struct Counting {
    fn alloc(int size) : *u8 unsafe {
        count(0);
        cMalloc(size)
    }
    fn allocZeroed(int size) : *u8 unsafe {
        count(0);
        cCalloc(1, size)
    }
    fn realloc(*u8 p, int size) : *u8 unsafe {
        if mem.isNull(p) { count(0); }
        cRealloc(p, size)
    }
    fn free(*u8 p) unsafe {
        if !mem.isNull(p) { count(1); }
        cFree(p);
    }
}

struct Node { int v; }

fn counts() : *int unsafe { mem.cast<int>(core.static<[2]int>(`test.counts`)) }
fn count(int i) unsafe { core.atomicAdd(mem.offset(counts(), i), 1); }

fn work() : int {
    var m = Map<str, List<int>>();
    var total = 0;
    for i in 0..200 {
        var l = List<int>();
        for k in 0..i % 7 { ref l.push(k); }
        let key = `key-{i}`;
        ref m.set(key, l);
        let n = new Node { v: i };
        let f = (int x) => x + n.v;
        total += f(1);
    }
    for k, v in m { total += k.len + v.len; }
    total
}

fn main() {
    let a0 = unsafe { counts()[0] };
    let f0 = unsafe { counts()[1] };
    let n = work();
    let a = unsafe { counts()[0] } - a0;
    let fr = unsafe { counts()[1] } - f0;
    print(`{n} {a > 400} {a - fr}`);
}
";

// --allocator=bismuth sends every allocation to BismuthAllocator (and the
// C library's malloc is not imported at all), --allocator=c and no flag
// to the C library; --interp runs with the C library's heap; the flag and
// an @allocator struct together are an error, as is another allocator.
fn testAllocatorOption(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    let f = "{dir}/alloc.bi";
    if !rt.writeText(ref t, f, src(ALLOC_PROG)) { return; }
    let bi = rt.combined(rt.cmd([c.bic, "ir", "-O0", "--allocator=bismuth", f]));
    if !bi.ok() || !bi.out.contains("BismuthAllocator.alloc") || !bi.out.contains("BismuthAllocator.free") || bi.out.contains("import func @malloc(") ||
        bi.out.contains("import func @free(") {
        ref t.errorf("--allocator=bismuth: the IR should call BismuthAllocator and import no malloc or free ({bi.status()})");
    }
    for fl in ["", "--allocator=c"] {
        var List<str> argv = [c.bic, "ir", "-O0"];
        if fl != "" { ref argv.push(fl); }
        ref argv.push(f);
        let r = rt.combined(rt.cmd(argv));
        if !r.ok() || !r.out.contains("import func @malloc(") || r.out.contains("BismuthAllocator") {
            ref t.errorf("[{fl}]: the IR should call the C library's malloc ({r.status()})");
        }
    }
    for fl in ["--allocator=bismuth", "-O0 --allocator=bismuth", "--interp --allocator=bismuth"] {
        if c.interp && !fl.contains("--interp") { continue; }
        let r = rt.bicRun(c, dir, fl.split(" "), f, [], []);
        if !r.ok() || r.out != "7890\n" { ref t.errorf("[{fl}]: {r.status()}\n{r.out}"); }
    }
    let xf = "{dir}/xfree.bi";
    if !rt.writeText(ref t, xf, src(ALLOC_XFREE)) { return; }
    if !c.interp {
        let r = rt.bicRun(c, dir, ["--allocator=bismuth"], xf, [], []);
        if !r.ok() || r.out != "6 15773580 worker 5 of a list made on a pool thread\n" { ref t.errorf("cross-thread frees with --allocator=bismuth: {r.status()}\n{r.out}"); }
    }
    let own = "{dir}/own.bi";
    if !rt.writeText(ref t, own, src(ALLOC_OWN)) { return; }
    let r = rt.bicRun(c, dir, [], own, [], []);
    if !r.ok() || r.out != "21984 true 0\n" { ref t.errorf("@allocator: {r.status()}\n{r.out}"); }
    let both = rt.bicRun(c, dir, ["--allocator=bismuth"], own, [], []);
    if both.code == 0 || !both.out.contains("both pick the allocator") { ref t.errorf("@allocator with --allocator=bismuth: {both.status()}\n{both.out}"); }
    let bad = rt.bicRun(c, dir, ["--allocator=jemalloc"], f, [], []);
    if bad.code == 0 || !bad.out.contains("invalid value \"jemalloc\" for flag -allocator") { ref t.errorf("--allocator=jemalloc: {bad.status()}\n{bad.out}"); }
}

// ---------------------------------------------------------------- sqlite

// std.db.sqlite without a SQLite library: sqlite/nolib.bi runs with
// BISMUTH_LIBSQLITE naming a missing file, so opening must fail cleanly.
// The programs in run/ use the system's SQLite on every OS.
fn testSqliteNoLib(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code (dlopen)");
        return;
    }
    let r = rt.bicRun(c, "{c.tests}/sqlite", [], "nolib.bi", [], ["BISMUTH_LIBSQLITE=/nonexistent/libsqlite3.so"]);
    if !r.ok() {
        ref t.fatal("nolib.bi: {r.status()}\n{r.out}");
        return;
    }
    let want = rt.readText("{c.tests}/sqlite/nolib.out") ?? "";
    if r.out != want { ref t.errorf("output mismatch\n--- got\n{r.out}--- want\n{want}"); }
}

// The program builds for every target, as the ones in run/ do.
fn testSqliteCrossBuilds(ref rt.Ctx c, ref rt.T t) {
    let f = "{c.tests}/sqlite/nolib.bi";
    for target in ["windows", "darwin"] {
        if rt.crossBuild(ref c, ref t, f, target) == null { return; }
    }
    rt.crossBuild(ref c, ref t, f, "linux", "arm64");
}

// The SQLite bic builds from third_party/sqlite (with the machine's C
// compiler) and links into programs that call sqlite.useBundled: the
// programs in run/ pass with it in place of the system's library, which
// BISMUTH_LIBSQLITE hides, and the executables import no libsqlite3.
fn testSqliteBundled(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code");
        return;
    }
    if c.goos != "linux" && c.goos != "darwin" {
        ref t.skip("bundled C libraries are linked into Linux and macOS executables only so far");
        return;
    }
    let cc = os.env("CC") ?? "";
    if rt.lookPath(cc != "" ? cc : "cc") == null {
        ref t.skip("no C compiler");
        return;
    }
    var env = List<str>();
    ref env.push("BISMUTH_LIBSQLITE=/nonexistent/libsqlite3.so");
    let dir = rt.tempDir(ref c);
    let exe = "{dir}/bundled";
    if !rt.build(c, ref t, [], "{c.tests}/sqlite/bundled.bi", exe) { return; }
    checkBundled(ref t, exe, dir, env, "{c.tests}/sqlite/bundled.out");
    for name in ["sqlite_basics", "sqlite_tx", "wiki_sqlite"] {
        let src = rt.readText("{c.tests}/run/{name}.bi") ?? "";
        // sqlite.useBundled() first thing in main
        let at = src.find("fn main()") ?? -1;
        let brace = at < 0 ? -1 : (src.sub(at, src.len()).find("\{\n") ?? -1);
        if brace < 0 {
            ref t.errorf("run/{name}.bi: no main");
            continue;
        }
        let cut = at + brace + 2;
        let prog = "{src.sub(0, cut)}    sqlite.useBundled();\n{src.sub(cut, src.len())}";
        let file = "{dir}/{name}.bi";
        if !rt.writeText(ref t, file, prog) { return; }
        let out = "{dir}/{name}";
        if !rt.build(c, ref t, [], file, out) { return; }
        checkBundled(ref t, out, dir, env, "{c.tests}/run/{name}.out");
    }
}

fn checkBundled(ref rt.T t, str exe, str dir, view List<str> env, str want) {
    var cm = rt.cmd([exe]);
    cm.dir = dir;
    cm.env = env.clone();
    let r = rt.combined(cm);
    let w = rt.readText(want) ?? "";
    if !r.ok() || r.out != w { ref t.errorf("{exe}: {r.status()}\n--- got\n{r.out}--- want\n{w}"); }
    let img = rt.readBytes(exe) ?? List<u8>();
    if img.len() >= 4 && rt_bin.le32(img, 0) == 0xfeedfacf {
        // macOS: libSystem only, and no sqlite3_ function left to bind
        let mf = rt_bin.parseMacho(img);
        if mf.err != "" {
            ref t.errorf("{exe}: {mf.err}");
            return;
        }
        for l in mf.libs {
            if l.contains("sqlite") { ref t.errorf("{exe} needs {l}"); }
        }
        for u in mf.undef {
            if u.startsWith("_sqlite3_") { ref t.errorf("{exe} imports {u}"); }
        }
        return;
    }
    let ef = rt_bin.parseElf(img);
    if ef.err != "" {
        ref t.errorf("{exe}: {ef.err}");
        return;
    }
    for l in rt_bin.elfDyn(img, ef, rt_bin.DT_NEEDED) {
        if l.contains("sqlite") { ref t.errorf("{exe} needs {l}"); }
    }
}

// ---------------------------------------------------------------- TLS

// TLS over loopback. The certificates are made at test time with the
// openssl command (std.net.tls itself loads no library, so this also
// checks that certificates OpenSSL makes parse and verify): a CA and a
// server certificate for localhost and 127.0.0.1 signed by it.
// tls/loopback.bi then runs a TLS echo server, https and wss with them.
// tls/nolib.bi runs with BISMUTH_LIBSSL naming a missing library, which
// TLS must not need. tls/interop.bi talks to `openssl s_server` and
// `openssl s_client` when the command exists (it prints "skip: ..."
// without it).
fn testTLS(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code (threads and sockets)");
        return;
    }
    let maybe = rt.sub(ref c, t, "loopback");
    if maybe != null {
        var s = maybe;
        loopback(ref c, ref s);
        rt.endSub(ref c, ref t, ref s);
    }
    let maybe3 = rt.sub(ref c, t, "interop");
    if maybe3 != null {
        var s = maybe3;
        let got = runTLSProgram(c, ref s, "interop.bi", List<str>());
        if got != null {
            if got.startsWith("skip:") {
                ref s.skip(got.trim());
            } else {
                let want = rt.readText("{c.tests}/tls/interop.out") ?? "";
                if got != want { ref s.errorf("output mismatch\n--- got\n{got}--- want\n{want}"); }
            }
        }
        rt.endSub(ref c, ref t, ref s);
    }
    let maybe2 = rt.sub(ref c, t, "nolib");
    if maybe2 != null {
        var s = maybe2;
        let got = runTLSProgram(c, ref s, "nolib.bi", ["BISMUTH_LIBSSL=/nonexistent/libssl.so"]);
        if got != null {
            let want = rt.readText("{c.tests}/tls/nolib.out") ?? "";
            if got != want { ref s.errorf("output mismatch\n--- got\n{got}--- want\n{want}"); }
        }
        rt.endSub(ref c, ref t, ref s);
    }
}

fn loopback(ref rt.Ctx c, ref rt.T t) {
    let dir = rt.tempDir(ref c);
    if !makeCerts(ref t, dir) { return; }
    let got = runTLSProgram(c, ref t, "loopback.bi", ["BI_TLS_DIR={dir}"]);
    if got == null { return; }
    let want = rt.readText("{c.tests}/tls/loopback.out") ?? "";
    if got != want { ref t.errorf("output mismatch\n--- got\n{got}--- want\n{want}"); }
}

fn runTLSProgram(view rt.Ctx c, ref rt.T t, str name, view List<str> env) : str? {
    let r = rt.bicRun(c, "{c.tests}/tls", [], name, [], env);
    if !r.ok() {
        ref t.fatal("{name}: {r.status()}\n{r.out}");
        return null;
    }
    r.out
}

// makeCerts writes ca.pem, cert.pem and key.pem into dir: P-256 keys, the
// CA valid for a day around now, the server certificate for localhost and
// 127.0.0.1 signed by it. Skips without an openssl command.
fn makeCerts(ref rt.T t, str dir) : bool {
    let openssl = rt.lookPath("openssl");
    if openssl == null {
        ref t.skip("no openssl command to make the test certificates");
        return false;
    }
    if !rt.writeText(ref t, "{dir}/leaf.ext", "subjectAltName = DNS:localhost, IP:127.0.0.1\nkeyUsage = critical, digitalSignature\nextendedKeyUsage = serverAuth\n") { return false; }
    let steps = [
        "genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out ca.key",
        "req -x509 -new -key ca.key -subj /CN=bismuth_test_CA -days 1 -set_serial 1 -out ca.pem -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,digitalSignature",
        "genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out key.pem",
        "req -new -key key.pem -subj /CN=localhost -out leaf.csr",
        "x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -set_serial 2 -days 1 -extfile leaf.ext -out cert.pem",
    ];
    for step in steps {
        var argv = List<str>();
        ref argv.push(openssl);
        ref argv.append(rt.fields(step));
        var cm = rt.cmd(argv);
        cm.dir = dir;
        let r = rt.combined(cm);
        if !r.ok() {
            ref t.fatal("openssl {step}: {r.status()}\n{r.out}");
            return false;
        }
    }
    true
}

// The TLS programs build for every target, as the ones in run/ do.
fn testTLSCrossBuilds(ref rt.Ctx c, ref rt.T t) {
    for f in ["loopback.bi", "nolib.bi", "interop.bi"] {
        let p = "{c.tests}/tls/{f}";
        for target in ["windows", "darwin"] {
            if rt.crossBuild(ref c, ref t, p, target) == null { return; }
        }
        if rt.crossBuild(ref c, ref t, p, "linux", "arm64") == null { return; }
    }
}

// ---------------------------------------------------------------- QUIC

// quic/interop.bi runs std.net.quic against aioquic, a Python QUIC
// implementation, both ways, when BI_AIOQUIC_PYTHON (or python3) imports
// it; it prints "skip: ..." without one.
fn testQUICInterop(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code (threads and sockets)");
        return;
    }
    let r = rt.bicRun(c, "{c.tests}/quic", [], "interop.bi", [], List<str>());
    if !r.ok() {
        ref t.fatal("interop.bi: {r.status()}\n{r.out}");
        return;
    }
    if r.out.startsWith("skip:") {
        ref t.skip(r.out.trim());
        return;
    }
    let want = rt.readText("{c.tests}/quic/interop.out") ?? "";
    if r.out != want { ref t.errorf("output mismatch\n--- got\n{r.out}--- want\n{want}"); }
}

// ---------------------------------------------------------------- D-Bus

// dbus/session.bi starts a private dbus-daemon (with its configuration in
// $BI_DBUS_DIR) and runs two clients through it; dbus/portal.bi plays
// xdg-desktop-portal on another and runs examples/screencast against it
// with this bic. Each prints "skip: no dbus-daemon" on a machine without
// one, and the test skips.
fn testDbus(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code (sockets and threads)");
        return;
    }
    if c.goos != "linux" {
        ref t.skip("D-Bus connections are Linux only");
        return;
    }
    for name in ["session", "portal"] {
        let maybe = rt.sub(ref c, t, name);
        if maybe == null { continue; }
        var s = maybe;
        // the bus's socket path holds at most 107 bytes, which a runner's
        // long TMPDIR passes: a short directory of its own
        let dir = "/tmp/bidbus-{os.pid()}-{name}";
        rt.removeAll(dir);
        fs.makeDir(dir).expect("making the bus's directory");
        let List<str> env = ["BI_DBUS_DIR={dir}", "BI_BIC={c.bic}", "BI_EXAMPLE={c.root}/examples/screencast/main.bi"];
        let r = rt.bicRun(c, "{c.tests}/dbus", [], "{name}.bi", [], env);
        rt.removeAll(dir);
        if !r.ok() {
            ref s.fatal("{name}.bi: {r.status()}\n{r.out}");
        } else if r.out.startsWith("skip: ") {
            ref s.skip(r.out.trim());
        } else {
            let want = rt.readText("{c.tests}/dbus/{name}.out") ?? "";
            if r.out != want { ref s.errorf("output mismatch\n--- got\n{r.out}--- want\n{want}"); }
        }
        rt.endSub(ref c, ref t, ref s);
    }
}

// ---------------------------------------------------------------- X11

// x11/capture.bi starts Xvfb (-displayfd picks a free display) and
// captures, injects input and reads the cursor there; it prints "skip: no
// Xvfb" on a machine without one, and the test skips.
fn testX11(ref rt.Ctx c, ref rt.T t) {
    if c.interp {
        ref t.skip("needs native code (dlopen)");
        return;
    }
    if c.goos != "linux" {
        ref t.skip("X11 is Linux only");
        return;
    }
    let r = rt.bicRun(c, "{c.tests}/x11", [], "capture.bi", [], []);
    if !r.ok() {
        ref t.fatal("capture.bi: {r.status()}\n{r.out}");
        return;
    }
    if r.out.startsWith("skip: ") {
        ref t.skip(r.out.trim());
        return;
    }
    let want = rt.readText("{c.tests}/x11/capture.out") ?? "";
    if r.out != want { ref t.errorf("output mismatch\n--- got\n{r.out}--- want\n{want}"); }
}

// The D-Bus and X11 programs, and the ScreenCast example, build for every
// target, as the ones in run/ do.
fn testDbusX11CrossBuilds(ref rt.Ctx c, ref rt.T t) {
    for f in ["{c.tests}/dbus/session.bi", "{c.tests}/dbus/portal.bi", "{c.tests}/x11/capture.bi", "{c.root}/examples/screencast/main.bi"] {
        for target in ["windows", "darwin"] {
            if rt.crossBuild(ref c, ref t, f, target) == null { return; }
        }
        if rt.crossBuild(ref c, ref t, f, "linux", "arm64") == null { return; }
    }
}
