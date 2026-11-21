// opt: Bismuth's IR optimizer (a port of compiler/opt/opt.go): the
// context passes share, the pipeline driver and basic utilities.
//
// optimizeWith(c, level) runs the pipeline selected by level:
//
//	0: nothing
//	1: per function, twice: simplifycfg, SROA, mem2reg, instcombine, SCCP,
//	   GVN, instcombine, DSE, simplifycfg, DCE; then likely-hints, const
//	   placement, block layout.
//	2: globalopt; the level-1 cleanup on every function; bottom-up
//	   inlining with cleanup of each caller; the main per-function
//	   pipeline (loop passes included); global DCE; closure
//	   specialization; tail recursion, recursive inlining and one more
//	   round; likely hints, const placement, block layout.
//	s: (c.size) as 2 with small inlining and unrolling budgets.
//	3: as 2 with larger budgets and more rounds.
//
// Functions. Per-function passes take (ref Ctx c, ref ir.Func f): the
// driver takes f out of c.m.funcs (takeFunc) and leaves a stub with its
// name and signature there, so lookups by name still work; module passes
// (inline, globaldce, specialize) see every function in place.

import util;
import mir.ir;
import mir.eval;
import mir.verify;
import mir.print as irp;
import mopt.cfg;
import mopt.combine;
import mopt.sccp;
import mopt.gvn;
import mopt.mem2reg;
import mopt.sroa;
import mopt.dse;
import mopt.alias;
import mopt.callslot;
import mopt.layout;
import mopt.nocapture;
import mopt.promote;
import mopt.inline;
import mopt.loops;
import mopt.indvars;
import mopt.bce;
import mopt.deadloop;
import mopt.specialize;
import mopt.tailrec;

// Ctx carries module-level information shared by passes.
struct Ctx {
    ir.Module m;
    int level;
    // size optimizes for code size (-Os)
    bool size;
    // verify runs verifyFunc after every pass and panics on failure
    bool verify;
    // trace prints every pass and the function after it to stderr
    bool trace;
    // traceIR also prints the function after each pass
    bool traceIR;
    // type-based alias analysis (see Go's Ctx.TypeBasedAlias)
    bool typeBasedAlias;
    util.StrMap punning;

    // name -> index in m.funcs
    util.StrMap funcs;
    // inferred attributes by name (attrIdx -> index in the a* lists)
    bool hasAttrs;
    util.StrMap attrIdx;
    List<bool> aNoWrite;
    List<bool> aNoRead;
    List<bool> aNoIO;
    List<bool> aNoReturn;
    List<bool> aTerm;
    // per defined function: parameter k is nocapture
    bool hasNocap;
    util.StrMap nocapIdx;
    List<List<bool>> nocap;
    // the number of functions in each call-graph cycle, by cycle index
    util.IntMap sccSize;

    // the function taken out of m.funcs (-1 for none)
    int cur;
    // the pass running and the function it runs on, for a panic's report
    str curPass;
    str curFunc;
}

fn newCtx(view ir.Module m, int level, bool size) : Ctx {
    var c = Ctx {
        m: m, level: level, size: size, verify: false, trace: false, traceIR: false, typeBasedAlias: false, punning: util.StrMap.new(),
        funcs: util.StrMap.new(), hasAttrs: false, attrIdx: util.StrMap.new(),
        aNoWrite: List<bool>(), aNoRead: List<bool>(), aNoIO: List<bool>(), aNoReturn: List<bool>(), aTerm: List<bool>(),
        hasNocap: false, nocapIdx: util.StrMap.new(), nocap: List<List<bool>>(), sccSize: util.IntMap.new(),
        cur: -1, curPass: "", curFunc: "",
    };
    ref c.refresh();
    c
}

impl Ctx {
    // refresh recomputes the function table (after functions were added or
    // removed).
    fn refresh(ref self) {
        self.funcs = util.StrMap.new();
        var i = 0;
        while i < self.m.funcs.len() {
            ref self.funcs.put(self.m.funcs[i].name, i);
            i += 1;
        }
        ref self.m.reindex();
    }

    // funcIdx looks up a function by name (-1 for none).
    fn funcIdx(view self, view str name) : int { self.funcs.get(name) }

