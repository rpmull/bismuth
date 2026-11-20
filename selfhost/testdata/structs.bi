// Structs, methods, value semantics, ref and view.

struct Vec2 {
    int x;
    int y;

    fn add(view self, view Vec2 o) : Vec2 { Vec2 { x: self.x + o.x, y: self.y + o.y } }
    fn scale(ref self, int k) {
        self.x *= k;
        self.y *= k;
    }
    fn lenSq(self) : int { self.x * self.x + self.y * self.y }
}

struct Body {
    str name;
    Vec2 pos;
    Vec2 vel = Vec2 { x: 0, y: 0 };
    List<int> history;
    int mass = 1;
}

impl Body {
    fn make(str name, int x, int y) : Body {
        Body { name: name, pos: Vec2 { x: x, y: y }, history: List<int>() }
    }

    fn step(ref self) {
        self.pos = self.pos.add(self.vel);
        ref self.history.push(self.pos.x);
    }

    fn describe(view self) : str { "{self.name}@({self.pos.x},{self.pos.y}) m={self.mass} h={self.history.len()}" }
}

struct World {
    List<Body> bodies;
    int ticks;
}

fn tick(ref World w) {
    var i = 0;
    while i < w.bodies.len() {
        ref w.bodies[i].step();
        i += 1;
    }
    w.ticks += 1;
}

fn reset(ref Body b) {
    b = Body.make("reset", 0, 0);
}

fn heavier(Body b) : Body {
    b.mass += 10;
    b
}

fn sumX(view List<Body> bs) : int {
    var t = 0;
    for b in bs { t += b.pos.x; }
    t
}

fn main() {
    var a = Body.make("a", 1, 2);
    a.vel = Vec2 { x: 3, y: -1 };
    var w = World { bodies: List<Body>(), ticks: 0 };
    ref w.bodies.push(a);
    ref w.bodies.push(Body.make("b", 10, 10));
    w.bodies[1].vel.x = -2;
    tick(ref w);
    tick(ref w);
    for b in w.bodies { print(b.describe()); }
    print("a unchanged: {a.describe()}");

    var copy = w.bodies[0];
    ref copy.step();
    copy.name = "copy";
    print("{copy.describe()} vs {w.bodies[0].describe()}");

    let h = heavier(copy);
    print("heavier {h.mass} original {copy.mass}");

    reset(ref copy);
    print("after reset {copy.describe()}");

    var v = Vec2 { x: 2, y: 3 };
    ref v.scale(4);
    print("v {v.x} {v.y} lenSq {v.lenSq()} sumX {sumX(w.bodies)} ticks {w.ticks}");

    var grid = List<List<int>>();
    var r = 0;
    while r < 3 {
        var row = List<int>();
        var c = 0;
        while c < 4 {
            ref row.push(r * 10 + c);
            c += 1;
        }
        ref grid.push(row);
        r += 1;
    }
    var g2 = grid;
    g2[1][2] = 99;
    ref g2[0].push(7);
    print("grid {grid[1][2]} {grid[0].len()} g2 {g2[1][2]} {g2[0].len()}");
    ref grid.truncate(1);
    print("grid rows {grid.len()} g2 rows {g2.len()}");
    ref g2.clear();
    print("g2 rows {g2.len()} empty {g2.isEmpty()}");
}
