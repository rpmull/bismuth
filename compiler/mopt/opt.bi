// opt: Bismuth's IR optimizer (a port of compiler/opt/opt.go): the
// context passes share, the pipeline driver and basic utilities.
//
// optimizeWith(c, level) runs the pipeline selected by level:
//
//	0: global DCE only (functions nothing reaches)
//	1: per function, twice: simplifycfg, SROA, mem2reg, instcombine, SCCP,
//	   GVN, instcombine, DSE, simplifycfg, DCE; then likely-hints, const
//	   placement, block layout; global DCE.
//	2: globalopt; the level-1 cleanup on every function; bottom-up
//	   inlining with cleanup of each caller; the main per-function
//	   pipeline (loop passes included); global DCE; closure
//	   specialization; tail recursion, recursive inlining and one more
//	   round; likely hints, const placement, block layout.
//	s: (c.size) as 2 with small inlining and unrolling budgets.
//	3: as 2 with larger budgets and more rounds.
//
// At levels 2 and 3 (not -Os) the last stage ends with loop vectorization
// (mopt/loopvec.bi) and SLP vectorization (mopt/slp.bi) when Ctx.vectorize
// is set: the driver clears it for targets without SIMD lowering (arm64).
//
// Functions. Per-function passes take (ref Ctx c, ref ir.Func f): the
// driver takes f out of c.m.funcs (takeFunc) and leaves a stub with its
// name and signature there, so lookups by name still work; module passes
// (inline, globaldce, specialize) see every function in place.

import std.os;
import memtrim;
import trimmer;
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
import mopt.slp;
import mopt.loopvec;
import mopt.statethread;

// Ctx carries module-level information shared by passes.
struct Ctx {
    ir.Module m;
    int level;
    // size optimizes for code size (-Os)
    bool size;
    // og is -Og: level 1 without inlining
    bool og = false;
    // verify runs verifyFunc after every pass and panics on failure
    bool verify;
    // trace prints every pass and the function after it to stderr
    bool trace;
    // traceIR also prints the function after each pass
    bool traceIR;
    // type-based alias analysis (see Go's Ctx.TypeBasedAlias)
    bool typeBasedAlias;
    // vectorize runs the loop and SLP vectorizers (levels 1 to 3; off at -Os)
    bool vectorize;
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
    // per defined function that writes memory only through one parameter
    // and reads only constant ranges of the others (callslot.resultOnly):
    // that parameter and the ranges
    util.StrMap resIdx;
    List<int> resParam;
    List<List<int>> resLo;
    List<List<int>> resHi;
    // the number of functions in each call-graph cycle, by cycle index
    util.IntMap sccSize;
    // bounds-check elimination versions loops (bce.versionLoops): in the
    // last per-function stage
    bool versionLoops;

    trimmer.Trimmer trimmer = trimmer.Trimmer {};

    // the function taken out of m.funcs (-1 for none)
    int cur;
    // the pass running and the function it runs on, for a panic's report
    str curPass;
    str curFunc;

    // BIC_TIME=passes: nanoseconds and runs of each function pass, summed
    // over every function and thread (reportPasses prints them)
    List<Atomic<int>> passNs = List<Atomic<int>>();
    List<Atomic<int>> passRuns = List<Atomic<int>>();
    // and the runs over 20 ms: (ns, pass, function, instructions)
    Mutex<List<(int, int, str, int)>> slowRuns = Mutex<List<(int, int, str, int)>>(List<(int, int, str, int)>());
}

