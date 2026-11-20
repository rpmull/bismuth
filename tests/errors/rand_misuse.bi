// error: Weighted ! WeightError has no method sample
// error: parameter r takes a reference: pass `ref r`
// error: normal mutates r: mark the call with ref
import std.rand;

fn main() {
    var r = rand.Rng.new(1);
    let w = rand.Weighted.new([1.0, 2.0]);      // a result: handle the WeightError first
    let i = w.sample(ref r);
    let j = rand.Weighted.new([1.0]).expect("w").sample(r);
    let k = r.normal();
}
