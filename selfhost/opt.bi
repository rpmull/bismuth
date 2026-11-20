// opt: IR optimizations and an IR printer.
//
// The IR is not in SSA form, but most registers are assigned once (the
// temporaries lowering creates, and let bindings). A register with a
// single definition holds one value wherever it is read, since its
// definition comes before every use. The passes rely on that:
//
//   - copy propagation: d = s with d and s each assigned once
//   - constant folding and algebraic simplification
//   - local value numbering: repeated arithmetic, address computations and
//     loads within a block reuse the first result; a store forwards its
//     value to later loads of the same address until memory may change
//   - dead code elimination of unused pure instructions
//   - branch folding, jump threading and merging a block into its only
//     predecessor
//   - inlining of small functions, then the passes again on the result

import ir;
import util;

const INLINE_MAX = 30;
const INLINE_LOOP = 90;
const INLINE_ONCE = 400;
const INLINE_TINY = 0;
const INLINE_SLACK = 60;
const CALLER_MAX = 3000;

fn optimize(ref ir.Program p) {
    var i = 0;
    while i < p.funcs.len() {
        simplify(ref p.funcs[i]);
        i += 1;
    }
    i = 0;
    while i < p.funcs.len() {
        if accumulateRecursion(ref p.funcs[i], i) { simplify(ref p.funcs[i]); }
        if inlineSelf(ref p.funcs[i], i) { simplify(ref p.funcs[i]); }
        i += 1;
    }
    var round = 0;
    while round < 2 {
        var any = false;
        var sizes = List<int>.withCapacity(p.funcs.len());
        var g = 0;
        while g < p.funcs.len() {
            ref sizes.push(if inlinable(p.funcs[g], g) { instCount(p.funcs[g]) } else { -1 });
            g += 1;
        }
        // call sites per function, not counting calls to itself
        var sites = util.ints(p.funcs.len(), 0);
        g = 0;
        while g < p.funcs.len() {
            for blk in p.funcs[g].blocks {
                for x in blk {
                    if p.funcs[g].op[x] == ir.O_CALL && p.funcs[g].imm[x] != g { sites[p.funcs[g].imm[x]] += 1; }
                }
            }
            g += 1;
        }
        sites[p.entry] += 1;
        i = 0;
        while i < p.funcs.len() {
            if inlineCalls(ref p, i, sizes, sites) {
                simplify(ref p.funcs[i]);
                any = true;
            }
            i += 1;
        }
        if !any { break; }
        round += 1;
    }
    var noRet = List<bool>.withCapacity(p.funcs.len());
    for fn0 in p.funcs { ref noRet.push(fn0.noReturn); }
    i = 0;
    while i < p.funcs.len() {
        if p.funcs[i].blocks.len() > 0 {
            var again = hoistLoops(ref p.funcs[i], noRet);
            if removeBoundsChecks(ref p.funcs[i]) { again = true; }
            if again { simplify(ref p.funcs[i]); }
        }
        i += 1;
    }
    removeDead(ref p);
}

// ---------------------------------------------------------------- facts

// Facts records, per register, how many times it is assigned and by which
// instruction (for registers assigned once).
struct Facts {
    List<int> defCount;
    List<int> defInst;
    List<int> useCount;
}

fn facts(view ir.Func f) : Facts {
    var fa = Facts { defCount: List<int>(), defInst: List<int>(), useCount: List<int>() };
    var v = 0;
    while v < f.nvregs {
        ref fa.defCount.push(if v < f.nparams { 1 } else { 0 });
        ref fa.defInst.push(-1);
        ref fa.useCount.push(0);
        v += 1;
    }
    for blk in f.blocks {
        for i in blk {
            if f.hasDst(i) {
                let d = f.dst[i];
                fa.defCount[d] += 1;
                fa.defInst[d] = i;
            }
            let nu = f.useCount(i);
            var k = 0;
            while k < nu {
                fa.useCount[f.useAt(i, k)] += 1;
                k += 1;
            }
        }
    }
    fa
}

fn single(view Facts fa, int v) : bool { fa.defCount[v] == 1 }

fn isConst(view ir.Func f, view Facts fa, int v) : bool {
    fa.defCount[v] == 1 && fa.defInst[v] >= 0 && f.op[fa.defInst[v]] == ir.O_CONST
}

fn constOf(view ir.Func f, view Facts fa, int v) : int { f.imm[fa.defInst[v]] }

// ---------------------------------------------------------------- operands

// replaceUses rewrites the register operands of instruction i through map.
fn replaceUses(ref ir.Func f, int i, view List<int> map) : bool {
    let o = f.op[i];
    let nu = f.useCount(i);
    var changed = false;
    var k = 0;
    while k < nu {
        if o == ir.O_CALL || o == ir.O_SYSCALL {
            let j = f.a[i] + k;
            let r = map[f.args[j]];
            if r != f.args[j] {
                f.args[j] = r;
                changed = true;
            }
        } else if k == 0 {
            let r = map[f.a[i]];
            if r != f.a[i] {
                f.a[i] = r;
                changed = true;
            }
        } else {
            let r = map[f.b[i]];
            if r != f.b[i] {
                f.b[i] = r;
                changed = true;
            }
        }
        k += 1;
    }
    changed
}

fn setOp(ref ir.Func f, int i, int op, int a, int b, int imm) {
    f.op[i] = op;
    f.a[i] = a;
    f.b[i] = b;
    f.imm[i] = imm;
}

fn isPow2(int v) : int {
    if v <= 0 { return -1; }
    var k = 0;
    var x = 1;
    while x < v && k < 62 {
        x *= 2;
        k += 1;
    }
    if x == v { k } else { -1 }
}

fn fitsSmall(int v) : bool { v > -1073741824 && v < 1073741824 }

// ---------------------------------------------------------------- simplify

fn simplify(ref ir.Func f) {
    var iter = 0;
    while iter < 4 {
        var changed = false;
        removeUnreachable(ref f);
        // propagation, folding and value numbering change operands and
        // turn definitions into simpler ones, but never add or remove a
        // definition, so one set of facts serves all three
        let fa = facts(f);
        if propagate(ref f, fa) { changed = true; }
        if fold(ref f, fa) { changed = true; }
        if expandDivs(ref f) { changed = true; }
        if f.nvregs == fa.defCount.len() {
            if valueNumber(ref f, fa) { changed = true; }
        }
        if f.nvregs == fa.defCount.len() {
            if dce(ref f, fa) { changed = true; }
        }
        if threadJumps(ref f) { changed = true; }
        if duplicateReturns(ref f) { changed = true; }
        if mergeBlocks(ref f) { changed = true; }
        if localCopies(ref f) { changed = true; }
        if !changed { break; }
        iter += 1;
    }
    compact(ref f);
}

// compact rebuilds f with only the instructions its blocks still hold,
// numbering them and its registers densely (parameters keep theirs).
fn compact(ref ir.Func f) {
    var g = ir.newFunc(f.name, f.nparams);
    g.noReturn = f.noReturn;
    var pc = 0;
    while pc < f.nparams {
        g.cls[pc] = f.cls[pc];
        pc += 1;
    }
    g.noInline = f.noInline;
    g.nslots = f.nslots;
    var regMap = util.ints(f.nvregs, -1);
    var p = 0;
    while p < f.nparams {
        regMap[p] = p;
        p += 1;
    }
    var b = 0;
    while b < f.blocks.len() {
        ref g.newBlock();
        b += 1;
    }
    b = 0;
    while b < f.blocks.len() {
        for i in f.blocks[b] {
            let o = f.op[i];
            let nu = f.useCount(i);
            var dst = f.dst[i];
            if f.hasDst(i) {
                if regMap[dst] < 0 { regMap[dst] = ref g.newRegOf(f.cls[dst]); }
                dst = regMap[dst];
            }
            var a = f.a[i];
            var bb = f.b[i];
            if o == ir.O_CALL || o == ir.O_SYSCALL {
                a = g.args.len();
                var k = 0;
                while k < nu {
                    let u = f.args[f.a[i] + k];
                    if regMap[u] < 0 { regMap[u] = ref g.newRegOf(f.cls[u]); }
                    ref g.args.push(regMap[u]);
                    k += 1;
                }
            } else {
                if nu >= 1 {
                    if regMap[a] < 0 { regMap[a] = ref g.newRegOf(f.cls[a]); }
                    a = regMap[a];
                }
                if nu >= 2 {
                    if regMap[bb] < 0 { regMap[bb] = ref g.newRegOf(f.cls[bb]); }
                    bb = regMap[bb];
                }
            }
            let ni = ref g.inst(o, dst, a, bb, f.c[i], f.d[i], f.imm[i]);
            ref g.blocks[b].push(ni);
        }
        b += 1;
    }
    f = g;
}

