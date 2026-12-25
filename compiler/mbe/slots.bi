// slots: stack slot sharing ("stack colouring", as LLVM's StackColoring
// does it with lifetime markers). Lowering gives every local and every
// temporary its own Alloca, so a function with twenty returns of a 1 KB
// result holds twenty 1 KB slots. Two allocas whose contents are never
// needed at the same time can share one frame slot.
//
// The IR has no lifetime markers, so a slot's lifetime comes from its
// accesses. A slot holds a value at a point when some path from the entry
// writes it before the point (forward, "written") and some path from the
// point reads it before overwriting all of it (backward, "read later"):
// live = written & read later. Writing one slot clobbers every other slot
// sharing its space, so two slots interfere when one of them is written
// (or read: an instruction reading one slot and writing another needs
// both) where the other is live. Slots that do not interfere share space:
// greedy colouring, largest first, each group as large and as aligned as
// its largest and most aligned member.
//
// Two refinements (issue #492). Bytes of a slot that no instruction of
// the function writes hold no value (a struct's padding: a literal stores
// its fields, never the gaps between them), so a run of stores that
// covers every byte that is ever written counts as overwriting the whole
// slot; a struct filled field by field in a loop is then dead around the
// back edge. And a Memcpy or Memmove from one slot into another at the
// same offset, after which the source is not read again, doesn't make the
// two interfere: sharing turns it into a copy of a region onto itself,
// which instruction selection drops (sameSlot). A temporary and the
// variable it is moved into share a slot that way.
//
// Only allocas whose address stays analysable take part: the address and
// pointers derived from it (PtrAdd, Copy) may only be loaded from, stored
// to, compared, be a Memcpy/Memmove/Memset operand or an atomic's address,
// or be passed to a defined function's nocapture parameter (which counts
// as a read and a write at the call). Every other use (stored into
// memory, passed to a C function, an indirect call or a parameter that
// captures, a Phi, Select, Bitcast or return) keeps the slot to itself
// for the whole function. Tasks are stackful fibers, so an await or a
// fiber switch is an ordinary call; a closure or a deferred call that
// reaches a slot does so through a pointer stored in memory, which keeps
// the slot unshared. A function that calls setjmp (returns twice, with an
// edge the CFG doesn't show) shares nothing.

import util;
import mir.ir;
import mir.analysis;

// NoCapture says which pointer parameters of the module's defined
// functions never let the address they receive (or a pointer derived from
// it) outlive the call. It is computed over the final IR (noCapture), as
// mopt's nocapture pass does, but optimistically over call-graph cycles.
struct NoCapture {
    // function name -> index k: its parameters are nc[base[k]..base[k] + nparams[k]]
    util.StrMap idx;
    List<int> base;
    List<int> nparams;
    List<bool> nc;
}

fn noNoCapture() : NoCapture { NoCapture { idx: util.StrMap.new(), base: List<int>(), nparams: List<int>(), nc: List<bool>() } }

impl NoCapture {
    // param reports whether parameter k of the named function is known not
    // to be captured.
    fn param(view self, view str name, int k) : bool {
        let i = self.idx.get(name);
        if i < 0 || k < 0 || k >= self.nparams[i] { return false; }
        self.nc[self.base[i] + k]
    }
}

// noCapture computes the nocapture parameters of m's defined functions.
// A parameter is captured when its address reaches a use other than the
// ones listed at the top of the file, or a parameter of a callee that is
// captured; a parameter passed only to nocapture parameters (itself
// included, in recursion) is not.
fn noCapture(view ir.Module m) : NoCapture {
    var r = noNoCapture();
    var total = 0;
    // fk[fi]: function fi's index in r (-1: not defined, or a duplicate)
    var fk = util.ints(m.funcs.len(), -1);
    var fi = 0;
    while fi < m.funcs.len() {
        if m.funcs[fi].linkage != ir.LINK_IMPORT && m.funcs[fi].blocks.len() > 0 && r.idx.get(m.funcs[fi].name) < 0 {
            fk[fi] = r.base.len();
            ref r.idx.put(m.funcs[fi].name, r.base.len());
            ref r.base.push(total);
            ref r.nparams.push(m.funcs[fi].paramValues.len());
            total += m.funcs[fi].paramValues.len();
        }
        fi += 1;
    }
    r.nc = util.bools(total, false);
    // an edge from -> to: from is nocapture only if to is
    var eFrom = List<int>();
    var eTo = List<int>();
    fi = 0;
    while fi < m.funcs.len() {
        if fk[fi] >= 0 { scanParams(ref r, m.funcs[fi], r.base[fk[fi]], ref eFrom, ref eTo); }
        fi += 1;
    }
    // falsify from the captured parameters backwards along the edges
    var revStart = util.ints(total + 1, 0);
    for t in eTo { revStart[t + 1] += 1; }
    var i = 0;
    while i < total {
        revStart[i + 1] += revStart[i];
        i += 1;
    }
    var fill = util.ints(total, 0);
    var rev = util.ints(eFrom.len(), 0);
    i = 0;
    while i < eFrom.len() {
        let t = eTo[i];
        rev[revStart[t] + fill[t]] = eFrom[i];
        fill[t] += 1;
        i += 1;
    }
    var work = List<int>();
    i = 0;
    while i < total {
        if !r.nc[i] { ref work.push(i); }
        i += 1;
    }
    while work.len() > 0 {
        let t = (ref work.pop())!;
        var j = revStart[t];
        while j < revStart[t + 1] {
            let from = rev[j];
            if r.nc[from] {
                r.nc[from] = false;
                ref work.push(from);
            }
            j += 1;
        }
    }
    r
}

