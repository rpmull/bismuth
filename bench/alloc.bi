// alloc: allocation under threads, the shape of a server. Eight workers
// each build and drop strings and lists of mixed sizes, keep a window of
// live ones (so frees come in a different order from the allocations),
// and every few rounds hand a batch to the next worker, which frees it:
// a cross-thread free for everything in the batch. `-v` prints the time
// to stderr.

import std.os;

const WORKERS = 8;
const ROUNDS = 200000;
const WINDOW = 512;
const SEND_EVERY = 16;

struct Batch {
    List<str> strs;
    List<List<int>> lists;
}

// Rng is a xorshift64*.
struct Rng {
    u64 s;

    fn next(ref self) : int {
        self.s ^= self.s >> 12;
        self.s ^= self.s << 25;
        self.s ^= self.s >> 27;
        int((self.s * 0x2545f4914f6cdd1d) >> 33)
    }
}

// size draws a string length: mostly small, some medium, a few large.
fn size(ref Rng r) : int {
    let k = ref r.next() % 100;
    if k < 70 { return 8 + ref r.next() % 56; }
    if k < 97 { return 64 + ref r.next() % 960; }
    4096 + ref r.next() % 28672
}

fn makeStr(ref Rng r, int i) : str {
    let n = size(ref r);
    var b = StrBuf.new();
    ref b.write("w{i}:");
    while b.len < n { ref b.write("abcdefghijklmnopqrstuvwxyz0123456789"); }
    ref b.take()
}

fn makeList(ref Rng r) : List<int> {
    let n = 1 + ref r.next() % 200;
    var l = List<int>();
    for i in 0..n { ref l.push(i); }
    l
}

fn worker(int id, Chan<Batch> inbox, Chan<Batch> outbox) : int {
    var r = Rng { s: u64(id + 1) * 0x9e3779b97f4a7c15 };
    var window = List<str>();
    var lists = List<List<int>>();
    var sum = 0;
    var batch = Batch { strs: List<str>(), lists: List<List<int>>() };
    for round in 0..ROUNDS {
        let s = makeStr(ref r, round);
        sum += s.len;
        if window.len < WINDOW {
            ref window.push(s);
        } else {
            let at = ref r.next() % WINDOW;
            window[at] = s;
        }
        let l = makeList(ref r);
        sum += l.len;
        if round % 3 == 0 {
            ref batch.lists.push(l);
        } else if lists.len < 64 {
            ref lists.push(l);
        } else {
            lists[ref r.next() % 64] = l;
        }
        let t = "tmp-{round}-{id}";
        sum += t.len;
        ref batch.strs.push(makeStr(ref r, id));
        if round % SEND_EVERY == SEND_EVERY - 1 {
            outbox.send(batch);
            batch = Batch { strs: List<str>(), lists: List<List<int>>() };
        }
        // free what the previous worker sent
        loop {
            let got = inbox.tryRecv();
            if got == null { break; }
            sum += got.strs.len;
        }
    }
    outbox.close();
    for got in inbox { sum += got.strs.len; }
    sum
}

fn main() {
    let start = nowNanos();
    var chans = List<Chan<Batch>>();
    for i in 0..WORKERS { ref chans.push(Chan<Batch>(ROUNDS / SEND_EVERY + 1)); }
    var tasks = List<Task<int>>();
    for i in 0..WORKERS { ref tasks.push(spawn worker(i, chans[i], chans[(i + 1) % WORKERS])); }
    var total = 0;
    for t in tasks { total += await t; }
    print("{total}");
    if os.args().contains("-v") { eprint("{(nowNanos() - start) / 1000000} ms"); }
}
