// mwasm.wfunc: one IR function to a WebAssembly function body.
//
// Control flow is made structured with Ramsey's "Beyond Relooper"
// (dominator-tree) algorithm: a block with two or more forward
// predecessors (a merge) is the code after a wasm `block` its dominator
// opens, a loop header is wrapped in a `loop`, and every other block is
// emitted inline at its one forward predecessor's branch. Phis are wasm
// locals written on the edge, before the branch, as a parallel copy (all
// arguments pushed, then the locals set). An irreducible function (a back
// edge whose target does not dominate its source) is emitted as a loop
// around a br_table over a label local instead.
//
// Values: constants, addresses and parameters are rematerialized at each
// use; a value used once, in its own block, is folded into its user's
// expression when moving it there keeps the order of every load, store,
// call and trap (as LLVM's WebAssemblyRegStackify does); the rest live in
// locals. Pointers are i32 (wasm32) while the IR keeps them 8 bytes in
// memory: a pointer is loaded with i32.load (the low half of its slot)
// and stored as an i64. i1, i8 and i16 values are held zero-extended in
// an i32, as the IR's canonical bits are.

import util;
import mir.ir;
import mir.analysis;
import mwasm.wbin as wb;
import mwasm.wsimd as ws;

// value classes for reordering
const CLS_PURE = 0;
const CLS_READ = 1;
const CLS_EFFECT = 2;

// control stack entries
const CT_LOOP = 0;
const CT_BLOCK = 1;
const CT_IF = 2;
const CT_PLAIN = 3;

// Mod is what a function body needs from the module: function indices,
// addresses, table slots, type indices and the runtime's helpers.
struct Mod {
    util.StrMap funcIdx;
    util.StrMap globalAddr;
    util.StrMap tableIdx;
    // C functions the backend implements itself (memcpy, sqrt, ...)
    util.StrMap builtin;
    List<bool> funcVariadic;   // by wasm function index (imports first)
    List<int> funcFixed;       // a variadic import's fixed parameter count
    int spGlobal = 0;
    // interned function types: key -> index, with each type's encoding
    util.StrMap typeIdx;
    List<wb.Buf> types;
    // helpers (wasm function indices)
    int hMemcmp = -1;
    int hStrlen = -1;
    int hUmulh = -1;
    int hBswap64 = -1;
    int hRound64 = -1;
    int hRound32 = -1;
    List<str> errors;
}

fn newMod() : Mod {
    Mod {
        funcIdx: util.StrMap.new(), globalAddr: util.StrMap.new(), tableIdx: util.StrMap.new(), builtin: util.StrMap.new(), funcVariadic: List<bool>(),
        funcFixed: List<int>(), typeIdx: util.StrMap.new(), types: List<wb.Buf>(), errors: List<str>(),
    }
}

// wt is the wasm value type of an IR type.
fn wt(int t) : int {
    if t == ir.I64 { return wb.T_I64; }
    if t == ir.F32 { return wb.T_F32; }
    if t == ir.F64 { return wb.T_F64; }
    if ir.isVec(t) { return wb.T_V128; }
    wb.T_I32
}

impl Mod {
    // typeOf interns the function type (params) -> (results).
    fn typeOf(ref self, view List<int> params, view List<int> results) : int {
        var key = StrBuf.new();
        for p in params { ref key.write("{p},"); }
        ref key.write(":");
        for r in results { ref key.write("{r},"); }
        let k = key.str();
        let have = self.typeIdx.get(k);
        if have >= 0 { return have; }
        var b = wb.Buf.new();
        ref b.byte(0x60);
        ref b.u32(params.len());
        for p in params { ref b.byte(p); }
        ref b.u32(results.len());
        for r in results { ref b.byte(r); }
        let i = self.types.len();
        ref self.types.push(b);
        ref self.typeIdx.put(k, i);
        i
    }

    // sigType is the type of an IR signature (variadic: one more i32, the
    // address of the extra arguments).
    fn sigType(ref self, view ir.Sig s) : int {
        var ps = List<int>();
        for p in s.params { ref ps.push(wt(p)); }
        // a C struct result: the caller's buffer, a trailing argument
        if s.retStruct { ref ps.push(wb.T_I32); }
        if s.variadic { ref ps.push(wb.T_I32); }
        var rs = List<int>();
        if s.ret != ir.VOID { ref rs.push(wt(s.ret)); }
        ref self.typeOf(ps, rs)
    }
}

struct Gen {
    // per value
    List<int> uses;
    List<int> pos;
    List<int> local;
    List<bool> inl;
    List<int> cls;       // its class with the operands folded into it (stackify)
    List<int> allocaOff;
    // per block
    List<int> rpoNum;
    List<bool> loopHead;
    List<bool> merge;
    List<List<int>> mergeKids;
    // locals past the parameters, by wasm type
    List<int> localTypes;
    int nParams = 0;
    int fpLocal = -1;
    int frameSize = 0;
    int vaOff = 0;
    int labelLocal = -1;
    // scratch locals by wasm type (index), one per type for helpers. Any
    // emitValue or addrOf may overwrite them: evaluate first, then set
    List<int> scratch;
    List<int> scratch2;
    // control stack
    List<int> ctKind;
    List<int> ctBlock;
    // irreducible: dispatch index of each block
    bool dispatch = false;
    List<int> dispIdx;
    wb.Buf out;
    str err = "";
}

fn ints(int n, int v) : List<int> { util.ints(n, v) }

fn newGen(view ir.Func f) : Gen {
    let nv = f.numValues();
    let nb = f.numBlocks();
    var mk = List<List<int>>.withCapacity(nb);
    for i in 0..nb { ref mk.push(List<int>()); }
    Gen {
        uses: ints(nv, 0), pos: ints(nv, -1), local: ints(nv, -1), inl: util.bools(nv, false), cls: ints(nv, CLS_PURE), allocaOff: ints(nv, -1),
        rpoNum: ints(nb, -1), loopHead: util.bools(nb, false), merge: util.bools(nb, false), mergeKids: mk,
        localTypes: List<int>(), scratch: ints(6, -1), scratch2: ints(6, -1), ctKind: List<int>(), ctBlock: List<int>(),
        dispIdx: ints(nb, -1), out: wb.Buf.new(),
    }
}

// ---------------------------------------------------------------- classification

fn isFree(view ir.Func f, int v) : bool {
    let o = f.vOp[v];
    o == ir.OP_CONST || o == ir.OP_UNDEF || o == ir.OP_GLOBALADDR || o == ir.OP_FUNCADDR || o == ir.OP_PARAM || o == ir.OP_ALLOCA
}

fn classOf(view ir.Func f, int v) : int {
    let o = f.vOp[v];
    if ir.hasSideEffects(o) { return CLS_EFFECT; }
    if o == ir.OP_LOAD || o == ir.OP_SDIV || o == ir.OP_UDIV || o == ir.OP_SREM || o == ir.OP_UREM { return CLS_READ; }
    CLS_PURE
}

// emitted reports whether v is computed at its own position in its block
// (not folded into a user, not rematerialized, not dead).
fn emittedAtPos(view ir.Func f, view Gen g, int v) : bool {
    if g.inl[v] || isFree(f, v) || f.vOp[v] == ir.OP_PHI { return false; }
    if g.uses[v] == 0 && classOf(f, v) == CLS_PURE { return false; }
    true
}

// resolve follows Copy values to the value they copy.
fn resolve(view ir.Func f, int v0) : int {
    var v = v0;
    var n = 0;
    while f.vOp[v] == ir.OP_COPY && n < 100000 {
        v = f.vArgs[v][0];
        n += 1;
    }
    v
}

impl Gen {
    fn newLocal(ref self, int t) : int {
        let i = self.nParams + self.localTypes.len();
        ref self.localTypes.push(t);
        i
    }

    fn scratchOf(ref self, int t, bool second) : int {
        let k = t - wb.T_V128;   // 0..4 for v128..i32
        if second {
            if self.scratch2[k] < 0 { self.scratch2[k] = ref self.newLocal(t); }
            return self.scratch2[k];
        }
        if self.scratch[k] < 0 { self.scratch[k] = ref self.newLocal(t); }
        self.scratch[k]
    }
}

// ---------------------------------------------------------------- analysis

fn countUses(view ir.Func f, ref Gen g) {
    for b in f.blocks {
        for i, v in f.bValues[b] {
            g.pos[v] = i;
            for a in f.vArgs[v] {
                let r = resolve(f, a);
                g.uses[r] += 1;
            }
        }
        for c in f.bControls[b] {
            let r = resolve(f, c);
            g.uses[r] += 1;
        }
    }
}

// operandsOf are v's operands in the order emitOp and emitVec evaluate
// them: a select's condition comes after its two values.
fn operandsOf(view ir.Func f, int v) : List<int> {
    let as = f.vArgs[v];
    if f.vOp[v] == ir.OP_SELECT { return [as[1], as[2], as[0]]; }
    as
}

// stackify decides which of u's operands are folded into it. posU is u's
// position in block b (the block's length for its control). again: u's
// operands were decided before, at u's own turn, and u is now folded into
// its user. An operand left at its position then may have been kept there
// by a sibling that is folded by now and no longer shows (a call before a
// load that u evaluates first), so only a pure one can still follow.
fn stackify(view ir.Func f, ref Gen g, int b, view List<int> args, int posU, bool again) {
    // the inlined trees of later operands: their lowest position and class
    var List<int> laterMin = List<int>();
    var List<int> laterCls = List<int>();
    var k = args.len() - 1;
    while k >= 0 {
        let a = resolve(f, args[k]);
        k -= 1;
        if isFree(f, a) || g.inl[a] || g.uses[a] != 1 || f.vBlock[a] != b || f.vOp[a] == ir.OP_PHI { continue; }
        if f.vType[a] == ir.VOID || g.pos[a] < 0 || g.pos[a] >= posU { continue; }
        // inline a tentatively, with its own operands
        var marks = List<int>();
        g.inl[a] = true;
        ref marks.push(a);
        var tMin = g.pos[a];
        var tCls = classOf(f, a);
        stackifyTree(f, ref g, b, a, ref marks, ref tMin, ref tCls);
        // what a's tree now moves past: the values emitted at their
        // positions between a and u
        var sCls = CLS_PURE;
        var any = false;
        var p = g.pos[a] + 1;
        while p < posU {
            let w = f.bValues[b][p];
            if emittedAtPos(f, g, w) {
                any = true;
                let c = g.cls[w];
                if c > sCls { sCls = c; }
            }
            p += 1;
        }
        var ok = tCls == CLS_PURE || (!again && (!any || (tCls == CLS_READ && sCls != CLS_EFFECT) || (tCls == CLS_EFFECT && sCls == CLS_PURE)));
        // later operands' trees run after a's now: those that ran before a
        // must not conflict with it
        var j = 0;
        while ok && j < laterMin.len() {
            if laterMin[j] < tMin {
                let lc = laterCls[j];
                if (lc == CLS_EFFECT && tCls != CLS_PURE) || (tCls == CLS_EFFECT && lc != CLS_PURE) { ok = false; }
            }
            j += 1;
        }
        if !ok {
            for m in marks { g.inl[m] = false; }
            continue;
        }
        ref laterMin.push(tMin);
        ref laterCls.push(tCls);
    }
}

