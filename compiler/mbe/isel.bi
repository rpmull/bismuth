// isel: x86-64 instruction selection (a port of compiler/backend/isel.go).
// FB is Go's fnBuilder together with the module state it reads (Go's
// fb.ms): the function labels, the globals' linkage, the constant pool and
// the target OS. backend.ModState keeps one FB for the whole module and
// resets its function state for each function.
//
// Sub-word integer convention: an I8/I16/I32 value in a register occupies
// the low bits; the bits above its width are unspecified. Operations whose
// result depends on those bits (division, right shifts, comparisons at a
// wider size, conversions, extension) extend explicitly. I8/I16 arithmetic
// is done with 32-bit instructions; comparisons use the value's own width.
// I1 values hold 0 or 1 in the low byte (upper bits unspecified).

import util;
import mir.ir;
import mir.eval;
import mx86.x86;
import mx86.insts;
import mbe.mir;
import mbe.backend;
import mbe.isel_call;
import mbe.win64;
import mbe.arm64_isel;
import mbe.arm64_call;
import mbe.isel_carry;
import mbe.slots;

// CarryStep is one flag-setting instruction of a carry chain (see
// isel_carry.bi): dest = x + y (sub: x - y), plus the carry (borrow) in
// the flags when cin is set; y < 0 is the constant 0. mat lists the values
// that hold the carry out and are needed in registers: I1 compares and
// their zero extensions, materialized from the flags right after it.
struct CarryStep {
    int sub;
    int dest;
    int x;
    int y;
    bool cin;
    List<int> mat;
}

// CarryChain is a run of steps emitted together, where the members are
// emitted, at the position of the last of them in the block.
struct CarryChain {
    List<int> members;
    List<CarryStep> steps;
    int at;
}

struct FB {
    // module state
    str os;
    bool arm64;
    util.StrMap funcLabel;
    util.StrMap globalLink;
    backend.ConstPool pool;

    // function state
    mir.MFunc mf;
    int cur;
    List<int> order;
    List<bool> reach;
    List<int> mblk;
    List<int> vregOf;
    List<int> nuses;
    // users of each value: the using value (-1 for a block control use)
    // and the argument index (the block for a control use)
    List<List<int>> usersV;
    List<List<int>> usersX;
    List<int> pos;
    List<int> epoch;
    List<int> endEp;
    List<bool> absorb;
    List<bool> foldLd;
    List<int> allocas;
    int retBufSlot;
    int retMemArg;
    int curPos;
    // err: the AArch64 backend declined the function (an unsupported
    // error, see arm64_isel.unsupported)
    str err;
    // carry chains (isel_carry.bi): each value's chain (-1 for none)
    List<int> chainOf;
    List<CarryChain> chains;
    // a Mul and a UMulH of the same operands, emitted as one x86-64 MUL
    // (-1 for none); early marks the one emitted with its partner
    List<int> mulPair;
    List<bool> early;
    // which allocas share a frame slot (slots.share; set after reset, empty
    // for a slot each)
    slots.Plan plan;
}

fn newFB(str os) : FB {
    FB {
        os: os, arm64: false, funcLabel: util.StrMap.new(), globalLink: util.StrMap.new(), pool: backend.newConstPool(),
        mf: mir.newMfunc("", false), cur: 0, order: List<int>(), reach: List<bool>(), mblk: List<int>(), vregOf: List<int>(),
        nuses: List<int>(), usersV: List<List<int>>(), usersX: List<List<int>>(), pos: List<int>(), epoch: List<int>(),
        endEp: List<int>(), absorb: List<bool>(), foldLd: List<bool>(), allocas: List<int>(), retBufSlot: -1, retMemArg: mir.NOREG, curPos: 0, err: "",
        chainOf: List<int>(), chains: List<CarryChain>(), mulPair: List<int>(), early: List<bool>(), plan: slots.noPlan(),
    }
}

// reset prepares fb for function f (Go's newFnBuilder).
fn reset(ref FB fb, view ir.Func f) {
    fb.mf = mir.newMfunc(f.name, fb.arm64);
    fb.retBufSlot = -1;
    fb.retMemArg = mir.NOREG;
    fb.cur = 0;
    fb.curPos = 0;
    let n = f.numValues();
    fb.vregOf = util.ints(n, mir.NOREG);
    fb.nuses = util.ints(n, 0);
    fb.usersV = List<List<int>>.withCapacity(n);
    fb.usersX = List<List<int>>.withCapacity(n);
    var i = 0;
    while i < n {
        ref fb.usersV.push(List<int>());
        ref fb.usersX.push(List<int>());
        i += 1;
    }
    fb.pos = util.ints(n, 0);
    fb.epoch = util.ints(n, 0);
    fb.absorb = util.bools(n, false);
    fb.foldLd = util.bools(n, false);
    fb.allocas = util.ints(n, -1);
    fb.chainOf = util.ints(n, -1);
    fb.chains = List<CarryChain>();
    fb.mulPair = util.ints(n, -1);
    fb.early = util.bools(n, false);
    fb.plan = slots.noPlan();
    let nb = f.numBlocks();
    fb.reach = util.bools(nb, false);
    fb.mblk = util.ints(nb, -1);
    fb.endEp = util.ints(nb, 0);
    fb.order = List<int>();
}

// ---------------------------------------------------------------------------
// Analysis

// succOrder is the order layoutOrder visits b's successors in.
fn succOrder(view ir.Func f, int b) : List<int> {
    var s = List<int>();
    let ss = f.bSuccs[b];
    if f.bKind[b] == ir.BLOCK_IF && ss.len() == 2 {
        // visited last = placed first after b
        if f.bLikely[b] < 0 {
            ref s.push(ss[0]);
            ref s.push(ss[1]);
        } else {
            ref s.push(ss[1]);
            ref s.push(ss[0]);
        }
        return s;
    }
    // for switches and plain blocks: visit in reverse so Succs[0] comes first
    var i = ss.len() - 1;
    while i >= 0 {
        ref s.push(ss[i]);
        i -= 1;
    }
    s
}

// layoutOrder computes a reverse postorder that places the preferred
// successor of a two-way branch immediately after it.
fn layoutOrder(ref FB fb, view ir.Func f) {
    var visited = util.bools(f.numBlocks(), false);
    var post = List<int>();
    var stB = List<int>();
    var stI = List<int>();
    var stS = List<List<int>>();
    let e = f.entry();
    ref stB.push(e);
    ref stI.push(0);
    ref stS.push(succOrder(f, e));
    visited[e] = true;
    while stB.len() > 0 {
        let top = stB.len() - 1;
        if stI[top] < stS[top].len() {
            let s = stS[top][stI[top]];
            stI[top] += 1;
            if !visited[s] {
                visited[s] = true;
                ref stB.push(s);
                ref stI.push(0);
                ref stS.push(succOrder(f, s));
            }
            continue;
        }
        ref post.push(stB[top]);
        ref stB.pop();
        ref stI.pop();
        ref stS.pop();
    }
    var i = post.len() - 1;
    while i >= 0 {
        ref fb.order.push(post[i]);
        fb.reach[post[i]] = true;
        i -= 1;
    }
}

fn analyze(ref FB fb, view ir.Func f) {
    layoutOrder(ref fb, f);
    for b in fb.order {
        var ep = 0;
        var i = 0;
        for v in f.bValues[b] {
            fb.pos[v] = i;
            fb.epoch[v] = ep;
            var j = 0;
            for a in f.vArgs[v] {
                fb.nuses[a] += 1;
                ref fb.usersV[a].push(v);
                ref fb.usersX[a].push(j);
                j += 1;
            }
            if ir.hasSideEffects(f.vOp[v]) { ep += 1; }
            i += 1;
        }
        fb.endEp[b] = ep;
        for c in f.bControls[b] {
            fb.nuses[c] += 1;
            ref fb.usersV[c].push(-1);
            ref fb.usersX[c].push(b);
        }
    }
    for b in fb.order {
        for v in f.bValues[b] {
            let op = f.vOp[v];
            if op == ir.OP_CONST || op == ir.OP_UNDEF || op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR || op == ir.OP_ALLOCA || op == ir.OP_PARAM || op == ir.OP_PHI {
                fb.absorb[v] = true;
            } else if op == ir.OP_ICMP || op == ir.OP_FCMP {
                fb.absorb[v] = canDeferCmp(fb, f, v);
            }
        }
    }
    if fb.arm64 {
        arm64_isel.a64Analyze(ref fb, f);
        isel_carry.analyzeChains(ref fb, f);
        return;
    }
    analyzeAddrs(ref fb, f);
    for b in fb.order {
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_LOAD && canFoldLoad(fb, f, v) {
                fb.foldLd[v] = true;
                fb.absorb[v] = true;
            }
        }
    }
    // a to64 VOp whose one use is the value a store stores is that store's
    // movq m64, xmm
    for b in fb.order {
        for v in f.bValues[b] {
            if to64Store(fb, f, v) { fb.absorb[f.vArgs[v][1]] = true; }
        }
    }
    // a rotate's two shifts are emitted as part of its ror
    for b in fb.order {
        for v in f.bValues[b] {
            if rotateOf(fb, f, v) >= 0 && !fb.absorb[f.vArgs[v][0]] && !fb.absorb[f.vArgs[v][1]] {
                fb.absorb[f.vArgs[v][0]] = true;
                fb.absorb[f.vArgs[v][1]] = true;
            }
        }
    }
    isel_carry.analyzeChains(ref fb, f);
    isel_carry.pairMuls(ref fb, f);
}

// rotateOf matches v = x<<k | x>>(n-k), in either order, with k a constant
// in 1..n-1 and n the width of v's 32- or 64-bit type, where the Or is the
// only user of both shifts. It returns x (-1 for no match); rotateCount
// gives the right-rotate count n-k. Of I32X4 lanes it matches the rotate
// by 16 only (two word shuffles; SSE2 has no other rotate), of I32X8 lanes
// the rotates by whole bytes (vpshufb).
fn rotateOf(view FB fb, view ir.Func f, int v) : int {
    let t = f.vType[v];
    if f.vOp[v] != ir.OP_OR || (t != ir.I32 && t != ir.I64 && t != ir.I32X4 && t != ir.I32X8) { return -1; }
    var l = f.vArgs[v][0];
    var r = f.vArgs[v][1];
    if f.vOp[l] == ir.OP_LSHR {
        let x = l;
        l = r;
        r = x;
    }
    if f.vOp[l] != ir.OP_SHL || f.vOp[r] != ir.OP_LSHR || f.vArgs[l][0] != f.vArgs[r][0] { return -1; }
    if f.vType[l] != t || f.vType[r] != t || fb.nuses[l] != 1 || fb.nuses[r] != 1 { return -1; }
    let kl = f.vArgs[l][1];
    let kr = f.vArgs[r][1];
    if f.vOp[kl] != ir.OP_CONST || f.vOp[kr] != ir.OP_CONST { return -1; }
    if t == ir.I32X4 && (f.constInt(kl) != 16 || f.constInt(kr) != 16) { return -1; }
    if t == ir.I32X8 && f.constInt(kl) % 8 != 0 { return -1; }
    let n = if ir.isIntVec(t) { 32 } else { ir.bits(t) };
    if f.vAuxInt[kl] <= 0 || f.vAuxInt[kr] <= 0 || f.vAuxInt[kl] + f.vAuxInt[kr] != n { return -1; }
    f.vArgs[l][0]
}

// to64Store reports whether v stores a to64 VOp that has no other use
// (in its block), so that the store writes the vector's low 8 bytes
// itself (movq on x86-64, str d on arm64).
fn to64Store(view FB fb, view ir.Func f, int v) : bool {
    if f.vOp[v] != ir.OP_STORE { return false; }
    let x = f.vArgs[v][1];
    f.vOp[x] == ir.OP_VOP && f.vAuxInt[x] == ir.VOP_TO64 && fb.nuses[x] == 1 && fb.usersV[x].len() == 1 && f.vBlock[x] == f.vBlock[v] && f.vArgs[v][0] != x
}

fn rotateCount(view ir.Func f, int v) : int {
    var l = f.vArgs[v][0];
    var r = f.vArgs[v][1];
    if f.vOp[l] == ir.OP_LSHR { r = l; }
    f.vAuxInt[f.vArgs[r][1]]
}

fn canDeferCmp(view FB fb, view ir.Func f, int v) : bool {
    if fb.nuses[v] == 0 { return false; }
    var i = 0;
    while i < fb.usersV[v].len() {
        let u = fb.usersV[v][i];
        let x = fb.usersX[v][i];
        i += 1;
        if u < 0 {
            if x != f.vBlock[v] || f.bKind[x] != ir.BLOCK_IF { return false; }
            continue;
        }
        if f.vOp[u] != ir.OP_SELECT || x != 0 || f.vBlock[u] != f.vBlock[v] { return false; }
    }
    true
}

// scaleOf reports whether v (an offset) can become index*scale: the index
// value (-1 for none); scaleOfS gives the scale.
fn scaleOf(view ir.Func f, int v) : int {
    let t = f.vType[v];
    if (t != ir.I64 && t != ir.I32) || f.vArgs[v].len() != 2 { return -1; }
    let c = f.vArgs[v][1];
    if f.vOp[c] != ir.OP_CONST { return -1; }
    let x = f.vAuxInt[c];
    if f.vOp[v] == ir.OP_SHL {
        if x >= 0 && x <= 3 { return f.vArgs[v][0]; }
    } else if f.vOp[v] == ir.OP_MUL {
        if x == 1 || x == 2 || x == 4 || x == 8 { return f.vArgs[v][0]; }
    }
    -1
}

fn scaleOfS(view ir.Func f, int v) : int {
    let x = f.vAuxInt[f.vArgs[v][1]];
    if f.vOp[v] == ir.OP_SHL { return 1 << x; }
    x
}

// AddrMatch describes base + index*scale + disp (+ frame slot or symbol);
// consumed are the (value, user) pairs the match folds.
struct AddrMatch {
    int base;
    int index;
    int scale;
    int disp;
    int slot;
    str sym;
    int symVal;
    List<int> cVal;
    List<int> cUser;
}

// inFrame reports whether v is the address of an alloca plus a constant:
// one instruction from the stack pointer, wherever it is needed. No
// register holds it from one use to the next (nor a spill slot: a loop
// LICM moved hundreds of them out of loaded each before its use).
fn inFrame(view ir.Func f, int v) : bool {
    var p = v;
    var n = 0;
    while f.vOp[p] == ir.OP_PTRADD && n < 4 {
        let o = f.vArgs[p][1];
        if f.vOp[o] != ir.OP_CONST || f.constInt(o) < 0 || f.constInt(o) > 65535 { return false; }
        p = f.vArgs[p][0];
        n += 1;
    }
    n > 0 && f.vOp[p] == ir.OP_ALLOCA
}

// forCalls reports whether v is an address plus a constant that is only an
// argument of calls (and the address of loads, stores and copies). An
// argument needs its own register at the call, so the addition costs what
// a move of a finished v would, and v holds no register before it.
fn forCalls(view FB fb, view ir.Func f, int v) : bool {
    if f.vOp[v] != ir.OP_PTRADD { return false; }
    let o = f.vArgs[v][1];
    if f.vOp[o] != ir.OP_CONST || f.constInt(o) < 0 || f.constInt(o) > 4095 { return false; }
    // of a register: a global's address is worth keeping
    let p = f.vArgs[v][0];
    if f.vOp[p] == ir.OP_GLOBALADDR { return false; }
    var i = 0;
    while i < fb.usersV[v].len() {
        let u = fb.usersV[v][i];
        let x = fb.usersX[v][i];
        i += 1;
        if u < 0 { return false; }
        let op = f.vOp[u];
        if op == ir.OP_CALL || (op == ir.OP_CALLIND && x > 0) || ((op == ir.OP_LOAD || op == ir.OP_STORE) && x == 0) || ((op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE) && x < 2) ||
            (op == ir.OP_MEMSET && x == 0) {
            continue;
        }
        return false;
    }
    i > 0
}

fn isInternalGlobal(view FB fb, view ir.Func f, int v) : bool {
    if f.vOp[v] != ir.OP_GLOBALADDR { return false; }
    let l = fb.globalLink.get(f.vSym[v]);
    l >= 0 && l != ir.LINK_IMPORT
}

fn isCand(view ir.Func f, int x) : bool {
    let op = f.vOp[x];
    op == ir.OP_PTRADD || op == ir.OP_SHL || op == ir.OP_MUL || op == ir.OP_ADD
}

// fold says whether interior value x may be folded (not materialized):
// with mat empty it is Go's fb.foldable, else analyzeAddrs' fold.
fn fold(view FB fb, view ir.Func f, view List<bool> mat, int x) : bool {
    if !isCand(f, x) { return false; }
    if mat.len() == 0 { return fb.absorb[x]; }
    !mat[x]
}

fn consume(ref AddrMatch am, int v, int u) {
    ref am.cVal.push(v);
    ref am.cUser.push(u);
}

// matchAddr decomposes an address value. With top set, v itself is a
// PtrAdd being materialized (its own structure is always used).
fn matchAddr(view FB fb, view ir.Func f, int v, int site, bool top, view List<bool> mat) : AddrMatch {
    var am = AddrMatch { base: -1, index: -1, scale: 1, disp: 0, slot: -1, sym: "", symVal: -1, cVal: List<int>(), cUser: List<int>() };
    var offs = List<int>();
    var owner = -1;
    var parent = site;
    if top { parent = v; }
    var cur = v;
    var depth = 0;
    while f.vOp[cur] == ir.OP_PTRADD && depth < 6 {
        let isTop = depth == 0 && top;
        if !isTop && !fold(fb, f, mat, cur) { break; }
        let o = f.vArgs[cur][1];
        if f.vOp[o] == ir.OP_CONST && x86.fitsInt32(am.disp + f.constInt(o)) {
            am.disp += f.constInt(o);
        } else {
            if offs.len() == 1 { break; }
            ref offs.push(o);
            owner = cur;
        }
        if !isTop { consume(ref am, cur, parent); }
        parent = cur;
        cur = f.vArgs[cur][0];
        depth += 1;
    }
    if f.vOp[cur] == ir.OP_ALLOCA && fb.allocas[cur] >= 0 {
        am.slot = fb.allocas[cur];
        am.disp += fb.plan.offset(cur);
    } else if isInternalGlobal(fb, f, cur) && offs.len() == 0 {
        am.sym = f.vSym[cur];
        am.symVal = cur;
        consume(ref am, cur, parent);
    } else {
        am.base = cur;
    }
    for o in offs {
        let x = scaleOf(f, o);
        if x >= 0 && fold(fb, f, mat, o) {
            am.index = x;
            am.scale = scaleOfS(f, o);
            consume(ref am, o, owner);
            continue;
        }
        if f.vOp[o] == ir.OP_ADD && f.vType[o] == ir.I64 && f.vOp[f.vArgs[o][1]] == ir.OP_CONST && fold(fb, f, mat, o) {
            let c = f.constInt(f.vArgs[o][1]);
            let o0 = f.vArgs[o][0];
            let x2 = scaleOf(f, o0);
            if x2 >= 0 && fold(fb, f, mat, o0) && x86.fitsInt32(am.disp + c) {
                am.index = x2;
                am.scale = scaleOfS(f, o0);
                am.disp += c;
                consume(ref am, o, owner);
                consume(ref am, o0, o);
                continue;
            }
        }
        am.index = o;
        am.scale = 1;
    }
    am
}

fn countConsumed(view AddrMatch am, int nv, ref util.IntMap consumers, ref List<int> count) {
    var i = 0;
    while i < am.cVal.len() {
        let k = am.cVal[i] * nv + am.cUser[i];
        if consumers.get(k) < 0 {
            ref consumers.put(k, 1);
            count[am.cVal[i]] += 1;
        }
        i += 1;
    }
}

