package arm64

import (
	"bufio"
	"bytes"
	"flag"
	"fmt"
	"math"
	"math/rand"
	"os"
	"os/exec"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"testing"
)

// The encoders are checked against llvm-mc, the LLVM assembler: each case
// pairs an encoder call with the assembly text llvm-mc must encode to the
// same word. Without llvm-mc on PATH the test compares against
// testdata/llvm-mc.golden, which `go test -run Encodings -update` rewrites
// from llvm-mc.

var update = flag.Bool("update", false, "rewrite testdata/llvm-mc.golden from llvm-mc")

type encCase struct {
	asm  string
	word uint32
}

func encodingCases() []encCase {
	var cs []encCase
	add := func(asm string, w uint32) { cs = append(cs, encCase{asm, w}) }
	regs := []Reg{X0, X1, X7, X15, X16, X19, X28, X29, X30}
	for _, sz := range []int{4, 8} {
		n := func(r Reg) string { return r.Name(sz) }
		for i, rd := range regs {
			rn := regs[(i+3)%len(regs)]
			rm := regs[(i+5)%len(regs)]
			ra := regs[(i+7)%len(regs)]
			for _, op := range []struct {
				o    AddSubOp
				name string
			}{{ADD, "add"}, {ADDS, "adds"}, {SUB, "sub"}, {SUBS, "subs"}} {
				add(fmt.Sprintf("%s %s, %s, #%d", op.name, n(rd), n(rn), 123+i), AddImm(op.o, sz, rd, rn, int64(123+i)))
				add(fmt.Sprintf("%s %s, %s, #%d, lsl #12", op.name, n(rd), n(rn), 5+i), AddImm(op.o, sz, rd, rn, int64(5+i)<<12))
				add(fmt.Sprintf("%s %s, %s, %s", op.name, n(rd), n(rn), n(rm)), AddReg(op.o, sz, rd, rn, rm, LSL, 0))
				add(fmt.Sprintf("%s %s, %s, %s, asr #%d", op.name, n(rd), n(rn), n(rm), i+1), AddReg(op.o, sz, rd, rn, rm, ASR, uint(i+1)))
			}
			for _, op := range []struct {
				o    LogicOp
				name string
			}{{AND, "and"}, {BIC, "bic"}, {ORR, "orr"}, {ORN, "orn"}, {EOR, "eor"}, {EON, "eon"}, {ANDS, "ands"}, {BICS, "bics"}} {
				add(fmt.Sprintf("%s %s, %s, %s", op.name, n(rd), n(rn), n(rm)), LogicReg(op.o, sz, rd, rn, rm, LSL, 0))
				add(fmt.Sprintf("%s %s, %s, %s, lsr #%d", op.name, n(rd), n(rn), n(rm), i+2), LogicReg(op.o, sz, rd, rn, rm, LSR, uint(i+2)))
			}
			for _, op := range []struct {
				o    DP2Op
				name string
			}{{UDIV, "udiv"}, {SDIV, "sdiv"}, {LSLV, "lsl"}, {LSRV, "lsr"}, {ASRV, "asr"}, {RORV, "ror"}} {
				add(fmt.Sprintf("%s %s, %s, %s", op.name, n(rd), n(rn), n(rm)), DP2(op.o, sz, rd, rn, rm))
			}
			add(fmt.Sprintf("madd %s, %s, %s, %s", n(rd), n(rn), n(rm), n(ra)), Madd(sz, rd, rn, rm, ra))
			add(fmt.Sprintf("msub %s, %s, %s, %s", n(rd), n(rn), n(rm), n(ra)), Msub(sz, rd, rn, rm, ra))
			add(fmt.Sprintf("mul %s, %s, %s", n(rd), n(rn), n(rm)), Mul(sz, rd, rn, rm))
			add(fmt.Sprintf("mov %s, %s", n(rd), n(rm)), MovReg(sz, rd, rm))
			add(fmt.Sprintf("lsl %s, %s, #%d", n(rd), n(rn), i+1), LslImm(sz, rd, rn, uint(i+1)))
			add(fmt.Sprintf("lsr %s, %s, #%d", n(rd), n(rn), i+1), LsrImm(sz, rd, rn, uint(i+1)))
			add(fmt.Sprintf("asr %s, %s, #%d", n(rd), n(rn), i+1), AsrImm(sz, rd, rn, uint(i+1)))
			add(fmt.Sprintf("sxtb %s, %s", n(rd), rn.Name(4)), Sxt(sz, rd, rn, 1))
			add(fmt.Sprintf("sxth %s, %s", n(rd), rn.Name(4)), Sxt(sz, rd, rn, 2))
			add(fmt.Sprintf("sbfx %s, %s, #%d, #%d", n(rd), n(rn), i, 3), Sbfx(sz, rd, rn, uint(i), 3))
			add(fmt.Sprintf("ubfx %s, %s, #%d, #%d", n(rd), n(rn), i, 5), Ubfx(sz, rd, rn, uint(i), 5))
			for c := EQ; c <= LE; c++ {
				if (int(c)+i)%3 != 0 {
					continue
				}
				add(fmt.Sprintf("csel %s, %s, %s, %s", n(rd), n(rn), n(rm), c), CondSel(CSEL, sz, rd, rn, rm, c))
				add(fmt.Sprintf("csinc %s, %s, %s, %s", n(rd), n(rn), n(rm), c), CondSel(CSINC, sz, rd, rn, rm, c))
				add(fmt.Sprintf("csinv %s, %s, %s, %s", n(rd), n(rn), n(rm), c), CondSel(CSINV, sz, rd, rn, rm, c))
				add(fmt.Sprintf("csneg %s, %s, %s, %s", n(rd), n(rn), n(rm), c), CondSel(CSNEG, sz, rd, rn, rm, c))
				add(fmt.Sprintf("cset %s, %s", n(rd), c), Cset(sz, rd, c))
				add(fmt.Sprintf("csetm %s, %s", n(rd), c), Csetm(sz, rd, c))
			}
			add(fmt.Sprintf("cmp %s, #%d", n(rn), 4095-i), CmpImm(sz, rn, int64(4095-i)))
			add(fmt.Sprintf("cmn %s, #%d", n(rn), i), CmnImm(sz, rn, int64(i)))
			add(fmt.Sprintf("cmp %s, %s", n(rn), n(rm)), CmpReg(sz, rn, rm))
			add(fmt.Sprintf("tst %s, %s", n(rn), n(rm)), TstReg(sz, rn, rm))
			add(fmt.Sprintf("tst %s, #0x1", n(rn)), TstImm(sz, rn, 1))
			add(fmt.Sprintf("movz %s, #%d, lsl #16", n(rd), 0xbeef-i), MoveWide(MOVZ, sz, rd, uint16(0xbeef-i), 1))
			add(fmt.Sprintf("movk %s, #%d", n(rd), 0x1234+i), MoveWide(MOVK, sz, rd, uint16(0x1234+i), 0))
			add(fmt.Sprintf("movn %s, #%d", n(rd), 7+i), MoveWide(MOVN, sz, rd, uint16(7+i), 0))
			add(fmt.Sprintf("cbz %s, #%d", n(rd), 4*(i-4)), Cbz(sz, rd, int64(4*(i-4))))
			add(fmt.Sprintf("cbnz %s, #%d", n(rd), 4096*(i+1)), Cbnz(sz, rd, int64(4096*(i+1))))
		}
		add(fmt.Sprintf("add %s, %s, #16", SP.Name(sz), SP.Name(sz)), AddImm(ADD, sz, SP, SP, 16))
		add(fmt.Sprintf("sub %s, %s, #4, lsl #12", SP.Name(sz), SP.Name(sz)), AddImm(SUB, sz, SP, SP, 4<<12))
		add(fmt.Sprintf("add %s, %s, #8", X3.Name(sz), SP.Name(sz)), AddImm(ADD, sz, X3, SP, 8))
		add(fmt.Sprintf("add %s, %s, %s, uxtb #2", X3.Name(sz), X4.Name(sz), X5.Name(4)), AddExt(ADD, sz, X3, X4, X5, UXTB, 2))
		add(fmt.Sprintf("orr %s, %s, #0x%x", X9.Name(sz), ZR.Name(sz), 0xff), LogicImm(ORR, sz, X9, ZR, 0xff))
		add(fmt.Sprintf("and %s, %s, #0x%x", SP.Name(sz), X2.Name(sz), 0xfffffff0), LogicImm(AND, sz, SP, X2, 0xfffffff0))
	}
	add("sxtw x1, w2", Sxt(8, X1, X2, 4))
	add("uxtb w1, w2", Uxt(4, X1, X2, 1))
	add("uxth w1, w2", Uxt(4, X1, X2, 2))
	add("smulh x1, x2, x3", Smulh(X1, X2, X3))
	add("umulh x4, x5, x6", Umulh(X4, X5, X6))
	add("mov x29, sp", MovSP(FP, SP))
	add("mov sp, x29", MovSP(SP, FP))

	// loads and stores
	mops := []MemOp{STRB, LDRB, LDRSBX, LDRSBW, STRH, LDRH, LDRSHX, LDRSHW, STRW, LDRW, LDRSW, STRX, LDRX}
	treg := func(op MemOp, r Reg) string {
		if op == LDRSBX || op == LDRSHX || op == LDRSW || op.size == 3 {
			return r.Name(8)
		}
		return r.Name(4)
	}
	for i, op := range mops {
		rt := regs[i%len(regs)]
		rn := regs[(i+2)%len(regs)]
		rm := regs[(i+4)%len(regs)]
		off := int64(i*3) << op.Scale()
		add(fmt.Sprintf("%s %s, [%s, #%d]", op.name, treg(op, rt), rn, off), LdStImm(op, rt.Num(), rn, off))
		add(fmt.Sprintf("%s %s, [sp, #%d]", op.name, treg(op, rt), 4095<<op.Scale()), LdStImm(op, rt.Num(), SP, 4095<<op.Scale()))
		add(fmt.Sprintf("%s %s, [%s, #%d]", strings.Replace(strings.Replace(op.name, "ldr", "ldur", 1), "str", "stur", 1), treg(op, rt), rn, -3-i), LdStUnscaled(op, rt.Num(), rn, int64(-3-i)))
		add(fmt.Sprintf("%s %s, [%s, %s]", op.name, treg(op, rt), rn, rm), LdStReg(op, rt.Num(), rn, rm, UXTX, false))
		if op.Scale() > 0 {
			add(fmt.Sprintf("%s %s, [%s, %s, lsl #%d]", op.name, treg(op, rt), rn, rm, op.Scale()), LdStReg(op, rt.Num(), rn, rm, UXTX, true))
		}
		add(fmt.Sprintf("%s %s, [%s, %s, sxtw]", op.name, treg(op, rt), rn, rm.Name(4)), LdStReg(op, rt.Num(), rn, rm, SXTW, false))
	}
	for i, op := range []MemOp{STRS, LDRS, STRD, LDRD, STRQ, LDRQ} {
		v := VReg(3 + 5*i)
		sz := 1 << op.Scale()
		add(fmt.Sprintf("%s %s, [x%d, #%d]", op.name, v.Name(sz), i, 16*i), LdStImm(op, v.Num(), Reg(i), int64(16*i)))
		add(fmt.Sprintf("%s %s, [sp, #%d]", op.name, v.Name(sz), sz*100), LdStImm(op, v.Num(), SP, int64(sz*100)))
		u := strings.Replace(strings.Replace(op.name, "ldr", "ldur", 1), "str", "stur", 1)
		add(fmt.Sprintf("%s %s, [x%d, #-%d]", u, v.Name(sz), i, 9), LdStUnscaled(op, v.Num(), Reg(i), -9))
		add(fmt.Sprintf("%s %s, [x%d, x%d, lsl #%d]", op.name, v.Name(sz), i, i+1, op.Scale()), LdStReg(op, v.Num(), Reg(i), Reg(i+1), UXTX, true))
	}
	add("stp x29, x30, [sp, #-32]!", LdStPair(false, false, PairPre, FP.Num(), LR.Num(), SP, -32))
	add("ldp x29, x30, [sp], #32", LdStPair(true, false, PairPost, FP.Num(), LR.Num(), SP, 32))
	add("stp x19, x20, [sp, #16]", LdStPair(false, false, PairOffset, X19.Num(), X20.Num(), SP, 16))
	add("ldp x27, x28, [x29, #-504]", LdStPair(true, false, PairOffset, X27.Num(), X28.Num(), FP, -504))
	add("stp d8, d9, [sp, #48]", LdStPair(false, true, PairOffset, 8, 9, SP, 48))
	add("ldp d14, d15, [sp, #504]", LdStPair(true, true, PairOffset, 14, 15, SP, 504))
	add("stp d8, d9, [sp, #-16]!", LdStPair(false, true, PairPre, 8, 9, SP, -16))
	add("ldp d8, d9, [sp], #16", LdStPair(true, true, PairPost, 8, 9, SP, 16))
	for _, n := range []int{1, 2, 4, 8} {
		suf := map[int]string{1: "b", 2: "h", 4: "", 8: ""}[n]
		r := func(x Reg) string {
			if n == 8 {
				return x.Name(8)
			}
			return x.Name(4)
		}
		add(fmt.Sprintf("ldaxr%s %s, [x1]", suf, r(X3)), Ldaxr(n, X3, X1))
		add(fmt.Sprintf("stlxr%s w16, %s, [x2]", suf, r(X17)), Stlxr(n, X16, X17, X2))
		add(fmt.Sprintf("ldar%s %s, [sp]", suf, r(X5)), Ldar(n, X5, SP))
		add(fmt.Sprintf("stlr%s %s, [x9]", suf, r(X6)), Stlr(n, X6, X9))
		add(fmt.Sprintf("ldaddal%s %s, %s, [x4]", suf, r(X1), r(X2)), Ldaddal(n, X1, X2, X4))
		add(fmt.Sprintf("swpal%s %s, %s, [x4]", suf, r(X1), r(X2)), Swpal(n, X1, X2, X4))
		add(fmt.Sprintf("casal%s %s, %s, [x4]", suf, r(X1), r(X2)), Casal(n, X1, X2, X4))
	}
	add("dmb ish", DmbIsh)
	add("clrex", Clrex)
	add("nop", Nop)
	add("brk #0x1", Brk(1))
	add("ret", Ret(LR))
	add("br x16", Br(X16))
	add("blr x9", Blr(X9))
	add("b #-8", B(-8))
	add("b #134217724", B(1<<27-4))
	add("bl #4096", BL(4096))
	add("bl #-134217728", BL(-1<<27))
	for c := EQ; c <= LE; c++ {
		add(fmt.Sprintf("b.%s #%d", c, 4*int(c)-40), BCond(c, int64(4*int(c)-40)))
	}
	add("adr x3, #-1048576", Adr(X3, -1<<20))
	add("adr x4, #1048575", Adr(X4, 1<<20-1))
	add("adrp x16, #4096", Adrp(X16, 1))
	add("adrp x0, #-4294967296", Adrp(X0, -1<<20))

	// floating point
	for _, fsz := range []int{4, 8} {
		for i := 0; i < 4; i++ {
			d, n, m := VReg(i*7), VReg(i*5+1), VReg(31-i*3)
			v := func(x VReg) string { return x.Name(fsz) }
			for _, op := range []struct {
				o    FP1Op
				name string
			}{{FMOV, "fmov"}, {FABS, "fabs"}, {FNEG, "fneg"}, {FSQRT, "fsqrt"}} {
				add(fmt.Sprintf("%s %s, %s", op.name, v(d), v(n)), FP1(op.o, fsz, d, n))
			}
			for _, op := range []struct {
				o    FP2Op
				name string
			}{{FMUL, "fmul"}, {FDIV, "fdiv"}, {FADD, "fadd"}, {FSUB, "fsub"}, {FMAX, "fmax"}, {FMIN, "fmin"}, {FMAXNM, "fmaxnm"}, {FMINNM, "fminnm"}} {
				add(fmt.Sprintf("%s %s, %s, %s", op.name, v(d), v(n), v(m)), FP2(op.o, fsz, d, n, m))
			}
			add(fmt.Sprintf("fcmp %s, %s", v(n), v(m)), Fcmp(fsz, n, m))
			add(fmt.Sprintf("fcmp %s, #0.0", v(n)), FcmpZero(fsz, n))
			add(fmt.Sprintf("fcsel %s, %s, %s, %s", v(d), v(n), v(m), Cond(i*3)), Fcsel(fsz, d, n, m, Cond(i*3)))
			for _, sz := range []int{4, 8} {
				r := Reg(i * 6)
				add(fmt.Sprintf("scvtf %s, %s", v(d), r.Name(sz)), Scvtf(fsz, sz, d, r))
				add(fmt.Sprintf("ucvtf %s, %s", v(d), r.Name(sz)), Ucvtf(fsz, sz, d, r))
				add(fmt.Sprintf("fcvtzs %s, %s", r.Name(sz), v(n)), Fcvtzs(sz, fsz, r, n))
				add(fmt.Sprintf("fcvtzu %s, %s", r.Name(sz), v(n)), Fcvtzu(sz, fsz, r, n))
			}
			r := Reg(i*5 + 2)
			add(fmt.Sprintf("fmov %s, %s", r.Name(fsz), v(n)), FmovToGPR(fsz, r, n))
			add(fmt.Sprintf("fmov %s, %s", v(d), r.Name(fsz)), FmovFromGPR(fsz, d, r))
		}
		for _, f := range []float64{1, -1, 0.5, 2, 31, 0.125, -0.1875, 1.9375} {
			imm, ok := FPImm8(f)
			if !ok {
				panic(f)
			}
			add(fmt.Sprintf("fmov %s, #%s", VReg(5).Name(fsz), strconv.FormatFloat(f, 'f', -1, 64)), FmovImm(fsz, 5, imm))
		}
	}
	add("fcvt d1, s2", Fcvt(8, 4, 1, 2))
	add("fcvt s3, d4", Fcvt(4, 8, 3, 4))
	add("movi v7.2d, #0000000000000000", MoviZero(7))

	// logical immediates: a spread of encodable values at both sizes
	rng := rand.New(rand.NewSource(1))
	for i := 0; i < 120; i++ {
		sz := 4 << (i & 1)
		x := randomBitmask(rng, sz)
		op := []struct {
			o    LogicOp
			name string
		}{{AND, "and"}, {ORR, "orr"}, {EOR, "eor"}, {ANDS, "ands"}}[i%4]
		add(fmt.Sprintf("%s %s, %s, #0x%x", op.name, X3.Name(sz), X4.Name(sz), x), LogicImm(op.o, sz, X3, X4, x))
	}
	return cs
}

