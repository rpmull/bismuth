// WebSocket against RFC 6455 and RFC 7692, over loopback: the RFCs'
// example frames byte for byte (masked and unmasked text, fragments,
// ping and pong, 16- and 64-bit lengths, compressed "Hello" three ways),
// fragmentation both ways, close codes and reasons and the closing
// handshake, masking rules, UTF-8 checks (even across fragments), size
// limits, subprotocol choice and permessage-deflate end to end.
import std.net;
import std.net.http;
import std.net.ws;
import std.encoding.hex;

const RFC_KEY = "dGhlIHNhbXBsZSBub25jZQ==";

// frame builds one frame: first is FIN, RSV and opcode; masked frames use
// the RFC's key 37 fa 21 3d.
fn frame(int first, view List<u8> payload, bool masked = true) : str {
    var b = StrBuf.new();
    ref b.writeByte(u8.wrap(first));
    let m = masked ? 128 : 0;
    if payload.len < 126 {
        ref b.writeByte(u8.wrap(m | payload.len));
    } else if payload.len < 65536 {
        ref b.writeByte(u8.wrap(m | 126));
        ref b.writeByte(u8.wrap(payload.len >> 8));
        ref b.writeByte(u8.wrap(payload.len));
    } else {
        ref b.writeByte(u8.wrap(m | 127));
        for i in 0..8 { ref b.writeByte(u8.wrap(payload.len >> ((7 - i) * 8))); }
    }
    let List<u8> key = [0x37, 0xfa, 0x21, 0x3d];
    if masked { for k in key { ref b.writeByte(k); } }
    for i, c in payload { ref b.writeByte(masked ? c ^ key[i % 4] : c); }
    ref b.take()
}

fn same(view List<u8> a, view List<u8> b) : bool {
    if a.len != b.len { return false; }
    for i in 0..a.len {
        if a[i] != b[i] { return false; }
    }
    true
}

fn bytesOf(str hexText) : List<u8> { hex.decode(hexText).expect("hex") }

// handshake opens a raw connection and upgrades it, with extra header lines.
async fn handshake(int port, str path, str extra = "") : net.Stream {
    let s = (await net.tcpConnect("127.0.0.1:{port}")).expect("connect");
    s.setReadTimeout(5.s);
    (await s.writeText("GET {path} HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {RFC_KEY}\r\nSec-WebSocket-Version: 13\r\n{extra}\r\n")).expect("w");
    loop {
        let h = (await s.readLine()).expect("r");
        if h.isEmpty() { break; }
    }
    s
}

// readFrame reads one frame from the server: its first byte and payload,
// as hex ("closed" if the connection ended).
async fn readFrame(net.Stream s) : str {
    let hdr = match await s.readExact(2) {
        Ok(h) => h,
        Err(e) => { return "closed"; },
    };
    var n = int(hdr[1] & 127);
    var lenHex = "";
    if n == 126 {
        let ext = (await s.readExact(2)).expect("len");
        n = (int(ext[0]) << 8) | int(ext[1]);
        lenHex = " {hex.encode(ext)}";
    } else if n == 127 {
        let ext = (await s.readExact(8)).expect("len");
        n = 0;
        for x in ext { n = (n << 8) | int(x); }
        lenHex = " {hex.encode(ext)}";
    }
    let body = n > 0 ? (await s.readExact(n)).expect("body") : List<u8>();
    let shown = n > 16 ? "{n} bytes" : hex.encode(body);
    "{hex.encode(hdr)}{lenHex} {shown}"
}

// expectClose sends raw frames and reports the server's answer.
async fn probe(int port, str path, str frames) : str {
    let s = await handshake(port, path);
    (await s.writeText(frames)).expect("w");
    let answer = await readFrame(s);
    let after = await readFrame(s);
    s.close();
    "{answer}, then {after}"
}

