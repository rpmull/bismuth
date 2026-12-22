// mesp.rt: the hand-written part of the runtime: the first instructions
// after the bootloader, exception and window vectors, switching between
// tasks' stacks, and the few instructions Bismuth has no word for
// (std/core/sys_esp.bi declares them). Only what a program uses is linked.
//
// __bi_start (sys_esp.bi) is entered with the address of the memory map
// the linker writes, __bi_layout: words for the end of the stack, .bss,
// and the two parts of the heap.
//
// An exception or interrupt calls __bi_trap (sys_esp.bi) with its cause
// and the address of the saved registers: 36 words, x0..x31 with the pc in
// x0's place, on RV32; on Xtensa a0..a15, then pc, ps, sar, exccause,
// excvaddr, the other special registers a program uses, and the
// floating-point registers from word 32.

import mesp.ops as me;
import mesp.asm32;
import mesp.stub;
import mesp.chip;

const RV_START = "
    csrrci zero,0x300,8
    la sp,__bi_stack_top
    la t0,__bi_vectors
    ori t0,t0,1
    csrw 0x305,t0
    la t0,__bi_bss_start
    la t1,__bi_bss_end
clear:
    bgeu t0,t1,done
    sw zero,0(t0)
    addi t0,t0,4
    j clear
done:
    li ra,0
    la a0,__bi_layout
    call __bi_start
    li a0,0
    li a1,0
    call main
    call exit
stop:
    j stop
";

// mtvec's vectored mode: an exception goes to entry 0, interrupt n to
// entry n
fn rvVectors() : str {
    var b = StrBuf.new();
    for i in 0..32 { ref b.write("near __bi_trap_entry\n"); }
    b.str()
}

fn rvTrap() : str {
    var b = StrBuf.new();
    // an exception, which ends the program, has its registers at the top of
    // the main stack: the stack it used may be what ran out
    ref b.write("csrw 0x340,t0\ncsrr t0,0x342\nbgez t0,fatal\naddi sp,sp,-144\naddi t0,sp,144\nsw t0,8(sp)\nj save\n");
    ref b.write("fatal:\nla t0,__bi_stack_top\naddi t0,t0,-144\nsw sp,8(t0)\nmv sp,t0\nsave:\ncsrr t0,0x340\n");
    for i in 1..32 {
        if i != 2 { ref b.write("sw {rvReg(i)},{4 * i}(sp)\n"); }
    }
    ref b.write("csrr t0,0x341\nsw t0,0(sp)\ncsrr t0,0x343\nsw t0,128(sp)\n");
    ref b.write("csrr a0,0x342\nmv a1,sp\ncall __bi_trap\nlw t0,0(sp)\ncsrw 0x341,t0\n");
    for i in 1..32 {
        if i != 2 { ref b.write("lw {rvReg(i)},{4 * i}(sp)\n"); }
    }
    ref b.write("lw sp,8(sp)\nmret\n");
    b.str()
}

// setjmp and longjmp: the registers a call keeps, at a0
fn rvJmp(view str op, view str last) : str {
    let regs = ["ra", "sp", "s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11"];
    var b = StrBuf.new();
    for i in 0..14 { ref b.write("{op} {regs[i]},{4 * i}(a0)\n"); }
    ref b.write("{last}\nret\n");
    b.str()
}

// words while both ends are aligned alike, else bytes
const RV_MEMCPY = "
    mv t0,a0
    xor t1,a0,a1
    andi t1,t1,3
    bnez t1,bytes
head:
    andi t1,t0,3
    beqz t1,words
    beqz a2,done
    lbu t2,0(a1)
    sb t2,0(t0)
    addi a1,a1,1
    addi t0,t0,1
    addi a2,a2,-1
    j head
words:
    li t1,16
four:
    bltu a2,t1,rest
    lw a3,0(a1)
    lw a4,4(a1)
    lw a5,8(a1)
    lw a6,12(a1)
    sw a3,0(t0)
    sw a4,4(t0)
    sw a5,8(t0)
    sw a6,12(t0)
    addi a1,a1,16
    addi t0,t0,16
    addi a2,a2,-16
    j four
rest:
    li t1,4
one:
    bltu a2,t1,bytes
    lw a3,0(a1)
    sw a3,0(t0)
    addi a1,a1,4
    addi t0,t0,4
    addi a2,a2,-4
    j one
bytes:
    beqz a2,done
    lbu t2,0(a1)
    sb t2,0(t0)
    addi a1,a1,1
    addi t0,t0,1
    addi a2,a2,-1
    j bytes
