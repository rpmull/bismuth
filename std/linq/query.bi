// linq: lazy, composable queries over List, Slice, Map and the
// collections module, in the style of C#'s LINQ.
//
//   import linq;
//   let names = people.query()
//       .where(p => p.age >= 18)
//       .orderBy(p => p.name)
//       .select(p => p.name)
//       .toList();
//
// A Query<I, T> wraps an iterator I whose next() yields T?. The lazy
// operators (where, select, take, ...) wrap it in another struct and
// return at once; nothing runs until a terminal operator (toList, count,
// sum, first, ...) or a `for x in query` loop pulls elements through. The
// adapters are plain structs and every call is visible to the optimizer,
// so a pipeline compiles to one loop with no allocation per element.
// orderBy, reverse and groupBy must see their whole input, so they read
// it into one List on the first pull; distinct keeps a Set of what it
// has yielded, and join reads its inner side into a Map.
//
// Elements flow as owned copies: a query over a List copies each element
// it yields (strings and Rc values by reference count), the source is
// never changed, and everything a query holds is dropped with it.
//
// Lambdas capture local variables by reference, so a query must be
// consumed while the variables its lambdas use are alive: build and run
// it in one function, or pass lambdas that capture nothing. The same holds
// for the source: a query reads the List or collection it came from in
// place, which must outlive it and not change while it runs (a temporary,
// as in `for w in s.split(" ").query()`, lives until the end of its
// statement or loop).

import collections;

struct Query<I, T> {
    priv I it;
}

// ---------------------------------------------------------------- sources

// from queries a slice; xs.query() does the same for a List.
fn from<T>(Slice<T> s) : Query<SliceIter<T>, T> { Query<SliceIter<T>, T> { it: SliceIter<T> { s: s, i: 0 } } }

// range is count integers from start: start, start + 1, ...
fn range(int start, int count) : Query<RangeIter, int> {
    Query<RangeIter, int> { it: RangeIter { cur: start, end: start + (count > 0 ? count : 0), step: 1 } }
}

// rangeStep is start, start + step, ... up to (not including) end. step
// may be negative; it must not be 0.
fn rangeStep(int start, int end, int step) : Query<RangeIter, int> {
    if step == 0 { panic("linq.rangeStep: step is 0"); }
    Query<RangeIter, int> { it: RangeIter { cur: start, end: end, step: step } }
}

// repeat yields v count times.
fn repeat<T>(T v, int count) : Query<RepeatIter<T>, T> {
    Query<RepeatIter<T>, T> { it: RepeatIter<T> { v: mem.take(v), left: count } }
}

// empty is a query with no elements.
fn empty<T>() : Query<SliceIter<T>, T> unsafe {
    Query<SliceIter<T>, T> { it: SliceIter<T> { s: Slice<T>.fromRaw(mem.null<T>(), 0), i: 0 } }
}

// fromIter queries any iterator: a struct with next(ref self) : T?.
//   linq.fromIter<char, StrChars>("abc".chars())
fn fromIter<T, I>(I it) : Query<I, T> { Query<I, T> { it: mem.take(it) } }

// query() starts a query over a collection's elements.

impl<T> Slice<T> {
    fn query(view self) : Query<SliceIter<T>, T> { Query<SliceIter<T>, T> { it: SliceIter<T> { s: self, i: 0 } } }
}

impl<T> List<T> {
    fn query(view self) : Query<SliceIter<T>, T> { Query<SliceIter<T>, T> { it: SliceIter<T> { s: self.asSlice(), i: 0 } } }
}

// A Map query yields (key, value) pairs in table order.
impl<K, V> Map<K, V> {
    fn query(view self) : Query<MapIter<K, V>, (K, V)> { Query<MapIter<K, V>, (K, V)> { it: self.iter() } }
}

impl<T> collections.Set<T> {
    fn query(view self) : Query<collections.SetIter<T>, T> { Query<collections.SetIter<T>, T> { it: self.iter() } }
}

impl<T> collections.Deque<T> {
    fn query(view self) : Query<collections.DequeIter<T>, T> { Query<collections.DequeIter<T>, T> { it: self.iter() } }
}

