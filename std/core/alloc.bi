// BismuthAllocator: a heap for threaded programs, after mimalloc's design,
// that `bic build --allocator=bismuth` puts behind every allocation
// (docs/stdlib.md#allocators).
//
// Memory comes from the system in 4 MiB segments aligned to their size,
// so a block's segment is its address with the low 22 bits cleared. A
// segment is 64 pages of 64 KiB: page 0 holds the segment's header and
// the descriptors of the other 63. Each thread has a heap that owns its
// segments. A heap serves each size class (bin) from a current page run,
// one page for blocks up to 8 KiB and eight pages up to 64 KiB, whose
// blocks are linked lazily, 4 KiB at a time. Up to 1 MiB, a block is a
// run of its own; above that, a block is a mapping of its own.
//
// Allocating takes the head of the current page's free list, with no
// lock and no atomic operation. The owning thread frees onto the page's
// local list; other threads push onto its thread-free list with a CAS.
// When the current page runs dry, its local and thread-free blocks become
// its free list again, or it goes to the bin's full list and the heap
// tries a few of those (round robin) before it takes a fresh page. A page
// whose blocks have all come back is given back to its segment, and the
// heap keeps one empty segment, unmapping others. A large block freed by
// another thread gives its run back at once (a segment's page mask is
// changed with CAS). A freed huge block goes to a small cache shared by
// all threads (HEAP_HUGE_CACHE blocks, HEAP_HUGE_CACHE_BYTES in all), its
// pages still mapped and touched, and the next huge allocation that it
// fits (at most twice over) takes it back without a system call; a block
// the cache has no room for is unmapped by whoever frees it.
//
// A page whose blocks other threads freed is only seen by its own heap,
// which may not allocate again for a long time: a `parallel for` worker
// sleeps between jobs while the main thread frees what it made, and a
// server's tasks allocate on one worker and free on another. So a heap
// is trimmed now and then (heapTrimHeap): it takes back the blocks other
// threads freed into its pages, and gives back the pages whose blocks
// have all come back, from its full lists and the current page of a size
// class it has stopped allocating from. The scheduler's workers trim
// their own heaps before they wait for work and every HEAP_TRIM_NS while
// they are busy (findWork, at the generation heapMonitor counts); any
// other thread that frees runs of its own (a program's main thread) trims
// its heap every HEAP_TRIM_RELEASES of them, at most every HEAP_TRIM_NS
// (heapRunFree). A thread that is about to wait marks its heap idle
// (heapIdle: the job pool's workers, the scheduler's on the idle
// condition, a thread asleep on a task or channel), and another thread may
// then hold it (HELD) to trim it: the scheduler's monitor does
// (heapMonitor), BismuthAllocator.trim does, and a thread that needs a new
// segment first gives back the free pages of every idle heap and takes
// over an emptied segment of one, its free pages still committed, instead
// of mapping a new one (heapReclaimIdle). The owner takes its heap back
// (heapBusy) before it allocates or frees again.
//
// A page given back stays committed, dirty, so a page freed and soon
// taken again costs no system call or page faults. Each trim (and, on a
// thread that frees runs of its own, every HEAP_TRIM_RELEASES of them at
// most every HEAP_TRIM_NS) gives back to the system the dirty pages that
// were already free at the one before (heapDecommit: madvise, or
// VirtualFree's MEM_DECOMMIT, committed again when taken), and unmaps
// the heap's empty segments but one. That reserve is for a busy thread,
// and the busy threads share it: a heap keeps at most heapDirtyCap dirty
// pages, HEAP_DIRTY_BUDGET split among the heaps whose threads run (from
// HEAP_DIRTY_MAX for one down to HEAP_DIRTY_MIN), past which a run freed
// goes back to the system at once, so what the heaps hold free does not
// grow with the number of threads (one per core in the job pool and the
// scheduler) that allocate at once; and a heap whose thread has waited a
// whole HEAP_TRIM_NS is drained, every dirty page and empty current page
// given back. A scheduler worker drains its own heap when it has looked
// for work that long (findWork; in the poller too, which it leaves within
// HEAP_TRIM_NS to do it), the monitor drains the idle heaps that stayed
// idle over one of its periods, and a heap whose thread waits or ended
// takes no dirty pages from other threads (heapRunDrop). A cached huge
// block that no allocation took for HEAP_HUGE_KEEP_NS is unmapped. When a
// thread ends, its heap is trimmed of everything it can give back before
// it goes to the pool.
//
// A page that a few live blocks keep in use is shrunk by a trim that finds
// it mostly free twice in a row (or once, when its thread has waited): the
// system pages wholly in its free blocks go back, and the blocks in them
// stay off the free lists until the page's list runs dry and they are
// committed and linked again (see "shrinking" below).
//
// Blocks are 16-byte aligned. A thread's heap is found through a
// thread-local slot (pthread keys, Windows thread-local storage): one per
// thread, shared by the tasks whose fibers run on it, and a task that
// moves to another worker allocates from that worker's heap from then on.
// Nothing holds a heap across a fiber switch. When the thread ends (the
// key's destructor, or the PE TLS callback on Windows), its heap with all
// its pages goes to a pool, and the next new thread takes it over, so no
// memory is stranded in dead threads.
// The allocator never calls the C library's malloc.

const HEAP_SEG_SIZE = 4194304;
const HEAP_PAGE_SHIFT = 16;
const HEAP_PAGE_SIZE = 65536;
const HEAP_BINS = 45;               // bin 0 is unused; bin 44 is 64 KiB
const HEAP_SMALL_MAX = 8192;        // one-page runs up to here, eight-page runs above
const HEAP_MEDIUM_MAX = 65536;      // the largest binned block
const HEAP_LARGE_MAX = 1048576;     // a run per block up to here, a mapping above
const HEAP_SWEEP = 16;              // full pages tried before a fresh page
const HEAP_HUGE_CACHE = 8;          // freed huge blocks kept for reuse
const HEAP_HUGE_CACHE_BYTES = 67108864; // and at most this many bytes in them
const HEAP_HUGE_KEEP_NS = 1000000000;   // a cached huge block unused this long is unmapped
const HEAP_TRIM_NS = 100000000;     // a heap is trimmed about this often, and decommits at most this often
const HEAP_IDLE_TRIM_NS = 1000000000; // the monitor trims an idle heap at most this often
const HEAP_COLLECT = 64;            // full pages per bin a trim looks at (in turn)
const HEAP_DIRTY_MAX = 64;          // free pages a busy heap keeps committed when it is the only one (4 MiB: four of the largest runs)
const HEAP_DIRTY_MIN = 16;          // and at least, however many are busy (1 MiB: one large run, or two medium ones)
const HEAP_DIRTY_BUDGET = 128;      // shared among the busy heaps (8 MiB): heapDirtyCap
const HEAP_TRIM_RELEASES = 64;      // runs a thread frees between looks at the clock
const HEAP_SPARSE = 4;              // a page with at most 1/this of its blocks out is mostly free

// HeapPage describes a run of pages (on its first page; every page of the
// run records where the run starts in head).
struct HeapPage {
    *u8 free;          // blocks to allocate from
    *u8 localFree;     // blocks the owning thread has freed since
    int threadFree;    // blocks other threads freed: a list pushed with CAS
    int used;          // blocks out, counting those in threadFree
    int blockSize;     // 0 while the run is not in use
    int capacity;      // blocks in the run
    int reserved;      // blocks linked so far; the rest are untouched
    int bin;           // size class; 0 for a large block
    int pages;         // pages in the run
    int head;          // index of the run's first page
    bool current;      // the heap's current page for its bin
    *HeapPage next;    // the bin's full list (circular)
    *HeapPage prev;
    *u8 start;         // the first block
    [2]int holes;      // the run's OS pages given back while it is in use (bit k: the k-th from start)
    int dropped;       // free blocks off the lists because they overlap holes (heapPageShrink)
    int sparse;        // 1: mostly free at the last trim; 2: shrunk since, with used at shrunkUsed
    int shrunkUsed;    // used when it was last shrunk
}

// HeapSeg is a segment's header, followed by its 64 page descriptors.
struct HeapSeg {
    int huge;          // 1: one block, mapped for itself
    int size;          // bytes mapped
    *Heap heap;        // the heap that allocates from it (null when huge)
    int used;          // pages in use, bit i for page i (bit 0 is this header)
    int dirty;         // free pages still committed with what they held: any thread sets bits, the heap clears them
    int aged;          // dirty pages that were free at the heap's last decommit (given back at its next)
    int decommitted;   // atomic: free pages given back to the system (decommitted or discarded): committed again when taken
    *HeapSeg next;
    *HeapSeg prev;
}

