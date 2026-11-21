// cg: code generation from IR to x86-64. Each function gets liveness
// analysis over its blocks, one live interval per virtual register, and
// linear-scan register allocation. Constants, data addresses and stack-slot
// addresses are rematerialized at their uses instead of holding registers.
// Calls use RDI, RSI, RDX, RCX, R8, R9 for the first six arguments and the
// stack for the rest, and return in RAX; RBX, RBP and R12-R15 are
// preserved. There is no frame pointer: the frame is addressed from RSP.
// RAX, RCX and R11 are scratch registers; RDX is allocated, except to
// values live across a division.

import ir;
import x86;
import util;
import opt;

const LOC_NONE = 0;
const LOC_REG = 1;
const LOC_MEM = 2;
const LOC_CONST = 3;
const LOC_GADDR = 4;
const LOC_SLOT = 5;
const LOC_FOLD = 6;
const LOC_FCONST = 7;

// float scratch registers; XMM0-XMM13 are allocated, all caller-saved
const XS0 = 15;
const XS1 = 14;

struct Cg {
    x86.Asm asm;
    List<int> fnStart;
    List<int> fnEnd;
    List<int> callFix;
    List<int> callTarget;
    List<int> dataFix;
    List<int> dataOff;

    List<int> loc;
    List<int> locVal;
    List<int> order;
    List<int> layoutOf;
    List<int> blockPos;
    List<int> jumpFix;
    List<int> jumpBlock;
    List<int> saved;
    int nsave;
    int nslots;
    int nspill;
    int curLayout;
    int plDisp;
    int frame;
    int spDelta;
    List<int> defCount;
    List<bool> remat;
    List<int> instPos;
    List<int> bStart;
    List<int> bEnd;
    List<int> callPos;
    int maxPos;
    List<bool> noReturn;
    List<int> defInst;
    List<int> instBlock;
    List<int> foldBase;
    List<int> foldIndex;
    List<int> foldScale;
    List<int> saveSlot;
    int lvWords;
    List<int> lvOut;
    List<int> lvList;
    List<int> callLiveStart;
    List<int> callLiveCount;
    List<int> callLivePool;
    List<int> start;
    List<int> end;
    List<int> cls;
}

fn newCg() : Cg {
    Cg {
        asm: x86.newAsm(), fnStart: List<int>(), fnEnd: List<int>(), callFix: List<int>(), callTarget: List<int>(),
        dataFix: List<int>(), dataOff: List<int>(),
        loc: List<int>(), locVal: List<int>(), order: List<int>(), layoutOf: List<int>(), blockPos: List<int>(),
        jumpFix: List<int>(), jumpBlock: List<int>(), saved: List<int>(), nsave: 0, nslots: 0, nspill: 0, curLayout: 0, plDisp: 0, frame: 0, spDelta: 0,
        defCount: List<int>(), remat: List<bool>(), instPos: List<int>(), bStart: List<int>(), bEnd: List<int>(),
        callPos: List<int>(), maxPos: 0, noReturn: List<bool>(), defInst: List<int>(), instBlock: List<int>(),
        foldBase: List<int>(), foldIndex: List<int>(), foldScale: List<int>(), saveSlot: List<int>(), lvWords: 0, lvOut: List<int>(), lvList: List<int>(),
        callLiveStart: List<int>(), callLiveCount: List<int>(), callLivePool: List<int>(), start: List<int>(), end: List<int>(), cls: List<int>(),
    }
}

fn argReg(int k) : int {
    match k {
        0 => x86.RDI,
        1 => x86.RSI,
        2 => x86.RDX,
        3 => x86.RCX,
        4 => x86.R8,
        _ => x86.R9,
    }
}

fn sysReg(int k) : int {
    match k {
        0 => x86.RAX,
        1 => x86.RDI,
        2 => x86.RSI,
        3 => x86.RDX,
        4 => x86.R10,
        5 => x86.R8,
        _ => x86.R9,
    }
}

fn classColors(int c) : int { if c == ir.CLS_FLOAT { 14 } else { 12 } }

// intParamIndex is the position of parameter p among the integer
// parameters, floatParamIndex among the float ones.
fn intParamIndex(view ir.Func f, int p) : int {
    var n = 0;
    var i = 0;
    while i < p {
        if f.cls[i] == ir.CLS_INT { n += 1; }
        i += 1;
    }
    n
}

fn floatParamIndex(view ir.Func f, int p) : int { p - intParamIndex(f, p) }

// f64ToF32Bits rounds the f64 with bits b to f32 (round to nearest even)
// and returns its bits.
fn f64ToF32Bits(int b) : int {
    let sign = (b >> 63) & 1;
    let e = (b >> 52) & 2047;
    let m = b & 4503599627370495;
    if e == 2047 {
        // infinity or NaN
        return (sign << 31) | 2139095040 | (if m != 0 { 4194304 | (m >> 29) } else { 0 });
    }
    if e == 0 && m == 0 { return sign << 31; }
    var exp = e - 1023 + 127;
    var mant = m | 4503599627370496;
    // mant has 53 bits; f32 keeps 24
    var shift = 29;
    if exp <= 0 {
        shift = 29 + 1 - exp;
        exp = 0;
    }
    if shift > 60 { return sign << 31; }
    let keep = mant >> shift;
    let rest = mant & ((1 << shift) - 1);
    let half = 1 << (shift - 1);
    var r = keep;
    if rest > half || (rest == half && (keep & 1) == 1) { r += 1; }
    if exp == 0 {
        // subnormal: r may have rounded up into the normal range
        return (sign << 31) | r;
    }
    if r >= 16777216 {
        r = r >> 1;
        exp += 1;
    }
    if exp >= 255 { return (sign << 31) | 2139095040; }
    (sign << 31) | (exp << 23) | (r & 8388607)
}

fn isCalleeSaved(int r) : bool { r == x86.RBX || r == x86.RBP || r >= x86.R12 }

// sortByKey sorts items by keys[item] (stable merge sort).
fn sortByKey(view List<int> items, view List<int> keys) : List<int> {
    var a = List<int>();
    for x in items { ref a.push(x); }
    var tmp = List<int>();
    for x in items { ref tmp.push(x); }
    let n = a.len();
    var width = 1;
    while width < n {
        var lo = 0;
        while lo < n {
            var mid = lo + width;
            if mid > n { mid = n; }
            var hi = lo + 2 * width;
            if hi > n { hi = n; }
            var i = lo;
            var j = mid;
            var k = lo;
            while k < hi {
                if i < mid && (j >= hi || keys[a[i]] <= keys[a[j]]) {
                    tmp[k] = a[i];
                    i += 1;
                } else {
                    tmp[k] = a[j];
                    j += 1;
                }
                k += 1;
            }
            lo += 2 * width;
        }
        var c = 0;
        while c < n {
            a[c] = tmp[c];
            c += 1;
        }
        width *= 2;
    }
    a
}

impl Cg {
    // ---------------------------------------------------------------- whole program

    fn genProgram(ref self, view ir.Program p) {
        self.noReturn = List<bool>.withCapacity(p.funcs.len());
        for fn0 in p.funcs { ref self.noReturn.push(fn0.noReturn); }
        // entry stub: init(rsp); main(); exit(0)
        ref self.asm.movRR(x86.RDI, x86.RSP);
        ref self.callTo(p.initFn);
        ref self.callTo(p.entry);
        ref self.asm.movRI(x86.RDI, 0);
        ref self.callTo(p.exitFn);
        var i = 0;
        while i < p.funcs.len() {
            ref self.fnStart.push(0);
            ref self.fnEnd.push(0);
            i += 1;
        }
        i = 0;
        while i < p.funcs.len() {
            self.fnStart[i] = self.asm.pos();
            if p.funcs[i].blocks.len() > 0 { ref self.genFunc(p.funcs[i]); }
            self.fnEnd[i] = self.asm.pos();
            i += 1;
        }
        var k = 0;
        while k < self.callFix.len() {
            let at = self.callFix[k];
            ref self.asm.patch32(at, self.fnStart[self.callTarget[k]] - (at + 4));
            k += 1;
        }
    }

    fn callTo(ref self, int target) {
        let at = ref self.asm.call();
        ref self.callFix.push(at);
        ref self.callTarget.push(target);
    }

    // patchData resolves data addresses once the data segment is placed.
    fn patchData(ref self, int dataBase) {
        var k = 0;
        while k < self.dataFix.len() {
            ref self.asm.patch32(self.dataFix[k], dataBase + self.dataOff[k]);
            k += 1;
        }
    }

    // ---------------------------------------------------------------- one function