// randomBitmask makes an encodable logical immediate: a rotated run of
// ones in an element of 2..64 bits, replicated.
func randomBitmask(rng *rand.Rand, sz int) uint64 {
	for {
		esize := uint(2) << uint(rng.Intn(6))
		if sz == 4 && esize == 64 {
			continue
		}
		ones := uint(1 + rng.Intn(int(esize-1)))
		rot := uint(rng.Intn(int(esize)))
		var mask uint64 = ^uint64(0)
		if esize < 64 {
			mask = 1<<esize - 1
		}
		e := uint64(1)<<ones - 1
		e = (e>>rot | e<<(esize-rot)) & mask
		x := uint64(0)
		for i := uint(0); i < 64; i += esize {
			x |= e << i
		}
		if sz == 4 {
			x &= 0xffffffff
		}
		return x
	}
}

var encRE = regexp.MustCompile(`encoding: \[0x([0-9a-f]{2}),0x([0-9a-f]{2}),0x([0-9a-f]{2}),0x([0-9a-f]{2})\]`)

// llvmMC assembles the lines and returns one word per line.
func llvmMC(t *testing.T, lines []string) []uint32 {
	cmd := exec.Command("llvm-mc", "-triple=aarch64", "-mattr=+lse", "-show-encoding")
	cmd.Stdin = strings.NewReader(strings.Join(lines, "\n") + "\n")
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Run(); err != nil || errb.Len() > 0 {
		t.Fatalf("llvm-mc: %v\n%s", err, errb.String())
	}
	var words []uint32
	for _, m := range encRE.FindAllStringSubmatch(out.String(), -1) {
		var w uint32
		for i := 4; i >= 1; i-- {
			b, _ := strconv.ParseUint(m[i], 16, 8)
			w = w<<8 | uint32(b)
		}
		words = append(words, w)
	}
	if len(words) != len(lines) {
		t.Fatalf("llvm-mc returned %d encodings for %d lines", len(words), len(lines))
	}
	return words
}

