// asm: the assembler's code buffer, labels and jump relaxation (a port of
// compiler/x86/asm.go). Instructions are appended by the encoders in
// insts.bi. Jumps to labels are emitted in their long form first and
// shrunk to rel8 form by finish where the displacement allows.

import mx86.x86;

// item kinds
const ITEM_JMP = 0;
const ITEM_JCC = 1;
const ITEM_ALIGN = 2;

// Asm accumulates machine code. Jumps and alignment directives (items) are
// parallel lists in offset order; fixups are rel32 references to labels
// (RIP-relative operands, calls); diffs are label differences.
struct Asm {
    List<u8> buf;
    List<int> labels;

    List<int> itKind;
    List<int> itPos;
    List<int> itCond;
    List<int> itLabel;
    List<bool> itShort;
    List<int> itAlign;
    List<int> itNewPos;

    List<int> fxPos;
    List<int> fxEnd;
    List<int> fxLabel;
    List<int> fxAddend;

    List<int> dfPos;
    List<int> dfTarget;
    List<int> dfBase;

    List<x86.Reloc> relocs;

    bool finished;
    str err;
    // vexSse: emit the SSE instructions as their VEX.128 forms (a function
    // that also uses ymm registers, where a legacy SSE instruction after an
    // AVX one pays a state transition or a merge with the upper half)
    bool vexSse;
}

// newAsm returns an empty assembler (Go's New).
fn newAsm() : Asm {
    Asm {
        buf: List<u8>(), labels: List<int>(),
        itKind: List<int>(), itPos: List<int>(), itCond: List<int>(), itLabel: List<int>(), itShort: List<bool>(), itAlign: List<int>(), itNewPos: List<int>(),
        fxPos: List<int>(), fxEnd: List<int>(), fxLabel: List<int>(), fxAddend: List<int>(),
        dfPos: List<int>(), dfTarget: List<int>(), dfBase: List<int>(),
        relocs: List<x86.Reloc>(), finished: false, err: "", vexSse: false,
    }
}

impl Asm {
    // len is the current code size (before jump relaxation).
    fn len(view self) : int { self.buf.len() }

    // newLabel creates an unbound label.
    fn newLabel(ref self) : int {
        ref self.labels.push(-1);
        self.labels.len() - 1
    }

    // bind binds l to the current position.
    fn bind(ref self, int l) {
        if self.labels[l] >= 0 { ref self.setErr("x86: label {l} bound twice"); }
        self.labels[l] = self.buf.len();
    }

    fn bound(view self, int l) : bool { self.labels[l] >= 0 }

    fn setErr(ref self, str e) {
        if self.err == "" { self.err = e; }
    }

    fn byte1(ref self, int b) { ref self.buf.push(u8(b & 255)); }

    fn imm(ref self, int size, int x) {
        var i = 0;
        while i < size {
            ref self.buf.push(u8((x >> (8 * i)) & 255));
            i += 1;
        }
    }

    fn addItem(ref self, int kind, int pos, int cond, int label, int align) {
        ref self.itKind.push(kind);
        ref self.itPos.push(pos);
        ref self.itCond.push(cond);
        ref self.itLabel.push(label);
        ref self.itShort.push(false);
        ref self.itAlign.push(align);
        ref self.itNewPos.push(0);
    }

    // align pads with NOPs to a multiple of n (a power of two) bytes.
    fn align(ref self, int n) {
        if n <= 1 { return; }
        ref self.addItem(ITEM_ALIGN, self.buf.len(), 0, 0, n);
    }

    // jmp emits an unconditional jump to l.
    fn jmp(ref self, int l) {
        ref self.addItem(ITEM_JMP, self.buf.len(), 0, l, 0);
        ref self.byte1(233);
        ref self.imm(4, 0);
    }

    // jcc emits a conditional jump to l.
    fn jcc(ref self, int c, int l) {
        ref self.addItem(ITEM_JCC, self.buf.len(), c, l, 0);
        ref self.byte1(15);
        ref self.byte1(128 | c);
        ref self.imm(4, 0);
    }

    fn addFixup(ref self, int pos, int end, int label, int addend) {
        ref self.fxPos.push(pos);
        ref self.fxEnd.push(end);
        ref self.fxLabel.push(label);
        ref self.fxAddend.push(addend);
    }

    // callLabel emits a direct call to a label (rel32).
    fn callLabel(ref self, int l) {
        ref self.byte1(232);
        ref self.addFixup(self.buf.len(), self.buf.len() + 4, l, 0);
        ref self.imm(4, 0);
    }