    fn genFunc(ref self, view ir.Func f) {
        ref self.layout(f);
        ref self.classify(f);
        ref self.number(f);
        ref self.foldAddresses(f);
        ref self.intervals(f);
        ref self.color(f);
        ref self.emitFunc(f);
    }

    fn layout(ref self, view ir.Func f) {
        let nb = f.blocks.len();
        // layout: reachable blocks in index order
        var reach = util.bools(nb, false);
        var i = 0;
        var stack = List<int>();
        ref stack.push(0);
        reach[0] = true;
        while stack.len() > 0 {
            let b = stack[stack.len() - 1];
            ref stack.truncate(stack.len() - 1);
            var q = 0;
            while q < f.succCount(b) {
                let s = f.succAt(b, q);
                if !reach[s] {
                    reach[s] = true;
                    ref stack.push(s);
                }
                q += 1;
            }
        }
        // a trace layout: after each block, an unplaced successor (a jump's
        // target, else the not-taken side of a branch) so it falls through;
        // otherwise the lowest unplaced block. Blocks that call a function
        // that never returns (the panics) go last.
        self.order = List<int>();
        self.layoutOf = util.ints(nb, -1);
        var cold = util.bools(nb, false);
        i = 0;
        while i < nb {
            if reach[i] {
                for ins in f.blocks[i] {
                    if f.op[ins] == ir.O_CALL && self.noReturn[f.imm[ins]] { cold[i] = true; }
                }
            }
            i += 1;
        }
        var next = 0;
        var cur = 0;
        while cur >= 0 {
            self.layoutOf[cur] = self.order.len();
            ref self.order.push(cur);
            var pick = -1;
            let ns = f.succCount(cur);
            if ns == 1 {
                let t = f.succAt(cur, 0);
                if self.layoutOf[t] < 0 && !cold[t] { pick = t; }
            } else if ns == 2 {
                let e = f.succAt(cur, 1);
                let t = f.succAt(cur, 0);
                if self.layoutOf[e] < 0 && !cold[e] { pick = e; }
                else if self.layoutOf[t] < 0 && !cold[t] { pick = t; }
            }
            if pick < 0 {
                while next < nb && (!reach[next] || cold[next] || self.layoutOf[next] >= 0) { next += 1; }
                if next < nb { pick = next; }
            }
            if pick < 0 {
                var c = 0;
                while c < nb && (!reach[c] || self.layoutOf[c] >= 0) { c += 1; }
                if c < nb { pick = c; }
            }
            cur = pick;
        }
    }

    fn classify(ref self, view ir.Func f) {
        let nv = f.nvregs;
        var i = 0;
        // definitions and rematerializable values
        self.defCount = List<int>();
        self.defInst = List<int>();
        i = 0;
        while i < nv {
            ref self.defCount.push(if i < f.nparams { 1 } else { 0 });
            ref self.defInst.push(-1);
            i += 1;
        }
        for b in self.order {
            for ins in f.blocks[b] {
                if f.hasDst(ins) {
                    self.defCount[f.dst[ins]] += 1;
                    self.defInst[f.dst[ins]] = ins;
                }
            }
        }
        self.loc = List<int>();
        self.locVal = List<int>();
        self.remat = List<bool>();
        self.cls = f.cls;
        i = 0;
        while i < nv {
            var k = LOC_NONE;
            var v = 0;
            if self.defCount[i] == 1 && self.defInst[i] >= 0 {
                let o = f.op[self.defInst[i]];
                if o == ir.O_CONST {
                    k = LOC_CONST;
                    v = f.imm[self.defInst[i]];
                } else if o == ir.O_GADDR {
                    k = LOC_GADDR;
                    v = f.imm[self.defInst[i]];
                } else if o == ir.O_SLOT {
                    k = LOC_SLOT;
                    v = f.imm[self.defInst[i]];
                } else if o == ir.O_FCONST {
                    k = LOC_FCONST;
                    v = f.imm[self.defInst[i]];
                    if f.c[self.defInst[i]] == 4 { v = f64ToF32Bits(v); }
                }
            }
            ref self.loc.push(k);
            ref self.locVal.push(v);
            ref self.remat.push(k != LOC_NONE);
            i += 1;
        }
    }

    fn number(ref self, view ir.Func f) {
        var i = 0;
        // positions
        self.instPos = util.ints(f.op.len(), -1);
        self.instBlock = util.ints(f.op.len(), -1);
        self.bStart = List<int>();
        self.bEnd = List<int>();
        var pos = 2;
        self.callPos = List<int>();
        for b in self.order {
            ref self.bStart.push(pos - 1);
            for ins in f.blocks[b] {
                self.instPos[ins] = pos;
                self.instBlock[ins] = self.bStart.len() - 1;
                let o = f.op[ins];
                if (o == ir.O_CALL && !self.noReturn[f.imm[ins]]) || o == ir.O_SYSCALL { ref self.callPos.push(pos); }
                pos += 2;
            }
            ref self.bEnd.push(pos - 1);
            pos += 2;
        }
        self.maxPos = pos;
    }

    // single reports whether v is assigned once (not a parameter) and read
    // only by instruction user, in the same block.
    fn foldable(view self, view ir.Func f, view List<int> uses, int v, int user) : bool {
        v >= f.nparams && self.defCount[v] == 1 && uses[v] == 1 && self.loc[v] == LOC_NONE && self.defInst[v] >= 0 &&
            self.instBlock[self.defInst[v]] == self.instBlock[user]
    }

    // foldAddresses finds loads and stores whose address is base + index or
    // base + (index << k) computed just for them, and addresses them as
    // [base + index*scale] instead; the add and shift then emit nothing.
    fn foldAddresses(ref self, view ir.Func f) {
        self.foldBase = util.ints(f.op.len(), -1);
        self.foldIndex = util.ints(f.op.len(), -1);
        self.foldScale = util.ints(f.op.len(), 0);
        var uses = util.ints(f.nvregs, 0);
        for b in self.order {
            for ins in f.blocks[b] {
                let nu = f.useCount(ins);
                var q = 0;
                while q < nu {
                    uses[f.useAt(ins, q)] += 1;
                    q += 1;
                }
            }
        }
        for b in self.order {
            for ins in f.blocks[b] {
                let o = f.op[ins];
                if o != ir.O_LOAD && o != ir.O_STORE && o != ir.O_FLOAD && o != ir.O_FSTORE { continue; }
                let a = f.a[ins];
                if !self.foldable(f, uses, a, ins) { continue; }
                let add = self.defInst[a];
                if f.op[add] != ir.O_ADD { continue; }
                let x = f.a[add];
                let y = f.b[add];
                if self.loc[x] != LOC_NONE || self.loc[y] != LOC_NONE { continue; }
                var index = y;
                var scale = 1;
                if self.foldable(f, uses, y, add) && f.op[self.defInst[y]] == ir.O_SHL {
                    let sh = self.defInst[y];
                    let k = f.b[sh];
                    if self.loc[k] == LOC_CONST && self.locVal[k] >= 1 && self.locVal[k] <= 3 && self.loc[f.a[sh]] == LOC_NONE {
                        index = f.a[sh];
                        scale = 1 << self.locVal[k];
                        self.loc[y] = LOC_FOLD;
                        self.remat[y] = true;
                    }
                }
                self.loc[a] = LOC_FOLD;
                self.remat[a] = true;
                self.foldBase[ins] = x;
                self.foldIndex[ins] = index;
                self.foldScale[ins] = scale;
            }
        }
    }

