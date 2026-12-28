// debugvars: variable locations for debug information (a port of
// compiler/backend/debugvars.go).
//
// Lowering records each source variable (the Func's dv* lists) and, as
// mem2reg promotes it, the SSA values it is assigned (dbgVar/dbgVal).
// After instruction selection, trackVars finds the virtual register of
// each such value and the instructions that define it. The register
// allocator then says where each register lives: a physical register, or
// a spill slot of its own. From that a forward dataflow over the final
// machine code gives, at each instruction, which value each variable holds
// and whether its home still has it (a register is lost when another
// instruction writes it). The emitter walks the same instructions, opening
// and closing location ranges where that changes. Variables that stay in a
// stack slot are found there for the whole function.
//
// Go's maps keyed by *inst are keyed by instruction id; those keyed by
// *mblock by block handle. Debugger type sizes come from typeSize (by the
// variable's type id; a variable with a type id outside it counts as 8
// bytes, like Go's nil type).

import util;
import mir.ir;
import mir.eval;
import mx86.asm;
import mdbg.dbg;
import mbe.mir;
import mbe.isel;
import mbe.debug;

const TOP = -2;

struct Tracker {
    bool on;
    // variables: their stack slot (-1 for none)
    List<int> varSlot;
    // values: variable index, IR value, register (NOREG for a constant),
    // constant bits, and after allocation whether its home is known, its
    // location and the physical register holding it (NOREG for a stack
    // slot or constant)
    List<int> valVar;
    List<int> valVal;
    List<int> valReg;
    List<bool> valKonst;
    List<int> valBits;
    List<bool> valOk;
    List<dbg.Loc> valLoc;
    List<int> valPreg;
    // before allocation: the values whose definition an instruction
    // completes, and each block's instructions
    util.IntMap defAfterIdx;
    List<List<int>> defAfter;
    List<List<int>> preOrder;
    List<List<int>> phiAt;
    List<int> initial;
    // allocation results
    List<int> colors;
    // after allocation: the stack pointer and slot offsets (Go's t.mf)
    bool resolved;
    int sp;
    List<int> slotOff;
    util.IntMap beforeIdx;
    List<List<int>> before;
    List<List<int>> atEnd;
    List<List<int>> blockIn;
    // emission
    List<int> cur;
    List<bool> openOn;
    List<int> openStart;
    List<int> openVal;
    List<List<int>> rStart;
    List<List<int>> rEnd;
    List<List<int>> rVal;
    int here;
    bool hasPrev;
    mir.Inst prev;
}

fn noTracker() : Tracker {
    Tracker {
        on: false, varSlot: List<int>(), valVar: List<int>(), valVal: List<int>(), valReg: List<int>(), valKonst: List<bool>(), valBits: List<int>(),
        valOk: List<bool>(), valLoc: List<dbg.Loc>(), valPreg: List<int>(), defAfterIdx: util.IntMap.new(), defAfter: List<List<int>>(),
        preOrder: List<List<int>>(), phiAt: List<List<int>>(), initial: List<int>(), colors: List<int>(), resolved: false, sp: 0, slotOff: List<int>(),
        beforeIdx: util.IntMap.new(), before: List<List<int>>(), atEnd: List<List<int>>(), blockIn: List<List<int>>(), cur: List<int>(),
        openOn: List<bool>(), openStart: List<int>(), openVal: List<int>(), rStart: List<List<int>>(), rEnd: List<List<int>>(), rVal: List<List<int>>(),
        here: -1, hasPrev: false, prev: mir.mk0(mir.M_UD2, 0),
    }
}

fn emptyLists(int n) : List<List<int>> {
    var out = List<List<int>>.withCapacity(n);
    var i = 0;
    while i < n {
        ref out.push(List<int>());
        i += 1;
    }
    out
}

fn noLoc() : dbg.Loc { dbg.Loc { lo: 0, hi: 0, kind: dbg.LOC_REG, reg: 0, off: 0, konst: 0, size: 0 } }

