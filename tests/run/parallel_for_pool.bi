// parallel for on the pool: jobs of 1 to 37 parts back to back (each
// wakes only the workers it needs, and workers that ran a part look for
// the next one before they sleep), with a gap that lets them sleep, and a
// nested parallel for, which runs inline.
fn main() {
    let hits = Atomic<int>(0);
    var total = 0;
    for round in 0..5000 {
        let n = round % 37 + 1;
        parallel for i in 0..n reduce (+) s = 0 {
            s += i + 1;
            hits.add(1);
        }
        assert(s == n * (n + 1) / 2, "round {round}: sum {s}");
        total += n;
        if round % 1000 == 999 { sleep(2.ms); }
    }
    assert(hits.load() == total, "hits {hits.load()}, want {total}");
    parallel for i in 0..8 reduce (+) outer = 0 {
        parallel for j in 0..8 reduce (+) inner = 0 { inner += j; }
        outer += inner;
    }
    assert(outer == 8 * 28, "nested: {outer}");
    print("{total} parts");
}