// fakeServer answers one ws:// handshake with the given extra fields
// (and a correct or wrong accept key), then sends frames, then reports
// the frames the client sends back (unmasked, as hex), until it closes.
async fn fakeServer(net.Listener l, str extra, bool goodAccept, str frames) : str ! net.NetError {
    let c = await l.accept(5.s)?;
    c.setReadTimeout(5.s);
    var key = "";
    loop {
        let h = await c.readLine()?;
        if h.isEmpty() { break; }
        if h.toLower().startsWith("sec-websocket-key:") { key = h.sub(18, h.len).trim(); }
    }
    let accept = goodAccept ? ws.acceptKey(key) : "bm90IHRoZSByaWdodCBrZXk=";
    await c.writeText("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n{extra}\r\n")?;
    await c.writeText(frames)?;
    var seen = List<str>();
    loop {
        let hdr = match await c.readExact(2) {
            Ok(h) => h,
            Err(e) => { break; },
        };
        let n = int(hdr[1] & 127);
        let masked = (hdr[1] & 128) != 0;
        let key4 = masked ? await c.readExact(4)? : List<u8>();
        var body = n > 0 ? await c.readExact(n)? : List<u8>();
        if masked {
            for i in 0..n { body[i] = body[i] ^ key4[i % 4]; }
        }
        ref seen.push("{hex.encode(hdr.asSlice().sub(0, 1).toList())}{masked ? "(masked)" : "(UNMASKED)"} {hex.encode(body)}");
        if (hdr[0] & 15) == 8 { break; }
    }
    c.close();
    seen.join(", ")
}

