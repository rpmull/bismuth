// trimmer: memtrim.release between the many short parallel steps of a
// phase (the inliner's levels, the backend's batches). A trim walks every
// heap, so one after each step cost more than the memory it gave back was
// worth: step only trims once the heap has grown by GROWTH since the last
// trim, which bounds what a phase holds free. A bic on the C library's
// heap, whose size it cannot ask cheaply, trims at every step.

import memtrim;

const GROWTH = 48.mb;

struct Trimmer {
    int last = 0;

    fn step(ref self) unsafe {
        let n = BismuthAllocator.committedBytes();
        if n != 0 && n < self.last + GROWTH { return; }
        memtrim.release();
        self.last = BismuthAllocator.committedBytes();
    }
}
