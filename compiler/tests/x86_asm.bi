// x86_asm: compiler/x86/x86_test.go. The encoders are checked against GNU
// as (Intel syntax) where it assembles x86-64 code.

import minstall.osys;
import tests.t;
import tests.be_help as h;
import mx86.x86;
import mx86.asm;
import mx86.insts;
import std.io.fs;

// elfSection returns the bytes of the named section of an ELF64 object
// (Go's debug/elf Section(name).Data()); ok false if there is none.
fn elfSection(view List<u8> f, view str name, ref bool ok) : List<u8> {
    ok = false;
    var out = List<u8>();
    if f.len() < 64 || f[0] != u8(127) || f[1] != u8(69) || f[4] != u8(2) { return out; }
    let shoff = le(f, 40, 8);
    let shentsize = le(f, 58, 2);
    let shnum = le(f, 60, 2);
    let shstrndx = le(f, 62, 2);
    let strOff = le(f, shoff + shstrndx * shentsize + 24, 8);
    var i = 0;
    while i < shnum {
        let sh = shoff + i * shentsize;
        let nameOff = le(f, sh, 4);
        var p = strOff + nameOff;
        var sb = StrBuf.new();
        while f[p] != u8(0) {
            ref sb.writeByte(f[p]);
            p += 1;
        }
        if sb.str() == name {
            let off = le(f, sh + 24, 8);
            let size = le(f, sh + 32, 8);
            var k = 0;
            while k < size {
                ref out.push(f[off + k]);
                k += 1;
            }
            ok = true;
            return out;
        }
        i += 1;
    }
    out
}

// le reads an n-byte little-endian number.
fn le(view List<u8> b, int off, int n) : int {
    var x = 0;
    var i = n - 1;
    while i >= 0 {
        x = (x << 8) | int(b[off + i]);
        i -= 1;
    }
    x
}

// gnuAs assembles Intel-syntax source with GNU as and returns .text bytes;
// ok false (and the test failed) if it could not.
fn gnuAs(ref t.T tt, view str src, ref bool ok) : List<u8> {
    ok = false;
    let dir = h.tempDir(tt);
    let s = "{dir}/a.s";
    let o = "{dir}/a.o";
    h.writeFile(s, ".intel_syntax noprefix\n.text\n{src}\n");
    let r = h.runArgv(["as", "--64", "-o", o, s]);
    if !r.ok || r.code != 0 {
        ref tt.errorf("as failed for {h.quote(src)}: exit {r.code}\n{r.out}{r.err}");
        h.cleanup(dir);
        return List<u8>();
    }
    let f = fs.read(o).or(List<u8>());
    h.cleanup(dir);
    let data = elfSection(f, ".text", ref ok);
    if !ok { ref tt.errorf("{o}: no .text section"); }
    data
}

// hexBytes is Go's % x of b.
fn hexBytes(view List<u8> b) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < b.len() {
        if i > 0 { ref sb.write(" "); }
        let d = "0123456789abcdef";
        ref sb.writeByte(d.byteAt(int(b[i]) >> 4));
        ref sb.writeByte(d.byteAt(int(b[i]) & 15));
        i += 1;
    }
    sb.str()
}

fn bytesEq(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    var i = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    true
}

// Cases pairs each instruction's GNU syntax with our encoding of it.
struct Cases {
    List<str> gnu;
    List<List<u8>> code;
    List<str> err;
}

impl Cases {
    fn add(ref self, str gnu, ref asm.Asm a) {
        ref a.finish();
        ref self.gnu.push(gnu);
        ref self.code.push(a.buf);
        ref self.err.push(a.err);
    }
}

fn na() : asm.Asm { asm.newAsm() }

fn mm(int base, int disp) : x86.Operand { x86.M(x86.baseDisp(base, disp)) }

fn mms(int base, int idx, int sc, int disp) : x86.Operand { x86.M(x86.sib(base, idx, sc, disp)) }

