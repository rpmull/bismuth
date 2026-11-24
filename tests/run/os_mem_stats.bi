// os.memStats: the process's resident memory and the C library's heap
// move the right way when a large C allocation is touched and freed.

import std.os;

fn main() unsafe {
    let a = os.memStats();
    print("known: resident {a.resident > 0}, peak {a.peakResident > 0}, heap {a.cHeapInUse >= 0} {a.cHeapMapped >= a.cHeapInUse}");
    let n = 64 * 1024 * 1024;
    let p = core.cMalloc(n);
    core.memset(p, 1, n);
    let b = os.memStats();
    print("after 64 MiB: resident +{b.resident - a.resident >= n / 2}, peak {b.peakResident >= n / 2 * 3 / 2}, heap in use +{b.cHeapInUse - a.cHeapInUse >= n}");
    core.cFree(p);
    let c = os.memStats();
    print("after free: heap in use back {c.cHeapInUse < b.cHeapInUse - n / 2}, peak kept {c.peakResident >= n / 2 * 3 / 2}");
}
