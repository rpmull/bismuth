// C function pointers: `extern c fn` types, made from addresses with
// core.bitcast, called inside unsafe, held in struct fields (as COM
// vtables and Vulkan dispatch tables hold them).
import std.interop.dl;

type Strlen = extern c fn(*u8) : u64;
type Binop = extern c fn(i32, i32) : i32;

struct Pair { f64 a; f64 b; }
struct Big { f64 a; f64 b; f64 c; f64 d; }

type SumPair = extern c fn(Pair, f64) : f64;
type MakeBig = extern c fn(f64) : Big;

struct Table {
    Binop add;
    Binop mul;
}

export c fn cAdd(i32 a, i32 b) : i32 { a + b }
export c fn cMul(i32 a, i32 b) : i32 { a * b }
export c fn cMany(i32 a, i32 b, i32 c, i32 d, i32 e, i32 f, f64 g, i32 h) : i32 { a + b + c + d + e + f + i32(g) + h }

fn main() {
    let lc = dl.c();
    print("has strlen: {lc.has("strlen")}");
    print("has nonsense: {lc.has("no_such_function_here")}");
    unsafe {
        let strlen = core.bitcast<Strlen>(lc.sym("strlen"));
        print("strlen: {strlen("bismuth".cstr())}");

        let t = Table {
            add: core.bitcast<Binop>(core.fnAddr(cAdd)),
            mul: core.bitcast<Binop>(core.fnAddr(cMul)),
        };
        print("add: {t.add(20, 22)}, mul: {t.mul(6, 7)}");
        let tp = mem.addr(t);
        print("through a pointer: {tp[0].mul(3, 5)}");
        let many = core.bitcast<extern c fn(i32, i32, i32, i32, i32, i32, f64, i32) : i32>(core.fnAddr(cMany));
        print("many: {many(1, 2, 3, 4, 5, 6, 7.0, 8)}");
        let raw = core.bitcast<*u8>(t.add);
        print("round trip: {core.bitcast<Binop>(raw)(1, 2)}");
    }
}
