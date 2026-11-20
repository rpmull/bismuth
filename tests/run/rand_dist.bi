// std.rand: unbiased ranges, distributions, weighted choice, shuffles and
// random points. A seed must give these exact numbers on every OS and
// optimization level, so floats print as fixed-point integers.
import std.rand;

fn q(f64 v, f64 scale) : int {
    let s = v * scale;
    int(s < 0.0 ? s - 0.5 : s + 0.5)
}

fn main() {
    var r = rand.Rng.new(12345);
    var StrBuf b = StrBuf.new();
    for i in 0..12 { ref b.write("{ref r.range(1, 6)} "); }
    print("dice: {ref b.take()}");
    for i in 0..6 { ref b.write("{ref r.below(1000000007)} "); }
    print("below 1e9+7: {ref b.take()}");
    for i in 0..4 { ref b.write("{ref r.below(0x8000000000000001)} "); }
    print("below 2^63+1: {ref b.take()}");
    for i in 0..4 { ref b.write("{ref r.range(-5, 5)} {ref r.index(3)} "); }
    print("range -5..5 and index 3: {ref b.take()}");
    print("full range: {ref r.range(-9223372036854775807 - 1, 9223372036854775807) != 0}");

    // counts over many draws: uniform within a few percent
    var counts = [0, 0, 0, 0, 0, 0, 0];
    for i in 0..70000 { counts[int(ref r.below(7))] += 1; }
    var ok = true;
    for c in counts { if c < 9500 || c > 10500 { ok = false; } }
    print("below 7 counts even: {ok}");

    for i in 0..4 { ref b.write("{q(ref r.float(), 1e9)} {q(f64(ref r.float32()), 1e6)} "); }
    print("floats: {ref b.take()}");
    for i in 0..4 { ref b.write("{q(ref r.uniform(-2.0, 3.0), 1e6)} "); }
    print("uniform -2..3: {ref b.take()}");

    for i in 0..6 { ref b.write("{q(ref r.normal(), 1e6)} "); }
    print("normal: {ref b.take()}");
    var f64 s1 = 0.0;
    var f64 s2 = 0.0;
    for i in 0..200000 {
        let x = ref r.normal(10.0, 2.0);
        s1 += x;
        s2 += x * x;
    }
    let mean = s1 / 200000.0;
    print("normal(10, 2): mean {q(mean, 100.0)} sd {q((s2 / 200000.0 - mean * mean).sqrt(), 100.0)}");

    for i in 0..4 { ref b.write("{q(ref r.exponential(0.5), 1e6)} "); }
    print("exponential(0.5): {ref b.take()}");
    var f64 es = 0.0;
    for i in 0..200000 { es += ref r.exponential(4.0); }
    print("exponential(4) mean: {q(es / 200000.0, 100.0)}");

    var heads = 0;
    for i in 0..100000 { if ref r.bernoulli(0.3) { heads += 1; } }
    print("bernoulli(0.3): {heads > 29000 && heads < 31000}");

    let List<f64> means = [0.0, 0.5, 4.0, 9.99, 10.0, 37.5, 1000.0];
    for m in means {
        for i in 0..5 { ref b.write("{ref r.poisson(m)} "); }
        var total = 0;
        for i in 0..20000 { total += ref r.poisson(m); }
        print("poisson({q(m, 100.0)}/100): {ref b.take()}mean {q(f64(total) / 20000.0, 10.0)}/10");
    }

    // weighted choice
    let w = rand.Weighted.new([1.0, 0.0, 3.0, 6.0]).expect("weights");
    var wc = [0, 0, 0, 0];
    for i in 0..100000 { wc[w.sample(ref r)] += 1; }
    print("weighted 1:0:3:6 of 100000: {wc[0] / 1000}k {wc[1]} {wc[2] / 1000}k {wc[3] / 1000}k");
    let List<List<f64>> bad = [[], [1.0, -1.0], [0.0, 0.0], [2.0, 0.0 / 0.0]];
    for ws in bad {
        match rand.Weighted.new(ws) {
            Ok(x) => print("accepted {x.len()} weights"),
            Err(e) => print("refused: {e}"),
        }
    }

    // shuffle and choose
    var List<int> deck = [];
    for i in 0..10 { ref deck.push(i); }
    ref r.shuffle(ref deck);
    print("shuffled: {deck}");
    var List<str> names = ["ann", "bo", "cy"];
    ref r.shuffle(ref names);
    let List<str> none = [];
    print("names: {names} choose {ref r.choose(names) ?? "-"} from empty {ref r.choose(none) ?? "-"}");
    var firsts = [0, 0, 0, 0];
    for i in 0..40000 {
        var List<int> xs = [0, 1, 2, 3];
        ref r.shuffle(ref xs);
        firsts[xs[0]] += 1;
    }
    var even = true;
    for c in firsts { if c < 9600 || c > 10400 { even = false; } }
    print("shuffle uniform: {even}");

    // points
    var inside = true;
    var on = true;
    var f64 sumX = 0.0;
    for i in 0..20000 {
        let a = ref r.inCircle(2.0);
        let b2 = ref r.onCircle(3.0);
        let c = ref r.inSphere(1.5);
        let d = ref r.onSphere(1.0);
        if a.length > 2.0 || c.length > 1.5 { inside = false; }
        if (b2.length - 3.0).abs() > 0.001 || (d.length - 1.0).abs() > 0.001 { on = false; }
        sumX += f64(d.x);
    }
    print("points: inside {inside} on surface {on} sphere mean x near 0 {sumX.abs() < 200.0}");
    let p = ref r.inCircle();
    let s = ref r.onSphere(2.0);
    print("first points: ({q(f64(p.x), 1e4)}, {q(f64(p.y), 1e4)}) ({q(f64(s.x), 1e4)}, {q(f64(s.y), 1e4)}, {q(f64(s.z), 1e4)})");
    var flat = true;
    for i in 0..1000 {
        let d = ref r.inDisc(vec3(1, 2, 3), vec3(0, 1, 1), 0.5);
        let rel = d - vec3(1, 2, 3);
        if (rel.dot(vec3(0, 1, 1).normalized)).abs() > 0.0001 || rel.length > 0.5 { flat = false; }
    }
    print("disc: flat and within radius {flat}");

    // the same seed, the same stream
    var a1 = rand.Rng.new(99);
    var a2 = rand.Rng.new(99);
    var same = true;
    for i in 0..1000 {
        if ref a1.next() != ref a2.next() { same = false; }
    }
    print("replay: {same}");
}