fn cases() : Cases {
    var cs = Cases { gnu: List<str>(), code: List<List<u8>>(), err: List<str>() };
    var a = na();
    // ALU
    for op in [insts.ADD, insts.OR, insts.ADC, insts.SBB, insts.AND, insts.SUB, insts.XOR, insts.CMP] {
        let n = insts.aluName(op);
        a = na(); ref a.alu(op, 8, x86.R(x86.RAX), x86.R(x86.RBX)); ref cs.add("{n} rax, rbx", ref a);
        a = na(); ref a.alu(op, 8, x86.R(x86.R9), x86.R(x86.R12)); ref cs.add("{n} r9, r12", ref a);
        a = na(); ref a.alu(op, 4, x86.R(x86.RCX), x86.R(x86.RDX)); ref cs.add("{n} ecx, edx", ref a);
        a = na(); ref a.alu(op, 4, x86.R(x86.R10), x86.R(x86.RAX)); ref cs.add("{n} r10d, eax", ref a);
        a = na(); ref a.alu(op, 2, x86.R(x86.RCX), x86.R(x86.RDX)); ref cs.add("{n} cx, dx", ref a);
        a = na(); ref a.alu(op, 1, x86.R(x86.RSI), x86.R(x86.RDI)); ref cs.add("{n} sil, dil", ref a);
        a = na(); ref a.alu(op, 1, x86.R(x86.RAX), x86.R(x86.R11)); ref cs.add("{n} al, r11b", ref a);
        a = na(); ref a.alu(op, 8, x86.R(x86.RAX), x86.Imm(5)); ref cs.add("{n} rax, 5", ref a);
        a = na(); ref a.alu(op, 8, x86.R(x86.RAX), x86.Imm(74565)); ref cs.add("{n} rax, 0x12345", ref a);
        a = na(); ref a.alu(op, 8, x86.R(x86.R13), x86.Imm(-74565)); ref cs.add("{n} r13, -0x12345", ref a);
        a = na(); ref a.alu(op, 4, x86.R(x86.RAX), x86.Imm(74565)); ref cs.add("{n} eax, 0x12345", ref a);
        a = na(); ref a.alu(op, 2, x86.R(x86.RAX), x86.Imm(4660)); ref cs.add("{n} ax, 0x1234", ref a);
        a = na(); ref a.alu(op, 2, x86.R(x86.RBX), x86.Imm(4660)); ref cs.add("{n} bx, 0x1234", ref a);
        a = na(); ref a.alu(op, 1, x86.R(x86.RAX), x86.Imm(18)); ref cs.add("{n} al, 0x12", ref a);
        a = na(); ref a.alu(op, 1, x86.R(x86.RBP), x86.Imm(18)); ref cs.add("{n} bpl, 0x12", ref a);
        a = na(); ref a.alu(op, 8, mm(x86.RBX, 8), x86.R(x86.RAX)); ref cs.add("{n} QWORD PTR [rbx+8], rax", ref a);
        a = na(); ref a.alu(op, 8, x86.R(x86.RAX), mm(x86.RBX, 8)); ref cs.add("{n} rax, QWORD PTR [rbx+8]", ref a);
        a = na(); ref a.alu(op, 4, x86.R(x86.R8), mm(x86.RSP, 256)); ref cs.add("{n} r8d, DWORD PTR [rsp+0x100]", ref a);
        a = na(); ref a.alu(op, 4, mms(x86.R12, x86.RCX, 4, -8), x86.Imm(7)); ref cs.add("{n} DWORD PTR [r12+rcx*4-8], 7", ref a);
        a = na(); ref a.alu(op, 8, mm(x86.R13, 0), x86.Imm(4096)); ref cs.add("{n} QWORD PTR [r13], 0x1000", ref a);
        a = na(); ref a.alu(op, 1, mm(x86.RBP, 1), x86.Imm(3)); ref cs.add("{n} BYTE PTR [rbp+1], 3", ref a);
        a = na(); ref a.alu(op, 2, mms(x86.RAX, x86.R15, 2, 0), x86.Imm(300)); ref cs.add("{n} WORD PTR [rax+r15*2], 300", ref a);
    }
    // MOV
    a = na(); ref a.mov(8, x86.R(x86.RAX), x86.R(x86.RBX)); ref cs.add("mov rax, rbx", ref a);
    a = na(); ref a.mov(8, x86.R(x86.R15), x86.R(x86.RSP)); ref cs.add("mov r15, rsp", ref a);
    a = na(); ref a.mov(4, x86.R(x86.RAX), x86.R(x86.R9)); ref cs.add("mov eax, r9d", ref a);
    a = na(); ref a.mov(2, x86.R(x86.RSI), x86.R(x86.RDI)); ref cs.add("mov si, di", ref a);
    a = na(); ref a.mov(1, x86.R(x86.RSI), x86.R(x86.RDI)); ref cs.add("mov sil, dil", ref a);
    a = na(); ref a.mov(1, x86.R(x86.RAX), x86.R(x86.RBX)); ref cs.add("mov al, bl", ref a);
    a = na(); ref a.mov(8, x86.R(x86.RAX), x86.Imm(5)); ref cs.add("mov eax, 5", ref a);
    a = na(); ref a.mov(8, x86.R(x86.R10), x86.Imm(4294967295)); ref cs.add("mov r10d, 0xffffffff", ref a);
    a = na(); ref a.mov(8, x86.R(x86.RAX), x86.Imm(-1)); ref cs.add("mov rax, -1", ref a);
    a = na(); ref a.mov(8, x86.R(x86.R11), x86.Imm(-5)); ref cs.add("mov r11, -5", ref a);
    a = na(); ref a.mov(8, x86.R(x86.RCX), x86.Imm(78187493530)); ref cs.add("movabs rcx, 0x123456789a", ref a);
    a = na(); ref a.mov(8, x86.R(x86.R14), x86.Imm(-9223372036854775807 - 1)); ref cs.add("movabs r14, 0x8000000000000000", ref a);
    a = na(); ref a.mov(4, x86.R(x86.RCX), x86.Imm(-1)); ref cs.add("mov ecx, -1", ref a);
    a = na(); ref a.mov(2, x86.R(x86.RDX), x86.Imm(4660)); ref cs.add("mov dx, 0x1234", ref a);
    a = na(); ref a.mov(1, x86.R(x86.RDI), x86.Imm(7)); ref cs.add("mov dil, 7", ref a);
    a = na(); ref a.mov(1, x86.R(x86.R9), x86.Imm(7)); ref cs.add("mov r9b, 7", ref a);
    a = na(); ref a.mov(8, mm(x86.RSP, 0), x86.R(x86.RAX)); ref cs.add("mov QWORD PTR [rsp], rax", ref a);
    a = na(); ref a.mov(8, mm(x86.RBP, 0), x86.R(x86.RAX)); ref cs.add("mov QWORD PTR [rbp], rax", ref a);
    a = na(); ref a.mov(8, mm(x86.R13, 0), x86.R(x86.RAX)); ref cs.add("mov QWORD PTR [r13], rax", ref a);
    a = na(); ref a.mov(8, mm(x86.R12, 0), x86.R(x86.RAX)); ref cs.add("mov QWORD PTR [r12], rax", ref a);
    a = na(); ref a.mov(8, x86.R(x86.RAX), mms(x86.RDI, x86.RSI, 8, 16)); ref cs.add("mov rax, QWORD PTR [rdi+rsi*8+16]", ref a);
    a = na(); ref a.mov(8, x86.R(x86.RAX), mms(x86.R13, x86.R12, 1, 0)); ref cs.add("mov rax, QWORD PTR [r13+r12*1]", ref a);
    a = na(); ref a.mov(8, x86.R(x86.RAX), mms(x86.RBP, x86.R13, 1, 0)); ref cs.add("mov rax, QWORD PTR [rbp+r13*1]", ref a);
    a = na(); ref a.mov(4, x86.R(x86.RAX), mms(x86.NOREG, x86.RCX, 4, 16)); ref cs.add("mov eax, DWORD PTR [rcx*4+0x10]", ref a);
    a = na(); ref a.mov(1, mm(x86.RSI, 3), x86.R(x86.RDI)); ref cs.add("mov BYTE PTR [rsi+3], dil", ref a);
    a = na(); ref a.mov(2, mm(x86.RSI, 3), x86.R(x86.R8)); ref cs.add("mov WORD PTR [rsi+3], r8w", ref a);
    a = na(); ref a.mov(4, mm(x86.RSI, 4096), x86.Imm(4660)); ref cs.add("mov DWORD PTR [rsi+0x1000], 0x1234", ref a);
    a = na(); ref a.mov(8, mm(x86.RSI, -8), x86.Imm(-2)); ref cs.add("mov QWORD PTR [rsi-8], -2", ref a);
    a = na(); ref a.mov(2, mm(x86.RSI, 0), x86.Imm(9)); ref cs.add("mov WORD PTR [rsi], 9", ref a);
    a = na(); ref a.mov(1, mm(x86.R8, 0), x86.Imm(9)); ref cs.add("mov BYTE PTR [r8], 9", ref a);
    a = na(); ref a.mov(1, x86.R(x86.RCX), mm(x86.RAX, 0)); ref cs.add("mov cl, BYTE PTR [rax]", ref a);
    // movzx/movsx
    a = na(); ref a.movzx(4, x86.RAX, 1, x86.R(x86.RBX)); ref cs.add("movzx eax, bl", ref a);
    a = na(); ref a.movzx(4, x86.RAX, 1, x86.R(x86.RSI)); ref cs.add("movzx eax, sil", ref a);
    a = na(); ref a.movzx(4, x86.R9, 1, mm(x86.RDI, 0)); ref cs.add("movzx r9d, BYTE PTR [rdi]", ref a);
    a = na(); ref a.movzx(8, x86.RAX, 1, x86.R(x86.R10)); ref cs.add("movzx rax, r10b", ref a);
    a = na(); ref a.movzx(4, x86.RCX, 2, mm(x86.RDX, 2)); ref cs.add("movzx ecx, WORD PTR [rdx+2]", ref a);
    a = na(); ref a.movzx(4, x86.R12, 2, x86.R(x86.R13)); ref cs.add("movzx r12d, r13w", ref a);
    a = na(); ref a.movsx(4, x86.RAX, 1, x86.R(x86.RBX)); ref cs.add("movsx eax, bl", ref a);
    a = na(); ref a.movsx(8, x86.RAX, 1, x86.R(x86.RDI)); ref cs.add("movsx rax, dil", ref a);
    a = na(); ref a.movsx(8, x86.R8, 2, mm(x86.RDI, 0)); ref cs.add("movsx r8, WORD PTR [rdi]", ref a);
    a = na(); ref a.movsxd(x86.RAX, x86.R(x86.RCX)); ref cs.add("movsxd rax, ecx", ref a);
    a = na(); ref a.movsxd(x86.R15, mms(x86.R14, x86.RAX, 4, 0)); ref cs.add("movsxd r15, DWORD PTR [r14+rax*4]", ref a);
    // lea
    a = na(); ref a.lea(8, x86.RAX, x86.sib(x86.RBX, x86.RCX, 2, 5)); ref cs.add("lea rax, [rbx+rcx*2+5]", ref a);
    a = na(); ref a.lea(4, x86.R8, x86.sib(x86.R9, x86.R10, 8, 0)); ref cs.add("lea r8d, [r9+r10*8]", ref a);
    a = na(); ref a.lea(8, x86.RAX, x86.baseDisp(x86.RSP, 512)); ref cs.add("lea rax, [rsp+0x200]", ref a);
    a = na(); ref a.lea(8, x86.RDX, x86.sib(x86.NOREG, x86.RAX, 8, 0)); ref cs.add("lea rdx, [rax*8]", ref a);
    // test
    a = na(); ref a.test(8, x86.R(x86.RAX), x86.R(x86.RAX)); ref cs.add("test rax, rax", ref a);
    a = na(); ref a.test(4, x86.R(x86.R9), x86.R(x86.RCX)); ref cs.add("test r9d, ecx", ref a);
    a = na(); ref a.test(1, x86.R(x86.RDI), x86.R(x86.RDI)); ref cs.add("test dil, dil", ref a);
    a = na(); ref a.test(1, x86.R(x86.RAX), x86.Imm(1)); ref cs.add("test al, 1", ref a);
    a = na(); ref a.test(1, x86.R(x86.RCX), x86.Imm(1)); ref cs.add("test cl, 1", ref a);
    a = na(); ref a.test(4, x86.R(x86.RAX), x86.Imm(256)); ref cs.add("test eax, 0x100", ref a);
    a = na(); ref a.test(8, x86.R(x86.R10), x86.Imm(256)); ref cs.add("test r10, 0x100", ref a);
    a = na(); ref a.test(1, mm(x86.RDI, 0), x86.Imm(1)); ref cs.add("test BYTE PTR [rdi], 1", ref a);
    // imul / group 3
    a = na(); ref a.imul2(8, x86.RAX, x86.R(x86.RBX)); ref cs.add("imul rax, rbx", ref a);
    a = na(); ref a.imul2(4, x86.R9, mm(x86.RSP, 4)); ref cs.add("imul r9d, DWORD PTR [rsp+4]", ref a);
    a = na(); ref a.imul3(8, x86.RAX, x86.R(x86.RCX), 10); ref cs.add("imul rax, rcx, 10", ref a);
    a = na(); ref a.imul3(8, x86.R12, x86.R(x86.R13), 1000); ref cs.add("imul r12, r13, 1000", ref a);
    a = na(); ref a.imul3(4, x86.RAX, mm(x86.RDI, 0), -3); ref cs.add("imul eax, DWORD PTR [rdi], -3", ref a);
    let List<int> g3 = [insts.NOT, insts.NEG, insts.MUL, insts.IMUL, insts.DIV, insts.IDIV];
    let List<str> g3n = ["not", "neg", "mul", "imul", "div", "idiv"];
    var gi = 0;
    while gi < g3.len() {
        let gop = g3[gi];
        let gname = g3n[gi];
        gi += 1;
        a = na(); ref a.unary(gop, 8, x86.R(x86.RCX)); ref cs.add("{gname} rcx", ref a);
        a = na(); ref a.unary(gop, 4, x86.R(x86.R11)); ref cs.add("{gname} r11d", ref a);
        a = na(); ref a.unary(gop, 1, x86.R(x86.RSI)); ref cs.add("{gname} sil", ref a);
        a = na(); ref a.unary(gop, 8, mm(x86.RAX, 8)); ref cs.add("{gname} QWORD PTR [rax+8]", ref a);
    }
    a = na(); ref a.cqo(); ref cs.add("cqo", ref a);
    a = na(); ref a.cdq(); ref cs.add("cdq", ref a);
    // shifts
    let List<int> sh = [insts.SHL, insts.SHR, insts.SAR, insts.ROL, insts.ROR];
    let List<str> shn = ["shl", "shr", "sar", "rol", "ror"];
    var si = 0;
    while si < sh.len() {
        let sop = sh[si];
        let sname = shn[si];
        si += 1;
        a = na(); ref a.shiftImm(sop, 8, x86.R(x86.RAX), 1); ref cs.add("{sname} rax, 1", ref a);
        a = na(); ref a.shiftImm(sop, 8, x86.R(x86.RAX), 3); ref cs.add("{sname} rax, 3", ref a);
        a = na(); ref a.shiftImm(sop, 4, x86.R(x86.R9), 31); ref cs.add("{sname} r9d, 31", ref a);
        a = na(); ref a.shiftImm(sop, 1, x86.R(x86.RSI), 2); ref cs.add("{sname} sil, 2", ref a);
        a = na(); ref a.shiftCL(sop, 8, x86.R(x86.RDX)); ref cs.add("{sname} rdx, cl", ref a);
        a = na(); ref a.shiftCL(sop, 2, x86.R(x86.R15)); ref cs.add("{sname} r15w, cl", ref a);
        a = na(); ref a.shiftCL(sop, 4, mm(x86.RBX, 0)); ref cs.add("{sname} DWORD PTR [rbx], cl", ref a);
    }
    // setcc / cmov / jumps
    for c in 0..16 {
        let cn = x86.condString(c);
        a = na(); ref a.setcc(c, x86.R(x86.RAX)); ref cs.add("set{cn} al", ref a);
        a = na(); ref a.setcc(c, x86.R(x86.RSI)); ref cs.add("set{cn} sil", ref a);
        a = na(); ref a.setcc(c, x86.R(x86.R10)); ref cs.add("set{cn} r10b", ref a);
        a = na(); ref a.cmov(c, 8, x86.RAX, x86.R(x86.RBX)); ref cs.add("cmov{cn} rax, rbx", ref a);
        a = na(); ref a.cmov(c, 4, x86.R8, mm(x86.RSP, 8)); ref cs.add("cmov{cn} r8d, DWORD PTR [rsp+8]", ref a);
    }
    a = na(); ref a.callInd(x86.R(x86.RAX)); ref cs.add("call rax", ref a);
    a = na(); ref a.callInd(x86.R(x86.R11)); ref cs.add("call r11", ref a);
    a = na(); ref a.callInd(mm(x86.RBX, 16)); ref cs.add("call QWORD PTR [rbx+16]", ref a);
    a = na(); ref a.jmpInd(x86.R(x86.RCX)); ref cs.add("jmp rcx", ref a);
    a = na(); ref a.jmpInd(x86.R(x86.R9)); ref cs.add("jmp r9", ref a);
    a = na(); ref a.ret(); ref cs.add("ret", ref a);
    a = na(); ref a.push(x86.RBX); ref cs.add("push rbx", ref a);
    a = na(); ref a.push(x86.R12); ref cs.add("push r12", ref a);
    a = na(); ref a.pop(x86.RBP); ref cs.add("pop rbp", ref a);
    a = na(); ref a.pop(x86.R15); ref cs.add("pop r15", ref a);
    a = na(); ref a.ud2(); ref cs.add("ud2", ref a);
    a = na(); ref a.hlt(); ref cs.add("hlt", ref a);
    a = na(); ref a.mfence(); ref cs.add("mfence", ref a);
    a = na(); ref a.repMovsb(); ref cs.add("rep movsb", ref a);
    a = na(); ref a.repStosb(); ref cs.add("rep stosb", ref a);
    a = na(); ref a.nop(1); ref cs.add("nop", ref a);
    // atomics
    a = na(); ref a.xadd(true, 8, mm(x86.RDI, 0), x86.RAX); ref cs.add("lock xadd QWORD PTR [rdi], rax", ref a);
    a = na(); ref a.xadd(true, 4, mm(x86.R8, 4), x86.R9); ref cs.add("lock xadd DWORD PTR [r8+4], r9d", ref a);
    a = na(); ref a.xadd(true, 1, mm(x86.RDI, 0), x86.RSI); ref cs.add("lock xadd BYTE PTR [rdi], sil", ref a);
    a = na(); ref a.xadd(true, 2, mm(x86.RDI, 0), x86.RSI); ref cs.add("lock xadd WORD PTR [rdi], si", ref a);
    a = na(); ref a.xchg(8, mm(x86.RDI, 0), x86.RAX); ref cs.add("xchg QWORD PTR [rdi], rax", ref a);
    a = na(); ref a.xchg(1, mm(x86.R12, 0), x86.R13); ref cs.add("xchg BYTE PTR [r12], r13b", ref a);
    a = na(); ref a.cmpxchg(true, 8, mm(x86.RDI, 0), x86.RSI); ref cs.add("lock cmpxchg QWORD PTR [rdi], rsi", ref a);
    a = na(); ref a.cmpxchg(true, 4, mm(x86.RDI, 8), x86.R10); ref cs.add("lock cmpxchg DWORD PTR [rdi+8], r10d", ref a);
    a = na(); ref a.cmpxchg(true, 1, mm(x86.RDI, 0), x86.RDX); ref cs.add("lock cmpxchg BYTE PTR [rdi], dl", ref a);
    // SSE
    let List<int> sses = [insts.ADDSS, insts.ADDSD, insts.MULSS, insts.MULSD, insts.SUBSS, insts.SUBSD, insts.MINSS, insts.MINSD, insts.DIVSS, insts.DIVSD, insts.MAXSS, insts.MAXSD,
        insts.SQRTSS, insts.SQRTSD, insts.ANDPS, insts.ANDPD, insts.ANDNPS, insts.ANDNPD, insts.ORPS, insts.ORPD, insts.XORPS, insts.XORPD, insts.UCOMISS, insts.UCOMISD, insts.CVTSS2SD, insts.CVTSD2SS, insts.MOVAPS, insts.PXOR];
    for op in sses {
        let sn = insts.sseName(op);
        a = na(); ref a.sse(op, x86.X0, x86.R(x86.X1)); ref cs.add("{sn} xmm0, xmm1", ref a);
        a = na(); ref a.sse(op, x86.X9, x86.R(x86.X15)); ref cs.add("{sn} xmm9, xmm15", ref a);
        a = na(); ref a.sse(op, x86.X3, mms(x86.RAX, x86.R9, 8, 8)); ref cs.add("{sn} xmm3, [rax+r9*8+8]", ref a);
    }
    a = na(); ref a.movss(x86.R(x86.X0), mm(x86.RDI, 0)); ref cs.add("movss xmm0, DWORD PTR [rdi]", ref a);
    a = na(); ref a.movss(mm(x86.RDI, 4), x86.R(x86.X10)); ref cs.add("movss DWORD PTR [rdi+4], xmm10", ref a);
    a = na(); ref a.movsd(x86.R(x86.X12), mm(x86.R12, 0)); ref cs.add("movsd xmm12, QWORD PTR [r12]", ref a);
    a = na(); ref a.movsd(mm(x86.RSP, 8), x86.R(x86.X1)); ref cs.add("movsd QWORD PTR [rsp+8], xmm1", ref a);
    a = na(); ref a.movups(x86.R(x86.X1), mm(x86.RSI, 0)); ref cs.add("movups xmm1, XMMWORD PTR [rsi]", ref a);
    a = na(); ref a.movups(mm(x86.RDI, 16), x86.R(x86.X8)); ref cs.add("movups XMMWORD PTR [rdi+16], xmm8", ref a);
    a = na(); ref a.movdToXMM(4, x86.X0, x86.R(x86.RAX)); ref cs.add("movd xmm0, eax", ref a);
    a = na(); ref a.movdToXMM(8, x86.X9, x86.R(x86.R10)); ref cs.add("movq xmm9, r10", ref a);
    a = na(); ref a.movdFromXMM(4, x86.R(x86.RAX), x86.X3); ref cs.add("movd eax, xmm3", ref a);
    a = na(); ref a.movdFromXMM(8, x86.R(x86.R11), x86.X12); ref cs.add("movq r11, xmm12", ref a);
    a = na(); ref a.cvtsi2s(true, 4, x86.X0, x86.R(x86.RAX)); ref cs.add("cvtsi2sd xmm0, eax", ref a);
    a = na(); ref a.cvtsi2s(true, 8, x86.X11, x86.R(x86.R9)); ref cs.add("cvtsi2sd xmm11, r9", ref a);
    a = na(); ref a.cvtsi2s(false, 8, x86.X1, x86.R(x86.RAX)); ref cs.add("cvtsi2ss xmm1, rax", ref a);
    a = na(); ref a.cvtsi2s(false, 4, x86.X1, mm(x86.RDI, 0)); ref cs.add("cvtsi2ss xmm1, DWORD PTR [rdi]", ref a);
    a = na(); ref a.cvtts2si(true, 8, x86.RAX, x86.R(x86.X0)); ref cs.add("cvttsd2si rax, xmm0", ref a);
    a = na(); ref a.cvtts2si(true, 4, x86.R8, x86.R(x86.X14)); ref cs.add("cvttsd2si r8d, xmm14", ref a);
    a = na(); ref a.cvtts2si(false, 8, x86.RCX, mm(x86.RSP, 0)); ref cs.add("cvttss2si rcx, DWORD PTR [rsp]", ref a);
    a = na(); ref a.cmps(true, insts.CMP_UNORD, x86.X0, x86.R(x86.X1)); ref cs.add("cmpsd xmm0, xmm1, 3", ref a);
    a = na(); ref a.cmps(false, insts.CMP_LT, x86.X10, x86.R(x86.X1)); ref cs.add("cmpss xmm10, xmm1, 1", ref a);
    // packed SSE (SIMD vectors)
    let List<int> packed = [insts.ADDPS, insts.ADDPD, insts.SUBPS, insts.SUBPD, insts.MULPS, insts.MULPD, insts.DIVPS, insts.DIVPD,
        insts.MINPS, insts.MINPD, insts.MAXPS, insts.MAXPD, insts.SQRTPS, insts.SQRTPD, insts.UNPCKLPS, insts.UNPCKLPD];
    for op in packed {
        let sn = insts.sseName(op);
        a = na(); ref a.sse(op, x86.X0, x86.R(x86.X1)); ref cs.add("{sn} xmm0, xmm1", ref a);
        a = na(); ref a.sse(op, x86.X9, x86.R(x86.X15)); ref cs.add("{sn} xmm9, xmm15", ref a);
        a = na(); ref a.sse(op, x86.X3, mms(x86.RAX, x86.R9, 8, 16)); ref cs.add("{sn} xmm3, [rax+r9*8+16]", ref a);
    }
    for op in [insts.MOVLHPS, insts.MOVHLPS] {
        let sn = insts.sseName(op);
        a = na(); ref a.sse(op, x86.X2, x86.R(x86.X7)); ref cs.add("{sn} xmm2, xmm7", ref a);
        a = na(); ref a.sse(op, x86.X12, x86.R(x86.X4)); ref cs.add("{sn} xmm12, xmm4", ref a);
    }
    for op in [insts.SHUFPS, insts.SHUFPD, insts.PSHUFD, insts.CMPPS, insts.CMPPD] {
        let sn = insts.sseName(op);
        a = na(); ref a.sseImm(op, x86.X0, x86.R(x86.X1), 0); ref cs.add("{sn} xmm0, xmm1, 0", ref a);
        a = na(); ref a.sseImm(op, x86.X5, x86.R(x86.X5), 85); ref cs.add("{sn} xmm5, xmm5, 0x55", ref a);
        a = na(); ref a.sseImm(op, x86.X10, x86.R(x86.X3), 238); ref cs.add("{sn} xmm10, xmm3, 0xee", ref a);
        a = na(); ref a.sseImm(op, x86.X1, mm(x86.R13, 32), 3); ref cs.add("{sn} xmm1, [r13+32], 3", ref a);
    }
    // packed 32-bit integers (I32X4)
    let List<int> ints = [insts.PADDD, insts.PSUBD, insts.PAND, insts.POR, insts.PXOR, insts.PUNPCKLDQ, insts.PUNPCKHDQ, insts.PUNPCKLQDQ,
        insts.PUNPCKHQDQ, insts.PSLLD, insts.PSRLD, insts.PSRAD, insts.PADDQ, insts.PSUBQ, insts.PMULUDQ, insts.PSLLQ, insts.PSRLQ];
    for op in ints {
        let sn = insts.sseName(op);
        a = na(); ref a.sse(op, x86.X0, x86.R(x86.X1)); ref cs.add("{sn} xmm0, xmm1", ref a);
        a = na(); ref a.sse(op, x86.X9, x86.R(x86.X15)); ref cs.add("{sn} xmm9, xmm15", ref a);
        a = na(); ref a.sse(op, x86.X3, mms(x86.RAX, x86.R9, 8, 16)); ref cs.add("{sn} xmm3, [rax+r9*8+16]", ref a);
    }
    for op in [insts.PSHUFLW, insts.PSHUFHW] {
        let sn = insts.sseName(op);
        a = na(); ref a.sseImm(op, x86.X0, x86.R(x86.X1), 177); ref cs.add("{sn} xmm0, xmm1, 0xb1", ref a);
        a = na(); ref a.sseImm(op, x86.X11, x86.R(x86.X11), 177); ref cs.add("{sn} xmm11, xmm11, 0xb1", ref a);
    }
    for op in [insts.PSLLD_I, insts.PSRLD_I, insts.PSRAD_I, insts.PSLLQ_I, insts.PSRLQ_I] {
        let sn = insts.sseName(op);
        a = na(); ref a.sseShift(op, x86.X0, 7); ref cs.add("{sn} xmm0, 7", ref a);
        a = na(); ref a.sseShift(op, x86.X12, 31); ref cs.add("{sn} xmm12, 31", ref a);
    }
    // the SHA extensions (no prefix, map 0F38) and palignr (66 0F3A ib),
    // the latter also as VEX in a function that uses AVX
    for op in [insts.SHA256RNDS2, insts.SHA256MSG1, insts.SHA256MSG2] {
        let sn = insts.sseName(op);
        let x0 = if op == insts.SHA256RNDS2 { ", xmm0" } else { "" };
        a = na(); ref a.sse(op, x86.X1, x86.R(x86.X2)); ref cs.add("{sn} xmm1, xmm2{x0}", ref a);
        a = na(); ref a.sse(op, x86.X9, x86.R(x86.X15)); ref cs.add("{sn} xmm9, xmm15{x0}", ref a);
        a = na(); ref a.sse(op, x86.X3, mms(x86.RAX, x86.R9, 8, 16)); ref cs.add("{sn} xmm3, [rax+r9*8+16]{x0}", ref a);
        a = na(); ref a.sse(op, x86.X12, mm(x86.RSP, 32)); ref cs.add("{sn} xmm12, [rsp+32]{x0}", ref a);
    }
    a = na(); ref a.sseImm(insts.PALIGNR, x86.X0, x86.R(x86.X1), 8); ref cs.add("palignr xmm0, xmm1, 8", ref a);
    a = na(); ref a.sseImm(insts.PALIGNR, x86.X10, x86.R(x86.X3), 4); ref cs.add("palignr xmm10, xmm3, 4", ref a);
    a = na(); ref a.sseImm(insts.PALIGNR, x86.X1, mm(x86.R13, 32), 12); ref cs.add("palignr xmm1, [r13+32], 12", ref a);
    a = na(); a.vexSse = true; ref a.sseImm(insts.PALIGNR, x86.X2, x86.R(x86.X9), 8); ref cs.add("vpalignr xmm2, xmm2, xmm9, 8", ref a);
    a = na(); ref a.sseImm(insts.PCLMULQDQ, x86.X0, x86.R(x86.X1), 0); ref cs.add("pclmulqdq xmm0, xmm1, 0", ref a);
    a = na(); ref a.sseImm(insts.PCLMULQDQ, x86.X11, x86.R(x86.X4), 17); ref cs.add("pclmulqdq xmm11, xmm4, 0x11", ref a);
    a = na(); ref a.sseImm(insts.PCLMULQDQ, x86.X3, mm(x86.RSP, 48), 16); ref cs.add("pclmulqdq xmm3, [rsp+48], 0x10", ref a);
    a = na(); a.vexSse = true; ref a.sseImm(insts.PCLMULQDQ, x86.X5, x86.R(x86.X13), 1); ref cs.add("vpclmulqdq xmm5, xmm5, xmm13, 1", ref a);
    a = na(); a.vexSse = true; ref a.sse(insts.SHA256MSG1, x86.X2, x86.R(x86.X9)); ref cs.add("sha256msg1 xmm2, xmm9", ref a);
    // AES-NI (66 0F38 DC, DD), also as VEX in a function that uses AVX
    for op in [insts.AESENC, insts.AESENCLAST] {
        let sn = insts.sseName(op);
        a = na(); ref a.sse(op, x86.X1, x86.R(x86.X2)); ref cs.add("{sn} xmm1, xmm2", ref a);
        a = na(); ref a.sse(op, x86.X9, x86.R(x86.X15)); ref cs.add("{sn} xmm9, xmm15", ref a);
        a = na(); ref a.sse(op, x86.X3, mms(x86.RAX, x86.R9, 8, 16)); ref cs.add("{sn} xmm3, [rax+r9*8+16]", ref a);
        a = na(); a.vexSse = true; ref a.sse(op, x86.X2, x86.R(x86.X9)); ref cs.add("v{sn} xmm2, xmm2, xmm9", ref a);
    }
    // AVX2's 64-bit lane ops (u64x4): two sources, and the shifts by an
    // imm8 or by an XMM register's count
    for op in [insts.VPADDQ, insts.VPSUBQ, insts.VPMULUDQ, insts.VPSLLQ, insts.VPSRLQ] {
        let vn = insts.vexName(op);
        let last = if op == insts.VPSLLQ || op == insts.VPSRLQ { "xmm" } else { "ymm" };
        a = na(); ref a.vex(op, 32, x86.X0, x86.X1, x86.R(x86.X2), 0); ref cs.add("{vn} ymm0, ymm1, {last}2", ref a);
        a = na(); ref a.vex(op, 32, x86.X9, x86.X10, x86.R(x86.X15), 0); ref cs.add("{vn} ymm9, ymm10, {last}15", ref a);
        if last == "ymm" {
            a = na(); ref a.vex(op, 32, x86.X3, x86.X12, mms(x86.RAX, x86.R9, 8, 32), 0); ref cs.add("{vn} ymm3, ymm12, [rax+r9*8+32]", ref a);
        }
    }
    for op in [insts.VPSLLQ_I, insts.VPSRLQ_I] {
        let vn = insts.vexName(op);
        a = na(); ref a.vex(op, 32, x86.X1, 0, x86.R(x86.X11), 26); ref cs.add("{vn} ymm1, ymm11, 26", ref a);
        a = na(); ref a.vex(op, 32, x86.X12, 0, x86.R(x86.X3), 63); ref cs.add("{vn} ymm12, ymm3, 63", ref a);
    }
    cs
}

