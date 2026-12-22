// rt: the test runner's framework (tests/runner.bi): tests and subtests
// with Go's reporting and -run filtering, running commands, temporary
// directories and small file and text helpers.

import std.os;
import std.os.process;
import std.io.fs;
import std.text.regex;
import rt_sys;
import rt_host;

// T is one test or subtest. A test records failures with errorf (and
// returns after fatal, which records one too), skips with skip and notes
// with log; the runner prints them as `go test` would.
struct T {
    str name;
    List<str> errors = [];
    List<str> logs = [];
    bool skipped = false;
    str skipReason = "";
    bool subFailed = false;
    int started = 0;

    fn errorf(ref self, str msg) { ref self.errors.push(msg); }
    // fatal records a failure; the caller returns right after (Go's t.Fatal)
    fn fatal(ref self, str msg) { ref self.errors.push(msg); }
    // skip marks the test skipped (Go's t.Skip); the caller returns
    fn skip(ref self, str why) {
        self.skipped = true;
        self.skipReason = why;
    }
    fn log(ref self, str msg) { ref self.logs.push(msg); }
    fn failed(view self) : bool { self.errors.len() > 0 || self.subFailed }
}

// Ctx is the runner's state, passed to every test.
struct Ctx {
    str bic = "";          // the compiler under test, an absolute path
    str root = "";         // the repository root, absolute
    str tests = "";        // root/tests
    bool verbose = false;
    bool interp = false;   // BIC_INTERP set: run programs in the IR interpreter
    bool web = false;      // BIC_WEB set: run them as WebAssembly (--target web) under node
    str esp = "";          // BIC_ESP: run them on QEMU's machine for the ESP32s' CPUs (riscv32, xtensa)
    List<regex.Regex> filter = [];
    str goos = "";         // linux, windows or darwin
    str goarch = "";       // amd64 or arm64
    str tmpRoot = "";
    int tmpN = 0;
    int pass = 0;
    int fail = 0;
    int skipped = 0;
    List<str> failures = [];
}

// selected reports whether the test with this full name (Test/sub/...)
// passes the -run filter, matched level by level as go test does.
fn selected(view Ctx c, view str full) : bool {
    let parts = full.split("/");
    var i = 0;
    while i < parts.len() && i < c.filter.len() {
        if !c.filter[i].isMatch(parts[i]) { return false; }
        i += 1;
    }
    true
}

// begin starts test name (top-level when parent is null). It returns
// null when the -run filter leaves it out.
fn begin(ref Ctx c, str full) : T? {
    if !selected(c, full) { return null; }
    if c.verbose {
        print("=== RUN   {full}");
        core.flushStdout();
    }
    T { name: full, started: core.nowNanos() }
}

// sub starts a subtest of parent.
fn sub(ref Ctx c, view T parent, str name) : T? { begin(ref c, "{parent.name}/{name.replace(" ", "_")}") }

fn secs(int started) : str {
    let ms = (core.nowNanos() - started) / 1000000;
    let frac = ms % 1000 / 10;
    "{ms / 1000}.{frac < 10 ? "0" : ""}{frac}s"
}

// end reports a finished test and folds a subtest's failure into parent.
fn end(ref Ctx c, ref T t) {
    let dur = secs(t.started);
    if t.failed() {
        c.fail += 1;
        ref c.failures.push(t.name);
        print("--- FAIL: {t.name} ({dur})");
        for l in t.logs { print(indent(l)); }
        for e in t.errors { print(indent(e)); }
    } else if t.skipped {
        c.skipped += 1;
        if c.verbose {
            print("--- SKIP: {t.name} ({dur})");
            for l in t.logs { print(indent(l)); }
            print(indent(t.skipReason));
        }
    } else {
        c.pass += 1;
        if c.verbose {
            print("--- PASS: {t.name} ({dur})");
            for l in t.logs { print(indent(l)); }
        }
    }
    core.flushStdout();
}

fn endSub(ref Ctx c, ref T parent, ref T s) {
    end(ref c, ref s);
    if s.failed() { parent.subFailed = true; }
}

fn indent(view str s) : str {
    var b = StrBuf.new();
    var first = true;
    for line in s.trimEnd().split("\n") {
        if !first { ref b.write("\n"); }
        first = false;
        ref b.write("    ");
        ref b.write(line);
    }
    ref b.take()
}

// ---------------------------------------------------------------- commands

