// ---------------------------------------------------------------- LinkedList

struct LinkNode<T> {
    T value;
    *LinkNode<T> prev;
    *LinkNode<T> next;
}

// LinkedList<T>: a doubly linked list. Pushing and popping at either end,
// splice and removeWhere are O(1) per element; get, insert and remove by
// index walk from the nearer end. `for x in ll` goes front to back,
// `for x in ll.iterBack()` back to front.
struct LinkedList<T> {
    priv *LinkNode<T> head;
    priv *LinkNode<T> tail;
    priv int count;
}

impl<T> LinkedList<T> {
    fn new() : LinkedList<T> { LinkedList<T> { head: mem.null<LinkNode<T>>(), tail: mem.null<LinkNode<T>>(), count: 0 } }

    fn fromList(view List<T> xs) : LinkedList<T> {
        var l = LinkedList<T>.new();
        for x in xs { ref l.pushBack(x); }
        l
    }

    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }

    priv fn newNode(T x) : *LinkNode<T> unsafe {
        let n = mem.alloc<LinkNode<T>>(1);
        mem.write(n, 0, LinkNode<T> { value: mem.take(x), prev: mem.null<LinkNode<T>>(), next: mem.null<LinkNode<T>>() });
        n
    }

    // nodeAt is node i (0 <= i < count), walked from the nearer end.
    priv fn nodeAt(view self, int i) : *LinkNode<T> unsafe {
        if i < self.count / 2 {
            var n = self.head;
            var k = 0;
            while k < i { n = n.next; k += 1; }
            return n;
        }
        var n = self.tail;
        var k = self.count - 1;
        while k > i { n = n.prev; k -= 1; }
        n
    }

    // linkBefore puts node n before at (at null: at the back).
    priv fn linkBefore(ref self, *LinkNode<T> at, *LinkNode<T> node) unsafe {
        var n = node;
        if mem.isNull(at) {
            n.prev = self.tail;
            n.next = mem.null<LinkNode<T>>();
            if mem.isNull(self.tail) { self.head = n; } else { var t = self.tail; t.next = n; }
            self.tail = n;
        } else {
            var a = at;
            n.prev = a.prev;
            n.next = a;
            if mem.isNull(a.prev) { self.head = n; } else { var p = a.prev; p.next = n; }
            a.prev = n;
        }
        self.count += 1;
    }

    // unlink takes node n out of the list and frees it, returning its value.
    priv fn unlink(ref self, *LinkNode<T> node) : T unsafe {
        let n = node;
        if mem.isNull(n.prev) { self.head = n.next; } else { var p = n.prev; p.next = n.next; }
        if mem.isNull(n.next) { self.tail = n.prev; } else { var q = n.next; q.prev = n.prev; }
        self.count -= 1;
        let v = mem.read(mem.addr(n[0].value), 0);
        mem.free(n);
        v
    }

    fn pushBack(ref self, T x) unsafe { ref self.linkBefore(mem.null<LinkNode<T>>(), LinkedList<T>.newNode(mem.take(x))); }
    fn pushFront(ref self, T x) unsafe { ref self.linkBefore(self.head, LinkedList<T>.newNode(mem.take(x))); }

    fn popFront(ref self) : T? unsafe {
        if self.count == 0 { return null; }
        ref self.unlink(self.head)
    }

    fn popBack(ref self) : T? unsafe {
        if self.count == 0 { return null; }
        ref self.unlink(self.tail)
    }

    fn front(view self) : T? unsafe {
        if self.count == 0 { return null; }
        self.head.value
    }

    fn back(view self) : T? unsafe {
        if self.count == 0 { return null; }
        self.tail.value
    }

    fn get(view self, int i) : T? unsafe {
        if i < 0 || i >= self.count { return null; }
        self.nodeAt(i).value
    }

    // set replaces element i (dropping the old one).
    fn set(ref self, int i, T x) unsafe {
        core.checkIndex(i, self.count);
        var n = self.nodeAt(i);
        n.value = mem.take(x);
    }

    // insert puts x at index i (0..=len), shifting later elements back.
    fn insert(ref self, int i, T x) unsafe {
        if i < 0 || i > self.count { panicIndex(i, self.count); }
        let at = i == self.count ? mem.null<LinkNode<T>>() : self.nodeAt(i);
        ref self.linkBefore(at, LinkedList<T>.newNode(mem.take(x)));
    }

    // remove takes out element i.
    fn remove(ref self, int i) : T unsafe {
        core.checkIndex(i, self.count);
        ref self.unlink(self.nodeAt(i))
    }

    // removeWhere removes every element pred accepts; it returns how many.
    fn removeWhere(ref self, fn(view T) : bool pred) : int unsafe {
        var removed = 0;
        var n = self.head;
        while !mem.isNull(n) {
            let nx = n.next;
            if pred(n[0].value) {
                ref self.unlink(n);
                removed += 1;
            }
            n = nx;
        }
        removed
    }

    fn contains(view self, view T x) : bool {
        for y in self { if y == x { return true; } }
        false
    }

    // indexOf is the index of the first element equal to x.
    fn indexOf(view self, view T x) : int? {
        var i = 0;
        for y in self {
            if y == x { return i; }
            i += 1;
        }
        null
    }

    // reverse reverses the list in place, in O(n), without moving elements.
    fn reverse(ref self) unsafe {
        var n = self.head;
        while !mem.isNull(n) {
            let nx = n.next;
            n.next = n.prev;
            n.prev = nx;
            n = nx;
        }
        let h = self.head;
        self.head = self.tail;
        self.tail = h;
    }

    // splice moves every element of other to the end of self in O(1),
    // leaving other empty.
    fn splice(ref self, ref LinkedList<T> other) unsafe {
        if other.count == 0 { return; }
        if self.count == 0 {
            self.head = other.head;
        } else {
            var t = self.tail;
            t.next = other.head;
            var h = other.head;
            h.prev = self.tail;
        }
        self.tail = other.tail;
        self.count += other.count;
        other.head = mem.null<LinkNode<T>>();
        other.tail = mem.null<LinkNode<T>>();
        other.count = 0;
    }

    fn clear(ref self) unsafe {
        var n = self.head;
        while !mem.isNull(n) {
            let nx = n.next;
            mem.drop(n, 0);
            mem.free(n);
            n = nx;
        }
        self.head = mem.null<LinkNode<T>>();
        self.tail = mem.null<LinkNode<T>>();
        self.count = 0;
    }

    fn toList(view self) : List<T> {
        var r = List<T>.withCapacity(self.count);
        for x in self { ref r.push(x); }
        r
    }

    fn iter(view self) : LinkedListIter<T> { LinkedListIter<T> { n: self.head, fwd: true } }
    fn iterBack(view self) : LinkedListIter<T> { LinkedListIter<T> { n: self.tail, fwd: false } }

    fn drop(ref self) { ref self.clear(); }

    fn clone(view self) : LinkedList<T> {
        var r = LinkedList<T>.new();
        for x in self { ref r.pushBack(x); }
        r
    }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.writeByte(91);
        var first = true;
        for x in self {
            if !first { ref b.write(", "); }
            first = false;
            core.fmtQuoted(ref b, x, spec);
        }
        ref b.writeByte(93);
    }
}

// LinkedListIter yields copies, front to back (iter) or back to front (iterBack).
struct LinkedListIter<T> {
    priv *LinkNode<T> n;
    priv bool fwd;
}

impl<T> LinkedListIter<T> {
    fn next(ref self) : T? unsafe {
        if mem.isNull(self.n) { return null; }
        let cur = self.n;
        self.n = self.fwd ? cur.next : cur.prev;
        cur.value
    }
}
