// QUIC's pluggable congestion control over loopback: NewReno by default;
// a controller of the program's own told of sends, acknowledgements,
// losses (through a relay that drops every 11th datagram) and the path
// MTU, owning the window and the pacing rate; one ACK frame's packets
// reaching it oldest first, path MTU probes acknowledged right after the
// MTU update they cause; the datagram send queue measured in bytes,
// dropping its oldest or waiting for room; the initial RTT option, seen
// in how soon an unanswered client probes and in Rtt before the first
// sample; the read-only accessor; and the endpoint's socket buffers.
import std.net;
import std.net.tls;
import std.net.quic;
import std.time;
import std.crypto;
import std.crypto.x509;

fn p256(str seed) : crypto.PrivateKey { crypto.PrivateKey.P256(crypto.P256Key.fromBytes(crypto.sha256(seed.bytes())).expect("p256")) }

fn pattern(int n, int seed) : List<u8> {
    var out = List<u8>.withCapacity(n);
    var x = u32.wrap(seed * 2654435761 + 1);
    for i in 0..n {
        x = x ^ (x << 13);
        x = x ^ (x >> 17);
        x = x ^ (x << 5);
        ref out.push(u8.wrap(x));
    }
    out
}

// Fixed is a controller with a window and pacing rate it is given,
// counting what it is told.
struct Fixed : quic.Controller {
    int bytes;
    int rate = 0;
    int sent = 0;
    int sentBytes = 0;
    int acked = 0;
    int ackedBytes = 0;
    int endAcks = 0;
    int lost = 0;
    int lostBytes = 0;
    int events = 0;
    int eventBytes = 0;
    int mtuUpdates = 0;
    int mtu = 0;
    bool ordered = true;
    int frameAcks = 0;                 // onAck calls so far in this ACK frame
    int lastSent = 0;                  // the sent time of the frame's last one
    int backward = 0;                  // onAck calls sent before the frame's previous one
    int multi = 0;                     // ACK frames acknowledging more than one packet
    bool mtuJust = false;              // onMtuUpdate came last
    int probeAcks = 0;                 // onAck calls right after an onMtuUpdate
    int probeBytes = 0;
    int unsampled = 0;                 // onAck calls before the first RTT sample
    int minBefore = -1;                // the first one's rtt.min
    bool startAgrees = true;           // and each one's min, latest and smoothed agree

    fn onSent(ref self, time.Instant now, int bytes, int pn) {
        self.sent += 1;
        self.sentBytes += bytes;
    }

    fn onAck(ref self, time.Instant now, time.Instant sent, int bytes, int inFlight, bool appLimited, view quic.Rtt rtt) {
        self.acked += 1;
        self.ackedBytes += bytes;
        if sent.nanos > now.nanos { self.ordered = false; }
        if self.frameAcks > 0 && sent.nanos < self.lastSent { self.backward += 1; }
        self.lastSent = sent.nanos;
        self.frameAcks += 1;
        if self.mtuJust {
            self.mtuJust = false;
            self.probeAcks += 1;
            self.probeBytes += bytes;
        }
        if !rtt.sampled {
            self.unsampled += 1;
            if self.minBefore < 0 { self.minBefore = rtt.min.nanos; }
            if rtt.min.nanos != rtt.smoothed.nanos || rtt.latest.nanos != rtt.smoothed.nanos { self.startAgrees = false; }
        }
    }

    fn onEndAcks(ref self, time.Instant now, int inFlight, bool appLimited, int largestAcked) {
        self.endAcks += 1;
        if self.frameAcks > 1 { self.multi += 1; }
        self.frameAcks = 0;
    }

    fn onLost(ref self, time.Instant now, time.Instant sent, int bytes, int pn) {
        self.lost += 1;
        self.lostBytes += bytes;
    }

    fn onCongestionEvent(ref self, time.Instant now, time.Instant sent, bool persistent, int lostBytes) {
        self.events += 1;
        self.eventBytes += lostBytes;
    }

    fn onMtuUpdate(ref self, int mtu) {
        self.mtuUpdates += 1;
        self.mtu = mtu;
        self.mtuJust = true;
    }

    fn window(view self) : int { self.bytes }

