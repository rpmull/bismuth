// Temporaries: a for loop's iterator may read temporaries of its own
// expression (they live until the loop ends), and a value unwrapped with
// ? or ! can be used directly as an argument or receiver. Tracked counts
// live values, so every block must end at 0.
import std.linq;

fn live() : *int unsafe { mem.cast<int>(core.static<[1]int>("test.live")) }

struct Tracked {
    int id;
}

impl Tracked {
    fn make(int id) : Tracked {
        unsafe { live()[0] += 1; }
        Tracked { id: id }
    }

    fn drop(ref self) unsafe { if self.id != 0 { live()[0] -= 1; } }

    fn clone(view self) : Tracked unsafe {
        live()[0] += 1;
        Tracked { id: self.id }
    }
}

fn liveCount() : int { unsafe { live()[0] } }

enum E { Bad }

fn scores(bool ok) : Map<str, int> ! E {
    if !ok { return E.Bad; }
    var m = Map<str, int>();
    ref m.set("a", 1);
    ref m.set("b", 2);
    m
}

fn items(int n) : List<Tracked> {
    var r = List<Tracked>();
    for i in 1..=n { ref r.push(Tracked.make(i)); }
    r
}

fn maybeItems(int n) : List<Tracked>? { n > 0 ? items(n) : null }

fn total(view Map<str, int> m) : int {
    var t = 0;
    for k, v in m { t += v; }
    t
}

fn iterOf(view Map<str, int> m) : MapIter<str, int> { m.iter() }

fn sumVia(bool ok) : int ! E {
    var n = 0;
    for k, v in iterOf(scores(ok)?) { n += v; }
    n
}

fn keyCount(bool ok) : int ! E { (scores(ok)?).keys().len }

fn main() {
    // the iterator reads a temporary List or Map
    var words = List<str>();
    for w in "x y z".split(" ").query().reverse() { ref words.push(w); }
    print("reversed {words}");
    var seen = 0;
    for k, v in scores(true).or(Map<str, int>()).iter() { seen += v; }
    print("map iter over a temporary: {seen}");
    for round in 0..3 {
        var ids = 0;
        for t in items(4).query().where(t => t.id % 2 == 0) {
            if t.id == 4 { break; }
            ids += t.id;
        }
        print("round {round}: {ids}, live {liveCount()}");
    }
    print("after loops: live {liveCount()}");

    // ? and ! results used in place
    print("total {total(scores(true).or(Map<str, int>()))} via ? {sumVia(true)} {sumVia(false).isErr()}");
    print("receiver {keyCount(true)} {keyCount(false).isErr()}");
    print("unwrap {maybeItems(3)!.len} {maybeItems(2)!.query().count()}");
    print("end: live {liveCount()}");
}
