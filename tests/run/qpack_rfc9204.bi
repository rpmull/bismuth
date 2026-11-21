// QPACK against RFC 9204 Appendix B: the literal field line with a
// static name reference (B.1) encoded byte for byte, and the decoder
// through B.2 to B.5 (dynamic table inserts by name reference and by
// literal name, a duplicate, post-base and relative indexes, eviction),
// with the decoder stream instructions it answers; the Huffman code
// against RFC 7541 C.4 and C.6; integers with prefixes (RFC 7541 C.1);
// and malformed input refused.
import std.net.http;
import std.net.http3;
import std.net.tls;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn show(view List<http.Header> fs) : str {
    var parts = List<str>();
    for f in fs { ref parts.push("{f.name}={f.value}"); }
    parts.join(", ")
}

fn decode(ref http3.Decoder d, str label, str bytes, int stream) {
    match ref d.decode(h(bytes), stream) {
        Ok(r) => {
            let (fs, ack) = r;
            print("{label}: [{show(fs)}] decoder stream {ack.len() == 0 ? "-" : hex.encode(ack)}");
        },
        Err(e) => print("{label}: {e.message()}"),
    }
}

fn encoder(ref http3.Decoder d, str label, str bytes) {
    match ref d.encoderStream(h(bytes)) {
        Ok(out) => print("{label}: inserts {d.inserts}, table size {d.size}, decoder stream {out.len() == 0 ? "-" : hex.encode(out)}"),
        Err(e) => print("{label}: {e.message()}"),
    }
}

fn main() unsafe {
    print("== B.1 literal field line with name reference");
    let b1 = http3.encodeFields([http.Header { name: ":path", value: "/index.html" }], false);
    print("encoded: {hex.encode(b1)} ({hex.encode(b1) == "0000510b2f696e6465782e68746d6c" ? "ok" : "MISMATCH"})");
    var d = http3.Decoder.new(220);
    decode(ref d, "decoded", "0000510b2f696e6465782e68746d6c", 0);

    print("== B.2 dynamic table");
    encoder(ref d, "encoder stream", "3fbd01c00f7777772e6578616d706c652e636f6dc10c2f73616d706c652f70617468");
    decode(ref d, "stream 4", "03811011", 4);

    print("== B.3 speculative insert");
    encoder(ref d, "encoder stream", "4a637573746f6d2d6b65790c637573746f6d2d76616c7565");

    print("== B.4 duplicate instruction, stream cancellation");
    encoder(ref d, "encoder stream", "02");
    decode(ref d, "stream 8", "050080c181", 8);
    print("stream 8 cancelled: decoder stream {hex.encode(http3.streamCancellation(8))}");

    print("== B.5 dynamic table insert, eviction");
    encoder(ref d, "encoder stream", "810d637573746f6d2d76616c756532");
    print("oldest entry now: {d.dropped} evicted, first {d.entries[0].name}={d.entries[0].value}");

    print("== an instruction split across reads");
    var d2 = http3.Decoder.new(220);
    encoder(ref d2, "first half", "3fbd01c00f7777772e6578");
    encoder(ref d2, "second half", "616d706c652e636f6d");

    print("== Huffman (RFC 7541 C.4, C.6)");
    for s in ["www.example.com", "no-cache", "custom-key", "custom-value", "302", "private", "Mon, 21 Oct 2013 20:13:21 GMT", "https://www.example.com"] {
        var b = tls.Buf.new();
        http3.huffmanEncode(ref b, s.cstr(), s.len);
        let enc = b.toList();
        let back = http3.huffmanDecode(enc.asSlice().data(), enc.len()).or("(error)");
        print("{s}: {hex.encode(enc)}, decodes back {back == s}");
    }
    let bad = h("ffffffff");
    match http3.huffmanDecode(bad.asSlice().data(), bad.len()) {
        Ok(s) => print("EOS in the data: decoded (bad)"),
        Err(e) => print("EOS in the data: {e.message()}"),
    }
    let badPad = h("f1e3c2e5f23a6ba0ab90f4fe");
    match http3.huffmanDecode(badPad.asSlice().data(), badPad.len()) {
        Ok(s) => print("padding with a zero bit: decoded (bad)"),
        Err(e) => print("padding with a zero bit: {e.message()}"),
    }

    print("== integers (RFC 7541 C.1)");
    for c in [(5, 10), (5, 1337), (8, 42)] {
        let (n, v) = c;
        var b = tls.Buf.new();
        http3.putInt(ref b, n, 0, v);
        let bytes = b.toList();
        var r = tls.Rd.over(bytes);
        let x = http3.getInt(ref r, n).or(-1);
        print("{v} with a {n}-bit prefix: {hex.encode(bytes)}, reads back {x}");
    }

    print("== round trip, static table and Huffman");
    let List<http.Header> fields = [
        http.Header { name: ":method", value: "GET" }, http.Header { name: ":scheme", value: "https" },
        http.Header { name: ":authority", value: "example.com" }, http.Header { name: ":path", value: "/a/b?c=d" },
        http.Header { name: "user-agent", value: "bismuth" }, http.Header { name: "x-custom", value: "value with spaces" },
        http.Header { name: "accept", value: "*/*" },
    ];
    let enc = http3.encodeFields(fields);
    var d3 = http3.Decoder.new(0);
    match ref d3.decode(enc, 0) {
        Ok(r) => {
            let (fs, ack) = r;
            print("{enc.len()} bytes: [{show(fs)}]");
        },
        Err(e) => print("round trip: {e.message()}"),
    }

    print("== refused");
    var d4 = http3.Decoder.new(0);
    decode(ref d4, "dynamic reference with no table", "038110", 4);
    decode(ref d4, "static index 99", "0000ff24", 0);
    decode(ref d4, "truncated string", "0000510b2f69", 0);
    encoder(ref d4, "capacity above the advertised 0", "3fbd01");
    var d5 = http3.Decoder.new(220);
    decode(ref d5, "entries not received (blocked)", "03811011", 4);
}
