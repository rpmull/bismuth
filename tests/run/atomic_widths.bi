// core.atomicLoad and core.atomicStore on every integer width: each
// touches its own bytes only, and gives back the value with its sign.

struct Row {
    u8 a;
    u8 b;
    u16 c;
    i32 d;
    u32 e;
    u32 f;
    i64 g;
    i8 h;
    i16 i;
    u64 j;
}

@noinline
fn fill(*Row r) unsafe {
    core.atomicStore(mem.addr(r[0].a), u8(0xF1));
    core.atomicStore(mem.addr(r[0].c), u16(0xF234));
    core.atomicStore(mem.addr(r[0].d), i32(-5));
    core.atomicStore(mem.addr(r[0].f), 0xF0000001);
    core.atomicStore(mem.addr(r[0].g), -0x123456789A);
    core.atomicStore(mem.addr(r[0].h), i8(-3));
    core.atomicStore(mem.addr(r[0].i), i16(-300));
    core.atomicStore(mem.addr(r[0].j), 0xFEDCBA9876543210);
}

@noinline
fn show(*Row r) unsafe {
    print("{core.atomicLoad(mem.addr(r[0].a))} {core.atomicLoad(mem.addr(r[0].b))} {core.atomicLoad(mem.addr(r[0].c))}");
    print("{core.atomicLoad(mem.addr(r[0].d))} {core.atomicLoad(mem.addr(r[0].e))} {core.atomicLoad(mem.addr(r[0].f))}");
    print("{core.atomicLoad(mem.addr(r[0].g))} {core.atomicLoad(mem.addr(r[0].h))} {core.atomicLoad(mem.addr(r[0].i))}");
    print("{core.atomicLoad(mem.addr(r[0].j)):x}");
}

fn main() unsafe {
    var r = Row { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9, j: 10 };
    show(mem.addr(r));
    fill(mem.addr(r));
    show(mem.addr(r));
    print("{core.atomicAdd(mem.addr(r.g), 1)} {core.atomicCas(mem.addr(r.g), -0x1234567899, 8)} {core.atomicCas(mem.addr(r.g), 7, 9)} {r.g}");
}