// Heap is one thread's: its segments and, per bin, the current page and
// the full list.
struct Heap {
    *HeapSeg segs;
    *Heap nextFree;    // the pool of heaps whose threads ended
    *Heap nextAll;     // every heap made, from HeapGlobals.all
    int state;         // HEAP_ACTIVE, HEAP_IDLE or HEAP_HELD
    [45]*HeapPage cur;
    [45]*HeapPage full;
    [45]*u8 mark;      // each bin's current page's free list at the last trim
    int dirty;         // atomic: dirty pages in its segments (about: recounted by heapDecommit)
    int releases;      // runs its thread freed since it last looked at the clock
    int trimAt;        // when it was last trimmed, ns
    int decommitAt;    // when its dirty pages were last decommitted, ns
    int pending;       // 1: its last trim left an empty current page for the next one
    int idleSeq;       // atomic: heapIdle calls, so heapMonitor sees a wait that lasted
    int monSeq;        // idleSeq at heapMonitor's last look (the monitor's)
}

struct HeapGlobals {
    int lock;          // spin lock for creating the slot and the pool
    int ready;         // the thread-local slot exists
    int key;           // the slot
    *Heap pool;
    *Heap all;         // every heap made (linked by nextAll; never shrinks)
    int made;          // heaps in all (on the all list): BismuthAllocator.heapsMade
    int live;          // heaps threads hold (none in the pool): BismuthAllocator.heapsInUse
    int active;        // atomic: heaps ACTIVE, whose threads run (may allocate): heapDirtyCap
    int hugeLock;      // spin lock for the huge block cache
    int hugeBytes;     // bytes in the cached huge blocks (their usable sizes)
    [8]*HeapSeg huge;  // the cache (HEAP_HUGE_CACHE slots; null when empty)
    [8]int hugeAt;     // when each was cached, ns
    int gen;           // atomic: heapMonitor's count of HEAP_TRIM_NS periods
    int genAt;         // when heapMonitor last counted one (the monitor's)
    int osPage;        // the system's page size (0: not asked yet; -1: too big to shrink pages with)
    int segBytes;      // atomic: heap headers and segments mapped, less what is given back (segmentBytes)
    int hugeMapped;    // atomic: huge blocks mapped, live and cached (hugeBytes)
}

// Heap.state: the owning thread runs (and may allocate) while ACTIVE; an
// IDLE heap's thread waits (or ended), and another thread may hold it
// (HELD) to give back its free pages.
const HEAP_ACTIVE = 0;
const HEAP_IDLE = 1;
const HEAP_HELD = 2;

// BismuthAllocator is the allocator interface (@allocator) over the
// calling thread's heap.
struct BismuthAllocator {
    // alloc returns n bytes (at least one), 16-byte aligned, or null when
    // the system has no more memory.
    fn alloc(int n) : *u8 unsafe {
        let h = heapGet();
        if mem.isNull(h) { return mem.null<u8>(); }
        if n <= HEAP_MEDIUM_MAX {
            let bin = heapBin(n);
            let pg = h[0].cur[bin];
            if !mem.isNull(pg) {
                let b = pg[0].free;
                if !mem.isNull(b) {
                    pg[0].free = mem.cast<*u8>(b)[0];
                    pg[0].used += 1;
                    return b;
                }
            }
            return heapAllocSlow(h, bin);
        }
        if n <= HEAP_LARGE_MAX { return heapAllocLarge(h, n); }
        heapAllocHuge(n, false)
    }

    // allocZeroed is alloc with the bytes cleared.
    fn allocZeroed(int n) : *u8 unsafe {
        // a huge block is cleared only when it comes from the cache: a
        // fresh mapping is zero already
        if n > HEAP_LARGE_MAX { return heapAllocHuge(n, true); }
        let p = BismuthAllocator.alloc(n);
        if !mem.isNull(p) { memset(p, 0, n < 1 ? 1 : n); }
        p
    }

    // realloc resizes the block at p (null: a new one) to n bytes, in
    // place when the block's size class still fits, and returns it (null
    // when the system has no more memory; p is then left as it was).
    fn realloc(*u8 p, int n) : *u8 unsafe {
        if mem.isNull(p) { return BismuthAllocator.alloc(n); }
        let have = heapUsable(p);
        if n <= have && (n > have / 2 || have <= 64) { return p; }
        let q = BismuthAllocator.alloc(n);
        if mem.isNull(q) { return q; }
        memcpy(q, p, n < have ? n : have);
        BismuthAllocator.free(p);
        q
    }

    // free gives back a block from alloc, allocZeroed or realloc, from any
    // thread; null is ignored.
    fn free(*u8 p) unsafe {
        if mem.isNull(p) { return; }
        let seg = heapSegOf(p);
        if seg[0].huge != 0 {
            heapHugeFree(seg);
            return;
        }
        let pg = heapPageOf(seg, p);
        let h = seg[0].heap;
        if h == heapPeek() {
            if pg[0].bin == 0 {
                heapRunFree(h, seg, pg, true);
                return;
            }
            mem.cast<*u8>(p)[0] = pg[0].localFree;
            pg[0].localFree = p;
            pg[0].used -= 1;
            if pg[0].used == 0 && !pg[0].current { heapPageRetire(h, pg, true); }
            return;
        }
        if pg[0].bin == 0 {
            heapRunDrop(seg, pg);
            return;
        }
        let tf = mem.addr(pg[0].threadFree);
        loop {
            let old = core.atomicLoad(tf);
            mem.cast<int>(p)[0] = old;
            if core.atomicCas(tf, old, core.bitcast<int>(p)) { return; }
        }
    }

    // usableSize is the number of bytes the block at p can hold.
    fn usableSize(*u8 p) : int unsafe { heapUsable(p) }

    // trim gives back now what the heaps hold free, for a program between
    // phases that freed much (bic calls it after each optimizer stage and
    // backend batch): the calling thread's heap and every waiting thread's
    // take back the blocks other threads freed into all their pages and
    // give back the pages whose blocks have all come back. A waiting
    // thread's heap also shrinks its mostly free pages and gives back its
    // free pages to the system at once; the caller's, busy, shrinks those
    // it found mostly free at its last trim too, and keeps its reserve.
    // Nothing when the program has not allocated through BismuthAllocator.
    fn trim() unsafe {
        let g = heapGlobals();
        if core.atomicLoad(mem.addr(g[0].ready)) == 0 { return; }
        let h = heapPeek();
        let now = nowNanos();
        if !mem.isNull(h) {
            h[0].trimAt = now;
            h[0].pending = heapCollect(h, int.max, false) ? 1 : 0;
            if now - h[0].decommitAt >= HEAP_TRIM_NS { heapDecommit(h, now, false, 1); }
        }
        heapReclaimIdle(h, false);
        heapHugeTrim(now);
    }

    // heapsInUse is how many heaps threads hold now: one for each thread
    // that has allocated and not ended, however many tasks run on it.
    // heapsMade counts those and the pool's, left by threads that ended.
    // Statistics for tests and diagnostics: two counters kept under the
    // lock that making and pooling a heap take anyway.
    fn heapsInUse() : int unsafe { core.atomicLoad(mem.addr(heapGlobals()[0].live)) }
    fn heapsMade() : int unsafe { core.atomicLoad(mem.addr(heapGlobals()[0].made)) }

    // committedBytes is the memory the heap holds from the system and has
    // not given back: segmentBytes plus hugeBytes. segmentBytes is the
    // heaps' 64 KiB headers and 4 MiB segments, less the pages given back
    // (decommitted, or discarded, whole 64 KiB pages and the 4 KiB system
    // pages of shrunk ones) and not taken again; it counts pages mapped
    // but never touched too, so it is at least what the segments keep
    // resident. hugeBytes is the blocks over 1 MiB, each a mapping of its
    // own, live or in the cache; hugeCachedBytes is the cache's part.
    // Counters kept where memory is mapped, given back, committed again
    // and unmapped: reading them costs a load each. Statistics, as
    // heapsInUse.
    fn committedBytes() : int unsafe { BismuthAllocator.segmentBytes() + BismuthAllocator.hugeBytes() }
    fn segmentBytes() : int unsafe { core.atomicLoad(mem.addr(heapGlobals()[0].segBytes)) }
    fn hugeBytes() : int unsafe { core.atomicLoad(mem.addr(heapGlobals()[0].hugeMapped)) }
    fn hugeCachedBytes() : int unsafe {
        // the cache counts its blocks' usable bytes: a page less each
        let g = heapGlobals();
        var n = core.atomicLoad(mem.addr(g[0].hugeBytes));
        var i = 0;
        while i < HEAP_HUGE_CACHE {
            if !mem.isNull(g[0].huge[i]) { n += HEAP_PAGE_SIZE; }
            i += 1;
        }
        n
    }

