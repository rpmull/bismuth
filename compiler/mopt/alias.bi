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
}

const CLS_NONE = 0;
const CLS_PTR = 1;
const CLS_INT = 2;
const CLS_FLOAT = 3;

fn typeClass(int t) : int {
    if t == ir.PTR { return CLS_PTR; }
    if ir.isFloat(t) { return CLS_FLOAT; }
    if ir.isInt(t) { return CLS_INT; }
    CLS_NONE
}

fn noLoc() : Loc { Loc { base: -1, off: 0, size: 0, known: false, cls: 0 } }

struct Info {
    util.IntMap escaped;    // alloca -> 1 escapes, 0 not
    util.IntMap local;      // escaping slot only reaching nocapture params
    bool tbaa;
}

fn newInfo(view opt.Ctx c, view ir.Func f) : Info {
    var ai = Info { escaped: util.IntMap.new(), local: util.IntMap.new(), tbaa: false };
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
    if u.controlUsers(p).len() > 0 { return true; }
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
    Loc { base: b, off: off, size: size, known: known, cls: CLS_NONE }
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
        if a.known && b.known && a.size >= 0 && b.size >= 0 { return a.off < b.off + b.size && b.off < a.off + a.size; }
        return true;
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
    sameBase(f, a.base, b.base) && a.known && b.known && a.off == b.off && a.size == b.size
}

fn roGlobal(view opt.Ctx c, view ir.Func f, int base) : bool {
    if f.vOp[base] != ir.OP_GLOBALADDR { return false; }
    let g = c.m.globalIndex(f.vSym[base]);
    g >= 0 && c.m.globals[g].readOnly
}

fn libcNoWrite(view str s) : bool {
    " strlen strcmp memcmp puts printf write putchar malloc calloc abort exit _exit sqrt sin cos tan exp log floor ceil fabs round trunc pow fmod atan2 ".contains(" {s} ")
}

fn libcNoIO(view str s) : bool {
    " strlen strcmp memcmp sqrt sin cos tan exp log floor ceil fabs round trunc pow fmod atan2 ".contains(" {s} ")
}

fn libcNoRead(view str s) : bool {
    " putchar malloc calloc abort exit _exit sqrt sin cos tan exp log floor ceil fabs round trunc pow fmod atan2 ".contains(" {s} ")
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