const goldenPath = "testdata/llvm-mc.golden"

func readGolden(t *testing.T) map[string]uint32 {
	f, err := os.Open(goldenPath)
	if err != nil {
		t.Fatalf("no llvm-mc on PATH and %v", err)
	}
	defer f.Close()
	m := map[string]uint32{}
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := sc.Text()
		i := strings.IndexByte(line, ' ')
		if i < 0 || strings.HasPrefix(line, "#") {
			continue
		}
		w, err := strconv.ParseUint(line[:i], 16, 32)
		if err != nil {
			t.Fatalf("%s: %v", goldenPath, err)
		}
		m[line[i+1:]] = uint32(w)
	}
	return m
}

func TestEncodings(t *testing.T) {
	cs := encodingCases()
	lines := make([]string, len(cs))
	for i, c := range cs {
		lines[i] = c.asm
	}
	want := map[string]uint32{}
	if _, err := exec.LookPath("llvm-mc"); err == nil {
		words := llvmMC(t, lines)
		for i, l := range lines {
			want[l] = words[i]
		}
		if *update {
			var b strings.Builder
			b.WriteString("# llvm-mc -triple=aarch64 -mattr=+lse encodings of arm64_test.go's cases (go test -run Encodings -update)\n")
			keys := append([]string{}, lines...)
			sort.Strings(keys)
			for i, k := range keys {
				if i > 0 && keys[i-1] == k {
					continue
				}
				fmt.Fprintf(&b, "%08x %s\n", want[k], k)
			}
			if err := os.WriteFile(goldenPath, []byte(b.String()), 0o644); err != nil {
				t.Fatal(err)
			}
		}
	} else {
		t.Logf("llvm-mc not found; comparing with %s", goldenPath)
		want = readGolden(t)
	}
	bad := 0
	for _, c := range cs {
		w, ok := want[c.asm]
		if !ok {
			t.Errorf("%q: not in %s (run with llvm-mc and -update)", c.asm, goldenPath)
			continue
		}
		if w != c.word {
			bad++
			if bad <= 40 {
				t.Errorf("%-40s got %08x, llvm-mc %08x", c.asm, c.word, w)
			}
		}
	}
	t.Logf("%d encodings checked", len(cs))
}

