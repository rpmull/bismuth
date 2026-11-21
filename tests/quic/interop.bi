// std.net.quic against aioquic (Python): this client talking to an
// aioquic server and an aioquic client talking to this server, each
// echoing a stream of 300 KB and a datagram, with an ECDSA certificate
// made by std.crypto.x509, over every TLS 1.3 cipher suite this side
// offers. The Python it runs is BI_AIOQUIC_PYTHON, else python3; without
// one that imports aioquic it prints "skip: no aioquic", as
// tests/rt_misc.bi expects. (`pip install aioquic` gives one.)
import std.net;
import std.net.tls;
import std.net.quic;
import std.crypto;
import std.crypto.x509;
import std.io.fs;
import std.os;
import std.os.process;

const SCRIPT = "# aioquic echo peer for std.net.quic's interop test.\n#   aq.py server PORT CERT KEY      echo streams and datagrams (ALPN \"echo\")\n#   aq.py client PORT CA            echo one stream, one datagram\nimport asyncio, socket, sys\nfrom aioquic.asyncio import serve\nfrom aioquic.quic.connection import QuicConnection\nfrom aioquic.asyncio.protocol import QuicConnectionProtocol\nfrom aioquic.quic.configuration import QuicConfiguration\nfrom aioquic.quic.events import StreamDataReceived, DatagramFrameReceived, HandshakeCompleted\n\nclass Echo(QuicConnectionProtocol):\n    def __init__(self, *a, **k):\n        super().__init__(*a, **k)\n        self.bufs = \{}\n    def quic_event_received(self, ev):\n        if isinstance(ev, StreamDataReceived):\n            b = self.bufs.setdefault(ev.stream_id, bytearray())\n            b += ev.data\n            if ev.end_stream:\n                self._quic.send_stream_data(ev.stream_id, bytes(b), end_stream=True)\n                del self.bufs[ev.stream_id]\n                self.transmit()\n        elif isinstance(ev, DatagramFrameReceived):\n            self._quic.send_datagram_frame(ev.data)\n            self.transmit()\n\nclass Client(QuicConnectionProtocol):\n    def __init__(self, *a, **k):\n        super().__init__(*a, **k)\n        self.done = asyncio.get_event_loop().create_future()\n        self.dgram = asyncio.get_event_loop().create_future()\n        self.buf = bytearray()\n    def quic_event_received(self, ev):\n        if isinstance(ev, StreamDataReceived):\n            self.buf += ev.data\n            if ev.end_stream and not self.done.done():\n                self.done.set_result(bytes(self.buf))\n        elif isinstance(ev, DatagramFrameReceived):\n            if not self.dgram.done():\n                self.dgram.set_result(ev.data)\n\nasync def server(port, cert, key):\n    cfg = QuicConfiguration(is_client=False, alpn_protocols=[\"echo\"], max_datagram_frame_size=65536)\n    cfg.load_cert_chain(cert, key)\n    await serve(\"127.0.0.1\", port, configuration=cfg, create_protocol=Echo)\n    print(\"ready\", flush=True)\n    await asyncio.sleep(30)\n\nasync def client(port, ca):\n    cfg = QuicConfiguration(is_client=True, alpn_protocols=[\"echo\"], max_datagram_frame_size=65536, server_name=\"localhost\")\n    cfg.load_verify_locations(ca)\n    # an IPv4 socket of its own: aioquic's connect needs IPv6\n    loop = asyncio.get_running_loop()\n    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)\n    sock.bind((\"127.0.0.1\", 0))\n    transport, c = await loop.create_datagram_endpoint(lambda: Client(QuicConnection(configuration=cfg)), sock=sock)\n    c.connect((\"127.0.0.1\", port))\n    await asyncio.wait_for(c.wait_connected(), 10)\n    if True:\n        data = bytes((i * 7) & 255 for i in range(300000))\n        sid = c._quic.get_next_available_stream_id()\n        c._quic.send_stream_data(sid, data, end_stream=True)\n        c._quic.send_datagram_frame(b\"ping from aioquic\")\n        c.transmit()\n        back = await asyncio.wait_for(c.done, 10)\n        d = await asyncio.wait_for(c.dgram, 5)\n        print(\"aioquic client: stream echoed intact %s, datagram %r\" % (back == data, d), flush=True)\n        c.close()\n        await c.wait_closed()\n        transport.close()\n\nif sys.argv[1] == \"server\":\n    asyncio.run(server(int(sys.argv[2]), sys.argv[3], sys.argv[4]))\nelse:\n    asyncio.run(client(int(sys.argv[2]), sys.argv[3]))\n";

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
    let rm = process.run(["rm", "-rf", dir]);
}
