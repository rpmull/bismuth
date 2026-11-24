// alias: memory locations and alias queries (a port of
// compiler/opt/alias.go).

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.nocapture;

// ptrBaseOff strips PtrAdds by constants and copies from p and returns
// the base and the summed offset; ok is false (base = the first PtrAdd by
// a non-constant) when a step isn't constant.
fn ptrBaseOff(view ir.Func f, int p0, ref int off, ref bool ok) : int {
    var p = p0;
    off = 0;
    ok = true;
    while true {
        let op = f.vOp[p];
        if op == ir.OP_PTRADD {
            let k = f.vArgs[p][1];
            if f.vOp[k] != ir.OP_CONST {
                ok = false;
                return p;
            }
            off += f.constInt(k);
            p = f.vArgs[p][0];
            continue;
        }
        if op == ir.OP_COPY {
            p = f.vArgs[p][0];
            continue;
        }
        return p;
    }
    p
}

// memBase returns the root object of p (through all PtrAdds); the
// constant offset in off and whether every step is constant in known.
fn memBase(view ir.Func f, int p0, ref int off, ref bool known) : int {
    var p = p0;
    off = 0;
    known = true;
    while true {
        let op = f.vOp[p];
        if op == ir.OP_PTRADD {
            let k = f.vArgs[p][1];
            if f.vOp[k] == ir.OP_CONST { off += f.constInt(k); } else { known = false; }
            p = f.vArgs[p][0];
            continue;
        }
        if op == ir.OP_COPY {
            p = f.vArgs[p][0];
            continue;
        }
        return p;
    }
    p
}

struct Loc {
    int base;
    int off;
    int size;   // -1 unknown
    bool known; // offset known
    int cls;    // type class of a typed load/store (0: untyped / unknown)
    int ptr;    // the address value (-1: none); see stride disambiguation
}

const CLS_NONE = 0;
const CLS_PTR = 1;
const CLS_INT = 2;
const CLS_FLOAT = 3;

fn typeClass(int t) : int {
    if t == ir.PTR { return CLS_PTR; }
    if ir.isIntVec(t) { return CLS_INT; }
    if ir.isFP(t) { return CLS_FLOAT; }
    if ir.isInt(t) { return CLS_INT; }
    CLS_NONE
}

fn noLoc() : Loc { Loc { base: -1, off: 0, size: 0, known: false, cls: 0, ptr: -1 } }

struct Info {
    util.IntMap escaped;    // alloca -> 1 escapes, 0 not
    util.IntMap local;      // escaping slot only reaching nocapture params
    bool tbaa;
    analysis.DomTree dom;   // for induction variables (empty: not used)
}

fn newInfo(view opt.Ctx c, view ir.Func f) : Info { newInfoDom(c, f, analysis.emptyDom()) }

// newInfoDom is newInfo for a pass that has f's dominator tree at hand:
// addresses indexed by induction variables are then told apart too.
fn newInfoDom(view opt.Ctx c, view ir.Func f, view analysis.DomTree dom) : Info {
    var ai = Info { escaped: util.IntMap.new(), local: util.IntMap.new(), tbaa: false, dom: dom };
    ai.tbaa = c.typeBasedAlias && !c.isPunning(f.name) && !f.punned;
    let u = analysis.users(f);
    for v in f.bValues[f.entry()] {
        if f.vOp[v] == ir.OP_ALLOCA {
            let esc = allocaEscapes(f, v, u);
            ref ai.escaped.put(v, if esc { 1 } else { 0 });
            if esc && c.hasNocap && nocapture.capturesFree(c, f, v, u) { ref ai.local.put(v, 1); }
        }
    }
    // a no-alias parameter whose address the function never lets out is
    // as private as a non-escaping alloca
    var i = 0;
    while i < f.paramValues.len() {
        let p = f.paramValues[i];
        if i < f.noAlias.len() && f.noAlias[i] && p >= 0 && f.vType[p] == ir.PTR && !allocaEscapes(f, p, u) { ref ai.local.put(p, 1); }
        i += 1;
    }
    ai
}

