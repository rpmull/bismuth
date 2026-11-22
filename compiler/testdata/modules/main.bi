// Modules: a sibling module and a dotted one in a subdirectory.

import util;
import geo.shapes;
import geo.cyca;
import geo.cycb;

fn main() {
    let r = shapes.Rect { w: 3, h: 4 };
    let sq = shapes.square(5);
    print("{shapes.area(r)} {shapes.area(sq)} {util.clamp(r.w * 100, 0, 255)} {util.clamp(-4, 0, 9)}");
    print("{util.GREETING}, {util.LIMIT} {shapes.Kind.Square} {shapes.kindOf(r)}");
    var counter = util.Counter { n: 0 };
    ref counter.hit();
    ref counter.hit();
    print("hits {counter.n} {util.Counter.zero().n}");
    let a = cyca.A { v: 21 };
    print("cycle {a.twice()}");
}
