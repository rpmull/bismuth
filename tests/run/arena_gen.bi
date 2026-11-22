// Arena slices: indexing, loops and Slice methods (through asSlice, and
// asMutSlice to sort) work while the arena holds them; reset() and free()
// end them (see tests/run/arena_stale.bi for the panic).
struct Particle {
    vec3 pos;
    f32 life;
}

fn total(ArenaSlice<Particle> ps) : f32 {
    var f32 t = 0.0;
    for p in ps { t += p.life; }
    t
}

fn main() {
    let frame = Arena(64.kb);
    defer frame.free();
    for f in 0..3 {
        var ps = frame.alloc<Particle>(100);
        for i, p in ref ps { p.life = f32(i % 4); }
        ps[0].pos = vec3(1, 2, 3);
        print("frame {f}: {ps.len()} particles, {frame.used()} of {frame.capacity()} bytes used, life {total(ps)}");
        let alive = ps.filter(p => p.life > 1.0).count();
        print("alive {alive}, first {ps[0].pos}, live {ps.live()}");
        frame.reset();
        print("after reset: live {ps.live()}");
    }
    var ns = frame.alloc<int>(5);
    for i in 0..ns.len() { ns[i] = 5 - i; }
    ns.asMutSlice().sortInPlace((a, b) => a < b);
    print("{ns}");
    parallel for n in ref ns { n *= 10; }
    print("{ns} {ns.sum()}");
}
