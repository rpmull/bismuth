// inline: function attributes, devirtualization, global DCE, global
// read-only inference and the inliner (a port of compiler/opt/inline.go).

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.alias;
import mopt.nocapture;
import mopt.callslot;
import mopt.layout;
import mopt.cfg;

// ---------------------------------------------------------------- attributes

// computeAttrs infers NoWrite/NoRead/NoIO/NoReturn/Terminate for every
// defined function (fixed point over the call graph).
fn computeAttrs(ref opt.Ctx c) {
    ref c.refresh();
    c.attrIdx = util.StrMap.new();
    c.aNoWrite = List<bool>();
    c.aNoRead = List<bool>();
    c.aNoIO = List<bool>();
    c.aNoReturn = List<bool>();
    c.aTerm = List<bool>();
    var fs = List<int>();
    var i = 0;
    while i < c.m.funcs.len() {
        if opt.defined(c.m.funcs[i]) {
            var nr = c.m.funcs[i].noReturn;
            var hasRet = false;
            for b in c.m.funcs[i].blocks {
                if c.m.funcs[i].bKind[b] == ir.BLOCK_RET { hasRet = true; }
            }
            if !hasRet { nr = true; }
            ref c.attrIdx.put(c.m.funcs[i].name, c.aNoWrite.len());
            ref c.aNoWrite.push(true);
            ref c.aNoRead.push(true);
            ref c.aNoIO.push(true);
            ref c.aNoReturn.push(nr);
            ref c.aTerm.push(false);
            ref fs.push(i);
        }
        i += 1;
    }
    c.hasAttrs = true;
    c.hasNocap = false;
    // Each function's own instructions are summarized once (what it does
    // apart from calls to defined functions, and which of those it calls),
    // on every core; the fixpoint then only follows the call edges.
    var own = List<Effects>.withCapacity(fs.len());
    for fi in fs { ref own.push(Effects { fi: fi }); }
    if c.trace || c.verify || own.len() < 2 {
        for e in ref own { ownEffects(c, c.m.funcs[e.fi], ref e); }
    } else {
        parallel for e in ref own { ownEffects(c, c.m.funcs[e.fi], ref e); }
    }
    var k = 0;
    var changed = true;
    while changed {
        changed = false;
        k = 0;
        while k < fs.len() {
            // attribute slots are numbered in fs order
            let a = k;
            var nw = own[k].noWrite;
            var nr = own[k].noRead;
            var nio = own[k].noIO;
            var term = own[k].term;
            for ca in own[k].callees {
                nw = nw && c.aNoWrite[ca];
                nr = nr && c.aNoRead[ca];
                nio = nio && c.aNoIO[ca];
                term = term && c.aTerm[ca];
            }
            // NoWrite/NoRead/NoIO only decrease; Terminate only increases
            nw = nw && c.aNoWrite[a];
            nr = nr && c.aNoRead[a];
            nio = nio && c.aNoIO[a];
            term = term || c.aTerm[a];
            if c.aNoWrite[a] != nw || c.aNoRead[a] != nr || c.aNoIO[a] != nio || c.aTerm[a] != term {
                c.aNoWrite[a] = nw;
                c.aNoRead[a] = nr;
                c.aNoIO[a] = nio;
                c.aTerm[a] = term;
                changed = true;
            }
            k += 1;
        }
    }
    i = 0;
    while i < c.aNoReturn.len() {
        if c.aNoReturn[i] { c.aTerm[i] = false; }
        i += 1;
    }
    nocapture.computeNoCapture(ref c, fs);
    callslot.computeResultOnly(ref c, fs);
}

// Effects is what function fi's own instructions do (computeAttrs): the
// attributes they leave it apart from its calls to defined functions,
// and those (attribute slots).
struct Effects {
    int fi;
    bool noWrite = true;
    bool noRead = true;
    bool noIO = true;
    bool term = true;
    List<int> callees = List<int>();
}

fn ownEffects(view opt.Ctx c, view ir.Func f, ref Effects e) {
    let ai = alias.newInfo(c, f);
    e.term = !hasCycle(f);
    for b in f.blocks {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if op == ir.OP_CALL {
                let ca = c.attrIdx.get(f.vSym[v]);
                if ca >= 0 {
                    ref e.callees.push(ca);
                    continue;
                }
                let gi = c.funcIdx(f.vSym[v]);
                let known = gi >= 0 && c.m.funcs[gi].linkage == ir.LINK_IMPORT;
                let io = !known || !alias.libcNoIO(f.vSym[v]);
                if !known || !alias.libcNoWrite(f.vSym[v]) { e.noWrite = false; }
                if !known || !alias.libcNoRead(f.vSym[v]) { e.noRead = false; }
                if io { e.noIO = false; }
                if io || c.m.funcs[gi].noReturn { e.term = false; }
            } else if op == ir.OP_CALLIND || op == ir.OP_FENCE {
                e.noWrite = false;
                e.noRead = false;
                e.noIO = false;
                e.term = false;
            } else if op == ir.OP_ATOMICLOAD || op == ir.OP_ATOMICSTORE || op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG || op == ir.OP_ATOMICCAS {
                e.noIO = false;
            } else {
                let wl = alias.writeLoc(f, v);
                if wl.base >= 0 && !alias.nonEscapingAlloca(ai, f, wl.base) { e.noWrite = false; }
                if op == ir.OP_LOAD || op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
                    let p = f.vArgs[v][if op == ir.OP_LOAD { 0 } else { 1 }];
                    var off = 0;
                    var known = true;
                    let base = alias.memBase(f, p, ref off, ref known);
                    if !alias.nonEscapingAlloca(ai, f, base) && !alias.roGlobal(c, f, base) { e.noRead = false; }
                }
            }
        }
    }
}

// hasCycle walks f's blocks depth first with a stack of its own: a function
// of many thousand blocks one after the other (a translated C table of
// opcodes) would run out of the thread's.
fn hasCycle(view ir.Func f) : bool {
    var state = util.ints(f.numBlocks(), 0);
    var List<int> stack = [f.entry()];
    var List<int> at = [0];
    state[f.entry()] = 1;
    while stack.len() > 0 {
        let t = stack.len() - 1;
        let b = stack[t];
        if at[t] == f.bSuccs[b].len() {
            state[b] = 2;
            ref stack.pop();
            ref at.pop();
            continue;
        }
        let s = f.bSuccs[b][at[t]];
        at[t] += 1;
        if state[s] == 1 { return true; }
        if state[s] == 0 {
            state[s] = 1;
            ref stack.push(s);
            ref at.push(0);
        }
    }
    false
}