fn analyzeAddrs(ref FB fb, view ir.Func f) {
    let n = fb.absorb.len();
    var mat = util.bools(n, false);
    // distinct users per value (a block control counts as one non-folding user)
    var nusers = util.ints(n, 0);
    var mark = util.ints(n, -1);
    for b in fb.order {
        for v in f.bValues[b] {
            var cnt = 0;
            var ctrl = false;
            for u in fb.usersV[v] {
                if u < 0 {
                    ctrl = true;
                } else if mark[u] != v {
                    mark[u] = v;
                    cnt += 1;
                }
            }
            nusers[v] = cnt;
            if ctrl { nusers[v] += 1; }
        }
    }
    var count = util.ints(n, 0);
    var iter = 0;
    while iter < 50 {
        count = util.ints(n, 0);
        var consumers = util.IntMap.new();
        for b in fb.order {
            for v in f.bValues[b] {
                let op = f.vOp[v];
                if op == ir.OP_LOAD || op == ir.OP_STORE || op == ir.OP_ATOMICLOAD || op == ir.OP_ATOMICSTORE || op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG || op == ir.OP_ATOMICCAS || op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
                    let am = matchAddr(fb, f, f.vArgs[v][0], v, false, mat);
                    countConsumed(am, n, ref consumers, ref count);
                    if (op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE) && f.vOp[f.vArgs[v][1]] == ir.OP_PTRADD {
                        let am2 = matchAddr(fb, f, f.vArgs[v][1], v, false, mat);
                        countConsumed(am2, n, ref consumers, ref count);
                    }
                } else if op == ir.OP_PTRADD {
                    if mat[v] {
                        let am = matchAddr(fb, f, v, v, true, mat);
                        countConsumed(am, n, ref consumers, ref count);
                    }
                }
            }
        }
        // Adds that are computed (not folded into addresses) can fold a
        // scaled operand: a + (x << k) as lea [a + x*2^k].
        for b in fb.order {
            for v in f.bValues[b] {
                if f.vOp[v] == ir.OP_ADD && (mat[v] || count[v] < nusers[v]) {
                    let x = addScaledArg(fb, f, v, mat);
                    if x >= 0 {
                        let k = x * n + v;
                        if consumers.get(k) < 0 {
                            ref consumers.put(k, 1);
                            count[x] += 1;
                        }
                    }
                }
            }
        }
        var changed = false;
        for b in fb.order {
            for v in f.bValues[b] {
                if isCand(f, v) && !mat[v] && count[v] < nusers[v] {
                    mat[v] = true;
                    changed = true;
                }
            }
        }
        if !changed { break; }
        iter += 1;
    }
    for b in fb.order {
        for v in f.bValues[b] {
            if isCand(f, v) && !mat[v] && nusers[v] > 0 && count[v] == nusers[v] { fb.absorb[v] = true; }
            // A global address with several uses that cannot all be folded
            // as RIP-relative operands is computed once into a register.
            if f.vOp[v] == ir.OP_GLOBALADDR && fb.nuses[v] > 1 && count[v] < nusers[v] { fb.absorb[v] = false; }
            if nusers[v] > 0 && (inFrame(f, v) || forCalls(fb, f, v)) { fb.absorb[v] = true; }
        }
    }
}

// addScaledArg returns the scaled-index operand of an Add that can be
// folded into an LEA (-1 if none).
fn addScaledArg(view FB fb, view ir.Func f, int v, view List<bool> mat) : int {
    if f.vType[v] != ir.I64 && f.vType[v] != ir.I32 { return -1; }
    var i = 1;
    while i >= 0 {
        let a = f.vArgs[v][i];
        let other = f.vArgs[v][1 - i];
        if scaleOf(f, a) >= 0 && fold(fb, f, mat, a) && a != other && f.vOp[other] != ir.OP_CONST { return a; }
        i -= 1;
    }
    -1
}

fn isFoldedLoad(view FB fb, view ir.Func f, int v) : bool { f.vOp[v] == ir.OP_LOAD && fb.foldLd[v] }

// loadFoldable reports whether the user u can take the load at argument i
// as a memory operand.
fn loadFoldable(view FB fb, view ir.Func f, int u, int i, int ld) : bool {
    let t = f.vType[ld];
    // the i64 a from64 VOp moves to a vector: movq xmm, m64
    if f.vOp[u] == ir.OP_VOP && f.vAuxInt[u] == ir.VOP_FROM64 { return t == ir.I64; }
    // packed instructions read 16 aligned bytes from memory: vectors are
    // always loaded with movsd/movups
    if ir.isVec(t) || ir.isVec(f.vType[u]) { return false; }
    let small = t == ir.I1 || t == ir.I8 || t == ir.I16;
    let op = f.vOp[u];
    let a0 = f.vArgs[u][0];
    if op == ir.OP_ADD || op == ir.OP_SUB || op == ir.OP_AND || op == ir.OP_OR || op == ir.OP_XOR || op == ir.OP_MUL || op == ir.OP_UMULH {
        if small { return false; }
        if i == 1 { return a0 != ld; }
        let a1 = f.vArgs[u][1];
        return ir.isCommutative(op) && a1 != ld && !isFoldedLoad(fb, f, a1);
    }
    if op == ir.OP_ICMP {
        if !fb.absorb[u] {
            if f.vArgs[u][0] == f.vArgs[u][1] { return false; }
        } else {
            // deferred compare: every use must be in the same memory epoch
            for w in fb.usersV[u] {
                var ep = fb.endEp[f.vBlock[u]];
                if w >= 0 { ep = fb.epoch[w]; }
                if ep != fb.epoch[ld] { return false; }
            }
        }
        let other = f.vArgs[u][1 - i];
        if other == ld || isFoldedLoad(fb, f, other) { return false; }
        return true;
    }
    if op == ir.OP_FADD || op == ir.OP_FSUB || op == ir.OP_FMUL || op == ir.OP_FDIV {
        if i == 1 { return a0 != ld; }
        let a1 = f.vArgs[u][1];
        return ir.isCommutative(op) && a1 != ld && !isFoldedLoad(fb, f, a1);
    }
    if op == ir.OP_FSQRT || op == ir.OP_FPEXT || op == ir.OP_FPTRUNC || op == ir.OP_FPTOSI { return true; }
    if op == ir.OP_SEXT || op == ir.OP_ZEXT { return t != ir.I1 || op == ir.OP_ZEXT; }
    if op == ir.OP_SITOFP { return t == ir.I32 || t == ir.I64; }
    false
}

fn canFoldLoad(view FB fb, view ir.Func f, int ld) : bool {
    if fb.nuses[ld] != 1 || fb.usersV[ld].len() != 1 { return false; }
    let u = fb.usersV[ld][0];
    if u < 0 || f.vBlock[u] != f.vBlock[ld] || fb.epoch[u] != fb.epoch[ld] { return false; }
    loadFoldable(fb, f, u, fb.usersX[ld][0], ld)
}

// ---------------------------------------------------------------------------
// Emission helpers

fn emit(ref FB fb, view mir.Inst ins0) {
    var ins = ins0;
    ins.pos = fb.curPos;
    ins.id = ref fb.mf.newInstId();
    ref fb.mf.bl[fb.cur].insts.push(ins);
}

fn emit2(ref FB fb, int op, int sz, view mir.Opnd a, view mir.Opnd b) { emit(ref fb, mir.mk(op, sz, a, b)); }

fn classOf(int t) : int { if ir.isFP(t) { mir.CLS_XMM } else { mir.CLS_GPR } }

fn newReg(ref FB fb, int t) : int {
    if t == ir.I32X8 { return ref fb.mf.newYmm(); }
    if ir.isVec(t) { return ref fb.mf.newWide(); }
    ref fb.mf.newVreg(classOf(t))
}

// def returns the vreg holding v's result.
fn def(ref FB fb, view ir.Func f, int v) : int {
    let r = fb.vregOf[v];
    if r != mir.NOREG { return r; }
    let nr = newReg(ref fb, f.vType[v]);
    fb.vregOf[v] = nr;
    nr
}

// copy copies register src to dst; on arm64 a copy of a vector's
// register is of all 16 bytes (size 16), a scalar's of its low 8.
fn copy(ref FB fb, int dst, int src) {
    if dst == src { return; }
    let sz = if fb.arm64 && (fb.mf.wide[dst] || fb.mf.wide[src]) { 16 } else { 8 };
    emit2(ref fb, mir.M_COPY, sz, mir.regOp(dst), mir.regOp(src));
}

// aluSize is the instruction size used for arithmetic on t.
fn aluSize(int t) : int { if ir.size(t) == 8 { 8 } else { 4 } }

fn movImm(ref FB fb, int dst, int t, int x0) {
    var x = x0;
    if x == 0 {
        emit(ref fb, mir.mk1(mir.M_ZERO, 4, mir.regOp(dst)));
        return;
    }
    var sz = 8;
    if ir.size(t) < 8 {
        sz = 4;
        x = x & 4294967295;
    }
    emit2(ref fb, mir.M_MOV, sz, mir.regOp(dst), mir.immOp(x));
}

// constReg materializes a constant into a fresh register.
fn constReg(ref FB fb, view ir.Func f, int v) : int {
    let r = newReg(ref fb, f.vType[v]);
    constInto(ref fb, f, r, v);
    r
}

fn constInto(ref FB fb, view ir.Func f, int r, int v) {
    if fb.arm64 {
        arm64_isel.a64ConstInto(ref fb, f, r, v);
        return;
    }
    let t = f.vType[v];
    if f.vOp[v] == ir.OP_UNDEF {
        if ir.isFP(t) { emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(r))); } else { movImm(ref fb, r, t, 0); }
        return;
    }
    if ir.isFloat(t) {
        let bitsv = eval.constBits(f, v);
        if bitsv == 0 {
            emit(ref fb, mir.mk1(mir.M_ZERO, ir.size(t), mir.regOp(r)));
            return;
        }
        emit2(ref fb, mir.M_MOV, ir.size(t), mir.regOp(r), floatConstMem(ref fb, f, v));
        return;
    }
    movImm(ref fb, r, t, f.constInt(v));
}

fn floatConstMem(ref FB fb, view ir.Func f, int v) : mir.Opnd { floatBitsMem(ref fb, f.vType[v], eval.constBits(f, v)) }

fn floatBitsMem(ref FB fb, int t, int bitsv) : mir.Opnd {
    if t == ir.F32 { return mir.symOp(backend.POOL_SYM, ref fb.pool.add32(bitsv & 4294967295)); }
    mir.symOp(backend.POOL_SYM, ref fb.pool.add64(bitsv))
}

// reg returns a register holding v, materializing absorbed values.
fn reg(ref FB fb, view ir.Func f, int v) : int {
    if fb.arm64 { return arm64_isel.a64Reg(ref fb, f, v); }
    let op = f.vOp[v];
    if op == ir.OP_CONST || op == ir.OP_UNDEF { return constReg(ref fb, f, v); }
    if op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR {
        if !fb.absorb[v] { return def(ref fb, f, v); }
        let r = newReg(ref fb, ir.PTR);
        addrOfSym(ref fb, f, r, v);
        return r;
    }
    if op == ir.OP_ALLOCA {
        let r = newReg(ref fb, ir.PTR);
        emit2(ref fb, mir.M_LEA, 8, mir.regOp(r), mir.slotOp(fb.allocas[v], fb.plan.offset(v)));
        return r;
    }
    if fb.absorb[v] {
        if op == ir.OP_PTRADD {
            let r = newReg(ref fb, ir.PTR);
            let m = addrTop(ref fb, f, v);
            emit2(ref fb, mir.M_LEA, 8, mir.regOp(r), m);
            return r;
        }
        if op == ir.OP_ICMP || op == ir.OP_FCMP {
            let r = newReg(ref fb, ir.I1);
            let c = cond(ref fb, f, v);
            setcc(ref fb, r, c);
            return r;
        }
        if op == ir.OP_LOAD {
            let r = newReg(ref fb, f.vType[v]);
            let m = addr(ref fb, f, f.vArgs[v][0]);
            load(ref fb, r, f.vType[v], m);
            return r;
        }
        if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_MUL || op == ir.OP_ADD {
            // absorbed index expression (or rotate half) needed as a value: compute it now
            let r = newReg(ref fb, f.vType[v]);
            genArith(ref fb, f, v, r);
            return r;
        }
        if op == ir.OP_PARAM {
            let r = fb.vregOf[v];
            if r != mir.NOREG { return r; }
            panic("backend: param v{v} has no register");
        }
        if op == ir.OP_PHI { return def(ref fb, f, v); }
    }
    def(ref fb, f, v)
}

fn addrOfSym(ref FB fb, view ir.Func f, int r, int v) {
    let sym = f.vSym[v];
    if f.vOp[v] == ir.OP_FUNCADDR {
        let l = fb.funcLabel.get(sym);
        if l >= 0 {
            emit2(ref fb, mir.M_LEA, 8, mir.regOp(r), mir.labelOp(l));
            return;
        }
        emit2(ref fb, mir.M_MOV, 8, mir.regOp(r), mir.gotOp(sym));
        return;
    }
    if isInternalGlobal(fb, f, v) {
        emit2(ref fb, mir.M_LEA, 8, mir.regOp(r), mir.symOp(sym, 0));
        return;
    }
    let l = fb.funcLabel.get(sym);
    if l >= 0 {
        emit2(ref fb, mir.M_LEA, 8, mir.regOp(r), mir.labelOp(l));
        return;
    }
    emit2(ref fb, mir.M_MOV, 8, mir.regOp(r), mir.gotOp(sym));
}

// immOk reports whether v is an integer constant usable as an imm32 for an
// operation of size sz; immVal is its value.
fn immOk(view ir.Func f, int v, int sz) : bool {
    let op = f.vOp[v];
    if op == ir.OP_UNDEF && !ir.isFloat(f.vType[v]) { return true; }
    if op != ir.OP_CONST || ir.isFloat(f.vType[v]) { return false; }
    var x = f.constInt(v);
    if sz < 8 { x = x86.toI32(x); }
    x86.fitsInt32(x)
}

fn immVal(view ir.Func f, int v, int sz) : int {
    if f.vOp[v] == ir.OP_UNDEF { return 0; }
    var x = f.constInt(v);
    if sz < 8 { x = x86.toI32(x); }
    x
}

// src returns an operand for v: an immediate (if allowed), a folded load's
// memory operand, a float constant from the pool (if mem allowed), or a
// register.
fn src(ref FB fb, view ir.Func f, int v, int sz, bool allowImm, bool allowMem) : mir.Opnd {
    if allowImm && immOk(f, v, sz) { return mir.immOp(immVal(f, v, sz)); }
    if allowMem {
        if isFoldedLoad(fb, f, v) { return addr(ref fb, f, f.vArgs[v][0]); }
        if f.vOp[v] == ir.OP_CONST && ir.isFloat(f.vType[v]) && eval.constBits(f, v) != 0 { return floatConstMem(ref fb, f, v); }
    }
    mir.regOp(reg(ref fb, f, v))
}

fn addr(ref FB fb, view ir.Func f, int p) : mir.Opnd {
    let am = matchAddr(fb, f, p, -1, false, List<bool>());
    addrFrom(ref fb, f, am)
}

fn addrTop(ref FB fb, view ir.Func f, int p) : mir.Opnd {
    let am = matchAddr(fb, f, p, p, true, List<bool>());
    addrFrom(ref fb, f, am)
}

fn foldable(view FB fb, view ir.Func f, int x) : bool { isCand(f, x) && fb.absorb[x] }

// addrFrom builds a memory operand, inserting LEAs for combinations x86
// cannot encode directly.
fn addrFrom(ref FB fb, view ir.Func f, view AddrMatch am) : mir.Opnd {
    var o = mir.memOp();
    o.scale = am.scale;
    o.disp = am.disp;
    if am.base >= 0 { o.base = reg(ref fb, f, am.base); }
    if am.index >= 0 { o.index = reg(ref fb, f, am.index); }
    if am.sym != "" {
        if o.base == mir.NOREG && o.index == mir.NOREG {
            o.sym = am.sym;
            return o;
        }
        let t = newReg(ref fb, ir.PTR);
        emit2(ref fb, mir.M_LEA, 8, mir.regOp(t), mir.symOp(am.sym, 0));
        return combineBase(ref fb, o, t);
    }
    if am.slot >= 0 {
        if o.base == mir.NOREG {
            o.frame = mir.F_SLOT;
            o.slot = am.slot;
            return o;
        }
        let t = newReg(ref fb, ir.PTR);
        emit2(ref fb, mir.M_LEA, 8, mir.regOp(t), mir.slotOp(am.slot, 0));
        return combineBase(ref fb, o, t);
    }
    if o.base == mir.NOREG && o.index != mir.NOREG && o.scale == 1 {
        o.base = o.index;
        o.index = mir.NOREG;
    }
    if o.base == mir.NOREG && o.index == mir.NOREG {
        // absolute address constant
        let t = newReg(ref fb, ir.PTR);
        movImm(ref fb, t, ir.I64, o.disp);
        o.base = t;
        o.disp = 0;
    }
    o
}

// combineBase adds register t to memory operand o (which has no symbol/frame).
fn combineBase(ref FB fb, view mir.Opnd o0, int t) : mir.Opnd {
    var o = o0;
    if o.index == mir.NOREG {
        o.index = o.base;
        o.scale = 1;
        o.base = t;
        return o;
    }
    // base + index both used: fold base into t
    let t2 = newReg(ref fb, ir.PTR);
    var m = mir.memOp();
    m.base = t;
    m.index = o.base;
    m.scale = 1;
    emit2(ref fb, mir.M_LEA, 8, mir.regOp(t2), m);
    o.base = t2;
    o
}

fn load(ref FB fb, int dst, int t, view mir.Opnd m) {
    if t == ir.I1 || t == ir.I8 {
        var ins = mir.mk(mir.M_MOVZX, 4, mir.regOp(dst), m);
        ins.sz2 = 1;
        emit(ref fb, ins);
    } else if t == ir.I16 {
        var ins = mir.mk(mir.M_MOVZX, 4, mir.regOp(dst), m);
        ins.sz2 = 2;
        emit(ref fb, ins);
    } else {
        emit2(ref fb, mir.M_MOV, ir.size(t), mir.regOp(dst), m);
    }
}

// storeVal stores value v (of type t) to memory m.
fn storeVal(ref FB fb, view ir.Func f, view mir.Opnd m, int v) {
    let t = f.vType[v];
    let sz = ir.size(t);
    let op = f.vOp[v];
    if op == ir.OP_VOP && f.vAuxInt[v] == ir.VOP_TO64 && fb.absorb[v] {
        // a to64 (to64Store): movq m64, xmm
        let r = reg(ref fb, f, f.vArgs[v][0]);
        var ins = mir.mk(mir.M_MOV, 8, m, mir.regOp(r));
        ins.sub = 1;
        emit(ref fb, ins);
        return;
    }
    if (op == ir.OP_CONST || op == ir.OP_UNDEF) && !ir.isVec(t) {
        var x = 0;
        if op == ir.OP_CONST {
            if ir.isFloat(t) {
                x = eval.constBits(f, v);
                if t == ir.F32 { x = x86.toI32(x); }
            } else {
                x = f.constInt(v);
            }
        }
        if x86.fitsInt32(x) {
            emit2(ref fb, mir.M_MOV, sz, m, mir.immOp(x));
            return;
        }
        if ir.isFloat(t) {
            let r = ref fb.mf.newVreg(mir.CLS_GPR);
            movImm(ref fb, r, ir.I64, x);
            emit2(ref fb, mir.M_MOV, sz, m, mir.regOp(r));
            return;
        }
    }
    let r = reg(ref fb, f, v);
    emit2(ref fb, mir.M_MOV, sz, m, mir.regOp(r));
}