// Res is how a command ended and what it wrote.
struct Res {
    bool started = false;   // false: it could not be started (see err)
    int code = -1;          // the exit code, -1 when killed by a signal
    str out = "";           // stdout, or stdout and stderr interleaved for combined
    str err = "";
    fn ok(view self) : bool { self.started && self.code == 0 }
    // status is "exit status N" as Go's errors say, or why it did not start
    fn status(view self) : str {
        if !self.started { return self.err; }
        if self.code < 0 { return "killed by a signal"; }
        "exit status {self.code}"
    }
}

// Cmd is a command line with its working directory and extra environment
// variables ("NAME=value").
struct Cmd {
    List<str> argv = [];
    str dir = "";
    List<str> env = [];
    List<str> unset = [];
}

fn cmd(view List<str> argv) : Cmd { Cmd { argv: argv.clone() } }

fn options(view Cmd c) : process.Options {
    var o = process.Options {};
    if c.dir != "" {
        o.cwd = c.dir;
        // as Go's os/exec does: PWD names the new working directory
        if rt_sys.isAbs(c.dir) { ref o.setEnv("PWD", c.dir); }
    }
    for u in c.unset { ref o.removeEnv(u); }
    for e in c.env {
        let i = e.find("=") ?? e.len();
        ref o.setEnv(e.sub(0, i), i < e.len() ? e.sub(i + 1, e.len()) : "");
    }
    o.stdin = .discard;
    o
}

fn describe(view Cmd c) : str { c.argv.join(" ") }

// output runs a command and returns its stdout and stderr separately.
fn output(view Cmd c) : Res {
    match process.run(c.argv, options(c)) {
        Ok(r) => Res { started: true, code: r.status.code ?? -1, out: r.stdout, err: r.stderr },
        Err(e) => Res { started: false, err: "{describe(c)}: {e}" },
    }
}

// combined runs a command with stderr going where stdout goes, as Go's
// CombinedOutput: through sh where there is one, so the two interleave as
// written; elsewhere stderr follows stdout.
fn combined(view Cmd c) : Res {
    if rt_host.hostOS() != "windows" && fs.exists("/bin/sh") {
        var w = c;
        var argv = List<str>();
        ref argv.push("/bin/sh");
        ref argv.push("-c");
        ref argv.push("exec \"$@\" 2>&1");
        ref argv.push("sh");
        ref argv.append(c.argv);
        w.argv = argv;
        let r = output(w);
        if !r.started { return Res { started: false, err: "{describe(c)}: {r.err}" }; }
        // sh reports a program it cannot start with 126 or 127
        if (r.code == 127 || r.code == 126) && r.out.contains("exec: ") { return Res { started: false, err: "{describe(c)}: {r.out.trim()}" }; }
        return r;
    }
    var r = output(c);
    if r.started { r.out = r.out.concat(r.err); }
    r
}

// lookPath finds a program in PATH as Go's exec.LookPath does.
fn lookPath(str name) : str? {
    if name.contains("/") { return fs.exists(name) ? name : null; }
    let path = os.env("PATH") ?? "";
    for d in path.split(rt_sys.pathListSep()) {
        if d == "" { continue; }
        let p = "{d}/{name}";
        if rt_host.hostOS() == "windows" {
            for ext in [".exe", ".bat", ".cmd", ""] {
                if fs.exists(p.concat(ext)) && !isDir(p.concat(ext)) { return p.concat(ext); }
            }
        } else if fs.exists(p) && !isDir(p) {
            return p;
        }
    }
    null
}

// ---------------------------------------------------------------- files

fn isDir(str path) : bool {
    match fs.listDir(path) {
        Ok(_) => true,
        Err(_) => false,
    }
}

// tempDir makes a new empty directory under the run's temporary root.
fn tempDir(ref Ctx c) : str {
    c.tmpN += 1;
    let d = "{c.tmpRoot}/{c.tmpN}";
    fs.makeDir(d).expect("making a temporary directory");
    d
}

fn makeTmpRoot(ref Ctx c) {
    let base = os.env("TMPDIR") ?? os.env("TEMP") ?? os.env("TMP") ?? "/tmp";
    var n = 0;
    loop {
        let d = "{base.replace("\\", "/").trimEnd()}/bitests-{os.pid()}-{n}";
        match fs.makeDir(d) {
            Ok(_) => {
                c.tmpRoot = d;
                return;
            },
            Err(_) => { n += 1; },
        }
        if n > 1000 { panic("cannot make a temporary directory in {base}"); }
    }
}