// allocaEscapes reports whether the address of a (or a derived pointer)
// can be observed other than by direct loads/stores/memory ops.
fn allocaEscapes(view ir.Func f, int a, view analysis.UseInfo u) : bool {
    var seen = util.IntMap.new();
    escWalk(f, a, u, ref seen)
}

fn escWalk(view ir.Func f, int p, view analysis.UseInfo u, ref util.IntMap seen) : bool {
    if seen.get(p) >= 0 { return false; }
    ref seen.put(p, 1);
    if u.controlCount(p) > 0 { return true; }
    for w in u.valueUsers(p) {
        let op = f.vOp[w];
        if op == ir.OP_PTRADD || op == ir.OP_COPY {
            if f.vArgs[w][0] != p { return true; }
            if escWalk(f, w, u, ref seen) { return true; }
        } else if op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD || op == ir.OP_ICMP {
        } else if op == ir.OP_STORE || op == ir.OP_ATOMICSTORE || op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG {
            if f.vArgs[w][1] == p { return true; }
        } else if op == ir.OP_ATOMICCAS {
            if f.vArgs[w][1] == p || f.vArgs[w][2] == p { return true; }
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
        } else {
            return true;
        }
    }
    false
}

fn loc(view ir.Func f, int p, int size) : Loc {
    var off = 0;
    var known = true;
    let b = memBase(f, p, ref off, ref known);
    Loc { base: b, off: off, size: size, known: known, cls: CLS_NONE, ptr: p }
}

// typedLoc is the location of a plain (non-atomic) load/store of type t.
fn typedLoc(view ir.Func f, int p, int t) : Loc {
    var l = loc(f, p, ir.size(t));
    l.cls = typeClass(t);
    l
}

fn sameBase(view ir.Func f, int a, int b) : bool {
    if a == b { return true; }
    f.vOp[a] == ir.OP_GLOBALADDR && f.vOp[b] == ir.OP_GLOBALADDR && f.vSym[a] == f.vSym[b]
}

fn identified(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_ALLOCA || f.vOp[v] == ir.OP_GLOBALADDR }

fn nonEscapingAlloca(view Info ai, view ir.Func f, int v) : bool {
    if f.vOp[v] != ir.OP_ALLOCA { return false; }
    ai.escaped.get(v) == 0
}

fn isLocal(view Info ai, int v) : bool { ai.local.get(v) >= 0 }

// privateAlloca reports whether v is an alloca no pointer outside its own
// derivations can reach.
fn privateAlloca(view Info ai, view ir.Func f, int v) : bool { nonEscapingAlloca(ai, f, v) || isLocal(ai, v) }

fn mayAlias(view Info ai, view ir.Func f, view Loc a, view Loc b) : bool {
    if sameBase(f, a.base, b.base) {
        if a.size < 0 || b.size < 0 { return true; }
        if a.known && b.known { return a.off < b.off + b.size && b.off < a.off + a.size; }
        return !strideDisjoint(f, ai.dom, a, b);
    }
    if identified(f, a.base) && identified(f, b.base) { return false; }
    if privateAlloca(ai, f, a.base) || privateAlloca(ai, f, b.base) { return false; }
    if ai.tbaa && a.cls != CLS_NONE && b.cls != CLS_NONE && a.cls != b.cls { return false; }
    true
}

// mustCover reports whether outer certainly covers all bytes of inner.
fn mustCover(view ir.Func f, view Loc outer, view Loc inner) : bool {
    sameBase(f, outer.base, inner.base) && outer.known && inner.known && outer.size >= 0 && inner.size >= 0 &&
        outer.off <= inner.off && inner.off + inner.size <= outer.off + outer.size
}

