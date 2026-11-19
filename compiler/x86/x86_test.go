package x86

import (
	"bytes"
	"debug/elf"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
)

// gnuAs assembles Intel-syntax source with GNU as and returns .text bytes.
func gnuAs(t *testing.T, src string) []byte {
	t.Helper()
	dir := t.TempDir()
	s := filepath.Join(dir, "a.s")
	o := filepath.Join(dir, "a.o")
	if err := os.WriteFile(s, []byte(".intel_syntax noprefix\n.text\n"+src+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if out, err := exec.Command("as", "--64", "-o", o, s).CombinedOutput(); err != nil {
		t.Fatalf("as failed for %q: %v\n%s", src, err, out)
	}
	f, err := elf.Open(o)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	data, err := f.Section(".text").Data()
	if err != nil {
		t.Fatal(err)
	}
	return data
}

type asmCase struct {
	gnu string
	f   func(a *Asm)
}

func m(base Reg, disp int32) Operand { return M(BaseDisp(base, disp)) }
func ms(base, idx Reg, sc uint8, disp int32) Operand {
	return M(SIB(base, idx, sc, disp))
}

func cases() []asmCase {
	var cs []asmCase
	add := func(gnu string, f func(a *Asm)) { cs = append(cs, asmCase{gnu, f}) }

	// ALU
	alus := []ALUOp{ADD, OR, ADC, SBB, AND, SUB, XOR, CMP}
	for _, op := range alus {
		op := op
		n := op.String()
		add(n+" rax, rbx", func(a *Asm) { a.ALU(op, 8, R(RAX), R(RBX)) })
		add(n+" r9, r12", func(a *Asm) { a.ALU(op, 8, R(R9), R(R12)) })
		add(n+" ecx, edx", func(a *Asm) { a.ALU(op, 4, R(RCX), R(RDX)) })
		add(n+" r10d, eax", func(a *Asm) { a.ALU(op, 4, R(R10), R(RAX)) })
		add(n+" cx, dx", func(a *Asm) { a.ALU(op, 2, R(RCX), R(RDX)) })
		add(n+" sil, dil", func(a *Asm) { a.ALU(op, 1, R(RSI), R(RDI)) })
		add(n+" al, r11b", func(a *Asm) { a.ALU(op, 1, R(RAX), R(R11)) })
		add(n+" rax, 5", func(a *Asm) { a.ALU(op, 8, R(RAX), Imm(5)) })
		add(n+" rax, 0x12345", func(a *Asm) { a.ALU(op, 8, R(RAX), Imm(0x12345)) })
		add(n+" r13, -0x12345", func(a *Asm) { a.ALU(op, 8, R(R13), Imm(-0x12345)) })
		add(n+" eax, 0x12345", func(a *Asm) { a.ALU(op, 4, R(RAX), Imm(0x12345)) })
		add(n+" ax, 0x1234", func(a *Asm) { a.ALU(op, 2, R(RAX), Imm(0x1234)) })
		add(n+" bx, 0x1234", func(a *Asm) { a.ALU(op, 2, R(RBX), Imm(0x1234)) })
		add(n+" al, 0x12", func(a *Asm) { a.ALU(op, 1, R(RAX), Imm(0x12)) })
		add(n+" bpl, 0x12", func(a *Asm) { a.ALU(op, 1, R(RBP), Imm(0x12)) })
		add(n+" QWORD PTR [rbx+8], rax", func(a *Asm) { a.ALU(op, 8, m(RBX, 8), R(RAX)) })
		add(n+" rax, QWORD PTR [rbx+8]", func(a *Asm) { a.ALU(op, 8, R(RAX), m(RBX, 8)) })
		add(n+" r8d, DWORD PTR [rsp+0x100]", func(a *Asm) { a.ALU(op, 4, R(R8), m(RSP, 0x100)) })
		add(n+" DWORD PTR [r12+rcx*4-8], 7", func(a *Asm) { a.ALU(op, 4, ms(R12, RCX, 4, -8), Imm(7)) })
		add(n+" QWORD PTR [r13], 0x1000", func(a *Asm) { a.ALU(op, 8, m(R13, 0), Imm(0x1000)) })
		add(n+" BYTE PTR [rbp+1], 3", func(a *Asm) { a.ALU(op, 1, m(RBP, 1), Imm(3)) })
		add(n+" WORD PTR [rax+r15*2], 300", func(a *Asm) { a.ALU(op, 2, ms(RAX, R15, 2, 0), Imm(300)) })
	}
	// MOV
	add("mov rax, rbx", func(a *Asm) { a.Mov(8, R(RAX), R(RBX)) })
	add("mov r15, rsp", func(a *Asm) { a.Mov(8, R(R15), R(RSP)) })
	add("mov eax, r9d", func(a *Asm) { a.Mov(4, R(RAX), R(R9)) })
	add("mov si, di", func(a *Asm) { a.Mov(2, R(RSI), R(RDI)) })
	add("mov sil, dil", func(a *Asm) { a.Mov(1, R(RSI), R(RDI)) })
	add("mov al, bl", func(a *Asm) { a.Mov(1, R(RAX), R(RBX)) })
	add("mov eax, 5", func(a *Asm) { a.Mov(8, R(RAX), Imm(5)) })
	add("mov r10d, 0xffffffff", func(a *Asm) { a.Mov(8, R(R10), Imm(0xffffffff)) })
	add("mov rax, -1", func(a *Asm) { a.Mov(8, R(RAX), Imm(-1)) })
	add("mov r11, -5", func(a *Asm) { a.Mov(8, R(R11), Imm(-5)) })
	add("movabs rcx, 0x123456789a", func(a *Asm) { a.Mov(8, R(RCX), Imm(0x123456789a)) })
	add("movabs r14, 0x8000000000000000", func(a *Asm) { a.Mov(8, R(R14), Imm(-1<<63)) })
	add("mov ecx, -1", func(a *Asm) { a.Mov(4, R(RCX), Imm(-1)) })
	add("mov dx, 0x1234", func(a *Asm) { a.Mov(2, R(RDX), Imm(0x1234)) })
	add("mov dil, 7", func(a *Asm) { a.Mov(1, R(RDI), Imm(7)) })
	add("mov r9b, 7", func(a *Asm) { a.Mov(1, R(R9), Imm(7)) })
	add("mov QWORD PTR [rsp], rax", func(a *Asm) { a.Mov(8, m(RSP, 0), R(RAX)) })
	add("mov QWORD PTR [rbp], rax", func(a *Asm) { a.Mov(8, m(RBP, 0), R(RAX)) })
	add("mov QWORD PTR [r13], rax", func(a *Asm) { a.Mov(8, m(R13, 0), R(RAX)) })
	add("mov QWORD PTR [r12], rax", func(a *Asm) { a.Mov(8, m(R12, 0), R(RAX)) })
	add("mov rax, QWORD PTR [rdi+rsi*8+16]", func(a *Asm) { a.Mov(8, R(RAX), ms(RDI, RSI, 8, 16)) })
	add("mov rax, QWORD PTR [r13+r12*1]", func(a *Asm) { a.Mov(8, R(RAX), ms(R13, R12, 1, 0)) })
	add("mov rax, QWORD PTR [rbp+r13*1]", func(a *Asm) { a.Mov(8, R(RAX), ms(RBP, R13, 1, 0)) })
	add("mov eax, DWORD PTR [rcx*4+0x10]", func(a *Asm) { a.Mov(4, R(RAX), ms(NoReg, RCX, 4, 0x10)) })
	add("mov BYTE PTR [rsi+3], dil", func(a *Asm) { a.Mov(1, m(RSI, 3), R(RDI)) })
	add("mov WORD PTR [rsi+3], r8w", func(a *Asm) { a.Mov(2, m(RSI, 3), R(R8)) })
	add("mov DWORD PTR [rsi+0x1000], 0x1234", func(a *Asm) { a.Mov(4, m(RSI, 0x1000), Imm(0x1234)) })
	add("mov QWORD PTR [rsi-8], -2", func(a *Asm) { a.Mov(8, m(RSI, -8), Imm(-2)) })
	add("mov WORD PTR [rsi], 9", func(a *Asm) { a.Mov(2, m(RSI, 0), Imm(9)) })
	add("mov BYTE PTR [r8], 9", func(a *Asm) { a.Mov(1, m(R8, 0), Imm(9)) })
	add("mov cl, BYTE PTR [rax]", func(a *Asm) { a.Mov(1, R(RCX), m(RAX, 0)) })
	// movzx/movsx
	add("movzx eax, bl", func(a *Asm) { a.Movzx(4, RAX, 1, R(RBX)) })
	add("movzx eax, sil", func(a *Asm) { a.Movzx(4, RAX, 1, R(RSI)) })
	add("movzx r9d, BYTE PTR [rdi]", func(a *Asm) { a.Movzx(4, R9, 1, m(RDI, 0)) })
	add("movzx rax, r10b", func(a *Asm) { a.Movzx(8, RAX, 1, R(R10)) })
	add("movzx ecx, WORD PTR [rdx+2]", func(a *Asm) { a.Movzx(4, RCX, 2, m(RDX, 2)) })
	add("movzx r12d, r13w", func(a *Asm) { a.Movzx(4, R12, 2, R(R13)) })
	add("movsx eax, bl", func(a *Asm) { a.Movsx(4, RAX, 1, R(RBX)) })
	add("movsx rax, dil", func(a *Asm) { a.Movsx(8, RAX, 1, R(RDI)) })
	add("movsx r8, WORD PTR [rdi]", func(a *Asm) { a.Movsx(8, R8, 2, m(RDI, 0)) })
	add("movsxd rax, ecx", func(a *Asm) { a.Movsxd(RAX, R(RCX)) })
	add("movsxd r15, DWORD PTR [r14+rax*4]", func(a *Asm) { a.Movsxd(R15, ms(R14, RAX, 4, 0)) })
	// lea
	add("lea rax, [rbx+rcx*2+5]", func(a *Asm) { a.Lea(8, RAX, SIB(RBX, RCX, 2, 5)) })
	add("lea r8d, [r9+r10*8]", func(a *Asm) { a.Lea(4, R8, SIB(R9, R10, 8, 0)) })
	add("lea rax, [rsp+0x200]", func(a *Asm) { a.Lea(8, RAX, BaseDisp(RSP, 0x200)) })
	add("lea rdx, [rax*8]", func(a *Asm) { a.Lea(8, RDX, SIB(NoReg, RAX, 8, 0)) })
	// test
	add("test rax, rax", func(a *Asm) { a.Test(8, R(RAX), R(RAX)) })
	add("test r9d, ecx", func(a *Asm) { a.Test(4, R(R9), R(RCX)) })
	add("test dil, dil", func(a *Asm) { a.Test(1, R(RDI), R(RDI)) })
	add("test al, 1", func(a *Asm) { a.Test(1, R(RAX), Imm(1)) })
	add("test cl, 1", func(a *Asm) { a.Test(1, R(RCX), Imm(1)) })
	add("test eax, 0x100", func(a *Asm) { a.Test(4, R(RAX), Imm(0x100)) })
	add("test r10, 0x100", func(a *Asm) { a.Test(8, R(R10), Imm(0x100)) })
	add("test BYTE PTR [rdi], 1", func(a *Asm) { a.Test(1, m(RDI, 0), Imm(1)) })
	// imul / group 3
	add("imul rax, rbx", func(a *Asm) { a.Imul2(8, RAX, R(RBX)) })
	add("imul r9d, DWORD PTR [rsp+4]", func(a *Asm) { a.Imul2(4, R9, m(RSP, 4)) })
	add("imul rax, rcx, 10", func(a *Asm) { a.Imul3(8, RAX, R(RCX), 10) })
	add("imul r12, r13, 1000", func(a *Asm) { a.Imul3(8, R12, R(R13), 1000) })
	add("imul eax, DWORD PTR [rdi], -3", func(a *Asm) { a.Imul3(4, RAX, m(RDI, 0), -3) })
	for _, g := range []struct {
		op   Group3Op
		name string
	}{{NOT, "not"}, {NEG, "neg"}, {MUL, "mul"}, {IMUL, "imul"}, {DIV, "div"}, {IDIV, "idiv"}} {
		g := g
		add(g.name+" rcx", func(a *Asm) { a.Unary(g.op, 8, R(RCX)) })
		add(g.name+" r11d", func(a *Asm) { a.Unary(g.op, 4, R(R11)) })
		add(g.name+" sil", func(a *Asm) { a.Unary(g.op, 1, R(RSI)) })
		add(g.name+" QWORD PTR [rax+8]", func(a *Asm) { a.Unary(g.op, 8, m(RAX, 8)) })
	}
	add("cqo", func(a *Asm) { a.Cqo() })
	add("cdq", func(a *Asm) { a.Cdq() })
	// shifts
	for _, s := range []struct {
		op   ShiftOp
		name string
	}{{SHL, "shl"}, {SHR, "shr"}, {SAR, "sar"}, {ROL, "rol"}, {ROR, "ror"}} {
		s := s
		add(s.name+" rax, 1", func(a *Asm) { a.ShiftImm(s.op, 8, R(RAX), 1) })
		add(s.name+" rax, 3", func(a *Asm) { a.ShiftImm(s.op, 8, R(RAX), 3) })
		add(s.name+" r9d, 31", func(a *Asm) { a.ShiftImm(s.op, 4, R(R9), 31) })
		add(s.name+" sil, 2", func(a *Asm) { a.ShiftImm(s.op, 1, R(RSI), 2) })
		add(s.name+" rdx, cl", func(a *Asm) { a.ShiftCL(s.op, 8, R(RDX)) })
		add(s.name+" r15w, cl", func(a *Asm) { a.ShiftCL(s.op, 2, R(R15)) })
		add(s.name+" DWORD PTR [rbx], cl", func(a *Asm) { a.ShiftCL(s.op, 4, m(RBX, 0)) })
	}
	// setcc / cmov / jumps
	for c := Cond(0); c < 16; c++ {
		c := c
		add("set"+c.String()+" al", func(a *Asm) { a.Setcc(c, R(RAX)) })
		add("set"+c.String()+" sil", func(a *Asm) { a.Setcc(c, R(RSI)) })
		add("set"+c.String()+" r10b", func(a *Asm) { a.Setcc(c, R(R10)) })
		add("cmov"+c.String()+" rax, rbx", func(a *Asm) { a.Cmov(c, 8, RAX, R(RBX)) })
		add("cmov"+c.String()+" r8d, DWORD PTR [rsp+8]", func(a *Asm) { a.Cmov(c, 4, R8, m(RSP, 8)) })
	}
	add("call rax", func(a *Asm) { a.CallInd(R(RAX)) })
	add("call r11", func(a *Asm) { a.CallInd(R(R11)) })
	add("call QWORD PTR [rbx+16]", func(a *Asm) { a.CallInd(m(RBX, 16)) })
	add("jmp rcx", func(a *Asm) { a.JmpInd(R(RCX)) })
	add("jmp r9", func(a *Asm) { a.JmpInd(R(R9)) })
	add("ret", func(a *Asm) { a.Ret() })
	add("push rbx", func(a *Asm) { a.Push(RBX) })
	add("push r12", func(a *Asm) { a.Push(R12) })
	add("pop rbp", func(a *Asm) { a.Pop(RBP) })
	add("pop r15", func(a *Asm) { a.Pop(R15) })
	add("ud2", func(a *Asm) { a.Ud2() })
	add("hlt", func(a *Asm) { a.Hlt() })
	add("mfence", func(a *Asm) { a.Mfence() })
	add("rep movsb", func(a *Asm) { a.RepMovsb() })
	add("rep stosb", func(a *Asm) { a.RepStosb() })
	add("nop", func(a *Asm) { a.Nop(1) })
	// atomics
	add("lock xadd QWORD PTR [rdi], rax", func(a *Asm) { a.Xadd(true, 8, m(RDI, 0), RAX) })
	add("lock xadd DWORD PTR [r8+4], r9d", func(a *Asm) { a.Xadd(true, 4, m(R8, 4), R9) })
	add("lock xadd BYTE PTR [rdi], sil", func(a *Asm) { a.Xadd(true, 1, m(RDI, 0), RSI) })
	add("lock xadd WORD PTR [rdi], si", func(a *Asm) { a.Xadd(true, 2, m(RDI, 0), RSI) })
	add("xchg QWORD PTR [rdi], rax", func(a *Asm) { a.Xchg(8, m(RDI, 0), RAX) })
	add("xchg BYTE PTR [r12], r13b", func(a *Asm) { a.Xchg(1, m(R12, 0), R13) })
	add("lock cmpxchg QWORD PTR [rdi], rsi", func(a *Asm) { a.Cmpxchg(true, 8, m(RDI, 0), RSI) })
	add("lock cmpxchg DWORD PTR [rdi+8], r10d", func(a *Asm) { a.Cmpxchg(true, 4, m(RDI, 8), R10) })
	add("lock cmpxchg BYTE PTR [rdi], dl", func(a *Asm) { a.Cmpxchg(true, 1, m(RDI, 0), RDX) })
	// SSE
	sses := []SSEOp{ADDSS, ADDSD, MULSS, MULSD, SUBSS, SUBSD, MINSS, MINSD, DIVSS, DIVSD, MAXSS, MAXSD,
		SQRTSS, SQRTSD, ANDPS, ANDPD, ANDNPS, ANDNPD, ORPS, ORPD, XORPS, XORPD, UCOMISS, UCOMISD, CVTSS2SD, CVTSD2SS, MOVAPS, PXOR}
	for _, op := range sses {
		op := op
		add(op.Name+" xmm0, xmm1", func(a *Asm) { a.SSE(op, X0, R(X1)) })
		add(op.Name+" xmm9, xmm15", func(a *Asm) { a.SSE(op, X9, R(X15)) })
		add(op.Name+" xmm3, [rax+r9*8+8]", func(a *Asm) { a.SSE(op, X3, ms(RAX, R9, 8, 8)) })
	}
	add("movss xmm0, DWORD PTR [rdi]", func(a *Asm) { a.Movss(R(X0), m(RDI, 0)) })
	add("movss DWORD PTR [rdi+4], xmm10", func(a *Asm) { a.Movss(m(RDI, 4), R(X10)) })
	add("movsd xmm12, QWORD PTR [r12]", func(a *Asm) { a.Movsd(R(X12), m(R12, 0)) })
	add("movsd QWORD PTR [rsp+8], xmm1", func(a *Asm) { a.Movsd(m(RSP, 8), R(X1)) })
	add("movups xmm1, XMMWORD PTR [rsi]", func(a *Asm) { a.Movups(R(X1), m(RSI, 0)) })
	add("movups XMMWORD PTR [rdi+16], xmm8", func(a *Asm) { a.Movups(m(RDI, 16), R(X8)) })
	add("movd xmm0, eax", func(a *Asm) { a.MovdToXMM(4, X0, R(RAX)) })
	add("movq xmm9, r10", func(a *Asm) { a.MovdToXMM(8, X9, R(R10)) })
	add("movd eax, xmm3", func(a *Asm) { a.MovdFromXMM(4, R(RAX), X3) })
	add("movq r11, xmm12", func(a *Asm) { a.MovdFromXMM(8, R(R11), X12) })
	add("cvtsi2sd xmm0, eax", func(a *Asm) { a.Cvtsi2s(true, 4, X0, R(RAX)) })
	add("cvtsi2sd xmm11, r9", func(a *Asm) { a.Cvtsi2s(true, 8, X11, R(R9)) })
	add("cvtsi2ss xmm1, rax", func(a *Asm) { a.Cvtsi2s(false, 8, X1, R(RAX)) })
	add("cvtsi2ss xmm1, DWORD PTR [rdi]", func(a *Asm) { a.Cvtsi2s(false, 4, X1, m(RDI, 0)) })
	add("cvttsd2si rax, xmm0", func(a *Asm) { a.Cvtts2si(true, 8, RAX, R(X0)) })
	add("cvttsd2si r8d, xmm14", func(a *Asm) { a.Cvtts2si(true, 4, R8, R(X14)) })
	add("cvttss2si rcx, DWORD PTR [rsp]", func(a *Asm) { a.Cvtts2si(false, 8, RCX, m(RSP, 0)) })
	add("cmpsd xmm0, xmm1, 3", func(a *Asm) { a.Cmps(true, CmpUNORD, X0, R(X1)) })
	add("cmpss xmm10, xmm1, 1", func(a *Asm) { a.Cmps(false, CmpLT, X10, R(X1)) })
	return cs
}

func TestEncodingsAgainstGNUAs(t *testing.T) {
	if _, err := exec.LookPath("as"); err != nil || runtime.GOARCH != "amd64" {
		t.Skip("GNU as for x86-64 not available (the host's as targets its own CPU)")
	}
	cs := cases()
	// Assemble everything in one file with a unique separator after each
	// instruction (int3 is never part of our test instructions' encodings
	// in a way that could be confused because we compare lengths from our
	// own output).
	var src bytes.Buffer
	var mine [][]byte
	for _, c := range cs {
		a := New()
		c.f(a)
		code, _, err := a.Finish()
		if err != nil {
			t.Fatalf("%s: %v", c.gnu, err)
		}
		mine = append(mine, code)
		fmt.Fprintf(&src, "%s\n", c.gnu)
	}
	all := gnuAs(t, src.String())
	off := 0
	for i, c := range cs {
		n := len(mine[i])
		if off+n > len(all) || !bytes.Equal(all[off:off+n], mine[i]) {
			// find GNU's encoding of this instruction alone
			want := gnuAs(t, c.gnu)
			t.Fatalf("%s: got % x, want % x", c.gnu, mine[i], want)
		}
		off += n
	}
	if off != len(all) {
		t.Fatalf("length mismatch: %d vs %d", off, len(all))
	}
	t.Logf("%d instructions match GNU as", len(cs))
}

func TestJumpRelaxation(t *testing.T) {
	if _, err := exec.LookPath("as"); err != nil || runtime.GOARCH != "amd64" {
		t.Skip("GNU as for x86-64 not available (the host's as targets its own CPU)")
	}
	a := New()
	top := a.NewLabel()
	mid := a.NewLabel()
	end := a.NewLabel()
	a.Bind(top)
	a.Jcc(CondE, end) // forward short
	a.Jmp(mid)        // forward long (over 200 bytes)
	a.Nop(1)
	for i := 0; i < 50; i++ {
		a.ALU(ADD, 8, R(RAX), Imm(0x12345)) // 6 bytes each
	}
	a.Bind(mid)
	a.Jcc(CondNE, top) // backward long
	a.Jmp(mid)         // backward short (self)
	a.Bind(end)
	a.Ret()
	code, _, err := a.Finish()
	if err != nil {
		t.Fatal(err)
	}
	var src bytes.Buffer
	src.WriteString("top:\nje endl\njmp mid\nnop\n")
	for i := 0; i < 50; i++ {
		src.WriteString("add rax, 0x12345\n")
	}
	src.WriteString("mid:\njne top\njmp mid\nendl:\nret\n")
	want := gnuAs(t, src.String())
	if !bytes.Equal(code, want) {
		t.Fatalf("relaxed code differs:\n got % x\nwant % x", code, want)
	}
}

func TestRIPAndRelocs(t *testing.T) {
	a := New()
	l := a.NewLabel()
	a.Lea(8, RAX, RIPLabel(l, 0))                 // 7 bytes, disp at 3
	a.Mov(8, R(RCX), M(GOTSym("puts")))           // 7 bytes, disp at 10
	a.ALU(CMP, 4, M(RIPSym("data", 4)), Imm(100)) // 83 3d disp32 ib -> 7 bytes; disp at 16
	a.Jmp(l)                                      // relaxes to 2 bytes
	a.Nop(3)
	a.Bind(l)
	a.LabelDiff32(l, l)
	code, rel, err := a.Finish()
	if err != nil {
		t.Fatal(err)
	}
	if len(code) != 7+7+7+2+3+4 {
		t.Fatalf("len %d", len(code))
	}
	d := int32(uint32(code[3]) | uint32(code[4])<<8 | uint32(code[5])<<16 | uint32(code[6])<<24)
	if int(d) != a.LabelOffset(l)-7 {
		t.Fatalf("lea disp %d, label at %d", d, a.LabelOffset(l))
	}
	if len(rel) != 2 || rel[0].Off != 10 || rel[0].Kind != RelGOTPC32 || rel[0].Addend != -4 ||
		rel[1].Off != 16 || rel[1].Kind != RelPC32 || rel[1].Addend != 4-5 {
		t.Fatalf("relocs %+v", rel)
	}
}