// removeAll deletes a file or a directory tree.
fn removeAll(str path) {
    match fs.remove(path) {
        Ok(_) => { return; },
        Err(_) => {},
    }
    match fs.listDir(path) {
        Ok(names) => {
            for n in names { removeAll("{path}/{n}"); }
            rt_sys.removeDir(path);
        },
        Err(_) => {},
    }
}

// readFile returns a file's bytes, or null when it cannot be read.
fn readBytes(str path) : List<u8>? {
    match fs.read(path) {
        Ok(b) => b,
        Err(_) => null,
    }
}

fn readText(str path) : str? {
    match fs.readText(path) {
        Ok(s) => s,
        Err(_) => null,
    }
}

fn writeText(ref T t, str path, str text) : bool {
    match fs.write(path, text) {
        Ok(_) => true,
        Err(e) => {
            ref t.fatal("writing {path}: {e}");
            false
        },
    }
}

fn writeBytes(ref T t, str path, view List<u8> data) : bool {
    match fs.writeBytes(path, data) {
        Ok(_) => true,
        Err(e) => {
            ref t.fatal("writing {path}: {e}");
            false
        },
    }
}

// glob lists dir/*suffix, sorted, as paths dir/name.
fn glob(str dir, str suffix) : List<str> {
    var out = List<str>();
    match fs.listDir(dir) {
        Ok(names) => {
            for n in names {
                if n.endsWith(suffix) { ref out.push("{dir}/{n}"); }
            }
        },
        Err(_) => {},
    }
    out
}

fn base(view str path) : str {
    let i = path.rfind("/");
    if i == null { return path; }
    path.sub(i + 1, path.len())
}

fn dirOf(view str path) : str {
    let i = path.rfind("/");
    if i == null { return "."; }
    path.sub(0, i)
}

fn trimSuffix(view str s, view str suffix) : str {
    if s.endsWith(suffix) { return s.sub(0, s.len() - suffix.len()); }
    s
}

// programOS returns the OS a test program named name_<os>.bi is for, or "".
fn programOS(view str file) : str {
    let b = trimSuffix(base(file), ".bi");
    for o in ["windows", "linux", "darwin", "web", "esp"] {
        if b.endsWith("_".concat(o)) { return o; }
    }
    ""
}

// fields splits s at runs of spaces and tabs, as Go's strings.Fields.
fn fields(view str s) : List<str> {
    var out = List<str>();
    var start = -1;
    for i in 0..s.len() {
        let ch = s.byteAt(i);
        let space = ch == u8(32) || ch == u8(9) || ch == u8(10) || ch == u8(13);
        if space {
            if start >= 0 {
                ref out.push(s.sub(start, i));
                start = -1;
            }
        } else if start < 0 {
            start = i;
        }
    }
    if start >= 0 { ref out.push(s.sub(start, s.len())); }
    out
}

// isDigits reports whether s is one or more ASCII digits.
fn isDigits(view str s) : bool {
    if s.len() == 0 { return false; }
    for i in 0..s.len() {
        let ch = s.byteAt(i);
        if ch < u8(48) || ch > u8(57) { return false; }
    }
    true
}

fn isHex(view str s) : bool {
    if s.len() == 0 { return false; }
    for i in 0..s.len() {
        let ch = s.byteAt(i);
        let ok = (ch >= u8(48) && ch <= u8(57)) || (ch >= u8(97) && ch <= u8(102)) || (ch >= u8(65) && ch <= u8(70));
        if !ok { return false; }
    }
    true
}

// parseHex reads hexadecimal digits (without 0x); -1 when s is not hex.
fn parseHex(view str s) : int {
    if !isHex(s) { return -1; }
    var v = 0;
    for i in 0..s.len() {
        let ch = int(s.byteAt(i));
        var d = 0;
        if ch <= 57 { d = ch - 48; } else if ch >= 97 { d = ch - 87; } else { d = ch - 55; }
        v = v * 16 + d;
    }
    v
}

fn atoi(view str s) : int { s.trim().parseInt().or(0) }

// section returns the lines after a header line, up to the next header
// (a line ending in ':').
fn section(view str s, view str header) : List<str> {
    var r = List<str>();
    var inside = false;
    for line in s.trim().split("\n") {
        if line.endsWith(":") {
            inside = line == header;
            continue;
        }
        if inside { ref r.push(line); }
    }
    r
}

// quote is s in double quotes with " and \ escaped, as Go's %q (roughly).
fn quote(view str s) : str {
    "\"{s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n")}\""
}

