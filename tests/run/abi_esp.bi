// The C calling conventions of the ESP32 chips: structs returned in
// registers and at an address, and i8 and i16 values, which C has extended
// by their sign. Each is seen from the other side through a function
// pointer whose type has the whole registers.

struct P { i32 x; i32 y; }
struct T { u8 a; u8 b; u8 c; }
struct Q { i32 x; i32 y; i32 z; }
struct R { i32 a; i32 b; i32 c; i32 d; i32 e; }

export c fn pair(i32 a) : P { P { x: a, y: a + 1 } }
export c fn three(i32 a) : T { T { a: u8.wrap(a), b: u8.wrap(a + 1), c: u8.wrap(a + 2) } }
export c fn twelve(i32 a, i32 b) : Q { Q { x: a, y: b, z: a + b } }
export c fn twenty(i32 a) : R { R { a: a, b: a + 1, c: a + 2, d: a + 3, e: a + 4 } }

export c fn whole(i32 a, i32 b, i32 c, i32 d) : i64 { i64(a) * 1000000000 + i64(b) * 1000000 + i64(c) * 1000 + i64(d) }
export c fn less16(i16 v) : i16 { v - 1 }
export c fn less8(i8 v) : i8 { v - 1 }
export c fn is5(i16 a, i8 b, u16 c, u8 d) : bool { a == -5 && b == -5 && c == 65531 && d == 251 }

type Narrow = extern c fn(i16, i8, u16, u8) : i64;
type Wide = extern c fn(i32) : i32;
type Wide4 = extern c fn(i32, i32, i32, i32) : bool;

fn main() unsafe {
    print("{pair(5)} {three(7)} {twelve(1, 2)} {twenty(10)}");
    let narrow = core.bitcast<Narrow>(core.fnAddr(whole));
    print("{narrow(-5, -6, 65531, 251)}");
    let a = core.bitcast<Wide>(core.fnAddr(less16));
    let b = core.bitcast<Wide>(core.fnAddr(less8));
    print("{a(-5)} {a(-32768)} {b(-5)} {b(0)}");
    // what is above the value is not the callee's to use
    let c = core.bitcast<Wide4>(core.fnAddr(is5));
    print("{c(-5, -5, -5, -5)} {c(0x7001FFFB, 0x700001FB, 0x7001FFFB, 0x700001FB)}");
}
