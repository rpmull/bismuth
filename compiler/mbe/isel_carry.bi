// isel_carry: wide products and carry chains (issue #273).
//
// core.mulWide(a, b) lowers to a Mul and a UMulH of the same operands;
// on x86-64 pairMuls makes the two one MUL, which leaves both halves in
// RDX:RAX (there is no target-feature option yet, so no MULX). AArch64
// has no such instruction: its MUL and UMULH stay two.
//
// core.addCarry and core.subBorrow lower to adds or subtracts with the
// carry worked out by unsigned compares (lcall.limbOp):
//
//   s1 = x + y; c1 = s1 <u x; r = s1 + cin; c2 = r <u s1; out = zext c1 | zext c2
//   d1 = x - y; c1 = x <u y; r = d1 - cin; c2 = d1 <u cin; out = zext c1 | zext c2
//
// with cin = 0 folded away to s1, c1 and zext c1. analyzeChains finds
// these shapes and strings them into chains of flag-setting
// instructions: a producer (an add or subtract whose carry compare
// exists) and then consumers of the carry it leaves in the flags: a
// whole unit with a carry in (x + y + cin: ADC, or SBB) or an add (a
// subtract) of the carry alone (a + cin: ADC a, 0). On AArch64 the same
// chains are ADDS/ADCS and SUBS/SBCS. A chain is emitted in one piece,
// operands first, so that nothing writes the flags between its steps;
// carries needed as values are read out of the flags (SETB, CSET) right
// after the step that makes them. The IR does not change: the
// interpreter and constant folding see the same adds and compares.
//
// A chain is emitted at its last member in the block, so it is kept only
// if every member's other users come after that point and every operand
// is ready before it; otherwise it is shortened, down to nothing, and its
// values are selected one by one as before.

import util;
import mir.ir;
import mx86.x86;
import mx86.insts;
import mbe.mir;
import mbe.isel;
import mbe.arm64_mir as am;
import marm64.arm64;
import marm64.insts as ai;

const K_ADD = 0;
const K_SUB = 1;

// ---------------------------------------------------------------- analysis

fn has(view List<int> l, int x) : bool {
    for y in l {
        if y == x { return true; }
    }
    false
}

// usersIn reports whether every use of v is by a value in ws (a block's
// control use is not).
fn usersIn(view isel.FB fb, int v, view List<int> ws) : bool {
    for u in fb.usersV[v] {
        if u < 0 || !has(ws, u) { return false; }
    }
    true
}

// onlyUser is v's one user (used once), or -1.
fn onlyUser(view isel.FB fb, int v) : int {
    if fb.usersV[v].len() != 1 { return -1; }
    fb.usersV[v][0]
}

fn isOp(view ir.Func f, int v, int op, int blk) : bool { v >= 0 && f.vOp[v] == op && f.vType[v] == ir.I64 && f.vBlock[v] == blk }

// ultCmp is a compare a <u b (or b >u a) in block blk using a, or -1.
fn ultCmp(view isel.FB fb, view ir.Func f, int a, int b, int blk) : int {
    for c in fb.usersV[a] {
        if c < 0 || f.vOp[c] != ir.OP_ICMP || f.vBlock[c] != blk { continue; }
        let x = f.vArgs[c][0];
        let y = f.vArgs[c][1];
        let p = f.vAuxInt[c];
        if (p == ir.PRED_ULT && x == a && y == b) || (p == ir.PRED_UGT && x == b && y == a) { return c; }
    }
    -1
}

// carryCmp is the compare that gives the carry of add p (p <u one of its
// operands) or the borrow of subtract p (x <u y for p = x - y), or -1.
fn carryCmp(view isel.FB fb, view ir.Func f, int p) : int {
    let blk = f.vBlock[p];
    let x = f.vArgs[p][0];
    let y = f.vArgs[p][1];
    if f.vOp[p] == ir.OP_ADD {
        let c = ultCmp(fb, f, p, x, blk);
        if c >= 0 { return c; }
        return ultCmp(fb, f, p, y, blk);
    }
    ultCmp(fb, f, x, y, blk)
}

// zexts are c's users that widen it to I64 in its block.
fn zexts(view isel.FB fb, view ir.Func f, int c) : List<int> {
    var r = List<int>();
    for u in fb.usersV[c] {
        if isOp(f, u, ir.OP_ZEXT, f.vBlock[c]) && !has(r, u) { ref r.push(u); }
    }
    r
}

