// Iterator adapters behind Query. Each is a plain struct with two ways to
// run it:
//
//   next(ref self) : X?            pull one element (for loops, first, zip)
//   walk(self, fn(view X) : bool)  push every element to f until f returns
//                                  false; reports whether it ran to the end
//
// Terminal operators (toList, count, sum, ...) use walk: each adapter
// wraps f in a lambda and walks its source, and once inlined the chain is
// the loop one would write by hand. Pulling through next works as well,
// but the optimizer keeps more of each nullable's flag tests. walk
// consumes the adapter, whatever state next left it in. Neither allocates
// per element.

import std.collections;

// SliceIter yields copies of a Slice's elements (List and Slice queries).
struct SliceIter<T> {
    priv Slice<T> s;
    priv int i;
}

impl<T> SliceIter<T> {
    fn next(ref self) : T? unsafe {
        if self.i >= self.s.len() { return null; }
        self.i += 1;
        self.s.data()[self.i - 1]
    }

    fn walk(self, fn(view T) : bool f) : bool unsafe {
        let p = self.s.data();
        let n = self.s.len();
        var i = self.i;
        while i < n {
            if !f(p[i]) { return false; }
            i += 1;
        }
        true
    }
}

// Pull gives walk to an iterator that only has next (the collections'
// iterators, Map's, and any passed to fromIter).
struct Pull<I, T> {
    priv I it;
}

impl<I, T> Pull<I, T> {
    fn next(ref self) : T? { ref self.it.next() }

    fn walk(self, fn(view T) : bool f) : bool { walkByNext(ref self.it, f) }
}

// walkByNext is walk on top of next.
fn walkByNext<I, T>(ref I it, fn(view T) : bool f) : bool {
    loop {
        let v = ref it.next();
        if v == null { return true; }
        if !f(v) { return false; }
    }
}

// RangeIter yields start, start + step, ... while before end.
struct RangeIter {
    priv int cur;
    priv int end;
    priv int step;
}

impl RangeIter {
    fn next(ref self) : int? {
        if self.step > 0 ? self.cur >= self.end : self.cur <= self.end { return null; }
        let v = self.cur;
        self.cur += self.step;
        v
    }

    fn walk(self, fn(view int) : bool f) : bool {
        var c = self.cur;
        let e = self.end;
        let st = self.step;
        while st > 0 ? c < e : c > e {
            if !f(c) { return false; }
            c += st;
        }
        true
    }
}

// RepeatIter yields copies of one value n times.
struct RepeatIter<T> {
    priv T v;
    priv int left;
}

impl<T> RepeatIter<T> {
    fn next(ref self) : T? {
        if self.left <= 0 { return null; }
        self.left -= 1;
        self.v
    }

    fn walk(self, fn(view T) : bool f) : bool {
        var left = self.left;
        while left > 0 {
            if !f(self.v) { return false; }
            left -= 1;
        }
        true
    }
}

// ListDrain yields a List's elements by moving them out, last first.
// Operators that must see the whole input first (orderBy, reverse,
// groupBy) collect into one, so only their buffer is allocated.
struct ListDrain<T> {
    priv List<T> items;
}

impl<T> ListDrain<T> {
    fn next(ref self) : T? { ref self.items.pop() }

    fn walk(self, fn(view T) : bool f) : bool {
        var items = mem.take(self.items);
        loop {
            let v = ref items.pop();
            if v == null { return true; }
            if !f(v) { return false; }
        }
    }
}

struct Where<I, T> {
    priv I src;
    priv fn(view T) : bool pred;
}

impl<I, T> Where<I, T> {
    fn next(ref self) : T? {
        loop {
            let v = ref self.src.next();
            if v == null { return null; }
            if self.pred(v) { return v; }
        }
    }

    fn walk(self, fn(view T) : bool f) : bool {
        let p = self.pred;
        mem.take(self.src).walk(x => !p(x) || f(x))
    }
}

