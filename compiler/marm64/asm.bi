// asm: the AArch64 code buffer, labels and symbol relocations (a port of
// compiler/arm64/asm.go). Instructions are appended with emit (taking a
// word from the encoders in insts.bi) or with the label and symbol
// helpers, which record fixups resolved by finish (labels) or by the
// linker (symbol relocations).

import marm64.arm64;
import marm64.insts;

// fixup kinds
const FIX_B26 = 0;   // B / BL
const FIX_B19 = 1;   // B.cond, CBZ, CBNZ
const FIX_ADR21 = 2; // ADR

struct Asm {
    List<u8> buf;
    List<int> labels;   // label -> offset, -1 while unbound
    List<int> fxPos;
    List<int> fxKind;
    List<int> fxLabel;
    List<int> dfPos;
    List<int> dfTarget;
    List<int> dfBase;
    List<arm64.Reloc> relocs;
    str err;
}

fn newAsm() : Asm {
    Asm {
        buf: List<u8>(), labels: List<int>(), fxPos: List<int>(), fxKind: List<int>(), fxLabel: List<int>(),
        dfPos: List<int>(), dfTarget: List<int>(), dfBase: List<int>(), relocs: List<arm64.Reloc>(), err: "",
    }
}

fn get32(view List<u8> b, int o) : int { int(b[o]) | (int(b[o + 1]) << 8) | (int(b[o + 2]) << 16) | (int(b[o + 3]) << 24) }

fn put32(ref List<u8> b, int o, int w) {
    b[o] = u8(w & 255);
    b[o + 1] = u8((w >> 8) & 255);
    b[o + 2] = u8((w >> 16) & 255);
    b[o + 3] = u8((w >> 24) & 255);
}

impl Asm {
    // len is the current code size in bytes.
    fn len(view self) : int { self.buf.len() }

    // emit appends one instruction word.
    fn emit(ref self, int w) {
        ref self.buf.push(u8(w & 255));
        ref self.buf.push(u8((w >> 8) & 255));
        ref self.buf.push(u8((w >> 16) & 255));
        ref self.buf.push(u8((w >> 24) & 255));
    }

    fn newLabel(ref self) : int {
        ref self.labels.push(-1);
        self.labels.len() - 1
    }

    fn bind(ref self, int l) {
        if self.labels[l] >= 0 {
            ref self.fail("arm64: label {l} bound twice");
            return;
        }
        self.labels[l] = self.buf.len();
    }

    fn labelOffset(view self, int l) : int { self.labels[l] }

    // align pads with NOPs to a multiple of n bytes (n a multiple of 4).
    fn align(ref self, int n) {
        while self.buf.len() % n != 0 { ref self.emit(insts.NOP); }
    }

    fn fail(ref self, str e) {
        if self.err == "" { self.err = e; }
    }

    fn fix(ref self, int kind, int l, int w) {
        ref self.fxPos.push(self.buf.len());
        ref self.fxKind.push(kind);
        ref self.fxLabel.push(l);
        ref self.emit(w);
    }

    fn bLabel(ref self, int l) { ref self.fix(FIX_B26, l, insts.b(0)); }
    fn blLabel(ref self, int l) { ref self.fix(FIX_B26, l, insts.bl(0)); }
    fn bcondLabel(ref self, int c, int l) { ref self.fix(FIX_B19, l, insts.bcond(c, 0)); }
    fn cbzLabel(ref self, int sz, int rt, int l) { ref self.fix(FIX_B19, l, insts.cbz(sz, rt, 0)); }
    fn cbnzLabel(ref self, int sz, int rt, int l) { ref self.fix(FIX_B19, l, insts.cbnz(sz, rt, 0)); }
    fn adrLabel(ref self, int rd, int l) { ref self.fix(FIX_ADR21, l, insts.adr(rd, 0)); }

    // labelDiff32 emits the 32-bit difference target - base (jump tables).
    fn labelDiff32(ref self, int target, int base) {
        ref self.dfPos.push(self.buf.len());
        ref self.dfTarget.push(target);
        ref self.dfBase.push(base);
        ref self.emit(0);
    }

    // reloc emits w with a relocation of the given kind against sym+addend.
    fn reloc(ref self, int w, int kind, str sym, int addend) {
        ref self.relocs.push(arm64.Reloc { off: self.buf.len(), kind: kind, sym: sym, addend: addend });
        ref self.emit(w);
    }

    // addrOf emits ADRP rd, sym; ADD rd, rd, :lo12:sym.
    fn addrOf(ref self, int rd, str sym, int addend) {
        ref self.reloc(insts.adrp(rd, 0), arm64.REL_ADR_PAGE, sym, addend);
        ref self.reloc(insts.addImm(insts.ADD, 8, rd, rd, 0), arm64.REL_ADD_LO12, sym, addend);
    }

    // loadGOT emits ADRP rd, :got:sym; LDR rd, [rd, :got_lo12:sym].
    fn loadGOT(ref self, int rd, str sym) {
        ref self.reloc(insts.adrp(rd, 0), arm64.REL_GOT_PAGE, sym, 0);
        ref self.reloc(insts.ldStImm(insts.LDRX, insts.num(rd), rd, 0), arm64.REL_GOT_LO12, sym, 0);
    }

    // loadSym emits ADRP base, sym; op t, [base, :lo12:sym+addend].
    fn loadSym(ref self, int op, int t, int base, str sym, int addend) {
        ref self.reloc(insts.adrp(base, 0), arm64.REL_ADR_PAGE, sym, addend);
        ref self.reloc(insts.ldStImm(op, t, base, 0), arm64.REL_LDST_LO12, sym, addend);
    }

    // finish resolves label references (setting err on failure).
    fn finish(ref self) {
        if self.err != "" { return; }
        var i = 0;
        while i < self.fxPos.len() {
            let pos = self.fxPos[i];
            let t = self.labels[self.fxLabel[i]];
            if t < 0 {
                self.err = "arm64: unbound label {self.fxLabel[i]}";
                return;
            }
            let off = t - pos;
            var w = get32(self.buf, pos);
            let k = self.fxKind[i];
            if k == FIX_B26 {
                if off < -134217728 || off >= 134217728 {
                    self.err = "arm64: branch out of range";
                    return;
                }
                w = w | ((off >> 2) & 67108863);
            } else if k == FIX_B19 {
                if off < -1048576 || off >= 1048576 {
                    self.err = "arm64: conditional branch out of range ({off} bytes)";
                    return;
                }
                w = w | (((off >> 2) & 524287) << 5);
            } else {
                if off < -1048576 || off >= 1048576 {
                    self.err = "arm64: adr out of range";
                    return;
                }
                w = w | ((off & 3) << 29) | (((off >> 2) & 524287) << 5);
            }
            put32(ref self.buf, pos, w);
            i += 1;
        }
        i = 0;
        while i < self.dfPos.len() {
            let t = self.labels[self.dfTarget[i]];
            let b = self.labels[self.dfBase[i]];
            if t < 0 || b < 0 {
                self.err = "arm64: unbound label in jump table";
                return;
            }
            put32(ref self.buf, self.dfPos[i], (t - b) & 0xffffffff);
            i += 1;
        }
    }
}
