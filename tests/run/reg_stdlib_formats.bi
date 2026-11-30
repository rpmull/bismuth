import std.net;
import std.net.url;
import std.net.http;
import std.net.http3;
import std.encoding.json;
import std.encoding.yaml;
import std.encoding.pem;
import std.io.archive.tar;
import std.io.compression.deflate;

fn writeTarHeader(ref List<u8> buf, int off, str fname, u8 kind, str sizeOct) {
    let name = fname.bytes();
    for i in 0..name.len() { buf[off + i] = name[i]; }
    let sz = sizeOct.bytes();
    for i in 0..sz.len() { buf[off + 124 + i] = sz[i]; }
    buf[off + 156] = kind;
    let magic = "ustar\x0000".bytes();
    for i in 0..magic.len() { buf[off + 257 + i] = magic[i]; }
    for i in 0..8 { buf[off + 148 + i] = u8(' '); }
    var sum = 0;
    for i in 0..512 { sum += int(buf[off + i]); }
    let oct = "{sum:06o}\x00 ".bytes();
    for i in 0..8 { buf[off + 148 + i] = oct[i]; }
}

fn tarPaxNegSize() : List<u8> {
    // 512-byte PAX header ('x') with payload "11 size=-1\n" + 512 payload + 512 file header ('0') + 1024 EOF
    var buf = List<u8>.withCapacity(2560);
    for _ in 0..2560 { ref buf.push(u8(0)); }
    writeTarHeader(ref buf, 0, "pax", u8('x'), "00000000013");
    let paxLine = "11 size=-1\n".bytes();
    for i in 0..paxLine.len() { buf[512 + i] = paxLine[i]; }
    writeTarHeader(ref buf, 1024, "file.txt", u8('0'), "00000000000");
    buf
}

async fn sendLongLines(net.Listener l) {
    let s = (await l.accept()).expect("accept");
    let p1 = "A".repeat(40000);
    let p2 = "B".repeat(40000);
    (await s.write(p1.bytes())).expect("w1");
    (await s.write("{p2}\nnext\n".bytes())).expect("w2");
    s.close();
}

fn main() {
    // 1. url.domainToAscii rejects invalid A-label alongside non-ASCII label
    let okIdn = url.domainToAscii("xn--bcher-kva.example") ?? "null";
    let badIdn = url.domainToAscii("xn--99999999999.\u{e9}.example") ?? "null";
    print("idn: {okIdn} {badIdn}");

    // 2. yaml cyclic merge stops cleanly at depth limit instead of overflowing stack
    let cycYaml = yaml.parse("a: &a\n  <<: *a\n  k: 1\n");
    print("yaml cycle safe: {cycYaml.isOk()}");

    // 3. json leading zero rejection and Value.deserialize rejection
    let lz = json.parse("\{\"a\": 01\}");
    let lzu = json.decode<u64>("01");
    let badVal = json.decode<json.Value>("nope");
    print("json: lz={lz.isErr()} lzu={lzu.isErr()} badVal={badVal.isErr()}");

    // 4. json Pull.feedStr & pem.next multi-block
    var pull = json.Pull.new();
    ref pull.feedStr("\{\"x\":42\}");
    let ev1 = ref pull.next();
    let ev2 = ref pull.next();
    print("pull: {ev1.isOk()} {ev2.isOk()}");

    let pemText = "-----BEGIN A-----\nAQID\n-----END A-----\n-----BEGIN B-----\nBAUG\n-----END B-----\n";
    var pos = 0;
    let b1 = match pem.next(pemText, ref pos) {
        Ok(b) => b?.label ?? "-",
        Err(_) => "err",
    };
    let b2 = match pem.next(pemText, ref pos) {
        Ok(b) => b?.label ?? "-",
        Err(_) => "err",
    };
    print("pem: {b1} {b2}");

    // 5. tar negative PAX size rejected
    let tneg = tar.Reader.open(tarPaxNegSize());
    print("tar neg pax: {tneg.isErr()}");

    // 6. deflate Inflater.writeMax caps output (returns Ok(null) when exceeded)
    var cmp = deflate.Deflater.new(deflate.Format.Raw);
    let zeros = "A".repeat(4096).bytes();
    var zipped = ref cmp.write(zeros);
    ref zipped.append(ref cmp.finish());
    var inf = deflate.Inflater.new(deflate.Format.Raw);
    let limited = ref inf.writeMax(zipped, 1024);
    let capped = match limited {
        Ok(v) => v == null,
        Err(_) => false,
    };
    print("deflate cap: {capped}");

    // 7. http BodyReader.readLine > 64 KiB preserves chronological order
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let srv = spawn sendLongLines(l.clone());
    let client = (await net.tcpConnect("127.0.0.1:{l.port()}")).expect("connect");
    let br = http.BodyReader.ofStream(client.clone());
    let line1 = (await br.readLine()).expect("rl1") ?? "";
    let line2 = (await br.readLine()).expect("rl2") ?? "";
    print("body readLine: len={line1.len()} startsA={line1.startsWith("AAA")} endsB={line1.endsWith("BBB")} next={line2}");
    client.close();
    l.close();
    await srv;

    // 8. http3 QPACK getInt overflow error rejected cleanly
    var dec = http3.Decoder.new(4096);
    let qbad = ref dec.decode([u8(0xff), u8(0x80), u8(0x80), u8(0x80), u8(0x80), u8(0x80), u8(0x80), u8(0x80), u8(0x80), u8(0x80), u8(0x80)], 0);
    print("qpack ovf: {qbad.isErr()}");
}
