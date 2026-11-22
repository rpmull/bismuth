# Game maths: noise, randomness and collision

Three modules cover the maths most games need beyond the prelude's
vectors: `std.noise` for terrain, textures and motion, `std.rand` for
seeded randomness and distributions, and `std.collision` for overlap
tests, ray casts and broadphases. They are written in Bismuth, compiled
with your program, their per-frame calls (sampling, tests, casts, queries
into your own list) allocate nothing, and none of them uses the
C library's maths: a seed gives the same terrain, the same loot rolls and
the same physics answers on Linux, Windows and macOS, at every
optimization level, which is what replays and lockstep multiplayer need.

The reference tables are in
[docs/stdlib.md](../docs/stdlib.md#rand); this page walks through them.

## A complete program

```bismuth
import std.collision;
import std.noise;
import std.rand;

struct Enemy {
    vec2 pos;
    int hp;
    int cell;      // its id in the grid
}

fn main() {
    var rng = rand.Rng.new(7);
    let wind = noise.Noise.new(7);

    // walls block sight; enemies spawn in a ring around the player
    let List<collision.Aabb2> walls = [
        collision.Aabb2.new(vec2(3, -1), vec2(4, 6)),
        collision.Aabb2.new(vec2(-6, -5), vec2(-5, 0)),
    ];
    let player = vec2(0, 0);
    var grid = collision.Grid<collision.Aabb2>.new(4.0);
    var List<Enemy> enemies = [];
    for i in 0..12 {
        let pos = player + ref rng.onCircle(f32(ref rng.range(3, 9)));
        let id = ref grid.insert(collision.Aabb2.around(pos, vec2(0.5)));
        ref enemies.push(Enemy { pos: pos, hp: ref rng.range(20, 40), cell: id });
    }

    // who is near, and who can see the player?
    var List<int> near = [];
    ref grid.query(collision.Aabb2.around(player, vec2(6)), ref near);
    var seen = 0;
    for e in enemies {
        let sight = collision.Ray2.new(e.pos, player - e.pos);
        var blocked = false;
        for w in walls {
            let hit = sight.cast(w, 1.0);    // only walls between: t up to 1
            if hit != null { blocked = true; }
        }
        if !blocked { seen += 1; }
    }
    print("{enemies.len} enemies, {near.len} within 6 m, {seen} can see the player");

    // a sword swing is a capsule; each enemy is a circle
    let swing = collision.Capsule2.new(player, player + vec2(0, -3), 1.0);
    var struck = 0;
    for i in 0..enemies.len {
        if swing.overlaps(collision.Circle.new(enemies[i].pos, 0.5)) {
            enemies[i].hp -= 25;
            struck += 1;
        }
    }
    print("the swing hits {struck}");

    // the wind gusts smoothly over time; loot is rolled by weight
    var StrBuf gusts = StrBuf.new();
    for t in 0..8 {
        let g = wind.fbm(f32(t) * 0.25, 0.5, noise.Fractal { octaves: 3 });
        ref gusts.write("{int((g + 1.0) * 4.5)}");
    }
    print("wind gusts: {ref gusts.take()}");
    let loot = rand.Weighted.new([70.0, 25.0, 5.0]).expect("weights");
    let names = ["coins", "potion", "sword"];
    var StrBuf drops = StrBuf.new();
    for i in 0..10 { ref drops.write("{names[loot.sample(ref rng)]} "); }
    print("drops: {ref drops.take()}");
}
```

```
12 enemies, 9 within 6 m, 10 can see the player
the swing hits 1
wind gusts: 42664355
drops: coins coins coins coins coins coins coins potion coins coins 
```

## Randomness

`rand.Rng.new(seed)` is a xoshiro256** generator; its methods take `ref`
because they advance it. Keep one per system that must replay (world
generation, AI, loot), seeded from the level or match, rather than sharing
the global one.

```bismuth
var rng = rand.Rng.new(1234);
let die = ref rng.range(1, 6);             // both ends included
let slot = ref rng.index(inventory.len);   // 0 to len - 1
let spread = ref rng.normal(0.0, 0.05);    // aim wobble, f64
let wait = ref rng.exponential(0.5);       // seconds until the next spawn, mean 2
let arrivals = ref rng.poisson(3.5);       // customers this minute
```

Integer ranges are unbiased: `below(n)` uses Lemire's multiply-and-reject
method rather than `%`, so `range(1, 6)` gives every face exactly the same
chance. `float()` has 53 random bits, `float32()` 24.

For loot tables and spawn lists, `rand.Weighted` builds an alias table
once and then picks in constant time however many entries it has:

```bismuth
let table = rand.Weighted.new([70.0, 25.0, 5.0])?;   // ! WeightError
let item = names[table.sample(ref rng)];
```

`shuffle(ref list)` and `choose(list)` work on any `List<T>`. For
positions there are `inCircle(r)` and `onCircle(r)` (`vec2`),
`inSphere(r)` and `onSphere(r)` (`vec3`), and `inDisc(center, normal, r)`
for a flat disc facing any way, such as a particle emitter's mouth. All
are uniform: over the disc or ball, or along the circle or the sphere's
surface.

## Noise

`noise.Noise.new(seed)` builds its tables once (about 1.3 KB); pass it by
`view` and sample it as often as you like.

| Noise | Looks like | Use it for |
|---|---|---|
| `perlin` | the classic gradient noise, slightly grid-aligned | anything, cheaply; repeats every 256 units |
| `simplex` | OpenSimplex2: smoother, no grid artefacts, no repeat | terrain, clouds, motion |
| `value` | blobs between random lattice values | cheap textures, retro looks |
| `cellular` | cells around random points | stone, scales, biomes, Voronoi maps |

Single octaves look soft; fractals stack octaves at rising frequency:

```bismuth
let shape = noise.Fractal { basis: noise.Basis.Simplex, octaves: 6, gain: 0.5 };
let height = n.fbm(x * 0.01, z * 0.01, shape);        // rolling hills, about [-1, 1]
let peaks = n.ridged(x * 0.01, z * 0.01, shape);      // mountain ridges, [0, 1]
let smoke = n.turbulence(x, y, t, shape);             // billows, [0, 1]
```

`cellular` returns a `Cell` with the distance to the nearest feature point
(`f1`), to the second nearest (`f2`) and a per-cell `id`. `f1` gives round
cells, `f2 - f1` thin walls between them, and `id` (or `value()`) a random
value per cell, for biome maps:

```bismuth
let c = n.cellular(x, y, noise.Metric.Manhattan, 0.8);
let crack = c.f2 - c.f1 < 0.05;
```

## Collision

Shapes are small structs, and every test is a method:

```bismuth
let player = collision.Circle.new(pos, 0.4);
let crate = collision.Aabb2.around(cratePos, vec2(0.5));
if player.overlaps(crate) { ... }

let ray = collision.Ray3.new(eye, forward);
let hit = ray.cast(collision.Sphere.new(target, 1.0), 100.0);   // Hit3?, within 100 units
if hit != null { print("hit at {ray.at(hit.t)} facing {hit.normal}"); }
```

| Want | Call |
|---|---|
| does A touch B? | `a.overlaps(b)` for boxes, circles, spheres, capsules, planes |
| nearest point on a shape | `shape.closestPoint(p)`; `segment.closestPoints(other)` |
| where does a ray hit? | `ray.cast(box, circle or sphere, segment, plane or triangle, maxT)` |
| do two segments cross? | `Segment2.intersect(other) : vec2?` |
| is a point inside a polygon? | `collision.pointInPolygon(poly, p)` |
| push two convex polygons apart | `collision.sat(a, b)` gives a `Contact2`; move `a` by `contact.mtv()` |

### Broadphases

Testing every pair of n objects costs n² tests. A broadphase finds the few
pairs worth testing:

- **`Grid<Aabb2>`** (or `Grid<Aabb3>`) files each box under every cell it
  touches. It is the simplest and fastest choice when objects are of
  similar size and spread over a bounded world: bullets, units, particles.
  `move` refiles a box only when it crosses into other cells.
- **`AabbTree<Aabb2>`** (or `Aabb3`) is a Box2D-style dynamic tree. It copes
  with objects of any size and unbounded worlds. Each leaf stores its box
  grown by a margin, so an object that moves a little doesn't touch the
  tree at all (`move` returns false).

Both give out int ids and fill a list you own, so a frame's queries
allocate nothing once the list has grown:

```bismuth
var tree = collision.AabbTree<collision.Aabb3>.new(0.2);
let id = ref tree.insert(body.bounds(), bodyIndex);
// every frame
ref tree.move(id, body.bounds());
ref near.clear();
ref tree.query(body.bounds(), ref near);
for other in near { let j = tree.data(other); ... }
```

## Determinism

Floating-point maths is only reproducible when every step is. These
modules use `+ - * /` and square roots, which IEEE 754 defines exactly,
and their own `ln` and `exp`, never `sin`, `log` or `pow` from the C
library, whose last bits differ between glibc, the Windows runtime and
Apple's. bic does not fuse multiplies and adds, so the same seed gives
bit-identical results on every platform and optimization level. Keep your
own simulation code to the same rule if it must replay.