    fn intervals(ref self, view ir.Func f) {
        let nv = f.nvregs;
        var i = 0;
        // Registers used only in the block that defines them (most
        // temporaries) get their intervals from positions alone; liveness
        // bitsets cover only the registers that cross blocks.
        let nl = self.order.len();
        var defBlock = List<int>();
        var global = List<bool>();
        i = 0;
        while i < nv {
            ref defBlock.push(-1);
            ref global.push(!self.remat[i] && (i < f.nparams || self.defCount[i] != 1));
            i += 1;
        }
        var li = 0;
        while li < nl {
            for ins in f.blocks[self.order[li]] {
                if f.hasDst(ins) { defBlock[f.dst[ins]] = li; }
            }
            li += 1;
        }
        li = 0;
        while li < nl {
            for ins in f.blocks[self.order[li]] {
                let nu = f.useCount(ins);
                var q = 0;
                while q < nu {
                    let u = f.useAt(ins, q);
                    if defBlock[u] != li && !self.remat[u] { global[u] = true; }
                    q += 1;
                }
            }
            li += 1;
        }
        var gIndex = List<int>();
        var gList = List<int>();
        i = 0;
        while i < nv {
            if global[i] {
                ref gIndex.push(gList.len());
                ref gList.push(i);
            } else {
                ref gIndex.push(-1);
            }
            i += 1;
        }
        let words = (gList.len() + 31) / 32;
        var use = List<int>();
        var def = List<int>();
        var liveIn = List<int>();
        var liveOut = List<int>();
        i = 0;
        while i < nl * words {
            ref use.push(0);
            ref def.push(0);
            ref liveIn.push(0);
            ref liveOut.push(0);
            i += 1;
        }
        li = 0;
        while li < nl {
            let b = self.order[li];
            let base = li * words;
            for ins in f.blocks[b] {
                let nu = f.useCount(ins);
                var q = 0;
                while q < nu {
                    let g = gIndex[f.useAt(ins, q)];
                    q += 1;
                    if g >= 0 {
                        let w = base + g / 32;
                        let bit = 1 << (g % 32);
                        if def[w] & bit == 0 { use[w] = use[w] | bit; }
                    }
                }
                if f.hasDst(ins) {
                    let g = gIndex[f.dst[ins]];
                    if g >= 0 {
                        let w = base + g / 32;
                        def[w] = def[w] | (1 << (g % 32));
                    }
                }
            }
            li += 1;
        }
        var changed = words > 0;
        while changed {
            changed = false;
            li = nl - 1;
            while li >= 0 {
                let b = self.order[li];
                let base = li * words;
                let ns = f.succCount(b);
                let s0 = if ns > 0 { self.layoutOf[f.succAt(b, 0)] * words } else { 0 };
                let s1 = if ns > 1 { self.layoutOf[f.succAt(b, 1)] * words } else { 0 };
                var w = 0;
                while w < words {
                    var out = 0;
                    if ns > 0 { out = liveIn[s0 + w]; }
                    if ns > 1 { out = out | liveIn[s1 + w]; }
                    let inn = use[base + w] | (out & (def[base + w] ^ 4294967295));
                    if out != liveOut[base + w] || inn != liveIn[base + w] {
                        liveOut[base + w] = out;
                        liveIn[base + w] = inn;
                        changed = true;
                    }
                    w += 1;
                }
                li -= 1;
            }
        }
        self.lvWords = words;
        self.lvOut = liveOut;
        self.lvList = gList;
    }

    // ---------------------------------------------------------------- register allocation

    // color assigns registers by graph coloring (Chaitin and Briggs, with
    // optimistic coloring). Two registers interfere when one is written
    // while the other is live; liveness is exact per instruction, so values
    // not live inside a loop do not compete for registers there. A value
    // live across a call that returns prefers a callee-saved register, and
    // otherwise takes a caller-saved one stored and reloaded around those
    // calls. Copies hint their two registers toward one color. Nodes that
    // cannot be colored live in stack slots; instruction selection reaches
    // them through the scratch registers.
    fn color(ref self, view ir.Func f) {
        let nv = f.nvregs;
        let nl = self.order.len();
        let words = self.lvWords;
        var adj = List<List<int>>.withCapacity(nv);
        var i = 0;
        while i < nv {
            ref adj.push(List<int>());
            i += 1;
        }
        var crosses = util.bools(nv, false);
        var noRdx = util.bools(nv, false);
        var present = util.bools(nv, false);
        var hint = util.ints(nv, -1);
        self.callLiveStart = util.ints(f.op.len(), 0);
        self.callLiveCount = util.ints(f.op.len(), 0);
        self.callLivePool = List<int>();
        var dense = List<int>();
        var where = util.ints(nv, -1);
        var li = nl - 1;
        while li >= 0 {
            let b = self.order[li];
            for x in dense { where[x] = -1; }
            ref dense.clear();
            var w = 0;
            while w < words {
                var bits = self.lvOut[li * words + w];
                var k = 0;
                while bits != 0 {
                    if bits & 1 == 1 {
                        let v = self.lvList[w * 32 + k];
                        present[v] = true;
                        where[v] = dense.len();
                        ref dense.push(v);
                    }
                    bits = bits >> 1;
                    k += 1;
                }
                w += 1;
            }
            var q = f.blocks[b].len() - 1;
            while q >= 0 {
                let ins = f.blocks[b][q];
                q -= 1;
                let o = f.op[ins];
                if f.hasDst(ins) && !self.remat[f.dst[ins]] {
                    let d = f.dst[ins];
                    present[d] = true;
                    let src = if o == ir.O_MOV { f.a[ins] } else { -1 };
                    let dc = self.cls[d];
                    for x in dense {
                        if x != d && x != src && self.cls[x] == dc {
                            ref adj[d].push(x);
                            ref adj[x].push(d);
                        }
                    }
                    if where[d] >= 0 {
                        // remove d: move the last member into its place
                        let last = dense[dense.len() - 1];
                        dense[where[d]] = last;
                        where[last] = where[d];
                        ref dense.truncate(dense.len() - 1);
                        where[d] = -1;
                    }
                    if src >= 0 && !self.remat[src] {
                        if hint[d] < 0 { hint[d] = src; }
                        if hint[src] < 0 { hint[src] = d; }
                    }
                }
                if o == ir.O_DIV || o == ir.O_REM || o == ir.O_MULHI {
                    // cqo and idiv overwrite RDX: nothing live across them, nor
                    // the divisor, may sit there
                    for x in dense { noRdx[x] = true; }
                    if !self.remat[f.b[ins]] { noRdx[f.b[ins]] = true; }
                }
                if (o == ir.O_CALL && !self.noReturn[f.imm[ins]]) || o == ir.O_SYSCALL {
                    self.callLiveStart[ins] = self.callLivePool.len();
                    self.callLiveCount[ins] = dense.len();
                    for x in dense {
                        crosses[x] = true;
                        ref self.callLivePool.push(x);
                    }
                }
                let nu = f.useCount(ins);
                var k = 0;
                while k < nu {
                    let u = f.useAt(ins, k);
                    if !self.remat[u] && where[u] < 0 {
                        present[u] = true;
                        where[u] = dense.len();
                        ref dense.push(u);
                    }
                    k += 1;
                }
                if self.foldBase[ins] >= 0 {
                    let fb = self.foldBase[ins];
                    let fx = self.foldIndex[ins];
                    if where[fb] < 0 {
                        present[fb] = true;
                        where[fb] = dense.len();
                        ref dense.push(fb);
                    }
                    if where[fx] < 0 {
                        present[fx] = true;
                        where[fx] = dense.len();
                        ref dense.push(fx);
                    }
                }
            }
            if b == 0 {
                // parameters are all written at entry: those live interfere
                var x = 0;
                while x < dense.len() {
                    var y = x + 1;
                    while y < dense.len() {
                        if self.cls[dense[x]] == self.cls[dense[y]] {
                            ref adj[dense[x]].push(dense[y]);
                            ref adj[dense[y]].push(dense[x]);
                        }
                        y += 1;
                    }
                    x += 1;
                }
            }
            li -= 1;
        }
        // deduplicate neighbor lists
        var ids = List<int>.withCapacity(nv);
        i = 0;
        while i < nv {
            ref ids.push(i);
            i += 1;
        }
        i = 0;
        while i < nv {
            if adj[i].len() > 1 {
                let sorted = sortByKey(adj[i], ids);
                var uniq = List<int>.withCapacity(sorted.len());
                var prev = -1;
                for x in sorted {
                    if x != prev { ref uniq.push(x); }
                    prev = x;
                }
                adj[i] = uniq;
            }
            i += 1;
        }
        // simplify
        let weight = self.spillWeights(f);
        var deg = util.ints(nv, 0);
        var removed = util.bools(nv, true);
        var low = List<int>();
        var remaining = 0;
        i = 0;
        while i < nv {
            if present[i] {
                removed[i] = false;
                deg[i] = adj[i].len();
                remaining += 1;
                if deg[i] < classColors(self.cls[i]) { ref low.push(i); }
            }
            i += 1;
        }
        var stack = List<int>.withCapacity(remaining);
        var scan = 0;
        while remaining > 0 {
            var v = -1;
            while low.len() > 0 && v < 0 {
                let c = low[low.len() - 1];
                ref low.truncate(low.len() - 1);
                if !removed[c] { v = c; }
            }
            if v < 0 {
                // no node is trivially colorable: push the cheapest to spill
                // per neighbor, and hope (optimistic coloring)
                var best = -1;
                var bestCost = 0;
                i = 0;
                while i < nv {
                    if !removed[i] {
                        let cost = weight[i] * 64 / (deg[i] + 1);
                        if best < 0 || cost < bestCost {
                            best = i;
                            bestCost = cost;
                        }
                    }
                    i += 1;
                }
                v = best;
                scan += 1;
            }
            removed[v] = true;
            ref stack.push(v);
            remaining -= 1;
            for n in adj[v] {
                if !removed[n] {
                    deg[n] -= 1;
                    if deg[n] == classColors(self.cls[n]) - 1 { ref low.push(n); }
                }
            }
        }
        // select
        self.loc = self.loc;
        var usedSaved = util.bools(16, false);
        self.nspill = 0;
        self.saveSlot = util.ints(nv, -1);
        var colored = util.bools(nv, false);
        var k2 = stack.len() - 1;
        while k2 >= 0 {
            let v = stack[k2];
            k2 -= 1;
            var busy = util.bools(16, false);
            for n in adj[v] {
                if colored[n] && self.loc[n] == LOC_REG { busy[self.locVal[n]] = true; }
            }
            if self.cls[v] == ir.CLS_FLOAT {
                var r = -1;
                let h = hint[v];
                if h >= 0 && colored[h] && self.loc[h] == LOC_REG && !busy[self.locVal[h]] { r = self.locVal[h]; }
                if r < 0 && v < f.nparams {
                    let fp = floatParamIndex(f, v);
                    if fp < 8 && !busy[fp] && !crosses[v] { r = fp; }
                }
                var x = 0;
                while r < 0 && x < 14 {
                    if !busy[x] { r = x; }
                    x += 1;
                }
                if r < 0 {
                    self.loc[v] = LOC_MEM;
                    self.locVal[v] = self.nspill;
                    self.nspill += 1;
                } else {
                    self.loc[v] = LOC_REG;
                    self.locVal[v] = r;
                    if crosses[v] {
                        self.saveSlot[v] = self.nspill;
                        self.nspill += 1;
                    }
                }
                colored[v] = true;
                continue;
            }
            if noRdx[v] { busy[x86.RDX] = true; }
            var r = -1;
            let h = hint[v];
            if h >= 0 && colored[h] && self.loc[h] == LOC_REG && !busy[self.locVal[h]] && (!crosses[v] || isCalleeSaved(self.locVal[h]) || true) {
                r = self.locVal[h];
                if crosses[v] && !isCalleeSaved(r) && self.anyFree(busy, true) >= 0 { r = -1; }
            }
            if r < 0 && !crosses[v] && v < f.nparams && intParamIndex(f, v) < 6 {
                let ar = argReg(intParamIndex(f, v));
                if (ar == x86.RSI || ar == x86.RDI || ar == x86.R8 || ar == x86.R9) && !busy[ar] { r = ar; }
            }
            if r < 0 { r = self.anyFree(busy, crosses[v]); }
            if r < 0 { r = self.anyFree(busy, !crosses[v]); }
            if r < 0 {
                self.loc[v] = LOC_MEM;
                self.locVal[v] = self.nspill;
                self.nspill += 1;
            } else {
                self.loc[v] = LOC_REG;
                self.locVal[v] = r;
                if isCalleeSaved(r) { usedSaved[r] = true; }
                if crosses[v] && !isCalleeSaved(r) {
                    self.saveSlot[v] = self.nspill;
                    self.nspill += 1;
                }
            }
            colored[v] = true;
        }
        self.saved = List<int>();
        i = 0;
        while i < 16 {
            if usedSaved[i] { ref self.saved.push(i); }
            i += 1;
        }
        self.nsave = self.saved.len();
        self.nslots = f.nslots;
    }

