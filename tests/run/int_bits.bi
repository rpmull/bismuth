// leadingZeros, trailingZeros and swapBytes on every integer type (bsr,
// bsf and bswap on x86-64; clz, rbit and rev on arm64; i8 and i16 widened
// to 32 bits), on zero, one, the extremes and bit patterns, computed at
// run time and folded from constants. The interpreter prints the same.

fn line8(view List<u8> xs) : str {
    var List<str> out = [];
    for x in xs {
        let s = i8.wrap(x);
        ref out.push("{x:x}:{x.leadingZeros()},{x.trailingZeros()},{x.swapBytes():x} {s}:{s.leadingZeros()},{s.trailingZeros()},{s.swapBytes()}");
    }
    out.join(" ")
}

fn line16(view List<u16> xs) : str {
    var List<str> out = [];
    for x in xs {
        let s = i16.wrap(x);
        ref out.push("{x:x}:{x.leadingZeros()},{x.trailingZeros()},{x.swapBytes():x} {s}:{s.leadingZeros()},{s.trailingZeros()},{s.swapBytes()}");
    }
    out.join(" ")
}

fn line32(view List<u32> xs) : str {
    var List<str> out = [];
    for x in xs {
        let s = i32.wrap(x);
        ref out.push("{x:x}:{x.leadingZeros()},{x.trailingZeros()},{x.swapBytes():x} {s}:{s.leadingZeros()},{s.trailingZeros()},{s.swapBytes()}");
    }
    out.join(" ")
}

fn line64(view List<u64> xs) : str {
    var List<str> out = [];
    for x in xs {
        let s = core.bitcast<int>(x);
        ref out.push("{x:x}:{x.leadingZeros()},{x.trailingZeros()},{x.swapBytes():x} {s}:{s.leadingZeros()},{s.trailingZeros()},{s.swapBytes()}");
    }
    out.join(" ")
}

fn main() {
    let List<u8> b8 = [0, 1, 0x80, 0xff, 0x7f, 0x18];
    let List<u16> b16 = [0, 1, 0x8000, 0xffff, 0x7fff, 0x0180, 0x1234];
    let List<u32> b32 = [0, 1, 0x80000000, 0xffffffff, 0x7fffffff, 0x00012000, 0x12345678];
    let List<u64> b64 = [0, 1, 0x8000000000000000, 0xffffffffffffffff, 0x7fffffffffffffff, 0x0000010000020000, 0x0123456789abcdef];
    print(line8(b8));
    print(line16(b16));
    print(line32(b32));
    print(line64(b64));
    // the same, folded from constants
    print("{u32(0x00012000).leadingZeros()} {u32(0x00012000).trailingZeros()} {u32(0x12345678).swapBytes():x} {u32(0).leadingZeros()} {u32(0).trailingZeros()}");
    print("{u64(0x0000010000020000).leadingZeros()} {u64(0x0000010000020000).trailingZeros()} {u64(0x0123456789abcdef).swapBytes():x} {u64(0).trailingZeros()}");
    print("{u16(0x0180).leadingZeros()} {u16(0x0180).trailingZeros()} {u16(0x1234).swapBytes():x} {u8(0).leadingZeros()} {u8(0x18).trailingZeros()} {i8(-1).swapBytes()}");
    print("{(-1).leadingZeros()} {(1 << 40).trailingZeros()} {(1).swapBytes():x}");
}
