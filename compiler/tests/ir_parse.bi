// ir_parse: the tests of compiler/ir/parse_test.go (the text format's
// round trip and errors) and of the interpreter it exercises.

import tests.t;
import mir.ir;
import mir.parse;
import mir.print as irp;
import mir.verify;
import mir.interp;
import std.os;
import std.os.process;

const SAMPLE_MODULE = "entry @main
lib \"libc.so.6\"
lib \"libm.so.6\"
global @msg size=7 align=1 ro data=\"hi %d\\n\\x00\"
global @tab size=16 align=8 data=\"\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x01\\x00\\x00\\x00\\x00\\x00\\x00\\x00\" reloc=0:@msg+2
global @bss size=64 align=16
global @stderr size=8 align=8 import lib=\"libc.so.6\"
import func @printf(ptr) i32 cabi variadic lib=\"libc.so.6\"
import func @bi_panic_index(i64, i64) void noreturn
import func @cstruct(ptr, ptr) void cabi retstruct=16:01 arg1=regs:16:10
import func @bigret(ptr, ptr) void cabi retmem arg1=mem:40
import func @hfas(ptr, ptr, ptr) void cabi retmem=32 rethfa=4xf64 arg1=regs:12:11 hfa1=3xf32 arg2=mem:16 align2=16 hfa2=2xf32@0.8
func @add(i64, i64) i64 inline \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Add v0 v1 ; add.bi:3:5
  Ret v2
\}
func @main() i32 export noinline \{
b0:
  v0:i64 = Const [42]
  v1:f64 = Const [1.5]
  v2:f64 = Const [-Inf]
  v3:f32 = Const [NaN]
  v4:ptr = Alloca [16, 8]
  v5:void = Store v4 v0
  v6:i64 = Call @add (i64, i64) i64 v0 v0
  v7:i1 = ICmp [slt] v0 v6
  v8:ptr = GlobalAddr @msg
  v9:i32 = Call @printf (ptr) i32 cabi variadic v8 v6
  v10:ptr = FuncAddr @add
  v11:i64 = CallInd (i64, i64) i64 v10 v0 v0
  v15:i64 = Const [3]
  v16:void = Call @cstruct (ptr, ptr) void cabi retstruct=16:01 arg1=regs:16:10 v4 v4 v4
  If v7 -> b1 b2 likely=-1
b1: <- b0
  Switch v6 [1] [-7] -> b2 b3 b2
b2: <- b0 b1 b1
  v12:i64 = Phi v0 v6 v11
  v13:i32 = Trunc v12
  Ret v13
b3: <- b1
  v14:void = Call @bi_panic_index (i64, i64) void v15 v15
  Unreachable
\}
";

fn TestParseRoundTrip(ref t.T t) {
    let m = parse.parseModule(SAMPLE_MODULE);
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    let s = irp.moduleString(m);
    if s != SAMPLE_MODULE {
        ref t.errorf("round trip mismatch:\n--- got\n{s}\n--- want\n{SAMPLE_MODULE}");
        return;
    }
    let m2 = parse.parseModule(s);
    if irp.moduleString(m2) != s {
        ref t.errorf("second round trip differs");
        return;
    }
    let c = m;
    if irp.moduleString(c) != s {
        ref t.errorf("clone differs");
        return;
    }
    let f = m.funcs[m.funcIndex("main")];
    if f.numValues() != 17 || f.numBlocks() != 4 {
        ref t.errorf("ids: {f.numValues()} values {f.numBlocks()} blocks");
        return;
    }
    let v0 = f.bValues[f.blocks[0]][0];
    if f.vUses[v0] != 7 { ref t.errorf("uses of v0 = {f.vUses[v0]}"); }
}

const UMULH_TEXT = "func @f(i64, i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Param [1]
  v2:i64 = UMulH v0 v1
  Ret v2
\}
";

// TestUMulH: UMulH prints and parses back, runs in the interpreter, and
// the verifier wants it on i64.
fn TestUMulH(ref t.T t) {
    let m = parse.parseModule(UMULH_TEXT);
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    let s = irp.moduleString(m);
    if s != UMULH_TEXT {
        ref t.errorf("round trip mismatch:\n--- got\n{s}\n--- want\n{UMULH_TEXT}");
        return;
    }
    let r = interp.interp(m, "f", [-1, -1]);
    if r.err != "" || r.r != -2 { ref t.errorf("UMulH -1 -1 = {r.r} {r.err}, want -2"); }
    let r2 = interp.interp(m, "f", [4294967296, 12884901888]);
    if r2.err != "" || r2.r != 3 { ref t.errorf("UMulH 2^32 3*2^32 = {r2.r} {r2.err}, want 3"); }
    let bad = parse.parseModule("func @g(i32, i32) i32 \{\nb0:\n  v0:i32 = Param [0]\n  v1:i32 = Param [1]\n  v2:i32 = UMulH v0 v1\n  Ret v2\n\}\n");
    if !verify.verifyModule(bad).contains("UMulH on i32") { ref t.errorf("verifier accepted UMulH on i32: {verify.verifyModule(bad)}"); }
}

