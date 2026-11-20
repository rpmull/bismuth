// gzip Content-Encoding over loopback: the client asks for gzip and
// decodes it, a handler gzips with gzipFor, and a client that sets its own
// Accept-Encoding gets the encoded body as sent.
import std.net;
import std.net.http;
import std.io.compression.deflate;
import std.io.compression.gzip;

// canned answers one connection with a raw response.
async fn canned(net.Listener l, str answer) : void ! net.NetError {
    let c = await l.accept(5.s)?;
    loop {
        let h = await c.readLine()?;
        if h.isEmpty() { break; }
    }
    await c.writeText(answer)?;
    c.close();
}

fn bodyStr(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.writeByte(x); }
    ref s.take()
}

fn main() : void ! http.HttpError {
    var long = StrBuf.new();
    for i in 0..400 { ref long.write("line {i}: the same words again and again\n"); }
    let text = ref long.take();
    var app = http.Server.new();
    ref app.get("/text", req => http.Response.text(200, text).gzipFor(req));
    ref app.get("/short", req => http.Response.text(200, "too short to bother").gzipFor(req));
    ref app.get("/encoding", req => http.Response.text(200, req.header("accept-encoding") ?? "none"));
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let base = "http://127.0.0.1:{l.port()}";
    let server = spawn app.serve(l);

    let ae = await http.get("{base}/encoding")?;
    print("client sends Accept-Encoding: {ae.body}");
    let r = await http.get("{base}/text")?;
    print("decoded: {r.body.len} bytes, same {r.body == text}, Content-Encoding {r.header("content-encoding")}, Vary {r.header("vary")}");
    let s = await http.get("{base}/short")?;
    print("short: {s.body}, Content-Encoding {s.header("content-encoding")}");
    var hs = http.Headers.new();
    ref hs.set("Accept-Encoding", "gzip");
    let raw = await http.send({ url: "{base}/text", headers: hs })?;
    let gz = raw.body.bytes();
    print("as sent: Content-Encoding {raw.header("content-encoding")}, gzip {gzip.isGzip(gz)}, smaller {gz.len < text.len}");
    print("by hand: same {bodyStr(gzip.decompress(gz).expect("gunzip")) == text}");
    var id = http.Headers.new();
    ref id.set("Accept-Encoding", "identity, gzip;q=0");
    let plain = await http.send({ url: "{base}/text", headers: id })?;
    print("gzip;q=0: Content-Encoding {plain.header("content-encoding")}, same {plain.body == text}");
    server.cancel();
    print("server stopped: {await server}");

    // "deflate" means zlib-wrapped data; a corrupt body is a bad response
    let z = deflate.compress("zlib wrapped".bytes(), 6, deflate.Format.Zlib);
    let answers = [
        "HTTP/1.1 200 OK\r\nContent-Encoding: deflate\r\nContent-Length: {z.len}\r\n\r\n{bodyStr(z)}",
        "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 12\r\n\r\nnot gzip!!!!",
    ];
    for a in answers {
        let cl = net.tcpListen("127.0.0.1:0").expect("listen");
        let t = spawn canned(cl, a);
        match await http.get("http://127.0.0.1:{cl.port()}/") {
            Ok(resp) => print("deflate: {resp.body}"),
            Err(e) => print("corrupt: {e}"),
        }
        (await t).expect("canned");
    }
}