    fn hasFunc(view self, view str name) : bool { self.funcs.get(name) >= 0 }

    // attrs returns the index of a callee's inferred attributes (-1 if
    // unknown).
    fn attrs(view self, view str name) : int {
        if !self.hasAttrs { return -1; }
        self.attrIdx.get(name)
    }

    // removable reports whether a call to name can be deleted when unused,
    // merged with an identical call or speculated.
    fn removable(view self, view str name) : bool {
        let a = self.attrs(name);
        a >= 0 && self.aNoWrite[a] && self.aNoIO[a] && self.aTerm[a] && !self.aNoReturn[a]
    }

    // isNoReturn reports whether the named function never returns.
    fn isNoReturn(view self, view str name) : bool {
        let i = self.funcIdx(name);
        if i >= 0 && self.m.funcs[i].noReturn { return true; }
        let a = self.attrs(name);
        a >= 0 && self.aNoReturn[a]
    }

    fn isPunning(view self, view str name) : bool { self.punning.get(name) > 0 }

    // markPunning records that f may reinterpret memory across type classes.
    fn markPunning(ref self, view str name) {
        if !self.typeBasedAlias { return; }
        ref self.punning.put(name, 1);
    }

    // paramNoCapture reports whether parameter k of the named function is
    // known not to be captured.
    fn paramNoCapture(view self, view str name, int k) : bool {
        if !self.hasNocap { return false; }
        let i = self.nocapIdx.get(name);
        if i < 0 { return false; }
        k >= 0 && k < self.nocap[i].len() && self.nocap[i][k]
    }
}

// defined reports whether f has a body.
fn defined(view ir.Func f) : bool { f.linkage != ir.LINK_IMPORT && f.blocks.len() > 0 }

// stub is what stays in m.funcs while f is taken out: its name, signature
// and flags, and one block (so defined(stub) == defined(f)).
fn stub(view ir.Func f) : ir.Func {
    var s = ir.emptyFunc(f.name, f.params, f.ret);
    s.sig = f.sig;
    s.linkage = f.linkage;
    s.abi = f.abi;
    s.noReturn = f.noReturn;
    s.inlineHint = f.inlineHint;
    s.noInline = f.noInline;
    s.lib = f.lib;
    for x in f.noAlias { ref s.noAlias.push(x); }
    if f.blocks.len() > 0 { ref s.newBlock(ir.BLOCK_UNREACHABLE); }
    s
}

// takeFunc moves function i out of the module for a per-function pass.
fn takeFunc(ref Ctx c, int i) : ir.Func {
    let s = stub(c.m.funcs[i]);
    var f = mem.take(c.m.funcs[i]);
    c.m.funcs[i] = s;
    c.cur = i;
    f
}

// putFunc moves f back into the module at index i.
fn putFunc(ref Ctx c, int i, ref ir.Func f) {
    c.m.funcs[i] = mem.take(f);
    c.cur = -1;
}

// runSroa runs SROA and records punning it introduces.
fn runSroa(ref Ctx c, ref ir.Func f) : bool {
    var pun = false;
    let ch = sroa.sroa(ref f, ref pun, c.typeBasedAlias && !c.isPunning(f.name));
    if pun { ref c.markPunning(f.name); }
    ch
}

// ---------------------------------------------------------------- passes

const P_COPYELIM = 0;
const P_DCE = 1;
const P_SIMPLIFYCFG = 2;
const P_MEM2REG = 3;
const P_SROA = 4;
const P_SCCP = 5;
const P_INSTCOMBINE = 6;
const P_GVN = 7;
const P_DSE = 8;
const P_LICM = 9;
const P_BCE = 10;
const P_ROTATE = 11;
const P_UNROLL = 12;
const P_TAILREC = 13;
const P_CALLSLOT = 14;
const P_PROMOTE = 15;
const P_DEVIRT = 16;
const P_LIKELY = 17;
const P_PLACECONSTS = 18;
const P_IFCONVERT = 19;
const P_LOOPSIMPLIFY = 20;
const P_STRENGTH = 21;
const P_SWITCHFORM = 22;
const P_LAYOUT = 23;
const P_DEADLOOPS = 24;
const P_INDVARS = 25;
const P_RECINLINE = 26;
const P_COUNT = 27;