    // dirtyBytes is the memory of the free pages all heaps keep committed
    // for reuse: in a busy thread's heap at most its share of 8 MiB, 4 MiB
    // when it runs alone and 1 MiB each when eight or more do
    // (heapDirtyCap); none for long in a waiting one's. A statistic, as heapsInUse.
    fn dirtyBytes() : int unsafe {
        let g = heapGlobals();
        heapLock(g);
        var h = g[0].all;
        heapUnlock(g);
        var n = 0;
        while !mem.isNull(h) {
            n += core.atomicLoad(mem.addr(h[0].dirty));
            h = h[0].nextAll;
        }
        n * HEAP_PAGE_SIZE
    }
}

fn heapGlobals() : *HeapGlobals unsafe { core.static<HeapGlobals>("rt.heap") }

// heapBin is the size class of an n-byte block: 16-byte steps up to 128
// bytes, then four classes per doubling.
priv fn heapBin(int n) : int {
    let g = (n + 15) >> 4;
    if g <= 8 { return g < 1 ? 1 : g; }
    let w = g - 1;
    var b = 0;
    var x = w;
    if x >= 256 {
        x = x >> 8;
        b += 8;
    }
    if x >= 16 {
        x = x >> 4;
        b += 4;
    }
    if x >= 4 {
        x = x >> 2;
        b += 2;
    }
    if x >= 2 { b += 1; }
    8 + (b - 3) * 4 + ((w >> (b - 2)) & 3) + 1
}

// heapBinSize is the block size of a bin.
priv fn heapBinSize(int bin) : int {
    if bin <= 8 { return bin * 16; }
    let k = bin - 9;
    ((5 + k % 4) << (k / 4 + 1)) * 16
}

priv fn heapSegOf(*u8 p) : *HeapSeg unsafe { core.bitcast<*HeapSeg>(core.bitcast<int>(p) & (0 - HEAP_SEG_SIZE)) }

priv fn heapPages(*HeapSeg seg) : *HeapPage unsafe { mem.cast<HeapPage>(mem.offset(mem.cast<u8>(seg), sizeof(HeapSeg))) }

// heapPageOf is the descriptor of the run holding p.
priv fn heapPageOf(*HeapSeg seg, *u8 p) : *HeapPage unsafe {
    let ps = heapPages(seg);
    let i = (core.bitcast<int>(p) - core.bitcast<int>(seg)) >> HEAP_PAGE_SHIFT;
    mem.offset(ps, ps[i].head)
}

priv fn heapUsable(*u8 p) : int unsafe {
    let seg = heapSegOf(p);
    heapPageOf(seg, p)[0].blockSize
}

// ---------------------------------------------------------------- threads

// heapPeek is the calling thread's heap, or null when it has none yet.
priv fn heapPeek() : *Heap unsafe {
    let g = heapGlobals();
    if core.atomicLoad(mem.addr(g[0].ready)) == 0 { return mem.null<Heap>(); }
    mem.cast<Heap>(heapTlsGet(g[0].key))
}

// heapGet is the calling thread's heap, made (or taken from the pool) on
// its first allocation; null if the system has no memory for one.
priv fn heapGet() : *Heap unsafe {
    let h = heapPeek();
    if !mem.isNull(h) { return h; }
    let g = heapGlobals();
    heapLock(g);
    if g[0].ready == 0 {
        g[0].key = heapTlsNew(core.fnAddr(bicHeapThreadExit));
        core.atomicStore(mem.addr(g[0].ready), 1);
    }
    var n = g[0].pool;
    if !mem.isNull(n) {
        g[0].pool = n[0].nextFree;
        n[0].nextFree = mem.null<Heap>();
    }
    core.atomicStore(mem.addr(g[0].live), g[0].live + 1);
    heapUnlock(g);
    if mem.isNull(n) {
        n = mem.cast<Heap>(heapOsMap(HEAP_PAGE_SIZE, HEAP_PAGE_SIZE));
        heapLock(g);
        if mem.isNull(n) {
            core.atomicStore(mem.addr(g[0].live), g[0].live - 1);
            heapUnlock(g);
            return n;
        }
        n[0].nextAll = g[0].all;
        g[0].all = n;
        core.atomicAdd(mem.addr(g[0].active), 1);
        core.atomicStore(mem.addr(g[0].made), g[0].made + 1);
        core.atomicAdd(mem.addr(g[0].segBytes), HEAP_PAGE_SIZE);
        heapUnlock(g);
    } else {
        heapTake(n);
    }
    heapTlsSet(g[0].key, mem.cast<u8>(n));
    n
}

// heapTake makes h ACTIVE, waiting while another thread holds it.
priv fn heapTake(*Heap h) unsafe {
    let st = mem.addr(h[0].state);
    loop {
        if core.atomicLoad(st) == HEAP_ACTIVE { return; }
        if core.atomicCas(st, HEAP_IDLE, HEAP_ACTIVE) {
            core.atomicAdd(mem.addr(heapGlobals()[0].active), 1);
            return;
        }
        sysYield();
    }
}

// heapIdle tells the allocator that the calling thread will wait and not
// allocate or free until heapBusy: meanwhile other threads may give back
// the pages its heap holds whose blocks have all been freed, and once it
// has waited a whole HEAP_TRIM_NS, every page it keeps for reuse
// (heapMonitor).
fn heapIdle() unsafe {
    let h = heapPeek();
    if mem.isNull(h) { return; }
    core.atomicStore(mem.addr(h[0].idleSeq), h[0].idleSeq + 1);
    // only its thread makes it leave ACTIVE; idle already: nothing to do
    if core.atomicLoad(mem.addr(h[0].state)) != HEAP_ACTIVE { return; }
    core.atomicStore(mem.addr(h[0].state), HEAP_IDLE);
    core.atomicAdd(mem.addr(heapGlobals()[0].active), -1);
}

// heapBusy ends heapIdle (waiting while another thread holds the heap).
fn heapBusy() unsafe {
    let h = heapPeek();
    if mem.isNull(h) { return; }
    heapTake(h);
}

priv fn heapLock(*HeapGlobals g) unsafe {
    while !core.atomicCas(mem.addr(g[0].lock), 0, 1) { sysYield(); }
}

priv fn heapUnlock(*HeapGlobals g) unsafe { core.atomicStore(mem.addr(g[0].lock), 0); }

// bicHeapThreadExit runs when a thread with a heap ends (its pthread
// key's destructor, or bicTlsCallback on Windows): the heap gives back
// what it can (heapTrimHeap) and goes to the pool for the next thread. A
// thread killed while it held the lock or the heap (TerminateThread, a
// process exiting under it) never lets go: then the heap is left as it is
// and never waited for.
export c fn bicHeapThreadExit(*u8 p) unsafe {
    if mem.isNull(p) { return; }
    let h = mem.cast<Heap>(p);
    // a thread that ended between heapIdle and heapBusy: its heap back
    // from whoever holds it first
    let st = mem.addr(h[0].state);
    // a thread that ends allocates no more: no longer counted as active
    // (a heap taken back from idle never was)
    if core.atomicLoad(st) == HEAP_ACTIVE { core.atomicAdd(mem.addr(heapGlobals()[0].active), -1); }
    var tries = 0;
    while core.atomicLoad(st) != HEAP_ACTIVE && !core.atomicCas(st, HEAP_IDLE, HEAP_ACTIVE) {
        tries += 1;
        if tries > 10000 { return; }
        sysYield();
    }
    heapTrimHeap(h, nowNanos(), true, true);
    let g = heapGlobals();
    tries = 0;
    while !core.atomicCas(mem.addr(g[0].lock), 0, 1) {
        tries += 1;
        if tries > 10000 { return; }
        sysYield();
    }
    h[0].nextFree = g[0].pool;
    g[0].pool = h;
    core.atomicStore(mem.addr(g[0].live), g[0].live - 1);
    core.atomicStore(mem.addr(h[0].state), HEAP_IDLE);
    heapUnlock(g);
}

// heapReclaimIdle gives back the free pages of every idle heap but mine:
// all of them, since a thread needs memory. With adopt, the first empty
// segment it finds moves to mine (the calling thread's heap) with its free
// pages still committed, and is returned, so the caller maps none.
priv fn heapReclaimIdle(*Heap mine, bool adopt) : *HeapSeg unsafe {
    let g = heapGlobals();
    heapLock(g);
    var h = g[0].all;
    heapUnlock(g);
    var got = mem.null<HeapSeg>();
    while !mem.isNull(h) {
        if h != mine && core.atomicCas(mem.addr(h[0].state), HEAP_IDLE, HEAP_HELD) {
            if !heapCollect(h, int.max, true) { h[0].pending = 0; }
            if adopt && mem.isNull(got) {
                var s = h[0].segs;
                while !mem.isNull(s) {
                    if core.atomicLoad(mem.addr(s[0].used)) == 1 {
                        heapSegMove(h, mine, s);
                        got = s;
                        break;
                    }
                    s = s[0].next;
                }
            }
            heapDecommit(h, nowNanos(), true, 1);
            core.atomicStore(mem.addr(h[0].state), HEAP_IDLE);
        }
        h = h[0].nextAll;
    }
    got
}

