// a task that never waits but calls core.yieldIfLong (as the ssh reader and
// the SFTP server do per message) lets the task queued behind it on its
// worker run, rather than holding the worker until the monitor hands its
// queue to a new thread (#591)
import std.os;
import std.time;

fn busy(Atomic<int> flag) : int {
    let t = time.now();
    var n = 0;
    while flag.load() == 0 && t.elapsed().nanos < 2000000000 {
        n += 1;
        unsafe { core.yieldIfLong(); }
    }
    n
}

fn other(Atomic<int> flag) { flag.store(1); }

fn main() {
    print("one: {os.setWorkers(1)}");
    let flag = Atomic<int>(0);
    let b = spawn busy(flag);
    let o = spawn other(flag);
    await o;
    let n = await b;
    print("other ran: {flag.load() == 1}, busy looped: {n > 0}");
    print("workers: {os.schedStats().workers}");
}