fn removeUnreachable(ref ir.Func f) {
    let nb = f.blocks.len();
    var seen = util.bools(nb, false);
    var i = 0;
    var stack = List<int>();
    ref stack.push(0);
    seen[0] = true;
    while stack.len() > 0 {
        let b = stack[stack.len() - 1];
        ref stack.truncate(stack.len() - 1);
        var q = 0;
        while q < f.succCount(b) {
            let s = f.succAt(b, q);
            if !seen[s] {
                seen[s] = true;
                ref stack.push(s);
            }
            q += 1;
        }
    }
    i = 0;
    while i < nb {
        if !seen[i] && f.blocks[i].len() > 0 { ref f.blocks[i].clear(); }
        i += 1;
    }
}

// propagate replaces each register copied once from a register assigned
// once with the original.
fn propagate(ref ir.Func f, view Facts fa) : bool {
    var map = List<int>.withCapacity(f.nvregs);
    var v = 0;
    while v < f.nvregs {
        ref map.push(v);
        v += 1;
    }
    var any = false;
    for blk in f.blocks {
        for i in blk {
            if f.op[i] == ir.O_MOV {
                let d = f.dst[i];
                let s = f.a[i];
                if d != s && single(fa, d) && single(fa, s) && (fa.defInst[s] >= 0 || s < f.nparams) {
                    map[d] = s;
                    any = true;
                }
            }
        }
    }
    if !any { return false; }
    // resolve chains
    v = 0;
    while v < f.nvregs {
        var r = map[v];
        var guard = 0;
        while map[r] != r && guard < 64 {
            r = map[r];
            guard += 1;
        }
        map[v] = r;
        v += 1;
    }
    var changed = false;
    for blk in f.blocks {
        for i in blk {
            if replaceUses(ref f, i, map) { changed = true; }
        }
    }
    changed
}

fn fold(ref ir.Func f, view Facts fa) : bool {
    var changed = false;
    var b = 0;
    while b < f.blocks.len() {
        var k = 0;
        while k < f.blocks[b].len() {
            let i = f.blocks[b][k];
            let nv = f.nvregs;
            if foldInst(ref f, fa, i) {
                changed = true;
                // a new register makes the facts stale: start over
                if f.nvregs != nv { return true; }
            }
            k += 1;
        }
        b += 1;
    }
    changed
}

fn foldInst(ref ir.Func f, view Facts fa, int i) : bool {
    let o = f.op[i];
    let a = f.a[i];
    let b = f.b[i];
    if o >= ir.O_ADD && o <= ir.O_SHR {
        let ca = isConst(f, fa, a);
        let cb = isConst(f, fa, b);
        if ca && cb {
            // integers wrap in both compilers, so folding is exact; only
            // shifts out of range and division traps are left alone
            let x = constOf(f, fa, a);
            let y = constOf(f, fa, b);
            var ok = true;
            if (o == ir.O_SHL || o == ir.O_SHR) && (y < 0 || y > 63) { ok = false; }
            if (o == ir.O_DIV || o == ir.O_REM) && (y == 0 || (y == -1 && x == -9223372036854775807 - 1)) { ok = false; }
            if ok {
                let r = match o {
                    3 => x + y,
                    4 => x - y,
                    5 => x * y,
                    6 => x / y,
                    7 => x % y,
                    8 => x & y,
                    9 => x | y,
                    10 => x ^ y,
                    11 => x << y,
                    _ => x >> y,
                };
                setOp(ref f, i, ir.O_CONST, -1, -1, r);
                return true;
            }
        }
        if cb {
            let y = constOf(f, fa, b);
            if (y == 0 && (o == ir.O_ADD || o == ir.O_SUB || o == ir.O_OR || o == ir.O_XOR || o == ir.O_SHL || o == ir.O_SHR)) || (y == 1 && (o == ir.O_MUL || o == ir.O_DIV)) {
                setOp(ref f, i, ir.O_MOV, a, -1, 0);
                return true;
            }
            if y == 0 && (o == ir.O_MUL || o == ir.O_AND) {
                setOp(ref f, i, ir.O_CONST, -1, -1, 0);
                return true;
            }
            if o == ir.O_MUL {
                let k = isPow2(y);
                if k > 0 {
                    // turn x * 2^k into x << k, reusing b's slot for a new constant
                    let c = ref f.newReg();
                    let ci = ref f.inst(ir.O_CONST, c, -1, -1, -1, -1, k);
                    ref insertBefore(ref f, i, ci);
                    setOp(ref f, i, ir.O_SHL, a, c, 0);
                    return true;
                }
            }
        }
        if ca && (o == ir.O_ADD || o == ir.O_MUL || o == ir.O_AND || o == ir.O_OR || o == ir.O_XOR) {
            let x = constOf(f, fa, a);
            if (x == 0 && (o == ir.O_ADD || o == ir.O_OR || o == ir.O_XOR)) || (x == 1 && o == ir.O_MUL) {
                setOp(ref f, i, ir.O_MOV, b, -1, 0);
                return true;
            }
        }
        return false;
    }
    if (o == ir.O_LOAD || o == ir.O_STORE) && single(fa, a) && fa.defInst[a] >= 0 {
        let ai = fa.defInst[a];
        if f.op[ai] == ir.O_ADD && single(fa, f.a[ai]) && isConst(f, fa, f.b[ai]) {
            let c = constOf(f, fa, f.b[ai]) + f.imm[i];
            if c > -1073741824 && c < 1073741824 {
                f.a[i] = f.a[ai];
                f.imm[i] = c;
                return true;
            }
        }
        if f.op[ai] == ir.O_SUB && single(fa, f.a[ai]) && isConst(f, fa, f.b[ai]) {
            let c = f.imm[i] - constOf(f, fa, f.b[ai]);
            if c > -1073741824 && c < 1073741824 {
                f.a[i] = f.a[ai];
                f.imm[i] = c;
                return true;
            }
        }
        return false;
    }
    if o == ir.O_CMP && isConst(f, fa, a) && isConst(f, fa, b) {
        let r = if ir.evalCC(f.c[i], constOf(f, fa, a), constOf(f, fa, b)) { 1 } else { 0 };
        setOp(ref f, i, ir.O_CONST, -1, -1, r);
        return true;
    }
    if o == ir.O_BRCMP {
        if isConst(f, fa, a) && isConst(f, fa, b) {
            let t = if ir.evalCC(f.c[i], constOf(f, fa, a), constOf(f, fa, b)) { f.imm[i] } else { f.d[i] };
            setOp(ref f, i, ir.O_JMP, t, -1, 0);
            return true;
        }
        if f.imm[i] == f.d[i] {
            setOp(ref f, i, ir.O_JMP, f.imm[i], -1, 0);
            return true;
        }
        // branch on (x cc y) != 0 or == 0: branch on the comparison itself
        if (f.c[i] == ir.CC_NE || f.c[i] == ir.CC_EQ) && isConst(f, fa, b) && constOf(f, fa, b) == 0 && single(fa, a) && fa.defInst[a] >= 0 {
            let di = fa.defInst[a];
            if f.op[di] == ir.O_CMP && single(fa, f.a[di]) && single(fa, f.b[di]) {
                let cc = if f.c[i] == ir.CC_NE { f.c[di] } else { ir.negateCC(f.c[di]) };
                f.a[i] = f.a[di];
                f.b[i] = f.b[di];
                f.c[i] = cc;
                return true;
            }
        }
        return false;
    }
    if o == ir.O_BR && isConst(f, fa, a) {
        let t = if constOf(f, fa, a) != 0 { f.b[i] } else { f.c[i] };
        setOp(ref f, i, ir.O_JMP, t, -1, 0);
        return true;
    }
    false
}

// insertBefore puts instruction ni just before instruction i in its block.
fn insertBefore(ref ir.Func f, int i, int ni) {
    var b = 0;
    while b < f.blocks.len() {
        var k = 0;
        let n = f.blocks[b].len();
        while k < n {
            if f.blocks[b][k] == i {
                var nl = List<int>();
                var j = 0;
                while j < n {
                    if j == k { ref nl.push(ni); }
                    ref nl.push(f.blocks[b][j]);
                    j += 1;
                }
                f.blocks[b] = nl;
                return;
            }
            k += 1;
        }
        b += 1;
    }
}

