// List<T>: a growable array that owns its elements.
// Slice<T>: a read-only view (pointer + length) into elements owned
// elsewhere (a List, an Arena via ArenaSlice.asSlice). Copying copies the view.
// MutSlice<T>: the same view with write access to the elements, taken with
// asMutSlice() from a list that may itself be changed. It converts to a
// Slice<T> implicitly, and reaches every Slice method through asSlice.

@zeroIsEmpty
struct List<T> {
    priv *T data;
    priv int count;
    priv int cap;
}

impl<T> List<T> {
    fn new() : List<T> { List<T> { data: mem.null<T>(), count: 0, cap: 0 } }

    fn withCapacity(int n) : List<T> unsafe {
        if n <= 0 { return List<T>.new(); }
        List<T> { data: mem.alloc<T>(n), count: 0, cap: n }
    }

    // len is the number of elements.
    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }
    fn capacity(view self) : int { self.cap }

    // slot is the bounds-checked element address used by xs[i] and for loops.
    fn slot(view self, int i) : *T unsafe { mem.offset(self.data, core.checkIndex(i, self.count)) }

    fn asSlice(view self) : Slice<T> { Slice<T> { ptr: self.data, count: self.count } }

    // asMutSlice gives write access to the elements; bic refuses it on a
    // list that may not be changed (a view parameter, a let binding, ...).
    fn asMutSlice(view self) : MutSlice<T> { MutSlice<T> { ptr: self.data, count: self.count } }

    fn reserve(ref self, int extra) unsafe {
        let need = self.count + extra;
        if need <= self.cap { return; }
        var c = self.cap * 2;
        if c < 4 { c = 4; }
        if c < need { c = need; }
        self.data = mem.realloc(self.data, c);
        self.cap = c;
    }

    // shrinkToFit gives back the room reserve grew beyond len(): the list
    // keeps its elements and its capacity becomes its length.
    fn shrinkToFit(ref self) unsafe {
        if self.cap == self.count { return; }
        if self.count == 0 {
            mem.free(self.data);
            self.data = mem.null<T>();
        } else {
            self.data = mem.realloc(self.data, self.count);
        }
        self.cap = self.count;
    }

    fn push(ref self, T item) unsafe {
        if self.count == self.cap { ref self.reserve(1); }
        mem.write(self.data, self.count, mem.take(item));
        self.count += 1;
    }

    fn pop(ref self) : T? unsafe {
        if self.count == 0 { return null; }
        self.count -= 1;
        mem.read(self.data, self.count)
    }

    fn get(view self, int i) : T? {
        if i < 0 || i >= self.count { return null; }
        self[i]
    }

    // sameElems is what == means on two lists (bic calls it for ==): the
    // same number of elements, equal in order.
    fn sameElems(view self, view List<T> o) : bool {
        if self.count != o.count { return false; }
        for i, x in self { if !(x == o[i]) { return false; } }
        true
    }

    // hashElems is core.hash of a list: its elements' hashes, in order,
    // so lists that compare equal hash the same.
    fn hashElems(view self) : u64 {
        var h = core.hash(self.count);
        for x in self { h = core.hashMix(h, core.hash(x)); }
        h
    }

    fn set(ref self, int i, T item) unsafe {
        let p = mem.offset(self.data, core.checkIndex(i, self.count));
        mem.drop(p, 0);
        mem.write(p, 0, mem.take(item));
    }

    fn first(view self) : T? { self.get(0) }
    fn last(view self) : T? { self.get(self.count - 1) }

    fn insert(ref self, int i, T item) unsafe {
        if i < 0 || i > self.count { panicIndex(i, self.count); }
        if self.count == self.cap { ref self.reserve(1); }
        mem.move(mem.offset(self.data, i + 1), mem.offset(self.data, i), self.count - i);
        mem.write(self.data, i, mem.take(item));
        self.count += 1;
    }

    fn remove(ref self, int i) : T unsafe {
        core.checkIndex(i, self.count);
        let item = mem.read(self.data, i);
        mem.move(mem.offset(self.data, i), mem.offset(self.data, i + 1), self.count - i - 1);
        self.count -= 1;
        item
    }

    // swapRemove removes element i in O(1) by moving the last one into its place.
    fn swapRemove(ref self, int i) : T unsafe {
        core.checkIndex(i, self.count);
        let item = mem.read(self.data, i);
        self.count -= 1;
        if i != self.count {
            mem.copy(mem.offset(self.data, i), mem.offset(self.data, self.count), 1);
        }
        item
    }

    fn clear(ref self) unsafe {
        if !mem.needsDrop<T>() {
            self.count = 0;
            return;
        }
        var i = 0;
        while i < self.count {
            mem.drop(self.data, i);
            i += 1;
        }
        self.count = 0;
    }

    // truncate drops the elements from index n on (none when n >= len).
    fn truncate(ref self, int n) unsafe {
        if n < 0 { panic("List.truncate: negative length {n}"); }
        while self.count > n {
            self.count -= 1;
            mem.drop(self.data, self.count);
        }
    }

    // drain removes the elements [a, b) and returns them in order; the
    // elements after them move down (xs.drain(0, xs.len()) takes them all).
    fn drain(ref self, int a, int b) : List<T> unsafe {
        if a < 0 || b > self.count || a > b { panic("List.drain: [{a}, {b}) out of range for length {self.count}"); }
        let n = b - a;
        var r = List<T>.withCapacity(n);
        if n > 0 {
            // the elements move bitwise: none is copied or dropped
            mem.copy(r.data, mem.offset(self.data, a), n);
            r.count = n;
            mem.move(mem.offset(self.data, a), mem.offset(self.data, b), self.count - b);
            self.count -= n;
        }
        r
    }

    fn append(ref self, view List<T> other) {
        ref self.reserve(other.count);
        if !mem.needsDrop<T>() {
            // plain data: one copy, not a push per element
            unsafe {
                core.memcpy(mem.cast<u8>(mem.offset(self.data, self.count)), mem.cast<u8>(other.data), other.count * mem.size<T>());
                self.count += other.count;
            }
            return;
        }
        for x in other { ref self.push(x); }
    }

    fn reverse(ref self) {
        self.asMutSlice().reverseInPlace();
    }

    // sort sorts in place (ascending).
    fn sort(ref self) {
        ref self.sortByInPlace((a, b) => a < b);
    }

    // sortByInPlace sorts in place; less(a, b) reports whether a goes first.
    // (xs.sortBy(less) returns a sorted copy.)
    fn sortByInPlace(ref self, fn(view T, view T) : bool less) {
        self.asMutSlice().sortInPlace(less);
    }

    // stableSort sorts in place (ascending), keeping equal elements in
    // their order.
    fn stableSort(ref self) {
        ref self.stableSortByInPlace((a, b) => a < b);
    }

    // stableSortByInPlace is sortByInPlace keeping elements that neither
    // goes before (less is false both ways) in their order.
    fn stableSortByInPlace(ref self, fn(view T, view T) : bool less) {
        self.asMutSlice().stableSortInPlace(less);
    }

    fn drop(ref self) unsafe {
        var i = 0;
        while i < self.count {
            mem.drop(self.data, i);
            i += 1;
        }
        mem.free(self.data);
    }

    fn clone(view self) : List<T> {
        var r = List<T>.withCapacity(self.count);
        if !mem.needsDrop<T>() {
            // plain data: one copy, not a push per element
            unsafe {
                core.memcpy(mem.cast<u8>(r.data), mem.cast<u8>(self.data), self.count * mem.size<T>());
                r.count = self.count;
            }
            return r;
        }
        for x in self { ref r.push(x); }
        r
    }

    fn format(view self, ref StrBuf b, str spec) {
        self.asSlice().formatInto(ref b, spec);
    }

    // fromRaw takes ownership of a malloc'ed buffer of n elements.
    unsafe fn fromRaw(*T p, int n, int cap) : List<T> { List<T> { data: p, count: n, cap: cap } }
}

