// Structs by value across the Microsoft x64 C convention, both ways, and
// COM method pointers (Windows only). Each export c fn is also called
// through a pointer typed with the convention's scalar form, and C-style
// functions written in that form are called through struct-typed
// pointers: structs of 1, 2, 4 or 8 bytes travel as integers (floats
// too), others as a pointer to a copy, and a struct result over 8 bytes
// (or of 3, 5, 6 or 7) comes back through a hidden pointer in RCX that the
// callee returns in RAX.

struct B1 { u8 a; }
struct B3 { u8 a; u8 b; u8 c; }
struct F1 { f32 x; }
struct F2 { f32 x; f32 y; }
struct V3 { f32 x; f32 y; f32 z; }
struct D2 { f64 a; f64 b; }
struct Big { i64 a; i64 b; i64 c; }

fn bitsF2(F2 v) : u64 {
    u64(core.bitcast<u32>(v.x)) | (u64(core.bitcast<u32>(v.y)) << 32)
}

fn f2Bits(u64 b) : F2 {
    F2 { x: core.bitcast<f32>(u32(b & 0xffffffff)), y: core.bitcast<f32>(u32(b >> 32)) }
}

// ---- C-callable functions taking and returning structs

export c fn takeB3(B3 v) : i32 { i32(v.a) + i32(v.b) * 10 + i32(v.c) * 100 }
export c fn takeF2(F2 v) : f32 { v.x * 10.0 + v.y }
export c fn takeLate(i64 a, i64 b, i64 c, i64 d, F2 e, Big f) : f64 {
    f64(a + b + c + d) + f64(e.x) * 10.0 + f64(e.y) * 100.0 + f64(f.a + f.b + f.c) * 1000.0
}
export c fn giveB1(i32 k) : B1 { B1 { a: u8(k) } }
export c fn giveF1(f32 k) : F1 { F1 { x: k * 2.0 } }
export c fn giveF2(f32 k) : F2 { F2 { x: k, y: k * 2.0 } }
export c fn giveB3(i32 k) : B3 { B3 { a: u8(k), b: u8(k + 1), c: u8(k + 2) } }
export c fn giveV3(f32 k, B3 d) : V3 { V3 { x: k, y: k * 2.0, z: f32(i32(d.a)) } }
export c fn giveBig(i64 k) : Big { Big { a: k, b: k * 10, c: k * 100 } }

// ---- the same, in the convention's scalar terms

type TakeB3 = extern c fn(*B3) : i32;
type TakeF2 = extern c fn(u64) : f32;
type TakeLate = extern c fn(i64, i64, i64, i64, u64, *Big) : f64;
type GiveB1 = extern c fn(i32) : u8;
type GiveF1 = extern c fn(f32) : u32;
type GiveF2 = extern c fn(f32) : u64;
type GiveB3 = extern c fn(*B3, i32) : *B3;
type GiveV3 = extern c fn(*V3, f32, *B3) : *V3;
type GiveBig = extern c fn(*Big, i64) : *Big;

// ---- C-style functions written in scalar terms, called with structs

export c fn rawTakeB3(*B3 p) : i32 unsafe { i32(p[0].a) + i32(p[0].b) * 10 + i32(p[0].c) * 100 }
export c fn rawTakeF2(u64 bits) : f32 { let v = f2Bits(bits); v.x * 10.0 + v.y }
export c fn rawTakeLate(i64 a, i64 b, i64 c, i64 d, u64 e, *Big f) : f64 unsafe {
    let v = f2Bits(e);
    f64(a + b + c + d) + f64(v.x) * 10.0 + f64(v.y) * 100.0 + f64(f[0].a + f[0].b + f[0].c) * 1000.0
}
export c fn rawGiveF2(f32 k) : u64 { bitsF2(F2 { x: k, y: k * 2.0 }) }
export c fn rawGiveV3(*V3 out, f32 k, *B3 d) : *V3 unsafe {
    out[0] = V3 { x: k, y: k * 2.0, z: f32(i32(d[0].a)) };
    out
}
export c fn rawGiveBig(*Big out, i64 k) : *Big unsafe {
    out[0] = Big { a: k, b: k * 10, c: k * 100 };
    out
}

// ---- a COM object made here: its methods take the result pointer after this

struct H { u64 p; }
struct Obj { *Vtbl vt; i64 base; }

type GetH = extern com fn(*Obj, i32) : H;
type GetF1 = extern com fn(*Obj, f32) : F1;
type GetD2 = extern com fn(*Obj, i32, Big) : D2;
type Add = extern com fn(*Obj, i32, i32) : i32;

struct Vtbl {
    GetH getH;
    GetF1 getF1;
    GetD2 getD2;
    Add add;
}