// ---------------------------------------------------------------- value numbering

fn lvnKey(int op, int a, int b, int c, int imm, int epoch) : int {
    var h = op * 1000003 + (a + 7) * 8191;
    h = (h & 268435455) * 31 + (b + 7) * 131 + (c + 3) * 17;
    h = (h & 268435455) * 31 + (imm & 268435455) + epoch * 65537;
    h & 1073741823
}

fn valueNumber(ref ir.Func f, view Facts fa) : bool {
    var changed = false;
    var table = util.IntMap.withSize(f.op.len() * 2);
    // stamp[i] is the block whose table entry instruction i is; entries of
    // other blocks are ignored
    var stamp = util.ints(f.op.len(), -1);
    var n = 0;
    var b = 0;
    while b < f.blocks.len() {
        // loads are keyed by epochs that stores bump: any store or call
        // bumps `epoch`, which keys untagged loads; untagged stores and calls
        // also bump `world`; a tagged store bumps its tag's count. A tagged
        // load's key combines world with its tag's count, and string loads
        // need neither, since strings never change.
        var epoch = 0;
        var world = 0;
        var tagEpoch = util.IntMap.new();
        var k = 0;
        while k < f.blocks[b].len() {
            let i = f.blocks[b][k];
            let o = f.op[i];
            if o == ir.O_STORE || o == ir.O_CALL || o == ir.O_SYSCALL {
                epoch += 1;
                if o != ir.O_STORE || f.d[i] == 0 {
                    world += 1;
                } else {
                    let te = tagEpoch.get(f.d[i]);
                    ref tagEpoch.put(f.d[i], if te < 0 { 1 } else { te + 1 });
                }
                if o == ir.O_STORE && f.c[i] == 8 && single(fa, f.a[i]) && single(fa, f.b[i]) {
                    // forward the stored value to later loads of the address
                    let key = lvnKey(ir.O_LOAD, f.a[i], -1, 8, f.imm[i], loadEpoch(f.d[i], epoch, world, tagEpoch) + b * 4096);
                    ref table.put(key, i + 1000000000);
                    stamp[i] = b;
                }
            } else if f.hasDst(i) && single(fa, f.dst[i]) {
                let pure = (o >= ir.O_ADD && o <= ir.O_LOAD && o != ir.O_DIV && o != ir.O_REM) || o == ir.O_GADDR || o == ir.O_SLOT || o == ir.O_CONST;
                var operandsOk = pure;
                if pure && o != ir.O_CONST && o != ir.O_GADDR && o != ir.O_SLOT {
                    if !single(fa, f.a[i]) { operandsOk = false; }
                    let unaryOp = o == ir.O_NEG || o == ir.O_NOT || o == ir.O_LOAD;
                    if !unaryOp && !single(fa, f.b[i]) { operandsOk = false; }
                }
                if pure && operandsOk {
                    let bb = if o == ir.O_NEG || o == ir.O_NOT || o == ir.O_LOAD { -1 } else { f.b[i] };
                    let ep = (if o == ir.O_LOAD { loadEpoch(f.d[i], epoch, world, tagEpoch) } else { 0 }) + b * 4096;
                    let key = lvnKey(o, f.a[i], bb, f.c[i], f.imm[i], ep);
                    let prev = table.get(key);
                    var hit = -1;
                    if prev >= 1000000000 {
                        let si = prev - 1000000000;
                        if stamp[si] == b && o == ir.O_LOAD && f.a[si] == f.a[i] && f.imm[si] == f.imm[i] && f.c[i] == 8 && f.d[si] == f.d[i] { hit = f.b[si]; }
                    } else if prev >= 0 && stamp[prev] == b {
                        if f.op[prev] == o && f.a[prev] == f.a[i] && f.c[prev] == f.c[i] && f.imm[prev] == f.imm[i] && (bb < 0 || f.b[prev] == f.b[i]) && (o != ir.O_LOAD || f.d[prev] == f.d[i]) {
                            hit = f.dst[prev];
                        }
                    }
                    if hit >= 0 && hit != f.dst[i] {
                        setOp(ref f, i, ir.O_MOV, hit, -1, 0);
                        changed = true;
                    } else if hit < 0 {
                        ref table.put(key, i);
                        stamp[i] = b;
                    }
                }
            }
            k += 1;
        }
        b += 1;
    }
    changed
}

fn loadEpoch(int tag, int epoch, int world, view util.IntMap tagEpoch) : int {
    if tag == 0 { return epoch; }
    if tag == 2 { return 0; }
    let te = tagEpoch.get(tag);
    world * 65536 + (if te < 0 { 0 } else { te }) + 1
}

// ---------------------------------------------------------------- dead code

fn dce(ref ir.Func f, view Facts fa) : bool {
    var counts = util.ints(f.nvregs, 0);
    var v = 0;
    for blk in f.blocks {
        for i in blk {
            let nu = f.useCount(i);
            var k = 0;
            while k < nu {
                counts[f.useAt(i, k)] += 1;
                k += 1;
            }
        }
    }
    var dead = util.bools(f.op.len(), false);
    var n = 0;
    var work = List<int>();
    for blk in f.blocks {
        for i in blk {
            if f.hasDst(i) && f.isPure(i) && counts[f.dst[i]] == 0 {
                ref work.push(i);
            } else if f.op[i] == ir.O_MOV && f.a[i] == f.dst[i] {
                ref work.push(i);
            }
        }
    }
    if work.len() == 0 { return false; }
    while work.len() > 0 {
        let i = work[work.len() - 1];
        ref work.truncate(work.len() - 1);
        if dead[i] { continue; }
        dead[i] = true;
        let nu = f.useCount(i);
        var k = 0;
        while k < nu {
            let u = f.useAt(i, k);
            counts[u] -= 1;
            if counts[u] == 0 && fa.defCount[u] == 1 {
                let di = fa.defInst[u];
                if di >= 0 && !dead[di] && f.isPure(di) { ref work.push(di); }
            }
            k += 1;
        }
    }
    var b = 0;
    while b < f.blocks.len() {
        var any = false;
        for i in f.blocks[b] { if dead[i] { any = true; } }
        if any {
            var keep = List<int>();
            for i in f.blocks[b] { if !dead[i] { ref keep.push(i); } }
            f.blocks[b] = keep;
        }
        b += 1;
    }
    true
}

// ---------------------------------------------------------------- control flow

fn retarget(view ir.Func f, view List<int> fwd, int t) : int {
    var x = t;
    var guard = 0;
    while fwd[x] >= 0 && fwd[x] != x && guard < 32 {
        x = fwd[x];
        guard += 1;
    }
    x
}

// threadJumps sends branches to empty blocks straight to their targets.
fn threadJumps(ref ir.Func f) : bool {
    var fwd = List<int>();
    var b = 0;
    var any = false;
    while b < f.blocks.len() {
        var t = -1;
        if b != 0 && f.blocks[b].len() == 1 {
            let i = f.blocks[b][0];
            if f.op[i] == ir.O_JMP && f.a[i] != b {
                t = f.a[i];
                any = true;
            }
        }
        ref fwd.push(t);
        b += 1;
    }
    if !any { return false; }
    var changed = false;
    b = 0;
    while b < f.blocks.len() {
        let n = f.blocks[b].len();
        if n > 0 {
            let i = f.blocks[b][n - 1];
            let o = f.op[i];
            if o == ir.O_JMP {
                let t = retarget(f, fwd, f.a[i]);
                if t != f.a[i] {
                    f.a[i] = t;
                    changed = true;
                }
            } else if o == ir.O_BR {
                let t = retarget(f, fwd, f.b[i]);
                let e = retarget(f, fwd, f.c[i]);
                if t != f.b[i] || e != f.c[i] {
                    f.b[i] = t;
                    f.c[i] = e;
                    changed = true;
                }
            } else if o == ir.O_BRCMP || o == ir.O_BRFCMP {
                let t = retarget(f, fwd, f.imm[i]);
                let e = retarget(f, fwd, f.d[i]);
                if t != f.imm[i] || e != f.d[i] {
                    f.imm[i] = t;
                    f.d[i] = e;
                    changed = true;
                }
            }
        }
        b += 1;
    }
    changed
}

