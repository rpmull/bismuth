// WebTransport over HTTP/3 on loopback: CONNECTs admitted or refused per
// request with a status the server chooses (from the query's ticket and
// the route's parameters), the QUIC connection under a session on both
// sides, and session datagrams (sent with one copy) echoed intact.
import std.net;
import std.net.tls;
import std.net.quic;
import std.net.http;
import std.net.http3;
import std.crypto;
import std.crypto.x509;

fn p256(str seed) : crypto.PrivateKey { crypto.PrivateKey.P256(crypto.P256Key.fromBytes(crypto.sha256(seed.bytes())).expect("p256")) }

fn pattern(int n, int seed) : List<u8> {
    var out = List<u8>.withCapacity(n);
    for i in 0..n { ref out.push(u8.wrap(i * 31 + seed)); }
    out
}

// admitTicket admits a session with ticket "good", refuses a bad ticket
// with 403, a busy one with 429, a closed room with 503, and answers a
// status that refuses nothing sensible (42) with 500.
fn admitTicket(view http.Request req) : int {
    if (req.param("room") ?? "") == "closed" { return 503; }
    let t = req.queryParam("ticket") ?? "";
    if t == "good" { return 200; }
    if t == "busy" { return 429; }
    if t == "weird" { return 42; }
    403
}

fn notFound(ref http3.ServerRequest r) { let ignored = ref r.send(http.Response.text(404, "no\n")); }

// wtEcho tells the client what it sees of the session's QUIC connection
// on a stream of its own, then echoes datagrams until the session ends.
fn wtEcho(http3.Session s) {
    let r = wtServe(s);
    match r {
        Ok(v) => {},
        Err(e) => print("session handler: {e.message()}"),
    }
}

fn wtServe(http3.Session s) : void ! http3.H3Error {
    let qc = s.connection();
    let st = await s.openUniStream()?;
    await st.writeText("room {s.request().param("room") ?? "-"}, connection alpn {qc.alpn()}, rtt measured {qc.stats().rtt.nanos > 0}")?;
    await st.finish()?;
    loop {
        let d = match await s.recvDatagram(5.s) {
            Ok(d) => d,
            Err(e) => { return; },
        };
        s.sendDatagram(d)?;
    }
}

fn main() : void ! http3.H3Error unsafe {
    let caKey = p256("ca");
    let ca = x509.selfSigned({ subject: x509.Name.cn("H3 Test CA"), isCa: true }, caKey).expect("ca");
    var roots = x509.Roots.new();
    ref roots.add(ca);
    let key = p256("leaf");
    let cert = x509.issue({ subject: x509.Name.cn("h3.test"), dnsNames: ["localhost"], ipAddresses: ["127.0.0.1"], extKeyUsage: [x509.EKU_SERVER_AUTH] }, key.publicKey(), ca, caKey).expect("leaf");
    let scfg = tls.ServerConfig.new({ certs: [tls.CertifiedKey.new([cert, ca], key).expect("certified key")], alpn: ["h3"] }).expect("server config");

    var srv = http3.Server.new(notFound);
    ref srv.webtransport("/wt/:room", wtEcho, admitTicket);
    ref srv.webtransport("/open", wtEcho);
    let ep = quic.listen("127.0.0.1:0", { tls: scfg }).expect("listen");
    let port = ep.port();
    let task = spawn srv.serve(ep);
    let c = await http3.connect("127.0.0.1:{port}", { tls: { roots: roots, serverName: "localhost" }, http: { webtransport: true } })?;

    print("== sessions refused per request");
    for path in ["/wt/lobby?ticket=bad", "/wt/lobby?ticket=busy", "/wt/lobby?ticket=weird", "/wt/closed?ticket=good", "/nowhere?ticket=good"] {
        match await c.webtransport(path) {
            Ok(x) => print("{path}: a session (bad)"),
            Err(e) => match e {
                Refused(status) => print("{path}: refused with {status}"),
                _ => print("{path}: {e.message()}"),
            },
        }
    }

    print("== sessions admitted");
    let s = await c.webtransport("/wt/lobby?ticket=good")?;
    let qc = s.connection();
    print("client: session on a client stream {s.id() % 4 == 0}, connection alpn {qc.alpn()}, to the server's port {qc.remoteAddr().port() == port}");
    let hello = await s.acceptUniStream(5.s)?;
    print("server: \"{await hello.readText()?}\"");
    print("datagram room: {s.maxDatagramSize() > 1000}");
    var intact = 0;
    for i in 0..20 {
        let d = pattern(100 + 45 * i, i);
        s.sendDatagram(d)?;
        match await s.recvDatagram(2.s) {
            Ok(back) => { if tls.sameBytes(back, d) { intact += 1; } },
            Err(e) => {},
        }
    }
    print("datagrams echoed intact: 18 or more of 20: {intact >= 18}");
    print("none dropped from the send queue: {qc.stats().datagramsDropped == 0}");
    s.close();
    let open = await c.webtransport("/open")?;
    let hello2 = await open.acceptUniStream(5.s)?;
    print("a route without admit: \"{await hello2.readText()?}\"");
    open.close();
    c.close();
    task.cancel();
}