// unitOut is out = zext c1 | zext c2 when c1 and c2 are used only for it,
// or -1.
fn unitOut(view isel.FB fb, view ir.Func f, int c1, int c2) : int {
    let z1 = onlyUser(fb, c1);
    let z2 = onlyUser(fb, c2);
    let blk = f.vBlock[c1];
    if !isOp(f, z1, ir.OP_ZEXT, blk) || !isOp(f, z2, ir.OP_ZEXT, blk) || z1 == z2 { return -1; }
    let out = onlyUser(fb, z1);
    if !isOp(f, out, ir.OP_OR, blk) || onlyUser(fb, z2) != out { return -1; }
    out
}

fn newStep(int sub, int dest, int x, int y, bool cin) : isel.CarryStep {
    isel.CarryStep { sub: sub, dest: dest, x: x, y: y, cin: cin, mat: List<int>() }
}

// taken reports whether v belongs to a chain (one built or the one being
// built).
fn taken(view isel.FB fb, view List<int> members, int v) : bool { fb.chainOf[v] >= 0 || has(members, v) }

// buildChain strings a chain from producer p of at most maxSteps steps;
// the chain has no steps when p produces none.
fn buildChain(view isel.FB fb, view ir.Func f, int p, int maxSteps) : isel.CarryChain {
    var ch = isel.CarryChain { members: List<int>(), steps: List<isel.CarryStep>(), at: -1 };
    let blk = f.vBlock[p];
    let kind = if f.vOp[p] == ir.OP_ADD { K_ADD } else { K_SUB };
    let c0 = carryCmp(fb, f, p);
    if c0 < 0 || fb.chainOf[c0] >= 0 { return ch; }
    ref ch.steps.push(newStep(kind, p, f.vArgs[p][0], f.vArgs[p][1], false));
    ref ch.members.push(p);
    ref ch.members.push(c0);
    // the carry the last step leaves: a compare (and its widenings) or a
    // unit's out
    var curC = c0;
    var curOut = -1;
    loop {
        var e = curOut;
        if curC >= 0 {
            let zs = zexts(fb, f, curC);
            e = if zs.len() > 0 { zs[0] } else { -1 };
        }
        var next = -1;          // the consumer u, a + e or a - e
        var a = -1;
        if e >= 0 && ch.steps.len() < maxSteps && (e == curOut || !taken(fb, ch.members, e)) {
            let op = if kind == K_ADD { ir.OP_ADD } else { ir.OP_SUB };
            for u in fb.usersV[e] {
                if !isOp(f, u, op, blk) || taken(fb, ch.members, u) { continue; }
                let x = f.vArgs[u][0];
                let y = f.vArgs[u][1];
                if kind == K_ADD && (x == e) != (y == e) {
                    next = u;
                    a = if x == e { y } else { x };
                } else if kind == K_SUB && y == e && x != e {
                    next = u;
                    a = x;
                }
            }
        }
        var ok = next >= 0;
        // the borrow of a - e is the compare a <u e, which also uses e
        var c2 = -1;
        if ok {
            if kind == K_ADD {
                ok = onlyUser(fb, e) == next;
                c2 = ultCmp(fb, f, next, a, blk);
            } else {
                c2 = ultCmp(fb, f, a, e, blk);
                var ws = List<int>();
                ref ws.push(next);
                if c2 >= 0 { ref ws.push(c2); }
                ok = usersIn(fb, e, ws);
            }
            if c2 >= 0 && taken(fb, ch.members, c2) { ok = false; }
        }
        // the carry of the last step that is not consumed is read out
        let last = ch.steps.len() - 1;
        if curC >= 0 {
            var extra = false;
            for u in fb.usersV[curC] {
                if u < 0 || !isOp(f, u, ir.OP_ZEXT, blk) { extra = true; }
            }
            if extra {
                ref ch.steps[last].mat.push(curC);
            }
            for z in zexts(fb, f, curC) {
                if ok && z == e { continue; }
                if taken(fb, ch.members, z) && !has(ch.members, z) { continue; }
                ref ch.steps[last].mat.push(z);
                if !has(ch.members, z) { ref ch.members.push(z); }
            }
        } else if curOut >= 0 && !ok {
            ref ch.steps[last].mat.push(curOut);
        }
        if !ok { break; }
        if e != curOut { ref ch.members.push(e); }
        // a whole unit: a = x2 op y2 used only here, with both carries
        // combined into out (or no carry out at all)
        let wantA = if kind == K_ADD { ir.OP_ADD } else { ir.OP_SUB };
        var unit = false;
        if isOp(f, a, wantA, blk) && !taken(fb, ch.members, a) && fb.chainOf[a] < 0 {
            let x2 = f.vArgs[a][0];
            let y2 = f.vArgs[a][1];
            let c1 = if kind == K_ADD { carryCmp(fb, f, a) } else { ultCmp(fb, f, x2, y2, blk) };
            var ws = List<int>();
            ref ws.push(next);
            if kind == K_ADD && c1 >= 0 { ref ws.push(c1); }
            if c2 >= 0 { ref ws.push(c2); }
            if usersIn(fb, a, ws) && (kind == K_ADD || x2 != e) {
                if c1 < 0 && c2 < 0 {
                    unit = true;
                    ref ch.steps.push(newStep(kind, next, x2, y2, true));
                    ref ch.members.push(a);
                    ref ch.members.push(next);
                    curC = -1;
                    curOut = -1;
                } else if c1 >= 0 && c2 >= 0 && !taken(fb, ch.members, c1) {
                    let out = unitOut(fb, f, c1, c2);
                    if out >= 0 && !taken(fb, ch.members, out) {
                        unit = true;
                        ref ch.steps.push(newStep(kind, next, x2, y2, true));
                        for m in [a, next, c1, onlyUser(fb, c1), c2, onlyUser(fb, c2), out] { ref ch.members.push(m); }
                        curC = -1;
                        curOut = out;
                    }
                }
            }
        }
        if !unit {
            // the carry alone: a + cin, a - cin
            ref ch.steps.push(newStep(kind, next, a, -1, true));
            ref ch.members.push(next);
            curOut = -1;
            curC = c2;
            if c2 >= 0 { ref ch.members.push(c2); }
        }
        if curC < 0 && curOut < 0 { break; }
    }
    ch
}

