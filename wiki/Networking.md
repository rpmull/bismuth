# Networking

Networking is in the standard library, at several levels. Use the highest
one that fits:

| Level | Module | For |
|---|---|---|
| Typed messages | `net.listen` / `net.connect` | game state, RPC between your own programs: send structs, receive structs |
| HTTP and WebSocket | `std.net.http`, `std.net.ws` | web APIs, dashboards, browsers, other services |
| TLS | `std.net.tls` (also `net.tls` after `import std.net;`) | encrypting any stream |
| Byte streams and datagrams | `net.tcpConnect`, `net.tcpListen`, `net.udpBind` | your own protocols |
| Compression | `std.io.compression.lz4` | message bodies, save files |
| | `std.io.compression.gzip`, `.zlib`, `.deflate` | files and HTTP bodies; see [Compression and images](Compression-and-Images.md) |

Every socket operation is `async` and must be awaited (or spawned). Every
wait can time out and stops promptly when its task is cancelled. See
[Concurrency](Concurrency.md) for the task model.

Each module has its own error type (`net.NetError`, `http.HttpError`,
`ws.WsError`). A program that uses several declares one error enum that
absorbs them, so `?` works everywhere:

```bismuth
import std.net;
import std.net.http;
import std.net.ws;

enum AppError { from net.NetError, from http.HttpError, from ws.WsError, from DecodeError }

fn main() : void ! AppError { /* ... */ }
```

## Typed messages

Send a struct, receive a struct. Packed structs go over the wire as their
exact bytes; other types use a generated binary encoding (strings, lists,
nested structs, enums and nullables all work). There's no serializer to
write.

```bismuth
import std.net;

struct PlayerState packed(be) {
    u16  id;
    vec3 pos;
}

async fn gameServer(int expect) : int ! net.NetError {
    var server = net.listen("127.0.0.1:7790")?;
    var got = 0;
    for await msg in server.messages<PlayerState>() {
        print("server: player {msg.id} at {msg.pos.xz}");
        got += 1;
        if got == expect { break; }
    }
    got
}

fn main() : void ! net.NetError {
    let server = spawn gameServer(2);
    sleep(100.ms);                                   // let it start listening
    let conn = await net.connect("127.0.0.1:7790")?;
    await conn.send(PlayerState { id: 1, pos: vec3(1, 0, 2) })?;
    await conn.send(PlayerState { id: 2, pos: vec3(5, 0, 5) })?;
    print("server saw {(await server)?} messages");
}
```

```
server: player 1 at (1.0, 2.0)
server: player 2 at (5.0, 5.0)
server saw 2 messages
```

Options are one struct literal, and every field has a default:

```bismuth
let server = net.listen(":7777", {
    proto:      .udp,
    reliable:   true,       // ordered, acknowledged UDP
    maxClients: 32,
    compress:   .lz4,
})?;
```

| API | |
|---|---|
| `net.listen(addr, opts) : Server` | `messages<T>()` (an async stream), `receive<T>`, `broadcast(msg)`, `accept`, `port` |
| `net.connect(addr, opts) : Conn` | `send(msg)`, `recv<T>()`, `request<T>(msg)` |
| `ListenOptions` | `proto` (`.tcp` / `.udp`), `reliable`, `compress`, `maxClients`, `timeoutMs`, ... |

Listening on an empty host (`":7777"`) takes IPv6 and IPv4 on one socket
where the OS allows it.

**Over TCP**, each message carries a 4-byte length prefix. **Over UDP**, a
message is one datagram. **Reliable UDP** (`reliable: true` on both sides)
numbers and acknowledges each message and resends it every 25 ms (backing
off to 250 ms) until acked or `timeoutMs` passes; receivers drop
duplicates and stale messages, so messages arrive once and in order. `send`
and `broadcast` return once the message is acknowledged, and acks go out
while the receiving side reads, so keep reading while a peer may send.
**lz4** (`compress: .lz4` on both sides) compresses each message body.

