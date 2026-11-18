// rand: fast non-cryptographic random numbers (xoshiro256**).

struct Rng {
    priv u64 a;
    priv u64 b;
    priv u64 c;
    priv u64 d;
}

fn splitmix(ref u64 s) : u64 -> {
    s = s + 0x9e3779b97f4a7c15;
    var z = s;
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) * 0x94d049bb133111eb;
    z ^ (z >> 31)
}

fn rotl(u64 x, u64 k) : u64 -> (x << k) | (x >> (64 - k));

impl Rng {
    fn new(u64 seed) : Rng -> {
        var s = seed;
        Rng { a: splitmix(ref s), b: splitmix(ref s), c: splitmix(ref s), d: splitmix(ref s) }
    }

    // fromTime seeds from the clock.
    fn fromTime() : Rng -> Rng.new(u64.wrap(core.nowNanos()));

    fn next(ref self) : u64 -> {
        let result = rotl(self.b * 5, 7) * 9;
        let t = self.b << 17;
        self.c = self.c ^ self.a;
        self.d = self.d ^ self.b;
        self.b = self.b ^ self.c;
        self.a = self.a ^ self.d;
        self.c = self.c ^ t;
        self.d = rotl(self.d, 45);
        result
    }

    // range returns a uniform integer in [lo, hi].
    fn range(ref self, int lo, int hi) : int -> {
        let span = u64.wrap(hi - lo) + 1;
        if span == 0 { return int(i64.wrap(ref self.next())); }
        lo + int(i64.wrap(ref self.next() % span))
    }

    // float returns a uniform float in [0, 1).
    fn float(ref self) : f64 -> f64(ref self.next() >> 11) * (1.0 / 9007199254740992.0);

    fn chance(ref self, f64 p) : bool -> ref self.float() < p;
}

fn global() : *Rng -> unsafe {
    let p = core.static<Rng>("rand.global");
    if p[0].a == 0 && p[0].b == 0 { p[0] = Rng.fromTime(); }
    p
}

// range returns a uniform integer in [lo, hi] from the global generator.
fn range(int lo, int hi) : int -> unsafe { ref global()[0].range(lo, hi) };

fn float() : f64 -> unsafe { ref global()[0].float() };

fn seed(u64 s) -> unsafe { global()[0] = Rng.new(s); };