// ---------------------------------------------------------------------------
// Conditions

fn intCond(int p) : int {
    if p == ir.PRED_EQ { return x86.COND_E; }
    if p == ir.PRED_NE { return x86.COND_NE; }
    if p == ir.PRED_SLT { return x86.COND_L; }
    if p == ir.PRED_SLE { return x86.COND_LE; }
    if p == ir.PRED_SGT { return x86.COND_G; }
    if p == ir.PRED_SGE { return x86.COND_GE; }
    if p == ir.PRED_ULT { return x86.COND_B; }
    if p == ir.PRED_ULE { return x86.COND_BE; }
    if p == ir.PRED_UGT { return x86.COND_A; }
    if p == ir.PRED_UGE { return x86.COND_AE; }
    panic("backend: bad int predicate {ir.predName(p)}");
    0
}

// fcmpSwap and fcmpCond are Go's fcmpPlan: whether to swap the operands
// of ucomis, and the condition.
fn fcmpSwap(int p) : bool {
    p == ir.PRED_FLT || p == ir.PRED_SLT || p == ir.PRED_ULT || p == ir.PRED_FLE || p == ir.PRED_SLE || p == ir.PRED_ULE
}

fn fcmpCond(int p) : mir.Cond {
    if p == ir.PRED_FEQ || p == ir.PRED_EQ { return mir.Cond { mode: mir.C_AND, c1: x86.COND_E, c2: x86.COND_NP }; }
    if p == ir.PRED_FNE || p == ir.PRED_NE { return mir.Cond { mode: mir.C_OR, c1: x86.COND_NE, c2: x86.COND_P }; }
    if p == ir.PRED_FGT || p == ir.PRED_SGT || p == ir.PRED_UGT { return mir.cond1(x86.COND_A); }
    if p == ir.PRED_FGE || p == ir.PRED_SGE || p == ir.PRED_UGE { return mir.cond1(x86.COND_AE); }
    if p == ir.PRED_FLT || p == ir.PRED_SLT || p == ir.PRED_ULT { return mir.cond1(x86.COND_A); }
    if p == ir.PRED_FLE || p == ir.PRED_SLE || p == ir.PRED_ULE { return mir.cond1(x86.COND_AE); }
    if p == ir.PRED_FUNO { return mir.cond1(x86.COND_P); }
    if p == ir.PRED_FORD { return mir.cond1(x86.COND_NP); }
    panic("backend: bad float predicate {ir.predName(p)}");
    mir.cond1(0)
}

fn ucomis(int t) : int { if t == ir.F32 { insts.UCOMISS } else { insts.UCOMISD } }

// cond emits the flag-setting instruction(s) for an I1 value and returns
// the condition under which it is true. Nothing that clobbers flags may be
// emitted between this and the consumer.
fn cond(ref FB fb, view ir.Func f, int c) : mir.Cond {
    if fb.arm64 { return arm64_isel.a64CondOf(ref fb, f, c); }
    if fb.absorb[c] && (f.vOp[c] == ir.OP_ICMP || f.vOp[c] == ir.OP_FCMP) { return emitCmp(ref fb, f, c); }
    let r = reg(ref fb, f, c);
    emit2(ref fb, mir.M_TEST, 1, mir.regOp(r), mir.regOp(r));
    mir.cond1(x86.COND_NE)
}

fn aluIns(int op, int sz, view mir.Opnd a, view mir.Opnd b) : mir.Inst {
    var ins = mir.mk(mir.M_ALU, sz, a, b);
    ins.sub = op;
    ins
}

fn sseIns(int op, view mir.Opnd a, view mir.Opnd b) : mir.Inst {
    var ins = mir.mk(mir.M_SSE, 0, a, b);
    ins.sse = op;
    ins
}

// emitCmp emits the compare for an ICmp/FCmp and returns its condition.
// All operand materialization happens before the compare itself.
fn emitCmp(ref FB fb, view ir.Func f, int c) : mir.Cond {
    var a = f.vArgs[c][0];
    var b = f.vArgs[c][1];
    if f.vOp[c] == ir.OP_FCMP {
        let pr = f.vAuxInt[c];
        let ce = fcmpCond(pr);
        if fcmpSwap(pr) {
            let x = a;
            a = b;
            b = x;
        }
        let ra = reg(ref fb, f, a);
        let ob = src(ref fb, f, b, 8, false, true);
        emit(ref fb, sseIns(ucomis(f.vType[a]), mir.regOp(ra), ob));
        return ce;
    }
    var p = f.vAuxInt[c];
    let sz = ir.size(f.vType[a]);
    // put the constant / memory operand second
    let aImm = immOk(f, a, sz);
    if aImm && !immOk(f, b, sz) {
        let x = a;
        a = b;
        b = x;
        p = ir.swapped(p);
    } else if isFoldedLoad(fb, f, a) && !immOk(f, b, sz) {
        // cmp [mem], reg is fine
        let ma = addr(ref fb, f, f.vArgs[a][0]);
        let rb = reg(ref fb, f, b);
        emit(ref fb, aluIns(insts.CMP, sz, ma, mir.regOp(rb)));
        return mir.cond1(intCond(p));
    }
    if immOk(f, b, sz) && immVal(f, b, sz) == 0 && (p == ir.PRED_EQ || p == ir.PRED_NE || p == ir.PRED_SLT || p == ir.PRED_SGE) {
        if isFoldedLoad(fb, f, a) {
            let oa = addr(ref fb, f, f.vArgs[a][0]);
            emit(ref fb, aluIns(insts.CMP, sz, oa, mir.immOp(0)));
        } else {
            let ra = reg(ref fb, f, a);
            emit2(ref fb, mir.M_TEST, sz, mir.regOp(ra), mir.regOp(ra));
        }
        if p == ir.PRED_SLT { return mir.cond1(x86.COND_S); }
        if p == ir.PRED_SGE { return mir.cond1(x86.COND_NS); }
        return mir.cond1(intCond(p));
    }
    var oa = mir.noOp();
    if isFoldedLoad(fb, f, a) { oa = addr(ref fb, f, f.vArgs[a][0]); } else { oa = mir.regOp(reg(ref fb, f, a)); }
    var ob = src(ref fb, f, b, sz, true, oa.kind == mir.O_REG);
    if immOk(f, b, sz) && ob.kind == mir.O_IMM { ob = mir.immOp(normImm(immVal(f, b, sz), sz)); }
    emit(ref fb, aluIns(insts.CMP, sz, oa, ob));
    mir.cond1(intCond(p))
}

fn normImm(int x, int sz) : int {
    if sz == 1 { return x86.toI8(x); }
    if sz == 2 { return x86.toI16(x); }
    x
}

// setcc materializes a condition into an I1 register.
fn setcc(ref FB fb, int r, view mir.Cond ce) {
    if ce.mode == mir.C_SINGLE {
        var ins = mir.mk1(mir.M_SETCC, 1, mir.regOp(r));
        ins.cc = ce.c1;
        emit(ref fb, ins);
        return;
    }
    let t = ref fb.mf.newVreg(mir.CLS_GPR);
    var i1 = mir.mk1(mir.M_SETCC, 1, mir.regOp(r));
    i1.cc = ce.c1;
    emit(ref fb, i1);
    var i2 = mir.mk1(mir.M_SETCC, 1, mir.regOp(t));
    i2.cc = ce.c2;
    emit(ref fb, i2);
    var op = insts.AND;
    if ce.mode == mir.C_OR { op = insts.OR; }
    emit(ref fb, aluIns(op, 4, mir.regOp(r), mir.regOp(t)));
}

// ---------------------------------------------------------------------------
// Function body

fn build(ref FB fb, view ir.Func f) {
    analyze(ref fb, f);
    for b in fb.order {
        for v in f.bValues[b] {
            if f.vType[v] == ir.I32X8 { fb.mf.avx = true; }
        }
    }
    // Allocas get frame slots; those the plan puts in one group share one,
    // made at the group's first alloca.
    var groupSlot = util.ints(fb.plan.gSize.len(), -1);
    for v in f.bValues[f.entry()] {
        if f.vOp[v] == ir.OP_ALLOCA {
            var size = f.vAuxInt[v];
            var align = f.vAux2[v];
            if size <= 0 { size = 1; }
            if align <= 0 { align = 1; }
            if align & (align - 1) != 0 { panic("{f.name}: alloca alignment {align} is not a power of two"); }
            let g = if v < fb.plan.group.len() { fb.plan.group[v] } else { -1 };
            if g < 0 {
                fb.allocas[v] = ref fb.mf.newSlot(size, align);
            } else {
                if groupSlot[g] < 0 { groupSlot[g] = ref fb.mf.newSlot(fb.plan.gSize[g], fb.plan.gAlign[g]); }
                fb.allocas[v] = groupSlot[g];
            }
        }
    }
    // Prologue block (parameter moves) then one block per IR block.
    let pro = ref fb.mf.newBlockH(0, "prologue");
    ref fb.mf.blocks.push(pro);
    for b in fb.order {
        let mb = ref fb.mf.newBlockH(fb.mf.blocks.len(), "b{b}");
        fb.mblk[b] = mb;
        ref fb.mf.blocks.push(mb);
    }
    fb.mf.bl[pro].term = mir.jmpTerm(fb.mblk[f.entry()]);
    fb.cur = pro;
    fb.curPos = f.pos;
    isel_call.lowerParams(ref fb, f);
    for b in fb.order {
        fb.cur = fb.mblk[b];
        for v in f.bValues[b] {
            let ch = fb.chainOf[v];
            if ch >= 0 {
                // a carry chain is emitted at its last member
                if fb.chains[ch].at == v {
                    fb.curPos = f.vPos[v];
                    isel_carry.emitChain(ref fb, f, ch);
                }
                continue;
            }
            if fb.absorb[v] || fb.early[v] { continue; }
            if fb.nuses[v] == 0 && !ir.hasSideEffects(f.vOp[v]) { continue; }
            fb.curPos = f.vPos[v];
            value(ref fb, f, v);
        }
        if f.bControls[b].len() > 0 && ir.posKnown(f.vPos[f.bControls[b][0]]) { fb.curPos = f.vPos[f.bControls[b][0]]; }
        terminator(ref fb, f, b);
        if ir.posKnown(f.bPos[b]) { fb.mf.bl[fb.cur].term.pos = f.bPos[b]; } else { fb.mf.bl[fb.cur].term.pos = fb.curPos; }
    }
    fb.curPos = 0;
    isel_call.phiCopies(ref fb, f);
}

fn terminator(ref FB fb, view ir.Func f, int b) {
    let mb = fb.cur;
    let kind = f.bKind[b];
    if kind == ir.BLOCK_PLAIN {
        fb.mf.bl[mb].term = mir.jmpTerm(fb.mblk[f.bSuccs[b][0]]);
    } else if kind == ir.BLOCK_IF {
        let ce = cond(ref fb, f, f.bControls[b][0]);
        var t = mir.newTerm(mir.T_BR);
        t.cond = ce;
        ref t.succs.push(fb.mblk[f.bSuccs[b][0]]);
        ref t.succs.push(fb.mblk[f.bSuccs[b][1]]);
        fb.mf.bl[mb].term = mem.take(t);
    } else if kind == ir.BLOCK_RET {
        if fb.arm64 { arm64_call.a64LowerReturn(ref fb, f, b); } else { isel_call.lowerReturn(ref fb, f, b); }
    } else if kind == ir.BLOCK_UNREACHABLE {
        fb.mf.bl[mb].term = mir.newTerm(mir.T_UNREACHABLE);
    } else if kind == ir.BLOCK_SWITCH {
        let c = f.bControls[b][0];
        let sz = ir.size(f.vType[c]);
        let r = reg(ref fb, f, c);
        var t = mir.newTerm(mir.T_SWITCH);
        for x in f.bSwitchVals[b] { ref t.vals.push(ir.normInt(f.vType[c], x)); }
        for s in f.bSuccs[b] { ref t.succs.push(fb.mblk[s]); }
        let t1 = ref fb.mf.newVreg(mir.CLS_GPR);
        let t2 = ref fb.mf.newVreg(mir.CLS_GPR);
        fb.mf.noSpill[t1] = true;
        fb.mf.noSpill[t2] = true;
        t.reg = r;
        t.sz = sz;
        if fb.arm64 {
            t.zero = arm64_isel.zeroFrom(f, c);
        } else if f.vOp[c] == ir.OP_ZEXT && f.vType[c] == ir.I32 && ir.size(f.vType[f.vArgs[c][0]]) < 4 {
            t.zero = 8 * ir.size(f.vType[f.vArgs[c][0]]); // a movzx
        }
        t.t1 = t1;
        t.t2 = t2;
        fb.mf.bl[mb].term = mem.take(t);
    } else {
        panic("{f.name}: b{b}: unknown block kind {kind}");
    }
}

// ---------------------------------------------------------------------------
// Values

fn value(ref FB fb, view ir.Func f, int v) {
    if fb.arm64 {
        arm64_isel.a64Value(ref fb, f, v);
        return;
    }
    let op = f.vOp[v];
    if op == ir.OP_COPY {
        let d = def(ref fb, f, v);
        let s = reg(ref fb, f, f.vArgs[v][0]);
        copy(ref fb, d, s);
    } else if op == ir.OP_VOP {
        genVop(ref fb, f, v);
    } else if op == ir.OP_CLZ || op == ir.OP_CTZ || op == ir.OP_BSWAP {
        genBits(ref fb, f, v);
    } else if f.vType[v] == ir.I32X8 && (op == ir.OP_ADD || op == ir.OP_SUB || (op >= ir.OP_AND && op <= ir.OP_ASHR) || op == ir.OP_VSHUFFLE) {
        genVecInt8(ref fb, f, v);
    } else if ir.isIntVec(f.vType[v]) && (op == ir.OP_ADD || op == ir.OP_SUB || (op >= ir.OP_AND && op <= ir.OP_ASHR) || op == ir.OP_VSHUFFLE) {
        genVecInt(ref fb, f, v);
    } else if fb.mulPair[v] >= 0 {
        // a Mul and UMulH pair: one MUL makes both halves (isel_carry)
        isel_carry.genMulWide(ref fb, f, v);
    } else if (op >= ir.OP_ADD && op <= ir.OP_MUL) || (op >= ir.OP_AND && op <= ir.OP_NOT) {
        let d = def(ref fb, f, v);
        genArith(ref fb, f, v, d);
    } else if op >= ir.OP_SDIV && op <= ir.OP_UREM {
        genDiv(ref fb, f, v);
    } else if op >= ir.OP_FADD && op <= ir.OP_FMAX {
        if ir.isVec(f.vType[v]) { genVecArith(ref fb, f, v); } else { genFloat(ref fb, f, v); }
    } else if op >= ir.OP_VBUILD && op <= ir.OP_VEXTRACT && (f.vType[v] == ir.I32X8 || (op == ir.OP_VEXTRACT && f.vType[f.vArgs[v][0]] == ir.I32X8)) {
        genVec8(ref fb, f, v);
    } else if op >= ir.OP_VBUILD && op <= ir.OP_VEXTRACT {
        genVec(ref fb, f, v);
    } else if op == ir.OP_CPUID {
        genCpuid(ref fb, f, v);
    } else if op == ir.OP_STACKALLOC {
        genStackAlloc(ref fb, f, v);
    } else if op == ir.OP_ICMP || op == ir.OP_FCMP {
        let d = def(ref fb, f, v);
        let c = emitCmp(ref fb, f, v);
        setcc(ref fb, d, c);
    } else if op >= ir.OP_SEXT && op <= ir.OP_BITCAST {
        genConv(ref fb, f, v);
    } else if op == ir.OP_SELECT {
        genSelect(ref fb, f, v);
    } else if op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD {
        let d = def(ref fb, f, v);
        let m = addr(ref fb, f, f.vArgs[v][0]);
        load(ref fb, d, f.vType[v], m);
    } else if op == ir.OP_STORE {
        let m = addr(ref fb, f, f.vArgs[v][0]);
        storeVal(ref fb, f, m, f.vArgs[v][1]);
    } else if op == ir.OP_PTRADD {
        let d = def(ref fb, f, v);
        let m = addrTop(ref fb, f, v);
        emit2(ref fb, mir.M_LEA, 8, mir.regOp(d), m);
    } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
        isel_call.genMem(ref fb, f, v);
    } else if op == ir.OP_CALL || op == ir.OP_CALLIND {
        isel_call.lowerCall(ref fb, f, v);
    } else if op == ir.OP_ATOMICSTORE {
        let a1 = f.vArgs[v][1];
        let at = f.vType[a1];
        let m = addr(ref fb, f, f.vArgs[v][0]);
        var t = newReg(ref fb, at);
        valueInto(ref fb, f, t, a1);
        if ir.isFloat(at) {
            let g = ref fb.mf.newVreg(mir.CLS_GPR);
            emit2(ref fb, mir.M_MOV, ir.size(at), mir.regOp(g), mir.regOp(t));
            t = g;
        }
        emit2(ref fb, mir.M_XCHG, ir.size(at), m, mir.regOp(t));
    } else if op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG {
        if ir.isFloat(f.vType[v]) { panic("{f.name}: v{v}: float atomic"); }
        let m = addr(ref fb, f, f.vArgs[v][0]);
        let d = def(ref fb, f, v);
        valueInto(ref fb, f, d, f.vArgs[v][1]);
        var mop = mir.M_XADD;
        if op == ir.OP_ATOMICXCHG { mop = mir.M_XCHG; }
        emit2(ref fb, mop, ir.size(f.vType[v]), m, mir.regOp(d));
    } else if op == ir.OP_ATOMICCAS {
        let t = f.vType[f.vArgs[v][1]];
        let m = addr(ref fb, f, f.vArgs[v][0]);
        let nw = reg(ref fb, f, f.vArgs[v][2]);
        let exp = reg(ref fb, f, f.vArgs[v][1]);
        copy(ref fb, mir.R_RAX, exp);
        var ins = mir.mk(mir.M_CMPXCHG, ir.size(t), m, mir.regOp(nw));
        ref ins.uses.push(mir.R_RAX);
        ref ins.defs.push(mir.R_RAX);
        emit(ref fb, ins);
        let d = def(ref fb, f, v);
        var sc = mir.mk1(mir.M_SETCC, 1, mir.regOp(d));
        sc.cc = x86.COND_E;
        emit(ref fb, sc);
    } else if op == ir.OP_FENCE {
        emit(ref fb, mir.mk0(mir.M_MFENCE, 0));
    } else if op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR {
        let d = def(ref fb, f, v);
        addrOfSym(ref fb, f, d, v);
    } else if op == ir.OP_UMULH {
        genMulHi(ref fb, f, v);
    } else if op == ir.OP_PHI || op == ir.OP_PARAM || op == ir.OP_CONST || op == ir.OP_UNDEF || op == ir.OP_ALLOCA {
        // handled elsewhere
    } else {
        panic("{f.name}: v{v} ({ir.opName(op)}): unsupported op {ir.opName(op)}");
    }
}

// valueInto puts v into register d (copying or materializing).
fn valueInto(ref FB fb, view ir.Func f, int d, int v) {
    if f.vOp[v] == ir.OP_CONST || f.vOp[v] == ir.OP_UNDEF {
        constInto(ref fb, f, d, v);
        return;
    }
    let r = reg(ref fb, f, v);
    copy(ref fb, d, r);
}

fn alu(ref FB fb, int op, int sz, int d, view mir.Opnd b) { emit(ref fb, aluIns(op, sz, mir.regOp(d), b)); }

