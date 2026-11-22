// std.core's u32x4 (the core.simd* intrinsics): every operation on
// constants and loaded values, rotates and shifts by constant and computed
// amounts (taken mod 32), the transpose shuffles, a vector carried around
// a loop (one vector register per value on x86-64), unaligned loads and
// stores. The interpreter, -O0 and arm64 (four scalars) print the same.
fn mix(u32x4 a, u32x4 b, int n) : u32x4 {
    var x = a;
    var y = b;
    for i in 0..n {
        x = x + y;
        y = y.xor(x).rotl(7);
        x = x.rotl(16) - y.shr(3);
        y = y.and(x).or(y.shl(5));
    }
    x.zipLo(y) + x.zipHi(y).xor(x.lo64(y)) + y.hi64(x)
}

fn main() unsafe {
    let a = u32x4.new(0x01234567, 0x89abcdef, 0xdeadbeef, 0xffffffff);
    let b = u32x4.splat(0x9e3779b9);
    print("{a:x} {b:x}");
    print("{(a + b):x} {(a - b):x} {a.xor(b):x} {a.and(b):x} {a.or(b):x}");
    print("{a.shl(4):x} {a.shr(4):x} {a.rotl(8):x} {a.rotl(0):x} {a.shl(33):x}");
    print("{a.zipLo(b):x} {a.zipHi(b):x} {a.lo64(b):x} {a.hi64(b):x}");
    var n = 0;
    for i in 0..3 { n += i; }
    print("{a.rotl(n + 10):x} {a.shr(n):x}");
    print("{mix(a, b, 1000):x}");
    let buf = mem.alloc<u8>(64);
    for i in 0..64 { buf[i] = u8.wrap(i * 37 + 1); }
    let v = u32x4.load(mem.offset(buf, 3));
    print("{v:x}");
    (v + a).store(mem.offset(buf, 17));
    var s = 0;
    for i in 0..64 { s = s * 31 + int(buf[i]); }
    print("{s}");
}
