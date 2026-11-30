// be_help: helpers of the backend tests (a port of compiler/backend's
// helpers_test.go and ops_test.go's opTester): building IR by hand,
// compiling it with mbe and running the executable.
//
// Mod builds one function at a time: newFunc (or cmain) makes a function
// current, and the value and block helpers add to it. Values and blocks
// are the ids of mir/ir.bi.

import minstall.osys;
import tests.t;
import util;
import mir.ir;
import mir.eval;
import mir.verify;
import mir.print;
import mir.gofmt;
import mbe.backend;
import mbe.arm64_emit;
import mbe.arm64_isel;
import std.io.fs;
import std.os;
import std.os.process;

// ---------------------------------------------------------------- host

// testArch is the architecture run compiles for: BIC_ARCH=arm64 runs the
// backend tests against the AArch64 backend (natively on arm64 Linux, or
// under qemu-aarch64), and TestARM64 sets it for its subtests. On arm64
// Linux it is arm64 unless BIC_ARCH says otherwise.
fn testArch() : str {
    let a = os.env("BIC_ARCH") ?? "";
    if a != "" { return a; }
    if hostOS() == "linux" && osys.hostArch() == "arm64" { return "arm64"; }
    ""
}

// nativeHost reports whether this machine runs Linux executables of the
// architecture directly.
fn nativeHost(view str arch0) : bool {
    var arch = arch0;
    if arch == "" { arch = "amd64"; }
    hostOS() == "linux" && arch == osys.hostArch()
}

// hostOS is runtime.GOOS (as driver.bi's).
fn hostOS() : str {
    if (os.env("OS") ?? "") == "Windows_NT" { return "windows"; }
    if fs.exists("/System/Library/CoreServices") { return "darwin"; }
    "linux"
}

// lookPath finds an executable on PATH ("" for none), as exec.LookPath.
fn lookPath(view str name) : str {
    if name.contains("/") { return if fs.exists(name) { name } else { "" }; }
    let path = os.env("PATH") ?? "";
    for d in path.split(":") {
        var dir = d;
        if dir == "" { dir = "."; }
        let p = "{dir}/{name}";
        if fs.exists(p) && !isDir(p) { return p; }
    }
    ""
}

fn isDir(view str p) : bool { fs.listDir(p).isOk() }

// arm64Command is elf.ARM64Command: the argv prefix that runs an AArch64
// Linux executable here (natively on arm64 Linux, or under qemu-aarch64
// with the cross libc); ok false where neither is available.
fn arm64Command(view str exe, ref bool ok) : List<str> {
    var argv = List<str>();
    ok = false;
    let q = lookPath("qemu-aarch64");
    if q == "" { return argv; }
    let sysroot = "/usr/aarch64-linux-gnu";
    if !fs.exists("{sysroot}/lib/ld-linux-aarch64.so.1") { return argv; }
    ref argv.push(q);
    ref argv.push("-L");
    ref argv.push(sysroot);
    ref argv.push(exe);
    ok = true;
    argv
}

// tempDir makes a new empty directory for a test (t.TempDir).
fn tempDir(view t.T tt) : str {
    let base0 = os.env("TMPDIR") ?? os.env("TEMP") ?? os.env("TMP") ?? "";
    var base = base0;
    if base == "" { base = "/tmp"; }
    let root = "{base}/bitest-{os.pid()}";
    if !fs.exists(root) { match fs.makeDir(root) { Ok(_) => {}, Err(_) => {} } }
    var name = "";
    var i = 0;
    while i < tt.name.len() {
        let c = tt.name.byteAt(i);
        if c == u8(47) || c == u8(32) { name = "{name}_"; } else { name = "{name}{tt.name.sub(i, i + 1)}"; }
        i += 1;
    }
    var k = 0;
    loop {
        let d = "{root}/{name}{k}";
        if !fs.exists(d) {
            match fs.makeDir(d) { Ok(_) => {}, Err(_) => {} }
            return d;
        }
        k += 1;
    }
    ""
}

// Ran is what a finished program did; ok is false when it did not run
// (and the test was marked failed or skipped).
struct Ran {
    bool ok;
    str out;
    str err;
    int code;
    bool crashed;
}