fn stackifyTree(view ir.Func f, ref Gen g, int b, int a, ref List<int> marks, ref int tMin, ref int tCls) {
    // operands of a, decided against a's position
    stackify(f, ref g, b, operandsOf(f, a), g.pos[a], true);
    // collect what stackify marked (it does not report): scan a's args
    collectTree(f, g, a, ref marks, ref tMin, ref tCls);
}

fn collectTree(view ir.Func f, view Gen g, int a, ref List<int> marks, ref int tMin, ref int tCls) {
    for x0 in f.vArgs[a] {
        let x = resolve(f, x0);
        if !g.inl[x] || isFree(f, x) { continue; }
        if !marks.contains(x) { ref marks.push(x); }
        if g.pos[x] < tMin { tMin = g.pos[x]; }
        let c = classOf(f, x);
        if c > tCls { tCls = c; }
        collectTree(f, g, x, ref marks, ref tMin, ref tCls);
    }
}

fn analyzeCF(view ir.Func f, ref Gen g, view analysis.DomTree dt, view List<int> order) {
    for i, b in order { g.rpoNum[b] = i; }
    for b in order {
        var fwd = 0;
        for p in f.bPreds[b] {
            if g.rpoNum[p] < 0 { continue; }
            if g.rpoNum[p] >= g.rpoNum[b] {
                g.loopHead[b] = true;
                if !dt.dominates(b, p) { g.dispatch = true; }
            } else {
                fwd += 1;
            }
        }
        if fwd >= 2 { g.merge[b] = true; }
    }
    // each block's merge children in the dominator tree, highest RPO first
    for b in order {
        var kids = List<int>();
        for c in dt.childrenOf(b) {
            if g.rpoNum[c] >= 0 && g.merge[c] { ref kids.push(c); }
        }
        // insertion sort by descending rpo
        var i = 1;
        while i < kids.len() {
            let x = kids[i];
            var j = i - 1;
            while j >= 0 && g.rpoNum[kids[j]] < g.rpoNum[x] {
                kids[j + 1] = kids[j];
                j -= 1;
            }
            kids[j + 1] = x;
            i += 1;
        }
        g.mergeKids[b] = kids;
    }
}

// ---------------------------------------------------------------- emission helpers

impl Gen {
    fn op(ref self, int o) { ref self.out.byte(o); }
    fn i32c(ref self, int x) { ref self.out.byte(wb.OP_I32_CONST); ref self.out.s64(ir.normInt(ir.I32, x)); }
    fn i64c(ref self, int x) { ref self.out.byte(wb.OP_I64_CONST); ref self.out.s64(x); }
    fn lget(ref self, int l) {
        if l < 0 && self.err == "" { self.err = "internal: local.get of no local"; }
        ref self.out.byte(wb.OP_LOCAL_GET);
        ref self.out.u32(l);
    }
    fn lset(ref self, int l) {
        if l < 0 && self.err == "" { self.err = "internal: local.set of no local"; }
        ref self.out.byte(wb.OP_LOCAL_SET);
        ref self.out.u32(l);
    }
    fn ltee(ref self, int l) {
        if l < 0 && self.err == "" { self.err = "internal: local.tee of no local"; }
        ref self.out.byte(wb.OP_LOCAL_TEE);
        ref self.out.u32(l);
    }
    fn mem(ref self, int o, int align, int off) {
        ref self.out.byte(o);
        ref self.out.memarg(align, off);
    }
    // atomic is a threads-proposal memory instruction (0xFE sub).
    fn atomic(ref self, int sub, int align, int off) {
        ref self.out.byte(0xFE);
        ref self.out.u32(sub);
        ref self.out.memarg(align, off);
    }

    fn zeroOf(ref self, int t) {
        let w = wt(t);
        if w == wb.T_V128 {
            ws.simd(ref self.out, ws.V_CONST);
            for i in 0..16 { ref self.out.byte(0); }
        } else if w == wb.T_I64 {
            ref self.i64c(0);
        } else if w == wb.T_F32 {
            ref self.out.byte(wb.OP_F32_CONST);
            ref self.out.f32bits(0);
        } else if w == wb.T_F64 {
            ref self.out.byte(wb.OP_F64_CONST);
            ref self.out.f64bits(0);
        } else {
            ref self.i32c(0);
        }
    }

    // maskTo masks the i32 on the stack to the width of narrow type t.
    fn maskTo(ref self, int t) {
        if t == ir.I1 {
            ref self.i32c(1);
            ref self.op(wb.OP_I32_AND);
        } else if t == ir.I8 {
            ref self.i32c(255);
            ref self.op(wb.OP_I32_AND);
        } else if t == ir.I16 {
            ref self.i32c(65535);
            ref self.op(wb.OP_I32_AND);
        }
    }

    // sextNarrow sign-extends the narrow (zero-extended) i32 on the stack
    // of type t to all 32 bits.
    fn sextNarrow(ref self, int t) {
        if t == ir.I8 {
            ref self.op(wb.OP_I32_EXTEND8_S);
        } else if t == ir.I16 {
            ref self.op(wb.OP_I32_EXTEND16_S);
        } else if t == ir.I1 {
            // 0 or 1 -> 0 or -1
            let s = ref self.scratchOf(wb.T_I32, false);
            ref self.lset(s);
            ref self.i32c(0);
            ref self.lget(s);
            ref self.op(wb.OP_I32_SUB);
        }
    }
}

fn isNarrow(int t) : bool { t == ir.I1 || t == ir.I8 || t == ir.I16 }

// ---------------------------------------------------------------- values

// emitValue pushes the value v.
fn emitValue(view ir.Func f, ref Gen g, ref Mod m, int v0) {
    let v = resolve(f, v0);
    let o = f.vOp[v];
    if o == ir.OP_CONST {
        emitConst(f, ref g, v);
        return;
    }
    if o == ir.OP_UNDEF {
        ref g.zeroOf(f.vType[v]);
        return;
    }
    if o == ir.OP_PARAM {
        ref g.lget(f.vAuxInt[v]);
        return;
    }
    if o == ir.OP_GLOBALADDR {
        let a = m.globalAddr.get(f.vSym[v]);
        if a < 0 {
            ref m.errors.push("{f.name}: unknown global {f.vSym[v]}");
            ref g.i32c(0);
            return;
        }
        ref g.i32c(a + f.vAuxInt[v]);
        return;
    }
    if o == ir.OP_FUNCADDR {
        let t = m.tableIdx.get(f.vSym[v]);
        if t < 0 {
            ref m.errors.push("{f.name}: function {f.vSym[v]} has no table slot");
            ref g.i32c(0);
            return;
        }
        ref g.i32c(t);
        return;
    }
    if o == ir.OP_ALLOCA {
        ref g.lget(g.fpLocal);
        if g.allocaOff[v] != 0 {
            ref g.i32c(g.allocaOff[v]);
            ref g.op(wb.OP_I32_ADD);
        }
        return;
    }
    if g.inl[v] {
        emitOp(f, ref g, ref m, v);
        return;
    }
    if g.local[v] < 0 {
        ref m.errors.push("{f.name}: v{v} ({ir.opName(o)}) has no local");
        ref g.zeroOf(f.vType[v]);
        return;
    }
    ref g.lget(g.local[v]);
}

fn emitConst(view ir.Func f, ref Gen g, int v) {
    let t = f.vType[v];
    if t == ir.F32 {
        ref g.out.byte(wb.OP_F32_CONST);
        ref g.out.f32bits(ir.float32Bits(f.vAuxFloat[v]));
    } else if t == ir.F64 {
        ref g.out.byte(wb.OP_F64_CONST);
        ref g.out.f64bits(ir.float64Bits(f.vAuxFloat[v]));
    } else if t == ir.I64 {
        ref g.i64c(f.vAuxInt[v]);
    } else {
        ref g.i32c(ir.mask(t, f.vAuxInt[v]));
    }
}

// addrOf pushes the base of address p and returns the constant offset to
// put in the memory access's memarg.
fn addrOf(view ir.Func f, ref Gen g, ref Mod m, int p0) : int {
    var p = resolve(f, p0);
    var off = 0;
    loop {
        let o = f.vOp[p];
        if o == ir.OP_ALLOCA {
            ref g.lget(g.fpLocal);
            return off + g.allocaOff[p];
        }
        if o == ir.OP_GLOBALADDR {
            let a = m.globalAddr.get(f.vSym[p]);
            if a >= 0 {
                ref g.i32c(0);
                return off + a + f.vAuxInt[p];
            }
        }
        if o == ir.OP_PTRADD && g.inl[p] {
            let c = resolve(f, f.vArgs[p][1]);
            if f.vOp[c] == ir.OP_CONST {
                let k = f.vAuxInt[c];
                if k >= 0 && off + k < 1073741824 {
                    off += k;
                    p = resolve(f, f.vArgs[p][0]);
                    continue;
                }
            }
        }
        break;
    }
    emitValue(f, ref g, ref m, p);
    off
}

// emitOffset pushes an i64 offset operand as i32 (ptr arithmetic).
fn emitIndex(view ir.Func f, ref Gen g, ref Mod m, int x0) {
    let x = resolve(f, x0);
    let t = f.vType[x];
    if f.vOp[x] == ir.OP_CONST {
        ref g.i32c(f.vAuxInt[x]);
        return;
    }
    if t != ir.I64 {
        emitValue(f, ref g, ref m, x);
        return;
    }
    // wrap(ext(i32 y)) is y
    if g.inl[x] && (f.vOp[x] == ir.OP_SEXT || f.vOp[x] == ir.OP_ZEXT) && f.vType[f.vArgs[x][0]] == ir.I32 {
        emitValue(f, ref g, ref m, f.vArgs[x][0]);
        return;
    }
    emitValue(f, ref g, ref m, x);
    ref g.op(wb.OP_I32_WRAP_I64);
}

fn loadOp(int t) : (int, int) {
    match t {
        1 => (wb.OP_I32_LOAD8_U, 0),
        2 => (wb.OP_I32_LOAD8_U, 0),
        3 => (wb.OP_I32_LOAD16_U, 1),
        4 => (wb.OP_I32_LOAD, 2),
        5 => (wb.OP_I64_LOAD, 3),
        6 => (wb.OP_F32_LOAD, 2),
        7 => (wb.OP_F64_LOAD, 3),
        8 => (wb.OP_I32_LOAD, 2),
        _ => (-1, 0),
    }
}

