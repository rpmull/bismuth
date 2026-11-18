struct Particle packed {
    vec3 pos;
    vec3 vel;
    f32  life;
}

fn work(int n) : int -> {
    var s = 0;
    for i in 0..n { s += i; }
    s
}

async fn fetch(int x) : int ! str -> {
    if x < 0 { return "negative"; }
    x * 2
}

fn main() -> {
    let arena = Arena(1.mb);
    defer arena.free();
    var ps = arena.alloc<Particle>(1000);
    for p in ref ps {
        p.vel = vec3(0, 1, 0);
        p.life = 1.0;
    }
    let dt = 0.5;
    parallel for p in ref ps {
        p.vel.y -= 9.8 * dt;
        p.pos += p.vel * dt;
        p.life -= dt;
    }
    parallel for p in ps reduce (+) alive = 0 {
        if p.life > 0.0 { alive += 1; }
    }
    print("alive {alive} y {ps[0].pos.y:.2}");

    var img = List<f32>();
    for i in 0..64 { ref img.push(0.0); }
    parallel for i in 0..64 {
        img[i] = f32(i) * 0.5;
    }
    print("img {img[10]}");

    let t = spawn work(1000);
    let r = await t;
    print("work {r}");
    let both = await all(fetch(2), fetch(5));
    print("all {both}");

    let counter = Atomic<int>(0);
    parallel for i in 0..100 {
        counter.add(1);
    }
    print("counter {counter.load()}");

    let ch = Chan<int>(8);
    let producer = spawn produce(ch, 5);
    var got = 0;
    for v in ch { got += v; }
    print("chan sum {got}");
}

fn produce(Chan<int> ch, int n) -> {
    for i in 1..=n { ch.send(i); }
    ch.close();
}