// scanParams sets the nocapture flags of f's parameters (from b in r.nc)
// as far as f itself decides them, and adds the edges to the callee
// parameters they also depend on.
fn scanParams(ref NoCapture r, view ir.Func f, int b, ref List<int> eFrom, ref List<int> eTo) {
    var haveUsers = false;
    var u = analysis.UseInfo { vStart: List<int>(), vList: List<int>(), cStart: List<int>(), cList: List<int>() };
    var k = 0;
    while k < f.paramValues.len() {
        let p = f.paramValues[k];
        if p < 0 || f.vBlock[p] < 0 {
            // an unused parameter captures nothing
            r.nc[b + k] = true;
        } else if f.vType[p] == ir.PTR {
            if !haveUsers {
                u = analysis.users(f);
                haveUsers = true;
            }
            r.nc[b + k] = paramWalk(r, f, p, u, b + k, ref eFrom, ref eTo);
        }
        k += 1;
    }
}

// paramWalk walks the uses of parameter value p (parameter id pid) and
// the pointers derived from it. It returns false when one of them
// captures, and adds an edge for each defined callee parameter it is
// passed to.
fn paramWalk(view NoCapture r, view ir.Func f, int p, view analysis.UseInfo u, int pid, ref List<int> eFrom, ref List<int> eTo) : bool {
    var seen = util.IntMap.new();
    var stack = List<int>();
    ref stack.push(p);
    ref seen.put(p, 1);
    while stack.len() > 0 {
        let x = (ref stack.pop())!;
        if u.controlCount(x) > 0 { return false; }
        for w in u.valueUsers(x) {
            if f.vBlock[w] < 0 { continue; }
            let op = f.vOp[w];
            if op == ir.OP_PTRADD || op == ir.OP_COPY {
                if f.vArgs[w][0] != x || (op == ir.OP_PTRADD && f.vArgs[w][1] == x) { return false; }
                if seen.get(w) < 0 {
                    ref seen.put(w, 1);
                    ref stack.push(w);
                }
            } else if op == ir.OP_CALL {
                let callee = r.idx.get(f.vSym[w]);
                if callee < 0 { return false; }
                var j = 0;
                for a in f.vArgs[w] {
                    if a == x {
                        if j >= r.nparams[callee] { return false; }
                        let q = r.base[callee] + j;
                        if q != pid {
                            ref eFrom.push(pid);
                            ref eTo.push(q);
                        }
                    }
                    j += 1;
                }
            } else if !plainUse(f, w, x) {
                return false;
            }
        }
    }
    true
}

// plainUse reports whether value w's use of the pointer x is a memory
// access through it, or a compare, which neither captures it nor makes a
// new pointer from it (calls, PtrAdd and Copy are handled by the callers).
fn plainUse(view ir.Func f, int w, int x) : bool {
    let op = f.vOp[w];
    let a = f.vArgs[w];
    if op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD || op == ir.OP_ICMP { return true; }
    if op == ir.OP_STORE || op == ir.OP_ATOMICSTORE || op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG { return a[1] != x; }
    if op == ir.OP_ATOMICCAS { return a[1] != x && a[2] != x; }
    if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE { return a[2] != x; }
    if op == ir.OP_MEMSET { return a[1] != x && a[2] != x; }
    false
}

// Plan says which allocas share a frame slot: group[v] is the group of
// alloca v (-1: a slot of its own) and off[v] its offset in the group's
// slot, gSize and gAlign each group's slot.
struct Plan {
    List<int> group;
    List<int> off;
    List<int> gSize;
    List<int> gAlign;
}

fn noPlan() : Plan { Plan { group: List<int>(), off: List<int>(), gSize: List<int>(), gAlign: List<int>() } }

// offset is alloca v's offset in its slot.
impl Plan {
    fn offset(view self, int v) : int { if v < self.off.len() { self.off[v] } else { 0 } }
}

// most allocas tracked in one function (the largest are kept); the
// interference matrix is MAX_TRACKED^2 bits
const MAX_TRACKED = 2048;

// event flags of an access
const EV_USE = 1;
const EV_DEF = 2;
const EV_KILL = 4;
// a Memcpy/Memmove's source, a slot at a known offset, whose destination
// is another such slot: when the source is not read again, the two need
// not interfere there, if they are placed so that the copy is onto itself
const EV_COPYSRC = 8;