fn unaryIns(int op, int sz, view mir.Opnd a, view mir.Opnd b) : mir.Inst {
    var ins = mir.mk(mir.M_UNARY, sz, a, b);
    ins.sub = op;
    ins
}

fn shiftImm(ref FB fb, int op, int sz, int d, int n) {
    if n == 0 { return; }
    var ins = mir.mk(mir.M_SHIFT, sz, mir.regOp(d), mir.immOp(n));
    ins.sub = op;
    emit(ref fb, ins);
}

fn movzx(int sz2, view mir.Opnd a, view mir.Opnd b) : mir.Inst {
    var ins = mir.mk(mir.M_MOVZX, 4, a, b);
    ins.sz2 = sz2;
    ins
}

fn movsx(int sz, int sz2, view mir.Opnd a, view mir.Opnd b) : mir.Inst {
    var ins = mir.mk(mir.M_MOVSX, sz, a, b);
    ins.sz2 = sz2;
    ins
}

// genArith emits integer arithmetic for v into d.
fn genArith(ref FB fb, view ir.Func f, int v, int d) {
    let t = f.vType[v];
    let sz = aluSize(t);
    let op = f.vOp[v];
    if t == ir.I1 {
        // keep I1 values 0/1: arithmetic is modulo 2
        var o = 0;
        if op == ir.OP_ADD || op == ir.OP_SUB {
            o = insts.XOR;
        } else if op == ir.OP_MUL {
            o = insts.AND;
        } else if op == ir.OP_NEG {
            valueInto(ref fb, f, d, f.vArgs[v][0]);
            return;
        } else {
            o = -1;
        }
        if o >= 0 {
            let ob = src(ref fb, f, f.vArgs[v][1], 4, true, false);
            valueInto(ref fb, f, d, f.vArgs[v][0]);
            alu(ref fb, o, 4, d, ob);
            return;
        }
    }
    if op == ir.OP_NEG {
        valueInto(ref fb, f, d, f.vArgs[v][0]);
        emit(ref fb, unaryIns(insts.NEG, sz, mir.regOp(d), mir.noOp()));
        return;
    }
    if op == ir.OP_NOT {
        valueInto(ref fb, f, d, f.vArgs[v][0]);
        if t == ir.I1 { alu(ref fb, insts.XOR, 4, d, mir.immOp(1)); } else { emit(ref fb, unaryIns(insts.NOT, sz, mir.regOp(d), mir.noOp())); }
        return;
    }
    if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR {
        genShift(ref fb, f, v, d);
        return;
    }
    var a = f.vArgs[v][0];
    var b = f.vArgs[v][1];
    if ir.isCommutative(op) {
        if (immOk(f, a, sz) && !immOk(f, b, sz)) || isFoldedLoad(fb, f, a) {
            let x = a;
            a = b;
            b = x;
        }
    }
    if op == ir.OP_ADD {
        let sc = addScaledArg(fb, f, v, List<bool>());
        if sc >= 0 {
            let x = scaleOf(f, sc);
            let s = scaleOfS(f, sc);
            var other = f.vArgs[v][0];
            if other == sc { other = f.vArgs[v][1]; }
            var m = mir.memBase(reg(ref fb, f, other), 0);
            m.index = reg(ref fb, f, x);
            m.scale = s;
            emit2(ref fb, mir.M_LEA, sz, mir.regOp(d), m);
            return;
        }
        if immOk(f, b, sz) {
            let x = immVal(f, b, sz);
            let ra = reg(ref fb, f, a);
            if x == 0 {
                copy(ref fb, d, ra);
                return;
            }
            emit2(ref fb, mir.M_LEA, sz, mir.regOp(d), mir.memBase(ra, x));
            return;
        }
        if isFoldedLoad(fb, f, b) {
            valueInto(ref fb, f, d, a);
            let m = addr(ref fb, f, f.vArgs[b][0]);
            alu(ref fb, insts.ADD, sz, d, m);
            return;
        }
        let ra = reg(ref fb, f, a);
        let rb = reg(ref fb, f, b);
        var m = mir.memBase(ra, 0);
        m.index = rb;
        m.scale = 1;
        emit2(ref fb, mir.M_LEA, sz, mir.regOp(d), m);
        return;
    }
    if op == ir.OP_SUB {
        if immOk(f, b, sz) && x86.fitsInt32(-immVal(f, b, sz)) {
            let x = immVal(f, b, sz);
            let ra = reg(ref fb, f, a);
            if x == 0 {
                copy(ref fb, d, ra);
                return;
            }
            emit2(ref fb, mir.M_LEA, sz, mir.regOp(d), mir.memBase(ra, -x));
            return;
        }
        if immOk(f, a, sz) && immVal(f, a, sz) == 0 {
            valueInto(ref fb, f, d, b);
            emit(ref fb, unaryIns(insts.NEG, sz, mir.regOp(d), mir.noOp()));
            return;
        }
        let ob = src(ref fb, f, b, sz, true, true);
        valueInto(ref fb, f, d, a);
        alu(ref fb, insts.SUB, sz, d, ob);
        return;
    }
    if op == ir.OP_MUL {
        if f.vOp[b] == ir.OP_CONST {
            var c = f.constInt(b);
            if sz == 4 { c = x86.toI32(c); }
            if mulConst(ref fb, f, d, a, c, sz) { return; }
        }
        let ob = src(ref fb, f, b, sz, false, true);
        valueInto(ref fb, f, d, a);
        emit2(ref fb, mir.M_IMUL2, sz, mir.regOp(d), ob);
        return;
    }
    if op == ir.OP_AND {
        if f.vOp[b] == ir.OP_CONST {
            var c = f.constInt(b);
            if ir.size(t) < 8 { c = c & 4294967295; }
            if c == 255 && ir.size(t) > 1 {
                let r = reg(ref fb, f, a);
                emit(ref fb, movzx(1, mir.regOp(d), mir.regOp(r)));
                return;
            }
            if c == 65535 && ir.size(t) > 2 {
                let r = reg(ref fb, f, a);
                emit(ref fb, movzx(2, mir.regOp(d), mir.regOp(r)));
                return;
            }
            if c == 4294967295 && ir.size(t) == 8 {
                let r = reg(ref fb, f, a);
                emit(ref fb, movzx(4, mir.regOp(d), mir.regOp(r)));
                return;
            }
        }
        let ob = src(ref fb, f, b, sz, true, true);
        valueInto(ref fb, f, d, a);
        alu(ref fb, insts.AND, sz, d, ob);
        return;
    }
    if op == ir.OP_OR || op == ir.OP_XOR {
        let x = rotateOf(fb, f, v);
        if x >= 0 && fb.absorb[f.vArgs[v][0]] && fb.absorb[f.vArgs[v][1]] {
            valueInto(ref fb, f, d, x);
            shiftImm(ref fb, insts.ROR, sz, d, rotateCount(f, v));
            return;
        }
        if op == ir.OP_XOR && f.vOp[b] == ir.OP_CONST && f.constInt(b) == -1 && t != ir.I1 {
            valueInto(ref fb, f, d, a);
            emit(ref fb, unaryIns(insts.NOT, sz, mir.regOp(d), mir.noOp()));
            return;
        }
        let ob = src(ref fb, f, b, sz, true, true);
        valueInto(ref fb, f, d, a);
        var aop = insts.OR;
        if op == ir.OP_XOR { aop = insts.XOR; }
        alu(ref fb, aop, sz, d, ob);
        return;
    }
    panic("genArith: {ir.opName(op)}");
}

// mulConst emits d = a*c using shifts/LEA/imul-imm; reports success.
fn mulConst(ref FB fb, view ir.Func f, int d, int a, int c, int sz) : bool {
    if c == 0 {
        movImm(ref fb, d, ir.I32, 0);
        return true;
    }
    if c == 1 {
        valueInto(ref fb, f, d, a);
        return true;
    }
    if c == -1 {
        valueInto(ref fb, f, d, a);
        emit(ref fb, unaryIns(insts.NEG, sz, mir.regOp(d), mir.noOp()));
        return true;
    }
    if c == 3 || c == 5 || c == 9 {
        let ra = reg(ref fb, f, a);
        var m = mir.memBase(ra, 0);
        m.index = ra;
        m.scale = c - 1;
        emit2(ref fb, mir.M_LEA, sz, mir.regOp(d), m);
        return true;
    }
    if c > 0 && (c & (c - 1)) == 0 {
        valueInto(ref fb, f, d, a);
        shiftImm(ref fb, insts.SHL, sz, d, eval.tz64(c));
        return true;
    }
    if x86.fitsInt32(c) {
        let r = reg(ref fb, f, a);
        var ins = mir.mk(mir.M_IMUL3, sz, mir.regOp(d), mir.regOp(r));
        ins.imm = c;
        emit(ref fb, ins);
        return true;
    }
    false
}

fn shiftPrep(ref FB fb, view ir.Func f, int v, int d, bool small) {
    let t = f.vType[v];
    let a = f.vArgs[v][0];
    if f.vOp[v] == ir.OP_LSHR && small {
        let r = reg(ref fb, f, a);
        emit(ref fb, movzx(ir.size(t), mir.regOp(d), mir.regOp(r)));
    } else if f.vOp[v] == ir.OP_ASHR && small {
        let r = reg(ref fb, f, a);
        emit(ref fb, movsx(4, ir.size(t), mir.regOp(d), mir.regOp(r)));
    } else {
        valueInto(ref fb, f, d, a);
    }
}

fn genShift(ref FB fb, view ir.Func f, int v, int d) {
    let t = f.vType[v];
    let a = f.vArgs[v][0];
    let cnt = f.vArgs[v][1];
    let nbits = ir.bits(t);
    if t == ir.I1 {
        valueInto(ref fb, f, d, a);
        return;
    }
    let sz = aluSize(t);
    let small = t == ir.I8 || t == ir.I16;
    var op = insts.SHL;
    if f.vOp[v] == ir.OP_LSHR { op = insts.SHR; } else if f.vOp[v] == ir.OP_ASHR { op = insts.SAR; }
    if f.vOp[cnt] == ir.OP_CONST {
        var n = f.vAuxInt[cnt] & (nbits - 1);
        if f.vType[cnt] != ir.I64 { n = eval.mask(f.vType[cnt], f.vAuxInt[cnt]) & (nbits - 1); }
        shiftPrep(ref fb, f, v, d, small);
        shiftImm(ref fb, op, sz, d, n);
        return;
    }
    let rc = reg(ref fb, f, cnt);
    shiftPrep(ref fb, f, v, d, small);
    copy(ref fb, mir.R_RCX, rc);
    if small { alu(ref fb, insts.AND, 4, mir.R_RCX, mir.immOp(nbits - 1)); }
    var ins = mir.mk1(mir.M_SHIFT, sz, mir.regOp(d));
    ins.sub = op;
    ref ins.uses.push(mir.R_RCX);
    emit(ref fb, ins);
}

// extend32 returns a register holding v extended to 32 bits.
fn extend32(ref FB fb, view ir.Func f, int v, bool signed) : int {
    let r = reg(ref fb, f, v);
    let t = f.vType[v];
    if ir.size(t) >= 4 { return r; }
    let d = ref fb.mf.newVreg(mir.CLS_GPR);
    if t == ir.I1 {
        emit(ref fb, movzx(1, mir.regOp(d), mir.regOp(r)));
    } else if signed {
        emit(ref fb, movsx(4, ir.size(t), mir.regOp(d), mir.regOp(r)));
    } else {
        emit(ref fb, movzx(ir.size(t), mir.regOp(d), mir.regOp(r)));
    }
    d
}

fn l1(int a) : List<int> {
    var l = List<int>();
    ref l.push(a);
    l
}

fn l2(int a, int b) : List<int> {
    var l = List<int>();
    ref l.push(a);
    ref l.push(b);
    l
}

fn callIns(int op, int sz, view mir.Opnd b, view List<int> uses, view List<int> defs) : mir.Inst {
    var ins = mir.mk(op, sz, mir.noOp(), b);
    for u in uses { ref ins.uses.push(u); }
    for x in defs { ref ins.defs.push(x); }
    ins
}

fn genDiv(ref FB fb, view ir.Func f, int v) {
    let t = f.vType[v];
    let op = f.vOp[v];
    let signed = op == ir.OP_SDIV || op == ir.OP_SREM;
    let rem = op == ir.OP_SREM || op == ir.OP_UREM;
    let d = def(ref fb, f, v);
    let b = f.vArgs[v][1];
    if f.vOp[b] == ir.OP_CONST && t != ir.I1 {
        if divConst(ref fb, f, v, d, f.constInt(b)) { return; }
    }
    let sz = aluSize(t);
    let ra = extend32(ref fb, f, f.vArgs[v][0], signed);
    let rb = extend32(ref fb, f, f.vArgs[v][1], signed);
    copy(ref fb, mir.R_RAX, ra);
    if signed {
        emit(ref fb, callIns(mir.M_CQO, sz, mir.noOp(), l1(mir.R_RAX), l1(mir.R_RDX)));
    } else {
        emit(ref fb, mir.mk1(mir.M_ZERO, 4, mir.regOp(mir.R_RDX)));
    }
    var dop = insts.DIV;
    if signed { dop = insts.IDIV; }
    var ins = callIns(mir.M_UNARY, sz, mir.regOp(rb), l2(mir.R_RAX, mir.R_RDX), l2(mir.R_RAX, mir.R_RDX));
    ins.sub = dop;
    emit(ref fb, ins);
    if rem { copy(ref fb, d, mir.R_RDX); } else { copy(ref fb, d, mir.R_RAX); }
}

// genMulHi lowers UMulH to MUL, which leaves the 128-bit product of RAX
// and its operand in RDX:RAX; a folded load is MUL's memory operand.
fn genMulHi(ref FB fb, view ir.Func f, int v) {
    let d = def(ref fb, f, v);
    mulRDXRAX(ref fb, f, f.vArgs[v][0], f.vArgs[v][1]);
    copy(ref fb, d, mir.R_RDX);
}

// mulRDXRAX emits MUL for x * y, leaving the product in RDX:RAX. The
// operand with fewer other uses goes into RAX, where it can live (its
// register coalesces with RAX) without a copy; a folded load is the
// memory operand.
fn mulRDXRAX(ref FB fb, view ir.Func f, int x0, int y0) {
    var x = x0;
    var y = y0;
    if isFoldedLoad(fb, f, x) || (!isFoldedLoad(fb, f, y) && fb.nuses[y] < fb.nuses[x]) {
        x = y0;
        y = x0;
    }
    let ra = reg(ref fb, f, x);
    let ob = src(ref fb, f, y, 8, false, true);
    copy(ref fb, mir.R_RAX, ra);
    var ins = callIns(mir.M_UNARY, 8, ob, l1(mir.R_RAX), l2(mir.R_RAX, mir.R_RDX));
    ins.sub = insts.MUL;
    emit(ref fb, ins);
}

// divConst lowers division by a constant without a div instruction where
// profitable. Reports whether it handled v.
fn divConst(ref FB fb, view ir.Func f, int v, int d, int c) : bool {
    let t = f.vType[v];
    let op = f.vOp[v];
    let signed = op == ir.OP_SDIV || op == ir.OP_SREM;
    let rem = op == ir.OP_SREM || op == ir.OP_UREM;
    let nb = ir.bits(t);
    let uc = eval.mask(t, c);
    if uc == 0 { return false; }
    let sz = aluSize(t);
    if !signed {
        let k = eval.isPow2(uc);
        if k >= 0 {
            if rem {
                let ra = reg(ref fb, f, f.vArgs[v][0]);
                let mask = uc - 1;
                if x86.fitsInt32(mask) {
                    copy(ref fb, d, ra);
                    alu(ref fb, insts.AND, sz, d, mir.immOp(mask));
                } else {
                    let m = ref fb.mf.newVreg(mir.CLS_GPR);
                    movImm(ref fb, m, ir.I64, mask);
                    copy(ref fb, d, ra);
                    alu(ref fb, insts.AND, sz, d, mir.regOp(m));
                }
                return true;
            }
            let ra = extend32(ref fb, f, f.vArgs[v][0], false);
            copy(ref fb, d, ra);
            shiftImm(ref fb, insts.SHR, sz, d, k);
            return true;
        }
        if nb == 32 || nb == 64 {
            udivMagic(ref fb, f, v, d, uc, rem);
            return true;
        }
        return false;
    }
    let sc = ir.normInt(t, c);
    if sc == 1 || sc == -1 || sc == eval.MIN_INT || (nb == 32 && sc == -2147483648) { return false; }
    if nb != 32 && nb != 64 { return false; }
    var abs = sc;
    if abs < 0 { abs = -abs; }
    let k = eval.isPow2(abs);
    if k >= 0 && abs > 0 {
        // q = (x + ((x >> (n-1)) >>> (n-k))) >> k
        let x = reg(ref fb, f, f.vArgs[v][0]);
        let tmp = ref fb.mf.newVreg(mir.CLS_GPR);
        copy(ref fb, tmp, x);
        shiftImm(ref fb, insts.SAR, sz, tmp, nb - 1);
        shiftImm(ref fb, insts.SHR, sz, tmp, nb - k);
        var m = mir.memBase(tmp, 0);
        m.index = x;
        m.scale = 1;
        let biased = ref fb.mf.newVreg(mir.CLS_GPR);
        emit2(ref fb, mir.M_LEA, sz, mir.regOp(biased), m);
        if rem {
            // r = x - (biased & -2^k)
            let mk = -(1 << k);
            if x86.fitsInt32(mk) {
                alu(ref fb, insts.AND, sz, biased, mir.immOp(mk));
            } else {
                let mr = ref fb.mf.newVreg(mir.CLS_GPR);
                movImm(ref fb, mr, ir.I64, mk);
                alu(ref fb, insts.AND, sz, biased, mir.regOp(mr));
            }
            copy(ref fb, d, x);
            alu(ref fb, insts.SUB, sz, d, mir.regOp(biased));
            return true;
        }
        copy(ref fb, d, biased);
        shiftImm(ref fb, insts.SAR, sz, d, k);
        if sc < 0 { emit(ref fb, unaryIns(insts.NEG, sz, mir.regOp(d), mir.noOp())); }
        return true;
    }
    sdivMagic(ref fb, f, v, d, sc, rem);
    true
}

// bitLen is bits.Len64.
fn bitLen(int x) : int {
    var n = 0;
    var y = x;
    while y != 0 {
        y = eval.lshr(y, 1);
        n += 1;
    }
    n
}

// div128 is the quotient of (hi << 64 | lo) / d for hi < d (bits.Div64).
fn div128(int hi0, int lo0, int d) : int {
    var hi = hi0;
    var lo = lo0;
    var q = 0;
    var i = 0;
    while i < 64 {
        // shift (hi, lo) left by one; the bit shifted out of hi matters
        let top = hi < 0;
        hi = (hi << 1) | eval.lshr(lo, 63);
        lo = lo << 1;
        q = q << 1;
        if top || eval.uge(hi, d) {
            hi = hi - d;
            q = q | 1;
        }
        i += 1;
    }
    q
}

// fitMagic looks for m = ceil(2^(nb+s) / c) below 2^nb with
// floor(x / c) = mulhi(x, m) >> s for every x < 2^(nb-pre) (Granlund and
// Montgomery's round-up method: m*c - 2^(nb+s) <= 2^(s+pre)). It returns
// m and sets s, or returns 0 when no s in 0..bitLen(c-1) works.
fn fitMagic(int c, int nb, int pre, ref int s) : int {
    let l = bitLen(c - 1);
    var k = 0;
    while k < l {
        var q = 0;
        if nb == 64 {
            q = div128(eval.shl(1, k), 0, c);
        } else {
            q = eval.udiv(eval.shl(1, 32 + k), c);
        }
        // the remainder: the low 64 bits of 2^(nb+k) - q*c
        var rr = 0;
        if nb == 64 { rr = 0 - q * c; } else { rr = eval.shl(1, 32 + k) - q * c; }
        let fits = q != -1 && (nb == 64 || eval.ult(q + 1, 4294967296));
        if rr != 0 && fits && k + pre < 63 && !eval.ugt(c - rr, eval.shl(1, k + pre)) {
            s = k;
            return q + 1;
        }
        k += 1;
    }
    0
}