fn passName(int p) : str {
    match p {
        0 => "copyelim",
        1 => "dce",
        2 => "simplifycfg",
        3 => "mem2reg",
        4 => "sroa",
        5 => "sccp",
        6 => "instcombine",
        7 => "gvn",
        8 => "dse",
        9 => "licm",
        10 => "bce",
        11 => "rotate",
        12 => "unroll",
        13 => "tailrec",
        14 => "callslot",
        15 => "promote",
        16 => "devirt",
        17 => "likely",
        18 => "placeconsts",
        19 => "ifconvert",
        20 => "loopsimplify",
        21 => "strength",
        22 => "switchform",
        23 => "layout",
        24 => "deadloops",
        25 => "indvars",
        _ => "recinline",
    }
}

fn passByName(view str s) : int {
    var p = 0;
    while p < P_COUNT {
        if passName(p) == s { return p; }
        p += 1;
    }
    -1
}

// dispatch runs function pass p on f.
fn dispatch(ref Ctx c, ref ir.Func f, int p) : bool {
    match p {
        0 => copyElim(ref f),
        1 => dce(ref f),
        2 => cfg.simplifyCFG(ref c, ref f),
        3 => mem2reg.mem2Reg(ref f),
        4 => runSroa(ref c, ref f),
        5 => sccp.sccpPass(ref f),
        6 => combine.instCombine(ref c, ref f),
        7 => gvn.gvnPass(ref c, ref f),
        8 => dse.dsePass(ref c, ref f),
        9 => loops.licm(ref c, ref f),
        10 => bce.bcePass(ref c, ref f),
        11 => loops.loopRotate(ref c, ref f),
        12 => loops.unroll(ref c, ref f),
        13 => tailrec.tailRec(ref c, ref f),
        14 => callslot.callSlot(ref c, ref f),
        15 => promote.promotePass(ref c, ref f),
        16 => inline.devirt(ref c, ref f),
        17 => layout.likelyHints(ref c, ref f),
        18 => layout.placeConsts(ref f),
        19 => cfg.ifConvert(ref c, ref f),
        20 => loops.loopSimplify(ref f),
        21 => loops.strengthReduce(ref c, ref f),
        22 => cfg.formSwitches(ref c, ref f),
        23 => layout.layoutPass(ref c, ref f),
        24 => deadloop.deleteDeadLoops(ref c, ref f),
        25 => indvars.indVarExits(ref c, ref f),
        _ => inline.recursiveInline(ref c, ref f),
    }
}

// run applies a pass and handles verification / tracing.
fn run(ref Ctx c, ref ir.Func f, int p) : bool {
    c.curPass = passName(p);
    c.curFunc = f.name;
    let ch = dispatch(ref c, ref f, p);
    c.curPass = "";
    c.curFunc = "";
    if c.trace {
        var name = passName(p);
        if !ch { name = "{name}(unchanged)"; }
        traceFunc(c, f, name);
    }
    if c.verify {
        let e = verify.verifyFunc(f);
        if e != "" { panic("opt: invalid IR after {passName(p)}: {e}\n{irp.funcString(c.m, f)}"); }
    }
    ch
}

fn traceFunc(view Ctx c, view ir.Func f, view str name) {
    if c.traceIR {
        eprint("=== {name} {f.name}\n{irp.funcString(c.m, f)}\n");
    } else {
        eprint("=== {name} {f.name}\n");
    }
}

fn traceModule(view Ctx c, view str name) {
    if c.trace { eprint("=== {name}\n"); }
}

