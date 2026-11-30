// BismuthAllocator.trim gives back the free parts of pages that other
// threads filled and this one freed: parallel for workers fill pages with
// small blocks, the main thread frees all but one block a page, so every
// page stays in use, and trim takes the freed blocks back from the waiting
// workers' heaps and gives back the system pages that hold no live block.
// Without it those blocks wait on the pages' thread-free lists, the pages
// stay committed in full, and only their own heap could use them again.
// The blocks are BismuthAllocator's whatever the program's allocator.

const MB = 1048576;
const JOBS = 16;
const PER_JOB = 2 * MB / 64;   // 2 MiB of 64-byte blocks a job
const KEEP = 1024;             // one block in 1024 stays live: one a 64 KiB page

fn main() {
    var List<List<int>> jobs = List<List<int>>();
    for j in 0..JOBS { ref jobs.push(List<int>.withCapacity(PER_JOB)); }
    let base = unsafe { BismuthAllocator.segmentBytes() };
    parallel for blocks in ref jobs {
        unsafe {
            for i in 0..PER_JOB {
                let p = BismuthAllocator.alloc(64);
                p[0] = 1;
                ref blocks.push(core.bitcast<int>(p));
            }
        }
    }
    let full = unsafe { BismuthAllocator.segmentBytes() };
    print("{JOBS * 2} MiB of small blocks: segments hold them {full - base >= JOBS * 2 * MB}");
    var kept = 0;
    unsafe {
        for blocks in jobs {
            for i, p in blocks {
                if i % KEEP == 0 {
                    kept += 1;
                } else {
                    BismuthAllocator.free(core.bitcast<*u8>(p));
                }
            }
        }
    }
    // the workers wait for the next parallel for by now
    sleep(100.ms);
    unsafe { BismuthAllocator.trim(); }
    let trimmed = unsafe { BismuthAllocator.segmentBytes() };
    // a quarter at least: with 16 KiB system pages (Apple silicon) a page
    // whose two live blocks sit in different system pages keeps half
    print("freed all but {kept} blocks, trimmed: segments fell by much of it {full - trimmed >= JOBS * MB / 2}");
    // the live blocks are intact and can still be freed
    var ok = true;
    unsafe {
        for blocks in jobs {
            for i, p in blocks {
                if i % KEEP == 0 {
                    let b = core.bitcast<*u8>(p);
                    if b[0] != 1 { ok = false; }
                    BismuthAllocator.free(b);
                }
            }
        }
        BismuthAllocator.trim();
    }
    print("kept blocks intact {ok}");
}