// udivMagic: unsigned division by a non-power-of-two constant (32/64-bit).
// A multiplier that fits in nb bits needs no fix-up (q = mulhi(x, m) >>
// s); for an even c, shifting x right by c's trailing zeros first often
// makes one fit (x / 100 = mulhi(x >> 2, m) >> 2); else the nb+1-bit
// multiplier takes the add-back sequence.
fn udivMagic(ref FB fb, view ir.Func f, int v, int d, int c, bool rem) {
    let t = f.vType[v];
    let nb = ir.bits(t);
    let sz = aluSize(t);
    let x = reg(ref fb, f, f.vArgs[v][0]);
    if c > 0 {
        var s = 0;
        var pre = 0;
        var m = fitMagic(c, nb, 0, ref s);
        if m == 0 && c & 1 == 0 {
            while eval.lshr(c, pre) & 1 == 0 { pre += 1; }
            m = fitMagic(eval.lshr(c, pre), nb, pre, ref s);
        }
        if m != 0 {
            let xs = ref fb.mf.newVreg(mir.CLS_GPR);
            if nb == 32 {
                emit(ref fb, movzx(4, mir.regOp(xs), mir.regOp(x)));
            } else {
                copy(ref fb, xs, x);
            }
            if pre > 0 { shiftImm(ref fb, insts.SHR, 8, xs, pre); }
            let mr = ref fb.mf.newVreg(mir.CLS_GPR);
            movImm(ref fb, mr, ir.I64, m);
            let q = ref fb.mf.newVreg(mir.CLS_GPR);
            if nb == 32 {
                // m < 2^32 and x < 2^32: the 64-bit product is exact
                copy(ref fb, q, xs);
                emit2(ref fb, mir.M_IMUL2, 8, mir.regOp(q), mir.regOp(mr));
                shiftImm(ref fb, insts.SHR, 8, q, 32 + s);
            } else {
                copy(ref fb, mir.R_RAX, xs);
                var ins = callIns(mir.M_UNARY, 8, mir.regOp(mr), l1(mir.R_RAX), l2(mir.R_RAX, mir.R_RDX));
                ins.sub = insts.MUL;
                emit(ref fb, ins);
                copy(ref fb, q, mir.R_RDX);
                if s > 0 { shiftImm(ref fb, insts.SHR, 8, q, s); }
            }
            finishURem(ref fb, d, q, x, c, sz, rem);
            return;
        }
    }
    // Granlund-Montgomery: l = ceil(log2 c), m = floor(2^nb*(2^l-c)/c) + 1,
    // t1 = mulhi(m, x), q = (t1 + ((x - t1) >> 1)) >> (l-1).
    let l = bitLen(c - 1);
    let h = eval.shl(1, l) - c;
    var mlo = 0;
    if nb == 64 {
        mlo = div128(h, 0, c) + 1;
    } else {
        mlo = (eval.udiv(h << 32, c) + 1) & 4294967295;
    }
    let mr = ref fb.mf.newVreg(mir.CLS_GPR);
    if nb == 32 {
        // use 64-bit multiply on zero-extended x
        let xz = ref fb.mf.newVreg(mir.CLS_GPR);
        emit(ref fb, movzx(4, mir.regOp(xz), mir.regOp(x)));
        let xr = xz;
        movImm(ref fb, mr, ir.I64, mlo);
        let t1 = ref fb.mf.newVreg(mir.CLS_GPR);
        copy(ref fb, t1, xr);
        emit2(ref fb, mir.M_IMUL2, 8, mir.regOp(t1), mir.regOp(mr));
        shiftImm(ref fb, insts.SHR, 8, t1, 32);
        // q = (t1 + ((x - t1) >> 1)) >> (l-1)
        let q = ref fb.mf.newVreg(mir.CLS_GPR);
        copy(ref fb, q, xr);
        alu(ref fb, insts.SUB, 4, q, mir.regOp(t1));
        shiftImm(ref fb, insts.SHR, 4, q, 1);
        alu(ref fb, insts.ADD, 4, q, mir.regOp(t1));
        shiftImm(ref fb, insts.SHR, 4, q, l - 1);
        finishURem(ref fb, d, q, x, c, sz, rem);
        return;
    }
    movImm(ref fb, mr, ir.I64, mlo);
    copy(ref fb, mir.R_RAX, x);
    var ins = callIns(mir.M_UNARY, 8, mir.regOp(mr), l1(mir.R_RAX), l2(mir.R_RAX, mir.R_RDX));
    ins.sub = insts.MUL;
    emit(ref fb, ins);
    let t1 = ref fb.mf.newVreg(mir.CLS_GPR);
    copy(ref fb, t1, mir.R_RDX);
    let q = ref fb.mf.newVreg(mir.CLS_GPR);
    copy(ref fb, q, x);
    alu(ref fb, insts.SUB, 8, q, mir.regOp(t1));
    shiftImm(ref fb, insts.SHR, 8, q, 1);
    alu(ref fb, insts.ADD, 8, q, mir.regOp(t1));
    shiftImm(ref fb, insts.SHR, 8, q, l - 1);
    finishURem(ref fb, d, q, x, c, sz, rem);
}

fn finishURem(ref FB fb, int d, int q, int x, int c, int sz, bool rem) {
    if !rem {
        copy(ref fb, d, q);
        return;
    }
    // r = x - q*c
    if x86.fitsInt32(c) || sz == 4 {
        var ins = mir.mk(mir.M_IMUL3, sz, mir.regOp(q), mir.regOp(q));
        ins.imm = x86.toI32(c);
        emit(ref fb, ins);
    } else {
        let cr = ref fb.mf.newVreg(mir.CLS_GPR);
        movImm(ref fb, cr, ir.I64, c);
        emit2(ref fb, mir.M_IMUL2, sz, mir.regOp(q), mir.regOp(cr));
    }
    copy(ref fb, d, x);
    alu(ref fb, insts.SUB, sz, d, mir.regOp(q));
}

// sdivMagic: signed division by a constant (|c| >= 3, not a power of two).
fn sdivMagic(ref FB fb, view ir.Func f, int v, int d, int c, bool rem) {
    let t = f.vType[v];
    let nb = ir.bits(t);
    let sz = aluSize(t);
    let m = signedMagic(c, nb);
    let s = signedMagicShift(c, nb);
    let x = reg(ref fb, f, f.vArgs[v][0]);
    let q = ref fb.mf.newVreg(mir.CLS_GPR);
    if nb == 32 {
        // 64-bit multiply of sign-extended x by m, take high 32 bits
        let xs = ref fb.mf.newVreg(mir.CLS_GPR);
        emit(ref fb, movsx(8, 4, mir.regOp(xs), mir.regOp(x)));
        let mr = ref fb.mf.newVreg(mir.CLS_GPR);
        movImm(ref fb, mr, ir.I64, m);
        copy(ref fb, q, xs);
        emit2(ref fb, mir.M_IMUL2, 8, mir.regOp(q), mir.regOp(mr));
        shiftImm(ref fb, insts.SAR, 8, q, 32);
    } else {
        let mr = ref fb.mf.newVreg(mir.CLS_GPR);
        movImm(ref fb, mr, ir.I64, m);
        copy(ref fb, mir.R_RAX, x);
        var ins = callIns(mir.M_UNARY, 8, mir.regOp(mr), l1(mir.R_RAX), l2(mir.R_RAX, mir.R_RDX));
        ins.sub = insts.IMUL;
        emit(ref fb, ins);
        copy(ref fb, q, mir.R_RDX);
    }
    if c > 0 && m < 0 {
        alu(ref fb, insts.ADD, sz, q, mir.regOp(x));
    } else if c < 0 && m > 0 {
        alu(ref fb, insts.SUB, sz, q, mir.regOp(x));
    }
    shiftImm(ref fb, insts.SAR, sz, q, s);
    // q += (q < 0) i.e. add sign bit
    let sgn = ref fb.mf.newVreg(mir.CLS_GPR);
    copy(ref fb, sgn, q);
    shiftImm(ref fb, insts.SHR, sz, sgn, nb - 1);
    alu(ref fb, insts.ADD, sz, q, mir.regOp(sgn));
    if !rem {
        copy(ref fb, d, q);
        return;
    }
    if x86.fitsInt32(c) {
        var ins = mir.mk(mir.M_IMUL3, sz, mir.regOp(q), mir.regOp(q));
        ins.imm = c;
        emit(ref fb, ins);
    } else {
        let cr = ref fb.mf.newVreg(mir.CLS_GPR);
        movImm(ref fb, cr, ir.I64, c);
        emit2(ref fb, mir.M_IMUL2, sz, mir.regOp(q), mir.regOp(cr));
    }
    copy(ref fb, d, x);
    alu(ref fb, insts.SUB, sz, d, mir.regOp(q));
}

// signedMagic computes the magic multiplier for signed division by d
// (Hacker's Delight, figure 10-1), for 32 or 64 bit words (the 32-bit one
// sign-extended); signedMagicShift the shift.
fn signedMagic(int d, int nb) : int { magic(d, nb, false) }
fn signedMagicShift(int d, int nb) : int { magic(d, nb, true) }

fn magic(int d, int nb, bool wantShift) : int {
    if nb == 32 {
        let mm = 4294967295;
        let two31 = 2147483648;
        var ad = d & mm;
        if d < 0 { ad = (-d) & mm; }
        let tt = (two31 + ((d & mm) >> 31)) & mm;
        let anc = (tt - 1 - tt % ad) & mm;
        var p = 31;
        var q1 = two31 / anc;
        var r1 = (two31 - q1 * anc) & mm;
        var q2 = two31 / ad;
        var r2 = (two31 - q2 * ad) & mm;
        while true {
            p += 1;
            q1 = (2 * q1) & mm;
            r1 = (2 * r1) & mm;
            if r1 >= anc {
                q1 = (q1 + 1) & mm;
                r1 = (r1 - anc) & mm;
            }
            q2 = (2 * q2) & mm;
            r2 = (2 * r2) & mm;
            if r2 >= ad {
                q2 = (q2 + 1) & mm;
                r2 = (r2 - ad) & mm;
            }
            let delta = (ad - r2) & mm;
            if !(q1 < delta || (q1 == delta && r1 == 0)) { break; }
        }
        var mag = x86.toI32(q2 + 1);
        if d < 0 { mag = x86.toI32(-mag); }
        if wantShift { return p - 32; }
        return mag;
    }
    let two63 = eval.MIN_INT;
    var ad = d;
    if d < 0 { ad = -d; }
    let tt = two63 + eval.lshr(d, 63);
    let anc = tt - 1 - eval.urem(tt, ad);
    var p = 63;
    var q1 = eval.udiv(two63, anc);
    var r1 = two63 - q1 * anc;
    var q2 = eval.udiv(two63, ad);
    var r2 = two63 - q2 * ad;
    while true {
        p += 1;
        q1 = 2 * q1;
        r1 = 2 * r1;
        if eval.uge(r1, anc) {
            q1 += 1;
            r1 -= anc;
        }
        q2 = 2 * q2;
        r2 = 2 * r2;
        if eval.uge(r2, ad) {
            q2 += 1;
            r2 -= ad;
        }
        let delta = ad - r2;
        if !(eval.ult(q1, delta) || (q1 == delta && r1 == 0)) { break; }
    }
    var mag = q2 + 1;
    if d < 0 { mag = -mag; }
    if wantShift { return p - 64; }
    mag
}

fn sseArith(int op, int t) : int {
    let d = t == ir.F64;
    if op == ir.OP_FADD { return if d { insts.ADDSD } else { insts.ADDSS }; }
    if op == ir.OP_FSUB { return if d { insts.SUBSD } else { insts.SUBSS }; }
    if op == ir.OP_FMUL { return if d { insts.MULSD } else { insts.MULSS }; }
    if op == ir.OP_FDIV { return if d { insts.DIVSD } else { insts.DIVSS }; }
    if op == ir.OP_FMIN { return if d { insts.MINSD } else { insts.MINSS }; }
    if op == ir.OP_FMAX { return if d { insts.MAXSD } else { insts.MAXSS }; }
    if op == ir.OP_FSQRT { return if d { insts.SQRTSD } else { insts.SQRTSS }; }
    panic("sseArith");
    0
}

fn sseDefIns(int op, view mir.Opnd a, view mir.Opnd b) : mir.Inst {
    var ins = mir.mk(mir.M_SSEDEF, 0, a, b);
    ins.sse = op;
    ins
}

fn cmpsIns(int sz, view mir.Opnd a, view mir.Opnd b, int pred) : mir.Inst {
    var ins = mir.mk(mir.M_CMPS, sz, a, b);
    ins.imm = pred;
    ins
}

fn genFloat(ref FB fb, view ir.Func f, int v) {
    let t = f.vType[v];
    let op = f.vOp[v];
    let d = def(ref fb, f, v);
    if op == ir.OP_FNEG || op == ir.OP_FABS {
        valueInto(ref fb, f, d, f.vArgs[v][0]);
        var mask = 0;
        var sop = insts.XORPS;
        if op == ir.OP_FNEG {
            mask = eval.MIN_INT;
            if t == ir.F32 { mask = 2147483648; }
        } else {
            sop = insts.ANDPS;
            mask = 9223372036854775807;
            if t == ir.F32 { mask = 2147483647; }
        }
        let off = ref fb.pool.add128(mask, 0);
        emit(ref fb, sseIns(sop, mir.regOp(d), mir.symOp(backend.POOL_SYM, off)));
        return;
    }
    if op == ir.OP_FSQRT {
        let s = src(ref fb, f, f.vArgs[v][0], 8, false, true);
        emit(ref fb, sseDefIns(sseArith(op, t), mir.regOp(d), s));
        return;
    }
    if op == ir.OP_FMIN || op == ir.OP_FMAX {
        // C fmin/fmax: if b is NaN return a; otherwise minsd/maxsd(a, b)
        // (which returns b when a is NaN).
        let ra = reg(ref fb, f, f.vArgs[v][0]);
        let rb = reg(ref fb, f, f.vArgs[v][1]);
        let tmp = ref fb.mf.newVreg(mir.CLS_XMM);
        copy(ref fb, tmp, ra);
        emit(ref fb, sseIns(sseArith(op, t), mir.regOp(tmp), mir.regOp(rb)));
        let m = ref fb.mf.newVreg(mir.CLS_XMM);
        copy(ref fb, m, rb);
        emit(ref fb, cmpsIns(ir.size(t), mir.regOp(m), mir.regOp(rb), insts.CMP_UNORD));
        let x = ref fb.mf.newVreg(mir.CLS_XMM);
        copy(ref fb, x, ra);
        emit(ref fb, sseIns(insts.ANDPS, mir.regOp(x), mir.regOp(m)));
        emit(ref fb, sseIns(insts.ANDNPS, mir.regOp(m), mir.regOp(tmp)));
        emit(ref fb, sseIns(insts.ORPS, mir.regOp(m), mir.regOp(x)));
        copy(ref fb, d, m);
        return;
    }
    var a = f.vArgs[v][0];
    var b = f.vArgs[v][1];
    if ir.isCommutative(op) && (f.vOp[a] == ir.OP_CONST || isFoldedLoad(fb, f, a)) {
        let x = a;
        a = b;
        b = x;
    }
    let ob = src(ref fb, f, b, 8, false, true);
    valueInto(ref fb, f, d, a);
    emit(ref fb, sseIns(sseArith(op, t), mir.regOp(d), ob));
}

fn sseImmIns(int mop, int op, view mir.Opnd a, view mir.Opnd b, int imm) : mir.Inst {
    var ins = mir.mk(mop, 0, a, b);
    ins.sse = op;
    ins.imm = imm;
    ins
}

// packedOp is the packed instruction of a lane-wise op on vector type t.
fn packedOp(int op, int t) : int {
    let d = ir.elemType(t) == ir.F64;
    if op == ir.OP_FADD { return if d { insts.ADDPD } else { insts.ADDPS }; }
    if op == ir.OP_FSUB { return if d { insts.SUBPD } else { insts.SUBPS }; }
    if op == ir.OP_FMUL { return if d { insts.MULPD } else { insts.MULPS }; }
    if op == ir.OP_FDIV { return if d { insts.DIVPD } else { insts.DIVPS }; }
    if op == ir.OP_FMIN { return if d { insts.MINPD } else { insts.MINPS }; }
    if op == ir.OP_FMAX { return if d { insts.MAXPD } else { insts.MAXPS }; }
    if op == ir.OP_FSQRT { return if d { insts.SQRTPD } else { insts.SQRTPS }; }
    panic("packedOp");
    0
}

// laneMask128 is a 16-byte pool constant with x in every lane of a
// vector of element type et (x: 32 or 64 bits).
fn laneMask128(ref FB fb, int et, int x) : mir.Opnd {
    var w = x;
    if et == ir.F32 || et == ir.I32 { w = (x & 4294967295) | (x << 32); }
    mir.symOp(backend.POOL_SYM, ref fb.pool.add128(w, w))
}

// genVecArith emits a lane-wise op on vectors. The operands are always
// registers: packed instructions would read 16 aligned bytes. An F32X2
// lives in the low 8 bytes of its register; the lanes above it hold
// whatever the instructions computed there and are never read.
fn genVecArith(ref FB fb, view ir.Func f, int v) {
    let t = f.vType[v];
    let et = ir.elemType(t);
    let op = f.vOp[v];
    let d = def(ref fb, f, v);
    if op == ir.OP_FNEG || op == ir.OP_FABS {
        valueInto(ref fb, f, d, f.vArgs[v][0]);
        if op == ir.OP_FNEG {
            let x = if et == ir.F32 { 2147483648 } else { eval.MIN_INT };
            emit(ref fb, sseIns(insts.XORPS, mir.regOp(d), laneMask128(ref fb, et, x)));
        } else {
            let x = if et == ir.F32 { 2147483647 } else { 9223372036854775807 };
            emit(ref fb, sseIns(insts.ANDPS, mir.regOp(d), laneMask128(ref fb, et, x)));
        }
        return;
    }
    if op == ir.OP_FSQRT {
        let s = reg(ref fb, f, f.vArgs[v][0]);
        emit(ref fb, sseDefIns(packedOp(op, t), mir.regOp(d), mir.regOp(s)));
        return;
    }
    let ra = reg(ref fb, f, f.vArgs[v][0]);
    let rb = reg(ref fb, f, f.vArgs[v][1]);
    if op == ir.OP_FMIN || op == ir.OP_FMAX {
        // lane-wise as the scalar form: if b is NaN a, else minps/maxps(a, b)
        let tmp = ref fb.mf.newWide();
        copy(ref fb, tmp, ra);
        emit(ref fb, sseIns(packedOp(op, t), mir.regOp(tmp), mir.regOp(rb)));
        let m = ref fb.mf.newWide();
        copy(ref fb, m, rb);
        let cmp = if et == ir.F64 { insts.CMPPD } else { insts.CMPPS };
        emit(ref fb, sseImmIns(mir.M_SSEI, cmp, mir.regOp(m), mir.regOp(rb), insts.CMP_UNORD));
        let x = ref fb.mf.newWide();
        copy(ref fb, x, ra);
        emit(ref fb, sseIns(insts.ANDPS, mir.regOp(x), mir.regOp(m)));
        emit(ref fb, sseIns(insts.ANDNPS, mir.regOp(m), mir.regOp(tmp)));
        emit(ref fb, sseIns(insts.ORPS, mir.regOp(m), mir.regOp(x)));
        copy(ref fb, d, m);
        return;
    }
    copy(ref fb, d, ra);
    emit(ref fb, sseIns(packedOp(op, t), mir.regOp(d), mir.regOp(rb)));
}