struct Slice<T> {
    priv *T ptr;
    priv int count;
}

impl<T> Slice<T> {
    unsafe fn fromRaw(*T p, int n) : Slice<T> { Slice<T> { ptr: p, count: n } }

    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }
    fn slot(view self, int i) : *T unsafe { mem.offset(self.ptr, core.checkIndex(i, self.count)) }
    fn data(view self) : *T { self.ptr }

    // sub is the view of elements [a, b).
    fn sub(view self, int a, int b) : Slice<T> unsafe {
        if a < 0 || b > self.count || a > b { panic("slice [{a}, {b}) out of range for length {self.count}"); }
        Slice<T> { ptr: mem.offset(self.ptr, a), count: b - a }
    }

    fn toList(view self) : List<T> {
        var r = List<T>.withCapacity(self.count);
        if !mem.needsDrop<T>() {
            // plain data: one copy, not a push per element
            unsafe {
                core.memcpy(mem.cast<u8>(r.data), mem.cast<u8>(self.ptr), self.count * mem.size<T>());
                r.count = self.count;
            }
            return r;
        }
        for x in self { ref r.push(x); }
        r
    }

    fn count(view self) : int { self.count }

    fn countWhere(view self, fn(view T) : bool pred) : int {
        var n = 0;
        for x in self { if pred(x) { n += 1; } }
        n
    }

    fn filter(view self, fn(view T) : bool pred) : List<T> {
        var r = List<T>.new();
        for x in self { if pred(x) { ref r.push(x); } }
        r
    }

    fn map<U>(view self, fn(view T) : U f) : List<U> {
        var r = List<U>.withCapacity(self.count);
        for x in self { ref r.push(f(x)); }
        r
    }

    fn each(view self, fn(view T) f) {
        for x in self { f(x); }
    }

    fn fold<A>(view self, A init, fn(A, view T) : A f) : A {
        var acc = init;
        for x in self { acc = f(acc, x); }
        acc
    }

    fn find(view self, fn(view T) : bool pred) : T? {
        for x in self { if pred(x) { return x; } }
        null
    }

    fn findIndex(view self, fn(view T) : bool pred) : int? {
        for i, x in self { if pred(x) { return i; } }
        null
    }

    fn any(view self, fn(view T) : bool pred) : bool {
        for x in self { if pred(x) { return true; } }
        false
    }

    fn all(view self, fn(view T) : bool pred) : bool {
        for x in self { if !pred(x) { return false; } }
        true
    }

    fn contains(view self, view T v) : bool {
        for x in self { if x == v { return true; } }
        false
    }

    fn indexOf(view self, view T v) : int? {
        for i, x in self { if x == v { return i; } }
        null
    }

    // sum starts from the first element, so a ranged type without 0
    // (type Lvl = u8 in 1..=10) sums as long as the total fits it
    fn sum(view self) : T {
        // 0 of T: a run-time conversion, which panics for a ranged type
        // without 0 (the sum of no elements does not fit it)
        if self.count == 0 { let int none = self.count; return T(none); }
        var acc = self[0];
        var i = 1;
        while i < self.count {
            acc += self[i];
            i += 1;
        }
        acc
    }

    fn min(view self) : T? {
        if self.count == 0 { return null; }
        var m = self[0];
        for x in self { if x < m { m = x; } }
        m
    }

    fn max(view self) : T? {
        if self.count == 0 { return null; }
        var m = self[0];
        for x in self { if x > m { m = x; } }
        m
    }

    // sortBy returns a sorted copy; less(a, b) reports whether a goes first.
    fn sortBy(view self, fn(view T, view T) : bool less) : List<T> {
        var r = self.toList();
        ref r.sortByInPlace(less);
        r
    }

    fn sorted(view self) : List<T> { self.sortBy((a, b) => a < b) }

    // stableSortBy returns a sorted copy that keeps equal elements (less
    // false both ways) in their order.
    fn stableSortBy(view self, fn(view T, view T) : bool less) : List<T> {
        var r = self.toList();
        ref r.stableSortByInPlace(less);
        r
    }

    fn reversed(view self) : List<T> {
        var r = self.toList();
        ref r.reverse();
        r
    }

    fn join(view self, str sep) : str {
        var b = StrBuf.new();
        for i, x in self {
            if i > 0 { ref b.write(sep); }
            core.fmt(ref b, x, "");
        }
        ref b.take()
    }

    fn formatInto(view self, ref StrBuf b, str spec) unsafe {
        if spec == "hex" && mem.size<T>() == 1 {
            fmtBytes(ref b, mem.cast<u8>(self.ptr), self.count, spec);
            return;
        }
        ref b.writeByte(91);
        for i, x in self {
            if i > 0 { ref b.write(", "); }
            core.fmtQuoted(ref b, x, spec);
        }
        ref b.writeByte(93);
    }

    fn format(view self, ref StrBuf b, str spec) { self.formatInto(ref b, spec) }
}

