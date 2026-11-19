// ---------------------------------------------------------------- Counter

// Counter<T>: counts occurrences (a Map<T, int> with counting calls).
// `for x, n in c` yields each element with its count.
struct Counter<T> {
    priv Map<T, int> counts;
    priv int sum;
}

impl<T> Counter<T> {
    fn new() : Counter<T> { Counter<T> { counts: Map<T, int>.new(), sum: 0 } }

    // fromList counts the elements of xs.
    fn fromList(view List<T> xs) : Counter<T> {
        var c = Counter<T>.new();
        for x in xs { ref c.add(x); }
        c
    }

    // add counts one more x.
    fn add(ref self, T x) { ref self.addCount(x, 1); }

    // addCount adds n to x's count (n may be negative; a count that
    // reaches 0 or less removes x).
    fn addCount(ref self, T x, int n) unsafe {
        let p = self.counts.slotOf(x);
        if mem.isNull(p) {
            if n > 0 {
                ref self.counts.set(x, n);
                self.sum += n;
            }
            return;
        }
        let old = p[0];
        if old + n <= 0 {
            self.sum -= old;
            ref self.counts.remove(x);
        } else {
            p[0] = old + n;
            self.sum += n;
        }
    }

    // get is x's count (0 if never added).
    fn get(view self, view T x) : int { self.counts.get(x) ?? 0 }
    fn has(view self, view T x) : bool { self.counts.has(x) }

    // remove forgets x; it returns the count it had.
    fn remove(ref self, view T x) : int {
        let n = ref self.counts.remove(x);
        if n == null { return 0; }
        self.sum -= n;
        n
    }

    // len is the number of distinct elements; total the sum of all counts.
    fn len(view self) : int { self.counts.len() }
    fn total(view self) : int { self.sum }
    fn isEmpty(view self) : bool { self.counts.len() == 0 }

    fn keys(view self) : List<T> { self.counts.keys() }

    // mostCommon is the n largest counts, largest first; equal counts are
    // ordered by element (with <). n < 0 means all.
    fn mostCommon(view self, int n = -1) : List<(T, int)> {
        var all = List<(T, int)>.withCapacity(self.counts.len());
        for k, v in self.counts { ref all.push((k, v)); }
        ref all.sortByInPlace((a, b) => a.1 > b.1 || (a.1 == b.1 && a.0 < b.0));
        if n >= 0 { ref all.truncate(n); }
        all
    }

    fn clone(view self) : Counter<T> { Counter<T> { counts: self.counts.clone(), sum: self.sum } }

    fn iter(view self) : MapIter<T, int> { self.counts.iter() }

    fn clear(ref self) {
        ref self.counts.clear();
        self.sum = 0;
    }

    fn format(view self, ref StrBuf b, str spec) {
        let mc = self.mostCommon();
        ref b.writeByte(123);
        for i, e in mc {
            if i > 0 { ref b.write(", "); }
            core.fmtQuoted(ref b, e.0, spec);
            ref b.write(": ");
            core.fmt(ref b, e.1, spec);
        }
        ref b.writeByte(125);
    }
}

// ---------------------------------------------------------------- MultiMap

// MultiMap<K, V>: a hash map from each key to a list of values, in the
// order they were added. `for k, vs in mm` yields each key with a copy of
// its List<V>.
struct MultiMap<K, V> {
    priv Map<K, List<V>> m;
    priv int count;
}

impl<K, V> MultiMap<K, V> {
    fn new() : MultiMap<K, V> { MultiMap<K, V> { m: Map<K, List<V>>.new(), count: 0 } }

    // add appends v to k's values.
    fn add(ref self, K k, V v) unsafe {
        var p = self.m.slotOf(k);
        if mem.isNull(p) {
            var l = List<V>.new();
            ref l.push(v);
            ref self.m.set(k, l);
        } else {
            ref p[0].push(v);
        }
        self.count += 1;
    }

    // get is a copy of k's values (empty if none).
    fn get(view self, view K k) : List<V> { self.m.get(k) ?? List<V>.new() }

    // countOf is the number of values for k.
    fn countOf(view self, view K k) : int unsafe {
        let p = self.m.slotOf(k);
        if mem.isNull(p) { return 0; }
        p[0].len
    }

    fn has(view self, view K k) : bool { self.m.has(k) }

    // remove deletes k and returns its values.
    fn remove(ref self, view K k) : List<V> {
        let vs = ref self.m.remove(k);
        if vs == null { return List<V>.new(); }
        self.count -= vs.len;
        vs
    }

    // removeValue deletes the first v under k; it reports whether one was there.
    fn removeValue(ref self, view K k, view V v) : bool unsafe {
        var p = self.m.slotOf(k);
        if mem.isNull(p) { return false; }
        let i = p[0].indexOf(v);
        if i == null { return false; }
        ref p[0].remove(i);
        self.count -= 1;
        if p[0].len == 0 { ref self.m.remove(k); }
        true
    }

    // len is the number of values; keyCount the number of keys.
    fn len(view self) : int { self.count }
    fn keyCount(view self) : int { self.m.len() }
    fn isEmpty(view self) : bool { self.count == 0 }

    fn keys(view self) : List<K> { self.m.keys() }

    fn clone(view self) : MultiMap<K, V> { MultiMap<K, V> { m: self.m.clone(), count: self.count } }

    fn iter(view self) : MapIter<K, List<V>> { self.m.iter() }

    fn clear(ref self) {
        ref self.m.clear();
        self.count = 0;
    }

    fn format(view self, ref StrBuf b, str spec) { self.m.format(ref b, spec); }
}