// mergeBlocks appends a block to its predecessor when that predecessor
// jumps only to it and nothing else jumps to it.
fn mergeBlocks(ref ir.Func f) : bool {
    let nb = f.blocks.len();
    var preds = util.ints(nb, 0);
    var i = 0;
    var b = 0;
    while b < nb {
        var q = 0;
        while q < f.succCount(b) {
            preds[f.succAt(b, q)] += 1;
            q += 1;
        }
        b += 1;
    }
    var changed = false;
    b = 0;
    while b < nb {
        var n = f.blocks[b].len();
        while n > 0 {
            let last = f.blocks[b][n - 1];
            if f.op[last] != ir.O_JMP { break; }
            let t = f.a[last];
            if t == b || t == 0 || preds[t] != 1 || f.blocks[t].len() == 0 { break; }
            ref f.blocks[b].truncate(n - 1);
            var moved = List<int>();
            for x in f.blocks[t] { ref moved.push(x); }
            for x in moved { ref f.blocks[b].push(x); }
            ref f.blocks[t].clear();
            preds[t] = 0;
            changed = true;
            n = f.blocks[b].len();
        }
        b += 1;
    }
    changed
}

// ---------------------------------------------------------------- inlining

fn instCount(view ir.Func f) : int {
    var n = 0;
    for blk in f.blocks { n += blk.len(); }
    n
}

// inlinable reports whether calls to f (function g) may be replaced by its body.
fn inlinable(view ir.Func f, int g) : bool {
    if f.noReturn || f.noInline || f.blocks.len() == 0 || instCount(f) > INLINE_ONCE { return false; }
    for blk in f.blocks {
        for i in blk {
            // recursion, and system calls (the runtime's slow paths)
            if f.op[i] == ir.O_CALL && f.imm[i] == g { return false; }
            if f.op[i] == ir.O_SYSCALL { return false; }
        }
    }
    true
}

// inlineCalls inlines the small functions f calls, one level deep: calls
// inside the copies it makes wait for the next round. sizes[g] is g's size,
// or -1 when g cannot be inlined. Tiny functions (accessors, the list
// runtime's fast paths) are always inlined, up to CALLER_MAX; others while
// the caller has grown by at most half its size plus INLINE_SLACK.
fn inlineCalls(ref ir.Program p, int fi, view List<int> sizes, view List<int> sites) : bool {
    var changed = false;
    let size0 = instCount(p.funcs[fi]);
    let budget = size0 + size0 / 2 + INLINE_SLACK;
    var size = size0;
    var copied = List<bool>();
    var inLoop = loopBlocks(p.funcs[fi]);
    var b = 0;
    while b < p.funcs[fi].blocks.len() {
        while copied.len() < p.funcs[fi].blocks.len() { ref copied.push(false); }
        if copied[b] {
            b += 1;
            continue;
        }
        var k = 0;
        while k < p.funcs[fi].blocks[b].len() {
            let i = p.funcs[fi].blocks[b][k];
            let target = if p.funcs[fi].op[i] == ir.O_CALL { p.funcs[fi].imm[i] } else { -1 };
            let gs = if target >= 0 && target != fi { sizes[target] } else { -1 };
            // small functions within the round's budget; larger ones where
            // the call runs in a loop, and any function called from here alone
            var limit = if size < budget { INLINE_MAX } else { INLINE_TINY };
            if inLoop[b] && limit < INLINE_LOOP { limit = INLINE_LOOP; }
            if gs >= 0 && sites[target] == 1 { limit = INLINE_ONCE; }
            if gs >= 0 && gs <= limit && size < CALLER_MAX {
                size += gs;
                let callee = p.funcs[target];
                let first = p.funcs[fi].blocks.len();
                inlineAt(ref p.funcs[fi], b, k, callee);
                while copied.len() < p.funcs[fi].blocks.len() { ref copied.push(false); }
                while inLoop.len() < p.funcs[fi].blocks.len() { ref inLoop.push(inLoop[b]); }
                // the callee's copied blocks; the last new block holds the rest of b
                var c = first;
                while c < p.funcs[fi].blocks.len() - 1 {
                    copied[c] = true;
                    c += 1;
                }
                changed = true;
                k = p.funcs[fi].blocks[b].len();
            } else {
                k += 1;
            }
        }
        b += 1;
    }
    changed
}

// inlineAt replaces the call at position k of block b with a copy of g.
fn inlineAt(ref ir.Func f, int b, int k, view ir.Func g) {
    let call = f.blocks[b][k];
    let regBase = f.nvregs;
    f.nvregs += g.nvregs;
    for c in g.cls { ref f.cls.push(c); }
    let slotBase = f.nslots;
    f.nslots += g.nslots;
    let blockBase = f.blocks.len();
    var bi = 0;
    while bi < g.blocks.len() {
        ref f.newBlock();
        bi += 1;
    }
    let cont = ref f.newBlock();
    // the instructions after the call move to cont
    var rest = List<int>();
    var j = k + 1;
    while j < f.blocks[b].len() {
        ref rest.push(f.blocks[b][j]);
        j += 1;
    }
    f.blocks[cont] = rest;
    ref f.blocks[b].truncate(k);
    // arguments into the callee's parameter registers
    var p = 0;
    while p < g.nparams {
        let arg = f.args[f.a[call] + p];
        let mi = ref f.inst(ir.O_MOV, regBase + p, arg, -1, -1, -1, 0);
        ref f.blocks[b].push(mi);
        p += 1;
    }
    let ji = ref f.inst(ir.O_JMP, -1, blockBase, -1, -1, -1, 0);
    ref f.blocks[b].push(ji);
    let dst = f.dst[call];
    bi = 0;
    while bi < g.blocks.len() {
        for gi in g.blocks[bi] {
            let o = g.op[gi];
            var ni = -1;
            if o == ir.O_RET {
                if dst >= 0 && g.a[gi] >= 0 {
                    let mi = ref f.inst(ir.O_MOV, dst, g.a[gi] + regBase, -1, -1, -1, 0);
                    ref f.blocks[blockBase + bi].push(mi);
                }
                ni = ref f.inst(ir.O_JMP, -1, cont, -1, -1, -1, 0);
            } else if o == ir.O_CALL || o == ir.O_SYSCALL {
                let start = f.args.len();
                var q = 0;
                while q < g.b[gi] {
                    ref f.args.push(g.args[g.a[gi] + q] + regBase);
                    q += 1;
                }
                let nd = if g.dst[gi] >= 0 { g.dst[gi] + regBase } else { -1 };
                ni = ref f.inst(o, nd, start, g.b[gi], -1, -1, g.imm[gi]);
            } else if o == ir.O_JMP {
                ni = ref f.inst(o, -1, g.a[gi] + blockBase, -1, -1, -1, 0);
            } else if o == ir.O_BR {
                ni = ref f.inst(o, -1, g.a[gi] + regBase, g.b[gi] + blockBase, g.c[gi] + blockBase, -1, 0);
            } else if o == ir.O_BRCMP {
                ni = ref f.inst(o, -1, g.a[gi] + regBase, g.b[gi] + regBase, g.c[gi], g.d[gi] + blockBase, g.imm[gi] + blockBase);
            } else if o == ir.O_BRFCMP {
                ni = ref f.inst(o, g.dst[gi], g.a[gi] + regBase, g.b[gi] + regBase, g.c[gi], g.d[gi] + blockBase, g.imm[gi] + blockBase);
            } else if o == ir.O_SLOT {
                ni = ref f.inst(o, g.dst[gi] + regBase, -1, -1, -1, -1, g.imm[gi] + slotBase);
            } else {
                let nu = g.useCount(gi);
                let na = if nu >= 1 && g.a[gi] >= 0 { g.a[gi] + regBase } else { g.a[gi] };
                let nb = if nu >= 2 && g.b[gi] >= 0 { g.b[gi] + regBase } else { g.b[gi] };
                let nd = if g.dst[gi] >= 0 { g.dst[gi] + regBase } else { -1 };
                ni = ref f.inst(o, nd, na, nb, g.c[gi], g.d[gi], g.imm[gi]);
            }
            ref f.blocks[blockBase + bi].push(ni);
        }
        bi += 1;
    }
}

