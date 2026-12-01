// std.net.quic and std.net.http3 against aioquic (Python): this client
// talking to an aioquic server and an aioquic client talking to this
// server, each echoing a stream of 300 KB and a datagram, with an ECDSA
// certificate made by std.crypto.x509, over every TLS 1.3 cipher suite
// this side offers and with a Retry; then HTTP/3 requests and a
// WebTransport session (a stream and a datagram) each way. The Python it runs is BI_AIOQUIC_PYTHON, else python3; without
// one that imports aioquic it prints "skip: no aioquic", as
// tests/rt_misc.bi expects. (`pip install aioquic` gives one.)
import std.net;
import std.net.tls;
import std.net.quic;
import std.net.http;
import std.net.http3;
import std.crypto;
import std.crypto.x509;
import std.io.fs;
import std.os;
import std.os.process;

const SCRIPT = "# aioquic peers for std.net.quic's and std.net.http3's interop test.\n#   aq.py server PORT CERT KEY      echo streams and datagrams (ALPN \"echo\")\n#   aq.py client PORT CA            echo one stream, one datagram\n#   aq.py h3server PORT CERT KEY    answer HTTP/3 requests, echo WebTransport\n#   aq.py h3client PORT CA          requests and a WebTransport session\nimport asyncio, socket, sys\nfrom aioquic.asyncio import serve\nfrom aioquic.quic.connection import QuicConnection\nfrom aioquic.asyncio.protocol import QuicConnectionProtocol\nfrom aioquic.quic.configuration import QuicConfiguration\nfrom aioquic.quic.events import StreamDataReceived, DatagramFrameReceived, HandshakeCompleted\n\nclass Echo(QuicConnectionProtocol):\n    def __init__(self, *a, **k):\n        super().__init__(*a, **k)\n        self.bufs = \{}\n    def quic_event_received(self, ev):\n        if isinstance(ev, StreamDataReceived):\n            b = self.bufs.setdefault(ev.stream_id, bytearray())\n            b += ev.data\n            if ev.end_stream:\n                self._quic.send_stream_data(ev.stream_id, bytes(b), end_stream=True)\n                del self.bufs[ev.stream_id]\n                self.transmit()\n        elif isinstance(ev, DatagramFrameReceived):\n            self._quic.send_datagram_frame(ev.data)\n            self.transmit()\n\nclass Client(QuicConnectionProtocol):\n    def __init__(self, *a, **k):\n        super().__init__(*a, **k)\n        self.done = asyncio.get_event_loop().create_future()\n        self.dgram = asyncio.get_event_loop().create_future()\n        self.buf = bytearray()\n    def quic_event_received(self, ev):\n        if isinstance(ev, StreamDataReceived):\n            self.buf += ev.data\n            if ev.end_stream and not self.done.done():\n                self.done.set_result(bytes(self.buf))\n        elif isinstance(ev, DatagramFrameReceived):\n            if not self.dgram.done():\n                self.dgram.set_result(ev.data)\n\nasync def server(port, cert, key):\n    cfg = QuicConfiguration(is_client=False, alpn_protocols=[\"echo\"], max_datagram_frame_size=65536)\n    cfg.load_cert_chain(cert, key)\n    await serve(\"127.0.0.1\", port, configuration=cfg, create_protocol=Echo)\n    print(\"ready\", flush=True)\n    await asyncio.sleep(30)\n\nasync def client(port, ca):\n    # ChaCha20 first, as interop.out expects: aioquic 1.2 offers AES-128-GCM first\n    from aioquic.tls import CipherSuite\n    cfg = QuicConfiguration(is_client=True, alpn_protocols=[\"echo\"], max_datagram_frame_size=65536, server_name=\"localhost\", cipher_suites=[CipherSuite.CHACHA20_POLY1305_SHA256])\n    cfg.load_verify_locations(ca)\n    # an IPv4 socket of its own: aioquic's connect needs IPv6\n    loop = asyncio.get_running_loop()\n    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)\n    sock.bind((\"127.0.0.1\", 0))\n    transport, c = await loop.create_datagram_endpoint(lambda: Client(QuicConnection(configuration=cfg)), sock=sock)\n    c.connect((\"127.0.0.1\", port))\n    await asyncio.wait_for(c.wait_connected(), 10)\n    if True:\n        data = bytes((i * 7) & 255 for i in range(300000))\n        sid = c._quic.get_next_available_stream_id()\n        c._quic.send_stream_data(sid, data, end_stream=True)\n        c._quic.send_datagram_frame(b\"ping from aioquic\")\n        c.transmit()\n        back = await asyncio.wait_for(c.done, 10)\n        d = await asyncio.wait_for(c.dgram, 5)\n        print(\"aioquic client: stream echoed intact %s, datagram %r\" % (back == data, d), flush=True)\n        c.close()\n        await c.wait_closed()\n        transport.close()\n\n# HTTP/3 and WebTransport peers (aioquic.h3)\nfrom aioquic.h3.connection import H3Connection\nfrom aioquic.h3.events import HeadersReceived, DataReceived, WebTransportStreamDataReceived, DatagramReceived\n\nclass H3Server(QuicConnectionProtocol):\n    def __init__(self, *a, **k):\n        super().__init__(*a, **k)\n        self.h3 = H3Connection(self._quic, enable_webtransport=True)\n        self.reqs = \{}\n        self.wt = \{}\n    def quic_event_received(self, ev):\n        for e in self.h3.handle_event(ev):\n            if isinstance(e, HeadersReceived):\n                h = dict(e.headers)\n                if h.get(b\":method\") == b\"CONNECT\" and h.get(b\":protocol\") == b\"webtransport\":\n                    self.h3.send_headers(e.stream_id, [(b\":status\", b\"200\"), (b\"sec-webtransport-http3-draft\", b\"draft02\")])\n                else:\n                    self.reqs[e.stream_id] = [h, bytearray()]\n                    if e.stream_ended:\n                        self.answer(e.stream_id)\n            elif isinstance(e, DataReceived) and e.stream_id in self.reqs:\n                self.reqs[e.stream_id][1] += e.data\n                if e.stream_ended:\n                    self.answer(e.stream_id)\n            elif isinstance(e, WebTransportStreamDataReceived):\n                b = self.wt.setdefault(e.stream_id, bytearray())\n                b += e.data\n                if e.stream_ended:\n                    self._quic.send_stream_data(e.stream_id, bytes(b), end_stream=True)\n            elif isinstance(e, DatagramReceived):\n                self.h3.send_datagram(e.stream_id, e.data)\n        self.transmit()\n    def answer(self, sid):\n        h, body = self.reqs.pop(sid)\n        text = (\"aioquic h3: %s %s, %d bytes\" % (h[b\":method\"].decode(), h[b\":path\"].decode(), len(body))).encode()\n        self.h3.send_headers(sid, [(b\":status\", b\"200\"), (b\"content-type\", b\"text/plain\"), (b\"content-length\", str(len(text)).encode())])\n        self.h3.send_data(sid, text, end_stream=True)\n\nclass H3Client(QuicConnectionProtocol):\n    def __init__(self, *a, **k):\n        super().__init__(*a, **k)\n        self.h3 = H3Connection(self._quic, enable_webtransport=True)\n        self.waiting = \{}\n        self.wt = \{}\n        self.dgrams = asyncio.Queue()\n    def quic_event_received(self, ev):\n        # the echo on a WebTransport stream this client opened, read off the\n        # QUIC stream: aioquic 1.2's H3Connection does not hand it over\n        if isinstance(ev, StreamDataReceived) and ev.stream_id in self.wt:\n            w = self.wt[ev.stream_id]\n            w[0] += ev.data\n            if ev.end_stream and not w[1].done(): w[1].set_result(bytes(w[0]))\n            return\n        for e in self.h3.handle_event(ev):\n            if isinstance(e, HeadersReceived) and e.stream_id in self.waiting:\n                self.waiting[e.stream_id][0] = dict(e.headers)\n                if e.stream_ended: self.done(e.stream_id)\n            elif isinstance(e, DataReceived) and e.stream_id in self.waiting:\n                self.waiting[e.stream_id][1] += e.data\n                if e.stream_ended: self.done(e.stream_id)\n            elif isinstance(e, WebTransportStreamDataReceived):\n                w = self.wt.setdefault(e.stream_id, [bytearray(), asyncio.get_event_loop().create_future()])\n                w[0] += e.data\n                if e.stream_ended and not w[1].done(): w[1].set_result(bytes(w[0]))\n            elif isinstance(e, DatagramReceived):\n                self.dgrams.put_nowait(e.data)\n    def done(self, sid):\n        w = self.waiting[sid]\n        if not w[2].done(): w[2].set_result((w[0], bytes(w[1])))\n    async def request(self, headers, body=b\"\", end=True):\n        sid = self._quic.get_next_available_stream_id()\n        self.waiting[sid] = [None, bytearray(), asyncio.get_event_loop().create_future()]\n        self.h3.send_headers(sid, headers, end_stream=(end and not body))\n        if body: self.h3.send_data(sid, body, end_stream=end)\n        self.transmit()\n        return sid\n\nasync def h3server(port, cert, key):\n    cfg = QuicConfiguration(is_client=False, alpn_protocols=[\"h3\"], max_datagram_frame_size=65536)\n    cfg.load_cert_chain(cert, key)\n    await serve(\"127.0.0.1\", port, configuration=cfg, create_protocol=H3Server)\n    print(\"ready\", flush=True)\n    await asyncio.sleep(30)\n\nasync def h3client(port, ca):\n    cfg = QuicConfiguration(is_client=True, alpn_protocols=[\"h3\"], max_datagram_frame_size=65536, server_name=\"localhost\")\n    cfg.load_verify_locations(ca)\n    loop = asyncio.get_running_loop()\n    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)\n    sock.bind((\"127.0.0.1\", 0))\n    transport, c = await loop.create_datagram_endpoint(lambda: H3Client(QuicConnection(configuration=cfg)), sock=sock)\n    c.connect((\"127.0.0.1\", port))\n    await asyncio.wait_for(c.wait_connected(), 10)\n    auth = b\"localhost:%d\" % port\n    sid = await c.request([(b\":method\", b\"GET\"), (b\":scheme\", b\"https\"), (b\":authority\", auth), (b\":path\", b\"/hello?name=aioquic\")])\n    h, body = await asyncio.wait_for(c.waiting[sid][2], 10)\n    print(\"aioquic h3 client: GET /hello: %s %r\" % (h[b\":status\"].decode(), body), flush=True)\n    sid = await c.request([(b\":method\", b\"POST\"), (b\":scheme\", b\"https\"), (b\":authority\", auth), (b\":path\", b\"/echo\")], body=b\"x\" * 100000)\n    h, body = await asyncio.wait_for(c.waiting[sid][2], 10)\n    print(\"aioquic h3 client: POST /echo of 100000 bytes: %s, %d bytes back\" % (h[b\":status\"].decode(), len(body)), flush=True)\n    # WebTransport\n    await asyncio.sleep(0.2)\n    sid = await c.request([(b\":method\", b\"CONNECT\"), (b\":protocol\", b\"webtransport\"), (b\":scheme\", b\"https\"), (b\":authority\", auth), (b\":path\", b\"/wt/aioquic\")], end=False)\n    while c.waiting[sid][0] is None: await asyncio.sleep(0.01)\n    print(\"aioquic h3 client: WebTransport CONNECT: %s\" % c.waiting[sid][0][b\":status\"].decode(), flush=True)\n    ws = c.h3.create_webtransport_stream(sid, is_unidirectional=False)\n    c.wt[ws] = [bytearray(), asyncio.get_event_loop().create_future()]\n    c._quic.send_stream_data(ws, b\"bidi from aioquic\", end_stream=True)\n    c.h3.send_datagram(sid, b\"datagram from aioquic\")\n    c.transmit()\n    back = await asyncio.wait_for(c.wt[ws][1], 10)\n    d = await asyncio.wait_for(c.dgrams.get(), 5)\n    print(\"aioquic h3 client: WebTransport stream echoed %r, datagram %r\" % (back, d), flush=True)\n    c.close()\n    await c.wait_closed()\n    transport.close()\n\nif sys.argv[1] == \"server\":\n    asyncio.run(server(int(sys.argv[2]), sys.argv[3], sys.argv[4]))\nelif sys.argv[1] == \"h3server\":\n    asyncio.run(h3server(int(sys.argv[2]), sys.argv[3], sys.argv[4]))\nelif sys.argv[1] == \"h3client\":\n    asyncio.run(h3client(int(sys.argv[2]), sys.argv[3]))\nelse:\n    asyncio.run(client(int(sys.argv[2]), sys.argv[3]))\n";

