// sroa: scalar replacement of aggregates (a port of compiler/opt/sroa.go).
// Allocas only accessed at constant offsets by loads, stores and
// constant-size copies are split into one alloca per slice, so mem2reg can
// promote every field (see the Go file for the full description).

import util;
import mir.ir;
import mir.eval;
import mir.analysis;
import mopt.opt;
import mopt.cfg;
import mopt.mem2reg;

const SROA_MAX_SLICES = 64;

struct Slice {
    int off;
    int size;
    int t;
    int alloca;
    bool typed;
}

struct Cand {
    int a;
    bool ok;
    bool dead;
    int align;
    // accesses: offset, size, type
    List<int> accOff;
    List<int> accSize;
    List<int> accT;
    util.IntMap bounds;
    // memcpy/memset ranges [lo, hi)
    List<int> rLo;
    List<int> rHi;
    // links: other candidate, my offset, other's offset, length
    List<int> lOther;
    List<int> lMy;
    List<int> lOth;
    List<int> lN;
    // ranges copied to/from memory that is not split
    List<int> eLo;
    List<int> eHi;
    List<Slice> slices;
    // 8-byte words by offset: WORD_WHOLE or WORD_SPLIT (findWords)
    util.IntMap words;
    // some memset writes it
    bool filled;
}

fn newCand(int a) : Cand {
    Cand {
        a: a, ok: false, dead: false, align: 8, accOff: List<int>(), accSize: List<int>(), accT: List<int>(), bounds: util.IntMap.new(),
        rLo: List<int>(), rHi: List<int>(), lOther: List<int>(), lMy: List<int>(), lOth: List<int>(), lN: List<int>(),
        eLo: List<int>(), eHi: List<int>(), slices: List<Slice>(), words: util.IntMap.new(), filled: false,
    }
}

fn resetCand(ref Cand c) {
    c.accOff = List<int>();
    c.accSize = List<int>();
    c.accT = List<int>();
    c.rLo = List<int>();
    c.rHi = List<int>();
    c.lOther = List<int>();
    c.lMy = List<int>();
    c.lOth = List<int>();
    c.lN = List<int>();
    c.eLo = List<int>();
    c.eHi = List<int>();
    c.slices = List<Slice>();
    c.bounds = util.IntMap.new();
    c.words = util.IntMap.new();
    c.filled = false;
}

fn hasBound(view Cand c, int b) : bool { c.bounds.get(b) >= 0 }

fn addBound(ref Cand c, int b) { ref c.bounds.put(b, 1); }

// lowerBound returns the first slice index whose off >= off.
fn lowerBound(view Cand c, int off) : int {
    var lo = 0;
    var hi = c.slices.len();
    while lo < hi {
        let mid = (lo + hi) / 2;
        if c.slices[mid].off >= off { hi = mid; } else { lo = mid + 1; }
    }
    lo
}

// find returns the slice starting exactly at off (-1 for none).
fn find(view Cand c, int off) : int {
    let i = lowerBound(c, off);
    if i < c.slices.len() && c.slices[i].off == off { return i; }
    -1
}

// span returns the consecutive slices exactly covering [off, off+n)
// (empty if they don't).
fn span(view Cand c, int off, int n) : List<int> {
    var i = lowerBound(c, off);
    var out = List<int>();
    var end = off;
    while i < c.slices.len() && end < off + n {
        let s = c.slices[i];
        if s.off != end { return List<int>(); }
        ref out.push(i);
        end = s.off + s.size;
        i += 1;
    }
    if end != off + n { return List<int>(); }
    out
}

fn canonicalSliceType(int a, int b) : int {
    if a == b { return a; }
    intOfSize(ir.size(a))
}

fn intOfSize(int n) : int {
    if n == 1 { return ir.I8; }
    if n == 2 { return ir.I16; }
    if n == 4 { return ir.I32; }
    if n == 8 { return ir.I64; }
    ir.VOID
}

// convertTo converts x (same size as t) to type t, inserting before u.
fn convertTo(ref ir.Func f, int x, int t, int u) : int {
    var ins = opt.newInserts();
    let r = convertLater(ref f, ref ins, x, t, u);
    opt.flushInserts(ref f, ref ins);
    r
}