fn notRun() : Ran { Ran { ok: false, out: "", err: "", code: 0, crashed: false } }

// runArgv runs a program and collects its output (ok false if it could
// not start).
fn runArgv(view List<str> argv) : Ran {
    match process.run(argv, { stdin: .discard }) {
        Ok(r) => {
            let crashed = r.status.code == null;
            return Ran { ok: true, out: r.stdout, err: r.stderr, code: r.status.code ?? -1, crashed: crashed };
        },
        Err(e) => { return notRun(); },
    }
}

// writeExe writes an executable image into a new temporary directory.
fn writeExe(view t.T tt, view List<u8> img, view str name) : str {
    let exe = "{tempDir(tt)}/{name}";
    fs.writeBytes(exe, img).expect("cannot write {exe}");
    fs.setExecutable(exe).expect("cannot chmod {exe}");
    exe
}

// cleanup removes a temporary directory, and the per-process directory
// holding it once it is empty.
fn cleanup(view str dir) {
    runArgv(["rm", "-rf", dir]);
    let i = util.lastByte(dir, 47);
    if i > 0 { runArgv(["rmdir", dir.sub(0, i)]); }
}

// dirOf is the directory of a path.
fn dirOf(view str p) : str {
    let i = util.lastByte(p, 47);
    if i <= 0 { return "."; }
    p.sub(0, i)
}

fn writeFile(view str path, view str text) {
    fs.write(path, text).expect("cannot write {path}");
}

// ---------------------------------------------------------------- building IR

struct Mod {
    ir.Module m;
    int nstr;
    int cur;
}

fn newMod() : Mod {
    var m = ir.newModule();
    m.entry = "main";
    Mod { m: m, nstr: 0, cur: -1 }
}

fn printfSig() : ir.Sig {
    var s = ir.newSig([ir.PTR], ir.I32);
    s.cabi = true;
    s.variadic = true;
    s
}

// sig is &ir.Sig{Params: params, Ret: ret}.
fn sig(view List<int> params, int ret) : ir.Sig { ir.newSig(params, ret) }

// csig is a C ABI signature.
fn csig(view List<int> params, int ret) : ir.Sig {
    var s = ir.newSig(params, ret);
    s.cabi = true;
    s
}

impl Mod {
    fn printf(ref self) { ref self.m.importFunc("printf", printfSig(), ""); }

    fn importFn(ref self, str name, view ir.Sig s, str lib) : int { ref self.m.importFunc(name, s, lib) }

    // str adds a NUL-terminated read-only string global and returns its name.
    fn str(ref self, view str s) : str {
        self.nstr += 1;
        let name = "str.{self.nstr}";
        var g = ir.newGlobal(name, s.len() + 1, 1);
        g.data = s.bytes();
        ref g.data.push(u8(0));
        g.hasData = true;
        g.readOnly = true;
        ref self.m.addGlobal(g);
        name
    }

    // global adds a global (bss unless data is given).
    fn global(ref self, str name, int size, int align, bool ro, view List<u8> data) : int {
        var g = ir.newGlobal(name, size, align);
        g.readOnly = ro;
        if data.len() > 0 {
            for b in data { ref g.data.push(b); }
            g.hasData = true;
        }
        ref self.m.addGlobal(g)
    }

    // zeroData adds a global with n zero bytes of data.
    fn zeroGlobal(ref self, str name, int size, int align, bool ro) : int {
        var g = ir.newGlobal(name, size, align);
        g.readOnly = ro;
        var i = 0;
        while i < size {
            ref g.data.push(u8(0));
            i += 1;
        }
        g.hasData = true;
        ref self.m.addGlobal(g)
    }

    fn reloc(ref self, int gi, int off, str sym, int addend) {
        ref self.m.globals[gi].relOff.push(off);
        ref self.m.globals[gi].relSym.push(sym);
        ref self.m.globals[gi].relAddend.push(addend);
    }

    fn newFunc(ref self, str name, view List<int> params, int ret) : int {
        let fi = ref self.m.newFunc(name, params, ret);
        self.cur = fi;
        fi
    }

