// ---------------------------------------------------------------- PriorityQueue

// PriorityQueue<T>: a binary heap. new() pops the smallest element first
// (a min-heap, ordered by <); maxFirst() pops the largest first, and
// withComparator(less) orders by any less(a, b) ("a pops before b").
// push and pop are O(log n), peek is O(1). Iteration and toList give heap
// order (unspecified); toSortedList gives pop order.
//
// The comparator is stored in the queue: a lambda that captures local
// variables must not outlive them (keep such a queue in the same function).
struct PriorityQueue<T> {
    priv List<T> items;
    priv fn(view T, view T) : bool less;
}

impl<T> PriorityQueue<T> {
    fn new() : PriorityQueue<T> { PriorityQueue<T> { items: List<T>.new(), less: (a, b) => a < b } }

    fn maxFirst() : PriorityQueue<T> { PriorityQueue<T> { items: List<T>.new(), less: (a, b) => b < a } }

    fn withComparator(fn(view T, view T) : bool less) : PriorityQueue<T> {
        PriorityQueue<T> { items: List<T>.new(), less: less }
    }

    // fromList builds a min-heap of xs's elements in O(n).
    fn fromList(view List<T> xs) : PriorityQueue<T> {
        var q = PriorityQueue<T>.new();
        q.items = xs.clone();
        var i = q.items.len / 2 - 1;
        while i >= 0 {
            ref q.siftDown(i);
            i -= 1;
        }
        q
    }

    fn len(view self) : int { self.items.len }
    fn isEmpty(view self) : bool { self.items.len == 0 }

    priv fn siftUp(ref self, int start) unsafe {
        let p = self.items.asSlice().data();
        var i = start;
        while i > 0 {
            let parent = (i - 1) / 2;
            if !self.less(p[i], p[parent]) { return; }
            swapElems(p, i, parent);
            i = parent;
        }
    }

    priv fn siftDown(ref self, int start) unsafe {
        let p = self.items.asSlice().data();
        let n = self.items.len;
        var i = start;
        loop {
            let l = 2 * i + 1;
            if l >= n { return; }
            var c = l;
            if l + 1 < n && self.less(p[l + 1], p[l]) { c = l + 1; }
            if !self.less(p[c], p[i]) { return; }
            swapElems(p, i, c);
            i = c;
        }
    }

    fn push(ref self, T x) {
        ref self.items.push(x);
        ref self.siftUp(self.items.len - 1);
    }

    // pop removes and returns the element that comes first.
    fn pop(ref self) : T? unsafe {
        let n = self.items.len;
        if n == 0 { return null; }
        swapElems(self.items.asSlice().data(), 0, n - 1);
        let top = ref self.items.pop();
        ref self.siftDown(0);
        top
    }

    // peek is the element pop would return.
    fn peek(view self) : T? { self.items.first() }

    fn clear(ref self) { ref self.items.clear(); }

    fn contains(view self, view T x) : bool { self.items.contains(x) }

    fn clone(view self) : PriorityQueue<T> { PriorityQueue<T> { items: self.items.clone(), less: self.less } }

    // toList copies the elements in heap order.
    fn toList(view self) : List<T> { self.items.clone() }

    // toSortedList copies the elements in the order pop would return them.
    fn toSortedList(view self) : List<T> {
        var r = self.items.clone();
        ref r.sortByInPlace(self.less);
        r
    }

    fn iter(view self) : ArrayIter<T> unsafe { arrayIter(self.items.asSlice().data(), self.items.len) }

    fn format(view self, ref StrBuf b, str spec) {
        self.toSortedList().format(ref b, spec);
    }
}
