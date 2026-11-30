// ---------------------------------------------------------------- SortedMap

struct TreeNode<K, V> {
    K key;
    V val;
    *TreeNode<K, V> left;
    *TreeNode<K, V> right;
    *TreeNode<K, V> parent;
    int height;
}

unsafe fn treeHeight<K, V>(*TreeNode<K, V> n) : int { mem.isNull(n) ? 0 : n.height }

unsafe fn treeFixHeight<K, V>(*TreeNode<K, V> node) {
    var n = node;
    let a = treeHeight(n.left);
    let b = treeHeight(n.right);
    n.height = (a > b ? a : b) + 1;
}

unsafe fn treeFirst<K, V>(*TreeNode<K, V> node) : *TreeNode<K, V> {
    var n = node;
    if mem.isNull(n) { return n; }
    while !mem.isNull(n.left) { n = n.left; }
    n
}

unsafe fn treeLast<K, V>(*TreeNode<K, V> node) : *TreeNode<K, V> {
    var n = node;
    if mem.isNull(n) { return n; }
    while !mem.isNull(n.right) { n = n.right; }
    n
}

unsafe fn treeNext<K, V>(*TreeNode<K, V> n) : *TreeNode<K, V> {
    if !mem.isNull(n.right) { return treeFirst(n.right); }
    var c = n;
    var p = n.parent;
    while !mem.isNull(p) && c == p.right {
        c = p;
        p = p.parent;
    }
    p
}

unsafe fn treePrev<K, V>(*TreeNode<K, V> n) : *TreeNode<K, V> {
    if !mem.isNull(n.left) { return treeLast(n.left); }
    var c = n;
    var p = n.parent;
    while !mem.isNull(p) && c == p.left {
        c = p;
        p = p.parent;
    }
    p
}

// treeFree drops and frees a subtree (recursion depth is the AVL height,
// under 1.45 log2(n)).
unsafe fn treeFree<K, V>(*TreeNode<K, V> n) {
    if mem.isNull(n) { return; }
    treeFree(n.left);
    treeFree(n.right);
    mem.drop(n, 0);
    mem.free(n);
}

// treeClone copies a subtree, keys and values with their copy glue.
unsafe fn treeClone<K, V>(*TreeNode<K, V> n, *TreeNode<K, V> parent) : *TreeNode<K, V> {
    if mem.isNull(n) { return n; }
    var c = mem.alloc<TreeNode<K, V>>(1);
    mem.write(c, 0, TreeNode<K, V> { key: n.key, val: n.val, left: mem.null<TreeNode<K, V>>(), right: mem.null<TreeNode<K, V>>(), parent: parent, height: n.height });
    c.left = treeClone(n.left, c);
    c.right = treeClone(n.right, c);
    c
}

// swapPlaces swaps two values bitwise (no copies, no drops).
unsafe fn swapPlaces<T>(*T a, *T b) {
    var t = mem.read(a, 0);
    mem.copy(a, b, 1);
    mem.write(b, 0, mem.take(t));
}

// SortedMap<K, V>: a map ordered by key (an AVL tree; keys compare with <
// and ==). set, get, remove, first, last, floor and ceiling are
// O(log n). `for k, v in m` goes in ascending key order; range(lo, hi)
// iterates the keys in [lo, hi), and iterDesc() goes backwards.
struct SortedMap<K, V> {
    priv *TreeNode<K, V> root;
    priv int count;
}