fn newCtx(ir.Module m, int level, bool size) : Ctx {
    var c = Ctx {
        m: mem.take(m), level: level, size: size, verify: false, trace: false, traceIR: false, typeBasedAlias: false, vectorize: true, punning: util.StrMap.new(),
        funcs: util.StrMap.new(), hasAttrs: false, attrIdx: util.StrMap.new(),
        aNoWrite: List<bool>(), aNoRead: List<bool>(), aNoIO: List<bool>(), aNoReturn: List<bool>(), aTerm: List<bool>(),
        hasNocap: false, nocapIdx: util.StrMap.new(), nocap: List<List<bool>>(),
        resIdx: util.StrMap.new(), resParam: List<int>(), resLo: List<List<int>>(), resHi: List<List<int>>(), sccSize: util.IntMap.new(), versionLoops: false,
        cur: -1, curPass: "", curFunc: "",
    };
    if (os.env("BIC_TIME") ?? "") == "passes" {
        var p = 0;
        while p < P_COUNT {
            ref c.passNs.push(Atomic<int>(0));
            ref c.passRuns.push(Atomic<int>(0));
            p += 1;
        }
    }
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

    // takePunning records f's own mark (Func.punned), left by a pass that
    // ran while the context could not change.
    fn takePunning(ref self, ref ir.Func f) {
        if !f.punned { return; }
        f.punned = false;
        ref self.markPunning(f.name);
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
    s.stub = true;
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
fn runSroa(view Ctx c, ref ir.Func f) : bool {
    var pun = false;
    let ch = sroa.sroa(ref f, ref pun, c.typeBasedAlias && !c.isPunning(f.name) && !f.punned);
    // recorded on f, and in c once the functions are back in the module
    // (mergePunning): passes on f run while other functions are out too
    if pun && c.typeBasedAlias { f.punned = true; }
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
const P_SLP = 27;
const P_LOOPVEC = 28;
const P_HOISTADDR = 29;
const P_STATETHREAD = 30;
const P_WIDENCMP = 31;
const P_COUNT = 32;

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
        26 => "recinline",
        27 => "slp",
        28 => "loopvec",
        29 => "hoistaddr",
        30 => "statethread",
        _ => "widencmp",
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
fn dispatch(view Ctx c, ref ir.Func f, int p) : bool {
    match p {
        0 => copyElim(ref f),
        1 => dce(ref f),
        2 => cfg.simplifyCFG(c, ref f),
        3 => mem2reg.mem2Reg(ref f),
        4 => runSroa(c, ref f),
        5 => sccp.sccpPass(ref f),
        6 => combine.instCombine(c, ref f),
        7 => gvn.gvnPass(c, ref f),
        8 => dse.dsePass(c, ref f),
        9 => loops.licm(c, ref f),
        10 => bce.bcePass(c, ref f),
        11 => loops.loopRotate(c, ref f),
        12 => loops.unroll(c, ref f),
        13 => tailrec.tailRec(c, ref f),
        14 => callslot.callSlot(c, ref f),
        15 => promote.promotePass(c, ref f),
        16 => inline.devirt(c, ref f),
        17 => layout.likelyHints(c, ref f),
        18 => {
            let sunk = layout.sinkCompares(ref f);
            layout.placeConsts(ref f) || sunk
        },
        19 => cfg.ifConvert(c, ref f),
        20 => loops.loopSimplify(ref f),
        21 => loops.strengthReduce(c, ref f),
        22 => cfg.formSwitches(c, ref f),
        23 => layout.layoutPass(c, ref f),
        24 => deadloop.deleteDeadLoops(c, ref f),
        25 => indvars.indVarExits(c, ref f),
        26 => inline.recursiveInline(c, ref f),
        27 => slp.slpPass(c, ref f),
        28 => loopvec.loopVectorize(c, ref f),
        29 => loops.hoistAddresses(c, ref f),
        30 => statethread.threadStates(c, ref f),
        _ => combine.widenCompares(ref f),
    }
}

// run applies a pass and handles verification / tracing. A pass that
// found nothing to do in f is not run again until another changes f: its
// result would be the same.
fn run(view Ctx c, ref ir.Func f, int p) : bool {
    if p < f.cleanAt.len() && f.cleanAt[p] == f.edits { return false; }
    let ch = runPass(c, ref f, p);
    // these may split edges or add preheaders and still report no change
    if ch || p == P_UNROLL || p == P_ROTATE || p == P_HOISTADDR {
        f.edits += 1;
    } else {
        while f.cleanAt.len() < P_COUNT { ref f.cleanAt.push(-1); }
        f.cleanAt[p] = f.edits;
    }
    ch
}

fn runPass(view Ctx c, ref ir.Func f, int p) : bool {
    var t0 = 0;
    if c.passNs.len() > 0 { t0 = core.nowNanos(); }
    let ch = dispatch(c, ref f, p);
    if c.passNs.len() > 0 {
        let dt = core.nowNanos() - t0;
        c.passNs[p].add(dt);
        c.passRuns[p].add(1);
        if dt > 20000000 {
            let name = f.name;
            let n = countInstrs(f);
            c.slowRuns.lock(l => { ref l.push((dt, p, name, n)); });
        }
    }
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

// reportPasses prints, for BIC_TIME=passes, the time each function pass
// took over the whole module, the slowest first.
fn reportPasses(view Ctx c) {
    if c.passNs.len() == 0 { return; }
    var order = List<int>();
    var p = 0;
    while p < P_COUNT {
        ref order.push(p);
        p += 1;
    }
    let sorted = order.sortBy((a, b) => c.passNs[a].load() > c.passNs[b].load());
    for q in sorted {
        let ns = c.passNs[q].load();
        if ns == 0 { continue; }
        eprint("  {passName(q):<12} {ns / 1000000:>7} ms {c.passRuns[q].load():>8} runs");
    }
    let slow = c.slowRuns.get().sortBy((a, b) => a.0 > b.0);
    var i = 0;
    for r in slow {
        if i == 25 { break; }
        eprint("  slow {r.0 / 1000000:>5} ms {passName(r.1):<12} {r.3:>6} instrs {r.2}");
        i += 1;
    }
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
    inline.foldUnmadeVtables(ref c);
    if level <= 0 {
        // even unoptimized, leave out the functions nothing reaches: they
        // would still name their @link libraries and cost build time
        inline.globalDCE(ref c);
        return "";
    }
    c.level = level;
    ref c.refresh();
    var i = 0;
    while i < c.m.funcs.len() {
        if defined(c.m.funcs[i]) { ref c.m.funcs[i].computeUses(); }
        i += 1;
    }
    if level == 1 {
        inline.computeAttrs(ref c);
        if c.og {
            eachFunc(ref c, ST_LEVEL1);
            inline.globalDCE(ref c);
            return verify.verifyModule(c.m);
        }
        // -O1: one cleanup, small functions inlined (the inliner cleans
        // the functions it changed), then the final stage of -O2 with one
        // round of its pipeline instead of two: -O2 without the global
        // passes, the larger inlining budgets, closure specialization and
        // the second inlining round, which is where its compile time goes
        eachFunc(ref c, ST_CLEANUP);
        c.curPass = "inline";
        inline.inlineModule(ref c);
        c.curPass = "";
        traceModule(c, "inline");
        ref c.refresh();
        inline.computeAttrs(ref c);
        c.versionLoops = true;
        eachFunc(ref c, ST_FINAL);
        inline.globalDCE(ref c);
        return verify.verifyModule(c.m);
    }

    // early per-function cleanup so the inliner sees realistic sizes
    inline.globalOpt(ref c);
    inline.computeAttrs(ref c);
    eachFunc(ref c, ST_CLEANUP);
    // the cleanup folds tests of globals nothing writes (std's rt.tasks
    // in a program that never spawns), which can leave whole subsystems
    // unreferenced: drop them, then look again for globals whose only
    // writers went with them (rt.threaded when the scheduler is gone)
    if inline.globalDCE(ref c) {
        ref c.refresh();
        if inline.globalOpt(ref c) {
            inline.computeAttrs(ref c);
            eachFunc(ref c, ST_CLEANUP);
        }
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
        eachFunc(ref c, ST_MAIN);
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
    c.versionLoops = true;
    eachFunc(ref c, ST_FINAL);
    inline.globalDCE(ref c);
    verify.verifyModule(c.m)
}

// The per-function stages of the pipeline (eachFunc).
const ST_LEVEL1 = 0;
const ST_CLEANUP = 1;
const ST_MAIN = 2;
const ST_FINAL = 3;

// stage runs per-function stage st on f, then drops the values, blocks
// and call signatures it deleted from the function's tables.
fn stage(view Ctx c, ref ir.Func f, int st) {
    stageOnly(c, ref f, st);
    shrink(ref f);
}

// shrink drops what f's passes deleted from its tables (renumber,
// renumberBlocks, dropSigs).
fn shrink(ref ir.Func f) {
    renumber(ref f);
    renumberBlocks(ref f);
    dropSigs(ref f);
}

fn stageOnly(view Ctx c, ref ir.Func f, int st) {
    if st == ST_LEVEL1 {
        cleanup(c, ref f, false);
        cleanup(c, ref f, false);
        finish(c, ref f);
    } else if st == ST_CLEANUP {
        cleanup(c, ref f, false);
    } else if st == ST_MAIN {
        mainPipeline(c, ref f);
    } else {
        run(c, ref f, P_TAILREC);
        if !c.size { run(c, ref f, P_RECINLINE); }
        mainPipeline(c, ref f);
        vectorizeStage(c, ref f);
        addressStage(c, ref f);
        finish(c, ref f);
    }
}

// vectorizeStage runs the loop vectorizer, then the SLP vectorizer and,
// when they made vectors, folds the vector loops' guards, hoists
// loop-invariant splats and cleans up.
fn vectorizeStage(view Ctx c, ref ir.Func f) {
    if !c.vectorize || c.size { return; }
    let lv = run(c, ref f, P_LOOPVEC);
    if lv {
        run(c, ref f, P_SCCP);
        run(c, ref f, P_SIMPLIFYCFG);
    }
    if run(c, ref f, P_SLP) || lv {
        // SLP turns lane-by-lane copies through a stack temporary into
        // whole-vector ones: promote those slots and fold what that exposes
        if run(c, ref f, P_MEM2REG) { run(c, ref f, P_INSTCOMBINE); }
        run(c, ref f, P_LICM);
        run(c, ref f, P_GVN);
        run(c, ref f, P_DCE);
    }
}

// addressStage splits loop addresses into a base hoisted to the preheader
// and a scaled index (loops.hoistAddresses). It runs after the vectorizers,
// so it reaches the vector loops they made, then folds the duplicates it
// made and deletes what it left unused.
fn addressStage(view Ctx c, ref ir.Func f) {
    if run(c, ref f, P_HOISTADDR) {
        run(c, ref f, P_GVN);
        run(c, ref f, P_DCE);
    }
}

// finish is the end of the last stage: compares of a value that is also
// widened, hints, constants, block layout.
fn finish(view Ctx c, ref ir.Func f) {
    run(c, ref f, P_WIDENCMP);
    run(c, ref f, P_LIKELY);
    run(c, ref f, P_PLACECONSTS);
    run(c, ref f, P_LAYOUT);
}

// eachFunc runs stage st on every defined function. Per-function passes
// read the module only for other functions' names, signatures, linkage and
// the attributes computed before the stage, so all functions are taken out
// of the module and optimized at once, on every core (parallel for),
// unless the passes are traced or verified, which run in order. The result
// is the same either way. Afterwards the functions go back, SROA's punning
// marks are recorded, and the calls devirtualization made direct are
// inlined, in module order.
fn eachFunc(ref Ctx c, int st) {
    var idx = List<int>();
    var work = List<ir.Func>();
    var i = 0;
    while i < c.m.funcs.len() {
        if defined(c.m.funcs[i]) {
            ref idx.push(i);
            ref work.push(takeFunc(ref c, i));
        }
        i += 1;
    }
    c.cur = -1;
    if c.trace || c.verify || work.len() < 2 {
        var k = 0;
        while k < work.len() {
            stage(c, ref work[k], st);
            k += 1;
        }
    } else {
        parallel for f in ref work {
            stage(c, ref f, st);
        }
    }
    // what the stage freed on the worker threads goes back to the system
    memtrim.release();
    var k = 0;
    while k < idx.len() {
        putFunc(ref c, idx[k], ref work[k]);
        let fi = idx[k];
        if c.m.funcs[fi].punned {
            c.m.funcs[fi].punned = false;
            ref c.markPunning(c.m.funcs[fi].name);
        }
        k += 1;
    }
    // one call graph for every function devirtualization changed, kept up to date as they are
    // inlined into (as inlineModule keeps its own)
    var any = false;
    for fi in idx { if c.m.funcs[fi].devirted { any = true; } }
    if !any { return; }
    var g = inline.graph(ref c);
    inline.allSizes(c, ref g);
    k = 0;
    while k < idx.len() {
        let fi = idx[k];
        if c.m.funcs[fi].devirted {
            var f = takeFunc(ref c, fi);
            f.devirted = false;
            if inline.inlineIntoCurWith(ref c, ref f, ref g) {
                traceModule(c, "inline-devirt");
                if st == ST_FINAL {
                    mainPipeline(c, ref f);
                    vectorizeStage(c, ref f);
                    addressStage(c, ref f);
                    finish(c, ref f);
                } else {
                    mainPipeline(c, ref f);
                }
            }
            f.devirted = false;
            shrink(ref f);
            ref c.takePunning(ref f);
            putFunc(ref c, fi, ref f);
        }
        k += 1;
    }
}

// cleanup is the cheap scalar pipeline.
fn cleanup(view Ctx c, ref ir.Func f, bool full) {
    f.edits += 1; // the inliner's, or attributes computed anew
    run(c, ref f, P_SIMPLIFYCFG);
    // before mem2reg: a state variable is still a stack slot, so its
    // transitions are threaded without repairing SSA
    run(c, ref f, P_STATETHREAD);
    run(c, ref f, P_SROA);
    run(c, ref f, P_MEM2REG);
    run(c, ref f, P_INSTCOMBINE);
    run(c, ref f, P_SCCP);
    run(c, ref f, P_GVN);
    run(c, ref f, P_INSTCOMBINE);
    run(c, ref f, P_DSE);
    run(c, ref f, P_SIMPLIFYCFG);
    run(c, ref f, P_DCE);
}

// O3_BIG_FUNC is the size (countInstrs) past which a function gets the
// level-2 number of mainPipeline rounds at -O3.
const O3_BIG_FUNC = 2000;

// mainPipeline is the full per-function pipeline (levels 2-3).
fn mainPipeline(view Ctx c, ref ir.Func f) {
    var iters = 2;
    // a third round at -O3, for functions of the size it pays off for:
    // in large ones (inlined call trees) it is slow and finds little
    if c.level >= 3 && countInstrs(f) <= O3_BIG_FUNC { iters = 3; }
    // one round at -O1
    if c.level <= 1 { iters = 1; }
    f.edits += 1; // the inliner's, or attributes computed anew
    var i = 0;
    while i < iters {
        var changed = false;
        if run(c, ref f, P_SIMPLIFYCFG) { changed = true; }
        if run(c, ref f, P_SROA) { changed = true; }
        if run(c, ref f, P_MEM2REG) { changed = true; }
        if run(c, ref f, P_INSTCOMBINE) { changed = true; }
        if run(c, ref f, P_SCCP) { changed = true; }
        if run(c, ref f, P_DEVIRT) {
            changed = true;
            // calls it made direct are inlined once the function is back in
            // the module (eachFunc): other functions are out of it now
            f.devirted = true;
        }
        if run(c, ref f, P_GVN) { changed = true; }
        if run(c, ref f, P_INSTCOMBINE) { changed = true; }
        if run(c, ref f, P_DSE) { changed = true; }
        if run(c, ref f, P_CALLSLOT) { changed = true; }
        if run(c, ref f, P_SIMPLIFYCFG) { changed = true; }
        if run(c, ref f, P_SWITCHFORM) { changed = true; }
        // loop optimizations
        if run(c, ref f, P_LOOPSIMPLIFY) { changed = true; }
        if run(c, ref f, P_LICM) { changed = true; }
        if run(c, ref f, P_GVN) { changed = true; }
        if run(c, ref f, P_INDVARS) { changed = true; }
        if run(c, ref f, P_BCE) { changed = true; }
        if run(c, ref f, P_DEADLOOPS) { changed = true; }
        if run(c, ref f, P_SIMPLIFYCFG) { changed = true; }
        if run(c, ref f, P_UNROLL) {
            changed = true;
            if run(c, ref f, P_SCCP) { changed = true; }
            if run(c, ref f, P_SIMPLIFYCFG) { changed = true; }
        }
        if run(c, ref f, P_ROTATE) { changed = true; }
        if run(c, ref f, P_LICM) { changed = true; }
        if run(c, ref f, P_PROMOTE) { changed = true; }
        if run(c, ref f, P_STRENGTH) { changed = true; }
        if run(c, ref f, P_INSTCOMBINE) { changed = true; }
        if run(c, ref f, P_GVN) { changed = true; }
        if run(c, ref f, P_IFCONVERT) { changed = true; }
        if run(c, ref f, P_SIMPLIFYCFG) { changed = true; }
        if run(c, ref f, P_DCE) { changed = true; }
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
        // rebuild only the blocks that hold a dead copy
        var dead = false;
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_COPY && f.vUses[v] == 0 { dead = true; }
        }
        if !dead { continue; }
        var out = List<int>.withCapacity(f.bValues[b].len());
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_COPY && f.vUses[v] == 0 {
                ref f.resetArgs(v);
                f.vBlock[v] = -1;
                changed = true;
                continue;
            }
            ref out.push(v);
        }
        f.bValues[b] = mem.take(out);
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
    // by index: a copy of every block's list costs more than the walk
    var i = 0;
    while i < f.blocks.len() {
        let b = f.blocks[i];
        var k = 0;
        while k < f.bValues[b].len() {
            let v = f.bValues[b][k];
            if !live[v] {
                ref f.resetArgs(v);
                f.vBlock[v] = -1;
                changed = true;
            }
            k += 1;
        }
        i += 1;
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

// Inserts holds values made to go before other values, for a pass that
// makes many. insertBefore finds u in its block and moves the rest of the
// block for each value it makes, which is quadratic in a large block.
// flushInserts puts all of them in place in one pass over each block.
// Until then a value has its block (vBlock) but is not in its list, so a
// pass must not look at block lists or positions before the flush.
struct Inserts {
    List<int> at;   // the value each one goes before
    List<int> vals;
}

fn newInserts() : Inserts { Inserts { at: List<int>(), vals: List<int>() } }

// insertLater makes a value that goes right before u (at flushInserts),
// with u's source position. Values that go before the same u keep the
// order in which they were made.
fn insertLater(ref ir.Func f, ref Inserts ins, int u, int op, int t, view List<int> args) : int {
    let v = ref f.newValue(op, t, args);
    f.vBlock[v] = f.vBlock[u];
    f.vPos[v] = f.vPos[u];
    ref ins.at.push(u);
    ref ins.vals.push(v);
    v
}

fn insertLater1(ref ir.Func f, ref Inserts ins, int u, int op, int t, int a) : int {
    var as = List<int>();
    ref as.push(a);
    insertLater(ref f, ref ins, u, op, t, as)
}

fn insertLater2(ref ir.Func f, ref Inserts ins, int u, int op, int t, int a, int b) : int {
    var as = List<int>();
    ref as.push(a);
    ref as.push(b);
    insertLater(ref f, ref ins, u, op, t, as)
}

// flushInserts puts the values of ins in their blocks. Each u must be in
// its block's list: it may have been killed since (killValue leaves it
// there until compact), but it may not be a value made by insertLater.
fn flushInserts(ref ir.Func f, ref Inserts ins) {
    let n = ins.vals.len();
    if n == 0 { return; }
    var first = util.IntMap.withSize(n);
    var last = util.IntMap.withSize(n);
    var next = util.ints(n, -1);
    var blocks = List<int>();
    var seen = util.IntMap.new();
    var i = 0;
    while i < n {
        let u = ins.at[i];
        let l = last.get(u);
        if l < 0 { ref first.put(u, i); } else { next[l] = i; }
        ref last.put(u, i);
        let b = f.vBlock[ins.vals[i]];
        if seen.get(b) < 0 {
            ref seen.put(b, 1);
            ref blocks.push(b);
        }
        i += 1;
    }
    var placed = 0;
    for b in blocks {
        var out = List<int>.withCapacity(f.bValues[b].len());
        for x in f.bValues[b] {
            var j = first.get(x);
            while j >= 0 {
                ref out.push(ins.vals[j]);
                placed += 1;
                j = next[j];
            }
            ref out.push(x);
        }
        f.bValues[b] = mem.take(out);
    }
    assert(placed == n, "flushInserts: a value goes before one that is in no block list");
    ref ins.at.clear();
    ref ins.vals.clear();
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
        f.bValues[b] = mem.take(out);
    }
}

// renumber drops deleted values from f's per-value tables and gives the
// rest consecutive ids in their old order: passes only ever add values,
// and by the end of optimization over half the ids are dead. Values in
// blocks are kept, with those the parameter and debug tables name and
// their arguments. Relative order is kept, so passes that order by id do
// the same, and the output is the same.
fn renumber(ref ir.Func f) {
    let n = f.numValues();
    if n == 0 { return; }
    var keep = util.bools(n, false);
    var work = List<int>();
    var live = 0;
    for b in f.blocks {
        for v in f.bValues[b] {
            if !keep[v] {
                keep[v] = true;
                live += 1;
                ref work.push(v);
            }
        }
    }
    // even a few dead values are worth dropping: each keeps its argument
    // list, and the tables are rebuilt in one linear pass
    if live == n { return; }
    for v in f.paramValues { markKept(ref keep, ref work, v); }
    for v in f.dbgVal { markKept(ref keep, ref work, v); }
    for v in f.dvSlot { markKept(ref keep, ref work, v); }
    for b in f.blocks {
        for v in f.bControls[b] { markKept(ref keep, ref work, v); }
    }
    while work.len() > 0 {
        let v = work[work.len() - 1];
        ref work.truncate(work.len() - 1);
        for a in f.vArgs[v] { markKept(ref keep, ref work, a); }
    }
    var nm = util.ints(n, -1);
    var m = 0;
    var v = 0;
    while v < n {
        if keep[v] {
            nm[v] = m;
            m += 1;
        }
        v += 1;
    }
    var vOp = List<int>.withCapacity(m);
    var vType = List<int>.withCapacity(m);
    var vArgs = List<List<int>>.withCapacity(m);
    var vBlock = List<int>.withCapacity(m);
    var vAuxInt = List<int>.withCapacity(m);
    var vAuxFloat = List<f64>.withCapacity(m);
    var vAux2 = List<int>.withCapacity(m);
    var vSym = List<str>.withCapacity(m);
    var vSig = List<int>.withCapacity(m);
    var vPos = List<int>.withCapacity(m);
    var vUses = List<int>.withCapacity(m);
    v = 0;
    while v < n {
        if keep[v] {
            ref vOp.push(f.vOp[v]);
            ref vType.push(f.vType[v]);
            var as = mem.take(f.vArgs[v]);
            remapIds(ref as, nm);
            ref vArgs.push(exactIds(mem.take(as)));
            ref vBlock.push(f.vBlock[v]);
            ref vAuxInt.push(f.vAuxInt[v]);
            ref vAuxFloat.push(f.vAuxFloat[v]);
            ref vAux2.push(f.vAux2[v]);
            ref vSym.push(mem.take(f.vSym[v]));
            ref vSig.push(f.vSig[v]);
            ref vPos.push(f.vPos[v]);
            ref vUses.push(f.vUses[v]);
        }
        v += 1;
    }
    f.vOp = vOp;
    f.vType = vType;
    f.vArgs = vArgs;
    f.vBlock = vBlock;
    f.vAuxInt = vAuxInt;
    f.vAuxFloat = vAuxFloat;
    f.vAux2 = vAux2;
    f.vSym = vSym;
    f.vSig = vSig;
    f.vPos = vPos;
    f.vUses = vUses;
    // blocks no longer in the function keep no values
    var inF = util.bools(f.numBlocks(), false);
    for b in f.blocks { inF[b] = true; }
    var b = 0;
    while b < f.numBlocks() {
        if inF[b] {
            remapIds(ref f.bValues[b], nm);
            remapIds(ref f.bControls[b], nm);
        } else {
            f.bValues[b] = List<int>();
            f.bControls[b] = List<int>();
        }
        b += 1;
    }
    remapIds(ref f.paramValues, nm);
    remapIds(ref f.dbgVal, nm);
    remapIds(ref f.dvSlot, nm);
}

// renumberBlocks drops removed blocks from f's per-block tables and
// gives the rest consecutive ids in their old order, as renumber does for
// values: blocks are only ever added, and simplifycfg, inlining and loop
// passes leave most of them behind (about 650 thousand block ids for 245
// thousand blocks after optimizing bic itself). Kept are the blocks in
// f.blocks, those a value is placed in, and, transitively, their
// predecessors and successors.
fn renumberBlocks(ref ir.Func f) {
    let n = f.numBlocks();
    if n == 0 { return; }
    var keep = util.bools(n, false);
    var work = List<int>();
    for b in f.blocks { markKept(ref keep, ref work, b); }
    if work.len() == n { return; }
    for b in f.vBlock { markKept(ref keep, ref work, b); }
    while work.len() > 0 {
        let b = work[work.len() - 1];
        ref work.truncate(work.len() - 1);
        for s in f.bSuccs[b] { markKept(ref keep, ref work, s); }
        for p in f.bPreds[b] { markKept(ref keep, ref work, p); }
    }
    var nm = util.ints(n, -1);
    var m = 0;
    var b = 0;
    while b < n {
        if keep[b] {
            nm[b] = m;
            m += 1;
        }
        b += 1;
    }
    var bKind = List<int>.withCapacity(m);
    var bValues = List<List<int>>.withCapacity(m);
    var bControls = List<List<int>>.withCapacity(m);
    var bSuccs = List<List<int>>.withCapacity(m);
    var bPreds = List<List<int>>.withCapacity(m);
    var bSwitchVals = List<List<int>>.withCapacity(m);
    var bLikely = List<int>.withCapacity(m);
    var bPos = List<int>.withCapacity(m);
    b = 0;
    while b < n {
        if keep[b] {
            ref bKind.push(f.bKind[b]);
            ref bValues.push(exactIds(mem.take(f.bValues[b])));
            ref bControls.push(exactIds(mem.take(f.bControls[b])));
            var ss = mem.take(f.bSuccs[b]);
            remapIds(ref ss, nm);
            ref bSuccs.push(exactIds(mem.take(ss)));
            var ps = mem.take(f.bPreds[b]);
            remapIds(ref ps, nm);
            ref bPreds.push(exactIds(mem.take(ps)));
            ref bSwitchVals.push(mem.take(f.bSwitchVals[b]));
            ref bLikely.push(f.bLikely[b]);
            ref bPos.push(f.bPos[b]);
        }
        b += 1;
    }
    f.bKind = bKind;
    f.bValues = bValues;
    f.bControls = bControls;
    f.bSuccs = bSuccs;
    f.bPreds = bPreds;
    f.bSwitchVals = bSwitchVals;
    f.bLikely = bLikely;
    f.bPos = bPos;
    remapIds(ref f.vBlock, nm);
    remapIds(ref f.blocks, nm);
}

// dropSigs drops the call signatures no value names (lowering makes one
// per call, and inlining copies the callee's) and those equal to an
// earlier one, and renumbers the rest in order: a function's calls share a
// few signatures (#513).
fn dropSigs(ref ir.Func f) {
    let n = f.sigs.len();
    if n == 0 { return; }
    var keep = util.bools(n, false);
    for s in f.vSig {
        if s >= 0 { keep[s] = true; }
    }
    var nm = util.ints(n, -1);
    var seen = Map<ir.Sig, int>();
    var sigs = List<ir.Sig>();
    var s = 0;
    while s < n {
        if keep[s] {
            let have = seen.get(f.sigs[s]);
            if have != null {
                nm[s] = have;
            } else {
                nm[s] = sigs.len();
                ref seen.set(f.sigs[s], nm[s]);
                ref sigs.push(mem.take(f.sigs[s]));
            }
        }
        s += 1;
    }
    f.sigs = sigs;
    // every signature named and none equal to another keeps the numbers
    if f.sigs.len() < n { remapIds(ref f.vSig, nm); }
}

fn markKept(ref List<bool> keep, ref List<int> work, int v) {
    if v >= 0 && !keep[v] {
        keep[v] = true;
        ref work.push(v);
    }
}

// exactIds gives xs back in an allocation of exactly its length. Lists
// grown by push keep up to twice the room they hold (at least 4 slots),
// and the tables renumber and renumberBlocks rebuild live to the end of
// the function's compilation, so they are trimmed here; a fresh
// allocation is needed because realloc keeps a small chunk whole when it
// shrinks.
fn exactIds(List<int> xs) : List<int> {
    if xs.capacity() == xs.len() { return xs; }
    var out = List<int>.withCapacity(xs.len());
    for x in xs { ref out.push(x); }
    out
}

// remapIds rewrites the value ids in xs through nm (-1 stays -1).
fn remapIds(ref List<int> xs, view List<int> nm) {
    var i = 0;
    while i < xs.len() {
        if xs[i] >= 0 { xs[i] = nm[xs[i]]; }
        i += 1;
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
