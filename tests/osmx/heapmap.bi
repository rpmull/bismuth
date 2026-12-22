// A big block's address space goes back with it on OSMX: blocks too big for
// the heap to keep (over 64 MiB), allocated and freed ROUNDS times, leave
// VmSize (/proc/self/status) where it was, and one's bytes are its own while
// it lives. Run in an OSMX guest (built with --target osmx
// --allocator=bismuth). Prints HEAPMAP PASS at the end.
import std.io.fs;

const ROUNDS = 1000;
const BYTES = 73400320;

fn vmKb() : int {
    for line in fs.readText("/proc/self/status").or("").lines() {
        if line.startsWith("VmSize:") { return line.sub(7, line.len()).replace("kB", "").trim().parseInt().or(-1); }
    }
    -1
}

fn block(int k) : int {
    var b = List<u8>.withCapacity(BYTES);
    for i in 0..64 { ref b.push(u8.wrap(k + i)); }
    int(b[63]) - int(u8.wrap(k + 63))
}

fn main() {
    assert(vmKb() > 0, "no VmSize in /proc/self/status");
    for k in 0..10 { let _ = block(k); }
    let before = vmKb();
    let t0 = core.nowNanos();
    var bad = 0;
    for k in 0..ROUNDS { bad += block(k); }
    let us = (core.nowNanos() - t0) / 1000 / ROUNDS;
    let after = vmKb();
    print("{ROUNDS} blocks of {BYTES} bytes: VmSize {before} kB before, {after} kB after, {us} us each");
    assert(bad == 0, "a block's bytes changed");
    assert(after - before < 16384, "VmSize grew by {after - before} kB");
    print("HEAPMAP PASS");
}