// heapSegMove moves seg, empty, from the heap from (held) to to (the
// calling thread's). Nothing else reads seg's heap: no block in it is live
// for a thread to free.
priv fn heapSegMove(*Heap from, *Heap to, *HeapSeg seg) unsafe {
    if !mem.isNull(seg[0].prev) { seg[0].prev[0].next = seg[0].next; } else { from[0].segs = seg[0].next; }
    if !mem.isNull(seg[0].next) { seg[0].next[0].prev = seg[0].prev; }
    let d = heapBitCount(core.atomicLoad(mem.addr(seg[0].dirty)));
    if d != 0 {
        core.atomicAdd(mem.addr(from[0].dirty), 0 - d);
        core.atomicAdd(mem.addr(to[0].dirty), d);
    }
    seg[0].aged = 0;
    seg[0].heap = to;
    seg[0].prev = mem.null<HeapSeg>();
    seg[0].next = to[0].segs;
    if !mem.isNull(to[0].segs) { to[0].segs[0].prev = seg; }
    to[0].segs = seg;
}

// ---------------------------------------------------------------- trimming

// heapTrim trims the calling thread's heap unless it was trimmed less than
// HEAP_TRIM_NS / 2 ago, and the huge block cache; true when it did. A
// thread that has waited for work since idleSince (0: it has not), for a
// whole HEAP_TRIM_NS, drains its heap: its pages are not hot any more, so
// none stay committed for reuse. The scheduler's workers call it while
// they look for work (findWork).
fn heapTrim(int idleSince) : bool unsafe {
    let h = heapPeek();
    if mem.isNull(h) { return false; }
    let now = nowNanos();
    if now - h[0].trimAt < HEAP_TRIM_NS / 2 { return false; }
    heapTrimHeap(h, now, idleSince != 0 && now - idleSince >= HEAP_TRIM_NS, false);
    heapHugeTrim(now);
    true
}

// heapIdleLook is how long the calling thread may wait for work before it
// should trim its heap again (heapTrim): HEAP_TRIM_NS while the heap keeps
// pages for reuse or an empty current page (so a wait that lasts drains
// them), else HEAP_IDLE_TRIM_NS (blocks other threads free into its pages
// wait for a trim); 0 when it has no heap, so no reason to look.
fn heapIdleLook() : int unsafe {
    let h = heapPeek();
    if mem.isNull(h) { return 0; }
    if h[0].pending != 0 || core.atomicLoad(mem.addr(h[0].dirty)) > 0 { return HEAP_TRIM_NS; }
    HEAP_IDLE_TRIM_NS
}

// heapTrimGen counts HEAP_TRIM_NS periods while the scheduler's monitor
// runs (heapMonitor): a busy worker trims its heap when it changes.
fn heapTrimGen() : int unsafe { core.atomicLoad(mem.addr(heapGlobals()[0].gen)) }

// heapMonitor runs on the scheduler's monitor thread each time it looks
// around. Every HEAP_TRIM_NS it counts a period (heapTrimGen), trims the
// huge block cache, and drains the idle heaps (heapIdle: threads waiting
// on a condition or a task, pool workers between jobs, the pool's heaps
// of threads that ended) that have stayed idle since its last look, a
// whole period: when they keep pages for reuse, and every
// HEAP_IDLE_TRIM_NS regardless, for the blocks other threads free into
// them. It holds each meanwhile.
fn heapMonitor(int now) unsafe {
    let g = heapGlobals();
    if now - g[0].genAt < HEAP_TRIM_NS { return; }
    g[0].genAt = now;
    core.atomicAdd(mem.addr(g[0].gen), 1);
    heapHugeTrim(now);
    heapLock(g);
    var h = g[0].all;
    heapUnlock(g);
    while !mem.isNull(h) {
        let seq = core.atomicLoad(mem.addr(h[0].idleSeq));
        if core.atomicLoad(mem.addr(h[0].state)) != HEAP_IDLE || seq != h[0].monSeq {
            // busy, or idle only since the last look: a thread that waits
            // and wakes often keeps its pages
            h[0].monSeq = seq;
        } else if core.atomicLoad(mem.addr(h[0].dirty)) > 0 || now - core.atomicLoad(mem.addr(h[0].trimAt)) >= HEAP_IDLE_TRIM_NS {
            if core.atomicCas(mem.addr(h[0].state), HEAP_IDLE, HEAP_HELD) {
                heapTrimHeap(h, now, true, false);
                core.atomicStore(mem.addr(h[0].state), HEAP_IDLE);
            }
        }
        h = h[0].nextAll;
    }
}

// heapTrimHeap takes back the blocks other threads freed into h's pages,
// gives back the pages whose blocks have all come back, and decommits the
// dirty pages that were free at the last decommit (if that was at least
// HEAP_TRIM_NS ago). Drain (h's thread has waited a whole HEAP_TRIM_NS):
// every dirty page and empty current page goes back now. Final (its thread
// ended): every page and segment it can. On h's thread, or one holding h.
priv fn heapTrimHeap(*Heap h, int now, bool drain, bool final) unsafe {
    h[0].trimAt = now;
    let pending = heapCollect(h, final ? int.max : HEAP_COLLECT, drain || final);
    if drain || final || now - h[0].decommitAt >= HEAP_TRIM_NS {
        heapDecommit(h, now, drain || final, final ? 0 : 1);
    }
    h[0].pending = pending ? 1 : 0;
}

// heapCollect moves the blocks other threads freed into h's pages onto
// their local lists and gives back the pages whose blocks have all come
// back: on each bin's full list, up to cap pages in turn (the next call
// goes on from there), and the current page of a bin h has not allocated
// from since the last call (any, when final). True when a current page
// waits for that. The pages it looks at that stay in use but are mostly
// free are shrunk (heapPageShrink). On h's thread, or one holding h.
priv fn heapCollect(*Heap h, int cap, bool final) : bool unsafe {
    var pending = false;
    var bin = 1;
    while bin < HEAP_BINS {
        let first = h[0].full[bin];
        if !mem.isNull(first) {
            var n = 1;
            var stop = first[0].next;
            while stop != first && n < cap {
                n += 1;
                stop = stop[0].next;
            }
            var pg = first;
            while n > 0 {
                let nx = pg[0].next;
                heapPageGather(pg);
                if pg[0].used == 0 { heapPageRetire(h, pg, false); } else { heapPageShrink(pg, final); }
                pg = nx;
                n -= 1;
            }
            // stopped short: stop is still on the list, and next time first
            if stop != first { h[0].full[bin] = stop; }
        }
        let cp = h[0].cur[bin];
        if !mem.isNull(cp) {
            heapPageGather(cp);
            // the free list as the last call left it: nothing allocated since
            if cp[0].used == 0 && (final || h[0].mark[bin] == cp[0].free) {
                cp[0].current = false;
                h[0].cur[bin] = mem.null<HeapPage>();
                h[0].mark[bin] = mem.null<u8>();
                heapRunFree(h, heapSegOf(cp[0].start), cp, false);
            } else {
                if cp[0].used == 0 {
                    pending = true;
                } else if final || h[0].mark[bin] == cp[0].free {
                    // a size class it has stopped allocating from: its
                    // current page is as cold as a full one
                    heapPageShrink(cp, final);
                }
                h[0].mark[bin] = cp[0].free;
            }
        }
        bin += 1;
    }
    pending
}

// heapPageGather moves the blocks other threads freed into pg onto its
// local list, where its heap's thread takes them as it would its own.
priv fn heapPageGather(*HeapPage pg) unsafe {
    let tf = mem.addr(pg[0].threadFree);
    if core.atomicLoad(tf) == 0 { return; }
    let list = core.bitcast<*u8>(core.atomicXchg(tf, 0));
    var n = 1;
    var last = list;
    loop {
        let nx = mem.cast<*u8>(last)[0];
        if mem.isNull(nx) { break; }
        last = nx;
        n += 1;
    }
    mem.cast<*u8>(last)[0] = pg[0].localFree;
    pg[0].localFree = list;
    pg[0].used -= n;
}

// ---------------------------------------------------------------- shrinking