fn addDefAfter(ref Tracker t, int id, view List<int> xs) {
    var k = t.defAfterIdx.get(id);
    if k < 0 {
        k = t.defAfter.len();
        ref t.defAfterIdx.put(id, k);
        ref t.defAfter.push(List<int>());
    }
    for x in xs { ref t.defAfter[k].push(x); }
}

fn defAfterOf(view Tracker t, int id) : List<int> {
    let k = t.defAfterIdx.get(id);
    if k < 0 { return List<int>(); }
    t.defAfter[k]
}

fn beforeOf(view Tracker t, int id) : List<int> {
    let k = t.beforeIdx.get(id);
    if k < 0 { return List<int>(); }
    t.before[k]
}

// trackVars prepares variable tracking for fb's function (off when it has
// no variables). It runs after instruction selection, before allocation.
fn trackVars(view isel.FB fb, view ir.Func f) : Tracker {
    var t = noTracker();
    let nvars = f.dvName.len();
    if nvars == 0 { return t; }
    t.on = true;
    var i = 0;
    while i < nvars {
        var slot = -1;
        let s = f.dvSlot[i];
        if s >= 0 && f.vBlock[s] >= 0 && s < fb.allocas.len() && fb.allocas[s] >= 0 { slot = fb.allocas[s]; }
        ref t.varSlot.push(slot);
        ref t.initial.push(-1);
        i += 1;
    }
    let nb = fb.mf.bl.len();
    t.preOrder = emptyLists(nb);
    t.phiAt = emptyLists(nb);
    var byRegIdx = util.IntMap.new();
    var byReg = List<List<int>>();
    var k = 0;
    while k < f.dbgVar.len() {
        let dv = f.dbgVar[k];
        let v = f.dbgVal[k];
        k += 1;
        if v < 0 || (f.vBlock[v] < 0 && f.vOp[v] != ir.OP_CONST) || dv >= nvars || f.vOp[v] == ir.OP_UNDEF { continue; }
        let vi = t.valVar.len();
        if f.vOp[v] == ir.OP_CONST {
            pushVal(ref t, dv, v, mir.NOREG, true, eval.constBits(f, v));
            if t.initial[dv] < 0 { t.initial[dv] = vi; }
        } else if v < fb.vregOf.len() && fb.vregOf[v] != mir.NOREG {
            let r = fb.vregOf[v];
            pushVal(ref t, dv, v, r, false, 0);
            var bk = byRegIdx.get(r);
            if bk < 0 {
                bk = byReg.len();
                ref byRegIdx.put(r, bk);
                ref byReg.push(List<int>());
            }
            ref byReg[bk].push(vi);
            if f.vOp[v] == ir.OP_PHI && f.vBlock[v] >= 0 && fb.mblk[f.vBlock[v]] >= 0 { ref t.phiAt[fb.mblk[f.vBlock[v]]].push(vi); }
        }
    }
    for h in fb.mf.blocks {
        for ins in fb.mf.bl[h].insts {
            ref t.preOrder[h].push(ins.id);
            let refs = mir.regRefs(ins);
            var j = 0;
            while j < refs.len() {
                if refs[j + 1] & mir.ROLE_DEF != 0 {
                    let bk = byRegIdx.get(mir.getReg(ins, refs[j]));
                    if bk >= 0 { addDefAfter(ref t, ins.id, byReg[bk]); } else { addDefAfter(ref t, ins.id, List<int>()); }
                }
                j += 2;
            }
        }
    }
    t
}

fn pushVal(ref Tracker t, int v, int val, int r, bool konst, int bits) {
    ref t.valVar.push(v);
    ref t.valVal.push(val);
    ref t.valReg.push(r);
    ref t.valKonst.push(konst);
    ref t.valBits.push(bits);
    ref t.valOk.push(false);
    ref t.valLoc.push(noLoc());
    ref t.valPreg.push(mir.NOREG);
}

