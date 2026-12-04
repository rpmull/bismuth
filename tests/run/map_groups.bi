// Map probes eight control bytes at a time (std/core/list.bi): random sets,
// removes and gets against a list of pairs, deleted slots reused and the
// table rebuilt in place, iteration, clone, clear, keys that collide in
// their low bits, and serde, which reads the control bytes directly.
import std.encoding.json;
import std.rand;

struct Inventory {
    Map<str, int> counts;
}

fn indexOf(view List<int> ks, int k) : int {
    for i, x in ks { if x == k { return i; } }
    -1
}

fn main() {
    var r = rand.Rng.new(99);
    var ops = 0;
    for round in 0..12 {
        var m = Map<int, int>();
        var List<int> ks = [];
        var List<int> vs = [];
        let space = ref r.range(1, 600);
        for op in 0..2000 {
            let k = ref r.range(0, space);
            let kind = ref r.range(0, 9);
            let at = indexOf(ks, k);
            if kind < 5 {
                ref m.set(k, op);
                if at >= 0 { vs[at] = op; } else { ref ks.push(k); ref vs.push(op); }
            } else if kind < 8 {
                let got = ref m.remove(k);
                if at >= 0 {
                    assert((got ?? -1) == vs[at], "remove returns the value");
                    ref ks.swapRemove(at);
                    ref vs.swapRemove(at);
                } else {
                    assert(got == null, "remove of a missing key");
                }
            } else {
                let got = m.get(k);
                if at >= 0 { assert((got ?? -1) == vs[at], "get"); } else { assert(got == null, "get of a missing key"); }
            }
            assert(m.len() == ks.len(), "len");
            ops += 1;
        }
        var n = 0;
        for k, v in m {
            let at = indexOf(ks, k);
            assert(at >= 0 && vs[at] == v, "iterated entry");
            n += 1;
        }
        assert(n == ks.len(), "iteration visits every entry once");
        assert(m.keys().len() == n && m.values().len() == n, "keys and values");
        let c = m.clone();
        assert(c == m, "a clone is equal");
        ref m.clear();
        assert(m.isEmpty() && !m.has(ks.len() > 0 ? ks[0] : 0), "clear");
    }
    print("{ops} random operations agree");

    // keys that come and go: deleted slots are reused, and the table is
    // rebuilt at its size instead of growing
    var churn = Map<int, int>();
    for i in 0..100000 {
        ref churn.set(i, i);
        if i >= 8 { ref churn.remove(i - 8); }
    }
    print("churn: {churn.len()} entries, {churn.get(99999) ?? -1} {churn.get(5) ?? -1}");

    // keys equal in their low bits, and string keys
    var wide = Map<int, str>();
    for i in 0..5000 { ref wide.set(i << 32, "v{i}"); }
    var sk = Map<str, int>();
    for i in 0..5000 { ref sk.set("key{i}", i); }
    var good = true;
    for i in 0..5000 {
        if (wide.get(i << 32) ?? "") != "v{i}" || (sk.get("key{i}") ?? -1) != i { good = false; }
    }
    print("wide and string keys: {good} {wide.get(1) == null} {sk.get("key5000") == null}");

    // serde walks the control bytes itself
    var inv = Inventory { counts: Map<str, int>() };
    ref inv.counts.set("potion", 3);
    ref inv.counts.remove("potion");
    ref inv.counts.set("arrow", 40);
    let text = json.encode(inv);
    let back = json.decode<Inventory>(text).expect("decode");
    print("{text} {back.counts.get("arrow") ?? -1} {back.counts.len()}");
}