fn mustEqual(view ir.Func f, view Loc a, view Loc b) : bool {
    if !sameBase(f, a.base, b.base) || a.size != b.size { return false; }
    if a.known && b.known { return a.off == b.off; }
    if a.ptr < 0 || b.ptr < 0 { return false; }
    if opt.resolveCopy(f, a.ptr) == opt.resolveCopy(f, b.ptr) { return true; }
    // the same sum of the same values (phis taken as they are)
    let d = linDiff(f, analysis.emptyDom(), false, a.ptr, b.ptr);
    d.ok && d.atoms.len() == 0 && d.c == 0
}

fn roGlobal(view opt.Ctx c, view ir.Func f, int base) : bool {
    if f.vOp[base] != ir.OP_GLOBALADDR { return false; }
    let g = c.m.globalIndex(f.vSym[base]);
    g >= 0 && c.m.globals[g].readOnly
}

fn libcNoWrite(view str s) : bool {
    " strlen strcmp memcmp puts printf write putchar malloc calloc abort exit _exit sqrt sin cos tan exp log floor ceil fabs round trunc pow fmod atan2 sqrtf sinf cosf tanf expf logf floorf ceilf fabsf roundf truncf powf fmodf atan2f ".contains(" {s} ")
}

fn libcNoIO(view str s) : bool {
    " strlen strcmp memcmp sqrt sin cos tan exp log floor ceil fabs round trunc pow fmod atan2 sqrtf sinf cosf tanf expf logf floorf ceilf fabsf roundf truncf powf fmodf atan2f ".contains(" {s} ")
}

fn libcNoRead(view str s) : bool {
    " putchar malloc calloc abort exit _exit sqrt sin cos tan exp log floor ceil fabs round trunc pow fmod atan2 sqrtf sinf cosf tanf expf logf floorf ceilf fabsf roundf truncf powf fmodf atan2f ".contains(" {s} ")
}

fn isImport(view opt.Ctx c, view str name) : bool {
    let i = c.funcIdx(name);
    i >= 0 && c.m.funcs[i].linkage == ir.LINK_IMPORT
}

fn callWrites(view opt.Ctx c, view ir.Func f, int w) : bool {
    if f.vOp[w] != ir.OP_CALL { return true; }
    let a = c.attrs(f.vSym[w]);
    if a >= 0 { return !c.aNoWrite[a]; }
    if isImport(c, f.vSym[w]) { return !libcNoWrite(f.vSym[w]); }
    true
}

fn callReads(view opt.Ctx c, view ir.Func f, int w) : bool {
    if f.vOp[w] != ir.OP_CALL { return true; }
    let a = c.attrs(f.vSym[w]);
    if a >= 0 { return !c.aNoRead[a]; }
    if isImport(c, f.vSym[w]) { return !libcNoRead(f.vSym[w]); }
    true
}

fn constLen(view ir.Func f, int n) : int {
    if f.vOp[n] == ir.OP_CONST { return f.constInt(n); }
    -1
}

// writeLoc returns the location written by a memory-writing value (base
// -1 when it writes no single location).
fn writeLoc(view ir.Func f, int w) : Loc {
    let op = f.vOp[w];
    if op == ir.OP_STORE { return typedLoc(f, f.vArgs[w][0], f.vType[f.vArgs[w][1]]); }
    if op == ir.OP_ATOMICSTORE { return loc(f, f.vArgs[w][0], ir.size(f.vType[f.vArgs[w][1]])); }
    if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET { return loc(f, f.vArgs[w][0], constLen(f, f.vArgs[w][2])); }
    if op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG { return loc(f, f.vArgs[w][0], ir.size(f.vType[w])); }
    if op == ir.OP_ATOMICCAS { return loc(f, f.vArgs[w][0], ir.size(f.vType[f.vArgs[w][1]])); }
    noLoc()
}