// resolve computes the homes of the values once registers are assigned,
// moves each definition event onto the next instruction that survived
// allocation, and runs the dataflow (Go's resolve, called from
// prologueDone).
fn resolve(ref Tracker t, view mir.MFunc mf, view ir.Func f, view List<int> typeSize) {
    t.resolved = true;
    t.sp = mf.sp;
    t.slotOff = mf.slotOff;
    if mf.dynStack {
        t.sp = mf.dynBase;
        for k in 0..t.slotOff.len() { t.slotOff[k] += mf.dynOff; }
    }
    let sp = t.sp;
    var i = 0;
    while i < t.valVar.len() {
        let v = t.valVar[i];
        t.valPreg[i] = mir.NOREG;
        var size = 8;
        let ty = f.dvType[v];
        if ty >= 0 && ty < typeSize.len() && typeSize[ty] > 0 && typeSize[ty] <= 8 { size = typeSize[ty]; }
        let isRef = f.dvRef[v];
        if t.valKonst[i] {
            t.valOk[i] = !isRef;
            var l = noLoc();
            l.kind = dbg.LOC_CONST;
            l.konst = t.valBits[i];
            l.size = size;
            t.valLoc[i] = l;
        } else {
            let r = t.valReg[i];
            let slot = mf.spill.get(r);
            if slot >= 0 {
                t.valOk[i] = true;
                var l = noLoc();
                l.kind = dbg.LOC_MEM;
                l.reg = sp;
                l.off = t.slotOff[slot];
                if isRef { l.kind = dbg.LOC_DEREF; }
                t.valLoc[i] = l;
            } else if r < t.colors.len() && t.colors[r] >= 0 {
                t.valOk[i] = true;
                t.valPreg[i] = t.colors[r];
                var l = noLoc();
                l.kind = dbg.LOC_REG;
                l.reg = t.colors[r];
                if isRef { l.kind = dbg.LOC_MEM; }
                t.valLoc[i] = l;
            }
        }
        i += 1;
    }
    // definition events: before the next surviving instruction
    let nb = mf.bl.len();
    t.beforeIdx = util.IntMap.new();
    t.before = List<List<int>>();
    t.atEnd = emptyLists(nb);
    for h in mf.blocks {
        var kept = util.IntMap.new();
        for ins in mf.bl[h].insts { ref kept.put(ins.id, 1); }
        var pending = List<int>();
        for id in t.preOrder[h] {
            if kept.get(id) >= 0 {
                if pending.len() > 0 {
                    ref t.beforeIdx.put(id, t.before.len());
                    ref t.before.push(pending);
                }
                pending = List<int>();
            }
            for x in defAfterOf(t, id) { ref pending.push(x); }
        }
        t.atEnd[h] = pending;
    }
    t.preOrder = List<List<int>>();
    t.defAfter = List<List<int>>();
    t.defAfterIdx = util.IntMap.new();
    // dataflow: the value each variable holds at block entry
    let n = t.varSlot.len();
    t.blockIn = emptyLists(nb);
    var out = emptyLists(nb);
    var hasOut = util.bools(nb, false);
    for h in mf.blocks { t.blockIn[h] = util.ints(n, TOP); }
    var k = 0;
    while k < n {
        t.blockIn[mf.blocks[0]][k] = t.initial[k];
        k += 1;
    }
    var changed = true;
    var rounds = 0;
    while changed && rounds < 50 {
        changed = false;
        var bi = 0;
        while bi < mf.blocks.len() {
            let h = mf.blocks[bi];
            if bi > 0 {
                var v = 0;
                while v < n {
                    var m = TOP;
                    for p in mf.bl[h].preds {
                        if !hasOut[p] || out[p][v] == TOP { continue; }
                        if m == TOP { m = out[p][v]; } else if m != out[p][v] { m = -1; }
                    }
                    t.blockIn[h][v] = m;
                    v += 1;
                }
                for x in t.phiAt[h] {
                    if t.valOk[x] { t.blockIn[h][t.valVar[x]] = x; }
                }
            }
            var st = t.blockIn[h];
            for x in mf.bl[h].insts {
                apply(t, ref st, beforeOf(t, x.id));
                kill(t, ref st, x);
            }
            apply(t, ref st, t.atEnd[h]);
            let tr = mir.termRefs(mf.bl[h].term);
            var j = 0;
            while j < tr.len() {
                if tr[j + 1] & mir.ROLE_DEF != 0 { killReg(t, ref st, mir.getTermReg(mf.bl[h].term, tr[j])); }
                j += 2;
            }
            if !hasOut[h] || !eqState(out[h], st) {
                out[h] = st;
                hasOut[h] = true;
                changed = true;
            }
            bi += 1;
        }
        rounds += 1;
    }
    t.cur = util.ints(n, -1);
    t.openOn = util.bools(n, false);
    t.openStart = util.ints(n, 0);
    t.openVal = util.ints(n, 0);
    t.rStart = emptyLists(n);
    t.rEnd = emptyLists(n);
    t.rVal = emptyLists(n);
}

