// Script components: a base struct with hooks, scripts that extend it,
// and a scene of Shared<Component> handles calling them.
struct Component {
    int entity;
    virtual fn update(ref self, f32 dt) { }      // a hook with a default
    virtual fn name(view self) : str;            // required
    fn describe(view self) : str { "{self.name()}#{self.entity}" }
}

struct Spinner : Component {
    f32 angle = 0.0;
    fn update(ref self, f32 dt) { self.angle += 90.0 * dt; }
    fn name(view self) : str { "spinner" }
}

struct Timer : Component {
    f32 left;
    fn update(ref self, f32 dt) {
        self.left -= dt;
        if self.left <= 0.0 {
            print("timer {self.entity} rings");
            self.left = 1.0;
        }
    }
    fn name(view self) : str { "timer" }
}

fn main() {
    var List<Shared<Component>> scene = [];
    ref scene.push(new Spinner { entity: 1 });
    ref scene.push(new Timer { entity: 2, left: 0.6 });
    for frame in 0..4 {
        for c in scene { ref c.update(0.25); }
    }
    for c in scene { print(c.describe()); }
    let s = scene[0] as Spinner;
    if s != null { print("angle {s.angle:.1}"); }
}
