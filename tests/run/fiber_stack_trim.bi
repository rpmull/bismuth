// A fiber's stack gives back the pages its task went deep into, once the
// fiber has stayed pooled or parked for a while (the scheduler's monitor
// trims it about a second later), and the stack figures of
// std.os.schedStats see how deep it went. Tasks recurse about 256 KiB
// deep, then end (their fibers go to the pool) or park on a channel.
// Bounds are loose: the trim keeps the pages near where a fiber stopped,
// and other fibers come and go.

import std.os;

const KB = 1024;
const TASKS = 32;
const DEPTH = 256;          // frames of a little over 1 KiB each

// deep recurses n frames, each with a KiB of its own that it writes (a
// local array is zeroed on each call) and reads after the recursive call,
// so the stack's pages are touched.
fn deep(int n) : int {
    var [1024]u8 pad;
    pad[n % 1024] = u8.wrap(n);
    if n == 0 { return int(pad[0]); }
    // the index read after the call depends on its result, so the array is
    // live across the call and keeps its own KiB in every frame
    let r = deep(n - 1);
    r + int(pad[(r + n) % 1024])
}

fn goDeep() : int { deep(DEPTH) }

fn goDeepAndPark(Chan<int> stop) : int {
    let d = deep(DEPTH);
    while stop.recv() != null {}
    d
}

fn main() {
    let before = os.schedStats();
    var List<Task<int>> ts = List<Task<int>>();
    for i in 0..TASKS { ref ts.push(spawn goDeep()); }
    var sum = 0;
    for t in ts { sum += await t; }
    // pooled for long enough to be trimmed (the monitor looks every half
    // second and trims a fiber idle through two of its looks)
    sleep(2500.ms);
    let a = os.schedStats();
    let depths = a.stackDepths[4] + a.stackDepths[5] + a.stackDepths[6];
    print("deep tasks ended: deepest stack seen {a.stackHighest >= 200 * KB}, fibers in the deep buckets {depths >= TASKS}, pages given back {a.stackBytesTrimmed - before.stackBytesTrimmed >= TASKS * 150 * KB}");

    let stop = Chan<int>(1);
    var List<Task<int>> ps = List<Task<int>>();
    for i in 0..TASKS { ref ps.push(spawn goDeepAndPark(stop)); }
    sleep(2500.ms);
    let b = os.schedStats();
    // what the stacks hold in memory (their resident pages, on Windows
    // their working set: the commit charge is not lowered there)
    let held = b.stackBytesCommitted <= b.stacksWarm * 64 * KB;
    let d = os.deepestStacks(3);
    let listed = d.len() == 3 && d[0].bytes >= 200 * KB && d[0].bytes >= d[2].bytes && d[0].spawnSite != 0;
    print("deep tasks parked: pages given back {b.stackBytesTrimmed - a.stackBytesTrimmed >= TASKS * 150 * KB}, what stacks hold {held}, deepest listed {listed}, in use {b.fibersInUse >= TASKS}");
    stop.close();
    for t in ps { sum += await t; }
    print("parked tasks ended: {sum >= 0}");
}