// emitAt is where value v is emitted: its chain's point, or with its
// multiply partner, or its own position.
fn emitAt(view isel.FB fb, view ir.Func f, view List<int> at, int v) : int {
    let ch = fb.chainOf[v];
    if ch >= 0 { return at[ch]; }
    let m = fb.mulPair[v];
    if m >= 0 && fb.pos[m] < fb.pos[v] { return fb.pos[m]; }
    fb.pos[v]
}

fn isLeaf(view ir.Func f, int v) : bool {
    let op = f.vOp[v];
    op == ir.OP_CONST || op == ir.OP_UNDEF || op == ir.OP_PARAM || op == ir.OP_ALLOCA || op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR || op == ir.OP_PHI
}

// chainOK checks chain k against the positions everything is emitted at.
fn chainOK(view isel.FB fb, view ir.Func f, view List<int> at, int k) : bool {
    let ch = fb.chains[k];
    let blk = f.vBlock[ch.members[0]];
    let here = at[k];
    for m in ch.members {
        if f.vBlock[m] != blk { return false; }
        // a value that is folded or deferred elsewhere stays as it is
        let op = f.vOp[m];
        if fb.absorb[m] && op != ir.OP_ICMP { return false; }
        for w in fb.usersV[m] {
            // a phi reads its operands on the edge, after the block
            if w < 0 || fb.chainOf[w] == k || f.vBlock[w] != blk || f.vOp[w] == ir.OP_PHI { continue; }
            if emitAt(fb, f, at, w) <= here { return false; }
        }
        for x in f.vArgs[m] {
            if fb.chainOf[x] == k || isLeaf(f, x) || f.vBlock[x] != blk { continue; }
            if fb.absorb[x] && !(f.vOp[x] == ir.OP_LOAD && fb.foldLd[x]) { continue; }
            if emitAt(fb, f, at, x) >= here { return false; }
        }
    }
    true
}

fn setChain(ref isel.FB fb, int k, int to) {
    for m in fb.chains[k].members { fb.chainOf[m] = to; }
}

