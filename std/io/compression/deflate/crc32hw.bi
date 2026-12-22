// CRC-32 by carry-less multiplication (PCLMULQDQ on x86-64, PMULL on
// arm64), where the CPU has it (crc32FoldDetect, crc32hw_amd64.bi,
// crc32hw_linux_arm64.bi, ...): four 128-bit accumulators fold 64 bytes
// a step, are folded into one, which takes the 16-byte blocks left, and a
// Barrett reduction makes the 32-bit CRC, as in Intel's "Fast CRC
// Computation for Generic Polynomials Using PCLMULQDQ" and Linux's
// crc32-pclmul (the same constants: x^n mod P bit-reflected, the
// reflected polynomial and its Barrett quotient). Only the low-by-low and
// high-by-high products are used, which both instruction sets have.

// runs shorter than this go by the tables
const CRC_FOLD_MIN = 64;

// crcFoldOn reports whether CRC-32 folds with carry-less multiplication:
// asked of the CPU once, kept in a static word (0 not asked, 1 no, 2 yes).
fn crcFoldOn() : bool unsafe {
    if core.smallMemory() { return false; } // known here, crc32Fold is left out
    let cell = mem.cast<int>(core.static<[1]int>("deflate.crc.fold"));
    var w = core.atomicLoad(cell);
    if w == 0 {
        w = if crc32FoldDetect() { 2 } else { 1 };
        core.atomicStore(cell, w);
    }
    w == 2
}

// useCrcFold turns CRC-32's carry-less multiplication on, where the CPU
// has it, or off (the tables): for tests and benchmarks of both. It
// returns whether it is on.
fn useCrcFold(bool on) : bool unsafe {
    let cell = mem.cast<int>(core.static<[1]int>("deflate.crc.fold"));
    core.atomicStore(cell, if on && crc32FoldDetect() { 2 } else { 1 });
    core.atomicLoad(cell) == 2
}

// crcFold4 is one fold of x by 128 bits more of input: x.lo * k.lo ^
// x.hi * k.hi.
@inline
fn crcFold4(u32x4 x, u32x4 k) : u32x4 { core.simdClmulLo(x, k).xor(core.simdClmulHi(x, k)) }

// crc32Fold continues CRC-32 crc over the n bytes at p, n a multiple of
// 16 and at least 64.
@noinline
fn crc32Fold(u32 crc, *u8 p, int n) : u32 unsafe {
    // x^(4*128+32) and x^(4*128-32) mod P, the 512-bit fold; x^(128+32)
    // and x^(128-32), the 128-bit fold; x^64 mod P; P and its quotient
    let k12 = u32x4.new(0x54442bd4, 1, 0xc6e41596, 1);
    let k34 = u32x4.new(0x751997d0, 1, 0xccaa009e, 0);
    let k4 = u32x4.new(0xccaa009e, 0, 0, 0);
    let k5 = u32x4.new(0x63cd6124, 1, 0, 0);
    let ku = u32x4.new(0xf7011641, 1, 0, 0);
    let kp = u32x4.new(0xdb710641, 1, 0, 0);
    let mask = u32x4.new(0xffffffff, 0, 0, 0);
    var x0 = u32x4.load(p).xor(u32x4.new(~crc, 0, 0, 0));
    var x1 = u32x4.load(mem.offset(p, 16));
    var x2 = u32x4.load(mem.offset(p, 32));
    var x3 = u32x4.load(mem.offset(p, 48));
    var i = 64;
    while n - i >= 64 {
        let q = mem.offset(p, i);
        x0 = crcFold4(x0, k12).xor(u32x4.load(q));
        x1 = crcFold4(x1, k12).xor(u32x4.load(mem.offset(q, 16)));
        x2 = crcFold4(x2, k12).xor(u32x4.load(mem.offset(q, 32)));
        x3 = crcFold4(x3, k12).xor(u32x4.load(mem.offset(q, 48)));
        i += 64;
    }
    var v = crcFold4(x0, k34).xor(x1);
    v = crcFold4(v, k34).xor(x2);
    v = crcFold4(v, k34).xor(x3);
    while n - i >= 16 {
        v = crcFold4(v, k34).xor(u32x4.load(mem.offset(p, i)));
        i += 16;
    }
    // 128 bits to 64, to 32, then the Barrett reduction
    v = core.simdClmulLo(v, k4).xor(v.shrBytes(8));
    v = core.simdClmulLo(v.and(mask), k5).xor(v.shrBytes(4));
    let t = core.simdClmulLo(v.and(mask), ku).and(mask);
    v = v.xor(core.simdClmulLo(t, kp));
    ~v.y
}