fn eqState(view List<int> a, view List<int> b) : bool {
    var i = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    true
}

fn apply(view Tracker t, ref List<int> st, view List<int> ev) {
    for i in ev {
        if t.valOk[i] { st[t.valVar[i]] = i; } else { st[t.valVar[i]] = -1; }
    }
}

// kill drops the values whose register x overwrites.
fn kill(view Tracker t, ref List<int> st, view mir.Inst x) {
    let refs = mir.regRefs(x);
    var j = 0;
    while j < refs.len() {
        if refs[j + 1] & mir.ROLE_DEF != 0 { killReg(t, ref st, mir.getReg(x, refs[j])); }
        j += 2;
    }
}

fn killReg(view Tracker t, ref List<int> st, int r) {
    var v = 0;
    while v < st.len() {
        let i = st[v];
        if i >= 0 && t.valPreg[i] == r { st[v] = -1; }
        v += 1;
    }
}

// Emission hooks (all do nothing without debug information).

// prologueDone is called once the frame is laid out and the prologue
// emitted: variable homes in stack slots are known from here.
fn prologueDone(ref debug.FnDebug d, view mir.MFunc mf, view ir.Func f) {
    if d.on && d.vars.on { resolve(ref d.vars, mf, f, d.typeSize); }
}

fn block(ref debug.FnDebug d, ref asm.Asm a, int h) {
    let pos = a.buf.len();
    blockAt(ref d, ref a.labels, pos, h);
}

fn inst(ref debug.FnDebug d, ref asm.Asm a, view mir.Inst x) {
    let pos = a.buf.len();
    instAt(ref d, ref a.labels, pos, x);
}

fn endBlock(ref debug.FnDebug d, ref asm.Asm a, int h) {
    let pos = a.buf.len();
    endBlockAt(ref d, ref a.labels, pos, h);
}

// The *At hooks take the emitting assembler's label table and code
// position (see debug.bi).

fn blockAt(ref debug.FnDebug d, ref List<int> labels, int pos, int h) {
    if !d.on || !d.vars.on { return; }
    d.vars.here = -1;
    var st = d.vars.blockIn[h];
    var i = 0;
    while i < st.len() {
        if st[i] < 0 { st[i] = -1; }
        i += 1;
    }
    set(ref d.vars, ref labels, pos, st);
}

fn instAt(ref debug.FnDebug d, ref List<int> labels, int pos, view mir.Inst x) {
    if !d.on || !d.vars.on { return; }
    d.vars.here = -1;
    var st = d.vars.cur;
    if d.vars.hasPrev { kill(d.vars, ref st, d.vars.prev); }
    apply(d.vars, ref st, beforeOf(d.vars, x.id));
    set(ref d.vars, ref labels, pos, st);
    d.vars.prev = x;
    d.vars.hasPrev = true;
}