// analyzeChains finds the carry chains of f (see the top of the file).
fn analyzeChains(ref isel.FB fb, view ir.Func f) {
    var maxs = List<int>();
    for b in fb.order {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if (op != ir.OP_ADD && op != ir.OP_SUB) || f.vType[v] != ir.I64 || fb.chainOf[v] >= 0 || fb.nuses[v] == 0 { continue; }
            let ch = buildChain(fb, f, v, 1000000);
            if ch.steps.len() == 0 { continue; }
            let k = fb.chains.len();
            ref fb.chains.push(ch);
            ref maxs.push(ch.steps.len());
            setChain(ref fb, k, k);
        }
    }
    if fb.chains.len() == 0 { return; }
    // keep the chains whose emission point works, shortening the others
    var live = util.bools(fb.chains.len(), true);
    var changed = true;
    while changed {
        changed = false;
        var at = util.ints(fb.chains.len(), 0);
        var k = 0;
        while k < fb.chains.len() {
            var x = -1;
            if live[k] {
                for m in fb.chains[k].members {
                    if fb.pos[m] > x {
                        x = fb.pos[m];
                        fb.chains[k].at = m;
                    }
                }
            }
            at[k] = x;
            k += 1;
        }
        k = 0;
        while k < fb.chains.len() {
            if live[k] && !chainOK(fb, f, at, k) {
                let p = fb.chains[k].steps[0].dest;
                setChain(ref fb, k, -1);
                live[k] = false;
                if maxs[k] > 1 {
                    maxs[k] = fb.chains[k].steps.len() - 1;
                    let ch = buildChain(fb, f, p, maxs[k]);
                    if ch.steps.len() > 0 {
                        fb.chains[k] = ch;
                        live[k] = true;
                        setChain(ref fb, k, k);
                    }
                }
                changed = true;
                break;
            }
            k += 1;
        }
    }
    var k = 0;
    while k < fb.chains.len() {
        if live[k] {
            // a load stays folded only as a step's second operand with no
            // store between it and the chain; the others are emitted where
            // they are
            let ep = fb.epoch[fb.chains[k].at];
            var keep = List<int>();
            for st in fb.chains[k].steps {
                if st.y >= 0 && fb.epoch[st.y] == ep && st.y != st.x { ref keep.push(st.y); }
            }
            for m in fb.chains[k].members {
                fb.absorb[m] = false;
                for x in f.vArgs[m] {
                    if f.vOp[x] == ir.OP_LOAD && fb.foldLd[x] && !has(keep, x) {
                        fb.foldLd[x] = false;
                        fb.absorb[x] = false;
                    }
                }
            }
        }
        k += 1;
    }
}

// pairMuls pairs each x86-64 UMulH with a Mul of the same operands in
// its block, for genMulWide.
fn pairMuls(ref isel.FB fb, view ir.Func f) {
    for b in fb.order {
        for h in f.bValues[b] {
            if f.vOp[h] != ir.OP_UMULH || fb.nuses[h] == 0 || fb.absorb[h] || fb.chainOf[h] >= 0 { continue; }
            let x = f.vArgs[h][0];
            let y = f.vArgs[h][1];
            if f.vOp[x] == ir.OP_CONST || f.vOp[y] == ir.OP_CONST { continue; }
            for m in fb.usersV[x] {
                if m < 0 || m == h || f.vOp[m] != ir.OP_MUL || f.vType[m] != ir.I64 || f.vBlock[m] != b { continue; }
                if fb.mulPair[m] >= 0 || fb.absorb[m] || fb.nuses[m] == 0 || fb.chainOf[m] >= 0 { continue; }
                let mx = f.vArgs[m][0];
                let my = f.vArgs[m][1];
                if (mx == x && my == y) || (mx == y && my == x) {
                    fb.mulPair[h] = m;
                    fb.mulPair[m] = h;
                    break;
                }
            }
        }
    }
}

// ---------------------------------------------------------------- x86-64

// genMulWide emits a paired Mul and UMulH (v is the first of them) as one
// MUL: RAX is the low half and RDX the high.
fn genMulWide(ref isel.FB fb, view ir.Func f, int v) {
    let w = fb.mulPair[v];
    let m = if f.vOp[v] == ir.OP_MUL { v } else { w };
    let h = if f.vOp[v] == ir.OP_MUL { w } else { v };
    fb.early[w] = true;
    let lo = isel.def(ref fb, f, m);
    let hi = isel.def(ref fb, f, h);
    isel.mulRDXRAX(ref fb, f, f.vArgs[h][0], f.vArgs[h][1]);
    isel.copy(ref fb, lo, mir.R_RAX);
    isel.copy(ref fb, hi, mir.R_RDX);
}