    // callSym emits a direct call rel32 to a symbol (resolved by the linker).
    fn callSym(ref self, str sym) {
        ref self.byte1(232);
        ref self.relocs.push(x86.Reloc { off: self.buf.len(), kind: x86.REL_PC32, sym: sym, addend: -4 });
        ref self.imm(4, 0);
    }

    // labelDiff32 emits a 4-byte value target-base (both labels), used for
    // position-independent jump tables.
    fn labelDiff32(ref self, int target, int base) {
        ref self.dfPos.push(self.buf.len());
        ref self.dfTarget.push(target);
        ref self.dfBase.push(base);
        ref self.imm(4, 0);
    }

    fn checkLabel(view self, int l) : str {
        if l < 0 || l >= self.labels.len() || self.labels[l] < 0 { return "x86: reference to unbound label {l}"; }
        ""
    }

    fn oldSize(view self, int i) : int {
        let k = self.itKind[i];
        if k == ITEM_JMP { return 5; }
        if k == ITEM_JCC { return 6; }
        0
    }

    fn maxSize(view self, int i) : int {
        let k = self.itKind[i];
        if k == ITEM_JMP {
            if self.itShort[i] { return 2; }
            return 5;
        }
        if k == ITEM_JCC {
            if self.itShort[i] { return 2; }
            return 6;
        }
        self.itAlign[i] - 1
    }

    // search is sort.Search for the first item with pos > old, or pos ==
    // old and not an alignment.
    fn search(view self, int old) : int {
        var i = 0;
        var j = self.itKind.len();
        while i < j {
            let h = (i + j) >> 1;
            let p = self.itPos[h];
            var ok = false;
            if p != old { ok = p > old; } else { ok = self.itKind[h] != ITEM_ALIGN; }
            if !ok { i = h + 1; } else { j = h; }
        }
        i
    }

    // finish performs jump relaxation and resolves label references. After
    // finish, buf is the code, relocs the symbol relocations and
    // labelOffset reports final label positions. Errors are in err.
    fn finish(ref self) {
        if self.err != "" { return; }
        if self.finished { return; }
        let n = self.itKind.len();
        var i = 0;
        while i < n {
            if self.itKind[i] != ITEM_ALIGN {
                let e = self.checkLabel(self.itLabel[i]);
                if e != "" {
                    self.err = e;
                    return;
                }
            }
            i += 1;
        }
        for l in self.fxLabel {
            let e = self.checkLabel(l);
            if e != "" {
                self.err = e;
                return;
            }
        }
        i = 0;
        while i < self.dfPos.len() {
            var e = self.checkLabel(self.dfTarget[i]);
            if e == "" { e = self.checkLabel(self.dfBase[i]); }
            if e != "" {
                self.err = e;
                return;
            }
            i += 1;
        }
        var delta = List<int>.withCapacity(n + 1);
        i = 0;
        while i <= n {
            ref delta.push(0);
            i += 1;
        }
        // recompute with maxSize
        i = 0;
        while i < n {
            delta[i + 1] = delta[i] + self.maxSize(i) - self.oldSize(i);
            i += 1;
        }
        var changed = true;
        while changed {
            changed = false;
            i = 0;
            while i < n {
                if self.itKind[i] == ITEM_ALIGN || self.itShort[i] {
                    i += 1;
                    continue;
                }
                let start = self.itPos[i] + delta[i];
                let old = self.labels[self.itLabel[i]];
                let target = old + delta[self.search(old)];
                let d = target - (start + 2);
                if x86.fitsInt8(d) {
                    self.itShort[i] = true;
                    changed = true;
                }
                i += 1;
            }
            i = 0;
            while i < n {
                delta[i + 1] = delta[i] + self.maxSize(i) - self.oldSize(i);
                i += 1;
            }
        }
        // final layout: exact alignment padding, sequentially
        var cur = 0;
        i = 0;
        while i < n {
            self.itNewPos[i] = self.itPos[i] + cur;
            var sz = 0;
            if self.itKind[i] == ITEM_ALIGN {
                let a = self.itAlign[i];
                sz = (a - self.itNewPos[i] % a) % a;
            } else {
                sz = self.maxSize(i);
            }
            delta[i] = cur;
            cur += sz - self.oldSize(i);
            i += 1;
        }
        delta[n] = cur;
        var out = List<u8>.withCapacity(self.buf.len() + cur);
        var prev = 0;
        i = 0;
        while i < n {
            let pos = self.itPos[i];
            var k = prev;
            while k < pos {
                ref out.push(self.buf[k]);
                k += 1;
            }
            prev = pos + self.oldSize(i);
            var target = 0;
            let kind = self.itKind[i];
            if kind != ITEM_ALIGN {
                let old = self.labels[self.itLabel[i]];
                target = old + delta[self.search(old)];
            }
            if kind == ITEM_ALIGN {
                let a = self.itAlign[i];
                let sz = (a - out.len() % a) % a;
                appendNops(ref out, sz);
            } else if kind == ITEM_JMP {
                if self.itShort[i] {
                    ref out.push(u8(235));
                    ref out.push(u8((target - (out.len() + 1)) & 255));
                } else {
                    let d = target - (out.len() + 5);
                    ref out.push(u8(233));
                    push32(ref out, d);
                }
            } else {
                if self.itShort[i] {
                    let d = target - (out.len() + 2);
                    if !x86.fitsInt8(d) {
                        self.err = "x86: internal error: short jump out of range";
                        return;
                    }
                    ref out.push(u8(112 | self.itCond[i]));
                    ref out.push(u8(d & 255));
                } else {
                    let d = target - (out.len() + 6);
                    ref out.push(u8(15));
                    ref out.push(u8(128 | self.itCond[i]));
                    push32(ref out, d);
                }
            }
            i += 1;
        }
        var k = prev;
        while k < self.buf.len() {
            ref out.push(self.buf[k]);
            k += 1;
        }
        i = 0;
        while i < self.fxPos.len() {
            let fp = self.fxPos[i];
            let pos = fp + delta[self.search(fp)];
            let end = pos + (self.fxEnd[i] - fp);
            let lo = self.labels[self.fxLabel[i]];
            put32(ref out, pos, lo + delta[self.search(lo)] - end + self.fxAddend[i]);
            i += 1;
        }
        i = 0;
        while i < self.dfPos.len() {
            let t = self.labels[self.dfTarget[i]];
            let b = self.labels[self.dfBase[i]];
            let p = self.dfPos[i];
            put32(ref out, p + delta[self.search(p)], (t + delta[self.search(t)]) - (b + delta[self.search(b)]));
            i += 1;
        }
        i = 0;
        while i < self.relocs.len() {
            let o = self.relocs[i].off;
            self.relocs[i].off = o + delta[self.search(o)];
            i += 1;
        }
        i = 0;
        while i < self.labels.len() {
            let p = self.labels[i];
            if p >= 0 { self.labels[i] = p + delta[self.search(p)]; }
            i += 1;
        }
        self.buf = mem.take(out);
        self.itKind = List<int>();
        self.itPos = List<int>();
        self.itCond = List<int>();
        self.itLabel = List<int>();
        self.itShort = List<bool>();
        self.itAlign = List<int>();
        self.itNewPos = List<int>();
        self.fxPos = List<int>();
        self.fxEnd = List<int>();
        self.fxLabel = List<int>();
        self.fxAddend = List<int>();
        self.dfPos = List<int>();
        self.dfTarget = List<int>();
        self.dfBase = List<int>();
        self.finished = true;
    }