fn main() : void ! ws.WsError {
    let seen = Chan<str>(64);
    var app = http.Server.new();
    let echo = (http.Request req, ws.Socket s) => {
        loop {
            match await s.recv() {
                Ok(m) => match m {
                    Text(t) => { let ignored = await s.send(t); },
                    Binary(b) => { let ignored = await s.sendBinary(b); },
                },
                Err(e) => {
                    seen.send("{e}");
                    return;
                },
            }
        }
    };
    ref app.websocket("/echo", echo);
    ref app.websocketWith("/small", { maxFrame: 1000, maxMessage: 3000 }, echo);
    ref app.websocketWith("/frag", { fragmentSize: 5 }, echo);
    ref app.websocketWith("/deflate", { compress: true }, echo);
    ref app.websocketWith("/proto", { protocols: ["v2", "v1"] }, (http.Request req, ws.Socket s) => {
        let ignored = await s.send("chose [{s.protocol}]");
        let ignored2 = await s.close();
    });
    ref app.get("/plain", req => http.Response.text(200, "not a socket"));
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let port = l.port();
    let server = spawn app.serve(l);

    // ------------------------------------------------ RFC 6455 5.7 examples, sent to the server
    let s = await handshake(port, "/echo");
    (await s.writeText(http.bytesToStr(bytesOf("818537fa213d7f9f4d5158")))).expect("w");
    print("masked \"Hello\" (81 85 37fa213d 7f9f4d5158) echoed as {await readFrame(s)}");
    (await s.writeText("{frame(0x01, "Hel".bytes())}{frame(0x80, "lo".bytes())}")).expect("w");
    print("fragments \"Hel\" + \"lo\" echoed as {await readFrame(s)}");
    (await s.writeText(frame(0x89, "Hello".bytes()))).expect("w");
    print("ping \"Hello\" answered with {await readFrame(s)}");
    var b256 = List<u8>();
    for i in 0..256 { ref b256.push(u8.wrap(i)); }
    (await s.writeText(frame(0x82, b256))).expect("w");
    print("256-byte binary echoed as {await readFrame(s)}");
    var b64k = List<u8>();
    for i in 0..65536 { ref b64k.push(u8.wrap(i * 3)); }
    (await s.writeText(frame(0x82, b64k))).expect("w");
    print("65536-byte binary echoed as {await readFrame(s)}");
    (await s.writeText("{frame(0x01, bytesOf("c3"))}{frame(0x80, bytesOf("a9"))}")).expect("w");
    print("\"\u{e9}\" split inside its UTF-8 bytes echoed as {await readFrame(s)}");
    (await s.writeText(frame(0x88, bytesOf("03e8627965")))).expect("w");
    print("close 1000 \"bye\" answered with {await readFrame(s)}, then {await readFrame(s)}");
    print("  server saw {seen.recv() ?? "-"}");

    // ------------------------------------------------ protocol errors close with the right code
    print("unmasked client frame: {await probe(port, "/echo", frame(0x81, "hi".bytes(), false))}; {seen.recv() ?? "-"}");
    print("reserved bit: {await probe(port, "/echo", frame(0xC1, "hi".bytes()))}");
    let _ = seen.recv();
    print("unknown opcode 3: {await probe(port, "/echo", frame(0x83, "hi".bytes()))}");
    let _ = seen.recv();
    print("ping of 126 bytes: {await probe(port, "/echo", frame(0x89, b256.asSlice().sub(0, 126).toList()))}");
    let _ = seen.recv();
    print("fragmented ping: {await probe(port, "/echo", frame(0x09, "p".bytes()))}");
    let _ = seen.recv();
    print("continuation first: {await probe(port, "/echo", frame(0x80, "x".bytes()))}");
    let _ = seen.recv();
    print("new message inside a fragmented one: {await probe(port, "/echo", "{frame(0x01, "a".bytes())}{frame(0x81, "b".bytes())}")}");
    let _ = seen.recv();
    print("invalid UTF-8: {await probe(port, "/echo", frame(0x81, bytesOf("48c028")))}; {seen.recv() ?? "-"}");
    print("bad UTF-8 in a first fragment: {await probe(port, "/echo", frame(0x01, bytesOf("41eda080")))}");
    let _ = seen.recv();
    print("close code 1005 on the wire: {await probe(port, "/echo", frame(0x88, bytesOf("03ed")))}");
    let _ = seen.recv();
    print("one-byte close: {await probe(port, "/echo", frame(0x88, bytesOf("03")))}");
    let _ = seen.recv();
    print("close reason not UTF-8: {await probe(port, "/echo", frame(0x88, bytesOf("03e8ff")))}");
    let _ = seen.recv();
    print("close 4001 (an application code): {await probe(port, "/echo", frame(0x88, bytesOf("0fa1")))}; {seen.recv() ?? "-"}");
    var big = List<u8>();
    for i in 0..1001 { ref big.push(65); }
    print("frame over maxFrame: {await probe(port, "/small", frame(0x82, big))}; {seen.recv() ?? "-"}");
    let part = big.asSlice().sub(0, 900).toList();
    print("message over maxMessage: {await probe(port, "/small", "{frame(0x02, part)}{frame(0x00, part)}{frame(0x00, part)}{frame(0x80, part)}")}");
    let _ = seen.recv();

    // ------------------------------------------------ fragmentation on the wire, from the server
    let f = await handshake(port, "/frag");
    (await f.writeText(frame(0x81, "Hello World!".bytes()))).expect("w");
    print("server fragments by 5: {await readFrame(f)} / {await readFrame(f)} / {await readFrame(f)}");
    f.close();
    let _ = seen.recv();

    // ------------------------------------------------ RFC 7692 7.2.3 compressed "Hello", three ways
    let d = await handshake(port, "/deflate", "Sec-WebSocket-Extensions: permessage-deflate; client_max_window_bits\r\n");
    (await d.writeText(frame(0xC1, bytesOf("f248cdc9c90700")))).expect("w");
    print("deflate, sync-flushed: {await readFrame(d)}");
    (await d.writeText(frame(0xC1, bytesOf("000500faff48656c6c6f00")))).expect("w");
    print("deflate, stored block: {await readFrame(d)}");
    (await d.writeText(frame(0xC1, bytesOf("f348cdc9c9070000")))).expect("w");
    print("deflate, BFINAL block: {await readFrame(d)}");
    let longText = "compress me ".repeat(100);
    (await d.writeText(frame(0x81, longText.bytes()))).expect("w");
    let back = await readFrame(d);
    print("a long message comes back compressed: {back.startsWith("c1")} ({back.sub(5, back.len)} for {longText.len})");
    d.close();
    let _ = seen.recv();
    let nd = await handshake(port, "/echo");
    (await nd.writeText(frame(0xC1, bytesOf("f248cdc9c90700")))).expect("w");
    print("RSV1 without the extension: {await readFrame(nd)}");
    nd.close();
    let _ = seen.recv();

    // ------------------------------------------------ the client end to end
    let c = await ws.connect("ws://127.0.0.1:{port}/echo", { fragmentSize: 4 })?;
    await c.sendFragmented("abcdefghij", 3)?;
    print("client fragments, server joins: {await c.recv()?}");
    await c.ping("are you there")?;
    await c.send("after ping")?;
    print("{await c.recv()?}, pong seen {c.lastPong() > 0}");
    await c.close(1000, "bye")?;
    print("client close: closed {c.isClosed()}, server saw {seen.recv() ?? "-"}");

    let z = await ws.connect("ws://127.0.0.1:{port}/deflate", { compress: true })?;
    print("deflate negotiated: {z.isCompressed()} [{z.extensions}]");
    let longer = "the quick brown fox jumps over the lazy dog. ".repeat(2000);
    await z.send(longer)?;
    match await z.recv()? {
        Text(t) => print("  long text round trip: {t == longer} ({t.len} bytes)"),
        Binary(b) => print("  unexpected binary"),
    }
    var blob = List<u8>();
    for i in 0..200000 { ref blob.push(u8.wrap((i / 7) % 13)); }
    await z.sendBinary(blob)?;
    match await z.recv()? {
        Text(t) => print("  unexpected text"),
        Binary(b) => print("  binary round trip: {b.len} bytes, same {same(b, blob)}"),
    }
    await z.send("short")?;
    print("  short message: {await z.recv()?}");
    await z.close()?;
    let _ = seen.recv();
    let plainZ = await ws.connect("ws://127.0.0.1:{port}/echo", { compress: true })?;
    print("server without deflate: compressed {plainZ.isCompressed()}");
    await plainZ.close()?;
    let _ = seen.recv();

    let p = await ws.connect("ws://127.0.0.1:{port}/proto", { protocols: ["v1", "v2"] })?;
    print("subprotocol: client sees [{p.protocol}], {await p.recv()?}");
    match await p.recv() {
        Ok(m) => print("unexpected {m}"),
        Err(e) => print("  then {e}"),
    }
    let np = await ws.connect("ws://127.0.0.1:{port}/proto", { protocols: ["v3"] })?;
    print("no common subprotocol: [{np.protocol}] {await np.recv()?}");

    match await ws.connect("ws://127.0.0.1:{port}/plain") {
        Ok(x) => print("unexpected socket"),
        Err(e) => print("not a socket: {e}"),
    }
    let plain = (await net.tcpConnect("127.0.0.1:{port}")).expect("raw");
    (await plain.writeText("GET /echo HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")).expect("w");
    print("plain GET to a socket route: {(await plain.readLine()).or("?")}");
    let badKey = (await net.tcpConnect("127.0.0.1:{port}")).expect("raw");
    (await badKey.writeText("GET /echo HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: short\r\nSec-WebSocket-Version: 13\r\n\r\n")).expect("w");
    print("bad key: {(await badKey.readLine()).or("?")}");

    // ------------------------------------------------ the client against a hand-written server
    let fl = net.tcpListen("127.0.0.1:0").expect("listen");
    let fport = fl.port();
    let t1 = spawn fakeServer(fl, "", true, "{frame(0x01, "frag".bytes(), false)}{frame(0x89, "p".bytes(), false)}{frame(0x80, "ment".bytes(), false)}");
    let c1 = await ws.connect("ws://127.0.0.1:{fport}/")?;
    print("client joins fragments around a ping: {await c1.recv()?}");
    await c1.close(1001, "going")?;
    print("  the server saw {(await t1).or("?")}");
    let t2 = spawn fakeServer(fl, "", true, frame(0x81, "hi".bytes(), true));
    let c2 = await ws.connect("ws://127.0.0.1:{fport}/")?;
    match await c2.recv() {
        Ok(m) => print("unexpected {m}"),
        Err(e) => print("masked frame from a server: {e}"),
    }
    print("  the server saw {(await t2).or("?")}");
    let t3 = spawn fakeServer(fl, "", true, frame(0x81, bytesOf("ff"), false));
    let c3 = await ws.connect("ws://127.0.0.1:{fport}/")?;
    match await c3.recv() {
        Ok(m) => print("unexpected {m}"),
        Err(e) => print("bad UTF-8 from a server: {e}"),
    }
    print("  the server saw {(await t3).or("?")}");
    let t4 = spawn fakeServer(fl, "", false, "");
    match await ws.connect("ws://127.0.0.1:{fport}/") {
        Ok(x) => print("unexpected socket"),
        Err(e) => print("wrong accept key: {e}"),
    }
    let ignored4 = await t4;
    let t5 = spawn fakeServer(fl, "Sec-WebSocket-Extensions: x-unknown\r\n", true, "");
    match await ws.connect("ws://127.0.0.1:{fport}/") {
        Ok(x) => print("unexpected socket"),
        Err(e) => print("extension not offered: {e}"),
    }
    let ignored5 = await t5;
    let t6 = spawn fakeServer(fl, "Sec-WebSocket-Protocol: chat\r\n", true, "");
    match await ws.connect("ws://127.0.0.1:{fport}/", { protocols: ["other"] }) {
        Ok(x) => print("unexpected socket"),
        Err(e) => print("subprotocol not offered: {e}"),
    }
    let ignored6 = await t6;

    // the helpers
    print("utf8: {ws.validUtf8("h\u{e9}llo \u{1F600}".cstr(), "h\u{e9}llo \u{1F600}".len)} {unsafe { ws.validUtf8(bytesOf("c0af").asSlice().data(), 2) }} {unsafe { ws.validUtf8(bytesOf("eda080").asSlice().data(), 3) }} {unsafe { ws.validUtf8(bytesOf("f4908080").asSlice().data(), 4) }}");
    print("accept {ws.acceptKey(RFC_KEY)}");
    server.cancel();
}