    // anyFree picks a register not in busy: callee-saved ones first when
    // calleeFirst, else caller-saved ones first.
    fn anyFree(view self, view List<bool> busy, bool calleeFirst) : int {
        let order = if calleeFirst { [x86.RBX, x86.R12, x86.R13, x86.R14, x86.R15, x86.RBP, x86.RSI, x86.RDI, x86.R8, x86.R9, x86.R10, x86.RDX] } else { [x86.RSI, x86.RDI, x86.R8, x86.R9, x86.R10, x86.RDX, x86.RBX, x86.R12, x86.R13, x86.R14, x86.R15, x86.RBP] };
        for r in order { if !busy[r] { return r; } }
        -1
    }

    fn emitFunc(ref self, view ir.Func f) {
        let nb = f.blocks.len();
        let nl = self.order.len();
        var i = 0;
        var li = 0;
        // emit
        ref self.prologue(f);
        self.blockPos = List<int>();
        i = 0;
        while i < nb {
            ref self.blockPos.push(0);
            i += 1;
        }
        self.jumpFix = List<int>();
        self.jumpBlock = List<int>();
        li = 0;
        while li < nl {
            let b = self.order[li];
            self.curLayout = li;
            self.blockPos[b] = self.asm.pos();
            for ins in f.blocks[b] {
                ref self.genInst(f, ins);
                // nothing after a call that never returns is reached
                if f.op[ins] == ir.O_CALL && self.noReturn[f.imm[ins]] { break; }
            }
            li += 1;
        }
        var k = 0;
        while k < self.jumpFix.len() {
            let at = self.jumpFix[k];
            ref self.asm.patch32(at, self.blockPos[self.jumpBlock[k]] - (at + 4));
            k += 1;
        }
    }


    // spillWeights scores each register by its definitions and uses, each
    // counting 8 times more per loop it is inside. Loops are found from the
    // layout: a jump back from block b to an earlier block h makes the
    // blocks from h to b a loop.
    fn spillWeights(view self, view ir.Func f) : List<int> {
        let nl = self.order.len();
        let depthOf = opt.loopDepth(f);
        var weight = util.ints(f.nvregs, 0);
        var li = 0;
        while li < nl {
            let d = depthOf[self.order[li]];
            var w = 1;
            var k = 0;
            while k < d && k < 6 {
                w *= 8;
                k += 1;
            }
            for ins in f.blocks[self.order[li]] {
                let nu = f.useCount(ins);
                var q = 0;
                while q < nu {
                    weight[f.useAt(ins, q)] += w;
                    q += 1;
                }
                if f.hasDst(ins) { weight[f.dst[ins]] += w; }
                if self.foldBase[ins] >= 0 {
                    weight[self.foldBase[ins]] += w;
                    weight[self.foldIndex[ins]] += w;
                }
            }
            li += 1;
        }
        weight
    }

    fn freeReg(view self, view List<int> owner, bool calleeSaved) : int {
        if calleeSaved {
            if owner[x86.RBX] < 0 { return x86.RBX; }
            if owner[x86.R12] < 0 { return x86.R12; }
            if owner[x86.R13] < 0 { return x86.R13; }
            if owner[x86.R14] < 0 { return x86.R14; }
            if owner[x86.R15] < 0 { return x86.R15; }
            return -1;
        }
        if owner[x86.RSI] < 0 { return x86.RSI; }
        if owner[x86.RDI] < 0 { return x86.RDI; }
        if owner[x86.R8] < 0 { return x86.R8; }
        if owner[x86.R9] < 0 { return x86.R9; }
        if owner[x86.R10] < 0 { return x86.R10; }
        -1
    }

    // ---------------------------------------------------------------- frame

    fn frameSize(view self) : int {
        let n = self.nsave + self.nslots + self.nspill;
        ((n * 8) + 15) & -16
    }

    // The frame has no frame pointer: offsets below are from the frame's
    // top (the stack pointer at entry), and fr turns them into offsets from
    // RSP, which sits frameSize below it, plus whatever is pushed for a call.
    fn slotOff(view self, int s) : int { -8 * (self.nsave + s + 1) }
    fn spillOff(view self, int s) : int { -8 * (self.nsave + self.nslots + s + 1) }
    fn fr(view self, int off) : int { self.frame + off + self.spDelta }

    fn prologue(ref self, view ir.Func f) {
        self.frame = self.frameSize();
        self.spDelta = 0;
        if self.frame > 0 { ref self.asm.aluRI(x86.ALU_SUB, x86.RSP, self.frame); }
        var k = 0;
        while k < self.nsave {
            ref self.asm.store(x86.RSP, self.fr(-8 * (k + 1)), self.saved[k]);
            k += 1;
        }
        // parameters: memory destinations first, then register moves
        var dsts = List<int>();
        var sk = List<int>();
        var sv = List<int>();
        var fdsts = List<int>();
        var fsk = List<int>();
        var fsv = List<int>();
        var ni = 0;
        var nf = 0;
        var nstack = 0;
        var p = 0;
        while p < f.nparams {
            let isF = f.cls[p] == ir.CLS_FLOAT;
            var srcKind = LOC_REG;
            var srcVal = 0;
            if isF && nf < 8 {
                srcVal = nf;
                nf += 1;
            } else if !isF && ni < 6 {
                srcVal = argReg(ni);
                ni += 1;
            } else {
                srcKind = LOC_MEM;
                srcVal = 8 + 8 * nstack;
                nstack += 1;
            }
            if self.loc[p] == LOC_MEM {
                let off = self.fr(self.spillOff(self.locVal[p]));
                if srcKind == LOC_REG {
                    if isF { ref self.asm.sseM(x86.PF_F2, false, x86.SSE_STORE, srcVal, x86.RSP, off); } else { ref self.asm.store(x86.RSP, off, srcVal); }
                } else {
                    ref self.asm.load(x86.RAX, x86.RSP, self.fr(srcVal));
                    ref self.asm.store(x86.RSP, off, x86.RAX);
                }
            } else if self.loc[p] == LOC_REG {
                if isF {
                    ref fdsts.push(self.locVal[p]);
                    ref fsk.push(srcKind);
                    ref fsv.push(srcVal);
                } else {
                    ref dsts.push(self.locVal[p]);
                    ref sk.push(srcKind);
                    ref sv.push(srcVal);
                }
            }
            p += 1;
        }
        ref self.fParMove(fdsts, fsk, fsv, true);
        ref self.parMove(dsts, sk, sv, true);
    }