// allocaSize is the slot size of alloca v, as isel gives it.
fn allocaSize(view ir.Func f, int v) : int { if f.vAuxInt[v] <= 0 { 1 } else { f.vAuxInt[v] } }

fn allocaAlign(view ir.Func f, int v) : int { if f.vAux2[v] <= 0 { 1 } else { f.vAux2[v] } }

// returnsTwice reports whether a callee name is one of the setjmp family.
fn returnsTwice(view str name) : bool { name.contains("setjmp") || name == "vfork" || name == "getcontext" || name == "savectx" }

// callsReturnsTwice reports whether f calls (or takes the address of) a
// function that returns a second time. What its slots held at the first
// return must still be there at the second one, wherever the program was
// in between, which the order of f's blocks does not say.
fn callsReturnsTwice(view ir.Func f) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            if (f.vOp[v] == ir.OP_CALL || f.vOp[v] == ir.OP_FUNCADDR) && returnsTwice(f.vSym[v]) { return true; }
        }
    }
    false
}

// share plans the slots of f's entry allocas. keepVars keeps the slots of
// the debugger's variables (and of the values it follows) to themselves,
// since their locations are described for the whole function.
fn share(view ir.Func f, view NoCapture nc, bool keepVars) : Plan {
    var plan = noPlan();
    if f.blocks.len() == 0 { return plan; }
    let n = f.numValues();
    var allocas = List<int>();
    for v in f.bValues[f.entry()] {
        if f.vOp[v] == ir.OP_ALLOCA { ref allocas.push(v); }
    }
    if allocas.len() < 2 { return plan; }
    if callsReturnsTwice(f) { return plan; }
    // with debug information, a variable's slot, or one a value the
    // debugger follows points into, keeps its own space
    var excluded = util.bools(n, false);
    if keepVars {
        for s in f.dvSlot {
            if s >= 0 && s < n { excluded[s] = true; }
        }
        for s in f.dbgVal {
            if s >= 0 && s < n { excluded[s] = true; }
        }
    }
    let u = analysis.users(f);
    // derived[x]: the alloca (index into allocas) pointer x is derived from,
    // doff[x] its constant offset into it (-1: not constant)
    var derived = util.ints(n, -1);
    var doff = util.ints(n, -1);
    var escaped = util.bools(allocas.len(), false);
    var ai = 0;
    while ai < allocas.len() {
        let a = allocas[ai];
        if excluded[a] {
            escaped[ai] = true;
            ai += 1;
            continue;
        }
        var stack = List<int>();
        ref stack.push(a);
        derived[a] = ai;
        doff[a] = 0;
        while stack.len() > 0 && !escaped[ai] {
            let x = (ref stack.pop())!;
            if u.controlCount(x) > 0 {
                escaped[ai] = true;
                break;
            }
            for w in u.valueUsers(x) {
                if f.vBlock[w] < 0 { continue; }
                let op = f.vOp[w];
                if op == ir.OP_PTRADD || op == ir.OP_COPY {
                    if f.vArgs[w][0] != x || (op == ir.OP_PTRADD && f.vArgs[w][1] == x) || derived[w] >= 0 || excluded[w] {
                        escaped[ai] = true;
                        break;
                    }
                    derived[w] = ai;
                    if op == ir.OP_COPY {
                        doff[w] = doff[x];
                    } else if doff[x] >= 0 && f.vOp[f.vArgs[w][1]] == ir.OP_CONST && f.constInt(f.vArgs[w][1]) >= 0 {
                        doff[w] = doff[x] + f.constInt(f.vArgs[w][1]);
                    }
                    ref stack.push(w);
                } else if op == ir.OP_CALL {
                    var j = 0;
                    for arg in f.vArgs[w] {
                        if arg == x && !nc.param(f.vSym[w], j) { escaped[ai] = true; }
                        j += 1;
                    }
                    if escaped[ai] { break; }
                } else if !plainUse(f, w, x) {
                    escaped[ai] = true;
                    break;
                }
            }
        }
        ai += 1;
    }
    // tracked allocas, largest first (the cap keeps the largest)
    var order = List<int>();
    ai = 0;
    while ai < allocas.len() {
        if !escaped[ai] { ref order.push(ai); }
        ai += 1;
    }
    if order.len() < 2 { return plan; }
    ref order.sortByInPlace((x, y) => {
        let sx = allocaSize(f, allocas[x]);
        let sy = allocaSize(f, allocas[y]);
        sx > sy || (sx == sy && x < y)
    });
    if order.len() > MAX_TRACKED { ref order.truncate(MAX_TRACKED); }
    let nt = order.len();
    var trackOf = util.ints(allocas.len(), -1);
    var t = 0;
    while t < nt {
        trackOf[order[t]] = t;
        t += 1;
    }
    var tr = util.ints(n, -1);
    var x = 0;
    while x < n {
        if derived[x] >= 0 { tr[x] = trackOf[derived[x]]; }
        x += 1;
    }
    let words = (nt + 63) / 64;
    // the accesses, block by block: evAt[k]..evAt[k+1] are event k's
    // entries, a slot and its flags in evSlot/evFlags (and for a write of
    // known extent its offset and length in evOff/evLen); a block's events
    // are bEv[b]..bEvEnd[b]
    let nb = f.numBlocks();
    var bEv = util.ints(nb + 1, 0);
    var bEvEnd = util.ints(nb, 0);
    var ev = Events { at: List<int>(), slot: List<int>(), flags: List<int>(), off: List<int>(), len: List<int>() };
    for b in f.blocks {
        bEv[b] = ev.at.len();
        for v in f.bValues[b] {
            let start = ev.slot.len();
            addEvents(f, v, tr, doff, ref ev);
            if ev.slot.len() > start { ref ev.at.push(start); }
        }
        bEvEnd[b] = ev.at.len();
    }
    ref ev.at.push(ev.slot.len());
    var slotSize = util.ints(nt, 0);
    t = 0;
    while t < nt {
        slotSize[t] = allocaSize(f, allocas[order[t]]);
        t += 1;
    }
    let holes = unwritten(ev, slotSize);
    for b in f.blocks { markKills(ref ev, bEv[b], bEvEnd[b], slotSize, holes); }
    let evAt = ev.at;
    let evSlot = ev.slot;
    let evFlags = ev.flags;
    // block summaries: gen (written), ue (read before killed), kill
    var gen = util.ints(nb * words, 0);
    var ue = util.ints(nb * words, 0);
    var kill = util.ints(nb * words, 0);
    for b in f.blocks {
        let o = b * words;
        var e = bEv[b];
        while e < bEvEnd[b] {
            var j = evAt[e];
            while j < evAt[e + 1] {
                let s = evSlot[j];
                let fl = evFlags[j];
                let wi = o + s / 64;
                let bit = 1 << (s % 64);
                if fl & EV_USE != 0 && kill[wi] & bit == 0 { ue[wi] = ue[wi] | bit; }
                if fl & EV_DEF != 0 { gen[wi] = gen[wi] | bit; }
                j += 1;
            }
            // kills after the event's reads
            j = evAt[e];
            while j < evAt[e + 1] {
                let s = evSlot[j];
                if evFlags[j] & EV_KILL != 0 {
                    let wi = o + s / 64;
                    kill[wi] = kill[wi] | (1 << (s % 64));
                }
                j += 1;
            }
            e += 1;
        }
    }
    // forward: written on entry to / exit from each block
    var wIn = util.ints(nb * words, 0);
    var wOut = util.ints(nb * words, 0);
    var changed = true;
    while changed {
        changed = false;
        for b in f.blocks {
            let o = b * words;
            var k = 0;
            while k < words {
                var acc = 0;
                for p in f.bPreds[b] { acc = acc | wOut[p * words + k]; }
                wIn[o + k] = acc;
                let out = acc | gen[o + k];
                if out != wOut[o + k] {
                    wOut[o + k] = out;
                    changed = true;
                }
                k += 1;
            }
        }
    }
    // backward: read later on entry to / exit from each block
    var rIn = util.ints(nb * words, 0);
    var rOut = util.ints(nb * words, 0);
    changed = true;
    while changed {
        changed = false;
        var bi = f.blocks.len() - 1;
        while bi >= 0 {
            let b = f.blocks[bi];
            bi -= 1;
            let o = b * words;
            var k = 0;
            while k < words {
                var acc = 0;
                for s in f.bSuccs[b] { acc = acc | rIn[s * words + k]; }
                rOut[o + k] = acc;
                let inn = ue[o + k] | (acc & ~kill[o + k]);
                if inn != rIn[o + k] {
                    rIn[o + k] = inn;
                    changed = true;
                }
                k += 1;
            }
        }
    }
    // interference: at each access that writes, the written slots against
    // every slot live after it and every slot it reads. adj[d] has the
    // slots live where d is written; full[d] those of them live where d is
    // written at an unknown offset or extent, and [wLo[d], wHi[d]) spans
    // the bytes of d's other such writes
    var adj = util.ints(nt * words, 0);
    var full = util.ints(nt * words, 0);
    var wLo = util.ints(nt, 0);
    var wHi = util.ints(nt, 0);
    var r = util.ints(words, 0);
    var w = util.ints(words, 0);
    var live = util.ints(words, 0);
    var rAfter = List<int>();
    // the copies whose source dies at them (see EV_COPYSRC): slot pS[i]'s
    // byte pDelta[i] + k is slot pD[i]'s byte k when they are placed so
    // that the copy moves nothing
    var pS = List<int>();
    var pD = List<int>();
    var pDelta = List<int>();
    for b in f.blocks {
        let o = b * words;
        let e0 = bEv[b];
        let e1 = bEvEnd[b];
        if e0 == e1 { continue; }
        // read-later after each event, backwards
        rAfter = util.ints((e1 - e0) * words, 0);
        var k = 0;
        while k < words {
            r[k] = rOut[o + k];
            k += 1;
        }
        var e = e1 - 1;
        while e >= e0 {
            k = 0;
            while k < words {
                rAfter[(e - e0) * words + k] = r[k];
                k += 1;
            }
            var j = evAt[e];
            while j < evAt[e + 1] {
                let s = evSlot[j];
                if evFlags[j] & EV_KILL != 0 { r[s / 64] = r[s / 64] & ~(1 << (s % 64)); }
                j += 1;
            }
            j = evAt[e];
            while j < evAt[e + 1] {
                let s = evSlot[j];
                if evFlags[j] & EV_USE != 0 { r[s / 64] = r[s / 64] | (1 << (s % 64)); }
                j += 1;
            }
            e -= 1;
        }
        // written, forwards
        k = 0;
        while k < words {
            w[k] = wIn[o + k];
            k += 1;
        }
        e = e0;
        while e < e1 {
            var hasDef = false;
            var j = evAt[e];
            while j < evAt[e + 1] {
                let s = evSlot[j];
                if evFlags[j] & EV_DEF != 0 {
                    w[s / 64] = w[s / 64] | (1 << (s % 64));
                    hasDef = true;
                }
                j += 1;
            }
            if hasDef {
                k = 0;
                while k < words {
                    live[k] = rAfter[(e - e0) * words + k] & w[k];
                    k += 1;
                }
                j = evAt[e];
                while j < evAt[e + 1] {
                    let s = evSlot[j];
                    let after = rAfter[(e - e0) * words + s / 64] & (1 << (s % 64)) != 0;
                    if evFlags[j] & EV_COPYSRC == 0 || after {
                        live[s / 64] = live[s / 64] | (1 << (s % 64));
                    } else {
                        // a copy's source that dies here: see the copies below
                        var jd = evAt[e];
                        while jd < evAt[e + 1] {
                            if evFlags[jd] & EV_DEF != 0 {
                                ref pS.push(s);
                                ref pD.push(evSlot[jd]);
                                ref pDelta.push(ev.off[j] - ev.off[jd]);
                            }
                            jd += 1;
                        }
                    }
                    j += 1;
                }
                j = evAt[e];
                while j < evAt[e + 1] {
                    if evFlags[j] & EV_DEF != 0 {
                        let d = evSlot[j];
                        let ro = d * words;
                        let known = ev.off[j] >= 0 && ev.len[j] > 0;
                        var other = false;
                        k = 0;
                        while k < words {
                            adj[ro + k] = adj[ro + k] | live[k];
                            if !known { full[ro + k] = full[ro + k] | live[k]; }
                            let mine = if k == d / 64 { 1 << (d % 64) } else { 0 };
                            if live[k] & ~mine != 0 { other = true; }
                            k += 1;
                        }
                        if known && other {
                            let lo = ev.off[j];
                            let hi = ev.off[j] + ev.len[j];
                            if wHi[d] <= wLo[d] {
                                wLo[d] = lo;
                                wHi[d] = hi;
                            } else {
                                wLo[d] = min(wLo[d], lo);
                                wHi[d] = max(wHi[d], hi);
                            }
                        }
                    }
                    j += 1;
                }
            }
            e += 1;
        }
    }
    // sym: adj made symmetric, without self edges
    var sym = adj.clone();
    var i = 0;
    while i < nt {
        let ro = i * words;
        var k = 0;
        while k < words {
            var bits = adj[ro + k];
            var bpos = 0;
            while bits != 0 {
                if bits & 1 != 0 {
                    let j = k * 64 + bpos;
                    sym[j * words + i / 64] = sym[j * words + i / 64] | (1 << (i % 64));
                }
                bits = (bits >> 1) & 9223372036854775807;
                bpos += 1;
            }
            k += 1;
        }
        i += 1;
    }
    i = 0;
    while i < nt {
        sym[i * words + i / 64] = sym[i * words + i / 64] & ~(1 << (i % 64));
        i += 1;
    }
    let ix = Interf { adj: mem.take(adj), full: mem.take(full), wLo: mem.take(wLo), wHi: mem.take(wHi), words: words };
    // copies: a copy's source and destination, if nothing else keeps them
    // apart, go in one class at the offsets that make the copy move
    // nothing (a payload taken out of a result, a struct built in a
    // temporary and moved into a variable, a tuple of moved values). A
    // class's members sit at fixed offsets from its start; members that
    // interfere may share a class only where their bytes don't overlap.
    var cls = util.ints(nt, 0);
    var rel = util.ints(nt, 0);
    var members = List<List<int>>();
    var cSize = util.ints(nt, 0);
    var cAlign = util.ints(nt, 0);
    var tSize = util.ints(nt, 0);
    var tAlign = util.ints(nt, 0);
    t = 0;
    while t < nt {
        cls[t] = t;
        var one = List<int>();
        ref one.push(t);
        ref members.push(one);
        tSize[t] = allocaSize(f, allocas[order[t]]);
        tAlign[t] = allocaAlign(f, allocas[order[t]]);
        cSize[t] = tSize[t];
        cAlign[t] = tAlign[t];
        t += 1;
    }
    // the largest copies first
    var pOrder = List<int>();
    i = 0;
    while i < pS.len() {
        ref pOrder.push(i);
        i += 1;
    }
    ref pOrder.sortByInPlace((x, y) => tSize[pD[x]] > tSize[pD[y]] || (tSize[pD[x]] == tSize[pD[y]] && x < y));
    for pi in pOrder {
        let c1 = cls[pS[pi]];
        let c2 = cls[pD[pi]];
        if c1 == c2 { continue; }
        // c2 starts at d2 from c1's start; the merged class starts at lo
        let d2 = rel[pS[pi]] + pDelta[pi] - rel[pD[pi]];
        let lo = min(0, d2);
        if canJoin(ix, members[c1], members[c2], rel, -lo, d2 - lo, tSize, tAlign, cls, pS, pD, pDelta) {
            let sh1 = -lo;
            let sh2 = d2 - lo;
            for x in members[c1] { rel[x] += sh1; }
            var moved = mem.take(members[c2]);
            for x in moved {
                rel[x] += sh2;
                cls[x] = c1;
                ref members[c1].push(x);
            }
            cSize[c1] = 0;
            for x in members[c1] { cSize[c1] = max(cSize[c1], rel[x] + tSize[x]); }
            cAlign[c1] = max(cAlign[c1], cAlign[c2]);
        }
    }
    // class interference: of any two members, and of a copy's source and
    // destination left in different classes
    var cAdj = util.ints(nt * words, 0);
    t = 0;
    while t < nt {
        let co = cls[t] * words;
        var k = 0;
        while k < words {
            cAdj[co + k] = cAdj[co + k] | sym[t * words + k];
            k += 1;
        }
        t += 1;
    }
    i = 0;
    while i < pS.len() {
        let a = pS[i];
        let b = pD[i];
        if cls[a] != cls[b] {
            cAdj[cls[a] * words + b / 64] = cAdj[cls[a] * words + b / 64] | (1 << (b % 64));
            cAdj[cls[b] * words + a / 64] = cAdj[cls[b] * words + a / 64] | (1 << (a % 64));
        }
        i += 1;
    }
    // greedy colouring of the classes, largest first
    var cOrder = List<int>();
    t = 0;
    while t < nt {
        if cls[t] == t { ref cOrder.push(t); }
        t += 1;
    }
    ref cOrder.sortByInPlace((x, y) => cSize[x] > cSize[y] || (cSize[x] == cSize[y] && x < y));
    plan.group = util.ints(n, -1);
    plan.off = util.ints(n, 0);
    var gBits = List<int>();
    var ng = 0;
    for c in cOrder {
        let ro = c * words;
        var g = 0;
        var found = -1;
        while g < ng && found < 0 {
            var free = true;
            var k = 0;
            while k < words && free {
                if cAdj[ro + k] & gBits[g * words + k] != 0 { free = false; }
                k += 1;
            }
            if free { found = g; }
            g += 1;
        }
        if found < 0 {
            found = ng;
            ng += 1;
            var k = 0;
            while k < words {
                ref gBits.push(0);
                k += 1;
            }
            ref plan.gSize.push(cSize[c]);
            ref plan.gAlign.push(cAlign[c]);
        }
        if cSize[c] > plan.gSize[found] { plan.gSize[found] = cSize[c]; }
        if cAlign[c] > plan.gAlign[found] { plan.gAlign[found] = cAlign[c]; }
        for x in members[c] {
            gBits[found * words + x / 64] = gBits[found * words + x / 64] | (1 << (x % 64));
            let v = allocas[order[x]];
            plan.group[v] = found;
            plan.off[v] = rel[x];
        }
    }
    plan
}