// convertLater is convertTo with the values put in place by
// opt.flushInserts.
fn convertLater(ref ir.Func f, ref opt.Inserts ins, int x, int t, int u) : int {
    let xt = f.vType[x];
    if xt == t { return x; }
    if xt == ir.I1 && t == ir.I8 { return opt.insertLater1(ref f, ref ins, u, ir.OP_ZEXT, t, x); }
    if xt == ir.I8 && t == ir.I1 { return opt.insertLater1(ref f, ref ins, u, ir.OP_TRUNC, t, x); }
    if (xt == ir.PTR && t == ir.F64) || (xt == ir.F64 && t == ir.PTR) {
        let mid = opt.insertLater1(ref f, ref ins, u, ir.OP_BITCAST, ir.I64, x);
        return opt.insertLater1(ref f, ref ins, u, ir.OP_BITCAST, t, mid);
    }
    opt.insertLater1(ref f, ref ins, u, ir.OP_BITCAST, t, x)
}

// sroa splits aggregate allocas into scalars. It sets pun when it reads
// or writes memory outside the split allocas with chunks whose type is
// not a field type; in strict mode such allocas are left alone instead.
fn sroa(ref ir.Func f, ref bool pun, bool strict) : bool {
    cfg.removeUnreachable(ref f);
    opt.copyElim(ref f);
    let u = analysis.users(f);
    var cands = List<Cand>();
    for v in f.bValues[f.entry()] {
        if f.vOp[v] == ir.OP_ALLOCA { ref cands.push(newCand(v)); }
    }
    if cands.len() == 0 { return false; }
    var attempt = 0;
    while attempt < 8 {
        var st = Analysis { ptrAi: util.ints(f.numValues(), -1), ptrOff: util.ints(f.numValues(), 0), accs: List<int>() };
        analyze(f, u, ref cands, ref st);
        var kept = false;
        keepCopyOnly(f, ref cands, ref kept);
        if !kept && partition(ref cands, strict) { return rewrite(ref f, ref cands, st, ref pun); }
        attempt += 1;
    }
    false
}

struct Analysis {
    List<int> ptrAi;    // pointer value -> candidate (-1 none)
    List<int> ptrOff;
    List<int> accs;
}

struct Walk {
    bool ok;
    bool simple;
    int simpleT;
    int size;
    int ai;
    List<int> local;
}

fn walk(view ir.Func f, view analysis.UseInfo u, ref Analysis st, ref Walk w, int p, int off) {
    if !w.ok { return; }
    if u.controlCount(p) > 0 {
        w.ok = false;
        return;
    }
    st.ptrAi[p] = w.ai;
    st.ptrOff[p] = off;
    for x in u.valueUsers(p) {
        let op = f.vOp[x];
        if op == ir.OP_PTRADD {
            if f.vArgs[x][0] != p || f.vOp[f.vArgs[x][1]] != ir.OP_CONST {
                w.ok = false;
                return;
            }
            w.simple = false;
            walk(f, u, ref st, ref w, x, off + f.constInt(f.vArgs[x][1]));
            if !w.ok { return; }
        } else if op == ir.OP_LOAD {
            let n = ir.size(f.vType[x]);
            // vector accesses keep the alloca whole
            if off < 0 || off + n > w.size || ir.isVec(f.vType[x]) {
                w.ok = false;
                return;
            }
            if off != 0 || n != w.size || (w.simpleT != ir.VOID && w.simpleT != f.vType[x]) { w.simple = false; }
            w.simpleT = f.vType[x];
            ref w.local.push(x);
        } else if op == ir.OP_STORE {
            if f.vArgs[x][0] != p || f.vArgs[x][1] == p {
                w.ok = false;
                return;
            }
            let vt = f.vType[f.vArgs[x][1]];
            let n = ir.size(vt);
            if off < 0 || off + n > w.size || ir.isVec(vt) {
                w.ok = false;
                return;
            }
            if off != 0 || n != w.size || (w.simpleT != ir.VOID && w.simpleT != vt) { w.simple = false; }
            w.simpleT = vt;
            ref w.local.push(x);
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
            w.simple = false;
            let nv = f.vArgs[x][2];
            if f.vOp[nv] != ir.OP_CONST {
                w.ok = false;
                return;
            }
            let n = f.constInt(nv);
            if n < 0 || off < 0 || off + n > w.size {
                w.ok = false;
                return;
            }
            if op == ir.OP_MEMSET {
                if f.vArgs[x][0] != p || f.vOp[f.vArgs[x][1]] != ir.OP_CONST {
                    w.ok = false;
                    return;
                }
            }
            ref w.local.push(x);
        } else {
            w.ok = false;
            return;
        }
    }
}

fn ptrOf(view Analysis st, int p) : int {
    if p < st.ptrAi.len() { return st.ptrAi[p]; }
    -1
}