    // use makes function fi the one being built.
    fn use(ref self, int fi) { self.cur = fi; }

    // cmain creates the C entry function i32 main(i32, ptr) and returns
    // its entry block.
    fn cmain(ref self) : int {
        let fi = ref self.newFunc("main", [ir.I32, ir.PTR], ir.I32);
        self.m.funcs[fi].abi = ir.ABI_C;
        self.m.funcs[fi].sig.cabi = true;
        self.m.funcs[fi].entry()
    }

    fn entry(view self) : int { self.m.funcs[self.cur].entry() }
    fn param(view self, int i) : int { self.m.funcs[self.cur].paramValues[i] }
    fn params(view self) : List<int> { self.m.funcs[self.cur].paramValues.clone() }
    fn vtype(view self, int v) : int { self.m.funcs[self.cur].vType[v] }
    fn numBlocks(view self) : int { self.m.funcs[self.cur].blocks.len() }
    fn numValues(view self) : int { self.m.funcs[self.cur].numValues() }

    fn newBlock(ref self, int kind) : int { ref self.m.funcs[self.cur].newBlock(kind) }

    fn op(ref self, int b, int o, int t, view List<int> args) : int { ref self.m.funcs[self.cur].append(b, o, t, args) }
    fn op0(ref self, int b, int o, int t) : int { ref self.m.funcs[self.cur].append0(b, o, t) }
    fn op1(ref self, int b, int o, int t, int x) : int { ref self.m.funcs[self.cur].append1(b, o, t, x) }
    fn op2(ref self, int b, int o, int t, int x, int y) : int { ref self.m.funcs[self.cur].append2(b, o, t, x, y) }
    fn op3(ref self, int b, int o, int t, int x, int y, int z) : int { ref self.m.funcs[self.cur].append3(b, o, t, x, y, z) }

    fn ci(ref self, int b, int t, int x) : int {
        let v = ref self.op0(b, ir.OP_CONST, t);
        self.m.funcs[self.cur].vAuxInt[v] = if t == ir.PTR || t == ir.I64 { x } else { ir.normInt(t, x) };
        v
    }

    fn cf(ref self, int b, int t, f64 x) : int {
        let v = ref self.op0(b, ir.OP_CONST, t);
        self.m.funcs[self.cur].vAuxFloat[v] = if t == ir.F32 { ir.roundF32(x) } else { x };
        v
    }

    // constBits is a constant with canonical bits x.
    fn constBits(ref self, int b, int t, int x) : int {
        let v = ref self.op0(b, ir.OP_CONST, t);
        if t == ir.F32 {
            self.m.funcs[self.cur].vAuxFloat[v] = eval.f32From(x);
        } else if t == ir.F64 {
            self.m.funcs[self.cur].vAuxFloat[v] = eval.f64From(x);
        } else {
            self.m.funcs[self.cur].vAuxInt[v] = ir.normInt(t, x);
        }
        v
    }

    fn gaddr(ref self, int b, view str name) : int {
        let v = ref self.op0(b, ir.OP_GLOBALADDR, ir.PTR);
        self.m.funcs[self.cur].vSym[v] = name;
        v
    }

    fn faddr(ref self, int b, view str name) : int {
        let v = ref self.op0(b, ir.OP_FUNCADDR, ir.PTR);
        self.m.funcs[self.cur].vSym[v] = name;
        v
    }

    fn icmp(ref self, int b, int p, int x, int y) : int {
        let v = ref self.op2(b, ir.OP_ICMP, ir.I1, x, y);
        self.m.funcs[self.cur].vAuxInt[v] = p;
        v
    }

    fn fcmp(ref self, int b, int p, int x, int y) : int {
        let v = ref self.op2(b, ir.OP_FCMP, ir.I1, x, y);
        self.m.funcs[self.cur].vAuxInt[v] = p;
        v
    }

    fn call(ref self, int b, view str callee, view ir.Sig s, view List<int> args) : int {
        let v = ref self.op(b, ir.OP_CALL, s.ret, args);
        self.m.funcs[self.cur].vSym[v] = callee;
        self.m.funcs[self.cur].vSig[v] = ref self.m.funcs[self.cur].addSig(s);
        v
    }

