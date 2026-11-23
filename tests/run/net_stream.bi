// TCP byte streams over loopback: net.tcpListen / tcpConnect, reading
// lines, exact counts and to the end, half-close, addresses, timeouts,
// cancellation, many clients at once, and closing while other tasks
// read, write and accept.
import std.net;

async fn echoLines(net.Listener l) : str ! net.NetError {
    let c = await l.accept(5.s)?;
    var n = 0;
    loop {
        let line = match await c.readLine() {
            Ok(x) => x,
            Err(e) => match e {
                Closed => { break; },
                _ => { return e; },
            },
        };
        await c.writeText("{line.toUpper()}\n")?;
        n += 1;
    }
    "echoed {n} lines"
}

async fn binary(net.Listener l) : int ! net.NetError {
    let c = await l.accept(5.s)?;
    let head = await c.readExact(4)?;
    let n = (int(head[0]) << 24) | (int(head[1]) << 16) | (int(head[2]) << 8) | int(head[3]);
    let body = await c.readExact(n)?;
    var sum = 0;
    for b in body { sum += int(b); }
    await c.writeText("sum {sum}")?;
    c.shutdown()?;
    n
}

// pattern sends n bytes, byte i being i * 7, in uneven writes, then closes.
async fn pattern(net.Listener l, int n) : int ! net.NetError {
    let c = await l.accept(5.s)?;
    var sent = 0;
    var k = 1;
    while sent < n {
        var piece = List<u8>();
        let m = min(k * 9973, n - sent);
        for i in 0..m { ref piece.push(u8.wrap((sent + i) * 7)); }
        await c.writeAll(piece)?;
        sent += m;
        k += 1;
    }
    c.close();
    sent
}

async fn silent(net.Listener l) : bool ! net.NetError {
    let c = await l.accept(5.s)?;
    // read until the client gives up and closes
    let rest = await c.readAll()?;
    rest.len == 0
}

async fn acceptForever(net.Listener l) : str ! net.NetError {
    let c = await l.accept()?;
    "accepted"
}

async fn counter(net.Listener l, int clients) : int ! net.NetError {
    var total = 0;
    for i in 0..clients {
        let c = await l.accept(5.s)?;
        let line = await c.readLine()?;
        total += line.parseInt().or(0);
        await c.writeText("ok\n")?;
    }
    total
}

async fn reader(net.Stream s) : str {
    var buf = List<u8>();
    match await s.read(ref buf) {
        Ok(n) => "read {n}",
        Err(e) => "read: {e}",
    }
}

async fn writer(net.Stream s) : str {
    var chunk = List<u8>();
    for i in 0..65536 { ref chunk.push(u8(1)); }
    // the peer never reads: this fills the socket and then waits
    loop {
        match await s.writeAll(chunk) {
            Ok(v) => {},
            Err(e) => { return "write: {e}"; },
        }
    }
}

async fn client(int port, int k) : str ! net.NetError {
    let s = await net.tcpConnect("127.0.0.1:{port}")?;
    await s.writeText("{k}\n")?;
    await s.readLine()
}