// Interf is the interference of the tracked slots (see share).
struct Interf {
    List<int> adj;
    List<int> full;
    List<int> wLo;
    List<int> wHi;
    int words;
}

// clobbers reports whether slot a, at byte pa of a class, is written
// where slot b, at pb, holds a value, on bytes of b's.
fn clobbers(view Interf ix, view List<int> tSize, int a, int pa, int b, int pb) : bool {
    let k = a * ix.words + b / 64;
    let bit = 1 << (b % 64);
    if ix.adj[k] & bit == 0 { return false; }
    if ix.full[k] & bit != 0 { return pa < pb + tSize[b] && pb < pa + tSize[a]; }
    pa + ix.wLo[a] < pb + tSize[b] && pb < pa + ix.wHi[a]
}

// canJoin reports whether the classes with members m1 and m2 may be one
// class with m1's members moved by sh1 and m2's by sh2: each member stays
// aligned, no member is written on bytes of another's that holds a value
// then, and no copy between them (pS, pD, pDelta) is left with source and
// destination overlapping anywhere but onto itself.
fn canJoin(view Interf ix, view List<int> m1, view List<int> m2, view List<int> rel, int sh1, int sh2, view List<int> tSize, view List<int> tAlign, view List<int> cls, view List<int> pS, view List<int> pD, view List<int> pDelta) : bool {
    if m1.len() * m2.len() > 4096 { return false; }
    for x in m1 {
        if (rel[x] + sh1) % tAlign[x] != 0 { return false; }
    }
    for y in m2 {
        if (rel[y] + sh2) % tAlign[y] != 0 { return false; }
    }
    for x in m1 {
        let px = rel[x] + sh1;
        for y in m2 {
            let py = rel[y] + sh2;
            if clobbers(ix, tSize, x, px, y, py) || clobbers(ix, tSize, y, py, x, px) { return false; }
        }
    }
    let c1 = cls[m1[0]];
    let c2 = cls[m2[0]];
    var i = 0;
    while i < pS.len() {
        let a = pS[i];
        let b = pD[i];
        if (cls[a] == c1 && cls[b] == c2) || (cls[a] == c2 && cls[b] == c1) {
            let pa = rel[a] + (if cls[a] == c1 { sh1 } else { sh2 });
            let pb = rel[b] + (if cls[b] == c1 { sh1 } else { sh2 });
            if pb != pa + pDelta[i] && pa < pb + tSize[b] && pb < pa + tSize[a] { return false; }
        }
        i += 1;
    }
    true
}