    // labelOffset returns the offset of a bound label (final after finish).
    fn labelOffset(view self, int l) : int { self.labels[l] }

    // nop emits n bytes of NOP instructions.
    fn nop(ref self, int n) { appendNops(ref self.buf, n); }
}

fn push32(ref List<u8> out, int d) {
    ref out.push(u8(d & 255));
    ref out.push(u8((d >> 8) & 255));
    ref out.push(u8((d >> 16) & 255));
    ref out.push(u8((d >> 24) & 255));
}

fn put32(ref List<u8> out, int pos, int v) {
    out[pos] = u8(v & 255);
    out[pos + 1] = u8((v >> 8) & 255);
    out[pos + 2] = u8((v >> 16) & 255);
    out[pos + 3] = u8((v >> 24) & 255);
}

// appendNops appends n bytes of the recommended multi-byte NOP sequences.
fn appendNops(ref List<u8> b, int n0) {
    var n = n0;
    while n > 0 {
        var k = n;
        if k > 9 { k = 9; }
        appendNop(ref b, k);
        n -= k;
    }
}

// appendNop appends the k-byte NOP (1 <= k <= 9); the sequences are
// stored back to back, the k-byte one at k*(k-1)/2.
fn appendNop(ref List<u8> b, int k) {
    let flat = [144, 102, 144, 15, 31, 0, 15, 31, 64, 0, 15, 31, 68, 0, 0, 102, 15, 31, 68, 0, 0, 15, 31, 128, 0, 0, 0, 0, 15, 31, 132, 0, 0, 0, 0, 0, 102, 15, 31, 132, 0, 0, 0, 0, 0];
    let start = k * (k - 1) / 2;
    var i = 0;
    while i < k {
        ref b.push(u8(flat[start + i]));
        i += 1;
    }
}