impl<T> collections.Queue<T> {
    fn query(view self) : Query<collections.DequeIter<T>, T> { Query<collections.DequeIter<T>, T> { it: self.iter() } }
}

impl<T> collections.Stack<T> {
    fn query(view self) : Query<collections.ArrayIter<T>, T> { Query<collections.ArrayIter<T>, T> { it: self.iter() } }
}

// A PriorityQueue query yields heap order (unspecified); orderBy it, or
// use toSortedList, for pop order.
impl<T> collections.PriorityQueue<T> {
    fn query(view self) : Query<collections.ArrayIter<T>, T> { Query<collections.ArrayIter<T>, T> { it: self.iter() } }
}

impl<T> collections.LinkedList<T> {
    fn query(view self) : Query<collections.LinkedListIter<T>, T> { Query<collections.LinkedListIter<T>, T> { it: self.iter() } }
}

// A SortedMap query yields (key, value) pairs in key order.
impl<K, V> collections.SortedMap<K, V> {
    fn query(view self) : Query<collections.SortedMapIter<K, V>, (K, V)> { Query<collections.SortedMapIter<K, V>, (K, V)> { it: self.iter() } }
}

impl<T> collections.SortedSet<T> {
    fn query(view self) : Query<collections.SortedSetIter<T>, T> { Query<collections.SortedSetIter<T>, T> { it: self.iter() } }
}

impl collections.BitSet {
    fn query(view self) : Query<collections.BitSetIter, int> { Query<collections.BitSetIter, int> { it: self.iter() } }
}

// A Counter query yields (element, count) pairs in table order.
impl<T> collections.Counter<T> {
    fn query(view self) : Query<MapIter<T, int>, (T, int)> { Query<MapIter<T, int>, (T, int)> { it: self.iter() } }
}

// A MultiMap query yields (key, List of values) pairs in table order.
impl<K, V> collections.MultiMap<K, V> {
    fn query(view self) : Query<MapIter<K, List<V>>, (K, List<V>)> { Query<MapIter<K, List<V>>, (K, List<V>)> { it: self.iter() } }
}

// The collections' own iterators (sm.range(lo, hi), ll.iterBack(), ...)
// become queries with .query() too.
impl<K, V> collections.SortedMapIter<K, V> {
    fn query(self) : Query<collections.SortedMapIter<K, V>, (K, V)> { Query<collections.SortedMapIter<K, V>, (K, V)> { it: mem.take(self) } }
}

impl<T> collections.SortedSetIter<T> {
    fn query(self) : Query<collections.SortedSetIter<T>, T> { Query<collections.SortedSetIter<T>, T> { it: mem.take(self) } }
}

impl<T> collections.LinkedListIter<T> {
    fn query(self) : Query<collections.LinkedListIter<T>, T> { Query<collections.LinkedListIter<T>, T> { it: mem.take(self) } }
}

// ---------------------------------------------------------------- lazy operators

impl<I, T> Query<I, T> {
    // next pulls one element: queries are iterators (`for x in q`).
    fn next(ref self) : T? { ref self.it.next() }

    // where keeps the elements pred accepts.
    fn where(self, fn(view T) : bool pred) : Query<Where<I, T>, T> {
        Query<Where<I, T>, T> { it: Where<I, T> { src: mem.take(self.it), pred: pred } }
    }

    // select maps each element through f.
    fn select<U>(self, fn(view T) : U f) : Query<Select<I, T, U>, U> {
        Query<Select<I, T, U>, U> { it: Select<I, T, U> { src: mem.take(self.it), f: f } }
    }

    // indexed pairs each element with its position: (0, a), (1, b), ...
    fn indexed(self) : Query<Indexed<I, T>, (int, T)> {
        Query<Indexed<I, T>, (int, T)> { it: Indexed<I, T> { src: mem.take(self.it), i: 0 } }
    }

    // selectMany maps each element to a List and yields their elements in
    // order. (f returns a List, not a query, so that lambdas inside f can
    // capture f's parameter safely.)
    fn selectMany<U>(self, fn(view T) : List<U> f) : Query<SelectMany<I, T, U>, U> {
        Query<SelectMany<I, T, U>, U> { it: SelectMany<I, T, U> { src: mem.take(self.it), f: f, cur: List<U>.new(), pos: 0 } }
    }

