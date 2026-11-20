// std.collision broadphases: a Grid of 2D boxes and an AabbTree of 3D
// boxes, checked against brute force while boxes are inserted, moved and
// removed.
import std.collision;
import std.rand;

fn box2(ref rand.Rng r) : collision.Aabb2 {
    let p = vec2(f32(ref r.range(0, 1000)) * 0.1, f32(ref r.range(0, 1000)) * 0.1);
    let s = vec2(f32(ref r.range(1, 40)) * 0.1, f32(ref r.range(1, 40)) * 0.1);
    collision.Aabb2.new(p, p + s)
}

fn box3(ref rand.Rng r) : collision.Aabb3 {
    let p = vec3(f32(ref r.range(0, 1000)) * 0.1, f32(ref r.range(0, 1000)) * 0.1, f32(ref r.range(0, 1000)) * 0.1);
    let s = vec3(f32(ref r.range(1, 60)) * 0.1, f32(ref r.range(1, 60)) * 0.1, f32(ref r.range(1, 60)) * 0.1);
    collision.Aabb3.new(p, p + s)
}

// same reports whether two id lists hold the same ids, in any order.
fn same(view List<int> a, view List<int> b) : bool {
    if a.len != b.len { return false; }
    let x = a.sorted();
    let y = b.sorted();
    for i in 0..x.len {
        if x[i] != y[i] { return false; }
    }
    true
}

fn main() {
    var r = rand.Rng.new(2024);

    // grid: ids are slots in boxes; removed ones are marked
    var grid = collision.Grid<collision.Aabb2>.new(5.0);
    var List<collision.Aabb2> boxes = [];
    var List<bool> alive = [];
    for i in 0..400 {
        let b = box2(ref r);
        let id = ref grid.insert(b);
        if id != boxes.len { print("unexpected id {id}"); }
        ref boxes.push(b);
        ref alive.push(true);
    }
    for i in 0..100 {
        let id = i * 4;
        ref grid.remove(id);
        alive[id] = false;
    }
    for i in 0..200 {
        let id = i * 2 + 1;
        let b = box2(ref r);
        ref grid.move(id, b);
        boxes[id] = b;
    }
    // reinserting reuses removed ids
    var reused = 0;
    for i in 0..20 {
        let b = box2(ref r);
        let id = ref grid.insert(b);
        if !alive[id] { reused += 1; }
        boxes[id] = b;
        alive[id] = true;
    }
    var List<int> got = [];
    var mismatches = 0;
    var found = 0;
    for k in 0..300 {
        let qb = box2(ref r).grown(2.0);
        ref got.clear();
        ref grid.query(qb, ref got);
        var List<int> want = [];
        for id in 0..boxes.len {
            if alive[id] && boxes[id].overlaps(qb) { ref want.push(id); }
        }
        if !same(got, want) { mismatches += 1; }
        found += got.len;
    }
    print("grid: {grid.len()} boxes, {reused} ids reused, {found} hits in 300 queries, {mismatches} mismatches");

    // tree: entries keep the index of their box as data
    var tree = collision.AabbTree<collision.Aabb3>.new(0.5);
    var List<collision.Aabb3> b3 = [];
    var List<int> ids = [];
    for i in 0..500 {
        let b = box3(ref r);
        ref b3.push(b);
        ref ids.push(ref tree.insert(b, i));
    }
    tree.validate();
    let h0 = tree.height();
    for i in 0..150 { ref tree.remove(ids[i * 3]); ids[i * 3] = -1; }
    tree.validate();
    var reinserted = 0;
    for i in 0..500 {
        if ids[i] < 0 { continue; }
        // small moves stay inside the fat box; every fifth jumps far
        let jump = i % 5 == 0;
        let d = jump ? vec3(f32(ref r.range(-200, 200)) * 0.1, 3.0, -2.0) : vec3(0.1, -0.2, 0.15);
        let b = collision.Aabb3.new(b3[i].min + d, b3[i].max + d);
        if ref tree.move(ids[i], b) { reinserted += 1; }
        b3[i] = b;
    }
    tree.validate();
    var tmis = 0;
    var tfound = 0;
    var extra = 0;
    for k in 0..300 {
        let qb = box3(ref r).grown(3.0);
        ref got.clear();
        ref tree.query(qb, ref got);
        var List<int> hit = [];
        for id in got {
            if !tree.fatBox(id).overlaps(qb) { tmis += 1; }
            let i = tree.data(id);
            if b3[i].overlaps(qb) { ref hit.push(i); } else { extra += 1; }
        }
        var List<int> want = [];
        for i in 0..500 {
            if ids[i] >= 0 && b3[i].overlaps(qb) { ref want.push(i); }
        }
        if !same(hit, want) { tmis += 1; }
        tfound += hit.len;
    }
    print("tree: {tree.len()} entries, height {h0} then {tree.height()}, {reinserted} moves reinserted, {tfound} hits, {extra} fat-box extras, {tmis} mismatches");
}
