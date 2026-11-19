// collections: every element is dropped exactly once. Tracked counts the
// live values (made + cloned - dropped); each block must end at 0, and a
// double drop would show as a negative count. Shared reference counts check
// the same for shared values.
import std.collections;

fn live() : *int unsafe { mem.cast<int>(core.static<[1]int>("test.live")) }

struct Tracked {
    int id;
}

impl Tracked {
    fn make(int id) : Tracked {
        unsafe { live()[0] += 1; }
        Tracked { id: id }
    }

    // a moved-from value is zeroed; only live ones count
    fn drop(ref self) unsafe { if self.id != 0 { live()[0] -= 1; } }

    fn clone(view self) : Tracked unsafe {
        live()[0] += 1;
        Tracked { id: self.id }
    }

    fn opCmp(view self, view Tracked o) : int { self.id - o.id }
}

fn liveCount() : int { unsafe { live()[0] } }

fn check(str what) { print("{what}: live {liveCount()}"); }

struct Node {
    str name;
}

fn main() {
    {
        var s = collections.Set<Tracked>();
        for i in 1..=40 { ref s.add(Tracked.make(i)); }
        ref s.add(Tracked.make(5));          // duplicate: dropped at once
        for i in 1..=10 { ref s.remove(Tracked.make(i)); }
        let c = s.clone();
        let u = s.union(c);
        check("set (30 + clone 30 + union 30)");
        ref s.clear();
        check("set cleared");
    }
    check("set dropped");
    {
        var d = collections.Deque<Tracked>();
        for i in 1..=20 { ref d.pushBack(Tracked.make(i)); ref d.pushFront(Tracked.make(100 + i)); }
        let a = ref d.popFront();
        let b = ref d.popBack();
        ref d.set(3, Tracked.make(999));
        let copy = d.clone();
        let one = d.front();
        check("deque (38 + 38 + 3)");
        var q = collections.Queue<Tracked>();
        ref q.push(Tracked.make(1));
        ref q.push(Tracked.make(2));
        let p = ref q.pop();
        var st = collections.Stack<Tracked>();
        ref st.push(Tracked.make(1));
        ref st.push(Tracked.make(2));
        let top = ref st.pop();
        check("deque + queue + stack (79 + 2 + 2)");
    }
    check("deque, queue, stack dropped");
    {
        var ll = collections.LinkedList<Tracked>();
        for i in 1..=10 { ref ll.pushBack(Tracked.make(i)); }
        ref ll.pushFront(Tracked.make(50));
        ref ll.insert(5, Tracked.make(60));
        let r = ref ll.remove(2);
        let f = ref ll.popFront();
        let removed = ref ll.removeWhere(t => t.id % 2 == 0);
        ref ll.set(0, Tracked.make(70));
        var other = collections.LinkedList<Tracked>();
        ref other.pushBack(Tracked.make(80));
        ref ll.splice(ref other);
        ref ll.reverse();
        let c = ll.clone();
        check("linked list ({ll.len()} + {c.len()} + 2)");
        ref ll.clear();
        check("linked list cleared");
    }
    check("linked list dropped");
    {
        var pq = collections.PriorityQueue<Tracked>();
        for i in 0..30 { ref pq.push(Tracked.make(1 + (i * 7) % 30)); }
        let a = ref pq.pop();
        let b = ref pq.pop();
        let sorted = pq.toSortedList();
        print("pq pops {a?.id ?? 0} {b?.id ?? 0} next {pq.peek()?.id ?? 0}");
        check("priority queue (28 + 28 + 2 + peek temp gone)");
    }
    check("priority queue dropped");
    {
        var m = collections.SortedMap<int, Tracked>();
        for i in 0..50 { ref m.set(i % 25, Tracked.make(i + 1)); }   // 25 replaced
        ref m.remove(3);
        let e = ref m.popFirst();
        let l = ref m.popLast();
        let c = m.clone();
        check("sorted map (22 + 22 + 2)");
        var ss = collections.SortedSet<Tracked>();
        for i in 1..=10 { ref ss.add(Tracked.make(i)); ref ss.add(Tracked.make(i)); }
        ref ss.remove(Tracked.make(4));
        let first = ref ss.popFirst();
        check("sorted set (8 + popped 1)");
        ref m.clear();
        check("sorted map cleared");
    }
    check("sorted map and set dropped");
    {
        var cnt = collections.Counter<Tracked>();
        for i in 0..20 { ref cnt.add(Tracked.make(i % 4 + 1)); }
        ref cnt.addCount(Tracked.make(1), -100);
        var mm = collections.MultiMap<str, Tracked>();
        for i in 0..6 { ref mm.add(i % 2 == 0 ? "even" : "odd", Tracked.make(i + 1)); }
        ref mm.removeValue("odd", Tracked.make(2));
        let gone = ref mm.remove("even");
        check("counter + multimap (3 + 2 + 3)");
    }
    check("counter and multimap dropped");

    // strings and Shared values
    {
        var names = collections.SortedSet<str>();
        var queue = collections.Deque<str>();
        for i in 0..100 {
            let s = "name-{i % 37}";
            ref names.add(s);
            ref queue.pushBack(s);
        }
        while queue.len() > 10 { ref queue.popFront(); }
        print("strings {names.len()} {queue.front() ?? "-"} {names.first() ?? "-"}");
    }
    let shared = new Node { name: "shared" };
    {
        var d = collections.Deque<Shared<Node>>();
        var s = collections.LinkedList<Shared<Node>>();
        var m = collections.SortedMap<int, Shared<Node>>();
        for i in 0..10 {
            ref d.pushBack(shared);
            ref s.pushFront(shared);
            ref m.set(i % 3, shared);
        }
        print("rc while held {shared.refCount()}");
    }
    print("rc after {shared.refCount()}");
    check("end");
}