struct Select<I, T, U> {
    priv I src;
    priv fn(view T) : U f;
}

impl<I, T, U> Select<I, T, U> {
    fn next(ref self) : U? {
        let v = ref self.src.next();
        if v == null { return null; }
        self.f(v)
    }

    fn walk(self, fn(view U) : bool f) : bool {
        let g = self.f;
        mem.take(self.src).walk(x => f(g(x)))
    }
}

struct Indexed<I, T> {
    priv I src;
    priv int i;
}

impl<I, T> Indexed<I, T> {
    fn next(ref self) : (int, T)? {
        // test through a bool, not `v == null`, so v is not narrowed and
        // can be moved into the tuple instead of copied
        var v = ref self.src.next();
        let got = v != null;
        if !got { return null; }
        self.i += 1;
        (self.i - 1, mem.take(v)!)
    }

    fn walk(self, fn(view (int, T)) : bool f) : bool {
        var i = self.i;
        mem.take(self.src).walk(x => {
            let t = (i, x);
            i += 1;
            f(t)
        })
    }
}

// SelectMany runs f for each source element and yields the List's
// elements (moved out) in order.
struct SelectMany<I, T, U> {
    priv I src;
    priv fn(view T) : List<U> f;
    priv List<U> cur;
    priv int pos;
}

impl<I, T, U> SelectMany<I, T, U> {
    fn next(ref self) : U? unsafe {
        while self.pos >= self.cur.len {
            let v = ref self.src.next();
            if v == null { return null; }
            self.cur = self.f(v);
            self.pos = 0;
        }
        self.pos += 1;
        self.cur[self.pos - 1]
    }

    fn walk(self, fn(view U) : bool f) : bool {
        var k = self.pos;
        while k < self.cur.len {
            if !f(self.cur[k]) { return false; }
            k += 1;
        }
        let g = self.f;
        mem.take(self.src).walk(x => g(x).all(u => f(u)))
    }
}

// Flatten yields the elements of each List the source yields.
struct Flatten<I, U> {
    priv I src;
    priv List<U> cur;
    priv int pos;
}

impl<I, U> Flatten<I, U> {
    fn next(ref self) : U? {
        while self.pos >= self.cur.len {
            let v = ref self.src.next();
            if v == null { return null; }
            self.cur = v;
            self.pos = 0;
        }
        self.pos += 1;
        self.cur[self.pos - 1]
    }

    fn walk(self, fn(view U) : bool f) : bool {
        var k = self.pos;
        while k < self.cur.len {
            if !f(self.cur[k]) { return false; }
            k += 1;
        }
        mem.take(self.src).walk(l => l.all(u => f(u)))
    }
}

struct Take<I, T> {
    priv I src;
    priv int left;
}

impl<I, T> Take<I, T> {
    fn next(ref self) : T? {
        if self.left <= 0 { return null; }
        self.left -= 1;
        ref self.src.next()
    }

    fn walk(self, fn(view T) : bool f) : bool {
        if self.left <= 0 { return true; }
        var left = self.left;
        var stopped = false;
        mem.take(self.src).walk(x => {
            left -= 1;
            if !f(x) {
                stopped = true;
                return false;
            }
            left > 0
        });
        !stopped
    }
}

struct Skip<I, T> {
    priv I src;
    priv int n;
}

impl<I, T> Skip<I, T> {
    fn next(ref self) : T? {
        while self.n > 0 {
            self.n -= 1;
            let v = ref self.src.next();
            if v == null { return null; }
        }
        ref self.src.next()
    }

    fn walk(self, fn(view T) : bool f) : bool {
        var n = self.n;
        mem.take(self.src).walk(x => {
            if n > 0 {
                n -= 1;
                return true;
            }
            f(x)
        })
    }
}

struct TakeWhile<I, T> {
    priv I src;
    priv fn(view T) : bool pred;
    priv bool done;
}

