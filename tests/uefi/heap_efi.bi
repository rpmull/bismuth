// heap_efi: how much memory the UEFI heap takes for what a program asks
// (#902): a block of 2^k bytes takes 2^k and its header, and regions that
// follow each other are one, so a program that takes and frees blocks of 2
// to 8 MiB keeps a level heap. Prints "heap footprint ok" and passes.
import std.uefi;
import testio;

const POOL = 268435456;

// growHook gives the heap the next bytes of one pool: each region starts where
// the one before it ends, as OSMX's hook does.
export c fn growHook(int n) : *u8 unsafe {
    let c = mem.cast<int>(core.static<[3]int>("heaptest"));
    if n < 0 || c[1] + n > POOL { return mem.null<u8>(); }
    let p = core.bitcast<*u8>(c[0] + c[1]);
    c[1] += n;
    c[2] += 1;
    p
}

fn taken() : int unsafe { mem.cast<int>(core.static<[3]int>("heaptest"))[1] }

fn main() {
    unsafe {
        testio.begin();
        let c = mem.cast<int>(core.static<[3]int>("heaptest"));
        c[0] = core.bitcast<int>(mem.alloc<u8>(POOL));
        assert(c[0] != 0, "no pool");
        uefi.setHeapGrowHook(core.fnAddr(growHook));
        // use up what the first region has left
        while taken() == 0 { let _ = mem.alloc<u8>(1000); }

        // pages: 4096 bytes each and little more
        let before = taken();
        for i in 0..8192 {
            let p = mem.alloc<u8>(4096);
            p[0] = 1;
            p[4095] = 2;
        }
        let pages = taken() - before;
        print("8192 pages of 4096 bytes took {pages} bytes");
        assert(pages < 8192 * 4096 * 5 / 4, "a page takes more than a page");

        // every size of a class's edges keeps its bytes, and realloc in place
        for k in 5..=20 {
            for d in -17..=1 {
                let n = (1 << k) + d;
                let a = mem.alloc<u8>(n);
                let b = mem.alloc<u8>(n);
                a[n - 1] = 7;
                b[0] = 9;
                b[n - 1] = 9;
                assert(a[n - 1] == 7, "blocks of {n} bytes overlap");
                assert(core.bitcast<int>(a) % 16 == 0 && core.bitcast<int>(b) % 16 == 0, "alignment");
                mem.free(a);
                let again = mem.alloc<u8>(n);
                assert(core.bitcast<int>(again) == core.bitcast<int>(a), "a freed block of {n} bytes is not used again");
                mem.free(again);
                mem.free(b);
            }
        }

        // big blocks in turn: level after the first rounds
        var level = 0;
        for round in 0..60 {
            for mb in 2..=8 {
                let n = mb * 1048576 - (round % 3) * 5000;
                let p = mem.alloc<u8>(n);
                assert(!mem.isNull(p), "out of memory at round {round}");
                p[0] = 1;
                p[n - 1] = 1;
                let q = mem.alloc<u8>(300000 + round * 1000);
                q[299999] = 3;
                mem.free(p);
                assert(q[299999] == 3, "q changed");
                mem.free(q);
            }
            if round == 3 { level = taken(); }
        }
        print("blocks of 2 to 8 MiB: {level} bytes after 3 rounds, {taken()} after 60");
        assert(taken() == level, "the heap grew");
    }
    print("heap footprint ok");
    testio.finish(true);
}