// haveGNUAs: GNU as for x86-64 (the host's as targets its own CPU, and
// this program runs on x86-64).
fn haveGNUAs() : bool { h.lookPath("as") != "" && osys.hostArch() == "amd64" }

fn TestEncodingsAgainstGNUAs(ref t.T tt) {
    if !haveGNUAs() {
        ref tt.skip("GNU as for x86-64 not available (the host's as targets its own CPU)");
        return;
    }
    let cs = cases();
    // Assemble everything in one file and compare the encodings in order.
    var src = StrBuf.new();
    var i = 0;
    while i < cs.gnu.len() {
        if cs.err[i] != "" {
            ref tt.errorf("{cs.gnu[i]}: {cs.err[i]}");
            return;
        }
        ref src.write("{cs.gnu[i]}\n");
        i += 1;
    }
    var ok = false;
    let all = gnuAs(ref tt, src.str(), ref ok);
    if !ok { return; }
    var off = 0;
    i = 0;
    while i < cs.gnu.len() {
        let mine = cs.code[i];
        let n = mine.len();
        var same = off + n <= all.len();
        var k = 0;
        while same && k < n {
            if all[off + k] != mine[k] { same = false; }
            k += 1;
        }
        if !same {
            // find GNU's encoding of this instruction alone
            let want = gnuAs(ref tt, cs.gnu[i], ref ok);
            ref tt.errorf("{cs.gnu[i]}: got {hexBytes(mine)}, want {hexBytes(want)}");
            return;
        }
        off += n;
        i += 1;
    }
    if off != all.len() { ref tt.errorf("length mismatch: {off} vs {all.len()}"); }
}

