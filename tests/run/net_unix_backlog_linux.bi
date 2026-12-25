// Connecting to a Unix socket whose listener's backlog is full: the dials
// wait without using the processor, end at their timeout or when cancelled,
// and connect once the listener accepts.
import std.net;

@cname("clock") extern c fn cClock() : i64; // the process's CPU time, microseconds

async fn dial(str path, Duration timeout) : str {
    match await net.unixConnect(path, timeout) {
        Ok(s) => "connected",
        Err(e) => "{e}",
    }
}

async fn accept(net.Listener l, int n) : int {
    var List<net.Stream> held = [];
    while held.len() < n {
        match await l.accept(5.s) {
            Ok(s) => ref held.push(s),
            Err(e) => { break; },
        }
    }
    held.len()
}

fn main() {
    let path = "@bismuth-backlog-{core.nowNanos()}";
    let l = net.unixListen(path, 2).expect("listen");
    // Linux queues backlog + 1 connections
    for i in 0..3 { print("queued: {await dial(path, 5.s)}"); }
    print("full, 50 ms: {await dial(path, 50.ms)}");

    var List<Task<str>> dials = [];
    for i in 0..12 { ref dials.push(spawn dial(path, 0.s)); }
    let gone = spawn dial(path, 0.s);
    let cpu = cClock();
    sleep(200.ms);
    let used = (cClock() - cpu) / 1000;
    print("waiting uses the processor: {used >= 100}");
    var early = 0;
    for d in dials { if d.done() { early += 1; } }
    print("connected past the backlog: {early}");

    gone.cancel();
    print("cancelled: {await gone}");
    let srv = spawn accept(l.clone(), 15);
    var ok = 0;
    for d in dials { if (await d) == "connected" { ok += 1; } }
    print("connected once accepted: {ok} of 12, {await srv} accepted");
}
