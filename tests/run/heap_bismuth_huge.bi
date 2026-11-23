// BismuthAllocator's cache of freed huge blocks (over 1 MiB): a freed
// block is reused by the next allocation it fits, from any thread, with
// its contents gone where allocZeroed asks; one under half its size or
// bigger than it is not; and the cache keeps at most 64 MiB of blocks.

const MB = 1048576;

fn fill(*u8 p, int n, int tag) unsafe {
    var i = 0;
    while i < n {
        p[i] = u8.wrap(tag + i / 4096);
        i += 4096;
    }
    p[n - 1] = u8.wrap(tag);
}

fn zeroed(*u8 p, int n) : bool unsafe {
    var i = 0;
    while i < n {
        if p[i] != 0 { return false; }
        i += 1;
    }
    true
}

fn addr(*u8 p) : int { core.bitcast<int>(p) }

// onThread allocates a huge block on its own thread and hands it back.
fn onThread(int n) : int {
    unsafe {
        let p = BismuthAllocator.alloc(n);
        fill(p, n, 7);
        addr(p)
    }
}

fn main() {
    unsafe {
        let n = 16 * MB;
        // ten 16 MiB blocks freed: the cache keeps four (64 MiB). A block
        // from the cache still holds what was written to it, a fresh
        // mapping is zero (its address may be an unmapped one's)
        var List<int> ps = [];
        for i in 0..10 {
            let x = BismuthAllocator.alloc(n);
            fill(x, n, 1);
            ref ps.push(addr(x));
        }
        for x in ps { BismuthAllocator.free(core.bitcast<*u8>(x)); }
        var reused = 0;
        var List<int> again = [];
        for i in 0..10 {
            let x = BismuthAllocator.alloc(n);
            if x[4096] == 2 { reused += 1; }
            fill(x, n, 1);
            ref again.push(addr(x));
        }
        for x in again { BismuthAllocator.free(core.bitcast<*u8>(x)); }
        print("16 MiB blocks reused after ten were freed: {reused}");
        // empty the cache for what follows
        var List<int> held = [];
        for i in 0..4 { ref held.push(addr(BismuthAllocator.alloc(n))); }
        let a = BismuthAllocator.alloc(n);
        fill(a, n, 1);
        print("usable {BismuthAllocator.usableSize(a) >= n}");
        BismuthAllocator.free(a);
        let b = BismuthAllocator.alloc(n);
        print("same size reused: {addr(b) == addr(a)}");
        fill(b, n, 2);
        BismuthAllocator.free(b);
        let z = BismuthAllocator.allocZeroed(n - 12345);
        print("allocZeroed reused: {addr(z) == addr(a)}, zero: {zeroed(z, n - 12345)}");
        BismuthAllocator.free(z);
        // a block more than twice the size asked for is kept for later
        let small = BismuthAllocator.alloc(3 * MB);
        print("3 MiB from a 16 MiB block: {addr(small) == addr(a)}");
        let c = BismuthAllocator.alloc(12 * MB);
        print("12 MiB from a 16 MiB block: {addr(c) == addr(a)}");
        BismuthAllocator.free(c);
        BismuthAllocator.free(small);
        let big = BismuthAllocator.alloc(20 * MB);
        print("20 MiB from a 16 MiB block: {addr(big) == addr(a)}");
        BismuthAllocator.free(big);
        // across threads: allocated on one, freed on main, reused there
        // with what the other thread wrote
        let t = spawn onThread(5 * MB);
        let p = core.bitcast<*u8>(await t);
        BismuthAllocator.free(p);
        let q = BismuthAllocator.alloc(5 * MB);
        print("another thread's block reused: {addr(q) == addr(p) && q[4096] == u8.wrap(8)}");
        BismuthAllocator.free(q);
        for x in held { BismuthAllocator.free(core.bitcast<*u8>(x)); }
    }
}