// MutSlice is a Slice that may write the elements it views. The methods
// that only read are reached through asSlice.
struct MutSlice<T> {
    priv *T ptr;
    priv int count;
}

impl<T> MutSlice<T> {
    unsafe fn fromRaw(*T p, int n) : MutSlice<T> { MutSlice<T> { ptr: p, count: n } }

    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }
    fn slot(view self, int i) : *T unsafe { mem.offset(self.ptr, core.checkIndex(i, self.count)) }
    fn data(view self) : *T { self.ptr }

    // asSlice is the read-only view of the same elements.
    fn asSlice(view self) : Slice<T> { Slice<T> { ptr: self.ptr, count: self.count } }

    // sub is the view of elements [a, b), still writable.
    fn sub(view self, int a, int b) : MutSlice<T> unsafe {
        if a < 0 || b > self.count || a > b { panic("slice [{a}, {b}) out of range for length {self.count}"); }
        MutSlice<T> { ptr: mem.offset(self.ptr, a), count: b - a }
    }

    // These change the viewed elements.
    fn reverseInPlace(self) unsafe {
        var i = 0;
        var j = self.count - 1;
        while i < j {
            swapAt(self.ptr, i, j);
            i += 1;
            j -= 1;
        }
    }

    // sortInPlace: introsort-style quicksort with insertion sort for
    // small ranges. Not stable.
    fn sortInPlace(self, fn(view T, view T) : bool less) unsafe {
        quickSort(self.ptr, 0, self.count - 1, less);
    }

    // stableSortInPlace: a merge sort, stable (elements that neither goes
    // before keep their order), O(n log n) with a buffer of n elements.
    fn stableSortInPlace(self, fn(view T, view T) : bool less) unsafe {
        mergeSort(self.ptr, self.count, less);
    }

    fn format(view self, ref StrBuf b, str spec) { self.asSlice().formatInto(ref b, spec) }
}