done:
    ret
";

const RV_MEMSET = "
    mv t0,a0
    andi a1,a1,255
head:
    beqz a2,done
    andi t1,t0,3
    beqz t1,words
    sb a1,0(t0)
    addi t0,t0,1
    addi a2,a2,-1
    j head
words:
    slli t1,a1,8
    or a3,a1,t1
    slli t1,a3,16
    or a3,a3,t1
    li t1,16
four:
    bltu a2,t1,bytes
    sw a3,0(t0)
    sw a3,4(t0)
    sw a3,8(t0)
    sw a3,12(t0)
    addi t0,t0,16
    addi a2,a2,-16
    j four
bytes:
    beqz a2,done
    sb a1,0(t0)
    addi t0,t0,1
    addi a2,a2,-1
    j bytes
done:
    ret
";

fn rvReg(int i) : str {
    let names = ["zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2", "s0", "s1", "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11", "t3", "t4", "t5", "t6"];
    names[i]
}

// __bi_ctx_switch(u32* save, u32 to): keeps this stack's registers on it
// and its sp at save, and goes on from the stack at to
fn rvSwitch() : str {
    let regs = ["ra", "s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11"];
    var b = StrBuf.new();
    ref b.write("addi sp,sp,-64\n");
    for i in 0..13 { ref b.write("sw {regs[i]},{4 * i}(sp)\n"); }
    ref b.write("sw sp,0(a0)\nmv sp,a1\n");
    for i in 0..13 { ref b.write("lw {regs[i]},{4 * i}(sp)\n"); }
    ref b.write("addi sp,sp,64\nret\n");
    b.str()
}

// the PS a program runs with: windowed calls on, user mode, interrupts of
// level 1 off until the runtime asks for them
const XT_START = "
    rsil a2,15
    li a0,0
    li a2,0
    wsr.lcount a2
    wsr.intenable a2
    rsync
    rsr.windowbase a3
    ssl a3
    li a2,1
    sll a2,a2
    wsr.windowstart a2
    li a2,0x40023
    wsr.ps a2
    rsync
    li a2,1
    wsr.cpenable a2
    rsync
    la a2,__bi_vectors
    wsr.vecbase a2
    rsync
    la a1,__bi_stack_top
    # a frame for _start: where a call saves its caller's registers is read
    # from the word below it that has the caller's stack pointer
    mov a3,a1
    addi a1,a1,-32
    addi a2,a1,-16
    s32i a3,a2,4
    la a2,__bi_bss_start
    la a3,__bi_bss_end
    li a4,0
clear:
    bgeu a2,a3,done
    s32i a4,a2,0
    addi a2,a2,4
    j clear
done:
    la a2,__bi_layout
    mov a10,a2
    la a4,__bi_start
    callx8 a4
    li a10,0
    li a11,0
    la a4,main
    callx8 a4
    la a4,exit
    callx8 a4
stop:
    j stop
";