    fn callInd(ref self, int b, view ir.Sig s, int fnv, view List<int> args) : int {
        var as = List<int>();
        ref as.push(fnv);
        for a in args { ref as.push(a); }
        let v = ref self.op(b, ir.OP_CALLIND, s.ret, as);
        self.m.funcs[self.cur].vSig[v] = ref self.m.funcs[self.cur].addSig(s);
        v
    }

    fn callPrintf(ref self, int b, view str format, view List<int> args) {
        ref self.printf();
        let s = ref self.str(format);
        var as = List<int>();
        ref as.push(ref self.gaddr(b, s));
        for a in args { ref as.push(a); }
        ref self.call(b, "printf", printfSig(), as);
    }

    fn alloca(ref self, int b, int size, int align) : int {
        let v = ref self.op0(b, ir.OP_ALLOCA, ir.PTR);
        self.m.funcs[self.cur].vAuxInt[v] = size;
        self.m.funcs[self.cur].vAux2[v] = align;
        v
    }

    fn load(ref self, int b, int t, int p) : int { ref self.op1(b, ir.OP_LOAD, t, p) }
    fn store(ref self, int b, int p, int x) { ref self.op2(b, ir.OP_STORE, ir.VOID, p, x); }
    fn ptradd(ref self, int b, int p, int off) : int { ref self.op2(b, ir.OP_PTRADD, ir.PTR, p, off) }

    // ret ends b with a return of v (-1 for none).
    fn ret(ref self, int b, int v) {
        self.m.funcs[self.cur].bKind[b] = ir.BLOCK_RET;
        if v >= 0 { ref self.m.funcs[self.cur].setControl(b, v); }
    }

    fn jump(ref self, int b, int to) {
        self.m.funcs[self.cur].bKind[b] = ir.BLOCK_PLAIN;
        ref self.m.funcs[self.cur].addEdge(b, to);
    }

    fn br(ref self, int b, int c, int tb, int fb) {
        self.m.funcs[self.cur].bKind[b] = ir.BLOCK_IF;
        ref self.m.funcs[self.cur].setControl(b, c);
        ref self.m.funcs[self.cur].addEdge(b, tb);
        ref self.m.funcs[self.cur].addEdge(b, fb);
    }

    fn setKind(ref self, int b, int k) { self.m.funcs[self.cur].bKind[b] = k; }
    fn setControl(ref self, int b, int v) { ref self.m.funcs[self.cur].setControl(b, v); }
    fn addEdge(ref self, int b, int c) { ref self.m.funcs[self.cur].addEdge(b, c); }
    fn setLikely(ref self, int b, int l) { self.m.funcs[self.cur].bLikely[b] = l; }

    fn phi(ref self, int b, int t, view List<int> args) : int {
        let v = ref self.m.funcs[self.cur].newValue(ir.OP_PHI, t, args);
        let n = self.m.funcs[self.cur].numPhis(b);
        ref self.m.funcs[self.cur].insertAt(b, n, v);
        v
    }

    fn addArg(ref self, int v, int a) { ref self.m.funcs[self.cur].addArg(v, a); }
}

// ---------------------------------------------------------------- running

// opts is the backend's default Options (Go's zero Options: OptLevel 0
// there means the defaults).
fn opts() : backend.Options { backend.defaultOptions() }

// compileFor compiles m; for arm64 an unsupported error skips the test
// (ok false), other errors fail it. x86-64 errors panic, as in mbe.
fn compileFor(ref t.T tt, ref ir.Module m, view backend.Options o, ref bool ok) : List<u8> {
    ok = true;
    if o.arch == "arm64" {
        let verr = verify.verifyModule(m);
        if verr != "" {
            ref tt.errorf("compile: backend: invalid IR: {verr}\n{print.moduleString(m)}");
            ok = false;
            return List<u8>();
        }
        var err = "";
        let img = arm64_emit.compileARM64(ref m, o, ref err);
        if err != "" {
            if arm64_isel.isUnsupported(err) {
                ref tt.skip(err);
            } else {
                ref tt.errorf("compile: {err}\n{print.moduleString(m)}");
            }
            ok = false;
        }
        return img;
    }
    backend.compile(ref m, o)
}