// Events are the accesses to tracked slots (see share).
struct Events {
    List<int> at;
    List<int> slot;
    List<int> flags;
    List<int> off;
    List<int> len;
}

// addEvents appends value v's accesses to tracked slots. tr maps a
// pointer to its tracked slot (-1 for none), doff to its constant offset.
fn addEvents(view ir.Func f, int v, view List<int> tr, view List<int> doff, ref Events ev) {
    let op = f.vOp[v];
    let a = f.vArgs[v];
    if op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD {
        addEv(ref ev, tr[a[0]], EV_USE, -1, 0);
    } else if op == ir.OP_STORE {
        addEv(ref ev, tr[a[0]], EV_DEF, doff[a[0]], ir.size(f.vType[a[1]]));
    } else if op == ir.OP_ATOMICSTORE || op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG || op == ir.OP_ATOMICCAS {
        addEv(ref ev, tr[a[0]], EV_USE | EV_DEF, -1, 0);
    } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
        let n = if f.vOp[a[2]] == ir.OP_CONST { f.constInt(a[2]) } else { -1 };
        if op != ir.OP_MEMSET {
            var fl = EV_USE;
            if n > 0 && tr[a[0]] >= 0 && tr[a[1]] >= 0 && tr[a[0]] != tr[a[1]] && doff[a[0]] >= 0 && doff[a[1]] >= 0 { fl = fl | EV_COPYSRC; }
            // (a read's offset and length are only used for copies)
            addEv(ref ev, tr[a[1]], fl, doff[a[1]], n);
        }
        addEv(ref ev, tr[a[0]], EV_DEF, if n > 0 { doff[a[0]] } else { -1 }, n);
    } else if op == ir.OP_CALL {
        for x in a { addEv(ref ev, tr[x], EV_USE | EV_DEF, -1, 0); }
    }
}

