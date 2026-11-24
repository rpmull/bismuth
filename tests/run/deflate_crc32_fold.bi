// CRC-32 by carry-less multiplication (PCLMULQDQ, PMULL) where the CPU
// has it, against the slicing-by-8 tables: known answers both ways, every
// length to 300 and some longer at every alignment 0..15 from several
// starting CRCs, and
// the carry-less multiplies themselves against a shift-and-xor product.

import std.io.compression.deflate;

fn crcOf(view List<u8> b) : u32 { deflate.crc32(b) }

fn knownAnswers(str label) {
    let a = crcOf("123456789".bytes()) == 0xcbf43926;
    let b = crcOf("The quick brown fox jumps over the lazy dog".bytes()) == 0x414fa339;
    var List<u8> million = List<u8>.withCapacity(1000000);
    for i in 0..1000000 { ref million.push(97); }
    let c = crcOf(million) == 0xdc25bfbc;
    var List<u8> zeros = List<u8>.withCapacity(4096);
    for i in 0..4096 { ref zeros.push(0); }
    let d = crcOf(zeros) == 0xc71c0011;
    print("{label}: known answers {a && b && c && d}");
}

// clmul is the 128-bit carry-less product of x and y as (lo, hi).
fn clmul(u64 x, u64 y) : (u64, u64) {
    var lo = u64(0);
    var hi = u64(0);
    for i in 0..64 {
        if (y >> i) & 1 == 1 {
            lo = lo ^ (x << i);
            if i > 0 { hi = hi ^ (x >> (64 - i)); }
        }
    }
    (lo, hi)
}

fn lo64(u32x4 v) : u64 { u64(v.x) | (u64(v.y) << 32) }
fn hi64(u32x4 v) : u64 { u64(v.z) | (u64(v.w) << 32) }

fn main() unsafe {
    let fold = deflate.useCrcFold(true);
    knownAnswers("carry-less multiplication where the CPU has it");
    var List<u8> data = List<u8>.withCapacity(1200);
    var x = u32(2463534242);
    for i in 0..1200 {
        x = x ^ (x << 13);
        x = x ^ (x >> 17);
        x = x ^ (x << 5);
        ref data.push(u8.wrap(x));
    }
    let p = data.asSlice().data();
    let List<u32> starts = [0, 0xffffffff, 0x12345678];
    var List<int> lens = [];
    for n in 0..=300 { ref lens.push(n); }
    for n in [511, 512, 513, 1023, 1024, 1100, 1184] { ref lens.push(n); }
    var got = List<u32>();
    for s in starts {
        for off in 0..16 {
            for n in lens { ref got.push(deflate.crc32Raw(s, mem.offset(p, off), n)); }
        }
    }
    deflate.useCrcFold(false);
    knownAnswers("tables");
    var diff = 0;
    var k = 0;
    for s in starts {
        for off in 0..16 {
            for n in lens {
                if deflate.crc32Raw(s, mem.offset(p, off), n) != got[k] { diff += 1; }
                k += 1;
            }
        }
    }
    print("{k} runs, {diff} differ");
    deflate.useCrcFold(fold);

    // the multiplies (only where the CPU has them; arm64 always does here)
    var bad = 0;
    if fold {
        var st = u64(0x9e3779b97f4a7c15);
        for r in 0..1000 {
            var [8]u32 w;
            for i in 0..8 {
                st = st ^ (st << 13);
                st = st ^ (st >> 7);
                st = st ^ (st << 17);
                w[i] = u32.wrap(st);
            }
            let a = u32x4.new(w[0], w[1], w[2], w[3]);
            let b = u32x4.new(w[4], w[5], w[6], w[7]);
            let l = core.simdClmulLo(a, b);
            let h = core.simdClmulHi(a, b);
            let (l0, l1) = clmul(lo64(a), lo64(b));
            let (h0, h1) = clmul(hi64(a), hi64(b));
            if lo64(l) != l0 || hi64(l) != l1 || lo64(h) != h0 || hi64(h) != h1 { bad += 1; }
        }
    }
    print("multiplies: {bad} wrong");
}