impl<T: Int> MutSlice<T> {
    // atomicAdd adds v to element i atomically (wrapping) and returns the
    // element's value before: shader code's atomic counters and slot
    // claims in a storage buffer (u32 or i32 elements there), as
    // atomicAdd and InterlockedAdd do on the GPU.
    fn atomicAdd(self, int i, T v) : T unsafe { atomicAddAt(self.slot(i), v) }
}

unsafe fn swapAt<T>(*T p, int i, int j) {
    var a = mem.read(p, i);
    mem.copy(mem.offset(p, i), mem.offset(p, j), 1);
    mem.write(p, j, mem.take(a));
}

// quickSort sorts p[lo..=hi]: an introsort in the style of pdqsort.
// Branchless Lomuto partitioning around a median-of-three (ninther for
// large ranges) pivot, insertion sort with a moving hole for small ranges,
// a second partition that skips runs equal to the pivot (so many
// duplicates stay linear), and heapsort once the recursion gets too deep.
// Elements are only moved bitwise (a permutation), never copied or
// dropped. It is one function on purpose: the optimizer clones it for each
// comparison lambda and inlines the lambda into the clone.
unsafe fn quickSort<T>(*T p, int lo, int hi, fn(view T, view T) : bool less) {
    var depth = 0;
    var n = hi - lo + 1;
    while n > 1 { depth += 2; n = n >> 1; }
    sortRange(p, lo, hi, less, depth);
}

unsafe fn sortRange<T>(*T p, int lo, int hi, fn(view T, view T) : bool less, int budget) {
    var l = lo;
    var h = hi;
    var depth = budget;
    while h - l >= 24 {
        if depth == 0 {
            heapSort(p, l, h, less);
            return;
        }
        depth -= 1;
        // pivot: median of three (ninther above 128 elements), moved to p[l]
        let mid = l + (h - l) / 2;
        if h - l > 128 {
            let s = (h - l) / 8;
            sort3(p, l + 1, l + s, l + 2 * s, less);
            sort3(p, mid - s, mid, mid + s, less);
            sort3(p, h - 2 * s, h - s, h - 1, less);
            sort3(p, l + s, mid, h - s, less);
        } else {
            sort3(p, l, mid, h, less);
        }
        swapAt(p, l, mid);
        // branchless Lomuto: p[l+1..i) < pivot <= p[i..j)
        var pv = mem.read(p, l);
        var i = l + 1;
        var j = l + 1;
        while j <= h {
            var t = mem.read(p, j);
            let lt = less(t, pv);
            mem.copy(mem.offset(p, j), mem.offset(p, i), 1);
            mem.write(p, i, mem.take(t));
            i += lt ? 1 : 0;
            j += 1;
        }
        mem.forget(mem.take(pv));
        let m = i - 1;
        swapAt(p, l, m);
        if m == l {
            // nothing was below the pivot: gather the elements equal to it
            // (not above it) at the front, they are in place
            var pe = mem.read(p, l);
            var k = l + 1;
            var q = l + 1;
            while q <= h {
                var t = mem.read(p, q);
                let le = !less(pe, t);
                mem.copy(mem.offset(p, q), mem.offset(p, k), 1);
                mem.write(p, k, mem.take(t));
                k += le ? 1 : 0;
                q += 1;
            }
            mem.forget(mem.take(pe));
            l = k;
            continue;
        }
        // recurse into the smaller side, loop on the larger
        if m - l < h - m {
            sortRange(p, l, m - 1, less, depth);
            l = m + 1;
        } else {
            sortRange(p, m + 1, h, less, depth);
            h = m - 1;
        }
    }
    // insertion sort with a moving hole
    var i = l + 1;
    while i <= h {
        if less(p[i], p[i - 1]) {
            var t = mem.read(p, i);
            var j = i;
            loop {
                mem.copy(mem.offset(p, j), mem.offset(p, j - 1), 1);
                j -= 1;
                if j == l || !less(t, p[j - 1]) { break; }
            }
            mem.write(p, j, mem.take(t));
        }
        i += 1;
    }
}

unsafe fn sort3<T>(*T p, int a, int b, int c, fn(view T, view T) : bool less) {
    if less(p[b], p[a]) { swapAt(p, a, b); }
    if less(p[c], p[b]) {
        swapAt(p, b, c);
        if less(p[b], p[a]) { swapAt(p, a, b); }
    }
}