const BAD_0 = "func @f() void \{\nb0:\n  v0:i64 = Bogus\n  Ret\n\}\n";
const BAD_1 = "func @f() void \{\nb0:\n  v0:i64 = Add v1 v2\n  Ret\n\}\n";
const BAD_2 = "func @f() void \{\nb0:\n  Plain -> b7\n\}\n";
const BAD_3 = "wat\n";

// The port's parser panics on errors (Go's Parse returns them, recovering
// its own panics), and a panic cannot be caught: the test runs each case in
// a child process (this test binary, selected by -run and the
// BI_IRTEST_PARSE variable) and expects it to die with the parser's
// message.
fn TestParseErrors(ref t.T t) {
    let bad = [BAD_0, BAD_1, BAD_2, BAD_3];
    let child = os.env("BI_IRTEST_PARSE") ?? "";
    if child != "" {
        var k = 0;
        while k < 4 {
            if child == "{k}" { parse.parseModule(bad[k]); }
            k += 1;
        }
        // parsed without an error
        os.exit(0);
    }
    var i = 0;
    while i < 4 {
        var argv = List<str>();
        ref argv.push(os.args()[0]);
        ref argv.push("-run");
        ref argv.push("TestParseErrors");
        var opts = process.Options {};
        opts.stdin = .discard;
        opts.stdout = .pipe;
        opts.stderr = .pipe;
        ref opts.setEnv("BI_IRTEST_PARSE", "{i}");
        match process.run(argv, opts) {
            Ok(r) => {
                if r.status.success() || !r.stderr.contains("ir.Parse") {
                    ref t.errorf("expected error for \"{bad[i]}\" (exit {r.status}, stderr {r.stderr})");
                }
            },
            Err(e) => { ref t.errorf("cannot run the child test process"); },
        }
        i += 1;
    }
}

fn TestInterpBasic(ref t.T t) {
    let src = "global @fmt size=20 align=1 ro data=\"v=%d %s %.2f %c %x\\n\\x00\"
global @str size=4 align=1 ro data=\"abc\\x00\"
import func @printf(ptr) i32 cabi variadic
func @sq(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Mul v0 v0
  Ret v1
\}
func @main(i64) i64 \{
b0:
  v0:i64 = Param [0]
  v1:i64 = Const [0]
  v2:i64 = Const [1]
  Plain -> b1
b1: <- b0 b2
  v3:i64 = Phi v1 v6
  v4:i64 = Phi v1 v7
  v5:i1 = ICmp [slt] v3 v0
  If v5 -> b2 b3
b2: <- b1
  v6:i64 = Add v3 v2
  v7:i64 = Call @sq (i64) i64 v6
  Plain -> b1
b3: <- b1
  v8:ptr = GlobalAddr @fmt
  v9:ptr = GlobalAddr @str
  v10:f64 = Const [3.14159]
  v11:i32 = Const [65]
  v12:i32 = Const [255]
  v13:i32 = Call @printf (ptr) i32 cabi variadic v8 v4 v9 v10 v11 v12
  Ret v4
\}
";
    let m = parse.parseModule(src);
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    let r = interp.interp(m, "main", [5]);
    if r.err != "" {
        ref t.errorf(r.err);
        return;
    }
    if r.r != 25 || r.out != "v=25 abc 3.14 A ff\n" { ref t.errorf("got {r.r} \"{r.out}\""); }
}

const TRAP_OOB = "func @f() i64 \{
b0:
  v0:ptr = Alloca [8, 8]
  v1:i64 = Const [8]
  v2:ptr = PtrAdd v0 v1
  v3:i64 = Load v2
  Ret v3
\}";
const TRAP_UNDEF_BRANCH = "func @f() i64 \{
b0:
  v0:i1 = Undef
  v1:i64 = Const [1]
  If v0 -> b1 b1
b1: <- b0 b0
  Ret v1
\}";
const TRAP_DIV0 = "func @f() i64 \{
b0:
  v0:i64 = Const [0]
  v1:i64 = SDiv v0 v0
  Ret v1
\}";
const TRAP_UNINIT_ADDR = "func @f() i64 \{
b0:
  v0:ptr = Alloca [8, 8]
  v1:ptr = Load v0
  v2:i64 = Load v1
  Ret v2
\}";
const TRAP_PANIC = "import func @bi_panic_index(i64, i64) void noreturn
func @f() i64 \{
b0:
  v0:i64 = Const [3]
  v1:void = Call @bi_panic_index (i64, i64) void v0 v0
  Unreachable
\}";

