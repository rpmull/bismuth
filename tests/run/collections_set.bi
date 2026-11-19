// collections: Set, BitSet, Counter and MultiMap.
import std.collections;

struct Pt { int x; int y; }

fn sortedInts(view collections.Set<int> s) : List<int> { s.toList().sorted() }

fn main() {
    // ---- Set
    var s = collections.Set<int>();
    print("empty {s.len()} {s.isEmpty()} has1 {s.has(1)}");
    print("add {ref s.add(3)} {ref s.add(1)} {ref s.add(3)} {ref s.add(2)} len {s.len()}");
    print("has {s.has(1)} {s.contains(2)} {s.has(7)}");
    print("remove {ref s.remove(1)} {ref s.remove(1)} len {s.len()} sorted {sortedInts(s)}");
    for i in 0..100 { ref s.add(i * 7); }
    print("grown len {s.len()} has 693 {s.has(693)} has 694 {s.has(694)}");
    var removed = 0;
    for i in 0..100 { if ref s.remove(i * 7) { removed += 1; } }
    print("removed {removed} left {sortedInts(s)}");
    // churn through tombstones: the table must not fill up
    for round in 0..50 {
        for i in 0..20 { ref s.add(1000 + i); }
        for i in 0..20 { ref s.remove(1000 + i); }
    }
    print("after churn {sortedInts(s)} len {s.len()}");

    let List<int> la = [1, 2, 3, 4, 5];
    let List<int> lb = [4, 5, 6, 7];
    let a = collections.Set<int>.fromList(la);
    let b = collections.Set<int>.fromList(lb);
    print("union {sortedInts(a.union(b))}");
    print("intersect {sortedInts(a.intersect(b))}");
    print("difference {sortedInts(a.difference(b))} {sortedInts(b.difference(a))}");
    print("symmetric {sortedInts(a.symmetricDifference(b))}");
    let List<int> lsmall = [2, 4];
    let small = collections.Set<int>.fromList(lsmall);
    print("subset {small.isSubset(a)} {a.isSubset(small)} {small.isSubset(b)} superset {a.isSuperset(small)}");
    let List<int> lfar = [100, 200];
    print("disjoint {a.isDisjoint(collections.Set<int>.fromList(lfar))} {a.isDisjoint(b)}");
    var c = a.clone();
    print("equals {c.equals(a)} {a.equals(b)}");
    ref c.add(99);
    print("clone is separate: {c.len()} vs {a.len()} equals {c.equals(a)}");
    var d = collections.Set<int>();
    ref d.addAll(a);
    ref d.addAll(b);
    print("addAll {sortedInts(d)}");
    ref d.clear();
    print("cleared {d.len()} {d.has(1)}; reuse {ref d.add(1)} {d.len()}");
    var total = 0;
    for x in a { total += x; }
    print("iterate sum {total}");

    var words = collections.Set<str>();
    for w in "the cat and the hat and the bat".split(" ") { ref words.add(w); }
    print("words {words.len()}: {words.toList().sorted()}");
    let one = collections.Set<str>.fromList(["solo"]);
    print("format {one} {collections.Set<int>()}");

    var pts = collections.Set<Pt>();
    ref pts.add(Pt { x: 1, y: 2 });
    ref pts.add(Pt { x: 1, y: 2 });
    ref pts.add(Pt { x: 2, y: 1 });
    print("struct elements {pts.len()} has {pts.has(Pt { x: 2, y: 1 })} {pts.has(Pt { x: 3, y: 3 })}");

    // ---- BitSet
    var bits = collections.BitSet();
    print("bits empty {bits.isEmpty()} count {bits.count()} first {bits.first()} last {bits.last()}");
    print("add {ref bits.add(3)} {ref bits.add(64)} {ref bits.add(3)} {ref bits.add(200)} {ref bits.add(0)}");
    print("bits {bits} count {bits.count()} len {bits.len()} cap {bits.capacity()}");
    print("has {bits.has(3)} {bits.has(4)} {bits.contains(200)} {bits.has(10000)} {bits.has(-1)}");
    print("first {bits.first()} last {bits.last()}");
    print("remove {ref bits.remove(64)} {ref bits.remove(64)} {ref bits.remove(5000)} -> {bits}");
    ref bits.toggle(5);
    ref bits.toggle(3);
    print("toggled {bits}");
    var even = collections.BitSet.withCapacity(32);
    var odd = collections.BitSet();
    for i in 0..20 { if i % 2 == 0 { ref even.add(i); } else { ref odd.add(i); } }
    let List<int> lp = [2, 3, 5, 7, 11, 13, 17, 19, 129];
    let primes = collections.BitSet.fromList(lp);
    print("even {even} cap {even.capacity()}");
    print("union count {even.union(odd).count()} intersect {even.intersect(odd)}");
    print("odd primes {odd.intersect(primes)} even primes {even.intersect(primes)}");
    print("primes - odd {primes.difference(odd)} xor {even.symmetricDifference(primes)}");
    var acc = collections.BitSet();
    ref acc.unionWith(primes);
    ref acc.intersectWith(odd);
    print("in place {acc} subset {acc.isSubset(odd)} {odd.isSubset(acc)}");
    ref acc.differenceWith(primes);
    print("emptied {acc} {acc.isEmpty()} equals new {acc.equals(collections.BitSet())}");
    ref acc.symmetricDifferenceWith(even);
    print("xor in {acc.count()} equals even {acc.equals(even)}");
    var bc = primes.clone();
    ref bc.add(1);
    print("clone {bc.count()} vs {primes.count()} list {bc.toList()}");
    ref bc.clear();
    print("clear {bc.count()} {bc.first()}");
    print("popCount {collections.popCount(0xff)} {collections.popCount(0)} trailingZeros {collections.trailingZeros(8)} {collections.trailingZeros(0)}");

    // ---- Counter
    var cnt = collections.Counter<str>();
    for w in "a b a c b a d".split(" ") { ref cnt.add(w); }
    print("counter {cnt} len {cnt.len()} total {cnt.total()}");
    print("get a {cnt.get("a")} z {cnt.get("z")} has {cnt.has("d")}");
    print("mostCommon 2 {cnt.mostCommon(2)}");
    ref cnt.addCount("d", 5);
    ref cnt.addCount("a", -1);
    ref cnt.addCount("c", -1);
    ref cnt.addCount("zz", -3);
    print("adjusted {cnt} total {cnt.total()} has c {cnt.has("c")}");
    print("remove b {ref cnt.remove("b")} {ref cnt.remove("b")} total {cnt.total()}");
    var keys = cnt.keys().sorted();
    print("keys {keys}");
    var n = 0;
    for k, v in cnt { n += v; }
    print("iterated {n}");
    let List<int> rolls = [3, 1, 3, 3, 2, 1];
    let rc = collections.Counter<int>.fromList(rolls);
    print("fromList {rc} empty {rc.isEmpty()}");
    var cnt2 = cnt.clone();
    ref cnt2.add("a");
    print("counter clone a {cnt2.get("a")} original a {cnt.get("a")}");
    ref cnt.clear();
    print("cleared {cnt} {cnt.total()} {cnt.isEmpty()}");

    // ---- MultiMap
    var mm = collections.MultiMap<str, int>();
    ref mm.add("a", 1);
    ref mm.add("b", 2);
    ref mm.add("a", 3);
    ref mm.add("a", 1);
    print("multimap len {mm.len()} keys {mm.keyCount()} a {mm.get("a")} b {mm.get("b")} c {mm.get("c")}");
    print("countOf a {mm.countOf("a")} z {mm.countOf("z")} has {mm.has("b")} {mm.has("z")}");
    print("removeValue {ref mm.removeValue("a", 1)} {ref mm.removeValue("a", 7)} {ref mm.removeValue("q", 1)} a {mm.get("a")} len {mm.len()}");
    print("removeValue last {ref mm.removeValue("b", 2)} has b {mm.has("b")} len {mm.len()}");
    print("remove {ref mm.remove("a")} {ref mm.remove("a")} len {mm.len()} empty {mm.isEmpty()}");
    ref mm.add("x", 10);
    ref mm.add("y", 20);
    var sum = 0;
    for k, vs in mm { sum += vs.sum(); }
    print("iterated {sum} keys {mm.keys().sorted()}");
    var mm2 = mm.clone();
    ref mm2.add("x", 11);
    print("multimap clone x {mm2.get("x")} original x {mm.get("x")}");
    ref mm.clear();
    print("cleared {mm.len()} {mm}");
}