// mergeSort sorts p[0..n) stably: insertion sort of runs of 24, then
// bottom-up merges between p and a buffer, each taking from the left run
// unless the right one's element goes strictly before. Elements are only
// moved bitwise, never copied or dropped; the buffer is freed raw.
unsafe fn mergeSort<T>(*T p, int n, fn(view T, view T) : bool less) {
    if n < 2 { return; }
    let run = 24;
    var lo = 0;
    while lo < n {
        let hi = min(lo + run, n);
        var i = lo + 1;
        while i < hi {
            if less(p[i], p[i - 1]) {
                var t = mem.read(p, i);
                var j = i;
                loop {
                    mem.copy(mem.offset(p, j), mem.offset(p, j - 1), 1);
                    j -= 1;
                    if j == lo || !less(t, p[j - 1]) { break; }
                }
                mem.write(p, j, mem.take(t));
            }
            i += 1;
        }
        lo = hi;
    }
    if n <= run { return; }
    let buf = mem.alloc<T>(n);
    var src = p;
    var dst = buf;
    var width = run;
    while width < n {
        var a = 0;
        while a < n {
            let m = min(a + width, n);
            let b = min(a + 2 * width, n);
            var i = a;
            var j = m;
            var k = a;
            if m == b || !less(src[m], src[m - 1]) {
                // already in order (or a lone run): moved as it is
                mem.copy(mem.offset(dst, a), mem.offset(src, a), b - a);
                a = b;
                continue;
            }
            while i < m && j < b {
                if less(src[j], src[i]) {
                    mem.copy(mem.offset(dst, k), mem.offset(src, j), 1);
                    j += 1;
                } else {
                    mem.copy(mem.offset(dst, k), mem.offset(src, i), 1);
                    i += 1;
                }
                k += 1;
            }
            if i < m { mem.copy(mem.offset(dst, k), mem.offset(src, i), m - i); }
            if j < b { mem.copy(mem.offset(dst, k), mem.offset(src, j), b - j); }
            a = b;
        }
        let t = src;
        src = dst;
        dst = t;
        width *= 2;
    }
    if src != p { mem.copy(p, src, n); }
    mem.free(buf);
}

// heapSort sorts p[lo..=hi] in O(n log n) whatever the input.
unsafe fn heapSort<T>(*T p, int lo, int hi, fn(view T, view T) : bool less) {
    let n = hi - lo + 1;
    let base = mem.offset(p, lo);
    var start = n / 2 - 1;
    while start >= 0 {
        siftDown(base, start, n, less);
        start -= 1;
    }
    var end = n - 1;
    while end > 0 {
        swapAt(base, 0, end);
        siftDown(base, 0, end, less);
        end -= 1;
    }
}

unsafe fn siftDown<T>(*T p, int root, int n, fn(view T, view T) : bool less) {
    var r = root;
    loop {
        var child = 2 * r + 1;
        if child >= n { return; }
        if child + 1 < n && less(p[child], p[child + 1]) { child += 1; }
        if !less(p[r], p[child]) { return; }
        swapAt(p, r, child);
        r = child;
    }
}

// ---------------------------------------------------------------- Map

// Map<K, V>: a hash map with open addressing, probed eight slots at a time
// as Swiss tables are (Abseil's flat_hash_map, Rust's hashbrown) but with
// plain 64-bit arithmetic instead of SIMD, so it is the same on every CPU.
// used holds a control byte per slot: 0 empty, 1 deleted, or 0x80 | the
// hash's top 7 bits for a full slot. A probe loads eight control bytes as
// one u64 and finds the slots whose byte matches the key's (each then
// compared with the key; 1 in 128 others match by chance) and whether the
// group has an empty slot, where the probe ends. Its first eight bytes are
// repeated after the last slot, so a group that runs past the end reads
// them instead of wrapping. Keys and values are in arrays of their own.
@zeroIsEmpty
struct Map<K, V> {
    priv *K ks;
    priv *V vs;
    priv *u8 used;   // cap + 8 control bytes, see above
    priv int count;
    priv int cap;
    priv int tombs;
}

const MAP_GROUP = 8;
const MAP_LO = 0x0101010101010101u64;
const MAP_HI = 0x8080808080808080u64;

// mapGroup reads the eight control bytes from c[pos] (pos < cap: the copy
// of the first eight follows the last slot).
fn mapGroup(*u8 c, int pos) : u64 unsafe { mem.cast<u64>(mem.offset(c, pos))[0] }

// mapMatch has the top bit set in each byte of g equal to tag; a byte above
// a match may be set too, which the key comparison then rejects.
fn mapMatch(u64 g, u64 tag) : u64 {
    let x = g ^ (tag * MAP_LO);
    (x - MAP_LO) & ~x & MAP_HI
}

// mapEmpty has the top bit set in each empty (zero) byte of g; a deleted
// byte above an empty one may be set too, so only its lowest bit and
// whether it is 0 mean anything.
fn mapEmpty(u64 g) : u64 { (g - MAP_LO) & ~g & MAP_HI }

