// HTTP/1.1 streaming over loopback: request bodies read as they arrive
// (chunked and Content-Length, 100-continue sent when the handler reads),
// responses written as they are produced (chunked, Content-Length, SSE),
// client downloads read chunk by chunk and saved to a file, gzip decoded
// on the fly, uploads from a producer, protocol switches (a 101 and a
// CONNECT tunnel) that hand over the raw connection, pipelining,
// half-close, raw header order, request limits and client timeouts, and
// a WebSocket proxy made of a client upgrade, a server upgrade and pipe.
import std.net;
import std.net.http;
import std.net.ws;
import std.io.fs;
import std.io.compression.deflate;

fn sumOf(view List<u8> b) : int {
    var s = 0;
    for x in b { s += int(x); }
    s
}

// raw sends text on a new connection and returns everything the server
// answers until it closes.
async fn raw(int port, str text, bool halfClose = false) : str {
    let s = (await net.tcpConnect("127.0.0.1:{port}")).expect("connect");
    (await s.writeText(text)).expect("write");
    if halfClose { s.shutdown(.Write).expect("shutdown"); }
    s.setReadTimeout(5.s);
    (await s.readText()).or("(read failed)")
}

fn statusOf(str answer) : str { answer.isEmpty() ? "(nothing)" : answer.lines()[0] }

// echoServer answers one connection by sending back each line upper-cased.
async fn echoServer(net.Listener l) : void ! net.NetError {
    let c = await l.accept(5.s)?;
    loop {
        let line = match await c.readLine() {
            Ok(x) => x,
            Err(e) => { break; },
        };
        await c.writeText("{line.toUpper()}\n")?;
    }
    c.close();
}

