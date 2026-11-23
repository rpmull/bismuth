// alloc_crossthread: memory a server keeps under the task scheduler when
// its tasks allocate on one worker and free on another (#436). Not one of
// bench/run.sh's timed benchmarks: it prints the process's resident
// memory (VmRSS, from /proc/self/status, so Linux only) next to the bytes
// the program itself holds, and the two should stay close.
//
//   bic build -o /tmp/act --allocator=bismuth bench/alloc_crossthread.bi
//   /tmp/act [phases]                  (12 by default, about 2 s each)
//   bic build -o /tmp/act-c bench/alloc_crossthread.bi   (the C heap, to compare)
//
// Each phase is a burst of traffic and then an idle gap. In a burst,
// PAIRS producer tasks build buffers (filled, so their pages are
// resident) and send them over a channel to a consumer task each, which
// keeps them until its producer is done and then drops them all: blocks
// made on one worker and freed on another. The buffers' sizes come from a
// window of size classes that moves on each phase, so a worker's heap
// stops allocating classes it holds freed blocks of, and comes back to
// them later; two of the classes are over 64 KiB (runs of pages of their
// own). Each burst is 4 MiB bigger than the one before, as traffic grows.
// Long-lived connections (CONNS at the start and CONNS / 8 more each
// phase) allocate a few buffers and park until the end, as idle clients
// do. And each consumer keeps a small or medium buffer once in PIN_BYTES
// (one or a few a burst) by handing it to a keeper task that holds it to
// the end: a few long-lived blocks among the burst's, each keeping a page
// (or a 512 KiB medium run) in use that is otherwise free. After the burst,
// and again after IDLE_MS with nothing running, it prints:
//
//   phase  burst MB  rss MB (burst)  rss MB (idle)  live MB  idle - live MB  heaps
//
// where live is what the program holds (the parked connections' buffers
// and the pinned ones; allocator and container overheads are not
// counted), idle - live is what the process keeps beyond it, base (the
// RSS before the first allocation) and the parked tasks' stacks included,
// and heaps is how many heaps threads hold (BismuthAllocator.heapsInUse; 0
// with the C heap). At the end, with every buffer freed, it prints the
// RSS after IDLE_MS and again after FINAL_IDLE_MS more, against base.
//
// What each bic should show with --allocator=bismuth:
// - 0.1.1029 (before #436): idle - live grows phase after phase, as a
//   worker's heap took back the blocks other workers freed into its pages
//   only when it allocated from that size class again.
// - 0.1.1038 (before #458): flat, but up to 8 MiB a heap high, the
//   reserve of freed pages each heap kept however long it waited; the
//   last line that far above base.
// - 0.1.1055 (before #462): idle - live grows each phase by about the
//   pages the pinned buffers keep in use (64 KiB each, 512 KiB for a
//   medium one) less their own bytes; the last line near base.
// - from #462: the pages a pinned buffer keeps are shrunk to the system
//   pages it lies in (and those holding the links of free blocks beside
//   it), so idle - live should stay near its first phase's.
// The C heap keeps partly used memory as well (glibc gives back only the
// top of its heap unless malloc_trim is called), so its idle - live is no
// longer a floor; compare across phases instead.

import std.os;
import std.io.fs;

const MB = 1048576;
const PAIRS = 16;          // producer and consumer tasks per burst
const CONNS = 256;         // long-lived parked tasks at the start
const WINDOW = 6;          // size classes a burst uses
const SHIFT = 3;           // classes the window moves by each phase
const BURST_STEP = 4;      // MiB more traffic each phase
const IDLE_MS = 1500;      // the idle gap after each burst
const FINAL_IDLE_MS = 3000; // and the longer one at the end, for any reserve to drain
const PIN_BYTES = 1048576; // a consumer keeps a buffer to the end once in this many bytes

// classes are the buffer sizes, from small blocks through medium ones to
// two large runs (over 64 KiB).
fn classes() : [18]int {
    [48, 96, 160, 256, 384, 640, 1024, 1536, 2560, 4096, 6144, 10240, 16384, 24576, 40960, 57344, 98304, 196608]
}

// filled is an n-byte buffer with every byte written.
fn filled(int n, int tag) : List<u8> {
    var b = List<u8>.withCapacity(n);
    for i in 0..n { ref b.push(u8.wrap(tag + i)); }
    b
}

// produce sends buffers of the phase's classes until it has sent budget
// bytes, then closes the channel.
fn produce(Chan<List<u8>> ch, int budget, int phase, int k, Atomic<int> live) : int {
    let cs = classes();
    var sent = 0;
    var i = 0;
    while sent < budget {
        let c = (phase * SHIFT + (k + i) % WINDOW) % cs.len;
        // up to 1/16 under the class size, varying as real requests do but
        // staying in the class (each size in classes is a bin's largest)
        let n = cs[c] - (i % 5) * cs[c] / 64;
        live.add(n);
        ch.send(filled(n, k + i));
        sent += n;
        i += 1;
    }
    ch.close();
    i
}