fn main() : void ! net.NetError {
    // lines, in pieces and with \r\n
    let l = net.tcpListen("127.0.0.1:0")?;
    print("port chosen {l.port() > 0}");
    let t = spawn echoLines(l);
    let s = await net.tcpConnect("127.0.0.1:{l.port()}", 2.s)?;
    await s.writeText("hello\r\nwor")?;
    await s.writeText("ld\nlast")?;
    print(await s.readLine()?);
    print(await s.readLine()?);
    let pa = s.peerAddr()?;
    let la = s.localAddr()?;
    print("peer {pa.ip()} same port {pa.port() == l.port()} local {la.ip()} tls {s.isTls()}");
    s.shutdown()?;
    print(await s.readLine()?);
    match await s.readLine() {
        Ok(x) => print("unexpected {x}"),
        Err(e) => print("after the end: {e}"),
    }
    print("{await t}");
    s.close();
    print("closed {s.isClosed()} write {(await s.writeText("x")).isErr()}");

    // exact reads of binary data, and reading to the end
    let t2 = spawn binary(l);
    let b = await net.tcpConnect("127.0.0.1:{l.port()}")?;
    var data = List<u8>();
    let n = 100000;
    ref data.push(u8.wrap(n >> 24));
    ref data.push(u8.wrap(n >> 16));
    ref data.push(u8.wrap(n >> 8));
    ref data.push(u8.wrap(n));
    var expect = 0;
    for i in 0..n {
        ref data.push(u8.wrap(i * 7));
        expect += (i * 7) % 256;
    }
    await b.writeAll(data)?;
    print("{await b.readText()?} expected {expect}");
    var buf = List<u8>();
    print("read at the end {await b.read(ref buf)?} {buf.len}");
    print("served {await t2}");

    // large reads land straight in the caller's list, after what it held
    // and after what the read-ahead buffer had
    let t2b = spawn pattern(l, 300000);
    let pc = await net.tcpConnect("127.0.0.1:{l.port()}")?;
    var got = List<u8>();
    ref got.push(u8(42));
    let first = await pc.read(ref got, 10)?;
    loop {
        let k = await pc.read(ref got, 65536)?;
        if k == 0 { break; }
        if k > 65536 { print("read past max: {k}"); }
    }
    var same = got[0] == 42;
    for i in 1..got.len { same = same && got[i] == u8.wrap((i - 1) * 7); }
    var reused = List<u8>();
    var total = 0;
    let t2c = spawn pattern(l, 100000);
    let pd = await net.tcpConnect("127.0.0.1:{l.port()}")?;
    loop {
        ref reused.clear();
        let k = await pd.read(ref reused, 16384)?;
        if k == 0 { break; }
        for i in 0..k { same = same && reused[i] == u8.wrap((total + i) * 7); }
        total += k;
    }
    print("large reads: first {first}, {got.len - 1} bytes, {total} more, intact {same}, sent {await t2b} {await t2c}");

    // a read timeout, and the server sees the client close
    let t3 = spawn silent(l);
    let q = await net.tcpConnect("127.0.0.1:{l.port()}")?;
    q.setReadTimeout(100.ms);
    match await q.readLine() {
        Ok(x) => print("unexpected {x}"),
        Err(e) => print("quiet server: {e}"),
    }
    print("ready {await q.waitReadable(50.ms)?}");
    q.close();
    print("silent server saw the end: {await t3}");

    // a blocked accept stops when its task is cancelled
    let t4 = spawn acceptForever(l);
    sleep(50.ms);
    t4.cancel();
    print("cancelled accept: {await t4}");
    match await l.accept(50.ms) {
        Ok(x) => print("unexpected client"),
        Err(e) => print("accept timeout: {e}"),
    }

    // many clients at once
    let t5 = spawn counter(l, 8);
    var tasks = List<Task<str ! net.NetError>>();
    for k in 1..=8 { ref tasks.push(spawn client(l.port(), k)); }
    var oks = 0;
    for task in tasks {
        if (await task.clone()).or("") == "ok" { oks += 1; }
    }
    print("clients ok {oks}, total {await t5}");

    // closing while other tasks read, write and accept wakes them, and
    // the descriptor stays open until the last call using it ends
    let r = await net.tcpConnect("127.0.0.1:{l.port()}")?;
    let peer = await l.accept(5.s)?;
    let rt = spawn reader(r.clone());
    let wt = spawn writer(r.clone());
    sleep(100.ms);
    r.close();
    print("closed under a reader: {await rt}");
    print("closed under a writer: {await wt}");
    peer.close();
    let l2 = net.tcpListen("127.0.0.1:0")?;
    let t7 = spawn acceptForever(l2.clone());
    sleep(50.ms);
    l2.close();
    print("closed under accept: {await t7}");
    unsafe {
        let u = net.udpBind("127.0.0.1:0")?;
        let fd = u.acquireFd();
        u.close();
        print("held: rawFd {u.rawFd()} still open {net.sockName(fd, false, true).isOk()}");
        u.releaseFd();
        print("released: open {net.sockName(fd, false, true).isOk()}");
        match await u.recvFrom(10.ms) {
            Ok(d) => print("unexpected datagram"),
            Err(e) => print("after close: {e}"),
        }
    }

    // "localhost" is ::1 and then 127.0.0.1: a server on 127.0.0.1 alone is
    // reached without waiting out ::1's refusal (2 s on Windows)
    let v4 = net.tcpListen("127.0.0.1:0")?;
    let c0 = core.nowNanos();
    let viaName = await net.tcpConnect("localhost:{v4.port()}")?;
    print("localhost to an IPv4 server at once: {core.nowNanos() - c0 < 1000000000}");
    viaName.close();

    // nobody listening
    let gone = net.tcpListen("127.0.0.1:0")?;
    let port = gone.port();
    gone.close();
    match await net.tcpConnect("127.0.0.1:{port}") {
        Ok(x) => print("unexpected connection"),
        Err(e) => print("refused: {isRefused(e)}"),
    }
    match await net.tcpConnect("no-port") {
        Ok(x) => print("unexpected connection"),
        Err(e) => print("bad address: {e}"),
    }
}

fn isRefused(net.NetError e) : bool {
    match e {
        Refused(a) => true,
        _ => false,
    }
}