// A page (or medium run) that a few live blocks keep in use stays
// committed in full, however much of it is free. So a trim shrinks a page
// that has been mostly free (at most 1/HEAP_SPARSE of its blocks out) at
// two trims in a row, or at one when its thread has waited (drain): it
// gives back the system pages (heapOsPage: 4 KiB, 16 KiB on Apple
// silicon) that lie wholly in free blocks and in the run's untouched
// tail, and marks them in holes. A free block's first word links it into
// a free list, so every free block that overlaps a hole is first taken off
// the lists (dropped, and counted), and nothing reads or writes a given-back
// page until it is committed again: madvise's zeroing (Linux) loses
// nothing, and Windows' MEM_DECOMMIT faults on nothing. When the page's
// free list runs dry (heapAllocSlow, heapSweep), heapPageRefill commits
// its holes again (Windows; Linux and macOS have nothing to do) and links
// the dropped blocks, before any is handed out; heapPageExtend links the
// untouched tail after that. A page retired with holes has them committed
// again (heapRunFree), or failing that its run marked given back, for the
// next heapRunAlloc to commit. Only the heap's thread
// (or one holding the heap) does any of it; blocks other threads free stay
// on threadFree, live until gathered, and a live block's pages are never
// given back. Small classes gain where their live blocks cluster; medium
// runs (blocks of 10 KiB and up, 512 KiB a run) gain the most.

// heapOsPage is the system's page size, or -1 when it is too big for
// shrinking pages to give anything back.
priv fn heapOsPage() : int unsafe {
    let g = heapGlobals();
    var p = core.atomicLoad(mem.addr(g[0].osPage));
    if p != 0 { return p; }
    p = heapOsPageSize();
    if p < 4096 || p > HEAP_PAGE_SIZE / 4 || (p & (p - 1)) != 0 { p = -1; }
    core.atomicStore(mem.addr(g[0].osPage), p);
    p
}

priv fn heapPageShrunk(*HeapPage pg) : bool unsafe { pg[0].holes[0] != 0 || pg[0].holes[1] != 0 }

priv fn heapHoleAt(*HeapPage pg, int k) : bool unsafe { ((pg[0].holes[k >> 6] >> (k & 63)) & 1) != 0 }

// heapBlockInHole reports whether block j of pg overlaps a hole (system
// pages of osp bytes).
priv fn heapBlockInHole(*HeapPage pg, int j, int osp) : bool unsafe {
    let bs = pg[0].blockSize;
    var k = (j * bs) / osp;
    let last = (j * bs + bs - 1) / osp;
    while k <= last {
        if heapHoleAt(pg, k) { return true; }
        k += 1;
    }
    false
}

// heapPageShrink is a trim's look at a page in use with its thread-free
// blocks gathered: it shrinks the page (heapPageHoles) when it has been
// mostly free since the last trim, or now when drain, and again once
// more of its blocks have come back since.
priv fn heapPageShrink(*HeapPage pg, bool drain) unsafe {
    if pg[0].used * HEAP_SPARSE > pg[0].capacity {
        pg[0].sparse = 0;
        return;
    }
    if pg[0].sparse == 2 && pg[0].used >= pg[0].shrunkUsed { return; }
    if pg[0].sparse != 1 && !drain {
        // first seen mostly free (or freer since it shrank): next trim
        pg[0].sparse = 1;
        return;
    }
    if heapOsPage() < 0 { return; }
    heapPageHoles(pg);
    pg[0].sparse = 2;
    pg[0].shrunkUsed = pg[0].used;
}

// heapPageHoles gives back the system pages of pg that hold no live block
// and no free-list link: those wholly in free blocks, the untouched tail
// and the slack after the last block. The free blocks that overlap them
// are taken off the lists (dropped); the rest go onto localFree in address
// order, and free is left empty.
priv fn heapPageHoles(*HeapPage pg) unsafe {
    let osp = heapOsPage();
    let bs = pg[0].blockSize;
    let cap = pg[0].capacity;
    let res = pg[0].reserved;
    let start = pg[0].start;
    let nos = (pg[0].pages << HEAP_PAGE_SHIFT) / osp;
    // free blocks, one bit each (capacity is at most 4096, 16-byte blocks)
    var fb = [0; 64];
    var b = pg[0].free;
    while !mem.isNull(b) {
        let j = (core.bitcast<int>(b) - core.bitcast<int>(start)) / bs;
        fb[j >> 6] = fb[j >> 6] | (1 << (j & 63));
        b = mem.cast<*u8>(b)[0];
    }
    b = pg[0].localFree;
    while !mem.isNull(b) {
        let j = (core.bitcast<int>(b) - core.bitcast<int>(start)) / bs;
        fb[j >> 6] = fb[j >> 6] | (1 << (j & 63));
        b = mem.cast<*u8>(b)[0];
    }
    if pg[0].dropped > 0 {
        // dropped before: free, and on no list
        var j = 0;
        while j < res {
            if heapBlockInHole(pg, j, osp) { fb[j >> 6] = fb[j >> 6] | (1 << (j & 63)); }
            j += 1;
        }
    }
    // the system pages every block of which is free, untouched or slack
    var [2]int whole;
    whole[0] = 0;
    whole[1] = 0;
    var k = 0;
    while k < nos {
        var j = (k * osp) / bs;
        let last = (k * osp + osp - 1) / bs;
        var free = true;
        while j <= last && j < res {
            if ((fb[j >> 6] >> (j & 63)) & 1) == 0 {
                free = false;
                break;
            }
            j += 1;
        }
        if free { whole[k >> 6] = whole[k >> 6] | (1 << (k & 63)); }
        k += 1;
    }
    let new0 = whole[0] & ~pg[0].holes[0];
    let new1 = whole[1] & ~pg[0].holes[1];
    if new0 == 0 && new1 == 0 { return; }
    pg[0].holes[0] = pg[0].holes[0] | new0;
    pg[0].holes[1] = pg[0].holes[1] | new1;
    // the lists again, without the blocks in holes (from the last block
    // down, so the list runs in address order)
    var list = mem.null<u8>();
    var dropped = 0;
    var j = res - 1;
    while j >= 0 {
        if ((fb[j >> 6] >> (j & 63)) & 1) != 0 {
            if heapBlockInHole(pg, j, osp) {
                dropped += 1;
            } else {
                let p = mem.offset(start, j * bs);
                mem.cast<*u8>(p)[0] = list;
                list = p;
            }
        }
        j -= 1;
    }
    pg[0].free = mem.null<u8>();
    pg[0].localFree = list;
    pg[0].dropped = dropped;
    // only now: no list reaches into them any more
    heapHolesOs(pg, new0, new1, osp, false);
    core.atomicAdd(mem.addr(heapGlobals()[0].segBytes), 0 - (heapBitCount(new0) + heapBitCount(new1)) * osp);
}

// heapHolesOs decommits (or, commit, commits again) the system pages of
// pg in the masks, a run of them per call; false when a commit failed.
priv fn heapHolesOs(*HeapPage pg, int m0, int m1, int osp, bool commit) : bool unsafe {
    let nos = (pg[0].pages << HEAP_PAGE_SHIFT) / osp;
    var k = 0;
    while k < nos {
        let m = k < 64 ? m0 : m1;
        if ((m >> (k & 63)) & 1) == 0 {
            k += 1;
            continue;
        }
        var e = k + 1;
        while e < nos && e != 64 && (((k < 64 ? m0 : m1) >> (e & 63)) & 1) != 0 { e += 1; }
        let p = mem.offset(pg[0].start, k * osp);
        if commit {
            if !heapOsCommit(p, (e - k) * osp) { return false; }
        } else {
            heapOsDecommit(p, (e - k) * osp);
        }
        k = e;
    }
    true
}

// heapPageRefill makes a shrunk page whole again before its blocks are
// handed out: its holes committed (Windows), and the blocks dropped for
// them linked onto free, which is empty. If the system has no memory to
// commit them, the page stays as it was.
priv fn heapPageRefill(*HeapPage pg) unsafe {
    let osp = heapOsPage();
    if !heapHolesOs(pg, pg[0].holes[0], pg[0].holes[1], osp, true) { return; }
    core.atomicAdd(mem.addr(heapGlobals()[0].segBytes), (heapBitCount(pg[0].holes[0]) + heapBitCount(pg[0].holes[1])) * osp);
    var list = pg[0].free;
    if pg[0].dropped > 0 {
        let bs = pg[0].blockSize;
        var j = pg[0].reserved - 1;
        while j >= 0 {
            // a block in a hole is free (and was on no list) by heapPageHoles
            if heapBlockInHole(pg, j, osp) {
                let p = mem.offset(pg[0].start, j * bs);
                mem.cast<*u8>(p)[0] = list;
                list = p;
            }
            j -= 1;
        }
    }
    pg[0].free = list;
    pg[0].holes[0] = 0;
    pg[0].holes[1] = 0;
    pg[0].dropped = 0;
    pg[0].sparse = 0;
}

