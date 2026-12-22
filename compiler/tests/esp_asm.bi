// esp_asm: the assembler of the ESP32 runtime's code (compiler/mesp) against
// the GNU assembler. GNU_XT and GNU_RV are the bytes that Espressif's
// xtensa-esp32-elf-as (--no-target-align) and riscv32-esp-elf-as (-march=rv32imac_zicsr_zifencei)
// make of the same lines (it writes lr.w here as lr.w.aqrl t0,(a0), and sc.w likewise).

import tests.t;
import mesp.ops as me;
import mesp.stub;

const XT = "entry a1,48|add a3,a4,a5|sub a3,a4,a5|and a2,a3,a4|or a2,a3,a4|xor a2,a3,a4|addx4 a11,a10,a11|src a2,a3,a4|movnez a2,a3,a4|moveqz a2,a3,a4|l32i a2,a3,64|l32i a2,a3,256|s32i a2,a1,12|s32i a12,a1,1020|s32c1i a4,a2,0|mov a2,a3|addi a2,a3,-100|addmi a2,a3,1024|slli a2,a3,5|slli a2,a3,31|srli a2,a3,9|srli a2,a3,20|extui a2,a3,4,8|extui a2,a3,28,2|ssl a3|ssr a3|sll a2,a4|srl a2,a4|neg a2,a4|callx0 a8|callx8 a8|jx a3|rotw 3|rsil a2,3|waiti 0|rur a2,232|wur a2,233|rfi 3|rfe|rfwo|rfwu|rsync|isync|esync|dsync|memw|wsr.ps a2|rsr.ccount a3|wsr.scompare1 a3|wsr.vecbase a2|wsr.intenable a2|rsr.exccause a3|retw|beq a2,a3,end|bltu a2,a3,end|bgeu a2,a3,end|bany a2,a3,end|beqz a2,end|bgez a2,end|end:|retw";

const GNU_XT = "3661005a345034c0402310402320402330b0baa04023814023934023832223102223402931c261ff42e2002d0322c39c22d304b023111023013029413024b5302474302c150013400003400024a1402091402060c00800e00800a00300308040206300007000802ee320e9f3103300003000003400003500102000002000202000302000c0200020e61330ea03300c1320e71320e41330e8031df037120d37320a37b2073782048c12d6f2ff1df0";

const RV = "addi sp,sp,-32|addi a0,a1,2047|xori a0,a1,-1|ori a0,a1,5|andi a0,a1,255|slli a0,a1,31|srli a0,a1,3|add a0,a1,a2|sub s1,s0,t0|xor a3,a4,a5|or a0,a0,a1|and a0,a0,a1|sll a0,a1,a2|srl a0,a1,a2|lb a0,3(a1)|lh a0,2(a1)|lw a0,4(a1)|lw a0,2044(a1)|lbu a0,-1(a1)|lhu a0,2(a1)|sw ra,28(sp)|sh a0,2(a1)|sb a0,-3(a1)|mv a0,a1|jr t0|jalr t0|csrr a0,0x7e2|csrw 0x305,a0|csrrw a0,0x340,a1|csrs 0x300,a0|csrc 0x300,a0|csrrci a0,0x300,8|csrrsi a0,0x300,8|lr.w t0,a0|sc.w t1,a2,a0|mret|wfi|ebreak|fence|fence.i|beq a2,a3,end|bltu a2,a3,end|bgeu a2,a3,end|beqz a2,end|bnez a2,end|bltz a2,end|end:|ret";

const GNU_RV = "01111385f57f13c5f5ff13e5550013f5f50f1395f50113d535003385c500b3045440b346f7004d8d6d8d3395c50033d5c5000385350003952500c84103a5c57f03c5f5ff03d5250006ce2391a500a38ea5fe2e85828282927325207e731055307395053473200530733005307375043073650430af2205162f23c51e730020307300501002900f00f00f0f100000630ad6006368d6006376d60001c619e2634206008280";

fn compare(ref t.T t, int r32, str lines, str want) {
    let c = stub.assemble(r32, "x", "{lines.replace("|", "\n")}\n");
    let got = "{c.buf:hex}";
    if got == want { return; }
    var i = 0;
    while i < got.len && i < want.len && got.byteAt(i) == want.byteAt(i) { i += 1; }
    ref t.errorf("bytes {got.len / 2}, the GNU assembler's {want.len / 2}; they differ at {i / 2}: {got.sub(i & ~1, min(got.len, (i & ~1) + 24))} for {want.sub(i & ~1, min(want.len, (i & ~1) + 24))}");
}

fn TestEspAsmXtensa(ref t.T t) { compare(ref t, me.R32_XT, XT, GNU_XT); }
fn TestEspAsmRiscv(ref t.T t) { compare(ref t, me.R32_RV, RV, GNU_RV); }
