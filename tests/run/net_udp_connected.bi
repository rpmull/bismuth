// Connected UDP sockets: udpConnect and UdpSocket.connect, send and recv
// to and from one peer, other senders filtered out, and a closed port
// reported as Refused instead of waiting for a timeout.

import std.net;

fn text(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.writeChar(char(u32(x))); }
    s.str()
}

fn main() : void ! net.NetError {
    let server = net.udpBind("127.0.0.1:0")?;
    let port = server.port();
    let client = net.udpConnect("127.0.0.1:{port}")?;
    let peer = client.peerAddr()?;
    print("peer is server: {peer.port() == port}");

    let List<u8> ping = [112, 105, 110, 103];
    print("sent {await client.send(ping)?}");
    let d = await server.recvFrom(2.s)?;
    print("server got {text(d.data)} from client: {d.from.port() == client.port()}");
    let List<u8> pong = [112, 111, 110, 103];
    await server.sendTo(pong, d.from)?;
    var buf = List<u8>();
    let n = await client.recv(ref buf, 2.s)?;
    print("client got {n} {text(buf)}");

    // a datagram from another socket never reaches the connected one
    let other = net.udpBind("127.0.0.1:0")?;
    let List<u8> noise = [120];
    await other.sendTo(noise, client.localAddr()?)?;
    match await client.recv(ref buf, 200.ms) {
        Ok(k) => print("stranger's datagram came through: {k}"),
        Err(e) => print("stranger filtered: {e}"),
    }

    // connect a bound socket afterwards
    let late = net.udpBind("127.0.0.1:0")?;
    late.connect(server.localAddr()?)?;
    await late.send(ping)?;
    let d2 = await server.recvFrom(2.s)?;
    print("late connect: {text(d2.data)} {d2.from.port() == late.port()}");

    // a closed port: the ICMP port unreachable fails the next recv
    let gone = net.udpBind("127.0.0.1:0")?;
    let gonePort = gone.port();
    gone.close();
    let dead = net.udpConnect("127.0.0.1:{gonePort}")?;
    await dead.send(ping)?;
    match await dead.recv(ref buf, 3.s) {
        Ok(k) => print("dead peer answered {k}"),
        Err(e) => match e {
            Refused(a) => print("dead peer refused: {a == "127.0.0.1:{gonePort}"}"),
            _ => print("dead peer: {e}"),
        },
    }

    // a name that does not resolve
    match net.udpConnect("no-such-host.invalid:53") {
        Ok(s) => print("resolved?"),
        Err(e) => match e {
            BadAddress(a) => print("bad name: {a}"),
            _ => print("bad name: {e}"),
        },
    }
}