// The window vectors are the architecture's own (Xtensa ISA Reference
// Manual, 4.7.1.3): a call that needs registers of an older frame saves
// them on that frame's stack, a return into a saved frame loads them.
fn xtVectors(int naregs) : str {
    var b = StrBuf.new();
    ref b.write("
s32e a0,a5,-16
s32e a1,a5,-12
s32e a2,a5,-8
s32e a3,a5,-4
rfwo
.space 0x40
l32e a0,a5,-16
l32e a1,a5,-12
l32e a2,a5,-8
l32e a3,a5,-4
rfwu
.space 0x80
s32e a0,a9,-16
l32e a0,a1,-12
s32e a1,a9,-12
s32e a2,a9,-8
s32e a3,a9,-4
s32e a4,a0,-32
s32e a5,a0,-28
s32e a6,a0,-24
s32e a7,a0,-20
rfwo
.space 0xc0
l32e a0,a9,-16
l32e a1,a9,-12
l32e a2,a9,-8
l32e a7,a1,-12
l32e a3,a9,-4
l32e a4,a7,-32
l32e a5,a7,-28
l32e a6,a7,-24
l32e a7,a7,-20
rfwu
.space 0x100
s32e a0,a13,-16
l32e a0,a1,-12
s32e a1,a13,-12
s32e a2,a13,-8
s32e a3,a13,-4
s32e a4,a0,-48
s32e a5,a0,-44
s32e a6,a0,-40
s32e a7,a0,-36
s32e a8,a0,-32
s32e a9,a0,-28
s32e a10,a0,-24
s32e a11,a0,-20
rfwo
.space 0x140
l32e a0,a13,-16
l32e a1,a13,-12
l32e a2,a13,-8
l32e a11,a1,-12
l32e a3,a13,-4
l32e a4,a11,-48
l32e a5,a11,-44
l32e a6,a11,-40
l32e a7,a11,-36
l32e a8,a11,-32
l32e a9,a11,-28
l32e a10,a11,-24
l32e a11,a11,-20
rfwu
.space 0x180
rfi 2
.space 0x1c0
rfi 3
.space 0x200
rfi 4
.space 0x240
rfi 5
.space 0x280
rfi 6
.space 0x2c0
rfi 7
.space 0x300
wsr.excsave1 a0
j trap
.space 0x340
wsr.excsave1 a0
j trap
.space 0x3c0
double:
j double
.space 0x400
trap:
addmi a0,a1,-512
s32i a1,a0,4
");
    for i in 2..16 { ref b.write("s32i a{i},a0,{4 * i}\n"); }
    ref b.write("rsr.excsave1 a2\ns32i a2,a0,0\n");
    for i, r in xtSpecial() { ref b.write("rsr.{r} a2\ns32i a2,a0,{64 + 4 * i}\n"); }
    ref b.write("rur a2,232\ns32i a2,a0,112\nrur a2,233\ns32i a2,a0,116\n");
    for i in 0..16 { ref b.write("ssi f{i},a0,{128 + 4 * i}\n"); }
    // interrupts off, exceptions (the windows') on; the frames below go to
    // their own stacks while a1 is still the interrupted one's
    ref b.write("li a2,0x40023\nwsr.ps a2\nrsync\n");
    ref b.write(spill(naregs));
    ref b.write("
mov a1,a0
l32i a6,a1,76
mov a7,a1
la a2,__bi_trap
callx4 a2
li a2,0x40033
wsr.ps a2
rsync
mov a0,a1
");
    for i in 0..16 { ref b.write("lsi f{i},a0,{128 + 4 * i}\n"); }
    ref b.write("l32i a2,a0,112\nwur a2,232\nl32i a2,a0,116\nwur a2,233\n");
    for i, r in xtSpecial() {
        if r != "exccause" && r != "excvaddr" { ref b.write("l32i a2,a0,{64 + 4 * i}\nwsr.{r} a2\n"); }
    }
    ref b.write("rsync\n");
    for i in 1..16 { ref b.write("l32i a{i},a0,{4 * i}\n"); }
    ref b.write("l32i a0,a0,0\nrfe\n");
    b.str()
}

fn xtSpecial() : List<str> { ["epc1", "ps", "sar", "exccause", "excvaddr", "lbeg", "lend", "lcount", "br", "scompare1"] }

// spill pushes every older frame's registers out of the register file: a
// touch of each window's last registers overflows whoever has them
fn spill(int naregs) : str {
    if naregs == 32 { return "mov a12,a12\nrotw 3\nmov a12,a12\nrotw 3\nmov a4,a4\nrotw 2\n"; }
    "mov a12,a12\nrotw 3\nmov a12,a12\nrotw 3\nmov a12,a12\nrotw 3\nmov a12,a12\nrotw 3\nmov a12,a12\nrotw 4\n"
}

fn xtSwitch(int naregs) : str {
    "entry a1,48\ns32i a0,a1,0\nrsil a4,3\nrsync\n{spill(naregs)}s32i a1,a2,0\nmov a1,a3\nl32i a0,a1,0\nwsr.ps a4\nrsync\nretw\n"
}

// setjmp keeps what a return to its caller needs: every older frame goes
// to its stack, and the caller's registers are copied from there, since
// its next calls write over them: a0 to a3 below this frame, a4 to a7
// below the frame its own caller has. longjmp forgets every window but its
// own, puts them back and returns in setjmp's place.
fn xtSetjmp(int naregs) : str {
    // no interrupt while the windows turn: it would save registers by
    // another frame's stack pointer
    "entry a1,32
rsil a3,3
{spill(naregs)}wsr.ps a3
rsync
s32i a0,a2,0
addi a5,a1,-16
{copy4("a5", 0, "a2", 4)}addi a4,a1,32
addi a4,a4,-12
l32i a4,a4,0
addi a4,a4,-32
{copy4("a4", 0, "a2", 20)}s32i a4,a2,36
s32i a1,a2,40
li a2,0
retw
"
}

fn copy4(str from, int a, str to, int b) : str {
    var t = "";
    for i in 0..4 { t = "{t}l32i a6,{from},{a + 4 * i}\ns32i a6,{to},{b + 4 * i}\n"; }
    t
}

const XT_LONGJMP = "
    entry a1,32
    rsil a7,3
    rsr.windowbase a4
    ssl a4
    li a5,1
    sll a5,a5
    wsr.windowstart a5
    rsync
    l32i a1,a2,40
    addi a5,a1,-16
    l32i a6,a2,4
    s32i a6,a5,0
    l32i a6,a2,8
    s32i a6,a5,4
    l32i a6,a2,12
    s32i a6,a5,8
    l32i a6,a2,16
    s32i a6,a5,12
    l32i a5,a2,36
    l32i a6,a2,20
    s32i a6,a5,0
    l32i a6,a2,24
    s32i a6,a5,4
    l32i a6,a2,28
    s32i a6,a5,8
    l32i a6,a2,32
    s32i a6,a5,12
    l32i a0,a2,0
    mov a2,a3
    wsr.ps a7
    rsync
    retw
";

const XT_MEMCPY = "
    entry a1,32
    mov a5,a2
    or a6,a2,a3
    extui a6,a6,0,2
    bnez a6,bytes
    li a6,16
four:
    bltu a4,a6,rest
    l32i a7,a3,0
    s32i a7,a5,0
    l32i a7,a3,4
    s32i a7,a5,4
    l32i a7,a3,8
    s32i a7,a5,8
    l32i a7,a3,12
    s32i a7,a5,12
    addi a3,a3,16
    addi a5,a5,16
    addi a4,a4,-16
    j four
rest:
    li a6,4
one:
    bltu a4,a6,bytes
    l32i a7,a3,0
    s32i a7,a5,0
    addi a3,a3,4
    addi a5,a5,4
    addi a4,a4,-4
    j one
bytes:
    beqz a4,done
    l8ui a7,a3,0
    s8i a7,a5,0
    addi a3,a3,1
    addi a5,a5,1
    addi a4,a4,-1
    j bytes
done:
    retw
";

const XT_MEMMOVE = "
    entry a1,32
    bgeu a3,a2,up
    add a5,a3,a4
    bgeu a2,a5,up
    add a6,a2,a4
again:
    beq a5,a3,done
    addi a5,a5,-1
    addi a6,a6,-1
    l8ui a7,a5,0
    s8i a7,a6,0
    j again
up:
    mov a10,a2
    mov a11,a3
    mov a12,a4
    la a8,memcpy
    callx8 a8
done:
    retw
";

const XT_MEMSET = "
    entry a1,32
    mov a5,a2
    extui a3,a3,0,8
head:
    beqz a4,done
    extui a6,a5,0,2
    beqz a6,words
    s8i a3,a5,0
    addi a5,a5,1
    addi a4,a4,-1
    j head
words:
    slli a6,a3,8
    or a7,a3,a6
    slli a6,a7,16
    or a7,a7,a6
    li a6,16
four:
    bltu a4,a6,bytes
    s32i a7,a5,0
    s32i a7,a5,4
    s32i a7,a5,8
    s32i a7,a5,12
    addi a5,a5,16
    addi a4,a4,-16
    j four
bytes:
    beqz a4,done
    s8i a3,a5,0
    addi a5,a5,1
    addi a4,a4,-1
    j bytes
done:
    retw
";

// source is the text of the runtime function name, or "".
fn source(view str name, view chip.Chip c) : str {
    let flat = c.flat;
    if c.r32 == me.R32_RV {
        return match name {
            // a chip counts cycles once it is told to (mpcer, mpcmr)
            "_start" => flat ? RV_START : "li t0,1\ncsrw 0x7e0,t0\ncsrw 0x7e1,t0\n{RV_START}",
            "__bi_vectors" => rvVectors(),
            "__bi_trap_entry" => rvTrap(),
            "__bi_ctx_switch" => rvSwitch(),
            "__bi_ctx_entry" => "mv a0,s1\nli ra,0\njalr s0\nebreak\n",
            // interrupts off; what restore puts back
            "__bi_irq_save" => "csrrci a0,0x300,8\nandi a0,a0,8\nret\n",
            "__bi_irq_restore" => "csrs 0x300,a0\nret\n",
            "__bi_irq_enable" => "li a0,8\ncsrs 0x300,a0\nret\n",
            // the machine's own interrupt lines (mie)
            "__bi_irq_mask" => "csrw 0x304,a0\nret\n",
            "__bi_wait_irq" => "wfi\nret\n",
            "__bi_cas32" => if c.cas { "again:\nlr.w t0,a0\nbne t0,a1,no\nsc.w t1,a2,a0\nbnez t1,again\nli a0,1\nret\nno:\nli a0,0\nret\n" } else {
                "csrrci t0,0x300,8\nandi t0,t0,8\nlw t1,0(a0)\nbne t1,a1,no\nsw a2,0(a0)\ncsrs 0x300,t0\nli a0,1\nret\nno:\ncsrs 0x300,t0\nli a0,0\nret\n"
            },
            "__bi_cycles" => if flat { "csrr a0,0xb00\nret\n" } else { "csrr a0,0x7e2\nret\n" },
            // QEMU's own clock interrupt, for tests: after a0 of its ticks
            "__bi_timer_set" => if flat { "li t0,0x0200bff8\nlw t1,0(t0)\nadd a0,a0,t1\nli t0,0x02004000\nsw zero,4(t0)\nsw a0,0(t0)\nret\n" } else { "ret\n" },
            "__bi_fence_i" => "fence.i\nret\n",
            "__bi_simcall" => "ret\n",
            "__bi_setjmp" => rvJmp("sw", "li a0,0"),
            "__bi_longjmp" => rvJmp("lw", "mv a0,a1"),
            "memcpy" => RV_MEMCPY,
            "memmove" => "bgeu a1,a0,up\nadd t0,a1,a2\nbgeu a0,t0,up\nadd t1,a0,a2\nagain:\nbeq t0,a1,done\naddi t0,t0,-1\naddi t1,t1,-1\nlbu t2,0(t0)\nsb t2,0(t1)\nj again\ndone:\nret\nup:\ntail memcpy\n",
            "memset" => RV_MEMSET,
            _ => "",
        };
    }
    let na = if flat { 32 } else { 64 };
    match name {
        // QEMU's machine takes s32c1i only once atomctl says that the CPU
        // does it for memory without a cache
        "_start" => flat ? "li a2,0x15\nwsr.atomctl a2\n{XT_START}" : XT_START,
        "__bi_vectors" => xtVectors(na),
        "__bi_ctx_switch" => xtSwitch(na),
        "__bi_ctx_entry" => "mov a10,a3\ncallx8 a2\nbreak\n",
        "__bi_irq_save" => "entry a1,32\nrsil a2,3\nretw\n",
        "__bi_irq_restore" => "entry a1,32\nwsr.ps a2\nrsync\nretw\n",
        "__bi_irq_enable" => "entry a1,32\nrsil a2,0\nretw\n",
        "__bi_irq_mask" => "entry a1,32\nwsr.intenable a2\nrsync\nretw\n",
        "__bi_irq_pending" => "entry a1,32\nrsr.interrupt a2\nretw\n",
        "__bi_irq_clear" => "entry a1,32\nwsr.intclear a2\nrsync\nretw\n",
        "__bi_wait_irq" => "entry a1,32\nwaiti 0\nretw\n",
        "__bi_cas32" => "entry a1,32\nwsr.scompare1 a3\nmemw\ns32c1i a4,a2,0\nmemw\nli a2,1\nbeq a4,a3,yes\nli a2,0\nyes:\nretw\n",
        "__bi_cycles" => "entry a1,32\nrsr.ccount a2\nretw\n",
        // QEMU's own clock interrupt, for tests: after a2 cycles
        "__bi_timer_set" => "entry a1,32\nrsr.ccount a3\nadd a2,a2,a3\nwsr.ccompare0 a2\nrsync\nretw\n",
        "__bi_fence_i" => "entry a1,32\nmemw\nisync\nretw\n",
        "__bi_setjmp" => xtSetjmp(na),
        "__bi_longjmp" => XT_LONGJMP,
        "memcpy" => XT_MEMCPY,
        "memmove" => XT_MEMMOVE,
        "memset" => XT_MEMSET,
        // a2: the call, a3..a5 its arguments (QEMU's console and exit)
        "__bi_simcall" => "entry a1,32\nsimcall\nretw\n",
        _ => "",
    }
}

// code is the runtime function name for chip c, or null.
fn code(view str name, view chip.Chip c) : asm32.Code? {
    let s = source(name, c);
    if s == "" { return null; }
    var r = stub.assemble(c.r32, name, s);
    // what runs when the flash can't be read stays in internal memory
    if name != "_start" { r.section = "iram"; }
    r
}
