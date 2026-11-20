// Struct inheritance and virtual methods: a small script-component system.
// Components share fields and hooks through Component; the scene holds
// them as Shared<Component> and calls the hooks, which dispatch to each
// script's own.

struct Component {
    int  entity;
    bool enabled = true;
    int  ticks   = 0;

    virtual fn start(ref self) { }
    virtual fn update(ref self, f32 dt) { }
    virtual fn name(view self) : str;          // required: every script names itself

    // not virtual: the same for every component, and it calls the hooks
    fn tick(ref self, f32 dt) {
        if self.ticks == 0 { ref self.start(); }
        ref self.update(dt);
        self.ticks += 1;
    }

    fn describe(view self) : str { "{self.name()}#{self.entity}" }
}

struct Spinner : Component {
    f32 speed = 90.0;
    f32 angle = 0.0;

    fn update(ref self, f32 dt) { self.angle += self.speed * dt; }
    fn name(view self) : str { "spinner" }
}

struct Mover : Component {
    vec3 pos = vec3(0);
    vec3 vel;
    str  label;

    fn start(ref self) { print("{self.label} starts at {self.pos:.1}"); }
    fn update(ref self, f32 dt) { self.pos += self.vel * dt; }
    fn name(view self) : str { "mover:{self.label}" }
    fn drop(ref self) { print("drop mover {self.label}"); }
}

// a level below Mover: keeps Mover's name, extends its start and update
struct Bouncer : Mover {
    int bounces = 0;

    fn start(ref self) {
        ref super.start();
        print("  and bounces");
    }

    fn update(ref self, f32 dt) {
        ref super.update(dt);
        if self.pos.y < 0.0 {
            self.pos = vec3(self.pos.x, -self.pos.y, self.pos.z);
            self.vel = vec3(self.vel.x, -self.vel.y, self.vel.z);
            self.bounces += 1;
        }
    }

    fn drop(ref self) { print("drop bouncer after {self.bounces} bounce(s)"); }
}

fn firstOf<T: Component>(view List<Shared<Component>> cs) : Shared<T>? {
    for c in cs {
        let t = c as T;
        if t != null { return t; }
    }
    null
}

fn spin(view Component c) : str { "{c.describe()} is a spinner: {c is Spinner}" }

fn report(view List<Shared<Component>> scene) {
    for c in scene { print("{c.describe()} after {c.ticks} ticks"); }
    let s = scene[0] as Spinner;
    if s != null { print("spinner angle {s.angle:.1}"); }
    for c in scene {
        let m = c as Mover;
        if m != null { print("{m.label} at {m.pos:.1}"); }
    }
    print("is Mover: {scene[0] is Mover} {scene[1] is Mover} {scene[2] is Mover}");
    print("is Bouncer: {scene[1] is Bouncer} {scene[2] is Bouncer}");
    let fm = firstOf<Mover>(scene);
    let fb = firstOf<Bouncer>(scene);
    let a = fm?.label ?? "none";
    let b = fb?.label ?? "none";
    print("first mover {a}, first bouncer {b}");
}

// a family that can be built at every level
struct Shape {
    str tag;
    virtual fn area(view self) : f32 { 0.0 }
    fn plain(self) : f32 { self.area() }        // a copy is exactly a Shape
}

struct Square : Shape {
    f32 side;
    fn area(view self) : f32 { self.side * self.side }
}

fn areaOf(view Shape s) : f32 { s.area() }
fn retag(ref Shape s) { s = Shape { tag: "retagged" }; }

// plain data reuse: no virtual methods, no vtable
struct Point {
    f32 x;
    f32 y;
    fn sum(view self) : f32 { self.x + self.y }
}

struct Named : Point { str name; }

fn len2(view Point p) : f32 { p.x * p.x + p.y * p.y }
fn moveRight(ref Point p) { p.x += 1.0; }

// methods in a struct's body, static ones included
struct Counter {
    int n = 0;
    fn bump(ref self) { self.n += 1; }
    fn make(int start) : Counter { Counter { n: start } }
}

fn main() {
    var List<Shared<Component>> scene = [];
    ref scene.push(new Spinner { entity: 1 });
    ref scene.push(new Mover { entity: 2, vel: vec3(1, 0, 0), label: "cart" });
    ref scene.push(new Bouncer { entity: 3, pos: vec3(0, 1, 0), vel: vec3(0, -4, 0), label: "ball" });
    for frame in 0..3 {
        for c in scene {
            if c.enabled { ref c.tick(0.5); }
        }
    }
    report(scene);

    let sp = Spinner { entity: 9 };
    print(spin(sp));

    var sq = Square { tag: "sq", side: 3.0 };
    print("area {areaOf(sq):.1}, sliced {sq.plain():.1}");
    retag(ref sq);
    print("{sq.tag} keeps area {sq.area():.1}");
    let Shared<Shape> shared = new Square { tag: "big", side: 4.0 };
    print("{shared.tag}: {shared.area():.1}, square {shared is Square}");

    var n = Named { x: 3.0, y: 4.0, name: "corner" };
    moveRight(ref n);
    print("{n.name} at {n.x:.1}, {n.y:.1}, len2 {len2(n):.1}, sum {n.sum():.1}");

    var k = Counter.make(5);
    ref k.bump();
    print("counter {k.n}");
}
