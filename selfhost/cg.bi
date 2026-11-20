// cg: code generation from IR to x86-64. Each function gets liveness
// analysis over its blocks, one live interval per virtual register, and
// linear-scan register allocation. Constants, data addresses and stack-slot
// addresses are rematerialized at their uses instead of holding registers.
// Calls use RDI, RSI, RDX, RCX, R8, R9 for the first six arguments and the
// stack for the rest, and return in RAX; RBX, R12-R15 and RBP are
// preserved. RAX, RCX, RDX and R11 are scratch registers.

import ir;
import x86;

const LOC_NONE = 0;
const LOC_REG = 1;
const LOC_MEM = 2;
const LOC_CONST = 3;
const LOC_GADDR = 4;
const LOC_SLOT = 5;

struct Cg {
    x86.Asm asm;
    List<int> fnStart;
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
}

fn newCg() : Cg {
    Cg {
        asm: x86.newAsm(), fnStart: List<int>(), callFix: List<int>(), callTarget: List<int>(),
        dataFix: List<int>(), dataOff: List<int>(),
        loc: List<int>(), locVal: List<int>(), order: List<int>(), layoutOf: List<int>(), blockPos: List<int>(),
        jumpFix: List<int>(), jumpBlock: List<int>(), saved: List<int>(), nsave: 0, nslots: 0, nspill: 0, curLayout: 0, plDisp: 0,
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

fn isCalleeSaved(int r) : bool { r == x86.RBX || r >= x86.R12 }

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

    fn genProgram(ref self, view ir.Program p, int initFn, int exitFn) {
        // entry stub: init(rsp); main(); exit(0)
        ref self.asm.movRR(x86.RDI, x86.RSP);
        ref self.callTo(initFn);
        ref self.callTo(p.entry);
        ref self.asm.movRI(x86.RDI, 0);
        ref self.callTo(exitFn);
        var i = 0;
        while i < p.funcs.len() {
            ref self.fnStart.push(0);
            i += 1;
        }
        i = 0;
        while i < p.funcs.len() {
            self.fnStart[i] = self.asm.pos();
            ref self.genFunc(p.funcs[i]);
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
        let nb = f.blocks.len();
        let nv = f.nvregs;
        // layout: reachable blocks in index order
        var reach = List<bool>();
        var i = 0;
        while i < nb {
            ref reach.push(false);
            i += 1;
        }
        var stack = List<int>();
        ref stack.push(0);
        reach[0] = true;
        while stack.len() > 0 {
            let b = stack[stack.len() - 1];
            ref stack.truncate(stack.len() - 1);
            for s in f.succs(b) {
                if !reach[s] {
                    reach[s] = true;
                    ref stack.push(s);
                }
            }
        }
        self.order = List<int>();
        self.layoutOf = List<int>();
        i = 0;
        while i < nb {
            if reach[i] {
                ref self.layoutOf.push(self.order.len());
                ref self.order.push(i);
            } else {
                ref self.layoutOf.push(-1);
            }
            i += 1;
        }
        // definitions and rematerializable values
        var defCount = List<int>();
        var defInst = List<int>();
        i = 0;
        while i < nv {
            ref defCount.push(if i < f.nparams { 1 } else { 0 });
            ref defInst.push(-1);
            i += 1;
        }
        for b in self.order {
            for ins in f.blocks[b] {
                if f.hasDst(ins) {
                    defCount[f.dst[ins]] += 1;
                    defInst[f.dst[ins]] = ins;
                }
            }
        }
        self.loc = List<int>();
        self.locVal = List<int>();
        var remat = List<bool>();
        i = 0;
        while i < nv {
            var k = LOC_NONE;
            var v = 0;
            if defCount[i] == 1 && defInst[i] >= 0 {
                let o = f.op[defInst[i]];
                if o == ir.O_CONST {
                    k = LOC_CONST;
                    v = f.imm[defInst[i]];
                } else if o == ir.O_GADDR {
                    k = LOC_GADDR;
                    v = f.imm[defInst[i]];
                } else if o == ir.O_SLOT {
                    k = LOC_SLOT;
                    v = f.imm[defInst[i]];
                }
            }
            ref self.loc.push(k);
            ref self.locVal.push(v);
            ref remat.push(k != LOC_NONE);
            i += 1;
        }
        // positions
        var instPos = List<int>();
        i = 0;
        while i < f.op.len() {
            ref instPos.push(-1);
            i += 1;
        }
        var bStart = List<int>();
        var bEnd = List<int>();
        var pos = 2;
        var callPos = List<int>();
        for b in self.order {
            ref bStart.push(pos);
            for ins in f.blocks[b] {
                instPos[ins] = pos;
                let o = f.op[ins];
                if o == ir.O_CALL || o == ir.O_SYSCALL { ref callPos.push(pos); }
                pos += 2;
            }
            ref bEnd.push(pos - 2);
            pos += 2;
        }
        let maxPos = pos;
        // liveness
        let words = (nv + 31) / 32;
        let nl = self.order.len();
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
        var li = 0;
        while li < nl {
            let b = self.order[li];
            let base = li * words;
            for ins in f.blocks[b] {
                for u in f.uses(ins) {
                    if !remat[u] {
                        let w = base + u / 32;
                        let bit = 1 << (u % 32);
                        if def[w] & bit == 0 { use[w] = use[w] | bit; }
                    }
                }
                if f.hasDst(ins) {
                    let d = f.dst[ins];
                    if !remat[d] {
                        let w = base + d / 32;
                        def[w] = def[w] | (1 << (d % 32));
                    }
                }
            }
            li += 1;
        }
        var changed = true;
        while changed {
            changed = false;
            li = nl - 1;
            while li >= 0 {
                let b = self.order[li];
                let base = li * words;
                let ss = f.succs(b);
                var w = 0;
                while w < words {
                    var out = 0;
                    for s in ss { out = out | liveIn[self.layoutOf[s] * words + w]; }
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
        // intervals
        var start = List<int>();
        var end = List<int>();
        i = 0;
        while i < nv {
            ref start.push(maxPos + 10);
            ref end.push(-1);
            i += 1;
        }
        i = 0;
        while i < f.nparams {
            start[i] = 0;
            i += 1;
        }
        li = 0;
        while li < nl {
            let b = self.order[li];
            let base = li * words;
            var w = 0;
            while w < words {
                let bitsIn = liveIn[base + w];
                let bitsOut = liveOut[base + w];
                if bitsIn != 0 || bitsOut != 0 {
                    var k = 0;
                    while k < 32 {
                        let v = w * 32 + k;
                        if (bitsIn >> k) & 1 == 1 {
                            if bStart[li] < start[v] { start[v] = bStart[li]; }
                            if bStart[li] > end[v] { end[v] = bStart[li]; }
                        }
                        if (bitsOut >> k) & 1 == 1 {
                            if bEnd[li] > end[v] { end[v] = bEnd[li]; }
                            if bEnd[li] < start[v] { start[v] = bEnd[li]; }
                        }
                        k += 1;
                    }
                }
                w += 1;
            }
            for ins in f.blocks[b] {
                let p = instPos[ins];
                for u in f.uses(ins) {
                    if !remat[u] {
                        if p > end[u] { end[u] = p; }
                        if p < start[u] { start[u] = p; }
                    }
                }
                if f.hasDst(ins) {
                    let d = f.dst[ins];
                    if !remat[d] {
                        if p < start[d] { start[d] = p; }
                        if p > end[d] { end[d] = p; }
                    }
                }
            }
            li += 1;
        }
        // calls before each position, to test whether an interval spans one
        var callsBefore = List<int>();
        i = 0;
        var ci = 0;
        while i <= maxPos + 12 {
            while ci < callPos.len() && callPos[ci] < i { ci += 1; }
            ref callsBefore.push(ci);
            i += 1;
        }
        // linear scan
        var cands = List<int>();
        i = 0;
        while i < nv {
            if !remat[i] && end[i] >= 0 && !(i < f.nparams && end[i] == 0) { ref cands.push(i); }
            i += 1;
        }
        let sorted = sortByKey(cands, start);
        var regOwner = List<int>();
        i = 0;
        while i < 16 {
            ref regOwner.push(-1);
            i += 1;
        }
        var active = List<int>();
        var usedSaved = List<bool>();
        i = 0;
        while i < 16 {
            ref usedSaved.push(false);
            i += 1;
        }
        self.nspill = 0;
        for v in sorted {
            let s = start[v];
            // expire
            var na = List<int>();
            for a in active {
                if end[a] <= s {
                    regOwner[self.locVal[a]] = -1;
                } else {
                    ref na.push(a);
                }
            }
            active = na;
            let crosses = callsBefore[end[v]] - callsBefore[s + 1] > 0;
            var r = -1;
            if !crosses {
                r = self.freeReg(regOwner, false);
            }
            if r < 0 { r = self.freeReg(regOwner, true); }
            if r < 0 {
                // spill the active interval that ends last, if it ends after v
                var victim = -1;
                for a in active {
                    let ar = self.locVal[a];
                    if (isCalleeSaved(ar) || !crosses) && (victim < 0 || end[a] > end[victim]) { victim = a; }
                }
                if victim >= 0 && end[victim] > end[v] {
                    r = self.locVal[victim];
                    self.loc[victim] = LOC_MEM;
                    self.locVal[victim] = self.nspill;
                    self.nspill += 1;
                    var na2 = List<int>();
                    for a in active { if a != victim { ref na2.push(a); } }
                    active = na2;
                } else {
                    self.loc[v] = LOC_MEM;
                    self.locVal[v] = self.nspill;
                    self.nspill += 1;
                    continue;
                }
            }
            self.loc[v] = LOC_REG;
            self.locVal[v] = r;
            regOwner[r] = v;
            if isCalleeSaved(r) { usedSaved[r] = true; }
            ref active.push(v);
        }
        self.saved = List<int>();
        i = 0;
        while i < 16 {
            if usedSaved[i] { ref self.saved.push(i); }
            i += 1;
        }
        self.nsave = self.saved.len();
        self.nslots = f.nslots;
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
            for ins in f.blocks[b] { ref self.genInst(f, ins); }
            li += 1;
        }
        var k = 0;
        while k < self.jumpFix.len() {
            let at = self.jumpFix[k];
            ref self.asm.patch32(at, self.blockPos[self.jumpBlock[k]] - (at + 4));
            k += 1;
        }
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

    fn slotOff(view self, int s) : int { -8 * (self.nsave + s + 1) }
    fn spillOff(view self, int s) : int { -8 * (self.nsave + self.nslots + s + 1) }

    fn prologue(ref self, view ir.Func f) {
        ref self.asm.push(x86.RBP);
        ref self.asm.movRR(x86.RBP, x86.RSP);
        let fs = self.frameSize();
        if fs > 0 { ref self.asm.aluRI(x86.ALU_SUB, x86.RSP, fs); }
        var k = 0;
        while k < self.nsave {
            ref self.asm.store(x86.RBP, -8 * (k + 1), self.saved[k]);
            k += 1;
        }
        // parameters: memory destinations first, then register moves
        var dsts = List<int>();
        var sk = List<int>();
        var sv = List<int>();
        var p = 0;
        while p < f.nparams {
            let srcKind = if p < 6 { LOC_REG } else { LOC_MEM };
            let srcVal = if p < 6 { argReg(p) } else { 16 + 8 * (p - 6) };
            if self.loc[p] == LOC_MEM {
                if srcKind == LOC_REG {
                    ref self.asm.store(x86.RBP, self.spillOff(self.locVal[p]), srcVal);
                } else {
                    ref self.asm.load(x86.RAX, x86.RBP, srcVal);
                    ref self.asm.store(x86.RBP, self.spillOff(self.locVal[p]), x86.RAX);
                }
            } else if self.loc[p] == LOC_REG {
                ref dsts.push(self.locVal[p]);
                ref sk.push(srcKind);
                ref sv.push(srcVal);
            }
            p += 1;
        }
        ref self.parMove(dsts, sk, sv, true);
    }

    fn epilogue(ref self) {
        var k = 0;
        while k < self.nsave {
            ref self.asm.load(self.saved[k], x86.RBP, -8 * (k + 1));
            k += 1;
        }
        ref self.asm.movRR(x86.RSP, x86.RBP);
        ref self.asm.pop(x86.RBP);
        ref self.asm.ret();
    }

    // parMove performs dsts[i] = src_i for all i at once. Sources are
    // registers, or (kind, value) operands that do not read registers
    // (rbpRel: LOC_MEM values are rbp offsets, else spill indices).
    fn parMove(ref self, view List<int> dsts, view List<int> sk, view List<int> sv, bool rbpRel) {
        let n = dsts.len();
        var done = List<bool>();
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
                    ref self.asm.load(dsts[i], x86.RBP, sv[i]);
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
        if k == LOC_MEM { ref self.asm.load(r, x86.RBP, self.spillOff(v)); }
        else if k == LOC_CONST { ref self.asm.movRI(r, v); }
        else if k == LOC_GADDR { ref self.movAddr(r, v); }
        else if k == LOC_SLOT { ref self.asm.lea(r, x86.RBP, self.slotOff(v)); }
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
        else if self.loc[v] == LOC_MEM { ref self.asm.store(x86.RBP, self.spillOff(self.locVal[v]), r); }
    }

    fn isImm(view self, int v) : bool { self.loc[v] == LOC_CONST && x86.fitsI32(self.locVal[v]) }
    fn regOf(view self, int v) : int { if self.loc[v] == LOC_REG { self.locVal[v] } else { -1 } }

    // applyALU performs t = t op v for an ALU operation.
    fn applyALU(ref self, int op, int t, int v) {
        if self.isImm(v) { ref self.asm.aluRI(op, t, self.locVal[v]); }
        else if self.loc[v] == LOC_REG { ref self.asm.aluRR(op, t, self.locVal[v]); }
        else if self.loc[v] == LOC_MEM { ref self.asm.aluRM(op, t, x86.RBP, self.spillOff(self.locVal[v])); }
        else {
            let r = ref self.useReg(v, x86.R11);
            ref self.asm.aluRR(op, t, r);
        }
    }

    // base returns a register and displacement addressing [v + off].
    fn baseOf(ref self, int v, int off) : int {
        if self.loc[v] == LOC_SLOT {
            self.plDisp = self.slotOff(self.locVal[v]) + off;
            return x86.RBP;
        }
        self.plDisp = off;
        ref self.useReg(v, x86.R11)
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
        if o == ir.O_CONST {
            if self.loc[d] == LOC_REG { ref self.asm.movRI(self.locVal[d], f.imm[i]); }
            else if x86.fitsI32(f.imm[i]) { ref self.asm.storeImm(x86.RBP, self.spillOff(self.locVal[d]), f.imm[i]); }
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
                ref self.asm.storeImm(x86.RBP, self.spillOff(self.locVal[d]), self.locVal[a]);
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
            else if self.loc[b] == LOC_MEM { ref self.asm.idivM(x86.RBP, self.spillOff(self.locVal[b])); }
            else {
                ref self.materialize(self.loc[b], self.locVal[b], x86.RCX);
                ref self.asm.idivR(x86.RCX);
            }
            if self.loc[d] == LOC_REG || self.loc[d] == LOC_MEM {
                ref self.finish(d, if o == ir.O_DIV { x86.RAX } else { x86.RDX });
            }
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
        if o == ir.O_CALL {
            let n = f.b[i];
            var extra = 0;
            if n > 6 {
                extra = n - 6;
                var k = n - 1;
                while k >= 6 {
                    let v = f.args[a + k];
                    if self.loc[v] == LOC_REG { ref self.asm.push(self.locVal[v]); }
                    else if self.loc[v] == LOC_MEM { ref self.asm.pushM(x86.RBP, self.spillOff(self.locVal[v])); }
                    else if self.isImm(v) { ref self.asm.pushImm(self.locVal[v]); }
                    else {
                        ref self.materialize(self.loc[v], self.locVal[v], x86.RAX);
                        ref self.asm.push(x86.RAX);
                    }
                    k -= 1;
                }
            }
            ref self.argMoves(f, a, if n > 6 { 6 } else { n }, false);
            ref self.callTo(f.imm[i]);
            if extra > 0 { ref self.asm.aluRI(x86.ALU_ADD, x86.RSP, extra * 8); }
            if d >= 0 && (self.loc[d] == LOC_REG || self.loc[d] == LOC_MEM) { ref self.finish(d, x86.RAX); }
            return;
        }
        if o == ir.O_SYSCALL {
            ref self.argMoves(f, a, f.b[i], true);
            ref self.asm.syscall();
            if d >= 0 && (self.loc[d] == LOC_REG || self.loc[d] == LOC_MEM) { ref self.finish(d, x86.RAX); }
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
            if a >= 0 { ref self.useInto(a, x86.RAX); }
            ref self.epilogue();
            return;
        }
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
                else if self.loc[b] == LOC_MEM { ref self.asm.imulRM(t, x86.RBP, self.spillOff(self.locVal[b])); }
                else {
                    let rb = ref self.useReg(b, x86.R11);
                    ref self.asm.imulRR(t, rb);
                }
            }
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