// analyze collects accesses of every still-ok candidate.
fn analyze(view ir.Func f, view analysis.UseInfo u, ref List<Cand> cands, ref Analysis st) {
    var seenAcc = util.bools(f.numValues(), false);
    var i = 0;
    while i < cands.len() {
        cands[i].ok = !cands[i].dead && f.vBlock[cands[i].a] >= 0;
        let al = f.vAux2[cands[i].a];
        cands[i].align = if al <= 0 || al > 8 { 8 } else { al };
        resetCand(ref cands[i]);
        i += 1;
    }
    var ai = 0;
    while ai < cands.len() {
        if !cands[ai].ok {
            ai += 1;
            continue;
        }
        let a = cands[ai].a;
        var w = Walk { ok: true, simple: true, simpleT: ir.VOID, size: f.vAuxInt[a], ai: ai, local: List<int>() };
        walk(f, u, ref st, ref w, a, 0);
        if !w.ok || w.simple {
            cands[ai].ok = false;
            cands[ai].dead = true;
            ai += 1;
            continue;
        }
        for x in w.local {
            if !seenAcc[x] {
                seenAcc[x] = true;
                ref st.accs.push(x);
            }
        }
        ai += 1;
    }
    for w in st.accs {
        let op = f.vOp[w];
        if op == ir.OP_LOAD || op == ir.OP_STORE {
            let p = f.vArgs[w][0];
            let pa = ptrOf(st, p);
            if pa < 0 || !cands[pa].ok { continue; }
            let t = if op == ir.OP_STORE { f.vType[f.vArgs[w][1]] } else { f.vType[w] };
            let off = st.ptrOff[p];
            let sz = ir.size(t);
            ref cands[pa].accOff.push(off);
            ref cands[pa].accSize.push(sz);
            ref cands[pa].accT.push(t);
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
            let n = f.constInt(f.vArgs[w][2]);
            let d = ptrOf(st, f.vArgs[w][0]);
            let dok = d >= 0;
            let doff = if dok { st.ptrOff[f.vArgs[w][0]] } else { 0 };
            var s = -1;
            var soff = 0;
            if op != ir.OP_MEMSET {
                s = ptrOf(st, f.vArgs[w][1]);
                if s >= 0 { soff = st.ptrOff[f.vArgs[w][1]]; }
            }
            let sok = s >= 0;
            if n == 0 { continue; }
            if dok && cands[d].ok {
                if op == ir.OP_MEMSET { cands[d].filled = true; }
                ref cands[d].rLo.push(doff);
                ref cands[d].rHi.push(doff + n);
                addBound(ref cands[d], doff);
                addBound(ref cands[d], doff + n);
            }
            if sok && cands[s].ok {
                ref cands[s].rLo.push(soff);
                ref cands[s].rHi.push(soff + n);
                addBound(ref cands[s], soff);
                addBound(ref cands[s], soff + n);
            }
            if dok && sok && cands[d].ok && cands[s].ok {
                ref cands[d].lOther.push(s);
                ref cands[d].lMy.push(doff);
                ref cands[d].lOth.push(soff);
                ref cands[d].lN.push(n);
                ref cands[s].lOther.push(d);
                ref cands[s].lMy.push(soff);
                ref cands[s].lOth.push(doff);
                ref cands[s].lN.push(n);
            } else {
                if dok && cands[d].ok && op != ir.OP_MEMSET {
                    ref cands[d].eLo.push(doff);
                    ref cands[d].eHi.push(doff + n);
                }
                if sok && cands[s].ok {
                    ref cands[s].eLo.push(soff);
                    ref cands[s].eHi.push(soff + n);
                }
            }
        }
    }
    findWords(ref cands);
    for c in ref cands {
        if !c.ok { continue; }
        var k = 0;
        while k < c.accOff.len() {
            let off = c.accOff[k];
            let word = off - off % 8;
            if c.words.get(word) == WORD_WHOLE {
                addBound(ref c, word);
                addBound(ref c, word + 8);
            } else {
                addBound(ref c, off);
                addBound(ref c, off + c.accSize[k]);
            }
            k += 1;
        }
    }
}

const WORD_WHOLE = 1;
const WORD_SPLIT = 2;

fn splitWord(ref Cand c, int off) { ref c.words.put(off - off % 8, WORD_SPLIT); }