    fn epilogue(ref self) {
        var k = 0;
        while k < self.nsave {
            ref self.asm.load(self.saved[k], x86.RSP, self.fr(-8 * (k + 1)));
            k += 1;
        }
        if self.frame > 0 { ref self.asm.aluRI(x86.ALU_ADD, x86.RSP, self.frame); }
        ref self.asm.ret();
    }

    // parMove performs dsts[i] = src_i for all i at once. Sources are
    // registers, or (kind, value) operands that do not read registers
    // (rbpRel: LOC_MEM values are rbp offsets, else spill indices).
    fn parMove(ref self, view List<int> dsts, view List<int> sk, view List<int> sv, bool rbpRel) {
        let n = dsts.len();
        var done = List<bool>.withCapacity(n);
        var i = 0;
        while i < n {
            ref done.push(sk[i] != LOC_REG || sv[i] == dsts[i]);
            i += 1;
        }
        while true {
            var left = 0;
            var progress = false;
            i = 0;
            while i < n {
                if !done[i] {
                    var blocked = false;
                    var j = 0;
                    while j < n {
                        if j != i && !done[j] && sk[j] == LOC_REG && sv[j] == dsts[i] { blocked = true; }
                        j += 1;
                    }
                    if !blocked {
                        ref self.asm.movRR(dsts[i], sv[i]);
                        done[i] = true;
                        progress = true;
                    } else {
                        left += 1;
                    }
                }
                i += 1;
            }
            if left == 0 { break; }
            if !progress {
                // a cycle: two registers trade places with xchg, longer
                // cycles go through the stack
                if left == 2 {
                    var x = -1;
                    var y = -1;
                    i = 0;
                    while i < n {
                        if !done[i] { if x < 0 { x = i; } else { y = i; } }
                        i += 1;
                    }
                    if dsts[x] == sv[y] && dsts[y] == sv[x] {
                        ref self.asm.xchg(dsts[x], dsts[y]);
                        done[x] = true;
                        done[y] = true;
                        break;
                    }
                }
                i = 0;
                while i < n {
                    if !done[i] { ref self.asm.push(sv[i]); }
                    i += 1;
                }
                i = n - 1;
                while i >= 0 {
                    if !done[i] {
                        ref self.asm.pop(dsts[i]);
                        done[i] = true;
                    }
                    i -= 1;
                }
                break;
            }
        }
        i = 0;
        while i < n {
            let k = sk[i];
            if k != LOC_REG {
                if k == LOC_MEM && rbpRel {
                    ref self.asm.load(dsts[i], x86.RSP, self.fr(sv[i]));
                } else {
                    ref self.materialize(k, sv[i], dsts[i]);
                }
            }
            i += 1;
        }
    }

    // ---------------------------------------------------------------- operands

    fn movAddr(ref self, int r, int off) {
        ref self.asm.rex(false, 0, r, false);
        ref self.asm.b(184 + (r & 7));
        ref self.dataFix.push(self.asm.pos());
        ref self.dataOff.push(off);
        ref self.asm.d32(0);
    }

    // materialize loads a non-register operand into r.
    fn materialize(ref self, int k, int v, int r) {
        if k == LOC_MEM { ref self.asm.load(r, x86.RSP, self.fr(self.spillOff(v))); }
        else if k == LOC_CONST { ref self.asm.movRI(r, v); }
        else if k == LOC_GADDR { ref self.movAddr(r, v); }
        else if k == LOC_SLOT { ref self.asm.lea(r, x86.RSP, self.fr(self.slotOff(v))); }
    }

    // useReg returns a register holding v, loading it into scratch if needed.
    fn useReg(ref self, int v, int scratch) : int {
        if self.loc[v] == LOC_REG { return self.locVal[v]; }
        ref self.materialize(self.loc[v], self.locVal[v], scratch);
        scratch
    }

    fn useInto(ref self, int v, int r) {
        if self.loc[v] == LOC_REG { ref self.asm.movRR(r, self.locVal[v]); } else { ref self.materialize(self.loc[v], self.locVal[v], r); }
    }

    fn dstReg(view self, int v) : int { if self.loc[v] == LOC_REG { self.locVal[v] } else { x86.RAX } }

    fn finish(ref self, int v, int r) {
        if self.loc[v] == LOC_REG { ref self.asm.movRR(self.locVal[v], r); }
        else if self.loc[v] == LOC_MEM { ref self.asm.store(x86.RSP, self.fr(self.spillOff(self.locVal[v])), r); }
    }

    fn isImm(view self, int v) : bool { self.loc[v] == LOC_CONST && x86.fitsI32(self.locVal[v]) }
    fn regOf(view self, int v) : int { if self.loc[v] == LOC_REG { self.locVal[v] } else { -1 } }

    // applyALU performs t = t op v for an ALU operation.
    fn applyALU(ref self, int op, int t, int v) {
        if self.isImm(v) { ref self.asm.aluRI(op, t, self.locVal[v]); }
        else if self.loc[v] == LOC_REG { ref self.asm.aluRR(op, t, self.locVal[v]); }
        else if self.loc[v] == LOC_MEM { ref self.asm.aluRM(op, t, x86.RSP, self.fr(self.spillOff(self.locVal[v]))); }
        else {
            let r = ref self.useReg(v, x86.R11);
            ref self.asm.aluRR(op, t, r);
        }
    }

    // base returns a register and displacement addressing [v + off].
    fn baseOf(ref self, int v, int off) : int {
        if self.loc[v] == LOC_SLOT {
            self.plDisp = self.fr(self.slotOff(self.locVal[v]) + off);
            return x86.RSP;
        }
        self.plDisp = off;
        ref self.useReg(v, x86.R11)
    }

    // ---------------------------------------------------------------- floats

    fn isF(view self, int v) : bool { self.cls[v] == ir.CLS_FLOAT }

    // fMaterialize loads a float constant with bits v into xmm register x
    // (through RAX).
    fn fMaterialize(ref self, int bits, int x) {
        if bits == 0 {
            ref self.asm.sse(0, false, x86.SSE_XORPS, x, x);
            return;
        }
        ref self.asm.movRI(x86.RAX, bits);
        ref self.asm.b(x86.PF_66);
        ref self.asm.rex(true, x, x86.RAX, false);
        ref self.asm.b(15);
        ref self.asm.b(x86.SSE_MOVD_TO);
        ref self.asm.modrr(x, x86.RAX);
    }

    fn fMove(ref self, int dst, int src) {
        if dst != src { ref self.asm.sse(0, false, x86.SSE_MOVAPS, dst, src); }
    }

    fn fLoadSpill(ref self, int x, int s) {
        ref self.asm.sseM(x86.PF_F2, false, x86.SSE_LOAD, x, x86.RSP, self.fr(self.spillOff(s)));
    }

    fn fStoreSpill(ref self, int s, int x) {
        ref self.asm.sseM(x86.PF_F2, false, x86.SSE_STORE, x, x86.RSP, self.fr(self.spillOff(s)));
    }

    // fUse returns an xmm register holding float v, loading it into scratch if needed.
    fn fUse(ref self, int v, int scratch) : int {
        let k = self.loc[v];
        if k == LOC_REG { return self.locVal[v]; }
        if k == LOC_MEM { ref self.fLoadSpill(scratch, self.locVal[v]); }
        else if k == LOC_FCONST { ref self.fMaterialize(self.locVal[v], scratch); }
        scratch
    }

    fn fUseInto(ref self, int v, int x) {
        let r = ref self.fUse(v, x);
        ref self.fMove(x, r);
    }

    fn fDst(view self, int v) : int { if self.loc[v] == LOC_REG { self.locVal[v] } else { XS0 } }

    fn fFinish(ref self, int v, int x) {
        if self.loc[v] == LOC_REG { ref self.fMove(self.locVal[v], x); }
        else if self.loc[v] == LOC_MEM { ref self.fStoreSpill(self.locVal[v], x); }
    }

