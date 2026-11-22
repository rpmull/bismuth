// os.setWorkers caps the scheduler's and the parallel-for pool's threads
// (#363): with one worker a program runs on its main thread, one worker
// and the monitor, and the count can't change once they have started.
import std.os;
import std.io.fs;

fn threads() : int? {
    let t = fs.readText("/proc/self/status").ok();
    if t == null { return null; }
    for l in t.lines() {
        if l.startsWith("Threads:") { return l.sub(8, l.len).trim().parseInt().ok(); }
    }
    null
}

fn work(int i) : int {
    sleep(2.ms);
    i * 2
}

fn main() {
    print("zero: {os.setWorkers(0)}");
    print("one: {os.setWorkers(1)}");
    var List<Task<int>> tasks = [];
    for i in 0..8 { ref tasks.push(spawn work(i)); }
    var total = 0;
    for t in tasks { total += await t; }
    var List<int> xs = [];
    for i in 0..1000 { ref xs.push(i); }
    parallel for x in xs reduce (+) s = 0 { s += x; }
    print("total {total}, sum {s}");
    print("after start: {os.setWorkers(4)}");
    let n = threads();
    print("threads: {n == null || n == 3}");
}