// writes reports whether w may write any byte of l.
fn writes(view Info ai, view opt.Ctx c, view ir.Func f, int w, view Loc l) : bool {
    let op = f.vOp[w];
    if op == ir.OP_CALL || op == ir.OP_CALLIND {
        if nonEscapingAlloca(ai, f, l.base) || roGlobal(c, f, l.base) { return false; }
        if isLocal(ai, l.base) && !nocapture.callArgBasedOn(f, w, l.base) { return false; }
        return callWrites(c, f, w);
    }
    if op == ir.OP_FENCE { return !privateAlloca(ai, f, l.base); }
    let wl = writeLoc(f, w);
    if wl.base >= 0 { return mayAlias(ai, f, wl, l); }
    false
}

// reads reports whether w may read any byte of l.
fn reads(view Info ai, view opt.Ctx c, view ir.Func f, int w, view Loc l) : bool {
    let op = f.vOp[w];
    if op == ir.OP_LOAD { return mayAlias(ai, f, typedLoc(f, f.vArgs[w][0], f.vType[w]), l); }
    if op == ir.OP_ATOMICLOAD { return mayAlias(ai, f, loc(f, f.vArgs[w][0], ir.size(f.vType[w])), l); }
    if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE { return mayAlias(ai, f, loc(f, f.vArgs[w][1], constLen(f, f.vArgs[w][2])), l); }
    if op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG || op == ir.OP_ATOMICCAS { return mayAlias(ai, f, writeLoc(f, w), l); }
    if op == ir.OP_CALL || op == ir.OP_CALLIND {
        if nonEscapingAlloca(ai, f, l.base) { return false; }
        if isLocal(ai, l.base) && !nocapture.callArgBasedOn(f, w, l.base) { return false; }
        return callReads(c, f, w);
    }
    if op == ir.OP_FENCE { return !privateAlloca(ai, f, l.base); }
    false
}

// ---------------------------------------------------------------- strides

// Addresses with the same base but non-constant offsets are compared as
// linear sums: base + c + Σ k_i * x_i, where each x_i is an opaque SSA
// value or the iteration count of a loop header (an induction phi P =
// S + step * iterations, iterations >= 0). The forms describe the values
// as they are at one moment, as the rest of the analysis does (a value
// has one value until its definition runs again). Offset arithmetic is
// assumed not to wrap: the addresses are of accesses inside one object.

// An iteration-count atom of header block h is ITER_BASE - h.
const ITER_BASE = -2;
const LIN_MAX_ATOMS = 12;
const LIN_MAX_DEPTH = 8;
const LIN_LIMIT = 2147483648; // 2^31: products of two stay in range

struct Lin {
    List<int> atoms;
    List<int> coefs;
    int c;
    bool ok;
}

fn newLin() : Lin { Lin { atoms: List<int>(), coefs: List<int>(), c: 0, ok: true } }

fn small(int x) : bool { x <= LIN_LIMIT && x >= 0 - LIN_LIMIT }

fn linAddConst(ref Lin l, int k, int x) {
    if !small(k) || !small(x) {
        l.ok = false;
        return;
    }
    let p = k * x;
    if !small(p) || !small(l.c + p) {
        l.ok = false;
        return;
    }
    l.c += p;
}

fn linAddAtom(ref Lin l, int atom, int k) {
    if !small(k) {
        l.ok = false;
        return;
    }
    var i = 0;
    while i < l.atoms.len() {
        if l.atoms[i] == atom {
            let n = l.coefs[i] + k;
            if !small(n) {
                l.ok = false;
                return;
            }
            if n == 0 {
                ir.removeAt(ref l.atoms, i);
                ir.removeAt(ref l.coefs, i);
            } else {
                l.coefs[i] = n;
            }
            return;
        }
        i += 1;
    }
    if l.atoms.len() >= LIN_MAX_ATOMS {
        l.ok = false;
        return;
    }
    ref l.atoms.push(atom);
    ref l.coefs.push(k);
}