impl<I, T> TakeWhile<I, T> {
    fn next(ref self) : T? {
        if self.done { return null; }
        let v = ref self.src.next();
        if v == null { return null; }
        if !self.pred(v) {
            self.done = true;
            return null;
        }
        v
    }

    fn walk(self, fn(view T) : bool f) : bool {
        if self.done { return true; }
        let p = self.pred;
        var stopped = false;
        mem.take(self.src).walk(x => {
            if !p(x) { return false; }
            if !f(x) {
                stopped = true;
                return false;
            }
            true
        });
        !stopped
    }
}

struct SkipWhile<I, T> {
    priv I src;
    priv fn(view T) : bool pred;
    priv bool started;
}

impl<I, T> SkipWhile<I, T> {
    fn next(ref self) : T? {
        if self.started { return ref self.src.next(); }
        loop {
            let v = ref self.src.next();
            if v == null { return null; }
            if !self.pred(v) {
                self.started = true;
                return v;
            }
        }
    }

    fn walk(self, fn(view T) : bool f) : bool {
        let p = self.pred;
        var skipping = !self.started;
        mem.take(self.src).walk(x => {
            if skipping {
                if p(x) { return true; }
                skipping = false;
            }
            f(x)
        })
    }
}

// Distinct remembers what it has yielded in a Set (hash and ==).
struct Distinct<I, T> {
    priv I src;
    priv collections.Set<T> seen;
}

impl<I, T> Distinct<I, T> {
    fn next(ref self) : T? {
        loop {
            let v = ref self.src.next();
            if v == null { return null; }
            if ref self.seen.add(v) { return v; }
        }
    }

    fn walk(self, fn(view T) : bool f) : bool {
        var seen = mem.take(self.seen);
        mem.take(self.src).walk(x => {
            let fresh = ref seen.add(x);
            !fresh || f(x)
        })
    }
}

struct DistinctBy<I, T, K> {
    priv I src;
    priv fn(view T) : K key;
    priv collections.Set<K> seen;
}

impl<I, T, K> DistinctBy<I, T, K> {
    fn next(ref self) : T? {
        loop {
            let v = ref self.src.next();
            if v == null { return null; }
            if ref self.seen.add(self.key(v)) { return v; }
        }
    }

    fn walk(self, fn(view T) : bool f) : bool {
        let key = self.key;
        var seen = mem.take(self.seen);
        mem.take(self.src).walk(x => {
            let fresh = ref seen.add(key(x));
            !fresh || f(x)
        })
    }
}

struct Concat<I, J, T> {
    priv I a;
    priv J b;
    priv bool aDone;
}

impl<I, J, T> Concat<I, J, T> {
    fn next(ref self) : T? {
        if !self.aDone {
            let v = ref self.a.next();
            if v != null { return v; }
            self.aDone = true;
        }
        ref self.b.next()
    }

    fn walk(self, fn(view T) : bool f) : bool {
        if !self.aDone && !mem.take(self.a).walk(f) { return false; }
        mem.take(self.b).walk(f)
    }
}

struct Zip<I, J, T, U> {
    priv I a;
    priv J b;
}

impl<I, J, T, U> Zip<I, J, T, U> {
    fn next(ref self) : (T, U)? {
        var x = ref self.a.next();
        let gotX = x != null;
        if !gotX { return null; }
        var y = ref self.b.next();
        let gotY = y != null;
        if !gotY { return null; }
        (mem.take(x)!, mem.take(y)!)   // moved, not copied (see Indexed)
    }

    fn walk(self, fn(view (T, U)) : bool f) : bool { walkByNext(ref self, f) }
}

struct ZipWith<I, J, T, U, R> {
    priv I a;
    priv J b;
    priv fn(view T, view U) : R f;
}

impl<I, J, T, U, R> ZipWith<I, J, T, U, R> {
    fn next(ref self) : R? {
        let x = ref self.a.next();
        if x == null { return null; }
        let y = ref self.b.next();
        if y == null { return null; }
        self.f(x, y)
    }

