// ---------------------------------------------------------------- BitSet

// popCount is the number of set bits in x.
fn popCount(u64 x) : int {
    var v = x - ((x >> 1) & 0x5555555555555555);
    v = (v & 0x3333333333333333) + ((v >> 2) & 0x3333333333333333);
    v = (v + (v >> 4)) & 0x0f0f0f0f0f0f0f0f;
    int((v * 0x0101010101010101) >> 56)
}

// trailingZeros is the index of the lowest set bit of x (64 for 0).
fn trailingZeros(u64 x) : int {
    if x == 0 { return 64; }
    popCount((x & (0 - x)) - 1)
}

// BitSet: a set of small non-negative integers, one bit each, growing as
// needed. `for i in bits` yields the members in ascending order.
struct BitSet {
    priv *u64 words;
    priv int nwords;
}

impl BitSet {
    fn new() : BitSet { BitSet { words: mem.null<u64>(), nwords: 0 } }

    // withCapacity has room for 0..n without growing.
    fn withCapacity(int n) : BitSet {
        var b = BitSet.new();
        ref b.grow((n + 63) / 64);
        b
    }

    fn fromList(view List<int> xs) : BitSet {
        var b = BitSet.new();
        for x in xs { ref b.add(x); }
        b
    }

    priv fn grow(ref self, int nw) unsafe {
        if nw <= self.nwords { return; }
        var n = self.nwords * 2;
        if n < nw { n = nw; }
        self.words = mem.realloc(self.words, n);
        mem.zero(mem.offset(self.words, self.nwords), n - self.nwords);
        self.nwords = n;
    }

    priv fn word(view self, int w) : u64 unsafe { w < self.nwords ? self.words[w] : 0 }

    // capacity is the number of bits held without growing.
    fn capacity(view self) : int { self.nwords * 64 }

    // add sets bit i; it reports whether it was clear.
    fn add(ref self, int i) : bool unsafe {
        if i < 0 { panic("BitSet: negative index {i}"); }
        ref self.grow(i / 64 + 1);
        let m = u64(1) << u64(i % 64);
        let old = self.words[i / 64];
        self.words[i / 64] = old | m;
        (old & m) == 0
    }

    // remove clears bit i; it reports whether it was set.
    fn remove(ref self, int i) : bool unsafe {
        if i < 0 || i / 64 >= self.nwords { return false; }
        let m = u64(1) << u64(i % 64);
        let old = self.words[i / 64];
        self.words[i / 64] = old & ~m;
        (old & m) != 0
    }

    // toggle flips bit i.
    fn toggle(ref self, int i) {
        if self.has(i) { ref self.remove(i); } else { ref self.add(i); }
    }

    fn has(view self, int i) : bool unsafe {
        if i < 0 || i / 64 >= self.nwords { return false; }
        (self.words[i / 64] >> u64(i % 64)) & 1 == 1
    }

    fn contains(view self, int i) : bool { self.has(i) }

    // count is the number of members.
    fn count(view self) : int unsafe {
        var n = 0;
        var w = 0;
        while w < self.nwords {
            n += popCount(self.words[w]);
            w += 1;
        }
        n
    }

    fn len(view self) : int { self.count() }

    fn isEmpty(view self) : bool unsafe {
        var w = 0;
        while w < self.nwords {
            if self.words[w] != 0 { return false; }
            w += 1;
        }
        true
    }

    // first is the smallest member.
    fn first(view self) : int? unsafe {
        var w = 0;
        while w < self.nwords {
            if self.words[w] != 0 { return w * 64 + trailingZeros(self.words[w]); }
            w += 1;
        }
        null
    }

    // last is the largest member.
    fn last(view self) : int? unsafe {
        var w = self.nwords - 1;
        while w >= 0 {
            let x = self.words[w];
            if x != 0 {
                var b = 63;
                while (x >> u64(b)) & 1 == 0 { b -= 1; }
                return w * 64 + b;
            }
            w -= 1;
        }
        null
    }

    fn clear(ref self) unsafe { mem.zero(self.words, self.nwords); }

    // unionWith adds every member of other (self |= other).
    fn unionWith(ref self, view BitSet other) unsafe {
        ref self.grow(other.nwords);
        var w = 0;
        while w < other.nwords {
            self.words[w] = self.words[w] | other.words[w];
            w += 1;
        }
    }

    // intersectWith keeps only members also in other (self &= other).
    fn intersectWith(ref self, view BitSet other) unsafe {
        var w = 0;
        while w < self.nwords {
            self.words[w] = self.words[w] & other.word(w);
            w += 1;
        }
    }

    // differenceWith removes the members of other (self &= ~other).
    fn differenceWith(ref self, view BitSet other) unsafe {
        var w = 0;
        while w < self.nwords {
            self.words[w] = self.words[w] & ~other.word(w);
            w += 1;
        }
    }

    // symmetricDifferenceWith flips the members of other (self ^= other).
    fn symmetricDifferenceWith(ref self, view BitSet other) unsafe {
        ref self.grow(other.nwords);
        var w = 0;
        while w < other.nwords {
            self.words[w] = self.words[w] ^ other.words[w];
            w += 1;
        }
    }

    fn union(view self, view BitSet other) : BitSet {
        var r = self.clone();
        ref r.unionWith(other);
        r
    }

    fn intersect(view self, view BitSet other) : BitSet {
        var r = self.clone();
        ref r.intersectWith(other);
        r
    }

    fn difference(view self, view BitSet other) : BitSet {
        var r = self.clone();
        ref r.differenceWith(other);
        r
    }

    fn symmetricDifference(view self, view BitSet other) : BitSet {
        var r = self.clone();
        ref r.symmetricDifferenceWith(other);
        r
    }

    // isSubset reports whether every member of self is in other.
    fn isSubset(view self, view BitSet other) : bool unsafe {
        var w = 0;
        while w < self.nwords {
            if self.words[w] & ~other.word(w) != 0 { return false; }
            w += 1;
        }
        true
    }

    // equals compares the members (not the capacity).
    fn equals(view self, view BitSet other) : bool { self.isSubset(other) && other.isSubset(self) }

    fn toList(view self) : List<int> {
        var r = List<int>.new();
        for i in self { ref r.push(i); }
        r
    }

    fn iter(view self) : BitSetIter unsafe {
        BitSetIter { words: self.words, nwords: self.nwords, w: 0, cur: self.word(0) }
    }

    fn drop(ref self) unsafe { mem.free(self.words); }

    fn clone(view self) : BitSet unsafe {
        if self.nwords == 0 { return BitSet.new(); }
        let p = mem.alloc<u64>(self.nwords);
        mem.copy(p, self.words, self.nwords);
        BitSet { words: p, nwords: self.nwords }
    }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.writeByte(123);
        var first = true;
        for i in self {
            if !first { ref b.write(", "); }
            first = false;
            core.fmt(ref b, i, spec);
        }
        ref b.writeByte(125);
    }
}

// BitSetIter yields a BitSet's members in ascending order.
struct BitSetIter {
    priv *u64 words;
    priv int nwords;
    priv int w;
    priv u64 cur;
}

impl BitSetIter {
    fn next(ref self) : int? unsafe {
        while self.cur == 0 {
            self.w += 1;
            if self.w >= self.nwords { return null; }
            self.cur = self.words[self.w];
        }
        let bit = trailingZeros(self.cur);
        self.cur = self.cur & (self.cur - 1);
        self.w * 64 + bit
    }
}