// findWords marks the aligned 8-byte words that stay one slice though some
// accesses read or write only a part of them, as those of a union of a
// pointer and an i32 do: one access takes all 8 bytes, and every other one
// is an integer inside the word. A part is then a shift and a truncation
// of the word's register. In two slices each access to all of it would put
// the halves together, and a copy to memory would write them one by one,
// for the next load of 8 bytes to wait for both. Words that are copied to
// each other are alike.
fn findWords(ref List<Cand> cands) {
    for c in ref cands {
        if !c.ok { continue; }
        var k = 0;
        while k < c.accOff.len() {
            let off = c.accOff[k];
            let n = c.accSize[k];
            let t = c.accT[k];
            if n == 8 && off % 8 == 0 {
                if c.words.get(off) != WORD_SPLIT { ref c.words.put(off, WORD_WHOLE); }
            } else if off % 8 + n > 8 || (t != ir.I8 && t != ir.I16 && t != ir.I32) {
                splitWord(ref c, off);
                splitWord(ref c, off + n - 1);
            }
            k += 1;
        }
        k = 0;
        while k < c.rLo.len() {
            if c.rLo[k] % 8 != 0 { splitWord(ref c, c.rLo[k]); }
            if c.rHi[k] % 8 != 0 { splitWord(ref c, c.rHi[k]); }
            k += 1;
        }
    }
    var changed = true;
    while changed {
        changed = false;
        var ci = 0;
        while ci < cands.len() {
            var li = 0;
            while cands[ci].ok && li < cands[ci].lOther.len() {
                let o = cands[ci].lOther[li];
                let my = cands[ci].lMy[li];
                let end = my + cands[ci].lN[li];
                let by = cands[ci].lOth[li] - my;
                li += 1;
                if !cands[o].ok { continue; }
                var w = my - my % 8;
                while w < end {
                    let mine = cands[ci].words.get(w);
                    if by % 8 != 0 {
                        if mine != WORD_SPLIT {
                            ref cands[ci].words.put(w, WORD_SPLIT);
                            changed = true;
                        }
                    } else if mine >= 0 {
                        let other = cands[o].words.get(w + by);
                        // without an access of its own the word is one
                        // slice only where it is aligned
                        let to = if other < 0 && cands[o].align < 8 { WORD_SPLIT } else { max(mine, other) };
                        if other != to {
                            ref cands[o].words.put(w + by, to);
                            changed = true;
                        }
                        if mine != to {
                            ref cands[ci].words.put(w, to);
                            changed = true;
                        }
                    }
                    w += 8;
                }
            }
            ci += 1;
        }
    }
}

// covered reports whether some access or copied range touches [a, b).
fn covered(view Cand c, int a, int b) : bool {
    var i = 0;
    while i < c.accOff.len() {
        if c.accOff[i] < b && a < c.accOff[i] + c.accSize[i] { return true; }
        i += 1;
    }
    i = 0;
    while i < c.rLo.len() {
        if c.rLo[i] < b && a < c.rHi[i] { return true; }
        i += 1;
    }
    false
}

fn sortedBounds(view Cand c) : List<int> {
    var bs = List<int>();
    for k in c.bounds.keys {
        if k >= 0 { ref bs.push(k); }
    }
    var i = 1;
    while i < bs.len() {
        let x = bs[i];
        var j = i - 1;
        while j >= 0 && bs[j] > x {
            bs[j + 1] = bs[j];
            j -= 1;
        }
        bs[j + 1] = x;
        i += 1;
    }
    bs
}

// validSlice reports whether [a, b) can be one scalar slice.
fn validSlice(view Cand c, int a, int b, int align) : bool {
    let n = b - a;
    if n > 8 || intOfSize(n) == ir.VOID { return false; }
    var i = 0;
    while i < c.accOff.len() {
        if c.accOff[i] == a && c.accSize[i] == n { return true; }
        i += 1;
    }
    n <= align && a % n == 0
}

// onlyExactI1 reports whether byte a is only ever accessed by exact i1
// loads/stores.
fn onlyExactI1(view Cand c, int a) : bool {
    var i = 0;
    while i < c.accOff.len() {
        if c.accOff[i] <= a && a < c.accOff[i] + c.accSize[i] && (c.accOff[i] != a || c.accT[i] != ir.I1) { return false; }
        i += 1;
    }
    i = 0;
    while i < c.rLo.len() {
        if c.rLo[i] <= a && a < c.rHi[i] { return false; }
        i += 1;
    }
    true
}

fn failCand(ref Cand c, ref bool failed) {
    if c.ok {
        c.ok = false;
        c.dead = true;
        failed = true;
    }
}