// emitChain emits chain k: every operand first, then the steps with
// nothing but register copies and carry read-outs between them.
fn emitChain(ref isel.FB fb, view ir.Func f, int k) {
    if fb.arm64 {
        a64EmitChain(ref fb, f, k);
        return;
    }
    let steps = fb.chains[k].steps;
    var xs = List<int>();
    var ys = List<mir.Opnd>();
    for st in steps {
        if fb.chainOf[st.x] == k { ref xs.push(-1); } else { ref xs.push(isel.reg(ref fb, f, st.x)); }
        if st.y < 0 {
            ref ys.push(mir.immOp(0));
        } else if fb.chainOf[st.y] == k {
            ref ys.push(mir.noOp());
        } else {
            ref ys.push(isel.src(ref fb, f, st.y, 8, true, true));
        }
    }
    var i = 0;
    while i < steps.len() {
        let st = steps[i];
        let d = isel.def(ref fb, f, st.dest);
        var xr = xs[i];
        if xr < 0 { xr = isel.def(ref fb, f, st.x); }
        var yo = ys[i];
        if yo.kind == mir.O_NONE { yo = mir.regOp(isel.def(ref fb, f, st.y)); }
        isel.copy(ref fb, d, xr);
        var op = if st.sub == K_ADD { insts.ADD } else { insts.SUB };
        if st.cin { op = if st.sub == K_ADD { insts.ADC } else { insts.SBB }; }
        isel.alu(ref fb, op, 8, d, yo);
        for m in st.mat {
            let r = isel.def(ref fb, f, m);
            isel.setcc(ref fb, r, mir.cond1(x86.COND_B));
            if f.vType[m] != ir.I1 { isel.emit(ref fb, isel.movzx(1, mir.regOp(r), mir.regOp(r))); }
        }
        i += 1;
    }
}

// ---------------------------------------------------------------- AArch64

// a64EmitChain is emitChain with ADDS/ADCS and SUBS/SBCS: the carry is C
// after an add and not C after a subtract.
fn a64EmitChain(ref isel.FB fb, view ir.Func f, int k) {
    let steps = fb.chains[k].steps;
    var xs = List<int>();
    var ys = List<mir.Opnd>();
    for st in steps {
        if fb.chainOf[st.x] == k { ref xs.push(-1); } else { ref xs.push(isel.reg(ref fb, f, st.x)); }
        if st.y < 0 {
            ref ys.push(mir.regOp(am.A64_ZR));
        } else if fb.chainOf[st.y] == k {
            ref ys.push(mir.noOp());
        } else if !st.cin && f.vOp[st.y] == ir.OP_CONST && ai.canAddImm(f.constInt(st.y)) {
            ref ys.push(mir.immOp(f.constInt(st.y)));
        } else if f.vOp[st.y] == ir.OP_CONST && f.constInt(st.y) == 0 {
            ref ys.push(mir.regOp(am.A64_ZR));
        } else {
            ref ys.push(mir.regOp(isel.reg(ref fb, f, st.y)));
        }
    }
    var i = 0;
    while i < steps.len() {
        let st = steps[i];
        let d = isel.def(ref fb, f, st.dest);
        var xr = xs[i];
        if xr < 0 { xr = isel.def(ref fb, f, st.x); }
        var yo = ys[i];
        if yo.kind == mir.O_NONE { yo = mir.regOp(isel.def(ref fb, f, st.y)); }
        var sub = if st.sub == K_ADD { am.A64_ADDS } else { am.A64_SUBS };
        if st.cin { sub = if st.sub == K_ADD { am.A64_ADCS } else { am.A64_SBCS }; }
        isel.emit(ref fb, am.mi(am.MA_ALU, sub, 8, mir.regOp(d), mir.regOp(xr), yo, mir.noOp()));
        let cc = if st.sub == K_ADD { arm64.HS } else { arm64.LO };
        for m in st.mat {
            var ins = am.mi(am.MA_CSET, 0, 4, mir.regOp(isel.def(ref fb, f, m)), mir.noOp(), mir.noOp(), mir.noOp());
            ins.cc = cc;
            isel.emit(ref fb, ins);
        }
        i += 1;
    }
}
