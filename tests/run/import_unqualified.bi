// The types of an imported module may be named without its prefix
// (Entity as imptypes_a.Entity): in type positions, struct literals,
// static calls, enum variants, conversions-style calls and generic
// bounds. The module's own names and the prelude's win, and a name two
// imports have needs its prefix (tests/errors/import_ambiguous.bi).
import testdata.imptypes_a;
import testdata.imptypes_b as b;

struct Point { str label; }

fn describe(view Entity e) : str { "{e.name} on {e.team}" }

fn nameOf<T: Entity>(view T e) : str { e.name }

fn main() {
    let ann = Entity.new("ann");
    let bob = Entity { name: "bob", team: Team.Blue };
    let imptypes_a.Entity same = bob;            // one type, both spellings
    var List<Entity> all = [ann, same];
    let p = Player { name: "cy", score: 3 };
    print("{describe(ann)}; {describe(bob)}; {all.len()}; {nameOf(p)} {p.score}");

    let team = Team.Blue;
    let label = match team {
        Red => "red",
        Blue => "blue",
    };
    let Box<int> bx = Box<int> { value: 7 };
    let s = Size { w: 2, h: 3 };
    print("{label} {bx.value} {s.w * s.h}");

    let a = imptypes_a.Tag { text: "t" };
    let t = b.Tag { id: 4 };
    let here = Point { label: "mine" };
    let Angle turn = 90.deg;
    print("{a.text} {t.id} {here.label} {turn.degrees():.0}");
}