// SROA_COPY_ONLY_MAX is the largest alloca split when it is only ever
// copied whole or in part: past two eightbytes the scalars cost more
// registers and moves than 16-byte copies of the memory do.
const SROA_COPY_ONLY_MAX = 16;

// keepCopyOnly rejects each group of candidates linked by copies that no
// load, store or memset of any member reads or writes and one of which is
// larger than SROA_COPY_ONLY_MAX: such temporaries (a struct returned and
// assigned on, a list element copied to another) stay memory copies, which
// the backend does with vector moves and callslot forwards past them.
fn keepCopyOnly(view ir.Func f, ref List<Cand> cands, ref bool failed) {
    var group = util.ints(cands.len(), -1);
    var ci = 0;
    while ci < cands.len() {
        if !cands[ci].ok || group[ci] >= 0 {
            ci += 1;
            continue;
        }
        var members = List<int>();
        var stack = List<int>();
        ref stack.push(ci);
        group[ci] = ci;
        var accessed = false;
        var big = false;
        while stack.len() > 0 {
            let x = stack[stack.len() - 1];
            ref stack.pop();
            ref members.push(x);
            if cands[x].accOff.len() > 0 || cands[x].filled { accessed = true; }
            if f.vAuxInt[cands[x].a] > SROA_COPY_ONLY_MAX { big = true; }
            for o in cands[x].lOther {
                if cands[o].ok && group[o] < 0 {
                    group[o] = ci;
                    ref stack.push(o);
                }
            }
        }
        if !accessed && big {
            for x in members { failCand(ref cands[x], ref failed); }
        }
        ci += 1;
    }
}

// partition computes the final slices of every candidate. It returns
// false if a candidate had to be rejected (the analysis is then redone).
fn partition(ref List<Cand> cands, bool strict) : bool {
    var failed = false;
    var round = 0;
    while round < 64 {
        var changed = false;
        var ci = 0;
        while ci < cands.len() {
            if !cands[ci].ok {
                ci += 1;
                continue;
            }
            var li = 0;
            while li < cands[ci].lOther.len() {
                let o = cands[ci].lOther[li];
                if cands[o].ok {
                    let my = cands[ci].lMy[li];
                    let n = cands[ci].lN[li];
                    let oth = cands[ci].lOth[li];
                    let bs = sortedBounds(cands[ci]);
                    for b in bs {
                        if b >= my && b <= my + n {
                            let nb = b - my + oth;
                            if !hasBound(cands[o], nb) {
                                addBound(ref cands[o], nb);
                                changed = true;
                            }
                        }
                    }
                }
                li += 1;
            }
            ci += 1;
        }
        ci = 0;
        while ci < cands.len() {
            if !cands[ci].ok {
                ci += 1;
                continue;
            }
            let align = cands[ci].align;
            let bs = sortedBounds(cands[ci]);
            var i = 0;
            while i + 1 < bs.len() {
                let a = bs[i];
                let b = bs[i + 1];
                if covered(cands[ci], a, b) && !validSlice(cands[ci], a, b, align) {
                    // split into aligned power-of-two chunks
                    var x = a;
                    while x < b {
                        var sz = align;
                        while sz > 1 && (x % sz != 0 || x + sz > b) { sz /= 2; }
                        x += sz;
                        if x < b && !hasBound(cands[ci], x) {
                            addBound(ref cands[ci], x);
                            changed = true;
                        }
                    }
                }
                i += 1;
            }
            ci += 1;
        }
        if !changed { break; }
        round += 1;
    }
    var ci = 0;
    while ci < cands.len() {
        if !cands[ci].ok {
            ci += 1;
            continue;
        }
        let bs = sortedBounds(cands[ci]);
        var i = 0;
        while i + 1 < bs.len() {
            let a = bs[i];
            let b = bs[i + 1];
            i += 1;
            if !covered(cands[ci], a, b) { continue; }
            let t = intOfSize(b - a);
            if t == ir.VOID {
                failCand(ref cands[ci], ref failed);
                break;
            }
            // type from accesses exactly covering the slice
            var st = ir.VOID;
            var typed = true;
            var k = 0;
            while k < cands[ci].accOff.len() {
                if cands[ci].accOff[k] == a && cands[ci].accSize[k] == b - a {
                    let xt = cands[ci].accT[k];
                    if st == ir.VOID {
                        st = xt;
                    } else {
                        if st != xt { typed = false; }
                        st = canonicalSliceType(st, xt);
                    }
                }
                k += 1;
            }
            if st == ir.VOID {
                st = t;
                typed = false;
            }
            if st == ir.I1 && !onlyExactI1(cands[ci], a) { st = ir.I8; }
            // (a whole word has no bound inside)
            if b - a < 8 && cands[ci].words.get(a - a % 8) == WORD_WHOLE {
                failCand(ref cands[ci], ref failed);
                break;
            }
            ref cands[ci].slices.push(Slice { off: a, size: b - a, t: st, alloca: -1, typed: typed });
        }
        if cands[ci].ok && cands[ci].slices.len() > SROA_MAX_SLICES { failCand(ref cands[ci], ref failed); }
        ci += 1;
    }
    // strict: no untyped chunk may be copied to/from other memory
    if strict {
        ci = 0;
        while ci < cands.len() {
            if cands[ci].ok {
                let ss = cands[ci].slices;
                for s in ss {
                    if s.typed { continue; }
                    var r = 0;
                    while r < cands[ci].eLo.len() {
                        if s.off < cands[ci].eHi[r] && cands[ci].eLo[r] < s.off + s.size { failCand(ref cands[ci], ref failed); }
                        r += 1;
                    }
                }
            }
            ci += 1;
        }
    }
    // linked copies need identical partitions over the copied ranges
    ci = 0;
    while ci < cands.len() {
        if !cands[ci].ok {
            ci += 1;
            continue;
        }
        var li = 0;
        while li < cands[ci].lOther.len() {
            let o = cands[ci].lOther[li];
            if cands[o].ok {
                let my = cands[ci].lMy[li];
                let n = cands[ci].lN[li];
                let oth = cands[ci].lOth[li];
                let ss = cands[ci].slices;
                for s in ss {
                    if s.off >= my && s.off + s.size <= my + n {
                        let t = find(cands[o], s.off - my + oth);
                        if t < 0 || cands[o].slices[t].size != s.size {
                            failCand(ref cands[ci], ref failed);
                            failCand(ref cands[o], ref failed);
                        }
                    }
                }
            }
            li += 1;
        }
        ci += 1;
    }
    !failed
}

