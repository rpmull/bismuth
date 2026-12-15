// statethread: jump threading for state machines.
//
// A state machine is a loop around a switch on a state variable:
//
//     loop { match st { 0 => { ...; st = 7; continue; }, 7 => { ... }, ... } }
//
// which is how bic c2bi writes a C function whose gotos Bismuth has no
// form for, and how lexers and protocol code are written by hand. Every
// transition then goes through the one switch: an indirect jump that
// predicts badly, where the C function jumped straight to its label.
//
// This pass runs before mem2reg, while the state variable is still a stack
// slot, so no SSA value has to be repaired. The dispatch block is a block
// that ends in a switch on what a slot holds on entry and does nothing
// else but load and store slots. A predecessor whose last store to the
// state slot is a constant K gets its edge pointed at a copy of the
// dispatch block that jumps to K's arm; mem2reg and DCE then reduce the
// copy to nothing, and a transition to a known state is a direct jump.
// Transitions to a state computed at run time keep the switch.

import mir.ir;
import mir.analysis;
import mopt.opt;

// the most values a dispatch block may hold (each threaded edge gets a copy)
const MAX_DISPATCH = 12;
// how many single-predecessor blocks back the state's last store is looked for
const MAX_WALK = 8;

// simpleSlot reports whether a is an alloca that is only loaded from and
// stored to directly: only a Store to a changes what it holds.
fn simpleSlot(view ir.Func f, int a, view analysis.UseInfo u) : bool {
    if f.vOp[a] != ir.OP_ALLOCA || u.controlCount(a) > 0 { return false; }
    for w in u.valueUsers(a) {
        let op = f.vOp[w];
        if op == ir.OP_LOAD { continue; }
        if op == ir.OP_STORE && f.vArgs[w][0] == a && f.vArgs[w][1] != a { continue; }
        return false;
    }
    true
}

// dispatchSlot returns the slot whose content on entry to d is what d
// switches on, or -1 when d is not a dispatch block: a switch whose
// values are constants and loads and stores of simple slots, none used
// outside d.
fn dispatchSlot(view ir.Func f, int d, view analysis.UseInfo u) : int {
    if f.bKind[d] != ir.BLOCK_SWITCH || f.bValues[d].len() > MAX_DISPATCH { return -1; }
    // what each slot written in d holds, and the slot each value of d read
    // on entry (a load before any store to its slot, or a copy of one)
    var slots = List<int>();
    var held = List<int>();
    var vals = List<int>();
    var from = List<int>();
    for v in f.bValues[d] {
        for w in u.valueUsers(v) {
            if f.vBlock[w] != d { return -1; }
        }
        for cb in u.controlUsers(v) {
            if cb != d { return -1; }
        }
        let op = f.vOp[v];
        if op == ir.OP_CONST { continue; }
        if op == ir.OP_LOAD {
            let a = f.vArgs[v][0];
            if !simpleSlot(f, a, u) { return -1; }
            let i = slots.indexOf(a) ?? -1;
            if i < 0 {
                ref vals.push(v);
                ref from.push(a);
            } else {
                let j = vals.indexOf(held[i]) ?? -1;
                if j >= 0 && f.vType[held[i]] == f.vType[v] {
                    ref vals.push(v);
                    ref from.push(from[j]);
                }
            }
        } else if op == ir.OP_STORE {
            let a = f.vArgs[v][0];
            if !simpleSlot(f, a, u) { return -1; }
            let i = slots.indexOf(a) ?? -1;
            if i < 0 {
                ref slots.push(a);
                ref held.push(f.vArgs[v][1]);
            } else {
                held[i] = f.vArgs[v][1];
            }
        } else {
            return -1;
        }
    }
    let j = vals.indexOf(f.bControls[d][0]) ?? -1;
    if j < 0 { return -1; }
    // a store to the state slot in d itself would have to be replayed for
    // the walk back from a predecessor: leave such a block alone
    if slots.contains(from[j]) { return -1; }
    from[j]
}

// stateAtEnd returns the constant that slot holds at the end of block p
// (the value stored last), or -1 when it is not a constant or not known:
// the last store is looked for in p, then back through blocks that have
// one predecessor, never through d.
fn stateAtEnd(view ir.Func f, int p0, int slot, int d) : int {
    var p = p0;
    var steps = 0;
    while steps < MAX_WALK {
        var i = f.bValues[p].len() - 1;
        while i >= 0 {
            let v = f.bValues[p][i];
            if f.vOp[v] == ir.OP_STORE && f.vArgs[v][0] == slot {
                let x = f.vArgs[v][1];
                return if f.vOp[x] == ir.OP_CONST { x } else { -1 };
            }
            i -= 1;
        }
        if p == f.entry() || f.bPreds[p].len() != 1 { return -1; }
        p = f.bPreds[p][0];
        if p == d { return -1; }
        steps += 1;
    }
    -1
}

// threadStates points every edge into a dispatch block that comes from a
// block where the state is a known constant at a copy of the dispatch
// block that jumps to that state's arm.
fn threadStates(view opt.Ctx c, ref ir.Func f) : bool {
    var any = false;
    for b in f.blocks {
        if f.bKind[b] == ir.BLOCK_SWITCH && f.bPreds[b].len() >= 2 { any = true; }
    }
    if !any { return false; }
    let u = analysis.users(f);
    var changed = false;
    let bs = f.blocks;
    for d in bs {
        if f.bKind[d] != ir.BLOCK_SWITCH || f.bPreds[d].len() < 2 { continue; }
        let slot = dispatchSlot(f, d, u);
        if slot < 0 { continue; }
        let ct = f.vType[f.bControls[d][0]];
        // case value -> the index of its edge
        var arm = Map<int, int>();
        var i = 0;
        while i < f.bSwitchVals[d].len() {
            let k = ir.normInt(ct, f.bSwitchVals[d][i]);
            if !arm.has(k) { ref arm.set(k, i); }
            i += 1;
        }
        let dvals = f.bValues[d];
        var done = Map<int, bool>();
        let ps = f.bPreds[d];
        for p in ps {
            if p == d || done.has(p) { continue; }
            ref done.set(p, true);
            let kv = stateAtEnd(f, p, slot, d);
            if kv < 0 || f.vType[kv] != ct { continue; }
            let ti = arm.get(f.constInt(kv)) ?? (f.bSuccs[d].len() - 1);
            let t = f.bSuccs[d][ti];
            if t == d { continue; }
            // e: d's values again, then straight to the arm
            let e = ref f.newBlock(ir.BLOCK_PLAIN);
            f.bPos[e] = f.bPos[d];
            var copies = List<int>();
            for v in dvals {
                var args = List<int>();
                for a in f.vArgs[v] {
                    let k = dvals.indexOf(a) ?? -1;
                    ref args.push(if k >= 0 { copies[k] } else { a });
                }
                let nv = ref f.append(e, f.vOp[v], f.vType[v], args);
                ref f.copyValueFields(nv, v);
                ref copies.push(nv);
            }
            var si = 0;
            while si < f.bSuccs[p].len() {
                if f.bSuccs[p][si] == d { ref f.redirectSucc(p, si, e); }
                si += 1;
            }
            // the arm's phis take from e what they take from d (a value
            // that dominates d dominates each of d's predecessors)
            let bi = f.edgePredIndex(d, ti);
            ref f.addEdge(e, t);
            let np = f.numPhis(t);
            var k = 0;
            while k < np {
                let phi = f.bValues[t][k];
                ref f.addArg(phi, f.vArgs[phi][bi]);
                k += 1;
            }
            changed = true;
        }
    }
    changed
}
