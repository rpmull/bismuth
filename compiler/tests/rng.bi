// rng: a small deterministic pseudo-random generator (splitmix64) for the
// ported randomized tests. Go's tests use math/rand with fixed seeds; none
// of their expectations depend on the exact numbers drawn (they check
// properties that hold for every generated input), so the ports draw from
// this generator instead of reimplementing Go's source.

struct Rand {
    int s;

    // next returns 64 pseudo-random bits.
    fn next(ref self) : int {
        self.s = self.s + -7046029254386353131;
        var z = self.s;
        z = (z ^ lshr(z, 30)) * -4658895280553007687;
        z = (z ^ lshr(z, 27)) * -7723592293110705685;
        z ^ lshr(z, 31)
    }

    // int63 returns a non-negative 63-bit number (Go's Int63).
    fn int63(ref self) : int { lshr(ref self.next(), 1) }

    // intn returns a number in [0, n) (Go's Intn).
    fn intn(ref self, int n) : int { (ref self.int63()) % n }
}

fn newRand(int seed) : Rand { Rand { s: seed } }

fn lshr(int x, int n) : int { (x >> n) & ((1 << (64 - n)) - 1) }