    fn walk(self, fn(view R) : bool f) : bool { walkByNext(ref self, f) }
}

// Scan yields each running accumulation.
struct Scan<I, T, A> {
    priv I src;
    priv A acc;
    priv fn(A, view T) : A f;
}

impl<I, T, A> Scan<I, T, A> {
    fn next(ref self) : A? {
        let v = ref self.src.next();
        if v == null { return null; }
        self.acc = self.f(mem.take(self.acc), v);
        self.acc
    }

    fn walk(self, fn(view A) : bool f) : bool {
        let g = self.f;
        var acc = mem.take(self.acc);
        mem.take(self.src).walk(x => {
            acc = g(mem.take(acc), x);
            f(acc)
        })
    }
}

// Chunk yields Lists of up to n consecutive elements.
struct Chunk<I, T> {
    priv I src;
    priv int n;
}

impl<I, T> Chunk<I, T> {
    fn next(ref self) : List<T>? {
        var r = List<T>.withCapacity(self.n < 64 ? self.n : 64);
        while r.len < self.n {
            let v = ref self.src.next();
            if v == null { break; }
            ref r.push(v);
        }
        if r.len == 0 { return null; }
        r
    }

    fn walk(self, fn(view List<T>) : bool f) : bool {
        let n = self.n;
        var cur = List<T>.new();
        var stopped = false;
        mem.take(self.src).walk(x => {
            ref cur.push(x);
            if cur.len < n { return true; }
            let go = f(cur);
            cur = List<T>.new();
            if !go { stopped = true; }
            go
        });
        if stopped { return false; }
        cur.len == 0 || f(cur)
    }
}

// Lazy defers collecting a source into a ListDrain until the first next,
// then yields from it: what orderBy, reverse and groupBy build on.
struct Lazy<I, T, B> {
    priv I src;
    priv B build;
    priv ListDrain<T> out;
    priv bool ready;
}

impl<I, T, B> Lazy<I, T, B> {
    fn next(ref self) : T? {
        if !self.ready {
            self.ready = true;
            self.out = ListDrain<T> { items: self.build.run(ref self.src) };
        }
        ref self.out.next()
    }

    fn walk(self, fn(view T) : bool f) : bool {
        if !self.ready { return ListDrain<T> { items: self.build.run(ref self.src) }.walk(f); }
        mem.take(self.out).walk(f)
    }
}

// JoinIter is an inner (equi-)join: for each outer element, in order, it
// yields result(outer, inner) for every inner element with the same key,
// in inner order. The inner side is read into a lookup on the first next.
struct JoinIter<I, T, J, U, K, R> {
    priv I outer;
    priv J inner;
    priv fn(view T) : K outerKey;
    priv fn(view U) : K innerKey;
    priv fn(view T, view U) : R result;
    priv Map<K, List<U>> lookup;
    priv bool ready;
    priv T? cur;
    priv *List<U> matches;
    priv int pos;
}

impl<I, T, J, U, K, R> JoinIter<I, T, J, U, K, R> {
    fn next(ref self) : R? unsafe {
        if !self.ready {
            self.ready = true;
            loop {
                let u = ref self.inner.next();
                if u == null { break; }
                let k = self.innerKey(u);
                var p = self.lookup.slotOf(k);
                if mem.isNull(p) {
                    var l = List<U>.new();
                    ref l.push(u);
                    ref self.lookup.set(k, l);
                } else {
                    ref p[0].push(u);
                }
            }
        }
        loop {
            if !mem.isNull(self.matches) && self.pos < self.matches[0].len {
                self.pos += 1;
                let c = self.cur;
                if c != null { return self.result(c, self.matches[0][self.pos - 1]); }
            }
            let t = ref self.outer.next();
            if t == null { return null; }
            self.matches = self.lookup.slotOf(self.outerKey(t));
            self.pos = 0;
            self.cur = t;
        }
    }

    fn walk(self, fn(view R) : bool f) : bool { walkByNext(ref self, f) }
}