// ---------------------------------------------------------------- devirtualization

// devirt turns indirect calls through a known function address into
// direct calls.
fn devirt(view opt.Ctx c, ref ir.Func f) : bool {
    opt.copyElim(ref f);
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if f.vOp[v] != ir.OP_CALLIND || f.vOp[f.vArgs[v][0]] != ir.OP_FUNCADDR { continue; }
            let ci = c.funcIdx(f.vSym[f.vArgs[v][0]]);
            if ci < 0 || !sigCompatible(c.m.funcs[ci], f, v) { continue; }
            var args = List<int>();
            var j = 1;
            while j < f.vArgs[v].len() {
                ref args.push(f.vArgs[v][j]);
                j += 1;
            }
            let sym = c.m.funcs[ci].name;
            let sig = f.vSig[v];
            for a in args { f.vUses[a] += 1; }
            ref f.reset(v, ir.OP_CALL);
            f.vSym[v] = sym;
            f.vSig[v] = sig;
            ref f.setArgs(v, args);
            for a in args { f.vUses[a] -= 1; }
            changed = true;
        }
    }
    changed
}

fn sigCompatible(view ir.Func callee, view ir.Func f, int call) : bool {
    let si = f.vSig[call];
    if si < 0 || f.sigs[si].variadic != callee.sig.variadic { return false; }
    let s = f.sigs[si];
    if s.params.len() != callee.params.len() || s.ret != callee.ret { return false; }
    var i = 0;
    while i < s.params.len() {
        if callee.params[i] != s.params[i] { return false; }
        i += 1;
    }
    true
}

// ---------------------------------------------------------------- global DCE

// globalDCE removes internal functions that are no longer referenced, and
// the vtables nothing live refers to. A vtable (lvirt.bi's .vt.* globals)
// is live only while code that makes or tests a value of its struct is, so
// the virtual methods of a struct family the program never constructs are
// left out with what they call (their @link imports among them). Other
// globals are kept, and keep what they refer to.
fn globalDCE(ref opt.Ctx c) : bool {
    var used = util.StrMap.new();
    var work = List<str>();
    var i = 0;
    while i < c.m.funcs.len() {
        let l = c.m.funcs[i].linkage;
        if l == ir.LINK_EXPORT || l == ir.LINK_IMPORT { mark(ref used, ref work, c.m.funcs[i].name); }
        i += 1;
    }
    for g in c.m.globals {
        if !droppableGlobal(g) { mark(ref used, ref work, g.name); }
    }
    mark(ref used, ref work, c.m.entry);
    var byName = util.StrMap.new();
    i = 0;
    while i < c.m.funcs.len() {
        ref byName.put(c.m.funcs[i].name, i);
        i += 1;
    }
    while work.len() > 0 {
        let s = (ref work.pop()) ?? "";
        let fi = byName.get(s);
        if fi < 0 {
            let gi = c.m.globalIndex(s);
            if gi >= 0 {
                for r in c.m.globals[gi].relSym { mark(ref used, ref work, r); }
            }
            continue;
        }
        for b in c.m.funcs[fi].blocks {
            for v in c.m.funcs[fi].bValues[b] {
                if c.m.funcs[fi].vSym[v].len() > 0 { mark(ref used, ref work, c.m.funcs[fi].vSym[v]); }
            }
        }
    }
    var out = List<ir.Func>();
    var changed = false;
    i = 0;
    while i < c.m.funcs.len() {
        if used.get(c.m.funcs[i].name) >= 0 {
            ref out.push(mem.take(c.m.funcs[i]));
        } else {
            changed = true;
        }
        i += 1;
    }
    c.m.funcs = mem.take(out);
    var dead = false;
    for g in c.m.globals {
        if droppableGlobal(g) && used.get(g.name) < 0 { dead = true; }
    }
    if dead {
        var gout = List<ir.Global>();
        i = 0;
        while i < c.m.globals.len() {
            if !droppableGlobal(c.m.globals[i]) || used.get(c.m.globals[i].name) >= 0 { ref gout.push(mem.take(c.m.globals[i])); }
            i += 1;
        }
        c.m.globals = mem.take(gout);
        changed = true;
    }
    if changed { ref c.refresh(); }
    changed
}

// droppableGlobal reports whether g is kept only while something live
// refers to it: an internal vtable.
fn droppableGlobal(view ir.Global g) : bool { g.linkage == ir.LINK_INTERNAL && g.name.startsWith(".vt.") }

// foldUnmadeVtables folds the tests of an object's vtable against the
// vtable of a struct nothing makes (no code stores that vtable's address
// into an object, no global refers to it) to false: no value can have it.
// lvirt's guarded virtual calls compare with every struct of the family,
// so the direct call to a struct the program never makes dies with its
// test, and globalDCE leaves out the method and what it calls. Code made
// unreachable is removed here, so that holds unoptimized too.
fn foldUnmadeVtables(ref opt.Ctx c) : bool {
    var made = util.StrMap.new();
    var any = false;
    for g in c.m.globals {
        if droppableGlobal(g) { any = true; }
        for s in g.relSym { ref made.put(s, 1); }
    }
    if !any { return false; }
    var i = 0;
    while i < c.m.funcs.len() {
        for b in c.m.funcs[i].blocks {
            for v in c.m.funcs[i].bValues[b] {
                for a in c.m.funcs[i].vArgs[v] {
                    if c.m.funcs[i].vOp[a] == ir.OP_GLOBALADDR && !vtableTest(c.m.funcs[i], v) { ref made.put(c.m.funcs[i].vSym[a], 1); }
                }
            }
            for x in c.m.funcs[i].bControls[b] {
                if c.m.funcs[i].vOp[x] == ir.OP_GLOBALADDR { ref made.put(c.m.funcs[i].vSym[x], 1); }
            }
        }
        i += 1;
    }
    var changed = false;
    i = 0;
    while i < c.m.funcs.len() {
        if foldTests(ref c.m.funcs[i], c.m, made) {
            changed = true;
            let bs = c.m.funcs[i].blocks;
            for b in bs { cfg.foldBranch(ref c.m.funcs[i], b); }
            cfg.removeUnreachable(ref c.m.funcs[i]);
            opt.dce(ref c.m.funcs[i]);
        }
        i += 1;
    }
    changed
}

