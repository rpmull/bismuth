// mwasm.wptr: pointers loaded from memory keep all 64 bits until used
// as addresses.
//
// A pointer takes 8 bytes in memory on every target, and the optimizer
// copies an enum by loading and storing its fields: a union's 8-byte
// slot is typed by one variant (a List's data pointer) while another
// variant keeps a u64 there. Native code moves all 8 bytes either way;
// on wasm32 a ptr is an i32, so a load of the slot as ptr, stored back,
// lost its upper 4 bytes (x509 verification failed: a P-256 key's
// coordinate lost bits 32-51 in the copy). widen retypes those loads as
// i64, and the phis and selects they flow into, and puts an i64-to-ptr
// Bitcast (i32.wrap) in front of each use that needs an address.

import mir.ir;

// copyUse reports whether u's operand i keeps a widened value whole: a
// store's value, a bitcast, a phi or select (which become i64 too).
fn copyUse(view ir.Func f, int u, int i) : bool {
    let o = f.vOp[u];
    if o == ir.OP_STORE { return i == 1; }
    if o == ir.OP_BITCAST { return f.vType[u] != ir.PTR; }
    if o == ir.OP_PHI || o == ir.OP_COPY { return true; }
    if o == ir.OP_SELECT { return i > 0; }
    false
}

fn widen(ref ir.Func f) {
    let nv = f.numValues();
    // users of each value
    var users = List<List<int>>.withCapacity(nv);
    for i in 0..nv { ref users.push(List<int>()); }
    for b in f.blocks {
        for v in f.bValues[b] {
            for a in f.vArgs[v] { ref users[a].push(v); }
        }
    }
    var wide = List<bool>.withCapacity(nv);
    for i in 0..nv { ref wide.push(false); }
    var any = false;
    // ptr loads that some use copies
    for b in f.blocks {
        for v in f.bValues[b] {
            if f.vOp[v] != ir.OP_LOAD || f.vType[v] != ir.PTR { continue; }
            var copied = false;
            for u in users[v] {
                for i, a in f.vArgs[u] {
                    if a == v && copyUse(f, u, i) { copied = true; }
                }
            }
            if copied {
                wide[v] = true;
                any = true;
            }
        }
    }
    if !any { return; }
    // phis, selects and copies of ptr type that merge a widened value
    var changed = true;
    while changed {
        changed = false;
        for b in f.blocks {
            for v in f.bValues[b] {
                if wide[v] || f.vType[v] != ir.PTR { continue; }
                let o = f.vOp[v];
                if o != ir.OP_PHI && o != ir.OP_SELECT && o != ir.OP_COPY { continue; }
                for i, a in f.vArgs[v] {
                    if o == ir.OP_SELECT && i == 0 { continue; }
                    if a < wide.len() && wide[a] {
                        wide[v] = true;
                        changed = true;
                        break;
                    }
                }
            }
        }
    }
    for b in f.blocks {
        for v in f.bValues[b] {
            if wide[v] { f.vType[v] = ir.I64; }
        }
    }
    // operands: narrow a widened value where a pointer is needed, widen a
    // plain pointer flowing into a widened phi or select
    let blocks = f.blocks.clone();
    for b in blocks {
        var i = 0;
        while i < f.bValues[b].len() {
            let u = f.bValues[b][i];
            // the bitcasts made here are already right
            if u >= nv {
                i += 1;
                continue;
            }
            let o = f.vOp[u];
            let isWide = u < wide.len() && wide[u];
            var k = 0;
            var inserted = 0;
            while k < f.vArgs[u].len() {
                let a = f.vArgs[u][k];
                let aw = a < wide.len() && wide[a];
                if isWide && (o == ir.OP_PHI || (o == ir.OP_SELECT && k > 0) || o == ir.OP_COPY) {
                    if !aw && f.vType[a] == ir.PTR {
                        if o == ir.OP_PHI {
                            // at the end of the edge's predecessor
                            let p = f.bPreds[b][k];
                            let c = ref f.append1(p, ir.OP_BITCAST, ir.I64, a);
                            ref f.setArg(u, k, c);
                        } else {
                            let c = ref f.insertNew(b, i, ir.OP_BITCAST, ir.I64, [a]);
                            ref f.setArg(u, k, c);
                            inserted += 1;
                        }
                    }
                } else if aw && !copyUse(f, u, k) {
                    if o == ir.OP_PHI {
                        let p = f.bPreds[b][k];
                        let c = ref f.append1(p, ir.OP_BITCAST, ir.PTR, a);
                        ref f.setArg(u, k, c);
                    } else {
                        let c = ref f.insertNew(b, i + inserted, ir.OP_BITCAST, ir.PTR, [a]);
                        ref f.setArg(u, k, c);
                        inserted += 1;
                    }
                }
                k += 1;
            }
            i += inserted + 1;
        }
        // a block's control (a return value, a switch's value)
        var j = 0;
        while j < f.bControls[b].len() {
            let c = f.bControls[b][j];
            if c < wide.len() && wide[c] {
                let w = ref f.append1(b, ir.OP_BITCAST, ir.PTR, c);
                f.vUses[c] -= 1;
                f.bControls[b][j] = w;
                f.vUses[w] += 1;
            }
            j += 1;
        }
    }
}