    // take yields the first n elements.
    fn take(self, int n) : Query<Take<I, T>, T> {
        Query<Take<I, T>, T> { it: Take<I, T> { src: mem.take(self.it), left: n } }
    }

    // skip drops the first n elements.
    fn skip(self, int n) : Query<Skip<I, T>, T> {
        Query<Skip<I, T>, T> { it: Skip<I, T> { src: mem.take(self.it), n: n } }
    }

    // takeWhile yields elements until pred first rejects one.
    fn takeWhile(self, fn(view T) : bool pred) : Query<TakeWhile<I, T>, T> {
        Query<TakeWhile<I, T>, T> { it: TakeWhile<I, T> { src: mem.take(self.it), pred: pred, done: false } }
    }

    // skipWhile drops elements while pred accepts them, then yields the rest.
    fn skipWhile(self, fn(view T) : bool pred) : Query<SkipWhile<I, T>, T> {
        Query<SkipWhile<I, T>, T> { it: SkipWhile<I, T> { src: mem.take(self.it), pred: pred, started: false } }
    }

    // distinct drops repeats (by hash and ==), keeping first occurrences.
    fn distinct(self) : Query<Distinct<I, T>, T> {
        Query<Distinct<I, T>, T> { it: Distinct<I, T> { src: mem.take(self.it), seen: collections.Set<T>.new() } }
    }

    // distinctBy drops elements whose key was already seen.
    fn distinctBy<K>(self, fn(view T) : K key) : Query<DistinctBy<I, T, K>, T> {
        Query<DistinctBy<I, T, K>, T> { it: DistinctBy<I, T, K> { src: mem.take(self.it), key: key, seen: collections.Set<K>.new() } }
    }

    // concat yields this query's elements, then other's.
    fn concat<J>(self, Query<J, T> other) : Query<Concat<I, J, T>, T> {
        Query<Concat<I, J, T>, T> { it: Concat<I, J, T> { a: mem.take(self.it), b: mem.take(other.it), aDone: false } }
    }

    // zip pairs elements up, stopping at the shorter query.
    fn zip<J, U>(self, Query<J, U> other) : Query<Zip<I, J, T, U>, (T, U)> {
        Query<Zip<I, J, T, U>, (T, U)> { it: Zip<I, J, T, U> { a: mem.take(self.it), b: mem.take(other.it) } }
    }

    // zip with f combines the pairs with f.
    fn zip<J, U, R>(self, Query<J, U> other, fn(view T, view U) : R f) : Query<ZipWith<I, J, T, U, R>, R> {
        Query<ZipWith<I, J, T, U, R>, R> { it: ZipWith<I, J, T, U, R> { a: mem.take(self.it), b: mem.take(other.it), f: f } }
    }

    // scan yields the running accumulation: f(seed, a), f(f(seed, a), b), ...
    fn scan<A>(self, A seed, fn(A, view T) : A f) : Query<Scan<I, T, A>, A> {
        Query<Scan<I, T, A>, A> { it: Scan<I, T, A> { src: mem.take(self.it), acc: mem.take(seed), f: f } }
    }

    // chunk yields Lists of n consecutive elements (the last may be shorter).
    fn chunk(self, int n) : Query<Chunk<I, T>, List<T>> {
        if n <= 0 { panic("linq.chunk: size {n} is not positive"); }
        Query<Chunk<I, T>, List<T>> { it: Chunk<I, T> { src: mem.take(self.it), n: n } }
    }

    // join is an inner equi-join with inner: for each element t (in order)
    // and each element u of inner with innerKey(u) == outerKey(t) (in
    // inner's order), it yields result(t, u). inner is read on the first pull.
    fn join<J, U, K, R>(self, Query<J, U> inner, fn(view T) : K outerKey, fn(view U) : K innerKey, fn(view T, view U) : R result) : Query<JoinIter<I, T, J, U, K, R>, R> {
        Query<JoinIter<I, T, J, U, K, R>, R> { it: JoinIter<I, T, J, U, K, R> {
            outer: mem.take(self.it), inner: mem.take(inner.it),
            outerKey: outerKey, innerKey: innerKey, result: result,
            lookup: Map<K, List<U>>.new(), ready: false, cur: null, matches: mem.null<List<U>>(), pos: 0,
        } }
    }

