// WebSocket over loopback: http.Server.websocket routes, ws.connect and
// connectOn, text and binary messages, ping and onPong, fragmented and
// masked frames written by hand, close codes both ways, close with and
// without a receiving task; and the SHA-1 and base64 the handshake uses.
import std.crypto;
import std.encoding.base64;
import std.net;
import std.net.http;
import std.net.ws;

fn same(view List<u8> a, view List<u8> b) : bool {
    if a.len != b.len { return false; }
    for i in 0..a.len {
        if a[i] != b[i] { return false; }
    }
    true
}

// frame builds one masked client frame: first is FIN and the opcode.
fn frame(int first, view List<u8> payload) : str {
    var b = StrBuf.new();
    ref b.writeByte(u8.wrap(first));
    ref b.writeByte(u8.wrap(128 | payload.len));
    let List<u8> mask = [1, 2, 3, 4];
    for m in mask { ref b.writeByte(m); }
    for i, c in payload { ref b.writeByte(c ^ mask[i % 4]); }
    ref b.take()
}

// receiveAll receives until the socket (the list's one) ends.
async fn receiveAll(List<ws.Socket> one) : str {
    let s = one[0];
    var n = 0;
    loop {
        match await s.recv() {
            Ok(m) => { n += 1; },
            Err(e) => { return "{n} messages, then {e}"; },
        }
    }
}

fn main() : void ! ws.WsError {
    print("base64 [{base64.encode("".bytes())}] {base64.encode("f".bytes())} {base64.encode("fo".bytes())} {base64.encode("foo".bytes())} {base64.encode("foobar".bytes())}");
    print("decode {base64.decode("Zm9vYmE=").expect("b64")} {base64.decode("Zm9vYmE").expect("b64")} url-safe {base64.decode("-_8").expect("b64")} bad {base64.decode("Zm9v!").isErr()}");
    print("sha1 abc {crypto.sha1("abc".bytes()):hex}");
    print("sha1 empty {crypto.sha1("".bytes()):hex}");
    print("sha1 448 bits {crypto.sha1("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".bytes()):hex}");
    print("accept {ws.acceptKey("dGhlIHNhbXBsZSBub25jZQ==")}");

    let closes = Chan<str>(8);
    var app = http.Server.new();
    ref app.websocket("/echo", (http.Request req, ws.Socket s) => {
        loop {
            match await s.recv() {
                Ok(m) => match m {
                    Text(t) => { let ignored = await s.send("echo: {t}"); },
                    Binary(b) => { let ignored = await s.sendBinary(b); },
                },
                Err(e) => {
                    closes.send("server saw {e}");
                    return;
                },
            }
        }
    });
    ref app.websocket("/rooms/:room", (http.Request req, ws.Socket s) => {
        let ignored = await s.send("welcome to {req.param("room") ?? "?"}");
        let done = await s.close(4000, "done");
    });
    ref app.websocket("/hosts", (http.Request req, ws.Socket s) => {
        let ignored = await s.send("hosts {req.headers.values("host").len} {req.header("host") ?? "-"}");
        loop {
            match await s.recv() {
                Ok(m) => match m {
                    Text(t) => { let ignored2 = await s.send("echo: {t}"); },
                    Binary(b) => {},
                },
                Err(e) => {
                    closes.send("server saw {e}");
                    return;
                },
            }
        }
    });
    ref app.get("/", req => http.Response.text(200, "plain page"));
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let port = l.port();
    let server = spawn app.serve(l);

    let sock = await ws.connect("ws://127.0.0.1:{port}/echo")?;
    await sock.send("hello")?;
    print("{await sock.recv()?}");
    var big = List<u8>();
    for i in 0..70000 { ref big.push(u8.wrap(i * 13)); }
    await sock.sendBinary(big)?;
    match await sock.recv()? {
        Text(t) => print("unexpected text"),
        Binary(b) => print("binary {b.len} bytes, same {same(b, big)}"),
    }
    await sock.sendBinary([0u8, 255])?;
    print("{await sock.recv()?}");
    await sock.ping("are you there")?;
    await sock.send("after ping")?;
    print("{await sock.recv()?}");
    await sock.close(1000, "bye")?;
    print("client closed {sock.isClosed()}; {closes.recv() ?? "-"}");

    let room = await ws.connect("ws://127.0.0.1:{port}/rooms/lobby")?;
    print("{await room.recv()?}");
    match await room.recv() {
        Ok(m) => print("unexpected {m}"),
        Err(e) => print("server closed: {e}"),
    }

    // frames by hand: a fragmented text message and a ping, masked
    let raw = (await net.tcpConnect("127.0.0.1:{port}")).expect("raw");
    (await raw.writeText("GET /echo HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")).expect("w");
    print("handshake: {(await raw.readLine()).expect("r")}");
    loop {
        let h = (await raw.readLine()).expect("r");
        if h.isEmpty() { break; }
        if h.startsWith("Sec-WebSocket-Accept") { print(h); }
    }
    (await raw.writeText("{frame(1, "frag".bytes())}{frame(137, "p".bytes())}{frame(0, "men".bytes())}{frame(128, "ted".bytes())}")).expect("w");
    let pong = (await raw.readExact(3)).expect("pong");
    print("pong {pong}");
    let head = (await raw.readExact(2)).expect("head");
    let text = (await raw.readExactText(int(head[1]))).expect("text");
    print("reassembled: {head} {text}");
    let List<u8> code = [3, 232];
    (await raw.writeText(frame(136, code))).expect("w");
    let closeFrame = (await raw.readExact(4)).expect("close");
    print("close reply {closeFrame}; {closes.recv() ?? "-"}");

    // a handshake over a stream connected here, with the caller's Host,
    // and pongs seen through onPong
    let pongs = Chan<str>(4);
    let own = (await net.tcpConnect("127.0.0.1:{port}")).expect("own");
    var o = ws.Options { onPong: (str p) => { pongs.send(p); } };
    ref o.headers.set("Host", "echo.test");
    let viaOwn = await ws.connectOn(own, "ws://127.0.0.1:{port}/hosts", o)?;
    print("{await viaOwn.recv()?}");
    await viaOwn.ping("beat")?;
    await viaOwn.send("x")?;
    print("{await viaOwn.recv()?}, pong {pongs.recv() ?? "-"}");
    // close with no receiving task: what comes before the peer's answer
    // is kept for recv
    await viaOwn.send("late")?;
    await viaOwn.close(1000, "done")?;
    print("after close: {await viaOwn.recv()?}");
    match await viaOwn.recv() {
        Ok(m) => print("unexpected {m}"),
        Err(e) => print("then: {e}; {closes.recv() ?? "-"}"),
    }
    // close while another task is in a receive loop: that task sees the
    // peer's answer
    let looped = await ws.connect("ws://127.0.0.1:{port}/hosts")?;
    let receiver = spawn receiveAll([looped]);
    await looped.send("one")?;
    await looped.send("two")?;
    sleep(200.ms);
    await looped.close(1000, "loop done")?;
    print("receiving task: {await receiver}; {closes.recv() ?? "-"}");

    // not a WebSocket endpoint
    match await ws.connect("ws://127.0.0.1:{port}/") {
        Ok(s) => print("unexpected socket"),
        Err(e) => print("plain page: {e}"),
    }
    match await ws.connect("http://127.0.0.1:1/echo") {
        Ok(s) => print("unexpected socket"),
        Err(e) => print("wrong scheme: {e}"),
    }
    server.cancel();
}
