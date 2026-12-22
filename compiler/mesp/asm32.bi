// mesp.asm32: an assembler for the code of one function on RV32 or Xtensa.
//
// Branches to labels are kept apart from the bytes and given their sizes
// last: each starts in its shortest form (RV32's c.j, Xtensa's beqz.n) and
// grows until every one reaches (finish). An instruction with a 16-bit form
// is written in it. On Xtensa a constant too wide for movi is a word of the
// function's literal pool, which goes right before its code, where l32r
// reaches it.

import mesp.ops as me;
import mesp.rv32;
import mesp.xtensa as xt;

// relocation kinds, by what is patched
const R_ABS32 = 0;      // a word: S + A
const R_HI20 = 1;       // RV32 lui
const R_LO12I = 2;      // RV32 addi or a load
const R_CALL = 3;       // RV32 auipc + jalr ra
const R_JAL = 4;        // RV32 jal ra
const R_CALL8 = 5;      // Xtensa call8 (or call0, callN)

// Code is a finished function: its bytes, where its entry is (after the
// literals), and what the linker has to fill in.
struct Code {
    str name;
    List<u8> buf;
    int entry;
    List<int> relAt;
    List<int> relKind;
    List<str> relSym;
    List<int> relAdd;
    // offsets of the instructions' lines, for debugging: at, position
    List<int> lineAt;
    List<int> linePos;
    str section;
    // the bytes a data table takes at the end of buf
    int tail = 0;
}

fn noCode() : Code {
    Code { name: "", buf: List<u8>(), entry: 0, relAt: List<int>(), relKind: List<int>(), relSym: List<str>(), relAdd: List<int>(), lineAt: List<int>(), linePos: List<int>(), section: "" }
}

struct Asm {
    int r32;
    List<u8> buf;
    // labels: the offset in buf and how many branches come before
    List<int> labAt;
    List<int> labBr;
    // branches: the offset in buf, the instruction without its target, the
    // label
    List<int> brAt;
    List<int> brIns;
    List<int> brLab;
    // Xtensa literals: value or symbol + addend, or a table (its index)
    List<str> litSym;
    List<int> litVal;
    List<int> l32At;
    List<int> l32Br;
    List<int> l32Lit;
    List<int> l32Reg;
    List<int> rAt;
    List<int> rBr;
    List<int> rKind;
    List<str> rSym;
    List<int> rAdd;
    List<int> lnAt;
    List<int> lnBr;
    List<int> lnPos;
    // jump tables, after the code: each entry a label
    List<List<int>> tabs;
    str err;
}

// the symbol of a table's address: the function itself at the table's
// offset, set by finish
const TABLE = "\ttable";

fn newAsm(int r32) : Asm {
    Asm {
        r32: r32, buf: List<u8>(), labAt: List<int>(), labBr: List<int>(), brAt: List<int>(), brIns: List<int>(), brLab: List<int>(),
        litSym: List<str>(), litVal: List<int>(), l32At: List<int>(), l32Br: List<int>(), l32Lit: List<int>(), l32Reg: List<int>(),
        rAt: List<int>(), rBr: List<int>(), rKind: List<int>(), rSym: List<str>(), rAdd: List<int>(), lnAt: List<int>(), lnBr: List<int>(),
        lnPos: List<int>(), tabs: List<List<int>>(), err: "",
    }
}

fn put(ref List<u8> b, int x, int n) {
    for i in 0..n { ref b.push(u8.wrap(x >> (8 * i))); }
}

fn set32(ref List<u8> b, int at, int x) {
    for i in 0..4 { b[at + i] = u8.wrap(x >> (8 * i)); }
}

fn get32(view List<u8> b, int at) : int { int(b[at]) | (int(b[at + 1]) << 8) | (int(b[at + 2]) << 16) | (int(b[at + 3]) << 24) }