// heapDecommit gives back to the system the dirty pages of h's segments
// that were already free and dirty at its last call (every free one when
// all), so a page freed and soon taken again stays committed, and unmaps
// its empty segments but keep of them. On h's thread, or one holding h.
priv fn heapDecommit(*Heap h, int now, bool all, int keep) unsafe {
    h[0].decommitAt = now;
    var kept = 0;
    var seg = h[0].segs;
    while !mem.isNull(seg) {
        let nx = seg[0].next;
        // dirty before used: a page another thread frees meanwhile is dirty
        // before it is free (heapRunRelease), so it is left for next time
        let d = core.atomicLoad(mem.addr(seg[0].dirty));
        let u = core.atomicLoad(mem.addr(seg[0].used));
        if u == 1 && kept >= keep {
            heapSegUnmap(h, seg);
        } else {
            if u == 1 { kept += 1; }
            // only this thread takes pages, so free ones stay free meanwhile
            let free = d & ~u;
            let stale = all ? free : free & seg[0].aged;
            if stale != 0 {
                heapPagesDecommit(seg, stale);
                heapMaskClear(mem.addr(seg[0].dirty), stale);
                // counted down as the bits go, never recounted: another
                // thread may be adding its own meanwhile (heapRunDrop)
                core.atomicAdd(mem.addr(h[0].dirty), 0 - heapBitCount(stale));
            }
            seg[0].aged = free & ~stale;
        }
        seg = nx;
    }
}

// heapPagesDecommit gives the pages of seg in mask back to the system, a
// run of them per call.
priv fn heapPagesDecommit(*HeapSeg seg, int mask) unsafe {
    var i = 1;
    while i < 64 {
        if ((mask >> i) & 1) == 0 {
            i += 1;
            continue;
        }
        var j = i + 1;
        while j < 64 && ((mask >> j) & 1) != 0 { j += 1; }
        heapOsDecommit(mem.offset(mem.cast<u8>(seg), i << HEAP_PAGE_SHIFT), (j - i) << HEAP_PAGE_SHIFT);
        i = j;
    }
    heapGone(seg, mask);
}

// heapGone marks the pages of seg in mask given back (decommitted or
// discarded), counting those that were not already out of segmentBytes.
// Any thread may: the mask changes with CAS.
priv fn heapGone(*HeapSeg seg, int mask) unsafe {
    let p = mem.addr(seg[0].decommitted);
    loop {
        let old = core.atomicLoad(p);
        if core.atomicCas(p, old, old | mask) {
            let n = heapBitCount(mask & ~old);
            if n != 0 { core.atomicAdd(mem.addr(heapGlobals()[0].segBytes), 0 - (n << HEAP_PAGE_SHIFT)); }
            return;
        }
    }
}

// heapBack marks the pages of seg in mask committed again, counting those
// that were given back into segmentBytes.
priv fn heapBack(*HeapSeg seg, int mask) unsafe {
    let p = mem.addr(seg[0].decommitted);
    loop {
        let old = core.atomicLoad(p);
        if core.atomicCas(p, old, old & ~mask) {
            let n = heapBitCount(mask & old);
            if n != 0 { core.atomicAdd(mem.addr(heapGlobals()[0].segBytes), n << HEAP_PAGE_SHIFT); }
            return;
        }
    }
}

priv fn heapBitCount(int x) : int {
    var n = 0;
    var v = x;
    while v != 0 {
        v = v & (v - 1);
        n += 1;
    }
    n
}

priv fn heapMaskSet(*int p, int m) unsafe {
    loop {
        let old = core.atomicLoad(p);
        if core.atomicCas(p, old, old | m) { return; }
    }
}

priv fn heapMaskClear(*int p, int m) unsafe {
    loop {
        let old = core.atomicLoad(p);
        if core.atomicCas(p, old, old & ~m) { return; }
    }
}

// ---------------------------------------------------------------- pages

priv fn heapAllocSlow(*Heap h, int bin) : *u8 unsafe {
    var pg = h[0].cur[bin];
    if !mem.isNull(pg) {
        heapPageCollect(pg);
        // blocks left off the list where a trim gave back their memory:
        // committed again and linked before any is handed out
        if mem.isNull(pg[0].free) && heapPageShrunk(pg) { heapPageRefill(pg); }
        // (still shrunk: the system had no memory to commit it; its untouched
        // tail may be given back too, so it serves nothing more for now)
        if mem.isNull(pg[0].free) && !heapPageShrunk(pg) { heapPageExtend(pg); }
        if !mem.isNull(pg[0].free) { return heapPageTake(pg); }
        // full: onto the full list
        pg[0].current = false;
        heapFullPush(h, bin, pg);
        h[0].cur[bin] = mem.null<HeapPage>();
    }
    pg = heapSweep(h, bin);
    if mem.isNull(pg) {
        pg = heapPageNew(h, bin);
        if mem.isNull(pg) { return mem.null<u8>(); }
    }
    pg[0].current = true;
    h[0].cur[bin] = pg;
    heapPageTake(pg)
}

priv fn heapPageTake(*HeapPage pg) : *u8 unsafe {
    let b = pg[0].free;
    pg[0].free = mem.cast<*u8>(b)[0];
    pg[0].used += 1;
    b
}

// heapPageCollect makes the blocks freed into the page, by its thread and
// by others, its free list (which is empty).
priv fn heapPageCollect(*HeapPage pg) unsafe {
    if !mem.isNull(pg[0].localFree) {
        pg[0].free = pg[0].localFree;
        pg[0].localFree = mem.null<u8>();
    }
    let tf = mem.addr(pg[0].threadFree);
    if core.atomicLoad(tf) == 0 { return; }
    let list = core.bitcast<*u8>(core.atomicXchg(tf, 0));
    // count the list and put it in front of free
    var n = 1;
    var last = list;
    loop {
        let nx = mem.cast<*u8>(last)[0];
        if mem.isNull(nx) { break; }
        last = nx;
        n += 1;
    }
    mem.cast<*u8>(last)[0] = pg[0].free;
    pg[0].free = list;
    pg[0].used -= n;
}

// heapPageExtend links up to 4 KiB of the run's untouched blocks.
priv fn heapPageExtend(*HeapPage pg) unsafe {
    let left = pg[0].capacity - pg[0].reserved;
    if left <= 0 { return; }
    let bs = pg[0].blockSize;
    var k = 4096 / bs;
    if k < 1 { k = 1; }
    if k > left { k = left; }
    let first = mem.offset(pg[0].start, pg[0].reserved * bs);
    var b = first;
    var i = 1;
    while i < k {
        let nx = mem.offset(b, bs);
        mem.cast<*u8>(b)[0] = nx;
        b = nx;
        i += 1;
    }
    mem.cast<*u8>(b)[0] = pg[0].free;
    pg[0].free = first;
    pg[0].reserved += k;
}

// heapSweep tries up to HEAP_SWEEP pages of the bin's full list, in turn,
// for blocks freed into them since they filled. It returns a page with
// free blocks taken off the list, or null.
priv fn heapSweep(*Heap h, int bin) : *HeapPage unsafe {
    var i = 0;
    while i < HEAP_SWEEP {
        let pg = h[0].full[bin];
        if mem.isNull(pg) { return pg; }
        h[0].full[bin] = pg[0].next;
        if !mem.isNull(pg[0].localFree) || core.atomicLoad(mem.addr(pg[0].threadFree)) != 0 || pg[0].dropped > 0 {
            heapPageCollect(pg);
            if mem.isNull(pg[0].free) && heapPageShrunk(pg) { heapPageRefill(pg); }
            if !mem.isNull(pg[0].free) {
                heapFullRemove(h, bin, pg);
                return pg;
            }
        }
        i += 1;
    }
    mem.null<HeapPage>()
}

priv fn heapFullPush(*Heap h, int bin, *HeapPage pg) unsafe {
    let f = h[0].full[bin];
    if mem.isNull(f) {
        pg[0].next = pg;
        pg[0].prev = pg;
        h[0].full[bin] = pg;
        return;
    }
    // before the head: last in turn
    let last = f[0].prev;
    pg[0].next = f;
    pg[0].prev = last;
    last[0].next = pg;
    f[0].prev = pg;
}

priv fn heapFullRemove(*Heap h, int bin, *HeapPage pg) unsafe {
    if pg[0].next == pg {
        h[0].full[bin] = mem.null<HeapPage>();
    } else {
        pg[0].prev[0].next = pg[0].next;
        pg[0].next[0].prev = pg[0].prev;
        if h[0].full[bin] == pg { h[0].full[bin] = pg[0].next; }
    }
    pg[0].next = mem.null<HeapPage>();
    pg[0].prev = mem.null<HeapPage>();
}

// heapPageRetire gives back a page on the full list whose blocks have all
// come back (tick: see heapRunFree).
priv fn heapPageRetire(*Heap h, *HeapPage pg, bool tick) unsafe {
    heapFullRemove(h, pg[0].bin, pg);
    heapRunFree(h, heapSegOf(pg[0].start), pg, tick);
}

