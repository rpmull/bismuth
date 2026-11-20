// Virtual calls: 1000 components of four kinds in pseudo-random order,
// each updated 20000 times through its vtable (20M dynamic calls).
struct Comp {
    int state;
    virtual fn update(ref self, int t) { }
}

struct Adder : Comp {
    fn update(ref self, int t) { self.state += t; }
}

struct Mixer : Comp {
    fn update(ref self, int t) { self.state = self.state ^ (t * 3); }
}

struct Hasher : Comp {
    fn update(ref self, int t) { self.state = (self.state * 31 + t) & 0xFFFFFFFF; }
}

struct Decay : Comp {
    int rate = 7;
    fn update(ref self, int t) { self.state -= self.rate; }
}

fn main() {
    var List<Shared<Comp>> comps = [];
    var seed = 12345;
    for i in 0..1000 {
        seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
        let k = (seed >> 16) % 4;
        if k == 0 {
            ref comps.push(new Adder { state: i });
        } else if k == 1 {
            ref comps.push(new Mixer { state: i });
        } else if k == 2 {
            ref comps.push(new Hasher { state: i });
        } else {
            ref comps.push(new Decay { state: i });
        }
    }
    for t in 0..20000 {
        for c in comps { ref c.update(t); }
    }
    var sum = 0;
    for c in comps { sum += c.state; }
    print("{sum}");
}