    // reverse yields the elements last first (reading them all on the first pull).
    fn reverse(self) : Query<Lazy<I, T, ReverseB<T>>, T> {
        Query<Lazy<I, T, ReverseB<T>>, T> { it: Lazy<I, T, ReverseB<T>> {
            src: mem.take(self.it), build: ReverseB<T> { unused: 0 }, out: ListDrain<T> { items: List<T>.new() }, ready: false,
        } }
    }

    // orderBy sorts by key, ascending. The sort is stable: elements with
    // equal keys keep their order. thenBy/thenByDescending add tie-breakers.
    fn orderBy<K>(self, fn(view T) : K key) : Query<Lazy<I, T, SortB<T, KeyCmp<T, K>>>, T> {
        self.sortWith(KeyCmp<T, K> { key: key, desc: false })
    }

    // orderByDescending sorts by key, descending (stable).
    fn orderByDescending<K>(self, fn(view T) : K key) : Query<Lazy<I, T, SortB<T, KeyCmp<T, K>>>, T> {
        self.sortWith(KeyCmp<T, K> { key: key, desc: true })
    }

    // order sorts the elements themselves, ascending (stable).
    fn order(self) : Query<Lazy<I, T, SortB<T, KeyCmp<T, T>>>, T> {
        self.sortWith(KeyCmp<T, T> { key: x => x, desc: false })
    }

    // orderWith sorts by less(a, b) ("a goes first"), stably.
    fn orderWith(self, fn(view T, view T) : bool less) : Query<Lazy<I, T, SortB<T, LessCmp<T>>>, T> {
        self.sortWith(LessCmp<T> { less: less })
    }

    priv fn sortWith<C>(self, C c) : Query<Lazy<I, T, SortB<T, C>>, T> {
        Query<Lazy<I, T, SortB<T, C>>, T> { it: Lazy<I, T, SortB<T, C>> {
            src: mem.take(self.it), build: SortB<T, C> { cmp: mem.take(c) }, out: ListDrain<T> { items: List<T>.new() }, ready: false,
        } }
    }

    // groupBy groups the elements by key, yielding a Grouping { key, items }
    // per distinct key, in order of first appearance; items keep source order.
    fn groupBy<K>(self, fn(view T) : K key) : Query<Lazy<I, Grouping<K, T>, GroupB<T, K>>, Grouping<K, T>> {
        Query<Lazy<I, Grouping<K, T>, GroupB<T, K>>, Grouping<K, T>> { it: Lazy<I, Grouping<K, T>, GroupB<T, K>> {
            src: mem.take(self.it), build: GroupB<T, K> { key: key }, out: ListDrain<Grouping<K, T>> { items: List<Grouping<K, T>>.new() }, ready: false,
        } }
    }
}

// thenBy and thenByDescending refine an orderBy (or a previous thenBy).
impl<I, T, C> Query<Lazy<I, T, SortB<T, C>>, T> {
    fn thenBy<K>(self, fn(view T) : K key) : Query<Lazy<I, T, SortB<T, Then<C, KeyCmp<T, K>>>>, T> {
        self.thenWith(KeyCmp<T, K> { key: key, desc: false })
    }

    fn thenByDescending<K>(self, fn(view T) : K key) : Query<Lazy<I, T, SortB<T, Then<C, KeyCmp<T, K>>>>, T> {
        self.thenWith(KeyCmp<T, K> { key: key, desc: true })
    }

    priv fn thenWith<D>(self, D d) : Query<Lazy<I, T, SortB<T, Then<C, D>>>, T> {
        var lz = mem.take(self.it);
        Query<Lazy<I, T, SortB<T, Then<C, D>>>, T> { it: Lazy<I, T, SortB<T, Then<C, D>>> {
            src: mem.take(lz.src),
            build: SortB<T, Then<C, D>> { cmp: Then<C, D> { first: mem.take(lz.build.cmp), second: mem.take(d) } },
            out: ListDrain<T> { items: List<T>.new() }, ready: false,
        } }
    }
}