    // fOp performs t = t op v for a scalar SSE operation of the given size.
    fn fOp(ref self, int op, int size, int t, int v) {
        let pf = x86.scalarPrefix(size);
        if self.loc[v] == LOC_MEM && size == 8 {
            ref self.asm.sseM(pf, false, op, t, x86.RSP, self.fr(self.spillOff(self.locVal[v])));
        } else {
            let r = ref self.fUse(v, XS1);
            ref self.asm.sse(pf, false, op, t, r);
        }
    }

    // fParMove is parMove for xmm registers: sources are registers, stack
    // offsets (LOC_MEM; spill indices unless rbpRel) or float constants.
    fn fParMove(ref self, view List<int> dsts, view List<int> sk0, view List<int> sv0, bool rbpRel) {
        let n = dsts.len();
        var sk = sk0;
        var sv = sv0;
        var done = List<bool>.withCapacity(n);
        var i = 0;
        while i < n {
            ref done.push(sk[i] != LOC_REG || sv[i] == dsts[i]);
            i += 1;
        }
        while true {
            var left = 0;
            var progress = false;
            i = 0;
            while i < n {
                if !done[i] {
                    var blocked = false;
                    var j = 0;
                    while j < n {
                        if j != i && !done[j] && sk[j] == LOC_REG && sv[j] == dsts[i] { blocked = true; }
                        j += 1;
                    }
                    if !blocked {
                        ref self.fMove(dsts[i], sv[i]);
                        done[i] = true;
                        progress = true;
                    } else {
                        left += 1;
                    }
                }
                i += 1;
            }
            if left == 0 { break; }
            if !progress {
                // a cycle: park one source in the scratch register
                i = 0;
                while i < n && done[i] { i += 1; }
                ref self.fMove(XS0, sv[i]);
                sv[i] = XS0;
            }
        }
        i = 0;
        while i < n {
            let k = sk[i];
            if k == LOC_MEM {
                if rbpRel { ref self.asm.sseM(x86.PF_F2, false, x86.SSE_LOAD, dsts[i], x86.RSP, self.fr(sv[i])); } else { ref self.fLoadSpill(dsts[i], sv[i]); }
            } else if k == LOC_FCONST {
                ref self.fMaterialize(sv[i], dsts[i]);
            }
            i += 1;
        }
    }

    // fCompare emits ucomis for the IR condition cc on a and b and returns
    // the x86 condition that holds when it is true; EQ and NE also depend
    // on the parity flag (unordered), which the caller handles.
    fn fCompare(ref self, int cc, int size, int a, int b) : int {
        var x = a;
        var y = b;
        var xcc = 7;
        if cc == ir.CC_LT || cc == ir.CC_LE {
            x = b;
            y = a;
        }
        if cc == ir.CC_LE || cc == ir.CC_GE { xcc = 3; }
        if cc == ir.CC_EQ { xcc = 4; }
        if cc == ir.CC_NE { xcc = 5; }
        let rx = ref self.fUse(x, XS0);
        let pf = if size == 4 { 0 } else { x86.PF_66 };
        if self.loc[y] == LOC_MEM {
            ref self.asm.sseM(pf, false, x86.SSE_UCOMI, rx, x86.RSP, self.fr(self.spillOff(self.locVal[y])));
        } else {
            let ry = ref self.fUse(y, XS1);
            ref self.asm.sse(pf, false, x86.SSE_UCOMI, rx, ry);
        }
        xcc
    }

    fn genFloat(ref self, view ir.Func f, int i) {
        let o = f.op[i];
        let d = f.dst[i];
        let a = f.a[i];
        let b = f.b[i];
        let size = f.c[i];
        if o == ir.O_MOV {
            if self.loc[d] == LOC_REG { ref self.fUseInto(a, self.locVal[d]); }
            else if self.loc[a] == LOC_REG { ref self.fFinish(d, self.locVal[a]); }
            else {
                ref self.fUseInto(a, XS0);
                ref self.fFinish(d, XS0);
            }
            return;
        }
        if o == ir.O_FCONST {
            let t = self.fDst(d);
            ref self.fMaterialize(if size == 4 { f64ToF32Bits(f.imm[i]) } else { f.imm[i] }, t);
            ref self.fFinish(d, t);
            return;
        }
        if o == ir.O_FADD || o == ir.O_FSUB || o == ir.O_FMUL || o == ir.O_FDIV || o == ir.O_FMIN || o == ir.O_FMAX {
            let comm = o == ir.O_FADD || o == ir.O_FMUL;
            var x = a;
            var y = b;
            var t = self.fDst(d);
            if self.regOf(y) == t && self.regOf(x) != t {
                if comm {
                    x = b;
                    y = a;
                } else {
                    t = XS0;
                }
            }
            let op = match o {
                28 => x86.SSE_ADD,
                29 => x86.SSE_SUB,
                30 => x86.SSE_MUL,
                31 => x86.SSE_DIV,
                44 => x86.SSE_MIN,
                _ => x86.SSE_MAX,
            };
            ref self.fUseInto(x, t);
            ref self.fOp(op, size, t, y);
            ref self.fFinish(d, t);
            return;
        }
        if o == ir.O_FNEG || o == ir.O_FABS {
            let t = self.fDst(d);
            ref self.fUseInto(a, t);
            var mask = 0;
            if o == ir.O_FNEG { mask = if size == 4 { 2147483648 } else { -9223372036854775807 - 1 }; }
            else { mask = if size == 4 { 2147483647 } else { 9223372036854775807 }; }
            ref self.fMaterialize(mask, XS1);
            ref self.asm.sse(0, false, if o == ir.O_FNEG { x86.SSE_XORPS } else { x86.SSE_ANDPS }, t, XS1);
            ref self.fFinish(d, t);
            return;
        }
        if o == ir.O_FSQRT {
            let t = self.fDst(d);
            let r = ref self.fUse(a, t);
            ref self.asm.sse(x86.scalarPrefix(size), false, x86.SSE_SQRT, t, r);
            ref self.fFinish(d, t);
            return;
        }
        if o == ir.O_FCMP {
            let xcc = ref self.fCompare(f.c[i], f.d[i], a, b);
            let t = self.dstReg(d);
            ref self.asm.setcc(xcc, t);
            if xcc == 4 || xcc == 5 {
                // EQ: ZF and not PF; NE: not ZF or PF
                ref self.asm.setcc(if xcc == 4 { 11 } else { 10 }, x86.RCX);
                ref self.asm.aluRR(if xcc == 4 { x86.ALU_AND } else { x86.ALU_OR }, t, x86.RCX);
            }
            ref self.finish(d, t);
            return;
        }
        if o == ir.O_BRFCMP {
            let t = f.imm[i];
            let e = f.d[i];
            let xcc = ref self.fCompare(f.c[i], f.dst[i], a, b);
            if xcc == 4 {
                ref self.jccTo(10, e);
                ref self.branch(4, t, e);
            } else if xcc == 5 {
                ref self.jccTo(10, t);
                ref self.branch(5, t, e);
            } else {
                ref self.branch(xcc, t, e);
            }
            return;
        }
        if o == ir.O_I2F {
            let t = self.fDst(d);
            let r = ref self.useReg(a, x86.R11);
            ref self.asm.sse(x86.scalarPrefix(size), true, x86.SSE_CVTSI2, t, r);
            ref self.fFinish(d, t);
            return;
        }
        if o == ir.O_F2I {
            let t = self.dstReg(d);
            let r = ref self.fUse(a, XS0);
            ref self.asm.sse(x86.scalarPrefix(size), true, x86.SSE_CVTT2SI, t, r);
            ref self.finish(d, t);
            return;
        }
        if o == ir.O_F2F {
            // size is the destination's: cvtsd2ss to f32, cvtss2sd to f64
            let t = self.fDst(d);
            let r = ref self.fUse(a, XS1);
            ref self.asm.sse(if size == 4 { x86.PF_F2 } else { x86.PF_F3 }, false, x86.SSE_CVTF2F, t, r);
            ref self.fFinish(d, t);
            return;
        }
        if o == ir.O_FBITS {
            let t = self.dstReg(d);
            let r = ref self.fUse(a, XS0);
            ref self.asm.b(x86.PF_66);
            ref self.asm.rex(size == 8, r, t, false);
            ref self.asm.b(15);
            ref self.asm.b(x86.SSE_MOVD_FROM);
            ref self.asm.modrr(r, t);
            ref self.finish(d, t);
            return;
        }
        if o == ir.O_BITSF {
            let t = self.fDst(d);
            let r = ref self.useReg(a, x86.R11);
            ref self.asm.b(x86.PF_66);
            ref self.asm.rex(size == 8, t, r, false);
            ref self.asm.b(15);
            ref self.asm.b(x86.SSE_MOVD_TO);
            ref self.asm.modrr(t, r);
            ref self.fFinish(d, t);
            return;
        }
        if o == ir.O_FLOAD || o == ir.O_FSTORE {
            let pf = x86.scalarPrefix(size);
            var val = 0;
            if o == ir.O_FSTORE { val = ref self.fUse(b, XS0); }
            let t = if o == ir.O_FLOAD { self.fDst(d) } else { val };
            let op = if o == ir.O_FLOAD { x86.SSE_LOAD } else { x86.SSE_STORE };
            if self.foldBase[i] >= 0 {
                let base = ref self.useReg(self.foldBase[i], x86.R11);
                let index = ref self.useReg(self.foldIndex[i], x86.RCX);
                ref self.asm.sseIdx(pf, op, t, base, index, self.foldScale[i], f.imm[i]);
            } else {
                let base = ref self.baseOf(a, f.imm[i]);
                ref self.asm.sseM(pf, false, op, t, base, self.plDisp);
            }
            if o == ir.O_FLOAD { ref self.fFinish(d, t); }
            return;
        }
    }

