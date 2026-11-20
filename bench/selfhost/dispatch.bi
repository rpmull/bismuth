// dispatch.bi in the self-hosted subset: there are no virtual methods, so
// each component carries its kind and update matches on it.
enum Kind { Adder, Mixer, Hasher, Decay }

struct Comp {
    Kind kind;
    int state;
    int rate = 7;
}

fn update(ref Comp c, int t) {
    match c.kind {
        Adder => { c.state += t; },
        Mixer => { c.state = c.state ^ (t * 3); },
        Hasher => { c.state = (c.state * 31 + t) & 0xFFFFFFFF; },
        Decay => { c.state -= c.rate; },
    }
}

fn main() {
    var comps = List<Comp>();
    var seed = 12345;
    for i in 0..1000 {
        seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
        let k = (seed >> 16) % 4;
        let kind = match k { 0 => Kind.Adder, 1 => Kind.Mixer, 2 => Kind.Hasher, _ => Kind.Decay };
        ref comps.push(Comp { kind: kind, state: i });
    }
    for t in 0..20000 {
        var i = 0;
        while i < comps.len() {
            update(ref comps[i], t);
            i += 1;
        }
    }
    var sum = 0;
    for c in comps { sum += c.state; }
    print("{sum}");
}
