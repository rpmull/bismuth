// A value the web backend holds in a scratch local while it evaluates
// another one, which needs that local too: a min in a min, and a byte swap
// in the source address of a copy.
import std.crypto;
import std.os;

@cname("memcpy") unsafe extern c fn cMemcpy(*u8 dst, *u8 src, u64 n) : *u8;

struct Quad {
    u32 a;
    u32 b;
    u32 c;
    u32 d;
}

// the carry-less multiply has no WebAssembly instruction, so the function's
// vectors are scalars there; mul: the CPU has the instruction
@noinline
fn least(*u8 p, *u8 q, bool mul) unsafe {
    let a = f32x4.load(p);
    let b = f32x4.load(mem.offset(p, 16));
    let c = f32x4.load(mem.offset(p, 32));
    a.min(b.min(c)).store(q);
    a.max(b.max(c)).store(mem.offset(q, 16));
    if mul {
        core.simdClmulLo(u32x4.load(p), u32x4.load(q)).store(mem.offset(q, 32));
    }
}

@noinline
fn copySwapped(*u8 dst, *u8 src, *u32 off, int k) unsafe {
    mem.copy(mem.offset(dst, k * 4), mem.offset(src, int(off[0].swapBytes())), 16);
}

@noinline
fn copyStruct(*Quad dst, *Quad src, *u32 off, int k) unsafe {
    dst[k] = src[int(off[0].swapBytes())];
}

@noinline
fn copyResult(*u8 dst, *u8 src, *u32 off, u64 n) : *u8 unsafe {
    cMemcpy(dst, mem.offset(src, int(off[0].swapBytes())), n)
}

fn main() unsafe {
    let n = os.args().len();
    let p = mem.alloc<f32>(16);
    let q = mem.alloc<f32>(16);
    for i in 0..16 { p[i] = f32(i + n); }
    least(mem.cast<u8>(p), mem.cast<u8>(q), crypto.useAesInstructions(true));
    print("{q[0]} {q[1]} {q[2]} {q[3]} {q[4]} {q[5]} {q[6]} {q[7]}");
    let s = mem.alloc<u32>(16);
    let d = mem.alloc<u32>(16);
    let off = mem.alloc<u32>(1);
    for i in 0..16 {
        s[i] = u32(i + n);
        d[i] = 0;
    }
    off[0] = u32(8 * n).swapBytes();
    copySwapped(mem.cast<u8>(d), mem.cast<u8>(s), off, n);
    print("{d[0]} {d[1]} {d[2]} {d[3]} {d[4]} {d[5]}");
    off[0] = u32(2 * n).swapBytes();
    copyStruct(mem.cast<Quad>(d), mem.cast<Quad>(s), off, 2 * n);
    print("{d[7]} {d[8]} {d[9]} {d[10]} {d[11]} {d[12]}");
    off[0] = u32(12 * n).swapBytes();
    let r = copyResult(mem.cast<u8>(d), mem.cast<u8>(s), off, u64(8 * n));
    print("{r == mem.cast<u8>(d)} {d[0]} {d[1]} {d[2]}");
}