    // ---------------------------------------------------------------- instructions

    fn jumpTo(ref self, int blk) {
        let at = ref self.asm.jmp();
        ref self.jumpFix.push(at);
        ref self.jumpBlock.push(blk);
    }

    fn jccTo(ref self, int cc, int blk) {
        let at = ref self.asm.jcc(cc);
        ref self.jumpFix.push(at);
        ref self.jumpBlock.push(blk);
    }

    fn isNext(view self, int blk) : bool {
        self.curLayout + 1 < self.order.len() && self.order[self.curLayout + 1] == blk
    }

    // branch emits a conditional jump on x86 condition cc to t, else e.
    fn branch(ref self, int xcc, int t, int e) {
        if self.isNext(t) {
            ref self.jccTo(xcc ^ 1, e);
        } else {
            ref self.jccTo(xcc, t);
            if !self.isNext(e) { ref self.jumpTo(e); }
        }
    }

    // compare emits cmp x, y and returns the IR condition to test (which
    // may be swapped).
    fn compare(ref self, int cc, int x, int y) : int {
        var a = x;
        var b = y;
        var c = cc;
        if self.loc[a] == LOC_CONST && self.loc[b] != LOC_CONST {
            a = y;
            b = x;
            c = ir.swapCC(cc);
        }
        let ra = ref self.useReg(a, x86.R11);
        if self.isImm(b) && self.locVal[b] == 0 && (c == ir.CC_EQ || c == ir.CC_NE) {
            ref self.asm.testRR(ra, ra);
        } else if self.isImm(b) || self.loc[b] == LOC_REG || self.loc[b] == LOC_MEM {
            ref self.applyALU(x86.ALU_CMP, ra, b);
        } else {
            let rb = ref self.useReg(b, x86.RAX);
            ref self.asm.aluRR(x86.ALU_CMP, ra, rb);
        }
        c
    }

    fn genInst(ref self, view ir.Func f, int i) {
        let o = f.op[i];
        let d = f.dst[i];
        let a = f.a[i];
        let b = f.b[i];
        if f.hasDst(i) && (self.loc[d] == LOC_NONE || self.loc[d] >= LOC_CONST) {
            // rematerialized or dead
            if o != ir.O_CALL && o != ir.O_SYSCALL && o != ir.O_DIV && o != ir.O_REM { return; }
        }
        if (o == ir.O_MOV && self.isF(d)) || ir.isFloatOp(o) {
            ref self.genFloat(f, i);
            return;
        }
        if o == ir.O_CONST {
            if self.loc[d] == LOC_REG { ref self.asm.movRI(self.locVal[d], f.imm[i]); }
            else if x86.fitsI32(f.imm[i]) { ref self.asm.storeImm(x86.RSP, self.fr(self.spillOff(self.locVal[d])), f.imm[i]); }
            else {
                ref self.asm.movRI(x86.RAX, f.imm[i]);
                ref self.finish(d, x86.RAX);
            }
            return;
        }
        if o == ir.O_MOV {
            if self.loc[d] == LOC_REG {
                ref self.useInto(a, self.locVal[d]);
            } else if self.isImm(a) {
                ref self.asm.storeImm(x86.RSP, self.fr(self.spillOff(self.locVal[d])), self.locVal[a]);
            } else {
                let r = ref self.useReg(a, x86.RAX);
                ref self.finish(d, r);
            }
            return;
        }
        if o == ir.O_ADD || o == ir.O_SUB || o == ir.O_AND || o == ir.O_OR || o == ir.O_XOR || o == ir.O_MUL {
            ref self.genArith(o, d, a, b);
            return;
        }
        if o == ir.O_DIV || o == ir.O_REM {
            ref self.useInto(a, x86.RAX);
            ref self.asm.cqo();
            if self.loc[b] == LOC_REG { ref self.asm.idivR(self.locVal[b]); }
            else if self.loc[b] == LOC_MEM { ref self.asm.idivM(x86.RSP, self.fr(self.spillOff(self.locVal[b]))); }
            else {
                ref self.materialize(self.loc[b], self.locVal[b], x86.RCX);
                ref self.asm.idivR(x86.RCX);
            }
            if self.loc[d] == LOC_REG || self.loc[d] == LOC_MEM {
                ref self.finish(d, if o == ir.O_DIV { x86.RAX } else { x86.RDX });
            }
            return;
        }
        if o == ir.O_MULHI {
            // one-operand imul: RDX:RAX = RAX * b
            ref self.useInto(a, x86.RAX);
            if self.loc[b] == LOC_REG { ref self.asm.imul1R(self.locVal[b]); }
            else {
                ref self.materialize(self.loc[b], self.locVal[b], x86.RCX);
                ref self.asm.imul1R(x86.RCX);
            }
            if self.loc[d] == LOC_REG || self.loc[d] == LOC_MEM { ref self.finish(d, x86.RDX); }
            return;
        }
        if o == ir.O_SHL || o == ir.O_SHR {
            let ext = if o == ir.O_SHL { 4 } else { 7 };
            if self.loc[b] == LOC_CONST {
                let t = self.dstReg(d);
                ref self.useInto(a, t);
                ref self.asm.shiftI(ext, t, self.locVal[b] & 63);
                ref self.finish(d, t);
            } else {
                ref self.useInto(b, x86.RCX);
                let t = self.dstReg(d);
                ref self.useInto(a, t);
                ref self.asm.shiftCL(ext, t);
                ref self.finish(d, t);
            }
            return;
        }
        if o == ir.O_NEG || o == ir.O_NOT {
            let t = self.dstReg(d);
            ref self.useInto(a, t);
            ref self.asm.unary(if o == ir.O_NEG { 3 } else { 2 }, t);
            ref self.finish(d, t);
            return;
        }
        if o == ir.O_CMP {
            let c = ref self.compare(f.c[i], a, b);
            let t = self.dstReg(d);
            ref self.asm.setcc(x86.ccCode(c), t);
            ref self.finish(d, t);
            return;
        }
        if (o == ir.O_LOAD || o == ir.O_STORE) && self.foldBase[i] >= 0 {
            let base = ref self.useReg(self.foldBase[i], x86.R11);
            let index = ref self.useReg(self.foldIndex[i], x86.RCX);
            let sc = self.foldScale[i];
            if o == ir.O_LOAD {
                let t = self.dstReg(d);
                if f.c[i] == 1 { ref self.asm.load8Idx(t, base, index, sc, f.imm[i]); } else { ref self.asm.loadIdx(t, base, index, sc, f.imm[i]); }
                ref self.finish(d, t);
            } else {
                let r = ref self.useReg(b, x86.RAX);
                if f.c[i] == 1 { ref self.asm.store8Idx(base, index, sc, f.imm[i], r); } else { ref self.asm.storeIdx(base, index, sc, f.imm[i], r); }
            }
            return;
        }
        if o == ir.O_LOAD {
            let base = ref self.baseOf(a, f.imm[i]);
            let t = self.dstReg(d);
            if f.c[i] == 1 { ref self.asm.load8(t, base, self.plDisp); } else { ref self.asm.load(t, base, self.plDisp); }
            ref self.finish(d, t);
            return;
        }
        if o == ir.O_STORE {
            let base = ref self.baseOf(a, f.imm[i]);
            let disp = self.plDisp;
            if self.isImm(b) {
                if f.c[i] == 1 { ref self.asm.storeImm8(base, disp, self.locVal[b]); } else { ref self.asm.storeImm(base, disp, self.locVal[b]); }
            } else {
                let r = ref self.useReg(b, x86.RAX);
                if f.c[i] == 1 { ref self.asm.store8(base, disp, r); } else { ref self.asm.store(base, disp, r); }
            }
            return;
        }
        if o == ir.O_GADDR || o == ir.O_SLOT {
            let t = self.dstReg(d);
            ref self.materialize(if o == ir.O_GADDR { LOC_GADDR } else { LOC_SLOT }, f.imm[i], t);
            ref self.finish(d, t);
            return;
        }
        if o == ir.O_CALL || o == ir.O_SYSCALL {
            if o == ir.O_SYSCALL || !self.noReturn[f.imm[i]] { ref self.saveAround(f, i, true); }
        }
        if o == ir.O_CALL {
            let n = f.b[i];
            // arguments: the first six integers in registers, the first
            // eight floats in xmm0-xmm7, the rest on the stack in order
            var onStack = util.bools(n, false);
            var ni = 0;
            var nf = 0;
            var extra = 0;
            var k = 0;
            while k < n {
                if self.isF(f.args[a + k]) {
                    if nf < 8 { nf += 1; } else { onStack[k] = true; }
                } else {
                    if ni < 6 { ni += 1; } else { onStack[k] = true; }
                }
                if onStack[k] { extra += 1; }
                k += 1;
            }
            if extra % 2 == 1 {
                // keep the stack 16-byte aligned at the call
                ref self.asm.aluRI(x86.ALU_SUB, x86.RSP, 8);
                self.spDelta += 8;
                extra += 1;
            }
            k = n - 1;
            while k >= 0 {
                if onStack[k] {
                    let v = f.args[a + k];
                    if self.loc[v] == LOC_MEM { ref self.asm.pushM(x86.RSP, self.fr(self.spillOff(self.locVal[v]))); }
                    else if self.isF(v) {
                        if self.loc[v] == LOC_FCONST {
                            ref self.asm.movRI(x86.RAX, self.locVal[v]);
                            ref self.asm.push(x86.RAX);
                        } else {
                            ref self.asm.aluRI(x86.ALU_SUB, x86.RSP, 8);
                            ref self.asm.sseM(x86.PF_F2, false, x86.SSE_STORE, self.locVal[v], x86.RSP, 0);
                        }
                    }
                    else if self.loc[v] == LOC_REG { ref self.asm.push(self.locVal[v]); }
                    else if self.isImm(v) { ref self.asm.pushImm(self.locVal[v]); }
                    else {
                        ref self.materialize(self.loc[v], self.locVal[v], x86.RAX);
                        ref self.asm.push(x86.RAX);
                    }
                    self.spDelta += 8;
                }
                k -= 1;
            }
            ref self.callArgMoves(f, a, n, onStack);
            ref self.callTo(f.imm[i]);
            if extra > 0 {
                ref self.asm.aluRI(x86.ALU_ADD, x86.RSP, extra * 8);
                self.spDelta = 0;
            }
            if d >= 0 && (self.loc[d] == LOC_REG || self.loc[d] == LOC_MEM) {
                if self.isF(d) { ref self.fFinish(d, 0); } else { ref self.finish(d, x86.RAX); }
            }
            if !self.noReturn[f.imm[i]] { ref self.saveAround(f, i, false); }
            return;
        }
        if o == ir.O_SYSCALL {
            ref self.argMoves(f, a, f.b[i], true);
            ref self.asm.syscall();
            if d >= 0 && (self.loc[d] == LOC_REG || self.loc[d] == LOC_MEM) { ref self.finish(d, x86.RAX); }
            ref self.saveAround(f, i, false);
            return;
        }
        if o == ir.O_JMP {
            if !self.isNext(a) { ref self.jumpTo(a); }
            return;
        }
        if o == ir.O_BR {
            let r = ref self.useReg(a, x86.R11);
            ref self.asm.testRR(r, r);
            ref self.branch(5, b, f.c[i]);
            return;
        }
        if o == ir.O_BRCMP {
            let t = f.imm[i];
            let e = f.d[i];
            if self.loc[a] == LOC_CONST && self.loc[b] == LOC_CONST {
                let blk = if ir.evalCC(f.c[i], self.locVal[a], self.locVal[b]) { t } else { e };
                if !self.isNext(blk) { ref self.jumpTo(blk); }
                return;
            }
            let c = ref self.compare(f.c[i], a, b);
            ref self.branch(x86.ccCode(c), t, e);
            return;
        }
        if o == ir.O_RET {
            if a >= 0 {
                if self.isF(a) { ref self.fUseInto(a, 0); } else { ref self.useInto(a, x86.RAX); }
            }
            ref self.epilogue();
            return;
        }
    }

