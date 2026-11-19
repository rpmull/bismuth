// Field paths are narrowed only where nothing else can change them.
// error: 13:41: error: t.target may be null
// error: 18:41: error: h.target may be null
// error: 22:23: error: t.target may be null
// error: 28:23: error: t.target may be null
// error: 32:50: error: u.target may be null
struct Enemy { str name; }
struct Turret { Enemy? target; }

fn reset(ref Turret t) { t.target = null; }

fn retarget(ref Turret t) {
    if t.target != null { print(t.target.name); }   // a ref param may alias storage a call can change
}

fn main() {
    let h = new Turret { target: Enemy { name: "a" } };
    if h.target != null { print(h.target.name); }   // through a Shared handle: other handles
    var t = Turret { target: Enemy { name: "b" } };
    if t.target != null {
        reset(ref t);
        print(t.target.name);                        // t passed by ref in the region
    }
    retarget(ref t);
    if t.target != null {
        print("x");
        t = Turret { target: null };
        print(t.target.name);                        // t assigned in the region
    }
    var u = Turret { target: Enemy { name: "c" } };
    let clear = () => { u.target = null; };
    if u.target != null { clear(); print(u.target.name); }   // a lambda assigns u
}
