// opt_alias: alias analysis of addresses that differ by multiples of an
// element size (stride disambiguation: fields of list elements, elements
// indexed by induction variables).

import tests.t;
import tests.opt_helpers as h;
import mir.ir;
import mir.parse;
import mir.analysis;
import mir.interp;
import mopt.opt;
import mopt.alias;

fn f32At(view ir.Func f, int p) : alias.Loc { alias.typedLoc(f, p, ir.F32) }

// Fields at different offsets modulo the element size never overlap,
// whatever the element indices; the same field of two elements, a field
// straddling into the next one or a stride that is not a multiple may.
fn TestAliasStrideFields(ref t.T t) {
    let c = opt.newCtx(parse.parseModule(ALIAS_FIELDS), 2, false);
    let f = c.m.funcs[0];
    let ai = alias.newInfo(c, f);
    // v8 = bs[i].pos (+0), v11 = bs[j].vel (+12), v13 = bs[i].mass (+24)
    if alias.mayAlias(ai, f, f32At(f, 8), f32At(f, 11)) { ref t.errorf("bs[i]+0 and bs[j]+12 (stride 28) may alias"); }
    if alias.mayAlias(ai, f, f32At(f, 13), f32At(f, 11)) { ref t.errorf("bs[i]+24 and bs[j]+12 (stride 28) may alias"); }
    if alias.mayAlias(ai, f, alias.loc(f, 8, 12), f32At(f, 11)) { ref t.errorf("bs[i]+0..12 and bs[j]+12 may alias"); }
    if !alias.mayAlias(ai, f, f32At(f, 8), f32At(f, 9)) { ref t.errorf("bs[i] and bs[j] proven apart"); }
    if !alias.mayAlias(ai, f, alias.loc(f, 9, 16), f32At(f, 20)) { ref t.errorf("bs[j]+0..16 and bs[i]+12 proven apart"); }
    if !alias.mayAlias(ai, f, f32At(f, 27), f32At(f, 11)) { ref t.errorf("bs[i]+28+12 (bs[i+1].vel) and bs[j]+12 proven apart"); }
    if !alias.mayAlias(ai, f, f32At(f, 17), f32At(f, 11)) { ref t.errorf("a[i*8]+12 and bs[j]+12 proven apart"); }
    // bs[i].mass through i*4*7 (shift, then multiply) is the same address
    if !alias.mustEqual(f, f32At(f, 13), f32At(f, 24)) { ref t.errorf("bs[i]+24 and (i<<2)*7+24 not the same address"); }
    if alias.mustEqual(f, f32At(f, 13), f32At(f, 20)) { ref t.errorf("bs[i]+24 and bs[i]+12 the same address"); }
}

// In j = i+1.., the elements of i and j are distinct: with the induction
// variables expanded, j*24 - i*24 is 24 + 24*(inner iterations) >= 24.
fn TestAliasInductionOrder(ref t.T t) {
    let c = opt.newCtx(parse.parseModule(ALIAS_PAIRS), 2, false);
    let f = c.m.funcs[0];
    let ai = alias.newInfoDom(c, f, analysis.dominators(f));
    // v12 = bs[i].vel, v16 = bs[j].vel
    let li = alias.typedLoc(f, 12, ir.I64);
    let lj = alias.typedLoc(f, 16, ir.I64);
    if alias.mayAlias(ai, f, li, lj) { ref t.errorf("bs[i] and bs[j] (j > i) may alias"); }
    // without the dominator tree induction variables stay opaque
    if !alias.mayAlias(alias.newInfo(c, f), f, li, lj) { ref t.errorf("bs[i] and bs[j] proven apart without induction variables"); }
    // j from i: the first inner iteration has j == i
    let c2 = opt.newCtx(parse.parseModule(ALIAS_PAIRS.replace("v13:i64 = Phi v9 v17", "v13:i64 = Phi v6 v17")), 2, false);
    let f2 = c2.m.funcs[0];
    let ai2 = alias.newInfoDom(c2, f2, analysis.dominators(f2));
    if !alias.mayAlias(ai2, f2, alias.typedLoc(f2, 12, ir.I64), alias.typedLoc(f2, 16, ir.I64)) { ref t.errorf("bs[i] and bs[j] (j >= i) proven apart"); }
}

// LICM hoists bs[i]'s loads out of the j loop and promotion keeps bs[i].vel
// in a register across it; the j loop is left with bs[j]'s accesses only,
// and the memory ends the same.
fn TestAliasPromoteStrided(ref t.T t) {
    let before = parse.parseModule(ALIAS_PAIRS);
    let m = h.runPasses(ref t, ALIAS_PAIRS, ["licm", "promote"]);
    if t.failed() { return; }
    let f = m.funcs[0];
    var loads = 0;
    var stores = 0;
    let lf = analysis.loops(f, analysis.dominators(f));
    for b in f.blocks {
        if lf.depthOf(b) != 2 { continue; }
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_LOAD { loads += 1; }
            if f.vOp[v] == ir.OP_STORE { stores += 1; }
        }
    }
    if loads != 2 || stores != 1 {
        ref t.errorf("inner loop: want 2 loads and 1 store (bs[j] only), got {loads} and {stores}:\n{h.funcText(m, f)}");
        return;
    }
    // j >= i: nothing may move
    let src2 = ALIAS_PAIRS.replace("v13:i64 = Phi v9 v17", "v13:i64 = Phi v6 v17");
    let m2 = h.runPasses(ref t, src2, ["licm", "promote"]);
    if t.failed() { return; }
    let f2 = m2.funcs[0];
    let lf2 = analysis.loops(f2, analysis.dominators(f2));
    var stores2 = 0;
    for b in f2.blocks {
        if lf2.depthOf(b) != 2 { continue; }
        for v in f2.bValues[b] {
            if f2.vOp[v] == ir.OP_STORE { stores2 += 1; }
        }
    }
    if stores2 != 2 { ref t.errorf("j >= i: bs[i].vel promoted:\n{h.funcText(m2, f2)}"); }
    for n in [0, 1, 2, 5] {
        if !samePairs(ref t, before, m, n) { return; }
        if !samePairs(ref t, parse.parseModule(src2), m2, n) { return; }
    }
}

