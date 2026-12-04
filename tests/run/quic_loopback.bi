// QUIC over loopback between this client and this server, with
// certificates made in the test: the handshake (ALPN, the server's
// certificate verified), an echo on one stream, 300 streams through a
// limit of 100 open at once, a 4 MB transfer each way, unidirectional
// streams, datagrams, a stream reset and STOP_SENDING, a key update, the
// idle timeout, a Retry, version negotiation, failed handshakes, and a
// 1 MB echo through a relay that drops and reorders datagrams.
import std.net;
import std.net.tls;
import std.net.quic;
import std.crypto;
import std.crypto.x509;

fn p256(str seed) : crypto.PrivateKey { crypto.PrivateKey.P256(crypto.P256Key.fromBytes(crypto.sha256(seed.bytes())).expect("p256")) }

fn pattern(int n, int seed) : List<u8> {
    var out = List<u8>.withCapacity(n);
    var x = u32.wrap(seed * 2654435761 + 1);
    for i in 0..n {
        x = x ^ (x << 13);
        x = x ^ (x >> 17);
        x = x ^ (x << 5);
        ref out.push(u8.wrap(x));
    }
    out
}

fn same(view List<u8> a, view List<u8> b) : bool { tls.sameBytes(a, b) }

fn brief(view quic.QuicError e) : str { e.message() }

// echoStreams answers every bidirectional stream of a connection with
// its own bytes, one stream after another, until the connection ends.
async fn echoStreams(quic.Connection c) : int ! quic.QuicError {
    var n = 0;
    loop {
        let s = match await c.acceptStream(60.s) {
            Ok(s) => s,
            Err(e) => { return n; },
        };
        let data = await s.readAll()?;
        await s.writeAll(data)?;
        await s.finish()?;
        n += 1;
    }
}

// serveEcho accepts connections and echoes their streams and datagrams.
async fn serveEcho(quic.Endpoint ep, int conns) : void ! quic.QuicError {
    for i in 0..conns {
        let c = await ep.accept(30.s)?;
        let d = spawn echoDatagrams(c);
        let n = await echoStreams(c);
        let ignored = await d;
    }
}

async fn echoDatagrams(quic.Connection c) : void ! quic.QuicError {
    loop {
        let d = match await c.recvDatagram(10.s) {
            Ok(d) => d,
            Err(e) => { return; },
        };
        c.sendDatagram(d)?;
    }
}

async fn echo(view quic.Connection c, view List<u8> data) : List<u8> ! quic.QuicError {
    let s = await c.openStream(60.s)?;
    await s.writeAll(data)?;
    await s.finish()?;
    await s.readAll()
}

// relay forwards datagrams between the client (whoever is not the
// server) and the server, dropping every 11th and swapping every 7th
// with the one after it.
async fn relay(net.UdpSocket sock, int serverPort) : void ! net.NetError {
    let server = net.resolveAddr("127.0.0.1:{serverPort}")?;
    var client = net.emptyAddr();
    var count = 0;
    var heldData = List<u8>();
    var heldTo = net.emptyAddr();
    var holding = false;
    loop {
        let d = match await sock.recvFrom(50.ms) {
            Ok(d) => d,
            Err(e) => match e {
                Timeout => {
                    if holding {
                        await sock.sendTo(heldData, heldTo)?;
                        holding = false;
                    }
                    continue;
                },
                _ => { return; },
            },
        };
        let toServer = d.from.str() != server.str();
        if toServer { client = d.from; }
        let to = toServer ? server : client;
        count += 1;
        if count % 11 == 0 { continue; }
        if count % 7 == 0 && !holding {
            heldData = d.data;
            heldTo = to;
            holding = true;
            continue;
        }
        await sock.sendTo(d.data, to)?;
        if holding {
            await sock.sendTo(heldData, heldTo)?;
            holding = false;
        }
    }
}

async fn uniServer(quic.Endpoint ep) : str ! quic.QuicError {
    let c = await ep.accept(10.s)?;
    let s = await c.acceptUniStream(10.s)?;
    let text = await s.readText()?;
    let back = await c.openUniStream()?;
    await back.writeText("got {text.len} bytes on stream {s.id}")?;
    await back.finish()?;
    let e = await c.closed(10.s)?;
    "server: uni stream {s.id} said \"{text}\"; then {e.message()}"
}