fn p256(str seed) : crypto.PrivateKey { crypto.PrivateKey.P256(crypto.P256Key.fromBytes(crypto.sha256(seed.bytes())).expect("p256")) }

fn pattern(int n) : List<u8> {
    var out = List<u8>.withCapacity(n);
    for i in 0..n { ref out.push(u8.wrap(i * 7)); }
    out
}

fn freePort() : int ! quic.QuicError {
    let s = net.udpBind("127.0.0.1:0").expect("udp");
    let p = s.port();
    s.close();
    p
}

async fn serveEcho(quic.Endpoint ep) : str ! quic.QuicError {
    let c = await ep.accept(20.s)?;
    let info = c.info();
    let s = await c.acceptStream(10.s)?;
    let data = await s.readAll()?;
    await s.writeAll(data)?;
    await s.finish()?;
    let d = await c.recvDatagram(10.s)?;
    c.sendDatagram(d)?;
    // the client may close as soon as it has the echo
    let flushed = await s.flush(10.s);
    let e = await c.closed(10.s)?;
    "this server: {info.cipherSuite} alpn {c.alpn()}, echoed {data.len()} bytes and a datagram of {d.len()}; then {e.message()}"
}

// h3Handler answers this server's HTTP/3 requests.
fn h3Handler(ref http3.ServerRequest r) {
    let path = r.head.path;
    if path == "/echo" {
        let body = (ref r.readAll()).or(List<u8>());
        let ignored = ref r.send(http.Response.new(200, core.strFromBytes(body.asSlice().data(), body.len())));
        return;
    }
    let ignored = ref r.send(http.Response.text(200, "this server: {r.head.method} {path} name={r.head.queryParam("name") ?? "-"}"));
}

