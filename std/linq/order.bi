// Ordering (orderBy/thenBy), reverse and groupBy: the operators that
// must read their whole input before yielding. Each is a builder run once
// by Lazy (iters.bi) on the first next.

// ---------------------------------------------------------------- comparators

// A comparator is a struct with cmp(a, b) : int (< 0, 0, > 0). Composing
// them as structs (Then<C, D>) rather than as nested lambdas keeps thenBy
// chains free of captured stack frames and lets them inline.

struct KeyCmp<T, K> {
    priv fn(view T) : K key;
    priv bool desc;
}

impl<T, K> KeyCmp<T, K> {
    fn cmp(view self, view T a, view T b) : int {
        let ka = self.key(a);
        let kb = self.key(b);
        var r = 0;
        if ka < kb { r = -1; } else if kb < ka { r = 1; }
        self.desc ? -r : r
    }
}

struct LessCmp<T> {
    priv fn(view T, view T) : bool less;
}

impl<T> LessCmp<T> {
    fn cmp(view self, view T a, view T b) : int {
        if self.less(a, b) { return -1; }
        if self.less(b, a) { return 1; }
        0
    }
}

struct Then<C, D> {
    priv C first;
    priv D second;
}

impl<C, D> Then<C, D> {
    fn cmp<T>(view self, view T a, view T b) : int {
        let r = self.first.cmp(a, b);
        if r != 0 { return r; }
        self.second.cmp(a, b)
    }
}

// ---------------------------------------------------------------- stable sort

// mergeSort sorts p[lo, hi) stably by cmp, moving elements bitwise
// through tmp (room for (hi - lo) / 2 + 1 elements): no copies, no drops.
unsafe fn mergeSort<T, C>(*T p, *T tmp, int lo, int hi, view C c) {
    if hi - lo <= 16 {
        var i = lo + 1;
        while i < hi {
            var j = i;
            while j > lo && c.cmp(p[j], p[j - 1]) < 0 {
                var t = mem.read(p, j);
                mem.copy(mem.offset(p, j), mem.offset(p, j - 1), 1);
                mem.write(p, j - 1, mem.take(t));
                j -= 1;
            }
            i += 1;
        }
        return;
    }
    let mid = lo + (hi - lo) / 2;
    mergeSort(p, tmp, lo, mid, c);
    mergeSort(p, tmp, mid, hi, c);
    if c.cmp(p[mid], p[mid - 1]) >= 0 { return; }   // already in order
    let nl = mid - lo;
    mem.copy(tmp, mem.offset(p, lo), nl);
    var i = 0;
    var j = mid;
    var k = lo;
    while i < nl && j < hi {
        if c.cmp(p[j], tmp[i]) < 0 {
            mem.copy(mem.offset(p, k), mem.offset(p, j), 1);
            j += 1;
        } else {
            mem.copy(mem.offset(p, k), mem.offset(tmp, i), 1);
            i += 1;
        }
        k += 1;
    }
    if i < nl { mem.copy(mem.offset(p, k), mem.offset(tmp, i), nl - i); }
}

// stableSort sorts xs in place, keeping equal elements in their order.
fn stableSort<T, C>(ref List<T> xs, view C c) unsafe {
    let n = xs.len;
    if n < 2 { return; }
    let tmp = mem.alloc<T>(n / 2 + 1);
    mergeSort(xs.asSlice().data(), tmp, 0, n, c);
    mem.free(tmp);
}

// ---------------------------------------------------------------- builders

// collect drains an iterator into a List.
fn collect<I, T>(ref I src) : List<T> {
    var r = List<T>.new();
    loop {
        let v = ref src.next();
        if v == null { return r; }
        ref r.push(v);
    }
}

// ReverseB collects; ListDrain then pops from the end: reversed order.
struct ReverseB<T> {
    priv int unused;
}

impl<T> ReverseB<T> {
    fn run<I>(view self, ref I src) : List<T> { collect<I, T>(ref src) }
}

// SortB collects, sorts stably and reverses, so popping yields ascending.
struct SortB<T, C> {
    priv C cmp;
}

impl<T, C> SortB<T, C> {
    fn run<I>(view self, ref I src) : List<T> {
        var r = collect<I, T>(ref src);
        stableSort(ref r, self.cmp);
        ref r.reverse();
        r
    }
}

// Grouping is one groupBy group: a key and its elements in source order.
struct Grouping<K, T> {
    K key;
    List<T> items;
}

impl<K, T> Grouping<K, T> {
    fn len(view self) : int { self.items.len }

    fn format(view self, ref StrBuf b, str spec) {
        core.fmtQuoted(ref b, self.key, spec);
        ref b.write(": ");
        self.items.format(ref b, spec);
    }
}

// GroupB groups by key in order of each key's first appearance.
struct GroupB<T, K> {
    priv fn(view T) : K key;
}

impl<T, K> GroupB<T, K> {
    fn run<I>(view self, ref I src) : List<Grouping<K, T>> {
        var index = Map<K, int>.new();
        var groups = List<Grouping<K, T>>.new();
        loop {
            let v = ref src.next();
            if v == null { break; }
            let k = self.key(v);
            let at = index.get(k);
            if at == null {
                ref index.set(k, groups.len);
                var items = List<T>.new();
                ref items.push(v);
                ref groups.push(Grouping<K, T> { key: k, items: items });
            } else {
                ref groups[at].items.push(v);
            }
        }
        ref groups.reverse();
        groups
    }
}