// genVecInt emits a lane-wise op on integer vectors (paddd, psubd, pand,
// por, pxor; pslld, psrld and psrad by an imm8 or by a count register) or
// a VShuffle (punpck*). A shift's amount is a scalar, taken mod 32 as the
// scalar shifts take theirs.
fn genVecInt(ref FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let d = def(ref fb, f, v);
    if op == ir.OP_OR {
        let x = rotateOf(fb, f, v);
        if x >= 0 {
            // a rotate by 16 swaps each lane's 16-bit halves
            let rx = reg(ref fb, f, x);
            emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFLW, mir.regOp(d), mir.regOp(rx), 177));
            emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFHW, mir.regOp(d), mir.regOp(d), 177));
            return;
        }
    }
    let ra = reg(ref fb, f, f.vArgs[v][0]);
    if op >= ir.OP_SHL && op <= ir.OP_ASHR {
        let amt = f.vArgs[v][1];
        copy(ref fb, d, ra);
        if f.vOp[amt] == ir.OP_CONST {
            let n = f.constInt(amt) & 31;
            if n == 0 { return; }
            let sop = if op == ir.OP_SHL { insts.PSLLD_I } else if op == ir.OP_LSHR { insts.PSRLD_I } else { insts.PSRAD_I };
            emit(ref fb, sseImmIns(mir.M_SSEI, sop, mir.regOp(d), mir.regOp(d), n));
            return;
        }
        let g = ref fb.mf.newVreg(mir.CLS_GPR);
        valueInto(ref fb, f, g, amt);
        alu(ref fb, insts.AND, 4, g, mir.immOp(31));
        let cnt = ref fb.mf.newWide();
        emit2(ref fb, mir.M_MOV, 4, mir.regOp(cnt), mir.regOp(g));
        let sop = if op == ir.OP_SHL { insts.PSLLD } else if op == ir.OP_LSHR { insts.PSRLD } else { insts.PSRAD };
        emit(ref fb, sseIns(sop, mir.regOp(d), mir.regOp(cnt)));
        return;
    }
    let rb = reg(ref fb, f, f.vArgs[v][1]);
    var sop = 0;
    if op == ir.OP_ADD {
        sop = insts.PADDD;
    } else if op == ir.OP_SUB {
        sop = insts.PSUBD;
    } else if op == ir.OP_AND {
        sop = insts.PAND;
    } else if op == ir.OP_OR {
        sop = insts.POR;
    } else if op == ir.OP_XOR {
        sop = insts.PXOR;
    } else {
        let m = f.vAuxInt[v];
        if m == ir.SHUF_ZIPLO {
            sop = insts.PUNPCKLDQ;
        } else if m == ir.SHUF_ZIPHI {
            sop = insts.PUNPCKHDQ;
        } else if m == ir.SHUF_LO64 {
            sop = insts.PUNPCKLQDQ;
        } else if m == ir.SHUF_HI64 {
            sop = insts.PUNPCKHQDQ;
        } else {
            panic("{f.name}: v{v}: VShuffle mask {m}");
        }
    }
    copy(ref fb, d, ra);
    emit(ref fb, sseIns(sop, mir.regOp(d), mir.regOp(rb)));
}

// genVec emits VBuild, VSplat and VExtract.
fn genVec(ref FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let d = def(ref fb, f, v);
    if op == ir.OP_VEXTRACT && ir.isIntVec(f.vType[f.vArgs[v][0]]) {
        // pshufd lane k to the bottom, then movd to the integer register
        let x = f.vArgs[v][0];
        let k = f.vAuxInt[v];
        var rs = reg(ref fb, f, x);
        if k != 0 {
            let tmp = ref fb.mf.newWide();
            emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFD, mir.regOp(tmp), mir.regOp(rs), 85 * k));
            rs = tmp;
        }
        emit2(ref fb, mir.M_MOV, 4, mir.regOp(d), mir.regOp(rs));
        return;
    }
    if op == ir.OP_VEXTRACT {
        let x = f.vArgs[v][0];
        let k = f.vAuxInt[v];
        let rs = reg(ref fb, f, x);
        if k == 0 {
            copy(ref fb, d, rs);
            return;
        }
        // pshufd: lane k (or the high double) to the bottom
        let imm = if ir.elemType(f.vType[x]) == ir.F64 { 238 } else { 85 * k };
        emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFD, mir.regOp(d), mir.regOp(rs), imm));
        return;
    }
    let t = f.vType[v];
    let et = ir.elemType(t);
    let a = f.vArgs[v][0];
    if op == ir.OP_VSPLAT || (ir.lanes(t) == 2 && f.vArgs[v][1] == a) {
        if f.vOp[a] == ir.OP_CONST {
            let bitsv = eval.constBits(f, a);
            if bitsv == 0 {
                emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(d)));
            } else {
                emit2(ref fb, mir.M_MOV, 16, mir.regOp(d), laneMask128(ref fb, et, bitsv));
            }
            return;
        }
        if et == ir.I32 {
            // movd, then pshufd lane 0 to every lane
            let g = reg(ref fb, f, a);
            let tmp = ref fb.mf.newWide();
            emit2(ref fb, mir.M_MOV, 4, mir.regOp(tmp), mir.regOp(g));
            emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFD, mir.regOp(d), mir.regOp(tmp), 0));
            return;
        }
        valueInto(ref fb, f, d, a);
        if et == ir.F64 {
            emit(ref fb, sseIns(insts.MOVLHPS, mir.regOp(d), mir.regOp(d)));
        } else {
            emit(ref fb, sseImmIns(mir.M_SSEI, insts.SHUFPS, mir.regOp(d), mir.regOp(d), 0));
        }
        return;
    }
    // VBuild of constants: one pool load
    var consts = true;
    for x in f.vArgs[v] {
        if f.vOp[x] != ir.OP_CONST { consts = false; }
    }
    if consts {
        var lo = 0;
        var hi = 0;
        var k = 0;
        while k < ir.lanes(t) {
            eval.setLane(t, ref lo, ref hi, k, eval.constBits(f, f.vArgs[v][k]));
            k += 1;
        }
        if lo == 0 && hi == 0 {
            emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(d)));
        } else {
            emit2(ref fb, mir.M_MOV, 16, mir.regOp(d), mir.symOp(backend.POOL_SYM, ref fb.pool.add128(lo, hi)));
        }
        return;
    }
    // VBuild: interleave pairs of lanes, then join the halves
    if et == ir.I32 {
        var xs = List<int>();
        var k = 0;
        while k < 4 {
            let g = reg(ref fb, f, f.vArgs[v][k]);
            let x = if k == 0 { d } else { ref fb.mf.newWide() };
            emit2(ref fb, mir.M_MOV, 4, mir.regOp(x), mir.regOp(g));
            ref xs.push(x);
            k += 1;
        }
        emit(ref fb, sseIns(insts.PUNPCKLDQ, mir.regOp(d), mir.regOp(xs[1])));
        emit(ref fb, sseIns(insts.PUNPCKLDQ, mir.regOp(xs[2]), mir.regOp(xs[3])));
        emit(ref fb, sseIns(insts.PUNPCKLQDQ, mir.regOp(d), mir.regOp(xs[2])));
        return;
    }
    if et == ir.F64 {
        let rb = reg(ref fb, f, f.vArgs[v][1]);
        valueInto(ref fb, f, d, a);
        emit(ref fb, sseIns(insts.MOVLHPS, mir.regOp(d), mir.regOp(rb)));
        return;
    }
    let rb = reg(ref fb, f, f.vArgs[v][1]);
    valueInto(ref fb, f, d, a);
    emit(ref fb, sseIns(insts.UNPCKLPS, mir.regOp(d), mir.regOp(rb)));
    if ir.lanes(t) == 4 {
        let hi = ref fb.mf.newWide();
        let re = reg(ref fb, f, f.vArgs[v][3]);
        valueInto(ref fb, f, hi, f.vArgs[v][2]);
        emit(ref fb, sseIns(insts.UNPCKLPS, mir.regOp(hi), mir.regOp(re)));
        emit(ref fb, sseIns(insts.MOVLHPS, mir.regOp(d), mir.regOp(hi)));
    }
}

// ---------------------------------------------------------------------------
// AVX2: I32X8 vectors in ymm registers

// vex emits VEX op (insts.VPADDD...) of length sz: d = s1 op c, or d = op
// c for a VEX_UNARY op (s1 NOREG).
fn vex(ref FB fb, int op, int sz, int d, int s1, view mir.Opnd c, int imm) {
    var ins = mir.mk(mir.M_VEX, sz, mir.regOp(d), if s1 == mir.NOREG { mir.noOp() } else { mir.regOp(s1) });
    ins.sse = op;
    ins.c = c;
    ins.imm = imm;
    emit(ref fb, ins);
}

// pool256 is a 32-byte pool constant: the I32X8 lanes ls.
fn pool256(ref FB fb, view List<int> ls) : mir.Opnd {
    var w = List<int>();
    var k = 0;
    while k < 4 {
        ref w.push((ls[2 * k] & 4294967295) | ((ls[2 * k + 1] & 4294967295) << 32));
        k += 1;
    }
    mir.symOp(backend.POOL_SYM, ref fb.pool.add256(w[0], w[1], w[2], w[3]))
}

// genVecInt8 emits a lane-wise op on an I32X8 (vpaddd, vpsubd, vpand, vpor,
// vpxor; vpslld, vpsrld and vpsrad by an imm8 or by a count register), a
// rotate by whole bytes (vpshufb) or a VShuffle (vpunpck*, vperm2i128).
fn genVecInt8(ref FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let d = def(ref fb, f, v);
    if op == ir.OP_OR {
        let x = rotateOf(fb, f, v);
        if x >= 0 {
            // rotate left by 8m bits: byte i of each lane takes byte i - m
            let m = (32 - rotateCount(f, v)) / 8;
            var ls = List<int>();
            var k = 0;
            while k < 8 {
                let base = 4 * (k & 3);
                var w = 0;
                var i = 0;
                while i < 4 {
                    w = w | ((base + ((i - m + 4) & 3)) << (8 * i));
                    i += 1;
                }
                ref ls.push(w);
                k += 1;
            }
            let rx = reg(ref fb, f, x);
            vex(ref fb, insts.VPSHUFB, 32, d, rx, pool256(ref fb, ls), 0);
            return;
        }
    }
    let ra = reg(ref fb, f, f.vArgs[v][0]);
    if op >= ir.OP_SHL && op <= ir.OP_ASHR {
        let amt = f.vArgs[v][1];
        if f.vOp[amt] == ir.OP_CONST {
            let n = f.constInt(amt) & 31;
            if n == 0 {
                copy(ref fb, d, ra);
                return;
            }
            let sop = if op == ir.OP_SHL { insts.VPSLLD_I } else if op == ir.OP_LSHR { insts.VPSRLD_I } else { insts.VPSRAD_I };
            vex(ref fb, sop, 32, d, mir.NOREG, mir.regOp(ra), n);
            return;
        }
        let g = ref fb.mf.newVreg(mir.CLS_GPR);
        valueInto(ref fb, f, g, amt);
        alu(ref fb, insts.AND, 4, g, mir.immOp(31));
        let cnt = ref fb.mf.newWide();
        vex(ref fb, insts.VMOVD, 16, cnt, mir.NOREG, mir.regOp(g), 0);
        let sop = if op == ir.OP_SHL { insts.VPSLLD } else if op == ir.OP_LSHR { insts.VPSRLD } else { insts.VPSRAD };
        vex(ref fb, sop, 32, d, ra, mir.regOp(cnt), 0);
        return;
    }
    let rb = reg(ref fb, f, f.vArgs[v][1]);
    var sop = 0;
    var imm = 0;
    if op == ir.OP_ADD {
        sop = insts.VPADDD;
    } else if op == ir.OP_SUB {
        sop = insts.VPSUBD;
    } else if op == ir.OP_AND {
        sop = insts.VPAND;
    } else if op == ir.OP_OR {
        sop = insts.VPOR;
    } else if op == ir.OP_XOR {
        sop = insts.VPXOR;
    } else {
        let m = f.vAuxInt[v];
        if m == ir.SHUF_ZIPLO {
            sop = insts.VPUNPCKLDQ;
        } else if m == ir.SHUF_ZIPHI {
            sop = insts.VPUNPCKHDQ;
        } else if m == ir.SHUF_LO64 {
            sop = insts.VPUNPCKLQDQ;
        } else if m == ir.SHUF_HI64 {
            sop = insts.VPUNPCKHQDQ;
        } else if m == ir.SHUF_LO128 {
            sop = insts.VPERM2I128;
            imm = 32;
        } else if m == ir.SHUF_HI128 {
            sop = insts.VPERM2I128;
            imm = 49;
        } else {
            panic("{f.name}: v{v}: VShuffle mask {m}");
        }
    }
    vex(ref fb, sop, 32, d, ra, mir.regOp(rb), imm);
}

// genVec8 emits VBuild, VSplat and VExtract of I32X8s: vpextrd (after
// vextracti128 for the high half), vpbroadcastd for a splat, the pool for
// constants, and vmovd, vpinsrd and vinserti128 for a build.
fn genVec8(ref FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let d = def(ref fb, f, v);
    if op == ir.OP_VEXTRACT {
        var rs = reg(ref fb, f, f.vArgs[v][0]);
        let k = f.vAuxInt[v];
        if k >= 4 {
            let hi = ref fb.mf.newWide();
            vex(ref fb, insts.VEXTRACTI128, 32, hi, mir.NOREG, mir.regOp(rs), 1);
            rs = hi;
        }
        vex(ref fb, insts.VPEXTRD, 16, d, mir.NOREG, mir.regOp(rs), k & 3);
        return;
    }
    var consts = true;
    for x in f.vArgs[v] {
        if f.vOp[x] != ir.OP_CONST { consts = false; }
    }
    if consts {
        var ls = List<int>();
        var nz = false;
        var k = 0;
        while k < 8 {
            let x = f.constInt(f.vArgs[v][if op == ir.OP_VSPLAT { 0 } else { k }]);
            if x & 4294967295 != 0 { nz = true; }
            ref ls.push(x);
            k += 1;
        }
        if nz { emit2(ref fb, mir.M_MOV, 32, mir.regOp(d), pool256(ref fb, ls)); } else { emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(d))); }
        return;
    }
    if op == ir.OP_VSPLAT {
        let g = reg(ref fb, f, f.vArgs[v][0]);
        let x = ref fb.mf.newWide();
        vex(ref fb, insts.VMOVD, 16, x, mir.NOREG, mir.regOp(g), 0);
        vex(ref fb, insts.VPBROADCASTD, 32, d, mir.NOREG, mir.regOp(x), 0);
        return;
    }
    // each half: lane 0 by vmovd, the others inserted; then the halves joined
    var halves = List<int>();
    var hk = 0;
    while hk < 2 {
        let x = ref fb.mf.newWide();
        var k = 0;
        while k < 4 {
            let g = reg(ref fb, f, f.vArgs[v][4 * hk + k]);
            if k == 0 { vex(ref fb, insts.VMOVD, 16, x, mir.NOREG, mir.regOp(g), 0); } else { vex(ref fb, insts.VPINSRD, 16, x, x, mir.regOp(g), k); }
            k += 1;
        }
        ref halves.push(x);
        hk += 1;
    }
    vex(ref fb, insts.VINSERTI128, 32, d, halves[0], mir.regOp(halves[1]), 1);
}

// genBits emits Clz, Ctz and Bswap in baseline x86-64 (no LZCNT or TZCNT):
// bswap; bsf, with a cmovz of the width for 0; bsr, with a cmovz of 2w-1
// for 0, xor w-1 (the highest one bit's index to the zeros above it, 2w-1
// to w).
fn genBits(ref FB fb, view ir.Func f, int v) {
    let op = f.vOp[v];
    let t = f.vType[v];
    let sz = ir.size(t);
    let w = ir.bits(t);
    let d = def(ref fb, f, v);
    let x = reg(ref fb, f, f.vArgs[v][0]);
    if op == ir.OP_BSWAP {
        copy(ref fb, d, x);
        emit(ref fb, mir.mk1(mir.M_BSWAP, sz, mir.regOp(d)));
        return;
    }
    // the zero case's value first: nothing may set the flags between the
    // scan and the cmov
    let k = ref fb.mf.newVreg(mir.CLS_GPR);
    movImm(ref fb, k, t, if op == ir.OP_CLZ { 2 * w - 1 } else { w });
    var ins = mir.mk(mir.M_BITSCAN, sz, mir.regOp(d), mir.regOp(x));
    ins.sub = if op == ir.OP_CLZ { 1 } else { 0 };
    emit(ref fb, ins);
    emit(ref fb, cmovIns(x86.COND_E, sz, mir.regOp(d), mir.regOp(k)));
    if op == ir.OP_CLZ { alu(ref fb, insts.XOR, sz, d, mir.immOp(w - 1)); }
}

// ---------------------------------------------------------------------------
// VOps: integer SIMD on 8-, 16- and 32-bit lanes (core.simd*)

// vopSse is the SSE2 instruction that is VOp kind k on an I32X4 (d = a op
// b), or 0 if it takes more than one.
fn vopSse(int k) : int {
    let ks = [ir.VOP_ADD8, ir.VOP_ADD16, ir.VOP_SUB8, ir.VOP_SUB16, ir.VOP_ADDSATU8, ir.VOP_SUBSATU8, ir.VOP_ADDSATS16, ir.VOP_SUBSATS16, ir.VOP_MUL16, ir.VOP_MULHIS16, ir.VOP_MADD16, ir.VOP_SADU8, ir.VOP_MINU8, ir.VOP_MAXU8, ir.VOP_MINS16, ir.VOP_MAXS16, ir.VOP_EQ8, ir.VOP_EQ16, ir.VOP_EQ32, ir.VOP_GTS16, ir.VOP_GTS32, ir.VOP_PACKS32, ir.VOP_PACKU16, ir.VOP_ZIPLO8, ir.VOP_ZIPHI8, ir.VOP_ZIPLO16, ir.VOP_ZIPHI16, ir.VOP_SHUF8, ir.VOP_ADD64, ir.VOP_SUB64, ir.VOP_MULU32];
    let ops = [insts.PADDB, insts.PADDW, insts.PSUBB, insts.PSUBW, insts.PADDUSB, insts.PSUBUSB, insts.PADDSW, insts.PSUBSW, insts.PMULLW, insts.PMULHW, insts.PMADDWD, insts.PSADBW, insts.PMINUB, insts.PMAXUB, insts.PMINSW, insts.PMAXSW, insts.PCMPEQB, insts.PCMPEQW, insts.PCMPEQD, insts.PCMPGTW, insts.PCMPGTD, insts.PACKSSDW, insts.PACKUSWB, insts.PUNPCKLBW, insts.PUNPCKHBW, insts.PUNPCKLWD, insts.PUNPCKHWD, insts.PSHUFB, insts.PADDQ, insts.PSUBQ, insts.PMULUDQ];
    for i, x in ks {
        if x == k { return ops[i]; }
    }
    0
}