impl<K, V> SortedMap<K, V> {
    fn new() : SortedMap<K, V> { SortedMap<K, V> { root: mem.null<TreeNode<K, V>>(), count: 0 } }

    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }

    // ---- structure

    // replaceChild puts c where old was under parent (or at the root).
    priv fn replaceChild(ref self, *TreeNode<K, V> parent, *TreeNode<K, V> old, *TreeNode<K, V> c) unsafe {
        var p = parent;
        if mem.isNull(p) {
            self.root = c;
        } else if p.left == old {
            p.left = c;
        } else {
            p.right = c;
        }
        if !mem.isNull(c) {
            var cc = c;
            cc.parent = parent;
        }
    }

    priv fn rotateLeft(ref self, *TreeNode<K, V> node) : *TreeNode<K, V> unsafe {
        var x = node;
        var y = x.right;
        x.right = y.left;
        if !mem.isNull(y.left) {
            var yl = y.left;
            yl.parent = x;
        }
        ref self.replaceChild(x.parent, x, y);
        y.left = x;
        x.parent = y;
        treeFixHeight(x);
        treeFixHeight(y);
        y
    }

    priv fn rotateRight(ref self, *TreeNode<K, V> node) : *TreeNode<K, V> unsafe {
        var x = node;
        var y = x.left;
        x.left = y.right;
        if !mem.isNull(y.right) {
            var yr = y.right;
            yr.parent = x;
        }
        ref self.replaceChild(x.parent, x, y);
        y.right = x;
        x.parent = y;
        treeFixHeight(x);
        treeFixHeight(y);
        y
    }

    // rebalance restores the AVL balance at n; it returns the subtree's new root.
    priv fn rebalance(ref self, *TreeNode<K, V> n) : *TreeNode<K, V> unsafe {
        treeFixHeight(n);
        let bf = treeHeight(n.left) - treeHeight(n.right);
        if bf > 1 {
            let l = n.left;
            if treeHeight(l.left) < treeHeight(l.right) { ref self.rotateLeft(l); }
            return ref self.rotateRight(n);
        }
        if bf < -1 {
            let r = n.right;
            if treeHeight(r.right) < treeHeight(r.left) { ref self.rotateRight(r); }
            return ref self.rotateLeft(n);
        }
        n
    }

    // retrace rebalances from n towards the root after an insert or a
    // removal below it, stopping at the first subtree whose height did not
    // change (nothing above it is affected).
    priv fn retrace(ref self, *TreeNode<K, V> from) unsafe {
        var p = from;
        while !mem.isNull(p) {
            let old = p.height;
            let top = ref self.rebalance(p);
            if top.height == old { return; }
            p = top.parent;
        }
    }

    // detach takes the entry at node out of the tree without freeing it; it
    // returns the node that now holds that entry.
    priv fn detach(ref self, *TreeNode<K, V> node) : *TreeNode<K, V> unsafe {
        var z = node;
        if !mem.isNull(z.left) && !mem.isNull(z.right) {
            let y = treeFirst(z.right);
            swapPlaces(mem.addr(z[0].key), mem.addr(y[0].key));
            swapPlaces(mem.addr(z[0].val), mem.addr(y[0].val));
            z = y;
        }
        let c = mem.isNull(z.left) ? z.right : z.left;
        let parent = z.parent;
        ref self.replaceChild(parent, z, c);
        self.count -= 1;
        ref self.retrace(parent);
        z
    }

    // ---- lookups

    priv fn findNode(view self, view K k) : *TreeNode<K, V> unsafe {
        var n = self.root;
        while !mem.isNull(n) {
            if k < n.key {
                n = n.left;
            } else if n.key < k {
                n = n.right;
            } else {
                return n;
            }
        }
        n
    }

    // floorNode: greatest key <= k; lowerNode: greatest key < k.
    priv fn floorNode(view self, view K k, bool strict) : *TreeNode<K, V> unsafe {
        var n = self.root;
        var best = mem.null<TreeNode<K, V>>();
        while !mem.isNull(n) {
            if n.key < k || (!strict && n.key == k) {
                best = n;
                n = n.right;
            } else {
                n = n.left;
            }
        }
        best
    }

    // ceilingNode: least key >= k; higherNode: least key > k.
    priv fn ceilingNode(view self, view K k, bool strict) : *TreeNode<K, V> unsafe {
        var n = self.root;
        var best = mem.null<TreeNode<K, V>>();
        while !mem.isNull(n) {
            if k < n.key || (!strict && n.key == k) {
                best = n;
                n = n.left;
            } else {
                n = n.right;
            }
        }
        best
    }

    priv fn entry(view self, *TreeNode<K, V> n) : (K, V)? unsafe {
        if mem.isNull(n) { return null; }
        (n.key, n.val)
    }

    // insert adds k -> v; with replace it overwrites an existing value. It
    // reports whether k was new.
    priv fn insert(ref self, K k, V v, bool replace) : bool unsafe {
        if mem.isNull(self.root) {
            self.root = SortedMap<K, V>.newNode(mem.take(k), mem.take(v), mem.null<TreeNode<K, V>>());
            self.count = 1;
            return true;
        }
        var n = self.root;
        loop {
            if k < n.key {
                if mem.isNull(n.left) {
                    n.left = SortedMap<K, V>.newNode(mem.take(k), mem.take(v), n);
                    break;
                }
                n = n.left;
            } else if n.key < k {
                if mem.isNull(n.right) {
                    n.right = SortedMap<K, V>.newNode(mem.take(k), mem.take(v), n);
                    break;
                }
                n = n.right;
            } else {
                if replace { n.val = mem.take(v); }
                return false;
            }
        }
        self.count += 1;
        ref self.retrace(n);
        true
    }

    priv fn newNode(K k, V v, *TreeNode<K, V> parent) : *TreeNode<K, V> unsafe {
        let n = mem.alloc<TreeNode<K, V>>(1);
        mem.write(n, 0, TreeNode<K, V> { key: mem.take(k), val: mem.take(v), left: mem.null<TreeNode<K, V>>(), right: mem.null<TreeNode<K, V>>(), parent: parent, height: 1 });
        n
    }

    // ---- the API

    // set inserts or replaces the value for k.
    fn set(ref self, K k, V v) { ref self.insert(mem.take(k), mem.take(v), true); }

    fn get(view self, view K k) : V? unsafe {
        let n = self.findNode(k);
        if mem.isNull(n) { return null; }
        n.val
    }

    fn has(view self, view K k) : bool unsafe { !mem.isNull(self.findNode(k)) }

    // slotOf returns the value's address for in-place updates (null if absent).
    fn slotOf(view self, view K k) : *V unsafe {
        let n = self.findNode(k);
        if mem.isNull(n) { return mem.null<V>(); }
        mem.addr(n[0].val)
    }

    fn remove(ref self, view K k) : V? unsafe {
        let n = self.findNode(k);
        if mem.isNull(n) { return null; }
        let d = ref self.detach(n);
        mem.drop(mem.addr(d[0].key), 0);
        let v = mem.read(mem.addr(d[0].val), 0);
        mem.free(d);
        v
    }

    priv fn take(ref self, *TreeNode<K, V> n) : (K, V)? unsafe {
        if mem.isNull(n) { return null; }
        let d = ref self.detach(n);
        var k = mem.read(mem.addr(d[0].key), 0);
        var v = mem.read(mem.addr(d[0].val), 0);
        mem.free(d);
        (mem.take(k), mem.take(v))
    }

    // popFirst removes and returns the entry with the smallest key.
    fn popFirst(ref self) : (K, V)? unsafe { ref self.take(treeFirst(self.root)) }
    // popLast removes and returns the entry with the largest key.
    fn popLast(ref self) : (K, V)? unsafe { ref self.take(treeLast(self.root)) }

    fn first(view self) : (K, V)? unsafe { self.entry(treeFirst(self.root)) }
    fn last(view self) : (K, V)? unsafe { self.entry(treeLast(self.root)) }

    fn firstKey(view self) : K? unsafe {
        let n = treeFirst(self.root);
        if mem.isNull(n) { return null; }
        n.key
    }

    fn lastKey(view self) : K? unsafe {
        let n = treeLast(self.root);
        if mem.isNull(n) { return null; }
        n.key
    }

    // floor is the entry with the greatest key <= k.
    fn floor(view self, view K k) : (K, V)? unsafe { self.entry(self.floorNode(k, false)) }
    // ceiling is the entry with the least key >= k.
    fn ceiling(view self, view K k) : (K, V)? unsafe { self.entry(self.ceilingNode(k, false)) }
    // lower is the entry with the greatest key < k.
    fn lower(view self, view K k) : (K, V)? unsafe { self.entry(self.floorNode(k, true)) }
    // higher is the entry with the least key > k.
    fn higher(view self, view K k) : (K, V)? unsafe { self.entry(self.ceilingNode(k, true)) }

    // range iterates the entries with lo <= key < hi, ascending.
    fn range(view self, view K lo, view K hi) : SortedMapIter<K, V> unsafe {
        if !(lo < hi) { return SortedMapIter<K, V> { cur: mem.null<TreeNode<K, V>>(), stop: mem.null<TreeNode<K, V>>(), fwd: true }; }
        SortedMapIter<K, V> { cur: self.ceilingNode(lo, false), stop: self.ceilingNode(hi, false), fwd: true }
    }

    // rangeFrom iterates the entries with key >= lo, ascending.
    fn rangeFrom(view self, view K lo) : SortedMapIter<K, V> unsafe {
        SortedMapIter<K, V> { cur: self.ceilingNode(lo, false), stop: mem.null<TreeNode<K, V>>(), fwd: true }
    }

    // rangeTo iterates the entries with key < hi, ascending.
    fn rangeTo(view self, view K hi) : SortedMapIter<K, V> unsafe {
        SortedMapIter<K, V> { cur: treeFirst(self.root), stop: self.ceilingNode(hi, false), fwd: true }
    }

    // countRange is the number of keys in [lo, hi) (O(log n + answer)).
    fn countRange(view self, view K lo, view K hi) : int unsafe {
        if !(lo < hi) { return 0; }
        var cur = self.ceilingNode(lo, false);
        let stop = self.ceilingNode(hi, false);
        var n = 0;
        while !mem.isNull(cur) && cur != stop {
            n += 1;
            cur = treeNext(cur);
        }
        n
    }

    fn iter(view self) : SortedMapIter<K, V> unsafe {
        SortedMapIter<K, V> { cur: treeFirst(self.root), stop: mem.null<TreeNode<K, V>>(), fwd: true }
    }

    // iterDesc iterates the entries in descending key order.
    fn iterDesc(view self) : SortedMapIter<K, V> unsafe {
        SortedMapIter<K, V> { cur: treeLast(self.root), stop: mem.null<TreeNode<K, V>>(), fwd: false }
    }

    fn keys(view self) : List<K> unsafe {
        var r = List<K>.withCapacity(self.count);
        var cur = treeFirst(self.root);
        while !mem.isNull(cur) {
            ref r.push(cur[0].key);
            cur = treeNext(cur);
        }
        r
    }

    fn values(view self) : List<V> unsafe {
        var r = List<V>.withCapacity(self.count);
        var cur = treeFirst(self.root);
        while !mem.isNull(cur) {
            ref r.push(cur[0].val);
            cur = treeNext(cur);
        }
        r
    }

    // height is the tree's height (0 when empty); for tests and tuning.
    fn height(view self) : int unsafe { treeHeight(self.root) }

    fn clear(ref self) unsafe {
        treeFree(self.root);
        self.root = mem.null<TreeNode<K, V>>();
        self.count = 0;
    }

    fn drop(ref self) unsafe { treeFree(self.root); }

    fn clone(view self) : SortedMap<K, V> unsafe {
        SortedMap<K, V> { root: treeClone(self.root, mem.null<TreeNode<K, V>>()), count: self.count }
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

// SortedMapIter yields (key, value) copies in key order.
struct SortedMapIter<K, V> {
    priv *TreeNode<K, V> cur;
    priv *TreeNode<K, V> stop;
    priv bool fwd;
}

impl<K, V> SortedMapIter<K, V> {
    fn next(ref self) : (K, V)? unsafe {
        if self.cur == self.stop { return null; }
        let n = self.cur;
        self.cur = self.fwd ? treeNext(n) : treePrev(n);
        (n.key, n.val)
    }
}

// ---------------------------------------------------------------- SortedSet

// SortedSet<T>: a set ordered by < (an AVL tree, like SortedMap). add,
// remove, has, first, last, floor and ceiling are O(log n); iteration is
// ascending, iterDesc() descending, range(lo, hi) covers [lo, hi).
struct SortedSet<T> {
    priv SortedMap<T, bool> m;
}

impl<T> SortedSet<T> {
    fn new() : SortedSet<T> { SortedSet<T> { m: SortedMap<T, bool>.new() } }

    fn fromList(view List<T> xs) : SortedSet<T> {
        var s = SortedSet<T>.new();
        for x in xs { ref s.add(x); }
        s
    }

    fn len(view self) : int { self.m.len() }
    fn isEmpty(view self) : bool { self.m.isEmpty() }

    // add inserts x; it reports whether x was new.
    fn add(ref self, T x) : bool { ref self.m.insert(mem.take(x), true, false) }

    // remove deletes x; it reports whether x was present.
    fn remove(ref self, view T x) : bool { (ref self.m.remove(x)) != null }

    fn has(view self, view T x) : bool { self.m.has(x) }
    fn contains(view self, view T x) : bool { self.m.has(x) }

    priv fn keyAt(view self, *TreeNode<T, bool> n) : T? unsafe {
        if mem.isNull(n) { return null; }
        n.key
    }

    fn first(view self) : T? { self.m.firstKey() }
    fn last(view self) : T? { self.m.lastKey() }
    // floor is the greatest element <= x; ceiling the least >= x.
    fn floor(view self, view T x) : T? unsafe { self.keyAt(self.m.floorNode(x, false)) }
    fn ceiling(view self, view T x) : T? unsafe { self.keyAt(self.m.ceilingNode(x, false)) }
    // lower is the greatest element < x; higher the least > x.
    fn lower(view self, view T x) : T? unsafe { self.keyAt(self.m.floorNode(x, true)) }
    fn higher(view self, view T x) : T? unsafe { self.keyAt(self.m.ceilingNode(x, true)) }

    fn popFirst(ref self) : T? {
        let e = ref self.m.popFirst();
        if e == null { return null; }
        e.0
    }

    fn popLast(ref self) : T? {
        let e = ref self.m.popLast();
        if e == null { return null; }
        e.0
    }

    fn iter(view self) : SortedSetIter<T> { SortedSetIter<T> { it: self.m.iter() } }
    fn iterDesc(view self) : SortedSetIter<T> { SortedSetIter<T> { it: self.m.iterDesc() } }
    // range iterates the elements in [lo, hi), ascending.
    fn range(view self, view T lo, view T hi) : SortedSetIter<T> { SortedSetIter<T> { it: self.m.range(lo, hi) } }
    fn rangeFrom(view self, view T lo) : SortedSetIter<T> { SortedSetIter<T> { it: self.m.rangeFrom(lo) } }
    fn rangeTo(view self, view T hi) : SortedSetIter<T> { SortedSetIter<T> { it: self.m.rangeTo(hi) } }
    fn countRange(view self, view T lo, view T hi) : int { self.m.countRange(lo, hi) }

    fn union(view self, view SortedSet<T> other) : SortedSet<T> {
        var r = self.clone();
        for x in other { ref r.add(x); }
        r
    }

    fn intersect(view self, view SortedSet<T> other) : SortedSet<T> {
        var r = SortedSet<T>.new();
        for x in self { if other.has(x) { ref r.add(x); } }
        r
    }

    fn difference(view self, view SortedSet<T> other) : SortedSet<T> {
        var r = SortedSet<T>.new();
        for x in self { if !other.has(x) { ref r.add(x); } }
        r
    }

    fn isSubset(view self, view SortedSet<T> other) : bool {
        if self.len() > other.len() { return false; }
        for x in self { if !other.has(x) { return false; } }
        true
    }

    fn equals(view self, view SortedSet<T> other) : bool { self.len() == other.len() && self.isSubset(other) }

    fn clone(view self) : SortedSet<T> { SortedSet<T> { m: self.m.clone() } }

    fn toList(view self) : List<T> { self.m.keys() }

    fn clear(ref self) { ref self.m.clear(); }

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

// SortedSetIter yields copies of a SortedSet's elements in order.
struct SortedSetIter<T> {
    priv SortedMapIter<T, bool> it;
}

impl<T> SortedSetIter<T> {
    fn next(ref self) : T? unsafe {
        let it = self.it;
        if it.cur == it.stop { return null; }
        let n = it.cur;
        self.it.cur = it.fwd ? treeNext(n) : treePrev(n);
        n.key
    }
}
