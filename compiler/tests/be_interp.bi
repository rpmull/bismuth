// be_interp: the code of an interpreter's loop, `loop { switch (*pc++) }`:
// each arm has its own jump through the one table (mbe/dispatch.bi), a
// switch on a byte has no extension and no check, and what a loop keeps of
// addresses in its frame is computed where it is used.

import tests.t;
import tests.be_help as h;
import mir.ir;
import mir.parse;
import mbe.backend;

const ARMS = 200;

// source is the module: @run runs the byte code at its first argument from
// 1: byte k < ARMS - 1 is acc * 3 + k, a byte of ARMS or more gives acc to
// @note, which stores it at two addresses in @run's frame, and adds 1000;
// ARMS - 1 returns acc and what the two hold.
fn source() : str {
    var b = StrBuf.new();
    ref b.write("func @note(ptr, ptr, i64) i64 noinline \{\nb0:\n  v0:ptr = Param [0]\n  v1:ptr = Param [1]\n  v2:i64 = Param [2]\n");
    ref b.write("  v3:void = Store v0 v2\n  v4:void = Store v1 v2\n  Ret v2\n\}\n\n");
    ref b.write("func @run(ptr) i64 noinline \{\nb0:\n  v0:ptr = Param [0]\n  v1:i64 = Const [1]\n  v2:i64 = Const [3]\n  v3:i64 = Const [1000]\n");
    ref b.write("  v4:ptr = Alloca [64, 8]\n  v5:i64 = Const [8]\n  v6:i64 = Const [40]\n  v7:ptr = PtrAdd v4 v5\n  v8:ptr = PtrAdd v4 v6\n  Plain -> b1\n");
    let base = 100;
    let last = 2 + ARMS;
    ref b.write("b1: <- b0");
    for k in 0..ARMS - 1 { ref b.write(" b{2 + k}"); }
    ref b.write(" b{last}\n  v9:ptr = Phi v0");
    for k in 0..ARMS { ref b.write(" v11"); }
    ref b.write("\n  v10:i64 = Phi v1");
    for k in 0..ARMS - 1 { ref b.write(" v{base + 3 * k + 2}"); }
    ref b.write(" v15\n  v11:ptr = PtrAdd v9 v1\n  v12:i8 = Load v9\n  v13:i32 = ZExt v12\n  Switch v13");
    for k in 0..ARMS { ref b.write(" [{k}]"); }
    ref b.write(" ->");
    for k in 0..ARMS - 1 { ref b.write(" b{2 + k}"); }
    ref b.write(" b{last + 1} b{last}\n");
    for k in 0..ARMS - 1 {
        let v = base + 3 * k;
        ref b.write("b{2 + k}: <- b1\n  v{v}:i64 = Const [{k}]\n  v{v + 1}:i64 = Mul v10 v2\n  v{v + 2}:i64 = Add v{v + 1} v{v}\n  Plain -> b1\n");
    }
    ref b.write("b{last}: <- b1\n  v14:i64 = Call @note (ptr, ptr, i64) i64 v7 v8 v10\n  v15:i64 = Add v14 v3\n  Plain -> b1\n");
    ref b.write("b{last + 1}: <- b1\n  v16:i64 = Load v7\n  v17:i64 = Load v8\n  v18:i64 = Add v16 v17\n  v19:i64 = Add v18 v10\n  Ret v19\n\}\n\n");
    ref b.write("func @main(i32, ptr) i32 cabi export \{\nb0:\n  v0:ptr = Alloca [8, 8]\n");
    let List<int> code = [5, 150, 7, 230, ARMS - 1];
    for i, c in code {
        let v = 10 + 4 * i;
        ref b.write("  v{v}:i64 = Const [{i}]\n  v{v + 1}:ptr = PtrAdd v0 v{v}\n  v{v + 2}:i8 = Const [{i8.wrap(c)}]\n  v{v + 3}:void = Store v{v + 1} v{v + 2}\n");
    }
    ref b.write("  v1:i64 = Call @run (ptr) i64 v0\n  v2:i64 = Const [127]\n  v3:i64 = And v1 v2\n  v4:i32 = Trunc v3\n  Ret v4\n\}\n");
    ref b.str()
}

fn register(ref t.Suite s) { ref s.add("TestInterpreterDispatch"); }

fn run(str name, ref t.T tt) : bool {
    if name == "TestInterpreterDispatch" { TestInterpreterDispatch(ref tt); return true; }
    false
}

fn TestInterpreterDispatch(ref t.T tt) {
    for arch in ["", "arm64"] {
        if arch == "" && h.testArch() == "arm64" { continue; }
        var o = h.opts();
        o.arch = arch;
        var m = parse.parseModule(source());
        var ok = true;
        let img = h.compileFor(ref tt, ref m, o, ref ok);
        if !ok { return; }
        let n = indirectJumps(img, arch);
        // the start of the loop is one more; a few other bytes may look so
        if n < ARMS { ref tt.errorf("{arch}: {n} jumps through the table for {ARMS} arms"); }
        // a table is 1 KB
        if img.len() > 100000 { ref tt.errorf("{arch}: {img.len()} bytes: has each jump a table of its own?"); }
        // -Os has one
        o.size = true;
        var small = parse.parseModule(source());
        let n1 = indirectJumps(h.compileFor(ref tt, ref small, o, ref ok), arch);
        if n1 > ARMS / 2 { ref tt.errorf("{arch} -Os: {n1} jumps through the table"); }
        // acc is 8, 174, 529, 1529; 529 + 529 + 1529 = 2587; & 127 = 27
        if arch == "" || h.nativeHost(arch) || h.lookPath("qemu-aarch64") != "" {
            var again = parse.parseModule(source());
            h.expectArch(ref tt, ref again, "", 27, arch);
        }
    }
}

// indirectJumps counts jmp reg (x86-64) or br Xn (arm64) in img.
fn indirectJumps(view List<u8> img, view str arch) : int {
    var n = 0;
    var i = 0;
    if arch == "arm64" {
        while i + 3 < img.len() {
            if img[i + 3] == u8(0xd6) && img[i + 2] == u8(0x1f) && int(img[i + 1]) < 4 && (int(img[i]) & 31) == 0 { n += 1; }
            i += 4;
        }
        return n;
    }
    while i + 1 < img.len() {
        if img[i] == u8(255) && int(img[i + 1]) >= 0xe0 && int(img[i + 1]) < 0xe8 { n += 1; }
        i += 1;
    }
    n
}
