// collections: SortedMap and SortedSet (AVL trees), checked against Map.
import std.collections;

fn main() {
    var m = collections.SortedMap<str, int>();
    print("empty {m.len()} {m.isEmpty()} first {m.first()} last {m.lastKey()} height {m.height()}");
    for w in "pear fig apple kiwi date banana cherry".split(" ") { ref m.set(w, w.len); }
    ref m.set("fig", 33);
    print("map {m} len {m.len()}");
    print("get fig {m.get("fig")} plum {m.get("plum")} has kiwi {m.has("kiwi")} {m.has("lime")}");
    print("first {m.first()} last {m.last()} firstKey {m.firstKey() ?? "-"} lastKey {m.lastKey() ?? "-"}");
    print("floor c {m.floor("c")} floor cherry {m.floor("cherry")} floor a {m.floor("a")}");
    print("ceiling c {m.ceiling("c")} ceiling cherry {m.ceiling("cherry")} ceiling z {m.ceiling("z")}");
    print("lower cherry {m.lower("cherry")} higher cherry {m.higher("cherry")} higher pear {m.higher("pear")}");
    print("entry fields with ?.: {m.floor("c")?.0 ?? "-"} {m.ceiling("c")?.1 ?? -1} {m.higher("pear")?.0 ?? "none"}");
    var r = List<str>();
    for k, v in m.range("b", "g") { ref r.push(k); }
    print("range [b, g) {r} count {m.countRange("b", "g")} empty range {m.countRange("g", "b")}");
    var rf = List<str>();
    for k, v in m.rangeFrom("f") { ref rf.push(k); }
    var rt = List<str>();
    for k, v in m.rangeTo("cherry") { ref rt.push(k); }
    var rd = List<str>();
    for k, v in m.iterDesc() { ref rd.push(k); }
    print("rangeFrom f {rf} rangeTo cherry {rt}");
    print("desc {rd}");
    print("keys {m.keys()} values {m.values()}");
    unsafe {
        var p = m.slotOf("kiwi");
        p[0] = p[0] * 100;
    }
    print("slotOf kiwi {m.get("kiwi")} missing null {unsafe { mem.isNull(m.slotOf("zzz")) }}");
    print("remove fig {ref m.remove("fig")} again {ref m.remove("fig")} len {m.len()}");
    print("popFirst {ref m.popFirst()} popLast {ref m.popLast()} -> {m}");
    var c = m.clone();
    ref c.set("zebra", 5);
    ref c.remove("date");
    print("clone {c.len()} original {m.len()} has date {m.has("date")}");
    ref m.clear();
    print("cleared {m} {m.len()} popFirst {ref m.popFirst()} height {m.height()}");

    // ---- random operations against a Map; the tree must stay balanced
    var t = collections.SortedMap<int, int>();
    var ref0 = Map<int, int>();
    var u64 seed = 2026;
    var mismatches = 0;
    for step in 0..20000 {
        seed = seed * 6364136223846793005 + 1442695040888963407;
        let k = int((seed >> 33) % 600);
        if (seed >> 20) % 3 < 2 {
            ref t.set(k, step);
            ref ref0.set(k, step);
        } else {
            if (ref t.remove(k)) != (ref ref0.remove(k)) { mismatches += 1; }
        }
    }
    let keys = ref0.keys().sorted();
    let tk = t.keys();
    var same = keys.len == tk.len && t.len() == ref0.len;
    for i, k in keys {
        if tk[i] != k || t.get(k) != ref0.get(k) { same = false; }
    }
    // AVL height is at most about 1.44 log2(n + 2)
    print("random ops: mismatches {mismatches} same {same} balanced {t.height() <= 14} n>300 {t.len() > 300}");
    var desc = true;
    var prev = 1 << 40;
    for k, v in t.iterDesc() {
        if k >= prev { desc = false; }
        prev = k;
    }
    var floorOk = true;
    for q in 0..610 {
        var want = -1;
        for k in keys { if k <= q { want = k; } }
        let f = t.floor(q);
        let got = f == null ? -1 : f.0;
        if got != want { floorOk = false; }
    }
    print("descending {desc} floor matches {floorOk}");
    var drained = 0;
    var ascending = true;
    var last = -1;
    while !t.isEmpty() {
        let e = ref t.popFirst();
        if e != null {
            if e.0 <= last { ascending = false; }
            last = e.0;
            drained += 1;
        }
    }
    print("drained {drained == keys.len} ascending {ascending} height {t.height()}");

    // ---- SortedSet
    var s = collections.SortedSet<int>();
    let List<int> xs = [50, 20, 80, 10, 30, 70, 90, 20, 60];
    for x in xs { ref s.add(x); }
    print("set {s} len {s.len()} add dup {ref s.add(20)} add new {ref s.add(40)}");
    print("first {s.first()} last {s.last()} has 30 {s.has(30)} {s.contains(35)}");
    print("floor 35 {s.floor(35)} ceiling 35 {s.ceiling(35)} lower 30 {s.lower(30)} higher 30 {s.higher(30)} floor 5 {s.floor(5)} higher 90 {s.higher(90)}");
    var sr = List<int>();
    for x in s.range(25, 65) { ref sr.push(x); }
    var sd = List<int>();
    for x in s.iterDesc() { ref sd.push(x); }
    var sf = List<int>();
    for x in s.rangeFrom(75) { ref sf.push(x); }
    var st = List<int>();
    for x in s.rangeTo(25) { ref st.push(x); }
    print("range [25, 65) {sr} count {s.countRange(25, 65)} desc {sd}");
    print("rangeFrom 75 {sf} rangeTo 25 {st}");
    print("remove {ref s.remove(50)} {ref s.remove(50)} popFirst {ref s.popFirst()} popLast {ref s.popLast()} -> {s}");
    let List<int> ol = [30, 40, 45, 100];
    let other = collections.SortedSet<int>.fromList(ol);
    print("union {s.union(other)} intersect {s.intersect(other)} difference {s.difference(other)}");
    print("subset {s.intersect(other).isSubset(s)} {other.isSubset(s)} equals {s.equals(s.clone())} {s.equals(other)}");
    print("toList {s.toList()} empty {s.isEmpty()}");
    var words = collections.SortedSet<str>();
    for w in "to be or not to be".split(" ") { ref words.add(w); }
    print("words {words} first {words.first() ?? "-"} popLast {ref words.popLast() ?? "-"}");
    ref words.clear();
    print("cleared {words} {words.len()} first {words.first() ?? "none"} popFirst {ref words.popFirst() ?? "none"}");
}