// mapFree has the top bit set in each empty or deleted byte of g, exactly.
fn mapFree(u64 g) : u64 { ~g & MAP_HI }

// mapTag is the control byte of a full slot holding a key with hash h.
fn mapTag(u64 h) : u8 { u8.wrap(0x80u64 | (h >> 57)) }

// mapFull reports whether a control byte is a full slot's.
fn mapFull(u8 b) : bool { b >= 0x80 }

impl<K, V> Map<K, V> {
    fn new() : Map<K, V> { Map<K, V> { ks: mem.null<K>(), vs: mem.null<V>(), used: mem.null<u8>(), count: 0, cap: 0, tombs: 0 } }

    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }

    priv fn findSlot(view self, view K k) : int unsafe {
        if self.cap == 0 { return -1; }
        let mask = self.cap - 1;
        let h = core.hash(k);
        let tag = u64(mapTag(h));
        var pos = core.bitcast<int>(h) & mask;   // mask >= 0: no range check
        loop {
            let g = mapGroup(self.used, pos);
            var m = mapMatch(g, tag);
            while m != 0 {
                let i = (pos + (m.trailingZeros() >> 3)) & mask;
                if self.ks[i] == k { return i; }
                m = m & (m - 1);
            }
            if mapEmpty(g) != 0 { return -1; }
            pos = (pos + MAP_GROUP) & mask;
        }
    }

    // setCtrl writes slot i's control byte and, for the first eight slots,
    // its copy after the last.
    priv fn setCtrl(ref self, int i, u8 b) unsafe {
        self.used[i] = b;
        self.used[((i - MAP_GROUP) & (self.cap - 1)) + MAP_GROUP] = b;
    }

    // grow makes room for one more entry: a table of twice the slots, or,
    // when deleted slots rather than entries fill it (at most half the
    // slots hold entries), a fresh one of the same size, so a map whose
    // keys come and go keeps its size instead of doubling at every
    // rehash. Out of line: the loops that insert keep their registers.
    @noinline priv fn grow(ref self) unsafe {
        let oldK = self.ks;
        let oldV = self.vs;
        let oldU = self.used;
        let oldCap = self.cap;
        var nc = self.cap;
        if (self.count + 1) * 2 > self.cap { nc = self.cap * 2; }
        if nc < 8 { nc = 8; }
        self.ks = mem.alloc<K>(nc);
        self.vs = mem.alloc<V>(nc);
        self.used = mem.allocZeroed<u8>(nc + MAP_GROUP);
        self.cap = nc;
        self.count = 0;
        self.tombs = 0;
        var i = 0;
        while i < oldCap {
            if mapFull(oldU[i]) {
                ref self.insertRaw(mem.read(oldK, i), mem.read(oldV, i));
            }
            i += 1;
        }
        mem.free(oldK);
        mem.free(oldV);
        mem.free(oldU);
    }

    // insertRaw puts a key that is not in the map in the first free slot of
    // its probe.
    priv fn insertRaw(ref self, K k, V v) unsafe {
        let mask = self.cap - 1;
        let h = core.hash(k);
        var pos = core.bitcast<int>(h) & mask;   // mask >= 0: no range check
        var m = mapFree(mapGroup(self.used, pos));
        while m == 0 {
            pos = (pos + MAP_GROUP) & mask;
            m = mapFree(mapGroup(self.used, pos));
        }
        let i = (pos + (m.trailingZeros() >> 3)) & mask;
        if self.used[i] == 1 { self.tombs -= 1; }
        mem.write(self.ks, i, mem.take(k));
        mem.write(self.vs, i, mem.take(v));
        ref self.setCtrl(i, mapTag(h));
        self.count += 1;
    }

    // set inserts or replaces the value for k. One probe finds the key, or
    // the slot it goes in: the first deleted slot on the way, else the
    // first empty one of the group that ends the probe.
    fn set(ref self, K k, V v) unsafe {
        if (self.count + self.tombs + 1) * 4 > self.cap * 3 { ref self.grow(); }
        let mask = self.cap - 1;
        let h = core.hash(k);
        let tag = mapTag(h);
        let tag64 = u64(tag);
        var pos = core.bitcast<int>(h) & mask;   // mask >= 0: no range check
        var spare = -1;
        loop {
            let g = mapGroup(self.used, pos);
            var m = mapMatch(g, tag64);
            while m != 0 {
                let i = (pos + (m.trailingZeros() >> 3)) & mask;
                if self.ks[i] == k {
                    mem.drop(self.vs, i);
                    mem.write(self.vs, i, mem.take(v));
                    return;
                }
                m = m & (m - 1);
            }
            let free = mapFree(g);
            if spare < 0 && free != 0 { spare = (pos + (free.trailingZeros() >> 3)) & mask; }
            if mapEmpty(g) != 0 { break; }
            pos = (pos + MAP_GROUP) & mask;
        }
        if self.used[spare] == 1 { self.tombs -= 1; }
        mem.write(self.ks, spare, mem.take(k));
        mem.write(self.vs, spare, mem.take(v));
        ref self.setCtrl(spare, tag);
        self.count += 1;
    }

    fn get(view self, view K k) : V? unsafe {
        let at = self.findSlot(k);
        if at < 0 { return null; }
        self.vs[at]
    }

    fn has(view self, view K k) : bool { self.findSlot(k) >= 0 }

    // sameEntries is what == means on two maps (bic calls it for ==): the
    // same keys, each with an equal value, in any order.
    fn sameEntries(view self, view Map<K, V> o) : bool unsafe {
        if self.count != o.count { return false; }
        var i = 0;
        while i < self.cap {
            if mapFull(self.used[i]) {
                let j = o.findSlot(self.ks[i]);
                if j < 0 || !(self.vs[i] == o.vs[j]) { return false; }
            }
            i += 1;
        }
        true
    }

    // hashEntries is core.hash of a map: its entries' hashes, combined in
    // an order-independent way, so maps that compare equal hash the same.
    fn hashEntries(view self) : u64 unsafe {
        var h = core.hash(self.count);
        var i = 0;
        while i < self.cap {
            if mapFull(self.used[i]) { h = h ^ core.hashMix(core.hash(self.ks[i]), core.hash(self.vs[i])); }
            i += 1;
        }
        h
    }

    // slotOf returns the value's address for in-place updates (null if absent).
    fn slotOf(view self, view K k) : *V unsafe {
        let at = self.findSlot(k);
        if at < 0 { return mem.null<V>(); }
        mem.offset(self.vs, at)
    }

    fn remove(ref self, view K k) : V? unsafe {
        let at = self.findSlot(k);
        if at < 0 { return null; }
        mem.drop(self.ks, at);
        let v = mem.read(self.vs, at);
        ref self.setCtrl(at, 1);
        self.count -= 1;
        self.tombs += 1;
        v
    }

    fn keys(view self) : List<K> unsafe {
        var r = List<K>.withCapacity(self.count);
        var i = 0;
        while i < self.cap {
            if mapFull(self.used[i]) { ref r.push(self.ks[i]); }
            i += 1;
        }
        r
    }

    fn values(view self) : List<V> unsafe {
        var r = List<V>.withCapacity(self.count);
        var i = 0;
        while i < self.cap {
            if mapFull(self.used[i]) { ref r.push(self.vs[i]); }
            i += 1;
        }
        r
    }

    fn iter(view self) : MapIter<K, V> unsafe { MapIter<K, V> { keys: self.ks, vals: self.vs, used: self.used, cap: self.cap, i: 0 } }

    fn clear(ref self) unsafe {
        if self.cap == 0 { return; }
        if mem.needsDrop<K>() || mem.needsDrop<V>() {
            var i = 0;
            while i < self.cap {
                if mapFull(self.used[i]) {
                    mem.drop(self.ks, i);
                    mem.drop(self.vs, i);
                }
                i += 1;
            }
        }
        core.memset(self.used, 0, self.cap + MAP_GROUP);
        self.count = 0;
        self.tombs = 0;
    }

    fn drop(ref self) unsafe {
        if mem.needsDrop<K>() || mem.needsDrop<V>() {
            var i = 0;
            while i < self.cap {
                if mapFull(self.used[i]) {
                    mem.drop(self.ks, i);
                    mem.drop(self.vs, i);
                }
                i += 1;
            }
        }
        mem.free(self.ks);
        mem.free(self.vs);
        mem.free(self.used);
    }

    fn clone(view self) : Map<K, V> unsafe {
        if self.count == 0 { return Map<K, V>.new(); }
        if !mem.needsDrop<K>() && !mem.needsDrop<V>() && self.tombs == 0 {
            let ks = mem.alloc<K>(self.cap);
            let vs = mem.alloc<V>(self.cap);
            let used = mem.alloc<u8>(self.cap + MAP_GROUP);
            core.memcpy(mem.cast<u8>(ks), mem.cast<u8>(self.ks), self.cap * mem.size<K>());
            core.memcpy(mem.cast<u8>(vs), mem.cast<u8>(self.vs), self.cap * mem.size<V>());
            core.memcpy(used, self.used, self.cap + MAP_GROUP);
            return Map<K, V> { ks: ks, vs: vs, used: used, count: self.count, cap: self.cap, tombs: 0 };
        }
        var r = Map<K, V> {
            ks: mem.alloc<K>(self.cap),
            vs: mem.alloc<V>(self.cap),
            used: mem.allocZeroed<u8>(self.cap + MAP_GROUP),
            count: 0,
            cap: self.cap,
            tombs: 0,
        };
        var i = 0;
        while i < self.cap {
            if mapFull(self.used[i]) { ref r.insertRaw(self.ks[i], self.vs[i]); }
            i += 1;
        }
        r
    }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.writeByte(123);
        var first = true;
        for k, v in self {
            if !first { ref b.write(", "); }
            first = false;
            core.fmtQuoted(ref b, k, spec);
            ref b.write(": ");
            core.fmtQuoted(ref b, v, spec);
        }
        ref b.writeByte(125);
    }
}