// decodeBitmask is DecodeBitMasks from the Arm ARM (the wmask result).
func decodeBitmask(n, immr, imms uint32, sz int) (uint64, bool) {
	v := n<<6 | (^imms & 0x3f)
	if v == 0 {
		return 0, false
	}
	l := 31 - bitsLeadingZeros32(v)
	esize := uint(1) << l
	levels := uint32(esize - 1)
	s, r := imms&levels, immr&levels
	if s == levels {
		return 0, false
	}
	welem := uint64(1)<<(s+1) - 1
	if r > 0 {
		welem = (welem>>r | welem<<(esize-uint(r)))
	}
	if esize < 64 {
		welem &= 1<<esize - 1
	}
	var x uint64
	for i := uint(0); i < 64; i += esize {
		x |= welem << i
	}
	if sz == 4 {
		if esize == 64 {
			return 0, false
		}
		x &= 0xffffffff
	}
	return x, true
}

func bitsLeadingZeros32(v uint32) uint {
	n := uint(0)
	for i := 31; i >= 0 && v&(1<<uint(i)) == 0; i-- {
		n++
	}
	return n
}

// TestBitmaskRoundTrip enumerates every logical immediate encoding and
// checks that EncodeBitmask inverts DecodeBitMasks, and that it rejects
// random non-encodable values.
func TestBitmaskRoundTrip(t *testing.T) {
	valid := map[uint64]bool{}
	for _, sz := range []int{4, 8} {
		seen := map[uint64]bool{}
		for n := uint32(0); n < 2; n++ {
			for immr := uint32(0); immr < 64; immr++ {
				for imms := uint32(0); imms < 64; imms++ {
					x, ok := decodeBitmask(n, immr, imms, sz)
					if !ok || sz == 4 && (immr > 31 || n == 1) {
						continue
					}
					seen[x] = true
					if sz == 8 {
						valid[x] = true
					}
					n2, r2, s2, ok := EncodeBitmask(x, sz)
					if !ok {
						t.Fatalf("size %d: %#x (n=%d immr=%d imms=%d) not encoded", sz, x, n, immr, imms)
					}
					y, _ := decodeBitmask(n2, r2, s2, sz)
					if y != x {
						t.Fatalf("size %d: %#x encodes to n=%d immr=%d imms=%d which decodes to %#x", sz, x, n2, r2, s2, y)
					}
				}
			}
		}
		want := map[int]int{4: 1302, 8: 5334}[sz]
		if count := len(seen); count != want {
			t.Errorf("size %d: %d encodable values, want %d", sz, count, want)
		}
	}
	rng := rand.New(rand.NewSource(2))
	for i := 0; i < 100000; i++ {
		x := rng.Uint64() >> uint(rng.Intn(64))
		if _, _, _, ok := EncodeBitmask(x, 8); ok != valid[x] {
			t.Fatalf("%#x: encodable=%v, want %v", x, ok, valid[x])
		}
	}
}

