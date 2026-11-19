// linq over every collection, and element drops through query pipelines:
// Tracked counts live values (made + cloned - dropped), so each block must
// end at 0 whether a query runs to the end or stops early.
import std.collections;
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

struct Node {
    str name;
    int weight;
}

fn main() {
    // ---- sources
    let List<int> nums = [4, 8, 15, 16, 23, 42];
    let set = collections.Set<int>.fromList(nums);
    print("Set {set.query().where(x => x % 2 == 0).order().toList()} sum {set.query().sum()}");
    var dq = collections.Deque<int>();
    for x in nums { ref dq.pushFront(x); }
    print("Deque {dq.query().take(3).toList()} skip {dq.query().skip(4).toList()}");
    var q = collections.Queue<str>();
    ref q.push("a");
    ref q.push("bb");
    ref q.push("ccc");
    print("Queue {q.query().select(s => s.len).toList()}");
    var st = collections.Stack<int>();
    for x in nums { ref st.push(x); }
    print("Stack {st.query().reverse().take(2).toList()} max {st.query().max()}");
    let pq = collections.PriorityQueue<int>.fromList(nums);
    print("PriorityQueue {pq.query().order().toList()} count {pq.query().count(x => x > 10)}");
    let ll = collections.LinkedList<int>.fromList(nums);
    print("LinkedList {ll.query().where(x => x > 10).toList()} back {ll.iterBack().query().take(2).toList()}");
    var sm = collections.SortedMap<str, int>();
    ref sm.set("b", 2);
    ref sm.set("a", 1);
    ref sm.set("c", 3);
    ref sm.set("d", 4);
    print("SortedMap {sm.query().select(e => "{e.0}{e.1}").toList()} range {sm.range("b", "d").query().select(e => e.1).sum()}");
    let ss = collections.SortedSet<int>.fromList(nums);
    print("SortedSet {ss.query().skipWhile(x => x < 15).toList()} desc {ss.iterDesc().query().first()} range {ss.range(5, 20).query().toList()}");
    let bits = collections.BitSet.fromList(nums);
    print("BitSet {bits.query().select(i => i * 2).toList()} last {bits.query().last()}");
    let cnt = collections.Counter<str>.fromList("x y x z x y".split(" "));
    print("Counter {cnt.query().orderByDescending(e => e.1).select(e => e.0).toList()}");
    var mm = collections.MultiMap<str, int>();
    ref mm.add("k", 1);
    ref mm.add("k", 2);
    ref mm.add("j", 5);
    print("MultiMap {mm.query().select(e => e.1.len).sum()} {mm.query().selectMany(e => e.1).order().toList()}");
    var m = Map<str, int>();
    ref m.set("one", 1);
    ref m.set("two", 2);
    ref m.set("three", 3);
    print("Map {m.query().where(e => e.1 > 1).select(e => e.0).order().toList()} sum {m.query().sum(e => e.1)}");
    print("str chars {linq.fromIter<char, StrChars>("banana".chars()).distinct().toList()}");

    // structs through a full pipeline
    let List<Node> nodes = [Node { name: "n1", weight: 5 }, Node { name: "n2", weight: 1 }, Node { name: "n3", weight: 5 }, Node { name: "n4", weight: 3 }];
    let heavy = nodes.query().where(n => n.weight >= 3).orderByDescending(n => n.weight).thenBy(n => n.name).select(n => n.name).toList();
    print("nodes {heavy}");

    // a query over a collection built from another query
    let evens = linq.range(1, 20).where(x => x % 2 == 0).toSortedSet();
    let tri = linq.range(1, 6).scan(0, (a, x) => a + x).toSet();
    print("evens {evens} triangular evens {evens.query().where(x => tri.has(x)).toList()}");

    // ---- element drops through pipelines
    {
        var items = List<Tracked>();
        for i in 1..=10 { ref items.push(Tracked.make(i)); }
        let base = liveCount();
        let a = items.query().where(t => t.id % 2 == 0).select(t => t.id).toList();
        let b = items.query().take(3).toList();
        let c = items.query().orderBy(t => -t.id).take(2).toList();      // stops early
        let d = items.query().reverse().first();
        let e = items.query().distinctBy(t => t.id % 3).toList();
        let f = items.query().groupBy(t => t.id % 2).select(g => g.items.len).toList();
        let g = items.query().skip(8).concat(items.query().take(1)).toList();
        let h = items.query().zip(items.query().skip(1)).count();
        let k = items.query().chunk(4).select(ch => ch.len).toList();
        let n = items.query().join(items.query(), t => t.id, u => u.id + 1, (t, u) => u.id).toList();
        let o = items.query().minBy(t => t.id);
        let p = items.query().toSet();
        let r = items.query().indexed().where(x => x.0 > 7).select(x => x.1).toList();
        let s = items.query().aggregate(Tracked.make(100), (acc, t) => t.id > acc.id ? t : acc);
        print("pipeline results {a} {b.len} {c.len} {d.id} {e.len} {f} {g.len} {h} {k} {n.len} {o?.id ?? 0} {p.len()} {r.len} {s.id}");
        print("held by results: {liveCount() - base}");
        var unfinished = items.query().where(t => t.id > 2).orderBy(t => t.id);
        let one = ref unfinished.next();
        print("one pulled from a sort: {one?.id ?? 0}, live {liveCount() - base}");
    }
    print("after pipelines: live {liveCount()}");
    {
        let List<Tracked> src = [Tracked.make(1), Tracked.make(2), Tracked.make(3)];
        let lookup = src.query().toLookup(t => t.id % 2);
        let map = src.query().toMap(t => t.id);
        let pairs = src.query().selectMany(t => {
            let List<Tracked> two = [t, t];
            two
        }).toList();
        print("collected: lookup {lookup.len()} map {map.len} pairs {pairs.len} live {liveCount()}");
    }
    print("after collecting: live {liveCount()}");
}
