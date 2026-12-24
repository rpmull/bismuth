// be_wasm: the WebAssembly backend's instruction choice (mwasm): which
// functions keep their vectors in v128s, and what a VOp, a byte swap and
// a folded constant become. What the code computes is checked by running
// tests/run's programs under node (BIC_WEB=1 tests/runner.bi).

import tests.t;
import mir.ir;
import mir.parse;
import mir.verify;
import mwasm.wmod;
import mwasm.wsimd;

fn compiled(ref t.T tt, view str src) : List<u8> {
    var m = parse.parseModule(src);
    let e = verify.verifyModule(m);
    if e != "" { ref tt.errorf("invalid IR: {e}\n{src}"); }
    let out = wmod.compileModule(ref m, wmod.Options {}, List<str>());
    if out.err != "" { ref tt.errorf("{out.err}\n{src}"); }
    out.wasm
}

// countSeq is how often the bytes seq stand in code.
fn countSeq(view List<u8> code, view List<int> seq) : int {
    var n = 0;
    for i in 0..code.len() - seq.len() + 1 {
        var same = true;
        for k, x in seq {
            if int(code[i + k]) != x {
                same = false;
                break;
            }
        }
        if same { n += 1; }
    }
    n
}

// vopFunc is IR that loads the operands of VOp kind k on t vectors from
// memory and stores its result.
fn vopFunc(int k, int t) : str {
    let rt = if k == ir.VOP_TO64 { ir.I64 } else { t };
    var b = StrBuf.new();
    ref b.write("func @f(ptr, ptr) void \{\nb0:\n  v0:ptr = Param [0]\n  v1:ptr = Param [1]\n  v2:i64 = Const [3]\n");
    var args = "";
    for i in 0..ir.vopArgs(k) {
        let at = ir.vopTypes(k, rt, i);
        if at == ir.I64 && k != ir.VOP_FROM64 {
            args = "{args} v2";
        } else {
            ref b.write("  v{3 + i}:{ir.typeName(at)} = Load v0\n");
            args = "{args} v{3 + i}";
        }
    }
    ref b.write("  v9:{ir.typeName(rt)} = VOp [{k}]{args}\n  v10:void = Store v1 v9\n  Ret\n\}\n");
    b.str()
}

// TestWasmVops: every VOp on 16-byte vectors stays one on v128s but the
// CPU's SHA-256, AES and carry-less products.
fn TestWasmVops(ref t.T tt) {
    for k in 1..ir.VOP_COUNT {
        if k >= ir.VOP_GETLO && k <= ir.VOP_JOIN { continue; }   // I32X8's, gone after halve
        let src = vopFunc(k, ir.I32X4);
        let m = parse.parseModule(src);
        let e = verify.verifyModule(m);
        if e != "" {
            ref tt.errorf("{ir.vopName(k)}: invalid IR: {e}\n{src}");
            continue;
        }
        let want = !ir.vopSha(k) && !ir.vopAes(k) && k != ir.VOP_CLMULLO && k != ir.VOP_CLMULHI;
        if wsimd.lowerable(m.funcs[0]) != want { ref tt.errorf("{ir.vopName(k)}: lowerable {!want}, want {want}"); }
        compiled(ref tt, src);
    }
}

// TestWasmWide: a 32-byte vector is two v128s, not eight scalars.
fn TestWasmWide(ref t.T tt) {
    let w = compiled(ref tt, vopFunc(ir.VOP_ADD8, ir.I32X8));
    let n = countSeq(w, [0xFD, 110]);
    if n != 2 { ref tt.errorf("{n} i8x16.adds, want 2"); }
}

// TestWasmShuffle: a table lookup is an i8x16.swizzle of the indexes less
// bits 4 to 6, and one by constant indexes an i8x16.shuffle.
fn TestWasmShuffle(ref t.T tt) {
    let w = compiled(ref tt, vopFunc(ir.VOP_SHUF8, ir.I32X4));
    if countSeq(w, [0x8F, 0x8F, 0xFD, 78, 0xFD, 14]) != 1 { ref tt.errorf("no swizzle of masked indexes"); }
    // the bytes of each word reversed, but for the last, which is 0
    let c = compiled(ref tt, "func @f(ptr, ptr) void \{
b0:
  v0:ptr = Param [0]
  v1:ptr = Param [1]
  v2:i32x4 = Load v0
  v3:i32 = Const [66051]
  v4:i32 = Const [67438087]
  v5:i32 = Const [134810123]
  v6:i32 = Const [-2139062144]
  v7:i32x4 = VBuild v3 v4 v5 v6
  v8:i32x4 = VOp [45] v2 v7
  v9:void = Store v1 v8
  Ret
\}
");
    if countSeq(c, [0xFD, 13, 3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 16, 16, 16, 16]) != 1 { ref tt.errorf("no shuffle by the constant indexes"); }
    if countSeq(c, [0xFD, 14]) != 0 { ref tt.errorf("a swizzle by constant indexes"); }
}

// TestWasmBswap: a 32-bit byte swap is written where it is.
fn TestWasmBswap(ref t.T tt) {
    let w = compiled(ref tt, "func @f(ptr) i32 \{
b0:
  v0:ptr = Param [0]
  v1:i32 = Load v0
  v2:i32 = Bswap v1
  Ret v2
\}
");
    // i32.const 0x00FF00FF, i32.and, i32.const 24, i32.rotl
    let n = countSeq(w, [0x41, 0xFF, 0x81, 0xFC, 0x07, 0x71, 0x41, 24, 0x77]);
    if n != 1 { ref tt.errorf("{n} byte swaps in the module, want the one of @f"); }
}

fn register(ref t.Suite s) {
    ref s.add("TestWasmVops");
    ref s.add("TestWasmWide");
    ref s.add("TestWasmShuffle");
    ref s.add("TestWasmBswap");
}

fn run(view str name, ref t.T tt) : bool {
    match name {
        "TestWasmVops" => TestWasmVops(ref tt),
        "TestWasmWide" => TestWasmWide(ref tt),
        "TestWasmShuffle" => TestWasmShuffle(ref tt),
        "TestWasmBswap" => TestWasmBswap(ref tt),
        _ => { return false; },
    }
    true
}