priv fn heapPageNew(*Heap h, int bin) : *HeapPage unsafe {
    let bs = heapBinSize(bin);
    let np = bs <= HEAP_SMALL_MAX ? 1 : 8;
    let pg = heapRunAlloc(h, np);
    if mem.isNull(pg) { return pg; }
    pg[0].blockSize = bs;
    pg[0].capacity = (np << HEAP_PAGE_SHIFT) / bs;
    pg[0].bin = bin;
    heapPageExtend(pg);
    pg
}

// heapAllocLarge allocates a block over 64 KiB and up to 1 MiB: a run of
// pages of its own.
priv fn heapAllocLarge(*Heap h, int n) : *u8 unsafe {
    let np = (n + HEAP_PAGE_SIZE - 1) >> HEAP_PAGE_SHIFT;
    let pg = heapRunAlloc(h, np);
    if mem.isNull(pg) { return mem.null<u8>(); }
    pg[0].blockSize = np << HEAP_PAGE_SHIFT;
    pg[0].capacity = 1;
    pg[0].used = 1;
    pg[0].start
}

// heapAllocHuge allocates a block over 1 MiB, a mapping of its own: one
// from the cache when one fits (cleared if zero), else a fresh one.
priv fn heapAllocHuge(int n, bool zero) : *u8 unsafe {
    let size = (n + 2 * HEAP_PAGE_SIZE - 1) & (0 - HEAP_PAGE_SIZE);
    let cached = heapHugeTake(size);
    if !mem.isNull(cached) {
        let p = mem.offset(mem.cast<u8>(cached), HEAP_PAGE_SIZE);
        if zero { memset(p, 0, n); }
        return p;
    }
    let seg = mem.cast<HeapSeg>(heapOsMap(size, HEAP_SEG_SIZE));
    if mem.isNull(seg) { return mem.null<u8>(); }
    core.atomicAdd(mem.addr(heapGlobals()[0].hugeMapped), size);
    seg[0].huge = 1;
    seg[0].size = size;
    let pg = mem.offset(heapPages(seg), 1);
    pg[0].head = 1;
    pg[0].blockSize = size - HEAP_PAGE_SIZE;
    pg[0].start = mem.offset(mem.cast<u8>(seg), HEAP_PAGE_SIZE);
    pg[0].start
}

priv fn heapHugeLock(*HeapGlobals g) unsafe {
    while !core.atomicCas(mem.addr(g[0].hugeLock), 0, 1) { sysYield(); }
}

priv fn heapHugeUnlock(*HeapGlobals g) unsafe { core.atomicStore(mem.addr(g[0].hugeLock), 0); }

// heapHugeTake takes the smallest cached huge block mapping at least size
// bytes and at most twice that, or returns null.
priv fn heapHugeTake(int size) : *HeapSeg unsafe {
    let g = heapGlobals();
    if core.atomicLoad(mem.addr(g[0].hugeBytes)) < size - HEAP_PAGE_SIZE { return mem.null<HeapSeg>(); }
    heapHugeLock(g);
    var best = -1;
    var i = 0;
    while i < HEAP_HUGE_CACHE {
        let s = g[0].huge[i];
        if !mem.isNull(s) && s[0].size >= size && s[0].size / 2 <= size {
            if best < 0 || s[0].size < g[0].huge[best][0].size { best = i; }
        }
        i += 1;
    }
    var seg = mem.null<HeapSeg>();
    if best >= 0 {
        seg = g[0].huge[best];
        g[0].huge[best] = mem.null<HeapSeg>();
        core.atomicStore(mem.addr(g[0].hugeBytes), g[0].hugeBytes - (seg[0].size - HEAP_PAGE_SIZE));
    }
    heapHugeUnlock(g);
    seg
}

// heapHugeFree gives back a huge block: into the cache when it has room,
// in place of a smaller block if need be, else to the system.
priv fn heapHugeFree(*HeapSeg seg) unsafe {
    // sizes here are the blocks' usable bytes: the mapping less its header page
    let size = seg[0].size - HEAP_PAGE_SIZE;
    if size > HEAP_HUGE_CACHE_BYTES {
        heapHugeUnmap(seg);
        return;
    }
    let g = heapGlobals();
    let now = nowNanos();
    heapHugeLock(g);
    var slot = -1;
    var smallest = -1;
    var i = 0;
    while i < HEAP_HUGE_CACHE {
        let s = g[0].huge[i];
        if mem.isNull(s) {
            if slot < 0 { slot = i; }
        } else if smallest < 0 || s[0].size < g[0].huge[smallest][0].size {
            smallest = i;
        }
        i += 1;
    }
    var out = seg;
    if slot >= 0 && g[0].hugeBytes + size <= HEAP_HUGE_CACHE_BYTES {
        g[0].huge[slot] = seg;
        g[0].hugeAt[slot] = now;
        out = mem.null<HeapSeg>();
    } else if smallest >= 0 {
        // a newer, bigger block is likelier to be wanted again
        let old = g[0].huge[smallest];
        if old[0].size - HEAP_PAGE_SIZE < size && g[0].hugeBytes - (old[0].size - HEAP_PAGE_SIZE) + size <= HEAP_HUGE_CACHE_BYTES {
            g[0].huge[smallest] = seg;
            g[0].hugeAt[smallest] = now;
            out = old;
        }
    }
    if mem.isNull(out) || out != seg {
        let freed = mem.isNull(out) ? 0 : out[0].size - HEAP_PAGE_SIZE;
        core.atomicStore(mem.addr(g[0].hugeBytes), g[0].hugeBytes + size - freed);
    }
    heapHugeUnlock(g);
    if !mem.isNull(out) { heapHugeUnmap(out); }
}

// heapHugeUnmap gives a huge block's mapping back to the system.
priv fn heapHugeUnmap(*HeapSeg seg) unsafe {
    let size = seg[0].size;
    core.atomicAdd(mem.addr(heapGlobals()[0].hugeMapped), 0 - size);
    heapOsUnmap(mem.cast<u8>(seg), size);
}

// heapHugeTrim unmaps the cached huge blocks that no allocation has taken
// for HEAP_HUGE_KEEP_NS, so a program that stopped making them does not
// keep up to HEAP_HUGE_CACHE_BYTES resident for good.
priv fn heapHugeTrim(int now) unsafe {
    let g = heapGlobals();
    loop {
        if core.atomicLoad(mem.addr(g[0].hugeBytes)) == 0 { return; }
        heapHugeLock(g);
        var seg = mem.null<HeapSeg>();
        var i = 0;
        while i < HEAP_HUGE_CACHE {
            let s = g[0].huge[i];
            if !mem.isNull(s) && now - g[0].hugeAt[i] >= HEAP_HUGE_KEEP_NS {
                seg = s;
                g[0].huge[i] = mem.null<HeapSeg>();
                core.atomicStore(mem.addr(g[0].hugeBytes), g[0].hugeBytes - (s[0].size - HEAP_PAGE_SIZE));
                break;
            }
            i += 1;
        }
        heapHugeUnlock(g);
        if mem.isNull(seg) { return; }
        heapHugeUnmap(seg);
    }
}

// ---------------------------------------------------------------- segments

// heapRunAlloc takes np free pages in a row from one of the heap's
// segments, taking another when none has room (an idle heap's emptied
// one, else a new one: heapSegNew), and returns the run's
// descriptor (zeroed but for where the run is).
priv fn heapRunAlloc(*Heap h, int np) : *HeapPage unsafe {
    let want = (1 << np) - 1;
    var seg = h[0].segs;
    loop {
        if mem.isNull(seg) {
            seg = heapSegNew(h);
            if mem.isNull(seg) { return mem.null<HeapPage>(); }
        }
        let um = mem.addr(seg[0].used);
        var old = core.atomicLoad(um);
        var i = 1;
        while old != -1 && i + np <= 64 {
            let m = want << i;
            if (old & m) == 0 {
                if core.atomicCas(um, old, old | m) {
                    seg[0].aged = seg[0].aged & ~m;
                    let dm = core.atomicLoad(mem.addr(seg[0].dirty)) & m;
                    if dm != 0 {
                        heapMaskClear(mem.addr(seg[0].dirty), dm);
                        core.atomicAdd(mem.addr(h[0].dirty), 0 - heapBitCount(dm));
                    }
                    if (core.atomicLoad(mem.addr(seg[0].decommitted)) & m) != 0 {
                        if !heapOsCommit(mem.offset(mem.cast<u8>(seg), i << HEAP_PAGE_SHIFT), np << HEAP_PAGE_SHIFT) {
                            heapMaskClear(um, m);
                            return mem.null<HeapPage>();
                        }
                        heapBack(seg, m);
                    }
                    let ps = heapPages(seg);
                    let pg = mem.offset(ps, i);
                    var j = 0;
                    while j < np {
                        ps[i + j].head = i;
                        j += 1;
                    }
                    pg[0].free = mem.null<u8>();
                    pg[0].localFree = mem.null<u8>();
                    pg[0].threadFree = 0;
                    pg[0].used = 0;
                    pg[0].capacity = 0;
                    pg[0].reserved = 0;
                    pg[0].bin = 0;
                    pg[0].pages = np;
                    pg[0].current = false;
                    pg[0].next = mem.null<HeapPage>();
                    pg[0].prev = mem.null<HeapPage>();
                    pg[0].start = mem.offset(mem.cast<u8>(seg), i << HEAP_PAGE_SHIFT);
                    pg[0].holes[0] = 0;
                    pg[0].holes[1] = 0;
                    pg[0].dropped = 0;
                    pg[0].sparse = 0;
                    pg[0].shrunkUsed = 0;
                    return pg;
                }
                // another thread gave pages back meanwhile: look again
                old = core.atomicLoad(um);
                continue;
            }
            i += 1;
        }
        seg = seg[0].next;
    }
}

