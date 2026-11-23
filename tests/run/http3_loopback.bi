// HTTP/3 over loopback between this client and this server: requests
// with whole and streamed bodies both ways, 40 requests at once on one
// connection, an http.Server's routes served over HTTP/3, HEAD, 404 and
// 405, and a WebTransport session (bidirectional and unidirectional
// streams both ways, datagrams, an unknown path refused).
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

fn text(view List<u8> b) : str unsafe { core.strFromBytes(b.asSlice().data(), b.len()) }

// handle is the streaming server's handler.
fn handle(ref http3.ServerRequest r) {
    let res = serveOne(ref r);
}

fn serveOne(ref http3.ServerRequest r) : void ! http3.H3Error {
    let path = r.head.path;
    if path == "/hello" {
        return ref r.send(http.Response.text(200, "hello {r.head.method} {r.head.queryParam("name") ?? "-"} over {r.head.version}"));
    }
    if path == "/echo" {
        // the body goes back as it comes, piece by piece
        var h = http.Headers.new();
        ref h.set("content-type", r.head.header("content-type") ?? "application/octet-stream");
        (ref r.respond(200, h))?;
        var buf = List<u8>();
        loop {
            ref buf.clear();
            let n = (ref r.read(ref buf, 16384))?;
            if n == 0 { break; }
            (ref r.write(buf))?;
        }
        return ref r.finish();
    }
    if path == "/big" {
        for i in 0..32 { (ref r.write(pattern(65536, i)))?; }
        return ref r.finish();
    }
    if path == "/headers" {
        let host = r.head.header("host") ?? "-";
        return ref r.send(http.Response.text(200, "x-one={r.head.header("x-one") ?? "-"} host={host.startsWith("localhost:") ? "localhost:port" : host} connection={r.head.header("connection") ?? "-"}"));
    }
    ref r.send(http.Response.text(404, "nothing at {path}\n"))
}

// wtEcho serves a WebTransport session: echoes on a bidirectional
// stream, answers a unidirectional stream on one of its own, echoes
// datagrams, and opens a stream to the client.
fn wtEcho(http3.Session s) {
    let r = wtServe(s);
    match r {
        Ok(v) => {},
        Err(e) => print("session handler: {e.message()}"),
    }
}

fn wtServe(http3.Session s) : void ! http3.H3Error {
    let bi = await s.acceptStream(10.s)?;
    let data = await bi.readAll()?;
    await bi.writeAll(data)?;
    await bi.finish()?;
    let uni = await s.acceptUniStream(10.s)?;
    let msg = await uni.readText()?;
    let back = await s.openUniStream()?;
    await back.writeText("uni got: {msg}")?;
    await back.finish()?;
    for i in 0..3 {
        let d = await s.recvDatagram(5.s)?;
        s.sendDatagram(d)?;
    }
    let mine = await s.openStream()?;
    await mine.writeText("from the server, room {s.request().param("room") ?? "-"}")?;
    await mine.finish()?;
    let reply = await mine.readText()?;
    print("server: client answered \"{reply}\"");
    // stay until the client closes the session
    while !s.isClosed() { sleep(10.ms); }
}

async fn fetch(http3.Client c, int i) : bool ! http3.H3Error {
    let r = await c.send({ method: "POST", url: "/echo", body: "request {i}" })?;
    r.status == 200 && r.body == "request {i}"
}

