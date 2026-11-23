// Streamed bodies on hand-built messages (#366): a Request or Response
// carries one as bodyReader, made from a file, a stream, bytes in memory,
// another message's body, or a pipe a task writes. The server sends a
// handler's response body as it reads it (Content-Length when the length
// is known, else chunked), the client sends a request's the same way, and
// Server.handle passes both through in process. Also the status texts
// that differed from hyper's.
import std.net;
import std.net.http;
import std.io.fs;

// produce writes n lines to w, then finishes the body, or fails instead
// (the body is cut short).
fn produce(http.BodyWriter w, int n, bool fail) : void ! http.HttpError {
    for i in 0..n {
        await w.writeText("line {i}\n")?;
        await w.flush()?;
    }
    if fail { return http.HttpError.Io; }
    await w.finish()?;
}

// piped is a reader of what produce writes in a task of its own: the
// writer's only copy is the task's, so the body ends, whole or cut short,
// when the task does.
fn piped(int n, bool fail) : http.BodyReader {
    let (w, r) = http.bodyPipe();
    let t = spawn produce(w, n, fail);
    t.detach();
    r
}

// feed writes text on the first connection l accepts and closes it.
async fn feed(net.Listener l, str text) : void ! net.NetError {
    let c = await l.accept(5.s)?;
    await c.writeText(text)?;
    c.close();
}

// statusLine sends a request on a new connection and returns the first
// line of the answer.
async fn statusLine(int port, str path) : str {
    let s = (await net.tcpConnect("127.0.0.1:{port}")).expect("connect");
    (await s.writeText("GET {path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")).expect("write");
    s.setReadTimeout(5.s);
    let all = (await s.readText()).or("");
    s.close();
    all.isEmpty() ? "(nothing)" : all.lines()[0]
}