// removeDead empties functions no call reaches from the entry points.
fn removeDead(ref ir.Program p) {
    let n = p.funcs.len();
    var live = util.bools(n, false);
    var i = 0;
    var stack = List<int>();
    ref stack.push(p.entry);
    ref stack.push(p.initFn);
    ref stack.push(p.exitFn);
    for s in stack { live[s] = true; }
    while stack.len() > 0 {
        let g = stack[stack.len() - 1];
        ref stack.truncate(stack.len() - 1);
        for blk in p.funcs[g].blocks {
            for x in blk {
                if p.funcs[g].op[x] == ir.O_CALL && !live[p.funcs[g].imm[x]] {
                    live[p.funcs[g].imm[x]] = true;
                    ref stack.push(p.funcs[g].imm[x]);
                }
            }
        }
    }
    i = 0;
    while i < n {
        if !live[i] {
            let name = p.funcs[i].name;
            let nr = p.funcs[i].noReturn;
            p.funcs[i] = ir.newFunc(name, 0);
            p.funcs[i].noReturn = nr;
            p.funcs[i].noInline = true;
        }
        i += 1;
    }
}

// ---------------------------------------------------------------- division by constants

// expandDivs rewrites every division and remainder by a constant >= 2.
fn expandDivs(ref ir.Func f) : bool {
    var any = false;
    for blk in f.blocks {
        for x in blk { if f.op[x] == ir.O_DIV || f.op[x] == ir.O_REM { any = true; } }
    }
    if !any { return false; }
    let fa = facts(f);
    var todo = List<int>();
    for blk in f.blocks {
        for x in blk {
            if (f.op[x] == ir.O_DIV || f.op[x] == ir.O_REM) && isConst(f, fa, f.b[x]) {
                let d = constOf(f, fa, f.b[x]);
                if d >= 2 && d <= 4611686018427387904 { ref todo.push(x); }
            }
        }
    }
    for x in todo { divByConst(ref f, x, f.a[x], constOf(f, fa, f.b[x])); }
    todo.len() > 0
}

// divByConst rewrites instruction i, x / d or x % d for a constant d >= 2,
// into shifts (d a power of two) or a multiply by a magic number (Hacker's
// Delight, chapter 10): q = mulhi(x, m) [+ x] >> s, plus one when x < 0.
fn divByConst(ref ir.Func f, int i, int x, int d) {
    let isRem = f.op[i] == ir.O_REM;
    var code = List<int>();
    let k = isPow2(d);
    var q = -1;
    if k > 0 {
        // q = (x + ((x >> 63) & (d - 1))) >> k, rounding toward zero
        let sign = ref f.newReg();
        ref code.push(ref f.inst(ir.O_SHR, sign, x, ref newConst(ref f, ref code, 63), -1, -1, 0));
        let bias = ref f.newReg();
        ref code.push(ref f.inst(ir.O_AND, bias, sign, ref newConst(ref f, ref code, d - 1), -1, -1, 0));
        let t = ref f.newReg();
        ref code.push(ref f.inst(ir.O_ADD, t, x, bias, -1, -1, 0));
        q = ref f.newReg();
        ref code.push(ref f.inst(ir.O_SHR, q, t, ref newConst(ref f, ref code, k), -1, -1, 0));
    } else {
        let mg = magic(d);
        let m = mg[0];
        let sh = mg[1];
        var t = ref f.newReg();
        ref code.push(ref f.inst(ir.O_MULHI, t, x, ref newConst(ref f, ref code, m), -1, -1, 0));
        if m < 0 {
            let t2 = ref f.newReg();
            ref code.push(ref f.inst(ir.O_ADD, t2, t, x, -1, -1, 0));
            t = t2;
        }
        if sh > 0 {
            let t3 = ref f.newReg();
            ref code.push(ref f.inst(ir.O_SHR, t3, t, ref newConst(ref f, ref code, sh), -1, -1, 0));
            t = t3;
        }
        let sign = ref f.newReg();
        ref code.push(ref f.inst(ir.O_SHR, sign, x, ref newConst(ref f, ref code, 63), -1, -1, 0));
        q = ref f.newReg();
        ref code.push(ref f.inst(ir.O_SUB, q, t, sign, -1, -1, 0));
    }
    for ci in code { insertBefore(ref f, i, ci); }
    if isRem {
        // x - q * d
        let p = ref f.newReg();
        let pi = ref f.inst(ir.O_MUL, p, q, ref newConstBefore(ref f, i, d), -1, -1, 0);
        insertBefore(ref f, i, pi);
        setOp(ref f, i, ir.O_SUB, x, p, 0);
    } else {
        setOp(ref f, i, ir.O_MOV, q, -1, 0);
    }
}

fn newConst(ref ir.Func f, ref List<int> code, int v) : int {
    let r = ref f.newReg();
    ref code.push(ref f.inst(ir.O_CONST, r, -1, -1, -1, -1, v));
    r
}

fn newConstBefore(ref ir.Func f, int i, int v) : int {
    let r = ref f.newReg();
    let ci = ref f.inst(ir.O_CONST, r, -1, -1, -1, -1, v);
    insertBefore(ref f, i, ci);
    r
}

fn uge(int x, int y) : bool { !ir.ult(x, y) }

// magic computes the multiplier and shift for signed division by d >= 3
// (not a power of two), with 64-bit wrapping arithmetic standing in for
// unsigned arithmetic.
fn magic(int d) : List<int> {
    let two63 = -9223372036854775807 - 1;
    let max = 9223372036854775807;
    // t = 2^63; anc = t - 1 - t % d
    let tRem = (max % d + 1) % d;
    let anc = max - tRem;
    // q1, r1 = 2^63 / anc, 2^63 % anc
    var q1 = max / anc;
    var r1 = max - q1 * anc + 1;
    if uge(r1, anc) {
        q1 += 1;
        r1 -= anc;
    }
    var q2 = max / d;
    var r2 = max - q2 * d + 1;
    if uge(r2, d) {
        q2 += 1;
        r2 -= d;
    }
    var p = 63;
    while true {
        p += 1;
        q1 = q1 * 2;
        r1 = r1 * 2;
        if uge(r1, anc) {
            q1 += 1;
            r1 -= anc;
        }
        q2 = q2 * 2;
        r2 = r2 * 2;
        if uge(r2, d) {
            q2 += 1;
            r2 -= d;
        }
        let delta = d - r2;
        if !(ir.ult(q1, delta) || (q1 == delta && r1 == 0)) { break; }
    }
    let List<int> r = [q2 + 1, p - 64];
    r
}

fn opName(int o) : str {
    match o {
        0 => "nop",
        1 => "const",
        2 => "mov",
        3 => "add",
        4 => "sub",
        5 => "mul",
        6 => "div",
        7 => "rem",
        8 => "and",
        9 => "or",
        10 => "xor",
        11 => "shl",
        12 => "shr",
        13 => "neg",
        14 => "not",
        15 => "cmp",
        16 => "load",
        17 => "store",
        18 => "gaddr",
        19 => "call",
        20 => "syscall",
        21 => "jmp",
        22 => "br",
        23 => "brcmp",
        24 => "ret",
        25 => "slot",
        _ => "mulhi",
    }
}

fn dumpFunc(ref StrBuf sb, view ir.Func f, int index) {
    ref sb.write("fn #{index} {f.name} params={f.nparams} regs={f.nvregs} slots={f.nslots}\n");
    var b = 0;
    while b < f.blocks.len() {
        ref sb.write("  b{b}:\n");
        for i in f.blocks[b] {
            ref sb.write("    {opName(f.op[i])} d={f.dst[i]} a={f.a[i]} b={f.b[i]} c={f.c[i]} d2={f.d[i]} imm={f.imm[i]}");
            if f.op[i] == ir.O_CALL || f.op[i] == ir.O_SYSCALL {
                ref sb.write(" args=");
                var k = 0;
                while k < f.b[i] {
                    ref sb.write(" {f.args[f.a[i] + k]}");
                    k += 1;
                }
            }
            ref sb.write("\n");
        }
        b += 1;
    }
}

fn dump(view ir.Program p) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < p.funcs.len() {
        dumpFunc(ref sb, p.funcs[i], i);
        i += 1;
    }
    sb.str()
}

// ---------------------------------------------------------------- loops