    fn pacingRate(view self) : int { self.rate }
}

// Options.congestion makes each connection's controller: a 40000-byte
// window, or a 10 MB one paced at 1 MB or 1000 bytes a second.
fn window40k(time.Instant now, int mtu) : Shared<quic.Controller> { new Fixed { bytes: 40000 } }
fn paced1mb(time.Instant now, int mtu) : Shared<quic.Controller> { new Fixed { bytes: 10000000, rate: 1000000 } }
fn paced1kb(time.Instant now, int mtu) : Shared<quic.Controller> { new Fixed { bytes: 10000000, rate: 1000 } }

// serveEcho accepts one connection and echoes its streams and datagrams.
async fn serveEcho(quic.Endpoint ep) : void ! quic.QuicError {
    let c = await ep.accept(30.s)?;
    let d = spawn echoDatagrams(c);
    loop {
        let s = match await c.acceptStream(10.s) {
            Ok(s) => s,
            Err(e) => { break; },
        };
        let data = await s.readAll()?;
        await s.writeAll(data)?;
        await s.finish()?;
    }
    let ignored = await d;
}

async fn echoDatagrams(quic.Connection c) : void ! quic.QuicError {
    loop {
        let d = match await c.recvDatagram(10.s) {
            Ok(d) => d,
            Err(e) => { return; },
        };
        c.sendDatagram(d)?;
    }
}

async fn echo(view quic.Connection c, view List<u8> data) : List<u8> ! quic.QuicError {
    let s = await c.openStream(10.s)?;
    await s.writeAll(data)?;
    await s.finish()?;
    await s.readAll()
}

// relay forwards datagrams between the client and the server, dropping
// every 11th.
async fn relay(net.UdpSocket sock, int serverPort) : void ! net.NetError {
    let server = net.resolveAddr("127.0.0.1:{serverPort}")?;
    var client = net.emptyAddr();
    var count = 0;
    loop {
        let d = match await sock.recvFrom(50.ms) {
            Ok(d) => d,
            Err(e) => match e {
                Timeout => { continue; },
                _ => { return; },
            },
        };
        let toServer = d.from.str() != server.str();
        if toServer { client = d.from; }
        count += 1;
        if count % 11 == 0 { continue; }
        await sock.sendTo(d.data, toServer ? server : client)?;
    }
}

// drainDatagrams counts the datagrams waiting at sock. Over loopback a
// datagram is there once its sendto returns, so after a failed connect
// this is everything the client sent, however late a task of the test
// ran; a gap of 100 ms ends it.
async fn drainDatagrams(net.UdpSocket sock) : int {
    var n = 0;
    loop {
        match await sock.recvFrom(100.ms) {
            Ok(d) => { n += 1; },
            Err(e) => { return n; },
        }
    }
}