fn main() : void ! http.HttpError {
    var big = List<u8>.withCapacity(3000000);
    for i in 0..3000000 { ref big.push(u8.wrap((i * 7) % 251)); }
    let bigCrc = deflate.crc32(big);
    var words = StrBuf.new();
    for i in 0..300 { ref words.write("word {i} and some more words\n"); }
    let wordText = ref words.take();

    var app = http.Server.new();
    app.maxBodyBytes = 100000;
    ref app.stream("POST", "/upload", req => {
        let body = req.reader();
        var total = 0;
        var sum = 0;
        for await c in body.chunks() {
            total += c.len;
            sum += sumOf(c);
        }
        let e = body.error();
        if e != null { return http.Response.text(413, "stopped after {total} bytes: {e}"); }
        http.Response.text(200, "got {total} bytes, sum {sum}, length {body.contentLength()}")
    });
    ref app.stream("POST", "/ignore", req => http.Response.text(403, "not reading that"));
    ref app.post("/buffered", req => http.Response.text(200, "buffered {req.body.len}: {req.body.sub(0, 10)}"));
    ref app.get("/countdown", req => req.stream(http.Response.new(200, "", "text/plain"), w => {
        for i in 0..5 {
            await w.writeText("{5 - i}...")?;
            await w.flush()?;
        }
        await w.writeText("liftoff")?;
    }));
    ref app.get("/sized", req => req.stream(http.Response.new(200).withHeader("Content-Length", "1000"), w => {
        for i in 0..10 { await w.writeText("0123456789".repeat(10))?; }
    }));
    ref app.get("/big", req => req.stream(http.Response.new(200, "", "application/octet-stream"), w => {
        var off = 0;
        while off < big.len {
            let k = big.len - off < 65536 ? big.len - off : 65536;
            await w.write(big.asSlice().sub(off, off + k).toList())?;
            off += k;
        }
    }));
    ref app.get("/gz", req => http.Response.text(200, wordText).gzipFor(req));
    ref app.get("/events", req => req.sse(sse => {
        await sse.comment("hello")?;
        await sse.send({ data: "first", id: "1" })?;
        await sse.send({ event: "update", data: "two\nlines", id: "2", retry: 1500 })?;
        await sse.data("third")?;
    }));
    ref app.get("/headers", req => {
        var names = List<str>();
        for h in req.headers.list { ref names.push("{h.name}={h.value}"); }
        http.Response.text(200, names.join(" | "))
    });
    ref app.get("/echo-upgrade", req => {
        if !http.hasToken(req.header("upgrade"), "x-echo") { return http.Response.text(426, "upgrade to x-echo"); }
        var head = http.Response.new(101);
        ref head.fields.add("Upgrade", "x-echo");
        ref head.fields.add("Connection", "Upgrade");
        req.upgrade(head, s => {
            loop {
                let line = match await s.readLine() {
                    Ok(x) => x,
                    Err(e) => { break; },
                };
                let ignored = await s.writeText("echo {line}\n");
            }
            let ignored2 = s.shutdown(.Write);
        })
    });
    ref app.connect(req => {
        let up = match await net.tcpConnect(req.path) {
            Ok(u) => u,
            Err(e) => { return http.Response.text(502, "cannot reach {req.path}"); },
        };
        req.tunnel(s => {
            let ignored = await http.pipe(s, up);
        })
    });
    // a WebSocket proxy: the upgrade goes upstream, its 101 comes back,
    // and the two connections are joined
    var wsApp = http.Server.new();
    ref wsApp.websocket("/echo", (http.Request req, ws.Socket s) => {
        loop {
            match await s.recv() {
                Ok(m) => match m {
                    Text(t) => { let ignored = await s.send("upstream: {t}"); },
                    Binary(b) => {},
                },
                Err(e) => { return; },
            }
        }
    });
    let wl = net.tcpListen("127.0.0.1:0").expect("listen");
    let wsPort = wl.port();
    let wsServer = spawn wsApp.serve(wl);
    ref app.get("/wsproxy", req => {
        var up = http.Request { url: "http://127.0.0.1:{wsPort}/echo" };
        for h in req.headers.list {
            if !http.eqFold(h.name, "host") { ref up.headers.add(h.name, h.value); }
        }
        let u = match await http.upgrade(up) {
            Ok(x) => x,
            Err(e) => { return http.Response.text(502, "upstream: {e}"); },
        };
        if !u.ok() { return http.Response.text(502, "upstream answered {u.response.status}"); }
        var head = http.Response.new(101);
        head.fields = u.response.fields;
        req.upgrade(head, s => {
            let ignored = await http.pipe(s, u.stream);
        })
    });
    ref app.get("/slow", req => {
        sleep(2.s);
        http.Response.text(200, "late")
    });
    ref app.get("/hop", req => http.Response.redirect("/blocked"));
    ref app.get("/blocked", req => http.Response.text(200, "should not get here"));
    ref app.get("/hello", req => http.Response.text(200, "hello {req.queryParam("n") ?? "?"}"));
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let port = l.port();
    let base = "http://127.0.0.1:{port}";
    let server = spawn app.serve(l);

    // ------------------------------------------------ streamed request bodies
    let c = http.Client.new();
    let up1 = await c.send({ method: "POST", url: "{base}/upload", upload: http.producer(w => {
        for i in 0..20 { await w.writeText("chunk {i};")?; }
    }) })?;
    print("chunked upload: {up1.status} {up1.body}");
    let up2 = await c.send({ method: "POST", url: "{base}/upload", upload: http.producer(w => {
        await w.writeText("exactly twenty bytes")?;
    }, 20) })?;
    print("sized upload: {up2.status} {up2.body}");
    let up3 = await c.post("{base}/upload", "plain body", "text/plain")?;
    print("plain body to a streamed route: {up3.body}");
    var exp = http.Request { method: "POST", url: "{base}/upload", body: "waited for 100 Continue" };
    ref exp.headers.set("Expect", "100-continue");
    print("expect 100-continue: {((await c.send(exp))?).body}");
    var rej = http.Request { method: "POST", url: "{base}/ignore", body: "x".repeat(5000) };
    ref rej.headers.set("Expect", "100-continue");
    let early = await c.send(rej)?;
    print("answered before the body: {early.status} {early.body}");
    let tooBig = await c.send({ method: "POST", url: "{base}/upload", upload: http.producer(w => {
        for i in 0..200 { await w.writeText("0123456789".repeat(100))?; }
    }) });
    match tooBig {
        Ok(r) => print("streamed upload over the limit: {r.status}"),
        Err(e) => print("streamed upload over the limit: failed ({e})"),
    }
    let after = await c.get("{base}/hello?n=after")?;
    print("client still works: {after.body}");

    // ------------------------------------------------ streamed responses
    let cd = await c.open({ url: "{base}/countdown" })?;
    print("countdown: {cd.status} chunked {cd.header("transfer-encoding")} length {cd.reader().contentLength()}");
    var pieces = List<str>();
    for await chunk in cd.reader().chunks() { ref pieces.push(http.bytesToStr(chunk)); }
    print("  read {pieces.join("")}");
    let sized = await c.open({ url: "{base}/sized" })?;
    let sr = sized.reader();
    print("sized: length {sr.contentLength()} read {((await sr.readText())?).len} done {sr.isDone()}");
    let dl = await c.open({ url: "{base}/big" })?;
    let path = "http_stream_download.tmp";
    let n = await dl.reader().saveTo(path)?;
    let saved = fs.read(path).or(List<u8>());
    print("download: {n} bytes saved, file {saved.len} bytes, same {deflate.crc32(saved) == bigCrc}");
    let ignored = fs.remove(path);
    let gz = await c.open({ url: "{base}/gz" })?;
    let gzText = await gz.reader().readText()?;
    print("gzip decoded as it streams: {gzText == wordText} encoding now {gz.header("content-encoding")}");
    var gzRaw = http.Request { url: "{base}/gz" };
    ref gzRaw.headers.set("Accept-Encoding", "gzip");
    let gr = await c.open(gzRaw)?;
    let gzBytes = await gr.reader().readAll()?;
    print("asked for gzip itself: {gr.header("content-encoding")} {gzBytes.len < wordText.len}");
    let ev = await c.open({ url: "{base}/events" })?;
    print("sse: {ev.header("content-type")} {ev.header("cache-control")}");
    var events = http.SseReader.of(ev.reader());
    for await e in events { print("  event [{e.event}] id {e.id} retry {e.retry} data {e.data.replace("\n", "|")}"); }
    print("  end, last id {events.lastEventId()}, error {events.err()}");
    let again = await c.get("{base}/hello?n=reused")?;
    print("after streamed bodies: {again.body}");

    // ------------------------------------------------ protocol switches
    var ureq = http.Request { url: "{base}/echo-upgrade" };
    ref ureq.headers.set("Upgrade", "x-echo");
    ref ureq.headers.set("Connection", "Upgrade");
    let u = await http.upgrade(ureq)?;
    print("upgrade: {u.response.status} {u.response.reason} ok {u.ok()} upgrade {u.response.header("upgrade")}");
    (await u.stream.writeText("one\ntwo\n")).expect("w");
    u.stream.shutdown(.Write).expect("half-close");
    print("  {(await u.stream.readText()).or("?").replace("\n", "|")}");
    let noUp = await http.upgrade({ url: "{base}/echo-upgrade" })?;
    print("no upgrade: {noUp.response.status} ok {noUp.ok()} {noUp.response.body}");
    let el = net.tcpListen("127.0.0.1:0").expect("listen");
    let echo = spawn echoServer(el);
    let t = await http.upgrade({ method: "CONNECT", url: base, target: "127.0.0.1:{el.port()}" })?;
    print("tunnel: {t.response.status} {t.response.reason} ok {t.ok()}");
    (await t.stream.writeText("through the tunnel\n")).expect("w");
    print("  {(await t.stream.readLine()).or("?")}");
    t.stream.close();
    (await echo).expect("echo");

    let viaProxy = (await ws.connect("ws://127.0.0.1:{port}/wsproxy")).expect("ws through the proxy");
    (await viaProxy.send("hi")).expect("send");
    match await viaProxy.recv() {
        Ok(m) => print("websocket through the proxy: {m}"),
        Err(e) => print("websocket through the proxy: {e}"),
    }
    (await viaProxy.close()).expect("close");

    // ------------------------------------------------ raw connections
    let two = await raw(port, "GET /hello?n=1 HTTP/1.1\r\nHost: x\r\n\r\nGET /hello?n=2 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n");
    print("pipelined: {two.split("HTTP/1.1 200 OK").len - 1} responses, in order {(two.find("hello 1") ?? 0) < (two.find("hello 2") ?? 0)}");
    let half = await raw(port, "GET /hello?n=half HTTP/1.1\r\nHost: x\r\n\r\n", true);
    print("half-closed client: {statusOf(half)} body {half.endsWith("hello half")}");
    let hdrs = await raw(port, "GET /headers HTTP/1.1\r\nHost: x\r\nX-B: 1\r\nx-a: 2\r\nX-B: 3\r\nCONNECTION: close\r\n\r\n");
    print("header order and case: {hdrs.lines()[hdrs.lines().len - 1]}");
    let chunkedReq = await raw(port, "POST /buffered HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\nX-Trailer: dropped\r\n\r\n");
    print("chunked request with a trailer: {chunkedReq.lines()[chunkedReq.lines().len - 1]}");
    let contLazy = (await net.tcpConnect("127.0.0.1:{port}")).expect("raw");
    (await contLazy.writeText("POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nExpect: 100-continue\r\n\r\n")).expect("w");
    print("100 when the handler reads: {(await contLazy.readLine()).or("?")}");
    (await contLazy.readLine()).expect("blank");
    (await contLazy.writeText("abcd")).expect("w");
    print("  then {(await contLazy.readLine()).or("?")}");
    contLazy.close();

    // ------------------------------------------------ limits and bad requests
    app.maxHeaderBytes = 4096;
    let limits = net.tcpListen("127.0.0.1:0").expect("listen");
    let lp = limits.port();
    var strict = app;
    strict.maxHeaderBytes = 4096;
    strict.maxHeaders = 10;
    let strictServer = spawn strict.serve(limits);
    print("long header: {statusOf(await raw(lp, "GET /hello HTTP/1.1\r\nHost: x\r\nX-Big: {"a".repeat(5000)}\r\n\r\n"))}");
    print("long target: {statusOf(await raw(lp, "GET /{"a".repeat(5000)} HTTP/1.1\r\nHost: x\r\n\r\n"))}");
    var many = StrBuf.new();
    for i in 0..12 { ref many.write("X-{i}: v\r\n"); }
    print("too many fields: {statusOf(await raw(lp, "GET /hello HTTP/1.1\r\nHost: x\r\n{ref many.take()}\r\n"))}");
    print("body over the limit: {statusOf(await raw(lp, "POST /buffered HTTP/1.1\r\nHost: x\r\nContent-Length: 999999\r\n\r\n"))}");
    print("chunked over the limit: {statusOf(await raw(lp, "POST /buffered HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n30000\r\n{"z".repeat(196608)}\r\n0\r\n\r\n"))}");
    print("both framings: {statusOf(await raw(lp, "POST /buffered HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"))}");
    print("bad length: {statusOf(await raw(lp, "POST /buffered HTTP/1.1\r\nHost: x\r\nContent-Length: 3x\r\n\r\nabc"))}");
    print("two lengths: {statusOf(await raw(lp, "POST /buffered HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\nabcd"))}");
    print("unknown coding: {statusOf(await raw(lp, "POST /buffered HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: gzip\r\n\r\n"))}");
    print("bad expectation: {statusOf(await raw(lp, "POST /buffered HTTP/1.1\r\nHost: x\r\nExpect: tea\r\nContent-Length: 1\r\n\r\nx"))}");
    print("folded field: {statusOf(await raw(lp, "GET /hello HTTP/1.1\r\nHost: x\r\nX-A: 1\r\n  2\r\n\r\n"))}");
    print("space before colon: {statusOf(await raw(lp, "GET /hello HTTP/1.1\r\nHost : x\r\n\r\n"))}");
    print("no Host: {statusOf(await raw(lp, "GET /hello HTTP/1.1\r\n\r\n"))}");
    print("HTTP/2.0 line: {statusOf(await raw(lp, "GET /hello HTTP/2.0\r\nHost: x\r\n\r\n"))}");
    print("relative target: {statusOf(await raw(lp, "GET hello HTTP/1.1\r\nHost: x\r\n\r\n"))}");
    strictServer.cancel();
    let ignored3 = await strictServer;

    // ------------------------------------------------ client timeouts and redirects
    match await c.send({ url: "{base}/slow", totalTimeout: 300.ms }) {
        Ok(r) => print("total timeout: unexpected {r.status}"),
        Err(e) => print("total timeout: {e}"),
    }
    let blocked = await c.send({ url: "{base}/hop", allowRedirect: (from, to) => to.path != "/blocked" })?;
    print("redirect refused by policy: {blocked.status} {blocked.header("location")}");
    let followed = await c.get("{base}/hop")?;
    print("followed by default: {followed.body}");
    c.close();

    wsServer.cancel();
    let ignored7 = await wsServer;
    server.cancel();
    print("server stopped: {await server}");
}