// vtableTest reports whether v compares pointers for equality (its use of
// a vtable's address does not make a value of that struct).
fn vtableTest(view ir.Func f, int v) : bool {
    f.vOp[v] == ir.OP_ICMP && (f.vAuxInt[v] == ir.PRED_EQ || f.vAuxInt[v] == ir.PRED_NE) && f.vType[f.vArgs[v][0]] == ir.PTR
}

fn foldTests(ref ir.Func f, view ir.Module m, view util.StrMap made) : bool {
    var changed = false;
    for b in f.blocks.clone() {
        for v in f.bValues[b].clone() {
            if !vtableTest(f, v) { continue; }
            var unmade = false;
            for a in f.vArgs[v] {
                if f.vOp[a] == ir.OP_GLOBALADDR && made.get(f.vSym[a]) < 0 {
                    let gi = m.globalIndex(f.vSym[a]);
                    if gi >= 0 && droppableGlobal(m.globals[gi]) { unmade = true; }
                }
            }
            if unmade {
                ref f.becomeConst(v, if f.vAuxInt[v] == ir.PRED_NE { 1 } else { 0 });
                changed = true;
            }
        }
    }
    changed
}

fn mark(ref util.StrMap used, ref List<str> work, view str s) {
    if used.get(s) < 0 {
        ref used.put(s, 1);
        ref work.push(s);
    }
}

// ---------------------------------------------------------------- inlining

// funcSize estimates code size; cold blocks count one unit each.
fn funcSize(view opt.Ctx c, view ir.Func f) : int { sizeOf(c, f, false) }

// sizeOf is funcSize, with cold blocks counted at their size when
// withCold is set: a function that never returns is all cold, and is
// that big wherever it is inlined.
fn sizeOf(view opt.Ctx c, view ir.Func f, bool withCold) : int {
    let cold = layout.coldBlocks(c, f);
    var n = 0;
    for b in f.blocks {
        if cold[b] && !withCold {
            n += 1;
            continue;
        }
        n += blockSize(f, b);
    }
    n
}

