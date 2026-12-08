// mwasm.wloop: outlines the hot loops of functions that run once (#780).
//
// V8 compiles wasm with its baseline compiler (Liftoff) first and moves a
// function to optimized code (TurboFan) only at its next call: it cannot
// replace a running frame. A program's main is called once, and its hot
// loops are inlined into it, so in a browser they would run as baseline
// code for the whole run. In a function the call graph calls at most once
// (the entry, and what only it calls, outside loops), the body of each
// outermost loop that holds other loops is moved into a function of its
// own: each iteration of the outer loop is then a call, and V8 tiers that
// function up after a few of them.
//
// The body (the loop's blocks but its header) has one entry, the header's
// edge into it. The values it reads from outside become parameters (a
// constant is copied in instead), and a last parameter points at a buffer
// in the caller's frame: on each edge out of the body (back to the header,
// out of the loop, or a return) the new function stores there the body's
// values used outside it, then returns the edge's number. The caller
// loads them after the call and branches on the number.

import util;
import mir.ir;
import mir.analysis;
import mir.scalarize;

const MAX_INPUTS = 200;

fn outlineLoops(ref ir.Module m) {
    var calls = util.StrMap.new();
    var taken = util.StrMap.new();
    var caller = util.StrMap.new();
    var callBlock = util.StrMap.new();
    for fi, f in m.funcs {
        for b in f.blocks {
            for v in f.bValues[b] {
                let o = f.vOp[v];
                if o == ir.OP_CALL {
                    let n = f.vSym[v];
                    let k = calls.get(n);
                    ref calls.put(n, if k < 0 { 1 } else { k + 1 });
                    ref caller.put(n, fi);
                    ref callBlock.put(n, b);
                } else if o == ir.OP_FUNCADDR {
                    ref taken.put(f.vSym[v], 1);
                }
            }
        }
    }
    var memo = util.ints(m.funcs.len(), -1);
    let nf = m.funcs.len();
    var fi = 0;
    var made = 0;
    while fi < nf {
        // (a region's values cross in 8-byte slots: no vectors)
        if runsOnce(m, fi, calls, taken, caller, callBlock, ref memo, 0) && !scalarize.hasVectors(m.funcs[fi]) {
            var guard = 0;
            while guard < 64 && outlineOne(ref m, fi, made) {
                made += 1;
                guard += 1;
            }
        }
        fi += 1;
    }
}

// runsOnce reports whether function fi runs at most once a program run:
// it is the entry, or has one call site, outside the loops of a caller
// that runs once, and its address is not taken.
fn runsOnce(view ir.Module m, int fi, view util.StrMap calls, view util.StrMap taken, view util.StrMap caller, view util.StrMap callBlock, ref List<int> memo, int depth) : bool {
    if memo[fi] >= 0 { return memo[fi] == 1; }
    let f = m.funcs[fi];
    if f.blocks.len() == 0 || depth > 64 { return false; }
    memo[fi] = 0;
    var r = false;
    if f.name == m.entry {
        r = true;
    } else if taken.get(f.name) < 0 && calls.get(f.name) == 1 {
        let ci = caller.get(f.name);
        if ci >= 0 && ci != fi {
            let cf = m.funcs[ci];
            let dt = analysis.dominators(cf);
            let lf = analysis.loops(cf, dt);
            if lf.loopOf(callBlock.get(f.name)) < 0 { r = runsOnce(m, ci, calls, taken, caller, callBlock, ref memo, depth + 1); }
        }
    }
    memo[fi] = if r { 1 } else { 0 };
    r
}

// outlineOne outlines the body of one outermost loop of function fi that
// holds other loops, and reports whether it did.
fn outlineOne(ref ir.Module m, int fi, int seq) : bool {
    let dt = analysis.dominators(m.funcs[fi]);
    let lf = analysis.loops(m.funcs[fi], dt);
    var l = 0;
    while l < lf.count() {
        if lf.parent[l] < 0 && lf.children[l].len() > 0 && outlineLoop(ref m, fi, dt, lf, l, seq) { return true; }
        l += 1;
    }
    false
}

