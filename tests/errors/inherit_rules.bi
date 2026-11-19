// What struct inheritance and virtual methods refuse.
// error: cannot build a Component: name is required (declared in Component without a body) and Component doesn't define it
// error: Bad.update does not match Component.update: parameter dt is f64, not f32
// error: Hider.describe replaces Component.describe, which is not virtual
// error: field entity is already in Component, which Clash extends
// error: virtual fn helper takes view self or ref self, not a copy
// error: Plain2 extends Plain, which has no virtual methods, so Plain2 can't add any
// error: Spinner.name overrides Component.name, so it needs a body
// error: super is only valid in methods of a struct that extends another
// error: Component.name is required and has no body to call
// error: type mismatch: expected Component, got Ok
// error: as needs a Shared handle
// error: is needs a struct with virtual methods (or a Shared handle to one); p is Plain
struct Component {
    int entity;
    virtual fn update(ref self, f32 dt) { }
    virtual fn name(view self) : str;
    fn describe(view self) : str { self.name() }
}

struct Bad : Component {
    fn update(ref self, f64 dt) { }
    fn name(view self) : str { "bad" }
}

struct Hider : Component {
    fn name(view self) : str { "hider" }
    fn describe(view self) : str { "hidden" }
}

struct Clash : Component {
    int entity;
    fn name(view self) : str { "clash" }
}

struct Copier {
    virtual fn helper(self) { }
}

struct Plain { int x; }
struct Plain2 : Plain {
    virtual fn go(view self) { }
}

struct Spinner : Component {
    virtual fn name(view self) : str;
}

struct Ok : Component {
    fn name(view self) : str { super.name() }
}

fn notAMethod() { super.update(1.0); }

fn main() {
    let c = Component { entity: 1 };
    let Component byValue = Ok { entity: 2 };
    let o = Ok { entity: 3 };
    let s = o as Ok;
    let p = Plain { x: 1 };
    let q = p is Ok;
}