// around returns the slice that holds [off, off+n) and more (-1 for none).
fn around(view Cand c, int off, int n) : int {
    let i = lowerBound(c, off + 1) - 1;
    if i >= 0 && c.slices[i].size > n && off + n <= c.slices[i].off + c.slices[i].size { return i; }
    -1
}

// toBits converts a slice-typed value to an integer of the slice size.
fn toBits(ref ir.Func f, ref opt.Inserts ins, int x, int u) : int {
    let t = f.vType[x];
    if t == ir.I1 { return opt.insertLater1(ref f, ref ins, u, ir.OP_ZEXT, ir.I8, x); }
    if t == ir.F32 || t == ir.F64 || t == ir.PTR { return opt.insertLater1(ref f, ref ins, u, ir.OP_BITCAST, intOfSize(ir.size(t)), x); }
    x
}

// fromBits converts an integer to type t of the same size.
fn fromBits(ref ir.Func f, ref opt.Inserts ins, int x, int t, int u) : int {
    if t == ir.I1 { return opt.insertLater1(ref f, ref ins, u, ir.OP_TRUNC, ir.I1, x); }
    if t == ir.F32 || t == ir.F64 || t == ir.PTR { return opt.insertLater1(ref f, ref ins, u, ir.OP_BITCAST, t, x); }
    x
}

fn candOf(view List<Cand> cands, view Analysis st, int p, ref int off) : int {
    let ai = ptrOf(st, p);
    if ai < 0 || !cands[ai].ok { return -1; }
    off = st.ptrOff[p];
    ai
}

fn offPtr(ref ir.Func f, ref opt.Inserts ins, int p, int k, int u) : int {
    if k == 0 { return p; }
    let kc = ref f.constIntValue(ir.I64, k);
    opt.insertLater2(ref f, ref ins, u, ir.OP_PTRADD, ir.PTR, p, kc)
}

