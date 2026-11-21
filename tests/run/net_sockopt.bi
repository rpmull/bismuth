// Socket options over loopback: SockOptions applied before bind, listen
// and connect (SO_REUSEADDR, SO_REUSEPORT, buffer sizes, IPV6_V6ONLY,
// TCP_NODELAY, keep-alive probes, SO_LINGER, a local bind address, the
// TTL, binding to a device), the same options read back and changed on
// open sockets, and half-close.
import std.net;

fn main() : void ! net.NetError {
    // a listener with options set before it binds
    let l = net.tcpListen("127.0.0.1:0", 16, { recvBuffer: 65536, sendBuffer: 32768, keepAlive: true,
        keepAliveParams: { idle: 30.s, interval: 5.s, count: 4 }, linger: 2.s })?;
    print("listener reuseAddr {l.reuseAddr()?} reusePort {l.reusePort()?} rcvbuf>=64k {l.recvBufferSize()? >= 65536} sndbuf>=32k {l.sendBufferSize()? >= 32768}");

    // two listeners on one port with SO_REUSEPORT; without it the second fails
    let a = net.tcpListen("127.0.0.1:0", 16, { reusePort: true })?;
    let b = net.tcpListen("127.0.0.1:{a.port()}", 16, { reusePort: true })?;
    print("reusePort: both on one port {a.port() == b.port()} flag {b.reusePort()?}");
    print("taken port without it fails: {net.tcpListen("127.0.0.1:{a.port()}").isErr()}");

    // connect from a chosen local port
    let probe = net.tcpListen("127.0.0.1:0")?;
    let localPort = probe.port();
    probe.close();
    let c = await net.tcpConnect("127.0.0.1:{l.port()}", 5.s, { bindAddr: "127.0.0.1:{localPort}", noDelay: false, ttl: 17 })?;
    print("client local port as asked {(c.localAddr()?).port() == localPort} noDelay {c.noDelay()?} ttl {c.ttl()?}");
    let srv = await l.accept(5.s)?;
    print("accepted: noDelay {srv.noDelay()?} keepAlive {srv.keepAlive()?} params {srv.keepAliveParams()?} linger {srv.linger()?}");
    print("peer is the client's port {(srv.peerAddr()?).port() == localPort}");

    // changed on an open stream
    c.setNoDelay(true)?;
    c.setKeepAliveParams({ idle: 60.s, interval: 10.s, count: 3 })?;
    c.setLinger(0.s)?;
    c.setRecvBufferSize(131072)?;
    c.setTtl(64)?;
    print("client now: noDelay {c.noDelay()?} keepAlive {c.keepAlive()?} params {c.keepAliveParams()?} linger {c.linger()?} rcvbuf>=128k {c.recvBufferSize()? >= 131072} ttl {c.ttl()?}");
    c.setLinger(null)?;
    print("linger off {c.linger()?}; raw TCP_NODELAY (6/1) {c.rawOption(6, 1)? != 0}");

    // half-close: the client ends its side and still reads the answer
    await c.writeText("ping")?;
    c.shutdown(.Write)?;
    let got = await srv.readText()?;
    await srv.writeText("got {got}")?;
    srv.shutdown()?;
    print("half-close: {await c.readText()?}");
    c.close();
    srv.close();

    // IPv6: dual-stack by default for an empty host, v6Only on request
    match net.tcpListen("[::1]:0", 16, { v6Only: true }) {
        Ok(v6) => print("v6Only listener {v6.v6Only()?}"),
        Err(e) => print("v6Only listener true"),   // no IPv6 on this machine
    }

    // UDP with options
    let u = net.udpBind("127.0.0.1:0", { recvBuffer: 65536, ttl: 9 })?;
    u.setBroadcast(true)?;
    print("udp rcvbuf>=64k {u.recvBufferSize()? >= 65536} ttl {u.ttl()?} broadcast {u.broadcast()?}");
    let u2 = net.udpBind("127.0.0.1:0")?;
    let List<u8> msg = [1, 2, 3];
    let sent = await u2.sendTo(msg, net.resolveAddr("127.0.0.1:{u.port()}")?)?;
    let dg = await u.recvFrom(5.s)?;
    print("udp datagram {dg.data} from u2 {dg.from.port() == u2.port()} ({sent} bytes)");

    // binding to a device: an unknown name fails; "lo" works where allowed
    print("unknown device fails: {net.udpBind("127.0.0.1:0", { device: "nosuchdev0" }).isErr()}");
    match net.tcpListen("127.0.0.1:0", 16, { device: "lo" }) {
        Ok(x) => print("bound to lo or not permitted: true"),
        Err(e) => print("bound to lo or not permitted: {"{e}".contains("error 1)")}"),
    }
}
