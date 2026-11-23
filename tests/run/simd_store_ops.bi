// Stores of SIMD values straight from the operation that makes them
// (#426: arm64 once stored 8 bytes of the operation's first operand for
// a store of a VOp's result, as if it were storeLo's): u8x16.max,
// i16x8.mulHi plus sra, i32x4.abs and others stored at unaligned and
// aligned offsets, overlapping stores, a loaded value stored as it is,
// and storeLo of a loaded value and of an operation's result. Every byte
// of the buffers is printed; all print the same.

fn row(*u8 p, int from, int to) : str unsafe {
    var b = StrBuf.new();
    for i in from..to {
        if i > from { ref b.write(" "); }
        ref b.write("{p[i]}");
    }
    b.str()
}

fn main() unsafe {
    let buf = mem.alloc<u8>(64);
    for i in 0..64 { buf[i] = u8.wrap(i * 37 + 1); }
    let x = u8x16.load(mem.offset(buf, 3));
    let y = i16x8.load(mem.offset(buf, 5));
    let z = i32x4.load(mem.offset(buf, 9));
    x.max(u8x16.splat(100)).store(mem.offset(buf, 20));
    (y.mulHi(y) + y.sra(1)).store(mem.offset(buf, 37));
    z.abs().store(mem.offset(buf, 47));
    print("buf 0..32: {row(buf, 0, 32)}");
    print("buf 32..64: {row(buf, 32, 64)}");

    let out = mem.alloc<u8>(128);
    for i in 0..128 { out[i] = 0xee; }
    let a = u32x4.load(mem.offset(buf, 1));
    let b = u32x4.load(mem.offset(buf, 17));
    a.store(out);
    (a + b).store(mem.offset(out, 16));
    a.xor(b).shl(3).store(mem.offset(out, 33));
    a.zipLo(b).store(mem.offset(out, 50));
    y.subSat(i16x8.splat(30000)).store(mem.offset(out, 67));
    x.storeLo(mem.offset(out, 84));
    x.max(u8x16.splat(100)).storeLo(mem.offset(out, 93));
    z.abs().shrBytes(4).store(mem.offset(out, 102));
    print("out 0..32: {row(out, 0, 32)}");
    print("out 32..64: {row(out, 32, 64)}");
    print("out 64..96: {row(out, 64, 96)}");
    print("out 96..128: {row(out, 96, 128)}");
}