The exact wire format is in
[`docs/stdlib.md`](../docs/stdlib.md#wire-format-coreencode--net), so other
languages can speak it.

## HTTP

### Client

```bismuth
import std.net.http;

fn main() : void ! http.HttpError {
    let r = await http.get("https://example.com/")?;
    print("{r.status} {r.reason}, {r.body.len} bytes, type {r.header("content-type") ?? "-"}");
}
```

| Call | |
|---|---|
| `http.get(url)`, `head`, `delete` | one request |
| `http.post(url, body, contentType)`, `put`, `patch` | with a body |
| `http.send(Request { method, url, headers, body, timeout, maxRedirects, tlsOptions, proxy })` | full control |
| `http.Client.new()` | the same methods on a client that keeps connections alive |

The client speaks HTTP/1.1 over `http://` and `https://`, reads
`Content-Length`, chunked and close-delimited bodies, follows redirects up
to `maxRedirects` (303, and 301/302 after a POST, become GET; credentials
are dropped across hosts), and can go through an HTTP proxy (with CONNECT
for https). A `Client` retries once on a fresh connection when a kept-alive
one turns out to be closed.

Helpers: `http.parseUrl`, `urlEncode`, `urlDecode`, `parseQuery`,
`formEncode`, `basicAuth`, and `Response.ok()`.

### Server

```bismuth
import std.net;
import std.net.http;

enum AppError { from net.NetError, from http.HttpError }

fn main() : void ! AppError {
    var app = http.Server.new();
    ref app.get("/hello/:name", req => http.Response.text(200, "hi {req.param("name") ?? "?"}"));
    ref app.post("/echo", req => http.Response.json(200, "{{\"len\": {req.body.len}}}"));

    let l = net.tcpListen("127.0.0.1:0")?;           // port 0: any free port
    let base = "http://127.0.0.1:{l.port()}";
    let server = spawn app.serve(l);                 // stops when this task is cancelled

    let r = await http.get("{base}/hello/ryan")?;
    print("{r.status} {r.body}");
    let p = await http.post("{base}/echo", "some data", "text/plain")?;
    print("{p.status} {p.body} {p.header("content-type") ?? "-"}");
    let missing = await http.get("{base}/nope")?;
    print("{missing.status}");
}
```

```
200 hi ryan
200 {"len": 9} application/json
404
```

For a long-running server, `await app.listen(":8080")?;` instead.

- **Routes**: `get` `post` `put` `delete` `patch` `any`, or
  `route(method, pattern, handler)`. Patterns are literal segments, `:name`
  segments (`req.param("name")`) and a trailing `*` (`req.param("*")`).
- **Requests**: `method`, `path`, `body`, `remote`, `header(name)`,
  `param`, `queryParam`, `form()`.
- **Responses**: `Response.text`, `html`, `json`, `new(status)`,
  `redirect(location, status = 302)`, `.withHeader(name, value)`.
- **Serving**: `listen(addr)`, `serve(listener)`, `serveTls(listener, cfg)`,
  or `http.serve(addr, handler)` for a single handler.
- The server answers 400, 404, 405 (with `Allow`), 408 and 413 itself,
  supports keep-alive and `Expect: 100-continue`, serves each connection on
  its own task up to `maxConnections`, and limits bodies to `maxBodyBytes`.
  Braces in a string are written `{{` and `}}`, as in the JSON above.

The client sends `Accept-Encoding: gzip` and decodes gzip bodies, so
`resp.body` is plain text; set `Accept-Encoding` yourself to get the body
as sent. A handler gzips its answer with `.gzipFor(req)`, which does so
only when the client accepts gzip and the body is at least 1 KiB:

```bismuth
ref app.get("/report", req => http.Response.text(200, bigReport()).gzipFor(req));
```

Not supported yet: HTTP/2, cookies, streaming bodies (a body is read
whole into memory), and recovering from a panic in a handler. See the
[Roadmap](Roadmap.md).

## WebSocket

Servers add WebSocket routes to an `http.Server`; clients use `ws.connect`
with `ws://` or `wss://`.

```bismuth
import std.net;
import std.net.http;
import std.net.ws;

enum AppError { from net.NetError, from ws.WsError }

fn main() : void ! AppError {
    var app = http.Server.new();
    ref app.websocket("/echo", (http.Request req, ws.Socket s) => {
        loop {
            match await s.recv() {
                Ok(m) => match m {
                    Text(t) => { let sent = await s.send("echo: {t}"); },
                    Binary(b) => { let sent = await s.sendBinary(b); },
                },
                Err(e) => { return; },             // closed or failed
            }
        }
    });
    let l = net.tcpListen("127.0.0.1:0")?;
    let server = spawn app.serve(l);

    let sock = await ws.connect("ws://127.0.0.1:{l.port()}/echo")?;
    await sock.send("hello")?;
    match await sock.recv()? {
        Text(t) => print(t),
        Binary(b) => print("{b.len()} bytes"),
    }
    await sock.close(1000, "bye")?;
}
```

```
echo: hello
```

`Socket`: `send(text)`, `sendBinary(bytes)`, `recv() : Message` (`Text` or
`Binary`), `ping`, `close(code, reason)`, `isClosed`. `ws.Options` sets
subprotocols, extra headers, a timeout, TLS options, a proxy and a maximum
message size. The handshake's SHA-1 and base64 are in `std.crypto` and
`std.encoding.base64` ([Hashing, encryption, signatures, random numbers and UUIDs](Hashing-and-Random.md)).

## TLS

TLS 1.3 and 1.2 are **written in Bismuth**, client and server, on
`std.crypto` and `std.crypto.x509`: no OpenSSL is loaded, so the same
program works on every machine, with no library to install.

```bismuth
let s = await net.tls.connect("example.com:443")?;      // a net.Stream, encrypted
await s.writeText("GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")?;
print(await s.readLine()?);
```

- `tls.connect(addr, Options { verify, caFile, caDir, roots, systemRoots, verifier, serverName, alpn, certFile, keyFile, clientCert, minVersion, maxVersion, timeout })`
- `tls.client(stream, host, opts)` upgrades a connected stream (STARTTLS-style).
- `tls.serverConfig(certFile, keyFile)` (or `serverConfigPem`, or
  `ServerConfig.new({ certs, resolve, alpn, clientAuth, clientRoots })`)
  then `cfg.accept(stream)` for servers, or `app.serveTls(listener, cfg)`
  for HTTPS. `cfg.setCertificate(...)` swaps in a renewed certificate
  without a restart; several `certs` are picked by the client's SNI name.
- `tls.info(stream)` tells the version, cipher suite, ALPN protocol and
  the peer's certificates.

Clients verify the certificate chain against the operating system's trust
store (the Linux CA bundle, the macOS keychain's anchors, the Windows ROOT
store; `SSL_CERT_FILE` and `SSL_CERT_DIR` override it) and the host name or
IP address. `tls.Verifier.pinned([spkiSha256])` trusts a known key instead,
for machines with self-signed certificates:

```bismuth
let peer = await tls.connect("mesh-7:8443", { verifier: tls.Verifier.pinned([pin]) })?;
```

Certificates for tests and private CAs can be made in code with
`std.crypto.x509` (`selfSigned`, `issue`, `csr`); see the
[reference](../docs/stdlib.md#tls) for everything TLS supports.

## Byte streams, datagrams and DNS

For your own protocols:

```bismuth
import std.net;

async fn serveOne(net.Listener l) : void ! net.NetError {
    let c = await l.accept(2.s)?;
    let line = await c.readLine()?;
    await c.writeText("pong ({line})\n")?;
    c.close();
}

fn main() : void ! net.NetError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let peer = spawn serveOne(l);
    let s = await net.tcpConnect("127.0.0.1:{l.port()}", 2.s)?;
    await s.writeText("ping\n")?;
    print("reply: {await s.readLine()?}");
    s.close();

    let a = net.udpBind("127.0.0.1:0")?;
    let b = net.udpBind("127.0.0.1:0")?;
    await a.sendTo("hi there".bytes(), net.resolveAddr("127.0.0.1:{b.port()}")?)?;
    let d = await b.recvFrom(1.s)?;
    print("udp: {d.data.len()} bytes");

    let ips = await net.lookup("localhost")?;
    print("localhost has {ips.len()} address(es)");
}
```

| Type | Methods |
|---|---|
| `Stream` (from `tcpConnect`, `accept`, `tls.connect`) | `read` `readExact` `readLine` `readAll` `readText` `write` `writeAll` `writeText` `waitReadable` `setTimeout` `setReadTimeout` `setWriteTimeout` `setNoDelay` `setKeepAlive` `shutdown` `localAddr` `peerAddr` `isTls` `close` |
| `Listener` (from `tcpListen`) | `accept(timeout)` `port` `localAddr` `close` |
| `UdpSocket` (from `udpBind`) | `sendTo(bytes, Addr)` `recvFrom(timeout) : Datagram` `setBroadcast` `port` |
| Names | `lookup(host) : List<str>` (IPv4 and IPv6), `resolveAddr(addr) : Addr` (`ip` `port` `isV6`) |

Sockets are non-blocking underneath; every wait polls in slices of at most
50 ms so cancellation and timeouts take effect promptly (`0.s` means no
limit). A `Stream`, `Listener` or `UdpSocket` is a handle: copies share the
socket, which closes on `close()` or when the last copy is dropped.

## lz4

```bismuth
import std.io.compression.lz4;

fn main() : void ! DecodeError {
    let input = "abcabcabcabcabcabcabcabcabcabcabcabc".bytes();
    let packed = lz4.compress(input);
    let back = lz4.decompress(packed, input.len())?;    // you pass the original size
    print("{input.len()} -> {packed.len()} -> {back.len()} bytes");
}
```

```
36 -> 13 -> 36 bytes
```

`lz4.maxCompressedSize(n)` gives the worst-case output size.