// TestFPImm8 checks FPImm8 against the Arm ARM's VFPExpandImm.
func TestFPImm8(t *testing.T) {
	for imm := 0; imm < 256; imm++ {
		b6 := uint64(imm>>6) & 1
		exp := (b6^1)<<10 | (b6*0xff)<<2 | uint64(imm>>4)&3
		f := math.Float64frombits(uint64(imm>>7)<<63 | exp<<52 | uint64(imm&15)<<48)
		got, ok := FPImm8(f)
		if !ok || int(got) != imm {
			t.Errorf("%v: FPImm8 = %d, %v; want %d", f, got, ok, imm)
		}
	}
	for _, f := range []float64{0, 0.1, 33, 1.0 / 32, math.Inf(1), math.NaN()} {
		if _, ok := FPImm8(f); ok {
			t.Errorf("%v encoded", f)
		}
	}
}

// TestAsmLabelsAndRelocs checks branch fixups and symbol relocations.
func TestAsmLabelsAndRelocs(t *testing.T) {
	a := New()
	top := a.NewLabel()
	end := a.NewLabel()
	a.Bind(top)
	a.CbzLabel(8, X0, end)
	a.Emit(AddImm(SUB, 8, X0, X0, 1))
	a.BCondLabel(NE, top)
	a.BLabel(top)
	a.Bind(end)
	a.AddrOf(X1, "data", 8)
	a.LoadGOT(X16, "puts")
	a.Emit(Ret(LR))
	code, rel, err := a.Finish()
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"cbz x0, #16", "sub x0, x0, #1", "b.ne #-8", "b #-12", "adrp x1, #0", "add x1, x1, #0", "adrp x16, #0", "ldr x16, [x16]", "ret"}
	if _, err := exec.LookPath("llvm-mc"); err == nil {
		words := llvmMC(t, want)
		for i, w := range words {
			got := uint32(code[4*i]) | uint32(code[4*i+1])<<8 | uint32(code[4*i+2])<<16 | uint32(code[4*i+3])<<24
			if got != w {
				t.Errorf("%s: got %08x want %08x", want[i], got, w)
			}
		}
	}
	if len(rel) != 4 || rel[0].Kind != RelAdrPage || rel[1].Kind != RelAddLo12 || rel[2].Kind != RelGotPage || rel[3].Kind != RelGotLo12 {
		t.Fatalf("relocs %+v", rel)
	}
	// Apply: data at 0x12345678, code at 0x400000 + offset; GOT slot at 0x500010.
	base := int64(0x400000)
	if err := Apply(code, rel[0], base+int64(rel[0].Off), 0x12345678); err != nil {
		t.Fatal(err)
	}
	if err := Apply(code, rel[1], base+int64(rel[1].Off), 0x12345678); err != nil {
		t.Fatal(err)
	}
	if err := Apply(code, rel[2], base+int64(rel[2].Off), 0x500010); err != nil {
		t.Fatal(err)
	}
	if err := Apply(code, rel[3], base+int64(rel[3].Off), 0x500010); err != nil {
		t.Fatal(err)
	}
	word := func(i int) uint32 {
		return uint32(code[i]) | uint32(code[i+1])<<8 | uint32(code[i+2])<<16 | uint32(code[i+3])<<24
	}
	// adrp x1: pages = (0x12345680>>12) - (0x400010>>12) = 0x12345 - 0x400
	if w, e := word(rel[0].Off), Adrp(X1, 0x12345-0x400); w != e {
		t.Errorf("adrp: %08x want %08x", w, e)
	}
	if w, e := word(rel[1].Off), AddImm(ADD, 8, X1, X1, 0x680); w != e {
		t.Errorf("add lo12: %08x want %08x", w, e)
	}
	if w, e := word(rel[3].Off), LdStImm(LDRX, X16.Num(), X16, 0x10); w != e {
		t.Errorf("ldr got lo12: %08x want %08x", w, e)
	}
}