// consume keeps every buffer until the channel closes, then drops them
// all on its own worker.
fn consume(Chan<List<u8>> ch, Chan<List<u8>> pins, Atomic<int> live) : int {
    var List<List<u8>> keep = List<List<u8>>();
    var bytes = 0;
    var dropped = 0;
    var since = 0;
    for b in ch {
        let len = b.len();
        bytes += len;
        since += len;
        // a small or medium buffer once in PIN_BYTES outlives the burst:
        // the keeper holds it (still the producer's block) to the end
        if since >= PIN_BYTES && len <= 65536 {
            since = 0;
            pins.send(b);
        } else {
            dropped += len;
            ref keep.push(b);
        }
    }
    ref keep.clear();
    live.sub(dropped);
    bytes
}

// keeper holds the pinned buffers (consume) until pins closes: a few
// long-lived blocks in the bursts' own size classes, each keeping a page
// or a medium run in use whose other blocks are all freed.
fn keeper(Chan<List<u8>> pins, Atomic<int> live) : int {
    var List<List<u8>> held = List<List<u8>>();
    var bytes = 0;
    for b in pins {
        bytes += b.len();
        ref held.push(b);
    }
    live.sub(bytes);
    held.len()
}

// conn is a long-lived connection: a few buffers, held while it parks
// until stop closes. Their sizes are in size classes the bursts never use
// (32, 80 and 3072 bytes), so they fill pages of their own: live blocks
// among a burst's would keep those pages in use with any allocator, and
// blur what this measures.
fn conn(Chan<int> stop, int id, Atomic<int> live) : int {
    var List<List<u8>> held = List<List<u8>>();
    var bytes = 0;
    for n in [24, 72, 3000] {
        ref held.push(filled(n, id));
        bytes += n;
    }
    live.add(bytes);
    while stop.recv() != null {}
    live.sub(bytes);
    held.len()
}

// rssKb is the process's resident memory in KiB (-1 where there is no
// /proc/self/status).
fn rssKb() : int {
    match fs.readText("/proc/self/status") {
        Ok(s) => {
            for l in s.lines() {
                if l.startsWith("VmRSS:") {
                    let f = l.sub(6, l.len()).trim().split(" ");
                    return f[0].parseInt().or(-1);
                }
            }
            -1
        },
        Err(e) => -1,
    }
}

fn mb(int bytes) : f64 { f64(bytes) / f64(MB) }

// heaps is how many heaps threads hold (0 with the C heap).
fn heaps() : int { BismuthAllocator.heapsInUse() }

fn main() {
    let args = os.args();
    var phases = 12;
    if args.len() > 1 { phases = args[1].parseInt().or(12); }
    let base = rssKb() * 1024;
    let live = Atomic<int>(0);
    let stop = Chan<int>(1);
    let pins = Chan<List<u8>>(64);
    let kept = spawn keeper(pins, live);
    var List<Task<int>> conns = List<Task<int>>();
    for id in 0..CONNS { ref conns.push(spawn conn(stop, id, live)); }
    print("base rss {mb(base):.1} MB; {CONNS} parked connections, {PAIRS} producer/consumer pairs a burst, {IDLE_MS} ms idle after each");
    print("phase  burst MB  rss MB (burst)  rss MB (idle)  live MB  idle - live MB  heaps");
    for phase in 0..phases {
        let burst = (phase + 2) * BURST_STEP * MB;
        for j in 0..CONNS / 8 { ref conns.push(spawn conn(stop, CONNS + phase * (CONNS / 8) + j, live)); }
        var List<Task<int>> prods = List<Task<int>>();
        var List<Task<int>> cons = List<Task<int>>();
        for k in 0..PAIRS {
            let ch = Chan<List<u8>>(64);
            ref prods.push(spawn produce(ch, burst / PAIRS, phase, k, live));
            ref cons.push(spawn consume(ch, pins, live));
        }
        var got = 0;
        for t in prods { got += await t; }
        var bytes = 0;
        for t in cons { bytes += await t; }
        let busy = rssKb() * 1024;
        sleep(IDLE_MS.ms);
        let idle = rssKb() * 1024;
        let held = live.load();
        print("{phase:>5}  {mb(bytes):>8.1}  {mb(busy):>14.1}  {mb(idle):>13.1}  {mb(held):>7.1}  {mb(idle - held):>14.1}  {heaps():>5}");
    }
    stop.close();
    pins.close();
    var n = 0;
    for t in conns { n += await t; }
    let npinned = await kept;
    sleep(IDLE_MS.ms);
    let end = rssKb() * 1024;
    print("all freed ({n} connection buffers, {npinned} pinned): rss {mb(end):.1} MB, live {mb(live.load()):.1} MB, base {mb(base):.1} MB, {heaps()} heaps");
    // a long wait with nothing to do: whatever a heap still keeps for
    // reuse now is kept for good
    sleep(FINAL_IDLE_MS.ms);
    let last = rssKb() * 1024;
    let hs = heaps();
    let per = hs > 0 ? mb(last - base) / f64(hs) : 0.0;
    print("after {FINAL_IDLE_MS} ms more idle: rss {mb(last):.1} MB, {mb(last - base):.1} MB over base, {per:.1} MB a heap");
}