fn endBlockAt(ref debug.FnDebug d, ref List<int> labels, int pos, int h) {
    if !d.on || !d.vars.on { return; }
    d.vars.here = -1;
    var st = d.vars.cur;
    if d.vars.hasPrev { kill(d.vars, ref st, d.vars.prev); }
    apply(d.vars, ref st, d.vars.atEnd[h]);
    set(ref d.vars, ref labels, pos, st);
    d.vars.hasPrev = false;
}

// set moves to state st at the current code position.
fn set(ref Tracker t, ref List<int> labels, int pos, view List<int> st) {
    var v = 0;
    while v < st.len() {
        let i = st[v];
        if t.cur[v] == i {
            v += 1;
            continue;
        }
        if t.openOn[v] {
            let l = label(ref t, ref labels, pos);
            ref t.rStart[v].push(t.openStart[v]);
            ref t.rEnd[v].push(l);
            ref t.rVal[v].push(t.openVal[v]);
            t.openOn[v] = false;
        }
        if i >= 0 {
            let l = label(ref t, ref labels, pos);
            t.openOn[v] = true;
            t.openStart[v] = l;
            t.openVal[v] = i;
        }
        t.cur[v] = i;
        v += 1;
    }
}

fn label(ref Tracker t, ref List<int> labels, int pos) : int {
    if t.here < 0 { t.here = debug.markAt(ref labels, pos); }
    t.here
}

// end closes the ranges still open at the end of the function's code.
fn end(ref Tracker t, int endLabel) {
    var v = 0;
    while v < t.openOn.len() {
        if t.openOn[v] {
            ref t.rStart[v].push(t.openStart[v]);
            ref t.rEnd[v].push(endLabel);
            ref t.rVal[v].push(t.openVal[v]);
            t.openOn[v] = false;
        }
        v += 1;
    }
}

fn sameLoc(view dbg.Loc a, view dbg.Loc b) : bool {
    a.kind == b.kind && a.reg == b.reg && a.off == b.off && a.konst == b.konst && a.size == b.size
}

// finish returns the variables with their locations over code offsets;
// files maps the variables' position files (Go's file callback).
fn finish(view Tracker t, view List<int> labels, view ir.Func f, ref dbg.Info info, ref util.IntMap fileIdx, view ir.Module m) : List<dbg.Var> {
    var out = List<dbg.Var>();
    var v = 0;
    while v < t.varSlot.len() {
        let p = f.dvPos[v];
        var x = dbg.Var { name: f.dvName[v], typ: f.dvType[v], file: debug.dfile(ref info, ref fileIdx, m, ir.posFile(p)), line: ir.posLine(p), param: f.dvParam[v], locs: List<dbg.Loc>() };
        if t.varSlot[v] >= 0 {
            var l = noLoc();
            l.kind = dbg.LOC_MEM;
            l.reg = t.sp;
            l.off = t.slotOff[t.varSlot[v]];
            ref x.locs.push(l);
            ref out.push(x);
            v += 1;
            continue;
        }
        var r = 0;
        while r < t.rStart[v].len() {
            let lo = labels[t.rStart[v][r]];
            let hi = labels[t.rEnd[v][r]];
            if eval.ule(hi, lo) {
                r += 1;
                continue;
            }
            var l = t.valLoc[t.rVal[v][r]];
            l.lo = lo;
            l.hi = hi;
            let n = x.locs.len();
            if n > 0 && x.locs[n - 1].hi == lo && sameLoc(x.locs[n - 1], l) {
                x.locs[n - 1].hi = hi;
                r += 1;
                continue;
            }
            ref x.locs.push(l);
            r += 1;
        }
        ref out.push(x);
        v += 1;
    }
    out
}