fn storeOp(int t) : (int, int) {
    match t {
        1 => (wb.OP_I32_STORE8, 0),
        2 => (wb.OP_I32_STORE8, 0),
        3 => (wb.OP_I32_STORE16, 1),
        4 => (wb.OP_I32_STORE, 2),
        5 => (wb.OP_I64_STORE, 3),
        6 => (wb.OP_F32_STORE, 2),
        7 => (wb.OP_F64_STORE, 3),
        8 => (wb.OP_I64_STORE, 3),
        _ => (-1, 0),
    }
}

// pushPair evaluates vectors a and b into the two v128 scratch locals,
// which hold them until the next vector is evaluated.
fn pushPair(view ir.Func f, ref Gen g, ref Mod m, int a, int b) : (int, int) {
    let sx = ref g.scratchOf(wb.T_V128, false);
    let sy = ref g.scratchOf(wb.T_V128, true);
    // both first: evaluating b may use the scratch locals itself
    emitValue(f, ref g, ref m, a);
    emitValue(f, ref g, ref m, b);
    ref g.lset(sy);
    ref g.lset(sx);
    (sx, sy)
}

// emitVop emits a VOp on 16-byte vectors (wsimd.vopOK).
fn emitVop(view ir.Func f, ref Gen g, ref Mod m, int v) {
    let k = f.vAuxInt[v];
    let args = f.vArgs[v];
    let one = ws.vop1(k);
    if one >= 0 {
        emitValue(f, ref g, ref m, args[0]);
        if ir.vopShift(k) {
            // the instruction takes the amount mod the lanes' bits
            emitIndex(f, ref g, ref m, args[1]);
        } else if args.len() > 1 {
            emitValue(f, ref g, ref m, args[1]);
        }
        ws.simd(ref g.out, one);
        return;
    }
    if k == ir.VOP_FROM64 {
        let a = resolve(f, args[0]);
        if g.inl[a] && f.vOp[a] == ir.OP_LOAD {
            let off = addrOf(f, ref g, ref m, f.vArgs[a][0]);
            ws.simd(ref g.out, ws.V_LOAD64_ZERO);
            ref g.out.memarg(0, off);
            return;
        }
        ref g.zeroOf(ir.I32X4);
        emitValue(f, ref g, ref m, a);
        ws.simd(ref g.out, ws.V_I64X2_REPLACE);
        ref g.out.byte(0);
        return;
    }
    if k == ir.VOP_TO64 {
        emitValue(f, ref g, ref m, args[0]);
        ws.simd(ref g.out, ws.V_I64X2_EXTRACT);
        ref g.out.byte(0);
        return;
    }
    if ir.vopByteShift(k) {
        emitValue(f, ref g, ref m, args[0]);
        ref g.zeroOf(ir.I32X4);
        ws.shuffle(ref g.out, ws.vopShuffle(k, ir.vopByteCount(f, v)));
        return;
    }
    if k == ir.VOP_ALIGNR || (k >= ir.VOP_ZIPLO8 && k <= ir.VOP_ZIPHI16) {
        emitValue(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        if k == ir.VOP_ALIGNR {
            // the pair is args[1] (low), args[0]: indexes 16..31 are the low one's
            var bs = List<int>();
            for i in ws.vopShuffle(k, ir.vopByteCount(f, v)) { ref bs.push(i ^ 16); }
            ws.shuffle(ref g.out, bs);
        } else {
            ws.shuffle(ref g.out, ws.vopShuffle(k, 0));
        }
        return;
    }
    if k == ir.VOP_SHUF8 {
        // swizzle gives 0 for every index past 15, pshufb only for those
        // with bit 7 set: bits 4 to 6 go first
        emitValue(f, ref g, ref m, args[0]);
        var bs = ws.constBytes(f, resolve(f, args[1]));
        if bs.len() == 16 {
            for i in 0..16 { bs[i] = if bs[i] >= 128 { 16 } else { bs[i] & 15 }; }
            ref g.zeroOf(ir.I32X4);
            ws.shuffle(ref g.out, bs);
            return;
        }
        emitValue(f, ref g, ref m, args[1]);
        for i in 0..16 { ref bs.push(0x8F); }
        ws.vconst(ref g.out, bs);
        ws.simd(ref g.out, ws.V_AND);
        ws.simd(ref g.out, ws.V_I8X16_SWIZZLE);
        return;
    }
    // the rest read their operands twice
    let (sx, sy) = pushPair(f, ref g, ref m, args[0], args[1]);
    if k == ir.VOP_HADD16 || k == ir.VOP_HADD32 {
        let w = if k == ir.VOP_HADD16 { 2 } else { 4 };
        ref g.lget(sx);
        ref g.lget(sy);
        ws.shuffle(ref g.out, ws.everyOther(w, false));
        ref g.lget(sx);
        ref g.lget(sy);
        ws.shuffle(ref g.out, ws.everyOther(w, true));
        ws.simd(ref g.out, if w == 2 { ws.V_I16X8_ADD } else { ws.V_I32X4_ADD });
    } else if k == ir.VOP_MULHIS16 {
        // the odd halves of the two vectors of 32-bit products
        ref g.lget(sx);
        ref g.lget(sy);
        ws.simd(ref g.out, ws.V_I32X4_EXTMUL_LOW_I16X8_S);
        ref g.lget(sx);
        ref g.lget(sy);
        ws.simd(ref g.out, ws.V_I32X4_EXTMUL_HIGH_I16X8_S);
        ws.shuffle(ref g.out, ws.everyOther(2, true));
    } else if k == ir.VOP_MULU32 {
        // each 64-bit lane's low word, side by side in the low half
        ref g.lget(sx);
        ref g.lget(sx);
        ws.shuffle(ref g.out, ws.everyOther(4, false));
        ref g.lget(sy);
        ref g.lget(sy);
        ws.shuffle(ref g.out, ws.everyOther(4, false));
        ws.simd(ref g.out, ws.V_I64X2_EXTMUL_LOW_I32X4_U);
    } else if k == ir.VOP_SIGNS16 || k == ir.VOP_SIGNS32 {
        // s is all ones where b is negative: ((a ^ s) - s) & (b != 0)
        let h = k == ir.VOP_SIGNS16;
        let ss = ref g.newLocal(wb.T_V128);
        ref g.lget(sx);
        ref g.lget(sy);
        ref g.i32c(31);
        ws.simd(ref g.out, if h { ws.V_I16X8_SHR_S } else { ws.V_I32X4_SHR_S });
        ref g.ltee(ss);
        ws.simd(ref g.out, ws.V_XOR);
        ref g.lget(ss);
        ws.simd(ref g.out, if h { ws.V_I16X8_SUB } else { ws.V_I32X4_SUB });
        ref g.lget(sy);
        ref g.zeroOf(ir.I32X4);
        ws.simd(ref g.out, if h { ws.V_I16X8_NE } else { ws.V_I32X4_NE });
        ws.simd(ref g.out, ws.V_AND);
    } else if k == ir.VOP_SADU8 {
        // |a - b|, summed by fours into 32-bit lanes, then each pair into
        // its low lane, the high one cleared
        ref g.lget(sx);
        ref g.lget(sy);
        ws.simd(ref g.out, ws.V_I8X16_SUB_SAT_U);
        ref g.lget(sy);
        ref g.lget(sx);
        ws.simd(ref g.out, ws.V_I8X16_SUB_SAT_U);
        ws.simd(ref g.out, ws.V_OR);
        ws.simd(ref g.out, ws.V_I16X8_EXTADD_I8X16_U);
        ws.simd(ref g.out, ws.V_I32X4_EXTADD_I16X8_U);
        ref g.ltee(sx);
        ref g.i32c(32);
        ws.simd(ref g.out, ws.V_I64X2_SHL);
        ref g.lget(sx);
        ws.simd(ref g.out, ws.V_I32X4_ADD);
        ref g.i32c(32);
        ws.simd(ref g.out, ws.V_I64X2_SHR_U);
    } else {
        ref m.errors.push("{f.name}: v{v}: {ir.vopName(k)} is not supported on wasm32");
        ref g.lget(sx);
    }
}

// emitVec emits a vector value, a lane of one or a vector store, as v128
// (mwasm/wsimd.bi says which functions keep their vectors).
fn emitVec(view ir.Func f, ref Gen g, ref Mod m, int v) {
    let o = f.vOp[v];
    let t = f.vType[v];
    let args = f.vArgs[v];
    if o == ir.OP_VOP {
        emitVop(f, ref g, ref m, v);
        return;
    }
    if o == ir.OP_LOAD {
        let off = addrOf(f, ref g, ref m, args[0]);
        ws.simd(ref g.out, if t == ir.F32X2 { ws.V_LOAD64_ZERO } else { ws.V_LOAD });
        ref g.out.memarg(0, off);
        return;
    }
    if o == ir.OP_STORE {
        let xt = f.vType[resolve(f, args[1])];
        let off = addrOf(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        ws.simd(ref g.out, if xt == ir.F32X2 { ws.V_STORE64_LANE } else { ws.V_STORE });
        ref g.out.memarg(0, off);
        if xt == ir.F32X2 { ref g.out.byte(0); }
        return;
    }
    if o == ir.OP_VEXTRACT {
        let st = f.vType[resolve(f, args[0])];
        emitValue(f, ref g, ref m, args[0]);
        ws.simd(ref g.out, ws.extractOp(st));
        ref g.out.byte(f.vAuxInt[v]);
        return;
    }
    if o == ir.OP_COPY || o == ir.OP_BITCAST {
        emitValue(f, ref g, ref m, args[0]);
        return;
    }
    if o == ir.OP_UNDEF {
        ref g.zeroOf(t);
        return;
    }
    if o == ir.OP_VSPLAT || o == ir.OP_VBUILD {
        let bytes = ws.constBytes(f, v);
        if bytes.len() == 16 {
            ws.vconst(ref g.out, bytes);
            return;
        }
        emitValue(f, ref g, ref m, args[0]);
        ws.simd(ref g.out, ws.splatOp(t));
        if o == ir.OP_VBUILD {
            var k = 1;
            while k < args.len() {
                if resolve(f, args[k]) != resolve(f, args[0]) {
                    emitValue(f, ref g, ref m, args[k]);
                    ws.simd(ref g.out, ws.replaceOp(t));
                    ref g.out.byte(k);
                }
                k += 1;
            }
        }
        return;
    }
    if o == ir.OP_SELECT {
        emitValue(f, ref g, ref m, args[1]);
        emitValue(f, ref g, ref m, args[2]);
        emitValue(f, ref g, ref m, args[0]);
        ref g.out.byte(0x1C);   // select with a type: v128
        ref g.out.u32(1);
        ref g.out.byte(wb.T_V128);
        return;
    }
    if o == ir.OP_VSHUFFLE {
        emitValue(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        ws.shuffle(ref g.out, ws.shuffleBytes(t, f.vAuxInt[v]));
        return;
    }
    if o >= ir.OP_SHL && o <= ir.OP_ASHR {
        emitValue(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        if wt(f.vType[resolve(f, args[1])]) == wb.T_I64 { ref g.op(wb.OP_I32_WRAP_I64); }
        ws.simd(ref g.out, if o == ir.OP_SHL { ws.V_I32X4_SHL } else if o == ir.OP_LSHR { ws.V_I32X4_SHR_U } else { ws.V_I32X4_SHR_S });
        return;
    }
    if o == ir.OP_FMIN || o == ir.OP_FMAX {
        // the IR's rule, lane by lane: a NaN operand gives the other one;
        // else x < y ? x : y (fmax: x > y)
        let d = t == ir.F64X2;
        let (sx, sy) = pushPair(f, ref g, ref m, args[0], args[1]);
        ref g.lget(sx);
        ref g.lget(sy);
        ref g.lget(sx);
        ref g.lget(sy);
        ws.simd(ref g.out, if o == ir.OP_FMIN { if d { ws.V_F64X2_LT } else { ws.V_F32X4_LT } } else { if d { ws.V_F64X2_GT } else { ws.V_F32X4_GT } });
        ref g.lget(sy);
        ref g.lget(sy);
        ws.simd(ref g.out, if d { ws.V_F64X2_NE } else { ws.V_F32X4_NE });
        ws.simd(ref g.out, ws.V_OR);
        ws.simd(ref g.out, ws.V_BITSELECT);
        return;
    }
    for a in args { emitValue(f, ref g, ref m, a); }
    if o == ir.OP_ADD { ws.simd(ref g.out, ws.V_I32X4_ADD); return; }
    if o == ir.OP_SUB { ws.simd(ref g.out, ws.V_I32X4_SUB); return; }
    if o == ir.OP_AND { ws.simd(ref g.out, ws.V_AND); return; }
    if o == ir.OP_OR { ws.simd(ref g.out, ws.V_OR); return; }
    if o == ir.OP_XOR { ws.simd(ref g.out, ws.V_XOR); return; }
    if o >= ir.OP_FADD && o <= ir.OP_FABS {
        ws.simd(ref g.out, ws.floatOp(t, o));
        return;
    }
    ref m.errors.push("{f.name}: v{v}: {ir.opName(o)} of {ir.typeName(t)} is not supported on wasm32");
}

// atomicOps are the threads proposal's (0xFE) load, store, add, exchange
// and compare-exchange of type t's width, and is the alignment (log2);
// load is -1 for a float, which has none (a plain access stands in).
fn atomicOps(int t) : (int, int, int, int, int, int) {
    match t {
        1 => (0x12, 0x19, 0x20, 0x43, 0x4A, 0),
        2 => (0x12, 0x19, 0x20, 0x43, 0x4A, 0),
        3 => (0x13, 0x1A, 0x21, 0x44, 0x4B, 1),
        4 => (0x10, 0x17, 0x1E, 0x41, 0x48, 2),
        5 => (0x11, 0x18, 0x1F, 0x42, 0x49, 3),
        8 => (0x11, 0x18, 0x1F, 0x42, 0x49, 3),
        _ => (-1, -1, -1, -1, -1, 0),
    }
}

fn emitLoad(view ir.Func f, ref Gen g, ref Mod m, int t, int p) {
    let off = addrOf(f, ref g, ref m, p);
    let (o, al) = loadOp(t);
    if o < 0 {
        ref m.errors.push("{f.name}: load of {ir.typeName(t)}");
        return;
    }
    ref g.mem(o, al, off);
}

fn emitStore(view ir.Func f, ref Gen g, ref Mod m, int p, int x) {
    let t = f.vType[resolve(f, x)];
    let off = addrOf(f, ref g, ref m, p);
    let w = resolve(f, x);
    if g.inl[w] && f.vOp[w] == ir.OP_VOP {
        // a vector's low 8 bytes (TO64), stored from where they are
        emitValue(f, ref g, ref m, f.vArgs[w][0]);
        ws.simd(ref g.out, ws.V_STORE64_LANE);
        ref g.out.memarg(0, off);
        ref g.out.byte(0);
        return;
    }
    emitValue(f, ref g, ref m, x);
    if t == ir.PTR { ref g.op(wb.OP_I64_EXTEND_I32_U); }
    let (o, al) = storeOp(t);
    if o < 0 {
        ref m.errors.push("{f.name}: store of {ir.typeName(t)}");
        ref g.op(wb.OP_DROP);
        ref g.op(wb.OP_DROP);
        return;
    }
    ref g.mem(o, al, off);
}

// binop picks the i32 or i64 opcode.
fn pick(int t, int o32, int o64) : int { if t == ir.I64 { o64 } else { o32 } }

fn emitOp(view ir.Func f, ref Gen g, ref Mod m, int v) {
    let o = f.vOp[v];
    let t = f.vType[v];
    let args = f.vArgs[v];
    if ir.isVec(t) || o == ir.OP_VEXTRACT || o == ir.OP_VOP || (o == ir.OP_STORE && ir.isVec(f.vType[resolve(f, args[1])])) {
        emitVec(f, ref g, ref m, v);
        return;
    }
    if o == ir.OP_ADD || o == ir.OP_SUB || o == ir.OP_MUL || o == ir.OP_AND || o == ir.OP_OR || o == ir.OP_XOR {
        emitValue(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        let opc = match o {
            6 => pick(t, wb.OP_I32_ADD, wb.OP_I64_ADD),
            7 => pick(t, wb.OP_I32_SUB, wb.OP_I64_SUB),
            8 => pick(t, wb.OP_I32_MUL, wb.OP_I64_MUL),
            13 => pick(t, wb.OP_I32_AND, wb.OP_I64_AND),
            14 => pick(t, wb.OP_I32_OR, wb.OP_I64_OR),
            _ => pick(t, wb.OP_I32_XOR, wb.OP_I64_XOR),
        };
        ref g.op(opc);
        if isNarrow(t) && (o == ir.OP_ADD || o == ir.OP_SUB || o == ir.OP_MUL) { ref g.maskTo(t); }
        return;
    }
    if o == ir.OP_UDIV || o == ir.OP_UREM {
        emitValue(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        ref g.op(if o == ir.OP_UDIV { pick(t, wb.OP_I32_DIV_U, wb.OP_I64_DIV_U) } else { pick(t, wb.OP_I32_REM_U, wb.OP_I64_REM_U) });
        return;
    }
    if o == ir.OP_SDIV || o == ir.OP_SREM {
        emitValue(f, ref g, ref m, args[0]);
        if isNarrow(t) { ref g.sextNarrow(t); }
        emitValue(f, ref g, ref m, args[1]);
        if isNarrow(t) { ref g.sextNarrow(t); }
        ref g.op(if o == ir.OP_SDIV { pick(t, wb.OP_I32_DIV_S, wb.OP_I64_DIV_S) } else { pick(t, wb.OP_I32_REM_S, wb.OP_I64_REM_S) });
        if isNarrow(t) { ref g.maskTo(t); }
        return;
    }
    if o == ir.OP_SHL || o == ir.OP_LSHR || o == ir.OP_ASHR {
        emitValue(f, ref g, ref m, args[0]);
        if o == ir.OP_ASHR && isNarrow(t) { ref g.sextNarrow(t); }
        // the amount, at the value's width
        let a = resolve(f, args[1]);
        let at = f.vType[a];
        if f.vOp[a] == ir.OP_CONST {
            var k = f.vAuxInt[a];
            if isNarrow(t) { k = k & (ir.bits(t) - 1); }
            if t == ir.I64 { ref g.i64c(k & 63); } else { ref g.i32c(k & 31); }
        } else {
            emitValue(f, ref g, ref m, a);
            if t == ir.I64 && at != ir.I64 {
                ref g.op(wb.OP_I64_EXTEND_I32_U);
            } else if t != ir.I64 && at == ir.I64 {
                ref g.op(wb.OP_I32_WRAP_I64);
            }
            if isNarrow(t) {
                ref g.i32c(ir.bits(t) - 1);
                ref g.op(wb.OP_I32_AND);
            }
        }
        let opc = match o {
            16 => pick(t, wb.OP_I32_SHL, wb.OP_I64_SHL),
            17 => pick(t, wb.OP_I32_SHR_U, wb.OP_I64_SHR_U),
            _ => pick(t, wb.OP_I32_SHR_S, wb.OP_I64_SHR_S),
        };
        ref g.op(opc);
        if isNarrow(t) && o != ir.OP_LSHR { ref g.maskTo(t); }
        return;
    }
    if o == ir.OP_NEG {
        if t == ir.I64 { ref g.i64c(0); } else { ref g.i32c(0); }
        emitValue(f, ref g, ref m, args[0]);
        ref g.op(pick(t, wb.OP_I32_SUB, wb.OP_I64_SUB));
        if isNarrow(t) { ref g.maskTo(t); }
        return;
    }
    if o == ir.OP_NOT {
        emitValue(f, ref g, ref m, args[0]);
        if t == ir.I64 {
            ref g.i64c(-1);
            ref g.op(wb.OP_I64_XOR);
        } else {
            ref g.i32c(ir.mask(t, -1));
            ref g.op(wb.OP_I32_XOR);
        }
        return;
    }
    if o >= ir.OP_FADD && o <= ir.OP_FDIV {
        emitValue(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        let d = t == ir.F64;
        let opc = match o {
            21 => if d { wb.OP_F64_ADD } else { wb.OP_F32_ADD },
            22 => if d { wb.OP_F64_SUB } else { wb.OP_F32_SUB },
            23 => if d { wb.OP_F64_MUL } else { wb.OP_F32_MUL },
            _ => if d { wb.OP_F64_DIV } else { wb.OP_F32_DIV },
        };
        ref g.op(opc);
        return;
    }
    if o == ir.OP_FNEG || o == ir.OP_FSQRT || o == ir.OP_FABS {
        emitValue(f, ref g, ref m, args[0]);
        let d = t == ir.F64;
        let opc = match o {
            25 => if d { wb.OP_F64_NEG } else { wb.OP_F32_NEG },
            26 => if d { wb.OP_F64_SQRT } else { wb.OP_F32_SQRT },
            _ => if d { wb.OP_F64_ABS } else { wb.OP_F32_ABS },
        };
        ref g.op(opc);
        return;
    }
    if o == ir.OP_FMIN || o == ir.OP_FMAX {
        // the IR's rule: a NaN operand gives the other one; else x < y ? x : y
        // (fmax: x > y ? x : y)
        let w = wt(t);
        let d = t == ir.F64;
        let sx = ref g.scratchOf(w, false);
        let sy = ref g.scratchOf(w, true);
        // both first: evaluating the second may use the scratch locals itself
        emitValue(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        ref g.lset(sy);
        ref g.lset(sx);
        ref g.lget(sx);
        ref g.lget(sy);
        ref g.lget(sx);
        ref g.lget(sy);
        if o == ir.OP_FMIN {
            ref g.op(if d { wb.OP_F64_LT } else { wb.OP_F32_LT });
        } else {
            ref g.op(if d { wb.OP_F64_GT } else { wb.OP_F32_GT });
        }
        ref g.lget(sy);
        ref g.lget(sy);
        ref g.op(if d { wb.OP_F64_NE } else { wb.OP_F32_NE });
        ref g.op(wb.OP_I32_OR);
        ref g.op(wb.OP_SELECT);
        return;
    }
    if o == ir.OP_ICMP {
        emitICmp(f, ref g, ref m, v);
        return;
    }
    if o == ir.OP_FCMP {
        emitFCmp(f, ref g, ref m, v);
        return;
    }
    if o == ir.OP_SEXT || o == ir.OP_ZEXT || o == ir.OP_TRUNC || o == ir.OP_BITCAST {
        emitConv(f, ref g, ref m, v);
        return;
    }
    if o == ir.OP_SITOFP || o == ir.OP_UITOFP {
        let a = args[0];
        let at = f.vType[resolve(f, a)];
        emitValue(f, ref g, ref m, a);
        let signed = o == ir.OP_SITOFP;
        if isNarrow(at) && signed { ref g.sextNarrow(at); }
        let src64 = at == ir.I64;
        let d = t == ir.F64;
        var opc = 0;
        if d {
            opc = if src64 { if signed { wb.OP_F64_CONVERT_I64_S } else { wb.OP_F64_CONVERT_I64_U } } else { if signed { wb.OP_F64_CONVERT_I32_S } else { wb.OP_F64_CONVERT_I32_U } };
        } else {
            opc = if src64 { if signed { wb.OP_F32_CONVERT_I64_S } else { wb.OP_F32_CONVERT_I64_U } } else { if signed { wb.OP_F32_CONVERT_I32_S } else { wb.OP_F32_CONVERT_I32_U } };
        }
        ref g.op(opc);
        return;
    }
    if o == ir.OP_FPTOSI || o == ir.OP_FPTOUI {
        let a = args[0];
        let at = f.vType[resolve(f, a)];
        emitValue(f, ref g, ref m, a);
        let signed = o == ir.OP_FPTOSI;
        let d = at == ir.F64;
        var sub = 0;
        if t == ir.I64 {
            sub = if d { if signed { wb.FC_I64_TRUNC_SAT_F64_S } else { wb.FC_I64_TRUNC_SAT_F64_U } } else { if signed { wb.FC_I64_TRUNC_SAT_F32_S } else { wb.FC_I64_TRUNC_SAT_F32_U } };
        } else {
            sub = if d { if signed { wb.FC_I32_TRUNC_SAT_F64_S } else { wb.FC_I32_TRUNC_SAT_F64_U } } else { if signed { wb.FC_I32_TRUNC_SAT_F32_S } else { wb.FC_I32_TRUNC_SAT_F32_U } };
        }
        ref g.out.fc(sub);
        if isNarrow(t) { ref g.maskTo(t); }
        return;
    }
    if o == ir.OP_FPEXT {
        emitValue(f, ref g, ref m, args[0]);
        ref g.op(wb.OP_F64_PROMOTE_F32);
        return;
    }
    if o == ir.OP_FPTRUNC {
        emitValue(f, ref g, ref m, args[0]);
        ref g.op(wb.OP_F32_DEMOTE_F64);
        return;
    }
    if o == ir.OP_SELECT {
        emitValue(f, ref g, ref m, args[1]);
        emitValue(f, ref g, ref m, args[2]);
        emitValue(f, ref g, ref m, args[0]);
        ref g.op(wb.OP_SELECT);
        return;
    }
    if o == ir.OP_PTRADD {
        emitValue(f, ref g, ref m, args[0]);
        emitIndex(f, ref g, ref m, args[1]);
        ref g.op(wb.OP_I32_ADD);
        return;
    }
    if o == ir.OP_ATOMICLOAD && atomicOps(t).0 >= 0 {
        let a = atomicOps(t);
        let off = addrOf(f, ref g, ref m, args[0]);
        ref g.atomic(a.0, a.5, off);
        if t == ir.PTR { ref g.op(wb.OP_I32_WRAP_I64); }
        return;
    }
    if o == ir.OP_ATOMICSTORE && atomicOps(f.vType[resolve(f, args[1])]).0 >= 0 {
        let xt = f.vType[resolve(f, args[1])];
        let a = atomicOps(xt);
        let off = addrOf(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        if xt == ir.PTR { ref g.op(wb.OP_I64_EXTEND_I32_U); }
        ref g.atomic(a.1, a.5, off);
        return;
    }
    if o == ir.OP_LOAD || o == ir.OP_ATOMICLOAD {
        emitLoad(f, ref g, ref m, t, args[0]);
        return;
    }
    if o == ir.OP_STORE || o == ir.OP_ATOMICSTORE {
        emitStore(f, ref g, ref m, args[0], args[1]);
        return;
    }
    if o == ir.OP_MEMCPY || o == ir.OP_MEMMOVE || o == ir.OP_MEMSET {
        emitMem(f, ref g, ref m, v, false);
        return;
    }
    if o == ir.OP_CALL || o == ir.OP_CALLIND {
        emitCall(f, ref g, ref m, v);
        return;
    }
    if o == ir.OP_ATOMICADD || o == ir.OP_ATOMICXCHG {
        // the threads proposal's read-modify-write: the old value
        let a = atomicOps(t);
        let off = addrOf(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        if t == ir.PTR { ref g.op(wb.OP_I64_EXTEND_I32_U); }
        ref g.atomic(if o == ir.OP_ATOMICADD { a.2 } else { a.3 }, a.5, off);
        if t == ir.PTR { ref g.op(wb.OP_I32_WRAP_I64); }
        return;
    }
    if o == ir.OP_ATOMICCAS {
        // cmpxchg leaves the old value: it was swapped if that is e
        let et = f.vType[resolve(f, args[1])];
        let a = atomicOps(et);
        let w = if a.5 == 3 { wb.T_I64 } else { wb.T_I32 };
        let se = ref g.newLocal(w);
        let off = addrOf(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        if et == ir.PTR { ref g.op(wb.OP_I64_EXTEND_I32_U); }
        ref g.ltee(se);
        emitValue(f, ref g, ref m, args[2]);
        if f.vType[resolve(f, args[2])] == ir.PTR { ref g.op(wb.OP_I64_EXTEND_I32_U); }
        ref g.atomic(a.4, a.5, off);
        ref g.lget(se);
        ref g.op(if w == wb.T_I64 { wb.OP_I64_EQ } else { wb.OP_I32_EQ });
        return;
    }
    if o == ir.OP_FENCE {
        ref g.out.byte(0xFE);
        ref g.out.u32(3);
        ref g.out.byte(0);
        return;
    }
    if o == ir.OP_CPUID {
        // no x86 features on wasm
        ref g.i32c(0);
        return;
    }
    if o == ir.OP_UMULH {
        emitValue(f, ref g, ref m, args[0]);
        emitValue(f, ref g, ref m, args[1]);
        ref g.op(wb.OP_CALL);
        ref g.out.u32(m.hUmulh);
        return;
    }
    if o == ir.OP_CLZ || o == ir.OP_CTZ || o == ir.OP_BSWAP {
        emitValue(f, ref g, ref m, args[0]);
        if o == ir.OP_CLZ {
            ref g.op(pick(t, wb.OP_I32_CLZ, wb.OP_I64_CLZ));
        } else if o == ir.OP_CTZ {
            ref g.op(pick(t, wb.OP_I32_CTZ, wb.OP_I64_CTZ));
        } else if t == ir.I64 {
            ref g.op(wb.OP_CALL);
            ref g.out.u32(m.hBswap64);
        } else {
            // rotl(x & 0x00FF00FF, 24) | rotl(x & 0xFF00FF00, 8)
            let s = ref g.scratchOf(wb.T_I32, false);
            ref g.ltee(s);
            ref g.i32c(0x00FF00FF);
            ref g.op(wb.OP_I32_AND);
            ref g.i32c(24);
            ref g.op(wb.OP_I32_ROTL);
            ref g.lget(s);
            ref g.i32c(0xFF00FF00);
            ref g.op(wb.OP_I32_AND);
            ref g.i32c(8);
            ref g.op(wb.OP_I32_ROTL);
            ref g.op(wb.OP_I32_OR);
        }
        return;
    }
    if o == ir.OP_COPY {
        emitValue(f, ref g, ref m, args[0]);
        return;
    }
    ref m.errors.push("{f.name}: v{v}: {ir.opName(o)} of {ir.typeName(t)} is not supported on wasm32");
    if t != ir.VOID { ref g.zeroOf(t); }
}

fn emitICmp(view ir.Func f, ref Gen g, ref Mod m, int v) {
    let a = f.vArgs[v][0];
    let b = f.vArgs[v][1];
    let at = f.vType[resolve(f, a)];
    var p = f.vAuxInt[v];
    let signed = p == ir.PRED_SLT || p == ir.PRED_SLE || p == ir.PRED_SGT || p == ir.PRED_SGE;
    // x == 0 / x != 0
    let bz = resolve(f, b);
    if (p == ir.PRED_EQ || p == ir.PRED_NE) && f.vOp[bz] == ir.OP_CONST && f.vAuxInt[bz] == 0 {
        emitValue(f, ref g, ref m, a);
        ref g.op(pick(at, wb.OP_I32_EQZ, wb.OP_I64_EQZ));
        if p == ir.PRED_NE { ref g.op(wb.OP_I32_EQZ); }
        return;
    }
    emitValue(f, ref g, ref m, a);
    if signed && isNarrow(at) { ref g.sextNarrow(at); }
    emitValue(f, ref g, ref m, b);
    if signed && isNarrow(at) { ref g.sextNarrow(at); }
    let w = at == ir.I64;
    let opc = match p {
        0 => if w { wb.OP_I64_EQ } else { wb.OP_I32_EQ },
        1 => if w { wb.OP_I64_NE } else { wb.OP_I32_NE },
        2 => if w { wb.OP_I64_LT_S } else { wb.OP_I32_LT_S },
        3 => if w { wb.OP_I64_LE_S } else { wb.OP_I32_LE_S },
        4 => if w { wb.OP_I64_GT_S } else { wb.OP_I32_GT_S },
        5 => if w { wb.OP_I64_GE_S } else { wb.OP_I32_GE_S },
        6 => if w { wb.OP_I64_LT_U } else { wb.OP_I32_LT_U },
        7 => if w { wb.OP_I64_LE_U } else { wb.OP_I32_LE_U },
        8 => if w { wb.OP_I64_GT_U } else { wb.OP_I32_GT_U },
        _ => if w { wb.OP_I64_GE_U } else { wb.OP_I32_GE_U },
    };
    ref g.op(opc);
}

fn emitFCmp(view ir.Func f, ref Gen g, ref Mod m, int v) {
    let a = f.vArgs[v][0];
    let b = f.vArgs[v][1];
    let at = f.vType[resolve(f, a)];
    let d = at == ir.F64;
    let p = f.vAuxInt[v];
    if p == ir.PRED_FUNO || p == ir.PRED_FORD {
        let w = wt(at);
        let sx = ref g.scratchOf(w, false);
        emitValue(f, ref g, ref m, a);
        ref g.ltee(sx);
        ref g.lget(sx);
        ref g.op(if p == ir.PRED_FUNO { if d { wb.OP_F64_NE } else { wb.OP_F32_NE } } else { if d { wb.OP_F64_EQ } else { wb.OP_F32_EQ } });
        emitValue(f, ref g, ref m, b);
        ref g.ltee(sx);
        ref g.lget(sx);
        ref g.op(if p == ir.PRED_FUNO { if d { wb.OP_F64_NE } else { wb.OP_F32_NE } } else { if d { wb.OP_F64_EQ } else { wb.OP_F32_EQ } });
        ref g.op(if p == ir.PRED_FUNO { wb.OP_I32_OR } else { wb.OP_I32_AND });
        return;
    }
    emitValue(f, ref g, ref m, a);
    emitValue(f, ref g, ref m, b);
    var opc = 0;
    if p == ir.PRED_FEQ || p == ir.PRED_EQ {
        opc = if d { wb.OP_F64_EQ } else { wb.OP_F32_EQ };
    } else if p == ir.PRED_FNE || p == ir.PRED_NE {
        opc = if d { wb.OP_F64_NE } else { wb.OP_F32_NE };
    } else if p == ir.PRED_FLT || p == ir.PRED_SLT || p == ir.PRED_ULT {
        opc = if d { wb.OP_F64_LT } else { wb.OP_F32_LT };
    } else if p == ir.PRED_FLE || p == ir.PRED_SLE || p == ir.PRED_ULE {
        opc = if d { wb.OP_F64_LE } else { wb.OP_F32_LE };
    } else if p == ir.PRED_FGT || p == ir.PRED_SGT || p == ir.PRED_UGT {
        opc = if d { wb.OP_F64_GT } else { wb.OP_F32_GT };
    } else {
        opc = if d { wb.OP_F64_GE } else { wb.OP_F32_GE };
    }
    ref g.op(opc);
}

fn emitConv(view ir.Func f, ref Gen g, ref Mod m, int v) {
    let o = f.vOp[v];
    let t = f.vType[v];
    let a = f.vArgs[v][0];
    let at = f.vType[resolve(f, a)];
    emitValue(f, ref g, ref m, a);
    if o == ir.OP_BITCAST {
        if at == t { return; }
        if at == ir.F32 && wt(t) == wb.T_I32 { ref g.op(wb.OP_I32_REINTERPRET_F32); return; }
        if wt(at) == wb.T_I32 && t == ir.F32 { ref g.op(wb.OP_F32_REINTERPRET_I32); return; }
        if at == ir.F64 && t == ir.I64 { ref g.op(wb.OP_I64_REINTERPRET_F64); return; }
        if at == ir.I64 && t == ir.F64 { ref g.op(wb.OP_F64_REINTERPRET_I64); return; }
        if at == ir.PTR && t == ir.I64 { ref g.op(wb.OP_I64_EXTEND_I32_U); return; }
        if at == ir.I64 && t == ir.PTR { ref g.op(wb.OP_I32_WRAP_I64); return; }
        if at == ir.F64 && t == ir.PTR {
            ref g.op(wb.OP_I64_REINTERPRET_F64);
            ref g.op(wb.OP_I32_WRAP_I64);
            return;
        }
        if at == ir.PTR && t == ir.F64 {
            ref g.op(wb.OP_I64_EXTEND_I32_U);
            ref g.op(wb.OP_F64_REINTERPRET_I64);
            return;
        }
        if wt(at) == wt(t) { return; }
        ref m.errors.push("{f.name}: bitcast {ir.typeName(at)} to {ir.typeName(t)}");
        return;
    }
    if o == ir.OP_TRUNC {
        if at == ir.I64 && t != ir.I64 { ref g.op(wb.OP_I32_WRAP_I64); }
        if isNarrow(t) { ref g.maskTo(t); }
        return;
    }
    if o == ir.OP_ZEXT {
        // narrow values are already zero-extended
        if t == ir.I64 && at != ir.I64 { ref g.op(wb.OP_I64_EXTEND_I32_U); }
        return;
    }
    // SExt
    if isNarrow(at) { ref g.sextNarrow(at); }
    if t == ir.I64 && at != ir.I64 {
        ref g.op(wb.OP_I64_EXTEND_I32_S);
    } else if isNarrow(t) {
        ref g.maskTo(t);
    }
}

// emitMem lowers Memcpy, Memmove and Memset (and the C functions'
// calls when isCall: the result is the destination). Small constant
// sizes are expanded into loads and stores.
fn emitMem(view ir.Func f, ref Gen g, ref Mod m, int v, bool isCall) {
    let o = f.vOp[v];
    var first = 0;
    var kind = o;
    if isCall {
        let name = f.vSym[v];
        kind = if name == "memcpy" { ir.OP_MEMCPY } else if name == "memmove" { ir.OP_MEMMOVE } else { ir.OP_MEMSET };
    }
    let d = f.vArgs[v][first];
    let s = f.vArgs[v][first + 1];
    let n = resolve(f, f.vArgs[v][first + 2]);
    let wantResult = isCall && f.vType[v] != ir.VOID && (g.uses[v] > 0 || g.inl[v]);
    let sd = ref g.scratchOf(wb.T_I32, false);
    if f.vOp[n] == ir.OP_CONST && f.vAuxInt[n] >= 0 && f.vAuxInt[n] <= 64 && !isCall {
        let k = f.vAuxInt[n];
        if kind == ir.OP_MEMSET {
            let sv = resolve(f, s);
            if f.vOp[sv] == ir.OP_CONST {
                let byte = f.vAuxInt[sv] & 255;
                let pat = byte * 72340172838076673;
                let doff = addrOf(f, ref g, ref m, d);
                ref g.lset(sd);
                var i = 0;
                while i < k {
                    let w = if k - i >= 8 { 8 } else if k - i >= 4 { 4 } else if k - i >= 2 { 2 } else { 1 };
                    ref g.lget(sd);
                    if w == 8 {
                        ref g.i64c(pat);
                        ref g.mem(wb.OP_I64_STORE, 0, doff + i);
                    } else {
                        ref g.i32c(ir.mask(if w == 4 { ir.I32 } else if w == 2 { ir.I16 } else { ir.I8 }, pat));
                        ref g.mem(if w == 4 { wb.OP_I32_STORE } else if w == 2 { wb.OP_I32_STORE16 } else { wb.OP_I32_STORE8 }, 0, doff + i);
                    }
                    i += w;
                }
                return;
            }
        } else {
            // copy: read every chunk first (memmove), then write them
            let ss = ref g.scratchOf(wb.T_I32, true);
            // both first: evaluating the source may use the scratch locals itself
            let doff = addrOf(f, ref g, ref m, d);
            let soff = addrOf(f, ref g, ref m, s);
            ref g.lset(ss);
            ref g.lset(sd);
            var chunks = List<int>();
            var i = 0;
            while i < k {
                let w = if k - i >= 8 { 8 } else if k - i >= 4 { 4 } else if k - i >= 2 { 2 } else { 1 };
                ref chunks.push(w);
                i += w;
            }
            if kind == ir.OP_MEMMOVE && chunks.len() > 1 {
                var tmp = List<int>();
                i = 0;
                for w in chunks {
                    let l = ref g.newLocal(if w == 8 { wb.T_I64 } else { wb.T_I32 });
                    ref tmp.push(l);
                    ref g.lget(ss);
                    ref g.mem(if w == 8 { wb.OP_I64_LOAD } else if w == 4 { wb.OP_I32_LOAD } else if w == 2 { wb.OP_I32_LOAD16_U } else { wb.OP_I32_LOAD8_U }, 0, soff + i);
                    ref g.lset(l);
                    i += w;
                }
                i = 0;
                for j, w in chunks {
                    ref g.lget(sd);
                    ref g.lget(tmp[j]);
                    ref g.mem(if w == 8 { wb.OP_I64_STORE } else if w == 4 { wb.OP_I32_STORE } else if w == 2 { wb.OP_I32_STORE16 } else { wb.OP_I32_STORE8 }, 0, doff + i);
                    i += w;
                }
                return;
            }
            i = 0;
            for w in chunks {
                ref g.lget(sd);
                ref g.lget(ss);
                ref g.mem(if w == 8 { wb.OP_I64_LOAD } else if w == 4 { wb.OP_I32_LOAD } else if w == 2 { wb.OP_I32_LOAD16_U } else { wb.OP_I32_LOAD8_U }, 0, soff + i);
                ref g.mem(if w == 8 { wb.OP_I64_STORE } else if w == 4 { wb.OP_I32_STORE } else if w == 2 { wb.OP_I32_STORE16 } else { wb.OP_I32_STORE8 }, 0, doff + i);
                i += w;
            }
            return;
        }
    }
    emitValue(f, ref g, ref m, d);
    // a local of its own: evaluating s and n may use the scratch locals
    let res = if wantResult { ref g.newLocal(wb.T_I32) } else { -1 };
    if wantResult { ref g.ltee(res); }
    if kind == ir.OP_MEMSET {
        emitValue(f, ref g, ref m, s);
        let st = f.vType[resolve(f, s)];
        if st == ir.I64 { ref g.op(wb.OP_I32_WRAP_I64); }
        emitIndex(f, ref g, ref m, n);
        ref g.out.fc(wb.FC_MEMORY_FILL);
        ref g.out.byte(0);
    } else {
        emitValue(f, ref g, ref m, s);
        emitIndex(f, ref g, ref m, n);
        ref g.out.fc(wb.FC_MEMORY_COPY);
        ref g.out.byte(0);
        ref g.out.byte(0);
    }
    if wantResult { ref g.lget(res); }
}

// TLS_GLOBAL is the global holding the thread's thread-local block (0 on
// the program's first thread, whose block is static).
const TLS_GLOBAL = 2;

// builtinNames are the C functions calls to which the backend lowers
// itself, so they are not imported.
fn builtinNames() : List<str> {
    ["memcpy", "memmove", "memset", "memcmp", "strlen", "round", "roundf", "sqrt", "sqrtf", "fabs", "fabsf", "floor", "floorf", "ceil",
        "ceilf", "trunc", "truncf", "rint", "rintf", "nearbyint", "nearbyintf", "copysign", "copysignf", "__bi_wait64", "__bi_notify",
        "__bi_tls_base"]
}

fn emitBuiltin(view ir.Func f, ref Gen g, ref Mod m, int v, view str name) {
    let args = f.vArgs[v];
    if name == "memcpy" || name == "memmove" || name == "memset" {
        emitMem(f, ref g, ref m, v, true);
        return;
    }
    // a thread's waits (memory.atomic.wait64 and notify, sys_web.bi) and
    // its thread-local block (a global of each instance, so each thread's)
    if name == "__bi_wait64" || name == "__bi_notify" {
        for a in args { emitValue(f, ref g, ref m, a); }
        ref g.atomic(if name == "__bi_wait64" { 2 } else { 0 }, if name == "__bi_wait64" { 3 } else { 2 }, 0);
        return;
    }
    if name == "__bi_tls_base" {
        ref g.out.byte(wb.OP_GLOBAL_GET);
        ref g.out.u32(TLS_GLOBAL);
        return;
    }
    let nm = nativeMath(name);
    if nm >= 0 {
        for a in args { emitValue(f, ref g, ref m, a); }
        ref g.op(nm);
        return;
    }
    for a in args { emitValue(f, ref g, ref m, a); }
    let h = match name {
        "memcmp" => m.hMemcmp,
        "strlen" => m.hStrlen,
        "round" => m.hRound64,
        _ => m.hRound32,
    };
    ref g.op(wb.OP_CALL);
    ref g.out.u32(h);
}

// native maps C math functions the IR imports to wasm instructions.
fn nativeMath(view str name) : int {
    match name {
        "sqrt" => wb.OP_F64_SQRT,
        "sqrtf" => wb.OP_F32_SQRT,
        "fabs" => wb.OP_F64_ABS,
        "fabsf" => wb.OP_F32_ABS,
        "floor" => wb.OP_F64_FLOOR,
        "floorf" => wb.OP_F32_FLOOR,
        "ceil" => wb.OP_F64_CEIL,
        "ceilf" => wb.OP_F32_CEIL,
        "trunc" => wb.OP_F64_TRUNC,
        "truncf" => wb.OP_F32_TRUNC,
        "rint" | "nearbyint" => wb.OP_F64_NEAREST,
        "rintf" | "nearbyintf" => wb.OP_F32_NEAREST,
        "copysign" => wb.OP_F64_COPYSIGN,
        "copysignf" => wb.OP_F32_COPYSIGN,
        _ => -1,
    }
}

// emitVarArgs pushes a variadic call's arguments args[from..]: the fixed
// ones, then a pointer to the rest in 8-byte slots of the frame's varargs
// area (0 when there are none), as the callee's last parameter.
fn emitVarArgs(view ir.Func f, ref Gen g, ref Mod m, view List<int> args, int from, int fixed) {
    var i = from;
    while i < from + fixed && i < args.len() {
        emitValue(f, ref g, ref m, args[i]);
        i += 1;
    }
    var k = from + fixed;
    while k < args.len() {
        let a = args[k];
        let at = f.vType[resolve(f, a)];
        ref g.lget(g.fpLocal);
        emitValue(f, ref g, ref m, a);
        let slot = g.vaOff + 8 * (k - from - fixed);
        if at == ir.F64 {
            ref g.mem(wb.OP_F64_STORE, 3, slot);
        } else if at == ir.F32 {
            ref g.op(wb.OP_F64_PROMOTE_F32);
            ref g.mem(wb.OP_F64_STORE, 3, slot);
        } else if at == ir.I64 {
            ref g.mem(wb.OP_I64_STORE, 3, slot);
        } else if at == ir.PTR {
            ref g.op(wb.OP_I64_EXTEND_I32_U);
            ref g.mem(wb.OP_I64_STORE, 3, slot);
        } else {
            if isNarrow(at) { ref g.sextNarrow(at); }
            ref g.op(wb.OP_I64_EXTEND_I32_S);
            ref g.mem(wb.OP_I64_STORE, 3, slot);
        }
        k += 1;
    }
    if args.len() > from + fixed {
        ref g.lget(g.fpLocal);
        if g.vaOff != 0 {
            ref g.i32c(g.vaOff);
            ref g.op(wb.OP_I32_ADD);
        }
    } else {
        ref g.i32c(0);  // no variadic arguments
    }
}

fn emitCall(view ir.Func f, ref Gen g, ref Mod m, int v) {
    let o = f.vOp[v];
    let args = f.vArgs[v];
    if o == ir.OP_CALL {
        let name = f.vSym[v];
        if m.builtin.has(name) {
            emitBuiltin(f, ref g, ref m, v, name);
            return;
        }
        let fi = m.funcIdx.get(name);
        if fi < 0 {
            ref m.errors.push("{f.name}: call to unknown function {name}");
            if f.vType[v] != ir.VOID { ref g.zeroOf(f.vType[v]); }
            return;
        }
        let variadic = fi < m.funcVariadic.len() && m.funcVariadic[fi];
        if variadic {
            emitVarArgs(f, ref g, ref m, args, 0, m.funcFixed[fi]);
            ref g.op(wb.OP_CALL);
            ref g.out.u32(fi);
            return;
        }
        for a in args { emitValue(f, ref g, ref m, a); }
        ref g.op(wb.OP_CALL);
        ref g.out.u32(fi);
        return;
    }
    // indirect: args[0] is the table slot
    let s = f.vSig[v];
    if f.sigs[s].variadic {
        emitVarArgs(f, ref g, ref m, args, 1, f.sigs[s].params.len());
    } else {
        var i = 1;
        while i < args.len() {
            emitValue(f, ref g, ref m, args[i]);
            i += 1;
        }
    }
    emitValue(f, ref g, ref m, args[0]);
    let ti = ref m.sigType(f.sigs[s]);
    ref g.op(wb.OP_CALL_INDIRECT);
    ref g.out.u32(ti);
    ref g.out.u32(0);
}

// ---------------------------------------------------------------- blocks

fn emitBlockBody(view ir.Func f, ref Gen g, ref Mod m, int b) {
    for v in f.bValues[b] {
        if !emittedAtPos(f, g, v) { continue; }
        emitOp(f, ref g, ref m, v);
        let t = f.vType[v];
        if t == ir.VOID { continue; }
        if g.uses[v] > 0 {
            ref g.lset(g.local[v]);
        } else if producesValue(f, v) {
            ref g.op(wb.OP_DROP);
        }
    }
}

// producesValue reports whether emitOp leaves a value for v.
fn producesValue(view ir.Func f, int v) : bool {
    let o = f.vOp[v];
    if o == ir.OP_STORE || o == ir.OP_ATOMICSTORE || o == ir.OP_MEMCPY || o == ir.OP_MEMMOVE || o == ir.OP_MEMSET || o == ir.OP_FENCE { return false; }
    if o == ir.OP_CALL {
        let n = f.vSym[v];
        if (n == "memcpy" || n == "memmove" || n == "memset") { return false; }
    }
    f.vType[v] != ir.VOID
}

impl Gen {
    fn push(ref self, int kind, int b) {
        ref self.ctKind.push(kind);
        ref self.ctBlock.push(b);
    }

    fn pop(ref self) {
        ref self.ctKind.pop();
        ref self.ctBlock.pop();
    }

    // depthOf is the br depth of the entry of kind for block b.
    fn depthOf(view self, int kind, int b) : int {
        var i = self.ctKind.len() - 1;
        while i >= 0 {
            if self.ctKind[i] == kind && self.ctBlock[i] == b { return self.ctKind.len() - 1 - i; }
            i -= 1;
        }
        -1
    }
}

// phiCopies writes the phis of b's successor i from b's arguments.
fn phiCopies(view ir.Func f, ref Gen g, ref Mod m, int b, int i) {
    let s = f.bSuccs[b][i];
    let pi = f.edgePredIndex(b, i);
    if pi < 0 { return; }
    var dst = List<int>();
    for v in f.bValues[s] {
        if f.vOp[v] != ir.OP_PHI { break; }
        let a = resolve(f, f.vArgs[v][pi]);
        if a == v { continue; }
        if g.local[v] < 0 { continue; }
        emitValue(f, ref g, ref m, a);
        ref dst.push(g.local[v]);
    }
    var k = dst.len() - 1;
    while k >= 0 {
        ref g.lset(dst[k]);
        k -= 1;
    }
}

fn hasPhiCopies(view ir.Func f, view Gen g, int b, int i) : bool {
    let s = f.bSuccs[b][i];
    let pi = f.edgePredIndex(b, i);
    if pi < 0 { return false; }
    for v in f.bValues[s] {
        if f.vOp[v] != ir.OP_PHI { break; }
        if resolve(f, f.vArgs[v][pi]) != v && g.local[v] >= 0 { return true; }
    }
    false
}

// branchDepth is the br depth that jumps from b to its successor y, or
// -1 when y is emitted inline (its one forward predecessor is b).
fn branchDepth(view Gen g, int b, int y) : int {
    if g.dispatch { return g.depthOf(CT_LOOP, -1); }
    if g.rpoNum[y] <= g.rpoNum[b] { return g.depthOf(CT_LOOP, y); }
    if g.merge[y] { return g.depthOf(CT_BLOCK, y); }
    -1
}

fn doBranch(view ir.Func f, ref Gen g, ref Mod m, int b, int i) {
    let y = f.bSuccs[b][i];
    phiCopies(f, ref g, ref m, b, i);
    if g.dispatch {
        ref g.i32c(g.dispIdx[y]);
        ref g.lset(g.labelLocal);
    }
    let d = branchDepth(g, b, y);
    if d >= 0 {
        ref g.op(wb.OP_BR);
        ref g.out.u32(d);
        return;
    }
    doTree(f, ref g, ref m, y);
}

fn doTree(view ir.Func f, ref Gen g, ref Mod m, int x) {
    let kids = g.mergeKids[x];
    if g.loopHead[x] {
        ref g.op(wb.OP_LOOP);
        ref g.out.byte(wb.T_EMPTY);
        ref g.push(CT_LOOP, x);
        nodeWithin(f, ref g, ref m, x, kids, 0);
        ref g.pop();
        ref g.op(wb.OP_END);
    } else {
        nodeWithin(f, ref g, ref m, x, kids, 0);
    }
}

fn nodeWithin(view ir.Func f, ref Gen g, ref Mod m, int x, view List<int> ys, int k) {
    if k < ys.len() {
        let y = ys[k];
        ref g.op(wb.OP_BLOCK);
        ref g.out.byte(wb.T_EMPTY);
        ref g.push(CT_BLOCK, y);
        nodeWithin(f, ref g, ref m, x, ys, k + 1);
        ref g.pop();
        ref g.op(wb.OP_END);
        doTree(f, ref g, ref m, y);
        return;
    }
    emitBlockBody(f, ref g, ref m, x);
    emitTerminator(f, ref g, ref m, x);
}

fn emitReturn(view ir.Func f, ref Gen g, ref Mod m, int b) {
    if f.bControls[b].len() > 0 && f.ret != ir.VOID {
        emitValue(f, ref g, ref m, f.bControls[b][0]);
    }
    if g.fpLocal >= 0 {
        ref g.lget(g.fpLocal);
        ref g.i32c(g.frameSize);
        ref g.op(wb.OP_I32_ADD);
        ref g.op(wb.OP_GLOBAL_SET);
        ref g.out.u32(m.spGlobal);
    }
    ref g.op(wb.OP_RETURN);
}

fn emitTerminator(view ir.Func f, ref Gen g, ref Mod m, int b) {
    let k = f.bKind[b];
    if k == ir.BLOCK_RET {
        emitReturn(f, ref g, ref m, b);
        return;
    }
    if k == ir.BLOCK_UNREACHABLE {
        ref g.op(wb.OP_UNREACHABLE);
        return;
    }
    if k == ir.BLOCK_PLAIN {
        doBranch(f, ref g, ref m, b, 0);
        return;
    }
    if k == ir.BLOCK_IF {
        let c = f.bControls[b][0];
        let s0 = f.bSuccs[b][0];
        let s1 = f.bSuccs[b][1];
        // one side a plain jump: br_if it and fall into the other
        if !g.dispatch {
            let d1 = branchDepth(g, b, s1);
            if d1 >= 0 && !hasPhiCopies(f, g, b, 1) {
                emitValue(f, ref g, ref m, c);
                ref g.op(wb.OP_I32_EQZ);
                ref g.op(wb.OP_BR_IF);
                ref g.out.u32(d1);
                doBranch(f, ref g, ref m, b, 0);
                return;
            }
            let d0 = branchDepth(g, b, s0);
            if d0 >= 0 && !hasPhiCopies(f, g, b, 0) {
                emitValue(f, ref g, ref m, c);
                ref g.op(wb.OP_BR_IF);
                ref g.out.u32(d0);
                doBranch(f, ref g, ref m, b, 1);
                return;
            }
        }
        emitValue(f, ref g, ref m, c);
        ref g.op(wb.OP_IF);
        ref g.out.byte(wb.T_EMPTY);
        ref g.push(CT_IF, -1);
        doBranch(f, ref g, ref m, b, 0);
        ref g.op(wb.OP_ELSE);
        doBranch(f, ref g, ref m, b, 1);
        ref g.pop();
        ref g.op(wb.OP_END);
        ref g.op(wb.OP_UNREACHABLE);
        return;
    }
    if k == ir.BLOCK_SWITCH {
        emitSwitch(f, ref g, ref m, b);
        return;
    }
    ref m.errors.push("{f.name}: block kind {k}");
}

// emitSwitch: one wasm block per successor edge; a br_table (dense
// values) or a chain of br_ifs jumps to the right one, after whose end
// that edge's branch is emitted.
fn emitSwitch(view ir.Func f, ref Gen g, ref Mod m, int b) {
    let c = f.bControls[b][0];
    let ct = f.vType[resolve(f, c)];
    let vals = f.bSwitchVals[b];
    let n = f.bSuccs[b].len();   // vals.len() + 1, the last the default
    var lo = 0;
    var hi = 0;
    for i, x in vals {
        let y = ir.mask(ct, x);
        if i == 0 || y < lo { lo = y; }
        if i == 0 || y > hi { hi = y; }
    }
    let dense = vals.len() > 0 && hi - lo < 4096 && hi - lo <= 4 * vals.len() + 8;
    // blocks: edge n-1 outermost .. edge 0 innermost
    var i = n - 1;
    while i >= 0 {
        ref g.op(wb.OP_BLOCK);
        ref g.out.byte(wb.T_EMPTY);
        ref g.push(CT_PLAIN, i);
        i -= 1;
    }
    let sc = ref g.scratchOf(wt(ct), false);
    emitValue(f, ref g, ref m, c);
    if dense {
        // index = x - lo, unsigned; out of range: the default (edge n-1)
        if ct == ir.I64 {
            if lo != 0 {
                ref g.i64c(lo);
                ref g.op(wb.OP_I64_SUB);
            }
            ref g.ltee(sc);
            ref g.i64c(hi - lo + 1);
            ref g.op(wb.OP_I64_GE_U);
            ref g.op(wb.OP_BR_IF);
            ref g.out.u32(n - 1);
            ref g.lget(sc);
            ref g.op(wb.OP_I32_WRAP_I64);
        } else if lo != 0 {
            ref g.i32c(lo);
            ref g.op(wb.OP_I32_SUB);
        }
        ref g.op(wb.OP_BR_TABLE);
        let span = hi - lo + 1;
        ref g.out.u32(span);
        var x = 0;
        while x < span {
            var target = n - 1;
            for j, sv in vals {
                if ir.mask(ct, sv) - lo == x {
                    target = j;
                    break;
                }
            }
            ref g.out.u32(target);
            x += 1;
        }
        ref g.out.u32(n - 1);
    } else {
        ref g.lset(sc);
        for j, sv in vals {
            ref g.lget(sc);
            if ct == ir.I64 {
                ref g.i64c(sv);
                ref g.op(wb.OP_I64_EQ);
            } else {
                ref g.i32c(ir.mask(ct, sv));
                ref g.op(wb.OP_I32_EQ);
            }
            ref g.op(wb.OP_BR_IF);
            ref g.out.u32(j);
        }
        ref g.op(wb.OP_BR);
        ref g.out.u32(n - 1);
    }
    i = 0;
    while i < n {
        ref g.pop();
        ref g.op(wb.OP_END);
        doBranch(f, ref g, ref m, b, i);
        i += 1;
    }
}

// ---------------------------------------------------------------- function

// Result is a function's encoded body (locals and code).
struct Result {
    wb.Buf body;
    str err = "";
}

fn compileFunc(view ir.Func f, ref Mod m) : Result {
    var g = newGen(f);
    // the signature's parameters (some may have no Param value left), and a
    // variadic function's pointer to its extra arguments
    g.nParams = f.params.len() + (if f.sig.variadic { 1 } else { 0 });
    countUses(f, ref g);
    let order = analysis.rpo(f);
    let dt = analysis.dominators(f);
    analyzeCF(f, ref g, dt, order);

    // frame: allocas and the varargs area
    var frame = 0;
    var vaMax = 0;
    for b in order {
        for v in f.bValues[b] {
            let o = f.vOp[v];
            if o == ir.OP_ALLOCA {
                var al = f.vAux2[v];
                if al < 1 { al = 1; }
                if al > 16 { al = 16; }
                frame = (frame + al - 1) / al * al;
                g.allocaOff[v] = frame;
                frame += f.vAuxInt[v];
            } else if o == ir.OP_CALL {
                let fi = m.funcIdx.get(f.vSym[v]);
                if fi >= 0 && fi < m.funcVariadic.len() && m.funcVariadic[fi] {
                    let extra = f.vArgs[v].len() - m.funcFixed[fi];
                    if extra * 8 > vaMax { vaMax = extra * 8; }
                }
            } else if o == ir.OP_CALLIND && f.sigs[f.vSig[v]].variadic {
                let extra = f.vArgs[v].len() - 1 - f.sigs[f.vSig[v]].params.len();
                if extra * 8 > vaMax { vaMax = extra * 8; }
            }
        }
    }
    if vaMax > 0 {
        frame = (frame + 7) / 8 * 8;
        g.vaOff = frame;
        frame += vaMax;
    }
    frame = (frame + 15) / 16 * 16;
    if frame > 0 {
        g.frameSize = frame;
        g.fpLocal = ref g.newLocal(wb.T_I32);
    }

    // stackify each block's values and its control
    for b in order {
        let vs = f.bValues[b];
        for v in vs {
            if f.vOp[v] == ir.OP_PHI { continue; }
            stackify(f, ref g, b, operandsOf(f, v), g.pos[v], false);
            var c = classOf(f, v);
            for a in f.vArgs[v] {
                let x = resolve(f, a);
                if g.inl[x] && g.cls[x] > c { c = g.cls[x]; }
            }
            g.cls[v] = c;
        }
        if f.bControls[b].len() > 0 { stackify(f, ref g, b, f.bControls[b], vs.len(), false); }
    }
    // locals for the rest
    for b in order {
        for v in f.bValues[b] {
            if f.vType[v] == ir.VOID || isFree(f, v) || g.inl[v] || f.vOp[v] == ir.OP_COPY { continue; }
            if g.uses[v] == 0 && f.vOp[v] != ir.OP_PHI { continue; }
            g.local[v] = ref g.newLocal(wt(f.vType[v]));
        }
    }

    if g.dispatch {
        g.labelLocal = ref g.newLocal(wb.T_I32);
        for i, b in order { g.dispIdx[b] = i; }
    }

    // prologue
    if g.fpLocal >= 0 {
        ref g.op(wb.OP_GLOBAL_GET);
        ref g.out.u32(m.spGlobal);
        ref g.i32c(g.frameSize);
        ref g.op(wb.OP_I32_SUB);
        ref g.ltee(g.fpLocal);
        ref g.op(wb.OP_GLOBAL_SET);
        ref g.out.u32(m.spGlobal);
    }
    if g.dispatch {
        emitDispatch(f, ref g, ref m, order);
    } else {
        doTree(f, ref g, ref m, f.entry());
    }
    ref g.op(wb.OP_UNREACHABLE);
    ref g.op(wb.OP_END);

    // locals: runs of one type
    var body = wb.Buf.new();
    var runs = 0;
    var i = 0;
    while i < g.localTypes.len() {
        var j = i;
        while j < g.localTypes.len() && g.localTypes[j] == g.localTypes[i] { j += 1; }
        runs += 1;
        i = j;
    }
    ref body.u32(runs);
    i = 0;
    while i < g.localTypes.len() {
        var j = i;
        while j < g.localTypes.len() && g.localTypes[j] == g.localTypes[i] { j += 1; }
        ref body.u32(j - i);
        ref body.byte(g.localTypes[i]);
        i = j;
    }
    ref body.append(g.out);
    Result { body: body, err: if g.err != "" { "{f.name}: {g.err}" } else { "" } }
}

// emitDispatch emits an irreducible function: loop { block_n .. block_0
// { br_table label } code_0 ... }, every branch setting the label and
// jumping back to the loop.
fn emitDispatch(view ir.Func f, ref Gen g, ref Mod m, view List<int> order) {
    ref g.i32c(0);
    ref g.lset(g.labelLocal);
    ref g.op(wb.OP_LOOP);
    ref g.out.byte(wb.T_EMPTY);
    ref g.push(CT_LOOP, -1);
    let n = order.len();
    var i = n - 1;
    while i >= 0 {
        ref g.op(wb.OP_BLOCK);
        ref g.out.byte(wb.T_EMPTY);
        ref g.push(CT_PLAIN, i);
        i -= 1;
    }
    ref g.lget(g.labelLocal);
    ref g.op(wb.OP_BR_TABLE);
    ref g.out.u32(n);
    i = 0;
    while i < n {
        ref g.out.u32(i);
        i += 1;
    }
    ref g.out.u32(0);
    i = 0;
    while i < n {
        ref g.pop();
        ref g.op(wb.OP_END);
        let b = order[i];
        emitBlockBody(f, ref g, ref m, b);
        emitTerminator(f, ref g, ref m, b);
        i += 1;
    }
    ref g.pop();
    ref g.op(wb.OP_END);
}
