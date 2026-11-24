// UDP datagrams in batches (net.Datagrams, UdpSocket.recvBatch and
// sendBatch): runs of equal-sized datagrams to one address (one UDP GSO
// message on Linux), mixed sizes and addresses, filling slots in place,
// a received batch sent back, runs received coalesced (UDP GRO) and cut
// back up, truncation to the slot size, timeouts and a close while a task
// waits.
import std.net;

fn payload(int n, int seed) : List<u8> {
    var out = List<u8>();
    for i in 0..n { ref out.push(u8.wrap(i * 7 + seed)); }
    out
}

fn sameBytes(view Slice<u8> s, view List<u8> want) : bool {
    if s.len != want.len { return false; }
    for i in 0..s.len {
        if s[i] != want[i] { return false; }
    }
    true
}

// recvAll receives batches until n datagrams came, checking each against
// the payload its first byte names.
async fn recvAll(net.UdpSocket s, int n, int cap) : str ! net.NetError {
    var b = net.Datagrams.new(cap);
    var got = 0;
    var bad = 0;
    var calls = 0;
    while got < n {
        let k = await s.recvBatch(ref b, 5.s)?;
        calls += 1;
        for i in 0..k {
            let d = b.bytes(i);
            let seed = d.len > 0 ? int(d[0]) : -1;
            if d.len > 0 && !sameBytes(d, payload(d.len, seed)) { bad += 1; }
            got += 1;
        }
    }
    "{got} datagrams, {bad} bad, batches {calls <= n}"
}

async fn waitOn(net.UdpSocket s) : int ! net.NetError {
    var b = net.Datagrams.new(4);
    await s.recvBatch(ref b, 10.s)
}

fn main() : void ! net.NetError {
    let a = net.udpBind("127.0.0.1:0")?;
    let b = net.udpBind("127.0.0.1:0")?;
    let c = net.udpBind("127.0.0.1:0")?;
    let tb = net.resolveAddr("127.0.0.1:{b.port()}")?;
    let tc = net.resolveAddr("127.0.0.1:{c.port()}")?;

    var out = net.Datagrams.new(48);
    print("empty {out.len()} of {out.capacity()}, slots of {out.size()}");
    // 30 of 1000 bytes to b (a GSO run), 6 of mixed sizes, an empty one,
    // 5 to c, then a run of 4 whose last is shorter
    for i in 0..30 { ref out.push(payload(1000, i), tb); }
    for n in [1, 999, 1001, 64, 2048, 7] { ref out.push(payload(n, n), tb); }
    ref out.push(List<u8>(), tb);
    for i in 0..5 { ref out.push(payload(300, 100 + i), tc); }
    for n in [500, 500, 500, 120] { ref out.push(payload(n, n + 1), tb); }
    print("held {out.len()}");
    let rb = spawn recvAll(b, 41, 16);
    let rc = spawn recvAll(c, 5, 64);
    print("sent {await a.sendBatch(out)?}");
    print("b: {await rb?}");
    print("c: {await rc?}");

    // UDP GRO (Linux; elsewhere setGro is false and nothing changes):
    // runs come coalesced and recvBatch cuts them back into datagrams, in
    // order, the rest of a run waiting for the next call when the batch
    // has no room
    let g = net.udpBind("127.0.0.1:0")?;
    let groOn = g.setGro(true);
    let tg = net.resolveAddr("127.0.0.1:{g.port()}")?;
    ref out.clear();
    var List<int> lens = [];
    for i in 0..30 { ref lens.push(1000); }
    for n in [500, 500, 500, 120, 0, 64, 64, 64] { ref lens.push(n); }
    for i, n in lens { ref out.push(payload(n, i), tg); }
    await a.sendBatch(out)?;
    var gb = net.Datagrams.new(8);
    var gotLens = List<int>();
    var inOrder = true;
    var gbad = 0;
    var fromA = true;
    while gotLens.len() < lens.len() {
        let k = await g.recvBatch(ref gb, 5.s)?;
        for i in 0..k {
            let d = gb.bytes(i);
            if d.len > 0 && int(d[0]) != gotLens.len() { inOrder = false; }
            if !sameBytes(d, payload(d.len, gotLens.len())) { gbad += 1; }
            if gb.from(i).port() != a.port() { fromA = false; }
            ref gotLens.push(d.len);
        }
    }
    print("gro: {gotLens.len()} datagrams, in order {inOrder}, sizes kept {gotLens == lens}, {gbad} bad, from a {fromA}");

    // in place: slot and commit, then the received batch sent back
    ref out.clear();
    unsafe {
        for i in 0..3 {
            let p = ref out.slot();
            for k in 0..200 { p[k] = u8.wrap(k * 7 + 40 + i); }
            ref out.commit(200, tb);
        }
    }
    await a.sendBatch(out)?;
    var back = net.Datagrams.new(8);
    var n = 0;
    while n < 3 { n += await b.recvBatch(ref back, 5.s)?; }
    print("received {back.len()} from a {back.from(0).port() == a.port()}");
    unsafe {
        for i in 0..back.len() {
            back.ptr(i)[0] = u8.wrap(200 + i);
            ref back.setLen(i, 10);
        }
    }
    await b.sendBatch(back)?;
    var echo = net.Datagrams.new(8);
    n = 0;
    while n < back.len() { n += await a.recvBatch(ref echo, 5.s)?; }
    print("echoed {echo.len()}: {echo.bytes(0).len} bytes, first {echo.bytes(0)[0]}");

    // a datagram bigger than the slots is cut to them; a full batch
    // refuses more
    var small = net.Datagrams.new(2, 100);
    ref out.clear();
    ref out.push(payload(150, 1), tb);
    await a.sendBatch(out)?;
    await b.recvBatch(ref small, 5.s)?;
    print("cut to {small.bytes(0).len}, same start {small.bytes(0)[99] == payload(150, 1)[99]}");
    var two = net.Datagrams.new(2);
    let p1 = ref two.push(payload(1, 0), tb);
    let p2 = ref two.push(payload(1, 0), tb);
    let p3 = ref two.push(payload(1, 0), tb);
    print("full {p1} {p2} {p3}");
    // trySendBatch: without waiting, from a given datagram on
    let sent = a.trySendBatch(two, 1)?;
    let past = a.trySendBatch(two, 2)?;
    await b.recvBatch(ref small, 5.s)?;
    print("trySendBatch from 1: {sent} sent, from the end: {past}, received {small.len()}");

    // nothing waiting: a timeout; a close while a task waits ends it
    match await b.recvBatch(ref small, 50.ms) {
        Ok(k) => print("unexpected {k}"),
        Err(e) => print("nothing: {e}"),
    }
    let waiter = spawn waitOn(c);
    core.sleep(50.ms);
    c.close();
    match await waiter {
        Ok(k) => print("unexpected {k}"),
        Err(e) => print("closed while waiting: {e}"),
    }
    match await c.sendBatch(two) {
        Ok(k) => print("unexpected {k}"),
        Err(e) => print("closed send: {e}"),
    }
    match c.trySendBatch(two) {
        Ok(k) => print("unexpected {k}"),
        Err(e) => print("closed trySendBatch: {e}"),
    }
}