// TestSIMDEncodings checks packed SSE encodings without GNU as.
fn TestSIMDEncodings(ref t.T tt) {
    var got = List<str>();
    var a = na(); ref a.sse(insts.ADDPS, x86.X0, x86.R(x86.X1)); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sse(insts.MULPD, x86.X9, x86.R(x86.X15)); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sseImm(insts.SHUFPS, x86.X5, x86.R(x86.X5), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sseImm(insts.PSHUFD, x86.X10, x86.R(x86.X3), 238); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sse(insts.MOVLHPS, x86.X2, x86.R(x86.X7)); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sse(insts.UNPCKLPS, x86.X0, x86.R(x86.X1)); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sseImm(insts.CMPPS, x86.X1, x86.R(x86.X2), 3); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sse(insts.SQRTPD, x86.X3, x86.R(x86.X4)); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sse(insts.PADDD, x86.X0, x86.R(x86.X1)); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sse(insts.PXOR, x86.X9, x86.R(x86.X15)); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sseShift(insts.PSLLD_I, x86.X12, 7); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sseShift(insts.PSRLD_I, x86.X3, 25); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sse(insts.PUNPCKLQDQ, x86.X2, x86.R(x86.X7)); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sseImm(insts.PSHUFLW, x86.X1, x86.R(x86.X2), 177); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sseImm(insts.PSHUFHW, x86.X1, x86.R(x86.X1), 177); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.sse(insts.PSRAD, x86.X5, x86.R(x86.X6)); ref a.finish(); ref got.push(hexBytes(a.buf));
    let List<str> want = ["0f 58 c1", "66 45 0f 59 cf", "0f c6 ed 00", "66 44 0f 70 d3 ee", "0f 16 d7", "0f 14 c1", "0f c2 ca 03", "66 0f 51 dc",
        "66 0f fe c1", "66 45 0f ef cf", "66 41 0f 72 f4 07", "66 0f 72 d3 19", "66 0f 6c d7", "f2 0f 70 ca b1", "f3 0f 70 c9 b1", "66 0f e2 ee"];
    var i = 0;
    while i < want.len() {
        if got[i] != want[i] { ref tt.errorf("case {i}: got {got[i]}, want {want[i]}"); }
        i += 1;
    }
}

// TestVEXEncodings: the AVX2 instructions of I32X8 code (insts.vex), as GNU
// as encodes them (vmovaps from a high register in the load form, where as
// picks the store form), vzeroupper, cpuid and xgetbv.
fn TestVEXEncodings(ref t.T tt) {
    var got = List<str>();
    let rsp64 = x86.M(x86.baseDisp(x86.RSP, 64));
    let idx = x86.M(x86.Mem { base: x86.RAX, index: x86.R12, scale: 4, disp: 8, sym: "", got: false, label: x86.NOLABEL });
    var a = na(); ref a.vex(insts.VPADDD, 32, x86.X0, x86.X1, x86.R(x86.X2), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPXOR, 32, x86.X9, x86.X10, x86.R(x86.X15), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPSLLD_I, 32, x86.X12, 0, x86.R(x86.X3), 7); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPSRLD_I, 32, x86.X1, 0, x86.R(x86.X11), 25); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPSHUFB, 32, x86.X2, x86.X3, rsp64, 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPERM2I128, 32, x86.X4, x86.X5, x86.R(x86.X6), 49); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPBROADCASTD, 32, x86.X7, 0, x86.R(x86.X8), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VMOVD, 16, x86.X9, 0, x86.R(x86.RAX), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VMOVDQU, 32, x86.X10, 0, idx, 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VMOVDQU_ST, 32, x86.X14, 0, x86.M(x86.baseDisp(x86.RSP, 32)), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VMOVAPS, 32, x86.X1, 0, x86.R(x86.X13), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPXOR, 16, x86.X3, x86.X3, x86.R(x86.X3), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPUNPCKLQDQ, 32, x86.X0, x86.X8, x86.R(x86.X9), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPSLLD, 32, x86.X2, x86.X3, x86.R(x86.X4), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPANDN, 32, x86.X1, x86.X2, x86.R(x86.X3), 0); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPSRAD_I, 32, x86.X5, 0, x86.R(x86.X5), 31); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vzeroupper(); ref a.cpuid(); ref a.xgetbv(); ref a.finish(); ref got.push(hexBytes(a.buf));
    // VEX_STORE: the register first, the r/m destination second
    a = na(); ref a.vex(insts.VPEXTRD, 16, x86.X3, 0, x86.R(x86.R9), 2); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPEXTRD, 16, x86.X12, 0, x86.R(x86.RAX), 1); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VEXTRACTI128, 32, x86.X14, 0, x86.R(x86.X1), 1); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VPINSRD, 16, x86.X2, x86.X2, x86.R(x86.R10), 3); ref a.finish(); ref got.push(hexBytes(a.buf));
    a = na(); ref a.vex(insts.VINSERTI128, 32, x86.X5, x86.X6, x86.R(x86.X9), 1); ref a.finish(); ref got.push(hexBytes(a.buf));
    let List<str> want = ["c5 f5 fe c2", "c4 41 2d ef cf", "c5 9d 72 f3 07", "c4 c1 75 72 d3 19", "c4 e2 65 00 54 24 40", "c4 e3 55 46 e6 31",
        "c4 c2 7d 58 f8", "c5 79 6e c8", "c4 21 7e 6f 54 a0 08", "c5 7e 7f 74 24 20", "c4 c1 7c 28 cd", "c5 e1 ef db", "c4 c1 3d 6c c1",
        "c5 e5 f2 d4", "c5 ed df cb", "c5 d5 72 e5 1f", "c5 f8 77 0f a2 0f 01 d0", "c4 c3 79 16 d9 02", "c4 63 79 16 e0 01",
        "c4 63 7d 39 f1 01", "c4 c3 69 22 d2 03", "c4 c3 4d 38 e9 01"];
    var i = 0;
    while i < want.len() {
        if got[i] != want[i] { ref tt.errorf("case {i}: got {got[i]}, want {want[i]}"); }
        i += 1;
    }
}