// dominators computes each reachable block's immediate dominator (-1 for
// unreachable blocks) by the Cooper, Harvey and Kennedy iteration over
// reverse postorder; rpoNum gives each block's position in that order.
fn dominators(view ir.Func f, ref List<int> rpoNum, ref List<List<int>> preds) : List<int> {
    let nb = f.blocks.len();
    var post = List<int>();
    var seen = util.bools(nb, false);
    // iterative postorder: a stack of (block, next successor index)
    var stack = List<int>();
    var next = List<int>();
    ref stack.push(0);
    ref next.push(0);
    seen[0] = true;
    while stack.len() > 0 {
        let top = stack.len() - 1;
        let b = stack[top];
        let k = next[top];
        if k < f.succCount(b) {
            next[top] = k + 1;
            let sb = f.succAt(b, k);
            if !seen[sb] {
                seen[sb] = true;
                ref stack.push(sb);
                ref next.push(0);
            }
        } else {
            ref post.push(b);
            ref stack.truncate(top);
            ref next.truncate(top);
        }
    }
    var i = 0;
    while i < post.len() {
        rpoNum[post[i]] = post.len() - 1 - i;
        i += 1;
    }
    for b in post {
        var q = 0;
        while q < f.succCount(b) {
            ref preds[f.succAt(b, q)].push(b);
            q += 1;
        }
    }
    var idom = util.ints(nb, -1);
    idom[0] = 0;
    var changed = true;
    while changed {
        changed = false;
        var r = post.len() - 1;
        while r >= 0 {
            let b = post[r];
            r -= 1;
            if b == 0 { continue; }
            var nd = -1;
            for pb in preds[b] {
                if idom[pb] < 0 { continue; }
                if nd < 0 {
                    nd = pb;
                } else {
                    var x = pb;
                    var y = nd;
                    while x != y {
                        while rpoNum[x] > rpoNum[y] { x = idom[x]; }
                        while rpoNum[y] > rpoNum[x] { y = idom[y]; }
                    }
                    nd = x;
                }
            }
            if nd >= 0 && idom[b] != nd {
                idom[b] = nd;
                changed = true;
            }
        }
    }
    idom
}

fn dominates(view List<int> idom, int h, int b0) : bool {
    var b = b0;
    while true {
        if b == h { return true; }
        if b == 0 || idom[b] < 0 { return false; }
        b = idom[b];
    }
    false
}

// retargetEdge sends block b's jumps to `from` to `to` instead.
fn retargetEdge(ref ir.Func f, int b, int from, int to) {
    let t = f.blocks[b][f.blocks[b].len() - 1];
    let o = f.op[t];
    if o == ir.O_JMP && f.a[t] == from { f.a[t] = to; }
    if o == ir.O_BR {
        if f.b[t] == from { f.b[t] = to; }
        if f.c[t] == from { f.c[t] = to; }
    }
    if o == ir.O_BRCMP || o == ir.O_BRFCMP {
        if f.imm[t] == from { f.imm[t] = to; }
        if f.d[t] == from { f.d[t] = to; }
    }
}

// hoistLoops moves loop-invariant work to a block before each loop:
// arithmetic on values from outside the loop, and loads of headers,
// fields and strings that nothing in the loop can overwrite (no call, and
// no store that may alias; strings never change). Element loads stay, as
// their bounds checks guard them.
fn hoistLoops(ref ir.Func f, view List<bool> noRet) : bool {
    let nb0 = f.blocks.len();
    var rpoNum = util.ints(nb0, -1);
    var preds = List<List<int>>.withCapacity(nb0);
    var i = 0;
    while i < nb0 {
        ref preds.push(List<int>());
        i += 1;
    }
    let idom = dominators(f, ref rpoNum, ref preds);
    // loop headers and their bodies, smallest (innermost) first
    var headers = List<int>();
    var bodies = List<List<bool>>();
    var b = 0;
    while b < nb0 {
        if idom[b] >= 0 {
            var q = 0;
            while q < f.succCount(b) {
                let h = f.succAt(b, q);
                if dominates(idom, h, b) {
                    var body = util.bools(nb0, false);
                    var k = 0;
                    while k < headers.len() {
                        if headers[k] == h { body = bodies[k]; }
                        k += 1;
                    }
                    body[h] = true;
                    var work = List<int>();
                    if !body[b] {
                        body[b] = true;
                        ref work.push(b);
                    }
                    while work.len() > 0 {
                        let x = work[work.len() - 1];
                        ref work.truncate(work.len() - 1);
                        for pb in preds[x] {
                            if !body[pb] {
                                body[pb] = true;
                                ref work.push(pb);
                            }
                        }
                    }
                    var found = false;
                    k = 0;
                    while k < headers.len() {
                        if headers[k] == h {
                            bodies[k] = body;
                            found = true;
                        }
                        k += 1;
                    }
                    if !found {
                        ref headers.push(h);
                        ref bodies.push(body);
                    }
                }
                q += 1;
            }
        }
        b += 1;
    }
    if headers.len() == 0 { return false; }
    var sizes = List<int>();
    for body in bodies {
        var n = 0;
        for x in body { if x { n += 1; } }
        ref sizes.push(n);
    }
    var order = List<int>();
    i = 0;
    while i < headers.len() {
        ref order.push(i);
        i += 1;
    }
    // insertion sort by size
    i = 1;
    while i < order.len() {
        let v = order[i];
        var j = i - 1;
        while j >= 0 && sizes[order[j]] > sizes[v] {
            order[j + 1] = order[j];
            j -= 1;
        }
        order[j + 1] = v;
        i += 1;
    }
    // innermost first; a new preheader joins the bodies of the loops
    // around its header, and replaces the header's outside predecessors
    let fa = facts(f);
    var changed = false;
    for li in order {
        let nb = f.blocks.len();
        let h = headers[li];
        let pre = hoistLoop(ref f, h, bodies[li], preds[h], fa, noRet);
        if pre >= 0 { changed = true; }
        if f.blocks.len() > nb {
            // grow every body to the new block count
            var k = 0;
            while k < bodies.len() {
                while bodies[k].len() < f.blocks.len() { ref bodies[k].push(false); }
                if k != li && bodies[k][h] { bodies[k][pre] = true; }
                k += 1;
            }
            var outside = List<int>();
            var inner = List<int>();
            for pb in preds[h] {
                if bodies[li][pb] { ref inner.push(pb); } else { ref outside.push(pb); }
            }
            ref inner.push(pre);
            preds[h] = inner;
            while preds.len() < f.blocks.len() { ref preds.push(List<int>()); }
            preds[pre] = outside;
        }
    }
    changed
}

// hoistLoop hoists what it can out of the loop at header h and returns the
// block it hoisted into, or -1.
fn hoistLoop(ref ir.Func f, int h, view List<bool> body, view List<int> hpreds, view Facts fa, view List<bool> noRet) : int {
    // facts about the loop
    var hasCall = false;
    var storeTags = List<int>();
    var storeOffs = List<int>();
    var b = 0;
    while b < body.len() {
        if body[b] {
            for x in f.blocks[b] {
                let o = f.op[x];
                if (o == ir.O_CALL && !noRet[f.imm[x]]) || o == ir.O_SYSCALL { hasCall = true; }
                if o == ir.O_STORE {
                    ref storeTags.push(f.d[x]);
                    ref storeOffs.push(f.imm[x]);
                }
            }
        }
        b += 1;
    }
    var inside = util.bools(f.nvregs, false);
    b = 0;
    while b < body.len() {
        if body[b] {
            for x in f.blocks[b] {
                if f.hasDst(x) { inside[f.dst[x]] = true; }
            }
        }
        b += 1;
    }
    // candidates, in block order
    var moved = List<int>();
    var progress = true;
    while progress {
        progress = false;
        b = 0;
        while b < body.len() {
            if body[b] {
                for x in f.blocks[b] {
                    if !f.hasDst(x) || fa.defCount[f.dst[x]] != 1 || !inside[f.dst[x]] { continue; }
                    let o = f.op[x];
                    var ok = o == ir.O_CONST || o == ir.O_GADDR || o == ir.O_MOV || (o >= ir.O_ADD && o <= ir.O_CMP && o != ir.O_DIV && o != ir.O_REM);
                    if o == ir.O_LOAD {
                        let tag = f.d[x];
                        if tag == 2 {
                            ok = true;
                        } else if tag != 0 && tag < ir.TAG_ELEM && !hasCall {
                            ok = true;
                            var k = 0;
                            while k < storeTags.len() {
                                if ir.mayAlias(tag, f.imm[x], storeTags[k], storeOffs[k]) { ok = false; }
                                k += 1;
                            }
                        }
                    }
                    if !ok { continue; }
                    let nu = f.useCount(x);
                    var k = 0;
                    while k < nu {
                        let u = f.useAt(x, k);
                        if inside[u] || fa.defCount[u] != 1 { ok = false; }
                        k += 1;
                    }
                    if ok {
                        ref moved.push(x);
                        inside[f.dst[x]] = false;
                        progress = true;
                    }
                }
            }
            b += 1;
        }
    }
    if moved.len() == 0 { return -1; }
    // the preheader: the only outside predecessor when it jumps only here,
    // else a new block the outside predecessors are sent through
    var outside = List<int>();
    for pb in hpreds { if !body[pb] { ref outside.push(pb); } }
    if outside.len() == 0 { return -1; }
    var pre = -1;
    if outside.len() == 1 && f.succCount(outside[0]) == 1 {
        pre = outside[0];
    } else {
        pre = ref f.newBlock();
        let j = ref f.inst(ir.O_JMP, -1, h, -1, -1, -1, 0);
        ref f.blocks[pre].push(j);
        for pb in outside { retargetEdge(ref f, pb, h, pre); }
    }
    // remove the moved instructions from the loop, then insert them before
    // the preheader's jump, in the order found
    var isMoved = util.bools(f.op.len(), false);
    for x in moved { isMoved[x] = true; }
    b = 0;
    while b < body.len() {
        if body[b] {
            var keep = List<int>();
            for x in f.blocks[b] { if !isMoved[x] { ref keep.push(x); } }
            f.blocks[b] = keep;
        }
        b += 1;
    }
    let n = f.blocks[pre].len();
    let term = f.blocks[pre][n - 1];
    ref f.blocks[pre].truncate(n - 1);
    for x in moved { ref f.blocks[pre].push(x); }
    ref f.blocks[pre].push(term);
    pre
}