// run compiles the module, executes it and returns stdout and the exit
// status (Go's run); ok false means the test was skipped or failed.
fn run(ref t.T tt, ref ir.Module m, view backend.Options o0) : Ran {
    var o = o0;
    if (os.env("BIC_DUMP") ?? "") != "" { o.dumpMIR = true; }
    if o.arch == "" { o.arch = testArch(); }
    var ok = true;
    let img = compileFor(ref tt, ref m, o, ref ok);
    if !ok { return notRun(); }
    let exe = writeExe(tt, img, "prog");
    let keep = os.env("BIC_KEEP") ?? "";
    if keep != "" {
        let p = "{keep}/{tt.name}";
        match fs.writeBytes(p, img) { Ok(_) => {}, Err(_) => {} }
        match fs.setExecutable(p) { Ok(_) => {}, Err(_) => {} }
    }
    var argv = List<str>();
    ref argv.push(exe);
    if o.arch == "arm64" {
        var aok = false;
        argv = arm64Command(exe, ref aok);
        if !aok {
            ref tt.skip("no arm64 host or qemu-aarch64 to run arm64 code");
            cleanup(dirOf(exe));
            return notRun();
        }
    } else if o.os == "" && !nativeHost("amd64") {
        ref tt.skip("x86-64 Linux code doesn't run on this machine");
        cleanup(dirOf(exe));
        return notRun();
    }
    let r = runArgv(argv);
    cleanup(dirOf(exe));
    if !r.ok {
        ref tt.errorf("cannot run {exe}");
        return r;
    }
    if r.crashed {
        ref tt.errorf("program crashed\nstdout:\n{r.out}\nstderr:\n{r.err}");
        return notRun();
    }
    r
}

// expect runs m and checks its output and exit status.
fn expect(ref t.T tt, ref ir.Module m, view str want, int wantCode) {
    expectArch(ref tt, ref m, want, wantCode, testArch());
}

fn expectArch(ref t.T tt, ref ir.Module m, view str want, int wantCode, str arch) {
    var o = opts();
    o.arch = arch;
    let r = run(ref tt, ref m, o);
    if !r.ok { return; }
    if r.out != want || r.code != wantCode {
        ref tt.errorf("got output {quote(r.out)} (exit {r.code}), want {quote(want)} (exit {wantCode})");
    }
}

// quote is a readable %q of s.
fn quote(view str s) : str {
    var b = StrBuf.new();
    ref b.writeByte(u8(34));
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == u8(10) { ref b.write("\\n"); }
        else if c == u8(9) { ref b.write("\\t"); }
        else if c == u8(34) { ref b.write("\\\""); }
        else if c == u8(92) { ref b.write("\\\\"); }
        else if c < u8(32) || c == u8(127) { ref b.write("\\x{util.hex2(int(c))}"); }
        else { ref b.writeByte(c); }
        i += 1;
    }
    ref b.writeByte(u8(34));
    b.str()
}

// hex is the unsigned lowercase hex of x (%x).
fn hex(int x) : str {
    if x == 0 { return "0"; }
    let digits = "0123456789abcdef";
    var b = List<u8>();
    var y = x;
    while y != 0 {
        ref b.push(digits.byteAt(y & 15));
        y = eval.lshr(y, 4);
    }
    var sb = StrBuf.new();
    var i = b.len() - 1;
    while i >= 0 {
        ref sb.writeByte(b[i]);
        i -= 1;
    }
    sb.str()
}

// parseHex parses unsigned hex digits (ok false on anything else).
fn parseHex(view str s, ref bool ok) : int {
    ok = s.len() > 0 && s.len() <= 16;
    var x = 0;
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        var d = -1;
        if c >= 48 && c <= 57 { d = c - 48; }
        else if c >= 97 && c <= 102 { d = c - 87; }
        else if c >= 65 && c <= 70 { d = c - 55; }
        if d < 0 { ok = false; return 0; }
        x = (x << 4) | d;
        i += 1;
    }
    x
}

