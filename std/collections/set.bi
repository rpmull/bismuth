// collections: generic collection types beyond the prelude's List and Map.
//
//   import collections;
//   var seen = collections.Set<str>();
//   ref seen.add("ryan");
//
// Every type here owns its elements: they are moved in by the mutating
// calls, dropped exactly once when removed or when the collection is
// dropped, and copied (with their own clone/copy glue) when the collection
// is copied. Reading calls (get, front, first, iteration) return copies.
// Mutating a collection while iterating it is not allowed (the iterator
// would read freed memory), as with List and Map.

// ---------------------------------------------------------------- Set

// Set<T>: a hash set with open addressing (linear probing), hashed with
// core.hash and compared with ==, like Map's keys.
struct Set<T> {
    priv *T ks;
    priv *u8 used;   // 0 empty, 1 full, 2 deleted
    priv int count;
    priv int cap;    // a power of two, or 0
    priv int tombs;
}

impl<T> Set<T> {
    fn new() : Set<T> { Set<T> { ks: mem.null<T>(), used: mem.null<u8>(), count: 0, cap: 0, tombs: 0 } }

    // fromList makes a set of the distinct elements of xs.
    fn fromList(view List<T> xs) : Set<T> {
        var s = Set<T>.new();
        for x in xs { ref s.add(x); }
        s
    }

    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }

    priv fn findSlot(view self, view T k) : int unsafe {
        if self.cap == 0 { return -1; }
        let mask = self.cap - 1;
        var i = int(u64.wrap(core.hash(k)) & u64(mask));
        loop {
            let u = self.used[i];
            if u == 0 { return -1; }
            if u == 1 && self.ks[i] == k { return i; }
            i = (i + 1) & mask;
        }
    }

    // rehash moves every element into a fresh table of nc slots.
    priv fn rehash(ref self, int nc) unsafe {
        let oldK = self.ks;
        let oldU = self.used;
        let oldCap = self.cap;
        self.ks = mem.alloc<T>(nc);
        self.used = mem.allocZeroed<u8>(nc);
        self.cap = nc;
        self.count = 0;
        self.tombs = 0;
        var i = 0;
        while i < oldCap {
            if oldU[i] == 1 { ref self.insertRaw(mem.read(oldK, i)); }
            i += 1;
        }
        mem.free(oldK);
        mem.free(oldU);
    }

    priv fn insertRaw(ref self, T k) unsafe {
        let mask = self.cap - 1;
        var i = int(u64.wrap(core.hash(k)) & u64(mask));
        while self.used[i] == 1 { i = (i + 1) & mask; }
        if self.used[i] == 2 { self.tombs -= 1; }
        mem.write(self.ks, i, mem.take(k));
        self.used[i] = 1;
        self.count += 1;
    }

    // add inserts x; it reports whether x was new (false: already present,
    // and x is dropped).
    fn add(ref self, T x) : bool unsafe {
        if (self.count + self.tombs + 1) * 4 > self.cap * 3 {
            // mostly tombstones: rehash in place; else grow
            var nc = self.cap;
            if (self.count + 1) * 2 > self.cap { nc = self.cap * 2; }
            if nc < 8 { nc = 8; }
            ref self.rehash(nc);
        }
        let mask = self.cap - 1;
        var i = int(u64.wrap(core.hash(x)) & u64(mask));
        var spare = -1;
        loop {
            let u = self.used[i];
            if u == 0 { break; }
            if u == 1 {
                if self.ks[i] == x { return false; }
            } else if spare < 0 {
                spare = i;
            }
            i = (i + 1) & mask;
        }
        if spare >= 0 {
            i = spare;
            self.tombs -= 1;
        }
        mem.write(self.ks, i, mem.take(x));
        self.used[i] = 1;
        self.count += 1;
        true
    }

    // remove deletes x; it reports whether x was present.
    fn remove(ref self, view T x) : bool unsafe {
        let at = self.findSlot(x);
        if at < 0 { return false; }
        mem.drop(self.ks, at);
        self.used[at] = 2;
        self.count -= 1;
        self.tombs += 1;
        true
    }

    fn has(view self, view T x) : bool { self.findSlot(x) >= 0 }
    fn contains(view self, view T x) : bool { self.findSlot(x) >= 0 }

    // addAll adds every element of other.
    fn addAll(ref self, view Set<T> other) {
        for x in other { ref self.add(x); }
    }

    // union is a new set of the elements in self or other.
    fn union(view self, view Set<T> other) : Set<T> {
        var r = self.clone();
        for x in other { ref r.add(x); }
        r
    }

    // intersect is a new set of the elements in both.
    fn intersect(view self, view Set<T> other) : Set<T> {
        var r = Set<T>.new();
        if self.count <= other.count {
            for x in self { if other.has(x) { ref r.add(x); } }
        } else {
            for x in other { if self.has(x) { ref r.add(x); } }
        }
        r
    }

    // difference is a new set of the elements of self not in other.
    fn difference(view self, view Set<T> other) : Set<T> {
        var r = Set<T>.new();
        for x in self { if !other.has(x) { ref r.add(x); } }
        r
    }

    // symmetricDifference is a new set of the elements in exactly one of them.
    fn symmetricDifference(view self, view Set<T> other) : Set<T> {
        var r = self.difference(other);
        for x in other { if !self.has(x) { ref r.add(x); } }
        r
    }

    // isSubset reports whether every element of self is in other.
    fn isSubset(view self, view Set<T> other) : bool {
        if self.count > other.count { return false; }
        for x in self { if !other.has(x) { return false; } }
        true
    }

    fn isSuperset(view self, view Set<T> other) : bool { other.isSubset(self) }

    fn isDisjoint(view self, view Set<T> other) : bool {
        if self.count <= other.count {
            for x in self { if other.has(x) { return false; } }
        } else {
            for x in other { if self.has(x) { return false; } }
        }
        true
    }

    // equals reports whether both sets hold the same elements. (== on two
    // sets compares their storage, as for List and Map, not the elements.)
    fn equals(view self, view Set<T> other) : bool {
        self.count == other.count && self.isSubset(other)
    }

    fn toList(view self) : List<T> {
        var r = List<T>.withCapacity(self.count);
        for x in self { ref r.push(x); }
        r
    }

    // iter yields copies of the elements in table order (unspecified).
    fn iter(view self) : SetIter<T> { SetIter<T> { ks: self.ks, used: self.used, cap: self.cap, i: 0 } }

    fn clear(ref self) unsafe {
        if self.cap == 0 { return; }
        if !mem.needsDrop<T>() {
            core.memset(self.used, 0, self.cap);
            self.count = 0;
            self.tombs = 0;
            return;
        }
        var i = 0;
        while i < self.cap {
            if self.used[i] == 1 { mem.drop(self.ks, i); }
            self.used[i] = 0;
            i += 1;
        }
        self.count = 0;
        self.tombs = 0;
    }

    fn drop(ref self) unsafe {
        if mem.needsDrop<T>() {
            var i = 0;
            while i < self.cap {
                if self.used[i] == 1 { mem.drop(self.ks, i); }
                i += 1;
            }
        }
        mem.free(self.ks);
        mem.free(self.used);
    }

    fn clone(view self) : Set<T> unsafe {
        var r = Set<T>.new();
        if self.count == 0 { return r; }
        ref r.rehash(self.cap);
        for x in self { ref r.insertRaw(x); }
        r
    }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.writeByte(123);
        var first = true;
        for x in self {
            if !first { ref b.write(", "); }
            first = false;
            core.fmtQuoted(ref b, x, spec);
        }
        ref b.writeByte(125);
    }
}

// SetIter yields copies of a Set's elements.
struct SetIter<T> {
    priv *T ks;
    priv *u8 used;
    priv int cap;
    priv int i;
}

impl<T> SetIter<T> {
    fn next(ref self) : T? unsafe {
        while self.i < self.cap {
            let at = self.i;
            self.i += 1;
            if self.used[at] == 1 { return self.ks[at]; }
        }
        null
    }
}

// ---------------------------------------------------------------- helpers

// ArrayIter yields copies of n contiguous elements (Stack, PriorityQueue).
struct ArrayIter<T> {
    priv *T p;
    priv int n;
    priv int i;
}

impl<T> ArrayIter<T> {
    fn next(ref self) : T? unsafe {
        if self.i >= self.n { return null; }
        self.i += 1;
        self.p[self.i - 1]
    }
}

unsafe fn arrayIter<T>(*T p, int n) : ArrayIter<T> { ArrayIter<T> { p: p, n: n, i: 0 } }

// swapElems swaps p[i] and p[j] bitwise (no copies, no drops).
unsafe fn swapElems<T>(*T p, int i, int j) {
    var a = mem.read(p, i);
    mem.copy(mem.offset(p, i), mem.offset(p, j), 1);
    mem.write(p, j, mem.take(a));
}
