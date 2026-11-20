// The complete program of wiki/Inheritance-and-Components.md: keep the
// two in step, so the page's code is known to run as printed.

struct Component {
    int  entity;
    bool started = false;

    virtual fn start(ref self) { }
    virtual fn update(ref self, f32 dt) { }
    virtual fn name(view self) : str;      // required: every component names itself

    // not virtual: the same for every component, and it calls the hooks
    fn tick(ref self, f32 dt) {
        if !self.started {
            ref self.start();
            self.started = true;
        }
        ref self.update(dt);
    }
}

struct Health : Component {
    int hp = 100;
    fn name(view self) : str { "health" }
    fn hit(ref self, int dmg) { self.hp -= dmg; }
}

struct Poison : Component {
    int ticks = 3;
    fn name(view self) : str { "poison" }
    fn start(ref self) { print("poison takes hold of {self.entity}"); }
    fn update(ref self, f32 dt) {
        if self.ticks > 0 {
            self.ticks -= 1;
            print("  poison ticks, {self.ticks} left");
        }
    }
}

struct Spinner : Component {
    f32 angle = 0.0;
    f32 speed = 90.0;
    fn name(view self) : str { "spinner" }
    fn update(ref self, f32 dt) { self.angle += self.speed * dt; }
}

// a spinner that turns twice as fast: it keeps Spinner's name
struct Turbo : Spinner {
    int frames = 0;
    fn update(ref self, f32 dt) {
        ref super.update(dt * 2.0);
        self.frames += 1;
    }
}

// the first component of type T (or extending it), like GetComponent<T>()
fn firstOf<T: Component>(view List<Shared<Component>> scene) : Shared<T>? {
    for c in scene {
        let t = c as T;
        if t != null { return t; }
    }
    null
}

fn main() {
    var List<Shared<Component>> scene = [];
    ref scene.push(new Health { entity: 1 });
    ref scene.push(new Poison { entity: 1 });
    ref scene.push(new Turbo { entity: 2 });

    for frame in 0..4 {
        for c in scene { ref c.tick(0.5); }
    }

    var h = firstOf<Health>(scene);
    if h != null {
        ref h.hit(30);
        print("health {h.hp}");
    }
    let s = firstOf<Spinner>(scene);
    if s != null { print("{s.name()} at {s.angle:.1} degrees"); }
    for c in scene { print("{c.name()} on {c.entity}: spinner? {c is Spinner}"); }
}