// loopBlocks marks the blocks inside some loop: those on a path from a
// back edge's target to its source, the target dominating the source.
fn loopBlocks(view ir.Func f) : List<bool> {
    let nb = f.blocks.len();
    var inLoop = util.bools(nb, false);
    if nb == 0 { return inLoop; }
    var rpoNum = util.ints(nb, -1);
    var preds = List<List<int>>.withCapacity(nb);
    var i = 0;
    while i < nb {
        ref preds.push(List<int>());
        i += 1;
    }
    let idom = dominators(f, ref rpoNum, ref preds);
    var b = 0;
    while b < nb {
        if idom[b] >= 0 {
            var q = 0;
            while q < f.succCount(b) {
                let h = f.succAt(b, q);
                if dominates(idom, h, b) {
                    inLoop[h] = true;
                    var work = List<int>();
                    if !inLoop[b] || b == h {
                        inLoop[b] = true;
                        ref work.push(b);
                    }
                    var seen = util.bools(nb, false);
                    seen[h] = true;
                    while work.len() > 0 {
                        let x = work[work.len() - 1];
                        ref work.truncate(work.len() - 1);
                        if seen[x] { continue; }
                        seen[x] = true;
                        inLoop[x] = true;
                        for pb in preds[x] { if !seen[pb] { ref work.push(pb); } }
                    }
                }
                q += 1;
            }
        }
        b += 1;
    }
    inLoop
}

// ---------------------------------------------------------------- bounds checks

// nonNegative finds registers that never hold a negative value: every
// assignment is a constant >= 0, a list or string length, a copy of such a
// register, or such a register plus a constant >= 0 (an index counting up).
fn nonNegative(view ir.Func f) : List<bool> {
    var nn = util.bools(f.nvregs, true);
    var i = 0;
    while i < f.nparams {
        nn[i] = false;
        i += 1;
    }
    var changed = true;
    while changed {
        changed = false;
        for blk in f.blocks {
            for x in blk {
                if !f.hasDst(x) { continue; }
                let d = f.dst[x];
                if !nn[d] { continue; }
                let o = f.op[x];
                var ok = false;
                if o == ir.O_CONST { ok = f.imm[x] >= 0; }
                else if o == ir.O_MOV { ok = nn[f.a[x]]; }
                else if o == ir.O_LOAD { ok = (f.d[x] == 1 && f.imm[x] == 8) || (f.d[x] == 2 && f.imm[x] == 0); }
                else if o == ir.O_ADD { ok = nn[f.a[x]] && nn[f.b[x]] && constNonNeg(f, f.b[x]); }
                if !ok {
                    nn[d] = false;
                    changed = true;
                }
            }
        }
    }
    nn
}

// constNonNeg: b is assigned only constants >= 0 (so a + b cannot wrap
// below zero; counting past 2^63 is out of reach).
fn constNonNeg(view ir.Func f, int b) : bool {
    var any = false;
    for blk in f.blocks {
        for x in blk {
            if f.hasDst(x) && f.dst[x] == b {
                if f.op[x] != ir.O_CONST || f.imm[x] < 0 || f.imm[x] > 1073741824 { return false; }
                any = true;
            }
        }
    }
    any
}

// removeBoundsChecks drops an index check i <u n in a block entered only
// through branches taken on i < n (or i <u n) for the same i and n, when i
// is never negative and neither is assigned before the check.
fn removeBoundsChecks(ref ir.Func f) : bool {
    let nb = f.blocks.len();
    var preds = List<List<int>>.withCapacity(nb);
    var i = 0;
    while i < nb {
        ref preds.push(List<int>());
        i += 1;
    }
    var b = 0;
    while b < nb {
        var q = 0;
        while q < f.succCount(b) {
            ref preds[f.succAt(b, q)].push(b);
            q += 1;
        }
        b += 1;
    }
    var nn = List<bool>();
    var haveNN = false;
    var changed = false;
    b = 0;
    while b < nb {
        if preds[b].len() == 0 || b == 0 {
            b += 1;
            continue;
        }
        // the fact every way in establishes: x < y
        var fx = -1;
        var fy = -1;
        var agree = true;
        for pb in preds[b] {
            let t = f.blocks[pb][f.blocks[pb].len() - 1];
            var x = -1;
            var y = -1;
            if f.op[t] == ir.O_BRCMP && f.imm[t] != f.d[t] {
                let cc = f.c[t];
                if f.imm[t] == b && (cc == ir.CC_LT || cc == ir.CC_ULT) {
                    x = f.a[t];
                    y = f.b[t];
                } else if f.d[t] == b && (cc == ir.CC_GE || cc == ir.CC_UGE) {
                    x = f.a[t];
                    y = f.b[t];
                }
            }
            if x < 0 { agree = false; }
            else if fx < 0 {
                fx = x;
                fy = y;
            } else if fx != x || fy != y { agree = false; }
        }
        if agree && fx >= 0 {
            if !haveNN {
                nn = nonNegative(f);
                haveNN = true;
            }
            if nn[fx] {
                for x in f.blocks[b] {
                    let o = f.op[x];
                    if o == ir.O_BRCMP && f.c[x] == ir.CC_ULT && f.a[x] == fx && f.b[x] == fy {
                        setOp(ref f, x, ir.O_JMP, f.imm[x], -1, 0);
                        changed = true;
                        break;
                    }
                    if f.hasDst(x) && (f.dst[x] == fx || f.dst[x] == fy) { break; }
                    if f.isTerm(x) { break; }
                }
            }
        }
        b += 1;
    }
    changed
}

// loopDepth counts, for each block, the natural loops containing it.
fn loopDepth(view ir.Func f) : List<int> {
    let nb = f.blocks.len();
    var depth = util.ints(nb, 0);
    if nb == 0 { return depth; }
    var rpoNum = util.ints(nb, -1);
    var preds = List<List<int>>.withCapacity(nb);
    var i = 0;
    while i < nb {
        ref preds.push(List<int>());
        i += 1;
    }
    let idom = dominators(f, ref rpoNum, ref preds);
    // one body per header (back edges to one header form one loop)
    var headerOf = util.ints(nb, -1);
    var bodies = List<List<bool>>();
    var b = 0;
    while b < nb {
        if idom[b] >= 0 {
            var q = 0;
            while q < f.succCount(b) {
                let h = f.succAt(b, q);
                if dominates(idom, h, b) {
                    if headerOf[h] < 0 {
                        headerOf[h] = bodies.len();
                        ref bodies.push(util.bools(nb, false));
                    }
                    let li = headerOf[h];
                    bodies[li][h] = true;
                    var work = List<int>();
                    ref work.push(b);
                    while work.len() > 0 {
                        let x = work[work.len() - 1];
                        ref work.truncate(work.len() - 1);
                        if bodies[li][x] { continue; }
                        bodies[li][x] = true;
                        for pb in preds[x] { if !bodies[li][pb] { ref work.push(pb); } }
                    }
                }
                q += 1;
            }
        }
        b += 1;
    }
    for body in bodies {
        i = 0;
        while i < nb {
            if body[i] { depth[i] += 1; }
            i += 1;
        }
    }
    depth
}