// vopVex is the AVX2 instruction that is VOp kind k on an I32X8 (d = a op
// b), or 0 if it takes more than one.
fn vopVex(int k) : int {
    let ks = [ir.VOP_ADD8, ir.VOP_ADD16, ir.VOP_SUB8, ir.VOP_SUB16, ir.VOP_ADDSATU8, ir.VOP_SUBSATU8, ir.VOP_ADDSATS16, ir.VOP_SUBSATS16, ir.VOP_MUL16, ir.VOP_MULHIS16, ir.VOP_MUL32, ir.VOP_MADD16, ir.VOP_SADU8, ir.VOP_MINU8, ir.VOP_MAXU8, ir.VOP_MINS16, ir.VOP_MAXS16, ir.VOP_MINS32, ir.VOP_MAXS32, ir.VOP_MINU32, ir.VOP_MAXU32, ir.VOP_EQ8, ir.VOP_EQ16, ir.VOP_EQ32, ir.VOP_GTS16, ir.VOP_GTS32, ir.VOP_PACKS32, ir.VOP_PACKU16, ir.VOP_ZIPLO8, ir.VOP_ZIPHI8, ir.VOP_ZIPLO16, ir.VOP_ZIPHI16, ir.VOP_SHUF8, ir.VOP_SIGNS16, ir.VOP_SIGNS32, ir.VOP_HADD16, ir.VOP_HADD32, ir.VOP_ADD64, ir.VOP_SUB64, ir.VOP_MULU32];
    let ops = [insts.VPADDB, insts.VPADDW, insts.VPSUBB, insts.VPSUBW, insts.VPADDUSB, insts.VPSUBUSB, insts.VPADDSW, insts.VPSUBSW, insts.VPMULLW, insts.VPMULHW, insts.VPMULLD, insts.VPMADDWD, insts.VPSADBW, insts.VPMINUB, insts.VPMAXUB, insts.VPMINSW, insts.VPMAXSW, insts.VPMINSD, insts.VPMAXSD, insts.VPMINUD, insts.VPMAXUD, insts.VPCMPEQB, insts.VPCMPEQW, insts.VPCMPEQD, insts.VPCMPGTW, insts.VPCMPGTD, insts.VPACKSSDW, insts.VPACKUSWB, insts.VPUNPCKLBW, insts.VPUNPCKHBW, insts.VPUNPCKLWD, insts.VPUNPCKHWD, insts.VPSHUFB, insts.VPSIGNW, insts.VPSIGND, insts.VPHADDW, insts.VPHADDD, insts.VPADDQ, insts.VPSUBQ, insts.VPMULUDQ];
    for i, x in ks {
        if x == k { return ops[i]; }
    }
    0
}

// vopShiftOp is the instruction of VOp shift k (ir.vopShift): SSE2's or
// (vexOp) AVX2's, by an imm8 (imm) or by an XMM register's low 64 bits.
fn vopShiftOp(int k, bool vexOp, bool imm) : int {
    let ks = [ir.VOP_SHL16, ir.VOP_SHR16, ir.VOP_SRA16, ir.VOP_SHL64, ir.VOP_SHR64];
    let sseImm = [insts.PSLLW_I, insts.PSRLW_I, insts.PSRAW_I, insts.PSLLQ_I, insts.PSRLQ_I];
    let sseReg = [insts.PSLLW, insts.PSRLW, insts.PSRAW, insts.PSLLQ, insts.PSRLQ];
    let vexImm = [insts.VPSLLW_I, insts.VPSRLW_I, insts.VPSRAW_I, insts.VPSLLQ_I, insts.VPSRLQ_I];
    let vexReg = [insts.VPSLLW, insts.VPSRLW, insts.VPSRAW, insts.VPSLLQ, insts.VPSRLQ];
    for i, x in ks {
        if x == k { return if vexOp { if imm { vexImm[i] } else { vexReg[i] } } else if imm { sseImm[i] } else { sseReg[i] }; }
    }
    0
}

// genVop emits a VOp. An I32X4 one is SSE2 (baseline x86-64, no CPU
// check): one instruction where SSE2 has it, else a sequence: the
// unsigned compares bias both sides by the sign bit for the signed
// pcmpgt; pmulld (SSE4.1) is two pmuludq of the even and the odd lanes
// joined; pminsd, pmaxsd, pminud and pmaxud (SSE4.1) are a pcmpgtd mask
// and a blend; pabsw (SSSE3) is pmaxsw(x, 0 - x) and pabsd (SSSE3) (x ^
// m) - m for the sign mask m; psignw and psignd (SSSE3) are that negation
// by b's sign mask with b's zero lanes cleared (pcmpeq, pandn); phaddd
// (SSSE3) is two shufps (the even and the odd lanes of a and b) and a
// paddd, phaddw (SSSE3) each dword's two words added (psrld, paddw),
// sign-extended (pslld, psrad) and packed (packssdw, exact). The one
// exception is pshufb (SSSE3, no SSE2 equivalent): std's u8x16.shuffle
// asks CPUID before it reaches it. I32X8 ones are AVX2 (genVop8).
fn genVop(ref FB fb, view ir.Func f, int v) {
    let k = f.vAuxInt[v];
    let x = f.vArgs[v][0];
    if k == ir.VOP_FROM64 {
        // movq xmm, m64 (a folded load) or movq xmm, r64: the upper 8
        // bytes cleared
        let d = def(ref fb, f, v);
        if isFoldedLoad(fb, f, x) {
            var ins = mir.mk(mir.M_MOV, 8, mir.regOp(d), addr(ref fb, f, f.vArgs[x][0]));
            ins.sub = 1;
            emit(ref fb, ins);
            return;
        }
        emit2(ref fb, mir.M_MOV, 8, mir.regOp(d), mir.regOp(reg(ref fb, f, x)));
        return;
    }
    if k == ir.VOP_TO64 {
        // movq r64, xmm (a store's, to64Store, is the store's movq)
        let d = def(ref fb, f, v);
        emit2(ref fb, mir.M_MOV, 8, mir.regOp(d), mir.regOp(reg(ref fb, f, x)));
        return;
    }
    if k == ir.VOP_SHRBYTES || k == ir.VOP_SHLBYTES {
        // psrldq, pslldq (vpsrldq, vpslldq: each 128-bit half); a count
        // of 16 or more clears the register
        let d = def(ref fb, f, v);
        let ra = reg(ref fb, f, x);
        let n = ir.vopByteCount(f, v);
        if f.vType[v] == ir.I32X8 {
            vex(ref fb, if k == ir.VOP_SHRBYTES { insts.VPSRLDQ_I } else { insts.VPSLLDQ_I }, 32, d, mir.NOREG, mir.regOp(ra), n);
            return;
        }
        copy(ref fb, d, ra);
        if n == 0 { return; }
        emit(ref fb, sseImmIns(mir.M_SSEI, if k == ir.VOP_SHRBYTES { insts.PSRLDQ_I } else { insts.PSLLDQ_I }, mir.regOp(d), mir.regOp(d), n));
        return;
    }
    if k == ir.VOP_ALIGNR {
        // palignr d, b, n with d = a (SSSE3: the program asks first)
        let d = def(ref fb, f, v);
        let ra = reg(ref fb, f, x);
        let rb = reg(ref fb, f, f.vArgs[v][1]);
        copy(ref fb, d, ra);
        emit(ref fb, sseImmIns(mir.M_SSEI, insts.PALIGNR, mir.regOp(d), mir.regOp(rb), ir.vopByteCount(f, v)));
        return;
    }
    if ir.vopShaX86(k) {
        // the SHA extensions: d = a op b; sha256rnds2 reads wk in xmm0
        let d = def(ref fb, f, v);
        let ra = reg(ref fb, f, x);
        let rb = reg(ref fb, f, f.vArgs[v][1]);
        copy(ref fb, d, ra);
        if k == ir.VOP_SHA256RNDS2 {
            let rw = reg(ref fb, f, f.vArgs[v][2]);
            copy(ref fb, mir.R_XMM0, rw);
            var ins = sseIns(insts.SHA256RNDS2, mir.regOp(d), mir.regOp(rb));
            ref ins.uses.push(mir.R_XMM0);
            emit(ref fb, ins);
            return;
        }
        emit(ref fb, sseIns(if k == ir.VOP_SHA256MSG1 { insts.SHA256MSG1 } else { insts.SHA256MSG2 }, mir.regOp(d), mir.regOp(rb)));
        return;
    }
    if k == ir.VOP_CLMULLO || k == ir.VOP_CLMULHI {
        // pclmulqdq d, b with d = a: imm 0x00 the low halves, 0x11 the high
        let d = def(ref fb, f, v);
        let ra = reg(ref fb, f, x);
        let rb = reg(ref fb, f, f.vArgs[v][1]);
        copy(ref fb, d, ra);
        emit(ref fb, sseImmIns(mir.M_SSEI, insts.PCLMULQDQ, mir.regOp(d), mir.regOp(rb), if k == ir.VOP_CLMULHI { 17 } else { 0 }));
        return;
    }
    if ir.vopAesX86(k) {
        // aesenc, aesenclast: d = a op b (AES-NI: the program asks first)
        let d = def(ref fb, f, v);
        let ra = reg(ref fb, f, x);
        let rb = reg(ref fb, f, f.vArgs[v][1]);
        copy(ref fb, d, ra);
        emit(ref fb, sseIns(if k == ir.VOP_AESENC { insts.AESENC } else { insts.AESENCLAST }, mir.regOp(d), mir.regOp(rb)));
        return;
    }
    if ir.vopSha(k) || ir.vopAes(k) { panic("{f.name}: v{v}: {ir.vopName(k)} is an arm64 instruction"); }
    if f.vType[v] == ir.I32X8 || f.vType[x] == ir.I32X8 {
        genVop8(ref fb, f, v);
        return;
    }
    let d = def(ref fb, f, v);
    let ra = reg(ref fb, f, x);
    if ir.vopShift(k) {
        let amt = f.vArgs[v][1];
        copy(ref fb, d, ra);
        if f.vOp[amt] == ir.OP_CONST {
            let n = f.constInt(amt) & ir.vopShiftMask(k);
            if n == 0 { return; }
            emit(ref fb, sseImmIns(mir.M_SSEI, vopShiftOp(k, false, true), mir.regOp(d), mir.regOp(d), n));
            return;
        }
        let g = ref fb.mf.newVreg(mir.CLS_GPR);
        valueInto(ref fb, f, g, amt);
        alu(ref fb, insts.AND, 4, g, mir.immOp(ir.vopShiftMask(k)));
        let cnt = ref fb.mf.newWide();
        emit2(ref fb, mir.M_MOV, 4, mir.regOp(cnt), mir.regOp(g));
        emit(ref fb, sseIns(vopShiftOp(k, false, false), mir.regOp(d), mir.regOp(cnt)));
        return;
    }
    if k == ir.VOP_ABS16 {
        let z = ref fb.mf.newWide();
        emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(z)));
        emit(ref fb, sseIns(insts.PSUBW, mir.regOp(z), mir.regOp(ra)));
        copy(ref fb, d, ra);
        emit(ref fb, sseIns(insts.PMAXSW, mir.regOp(d), mir.regOp(z)));
        return;
    }
    if k == ir.VOP_ABS32 {
        let m = ref fb.mf.newWide();
        copy(ref fb, m, ra);
        emit(ref fb, sseImmIns(mir.M_SSEI, insts.PSRAD_I, mir.regOp(m), mir.regOp(m), 31));
        copy(ref fb, d, ra);
        emit(ref fb, sseIns(insts.PXOR, mir.regOp(d), mir.regOp(m)));
        emit(ref fb, sseIns(insts.PSUBD, mir.regOp(d), mir.regOp(m)));
        return;
    }
    let rb = reg(ref fb, f, f.vArgs[v][1]);
    let sop = vopSse(k);
    if sop != 0 {
        copy(ref fb, d, ra);
        emit(ref fb, sseIns(sop, mir.regOp(d), mir.regOp(rb)));
        return;
    }
    if k == ir.VOP_SIGNS16 || k == ir.VOP_SIGNS32 {
        let w16 = k == ir.VOP_SIGNS16;
        // m: all ones where b < 0; z: all ones where b == 0
        let m = ref fb.mf.newWide();
        copy(ref fb, m, rb);
        emit(ref fb, sseImmIns(mir.M_SSEI, if w16 { insts.PSRAW_I } else { insts.PSRAD_I }, mir.regOp(m), mir.regOp(m), if w16 { 15 } else { 31 }));
        let z = ref fb.mf.newWide();
        emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(z)));
        emit(ref fb, sseIns(if w16 { insts.PCMPEQW } else { insts.PCMPEQD }, mir.regOp(z), mir.regOp(rb)));
        // (a ^ m) - m negates where m is set; pandn clears where z is
        let x1 = ref fb.mf.newWide();
        copy(ref fb, x1, ra);
        emit(ref fb, sseIns(insts.PXOR, mir.regOp(x1), mir.regOp(m)));
        emit(ref fb, sseIns(if w16 { insts.PSUBW } else { insts.PSUBD }, mir.regOp(x1), mir.regOp(m)));
        emit(ref fb, sseIns(insts.PANDN, mir.regOp(z), mir.regOp(x1)));
        copy(ref fb, d, z);
        return;
    }
    if k == ir.VOP_HADD32 {
        // (a0 a2 b0 b2) + (a1 a3 b1 b3)
        let ev = ref fb.mf.newWide();
        copy(ref fb, ev, ra);
        emit(ref fb, sseImmIns(mir.M_SSEI, insts.SHUFPS, mir.regOp(ev), mir.regOp(rb), 136));
        let od = ref fb.mf.newWide();
        copy(ref fb, od, ra);
        emit(ref fb, sseImmIns(mir.M_SSEI, insts.SHUFPS, mir.regOp(od), mir.regOp(rb), 221));
        emit(ref fb, sseIns(insts.PADDD, mir.regOp(ev), mir.regOp(od)));
        copy(ref fb, d, ev);
        return;
    }
    if k == ir.VOP_HADD16 {
        // each dword's two words summed in its low word, sign-extended to
        // the dword, then a's and b's packed (in range: no saturation)
        var hs = List<int>();
        for src in [ra, rb] {
            let s = ref fb.mf.newWide();
            copy(ref fb, s, src);
            let t = ref fb.mf.newWide();
            copy(ref fb, t, src);
            emit(ref fb, sseImmIns(mir.M_SSEI, insts.PSRLD_I, mir.regOp(t), mir.regOp(t), 16));
            emit(ref fb, sseIns(insts.PADDW, mir.regOp(s), mir.regOp(t)));
            emit(ref fb, sseImmIns(mir.M_SSEI, insts.PSLLD_I, mir.regOp(s), mir.regOp(s), 16));
            emit(ref fb, sseImmIns(mir.M_SSEI, insts.PSRAD_I, mir.regOp(s), mir.regOp(s), 16));
            ref hs.push(s);
        }
        emit(ref fb, sseIns(insts.PACKSSDW, mir.regOp(hs[0]), mir.regOp(hs[1])));
        copy(ref fb, d, hs[0]);
        return;
    }
    if k == ir.VOP_MUL32 {
        // the even lanes' products, then the odd lanes' (moved to the even
        // places), their low halves gathered and interleaved
        let ev = ref fb.mf.newWide();
        copy(ref fb, ev, ra);
        emit(ref fb, sseIns(insts.PMULUDQ, mir.regOp(ev), mir.regOp(rb)));
        let od = ref fb.mf.newWide();
        emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFD, mir.regOp(od), mir.regOp(ra), 245));
        let ob = ref fb.mf.newWide();
        emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFD, mir.regOp(ob), mir.regOp(rb), 245));
        emit(ref fb, sseIns(insts.PMULUDQ, mir.regOp(od), mir.regOp(ob)));
        emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFD, mir.regOp(d), mir.regOp(ev), 8));
        let o2 = ref fb.mf.newWide();
        emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFD, mir.regOp(o2), mir.regOp(od), 8));
        emit(ref fb, sseIns(insts.PUNPCKLDQ, mir.regOp(d), mir.regOp(o2)));
        return;
    }
    let unsigned = k == ir.VOP_GTU8 || k == ir.VOP_GTU32 || k == ir.VOP_MINU32 || k == ir.VOP_MAXU32;
    // m = a > b, signed, or unsigned with both sides biased by the sign bit
    let m = ref fb.mf.newWide();
    copy(ref fb, m, ra);
    var cb = rb;
    if unsigned {
        let bias = laneMask128(ref fb, ir.I32, if k == ir.VOP_GTU8 { 2155905152 } else { 2147483648 });
        cb = ref fb.mf.newWide();
        copy(ref fb, cb, rb);
        emit(ref fb, sseIns(insts.PXOR, mir.regOp(cb), bias));
        emit(ref fb, sseIns(insts.PXOR, mir.regOp(m), bias));
    }
    emit(ref fb, sseIns(if k == ir.VOP_GTU8 { insts.PCMPGTB } else { insts.PCMPGTD }, mir.regOp(m), mir.regOp(cb)));
    if k == ir.VOP_GTU8 || k == ir.VOP_GTU32 {
        copy(ref fb, d, m);
        return;
    }
    if k != ir.VOP_MINS32 && k != ir.VOP_MAXS32 && k != ir.VOP_MINU32 && k != ir.VOP_MAXU32 { panic("{f.name}: v{v}: VOp {ir.vopName(k)}"); }
    // max: a where m, else b; min: b where m, else a
    let isMax = k == ir.VOP_MAXS32 || k == ir.VOP_MAXU32;
    let x1 = ref fb.mf.newWide();
    copy(ref fb, x1, if isMax { ra } else { rb });
    emit(ref fb, sseIns(insts.PAND, mir.regOp(x1), mir.regOp(m)));
    emit(ref fb, sseIns(insts.PANDN, mir.regOp(m), mir.regOp(if isMax { rb } else { ra })));
    emit(ref fb, sseIns(insts.POR, mir.regOp(m), mir.regOp(x1)));
    copy(ref fb, d, m);
}

// genVop8 emits a VOp of I32X8s in AVX2: one instruction each but the
// unsigned compares (biased as in genVop); the halves are vmovaps (the
// low 16 bytes), vextracti128 and vinserti128 (also joining two).
fn genVop8(ref FB fb, view ir.Func f, int v) {
    let k = f.vAuxInt[v];
    let d = def(ref fb, f, v);
    let ra = reg(ref fb, f, f.vArgs[v][0]);
    if k == ir.VOP_GETLO {
        vex(ref fb, insts.VMOVAPS, 16, d, mir.NOREG, mir.regOp(ra), 0);
        return;
    }
    if k == ir.VOP_GETHI {
        vex(ref fb, insts.VEXTRACTI128, 32, d, mir.NOREG, mir.regOp(ra), 1);
        return;
    }
    if ir.vopShift(k) {
        let amt = f.vArgs[v][1];
        if f.vOp[amt] == ir.OP_CONST {
            let n = f.constInt(amt) & ir.vopShiftMask(k);
            if n == 0 {
                copy(ref fb, d, ra);
                return;
            }
            vex(ref fb, vopShiftOp(k, true, true), 32, d, mir.NOREG, mir.regOp(ra), n);
            return;
        }
        let g = ref fb.mf.newVreg(mir.CLS_GPR);
        valueInto(ref fb, f, g, amt);
        alu(ref fb, insts.AND, 4, g, mir.immOp(ir.vopShiftMask(k)));
        let cnt = ref fb.mf.newWide();
        vex(ref fb, insts.VMOVD, 16, cnt, mir.NOREG, mir.regOp(g), 0);
        vex(ref fb, vopShiftOp(k, true, false), 32, d, ra, mir.regOp(cnt), 0);
        return;
    }
    if k == ir.VOP_ABS16 || k == ir.VOP_ABS32 {
        vex(ref fb, if k == ir.VOP_ABS16 { insts.VPABSW } else { insts.VPABSD }, 32, d, mir.NOREG, mir.regOp(ra), 0);
        return;
    }
    let rb = reg(ref fb, f, f.vArgs[v][1]);
    if k == ir.VOP_SETLO || k == ir.VOP_SETHI || k == ir.VOP_JOIN {
        // a join inserts b above a's low 16 bytes (an I32X4's register)
        vex(ref fb, insts.VINSERTI128, 32, d, ra, mir.regOp(rb), if k == ir.VOP_SETLO { 0 } else { 1 });
        return;
    }
    let sop = vopVex(k);
    if sop != 0 {
        vex(ref fb, sop, 32, d, ra, mir.regOp(rb), 0);
        return;
    }
    if k != ir.VOP_GTU8 && k != ir.VOP_GTU32 { panic("{f.name}: v{v}: VOp {ir.vopName(k)} of i32x8"); }
    let w = if k == ir.VOP_GTU8 { 2155905152 } else { 2147483648 };
    var ls = List<int>();
    for i in 0..8 { ref ls.push(w); }
    let bias = pool256(ref fb, ls);
    let ta = ref fb.mf.newYmm();
    vex(ref fb, insts.VPXOR, 32, ta, ra, bias, 0);
    let tb = ref fb.mf.newYmm();
    vex(ref fb, insts.VPXOR, 32, tb, rb, bias, 0);
    vex(ref fb, if k == ir.VOP_GTU8 { insts.VPCMPGTB } else { insts.VPCMPGTD }, 32, d, ta, mir.regOp(tb), 0);
}