fn TestJumpRelaxation(ref t.T tt) {
    if !haveGNUAs() {
        ref tt.skip("GNU as for x86-64 not available (the host's as targets its own CPU)");
        return;
    }
    var a = asm.newAsm();
    let top = ref a.newLabel();
    let mid = ref a.newLabel();
    let end = ref a.newLabel();
    ref a.bind(top);
    ref a.jcc(x86.COND_E, end); // forward short
    ref a.jmp(mid); // forward long (over 200 bytes)
    ref a.nop(1);
    var i = 0;
    while i < 50 {
        ref a.alu(insts.ADD, 8, x86.R(x86.RAX), x86.Imm(74565)); // 6 bytes each
        i += 1;
    }
    ref a.bind(mid);
    ref a.jcc(x86.COND_NE, top); // backward long
    ref a.jmp(mid); // backward short (self)
    ref a.bind(end);
    ref a.ret();
    ref a.finish();
    if a.err != "" {
        ref tt.errorf(a.err);
        return;
    }
    var src = StrBuf.new();
    ref src.write("top:\nje endl\njmp mid\nnop\n");
    i = 0;
    while i < 50 {
        ref src.write("add rax, 0x12345\n");
        i += 1;
    }
    ref src.write("mid:\njne top\njmp mid\nendl:\nret\n");
    var ok = false;
    let want = gnuAs(ref tt, src.str(), ref ok);
    if !ok { return; }
    if !bytesEq(a.buf, want) { ref tt.errorf("relaxed code differs:\n got {hexBytes(a.buf)}\nwant {hexBytes(want)}"); }
}

