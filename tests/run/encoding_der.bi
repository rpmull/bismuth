// std.encoding.der and std.encoding.pem: X.690's DER rules (minimal
// lengths and integers, no indefinite lengths), examples from X.690 and
// RFC 5280 (OIDs, lengths of 127, 128 and 256 bytes), and PEM blocks with
// surrounding text and CRLF line ends (RFC 7468).
import std.encoding.der;
import std.encoding.hex;
import std.encoding.pem;

fn h(str s) : List<u8> { hex.decode(s.replace(" ", "")).expect("hex") }

fn bytes(int n, u8 b) : List<u8> {
    var out = List<u8>();
    for i in 0..n { ref out.push(b); }
    out
}

fn show(view List<u8> b) : str {
    if b.len() <= 12 { return hex.encode(b); }
    "{hex.encode(b.asSlice().sub(0, 8).toList())}... ({b.len()} bytes)"
}

fn readErr(str text) : str {
    var r = der.Reader.new(h(text));
    match ref r.read() {
        Ok(e) => "ok tag {e.tag} len {e.len()}",
        Err(e) => e.message(),
    }
}

fn intErr(str text) : str {
    var r = der.Reader.new(h(text));
    match ref r.readUnsigned() {
        Ok(v) => "ok {v:hex}",
        Err(e) => e.message(),
    }
}

fn signedErr(str text) : str {
    var r = der.Reader.new(h(text));
    match ref r.readInt() {
        Ok(v) => "ok {v}",
        Err(e) => e.message(),
    }
}

fn main() : void ! der.DerError {
    // integers
    for v in [0, 1, 127, 128, 255, 256, -1, -128, -129, 9223372036854775807] {
        var w = der.Writer.new();
        ref w.writeInt(v);
        let b = ref w.take();
        var r = der.Reader.new(b);
        print("int {v}: {b:hex} reads {ref r.readInt()?}");
    }
    for m in ["00", "7f", "80", "0080", "000001", "ffff"] {
        var w = der.Writer.new();
        ref w.writeUnsigned(h(m));
        let b = ref w.take();
        var r = der.Reader.new(b);
        print("unsigned {m}: {b:hex} reads {ref r.readUnsigned()?:hex}");
    }

    // lengths: short form up to 127, then 81 xx, 82 xx xx
    for n in [0, 127, 128, 255, 256, 65536] {
        var w = der.Writer.new();
        ref w.begin(der.SEQUENCE);
        ref w.writeOctetString(bytes(n, 0xaa));
        ref w.end();
        let b = ref w.take();
        var r = der.Reader.new(b);
        var s = ref r.readSequence()?;
        let o = ref s.readOctetString()?;
        print("octets {n}: {show(b)} reads {o.len()}");
    }

    // object identifiers
    for oid in ["1.2.840.113549.1.1.11", "2.5.4.3", "1.3.101.112", "2.999.3", "0.39", "1.2.840.10045.3.1.7", "2.16.840.1.101.3.4.2.1"] {
        var w = der.Writer.new();
        ref w.writeOid(oid);
        let b = ref w.take();
        var r = der.Reader.new(b);
        print("oid {oid}: {b:hex} reads {ref r.readOid()?}");
    }
    print("bad oids {der.oidBytes("1") == null} {der.oidBytes("3.1") == null} {der.oidBytes("1.40") == null} {der.oidBytes("1.2.x") == null}");

    // a structure with explicit tags, booleans, strings, bit strings, null
    var w = der.Writer.new();
    ref w.begin(der.SEQUENCE);
    ref w.begin(der.explicit(0));
    ref w.writeInt(2);
    ref w.end();
    ref w.writeBool(true);
    ref w.writeUtf8("héllo");
    ref w.writePrintable("Example CA");
    ref w.writeBitString(h("0102"));
    ref w.writeNull();
    ref w.end();
    let doc = ref w.take();
    print("doc {doc:hex}");
    var top = der.Reader.new(doc);
    var r = ref top.readSequence()?;
    var v = ref r.readExplicit(0)?;
    if v != null { print("  [0] {ref v.readInt()?}"); }
    let missing = ref r.readExplicit(1)?;
    print("  [1] present {missing != null}");
    print("  bool {ref r.readBool()?} utf8 {ref r.readString()?} printable {ref r.readString()?}");
    print("  bits {ref r.readBitString()?:hex}");
    print("  next {der.tagName(r.peekTag())}");
    ref r.readNull()?;
    print("  end {r.isEmpty()} {der.tagName(r.peekTag())}");
    r.finish()?;
    top.finish()?;
    var bits = der.Reader.new(h("030206c0"));
    let (kb, unused) = ref bits.readBits()?;
    print("key usage bits {kb:hex} unused {unused}");

    // strict DER
    print("indefinite: {readErr("3080020100 0000")}");
    print("long form for 5: {readErr("04 81 05 0102030405")}");
    print("leading zero length: {readErr("04 82 0005 0102030405")}");
    print("past the end: {readErr("04 05 0102")}");
    print("high tag: {readErr("1f 81 00 00")}");
    print("empty: {readErr("")}");
    print("negative: {intErr("0201 80")}");
    print("non-minimal: {intErr("0202 0001")}");
    print("non-minimal ff: {signedErr("0202 ff80")} minimal: {signedErr("0202 ff7f")}");
    print("wrong tag: {intErr("0401 00")}");
    var extra = der.Reader.new(h("0500 0500"));
    ref extra.readNull()?;
    print("trailing: {extra.finish().isErr()}");

    // PEM
    let text = pem.encode("CERTIFICATE", bytes(100, 0x42));
    print(text.trimEnd());
    let crlf = "intro text\r\n{text.replace("\n", "\r\n")}{pem.encode("PRIVATE KEY", h("0102"))}trailer";
    let blocks = pem.decodeAll(crlf).expect("pem");
    for b in blocks { print("block {b.label} {show(b.bytes)}"); }
    print("headers refused {pem.decode("-----BEGIN X-----\nProc-Type: 4,ENCRYPTED\nAAAA\n-----END X-----\n").isErr()}");
    print("no end {pem.decode("-----BEGIN X-----\nAAAA\n").isErr()} mismatched end {pem.decode("-----BEGIN X-----\nAAAA\n-----END Y-----\n").isErr()}");
    print("no block {pem.decode("nothing here").isErr()} {pem.decodeAll("nothing here").expect("pem").len()}");
}