fn main() : void ! http.HttpError {
    let path = "http_body_source.tmp";
    var rows = StrBuf.new();
    for i in 0..5000 { ref rows.write("row {i}\n"); }
    let content = ref rows.take();
    fs.write(path, content).expect("write the file");
    defer { let ignored = fs.remove(path); }

    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let port = l.port();
    let base = "http://127.0.0.1:{port}";

    var app = http.Server.new();
    ref app.get("/file", req => {
        match http.BodyReader.ofFile(path) {
            Ok(r) => http.Response.new(200, "", "text/plain").withReader(r),
            Err(e) => http.Response.text(404, "no file: {e}"),
        }
    });
    ref app.get("/missing", req => {
        match http.BodyReader.ofFile("no-such-file.tmp") {
            Ok(r) => http.Response.new(200).withReader(r),
            Err(e) => http.Response.text(404, "no file: {e}"),
        }
    });
    ref app.get("/pipe", req => {
        let (w, r) = http.bodyPipe();
        let t = spawn produce(w, 3, false);
        t.detach();
        http.Response.new(200, "", "text/plain").withReader(r)
    });
    ref app.get("/pipe-sized", req => {
        let (w, r) = http.bodyPipe(21);
        let t = spawn produce(w, 3, false);
        t.detach();
        http.Response.new(200, "", "text/plain").withReader(r)
    });
    ref app.get("/pipe-broken", req => {
        let (w, r) = http.bodyPipe();
        let t = spawn produce(w, 3, true);
        t.detach();
        http.Response.new(200, "", "text/plain").withReader(r)
    });
    ref app.get("/pipe-empty-fail", req => {
        let (w, r) = http.bodyPipe();
        let t = spawn produce(w, 0, true);
        t.detach();
        http.Response.new(200, "", "text/plain").withReader(r)
    });
    ref app.stream("POST", "/echo", req => http.Response.new(200, "", "application/octet-stream").withReader(req.reader()));
    ref app.stream("POST", "/count", req => {
        let body = req.reader();
        var n = 0;
        for await c in body.chunks() { n += c.len; }
        http.Response.text(200, "{n} bytes, length {req.header("content-length") ?? "-"}, coding {req.header("transfer-encoding") ?? "-"}")
    });
    // a proxy: the upstream response goes back as it is, its body unread
    ref app.get("/proxy", req => {
        match await http.open({ url: "{base}/file" }) {
            Ok(up) => up,
            Err(e) => http.Response.text(502, "upstream: {e}"),
        }
    });
    ref app.get("/status/:code", req => http.Response.text((req.param("code") ?? "500").parseInt().or(500), ""));
    let server = spawn app.serve(l);
    let c = http.Client.new();

    // ------------------------------------------------ response bodies from readers
    let f = await c.get("{base}/file")?;
    print("file: {f.status} length {f.header("content-length")} coding {f.header("transfer-encoding")} same {f.body == content}");
    let fh = await c.send({ method: "HEAD", url: "{base}/file" })?;
    print("file, HEAD: {fh.status} length {fh.header("content-length")} body {fh.body.len}");
    let miss = await c.get("{base}/missing")?;
    print("missing file: {miss.status} {miss.body}");
    let p = await c.get("{base}/pipe")?;
    print("pipe: {p.status} coding {p.header("transfer-encoding")} body {p.body.replace("\n", "|")}");
    let ps = await c.get("{base}/pipe-sized")?;
    print("pipe with a length: length {ps.header("content-length")} body {ps.body.replace("\n", "|")}");
    match await c.get("{base}/pipe-broken") {
        Ok(r) => print("pipe cut short: {r.status} {r.body.len}"),
        Err(e) => print("pipe cut short: failed ({e})"),
    }
    let pe = await c.get("{base}/pipe-empty-fail")?;
    print("pipe failing before anything: {pe.status} {pe.body.trim()}");
    let px = await c.get("{base}/proxy")?;
    print("proxied: {px.status} length {px.header("content-length")} same {px.body == content}");
    let after = await c.get("{base}/pipe")?;
    print("connection kept: {after.status} {after.body.len}");

    // ------------------------------------------------ request bodies from readers
    let fileUp = await c.send({ method: "POST", url: "{base}/count", bodyReader: http.BodyReader.ofFile(path).expect("open") })?;
    print("upload from a file: {fileUp.body}");
    let (w, r) = http.bodyPipe();
    let producer = spawn produce(w, 4, false);
    let pipeUp = await c.send({ method: "POST", url: "{base}/count", bodyReader: r })?;
    print("upload from a pipe: {pipeUp.body}");
    (await producer)?;
    let echo = await c.send({ method: "POST", url: "{base}/echo", bodyReader: http.BodyReader.ofText("echo me") })?;
    print("echo: {echo.status} length {echo.header("content-length")} {echo.body}");
    let bigEcho = await c.send({ method: "POST", url: "{base}/echo", bodyReader: http.BodyReader.ofBytes(content.bytes()) })?;
    print("echo of {content.len} bytes: same {bigEcho.body == content}");

    // ------------------------------------------------ in process (Server.handle)
    var inner = http.Server.new();
    ref inner.stream("POST", "/up", req => {
        let text = (await req.reader().readText()).or("?");
        http.Response.new(200, "", "text/plain").withReader(http.BodyReader.ofText(text.toUpper()))
    });
    let ir = inner.handle({ method: "POST", path: "/up", bodyReader: http.BodyReader.ofBytes("streamed in".bytes()) });
    print("in process: {ir.status} streamed {ir.bodyReader != null} body {ir.body.len} read {await ir.reader().readText()?}");

    // ------------------------------------------------ readers
    let t = http.BodyReader.ofText("hello");
    print("ofText: length {t.contentLength()} send {t.sendLength()}");
    let first = await t.chunk(2)?;
    print("  after {first.len} bytes: send {t.sendLength()} rest {await t.readText()?} done {t.isDone()}");
    let fr = http.BodyReader.ofFile(path).expect("open");
    print("ofFile: length {fr.contentLength()} read {(await fr.readAll()?).len} done {fr.isDone()}");
    let fl = net.tcpListen("127.0.0.1:0").expect("listen");
    let fed = spawn feed(fl, "0123456789tail");
    let s = (await net.tcpConnect("127.0.0.1:{fl.port()}")).expect("connect");
    let head = http.BodyReader.ofStream(s, 10);
    print("ofStream: length {head.contentLength()} {await head.readText()?}");
    print("  to the end: {await http.BodyReader.ofStream(s).readText()?}");
    s.close();
    (await fed).expect("feed");
    let (w2, r2) = http.bodyPipe(-1, 1);
    r2.close();
    let res = await w2.writeText("x".repeat(20000));
    print("pipe write after the reader closed: failed {res.isErr()}");
    let r3 = piped(2, true);
    let got = await r3.readAll();
    print("pipe reader of a failed writer: failed {got.isErr()} error {r3.error()}");
    let (w4, r4) = http.bodyPipe();
    await w4.writeText("partial")?;
    await w4.flush()?;
    w4.abort();
    let part = await r4.chunk()?;
    let rest4 = await r4.chunk();
    print("pipe aborted: got {http.bytesToStr(part)}, then failed {rest4.isErr()}; finish after abort failed {(await w4.finish()).isErr()}");

    // ------------------------------------------------ status texts
    print("status texts: {http.statusText(413)} | {http.statusText(422)} | {http.statusText(507)}");
    print("on the wire: {await statusLine(port, "/status/422")} | {await statusLine(port, "/status/507")} | {await statusLine(port, "/status/413")}");

    server.cancel();
    c.close();
}
