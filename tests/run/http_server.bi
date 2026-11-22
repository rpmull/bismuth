// The HTTP/1.1 server and client over loopback: routing by method and
// path pattern, request bodies, redirects, HEAD, keep-alive, concurrent
// connections and malformed requests.
import std.net;
import std.net.http;

fn main() : void ! http.HttpError {
    let arrived = Atomic<int>(0);
    var app = http.Server.new();
    app.maxBodyBytes = 1000000;
    ref app.get("/hello/:name", req => http.Response.text(200, "hi {req.param("name") ?? "?"}, x={req.queryParam("x") ?? "-"}"));
    ref app.post("/echo", req => http.Response.text(201, "{req.method} {req.body.len} {req.header("content-type") ?? "-"}").withHeader("X-Seen", req.body.sub(0, 5)));
    ref app.put("/echo", req => http.Response.text(200, "put {req.body}"));
    ref app.patch("/echo", req => http.Response.text(200, "patch {req.body}"));
    ref app.delete("/echo", req => http.Response.new(204));
    ref app.post("/form", req => http.Response.text(200, "{req.form()}"));
    ref app.get("/old", req => http.Response.redirect("/hello/moved?x=1"));
    ref app.post("/see-other", req => http.Response.redirect("/hello/after-post", 303));
    ref app.get("/loop", req => http.Response.redirect("loop"));
    ref app.get("/files/*", req => http.Response.text(200, "file [{req.param("*") ?? ""}]"));
    ref app.get("/remote", req => http.Response.text(200, req.remote));
    ref app.get("/json", req => http.Response.json(200, "{{\"ok\": true}}"));
    // answers once two requests are inside handlers at the same time
    ref app.get("/together", req => {
        arrived.add(1);
        var waited = 0;
        while arrived.load() < 2 && waited < 5000 {
            sleep(5.ms);
            waited += 5;
        }
        http.Response.text(200, arrived.load() >= 2 ? "together" : "alone")
    });
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let base = "http://127.0.0.1:{l.port()}";
    let server = spawn app.serve(l);

    let r = await http.get("{base}/hello/ryan?x=a%20b")?;
    print("{r.status} {r.reason} [{r.body}] {r.header("content-type")} {r.header("Content-Length")} ok {r.ok()}");
    let p = await http.post("{base}/echo", "data and more", "text/plain")?;
    print("{p.status} {p.body} x-seen={p.header("x-seen")}");
    let pu = await http.put("{base}/echo", "x")?;
    let pa = await http.patch("{base}/echo", "y")?;
    print("{pu.body}, {pa.body}");
    let d = await http.delete("{base}/echo")?;
    print("delete {d.status} [{d.body}] {d.header("content-length")}");
    let h = await http.head("{base}/hello/a")?;
    print("head {h.status} [{h.body}] length {h.header("content-length")}");
    let f = await http.post("{base}/form", http.formEncode([http.Header { name: "a b", value: "1&2" }, http.Header { name: "c", value: "" }]), "application/x-www-form-urlencoded")?;
    print("form {f.body}");
    let j = await http.get("{base}/json")?;
    print("json {j.body} {j.header("content-type")}");

    // redirects
    let rd = await http.get("{base}/old")?;
    print("redirected to {rd.url.sub(rd.url.find("/hello") ?? 0, rd.url.len)}: {rd.body}");
    let so = await http.post("{base}/see-other", "payload", "text/plain")?;
    print("303 after POST: {so.status} {so.body}");
    let stay = await http.send({ url: "{base}/old", maxRedirects: 0 })?;
    print("not followed: {stay.status} {stay.header("location")}");
    match await http.get("{base}/loop") {
        Ok(x) => print("unexpected {x.status}"),
        Err(e) => print("loop: {e.isTooMany()}"),
    }

    // no route, wrong method, wildcard
    let nf = await http.get("{base}/nope")?;
    let na = await http.post("{base}/hello/x", "", "text/plain")?;
    print("{nf.status} {nf.body.trim()}; {na.status} allow {na.header("allow")}");
    print("{(await http.get("{base}/files/a/b.txt")?).body} {(await http.get("{base}/files/")?).body}");

    // a large body, and one over the server's limit
    let big = "0123456789".repeat(50000);
    let pb = await http.post("{base}/echo", big, "text/plain")?;
    print("big: {pb.status} {pb.body}");
    let tooBig = await http.post("{base}/echo", big.repeat(3), "text/plain")?;
    print("too big: {tooBig.status}");

    // keep-alive: one Client reuses its connection
    let c = http.Client.new();
    var remotes = List<str>();
    for i in 0..3 { ref remotes.push((await c.get("{base}/remote")?).body); }
    print("kept alive: {remotes[0] == remotes[1] && remotes[1] == remotes[2]}");
    let other = await http.get("{base}/remote")?;
    print("one-shot uses another: {other.body != remotes[0]}");
    c.close();

    // two connections served at once
    let t1 = spawn http.get("{base}/together");
    let t2 = spawn http.get("{base}/together");
    let r1 = (await t1)?;
    let r2 = (await t2)?;
    print("concurrent: {r1.body} {r2.body}");

    // raw requests: 100-continue, HTTP/1.0, garbage
    let s = (await net.tcpConnect("127.0.0.1:{l.port()}")).expect("raw");
    (await s.writeText("POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nExpect: 100-continue\r\n\r\n")).expect("w");
    print("interim: {(await s.readLine()).expect("r")}");
    (await s.readLine()).expect("r");
    (await s.writeText("hello")).expect("w");
    print("final: {(await s.readLine()).expect("r")}");
    s.close();
    let s10 = (await net.tcpConnect("127.0.0.1:{l.port()}")).expect("raw");
    (await s10.writeText("GET /hello/old HTTP/1.0\r\n\r\n")).expect("w");
    let all = (await s10.readText()).expect("r");
    print("1.0: {all.lines()[0]} closes {all.contains("Connection: close")} body {all.endsWith("hi old, x=-")}");
    let bad = (await net.tcpConnect("127.0.0.1:{l.port()}")).expect("raw");
    (await bad.writeText("NONSENSE\r\n\r\n")).expect("w");
    print("garbage: {((await bad.readText()).expect("r")).lines()[0]}");

    server.cancel();
    print("server stopped: {await server}");

    // limits switched off (0), the raw path, and whether a request can be
    // upgraded
    var open = http.Server.new();
    open.maxBodyBytes = 0;
    open.maxConnections = 0;
    open.idleTimeout = 0.s;
    ref open.get("/raw/*", req => http.Response.text(200, "{req.path} | {req.rawPath} | upgradable {req.canUpgrade()}"));
    ref open.post("/size", req => http.Response.text(200, "{req.body.len}"));
    let l2 = net.tcpListen("127.0.0.1:0").expect("listen");
    let st2 = spawn open.serve(l2);
    let base2 = "http://127.0.0.1:{l2.port()}";
    let rp = await http.get("{base2}/raw/a%2Fb%20c")?;
    print("raw path: {rp.body}");
    print("called directly: {open.handle(http.Request { url: "/raw/x", path: "/raw/x" }).body}");
    var huge = StrBuf.new();
    for i in 0..17000 { ref huge.write("0123456789".repeat(100)); }
    let sized = await http.post("{base2}/size", ref huge.take())?;
    print("17 MB body without a limit: {sized.status} {sized.body}");
    let idle = (await net.tcpConnect("127.0.0.1:{l2.port()}")).expect("raw");
    for i in 0..2 {
        if i > 0 { sleep(300.ms); }
        (await idle.writeText("GET /raw/idle HTTP/1.1\r\nHost: x\r\n\r\n")).expect("w");
        print("idle without a limit, request {i + 1}: {await rawAnswer(idle)}");
    }
    idle.close();
    st2.cancel();
}

// rawAnswer reads one response with a Content-Length: its status line and body.
async fn rawAnswer(net.Stream s) : str {
    let status = (await s.readLine()).expect("status");
    var n = 0;
    loop {
        let h = (await s.readLine()).expect("header");
        if h.isEmpty() { break; }
        if h.toLower().startsWith("content-length:") { n = h.sub(15, h.len).trim().parseInt().or(0); }
    }
    "{status} {(await s.readExactText(n)).expect("body")}"
}

impl http.HttpError {
    fn isTooMany(view self) : bool {
        match self {
            TooManyRedirects(u) => true,
            _ => false,
        }
    }
}