fn blockSize(view ir.Func f, int b) : int {
    var n = 0;
    for v in f.bValues[b] {
        let op = f.vOp[v];
        if op == ir.OP_CONST || op == ir.OP_PARAM || op == ir.OP_COPY || op == ir.OP_PHI || op == ir.OP_UNDEF || op == ir.OP_ALLOCA {
        } else if op == ir.OP_CALL || op == ir.OP_CALLIND {
            n += 2 + f.vArgs[v].len() / 2;
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMSET || op == ir.OP_MEMMOVE {
            n += 2;
        } else {
            n += 1;
        }
    }
    let k = f.bKind[b];
    if k == ir.BLOCK_IF || k == ir.BLOCK_SWITCH { n += 1; }
    n
}

// constArgSize is funcSize of callee as inlined at call cv in f, once its
// branches on the call's constant arguments fold: an If on a parameter
// compared (eq, ne) with a constant, or a Switch on a parameter, whose
// parameter the call passes a constant, keeps only the successor taken,
// and blocks reached only through the others are left out. -1 when the
// callee has no such branch. u8x16.shlBytes is a 17-way match on its
// count, about 100 units, that a constant count folds to one instruction
// (#586).
fn constArgSize(view opt.Ctx c, view ir.Func callee, view ir.Func f, int cv) : int {
    // the constant each parameter value gets, by callee value
    var known = util.IntMap.new();
    for p in callee.bValues[callee.entry()] {
        if callee.vOp[p] != ir.OP_PARAM { continue; }
        let k = callee.vAuxInt[p];
        if k < 0 || k >= f.vArgs[cv].len() { continue; }
        let a = f.vArgs[cv][k];
        if f.vOp[a] == ir.OP_CONST { ref known.put(p, k); }
    }
    if known.count == 0 { return -1; }
    var folded = false;
    var seen = util.bools(callee.numBlocks(), false);
    var work = List<int>();
    ref work.push(callee.entry());
    seen[callee.entry()] = true;
    while work.len() > 0 {
        let b = ref work.pop() ?? 0;
        let succs = callee.bSuccs[b];
        var only = -1;
        let kind = callee.bKind[b];
        if kind == ir.BLOCK_IF && callee.bControls[b].len() == 1 && succs.len() == 2 {
            let t = cmpConst(callee, callee.bControls[b][0], known, f, cv);
            if t == 1 { only = succs[0]; } else if t == 0 { only = succs[1]; }
        } else if kind == ir.BLOCK_SWITCH && callee.bControls[b].len() == 1 {
            let k = known.get(callee.bControls[b][0]);
            if k >= 0 {
                let x = f.vAuxInt[f.vArgs[cv][k]];
                only = succs[succs.len() - 1];
                var i = 0;
                while i < callee.bSwitchVals[b].len() && i < succs.len() {
                    if callee.bSwitchVals[b][i] == x {
                        only = succs[i];
                        break;
                    }
                    i += 1;
                }
            }
        }
        if only >= 0 { folded = true; }
        for s in succs {
            if (only < 0 || s == only) && !seen[s] {
                seen[s] = true;
                ref work.push(s);
            }
        }
    }
    if !folded { return -1; }
    let cold = layout.coldBlocks(c, callee);
    var n = 0;
    for b in callee.blocks {
        if !seen[b] { continue; }
        n += if cold[b] { 1 } else { blockSize(callee, b) };
    }
    n
}

// cmpConst is the value of ICmp v (eq or ne) of a parameter in known and
// a constant, with the parameter given the call's constant: 1 true, 0
// false, -1 not known.
fn cmpConst(view ir.Func callee, int v, view util.IntMap known, view ir.Func f, int cv) : int {
    if callee.vOp[v] != ir.OP_ICMP || callee.vArgs[v].len() != 2 { return -1; }
    let pred = callee.vAuxInt[v];
    if pred != ir.PRED_EQ && pred != ir.PRED_NE { return -1; }
    var p = callee.vArgs[v][0];
    var k = callee.vArgs[v][1];
    if known.get(p) < 0 {
        p = callee.vArgs[v][1];
        k = callee.vArgs[v][0];
    }
    let pi = known.get(p);
    if pi < 0 || callee.vOp[k] != ir.OP_CONST { return -1; }
    let eq = f.vAuxInt[f.vArgs[cv][pi]] == callee.vAuxInt[k];
    if eq == (pred == ir.PRED_EQ) { 1 } else { 0 }
}

fn inlinable(view ir.Func callee, view ir.Func f, int call) : bool {
    if !opt.defined(callee) || callee.stub || callee.noInline || !sigCompatible(callee, f, call) { return false; }
    let s = callee.sig;
    if s.variadic || s.retStruct || s.retMem { return false; }
    for k in s.aiClass {
        if k != ir.ARG_SCALAR { return false; }
    }
    let cs = f.sigs[f.vSig[call]];
    if cs.retStruct || cs.retMem { return false; }
    if callee.bPreds[callee.entry()].len() > 0 { return false; }
    true
}

const MAX_INLINE_CYCLE = 4;

struct Budget {
    int tiny;
    int hint;
    int single;
    int normal;
    int loop_;
    int maxCaller;
    // a caller whose estimated size is over big inlines with the level-2
    // budget (budget2) from then on
    int big;
}

// The -O3 budgets apply to small callers only: once a caller's estimated
// size passes O3_BIG_CALLER it inlines with the -O2 budget, and maxCaller
// is the same at both levels. With -O3's budgets everywhere, inlining
// doubled programs with deep call trees (the http and TLS stack) into
// functions of 30000 instructions, and the per-function passes, which are
// superlinear in a function's size, took five times as long as at -O2
// (#183). The benchmarks' hot functions are far below the bound.
const O3_BIG_CALLER = 1000;
const NO_BIG = 1000000000;

fn budget(view opt.Ctx c) : Budget {
    if c.size { return Budget { tiny: 6, hint: 12, single: 300, normal: 6, loop_: 8, maxCaller: 6000, big: NO_BIG }; }
    if c.level >= 3 { return Budget { tiny: 30, hint: 250, single: 2000, normal: 80, loop_: 150, maxCaller: 6000, big: O3_BIG_CALLER }; }
    // -O1: small functions only, as gcc and clang inline at -O1
    if c.level <= 1 { return Budget { tiny: 12, hint: 40, single: 40, normal: 15, loop_: 20, maxCaller: 6000, big: NO_BIG }; }
    budget2()
}

fn budget2() : Budget { Budget { tiny: 12, hint: 80, single: 300, normal: 25, loop_: 45, maxCaller: 6000, big: NO_BIG } }

struct Graph {
    util.StrMap sccOf;
    util.StrMap sites;
    util.StrMap addrTaken;
    // callee sizes by function index, plus one (0: not known), kept up to
    // date as calls are inlined into a function (setSize)
    List<int> sizes = List<int>();
}

// Sites is what inlining into a function changed of the call-site counts
// (Graph.sites): jobs on different functions of a level each keep their
// own, and the graph takes them in the level's order (addSites).
struct Sites {
    util.StrMap by = util.StrMap.new();
    List<str> names = List<str>();

    // kept above zero: a StrMap answers -1 for what it doesn't hold
    fn delta(view self, view str k) : int {
        let n = self.by.get(k);
        if n < 0 { 0 } else { n - (1 << 40) }
    }

    fn bump(ref self, view str k, int d) {
        if self.by.get(k) < 0 { ref self.names.push(k); }
        ref self.by.put(k, self.delta(k) + d + (1 << 40));
    }
}

fn addSites(ref Graph g, view Sites s) {
    for k in s.names { ref g.sites.put(k, count(g.sites, k) + s.delta(k)); }
}

// calleeSize is funcSize of function ci, remembered in g:
// layout.coldBlocks makes it costly, and inlineInto asks for each call site.
fn calleeSize(view opt.Ctx c, view Graph g, int ci) : int {
    let have = if ci < g.sizes.len() { g.sizes[ci] } else { 0 };
    if have > 0 { return have - 1; }
    funcSize(c, c.m.funcs[ci])
}

fn setSize(ref Graph g, int fi, int size) {
    if g.sizes.len() <= fi { opt.growInts(ref g.sizes, fi + 1, 0); }
    g.sizes[fi] = size + 1;
}

fn count(view util.StrMap m, view str k) : int {
    let n = m.get(k);
    if n < 0 { return 0; }
    n
}

fn bump(ref util.StrMap m, view str k, int d) { ref m.put(k, count(m, k) + d); }

// SizeJob is one function's size, for allSizes.
struct SizeJob {
    int fi;
    int size = 0;
}

// allSizes fills g's sizes for every defined function, on every core.
fn allSizes(view opt.Ctx c, ref Graph g) {
    var jobs = List<SizeJob>();
    for fi, f in c.m.funcs {
        if opt.defined(f) { ref jobs.push(SizeJob { fi: fi }); }
    }
    parallel for j in ref jobs { j.size = funcSize(c, c.m.funcs[j.fi]); }
    for j in jobs { setSize(ref g, j.fi, j.size); }
}

// graph computes the call graph's components and call-site counts.
fn graph(ref opt.Ctx c) : Graph {
    let sccs = callGraphSCCs(c.m);
    var g = Graph { sccOf: util.StrMap.new(), sites: util.StrMap.new(), addrTaken: util.StrMap.new() };
    c.sccSize = util.IntMap.new();
    var i = 0;
    while i < sccs.len() {
        for fi in sccs[i] { ref g.sccOf.put(c.m.funcs[fi].name, i); }
        ref c.sccSize.put(i, sccs[i].len());
        i += 1;
    }
    for gl in c.m.globals {
        for s in gl.relSym { ref g.addrTaken.put(s, 1); }
    }
    for f in c.m.funcs {
        for b in f.blocks {
            for v in f.bValues[b] {
                let op = f.vOp[v];
                if op == ir.OP_CALL {
                    bump(ref g.sites, f.vSym[v], 1);
                } else if op == ir.OP_FUNCADDR {
                    ref g.addrTaken.put(f.vSym[v], 1);
                }
            }
        }
    }
    g
}

// inlineModule inlines calls bottom-up over the call graph according to a
// cost model (Go's Inline).
//
// Inlining goes level by level: a component's level is one more than the
// highest level of the components it calls, so no function calls another
// of its own level outside its component. The functions that are a
// component of their own (most) are done on every core, each inlining its
// calls and then cleaned up (InlineJob): nothing in the level reads them
// as a callee, and the call-site counts they share are those from before
// the level, so the result does not depend on their order. The larger
// components follow in the call graph's order. A small one, whose members
// inline one another, cleans each member up as soon as calls were inlined
// into it. In a large one (over MAX_INLINE_CYCLE functions: an interpreter
// and all it can call back into) a member inlines only the calls it makes
// itself, and may take a member that was changed before it as it stands,
// before its cleanup.
fn inlineModule(ref opt.Ctx c) : bool {
    ref c.refresh();
    if !c.hasAttrs { computeAttrs(ref c); }
    let sccs = callGraphSCCs(c.m);
    let levels = sccLevels(c.m, sccs);
    var g = graph(ref c);
    allSizes(c, ref g);
    let bud = budget(c);
    var changed = false;
    for lv in levels {
        var alone = List<int>();
        for k in lv {
            if sccs[k].len() == 1 && opt.defined(c.m.funcs[sccs[k][0]]) { ref alone.push(sccs[k][0]); }
        }
        if inlineAlone(ref c, ref g, alone, bud) { changed = true; }
        var idx = List<int>();
        for k in lv {
            if sccs[k].len() == 1 { continue; }
            // the members of a cycle may inline one another only in a
            // small one (MAX_INLINE_CYCLE): those are cleaned as they go,
            // for the next member to see; a larger cycle's members are
            // independent here, and cleaned with the level on every core
            let small = sccs[k].len() <= MAX_INLINE_CYCLE;
            for fi in sccs[k] {
                if !opt.defined(c.m.funcs[fi]) { continue; }
                var f = opt.takeFunc(ref c, fi);
                var sites = Sites {};
                if inlineInto(c, ref f, g, ref sites, bud) {
                    changed = true;
                    if small {
                        opt.cleanup(c, ref f, false);
                        opt.shrink(ref f);
                    } else {
                        ref idx.push(fi);
                    }
                    // a member may be a callee of the next
                    setSize(ref g, fi, funcSize(c, f));
                }
                addSites(ref g, sites);
                ref c.takePunning(ref f);
                opt.putFunc(ref c, fi, ref f);
            }
        }
        cleanupAll(ref c, idx);
        for fi in idx { setSize(ref g, fi, funcSize(c, c.m.funcs[fi])); }
    }
    changed
}

// InlineJob is a function out of the module for inlineAlone.
struct InlineJob {
    int fi;
    ir.Func f;
    Sites sites = Sites {};
    bool changed = false;
    int size = 0;
}

fn inlineJob(view opt.Ctx c, view Graph g, view Budget bud, ref InlineJob j) {
    j.changed = inlineInto(c, ref j.f, g, ref j.sites, bud);
    if !j.changed { return; }
    opt.cleanup(c, ref j.f, false);
    opt.shrink(ref j.f);
    j.size = funcSize(c, j.f);
}

// inlineAlone inlines into functions fs, none of which calls another, on
// every core unless the passes are traced or verified; the result is the
// same either way.
fn inlineAlone(ref opt.Ctx c, ref Graph g, view List<int> fs, view Budget bud) : bool {
    if fs.len() == 0 { return false; }
    var jobs = List<InlineJob>.withCapacity(fs.len());
    for fi in fs { ref jobs.push(InlineJob { fi: fi, f: opt.takeFunc(ref c, fi) }); }
    c.cur = -1;
    if c.trace || c.verify || jobs.len() < 2 {
        for j in ref jobs { inlineJob(c, g, bud, ref j); }
    } else {
        parallel for j in ref jobs { inlineJob(c, g, bud, ref j); }
        ref c.trimmer.step();
    }
    var changed = false;
    for j in ref jobs {
        if j.changed {
            changed = true;
            setSize(ref g, j.fi, j.size);
            addSites(ref g, j.sites);
        }
        ref c.takePunning(ref j.f);
        opt.putFunc(ref c, j.fi, ref j.f);
    }
    changed
}

// cleanupAll runs the cleanup pipeline on functions fs (indexes into
// c.m.funcs), on every core unless the passes are traced or verified; the
// result is the same either way.
fn cleanupAll(ref opt.Ctx c, view List<int> fs) {
    if fs.len() == 0 { return; }
    var work = List<ir.Func>.withCapacity(fs.len());
    for fi in fs { ref work.push(opt.takeFunc(ref c, fi)); }
    c.cur = -1;
    if c.trace || c.verify || work.len() < 2 {
        var k = 0;
        while k < work.len() {
            opt.cleanup(c, ref work[k], false);
            opt.shrink(ref work[k]);
            k += 1;
        }
    } else {
        parallel for f in ref work {
            opt.cleanup(c, ref f, false);
            opt.shrink(ref f);
        }
        ref c.trimmer.step();
    }
    var k = 0;
    while k < fs.len() {
        opt.putFunc(ref c, fs[k], ref work[k]);
        k += 1;
    }
}

// sccLevels groups the components sccs (callGraphSCCs, bottom-up) by
// level: 0 for a component that calls nothing outside itself, else one more
// than the highest level it calls. Each level lists its components in the
// order of sccs.
fn sccLevels(view ir.Module m, view List<List<int>> sccs) : List<List<int>> {
    var byName = util.StrMap.new();
    var comp = util.ints(m.funcs.len(), -1);
    var i = 0;
    while i < m.funcs.len() {
        ref byName.put(m.funcs[i].name, i);
        i += 1;
    }
    var k = 0;
    while k < sccs.len() {
        for fi in sccs[k] { comp[fi] = k; }
        k += 1;
    }
    var level = util.ints(sccs.len(), 0);
    var out = List<List<int>>();
    k = 0;
    while k < sccs.len() {
        var lv = 0;
        for fi in sccs[k] {
            for b in m.funcs[fi].blocks {
                for v in m.funcs[fi].bValues[b] {
                    let op = m.funcs[fi].vOp[v];
                    if op != ir.OP_CALL && op != ir.OP_FUNCADDR { continue; }
                    let gi = byName.get(m.funcs[fi].vSym[v]);
                    if gi < 0 || comp[gi] == k || comp[gi] < 0 { continue; }
                    if level[comp[gi]] + 1 > lv { lv = level[comp[gi]] + 1; }
                }
            }
        }
        level[k] = lv;
        while out.len() <= lv { ref out.push(List<int>()); }
        ref out[lv].push(k);
        k += 1;
    }
    out
}

// inlineIntoCurWith inlines eligible calls into f, taken out of the module, after devirtualization,
// against g, a call graph the caller builds once for a run of functions: a graph per function made a
// module with many devirtualized calls quadratic.
fn inlineIntoCurWith(ref opt.Ctx c, ref ir.Func f, ref Graph g) : bool {
    let bud = budget(c);
    var sites = Sites {};
    let changed = inlineInto(c, ref f, g, ref sites, bud);
    addSites(ref g, sites);
    changed
}

// A callee with more than LARGE_FRAME bytes of locals is not inlined when
// the caller's would grow by more than FRAME_GROWTH: each copy has locals of
// its own, whose addresses keep them from sharing a slot. A recursive
// function of Mesa's NIR took 32 copies of one with 4 KB, and 135 KB of
// stack for each level.
const LARGE_FRAME = 1024;
const FRAME_GROWTH = 8192;

// frameSize is the bytes of f's locals (allocas are in the entry block).
fn frameSize(view ir.Func f) : int {
    var n = 0;
    for v in f.bValues[f.entry()] {
        if f.vOp[v] == ir.OP_ALLOCA { n += f.vAuxInt[v]; }
    }
    n
}

// inlineInto inlines the calls in f the budget bud allows. It leaves what
// that changes of g's call-site counts in sites, and marks f punned when
// a callee it took is.
fn inlineInto(view opt.Ctx c, ref ir.Func f, view Graph g, ref Sites sites, view Budget bud) : bool {
    var changed = false;
    var depth = util.IntMap.new();
    var size = funcSize(c, f);
    let frame0 = frameSize(f);
    var frame = frame0;
    var round = 0;
    while round < 8 {
        let dom = analysis.dominators(f);
        let lf = analysis.loops(f, dom);
        var calls = List<int>();
        for b in f.blocks {
            for v in f.bValues[b] {
                if f.vOp[v] == ir.OP_CALL { ref calls.push(v); }
            }
        }
        var did = false;
        for cv in calls {
            if f.vBlock[cv] < 0 { continue; }
            let ci = c.funcIdx(f.vSym[cv]);
            if ci < 0 || c.m.funcs[ci].name == f.name || !inlinable(c.m.funcs[ci], f, cv) { continue; }
            if depthOf(depth, cv) > 3 { continue; }
            let b = if size > bud.big { budget2() } else { bud };
            var cs = calleeSize(c, g, ci);
            let cname = c.m.funcs[ci].name;
            let k = g.sccOf.get(cname);
            if k == g.sccOf.get(f.name) {
                if c.sccSize.get(k) > MAX_INLINE_CYCLE {
                    // a large cycle (an interpreter and everything it can
                    // call back into): the calls the function itself
                    // makes, within the usual budget, but not the calls of
                    // an inlined body, so no path around the cycle is
                    // unrolled
                    if depthOf(depth, cv) >= 1 || selfRecursive(c.m.funcs[ci]) { continue; }
                } else if cs > b.normal || depthOf(depth, cv) >= 3 || selfRecursive(c.m.funcs[ci]) {
                    continue;
                }
            }
            var limit = b.normal;
            if c.m.funcs[ci].inlineHint { limit = b.hint; }
            if lf.depthOf(f.vBlock[cv]) > 0 && limit < b.loop_ { limit = b.loop_; }
            if count(g.sites, cname) + sites.delta(cname) == 1 && g.addrTaken.get(cname) < 0 && c.m.funcs[ci].linkage == ir.LINK_INTERNAL && cname != c.m.entry && !selfRecursive(c.m.funcs[ci]) {
                if limit < b.single { limit = b.single; }
            }
            for a in f.vArgs[cv] {
                let ao = f.vOp[a];
                if ao == ir.OP_CONST || ao == ir.OP_FUNCADDR || ao == ir.OP_ALLOCA { limit += 6; }
            }
            if c.isNoReturn(cname) && (cs > b.tiny || sizeOf(c, c.m.funcs[ci], true) > b.tiny) { continue; }
            // an @inline callee within the hint budget is inlined whatever
            // the caller's size: the SIMD helpers are written to be, and as
            // calls their vector arguments and results go through memory
            // An @inline callee is measured as its constant arguments leave
            // it (constArgSize): the shlBytes match on a constant count is
            // one instruction once inlined, though its body is over the
            // hint budget.
            if cs > limit && c.m.funcs[ci].inlineHint {
                let k = constArgSize(c, c.m.funcs[ci], f, cv);
                if k >= 0 && k < cs { cs = k; }
            }
            let hinted = c.m.funcs[ci].inlineHint && cs <= b.hint;
            if cs > b.tiny && (cs > limit || (size + cs > b.maxCaller && !hinted)) { continue; }
            let cframe = frameSize(c.m.funcs[ci]);
            if cframe > LARGE_FRAME && frame + cframe > frame0 + FRAME_GROWTH { continue; }
            frame += cframe;
            if c.typeBasedAlias && c.isPunning(cname) { f.punned = true; }
            let recursive = selfRecursive(c.m.funcs[ci]);
            let dcv = depthOf(depth, cv);
            let newCalls = inlineCall(ref f, cv, c.m.funcs[ci]);
            for nc in newCalls {
                ref depth.put(nc, dcv + 1);
                if recursive && f.vSym[nc] == cname { ref depth.put(nc, 1048576); }
                ref sites.bump(f.vSym[nc], 1);
            }
            ref sites.bump(cname, -1);
            size += cs;
            did = true;
            changed = true;
        }
        if !did { break; }
        opt.copyElim(ref f);
        round += 1;
    }
    changed
}

fn depthOf(view util.IntMap depth, int v) : int {
    let d = depth.get(v);
    if d < 0 { return 0; }
    d
}

// inlineCall replaces call cv in f by a copy of callee's body and returns
// the direct calls the copy created.
fn inlineCall(ref ir.Func f, int cv, view ir.Func callee) : List<int> {
    let b = f.vBlock[cv];
    let i = f.index(cv);
    // split b after the call
    let cont = ref f.newBlock(ir.BLOCK_PLAIN);
    var rest = List<int>();
    var j = i + 1;
    while j < f.bValues[b].len() {
        ref rest.push(f.bValues[b][j]);
        j += 1;
    }
    for v in rest { f.vBlock[v] = cont; }
    f.bValues[cont] = mem.take(rest);
    f.bKind[cont] = f.bKind[b];
    f.bControls[cont] = f.bControls[b];
    f.bSwitchVals[cont] = f.bSwitchVals[b];
    f.bLikely[cont] = f.bLikely[b];
    f.bSuccs[cont] = f.bSuccs[b];
    let cs = f.bSuccs[cont];
    for s in cs {
        var k = 0;
        while k < f.bPreds[s].len() {
            if f.bPreds[s][k] == b { f.bPreds[s][k] = cont; }
            k += 1;
        }
    }
    ref f.bValues[b].truncate(i);
    f.bControls[b] = List<int>();
    f.bSuccs[b] = List<int>();
    f.bSwitchVals[b] = List<int>();
    f.bKind[b] = ir.BLOCK_PLAIN;
    f.bLikely[b] = 0;

    // clone
    var bm = util.ints(callee.numBlocks(), -1);
    var vm = util.ints(callee.numValues(), -1);
    let entry = f.entry();
    for cb in callee.blocks { bm[cb] = ref f.newBlock(callee.bKind[cb]); }
    for p in callee.bValues[callee.entry()] {
        if callee.vOp[p] == ir.OP_PARAM && callee.vAuxInt[p] < f.vArgs[cv].len() { vm[p] = f.vArgs[cv][callee.vAuxInt[p]]; }
    }
    var created = List<int>();
    var sigMap = util.ints(callee.sigs.len(), -1);
    let site = ref f.addInlines(callee, f.vPos[cv]);
    let nInl = callee.inlCallee.len();
    for cb in callee.blocks {
        let nb = bm[cb];
        for v in callee.bValues[cb] {
            let op = callee.vOp[v];
            if op == ir.OP_PARAM { continue; }
            let nv = ref f.newValue0(op, callee.vType[v]);
            f.vAuxInt[nv] = callee.vAuxInt[v];
            f.vAuxFloat[nv] = callee.vAuxFloat[v];
            f.vAux2[nv] = callee.vAux2[v];
            f.vSym[nv] = callee.vSym[v];
            let si = callee.vSig[v];
            if si >= 0 {
                if sigMap[si] < 0 { sigMap[si] = ref f.addSig(callee.sigs[si]); }
                f.vSig[nv] = sigMap[si];
            }
            f.vPos[nv] = callee.vPos[v];
            if ir.posKnown(callee.vPos[v]) { f.vPos[nv] = ir.remapInl(callee.vPos[v], site, nInl); }
            vm[v] = nv;
            if op == ir.OP_ALLOCA {
                ref f.insertAt(entry, f.numPhis(entry), nv);
                continue;
            }
            f.vBlock[nv] = nb;
            ref f.bValues[nb].push(nv);
            if op == ir.OP_CALL { ref created.push(nv); }
        }
    }
    var undefs = util.IntMap.new();
    for cb in callee.blocks {
        for v in callee.bValues[cb] {
            if callee.vOp[v] == ir.OP_PARAM { continue; }
            let nv = vm[v];
            for a in callee.vArgs[v] { ref f.addArg(nv, mapv(ref f, vm, ref undefs, callee.vType[a], a)); }
        }
    }
    var retBlk = List<int>();
    var retVal = List<int>();
    for cb in callee.blocks {
        let nb = bm[cb];
        f.bLikely[nb] = callee.bLikely[cb];
        if ir.posKnown(callee.bPos[cb]) { f.bPos[nb] = ir.remapInl(callee.bPos[cb], site, nInl); }
        var svs = List<int>();
        for x in callee.bSwitchVals[cb] { ref svs.push(x); }
        f.bSwitchVals[nb] = mem.take(svs);
        for s in callee.bSuccs[cb] { ref f.bSuccs[nb].push(bm[s]); }
        for p in callee.bPreds[cb] { ref f.bPreds[nb].push(bm[p]); }
        if callee.bKind[cb] == ir.BLOCK_RET {
            var rv = -1;
            if callee.bControls[cb].len() > 0 {
                let c0 = callee.bControls[cb][0];
                rv = mapv(ref f, vm, ref undefs, callee.vType[c0], c0);
            }
            f.bKind[nb] = ir.BLOCK_PLAIN;
            ref retBlk.push(nb);
            ref retVal.push(rv);
            continue;
        }
        for ctl in callee.bControls[cb] { ref f.setControl(nb, mapv(ref f, vm, ref undefs, callee.vType[ctl], ctl)); }
    }
    ref f.addEdge(b, bm[callee.entry()]);
    for rb in retBlk { ref f.addEdge(rb, cont); }
    // result
    let ct = f.vType[cv];
    if ct != ir.VOID && f.vUses[cv] > 0 {
        var res = -1;
        if retBlk.len() == 0 {
            res = mapv(ref f, vm, ref undefs, ct, -1);
        } else if retBlk.len() == 1 {
            res = retVal[0];
        } else {
            let phi = ref f.newValue0(ir.OP_PHI, ct);
            for r in retVal { ref f.addArg(phi, r); }
            ref f.insertAt(cont, 0, phi);
            res = phi;
        }
        ref f.resetArgs(cv);
        f.vOp[cv] = ir.OP_COPY;
        f.vSym[cv] = "";
        f.vSig[cv] = -1;
        ref f.addArg(cv, res);
        ref f.insertAt(cont, f.numPhis(cont), cv);
    } else {
        ref f.resetArgs(cv);
        f.vBlock[cv] = -1;
    }
    created
}

// mapv maps a callee value to its copy (an undef of type t for a param
// beyond the arguments, or for a = -1).
fn mapv(ref ir.Func f, view List<int> vm, ref util.IntMap undefs, int t, int a) : int {
    if a >= 0 && vm[a] >= 0 { return vm[a]; }
    let have = undefs.get(t);
    if have >= 0 { return have; }
    let u = ref f.newValue0(ir.OP_UNDEF, t);
    let e = f.entry();
    ref f.insertAt(e, f.numPhis(e), u);
    ref undefs.put(t, u);
    u
}

// callGraphSCCs returns the strongly connected components of the call
// graph (function indexes) bottom-up: callees before callers.
fn callGraphSCCs(view ir.Module m) : List<List<int>> {
    var byName = util.StrMap.new();
    var i = 0;
    while i < m.funcs.len() {
        ref byName.put(m.funcs[i].name, i);
        i += 1;
    }
    var t = Tarjan {
        index: util.ints(m.funcs.len(), -1), low: util.ints(m.funcs.len(), 0), onStack: util.bools(m.funcs.len(), false),
        stack: List<int>(), out: List<List<int>>(), n: 0,
    };
    i = 0;
    while i < m.funcs.len() {
        if t.index[i] < 0 { strong(m, byName, ref t, i); }
        i += 1;
    }
    t.out
}

struct Tarjan {
    List<int> index;
    List<int> low;
    List<bool> onStack;
    List<int> stack;
    List<List<int>> out;
    int n;
}

fn strong(view ir.Module m, view util.StrMap byName, ref Tarjan t, int f) {
    t.index[f] = t.n;
    t.low[f] = t.n;
    t.n += 1;
    ref t.stack.push(f);
    t.onStack[f] = true;
    for b in m.funcs[f].blocks {
        for v in m.funcs[f].bValues[b] {
            let op = m.funcs[f].vOp[v];
            if op != ir.OP_CALL && op != ir.OP_FUNCADDR { continue; }
            let g = byName.get(m.funcs[f].vSym[v]);
            if g < 0 { continue; }
            if t.index[g] < 0 {
                strong(m, byName, ref t, g);
                if t.low[g] < t.low[f] { t.low[f] = t.low[g]; }
            } else if t.onStack[g] && t.index[g] < t.low[f] {
                t.low[f] = t.index[g];
            }
        }
    }
    if t.low[f] == t.index[f] {
        var scc = List<int>();
        while true {
            let g = t.stack[t.stack.len() - 1];
            ref t.stack.pop();
            t.onStack[g] = false;
            ref scc.push(g);
            if g == f { break; }
        }
        ref t.out.push(mem.take(scc));
    }
}

// globalOpt marks internal globals that are never written as read-only.
fn globalOpt(ref opt.Ctx c) : bool {
    var written = util.StrMap.new();
    for g in c.m.globals {
        for s in g.relSym { ref written.put(s, 1); }
    }
    for f in c.m.funcs {
        if !opt.defined(f) { continue; }
        let u = analysis.users(f);
        for b in f.blocks {
            for v in f.bValues[b] {
                if f.vOp[v] == ir.OP_GLOBALADDR && written.get(f.vSym[v]) < 0 && globalWritten(f, v, u) { ref written.put(f.vSym[v], 1); }
            }
        }
    }
    var changed = false;
    var i = 0;
    while i < c.m.globals.len() {
        if !c.m.globals[i].readOnly && c.m.globals[i].linkage == ir.LINK_INTERNAL && written.get(c.m.globals[i].name) < 0 {
            c.m.globals[i].readOnly = true;
            changed = true;
        }
        i += 1;
    }
    changed
}

// globalWritten reports whether p (or a pointer derived from it) may be
// written through or escapes.
fn globalWritten(view ir.Func f, int p, view analysis.UseInfo u) : bool {
    if u.controlCount(p) > 0 { return true; }
    for w in u.valueUsers(p) {
        let op = f.vOp[w];
        if op == ir.OP_PTRADD || op == ir.OP_COPY {
            if f.vArgs[w][0] != p || globalWritten(f, w, u) { return true; }
        } else if op == ir.OP_LOAD || op == ir.OP_ICMP {
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
            if f.vArgs[w][0] == p || f.vArgs[w][2] == p { return true; }
        } else {
            return true;
        }
    }
    false
}

// recursiveInline inlines a small directly self-recursive function into
// itself a few levels deep.
fn recursiveInline(view opt.Ctx c, ref ir.Func f) : bool {
    if f.noInline || !opt.defined(f) { return false; }
    var depth = 3;
    var limit = 40;
    if c.level >= 3 {
        depth = 4;
        limit = 60;
    }
    var calls = List<int>();
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_CALL && f.vSym[v] == f.name && inlinable(f, f, v) { ref calls.push(v); }
        }
    }
    if calls.len() == 0 || calls.len() > 2 || funcSize(c, f) > limit { return false; }
    let snap = cloneFunc(f);
    var changed = false;
    var d = 0;
    while d < depth && calls.len() > 0 {
        var next = List<int>();
        for cv in calls {
            if f.vBlock[cv] < 0 { continue; }
            let made = inlineCall(ref f, cv, snap);
            for nc in made {
                if f.vSym[nc] == f.name { ref next.push(nc); }
            }
            changed = true;
        }
        calls = mem.take(next);
        d += 1;
    }
    if changed { opt.copyElim(ref f); }
    changed
}

// cloneFunc is Func.Clone: a deep copy keeping ids, with use counts
// recomputed and values outside blocks dropped from the debug values.
fn cloneFunc(view ir.Func f) : ir.Func {
    var g = f;
    ref g.computeUses();
    g
}

// selfRecursive reports whether f calls itself directly.
fn selfRecursive(view ir.Func f) : bool {
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_CALL && f.vSym[v] == f.name { return true; }
        }
    }
    false
}
