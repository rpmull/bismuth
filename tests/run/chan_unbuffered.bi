// Chan.unbuffered: a rendezvous channel, as Go's make(chan T). A blocking
// send returns only after a receiver has taken its value; sendTimeout and
// close take a waiting send's value back; trySend fills the one slot
// without waiting.

fn sendFlag(Chan<int> d, Atomic<int> flag) {
    let _ = d.send(5);
    flag.store(1);
}

fn sendNine(Chan<int> e) : bool { e.send(9) }

fn producer(Chan<str> results, Chan<bool> quit) {
    for w in ["a", "b", "c"] { let _ = results.send(w); }
    quit.close();
}

fn main() {
    // a blocking send returns only after the receive
    let d = Chan<int>.unbuffered();
    let flag = Atomic<int>(0);
    let s = spawn sendFlag(d, flag);
    sleep(20.ms);
    let before = flag.load();
    let v = d.recv() ?? -1;
    await s;
    print("rendezvous: before {before}, got {v}, after {flag.load()}");

    // each send ends only when its value is taken, so quit closes after
    // the last receive and a poll that sees quit closed has had every
    // value (Go's select over results and quit). The poll waits first, so
    // with a one-slot channel the producer would close quit with "c" not
    // yet taken.
    var bad = 0;
    for round in 0..10 {
        let results = Chan<str>.unbuffered();
        let quit = Chan<bool>.unbuffered();
        let t = spawn producer(results, quit);
        var n = 0;
        loop {
            sleep(1.ms);
            if quit.isClosed() { break; }
            if results.tryRecv() != null { n += 1; }
        }
        await t;
        if n != 3 { bad += 1; }
    }
    print("select rounds with a value lost: {bad}");

    // a send with no receiver times out and takes its value back
    let c = Chan<int>.unbuffered();
    print("sendTimeout: {c.sendTimeout(7, 10.ms)}, then {c.tryRecv() ?? -1}, len {c.len()}");

    // trySend fills the one slot; a second fails
    print("trySend: {c.trySend(1)} {c.trySend(2)}, got {c.tryRecv() ?? -1}");

    // close while a sender waits: the send fails, receivers see the end
    let e = Chan<int>.unbuffered();
    let s2 = spawn sendNine(e);
    sleep(10.ms);
    e.close();
    print("closed: send {await s2}, recv {e.recv() ?? -1}");
}
