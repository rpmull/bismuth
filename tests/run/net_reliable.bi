// Reliable UDP ({ reliable: true }) through a relay that drops and
// duplicates datagrams, lz4-compressed messages ({ compress: .lz4 }) over
// UDP and TCP, and the lz4 block format itself.
import std.net;
import std.io.compression.lz4;

struct Msg {
    int n;
    str text;
}

// relay forwards datagrams between one client and the server, dropping
// every fourth and sending every fifth twice.
async fn relay(net.UdpSocket sock, int serverPort) : void ! net.NetError {
    let server = net.resolveAddr("127.0.0.1:{serverPort}")?;
    var net.Addr? client = null;
    var count = 0;
    loop {
        let d = await sock.recvFrom()?;
        count += 1;
        let toServer = d.from.port() != serverPort;
        if toServer && client == null { client = d.from; }
        if count % 4 == 3 { continue; }
        let to = toServer ? server : client!;
        await sock.sendTo(d.data, to)?;
        if count % 5 == 0 { await sock.sendTo(d.data, to)?; }
    }
}

// clientSide sends n messages, then keeps receiving (and so acking) until
// its task is cancelled, and reports what it got. One task uses the Conn.
async fn clientSide(net.Conn c, int n) : str {
    for i in 0..n {
        match await c.send(Msg { n: i, text: "message {i} ".repeat(20) }) {
            Ok(v) => {},
            Err(e) => { return "send {i} failed: {e}"; },
        }
    }
    var got = List<str>();
    loop {
        match await c.recv<Msg>() {
            Ok(m) => ref got.push("{m.n} {m.text.len}"),
            Err(e) => { return "sent {n}, got {got} then {e}"; },
        }
    }
}

fn same(view List<u8> a, view List<u8> b) : bool {
    if a.len != b.len { return false; }
    for i in 0..a.len {
        if a[i] != b[i] { return false; }
    }
    true
}

fn main() : void ! net.NetError {
    // reliable, ordered and deduplicated over a lossy path
    let opts = net.ListenOptions { proto: .udp, reliable: true, compress: .lz4 };
    var server = net.listen("127.0.0.1:0", opts)?;
    let sock = net.udpBind("127.0.0.1:0")?;
    let r = spawn relay(sock, server.port());
    var conn = await net.connect("127.0.0.1:{sock.port()}", opts)?;
    let client = spawn clientSide(conn, 30);
    var got = List<int>();
    while got.len < 30 {
        let res = ref server.receive<Msg>();
        let m = res?;
        if m.text != "message {m.n} ".repeat(20) { print("bad text for {m.n}"); }
        ref got.push(m.n);
    }
    print("server got {got}");
    // broadcasting reads the socket, so it also acks the client's last
    // message again if that ack was lost
    server.broadcast(Msg { n: 99, text: "bye ".repeat(50) })?;
    server.broadcast(Msg { n: 100, text: "" })?;
    client.cancel();
    print("client: {await client}");
    r.cancel();
    ref conn.close();
    ref server.close();

    // compressed TCP messages
    var ts = net.listen("127.0.0.1:0", { compress: .lz4 })?;
    var tc = await net.connect("127.0.0.1:{ts.port()}", { compress: .lz4 })?;
    await tc.send(Msg { n: 1, text: "abc".repeat(1000) })?;
    let res = ref ts.receive<Msg>();
    let tm = res?;
    print("tcp lz4 {tm.n} {tm.text.len} {tm.text == "abc".repeat(1000)}");
    ref tc.close();
    ref ts.close();

    // the block format
    var text = List<u8>();
    for i in 0..200 {
        for b in "the quick brown fox jumps over the lazy dog ".bytes() { ref text.push(b); }
    }
    let packed = lz4.compress(text);
    print("text {text.len} -> {packed.len}, back {same(lz4.decompress(packed, text.len).expect("text"), text)}");
    var noise = List<u8>();
    var x = 12345u32;
    for i in 0..5000 {
        x = x * 1103515245 + 12345;
        ref noise.push(u8.wrap(x >> 16));
    }
    let np = lz4.compress(noise);
    print("noise {noise.len} -> {np.len <= lz4.maxCompressedSize(noise.len)}, back {same(lz4.decompress(np, noise.len).expect("noise"), noise)}");
    for n in [0, 1, 12, 13, 64, 65536] {
        var run = List<u8>();
        for i in 0..n { ref run.push(u8.wrap(i % 3)); }
        let p = lz4.compress(run);
        print("run {n} -> {p.len}, back {same(lz4.decompress(p, n).expect("run"), run)}");
    }
    // a block made by liblz4 (LZ4_compress_default of "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaab")
    let List<u8> theirs = [31, 97, 1, 0, 39, 80, 97, 97, 97, 97, 98];
    let dec = lz4.decompress(theirs, 64).expect("liblz4 block");
    print("liblz4 block: {dec.len} bytes, last {dec[63]}");
    print("bad offset: {lz4.decompress([16, 97, 9, 0], 10)}");
    print("short: {lz4.decompress([240], 20)}");
    print("wrong size: {lz4.decompress(packed, text.len + 1).isErr()}");
}
