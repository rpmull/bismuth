// ---------------------------------------------------------------- Deque

// Deque<T>: a double-ended queue in a growable ring buffer. Pushing and
// popping at either end is O(1) amortized; dq[i] and get(i) are O(1).
// `for x in dq` and `for i, x in dq` go front to back.
struct Deque<T> {
    priv *T buf;
    priv int head;   // index of the front element
    priv int count;
    priv int cap;    // a power of two, or 0
}

impl<T> Deque<T> {
    fn new() : Deque<T> { Deque<T> { buf: mem.null<T>(), head: 0, count: 0, cap: 0 } }

    fn withCapacity(int n) : Deque<T> {
        var d = Deque<T>.new();
        if n > 0 { ref d.growTo(n); }
        d
    }

    fn fromList(view List<T> xs) : Deque<T> {
        var d = Deque<T>.withCapacity(xs.len);
        for x in xs { ref d.pushBack(x); }
        d
    }

    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }
    fn capacity(view self) : int { self.cap }

    // growTo makes room for at least n elements, keeping their order.
    priv fn growTo(ref self, int n) unsafe {
        if n <= self.cap { return; }
        var nc = 8;
        while nc < n { nc *= 2; }
        let nb = mem.alloc<T>(nc);
        if self.count > 0 {
            var first = self.cap - self.head;
            if first > self.count { first = self.count; }
            mem.copy(nb, mem.offset(self.buf, self.head), first);
            mem.copy(mem.offset(nb, first), self.buf, self.count - first);
        }
        mem.free(self.buf);
        self.buf = nb;
        self.head = 0;
        self.cap = nc;
    }

    priv fn at(view self, int i) : int { (self.head + i) & (self.cap - 1) }

    // slot is the bounds-checked element address used by dq[i] and for loops.
    fn slot(view self, int i) : *T unsafe { mem.offset(self.buf, self.at(core.checkIndex(i, self.count))) }

    fn pushBack(ref self, T x) unsafe {
        if self.count == self.cap { ref self.growTo(self.count + 1); }
        mem.write(self.buf, self.at(self.count), mem.take(x));
        self.count += 1;
    }

    fn pushFront(ref self, T x) unsafe {
        if self.count == self.cap { ref self.growTo(self.count + 1); }
        self.head = (self.head - 1) & (self.cap - 1);
        mem.write(self.buf, self.head, mem.take(x));
        self.count += 1;
    }

    fn popFront(ref self) : T? unsafe {
        if self.count == 0 { return null; }
        let at = self.head;
        self.head = (self.head + 1) & (self.cap - 1);
        self.count -= 1;
        mem.read(self.buf, at)
    }

    fn popBack(ref self) : T? unsafe {
        if self.count == 0 { return null; }
        self.count -= 1;
        mem.read(self.buf, self.at(self.count))
    }

    fn front(view self) : T? { self.get(0) }
    fn back(view self) : T? { self.get(self.count - 1) }

    fn get(view self, int i) : T? unsafe {
        if i < 0 || i >= self.count { return null; }
        self.buf[self.at(i)]
    }

    // set replaces element i (dropping the old one).
    fn set(ref self, int i, T x) unsafe {
        let p = self.slot(i);
        mem.drop(p, 0);
        mem.write(p, 0, mem.take(x));
    }

    fn contains(view self, view T x) : bool {
        for y in self { if y == x { return true; } }
        false
    }

    fn clear(ref self) unsafe {
        var i = 0;
        while i < self.count {
            mem.drop(self.buf, self.at(i));
            i += 1;
        }
        self.head = 0;
        self.count = 0;
    }

    fn toList(view self) : List<T> {
        var r = List<T>.withCapacity(self.count);
        for x in self { ref r.push(x); }
        r
    }

    // iter yields copies front to back.
    fn iter(view self) : DequeIter<T> { DequeIter<T> { buf: self.buf, head: self.head, mask: self.cap - 1, n: self.count, i: 0 } }

    fn drop(ref self) unsafe {
        var i = 0;
        while i < self.count {
            mem.drop(self.buf, self.at(i));
            i += 1;
        }
        mem.free(self.buf);
    }

    fn clone(view self) : Deque<T> {
        var r = Deque<T>.withCapacity(self.count);
        for x in self { ref r.pushBack(x); }
        r
    }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.writeByte(91);
        for i, x in self {
            if i > 0 { ref b.write(", "); }
            core.fmtQuoted(ref b, x, spec);
        }
        ref b.writeByte(93);
    }
}

struct DequeIter<T> {
    priv *T buf;
    priv int head;
    priv int mask;
    priv int n;
    priv int i;
}

impl<T> DequeIter<T> {
    fn next(ref self) : T? unsafe {
        if self.i >= self.n { return null; }
        let at = (self.head + self.i) & self.mask;
        self.i += 1;
        self.buf[at]
    }
}

// ---------------------------------------------------------------- Queue

// Queue<T>: first in, first out, on a Deque. Iteration goes from the
// oldest element (the next pop) to the newest.
struct Queue<T> {
    priv Deque<T> d;
}

impl<T> Queue<T> {
    fn new() : Queue<T> { Queue<T> { d: Deque<T>.new() } }
    fn len(view self) : int { self.d.len() }
    fn isEmpty(view self) : bool { self.d.isEmpty() }
    fn slot(view self, int i) : *T unsafe { self.d.slot(i) }
    // push adds x at the back.
    fn push(ref self, T x) { ref self.d.pushBack(x); }
    // pop removes the oldest element.
    fn pop(ref self) : T? { ref self.d.popFront() }
    // peek is the element pop would return.
    fn peek(view self) : T? { self.d.front() }
    fn contains(view self, view T x) : bool { self.d.contains(x) }
    fn clear(ref self) { ref self.d.clear(); }
    fn clone(view self) : Queue<T> { Queue<T> { d: self.d.clone() } }
    fn toList(view self) : List<T> { self.d.toList() }
    fn iter(view self) : DequeIter<T> { self.d.iter() }
    fn format(view self, ref StrBuf b, str spec) { self.d.format(ref b, spec); }
}

// ---------------------------------------------------------------- Stack

// Stack<T>: last in, first out, on a List. Iteration and asSlice go from
// the bottom (oldest) to the top (the next pop).
struct Stack<T> {
    priv List<T> items;
}

impl<T> Stack<T> {
    fn new() : Stack<T> { Stack<T> { items: List<T>.new() } }
    fn len(view self) : int { self.items.len }
    fn isEmpty(view self) : bool { self.items.len == 0 }
    fn slot(view self, int i) : *T unsafe { self.items.slot(i) }
    fn push(ref self, T x) { ref self.items.push(x); }
    fn pop(ref self) : T? { ref self.items.pop() }
    // peek is the top element (the next pop).
    fn peek(view self) : T? { self.items.last() }
    fn contains(view self, view T x) : bool { self.items.contains(x) }
    fn clear(ref self) { ref self.items.clear(); }
    fn asSlice(view self) : Slice<T> { self.items.asSlice() }
    fn clone(view self) : Stack<T> { Stack<T> { items: self.items.clone() } }
    fn toList(view self) : List<T> { self.items.clone() }
    fn iter(view self) : ArrayIter<T> unsafe { arrayIter(self.items.asSlice().data(), self.items.len) }
    fn format(view self, ref StrBuf b, str spec) { self.items.format(ref b, spec); }
}
