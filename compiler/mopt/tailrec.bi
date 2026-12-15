// tailrec: tail recursion elimination, with accumulators (a port of
// compiler/opt/tailrec.go): self tail calls become a jump back to the
// start of the function, the parameters becoming phis; a return of
// "x op call @f(...)" for an associative, commutative integer op
// accumulates the partial results in a phi.

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.cfg;
import mopt.alias;
import mopt.inline;

struct Site {
    int b;
    int cv;
    int x;      // accumulated operand (-1: plain tail call)
    int res;    // the op value (-1 for plain)
}

fn isSelf(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CALL && f.vSym[v] == f.name && inline.sigCompatible(f, f, v) }

fn tailRec(view opt.Ctx c, ref ir.Func f) : bool {
    if f.sig.variadic || f.sig.retStruct || f.sig.retMem { return false; }
    // a call's StackAlloc is released when it returns: as a loop it would
    // pile up
    if opt.countOps(f, [ir.OP_STACKALLOC]) > 0 { return false; }
    dupReturns(ref f);
    var sites = List<Site>();
    var accOp = ir.OP_INVALID;
    for b in f.blocks {
        if f.bKind[b] != ir.BLOCK_RET || f.bValues[b].len() == 0 { continue; }
        let vals = f.bValues[b];
        var last = vals.len() - 1;
        while last >= 0 && f.vOp[vals[last]] == ir.OP_CONST { last -= 1; }
        if last < 0 { continue; }
        let cv0 = vals[last];
        if isSelf(f, cv0) {
            if f.ret != ir.VOID && (f.bControls[b].len() != 1 || f.bControls[b][0] != cv0) { continue; }
            if f.vUses[cv0] != f.bControls[b].len() { continue; }
            ref sites.push(Site { b: b, cv: cv0, x: -1, res: -1 });
            continue;
        }
        // accumulator form: r = op x cv; ret r
        let r = vals[last];
        if f.ret == ir.VOID || f.bControls[b].len() != 1 || f.bControls[b][0] != r || f.vUses[r] != 1 || last < 1 { continue; }
        let rop = f.vOp[r];
        if rop != ir.OP_ADD && rop != ir.OP_MUL && rop != ir.OP_AND && rop != ir.OP_OR && rop != ir.OP_XOR { continue; }
        if !ir.isInt(f.vType[r]) || (accOp != ir.OP_INVALID && accOp != rop) { continue; }
        let cv = vals[last - 1];
        if !isSelf(f, cv) || f.vUses[cv] != 1 { continue; }
        var x = -1;
        let r0 = f.vArgs[r][0];
        let r1 = f.vArgs[r][1];
        if r1 == cv && r0 != cv {
            x = r0;
        } else if r0 == cv && r1 != cv {
            x = r1;
        } else {
            continue;
        }
        // x must be computed before the call (not after it)
        if f.vBlock[x] == b && f.index(x) > f.index(cv) { continue; }
        accOp = rop;
        ref sites.push(Site { b: b, cv: cv, x: x, res: r });
    }
    if sites.len() == 0 { return false; }
    // allocas must not escape (the callee would see the caller's frame)
    let ai = alias.newInfo(c, f);
    var i = 0;
    while i < ai.escaped.keys.len() {
        if ai.escaped.keys[i] >= 0 && ai.escaped.vals[i] == 1 { return false; }
        i += 1;
    }
    let old = f.entry();
    if f.numPhis(old) > 0 { return false; }
    // new entry with params and allocas
    let ne = ref f.newBlock(ir.BLOCK_PLAIN);
    var keep = List<int>();
    let ovs = f.bValues[old];
    for v in ovs {
        if f.vOp[v] == ir.OP_PARAM || f.vOp[v] == ir.OP_ALLOCA {
            f.vBlock[v] = ne;
            ref f.bValues[ne].push(v);
        } else {
            ref keep.push(v);
        }
    }
    f.bValues[old] = mem.take(keep);
    var bi = 0;
    while bi < f.blocks.len() {
        if f.blocks[bi] == ne {
            var k = bi;
            while k > 0 {
                f.blocks[k] = f.blocks[k - 1];
                k -= 1;
            }
            f.blocks[0] = ne;
            break;
        }
        bi += 1;
    }
    ref f.addEdge(ne, old);
    var phis = util.ints(f.paramValues.len(), -1);
    i = 0;
    while i < f.paramValues.len() {
        let p = f.paramValues[i];
        if p >= 0 && f.vBlock[p] >= 0 {
            let phi = ref f.newValue0(ir.OP_PHI, f.vType[p]);
            ref f.insertAt(old, 0, phi);
            analysis.replaceUses(ref f, p, phi);
            ref f.addArg(phi, p);
            phis[i] = phi;
        }
        i += 1;
    }
    var acc = -1;
    if accOp != ir.OP_INVALID {
        var id = 0;
        if accOp == ir.OP_MUL { id = 1; } else if accOp == ir.OP_AND { id = -1; }
        let k = ref f.newValue0(ir.OP_CONST, f.ret);
        f.vAuxInt[k] = ir.normInt(f.ret, id);
        f.vBlock[k] = ne;
        ref f.bValues[ne].push(k);
        acc = ref f.newValue0(ir.OP_PHI, f.ret);
        ref f.insertAt(old, 0, acc);
        ref f.addArg(acc, k);
    }
    var isSite = util.bools(f.numBlocks(), false);
    for s in sites { isSite[s.b] = true; }
    // other returns combine with the accumulator
    if acc >= 0 {
        let bs = f.blocks;
        for b in bs {
            if f.bKind[b] != ir.BLOCK_RET || isSite[b] { continue; }
            let rv = f.bControls[b][0];
            let nv = ref f.append2(b, accOp, f.ret, acc, rv);
            ref f.setControl(b, nv);
        }
    }
    for s in sites {
        let b = s.b;
        let cv = s.cv;
        let args = f.vArgs[cv];
        var nextAcc = acc;
        if s.x >= 0 {
            var x = s.x;
            if f.vOp[x] == ir.OP_PARAM && f.vAuxInt[x] < phis.len() && phis[f.vAuxInt[x]] >= 0 { x = phis[f.vAuxInt[x]]; }
            nextAcc = ref f.append2(b, accOp, f.ret, acc, x);
        }
        ref f.resetBlock(b, ir.BLOCK_PLAIN);
        if s.res >= 0 { opt.killValue(ref f, s.res); }
        opt.killValue(ref f, cv);
        ref f.addEdge(b, old);
        i = 0;
        while i < phis.len() {
            if phis[i] >= 0 { ref f.addArg(phis[i], args[i]); }
            i += 1;
        }
        if acc >= 0 { ref f.addArg(acc, nextAcc); }
    }
    opt.compact(ref f);
    cfg.simplifyPhis(ref f);
    true
}