// Region is the body being outlined: its blocks, the values it reads from
// outside, those used outside it, and its edges out.
struct Region {
    List<bool> inR;
    List<int> blocks;
    int header;
    // the body's blocks the header branches to: a rotated loop's header
    // can test an inner loop's bound too, and so branch into it twice
    List<int> entries;
    List<int> inputs;
    List<int> outputs;
    List<int> outSlot;     // by value id: slot of an output, -1
    List<int> exitFrom;    // exit edges: block, successor index (-1: a return)
    List<int> exitIdx;
}

fn outlineLoop(ref ir.Module m, int fi, view analysis.DomTree dt, view analysis.LoopForest lf, int l, int seq) : bool {
    let h = lf.header[l];
    var r = Region { inR: util.bools(m.funcs[fi].numBlocks(), false), blocks: List<int>(), header: h, entries: List<int>(), inputs: List<int>(), outputs: List<int>(),
        outSlot: util.ints(m.funcs[fi].numValues(), -1), exitFrom: List<int>(), exitIdx: List<int>() };
    if !findRegion(m.funcs[fi], lf, l, ref r) { return false; }
    let name = "{m.funcs[fi].name}$loop{seq}";
    if m.funcIndex(name) >= 0 { return false; }
    buildOutlined(ref m, fi, dt, r, name);
    rewriteCaller(ref m, fi, r, name);
    true
}

// findRegion fills r for loop l: false when the body cannot be outlined
// (more than one way in, an alloca, too many inputs).
fn findRegion(view ir.Func f, view analysis.LoopForest lf, int l, ref Region r) : bool {
    let h = r.header;
    for b in lf.blocks[l] {
        if b == h { continue; }
        r.inR[b] = true;
        ref r.blocks.push(b);
    }
    // the ways in: edges from the header, one to each block
    for b in r.blocks {
        for p in f.bPreds[b] {
            if r.inR[p] { continue; }
            if p != h || r.entries.contains(b) { return false; }
            ref r.entries.push(b);
        }
    }
    if r.entries.len() == 0 || r.entries.len() > 8 { return false; }
    var isIn = util.bools(f.numValues(), false);
    var used = util.bools(f.numValues(), false);
    for b in r.blocks {
        for v in f.bValues[b] {
            let o = f.vOp[v];
            if o == ir.OP_ALLOCA || o == ir.OP_PARAM { return false; }
            for a in f.vArgs[v] { noteInput(f, r, a, ref isIn, ref r.inputs); }
        }
        for c in f.bControls[b] { noteInput(f, r, c, ref isIn, ref r.inputs); }
        var i = 0;
        while i < f.bSuccs[b].len() {
            if !r.inR[f.bSuccs[b][i]] {
                ref r.exitFrom.push(b);
                ref r.exitIdx.push(i);
            }
            i += 1;
        }
        if f.bKind[b] == ir.BLOCK_RET {
            ref r.exitFrom.push(b);
            ref r.exitIdx.push(-1);
        }
    }
    if r.inputs.len() > MAX_INPUTS || r.exitFrom.len() == 0 { return false; }
    // outputs: values of the body used outside it
    for b in f.blocks {
        if r.inR[b] { continue; }
        for v in f.bValues[b] {
            for a in f.vArgs[v] { noteOutput(f, ref r, a, ref used); }
        }
        for c in f.bControls[b] { noteOutput(f, ref r, c, ref used); }
    }
    true
}

fn noteInput(view ir.Func f, view Region r, int a, ref List<bool> isIn, ref List<int> inputs) {
    let ab = f.vBlock[a];
    if ab >= 0 && r.inR[ab] { return; }
    if isIn[a] || copiedIn(f, a) { return; }
    isIn[a] = true;
    ref inputs.push(a);
}

fn noteOutput(view ir.Func f, ref Region r, int a, ref List<bool> used) {
    let ab = f.vBlock[a];
    if ab < 0 || !r.inR[ab] || used[a] { return; }
    used[a] = true;
    r.outSlot[a] = r.outputs.len();
    ref r.outputs.push(a);
}