fn main() : void ! quic.QuicError unsafe {
    let caKey = p256("ca");
    let ca = x509.selfSigned({ subject: x509.Name.cn("QUIC Test CA"), isCa: true }, caKey).expect("ca");
    var roots = x509.Roots.new();
    ref roots.add(ca);
    let key = p256("leaf");
    let cert = x509.issue({ subject: x509.Name.cn("quic.test"), dnsNames: ["localhost"], ipAddresses: ["127.0.0.1"], extKeyUsage: [x509.EKU_SERVER_AUTH] }, key.publicKey(), ca, caKey).expect("leaf");
    let ck = tls.CertifiedKey.new([cert, ca], key).expect("certified key");
    let scfg = tls.ServerConfig.new({ certs: [ck], alpn: ["echo"] }).expect("server config");
    let ctls = tls.Options { roots: roots, alpn: ["echo"], systemRoots: false };
    let data = pattern(1048576, 3);

    print("== the default controller");
    let ep1 = quic.listen("127.0.0.1:0", { tls: scfg })?;
    let s1 = spawn serveEcho(ep1);
    let c1 = await quic.connect("127.0.0.1:{ep1.port()}", { tls: ctls })?;
    let back1 = await echo(c1, data)?;
    let st1 = c1.stats();
    print("1 MB echoed intact: {tls.sameBytes(back1, data)}");
    c1.withController(cc => print("NewReno: {(cc as quic.NewReno) != null}, window at least two datagrams: {st1.cwnd >= 2 * st1.mtu}"));
    c1.close();
    let r1 = await s1;

    print("== a controller of its own");
    let ep2 = quic.listen("127.0.0.1:0", { tls: scfg, transport: { congestion: window40k } })?;
    let s2 = spawn serveEcho(ep2);
    let c2 = await quic.connect("127.0.0.1:{ep2.port()}", { tls: ctls, transport: { congestion: window40k } })?;
    let back2 = await echo(c2, data)?;
    let st2 = c2.stats();
    print("1 MB echoed intact: {tls.sameBytes(back2, data)}, window {st2.cwnd}");
    c2.withController(cc => {
        let f = cc as Fixed;
        if f != null {
            print("sends reported: {f.sent > 500}, acknowledgements: {f.acked > 500}, ACK frames: {f.endAcks > 0}");
            // a path MTU probe is acknowledged (right after its update) but never reported sent, as in quinn
            print("acknowledged at most what was sent, MTU probes aside: {f.ackedBytes - f.probeBytes <= f.sentBytes}, each after it was sent: {f.ordered}");
            // bytes in flight may pass the window only by a probe
            // timeout's probes (RFC 9002 7.5), which a loaded host's late
            // ACKs bring on: the sender counts any other packet that does
            print("nothing sent past the window but probe timeout probes: {st2.sentPastWindow == 0}");
            print("MTU updates agree with the path: {f.mtuUpdates == 0 ? st2.mtu == 1200 : f.mtu == st2.mtu}");
            print("each MTU update followed by its probe's onAck: {f.probeAcks == f.mtuUpdates && f.probeBytes == f.mtuUpdates * f.mtu}");
            print("one frame's packets oldest first: {f.backward} sent times going backward, frames of several packets: {f.multi > 0}");
        } else {
            print("not the factory's controller");
        }
    });
    c2.close();
    let r2 = await s2;

    print("== losses reach the controller");
    let ep3 = quic.listen("127.0.0.1:0", { tls: scfg, transport: { congestion: window40k } })?;
    let s3 = spawn serveEcho(ep3);
    let rsock = match net.udpBind("127.0.0.1:0") {
        Ok(s) => s,
        Err(e) => { return quic.QuicError.Io("{e}"); },
    };
    let rport = rsock.port();
    let rl = spawn relay(rsock, ep3.port());
    let c3 = await quic.connect("127.0.0.1:{rport}", { tls: ctls, transport: { congestion: window40k } })?;
    let back3 = await echo(c3, data)?;
    print("1 MB echoed intact through the relay: {tls.sameBytes(back3, data)}");
    c3.withController(cc => {
        let f = cc as Fixed;
        if f != null {
            print("lost packets reported: {f.lost > 0}, congestion events: {f.events > 0}, their bytes agree: {f.lostBytes == f.eventBytes}");
            // the relay's gaps make ACK frames of several ranges
            print("oldest first across ranges: {f.backward} sent times going backward");
        }
    });
    c3.close();
    let r3 = await s3;
    rl.cancel();

    print("== the controller's pacing rate");
    let ep4 = quic.listen("127.0.0.1:0", { tls: scfg, transport: { congestion: paced1mb } })?;
    let s4 = spawn serveEcho(ep4);
    let c4 = await quic.connect("127.0.0.1:{ep4.port()}", { tls: ctls, transport: { congestion: paced1mb } })?;
    let small = pattern(300000, 4);
    let t0 = core.nowNanos();
    let back4 = await echo(c4, small)?;
    let took = core.nowNanos() - t0;
    print("300 KB each way at 1 MB/s: intact {tls.sameBytes(back4, small)}, over 400 ms {took > 400000000}, pacing rate {c4.stats().pacingRate}");
    c4.withController(cc => {
        let f = cc as Fixed;
        if f != null {
            var g = f;
            g.rate = 0;
        }
    });
    print("rate handed back to the window: {c4.stats().pacingRate}");
    c4.close();
    let r4 = await s4;

    print("== the datagram send queue, in bytes");
    let ep5 = quic.listen("127.0.0.1:0", { tls: scfg })?;
    let s5 = spawn serveEcho(ep5);
    var o5 = quic.Options { congestion: paced1kb };
    o5.datagramSendBuffer = 4000;
    let c5 = await quic.connect("127.0.0.1:{ep5.port()}", { tls: ctls, transport: o5 })?;
    // at 1000 bytes a second nothing goes for a second: the queue keeps the newest
    for i in 0..60 { c5.sendDatagram(pattern(1000, i))?; }
    print("queued {c5.datagramBytesQueued()} bytes, room for {c5.datagramSendBufferSpace()} more, {c5.stats().datagramsDropped} of 60 dropped");
    match await c5.sendDatagramWait(pattern(1000, 60), 100.ms) {
        Ok(v) => print("sendDatagramWait on a full queue: queued (bad)"),
        Err(e) => print("sendDatagramWait on a full queue: {e.message()}"),
    }
    c5.withController(cc => {
        let f = cc as Fixed;
        if f != null {
            var g = f;
            g.rate = 10000000;
        }
    });
    await c5.sendDatagramWait(pattern(1000, 61), 5.s)?;
    print("after the rate went up: queued without dropping, still {c5.stats().datagramsDropped} dropped");
    c5.close();
    let r5 = await s5;

    print("== the initial RTT");
    for rtt in [0, 20] {
        let hole = match net.udpBind("127.0.0.1:0") {
            Ok(s) => s,
            Err(e) => { return quic.QuicError.Io("{e}"); },
        };
        let holePort = hole.port();
        // everything the client sends before its 700 ms handshake
        // timeout, which ends an unanswered attempt silently
        var o = quic.Options { handshakeTimeout: 700.ms };
        if rtt > 0 { o.initialRtt = Duration { nanos: rtt * 1000000 }; }
        match await quic.connect("127.0.0.1:{holePort}", { tls: ctls, transport: o }) {
            Ok(c) => print("a connection to nobody (bad)"),
            Err(e) => {},
        }
        let n = await drainDatagrams(hole);
        if rtt == 0 {
            // its first probe timeout, 3 times 333 ms, would come after that
            print("default 333 ms: {n} Initial datagram before the handshake timeout");
        } else {
            print("initialRtt {rtt} ms: probes before the handshake timeout: {n >= 5}");
        }
    }

    print("== Rtt before the first sample, the read-only accessor, socket buffers");
    let ep6 = quic.listen("127.0.0.1:0", { tls: scfg, socket: { recvBuffer: 1048576, sendBuffer: 1048576 } })?;
    // what the system grants varies (Linux caps it, and reports double)
    print("server socket buffers granted: {ep6.recvBufferSize()? > 0}, {ep6.sendBufferSize()? > 0}");
    let ce = quic.endpoint("127.0.0.1:0", { recvBuffer: 0, sendBuffer: 524288 })?;
    print("client endpoint, the system's receive buffer: {ce.recvBufferSize()? > 0}, a send buffer: {ce.sendBufferSize()? > 0}");
    let s6 = spawn serveEcho(ep6);
    let o6 = quic.Options { congestion: window40k, initialRtt: 50.ms };
    let c6 = await quic.connect("127.0.0.1:{ep6.port()}", { tls: ctls, transport: o6, socket: { recvBuffer: 2097152, sendBuffer: 2097152 } })?;
    let back6 = await echo(c6, small)?;
    print("300 KB echoed intact: {tls.sameBytes(back6, small)}");
    let asFixed = c6.readController((view Fixed f) => {
        print("acknowledgements before the first RTT sample: {f.unsampled > 0}, their rtt.min {f.minBefore / 1000000} ms, latest and smoothed the same: {f.startAgrees}");
        print("read through a view: {f.acked > 0} acknowledgements, window {f.window()}");
    });
    let asAny = c6.readController((view quic.Controller cc) => print("as any controller: window {cc.window()}"));
    let asReno = c6.readController((view quic.NewReno n) => print("as a NewReno (bad)"));
    print("readController as Fixed {asFixed}, as Controller {asAny}, as NewReno {asReno}");
    print("Stats.minRtt now a sample, under the initial 50 ms: {c6.stats().minRtt.nanos < 50000000}");
    c6.close();
    let r6 = await s6;
}
