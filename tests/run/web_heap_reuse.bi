// Memory given back to the system and mapped again reads as zeros, also on
// the web, whose memory never shrinks: the heap counts on it for a new
// segment's header. A segment made where a huge block was took that block's
// header for its own, and freeing any small block in it gave the whole
// segment away while the others were in use.

const MB = 1048576;
const BLOCKS = 40000;
const SIZE = 256;

fn main() {
    unsafe {
        // the blocks' addresses, outside the segments under test
        let ps = mem.cast<int>(BismuthAllocator.alloc(2 * MB));

        // over 64 MiB: too big for the heap's cache, so unmapped when freed.
        // (Not written to: its header alone is what the segment must not see)
        let n = 72 * MB;
        let big = BismuthAllocator.alloc(n);
        let at = core.bitcast<int>(big);
        BismuthAllocator.free(big);

        // enough small blocks for several segments; gone is one in the
        // segment where the huge block began
        var gone = BLOCKS / 2;
        for i in 0..BLOCKS {
            let p = BismuthAllocator.alloc(SIZE);
            memset(p, i32(i % 251), SIZE);
            ps[i] = core.bitcast<int>(p);
            if ps[i] / (4 * MB) == at / (4 * MB) { gone = i; }
        }
        // it is freed, and a block that would fit in its segment written
        // all over
        BismuthAllocator.free(core.bitcast<*u8>(ps[gone]));
        memset(BismuthAllocator.alloc(3 * MB), 0xFF, 3 * MB);
        var bad = 0;
        for i in 0..BLOCKS {
            if i == gone { continue; }
            let p = core.bitcast<*u8>(ps[i]);
            var same = true;
            for k in 0..SIZE { if int(p[k]) != i % 251 { same = false; } }
            if !same { bad += 1; }
        }
        print("blocks that lost their contents: {bad}");

        // a fresh huge block is zero without being cleared
        let a = BismuthAllocator.alloc(n);
        memset(a, 0x5A, n);
        BismuthAllocator.free(a);
        let b = BismuthAllocator.allocZeroed(n);
        var set = 0;
        for i in 0..n { if b[i] != 0 { set += 1; } }
        print("bytes set in a zeroed block: {set}");
        BismuthAllocator.free(b);
    }
}
