// std.stream: merge, buffered, forward, and codecs over sockets.
import std.stream;
import std.net;
import std.linq;

fn slowSquare(int x) : int {
    sleep(Duration.new((10 - x % 10) * 1000000));
    x * x
}

async fn frameServer(net.Listener l) {
    let s = (await l.accept()).expect("accept");
    let codec = stream.lengthDelimited();
    for f in codec.frames(s.clone()) {
        var reply = List<u8>();
        ref reply.append(f);
        ref reply.reverse();
        (await codec.write(s, reply)).expect("write");
    }
}

fn text(view List<u8> b) : str unsafe {
    var sb = StrBuf.new();
    ref sb.writeBytes(b.data(), b.len());
    ref sb.take()
}

fn main() {
    // merge: three channels into one
    var srcs = List<Chan<int>>();
    for k in 0..3 {
        let c = Chan<int>.new(8);
        ref srcs.push(c.clone());
    }
    var feeds = List<Chan<int>>();
    for c in srcs { ref feeds.push(c.clone()); }
    let merged = stream.merge<Chan<int>, int>(srcs);
    var k = 0;
    for c in feeds {
        for i in 0..5 { c.send(k * 100 + i); }
        c.close();
        k += 1;
    }
    var all = List<int>();
    for v in merged { ref all.push(v); }
    ref all.sort();
    print("merged: {all.len()} values, sum {linq.from(all.asSlice()).sum()}");

    // buffered keeps order; bufferUnordered does not have to
    var inputs = Chan<int>.new(32);
    for i in 0..20 { inputs.send(i); }
    inputs.close();
    let t0 = core.nowNanos();
    let squares = stream.buffered<Chan<int>, int, int>(inputs, 8, slowSquare);
    var got = List<int>();
    for v in squares { ref got.push(v); }
    print("buffered: {got}");
    print("in parallel: {(core.nowNanos() - t0) / 1000000 < 100}");
    var inputs2 = Chan<int>.new(32);
    for i in 0..20 { inputs2.send(i); }
    inputs2.close();
    var got2 = List<int>();
    for v in stream.bufferUnordered<Chan<int>, int, int>(inputs2, 8, slowSquare) { ref got2.push(v); }
    ref got2.sort();
    print("unordered, sorted: {"{got2}" == "{got}"}");

    // query over a channel
    let ch = Chan<int>.new(16);
    for i in 1..=10 { ch.send(i); }
    ch.close();
    print("query: {linq.fromIter<int, Chan<int>>(ch).where(x => x % 2 == 0).select(x => x * 10).toList()}");

    // length-delimited frames over TCP
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let srv = spawn frameServer(l);
    let s = (await net.tcpConnect("127.0.0.1:{l.port()}")).expect("connect");
    let codec = stream.lengthDelimited();
    (await codec.write(s, "hello".bytes())).expect("w");
    (await codec.write(s, List<u8>())).expect("w");
    (await codec.write(s, "frames".bytes())).expect("w");
    var replies = List<str>();
    var i = 0;
    while i < 3 {
        let f = (await codec.read(s)).expect("r") ?? List<u8>();
        ref replies.push(text(f));
        i += 1;
    }
    print("frames: {replies}");
    s.shutdown(.Write).expect("shutdown");
    await srv;

    // a stream of chunks read as bytes
    let parts = Chan<List<u8>>.new(8);
    parts.send("first li".bytes());
    parts.send("ne\r\nsecond line\nrest".bytes());
    parts.close();
    var r = stream.chunkReader(parts);
    print("chunk reader: {ref r.readLine()} | {ref r.readLine()} | {text(ref r.readAll())}");
}