// optimizeWith optimizes c.m in place; it returns "" or an error.
fn optimizeWith(ref Ctx c, int level) : str {
    if level <= 0 { return ""; }
    c.level = level;
    ref c.refresh();
    var i = 0;
    while i < c.m.funcs.len() {
        if defined(c.m.funcs[i]) { ref c.m.funcs[i].computeUses(); }
        i += 1;
    }
    if level == 1 {
        inline.computeAttrs(ref c);
        i = 0;
        while i < c.m.funcs.len() {
            if defined(c.m.funcs[i]) {
                var f = takeFunc(ref c, i);
                var k = 0;
                while k < 2 {
                    cleanup(ref c, ref f, false);
                    k += 1;
                }
                run(ref c, ref f, P_LIKELY);
                run(ref c, ref f, P_PLACECONSTS);
                run(ref c, ref f, P_LAYOUT);
                putFunc(ref c, i, ref f);
            }
            i += 1;
        }
        return verify.verifyModule(c.m);
    }

    // early per-function cleanup so the inliner sees realistic sizes
    inline.globalOpt(ref c);
    inline.computeAttrs(ref c);
    i = 0;
    while i < c.m.funcs.len() {
        if defined(c.m.funcs[i]) {
            var f = takeFunc(ref c, i);
            cleanup(ref c, ref f, false);
            putFunc(ref c, i, ref f);
        }
        i += 1;
    }

    var rounds = 1;
    if level >= 3 { rounds = 2; }
    var r = 0;
    while r < rounds {
        inline.computeAttrs(ref c);
        c.curPass = "inline";
        inline.inlineModule(ref c);
        c.curPass = "";
        traceModule(c, "inline");
        ref c.refresh();
        inline.computeAttrs(ref c);
        i = 0;
        while i < c.m.funcs.len() {
            if defined(c.m.funcs[i]) {
                var f = takeFunc(ref c, i);
                mainPipeline(ref c, ref f);
                putFunc(ref c, i, ref f);
            }
            i += 1;
        }
        inline.globalDCE(ref c);
        traceModule(c, "globaldce");
        ref c.refresh();
        r += 1;
    }
    // clone functions that take a known lambda and inline the lambda into
    // the clone
    if !c.size && specialize.specializeClosures(ref c) {
        traceModule(c, "specialize");
        inline.computeAttrs(ref c);
        c.curPass = "inline";
        inline.inlineModule(ref c);
        c.curPass = "";
        traceModule(c, "inline");
        ref c.refresh();
    }
    inline.computeAttrs(ref c);
    i = 0;
    while i < c.m.funcs.len() {
        if defined(c.m.funcs[i]) {
            var f = takeFunc(ref c, i);
            run(ref c, ref f, P_TAILREC);
            if !c.size { run(ref c, ref f, P_RECINLINE); }
            mainPipeline(ref c, ref f);
            run(ref c, ref f, P_LIKELY);
            run(ref c, ref f, P_PLACECONSTS);
            run(ref c, ref f, P_LAYOUT);
            putFunc(ref c, i, ref f);
        }
        i += 1;
    }
    inline.globalDCE(ref c);
    verify.verifyModule(c.m)
}

// cleanup is the cheap scalar pipeline.
fn cleanup(ref Ctx c, ref ir.Func f, bool full) {
    run(ref c, ref f, P_SIMPLIFYCFG);
    run(ref c, ref f, P_SROA);
    run(ref c, ref f, P_MEM2REG);
    run(ref c, ref f, P_INSTCOMBINE);
    run(ref c, ref f, P_SCCP);
    run(ref c, ref f, P_GVN);
    run(ref c, ref f, P_INSTCOMBINE);
    run(ref c, ref f, P_DSE);
    run(ref c, ref f, P_SIMPLIFYCFG);
    run(ref c, ref f, P_DCE);
}

