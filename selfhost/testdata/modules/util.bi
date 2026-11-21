const LIMIT = 255;
const GREETING = "hello";

fn clamp(int v, int lo, int hi) : int {
    if v < lo { return lo; }
    if v > hi { return hi; }
    v
}

struct Counter {
    int n;

    fn hit(ref self) { self.n += 1; }
}

impl Counter {
    fn zero() : Counter { Counter { n: 0 } }
}
