// workers handed off for tasks that hold their thread come back as surplus
// workers (more running than cores). Tasks readied onto the global queue
// meanwhile (timers the monitor fires, sockets its poll finds, wakes from a
// handed-off worker) must still run: findWork's surplus worker went idle
// without looking at the global queue, and idleWait returned at once for
// that queued work, so with every worker surplus none ran it, polled or
// slept, and the whole program stopped (#623). alarm ends a hang as a
// failure instead of stalling the runner.
import std.os;
import std.time;

extern c fn alarm(u32 seconds) : u32;

fn hold(int ms) : int {
    let t = time.now();
    var n = 0;
    while t.elapsed().nanos < ms * 1000000 { n += 1; }
    n
}

// holds its thread past the handoff time again and again
fn holder(int times) : int {
    var s = 0;
    for i in 0..times {
        s += hold(15);
        sleep(1.ms);
    }
    s
}

fn ticker(int times) : int {
    for i in 0..times { sleep(1.ms); }
    times
}

fn round() : int {
    var hs = List<Task<int>>();
    for i in 0..4 { ref hs.push(spawn holder(40)); }
    var ts = List<Task<int>>();
    for i in 0..64 { ref ts.push(spawn ticker(300)); }
    var ticks = 0;
    for t in ts { ticks += await t; }
    for h in hs { await h; }
    ticks
}

fn main() {
    alarm(60);
    print("two: {os.setWorkers(2)}");
    for r in 0..3 { print("round {r}: {round()} ticks"); }
}