// ---------------------------------------------------------------- builds

// build runs bic build with flags on file into out; false (after a fatal
// error on t) when it fails.
fn build(view Ctx c, ref T t, view List<str> flags, str file, str out) : bool {
    var argv = List<str>();
    ref argv.push(c.bic);
    ref argv.push("build");
    ref argv.push("--no-lint");
    ref argv.append(flags);
    ref argv.push("-o");
    ref argv.push(out);
    ref argv.push(file);
    let r = combined(cmd(argv));
    if !r.ok() {
        ref t.fatal("bic build {flags.join(" ")} {file}: {r.status()}\n{r.out}");
        return false;
    }
    true
}

// noCCompiler reports whether the build that just failed only lacked a C compiler for the
// target's bundled library (zig, mingw-w64 or a macOS SDK), and if so takes the failure back and
// reports the program as a skipped subtest of t, with bic's reason: the image checks need no
// cross C toolchain on the host, and the summary counts what was left out.
fn noCCompiler(ref Ctx c, ref T t, view str name) : bool {
    let last = t.errors.len() > 0 ? t.errors[t.errors.len() - 1] : "";
    let at = last.find("no C compiler for ");
    if at == null { return false; }
    let gone = ref t.errors.pop();
    var why = last.sub(at, last.len());
    let nl = why.find("\n");
    if nl != null { why = why.sub(0, nl); }
    let maybe = sub(ref c, t, base(name));
    if maybe != null {
        var s = maybe;
        ref s.skip("left out: {why.trim()}");
        endSub(ref c, ref t, ref s);
    }
    true
}

// crossBuild compiles file for target (linux, windows or darwin) and arch
// (amd64, arm64 or "" for the default) at -O2 and returns the image; null
// after a fatal error on t.
fn crossBuild(ref Ctx c, ref T t, str file, str target, str arch = "") : List<u8>? {
    let dir = tempDir(ref c);
    var flags = List<str>();
    ref flags.push("--target");
    ref flags.push(target == "darwin" ? "macos" : target);
    if arch != "" {
        ref flags.push("--arch");
        ref flags.push(arch);
    }
    let out = target == "windows" ? "{dir}/prog.exe" : "{dir}/prog";
    if !build(c, ref t, flags, file, out) { return null; }
    let img = readBytes(out);
    if img == null { ref t.fatal("{file} for {target}: no image at {out}"); }
    removeAll(dir);
    img
}

// bicRun runs `bic run --no-lint [flags] file [args]` in dir with stderr
// interleaved.
fn bicRun(view Ctx c, str dir, view List<str> flags, str file, view List<str> args, view List<str> env) : Res {
    var argv = List<str>();
    ref argv.push(c.bic);
    ref argv.push("run");
    ref argv.push("--no-lint");
    ref argv.append(flags);
    ref argv.push(file);
    ref argv.append(args);
    var cm = cmd(argv);
    cm.dir = dir;
    cm.env = env.clone();
    combined(cm)
}

// arm64Command is the command that runs an arm64 Linux executable here:
// itself on an arm64 Linux host, else under qemu-aarch64 with the
// aarch64-linux-gnu sysroot (also named in QEMU_LD_PREFIX, so the
// programs it starts, which binfmt_misc hands to qemu, find their loader
// too); null when neither is possible.
fn arm64Command(view Ctx c, str exe, view List<str> args) : Cmd? {
    var argv = List<str>();
    if c.goos == "linux" && c.goarch == "arm64" {
        ref argv.push(exe);
        ref argv.append(args);
        return cmd(argv);
    }
    let q = lookPath("qemu-aarch64");
    if q == null { return null; }
    let sysroot = "/usr/aarch64-linux-gnu";
    if !fs.exists("{sysroot}/lib/ld-linux-aarch64.so.1") { return null; }
    ref argv.push(q);
    ref argv.push("-L");
    ref argv.push(sysroot);
    ref argv.push(exe);
    ref argv.append(args);
    var cm = cmd(argv);
    ref cm.env.push("QEMU_LD_PREFIX={sysroot}");
    cm
}

// writeExe writes an executable image (mode 0755).
fn writeExe(ref T t, str path, view List<u8> img) : bool {
    if !writeBytes(ref t, path, img) { return false; }
    match fs.setExecutable(path) {
        Ok(_) => true,
        Err(e) => {
            ref t.fatal("chmod {path}: {e}");
            false
        },
    }
}
