// Game maths from the standard library: an island from fractal noise,
// trees scattered with weighted random choice, and a ray cast against
// their bounding circles.
//
//   bic run terrain.bi

import std.noise;
import std.rand;
import std.collision;

const W = 48;
const H = 16;

fn main() {
    let n = noise.Noise.new(7);
    let shape = noise.Fractal { octaves: 4, gain: 0.5 };

    // height: fbm, pulled down towards the edges so the land is an island
    var List<f32> height = [];
    for y in 0..H {
        for x in 0..W {
            let u = f32(x) / f32(W) * 2.0 - 1.0;
            let v = f32(y) / f32(H) * 2.0 - 1.0;
            let edge = u * u + v * v;
            ref height.push(n.fbm(f32(x) * 0.09, f32(y) * 0.18, shape) * 0.8 + 0.4 - edge * 0.9);
        }
    }

    // trees on land: a pine, an oak or a bush, by weight
    var rng = rand.Rng.new(42);
    let kinds = ['P', 'O', '*'];
    let pick = rand.Weighted.new([2.0, 1.0, 3.0]).expect("weights");
    var List<collision.Circle> trees = [];
    var List<char> map = [];
    for i in 0..W * H {
        let h = height[i];
        var c = h < 0.0 ? '~' : (h < 0.08 ? '.' : (h < 0.35 ? ',' : '^'));
        if c == ',' && ref rng.chance(0.12) {
            c = kinds[pick.sample(ref rng)];
            ref trees.push(collision.Circle.new(vec2(f32(i % W) + 0.5, f32(i / W) + 0.5), 0.4));
        }
        ref map.push(c);
    }

    // an arrow flies east along the middle row: the first tree it meets
    let arrow = collision.Ray2.new(vec2(0, f32(H / 2) + 0.5), vec2(1, 0));
    var f32 nearest = 1e9;
    for t in trees {
        let hit = arrow.cast(t);
        if hit != null && hit.t < nearest { nearest = hit.t; }
    }
    if nearest < 1e9 { map[(H / 2) * W + int(nearest)] = 'X'; }

    for y in 0..H {
        var b = StrBuf.new();
        for x in 0..W { ref b.writeChar(map[y * W + x]); }
        print(ref b.take());
    }
    let land = height.countWhere(h => h >= 0.0);
    print("land {land * 100 / (W * H)}%, {trees.len} trees, arrow stops at x = {nearest < 1e9 ? int(nearest) : -1}");
}
