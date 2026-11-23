// stableSort, stableSortByInPlace, stableSortBy and MutSlice's
// stableSortInPlace: sorted, with elements comparing equal kept in order,
// for short and long lists and for elements that own memory.
struct Rec {
    str key;
    int seq;
}

fn check(view List<Rec> rs) : bool {
    for i in 1..rs.len() {
        if rs[i].key < rs[i - 1].key { return false; }
        if rs[i].key == rs[i - 1].key && rs[i].seq < rs[i - 1].seq { return false; }
    }
    true
}

fn recs(int n) : List<Rec> {
    var rs = List<Rec>.withCapacity(n);
    var x = 12345;
    for i in 0..n {
        x = (x * 1103515245 + 12345) % 2147483648;
        ref rs.push(Rec { key: "k{x % 17}", seq: i });
    }
    rs
}

fn main() {
    var List<int> xs = [5, 3, 9, 1, 3, 0, 7];
    ref xs.stableSort();
    print("{xs}");
    for n in [0, 1, 2, 23, 24, 25, 100, 1000, 5000] {
        var rs = recs(n);
        let copy = rs.stableSortBy((a, b) => a.key < b.key);
        ref rs.stableSortByInPlace((a, b) => a.key < b.key);
        print("{n}: sorted and stable {check(rs) && check(copy)}, same {rs == copy}");
    }
    // descending by key, still stable; through a MutSlice of part of a list
    var rs = recs(300);
    rs.asMutSlice().sub(100, 300).stableSortInPlace((a, b) => a.key > b.key);
    var ok = true;
    for i in 101..300 {
        if rs[i].key > rs[i - 1].key || (rs[i].key == rs[i - 1].key && rs[i].seq < rs[i - 1].seq) { ok = false; }
    }
    var untouched = true;
    for i in 0..100 { if rs[i].seq != i { untouched = false; } }
    print("sub-slice descending: {ok}, the rest untouched: {untouched}");
    // the unstable sort agrees on the keys
    var a = recs(1000);
    var b = recs(1000);
    ref a.sortByInPlace((p, q) => p.key < q.key);
    ref b.stableSortByInPlace((p, q) => p.key < q.key);
    print("keys agree with sort: {a.map(r => r.key) == b.map(r => r.key)}");
}