// putL32r writes the l32r of literal k to register r at p.
fn putL32r(ref List<u8> out, int p, int r, int k) {
    let w = xt.l32r(r, 4 * k - ((p + 3) & -4));
    for i in 0..3 { out[p + i] = u8.wrap(w >> (8 * i)); }
}

impl Asm {
    fn newLabel(ref self) : int {
        ref self.labAt.push(-1);
        ref self.labBr.push(0);
        self.labAt.len() - 1
    }

    fn bind(ref self, int l) {
        self.labAt[l] = self.buf.len();
        self.labBr[l] = self.brAt.len();
    }

    // emit writes an instruction, in 2 bytes if it has such a form.
    fn emit(ref self, int w) {
        if self.r32 == me.R32_RV {
            let c = rv32.compress(w);
            if c >= 0 { put(ref self.buf, c, 2); } else { put(ref self.buf, w, 4); }
            return;
        }
        let c = xt.narrow(w);
        if c >= 0 { put(ref self.buf, c, 2); } else { put(ref self.buf, w, 3); }
    }

    // wide writes an instruction in its full size (one a relocation patches).
    fn wide(ref self, int w) { put(ref self.buf, w, if self.r32 == me.R32_RV { 4 } else { 3 }); }

    fn reloc(ref self, int kind, str s, int add) {
        ref self.rAt.push(self.buf.len());
        ref self.rBr.push(self.brAt.len());
        ref self.rKind.push(kind);
        ref self.rSym.push(s);
        ref self.rAdd.push(add);
    }

    // branch writes the branch (or jump) ins to label l.
    fn branch(ref self, int ins, int l) {
        ref self.brAt.push(self.buf.len());
        ref self.brIns.push(ins);
        ref self.brLab.push(l);
    }

    fn jump(ref self, int l) { ref self.branch(if self.r32 == me.R32_RV { 0x6F } else { 0x06 }, l); }

    // l32r loads literal s + v (or the constant v) into Xtensa register r.
    fn l32r(ref self, int r, str s, int v) {
        var k = -1;
        for i in 0..self.litVal.len() {
            if self.litVal[i] == v && self.litSym[i] == s { k = i; }
        }
        if k < 0 {
            k = self.litVal.len();
            ref self.litVal.push(v);
            ref self.litSym.push(s);
        }
        ref self.l32At.push(self.buf.len());
        ref self.l32Br.push(self.brAt.len());
        ref self.l32Lit.push(k);
        ref self.l32Reg.push(r);
        put(ref self.buf, 0, 3);
    }

    fn line(ref self, int pos) {
        let n = self.lnPos.len();
        if n > 0 && self.lnPos[n - 1] == pos { return; }
        ref self.lnAt.push(self.buf.len());
        ref self.lnBr.push(self.brAt.len());
        ref self.lnPos.push(pos);
    }