// genCpuid emits cpuid (leaf in eax, subleaf in ecx) or xgetbv (register
// in ecx) and takes the register v names.
fn genCpuid(ref FB fb, view ir.Func f, int v) {
    let d = def(ref fb, f, v);
    let k = f.vAuxInt[v];
    if k == 4 {
        valueInto(ref fb, f, mir.R_RCX, f.vArgs[v][0]);
        var ins = mir.mk0(mir.M_XGETBV, 0);
        ref ins.uses.push(mir.R_RCX);
        ref ins.defs.push(mir.R_RAX);
        ref ins.defs.push(mir.R_RDX);
        emit(ref fb, ins);
        copy(ref fb, d, mir.R_RAX);
        return;
    }
    valueInto(ref fb, f, mir.R_RAX, f.vArgs[v][0]);
    valueInto(ref fb, f, mir.R_RCX, f.vArgs[v][1]);
    var ins = mir.mk0(mir.M_CPUID, 0);
    ref ins.uses.push(mir.R_RAX);
    ref ins.uses.push(mir.R_RCX);
    for r in [mir.R_RAX, x86.RBX, mir.R_RCX, mir.R_RDX] { ref ins.defs.push(r); }
    emit(ref fb, ins);
    let regs = [mir.R_RAX, x86.RBX, mir.R_RCX, mir.R_RDX];
    copy(ref fb, d, regs[k]);
}

// genStackAlloc takes the bytes v asks for off the stack (the size in
// rax, the address back in rax).
fn genStackAlloc(ref FB fb, view ir.Func f, int v) {
    let d = def(ref fb, f, v);
    valueInto(ref fb, f, mir.R_RAX, f.vArgs[v][0]);
    var ins = mir.mk0(mir.M_STACKALLOC, 8);
    ref ins.uses.push(mir.R_RAX);
    ref ins.defs.push(mir.R_RAX);
    emit(ref fb, ins);
    copy(ref fb, d, mir.R_RAX);
    fb.mf.dynStack = true;
}

fn cmovIns(int cc, int sz, view mir.Opnd a, view mir.Opnd b) : mir.Inst {
    var ins = mir.mk(mir.M_CMOV, sz, a, b);
    ins.cc = cc;
    ins
}

// clampInner: when m is a select between x and a float constant on a strict
// compare of the two that gives the smaller of them (wantMin) or the larger,
// the constant; else -1.
fn clampInner(view ir.Func f, int m, int x, bool wantMin) : int {
    if f.vOp[m] != ir.OP_SELECT || f.vType[m] != f.vType[x] { return -1; }
    let c = f.vArgs[m][0];
    let a = f.vArgs[m][1];
    let b = f.vArgs[m][2];
    if f.vOp[c] != ir.OP_FCMP { return -1; }
    let u = f.vArgs[c][0];
    let w = f.vArgs[c][1];
    let p = f.vAuxInt[c];
    if (p != ir.PRED_FLT && p != ir.PRED_FGT) || u == w || !((a == u && b == w) || (a == w && b == u)) { return -1; }
    let h = if a == x { b } else if b == x { a } else { -1 };
    if h < 0 || f.vOp[h] != ir.OP_CONST || f.vType[h] != f.vType[x] { return -1; }
    // u < w ? u : w and u > w ? w : u pick the smaller
    if ((p == ir.PRED_FLT) == (a == u)) != wantMin { return -1; }
    h
}

fn genSelect(ref FB fb, view ir.Func f, int v) {
    let c = f.vArgs[v][0];
    let a = f.vArgs[v][1];
    let b = f.vArgs[v][2];
    let d = def(ref fb, f, v);
    if f.vType[v] == ir.I32X8 {
        // mask = cond ? ~0 : 0 in every lane; d = (a & mask) | (b & ~mask)
        let ra = reg(ref fb, f, a);
        let rb = reg(ref fb, f, b);
        let g = ref fb.mf.newVreg(mir.CLS_GPR);
        let ce = cond(ref fb, f, c);
        setcc(ref fb, g, ce);
        emit(ref fb, movzx(1, mir.regOp(g), mir.regOp(g)));
        emit(ref fb, unaryIns(insts.NEG, 4, mir.regOp(g), mir.noOp()));
        let x = ref fb.mf.newWide();
        vex(ref fb, insts.VMOVD, 16, x, mir.NOREG, mir.regOp(g), 0);
        let m = ref fb.mf.newYmm();
        vex(ref fb, insts.VPBROADCASTD, 32, m, mir.NOREG, mir.regOp(x), 0);
        let t1 = ref fb.mf.newYmm();
        vex(ref fb, insts.VPAND, 32, t1, ra, mir.regOp(m), 0);
        let t2 = ref fb.mf.newYmm();
        vex(ref fb, insts.VPANDN, 32, t2, m, mir.regOp(rb), 0);
        vex(ref fb, insts.VPOR, 32, d, t1, mir.regOp(t2), 0);
        return;
    }
    if ir.isFP(f.vType[v]) {
        // mask = cond ? ~0 : 0; d = (a & mask) | (b & ~mask)
        let vec = ir.isVec(f.vType[v]);
        // min and max: a select between the two operands of its own strict
        // compare is what minss/maxss compute (dst < src ? dst : src, or >,
        // with src for an unordered pair and for equal operands, as the
        // select gives its second arm), so x < y ? x : y, x > y ? x : y and
        // both with the arms exchanged are one instruction, dst the arm
        // taken when the compare holds
        if !vec && f.vOp[c] == ir.OP_FCMP && f.vType[f.vArgs[c][0]] == f.vType[v] {
            let x = f.vArgs[c][0];
            let y = f.vArgs[c][1];
            let p = f.vAuxInt[c];
            if (p == ir.PRED_FLT || p == ir.PRED_FGT) && x != y && ((a == x && b == y) || (a == y && b == x)) {
                let isMin = (p == ir.PRED_FLT) == (a == x);
                let rd = reg(ref fb, f, a);
                let rs = reg(ref fb, f, b);
                copy(ref fb, d, rd);
                emit(ref fb, sseIns(sseArith(if isMin { ir.OP_FMIN } else { ir.OP_FMAX }, f.vType[v]), mir.regOp(d), mir.regOp(rs)));
                return;
            }
            // the outer half of a clamp between constants, x < K ? K : m
            // with m the smaller of x and a constant H >= K (as clampTo and
            // v < lo ? lo : (v > hi ? hi : v) are): m is x when x < K and
            // at least K otherwise, so this is maxss(K, m), m for NaN as
            // the select gives; and x > K ? K : (the larger of x and H <= K)
            // is minss(K, m)
            let xk = if y == a { x } else if x == a { y } else { -1 };
            if (p == ir.PRED_FLT || p == ir.PRED_FGT) && xk >= 0 && xk != a && f.vOp[a] == ir.OP_CONST {
                // true when the compare reads x < K, false when x > K
                let below = (p == ir.PRED_FLT) == (y == a);
                let h = clampInner(f, b, xk, below);
                let k = f.vAuxFloat[a];
                if h >= 0 && ((below && k <= f.vAuxFloat[h]) || (!below && k >= f.vAuxFloat[h])) {
                    let rd = reg(ref fb, f, a);
                    let rs = reg(ref fb, f, b);
                    copy(ref fb, d, rd);
                    emit(ref fb, sseIns(sseArith(if below { ir.OP_FMAX } else { ir.OP_FMIN }, f.vType[v]), mir.regOp(d), mir.regOp(rs)));
                    return;
                }
            }
        }
        let ra = reg(ref fb, f, a);
        let rb = reg(ref fb, f, b);
        let m = newReg(ref fb, f.vType[v]);
        if f.vOp[c] == ir.OP_FCMP && fb.absorb[c] && f.vType[f.vArgs[c][0]] == f.vType[v] {
            var x = f.vArgs[c][0];
            var y = f.vArgs[c][1];
            var pred = 0;
            let p = f.vAuxInt[c];
            if p == ir.PRED_FEQ || p == ir.PRED_EQ {
                pred = insts.CMP_EQ;
            } else if p == ir.PRED_FNE || p == ir.PRED_NE {
                pred = insts.CMP_NEQ;
            } else if p == ir.PRED_FLT || p == ir.PRED_SLT || p == ir.PRED_ULT {
                pred = insts.CMP_LT;
            } else if p == ir.PRED_FLE || p == ir.PRED_SLE || p == ir.PRED_ULE {
                pred = insts.CMP_LE;
            } else if p == ir.PRED_FGT || p == ir.PRED_SGT || p == ir.PRED_UGT {
                pred = insts.CMP_LT;
                let z = x;
                x = y;
                y = z;
            } else if p == ir.PRED_FGE || p == ir.PRED_SGE || p == ir.PRED_UGE {
                pred = insts.CMP_LE;
                let z = x;
                x = y;
                y = z;
            } else if p == ir.PRED_FUNO {
                pred = insts.CMP_UNORD;
            } else {
                pred = insts.CMP_ORD;
            }
            let rx = reg(ref fb, f, x);
            let ry = reg(ref fb, f, y);
            copy(ref fb, m, rx);
            emit(ref fb, cmpsIns(ir.size(f.vType[v]), mir.regOp(m), mir.regOp(ry), pred));
        } else {
            let g = ref fb.mf.newVreg(mir.CLS_GPR);
            let ce = cond(ref fb, f, c);
            setcc(ref fb, g, ce);
            emit(ref fb, movzx(1, mir.regOp(g), mir.regOp(g)));
            emit(ref fb, unaryIns(insts.NEG, 8, mir.regOp(g), mir.noOp()));
            emit2(ref fb, mir.M_MOV, 8, mir.regOp(m), mir.regOp(g));
            // a vector's mask covers every lane
            if vec { emit(ref fb, sseImmIns(mir.M_SSEIDEF, insts.PSHUFD, mir.regOp(m), mir.regOp(m), 68)); }
        }
        let x2 = newReg(ref fb, f.vType[v]);
        copy(ref fb, x2, ra);
        emit(ref fb, sseIns(insts.ANDPS, mir.regOp(x2), mir.regOp(m)));
        emit(ref fb, sseIns(insts.ANDNPS, mir.regOp(m), mir.regOp(rb)));
        emit(ref fb, sseIns(insts.ORPS, mir.regOp(m), mir.regOp(x2)));
        copy(ref fb, d, m);
        return;
    }
    let sz = aluSize(f.vType[v]);
    let ra = reg(ref fb, f, a);
    let isAnd = f.vOp[c] == ir.OP_FCMP && fb.absorb[c] && (f.vAuxInt[c] == ir.PRED_FEQ || f.vAuxInt[c] == ir.PRED_EQ);
    if isAnd {
        // d = a; if !c1 d = b; if !c2 d = b
        let rb = reg(ref fb, f, b);
        copy(ref fb, d, ra);
        let ce = cond(ref fb, f, c);
        emit(ref fb, cmovIns(x86.invert(ce.c1), sz, mir.regOp(d), mir.regOp(rb)));
        emit(ref fb, cmovIns(x86.invert(ce.c2), sz, mir.regOp(d), mir.regOp(rb)));
        return;
    }
    // d = b; flags; cmovcc d, a
    valueInto(ref fb, f, d, b);
    let ce = cond(ref fb, f, c);
    emit(ref fb, cmovIns(ce.c1, sz, mir.regOp(d), mir.regOp(ra)));
    if ce.mode == mir.C_OR { emit(ref fb, cmovIns(ce.c2, sz, mir.regOp(d), mir.regOp(ra))); }
}

fn cvtIns(int op, int sz, int sz2, view mir.Opnd a, view mir.Opnd b) : mir.Inst {
    var ins = mir.mk(op, sz, a, b);
    ins.sz2 = sz2;
    ins
}

fn genConv(ref FB fb, view ir.Func f, int v) {
    let t = f.vType[v];
    let a = f.vArgs[v][0];
    let at = f.vType[a];
    let d = def(ref fb, f, v);
    let op = f.vOp[v];
    if op == ir.OP_SEXT || op == ir.OP_ZEXT {
        if at == t {
            valueInto(ref fb, f, d, a);
            return;
        }
        var dsz = 4;
        if ir.size(t) == 8 { dsz = 8; }
        if at == ir.I1 || op == ir.OP_ZEXT {
            if ir.size(at) == 4 && dsz == 4 {
                valueInto(ref fb, f, d, a);
                return;
            }
            let s = src(ref fb, f, a, 8, false, true);
            emit(ref fb, movzx(ir.size(at), mir.regOp(d), s));
            return;
        }
        if ir.size(at) == 4 && dsz == 4 {
            valueInto(ref fb, f, d, a);
            return;
        }
        let s = src(ref fb, f, a, 8, false, true);
        emit(ref fb, movsx(dsz, ir.size(at), mir.regOp(d), s));
    } else if op == ir.OP_TRUNC {
        valueInto(ref fb, f, d, a);
        if t == ir.I1 && at != ir.I1 { alu(ref fb, insts.AND, 4, d, mir.immOp(1)); }
    } else if op == ir.OP_BITCAST {
        if ir.isFloat(at) == ir.isFloat(t) {
            valueInto(ref fb, f, d, a);
            return;
        }
        let r = reg(ref fb, f, a);
        emit2(ref fb, mir.M_MOV, ir.size(t), mir.regOp(d), mir.regOp(r));
    } else if op == ir.OP_FPEXT {
        if at == t {
            valueInto(ref fb, f, d, a);
            return;
        }
        let s = src(ref fb, f, a, 8, false, true);
        emit(ref fb, sseDefIns(insts.CVTSS2SD, mir.regOp(d), s));
    } else if op == ir.OP_FPTRUNC {
        if at == t {
            valueInto(ref fb, f, d, a);
            return;
        }
        let s = src(ref fb, f, a, 8, false, true);
        emit(ref fb, sseDefIns(insts.CVTSD2SS, mir.regOp(d), s));
    } else if op == ir.OP_SITOFP {
        var s = mir.noOp();
        var isz = ir.size(at);
        if ir.size(at) < 4 {
            s = mir.regOp(extend32(ref fb, f, a, at != ir.I1));
            isz = 4;
        } else {
            s = src(ref fb, f, a, 8, false, true);
        }
        emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(d)));
        emit(ref fb, cvtIns(mir.M_CVTSI2S, ir.size(t), isz, mir.regOp(d), s));
    } else if op == ir.OP_UITOFP {
        if ir.size(at) < 8 {
            // zero-extend to 64 bits, then signed 64-bit conversion
            let r = reg(ref fb, f, a);
            let z = ref fb.mf.newVreg(mir.CLS_GPR);
            emit(ref fb, movzx(ir.size(at), mir.regOp(z), mir.regOp(r)));
            emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(d)));
            emit(ref fb, cvtIns(mir.M_CVTSI2S, ir.size(t), 8, mir.regOp(d), mir.regOp(z)));
            return;
        }
        // u64: halve with sticky bit if negative, convert, double.
        let x = reg(ref fb, f, a);
        let h = ref fb.mf.newVreg(mir.CLS_GPR);
        let lo = ref fb.mf.newVreg(mir.CLS_GPR);
        copy(ref fb, h, x);
        shiftImm(ref fb, insts.SHR, 8, h, 1);
        copy(ref fb, lo, x);
        alu(ref fb, insts.AND, 4, lo, mir.immOp(1));
        alu(ref fb, insts.OR, 8, h, mir.regOp(lo));
        emit2(ref fb, mir.M_TEST, 8, mir.regOp(x), mir.regOp(x));
        emit(ref fb, cmovIns(x86.COND_NS, 8, mir.regOp(h), mir.regOp(x)));
        emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(d)));
        emit(ref fb, cvtIns(mir.M_CVTSI2S, ir.size(t), 8, mir.regOp(d), mir.regOp(h)));
        let s = ref fb.mf.newVreg(mir.CLS_GPR);
        copy(ref fb, s, x);
        shiftImm(ref fb, insts.SAR, 8, s, 63);
        let m = ref fb.mf.newVreg(mir.CLS_XMM);
        emit2(ref fb, mir.M_MOV, 8, mir.regOp(m), mir.regOp(s));
        emit(ref fb, sseIns(insts.ANDPS, mir.regOp(m), mir.regOp(d)));
        var add = insts.ADDSD;
        if t == ir.F32 { add = insts.ADDSS; }
        emit(ref fb, sseIns(add, mir.regOp(d), mir.regOp(m)));
    } else if op == ir.OP_FPTOSI {
        var dsz = 4;
        if ir.size(t) == 8 { dsz = 8; }
        let s = src(ref fb, f, a, 8, false, true);
        emit(ref fb, cvtIns(mir.M_CVTTS2SI, dsz, ir.size(at), mir.regOp(d), s));
    } else if op == ir.OP_FPTOUI {
        if ir.size(t) < 8 {
            // convert via 64-bit signed conversion (exact for the u32 range)
            let s = src(ref fb, f, a, 8, false, true);
            emit(ref fb, cvtIns(mir.M_CVTTS2SI, 8, ir.size(at), mir.regOp(d), s));
            return;
        }
        // r = x < 2^63 ? cvt(x) : cvt(x - 2^63) ^ (1<<63)
        let x = reg(ref fb, f, a);
        var limBits = 4890909195324358656;
        if at == ir.F32 { limBits = 1593835520; }
        let limm = floatBitsMem(ref fb, at, limBits);
        let y = ref fb.mf.newVreg(mir.CLS_XMM);
        copy(ref fb, y, x);
        var sub = insts.SUBSD;
        if at == ir.F32 { sub = insts.SUBSS; }
        emit(ref fb, sseIns(sub, mir.regOp(y), limm));
        let hi = ref fb.mf.newVreg(mir.CLS_GPR);
        emit(ref fb, cvtIns(mir.M_CVTTS2SI, 8, ir.size(at), mir.regOp(hi), mir.regOp(y)));
        let sign = ref fb.mf.newVreg(mir.CLS_GPR);
        movImm(ref fb, sign, ir.I64, eval.MIN_INT);
        alu(ref fb, insts.XOR, 8, hi, mir.regOp(sign));
        emit(ref fb, cvtIns(mir.M_CVTTS2SI, 8, ir.size(at), mir.regOp(d), mir.regOp(x)));
        emit(ref fb, sseIns(ucomis(at), mir.regOp(x), limm));
        emit(ref fb, cmovIns(x86.COND_AE, 8, mir.regOp(d), mir.regOp(hi)));
    }
}