// dupReturns copies "b: r = Phi(...); Ret r" into those plain
// predecessors whose incoming value comes from a self call, exposing tail
// calls.
fn dupReturns(ref ir.Func f) : bool {
    var changed = false;
    let bs = f.blocks;
    for b in bs {
        if f.bKind[b] != ir.BLOCK_RET || f.bControls[b].len() != 1 || b == f.entry() { continue; }
        let r = f.bControls[b][0];
        if f.vOp[r] != ir.OP_PHI || f.vBlock[r] != b || f.vUses[r] != 1 { continue; }
        var only = true;
        for v in f.bValues[b] {
            if v != r && f.vOp[v] != ir.OP_CONST { only = false; }
        }
        if !only || f.numPhis(b) != 1 { continue; }
        var j = 0;
        while j < f.bPreds[b].len() {
            let p = f.bPreds[b][j];
            let a = f.vArgs[r][j];
            if f.bKind[p] != ir.BLOCK_PLAIN || p == b || f.vBlock[a] != p {
                j += 1;
                continue;
            }
            let selfA = selfCall(f, a);
            if !selfA && !(f.vArgs[a].len() == 2 && (selfCall(f, f.vArgs[a][0]) || selfCall(f, f.vArgs[a][1]))) {
                j += 1;
                continue;
            }
            ref f.removeSucc(p, 0);
            ref f.resetBlock(p, ir.BLOCK_RET);
            ref f.setControl(p, a);
            changed = true;
        }
    }
    if changed {
        cfg.removeUnreachable(ref f);
        cfg.simplifyPhis(ref f);
    }
    changed
}

fn selfCall(view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_CALL && f.vSym[v] == f.name }
