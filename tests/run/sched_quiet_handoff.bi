// the monitor sleeps while no task runs; a task starting wakes it, so one
// that then holds its only worker still gets the task queued behind it
// handed off within the usual RT_HANDOFF_NS, not after the quiet sleep
import std.os;
import std.time;

fn busy(Atomic<int> started, Atomic<int> flag) : int {
    started.store(1);
    let t = time.now();
    while flag.load() == 0 && t.elapsed().nanos < 2000000000 {}
    int(t.elapsed().nanos / 1000000)
}

fn other(Atomic<int> flag) { flag.store(1); }

fn main() {
    print("one: {os.setWorkers(1)}");
    // the scheduler (and its monitor) starts with the first task; then a
    // quiet spell long enough for the monitor to sleep through
    await spawn other(Atomic<int>(0));
    sleep(1200.ms);
    let started = Atomic<int>(0);
    let flag = Atomic<int>(0);
    let b = spawn busy(started, flag);
    while started.load() == 0 { sleep(1.ms); }
    let o = spawn other(flag);
    await o;
    let ms = await b;
    print("other ran: {flag.load() == 1}, soon: {ms < 100}");
}