async fn resetServer(quic.Endpoint ep) : str ! quic.QuicError {
    let c = await ep.accept(10.s)?;
    let s1 = await c.acceptStream(10.s)?;
    var r1 = "";
    match await s1.readAll() {
        Ok(b) => { r1 = "read {b.len()} bytes"; },
        Err(e) => { r1 = brief(e); },
    }
    let s2 = await c.acceptStream(10.s)?;
    var first = List<u8>();
    let n = await s2.read(ref first, 10)?;
    s2.stopSending(9);
    let e = await c.closed(10.s)?;
    "server: first stream: {r1}; second stream: read {n} bytes, then STOP_SENDING"
}

async fn keyServer(quic.Endpoint ep) : str ! quic.QuicError {
    let c = await ep.accept(10.s)?;
    let n = (await echoStreams(c)).or(-1);
    "server: {n} streams echoed, key updates {c.stats().keyUpdates}"
}

// idleServer times its connection's idle timeout: 300 ms, or three probe
// timeouts when those are longer (RFC 9000 10.1), as one slow RTT sample
// on a loaded machine makes them (a first sample of s gives 9 s + 75 ms),
// so the wait has room for that and the check allows it.
async fn idleServer(quic.Endpoint ep) : str ! quic.QuicError {
    let c = await ep.accept(10.s)?;
    let t0 = core.nowNanos();
    let e = await c.closed(30.s)?;
    let ms = (core.nowNanos() - t0) / 1000000;
    let limit = max(c.stats().idleTimeout.nanos / 1000000, 300);
    "server: {e.message()} after {ms >= 250 && ms < limit + 2700 ? "about 300 ms" : "{ms} ms (idle timeout {limit} ms)"}"
}

async fn failServer(quic.Endpoint ep) : str {
    match await ep.accept(1.s) {
        Ok(c) => "server: accepted (bad)",
        Err(e) => "server: {brief(e)}",
    }
}

