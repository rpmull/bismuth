// BismuthAllocator called directly: every block is filled with a pattern
// of its owner and checked before it is freed, so overlapping blocks show
// up; sizes cover every class, large runs and huge mappings; blocks move
// between threads to be freed there; realloc keeps contents; allocZeroed
// clears recycled memory; and short-lived threads hand their heaps on.

const WORKERS = 4;
const ROUNDS = 30000;

struct Rng {
    u64 s;

    fn next(ref self) : int {
        self.s ^= self.s >> 12;
        self.s ^= self.s << 25;
        self.s ^= self.s >> 27;
        int((self.s * 0x2545f4914f6cdd1d) >> 33)
    }
}

struct Block {
    int p;
    int n;
    int tag;
}

fn size(ref Rng r) : int {
    let k = ref r.next() % 1000;
    if k < 600 { return ref r.next() % 129; }
    if k < 900 { return 129 + ref r.next() % 8064; }
    if k < 990 { return 8193 + ref r.next() % 57343; }
    if k < 998 { return 65537 + ref r.next() % 983039; }
    1048577 + ref r.next() % 3145728
}

fn fill(*u8 p, int n, int tag) unsafe {
    var i = 0;
    while i < n {
        p[i] = u8.wrap(tag + i);
        i += 1 + i / 64;
    }
}

// check reports whether the block still holds its pattern.
fn check(*u8 p, int n, int tag) : bool unsafe {
    var i = 0;
    while i < n {
        if p[i] != u8.wrap(tag + i) { return false; }
        i += 1 + i / 64;
    }
    true
}

fn make(ref Rng r, int tag, ref int bad) : Block unsafe {
    let n = size(ref r);
    let p = BismuthAllocator.alloc(n);
    if mem.isNull(p) || (core.bitcast<int>(p) & 15) != 0 || BismuthAllocator.usableSize(p) < n { bad += 1; }
    fill(p, n, tag);
    Block { p: core.bitcast<int>(p), n: n, tag: tag }
}

fn drop(view Block b, ref int bad) unsafe {
    let p = core.bitcast<*u8>(b.p);
    if !check(p, b.n, b.tag) { bad += 1; }
    BismuthAllocator.free(p);
}

fn worker(int id, Chan<List<Block>> inbox, Chan<List<Block>> outbox) : int {
    var r = Rng { s: u64(id + 7) * 0x9e3779b97f4a7c15 };
    var bad = 0;
    unsafe {
        var live = List<Block>();
        var batch = List<Block>();
        for round in 0..ROUNDS {
            let b = make(ref r, id * 1000003 + round, ref bad);
            let k = ref r.next() % 8;
            if k == 0 {
                ref batch.push(b);
                if batch.len == 32 {
                    outbox.send(batch);
                    batch = List<Block>();
                }
            } else if k == 1 {
                // grow or shrink, keeping the common prefix
                let n2 = size(ref r);
                let p2 = BismuthAllocator.realloc(core.bitcast<*u8>(b.p), n2);
                let keep = n2 < b.n ? n2 : b.n;
                if !check(p2, keep, b.tag) { bad += 1; }
                fill(p2, n2, b.tag);
                ref live.push(Block { p: core.bitcast<int>(p2), n: n2, tag: b.tag });
            } else if k == 2 {
                drop(b, ref bad);
                let z = BismuthAllocator.allocZeroed(b.n);
                var i = 0;
                while i < b.n {
                    if z[i] != 0 { bad += 1; }
                    i += 1;
                }
                BismuthAllocator.free(z);
            } else if live.len < 2000 {
                ref live.push(b);
            } else {
                let at = ref r.next() % live.len;
                drop(live[at], ref bad);
                live[at] = b;
            }
            if round % 50 == 0 {
                loop {
                    let got = inbox.tryRecv();
                    if got == null { break; }
                    for x in got { drop(x, ref bad); }
                }
            }
        }
        outbox.close();
        for got in inbox {
            for x in got { drop(x, ref bad); }
        }
        for x in live { drop(x, ref bad); }
        for x in batch { drop(x, ref bad); }
    }
    bad
}

// shortLived allocates, frees some and ends, leaving the rest to main.
fn shortLived(int seed) : List<Block> {
    var r = Rng { s: u64(seed) * 0x9e3779b97f4a7c15 + 1 };
    var bad = 0;
    var out = List<Block>();
    unsafe {
        for i in 0..300 {
            let b = make(ref r, seed + i, ref bad);
            if i % 3 == 0 { drop(b, ref bad); } else { ref out.push(b); }
        }
    }
    if bad > 0 { ref out.clear(); }
    out
}

fn main() {
    var chans = List<Chan<List<Block>>>();
    for i in 0..WORKERS { ref chans.push(Chan<List<Block>>(ROUNDS / 32 + 1)); }
    var tasks = List<Task<int>>();
    for i in 0..WORKERS { ref tasks.push(spawn worker(i, chans[i], chans[(i + 1) % WORKERS])); }
    var bad = 0;
    for t in tasks { bad += await t; }
    print("{WORKERS} threads, {ROUNDS} rounds each: {bad} bad blocks");

    var kept = 0;
    for i in 0..40 {
        let t = spawn shortLived(i * 977);
        let got = await t;
        kept += got.len;
        unsafe {
            for x in got { drop(x, ref bad); }
        }
    }
    print("40 short-lived threads: {kept} blocks freed by main, {bad} bad blocks");

    unsafe {
        var p = BismuthAllocator.alloc(0);
        BismuthAllocator.free(p);
        BismuthAllocator.free(mem.null<u8>());
        p = BismuthAllocator.realloc(mem.null<u8>(), 10);
        p[9] = 42;
        p = BismuthAllocator.realloc(p, 3000000);
        p = BismuthAllocator.realloc(p, 20);
        print("realloc: {p[9]}, {BismuthAllocator.usableSize(p)} bytes");
        BismuthAllocator.free(p);
    }
}
