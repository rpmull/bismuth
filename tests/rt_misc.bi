// rt_misc: arenas (tests/arena_test.go), the allocator options, SQLite
// without its library (sqlite_test.go) and TLS over loopback
// (tls_test.go).

import std.os;
import rt;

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

// ---------------------------------------------------------------- allocators

const ALLOC_PROG = r"fn main() {
    var xs = List<str>();
    for i in 0..1000 { ref xs.push(`item {i}`); }
    let t = spawn count(xs);
    print(`{await t}`);
}

fn count(List<str> xs) : int {
    var n = 0;
    for x in xs { n += x.len; }
    n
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

// ---------------------------------------------------------------- TLS

// TLS over loopback. The certificates are made at test time with the
// openssl command (Go's harness used its own crypto): a CA and a server
// certificate for localhost and 127.0.0.1 signed by it. tls/loopback.bi
// then runs a TLS echo server, https and wss with them; it prints "skip:
// no OpenSSL" on a machine without libssl, and the test skips.
// tls/nolib.bi runs with BISMUTH_LIBSSL naming a missing library, so TLS
// must fail cleanly.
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
    if got == "skip: no OpenSSL\n" {
        ref t.skip("no OpenSSL on this machine");
        return;
    }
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
    for f in ["loopback.bi", "nolib.bi"] {
        let p = "{c.tests}/tls/{f}";
        for target in ["windows", "darwin"] {
            if rt.crossBuild(ref c, ref t, p, target) == null { return; }
        }
        if rt.crossBuild(ref c, ref t, p, "linux", "arm64") == null { return; }
    }
}