// samePairs runs f over n elements in both modules and compares memory.
fn samePairs(ref t.T t, view ir.Module before, view ir.Module after, int n) : bool {
    var it0 = interp.newInterpreter(before);
    var it1 = interp.newInterpreter(after);
    let p0 = ref it0.alloc(24 * 6);
    let p1 = ref it1.alloc(24 * 6);
    var k = 0;
    while k < 18 {
        ref it0.writeInt(p0 + 8 * k, 8, k * k + 3);
        ref it1.writeInt(p1 + 8 * k, 8, k * k + 3);
        k += 1;
    }
    let r0 = h.icall(ref it0, before, "f", [p0, n]);
    let r1 = h.icall(ref it1, after, "f", [p1, n]);
    if r0.err != "" || r1.err != "" {
        ref t.errorf("n={n}: {r0.err} / {r1.err}");
        return false;
    }
    k = 0;
    while k < 18 {
        let a = ref it0.readInt(p0 + 8 * k, 8);
        let b = ref it1.readInt(p1 + 8 * k, 8);
        if a != b {
            ref t.errorf("n={n}: word {k}: {a} before, {b} after");
            return false;
        }
        k += 1;
    }
    true
}

fn register(ref t.Suite s) {
    ref s.add("TestAliasStrideFields");
    ref s.add("TestAliasInductionOrder");
    ref s.add("TestAliasPromoteStrided");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestAliasStrideFields" { TestAliasStrideFields(ref tt); return true; }
    if name == "TestAliasInductionOrder" { TestAliasInductionOrder(ref tt); return true; }
    if name == "TestAliasPromoteStrided" { TestAliasPromoteStrided(ref tt); return true; }
    false
}

// ---------------------------------------------------------------- sources

// f(bs, i, j): addresses into 28-byte elements (and one 8-byte array).
const ALIAS_FIELDS = "func @f(ptr, i64, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Param [2]
  v3:i64 = Const [28]
  v4:i64 = Mul v1 v3
  v6:i64 = Mul v3 v2
  v8:ptr = PtrAdd v0 v4
  v9:ptr = PtrAdd v0 v6
  v10:i64 = Const [12]
  v11:ptr = PtrAdd v9 v10
  v12:i64 = Const [24]
  v13:ptr = PtrAdd v8 v12
  v14:i64 = Const [3]
  v15:i64 = Shl v1 v14
  v16:ptr = PtrAdd v0 v15
  v17:ptr = PtrAdd v16 v10
  v18:i64 = Const [2]
  v19:i64 = Shl v1 v18
  v20:ptr = PtrAdd v8 v10
  v21:i64 = Const [7]
  v22:i64 = Mul v19 v21
  v23:ptr = PtrAdd v0 v22
  v24:ptr = PtrAdd v23 v12
  v25:i64 = Add v4 v3
  v26:ptr = PtrAdd v0 v25
  v27:ptr = PtrAdd v26 v10
  v28:i64 = Const [0]
  Ret v28
\}";

// f(bs, n): for i, for j in i+1..n: bs[i].vel += bs[j].pos; bs[j].vel -= bs[i].pos,
// over 24-byte elements {pos @0, vel @8, mass @16} of i64, with the
// element offsets strength-reduced into induction variables.
const ALIAS_PAIRS = "func @f(ptr, i64) i64 \{
b0:
  v0:ptr = Param [0]
  v1:i64 = Param [1]
  v2:i64 = Const [0]
  v3:i64 = Const [1]
  v4:i64 = Const [24]
  Plain -> b1
b1: <- b0 b4
  v5:i64 = Phi v2 v20
  v6:i64 = Phi v2 v21
  v7:i64 = Add v5 v3
  v8:i1 = ICmp [slt] v7 v1
  If v8 -> b2 b5
b2: <- b1
  v9:i64 = Mul v7 v4
  v10:ptr = PtrAdd v0 v6
  v11:i64 = Const [8]
  v12:ptr = PtrAdd v10 v11
  Plain -> b3
b3: <- b2 b3
  v13:i64 = Phi v9 v17
  v14:i64 = Phi v7 v18
  v15:ptr = PtrAdd v0 v13
  v16:ptr = PtrAdd v15 v11
  v22:i64 = Load v12
  v23:i64 = Load v15
  v24:i64 = Add v22 v23
  v25:void = Store v12 v24
  v26:i64 = Load v16
  v27:i64 = Load v10
  v28:i64 = Sub v26 v27
  v29:void = Store v16 v28
  v17:i64 = Add v13 v4
  v18:i64 = Add v14 v3
  v19:i1 = ICmp [slt] v18 v1
  If v19 -> b3 b4
b4: <- b3
  v20:i64 = Add v5 v3
  v21:i64 = Add v6 v4
  Plain -> b1
b5: <- b1
  Ret v2
\}";
