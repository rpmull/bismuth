// Raw UDP datagrams (net.udpBind, sendTo, recvFrom, recvInto), address formatting
// (IPv4 and RFC 5952 IPv6) and name lookups that need no network.
import std.net;

async fn pong(net.UdpSocket s, int n) : int ! net.NetError {
    for i in 0..n {
        let d = await s.recvFrom(5.s)?;
        var reply = d.data.clone();
        ref reply.reverse();
        await s.sendTo(reply, d.from)?;
    }
    n
}

fn main() : void ! net.NetError {
    let a = net.udpBind("127.0.0.1:0")?;
    let b = net.udpBind("127.0.0.1:0")?;
    print("ports {a.port() > 0} {a.port() != b.port()}");
    let t = spawn pong(b, 3);
    let to = net.resolveAddr("127.0.0.1:{b.port()}")?;
    for k in 0..3 {
        var msg = List<u8>();
        for i in 0..=k { ref msg.push(u8.wrap(10 * k + i)); }
        await a.sendTo(msg, to)?;
        let d = await a.recvFrom(5.s)?;
        print("reply {d.data} from b {d.from.port() == b.port()} {d.from.ip()}");
    }
    print("pong {await t}");
    match await a.recvFrom(50.ms) {
        Ok(d) => print("unexpected datagram"),
        Err(e) => print("nothing more: {e}"),
    }
    var big = List<u8>();
    for i in 0..8000 { ref big.push(u8.wrap(i)); }
    await a.sendTo(big, net.resolveAddr("127.0.0.1:{a.port()}")?)?;
    let mine = await a.recvFrom(5.s)?;
    print("to itself: {mine.data.len} bytes");
    // recvInto reuses one list: its storage stays put across datagrams
    var buf = List<u8>();
    ref buf.push(99);
    let toA = net.resolveAddr("127.0.0.1:{a.port()}")?;
    await a.sendTo(big, toA)?;
    let from1 = await a.recvInto(ref buf, 5.s)?;
    let fromA = from1.port() == a.port();
    let p1 = buf.asSlice().data();
    let first = buf.len;
    let List<u8> small = [7, 8, 9];
    await a.sendTo(small, toA)?;
    let from2 = await a.recvInto(ref buf, 5.s)?;
    let same = p1 == buf.asSlice().data();
    print("into: {first} bytes then {buf} from a {fromA && from2.port() == a.port()}, one buffer {same}");
    let la = a.localAddr()?;
    print("local {la.ip()} v6 {la.isV6()}");
    a.close();
    print("closed send: {(await a.sendTo(big, to)).isErr()}");

    // address text, without touching the network
    let List<str> texts = [
        "[::1]:80", "[2001:DB8:0:0:1:0:0:1]:443", "[2001:db8::]:1", "[1:0:0:2:0:0:0:3]:2",
        "[fe80::1:2]:3", "[::ffff:192.0.2.1]:4", "[0:0:0:0:0:0:0:0]:5", "10.0.0.255:65535",
    ];
    for text in texts {
        let x = net.resolveAddr(text)?;
        print("{text} -> {x} ip {x.ip()} port {x.port()} v6 {x.isV6()}");
    }
    match net.resolveAddr("::1") {
        Ok(x) => print("unexpected {x}"),
        Err(e) => print("unbracketed IPv6: {e}"),
    }
    print("lookup 127.0.0.1: {await net.lookup("127.0.0.1")?}");
    print("lookup [::1]: {await net.lookup("[::1]")?}");
    print("lookup 2001:DB8::A: {await net.lookup("2001:DB8::A")?}");
    print("localhost has 127.0.0.1: {(await net.lookup("localhost")?).contains("127.0.0.1")}");
    print("empty name: {await net.lookup("")}");
}