// mainPipeline is the full per-function pipeline (levels 2-3).
fn mainPipeline(ref Ctx c, ref ir.Func f) {
    var iters = 2;
    if c.level >= 3 { iters = 3; }
    var i = 0;
    while i < iters {
        var changed = false;
        if run(ref c, ref f, P_SIMPLIFYCFG) { changed = true; }
        if run(ref c, ref f, P_SROA) { changed = true; }
        if run(ref c, ref f, P_MEM2REG) { changed = true; }
        if run(ref c, ref f, P_INSTCOMBINE) { changed = true; }
        if run(ref c, ref f, P_SCCP) { changed = true; }
        if run(ref c, ref f, P_DEVIRT) {
            changed = true;
            if inline.inlineIntoCur(ref c, ref f) { traceModule(c, "inline-devirt"); }
        }
        if run(ref c, ref f, P_GVN) { changed = true; }
        if run(ref c, ref f, P_INSTCOMBINE) { changed = true; }
        if run(ref c, ref f, P_DSE) { changed = true; }
        if run(ref c, ref f, P_CALLSLOT) { changed = true; }
        if run(ref c, ref f, P_SIMPLIFYCFG) { changed = true; }
        if run(ref c, ref f, P_SWITCHFORM) { changed = true; }
        // loop optimizations
        if run(ref c, ref f, P_LOOPSIMPLIFY) { changed = true; }
        if run(ref c, ref f, P_LICM) { changed = true; }
        if run(ref c, ref f, P_GVN) { changed = true; }
        if run(ref c, ref f, P_INDVARS) { changed = true; }
        if run(ref c, ref f, P_BCE) { changed = true; }
        if run(ref c, ref f, P_DEADLOOPS) { changed = true; }
        if run(ref c, ref f, P_SIMPLIFYCFG) { changed = true; }
        if run(ref c, ref f, P_UNROLL) {
            changed = true;
            if run(ref c, ref f, P_SCCP) { changed = true; }
            if run(ref c, ref f, P_SIMPLIFYCFG) { changed = true; }
        }
        if run(ref c, ref f, P_ROTATE) { changed = true; }
        if run(ref c, ref f, P_LICM) { changed = true; }
        if run(ref c, ref f, P_PROMOTE) { changed = true; }
        if run(ref c, ref f, P_STRENGTH) { changed = true; }
        if run(ref c, ref f, P_INSTCOMBINE) { changed = true; }
        if run(ref c, ref f, P_GVN) { changed = true; }
        if run(ref c, ref f, P_IFCONVERT) { changed = true; }
        if run(ref c, ref f, P_SIMPLIFYCFG) { changed = true; }
        if run(ref c, ref f, P_DCE) { changed = true; }
        if !changed { break; }
        i += 1;
    }
}

// ---------------------------------------------------------------- basic utilities

// resolveCopy follows Copy values (at most 1000 steps).
fn resolveCopy(view ir.Func f, int v) : int {
    var w = v;
    var n = 0;
    while f.vOp[w] == ir.OP_COPY && n < 1000 {
        w = f.vArgs[w][0];
        n += 1;
    }
    w
}

// copyElim rewrites uses of Copy values to their sources and deletes the
// copies.
fn copyElim(ref ir.Func f) : bool {
    var changed = false;
    var any = false;
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_COPY { any = true; }
        }
    }
    if !any { return false; }
    var i = 0;
    while i < f.dbgVal.len() {
        let d = f.dbgVal[i];
        if f.vOp[d] == ir.OP_COPY { f.dbgVal[i] = resolveCopy(f, d); }
        i += 1;
    }
    let bs = f.blocks;
    for b in bs {
        let n = f.bValues[b].len();
        var k = 0;
        while k < n {
            let v = f.bValues[b][k];
            var j = 0;
            while j < f.vArgs[v].len() {
                let a = f.vArgs[v][j];
                if f.vOp[a] == ir.OP_COPY {
                    // a phi may refer to itself (loop-carried, unchanged)
                    let r = resolveCopy(f, a);
                    if r != a && (r != v || f.vOp[v] == ir.OP_PHI) {
                        ref f.setArg(v, j, r);
                        changed = true;
                    }
                }
                j += 1;
            }
            k += 1;
        }
        var ci = 0;
        while ci < f.bControls[b].len() {
            let ctl = f.bControls[b][ci];
            if f.vOp[ctl] == ir.OP_COPY {
                let r = resolveCopy(f, ctl);
                f.vUses[ctl] -= 1;
                f.vUses[r] += 1;
                f.bControls[b][ci] = r;
                changed = true;
            }
            ci += 1;
        }
    }
    for b in bs {
        let vs = f.bValues[b];
        var out = List<int>.withCapacity(vs.len());
        for v in vs {
            if f.vOp[v] == ir.OP_COPY && f.vUses[v] == 0 {
                ref f.resetArgs(v);
                f.vBlock[v] = -1;
                changed = true;
                continue;
            }
            ref out.push(v);
        }
        f.bValues[b] = out;
    }
    changed
}