fn TestInterpTraps(ref t.T t) {
    let names = ["oob", "undef-branch", "div0", "uninit-addr", "panic"];
    let srcs = [TRAP_OOB, TRAP_UNDEF_BRANCH, TRAP_DIV0, TRAP_UNINIT_ADDR, TRAP_PANIC];
    var i = 0;
    while i < 5 {
        let m = parse.parseModule(srcs[i]);
        let e = verify.verifyModule(m);
        if e != "" {
            ref t.errorf("{names[i]}: {e}");
            return;
        }
        let r = interp.interp(m, "f", []);
        if r.err == "" {
            ref t.errorf("{names[i]}: expected trap");
        } else if !r.err.contains(":") {
            ref t.errorf("{names[i]}: odd error {r.err}");
        }
        i += 1;
    }
    // undef result
    let m = parse.parseModule("func @f() i64 \{
b0:
  v0:ptr = Alloca [8, 8]
  v1:i64 = Load v0
  Ret v1
\}");
    let r = interp.interp(m, "f", []);
    if r.err != "result is undef" { ref t.errorf("want undef result, got {r.err}"); }
}

fn truncSrc(int storeOff) : str {
    "func @f() i64 \{
b0:
  v0:ptr = Alloca [8, 8]
  v1:i64 = Const [{storeOff}]
  v2:ptr = PtrAdd v0 v1
  v3:i8 = Const [1]
  v4:void = Store v2 v3
  v5:i64 = Load v0
  v6:i1 = Trunc v5
  v7:i64 = Const [7]
  v8:i64 = Const [9]
  If v6 -> b1 b2
b1: <- b0
  Ret v7
b2: <- b0
  Ret v8
\}"
}

// A Trunc to i1 depends on byte 0 only: a flag byte loaded together with
// the uninitialised padding after it (as mixed-width SROA does for a
// nullable's has-byte) is defined, and one whose own byte is not set is not.
fn TestInterpTruncToI1(ref t.T t) {
    let m = parse.parseModule(truncSrc(0));
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    let r = interp.interp(m, "f", []);
    if r.err != "" || r.r != 7 {
        ref t.errorf("defined low byte: got {r.r} {r.err}");
        return;
    }
    let m2 = parse.parseModule(truncSrc(1));
    let r2 = interp.interp(m2, "f", []);
    if r2.err == "" || !r2.err.contains("undef") { ref t.errorf("undefined low byte: want a branch-on-undef trap, got {r2.err}"); }
}

fn TestInterpMemoryAndAtomics(ref t.T t) {
    let src = "import func @malloc(i64) ptr cabi
import func @free(ptr) void cabi
func @inc(ptr) void \{
b0:
  v0:ptr = Param [0]
  v1:i32 = Const [5]
  v2:i32 = AtomicAdd v0 v1
  Ret
\}
func @f() i32 \{
b0:
  v0:i64 = Const [16]
  v1:ptr = Call @malloc (i64) ptr cabi v0
  v2:i8 = Const [0]
  v3:void = Memset v1 v2 v0
  v4:ptr = FuncAddr @inc
  v5:void = CallInd (ptr) void v4 v1
  v6:void = CallInd (ptr) void v4 v1
  v7:i32 = Const [10]
  v8:i32 = Const [99]
  v9:i1 = AtomicCAS v1 v7 v8
  v10:i32 = Load v1
  v11:ptr = Alloca [16, 8]
  v12:void = Memcpy v11 v1 v0
  v13:void = Call @free (ptr) void cabi v1
  v14:i32 = Load v11
  v15:i32 = ZExt v9
  v16:i32 = Add v14 v15
  Switch v16 [100] -> b1 b2
b1: <- b0
  Ret v16
b2: <- b0
  v17:i32 = Const [-1]
  Ret v17
\}";
    let m = parse.parseModule(src);
    let e = verify.verifyModule(m);
    if e != "" {
        ref t.errorf(e);
        return;
    }
    let r = interp.interp(m, "f", []);
    if r.err != "" || r.r != 100 { ref t.errorf("got {r.r} {r.err}"); }
}

fn register(ref t.Suite s) {
    ref s.add("TestParseRoundTrip");
    ref s.add("TestParseErrors");
    ref s.add("TestInterpBasic");
    ref s.add("TestInterpTraps");
    ref s.add("TestInterpTruncToI1");
    ref s.add("TestInterpMemoryAndAtomics");
    ref s.add("TestUMulH");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestParseRoundTrip" { TestParseRoundTrip(ref tt); return true; }
    if name == "TestParseErrors" { TestParseErrors(ref tt); return true; }
    if name == "TestInterpBasic" { TestInterpBasic(ref tt); return true; }
    if name == "TestInterpTraps" { TestInterpTraps(ref tt); return true; }
    if name == "TestInterpTruncToI1" { TestInterpTruncToI1(ref tt); return true; }
    if name == "TestInterpMemoryAndAtomics" { TestInterpMemoryAndAtomics(ref tt); return true; }
    if name == "TestUMulH" { TestUMulH(ref tt); return true; }
    false
}