fn main() : void ! quic.QuicError unsafe {
    let caKey = p256("ca");
    let ca = x509.selfSigned({ subject: x509.Name.cn("QUIC Test CA"), isCa: true }, caKey).expect("ca");
    var roots = x509.Roots.new();
    ref roots.add(ca);
    let key = p256("leaf");
    let cert = x509.issue({ subject: x509.Name.cn("quic.test"), dnsNames: ["localhost"], ipAddresses: ["127.0.0.1"], extKeyUsage: [x509.EKU_SERVER_AUTH] }, key.publicKey(), ca, caKey).expect("leaf");
    let ck = tls.CertifiedKey.new([cert, ca], key).expect("certified key");
    let scfg = tls.ServerConfig.new({ certs: [ck], alpn: ["echo"] }).expect("server config");
    let client = quic.ClientConfig { tls: { roots: roots, alpn: ["echo"] } };

    print("== handshake and echo");
    let ep = quic.listen("127.0.0.1:0", { tls: scfg })?;
    let srv = spawn serveEcho(ep, 2);
    let c = await quic.connect("localhost:{ep.port()}", client)?;
    let info = c.info();
    // AES-128-GCM where std.crypto runs it on AES instructions, else
    // ChaCha20-Poly1305
    let preferred = if crypto.aesInstructions() { "TLS_AES_128_GCM_SHA256" } else { "TLS_CHACHA20_POLY1305_SHA256" };
    let suite = if info.cipherSuite == preferred { "the preferred suite" } else { info.cipherSuite };
    print("client: {info.version} {suite} alpn {c.alpn()} server {info.peerCertificates[0].subject.commonName()}");
    let hello = await echo(c, "hello, quic".bytes())?;
    print("echo: {core.strFromBytes(hello.asSlice().data(), hello.len())}");

    print("== 300 streams, at most 100 open at once");
    var streams = List<quic.Stream>();
    var ok = 0;
    for i in 0..300 {
        let s = await c.openStream(10.s)?;
        await s.writeAll(pattern(100 + i, i))?;
        await s.finish()?;
        ref streams.push(s);
        // read replies as they come so the server's streams can close
        if streams.len() >= 50 {
            let first = ref streams.remove(0);
            let back = await first.readAll()?;
            if same(back, pattern(100 + i - 49, i - 49)) { ok += 1; }
        }
    }
    var k = 300 - streams.len();
    for s in streams {
        let back = await s.readAll()?;
        if same(back, pattern(100 + k, k)) { ok += 1; }
        k += 1;
    }
    ref streams.clear();
    print("streams echoed intact: {ok} of 300");

    print("== 4 MB each way");
    let big = pattern(4194304, 99);
    let t0 = core.nowNanos();
    let bigBack = await echo(c, big)?;
    print("4 MB echoed intact: {same(bigBack, big)}");

    print("== datagrams");
    print("max datagram size: {c.maxDatagramSize() >= 1000}");
    for i in 0..50 { c.sendDatagram(pattern(1000, i))?; }
    var got = 0;
    for i in 0..50 {
        match await c.recvDatagram(2.s) {
            Ok(d) => { if d.len() == 1000 { got += 1; } },
            Err(e) => { break; },
        }
    }
    print("datagrams echoed: {got >= 45 ? "45 or more" : "only {got}"} of 50");
    match c.sendDatagram(pattern(70000, 1)) {
        Ok(v) => print("70000-byte datagram: sent (bad)"),
        Err(e) => print("70000-byte datagram: {brief(e)}"),
    }
    c.close(0, "done");
    print("client: closed: {(await c.closed(5.s)?).message()}");

    print("== a second connection on the same server endpoint");
    let c2 = await quic.connect("127.0.0.1:{ep.port()}", client)?;
    let again = await echo(c2, pattern(5000, 5))?;
    print("echo on connection 2: {same(again, pattern(5000, 5))}");
    c2.close(0, "");
    match await srv {
        Ok(v) => print("server: done"),
        Err(e) => print("server: {brief(e)}"),
    }

    print("== unidirectional streams");
    let ep2 = quic.listen("127.0.0.1:0", { tls: scfg })?;
    let us = spawn uniServer(ep2);
    let c3 = await quic.connect("127.0.0.1:{ep2.port()}", client)?;
    let u = await c3.openUniStream()?;
    await u.writeText("one way")?;
    await u.finish()?;
    let ub = await c3.acceptUniStream(5.s)?;
    print("client: uni stream {ub.id} said \"{await ub.readText()?}\"");
    c3.close(3, "uni done");
    print((await us).or("server failed"));

    print("== reset and STOP_SENDING");
    let ep3 = quic.listen("127.0.0.1:0", { tls: scfg })?;
    let rs = spawn resetServer(ep3);
    let c4 = await quic.connect("127.0.0.1:{ep3.port()}", client)?;
    let r1 = await c4.openStream()?;
    await r1.writeAll(pattern(3000, 1))?;
    r1.reset(7);
    let r2 = await c4.openStream()?;
    var stop = "no error";
    for i in 0..200 {
        match await r2.writeAll(pattern(10000, i)) {
            Ok(v) => { sleep(5.ms); },
            Err(e) => {
                stop = brief(e);
                break;
            },
        }
    }
    print("client: writing on: {stop}");
    c4.close(0, "");
    print((await rs).or("server failed"));

    print("== key update");
    let ep4 = quic.listen("127.0.0.1:0", { tls: scfg })?;
    let ks = spawn keyServer(ep4);
    let c5 = await quic.connect("127.0.0.1:{ep4.port()}", client)?;
    let before = await echo(c5, pattern(20000, 1))?;
    var updated = c5.keyUpdate();
    let after = await echo(c5, pattern(20000, 2))?;
    // a second update waits for the first to be acknowledged
    let second = c5.keyUpdate();
    let after2 = await echo(c5, pattern(20000, 3))?;
    print("client: updates accepted {updated} {second}, echoes intact {same(before, pattern(20000, 1)) && same(after, pattern(20000, 2)) && same(after2, pattern(20000, 3))}, key updates {c5.stats().keyUpdates}");
    c5.close(0, "");
    print((await ks).or("server failed"));

    print("== idle timeout");
    var idleOpts = quic.Options {};
    idleOpts.idleTimeout = 300.ms;
    let ep5 = quic.listen("127.0.0.1:0", { tls: scfg, transport: idleOpts })?;
    let is = spawn idleServer(ep5);
    var idleClient = client;
    idleClient.transport.idleTimeout = 300.ms;
    let c6 = await quic.connect("127.0.0.1:{ep5.port()}", idleClient)?;
    // the idle timeout is at least three probe timeouts, which a loaded
    // machine's RTT samples can stretch past 5 s: room for that
    let e6 = await c6.closed(30.s)?;
    print("client: {e6.message()}");
    print((await is).or("server failed"));

    print("== keep-alive outlives the idle timeout");
    let ep6 = quic.listen("127.0.0.1:0", { tls: scfg, transport: idleOpts })?;
    var kaClient = idleClient;
    kaClient.transport.keepAlive = 100.ms;
    let c7 = await quic.connect("127.0.0.1:{ep6.port()}", kaClient)?;
    let sc7 = await ep6.accept(5.s)?;
    sleep(800.ms);
    print("after 800 ms: client closed {c7.isClosed()}, server closed {sc7.isClosed()}");
    c7.close(0, "");

    print("== Retry");
    let ep7 = quic.listen("127.0.0.1:0", { tls: scfg, retry: true })?;
    let rsrv = spawn serveEcho(ep7, 1);
    let c8 = await quic.connect("127.0.0.1:{ep7.port()}", client)?;
    let rb = await echo(c8, pattern(10000, 8))?;
    print("client: retried {c8.stats().retried}, echo intact {same(rb, pattern(10000, 8))}");
    c8.close(0, "");
    let ignored8 = await rsrv;

    print("== version negotiation");
    let raw = net.udpBind("127.0.0.1:0").expect("udp");
    var probe = List<u8>();
    for b in [0xc0, 0x1a, 0x2a, 0x3a, 0x4a, 8, 1, 2, 3, 4, 5, 6, 7, 8, 8, 9, 9, 9, 9, 9, 9, 9, 9] { ref probe.push(u8(b)); }
    while probe.len() < 1200 { ref probe.push(0); }
    (await raw.sendTo(probe, net.resolveAddr("127.0.0.1:{ep7.port()}").expect("addr"))).expect("send");
    match await raw.recvFrom(2.s) {
        Ok(d) => {
            let v = (int(d.data[1]) << 24) | (int(d.data[2]) << 16) | (int(d.data[3]) << 8) | int(d.data[4]);
            var lists1 = false;
            var i = 7 + int(d.data[5]) + 8;
            while i + 4 <= d.data.len() {
                if d.data[i] == 0 && d.data[i + 1] == 0 && d.data[i + 2] == 0 && d.data[i + 3] == 1 { lists1 = true; }
                i += 4;
            }
            print("Version Negotiation: version field {v}, lists version 1 {lists1}");
        },
        Err(e) => print("no Version Negotiation: {e}"),
    }

    print("== failed handshakes");
    let ep8 = quic.listen("127.0.0.1:0", { tls: scfg })?;
    let fs = spawn failServer(ep8);
    var wrongAlpn = client;
    wrongAlpn.tls.alpn = ["h3"];
    match await quic.connect("127.0.0.1:{ep8.port()}", wrongAlpn) {
        Ok(x) => print("client: connected (bad)"),
        Err(e) => print("client, no common ALPN: {brief(e)}"),
    }
    var untrusted = client;
    untrusted.tls.roots = x509.Roots.new();
    untrusted.tls.caFile = "";
    match await quic.connect("127.0.0.1:{ep8.port()}", { tls: { roots: x509.Roots.new(), alpn: ["echo"], systemRoots: false, caDir: "/nonexistent" } }) {
        Ok(x) => print("client: connected (bad)"),
        Err(e) => print("client, unknown CA: {brief(e)}"),
    }
    print(await fs);

    print("== through a relay that drops every 11th datagram and reorders");
    // lost Initial and Handshake packets are resent after probe timeouts,
    // which a loaded machine's RTT samples stretch: room for that
    var lossyOpts = quic.Options {};
    lossyOpts.handshakeTimeout = 60.s;
    let ep9 = quic.listen("127.0.0.1:0", { tls: scfg, transport: lossyOpts })?;
    let lossy = spawn serveEcho(ep9, 1);
    let rsock = net.udpBind("127.0.0.1:0").expect("relay");
    let relayTask = spawn relay(rsock, ep9.port());
    var lossyClient = client;
    lossyClient.transport.handshakeTimeout = 60.s;
    let c9 = await quic.connect("127.0.0.1:{rsock.port()}", lossyClient)?;
    let data = pattern(1048576, 42);
    let back9 = await echo(c9, data)?;
    var small = 0;
    for i in 0..20 {
        let b = await echo(c9, pattern(2000 + i, i))?;
        if same(b, pattern(2000 + i, i)) { small += 1; }
    }
    let st = c9.stats();
    print("1 MB echoed intact {same(back9, data)}, 20 small echoes intact {small}, packets lost and resent {st.packetsLost > 0}");
    c9.close(0, "");
    let ignored9 = await lossy;
    relayTask.cancel();
}