fn addEv(ref Events ev, int s, int fl, int off, int n) {
    if s < 0 { return; }
    ref ev.slot.push(s);
    ref ev.flags.push(fl);
    ref ev.off.push(off);
    ref ev.len.push(n);
}

// unwritten lists, for each slot, the byte ranges no access in the
// function writes (lo, hi pairs, sorted): none when some write's offset or
// extent is unknown (a call, an atomic, a store at a variable index).
fn unwritten(view Events ev, view List<int> slotSize) : List<List<int>> {
    let nt = slotSize.len();
    var whole = util.bools(nt, false);
    var w = List<List<int>>();
    var t = 0;
    while t < nt {
        ref w.push(List<int>());
        t += 1;
    }
    var j = 0;
    while j < ev.slot.len() {
        let s = ev.slot[j];
        if ev.flags[j] & EV_DEF != 0 && !whole[s] {
            if ev.off[j] < 0 || ev.len[j] <= 0 {
                whole[s] = true;
            } else {
                ref w[s].push(ev.off[j]);
                ref w[s].push(ev.off[j] + ev.len[j]);
            }
        }
        j += 1;
    }
    var holes = List<List<int>>();
    t = 0;
    while t < nt {
        var h = List<int>();
        if !whole[t] {
            // the written ranges by start, then the gaps between them
            let ws = w[t];
            var idx = List<int>();
            var k = 0;
            while k < ws.len() {
                ref idx.push(k);
                k += 2;
            }
            ref idx.sortByInPlace((x, y) => ws[x] < ws[y]);
            var at = 0;
            for i in idx {
                if ws[i] > at && at < slotSize[t] {
                    ref h.push(at);
                    ref h.push(min(ws[i], slotSize[t]));
                }
                if ws[i + 1] > at { at = ws[i + 1]; }
            }
            if at < slotSize[t] {
                ref h.push(at);
                ref h.push(slotSize[t]);
            }
        }
        ref holes.push(h);
        t += 1;
    }
    holes
}