// wtEcho echoes a WebTransport session's first stream and datagram.
fn wtEcho(http3.Session s) {
    let r = wtEchoOnce(s);
}

fn wtEchoOnce(http3.Session s) : void ! http3.H3Error {
    let st = await s.acceptStream(10.s)?;
    let data = await st.readAll()?;
    await st.writeAll(data)?;
    await st.finish()?;
    let d = await s.recvDatagram(5.s)?;
    s.sendDatagram(d)?;
    sleep(500.ms);
}

fn h3Interop(str python, str dir, view x509.Roots roots, view tls.ServerConfig h3cfg) : void ! http3.H3Error {
    print("== this HTTP/3 client, aioquic's HTTP/3 server");
    let port = freePort()?;
    let child = match process.start([python, "{dir}/aq.py", "h3server", "{port}", "{dir}/cert.pem", "{dir}/key.pem"], { stdin: .pipe, stdout: .pipe, stderr: .discard }) {
        Ok(c) => c,
        Err(e) => {
            print("cannot start the aioquic server: {e}");
            return;
        },
    };
    var first = List<u8>();
    let ready = child.readStdout(ref first, 16);
    let c = await http3.connect("127.0.0.1:{port}", { tls: { roots: roots, serverName: "localhost" }, http: { webtransport: true } })?;
    let g = await c.get("/index.html")?;
    print("GET /index.html: {g.status} {g.header("content-type") ?? "-"} \"{g.body}\"");
    let p = await c.post("/upload", "x".repeat(50000))?;
    print("POST /upload: {p.status} \"{p.body}\"");
    let s = await c.webtransport("/wt")?;
    let st = await s.openStream()?;
    await st.writeText("bidi from bismuth")?;
    await st.finish()?;
    let back = await st.readText()?;
    s.sendDatagram("datagram from bismuth".bytes())?;
    let d = await s.recvDatagram(5.s)?;
    print("WebTransport: stream echoed \"{back}\", datagram \"{core.strFromBytes(d.asSlice().data(), d.len())}\"");
    c.close();
    let k = child.kill();
    let w = child.wait();

    print("== aioquic's HTTP/3 client, this HTTP/3 server");
    var srv = http3.Server.new(h3Handler);
    ref srv.webtransport("/wt/:room", wtEcho);
    let ep = quic.listen("127.0.0.1:0", { tls: h3cfg })?;
    let t = spawn srv.serve(ep);
    let out = match process.run([python, "{dir}/aq.py", "h3client", "{ep.port()}", "{dir}/ca.pem"]) {
        Ok(r) => r.stdout.trim(),
        Err(e) => "{e}",
    };
    print(out == "" ? "aioquic h3 client: (nothing)" : out);
    t.cancel();
}