// stepOf returns c when x is P + c or P - c for a constant c (ok false
// otherwise).
fn stepOf(view ir.Func f, int x0, int p, ref bool ok) : int {
    let x = opt.resolveCopy(f, x0);
    ok = false;
    let op = f.vOp[x];
    if op != ir.OP_ADD && op != ir.OP_SUB { return 0; }
    let a = opt.resolveCopy(f, f.vArgs[x][0]);
    let b = f.vArgs[x][1];
    if a == p && f.vOp[b] == ir.OP_CONST {
        let k = f.constInt(b);
        if !small(k) { return 0; }
        ok = true;
        if op == ir.OP_SUB { return 0 - k; }
        return k;
    }
    if op == ir.OP_ADD && opt.resolveCopy(f, b) == p && f.vOp[f.vArgs[x][0]] == ir.OP_CONST {
        let k = f.constInt(f.vArgs[x][0]);
        if !small(k) { return 0; }
        ok = true;
        return k;
    }
    0
}

// inductionOf recognises a phi P in header h whose argument on every edge
// from a block h dominates (a back edge) is P + step, one step for all,
// and on every other edge one start value S defined before h (or a
// constant). Every edge into h from outside its loop then sets P to S,
// which cannot have changed since (its definition strictly dominates h),
// and every back edge adds step: P = S + step * n, n the back edges taken
// since the loop was entered, the same n for every such phi of h. Returns
// S (-1 when P is no such phi) and sets step.
fn inductionOf(view ir.Func f, view analysis.DomTree d, int p, ref int step) : int {
    let h = f.vBlock[p];
    if h < 0 || !d.reachable(h) { return -1; }
    let preds = f.bPreds[h];
    if f.vArgs[p].len() != preds.len() { return -1; }
    var start = -1;
    var st = 0;
    var back = false;
    var i = 0;
    while i < preds.len() {
        let q = preds[i];
        if !d.reachable(q) { return -1; }
        let a = f.vArgs[p][i];
        if d.dominates(h, q) {
            var ok = false;
            let k = stepOf(f, a, p, ref ok);
            if !ok || (back && k != st) { return -1; }
            st = k;
            back = true;
        } else {
            let s = opt.resolveCopy(f, a);
            if start >= 0 && s != start { return -1; }
            start = s;
        }
        i += 1;
    }
    if !back || start < 0 || start == p { return -1; }
    if f.vOp[start] != ir.OP_CONST {
        let sb = f.vBlock[start];
        if sb < 0 || !d.reachable(sb) || !d.strictlyDominates(sb, h) { return -1; }
    }
    step = st;
    start
}

