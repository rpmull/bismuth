// BismuthAllocator's memory counters and std.os.schedStats move the right
// way: committedBytes grows by about what 50 MiB of filled medium blocks
// take and falls back once they are freed (a heap keeps at most 4 MiB of
// freed pages), a freed huge block stays counted while the cache holds
// it, and parked tasks show as fibers in use, with stacks, that go back
// to the pool when the tasks end. Bounds are loose: other allocations
// (this program's own, the scheduler's) move the counters a little too.

import std.os;

const MB = 1048576;
const BLOCK = 32768;   // a medium block (eight-page runs)
const TASKS = 200;

fn fill(*u8 p, int n) unsafe {
    var i = 0;
    while i < n {
        p[i] = 1;
        i += 4096;
    }
}

fn parked(Chan<int> stop) : int {
    var n = 0;
    while stop.recv() != null { n += 1; }
    n
}

fn main() {
    unsafe {
        let base = BismuthAllocator.committedBytes();
        let n = 50 * MB / BLOCK;
        var List<int> ps = List<int>.withCapacity(n);
        for i in 0..n {
            let p = BismuthAllocator.alloc(BLOCK);
            fill(p, BLOCK);
            ref ps.push(core.bitcast<int>(p));
        }
        let full = BismuthAllocator.committedBytes();
        print("50 MiB of medium blocks: committed grew {full - base >= 45 * MB}, segments hold them {BismuthAllocator.segmentBytes() >= 45 * MB}");
        for p in ps { BismuthAllocator.free(core.bitcast<*u8>(p)); }
        let freed = BismuthAllocator.committedBytes();
        // left: at most HEAP_DIRTY_MAX freed pages, a current page and the
        // one empty segment a heap keeps
        print("freed: committed fell by most of it {full - freed >= 35 * MB}, and is near where it started {freed - base <= 16 * MB}");

        let h0 = BismuthAllocator.hugeBytes();
        let big = BismuthAllocator.alloc(16 * MB);
        fill(big, 16 * MB);
        let h1 = BismuthAllocator.hugeBytes();
        BismuthAllocator.free(big);
        let h2 = BismuthAllocator.hugeBytes();
        print("16 MiB huge block: counted {h1 - h0 >= 16 * MB}, still counted in the cache {h2 == h1 && BismuthAllocator.hugeCachedBytes() >= 16 * MB}");
    }

    let before = os.schedStats();
    let stop = Chan<int>(1);
    var List<Task<int>> ts = List<Task<int>>();
    for i in 0..TASKS { ref ts.push(spawn parked(stop)); }
    // let them all start and park
    sleep(200.ms);
    let s = os.schedStats();
    print("{TASKS} parked tasks: workers {s.workers >= 1}, fibers in use {s.fibersInUse >= TASKS - before.fibersInUse}, warm stacks {s.stacksWarm >= TASKS}, reserved {s.stackBytesReserved >= TASKS * MB}, committed estimate {s.stackBytesCommitted >= TASKS * 4096}");
    stop.close();
    var got = 0;
    for t in ts { got += await t; }
    let e = os.schedStats();
    // a fiber goes back to the pool just after its task's result is out, so
    // a few may still be on their way
    print("ended: fibers pooled {e.fibersPooled >= TASKS - 10}, in use {e.fibersInUse <= 10}, fibers made {e.fibers >= TASKS}, values {got}");
}
