// rt_misc: arenas (tests/arena_test.go), SQLite without its library
// (sqlite_test.go) and TLS over loopback (tls_test.go).

import std.os;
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
    if c.goos != "linux" {
        ref t.skip("bundled C libraries are linked into Linux executables only so far");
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