// linAdd adds k times the integer value v to l.
fn linAdd(view ir.Func f, view analysis.DomTree d, bool iv, int v0, int k, int depth, ref Lin l) {
    if !l.ok { return; }
    let v = opt.resolveCopy(f, v0);
    let op = f.vOp[v];
    if op == ir.OP_CONST {
        linAddConst(ref l, k, f.constInt(v));
        return;
    }
    if f.vType[v] != ir.I64 || depth >= LIN_MAX_DEPTH {
        linAddAtom(ref l, v, k);
        return;
    }
    if op == ir.OP_ADD {
        linAdd(f, d, iv, f.vArgs[v][0], k, depth + 1, ref l);
        linAdd(f, d, iv, f.vArgs[v][1], k, depth + 1, ref l);
        return;
    }
    if op == ir.OP_SUB {
        linAdd(f, d, iv, f.vArgs[v][0], k, depth + 1, ref l);
        if !small(k) {
            l.ok = false;
            return;
        }
        linAdd(f, d, iv, f.vArgs[v][1], 0 - k, depth + 1, ref l);
        return;
    }
    if op == ir.OP_MUL {
        let a = f.vArgs[v][0];
        let b = f.vArgs[v][1];
        var x = -1;
        var m = 0;
        if f.vOp[b] == ir.OP_CONST {
            x = a;
            m = f.constInt(b);
        } else if f.vOp[a] == ir.OP_CONST {
            x = b;
            m = f.constInt(a);
        }
        if x >= 0 && small(m) && small(k) && small(k * m) {
            linAdd(f, d, iv, x, k * m, depth + 1, ref l);
            return;
        }
    }
    if op == ir.OP_SHL && f.vOp[f.vArgs[v][1]] == ir.OP_CONST {
        let s = f.constInt(f.vArgs[v][1]);
        if s >= 0 && s < 31 && small(k) && small(k * (1 << s)) {
            linAdd(f, d, iv, f.vArgs[v][0], k * (1 << s), depth + 1, ref l);
            return;
        }
    }
    if op == ir.OP_PHI && iv {
        var step = 0;
        let s = inductionOf(f, d, v, ref step);
        if s >= 0 {
            linAdd(f, d, iv, s, k, depth + 1, ref l);
            if !small(k) || !small(k * step) {
                l.ok = false;
                return;
            }
            linAddAtom(ref l, ITER_BASE - f.vBlock[v], k * step);
            return;
        }
    }
    linAddAtom(ref l, v, k);
}

// ptrLin adds k times the offset of address p from its memBase to l.
fn ptrLin(view ir.Func f, view analysis.DomTree d, bool iv, int p0, int k, ref Lin l) {
    var p = p0;
    while l.ok {
        let op = f.vOp[p];
        if op == ir.OP_PTRADD {
            linAdd(f, d, iv, f.vArgs[p][1], k, 0, ref l);
            p = f.vArgs[p][0];
            continue;
        }
        if op == ir.OP_COPY {
            p = f.vArgs[p][0];
            continue;
        }
        return;
    }
}

// linDiff is the offset of address a minus that of address b (two
// addresses with the same base).
fn linDiff(view ir.Func f, view analysis.DomTree d, bool iv, int a, int b) : Lin {
    var l = newLin();
    ptrLin(f, d, iv, a, 1, ref l);
    ptrLin(f, d, iv, b, -1, ref l);
    l
}

fn gcd(int a0, int b0) : int {
    var a = if a0 < 0 { 0 - a0 } else { a0 };
    var b = if b0 < 0 { 0 - b0 } else { b0 };
    while b != 0 {
        let t = a % b;
        a = b;
        b = t;
    }
    a
}

// strideDisjoint reports whether accesses a and b (same base, sizes known)
// can never overlap: a's start minus b's start is c + Σ k_i * x_i. When
// every x_i is an iteration count (>= 0) and every k_i has one sign, the
// difference is at least (or at most) c; otherwise it is c modulo the gcd
// G of the k_i, and the accesses never overlap when their byte ranges,
// taken modulo G, do not (elements of stride G, different fields).
fn strideDisjoint(view ir.Func f, view analysis.DomTree d, view Loc a, view Loc b) : bool {
    if a.ptr < 0 || b.ptr < 0 { return false; }
    let l = linDiff(f, d, d.reach.len() > 0, a.ptr, b.ptr);
    if !l.ok { return false; }
    let c = l.c;
    if l.atoms.len() == 0 { return c >= b.size || c + a.size <= 0; }
    var pos = true;
    var neg = true;
    var g = 0;
    var i = 0;
    while i < l.atoms.len() {
        if l.atoms[i] > ITER_BASE || l.coefs[i] < 0 { pos = false; }
        if l.atoms[i] > ITER_BASE || l.coefs[i] > 0 { neg = false; }
        g = gcd(g, l.coefs[i]);
        i += 1;
    }
    if pos && c >= b.size { return true; }
    if neg && c + a.size <= 0 { return true; }
    if g <= 1 { return false; }
    let r = ((c % g) + g) % g;
    r >= b.size && r + a.size <= g
}
