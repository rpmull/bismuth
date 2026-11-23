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
// sleeps between jobs while the main thread frees what it made. So a
// thread that is about to wait marks its heap idle (heapIdle; the job
// pool's workers do), and a thread that needs a new segment first gives
// back the pages of the idle heaps' full lists whose blocks have all
// come back (heapReclaimIdle), holding each such heap meanwhile; the
// owner takes its heap back (heapBusy) before it allocates again.
//
// Blocks are 16-byte aligned. A thread's heap is found through a
// thread-local slot (pthread keys, Windows fiber-local storage); when the
// thread ends, its heap with all its pages goes to a pool, and the next
// new thread takes it over, so no memory is stranded in dead threads.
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
}

// HeapSeg is a segment's header, followed by its 64 page descriptors.
struct HeapSeg {
    int huge;          // 1: one block, mapped for itself
    int size;          // bytes mapped
    *Heap heap;        // the heap that allocates from it (null when huge)
    int used;          // pages in use, bit i for page i (bit 0 is this header)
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
}

struct HeapGlobals {
    int lock;          // spin lock for creating the slot and the pool
    int ready;         // the thread-local slot exists
    int key;           // the slot
    *Heap pool;
    *Heap all;         // every heap made (linked by nextAll; never shrinks)
    int hugeLock;      // spin lock for the huge block cache
    int hugeBytes;     // bytes in the cached huge blocks (their usable sizes)
    [8]*HeapSeg huge;  // the cache (HEAP_HUGE_CACHE slots; null when empty)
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
        if seg[0].heap == heapPeek() {
            if pg[0].bin == 0 {
                heapRunRelease(seg, pg);
                heapSegCheck(seg);
                return;
            }
            mem.cast<*u8>(p)[0] = pg[0].localFree;
            pg[0].localFree = p;
            pg[0].used -= 1;
            if pg[0].used == 0 && !pg[0].current { heapPageRetire(seg[0].heap, pg); }
            return;
        }
        if pg[0].bin == 0 {
            heapRunRelease(seg, pg);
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
    heapUnlock(g);
    if mem.isNull(n) {
        n = mem.cast<Heap>(heapOsMap(HEAP_PAGE_SIZE, HEAP_PAGE_SIZE));
        if mem.isNull(n) { return n; }
        heapLock(g);
        n[0].nextAll = g[0].all;
        g[0].all = n;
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
        if core.atomicCas(st, HEAP_IDLE, HEAP_ACTIVE) { return; }
        sysYield();
    }
}

// heapIdle tells the allocator that the calling thread will wait and not
// allocate or free until heapBusy: meanwhile other threads may give back
// the pages its heap holds whose blocks have all been freed.
fn heapIdle() unsafe {
    let h = heapPeek();
    if mem.isNull(h) { return; }
    core.atomicStore(mem.addr(h[0].state), HEAP_IDLE);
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

// bicHeapThreadExit runs when a thread with a heap ends: the heap goes to
// the pool for the next thread. While a process exits, Windows runs it
// for the last thread after killing the others, perhaps one holding the
// lock: then the heap is left as it is rather than waited for.
export c fn bicHeapThreadExit(*u8 p) unsafe {
    if mem.isNull(p) { return; }
    let h = mem.cast<Heap>(p);
    let g = heapGlobals();
    var tries = 0;
    while !core.atomicCas(mem.addr(g[0].lock), 0, 1) {
        tries += 1;
        if tries > 10000 { return; }
        sysYield();
    }
    h[0].nextFree = g[0].pool;
    g[0].pool = h;
    core.atomicStore(mem.addr(h[0].state), HEAP_IDLE);
    heapUnlock(g);
}

// heapReclaimIdle gives back the free pages of every idle heap but mine.
priv fn heapReclaimIdle(*Heap mine) unsafe {
    let g = heapGlobals();
    heapLock(g);
    var h = g[0].all;
    heapUnlock(g);
    while !mem.isNull(h) {
        if h != mine && core.atomicCas(mem.addr(h[0].state), HEAP_IDLE, HEAP_HELD) {
            heapReclaim(h);
            core.atomicStore(mem.addr(h[0].state), HEAP_IDLE);
        }
        h = h[0].nextAll;
    }
}

// heapReclaim gives back the pages on h's full lists whose blocks have all
// been freed by other threads; the calling thread holds h. (A page its
// own thread emptied went back at once.)
priv fn heapReclaim(*Heap h) unsafe {
    var bin = 1;
    while bin < HEAP_BINS {
        let first = h[0].full[bin];
        if !mem.isNull(first) {
            var k = 1;
            var q = first[0].next;
            while q != first {
                k += 1;
                q = q[0].next;
            }
            var pg = first;
            while k > 0 {
                let nx = pg[0].next;
                let tf = mem.addr(pg[0].threadFree);
                if core.atomicLoad(tf) != 0 {
                    let list = core.bitcast<*u8>(core.atomicXchg(tf, 0));
                    var n = 1;
                    var last = list;
                    loop {
                        let b = mem.cast<*u8>(last)[0];
                        if mem.isNull(b) { break; }
                        last = b;
                        n += 1;
                    }
                    if n == pg[0].used {
                        pg[0].used = 0;
                        heapPageRetire(h, pg);
                    } else {
                        // some blocks are still out: the list goes back
                        loop {
                            let old = core.atomicLoad(tf);
                            mem.cast<int>(last)[0] = old;
                            if core.atomicCas(tf, old, core.bitcast<int>(list)) { break; }
                        }
                    }
                }
                pg = nx;
                k -= 1;
            }
        }
        bin += 1;
    }
}

// ---------------------------------------------------------------- pages

priv fn heapAllocSlow(*Heap h, int bin) : *u8 unsafe {
    var pg = h[0].cur[bin];
    if !mem.isNull(pg) {
        heapPageCollect(pg);
        if mem.isNull(pg[0].free) { heapPageExtend(pg); }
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
        if !mem.isNull(pg[0].localFree) || core.atomicLoad(mem.addr(pg[0].threadFree)) != 0 {
            heapPageCollect(pg);
            heapFullRemove(h, bin, pg);
            return pg;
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
// come back.
priv fn heapPageRetire(*Heap h, *HeapPage pg) unsafe {
    heapFullRemove(h, pg[0].bin, pg);
    let seg = heapSegOf(pg[0].start);
    heapRunRelease(seg, pg);
    heapSegCheck(seg);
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
        heapOsUnmap(mem.cast<u8>(seg), seg[0].size);
        return;
    }
    let g = heapGlobals();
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
        out = mem.null<HeapSeg>();
    } else if smallest >= 0 {
        // a newer, bigger block is likelier to be wanted again
        let old = g[0].huge[smallest];
        if old[0].size - HEAP_PAGE_SIZE < size && g[0].hugeBytes - (old[0].size - HEAP_PAGE_SIZE) + size <= HEAP_HUGE_CACHE_BYTES {
            g[0].huge[smallest] = seg;
            out = old;
        }
    }
    if mem.isNull(out) || out != seg {
        let freed = mem.isNull(out) ? 0 : out[0].size - HEAP_PAGE_SIZE;
        core.atomicStore(mem.addr(g[0].hugeBytes), g[0].hugeBytes + size - freed);
    }
    heapHugeUnlock(g);
    if !mem.isNull(out) { heapOsUnmap(mem.cast<u8>(out), out[0].size); }
}

// ---------------------------------------------------------------- segments

// heapRunAlloc takes np free pages in a row from one of the heap's
// segments, mapping a new one when none has room, and returns the run's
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

// heapRunRelease gives a run's pages back to its segment. Any thread may
// do it (the segment's mask changes with CAS); only the owning thread
// takes pages.
priv fn heapRunRelease(*HeapSeg seg, *HeapPage pg) unsafe {
    let i = pg[0].head;
    let np = pg[0].pages;
    pg[0].blockSize = 0;
    // while the pages are still taken: once the mask lets them go, the
    // owning thread may reuse them
    heapOsDiscard(mem.offset(mem.cast<u8>(seg), i << HEAP_PAGE_SHIFT), np << HEAP_PAGE_SHIFT);
    let m = ((1 << np) - 1) << i;
    let um = mem.addr(seg[0].used);
    loop {
        let old = core.atomicLoad(um);
        if core.atomicCas(um, old, old & ~m) { return; }
    }
}

priv fn heapSegNew(*Heap h) : *HeapSeg unsafe {
    heapReclaimIdle(h);
    let seg = mem.cast<HeapSeg>(heapOsMap(HEAP_SEG_SIZE, HEAP_SEG_SIZE));
    if mem.isNull(seg) { return seg; }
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
            if !mem.isNull(seg[0].prev) { seg[0].prev[0].next = seg[0].next; } else { h[0].segs = seg[0].next; }
            if !mem.isNull(seg[0].next) { seg[0].next[0].prev = seg[0].prev; }
            heapOsUnmap(mem.cast<u8>(seg), HEAP_SEG_SIZE);
            return;
        }
        s = s[0].next;
    }
}