// splitLines is strings.Split(strings.TrimSuffix(out, "\n"), "\n").
fn splitLines(view str out) : List<str> {
    var s = out;
    if s.endsWith("\n") { s = s.sub(0, s.len() - 1); }
    s.split("\n")
}

// fmtF is fmt's %.<prec>f of x.
fn fmtF(f64 x, int prec) : str { gofmt.formatFloat(eval.f64Bits(x), u8(102), prec) }

fn hasInt(view List<int> xs, int x) : bool {
    for y in xs {
        if y == x { return true; }
    }
    false
}

// fold is ir.Fold for the tests: the result and whether it is defined.
fn fold(int op, int t, int at, int aux, view List<int> a, ref bool ok) : int {
    var r = 0;
    ok = eval.fold(op, t, at, aux, a, ref r);
    r
}

fn fold1(int op, int t, int at, int aux, view List<int> a) : int {
    var ok = false;
    fold(op, t, at, aux, a, ref ok)
}

fn isNaNBits(int t, int x) : bool {
    if t == ir.F32 { return eval.isNaN(eval.f32From(x)); }
    if t == ir.F64 { return eval.isNaN(eval.f64From(x)); }
    false
}

// ---------------------------------------------------------------- opTester

// Differential tests: every scalar op is compiled in several operand forms
// (registers, immediates, folded loads, fused branches) and evaluated on
// many inputs; the results must match eval.fold, the reference semantics.

struct CallCase {
    str fname;
    ir.Sig sig;
    List<int> args;
    int want;
    bool nan;
    str desc;
}

struct OpTester {
    Mod m;
    util.StrMap fns;
    List<CallCase> cases;
}

fn newOpTester() : OpTester { OpTester { m: newMod(), fns: util.StrMap.new(), cases: List<CallCase>() } }

impl OpTester {
    // begin is the first half of Go's o.fn: it reports whether the
    // function name is new, and if so creates it (NoInline) and makes it
    // current; the caller then builds its body in the entry block.
    fn begin(ref self, str name, view List<int> params, int rt) : bool {
        if self.fns.get(name) >= 0 { return false; }
        ref self.fns.put(name, 1);
        let fi = ref self.m.newFunc(name, params, rt);
        self.m.m.funcs[fi].noInline = true;
        true
    }

    fn add(ref self, view str name, view ir.Sig s, view List<int> args, int want, view str desc) {
        var as = List<int>();
        for a in args { ref as.push(a); }
        ref self.cases.push(CallCase { fname: name, sig: s, args: as, want: eval.mask(s.ret, want), nan: isNaNBits(s.ret, want), desc: desc });
    }

    fn run(ref self, ref t.T tt) { ref self.runArch(ref tt, testArch()); }