export c fn objGetH(*Obj o, *H out, i32 k) : *H unsafe {
    out[0] = H { p: u64(o[0].base + i64(k)) };
    out
}
export c fn objGetF1(*Obj o, *F1 out, f32 x) : *F1 unsafe {
    out[0] = F1 { x: f32(o[0].base) + x };
    out
}
export c fn objGetD2(*Obj o, *D2 out, i32 k, *Big b) : *D2 unsafe {
    out[0] = D2 { a: f64(o[0].base + i64(k)), b: f64(b[0].a + b[0].b + b[0].c) };
    out
}
export c fn objAdd(*Obj o, i32 a, i32 b) : i32 unsafe { i32(o[0].base) + a + b }

fn main() {
    let b3 = B3 { a: 1, b: 2, c: 3 };
    let f2 = F2 { x: 1.5, y: 2.5 };
    let big = Big { a: 1, b: 2, c: 3 };
    unsafe {
        print("structs in:");
        print("  direct {takeB3(b3)} {takeF2(f2)} {takeLate(1, 2, 3, 4, f2, big)}");
        let t1 = core.bitcast<TakeB3>(core.fnAddr(takeB3));
        let t2 = core.bitcast<TakeF2>(core.fnAddr(takeF2));
        let t3 = core.bitcast<TakeLate>(core.fnAddr(takeLate));
        print("  scalar {t1(mem.addr(b3))} {t2(bitsF2(f2))} {t3(1, 2, 3, 4, bitsF2(f2), mem.addr(big))}");
        let r1 = core.bitcast<extern c fn(B3) : i32>(core.fnAddr(rawTakeB3));
        let r2 = core.bitcast<extern c fn(F2) : f32>(core.fnAddr(rawTakeF2));
        let r3 = core.bitcast<extern c fn(i64, i64, i64, i64, F2, Big) : f64>(core.fnAddr(rawTakeLate));
        print("  struct {r1(b3)} {r2(f2)} {r3(1, 2, 3, 4, f2, big)}");

        print("structs out:");
        let v = giveV3(1.5, b3);
        let g = giveBig(7);
        print("  direct {giveB1(9).a} {giveF1(1.25).x} {giveF2(3.0).y} {giveB3(40).c} {v.x} {v.y} {v.z} {g.a} {g.b} {g.c}");
        var ob3 = B3 { a: 0, b: 0, c: 0 };
        var ov3 = V3 { x: 0.0, y: 0.0, z: 0.0 };
        var obig = Big { a: 0, b: 0, c: 0 };
        let p3 = core.bitcast<GiveB3>(core.fnAddr(giveB3))(mem.addr(ob3), 40);
        let pv = core.bitcast<GiveV3>(core.fnAddr(giveV3))(mem.addr(ov3), 1.5, mem.addr(b3));
        let pb = core.bitcast<GiveBig>(core.fnAddr(giveBig))(mem.addr(obig), 7);
        let same = mem.addr(ob3) == p3 && mem.addr(ov3) == pv && mem.addr(obig) == pb;
        let s1 = core.bitcast<GiveB1>(core.fnAddr(giveB1))(9);
        let s2 = core.bitcast<f32>(core.bitcast<GiveF1>(core.fnAddr(giveF1))(1.25));
        let s3 = f2Bits(core.bitcast<GiveF2>(core.fnAddr(giveF2))(3.0));
        print("  scalar {s1} {s2} {s3.y} {ob3.c} {ov3.x} {ov3.y} {ov3.z} {obig.a} {obig.b} {obig.c} (result pointer returned: {same})");
        let w2 = core.bitcast<extern c fn(f32) : F2>(core.fnAddr(rawGiveF2))(3.0);
        let wv = core.bitcast<extern c fn(f32, B3) : V3>(core.fnAddr(rawGiveV3))(1.5, b3);
        let wb = core.bitcast<extern c fn(i64) : Big>(core.fnAddr(rawGiveBig))(7);
        print("  struct {w2.x} {w2.y} {wv.x} {wv.y} {wv.z} {wb.a} {wb.b} {wb.c}");

        print("COM methods:");
        let vt = Vtbl {
            getH: core.bitcast<GetH>(core.fnAddr(objGetH)),
            getF1: core.bitcast<GetF1>(core.fnAddr(objGetF1)),
            getD2: core.bitcast<GetD2>(core.fnAddr(objGetD2)),
            add: core.bitcast<Add>(core.fnAddr(objAdd)),
        };
        let o = Obj { vt: mem.addr(vt), base: 100 };
        let op = mem.addr(o);
        let h = op[0].vt[0].getH(op, 5);
        let f = op[0].vt[0].getF1(op, 0.5);
        let d = op[0].vt[0].getD2(op, 7, big);
        print("  {h.p} {f.x} {d.a} {d.b} {op[0].vt[0].add(op, 1, 2)}");
        print("  {core.typeName<GetH>()}");
    }
}
