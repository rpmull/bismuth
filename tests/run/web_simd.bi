// On the web the 16-byte integer vectors are simd128's: core.simdNative()
// and u8x16.ssse3() say so, at compile time, and native() (AVX2) does not.
// The operations here take several instructions there, or are folded into
// a load or a store: a table lookup (0 for indexes of 128 and more, by
// constant and by loaded indexes), 8-byte loads and stores, sums of
// differences, the high halves of products, 64-bit products, signs. Byte
// swaps of every width are beside them.
import std.os;

@noinline
unsafe fn lookup(*u8 p, *u8 q) : u8x16 { u8x16.load(p).shuffle(u8x16.load(q)) }

@noinline
unsafe fn reversed(*u8 p) : u8x16 { u8x16.load(p).shuffle(u8x16.fromArray([3, 2, 1, 0, 7, 6, 5, 4, 27, 26, 25, 24, 128, 200, 255, 127])) }

@noinline
unsafe fn halves(*u8 p, *u8 q) { (u32x4.loadLo(p) + u32x4.loadLo(mem.offset(p, 8))).storeLo(q); }

fn main() unsafe {
    print("{core.simdNative()} {u8x16.ssse3()} {u32x8.native()}");
    let n = os.args().len();   // 1, but not a constant the optimizer sees
    let p = mem.allocZeroed<u8>(32);
    let q = mem.allocZeroed<u8>(32);
    for i in 0..32 {
        p[i] = u8.wrap(i * 7 + n);
        q[i] = u8.wrap(i * 37 + 9 * n);
    }
    print("{lookup(p, q).toArray()}");
    print("{reversed(p).toArray()}");
    let a = i16x8.load(p);
    let b = i16x8.load(q);
    print("{u8x16.load(p).sad(u8x16.load(q))} {a.mulHi(b).toArray()} {a.sign(b).toArray()} {a.hadd(b).toArray()}");
    print("{u64x2.load(p).mulLo32(u64x2.load(q)).toArray()}");
    print("{u32x8.load(p).min(u32x8.load(q))}");
    let w = mem.cast<u64>(p)[1];
    print("{w.swapBytes():x} {u32.wrap(w).swapBytes():x} {u16.wrap(w).swapBytes():x} {i32.wrap(w).swapBytes()}");
    halves(p, q);
    print("{u8x16.load(q).toArray()}");
    mem.free(p);
    mem.free(q);
}