// flatten yields the elements of each List in a query of Lists.
impl<I, U> Query<I, List<U>> {
    fn flatten(self) : Query<Flatten<I, U>, U> {
        Query<Flatten<I, U>, U> { it: Flatten<I, U> { src: mem.take(self.it), cur: List<U>.new(), pos: 0 } }
    }
}

// ---------------------------------------------------------------- terminal operators

impl<I, T> Query<I, T> {
    fn toList(self) : List<T> {
        var r = List<T>.new();
        for x in self { ref r.push(x); }
        r
    }

    // toSet collects the distinct elements.
    fn toSet(self) : collections.Set<T> {
        var r = collections.Set<T>.new();
        for x in self { ref r.add(x); }
        r
    }

    fn toSortedSet(self) : collections.SortedSet<T> {
        var r = collections.SortedSet<T>.new();
        for x in self { ref r.add(x); }
        r
    }

    // toMap maps key(x) to x; a later element replaces an earlier one with the same key.
    fn toMap<K>(self, fn(view T) : K key) : Map<K, T> {
        var r = Map<K, T>.new();
        for x in self { ref r.set(key(x), x); }
        r
    }

    // toMap with value maps key(x) to value(x).
    fn toMap<K, V>(self, fn(view T) : K key, fn(view T) : V value) : Map<K, V> {
        var r = Map<K, V>.new();
        for x in self { ref r.set(key(x), value(x)); }
        r
    }

    // toLookup maps each key to the List of elements with that key.
    fn toLookup<K>(self, fn(view T) : K key) : collections.MultiMap<K, T> {
        var r = collections.MultiMap<K, T>.new();
        for x in self { ref r.add(key(x), x); }
        r
    }

    // each runs f on every element.
    fn each(self, fn(view T) f) {
        for x in self { f(x); }
    }

    fn count(self) : int {
        var n = 0;
        for x in self { n += 1; }
        n
    }

    fn count(self, fn(view T) : bool pred) : int {
        var n = 0;
        for x in self { if pred(x) { n += 1; } }
        n
    }

    // any reports whether there is an element (stopping at the first).
    fn any(self) : bool {
        var q = self;
        let v = ref q.next();
        v != null
    }

    fn any(self, fn(view T) : bool pred) : bool {
        for x in self { if pred(x) { return true; } }
        false
    }

    // all reports whether pred accepts every element (true when empty).
    fn all(self, fn(view T) : bool pred) : bool {
        for x in self { if !pred(x) { return false; } }
        true
    }

    fn contains(self, view T v) : bool {
        for x in self { if x == v { return true; } }
        false
    }

    // first is the first element; it panics when there is none.
    fn first(self) : T {
        var q = self;
        let v = ref q.next();
        if v == null { panic("linq: first of an empty query"); }
        v
    }

    fn first(self, fn(view T) : bool pred) : T {
        for x in self { if pred(x) { return x; } }
        panic("linq: no element matches first")
    }

    // firstOrNull is the first element, or null.
    fn firstOrNull(self) : T? {
        var q = self;
        ref q.next()
    }

    fn firstOrNull(self, fn(view T) : bool pred) : T? {
        for x in self { if pred(x) { return x; } }
        null
    }

    // last is the last element; it panics when there is none.
    fn last(self) : T {
        let v = self.lastOrNull();
        if v == null { panic("linq: last of an empty query"); }
        v
    }

    fn last(self, fn(view T) : bool pred) : T {
        let v = self.lastOrNull(pred);
        if v == null { panic("linq: no element matches last"); }
        v
    }

    fn lastOrNull(self) : T? {
        var T? r = null;
        for x in self { r = x; }
        r
    }

    fn lastOrNull(self, fn(view T) : bool pred) : T? {
        var T? r = null;
        for x in self { if pred(x) { r = x; } }
        r
    }

    // single is the only element; it panics unless there is exactly one.
    fn single(self) : T {
        var q = self;
        let v = ref q.next();
        if v == null { panic("linq: single of an empty query"); }
        let more = ref q.next();
        if more != null { panic("linq: single of a query with more than one element"); }
        v
    }

    fn single(self, fn(view T) : bool pred) : T { self.where(pred).single() }