// heapDirtyCap is how many dirty pages a busy heap may keep:
// HEAP_DIRTY_BUDGET split among the heaps whose threads run now, at most
// HEAP_DIRTY_MAX and at least HEAP_DIRTY_MIN. A thread that runs alone
// (a program's main thread between parallel fors) keeps HEAP_DIRTY_MAX;
// eight at work keep HEAP_DIRTY_MIN each, not eight times
// HEAP_DIRTY_MAX. Read where a run is freed; freeing a block does not read it.
priv fn heapDirtyCap() : int unsafe {
    let a = core.atomicLoad(mem.addr(heapGlobals()[0].active));
    if a <= 1 { return HEAP_DIRTY_MAX; }
    let c = HEAP_DIRTY_BUDGET / a;
    if c > HEAP_DIRTY_MAX { return HEAP_DIRTY_MAX; }
    c < HEAP_DIRTY_MIN ? HEAP_DIRTY_MIN : c
}

// heapRunFree gives back a run of h's, on h's thread or one holding h:
// its pages stay committed, dirty, for the heap to take again until a
// decommit finds them still free (or a drain), unless h has its share of
// dirty pages (heapDirtyCap) already. With tick (a block freed, not a
// trim), every HEAP_TRIM_RELEASES runs it looks whether a trim (or only a
// decommit) is due, so a thread that is never trimmed otherwise, such as a
// program's main thread, still takes back the blocks others freed into its
// pages, shrinks its mostly free pages and gives back pages it stopped
// using.
priv fn heapRunFree(*Heap h, *HeapSeg seg, *HeapPage pg, bool tick) unsafe {
    let np = pg[0].pages;
    // parts given back while in use (heapPageShrink): committed again now
    // (Windows; counted back in either way), so the run is whole as a
    // dirty one; failing that, marked given back in full, for heapRunAlloc
    // to commit when it next takes it
    if heapPageShrunk(pg) {
        let osp = heapOsPage();
        let holes = (heapBitCount(pg[0].holes[0]) + heapBitCount(pg[0].holes[1])) * osp;
        let whole = heapHolesOs(pg, pg[0].holes[0], pg[0].holes[1], osp, true);
        core.atomicAdd(mem.addr(heapGlobals()[0].segBytes), holes);
        if !whole { heapGone(seg, ((1 << np) - 1) << pg[0].head); }
        pg[0].holes[0] = 0;
        pg[0].holes[1] = 0;
        pg[0].dropped = 0;
    }
    if core.atomicLoad(mem.addr(h[0].dirty)) < heapDirtyCap() {
        core.atomicAdd(mem.addr(h[0].dirty), np);
        heapRunRelease(seg, pg, true);
    } else {
        heapPagesDecommit(seg, ((1 << np) - 1) << pg[0].head);
        heapRunRelease(seg, pg, false);
    }
    heapSegCheck(seg);
    if !tick { return; }
    h[0].releases += 1;
    if h[0].releases < HEAP_TRIM_RELEASES { return; }
    h[0].releases = 0;
    let now = nowNanos();
    if now - h[0].trimAt >= HEAP_TRIM_NS {
        heapTrimHeap(h, now, false, false);
    } else if now - h[0].decommitAt >= HEAP_TRIM_NS {
        heapDecommit(h, now, false, 1);
    }
}

// heapRunDrop gives back a large block's run from a thread other than its
// heap's: dirty, as heapRunFree does, while that heap's thread runs and
// has fewer dirty pages than its share (heapDirtyCap); else discarded at once, as
// a heap whose thread waits or ended (idle or held) keeps none.
priv fn heapRunDrop(*HeapSeg seg, *HeapPage pg) unsafe {
    let h = seg[0].heap;
    let np = pg[0].pages;
    if core.atomicLoad(mem.addr(h[0].state)) == HEAP_ACTIVE && core.atomicLoad(mem.addr(h[0].dirty)) < heapDirtyCap() {
        core.atomicAdd(mem.addr(h[0].dirty), np);
        heapRunRelease(seg, pg, true);
        return;
    }
    // while the pages are still taken: once the mask lets them go, the
    // owning thread may reuse them
    heapOsDiscard(mem.offset(mem.cast<u8>(seg), pg[0].head << HEAP_PAGE_SHIFT), np << HEAP_PAGE_SHIFT);
    heapGone(seg, ((1 << np) - 1) << pg[0].head);
    heapRunRelease(seg, pg, false);
}

// heapRunRelease gives a run's pages back to its segment, marking them
// dirty if asked. Any thread may do it (the segment's masks change with
// CAS); only the owning thread (or one holding its heap) takes pages,
// decommits them or unmaps the segment.
priv fn heapRunRelease(*HeapSeg seg, *HeapPage pg, bool dirty) unsafe {
    let i = pg[0].head;
    let np = pg[0].pages;
    pg[0].blockSize = 0;
    let m = ((1 << np) - 1) << i;
    // dirty first: once used lets the pages go, the owner may decommit
    // them, or unmap the segment, and this thread must not touch it
    if dirty { heapMaskSet(mem.addr(seg[0].dirty), m); }
    heapMaskClear(mem.addr(seg[0].used), m);
}

priv fn heapSegNew(*Heap h) : *HeapSeg unsafe {
    let got = heapReclaimIdle(h, true);
    if !mem.isNull(got) { return got; }
    let seg = mem.cast<HeapSeg>(heapOsMap(HEAP_SEG_SIZE, HEAP_SEG_SIZE));
    if mem.isNull(seg) { return seg; }
    // no huge pages here: see heapOsNoHuge
    heapOsNoHuge(mem.cast<u8>(seg), HEAP_SEG_SIZE);
    core.atomicAdd(mem.addr(heapGlobals()[0].segBytes), HEAP_SEG_SIZE);
    seg[0].size = HEAP_SEG_SIZE;
    seg[0].heap = h;
    seg[0].used = 1;
    seg[0].next = h[0].segs;
    if !mem.isNull(h[0].segs) { h[0].segs[0].prev = seg; }
    h[0].segs = seg;
    seg
}

// heapSegCheck runs on the owning thread when a segment may have become
// empty: the heap keeps one empty segment and unmaps the others.
priv fn heapSegCheck(*HeapSeg seg) unsafe {
    if core.atomicLoad(mem.addr(seg[0].used)) != 1 { return; }
    let h = seg[0].heap;
    var s = h[0].segs;
    while !mem.isNull(s) {
        if s != seg && core.atomicLoad(mem.addr(s[0].used)) == 1 {
            // another empty one: unmap this
            heapSegUnmap(h, seg);
            return;
        }
        s = s[0].next;
    }
}

// heapSegUnmap takes an empty segment off h's list and unmaps it, with
// its dirty pages.
priv fn heapSegUnmap(*Heap h, *HeapSeg seg) unsafe {
    let d = core.atomicLoad(mem.addr(seg[0].dirty));
    if d != 0 { core.atomicAdd(mem.addr(h[0].dirty), 0 - heapBitCount(d)); }
    if !mem.isNull(seg[0].prev) { seg[0].prev[0].next = seg[0].next; } else { h[0].segs = seg[0].next; }
    if !mem.isNull(seg[0].next) { seg[0].next[0].prev = seg[0].prev; }
    // what of it was still counted: no page in use, so no shrunk page's holes
    let gone = heapBitCount(core.atomicLoad(mem.addr(seg[0].decommitted))) << HEAP_PAGE_SHIFT;
    core.atomicAdd(mem.addr(heapGlobals()[0].segBytes), 0 - (HEAP_SEG_SIZE - gone));
    heapOsUnmap(mem.cast<u8>(seg), HEAP_SEG_SIZE);
}