// copiedIn: a value the outlined function makes for itself.
fn copiedIn(view ir.Func f, int a) : bool {
    let o = f.vOp[a];
    o == ir.OP_CONST || o == ir.OP_UNDEF || o == ir.OP_GLOBALADDR || o == ir.OP_FUNCADDR
}

fn copyFields(view ir.Func src, int v, ref ir.Func dst, int w) {
    dst.vAuxInt[w] = src.vAuxInt[v];
    dst.vAuxFloat[w] = src.vAuxFloat[v];
    dst.vAux2[w] = src.vAux2[v];
    dst.vSym[w] = src.vSym[v];
    dst.vPos[w] = src.vPos[v];
}

// buildOutlined makes function name from region r of function fi.
fn buildOutlined(ref ir.Module m, int fi, view analysis.DomTree dt, view Region r, str name) {
    var ps = List<int>();
    for a in r.inputs { ref ps.push(m.funcs[fi].vType[a]); }
    if r.entries.len() > 1 { ref ps.push(ir.I32); }
    ref ps.push(ir.PTR);
    let ni = ref m.newFunc(name, ps, ir.I32);
    var f = mem.take(m.funcs[fi]);
    var g = mem.take(m.funcs[ni]);
    g.noInline = true;
    g.pos = f.pos;
    let gEntry = g.entry();
    let outPtr = g.paramValues[g.paramValues.len() - 1];
    var vm = util.ints(f.numValues(), -1);
    var bm = util.ints(f.numBlocks(), -1);
    for i, a in r.inputs { vm[a] = g.paramValues[i]; }
    for b in r.blocks { bm[b] = ref g.newBlock(f.bKind[b]); }
    var sigMap = util.IntMap.new();
    // values: made first, their arguments set once every value has an id
    for b in r.blocks {
        for v in f.bValues[b] {
            let w = ref g.append0(bm[b], f.vOp[v], f.vType[v]);
            copyFields(f, v, ref g, w);
            if f.vSig[v] >= 0 {
                var s = sigMap.get(f.vSig[v]);
                if s < 0 {
                    s = ref g.addSig(f.sigs[f.vSig[v]]);
                    ref sigMap.put(f.vSig[v], s);
                }
                g.vSig[w] = s;
            }
            vm[v] = w;
        }
    }
    for b in r.blocks {
        for v in f.bValues[b] {
            for a in f.vArgs[v] { ref g.addArg(vm[v], mapIn(f, ref g, gEntry, ref vm, a)); }
        }
    }
    // the entry block jumps to the body's entry, or picks one by the
    // selector parameter (each lists it among its preds below, where the
    // header was)
    for e in r.entries { ref g.bSuccs[gEntry].push(bm[e]); }
    if r.entries.len() > 1 {
        g.bKind[gEntry] = ir.BLOCK_SWITCH;
        var k = 0;
        while k < r.entries.len() - 1 {
            ref g.bSwitchVals[gEntry].push(k);
            k += 1;
        }
        ref g.setControl(gEntry, g.paramValues[g.paramValues.len() - 2]);
    }
    for b in r.blocks {
        let nb = bm[b];
        for p in f.bPreds[b] {
            ref g.bPreds[nb].push(if r.inR[p] { bm[p] } else { gEntry });
        }
        for x in f.bSwitchVals[b] { ref g.bSwitchVals[nb].push(x); }
        g.bLikely[nb] = f.bLikely[b];
        g.bPos[nb] = f.bPos[b];
        if f.bKind[b] != ir.BLOCK_RET {
            for c in f.bControls[b] { ref g.bControls[nb].push(mapIn(f, ref g, gEntry, ref vm, c)); }
        }
    }
    // each edge out returns its number, from a block of its own (a return
    // from its own block, its value stored past the outputs)
    var exitBlock = util.IntMap.new();
    for k, b in r.exitFrom {
        let i = r.exitIdx[k];
        let nb = bm[b];
        var tail = nb;
        if i >= 0 {
            tail = ref g.newBlock(ir.BLOCK_RET);
            g.bPos[tail] = f.bPos[b];
            ref g.bPreds[tail].push(nb);
            ref exitBlock.put(b * 65536 + i, tail);
            for o in r.outputs {
                if dt.dominates(f.vBlock[o], b) {
                    let p = slotPtr(ref g, tail, outPtr, r.outSlot[o]);
                    ref g.append2(tail, ir.OP_STORE, ir.VOID, p, vm[o]);
                }
            }
        } else {
            let rv = f.control(b);
            if rv >= 0 {
                let p = slotPtr(ref g, tail, outPtr, r.outputs.len());
                ref g.append2(tail, ir.OP_STORE, ir.VOID, p, mapIn(f, ref g, gEntry, ref vm, rv));
            }
        }
        let code = ref g.append0(tail, ir.OP_CONST, ir.I32);
        g.vAuxInt[code] = k;
        ref g.bControls[tail].clear();
        ref g.bControls[tail].push(code);
    }
    for b in r.blocks {
        let nb = bm[b];
        ref g.bSuccs[nb].clear();
        var i = 0;
        while i < f.bSuccs[b].len() {
            let s = f.bSuccs[b][i];
            ref g.bSuccs[nb].push(if r.inR[s] { bm[s] } else { exitBlock.get(b * 65536 + i) });
            i += 1;
        }
    }
    ref g.computeUses();
    m.funcs[ni] = mem.take(g);
    m.funcs[fi] = mem.take(f);
}