    fn runArch(ref self, ref t.T tt, str arch) {
        // driver functions of 150 calls each
        let chunk = 150;
        var drivers = List<str>();
        var start = 0;
        while start < self.cases.len() {
            var end = start + chunk;
            if end > self.cases.len() { end = self.cases.len(); }
            let name = "driver{drivers.len()}";
            ref drivers.push(name);
            ref self.m.newFunc(name, List<int>(), ir.VOID);
            let b = self.m.entry();
            var k = start;
            while k < end {
                let c = self.cases[k];
                var args = List<int>();
                var i = 0;
                while i < c.sig.params.len() {
                    ref args.push(ref self.m.constBits(b, c.sig.params[i], c.args[i]));
                    i += 1;
                }
                let r = ref self.m.call(b, c.fname, c.sig, args);
                var bits = r;
                let rt = c.sig.ret;
                if rt == ir.F32 {
                    bits = ref self.m.op1(b, ir.OP_ZEXT, ir.I64, ref self.m.op1(b, ir.OP_BITCAST, ir.I32, r));
                } else if rt == ir.F64 {
                    bits = ref self.m.op1(b, ir.OP_BITCAST, ir.I64, r);
                } else if rt != ir.I64 && rt != ir.PTR {
                    bits = ref self.m.op1(b, ir.OP_ZEXT, ir.I64, r);
                }
                ref self.m.callPrintf(b, "%lx\n", [bits]);
                k += 1;
            }
            ref self.m.ret(b, -1);
            start = end;
        }
        let b = ref self.m.cmain();
        for d in drivers { ref self.m.call(b, d, sig(List<int>(), ir.VOID), List<int>()); }
        ref self.m.ret(b, ref self.m.ci(b, ir.I32, 0));
        var o = opts();
        o.arch = arch;
        let r = run(ref tt, ref self.m.m, o);
        if !r.ok { return; }
        if r.code != 0 {
            ref tt.errorf("exit code {r.code}");
            return;
        }
        let lines = splitLines(r.out);
        if lines.len() != self.cases.len() {
            ref tt.errorf("got {lines.len()} lines, want {self.cases.len()}");
            return;
        }
        var bad = 0;
        var i = 0;
        while i < self.cases.len() {
            let c = self.cases[i];
            var pok = false;
            let got = parseHex(lines[i], ref pok);
            if !pok {
                ref tt.errorf("bad output line {quote(lines[i])}");
                return;
            }
            var ok = got == c.want;
            if c.nan { ok = isNaNBits(c.sig.ret, got); }
            if !ok {
                bad += 1;
                if bad < 30 {
                    var as = "";
                    for a in c.args {
                        if as != "" { as = "{as} "; }
                        as = "{as}{hex(a)}";
                    }
                    ref tt.errorf("{c.fname} {c.desc}[{as}]: got 0x{hex(got)} want 0x{hex(c.want)}");
                }
            }
            i += 1;
        }
        if bad > 0 { ref tt.errorf("{bad} of {self.cases.len()} cases failed"); }
    }
}

fn intTypes() : List<int> { [ir.I8, ir.I16, ir.I32, ir.I64] }

fn intVectors(int t) : List<int> {
    let vs = [0, 1, -1, 2, 3, 5, 7, -7, 8, 10, 13, 100, -100, 127, -128, 255, 1000, -1000, 21845, 305419896, -305419896,
        2147483647, -2147483648, 81985529216486895, -9141386507638288912, 9223372036854775807, -9223372036854775807 - 1,
        63, 64, 65, 31, 32, 33, 15, 16, 17];
    var r = List<int>();
    for v in vs {
        let x = eval.mask(t, v);
        if !hasInt(r, x) { ref r.push(x); }
    }
    r
}

fn intPreds() : List<int> {
    [ir.PRED_EQ, ir.PRED_NE, ir.PRED_SLT, ir.PRED_SLE, ir.PRED_SGT, ir.PRED_SGE, ir.PRED_ULT, ir.PRED_ULE, ir.PRED_UGT, ir.PRED_UGE]
}

// typeName and opName spell types and ops as Go's String methods do.
fn tn(int t) : str { ir.typeName(t) }
fn on(int o) : str { ir.opName(o) }
fn pn(int p) : str { ir.predName(p) }

// ---------------------------------------------------------------- random

// Rng is a deterministic pseudo-random generator (splitmix64) standing in
// for Go's math/rand in the generated tests: the inputs differ from Go's,
// the checks do not.
struct Rng {
    int s;
}

fn newRng(int seed) : Rng { Rng { s: seed } }

impl Rng {
    fn u64(ref self) : int {
        self.s = self.s + -7046029254386353131;
        var z = self.s;
        z = (z ^ eval.lshr(z, 30)) * -4658895280553007687;
        z = (z ^ eval.lshr(z, 27)) * -7723592293110705685;
        z ^ eval.lshr(z, 31)
    }

    // intn is a number in [0, n).
    fn intn(ref self, int n) : int { eval.urem(ref self.u64(), n) }

    // int63 is a non-negative 63-bit number.
    fn int63(ref self) : int { eval.lshr(ref self.u64(), 1) }

    // int31 is a non-negative 31-bit number.
    fn int31(ref self) : int { eval.lshr(ref self.u64(), 33) }

    // float64 is a number in [0, 1).
    fn float64(ref self) : f64 { f64(eval.lshr(ref self.u64(), 11)) / f64(9007199254740992.0) }
}
