// dispatch: one indirect jump for each arm of an interpreter's switch.
//
// `loop { switch (*pc++) { ... } }` has one jump through the table, which
// every arm goes back to. A processor predicts an indirect jump from where
// it is (and from the jumps before it), so one place says little, and each
// arm pays for the way back too. C interpreters use computed gotos to give
// every arm a jump of its own; this pass does it for a switch: a block
// that jumps to the switch, directly or through a few blocks that only
// move registers, gets a copy of them. All copies use one table.
//
// It runs after register allocation (as GCC's duplicate_computed_gotos
// does): with every arm a predecessor of every other, the flow graph would
// have the square of their number in edges.

import util;
import mbe.mir;

// the cases a switch needs, the most instructions its block may have, and
// the most one copy may have with the blocks on the way
const MIN_CASES = 32;
const MAX_HEAD = 8;
const MAX_COPY = 12;

// duplicate gives the blocks that jump to a large switch copies of it.
fn duplicate(ref mir.MFunc mf) {
    var heads = List<int>();
    for h in mf.blocks {
        let b = mf.bl[h];
        if b.term.kind == mir.T_SWITCH && b.term.vals.len() >= MIN_CASES && b.insts.len() <= MAX_HEAD && plain(b.insts) { ref heads.push(h); }
    }
    if heads.len() == 0 { return; }
    for d in heads {
        var from = List<int>();
        for h in mf.blocks {
            if h != d && way(mf, h, d).len() > 0 { ref from.push(h); }
        }
        if from.len() < 3 { continue; }
        mf.bl[d].term.table = d;
        // every copy is made before a block changes: one on the way to the
        // switch gets its own copy too
        var adds = List<List<mir.Inst>>();
        for h in from {
            var add = List<mir.Inst>();
            for w in way(mf, h, d) {
                for ins in mf.bl[w].insts {
                    var c = ins;
                    c.id = ref mf.newInstId();
                    ref add.push(c);
                }
            }
            ref adds.push(add);
        }
        for i, h in from {
            for ins in adds[i] { ref mf.bl[h].insts.push(ins); }
            mf.bl[h].term = mf.bl[d].term;
        }
    }
    dropUnreachable(ref mf);
}

// way lists the blocks from the jump that ends h to the switch block d, d
// included; it is empty when h doesn't get there by jumps alone, or not in
// few enough instructions.
fn way(view mir.MFunc mf, int h, int d) : List<int> {
    var out = List<int>();
    var n = 0;
    var b = h;
    while out.len() < 6 && mf.bl[b].term.kind == mir.T_JMP {
        b = mf.bl[b].term.succs[0];
        n += mf.bl[b].insts.len();
        if n > MAX_COPY || !plain(mf.bl[b].insts) { break; }
        ref out.push(b);
        if b == d { return out; }
    }
    ref out.clear();
    out
}

// plain reports whether insts may stand in two places: a call has a label
// (its unwinding entry) and stays in one.
fn plain(view List<mir.Inst> insts) : bool {
    for ins in insts {
        if ins.op == mir.M_CALL || ins.callLabel != 0 { return false; }
    }
    true
}

fn dropUnreachable(ref mir.MFunc mf) {
    var seen = util.bools(mf.bl.len(), false);
    var stack = List<int>();
    ref stack.push(mf.blocks[0]);
    while true {
        let h = (ref stack.pop()) ?? -1;
        if h < 0 { break; }
        if seen[h] { continue; }
        seen[h] = true;
        for s in mf.bl[h].term.succs {
            if !seen[s] { ref stack.push(s); }
        }
    }
    var keep = List<int>();
    for h in mf.blocks {
        if seen[h] { ref keep.push(h); }
    }
    mf.blocks = keep;
}