    // singleOrNull is the only element, or null when there are none or several.
    fn singleOrNull(self) : T? {
        var q = self;
        let v = ref q.next();
        if v == null { return null; }
        let more = ref q.next();
        if more != null { return null; }
        v
    }

    fn singleOrNull(self, fn(view T) : bool pred) : T? { self.where(pred).singleOrNull() }

    // elementAt is element i (from 0); it panics when there are not enough.
    fn elementAt(self, int i) : T {
        let v = self.elementAtOrNull(i);
        if v == null { panic("linq: elementAt({i}) is out of range"); }
        v
    }

    fn elementAtOrNull(self, int i) : T? {
        if i < 0 { return null; }
        var q = self;
        var k = 0;
        loop {
            let v = ref q.next();
            if v == null { return null; }
            if k == i { return v; }
            k += 1;
        }
    }

    // sum adds the elements (any type with + and T(0): numbers, vectors).
    fn sum(self) : T {
        var acc = T(0);
        for x in self { acc = acc + x; }
        acc
    }

    // sum with f adds f(x) for each element.
    fn sum<U>(self, fn(view T) : U f) : U {
        var acc = U(0);
        for x in self { acc = acc + f(x); }
        acc
    }

    // min and max are the smallest and largest elements (by <), or null.
    fn min(self) : T? {
        var q = self;
        var m = ref q.next();
        let got = m != null;
        if !got { return null; }
        var best = mem.take(m)!;
        for x in q { if x < best { best = x; } }
        best
    }

    fn max(self) : T? {
        var q = self;
        var m = ref q.next();
        let got = m != null;
        if !got { return null; }
        var best = mem.take(m)!;
        for x in q { if best < x { best = x; } }
        best
    }

    // minBy and maxBy are the first element with the smallest / largest key, or null.
    fn minBy<K>(self, fn(view T) : K key) : T? {
        var q = self;
        var m = ref q.next();
        let got = m != null;
        if !got { return null; }
        var best = mem.take(m)!;
        var bestKey = key(best);
        for x in q {
            let k = key(x);
            if k < bestKey {
                bestKey = k;
                best = x;
            }
        }
        best
    }

    fn maxBy<K>(self, fn(view T) : K key) : T? {
        var q = self;
        var m = ref q.next();
        let got = m != null;
        if !got { return null; }
        var best = mem.take(m)!;
        var bestKey = key(best);
        for x in q {
            let k = key(x);
            if bestKey < k {
                bestKey = k;
                best = x;
            }
        }
        best
    }

    // average is the mean as an f64, or null when empty.
    fn average(self) : f64? {
        var f64 total = 0.0;
        var n = 0;
        for x in self {
            total += f64(x);
            n += 1;
        }
        if n == 0 { return null; }
        total / f64(n)
    }

    // average with f is the mean of f(x).
    fn average<U>(self, fn(view T) : U f) : f64? {
        var f64 total = 0.0;
        var n = 0;
        for x in self {
            total += f64(f(x));
            n += 1;
        }
        if n == 0 { return null; }
        total / f64(n)
    }

    // aggregate folds the elements: f(...f(f(seed, a), b)..., z).
    fn aggregate<A>(self, A seed, fn(A, view T) : A f) : A {
        var acc = mem.take(seed);
        for x in self { acc = f(mem.take(acc), x); }
        acc
    }

    // aggregate without a seed starts from the first element (null when empty).
    fn aggregate(self, fn(T, view T) : T f) : T? {
        var q = self;
        var m = ref q.next();
        let got = m != null;
        if !got { return null; }
        var acc = mem.take(m)!;
        for x in q { acc = f(mem.take(acc), x); }
        acc
    }

    // sequenceEqual reports whether both queries yield equal elements in order.
    fn sequenceEqual<J>(self, Query<J, T> other) : bool {
        var a = self;
        var b = other;
        loop {
            let x = ref a.next();
            let y = ref b.next();
            if x == null || y == null { return x == null && y == null; }
            if x != y { return false; }
        }
    }

    // joinStr formats the elements and joins them with sep.
    fn joinStr(self, str sep) : str {
        var b = StrBuf.new();
        var first = true;
        for x in self {
            if !first { ref b.write(sep); }
            first = false;
            core.fmt(ref b, x, "");
        }
        ref b.take()
    }
}