fn rewrite(ref ir.Func f, ref List<Cand> cands, view Analysis st, ref bool pun) : bool {
    var any = false;
    let entry = f.entry();
    var allocas = List<int>();
    var ci = 0;
    while ci < cands.len() {
        if cands[ci].ok {
            any = true;
            var si = 0;
            while si < cands[ci].slices.len() {
                let al = ref f.newValue0(ir.OP_ALLOCA, ir.PTR);
                f.vAuxInt[al] = cands[ci].slices[si].size;
                f.vAux2[al] = cands[ci].slices[si].size;
                f.vBlock[al] = entry;
                ref allocas.push(al);
                cands[ci].slices[si].alloca = al;
                si += 1;
            }
        }
        ci += 1;
    }
    if !any { return false; }
    // the new allocas go after the entry's phis, all at once, the last
    // made first (as when each went in at that place)
    ref allocas.reverse();
    let np = f.numPhis(entry);
    var ev = List<int>.withCapacity(f.bValues[entry].len() + allocas.len());
    for i, x in f.bValues[entry] {
        if i == np { for al in allocas { ref ev.push(al); } }
        ref ev.push(x);
    }
    if np == f.bValues[entry].len() { for al in allocas { ref ev.push(al); } }
    f.bValues[entry] = mem.take(ev);
    // the values made below go in place at the end, all at once
    var ins = opt.newInserts();
    f.deferConsts = true;
    for w in st.accs {
        if f.vBlock[w] < 0 { continue; }
        let op = f.vOp[w];
        if op == ir.OP_LOAD {
            var off = 0;
            let c = candOf(cands, st, f.vArgs[w][0], ref off);
            if c < 0 { continue; }
            let wt = f.vType[w];
            let part = around(cands[c], off, ir.size(wt));
            if part >= 0 {
                let s = cands[c].slices[part];
                let ld = opt.insertLater1(ref f, ref ins, w, ir.OP_LOAD, s.t, s.alloca);
                var x = toBits(ref f, ref ins, ld, w);
                if off > s.off {
                    let k = ref f.constIntValue(ir.I64, (off - s.off) * 8);
                    x = opt.insertLater2(ref f, ref ins, w, ir.OP_LSHR, ir.I64, x, k);
                }
                x = opt.insertLater1(ref f, ref ins, w, ir.OP_TRUNC, wt, x);
                ref f.becomeCopy(w, x);
                continue;
            }
            let ss = span(cands[c], off, ir.size(wt));
            if ss.len() == 1 {
                let s = cands[c].slices[ss[0]];
                let ld = opt.insertLater1(ref f, ref ins, w, ir.OP_LOAD, s.t, s.alloca);
                let cv = convertLater(ref f, ref ins, ld, wt, w);
                ref f.becomeCopy(w, cv);
                continue;
            }
            // compose from several slices (little endian)
            let it = intOfSize(ir.size(wt));
            var acc = -1;
            for si in ss {
                let s = cands[c].slices[si];
                let ld = opt.insertLater1(ref f, ref ins, w, ir.OP_LOAD, s.t, s.alloca);
                var x = toBits(ref f, ref ins, ld, w);
                if f.vType[x] != it { x = opt.insertLater1(ref f, ref ins, w, ir.OP_ZEXT, it, x); }
                let sh = (s.off - off) * 8;
                if sh > 0 {
                    let k = ref f.constIntValue(it, sh);
                    x = opt.insertLater2(ref f, ref ins, w, ir.OP_SHL, it, x, k);
                }
                if acc < 0 { acc = x; } else { acc = opt.insertLater2(ref f, ref ins, w, ir.OP_OR, it, acc, x); }
            }
            let r = fromBits(ref f, ref ins, acc, wt, w);
            ref f.becomeCopy(w, r);
        } else if op == ir.OP_STORE {
            var off = 0;
            let c = candOf(cands, st, f.vArgs[w][0], ref off);
            if c < 0 { continue; }
            let val = f.vArgs[w][1];
            let vt = f.vType[val];
            let part = around(cands[c], off, ir.size(vt));
            if part >= 0 {
                let s = cands[c].slices[part];
                let sh = (off - s.off) * 8;
                let ld = opt.insertLater1(ref f, ref ins, w, ir.OP_LOAD, s.t, s.alloca);
                let old = toBits(ref f, ref ins, ld, w);
                let keep = ref f.constIntValue(ir.I64, ~(((1 << (ir.size(vt) * 8)) - 1) << sh));
                let rest = opt.insertLater2(ref f, ref ins, w, ir.OP_AND, ir.I64, old, keep);
                var x = opt.insertLater1(ref f, ref ins, w, ir.OP_ZEXT, ir.I64, val);
                if sh > 0 {
                    let k = ref f.constIntValue(ir.I64, sh);
                    x = opt.insertLater2(ref f, ref ins, w, ir.OP_SHL, ir.I64, x, k);
                }
                x = opt.insertLater2(ref f, ref ins, w, ir.OP_OR, ir.I64, rest, x);
                let fb = fromBits(ref f, ref ins, x, s.t, w);
                opt.insertLater2(ref f, ref ins, w, ir.OP_STORE, ir.VOID, s.alloca, fb);
                opt.killValue(ref f, w);
                continue;
            }
            let ss = span(cands[c], off, ir.size(vt));
            if ss.len() == 1 {
                let s = cands[c].slices[ss[0]];
                let x = convertLater(ref f, ref ins, val, s.t, w);
                opt.insertLater2(ref f, ref ins, w, ir.OP_STORE, ir.VOID, s.alloca, x);
                opt.killValue(ref f, w);
                continue;
            }
            let it = intOfSize(ir.size(vt));
            let bits = toBits(ref f, ref ins, val, w);
            for si in ss {
                let s = cands[c].slices[si];
                var x = bits;
                let sh = (s.off - off) * 8;
                if sh > 0 {
                    let k = ref f.constIntValue(it, sh);
                    x = opt.insertLater2(ref f, ref ins, w, ir.OP_LSHR, it, x, k);
                }
                let pt = intOfSize(s.size);
                if pt != it { x = opt.insertLater1(ref f, ref ins, w, ir.OP_TRUNC, pt, x); }
                let fb = fromBits(ref f, ref ins, x, s.t, w);
                opt.insertLater2(ref f, ref ins, w, ir.OP_STORE, ir.VOID, s.alloca, fb);
            }
            opt.killValue(ref f, w);
        } else if op == ir.OP_MEMSET {
            var off = 0;
            let c = candOf(cands, st, f.vArgs[w][0], ref off);
            if c < 0 { continue; }
            let n = f.constInt(f.vArgs[w][2]);
            let by = eval.constBits(f, f.vArgs[w][1]) & 255;
            let ss = cands[c].slices;
            for s in ss {
                if s.off < off || s.off + s.size > off + n { continue; }
                var bits = 0;
                var i = 0;
                while i < s.size {
                    bits = bits | (by << (8 * i));
                    i += 1;
                }
                if s.t == ir.I1 { bits = bits & 1; }
                let k = eval.constOfBits(ref f, s.t, bits);
                opt.insertLater2(ref f, ref ins, w, ir.OP_STORE, ir.VOID, s.alloca, k);
            }
            opt.killValue(ref f, w);
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
            let n = f.constInt(f.vArgs[w][2]);
            var doff = 0;
            var soff = 0;
            let dc = candOf(cands, st, f.vArgs[w][0], ref doff);
            let sc = candOf(cands, st, f.vArgs[w][1], ref soff);
            if dc < 0 && sc < 0 { continue; }
            var dsts = List<int>();
            var vals = List<int>();
            if dc >= 0 {
                let ss = cands[dc].slices;
                for s in ss {
                    if s.off < doff || s.off + s.size > doff + n { continue; }
                    let rel = s.off - doff;
                    var val = -1;
                    if sc >= 0 {
                        let src = cands[sc].slices[find(cands[sc], soff + rel)];
                        let ld = opt.insertLater1(ref f, ref ins, w, ir.OP_LOAD, src.t, src.alloca);
                        val = convertLater(ref f, ref ins, ld, s.t, w);
                    } else {
                        if !s.typed { pun = true; }
                        let p = offPtr(ref f, ref ins, f.vArgs[w][1], rel, w);
                        val = opt.insertLater1(ref f, ref ins, w, ir.OP_LOAD, s.t, p);
                    }
                    ref dsts.push(s.alloca);
                    ref vals.push(val);
                }
            } else {
                let ss = cands[sc].slices;
                for s in ss {
                    if s.off < soff || s.off + s.size > soff + n { continue; }
                    if !s.typed { pun = true; }
                    let rel = s.off - soff;
                    let ld = opt.insertLater1(ref f, ref ins, w, ir.OP_LOAD, s.t, s.alloca);
                    ref dsts.push(offPtr(ref f, ref ins, f.vArgs[w][0], rel, w));
                    ref vals.push(ld);
                }
            }
            var i = 0;
            while i < dsts.len() {
                opt.insertLater2(ref f, ref ins, w, ir.OP_STORE, ir.VOID, dsts[i], vals[i]);
                i += 1;
            }
            opt.killValue(ref f, w);
        }
    }
    ref f.flushConsts();
    opt.flushInserts(ref f, ref ins);
    // the old allocas and their PtrAdds die in DCE
    opt.compact(ref f);
    opt.copyElim(ref f);
    opt.dce(ref f);
    mem2reg.mem2Reg(ref f);
    true
}