// Iterates a map's entries as (key, value) copies.
struct MapIter<K, V> {
    priv *K keys;
    priv *V vals;
    priv *u8 used;
    priv int cap;
    priv int i;
}

impl<K, V> MapIter<K, V> {
    fn next(ref self) : (K, V)? unsafe {
        while self.i < self.cap {
            let at = self.i;
            self.i += 1;
            if mapFull(self.used[at]) {
                return (self.keys[at], self.vals[at]);
            }
        }
        null
    }
}

// ---------------------------------------------------------------- Shared

// The box's counts share one word: strong references in the low 32 bits
// and weak ones in the high 32. All strong references together hold one
// extra weak count, released when the last of them has dropped the value,
// so whichever drop takes the weak count to zero frees the box, and never
// while the value is still being dropped.
struct SharedBox<T> {
    int counts;
    T value;
}

const int RC_ONE = 1;
const int RC_WEAK_ONE = 4294967296;
const int RC_STRONG_MASK = 4294967295;

// Shared<T>: a reference-counted shared object (what `new T { ... }` makes).
// Fields and methods of T are reached through it directly.
@zeroIsEmpty
struct Shared<T> {
    priv *SharedBox<T> p;
}

impl<T> Shared<T> {
    fn new(T value) : Shared<T> unsafe {
        let b = mem.alloc<SharedBox<T>>(1);
        mem.write(b, 0, SharedBox<T> { counts: RC_ONE + RC_WEAK_ONE, value: mem.take(value) });
        Shared<T> { p: b }
    }

