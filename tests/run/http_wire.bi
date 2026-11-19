// The HTTP client against hand-written responses (chunked, Content-Length,
// to the end of the stream, interim 1xx, folded headers, a bad status
// line), and the URL and header helpers.
import std.net;
import std.net.http;

// respond answers each connection with the next canned response, after
// reading the request head; the requests' first lines are returned.
async fn respond(net.Listener l, List<str> answers) : List<str> ! net.NetError {
    var seen = List<str>();
    for a in answers {
        let c = await l.accept(5.s)?;
        let first = await c.readLine()?;
        ref seen.push(first);
        loop {
            let h = await c.readLine()?;
            if h.isEmpty() { break; }
            if h.startsWith("X-Test") { ref seen.push(h); }
        }
        await c.writeText(a)?;
        c.close();
    }
    seen
}

// garbage answers one connection with bytes that are not TLS.
async fn garbage(net.Listener l) : void ! net.NetError {
    let c = await l.accept(5.s)?;
    await c.writeText("this is not TLS at all\r\n\r\n")?;
    c.close();
}

fn show(view http.Response r) : str {
    "{r.status} [{r.reason}] {r.body.len}:{r.body.replace("\n", "|")}"
}

fn main() : void ! http.HttpError {
    let List<str> answers = [
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nX-A: 1\r\n\r\n5\r\nhello\r\n7;ext=1\r\n, world\r\n0\r\nTrailer: x\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nbodyEXTRA",
        "HTTP/1.0 200 OK\r\n\r\nuntil the end\nof the stream",
        "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 201 Created\r\nX-Long: first\r\n  second\r\nContent-Length: 2\r\n\r\nok",
        "HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n",
        "HTTP/1.1 418\r\nContent-Length: 0\r\n\r\n",
        "SMTP ready\r\n\r\n",
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n",
    ];
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let base = "http://127.0.0.1:{l.port()}";
    let server = spawn respond(l, answers);
    var hs = http.Headers.new();
    ref hs.set("X-Test", "custom");
    let r1 = await http.send({ url: "{base}/chunked?q=1", headers: hs })?;
    print("chunked: {show(r1)} x-a={r1.header("X-A")} raw {r1.headers}");
    print("length: {show(await http.get("{base}/len")?)}");
    print("to the end: {show(await http.get("{base}/eof")?)}");
    let r4 = await http.get("{base}/interim")?;
    print("after 100: {show(r4)} folded [{r4.header("x-long")}]");
    print("no content: {show(await http.get("{base}/empty")?)}");
    print("no reason: {show(await http.get("{base}/teapot")?)}");
    print("not http: {await http.get("{base}/smtp")}");
    print("bad chunk: {await http.get("{base}/badchunk")}");
    let seen = await server;
    print("requests: {seen}");

    // errors before any connection
    print("{await http.get("ftp://example.com/x")}");
    print("{await http.get("not a url")}");
    print("{await http.get("http://:80/")}");
    let gone = net.tcpListen("127.0.0.1:0").expect("listen");
    let port = gone.port();
    gone.close();
    let refused = await http.get("http://127.0.0.1:{port}/");
    print("refused: {refused.isErr() && "{refused}".contains("Connect")}");
    // https to a server that does not speak TLS fails cleanly, with or
    // without OpenSSL on this machine
    let plain = net.tcpListen("127.0.0.1:0").expect("listen");
    let ps = spawn garbage(plain);
    let hr = await http.get("https://127.0.0.1:{plain.port()}/");
    print("https to plain: failed {hr.isErr()}");
    ps.cancel();
    let ignored = await ps;

    // URLs
    let List<str> urls = [
        "http://example.com", "HTTPS://User:Pw@Example.COM:8443/a/b?x=1&y=%20#frag",
        "http://[::1]:8080/p", "ws://h/chat?room=1", "http://h:80/x", "https://h:443",
    ];
    for text in urls {
        let u = http.parseUrl(text)?;
        print("{text} -> {u.scheme} [{u.user}] {u.host} {u.port} {u.path} [{u.query}] [{u.fragment}] = {u} hostPort {u.hostPort()}");
    }
    for bad in ["example.com", "http://", "http://h:99999/", "http://h:x/", "http://[::1/"] {
        print("{bad}: {http.parseUrl(bad).isErr()}");
    }
    let base2 = http.parseUrl("http://a/b/c/d;p?q")?;
    for r in ["g", "./g", "g/", "/g", "//g", "?y", "g?y", "#s", "..", "../g", "../..", "../../../g", "https://other/x"] {
        print("resolve {r} -> {base2.resolve(r)?}");
    }
    print("encode {http.urlEncode("a b&c=d/é~")} decode {http.urlDecode("a%20b%26c%3Dd%2F%C3%A9~")} plus {http.urlDecode("a+b", true)} bad {http.urlDecode("100%")}");
    print("query {http.parseQuery("a=1&b=x+y&c&&d=%3D")}");
    let qu = http.parseUrl("http://h/?k=v%21&k=2")?;
    print("url query param {qu.queryParam("k")}");
    var h = http.Headers.new();
    ref h.add("Set-Cookie", "a=1");
    ref h.add("set-cookie", "b=2");
    ref h.set("Content-Type", "text/plain");
    print("headers {h} get {h.get("SET-COOKIE")} values {h.values("Set-Cookie")} has {h.has("content-type")} {h.has("x")}");
    ref h.remove("set-cookie");
    print("removed {h} len {h.len()}");
    print("basic {http.basicAuth("Aladdin", "open sesame")}");
}