// mapIn is the value of the outlined function standing for a: its copy,
// a parameter, or a constant made in its entry block.
fn mapIn(view ir.Func f, ref ir.Func g, int gEntry, ref List<int> vm, int a) : int {
    if vm[a] >= 0 { return vm[a]; }
    let w = ref g.append0(gEntry, f.vOp[a], f.vType[a]);
    copyFields(f, a, ref g, w);
    vm[a] = w;
    w
}

fn slotPtr(ref ir.Func g, int b, int base, int slot) : int {
    if slot == 0 { return base; }
    let off = ref g.append0(b, ir.OP_CONST, ir.I64);
    g.vAuxInt[off] = slot * 8;
    ref g.append2(b, ir.OP_PTRADD, ir.PTR, base, off)
}

// rewriteCaller replaces region r of function fi by a call of name and a
// branch on what it returns.
fn rewriteCaller(ref ir.Module m, int fi, view Region r, str name) {
    var f = mem.take(m.funcs[fi]);
    let entry = f.entry();
    // the buffer for the outputs (and a return's value)
    let buf = ref f.newValue0(ir.OP_ALLOCA, ir.PTR);
    f.vAuxInt[buf] = (r.outputs.len() + 1) * 8;
    f.vAux2[buf] = 8;
    var at = 0;
    while at < f.bValues[entry].len() && f.vOp[f.bValues[entry][at]] == ir.OP_PARAM { at += 1; }
    ref f.insertAt(entry, at, buf);
    // the call block
    let c = ref f.newBlock(ir.BLOCK_PLAIN);
    g_pos(ref f, c, r.entries[0]);
    // with several ways in, a block per way passes its number to the call
    var sel = -1;
    if r.entries.len() > 1 {
        sel = ref f.append0(c, ir.OP_PHI, ir.I32);
        for k, e in r.entries {
            let sb = ref f.newBlock(ir.BLOCK_PLAIN);
            let kv = ref f.append0(sb, ir.OP_CONST, ir.I32);
            f.vAuxInt[kv] = k;
            ref f.addArg(sel, kv);
            ref f.addEdge(sb, c);
            var i = 0;
            while i < f.bSuccs[r.header].len() {
                if f.bSuccs[r.header][i] == e { f.bSuccs[r.header][i] = sb; }
                i += 1;
            }
            ref f.bPreds[sb].push(r.header);
        }
    } else {
        var i = 0;
        while i < f.bSuccs[r.header].len() {
            if f.bSuccs[r.header][i] == r.entries[0] { f.bSuccs[r.header][i] = c; }
            i += 1;
        }
        ref f.bPreds[c].push(r.header);
    }
    var args = List<int>();
    for a in r.inputs { ref args.push(a); }
    if sel >= 0 { ref args.push(sel); }
    ref args.push(buf);
    let call = ref f.append(c, ir.OP_CALL, ir.I32, args);
    f.vSym[call] = name;
    var ps = List<int>();
    for a in r.inputs { ref ps.push(f.vType[a]); }
    if sel >= 0 { ref ps.push(ir.I32); }
    ref ps.push(ir.PTR);
    f.vSig[call] = ref f.addSig(ir.newSig(ps, ir.I32));
    // loads of the outputs, which replace their uses outside the body
    var repl = util.ints(f.numValues(), -1);
    for o in r.outputs {
        let p = slotOf(ref f, c, buf, r.outSlot[o]);
        let ld = ref f.append1(c, ir.OP_LOAD, f.vType[o], p);
        repl[o] = ld;
    }
    // one block per edge out, which the call's result picks
    let n = r.exitFrom.len();
    var predAt = List<int>();
    for k, b in r.exitFrom {
        ref predAt.push(if r.exitIdx[k] >= 0 { f.edgePredIndex(b, r.exitIdx[k]) } else { -1 });
    }
    var tramps = List<int>();
    for k, b in r.exitFrom {
        let i2 = r.exitIdx[k];
        if i2 < 0 {
            let t = ref f.newBlock(ir.BLOCK_RET);
            let rv = f.control(b);
            if rv >= 0 {
                let p = slotOf(ref f, t, buf, r.outputs.len());
                let ld = ref f.append1(t, ir.OP_LOAD, f.vType[rv], p);
                ref f.setControl(t, ld);
            }
            ref tramps.push(t);
            continue;
        }
        let s = f.bSuccs[b][i2];
        let t = ref f.newBlock(ir.BLOCK_PLAIN);
        // the successor's pred b (this edge) becomes t
        f.bPreds[s][predAt[k]] = t;
        ref f.bSuccs[t].push(s);
        ref tramps.push(t);
    }
    for t in tramps {
        ref f.bSuccs[c].push(t);
        ref f.bPreds[t].push(c);
    }
    if n > 1 {
        f.bKind[c] = ir.BLOCK_SWITCH;
        var k = 0;
        while k < n - 1 {
            ref f.bSwitchVals[c].push(k);
            k += 1;
        }
        ref f.setControl(c, call);
    }
    // the body goes; its values used outside read the loads
    for b in r.blocks {
        for v in f.bValues[b] {
            ref f.resetArgs(v);
            f.vBlock[v] = -1;
        }
        ref f.bValues[b].clear();
        ref f.setControl(b, -1);
        ref f.bSuccs[b].clear();
        ref f.bPreds[b].clear();
    }
    var keep = List<int>();
    for b in f.blocks {
        if b >= r.inR.len() || !r.inR[b] { ref keep.push(b); }
    }
    f.blocks = keep;
    for b in f.blocks {
        for v in f.bValues[b] {
            var j = 0;
            while j < f.vArgs[v].len() {
                let a = f.vArgs[v][j];
                if a < repl.len() && repl[a] >= 0 { f.vArgs[v][j] = repl[a]; }
                j += 1;
            }
        }
        var j = 0;
        while j < f.bControls[b].len() {
            let a = f.bControls[b][j];
            if a < repl.len() && repl[a] >= 0 { f.bControls[b][j] = repl[a]; }
            j += 1;
        }
    }
    ref f.computeUses();
    m.funcs[fi] = mem.take(f);
}

fn g_pos(ref ir.Func f, int c, int like) { f.bPos[c] = f.bPos[like]; }

fn slotOf(ref ir.Func f, int b, int base, int slot) : int {
    if slot == 0 { return base; }
    let off = ref f.append0(b, ir.OP_CONST, ir.I64);
    f.vAuxInt[off] = slot * 8;
    ref f.append2(b, ir.OP_PTRADD, ir.PTR, base, off)
}