// dce removes values whose results are unused and that have no side
// effects (including dead phi cycles). Params are kept.
fn dce(ref ir.Func f) : bool {
    copyElim(ref f);
    var live = util.bools(f.numValues(), false);
    var work = List<int>();
    for b in f.blocks {
        for v in f.bValues[b] {
            if ir.hasSideEffects(f.vOp[v]) || f.vOp[v] == ir.OP_PARAM {
                if !live[v] {
                    live[v] = true;
                    ref work.push(v);
                }
            }
        }
        for c in f.bControls[b] {
            if !live[c] {
                live[c] = true;
                ref work.push(c);
            }
        }
    }
    while work.len() > 0 {
        let v = work[work.len() - 1];
        ref work.pop();
        for a in f.vArgs[v] {
            if !live[a] {
                live[a] = true;
                ref work.push(a);
            }
        }
    }
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if !live[v] {
                ref f.resetArgs(v);
                f.vBlock[v] = -1;
                changed = true;
            }
        }
    }
    if changed { compact(ref f); }
    changed
}

// countInstrs counts "real" instructions (size metrics).
fn countInstrs(view ir.Func f) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            let o = f.vOp[v];
            if o == ir.OP_CONST || o == ir.OP_PARAM || o == ir.OP_COPY || o == ir.OP_PHI || o == ir.OP_UNDEF { continue; }
            n += 1;
        }
        if f.bKind[b] != ir.BLOCK_PLAIN || (f.bSuccs[b].len() == 1 && f.bSuccs[b][0] != nextBlock(f, b)) { n += 1; }
    }
    n
}

fn nextBlock(view ir.Func f, int b) : int {
    var i = 0;
    while i < f.blocks.len() {
        if f.blocks[i] == b && i + 1 < f.blocks.len() { return f.blocks[i + 1]; }
        i += 1;
    }
    -1
}

// countOps counts values with one of the given ops in f.
fn countOps(view ir.Func f, view List<int> ops) : int {
    var n = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            for o in ops {
                if f.vOp[v] == o { n += 1; }
            }
        }
    }
    n
}

// insertBefore creates a value right before u in u's block, with u's
// source position.
fn insertBefore(ref ir.Func f, int u, int op, int t, view List<int> args) : int {
    let b = f.vBlock[u];
    let i = f.index(u);
    let v = ref f.insertNew(b, i, op, t, args);
    f.vPos[v] = f.vPos[u];
    v
}

fn insertBefore1(ref ir.Func f, int u, int op, int t, int a) : int {
    var as = List<int>();
    ref as.push(a);
    insertBefore(ref f, u, op, t, as)
}

fn insertBefore2(ref ir.Func f, int u, int op, int t, int a, int b) : int {
    var as = List<int>();
    ref as.push(a);
    ref as.push(b);
    insertBefore(ref f, u, op, t, as)
}

// compact removes values whose block is no longer theirs (detached by
// killValue) from the block lists.
fn compact(ref ir.Func f) {
    let bs = f.blocks;
    for b in bs {
        var keep = true;
        for v in f.bValues[b] {
            if f.vBlock[v] != b {
                keep = false;
                break;
            }
        }
        if keep { continue; }
        let vs = f.bValues[b];
        var out = List<int>.withCapacity(vs.len());
        for v in vs {
            if f.vBlock[v] == b { ref out.push(v); }
        }
        f.bValues[b] = out;
    }
}

// killValue detaches a value (its args lose a use); compact removes it.
fn killValue(ref ir.Func f, int v) {
    ref f.resetArgs(v);
    f.vBlock[v] = -1;
}

// growInts extends a side table indexed by value id to n entries.
fn growInts(ref List<int> xs, int n, int fill) {
    while xs.len() < n { ref xs.push(fill); }
}

fn growBools(ref List<bool> xs, int n, bool fill) {
    while xs.len() < n { ref xs.push(fill); }
}

// one-element and small lists of value ids
fn list1(int a) : List<int> {
    var xs = List<int>();
    ref xs.push(a);
    xs
}

fn list2(int a, int b) : List<int> {
    var xs = List<int>();
    ref xs.push(a);
    ref xs.push(b);
    xs
}

fn list3(int a, int b, int c) : List<int> {
    var xs = List<int>();
    ref xs.push(a);
    ref xs.push(b);
    ref xs.push(c);
    xs
}

