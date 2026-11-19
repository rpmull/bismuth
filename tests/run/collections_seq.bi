// collections: Deque, Queue, Stack, LinkedList and PriorityQueue.
import std.collections;

struct Job {
    str name;
    int pri;
}

fn main() {
    // ---- Deque
    var d = collections.Deque<int>();
    print("empty {d.len()} {d.isEmpty()} front {d.front()} back {d.back()} pop {ref d.popFront()} {ref d.popBack()}");
    ref d.pushBack(2);
    ref d.pushBack(3);
    ref d.pushFront(1);
    ref d.pushFront(0);
    print("deque {d} len {d.len()} front {d.front()} back {d.back()} d[2] {d[2]} get 9 {d.get(9)}");
    print("popFront {ref d.popFront()} popBack {ref d.popBack()} -> {d}");
    // wrap around the ring many times, growing in the middle
    var expect = 0;
    var ok = true;
    for i in 0..1000 {
        ref d.pushBack(i);
        if i % 3 == 0 {
            let x = ref d.popFront();
            if x == null { ok = false; }
        }
    }
    print("ring len {d.len()} cap {d.capacity()} front {d.front()} back {d.back()}");
    var prev = -1;
    for i, x in d {
        if i > 0 && x != prev + 1 { ok = false; }
        prev = x;
    }
    print("in order {ok}");
    var e = collections.Deque<int>();
    for i in 0..10 { ref e.pushFront(i); }
    ref e.set(0, 100);
    print("pushFront order {e} contains 5 {e.contains(5)} 42 {e.contains(42)}");
    var sum = 0;
    for x in e.iter() { sum += x; }
    print("iter sum {sum} toList {e.toList().len}");
    var e2 = e.clone();
    ref e2.popFront();
    print("clone separate {e2.len()} {e.len()}");
    ref e.clear();
    ref e.pushBack(7);
    print("clear+reuse {e} {collections.Deque<int>.withCapacity(5).capacity()}");
    let List<str> names = ["x", "y", "z"];
    var dn = collections.Deque<str>.fromList(names);
    ref dn.pushFront("w");
    print("strings {dn} back {dn.back() ?? "-"}");

    // ---- Queue
    var q = collections.Queue<str>();
    ref q.push("first");
    ref q.push("second");
    ref q.push("third");
    print("queue {q} len {q.len()} peek {q.peek() ?? "-"}");
    print("pop {ref q.pop() ?? "-"} {ref q.pop() ?? "-"} left {q} contains {q.contains("third")}");
    var qn = 0;
    for s in q { qn += s.len; }
    print("queue iter {qn} {q.toList()} empty {q.isEmpty()}");
    var q2 = q.clone();
    ref q2.push("fourth");
    print("queue clone {q2} original {q}");
    ref q.clear();
    print("queue cleared {q.len()} pop {ref q.pop() ?? "none"}");

    // ---- Stack
    var st = collections.Stack<int>();
    for i in 1..=4 { ref st.push(i * i); }
    print("stack {st} peek {st.peek()} len {st.len()}");
    print("pop {ref st.pop()} {ref st.pop()} -> {st} contains 1 {st.contains(1)} 16 {st.contains(16)}");
    var sn = 0;
    for x in st { sn += x; }
    print("stack iter {sn} slice sum {st.asSlice().sum()} list {st.toList()} via asSlice: {st.max()}");
    var st2 = st.clone();
    ref st2.push(0);
    print("stack clone {st2} original {st}");
    ref st.clear();
    print("stack cleared {st.isEmpty()} pop {ref st.pop()}");

    // ---- LinkedList
    var ll = collections.LinkedList<str>();
    ref ll.pushBack("b");
    ref ll.pushBack("c");
    ref ll.pushFront("a");
    print("list {ll} len {ll.len()} front {ll.front() ?? "-"} back {ll.back() ?? "-"}");
    ref ll.insert(1, "ab");
    ref ll.insert(4, "end");
    ref ll.insert(0, "start");
    print("inserted {ll} get 2 {ll.get(2) ?? "-"} get 9 {ll.get(9) ?? "-"}");
    print("remove 1 {ref ll.remove(1)} remove last {ref ll.remove(ll.len() - 1)} -> {ll}");
    ref ll.set(0, "S");
    print("set {ll} indexOf c {ll.indexOf("c")} contains b {ll.contains("b")} q {ll.contains("q")}");
    ref ll.reverse();
    var back = List<str>();
    for s in ll.iterBack() { ref back.push(s); }
    print("reversed {ll} iterBack {back}");
    print("popFront {ref ll.popFront() ?? "-"} popBack {ref ll.popBack() ?? "-"} -> {ll}");
    let List<int> nums = [1, 2, 3, 4, 5, 6, 7, 8];
    var li = collections.LinkedList<int>.fromList(nums);
    print("removeWhere even {ref li.removeWhere(x => x % 2 == 0)} -> {li} len {li.len()}");
    let List<int> more = [10, 11];
    var lj = collections.LinkedList<int>.fromList(more);
    ref li.splice(ref lj);
    print("splice {li} other {lj} {lj.len()}");
    ref lj.splice(ref li);
    print("splice into empty {lj} {li.isEmpty()}");
    var lc = lj.clone();
    ref lc.pushFront(0);
    print("clone {lc} original {lj} toList {lj.toList()}");
    ref lc.clear();
    print("cleared {lc} {lc.len()} pop {ref lc.popBack()}");
    var big = collections.LinkedList<int>();
    for i in 0..100 { ref big.pushBack(i); }
    print("walk from either end: {big.get(3)} {big.get(97)} {big.get(50)}");

    // ---- PriorityQueue
    var pq = collections.PriorityQueue<int>();
    let List<int> vals = [5, 1, 8, 3, 9, 2, 7];
    for v in vals { ref pq.push(v); }
    print("pq len {pq.len()} peek {pq.peek()} sorted {pq.toSortedList()} format {pq}");
    var out = List<int>();
    while !pq.isEmpty() { ref out.push(ref pq.pop() ?? -1); }
    print("min order {out} then {ref pq.pop()} {pq.peek()}");
    var mx = collections.PriorityQueue<int>.maxFirst();
    for v in vals { ref mx.push(v); }
    print("max first {ref mx.pop()} {ref mx.pop()} {ref mx.pop()} left {mx.len()} contains 1 {mx.contains(1)}");
    let heap = collections.PriorityQueue<int>.fromList(vals);
    var hsum = 0;
    for x in heap { hsum += x; }
    print("fromList peek {heap.peek()} iter sum {hsum} heap list len {heap.toList().len}");
    var jobs = collections.PriorityQueue<Job>.withComparator((a, b) => a.pri > b.pri || (a.pri == b.pri && a.name < b.name));
    ref jobs.push(Job { name: "write", pri: 2 });
    ref jobs.push(Job { name: "test", pri: 5 });
    ref jobs.push(Job { name: "lint", pri: 2 });
    ref jobs.push(Job { name: "ship", pri: 9 });
    var order = List<str>();
    while true {
        let j = ref jobs.pop();
        if j == null { break; }
        ref order.push("{j.name}:{j.pri}");
    }
    print("jobs {order}");
    var many = collections.PriorityQueue<int>();
    var u64 seed = 7;
    for i in 0..500 {
        seed = seed * 6364136223846793005 + 1442695040888963407;
        ref many.push(int((seed >> 33) % 1000));
    }
    var last = -1;
    var sortedOk = true;
    var popped = 0;
    while !many.isEmpty() {
        let v = ref many.pop() ?? -1;
        if v < last { sortedOk = false; }
        last = v;
        popped += 1;
    }
    print("500 random pops in order {sortedOk} {popped}");
    ref jobs.push(Job { name: "x", pri: 1 });
    var jobs2 = jobs.clone();
    ref jobs2.push(Job { name: "y", pri: 3 });
    let top = ref jobs2.pop();
    print("pq clone keeps the comparator: {top?.name ?? "-"} sizes {jobs2.len()} {jobs.len()}");
    ref jobs.clear();
    print("cleared {jobs.len()}");
}