    // finish lays the function out.
    fn finish(ref self, str name) : Code {
        let nb = self.brAt.len();
        let rv = self.r32 == me.R32_RV;
        var size = List<int>.withCapacity(nb);
        for i in 0..nb { ref size.push(if rv { rv32.minSize(self.brIns[i]) } else { xt.minSize(self.brIns[i]) }); }
        // before[k]: the bytes of the first k branches
        var before = List<int>.withCapacity(nb + 1);
        var grew = true;
        while grew {
            grew = false;
            ref before.clear();
            var s = 0;
            for i in 0..nb {
                ref before.push(s);
                s += size[i];
            }
            ref before.push(s);
            for i in 0..nb {
                let l = self.brLab[i];
                let d = self.labAt[l] + before[self.labBr[l]] - (self.brAt[i] + before[i]);
                let n = if rv { rv32.sizeFor(self.brIns[i], size[i], d) } else { xt.sizeFor(self.brIns[i], size[i], d) };
                if n < 0 { self.err = "{name}: a jump of {d} bytes is out of range"; }
                if n > size[i] {
                    size[i] = n;
                    grew = true;
                }
            }
        }
        // the jumps that go through a literal, and their literals
        let ownLits = self.litVal.len();
        var farAt = List<int>();
        for i in 0..nb {
            if rv || !xt.isFar(self.brIns[i], size[i]) { continue; }
            let l = self.brLab[i];
            ref self.litSym.push(name);
            ref self.litVal.push(self.labAt[l] + before[self.labBr[l]]);
        }
        let lits = 4 * self.litVal.len();
        var out = List<u8>.withCapacity(lits + self.buf.len() + before[nb] + 8);
        for i in 0..self.litVal.len() { put(ref out, if self.litSym[i] == "" { self.litVal[i] } else { 0 }, 4); }
        var at = 0;
        for i in 0..nb {
            while at < self.brAt[i] {
                ref out.push(self.buf[at]);
                at += 1;
            }
            let l = self.brLab[i];
            let d = self.labAt[l] + before[self.labBr[l]] - (self.brAt[i] + before[i]);
            if rv { rv32.putBranch(ref out, self.brIns[i], size[i], d); } else if xt.isFar(self.brIns[i], size[i]) { ref farAt.push(xt.putFar(ref out, self.brIns[i])); } else { xt.putBranch(ref out, self.brIns[i], size[i], d); }
        }
        while at < self.buf.len() {
            ref out.push(self.buf[at]);
            at += 1;
        }
        for i in 0..self.l32At.len() {
            let p = lits + self.l32At[i] + before[self.l32Br[i]];
            putL32r(ref out, p, self.l32Reg[i], self.l32Lit[i]);
        }
        for i, p in farAt { putL32r(ref out, p, me.XT_SCRATCH, ownLits + i); }
        if self.litVal.len() > 0 && out.len() > 262144 { self.err = "{name}: a function of {out.len()} bytes is too large"; }
        var c = Code {
            name: name, buf: List<u8>(), entry: lits, relAt: List<int>(), relKind: List<int>(), relSym: List<str>(), relAdd: List<int>(),
            lineAt: List<int>(), linePos: List<int>(), section: "",
        };
        let codeEnd = out.len();
        var tabAt = List<int>();
        if self.tabs.len() > 0 {
            while out.len() % 4 != 0 { ref out.push(u8(0)); }
        }
        for t in self.tabs {
            ref tabAt.push(out.len());
            for l in t {
                ref c.relAt.push(out.len());
                ref c.relKind.push(R_ABS32);
                ref c.relSym.push(name);
                ref c.relAdd.push(self.labAt[l] + before[self.labBr[l]]);
                put(ref out, 0, 4);
            }
        }
        c.tail = out.len() - codeEnd;
        for i in 0..self.litSym.len() {
            if self.litSym[i] == "" { continue; }
            ref c.relAt.push(4 * i);
            ref c.relKind.push(R_ABS32);
            if self.litSym[i] == TABLE {
                ref c.relSym.push(name);
                ref c.relAdd.push(tabAt[self.litVal[i]] - lits);
            } else {
                ref c.relSym.push(self.litSym[i]);
                ref c.relAdd.push(self.litVal[i]);
            }
        }
        for i in 0..self.rAt.len() {
            ref c.relAt.push(lits + self.rAt[i] + before[self.rBr[i]]);
            ref c.relKind.push(self.rKind[i]);
            if self.rSym[i] == TABLE {
                ref c.relSym.push(name);
                ref c.relAdd.push(tabAt[self.rAdd[i]] - lits);
            } else {
                ref c.relSym.push(self.rSym[i]);
                ref c.relAdd.push(self.rAdd[i]);
            }
        }
        for i in 0..self.lnAt.len() {
            ref c.lineAt.push(lits + self.lnAt[i] + before[self.lnBr[i]]);
            ref c.linePos.push(self.lnPos[i]);
        }
        c.buf = mem.take(out);
        c
    }
}