// markKills finds, in the block whose events are e0..e1, the runs of
// writes of known extent that cover a whole slot before anything reads it
// (a struct initialized field by field, a Memcpy or Memset of all of it),
// and marks the first write of each run as killing the slot: what it held
// before the run is not read again. Bytes that nothing in the function
// writes (holes) count as covered: they hold no value to keep. A read of
// the slot, or a write of unknown extent (a call), ends a run.
fn markKills(ref Events ev, int e0, int e1, view List<int> slotSize, view List<List<int>> holes) {
    // per slot in a run: the entry that started it, and the covered
    // intervals [lo, hi) (sorted, disjoint), cleared for each run
    var runStart = util.IntMap.new();
    var cover = List<List<int>>();
    var e = e0;
    while e < e1 {
        var j = ev.at[e];
        while j < ev.at[e + 1] {
            let s = ev.slot[j];
            let fl = ev.flags[j];
            if fl & EV_USE != 0 { ref runStart.put(s, -1); }
            if fl & EV_DEF != 0 {
                if ev.off[j] < 0 || ev.len[j] <= 0 {
                    ref runStart.put(s, -1);
                } else {
                    var r = runStart.get(s);
                    // IntMap.get gives -1 for a missing key
                    if r < 0 {
                        r = cover.len();
                        ref cover.push(List<int>());
                        ref runStart.put(s, r);
                        ref cover[r].push(j);
                        let h = holes[s];
                        var k = 0;
                        while k < h.len() {
                            addCover(ref cover[r], h[k], h[k + 1], slotSize[s]);
                            k += 2;
                        }
                    }
                    if addCover(ref cover[r], ev.off[j], ev.off[j] + ev.len[j], slotSize[s]) {
                        let first = cover[r][0];
                        ev.flags[first] = ev.flags[first] | EV_KILL;
                        ref runStart.put(s, -1);
                    }
                }
            }
            j += 1;
        }
        e += 1;
    }
}