// ---------------------------------------------------------------- returns and copies

// duplicateReturns replaces a jump to a block that only returns with the
// return itself.
fn duplicateReturns(ref ir.Func f) : bool {
    var changed = false;
    var b = 0;
    while b < f.blocks.len() {
        let n = f.blocks[b].len();
        if n > 0 {
            let t = f.blocks[b][n - 1];
            if f.op[t] == ir.O_JMP {
                let target = f.a[t];
                if target != b && f.blocks[target].len() == 1 && f.op[f.blocks[target][0]] == ir.O_RET {
                    let r = f.blocks[target][0];
                    let ni = ref f.inst(ir.O_RET, -1, f.a[r], -1, -1, -1, 0);
                    f.blocks[b][n - 1] = ni;
                    changed = true;
                }
            }
        }
        b += 1;
    }
    changed
}

// localCopies forwards copies within a block: after d = s, later reads of
// d read s, until either is assigned again. It covers registers assigned
// more than once, which propagate leaves alone.
fn localCopies(ref ir.Func f) : bool {
    var src = util.ints(f.nvregs, -1);
    var changed = false;
    var b = 0;
    while b < f.blocks.len() {
        var live = List<int>();
        for x in f.blocks[b] {
            // rewrite reads
            let nu = f.useCount(x);
            var k = 0;
            while k < nu {
                let u = f.useAt(x, k);
                if src[u] >= 0 {
                    let o = f.op[x];
                    if o == ir.O_CALL || o == ir.O_SYSCALL {
                        f.args[f.a[x] + k] = src[u];
                    } else if k == 0 {
                        f.a[x] = src[u];
                    } else {
                        f.b[x] = src[u];
                    }
                    changed = true;
                }
                k += 1;
            }
            if f.hasDst(x) {
                let d = f.dst[x];
                // d's old copies, and copies of d, end here
                var kept = List<int>();
                for v in live {
                    if v == d || src[v] == d { src[v] = -1; } else { ref kept.push(v); }
                }
                live = kept;
                if f.op[x] == ir.O_MOV && f.a[x] != d {
                    src[d] = f.a[x];
                    ref live.push(d);
                }
            }
        }
        for v in live { src[v] = -1; }
        b += 1;
    }
    changed
}

// ---------------------------------------------------------------- recursion

// accumulateRecursion turns returns of x + f(...) in f itself into a loop:
// an accumulator adds x, the parameters take the call's arguments, and
// control goes back to the start; other returns return accumulator + value.
fn accumulateRecursion(ref ir.Func f, int me) : bool {
    if f.blocks.len() == 0 || f.nparams == 0 { return false; }
    let fa = facts(f);
    var tails = List<int>();
    var b = 0;
    while b < f.blocks.len() {
        let n = f.blocks[b].len();
        if n >= 3 {
            let r = f.blocks[b][n - 1];
            if f.op[r] == ir.O_RET && f.a[r] >= 0 {
                let v = f.a[r];
                let ai = if single(fa, v) { fa.defInst[v] } else { -1 };
                if ai >= 0 && f.op[ai] == ir.O_ADD && f.blocks[b][n - 2] == ai {
                    let c = f.b[ai];
                    let ci = if single(fa, c) && fa.useCount[c] == 1 { fa.defInst[c] } else { -1 };
                    if ci >= 0 && f.op[ci] == ir.O_CALL && f.imm[ci] == me && f.b[ci] == f.nparams && blockHas(f, b, ci) && pureAfter(f, b, ci, n - 2) {
                        ref tails.push(b);
                    }
                }
            }
        }
        b += 1;
    }
    if tails.len() == 0 { return false; }
    // the old entry moves to a new block; the entry starts the accumulator
    let head = ref f.newBlock();
    var moved = List<int>();
    for x in f.blocks[0] { ref moved.push(x); }
    f.blocks[head] = moved;
    b = 0;
    while b < f.blocks.len() {
        if b != 0 && f.blocks[b].len() > 0 { retargetEdge(ref f, b, 0, head); }
        b += 1;
    }
    let acc = ref f.newReg();
    var entry = List<int>();
    ref entry.push(ref f.inst(ir.O_CONST, acc, -1, -1, -1, -1, 0));
    ref entry.push(ref f.inst(ir.O_JMP, -1, head, -1, -1, -1, 0));
    f.blocks[0] = entry;
    var isTail = util.bools(f.blocks.len(), false);
    for t in tails { isTail[t] = true; }
    b = 0;
    while b < f.blocks.len() {
        let n = f.blocks[b].len();
        if n > 0 && f.op[f.blocks[b][n - 1]] == ir.O_RET {
            let r = f.blocks[b][n - 1];
            if isTail[b] {
                let ai = f.blocks[b][n - 2];
                let ci = fa.defInst[f.b[ai]];
                let other = f.a[ai];
                var code = List<int>();
                for x in f.blocks[b] {
                    if x != ci && x != ai && x != r { ref code.push(x); }
                }
                ref code.push(ref f.inst(ir.O_ADD, acc, acc, other, -1, -1, 0));
                var tmps = List<int>();
                var k = 0;
                while k < f.nparams {
                    let t = ref f.newRegOf(f.cls[k]);
                    ref code.push(ref f.inst(ir.O_MOV, t, f.args[f.a[ci] + k], -1, -1, -1, 0));
                    ref tmps.push(t);
                    k += 1;
                }
                k = 0;
                while k < f.nparams {
                    ref code.push(ref f.inst(ir.O_MOV, k, tmps[k], -1, -1, -1, 0));
                    k += 1;
                }
                ref code.push(ref f.inst(ir.O_JMP, -1, head, -1, -1, -1, 0));
                f.blocks[b] = code;
            } else if f.a[r] >= 0 {
                let sum = ref f.newReg();
                let ni = ref f.inst(ir.O_ADD, sum, acc, f.a[r], -1, -1, 0);
                ref f.blocks[b].truncate(n - 1);
                ref f.blocks[b].push(ni);
                ref f.blocks[b].push(ref f.inst(ir.O_RET, -1, sum, -1, -1, -1, 0));
            }
        }
        b += 1;
    }
    true
}

fn blockHas(view ir.Func f, int b, int x) : bool {
    for y in f.blocks[b] { if y == x { return true; } }
    false
}

// pureAfter: between instruction x and position end of block b, nothing
// writes memory, calls or traps.
fn pureAfter(view ir.Func f, int b, int x, int end) : bool {
    var seen = false;
    var k = 0;
    while k < end {
        let y = f.blocks[b][k];
        if seen && !f.isPure(y) { return false; }
        if y == x { seen = true; }
        k += 1;
    }
    seen
}

// inlineSelf inlines a small recursive function into itself twice, so
// three levels run per call.
fn inlineSelf(ref ir.Func f, int me) : bool {
    if f.noInline || f.noReturn || f.blocks.len() == 0 || instCount(f) > 40 { return false; }
    var changed = false;
    var round = 0;
    while round < 2 {
        let copy = f;
        var sites = List<int>();
        var blocksAt = List<int>();
        var b = 0;
        let nb = f.blocks.len();
        while b < nb {
            for x in f.blocks[b] {
                if f.op[x] == ir.O_CALL && f.imm[x] == me {
                    ref sites.push(x);
                    ref blocksAt.push(b);
                }
            }
            b += 1;
        }
        if sites.len() == 0 || sites.len() > 2 { return changed; }
        var k = 0;
        while k < sites.len() {
            // the call may have moved to a continuation block
            var bb = 0;
            var pos = -1;
            while bb < f.blocks.len() && pos < 0 {
                var q = 0;
                while q < f.blocks[bb].len() {
                    if f.blocks[bb][q] == sites[k] { pos = q; }
                    q += 1;
                }
                if pos < 0 { bb += 1; }
            }
            if pos >= 0 {
                inlineAt(ref f, bb, pos, copy);
                changed = true;
            }
            k += 1;
        }
        round += 1;
    }
    changed
}
