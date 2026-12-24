// rand: fast non-cryptographic random numbers (xoshiro256**).
//
// Everything here uses only integer arithmetic and IEEE +, -, *, / and
// sqrt (ln and exp are in this module, libm is unused), so a seed gives the same
// numbers on every OS and at every optimization level.

struct Rng {
    priv u64 a;
    priv u64 b;
    priv u64 c;
    priv u64 d;
    priv f64 spare = 0.0;          // the second value of the last normal pair
    priv bool hasSpare = false;
}

fn splitmix(ref u64 s) : u64 {
    s = s + 0x9e3779b97f4a7c15;
    var z = s;
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) * 0x94d049bb133111eb;
    z ^ (z >> 31)
}

fn rotl(u64 x, u64 k) : u64 { (x << k) | (x >> (64 - k)) }

// mulWide is the full 128-bit product of a and b, as (high, low).
priv fn mulWide(u64 a, u64 b) : (u64, u64) {
    let u64 m = 0xffffffff;
    let a0 = a & m;
    let a1 = a >> 32;
    let b0 = b & m;
    let b1 = b >> 32;
    let p00 = a0 * b0;
    let p01 = a0 * b1;
    let p10 = a1 * b0;
    let mid = (p00 >> 32) + (p01 & m) + (p10 & m);
    (a1 * b1 + (p01 >> 32) + (p10 >> 32) + (mid >> 32), (mid << 32) | (p00 & m))
}

impl Rng {
    fn new(u64 seed) : Rng {
        var s = seed;
        Rng { a: splitmix(ref s), b: splitmix(ref s), c: splitmix(ref s), d: splitmix(ref s) }
    }

    // fromTime seeds from the clock.
    fn fromTime() : Rng { Rng.new(u64.wrap(core.nowNanos())) }

    fn next(ref self) : u64 {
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

    // next32 is the high 32 bits of next, the better half.
    fn next32(ref self) : u32 { u32(ref self.next() >> 32) }

    // below returns a uniform integer in [0, n), without modulo bias
    // (Lemire's multiply-and-reject). n must not be 0.
    fn below(ref self, u64 n) : u64 {
        if n == 0 { panic("Rng.below: n is 0"); }
        if n <= 0xffffffff {
            // 32 random bits times n: one 64-bit multiply
            var p = u64(ref self.next32()) * n;
            var lo = p & 0xffffffff;
            if lo < n {
                let t = (0x100000000 - n) % n;
                while lo < t {
                    p = u64(ref self.next32()) * n;
                    lo = p & 0xffffffff;
                }
            }
            return p >> 32;
        }
        let (h0, l0) = mulWide(ref self.next(), n);
        var hi = h0;
        var lo = l0;
        if lo < n {
            let t = (0 - n) % n;
            while lo < t {
                let (h, l) = mulWide(ref self.next(), n);
                hi = h;
                lo = l;
            }
        }
        hi
    }

    // range returns a uniform integer in [lo, hi], both ends included.
    fn range(ref self, int lo, int hi) : int {
        if lo > hi { panic("Rng.range: lo {lo} > hi {hi}"); }
        let span = u64.wrap(hi - lo) + 1;
        if span == 0 { return int(i64.wrap(ref self.next())); }
        int(i64.wrap(u64.wrap(lo) + ref self.below(span)))
    }

    // float returns a uniform float in [0, 1), from 53 random bits.
    fn float(ref self) : f64 { f64(ref self.next() >> 11) * (1.0 / 9007199254740992.0) }

    // float32 returns a uniform f32 in [0, 1), from 24 random bits.
    fn float32(ref self) : f32 { f32(ref self.next() >> 40) * (1.0 / 16777216.0) }

    // uniform returns a float in [lo, hi).
    fn uniform(ref self, f64 lo, f64 hi) : f64 { lo + (hi - lo) * ref self.float() }

    // chance is true with probability p (a Bernoulli trial).
    fn chance(ref self, f64 p) : bool { ref self.float() < p }

    // bernoulli is chance under its distribution's name.
    fn bernoulli(ref self, f64 p) : bool { ref self.float() < p }

    // shuffle puts the list in a uniformly random order (Fisher-Yates).
    fn shuffle<T>(ref self, ref List<T> xs) unsafe {
        let p = xs.asSlice().data();
        var i = xs.len - 1;
        while i > 0 {
            let j = int(ref self.below(u64(i + 1)));
            if j != i { swapAt(p, i, j); }
            i -= 1;
        }
    }

    // choose returns a copy of a uniformly chosen element, or null when
    // xs is empty.
    fn choose<T>(ref self, view List<T> xs) : T? {
        if xs.len == 0 { return null; }
        xs[int(ref self.below(u64(xs.len)))]
    }

    // index returns a uniform index into a collection of n elements.
    fn index(ref self, int n) : int {
        if n <= 0 { panic("Rng.index: n is {n}"); }
        int(ref self.below(u64(n)))
    }
}

fn global() : *Rng unsafe {
    let p = core.static<Rng>("rand.global");
    if p[0].a == 0 && p[0].b == 0 { p[0] = Rng.fromTime(); }
    p
}

// range returns a uniform integer in [lo, hi] from the global generator.
fn range(int lo, int hi) : int unsafe { ref global()[0].range(lo, hi) }

fn float() : f64 unsafe { ref global()[0].float() }

fn seed(u64 s) unsafe { global()[0] = Rng.new(s); }