fn main() : void ! quic.QuicError {
    let python = os.env("BI_AIOQUIC_PYTHON") ?? "python3";
    match process.run([python, "-c", "import aioquic"]) {
        Ok(r) => {
            if !r.status.success() {
                print("skip: no aioquic");
                return;
            }
        },
        Err(e) => {
            print("skip: no aioquic");
            return;
        },
    }
    let dir = "{os.env("TMPDIR") ?? "/tmp"}/bismuth-quic-interop-{os.pid()}";
    let made = fs.makeDir(dir);
    let caKey = p256("quic interop ca");
    let ca = x509.selfSigned({ subject: x509.Name.cn("QUIC Interop CA"), isCa: true }, caKey).expect("ca");
    let key = p256("quic interop leaf");
    let cert = x509.issue({ subject: x509.Name.cn("localhost"), dnsNames: ["localhost"], ipAddresses: ["127.0.0.1"], extKeyUsage: [x509.EKU_SERVER_AUTH] }, key.publicKey(), ca, caKey).expect("leaf");
    fs.write("{dir}/ca.pem", ca.encodePem()).expect("write");
    fs.write("{dir}/cert.pem", cert.encodePem()).expect("write");
    fs.write("{dir}/key.pem", key.encodePem()).expect("write");
    fs.write("{dir}/aq.py", SCRIPT).expect("write");
    var roots = x509.Roots.new();
    ref roots.add(ca);

    print("== this client, aioquic server");
    for suite in [tls.TLS_CHACHA20_POLY1305_SHA256, tls.TLS_AES_128_GCM_SHA256, tls.TLS_AES_256_GCM_SHA384] {
        let port = freePort()?;
        let child = match process.start([python, "{dir}/aq.py", "server", "{port}", "{dir}/cert.pem", "{dir}/key.pem"], { stdin: .pipe, stdout: .pipe, stderr: .discard }) {
            Ok(c) => c,
            Err(e) => {
                print("cannot start the aioquic server: {e}");
                return;
            },
        };
        // "ready" once it listens
        var first = List<u8>();
        let ready = child.readStdout(ref first, 16);
        var line = "";
        match await quic.connect("127.0.0.1:{port}", { tls: { roots: roots, alpn: ["echo"], serverName: "localhost", cipherSuites: [suite] } }) {
            Ok(c) => {
                let s = await c.openStream()?;
                let data = pattern(300000);
                await s.writeAll(data)?;
                await s.finish()?;
                let back = await s.readAll()?;
                c.sendDatagram("ping from bismuth".bytes())?;
                let d = await c.recvDatagram(5.s)?;
                line = "{c.info().cipherSuite}: stream echoed intact {tls.sameBytes(back, data)}, datagram \"{core.strFromBytes(d.asSlice().data(), d.len())}\"";
                c.close(0, "");
            },
            Err(e) => { line = "failed: {e.message()}"; },
        }
        print("this client: {line}");
        let k = child.kill();
        let w = child.wait();
    }

    print("== aioquic client, this server");
    let scfg = tls.ServerConfig.new({ certs: [tls.CertifiedKey.new([cert, ca], key).expect("certified key")], alpn: ["echo"] }).expect("server config");
    for retry in [false, true] {
        let ep = quic.listen("127.0.0.1:0", { tls: scfg, retry: retry })?;
        let t = spawn serveEcho(ep);
        let out = match process.run([python, "{dir}/aq.py", "client", "{ep.port()}", "{dir}/ca.pem"]) {
            Ok(r) => r.stdout.trim(),
            Err(e) => "{e}",
        };
        print("{retry ? "with Retry: " : ""}{out == "" ? "aioquic client: (nothing)" : out}");
        match await t {
            Ok(x) => print(x),
            Err(e) => print("this server: {e.message()}"),
        }
    }
    let h3cfg = tls.ServerConfig.new({ certs: [tls.CertifiedKey.new([cert, ca], key).expect("certified key")], alpn: ["h3"] }).expect("server config");
    match h3Interop(python, dir, roots, h3cfg) {
        Ok(v) => {},
        Err(e) => print("HTTP/3 failed: {e.message()}"),
    }
    let rm = process.run(["rm", "-rf", dir]);
}