fn main() : void ! http3.H3Error unsafe {
    let caKey = p256("ca");
    let ca = x509.selfSigned({ subject: x509.Name.cn("H3 Test CA"), isCa: true }, caKey).expect("ca");
    var roots = x509.Roots.new();
    ref roots.add(ca);
    let key = p256("leaf");
    let cert = x509.issue({ subject: x509.Name.cn("h3.test"), dnsNames: ["localhost"], ipAddresses: ["127.0.0.1"], extKeyUsage: [x509.EKU_SERVER_AUTH] }, key.publicKey(), ca, caKey).expect("leaf");
    let scfg = tls.ServerConfig.new({ certs: [tls.CertifiedKey.new([cert, ca], key).expect("certified key")], alpn: ["h3"] }).expect("server config");

    print("== a streaming server");
    var srv = http3.Server.new(handle);
    ref srv.webtransport("/wt/:room", wtEcho);
    let ep = quic.listen("127.0.0.1:0", { tls: scfg }).expect("listen");
    let port = ep.port();
    let st = spawn srv.serve(ep);
    let c = await http3.connect("localhost:{port}", { tls: { roots: roots }, http: { webtransport: true } })?;
    let r1 = await c.get("https://localhost:{port}/hello?name=ryan")?;
    print("GET /hello: {r1.status} {r1.header("content-type") ?? "-"} \"{r1.body}\"");
    let r2 = await c.send({ method: "HEAD", url: "/hello" })?;
    print("HEAD /hello: {r2.status} content-length {r2.header("content-length") ?? "-"} body {r2.body.len} bytes");
    let r3 = await c.get("/nowhere")?;
    print("GET /nowhere: {r3.status} \"{r3.body.trim()}\"");
    var hreq = http.Request { url: "/headers" };
    ref hreq.headers.set("X-One", "1");
    ref hreq.headers.set("Connection", "keep-alive");
    let r4 = await c.send(hreq)?;
    print("GET /headers: {r4.body}");

    print("== streaming bodies");
    var x = await c.open({ method: "PUT", url: "/echo" })?;
    var sent = List<u8>();
    for i in 0..20 {
        let piece = pattern(50000, i);
        await x.write(piece)?;
        ref sent.append(piece);
    }
    await x.finish()?;
    let resp = (ref x.response())?;
    let got = (ref x.readAll())?;
    print("PUT /echo, 1 MB in 20 pieces: {resp.status}, echoed intact {tls.sameBytes(got, sent)}");
    var big = await c.open({ url: "/big" })?;
    await big.finish()?;
    let bh = (ref big.response())?;
    var total = 0;
    var pieces = 0;
    var buf = List<u8>();
    loop {
        ref buf.clear();
        let n = (ref big.read(ref buf, 100000))?;
        if n == 0 { break; }
        total += n;
        pieces += 1;
    }
    print("GET /big: {bh.status}, {total} bytes in {pieces > 1 ? "several reads" : "one read"}");
    // the server answers without reading the body and stops it (H3_NO_ERROR):
    // the rest of the body is dropped, the answer kept
    var early = await c.open({ method: "POST", url: "/hello" })?;
    let eh = (ref early.response())?;
    sleep(100.ms);
    await early.write(pattern(1000, 1))?;
    await early.finish()?;
    print("POST /hello, the body after the answer: {eh.status} \"{text((ref early.readAll())?)}\"");

    print("== 40 requests at once");
    var tasks = List<Task<bool ! http3.H3Error>>();
    for i in 0..40 { ref tasks.push(spawn fetch(c, i)); }
    var ok = 0;
    for t in tasks {
        match await t {
            Ok(v) => { if v { ok += 1; } },
            Err(e) => print("request failed: {e.message()}"),
        }
    }
    print("answered correctly: {ok} of 40");

    print("== WebTransport");
    let s = await c.webtransport("/wt/lobby")?;
    let bi = await s.openStream()?;
    await bi.writeAll(pattern(100000, 7))?;
    await bi.finish()?;
    let biBack = await bi.readAll()?;
    print("bidirectional stream echoed intact: {tls.sameBytes(biBack, pattern(100000, 7))}");
    let uni = await s.openUniStream()?;
    await uni.writeText("one way")?;
    await uni.finish()?;
    let uniBack = await s.acceptUniStream(5.s)?;
    print("unidirectional answer: \"{await uniBack.readText()?}\"");
    print("datagram room: {s.maxDatagramSize() > 1000}");
    var echoed = 0;
    for i in 0..3 {
        s.sendDatagram("datagram {i}".bytes())?;
        match await s.recvDatagram(2.s) {
            Ok(d) => { if text(d) == "datagram {i}" { echoed += 1; } },
            Err(e) => {},
        }
    }
    print("datagrams echoed: {echoed} of 3");
    let fromServer = await s.acceptStream(5.s)?;
    let hello = await fromServer.readText()?;
    print("server-opened stream: \"{hello}\"");
    await fromServer.writeText("thanks")?;
    await fromServer.finish()?;
    sleep(100.ms);
    s.close();
    match await c.webtransport("/elsewhere") {
        Ok(x2) => print("/elsewhere: a session (bad)"),
        Err(e) => print("/elsewhere: {e.message()}"),
    }
    c.close();
    st.cancel();

    print("== an http.Server's routes over HTTP/3");
    var app = http.Server.new();
    ref app.get("/users/:id", req => http.Response.json(200, "\{\"id\": \"{req.param("id") ?? ""}\"}"));
    ref app.post("/upload", req => http.Response.text(201, "stored {req.body.len} bytes"));
    ref app.get("/streamed", req => http.Response.new(200, "", "text/plain").withReader(http.BodyReader.ofText("from a reader")));
    let ep2 = quic.listen("127.0.0.1:0", { tls: scfg }).expect("listen");
    let st2 = spawn http3.Server.routes(app).serve(ep2);
    let c2 = await http3.connect("127.0.0.1:{ep2.port()}", { tls: { roots: roots, serverName: "localhost" }, http: { webtransport: true } })?;
    let u = await c2.get("/users/42")?;
    print("GET /users/42: {u.status} {u.header("content-type") ?? "-"} {u.body}");
    let up = await c2.post("/upload", "0123456789")?;
    print("POST /upload: {up.status} {up.body}");
    let sr = await c2.get("/streamed")?;
    print("GET /streamed: {sr.status} length {sr.header("content-length") ?? "-"} {sr.body}");
    let ru = await c2.send({ method: "POST", url: "/upload", bodyReader: http.BodyReader.ofText("a reader's body") })?;
    print("POST /upload from a reader: {ru.status} {ru.body}");
    let wrong = await c2.send({ method: "DELETE", url: "/users/42" })?;
    print("DELETE /users/42: {wrong.status} allow {wrong.header("allow") ?? "-"}");
    match await c2.webtransport("/wt") {
        Ok(x3) => print("WebTransport, a server without it: a session (bad)"),
        Err(e) => print("WebTransport, a server without it: {e.message()}"),
    }
    c2.close();
    st2.cancel();
}