// addCover adds [lo, hi) to a run's covered intervals (c[0] is the run's
// first entry, then lo, hi pairs) and reports whether they now cover
// [0, size).
fn addCover(ref List<int> c, int lo, int hi, int size) : bool {
    // insert, then merge overlapping or touching intervals
    var ivs = List<int>();
    var placed = false;
    var i = 1;
    while i < c.len() {
        if !placed && lo < c[i] {
            ref ivs.push(lo);
            ref ivs.push(hi);
            placed = true;
        }
        ref ivs.push(c[i]);
        ref ivs.push(c[i + 1]);
        i += 2;
    }
    if !placed {
        ref ivs.push(lo);
        ref ivs.push(hi);
    }
    let first = c[0];
    ref c.clear();
    ref c.push(first);
    i = 0;
    while i < ivs.len() {
        let n = c.len();
        if n > 1 && ivs[i] <= c[n - 1] {
            if ivs[i + 1] > c[n - 1] { c[n - 1] = ivs[i + 1]; }
        } else {
            ref c.push(ivs[i]);
            ref c.push(ivs[i + 1]);
        }
        i += 2;
    }
    c.len() == 3 && c[1] <= 0 && c[2] >= size
}

// sameSlot reports whether pointers a and b are one address: constant
// offsets into allocas placed in one frame slot (allocaSlot maps an
// alloca to its slot, -1 for none; plan gives its offset there), so a
// Memcpy or Memmove between them moves nothing.
fn sameSlot(view ir.Func f, view List<int> allocaSlot, view Plan plan, int a, int b) : bool {
    let (ra, oa) = slotRoot(f, a);
    let (rb, ob) = slotRoot(f, b);
    ra >= 0 && rb >= 0 && ra < allocaSlot.len() && rb < allocaSlot.len() && allocaSlot[ra] >= 0 && allocaSlot[ra] == allocaSlot[rb] &&
        plan.offset(ra) + oa == plan.offset(rb) + ob
}

// slotRoot is the alloca pointer p is a constant offset into, and the
// offset ((-1, 0) when it is not one).
fn slotRoot(view ir.Func f, int p0) : (int, int) {
    var p = p0;
    var off = 0;
    while p >= 0 {
        let op = f.vOp[p];
        if op == ir.OP_ALLOCA { return (p, off); }
        if op == ir.OP_COPY {
            p = f.vArgs[p][0];
        } else if op == ir.OP_PTRADD && f.vOp[f.vArgs[p][1]] == ir.OP_CONST && f.constInt(f.vArgs[p][1]) >= 0 {
            off += f.constInt(f.vArgs[p][1]);
            p = f.vArgs[p][0];
        } else {
            return (-1, 0);
        }
    }
    (-1, 0)
}