    fn deref(view self) : *T unsafe { mem.addr(self.p[0].value) }

    fn refCount(view self) : int unsafe { core.atomicLoad(mem.addr(self.p[0].counts)) & RC_STRONG_MASK }

    // ptrEq reports whether two handles share one object (== compares
    // handles of one type the same way; ptrEq also takes a Shared of a
    // struct extending T, converted to Shared<T>).
    fn ptrEq(view self, view Shared<T> other) : bool { self.p == other.p }

    // weak and clone read the pointer once: a store to the count may
    // alias self as far as the optimizer knows, which would make it load
    // self.p again
    fn weak(view self) : Weak<T> unsafe {
        let p = self.p;
        rcAdd(mem.addr(p[0].counts), RC_WEAK_ONE);
        Weak<T> { p: p }
    }

    fn clone(view self) : Shared<T> unsafe {
        let p = self.p;
        rcAdd(mem.addr(p[0].counts), RC_ONE);
        Shared<T> { p: p }
    }

    fn drop(ref self) unsafe {
        let c = mem.addr(self.p[0].counts);
        let old = rcAdd(c, 0 - RC_ONE);
        if (old & RC_STRONG_MASK) == 1 {
            mem.drop(mem.addr(self.p[0].value), 0);
            // release the strong references' weak count. When the word held
            // nothing else there are no Weak handles, and none can be made
            // (that takes a Shared one), so the box is freed straight away.
            if old == RC_ONE + RC_WEAK_ONE || (rcAdd(c, 0 - RC_WEAK_ONE) >> 32) == 1 {
                mem.free(self.p);
            }
        }
    }

    fn format(view self, ref StrBuf b, str spec) unsafe {
        core.fmt(ref b, self.p[0].value, spec);
    }
}

// Weak<T> does not keep the value alive; it breaks reference cycles.
@zeroIsEmpty
struct Weak<T> {
    priv *SharedBox<T> p;
}

impl<T> Weak<T> {
    // get returns a strong reference if the value is still alive.
    fn get(view self) : Shared<T>? unsafe {
        let c = mem.addr(self.p[0].counts);
        loop {
            let s = core.atomicLoad(c);
            if (s & RC_STRONG_MASK) == 0 { return null; }
            if core.atomicCas(c, s, s + RC_ONE) {
                return Shared<T> { p: self.p };
            }
        }
    }

    // ptrEq reports whether two weak handles are for one object.
    fn ptrEq(view self, view Weak<T> other) : bool { self.p == other.p }

    fn clone(view self) : Weak<T> unsafe {
        let p = self.p;
        rcAdd(mem.addr(p[0].counts), RC_WEAK_ONE);
        Weak<T> { p: p }
    }

    fn drop(ref self) unsafe {
        if (rcAdd(mem.addr(self.p[0].counts), 0 - RC_WEAK_ONE) >> 32) == 1 {
            mem.free(self.p);
        }
    }
}