    // saveAround stores (before) or reloads (after) the caller-saved
    // registers holding values live across the call at instruction i.
    fn saveAround(ref self, view ir.Func f, int i, bool before) {
        var k = 0;
        while k < self.callLiveCount[i] {
            let v = self.callLivePool[self.callLiveStart[i] + k];
            if self.loc[v] == LOC_REG && self.saveSlot[v] >= 0 {
                let off = self.spillOff(self.saveSlot[v]);
                if self.isF(v) {
                    ref self.asm.sseM(x86.PF_F2, false, if before { x86.SSE_STORE } else { x86.SSE_LOAD }, self.locVal[v], x86.RSP, self.fr(off));
                } else if before { ref self.asm.store(x86.RSP, self.fr(off), self.locVal[v]); } else { ref self.asm.load(self.locVal[v], x86.RSP, self.fr(off)); }
            }
            k += 1;
        }
    }

    // callArgMoves moves the register arguments of a call into place.
    fn callArgMoves(ref self, view ir.Func f, int start, int n, view List<bool> onStack) {
        var dsts = List<int>();
        var sk = List<int>();
        var sv = List<int>();
        var fdsts = List<int>();
        var fsk = List<int>();
        var fsv = List<int>();
        var k = 0;
        while k < n {
            let v = f.args[start + k];
            if !onStack[k] {
                if self.isF(v) {
                    ref fdsts.push(fdsts.len());
                    ref fsk.push(self.loc[v]);
                    ref fsv.push(self.locVal[v]);
                } else {
                    ref dsts.push(argReg(dsts.len()));
                    ref sk.push(self.loc[v]);
                    ref sv.push(self.locVal[v]);
                }
            }
            k += 1;
        }
        // float constants go through RAX, so the float moves come first
        ref self.fParMove(fdsts, fsk, fsv, false);
        ref self.parMove(dsts, sk, sv, false);
    }

    fn argMoves(ref self, view ir.Func f, int start, int n, bool sys) {
        var dsts = List<int>();
        var sk = List<int>();
        var sv = List<int>();
        var k = 0;
        while k < n {
            let v = f.args[start + k];
            ref dsts.push(if sys { sysReg(k) } else { argReg(k) });
            ref sk.push(self.loc[v]);
            ref sv.push(self.locVal[v]);
            k += 1;
        }
        ref self.parMove(dsts, sk, sv, false);
    }

    fn genArith(ref self, int o, int d, int a0, int b0) {
        var a = a0;
        var b = b0;
        let comm = o != ir.O_SUB;
        if comm && self.loc[a] == LOC_CONST && self.loc[b] != LOC_CONST {
            a = b0;
            b = a0;
        }
        var t = self.dstReg(d);
        if self.regOf(b) == t && self.regOf(a) != t {
            if comm {
                let tmp = a;
                a = b;
                b = tmp;
            } else {
                t = x86.RAX;
            }
        }
        if o == ir.O_MUL {
            if self.isImm(b) {
                let ra = ref self.useReg(a, t);
                ref self.asm.imulRRI(t, ra, self.locVal[b]);
            } else {
                ref self.useInto(a, t);
                if self.loc[b] == LOC_REG { ref self.asm.imulRR(t, self.locVal[b]); }
                else if self.loc[b] == LOC_MEM { ref self.asm.imulRM(t, x86.RSP, self.fr(self.spillOff(self.locVal[b]))); }
                else {
                    let rb = ref self.useReg(b, x86.R11);
                    ref self.asm.imulRR(t, rb);
                }
            }
            ref self.finish(d, t);
            return;
        }
        if o == ir.O_AND && self.loc[b] == LOC_CONST && self.locVal[b] == 4294967295 {
            // zero-extending 32-bit move
            let ra = ref self.useReg(a, t);
            ref self.asm.mov32(t, ra);
            ref self.finish(d, t);
            return;
        }
        let op = match o {
            3 => x86.ALU_ADD,
            4 => x86.ALU_SUB,
            8 => x86.ALU_AND,
            9 => x86.ALU_OR,
            _ => x86.ALU_XOR,
        };
        ref self.useInto(a, t);
        ref self.applyALU(op, t, b);
        ref self.finish(d, t);
    }
}