fn TestRIPAndRelocs(ref t.T tt) {
    var a = asm.newAsm();
    let l = ref a.newLabel();
    ref a.lea(8, x86.RAX, x86.ripLabel(l, 0)); // 7 bytes, disp at 3
    ref a.mov(8, x86.R(x86.RCX), x86.M(x86.gotSym("puts"))); // 7 bytes, disp at 10
    ref a.alu(insts.CMP, 4, x86.M(x86.ripSym("data", 4)), x86.Imm(100)); // 83 3d disp32 ib -> 7 bytes; disp at 16
    ref a.jmp(l); // relaxes to 2 bytes
    ref a.nop(3);
    ref a.bind(l);
    ref a.labelDiff32(l, l);
    ref a.finish();
    if a.err != "" {
        ref tt.errorf(a.err);
        return;
    }
    let code = a.buf;
    if code.len() != 7 + 7 + 7 + 2 + 3 + 4 {
        ref tt.errorf("len {code.len()}");
        return;
    }
    let d = x86.toI32(le(code, 3, 4));
    if d != a.labelOffset(l) - 7 {
        ref tt.errorf("lea disp {d}, label at {a.labelOffset(l)}");
        return;
    }
    let rel = a.relocs;
    if rel.len() != 2 || rel[0].off != 10 || rel[0].kind != x86.REL_GOTPC32 || rel[0].addend != -4 ||
        rel[1].off != 16 || rel[1].kind != x86.REL_PC32 || rel[1].addend != 4 - 5 {
        var s = "";
        for r in rel { s = "{s} \{off {r.off} kind {r.kind} sym {r.sym} addend {r.addend}\}"; }
        ref tt.errorf("relocs{s}");
    }
}
