// The complete program of wiki/Game-Math.md: keep the two in step, so the
// page's code is known to run as printed.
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
