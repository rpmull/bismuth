// std.os.dbus without a bus: signatures and names, marshalling against
// bytes captured with dbus-monitor --binary from libdbus (dbus-send,
// dbus-daemon) and GDBus (gdbus emit), a big-endian message, descriptors,
// malformed input, addresses and match rules.
import std.os.dbus;
import std.encoding.hex;

// dbus-send --dest=org.freedesktop.DBus ... Hello, as the daemon passed it on
const HELLO = "6c01000100000000010000007d00000001016f00150000002f6f72672f667265656465736b746f702f4442757300000006017300140000006f72672e667265656465736b746f702e444275730000000002017300140000006f72672e667265656465736b746f702e4442757300000000030173000500000048656c6c6f00000007017300040000003a312e3100000000";
const HELLO_REPLY = "6c02010109000000010000003d00000006017300040000003a312e31000000000501750001000000080167000173000007017300140000006f72672e667265656465736b746f702e4442757300000000040000003a312e3100";
const OWNER_CHANGED = "6c0401011d000000050000008900000001016f00150000002f6f72672f667265656465736b746f702f4442757300000002017300140000006f72672e667265656465736b746f702e444275730000000003017300100000004e616d654f776e65724368616e676564000000000000000007017300140000006f72672e667265656465736b746f702e444275730000000008016700037373730000000000000000040000003a312e31000000000000000000000000040000003a312e3100";
const GET_OWNER = "6c01000119000000020000008d00000001016f00150000002f6f72672f667265656465736b746f702f4442757300000002017300140000006f72672e667265656465736b746f702e4442757300000000030173000c0000004765744e616d654f776e65720000000006017300140000006f72672e667265656465736b746f702e4442757300000000080167000173000007017300040000003a312e3100000000140000006f72672e667265656465736b746f702e4442757300";
const GET_OWNER_REPLY = "6c02010119000000030000003d00000006017300040000003a312e31000000000501750002000000080167000173000007017300140000006f72672e667265656465736b746f702e4442757300000000140000006f72672e667265656465736b746f702e4442757300";
// dbus-send --type=signal /org/example/Obj org.example.Iface.Changed string:hello uint32:7
//   array:string:a,bc dict:string:int32:k1,1,k2,-2 variant:int16:-3 objpath:/a/b boolean:true
//   double:1.5 byte:255 int64:-9 uint64:18446744073709551615
const LIBDBUS_SIGNAL = "6c04010180000000020000007500000001016f00100000002f6f72672f6578616d706c652f4f626a000000000000000002017300110000006f72672e6578616d706c652e49666163650000000000000003017300070000004368616e67656400080167001073756173617b73697d766f626479787400000007017300040000003a312e32000000000500000068656c6c6f000000070000000f000000010000006100000002000000626300001c000000020000006b3100000100000000000000020000006b320000feffffff016e0000fdff0000040000002f612f62000000000100000000000000000000000000f83fff00000000000000f7ffffffffffffffffffffffffffffff";
// gdbus emit --object-path /org/example/Obj --signal org.example.Iface.Struct
//   "(1, 'x', [byte 1, 2, 3])" "@a{sv} {'a': <uint16 5>, 'b': <@as []>}" "@ax []"
const GDBUS_SIGNAL = "6c04010140000000020000007500000001016f00100000002f6f72672f6578616d706c652f4f626a000000000000000002017300110000006f72672e6578616d706c652e496661636500000000000000080167000d286973617929617b73767d61780000000000000301730006000000537472756374000007017300040000003a312e330000000001000000010000007800000003000000010203002000000001000000610001710000050000000000010000006200026173000000000000000000000000000000";
// LIBDBUS_SIGNAL's message in big-endian order (no sender reordering)
const BIG_ENDIAN = "4204000100000080000000020000007501016f00000000102f6f72672f6578616d706c652f4f626a000000000000000002017300000000116f72672e6578616d706c652e49666163650000000000000003017300000000074368616e67656400080167001073756173617b73697d766f626479787400000007017300000000043a312e32000000000000000568656c6c6f000000000000070000000f000000016100000000000002626300000000001c000000026b3100000000000100000000000000026b320000fffffffe016e0000fffd0000000000042f612f620000000000000001000000003ff8000000000000ff00000000000000fffffffffffffff7ffffffffffffffff";

fn bytes(str h) : List<u8> { hex.decode(h).expect("hex") }

// bodyOf is the body of an encoded little-endian message.
fn bodyOf(view List<u8> m) : List<u8> {
    let flen = int(m[12]) | (int(m[13]) << 8);
    let start = (16 + flen + 7) & -8;
    m.asSlice().sub(start, m.len).toList()
}

fn signatures() {
    let good = ["", "s", "a\{sv\}", "(ii)", "a(ii)", "aa\{sv\}", "v", "a\{oa\{sa\{sv\}\}\}", "(yqnixtdsogbh)", "ay", "a\{ya(ii)\}"];
    let bad = ["()", "a\{vs\}", "a\{s\}", "a\{sss\}", "\{ss\}", "a", "(i", "i)", "z", "a\{(i)s\}", "(a\{sv\}))"];
    for s in good { print("valid '{s}' {dbus.validSignature(s)}"); }
    for s in bad { print("invalid '{s}' {dbus.validSignature(s)}"); }
    print("32 arrays {dbus.validSignature("a".repeat(32).concat("y"))}, 33 {dbus.validSignature("a".repeat(33).concat("y"))}");
    print("32 structs {dbus.validSignature("(".repeat(32).concat("y").concat(")".repeat(32)))}, 33 {dbus.validSignature("(".repeat(33).concat("y").concat(")".repeat(33)))}");
    print("255 bytes {dbus.validSignature("y".repeat(255))}, 256 {dbus.validSignature("y".repeat(256))}");
    let parts = dbus.splitSignature("sa\{sv}u(ii)aav") ?? [];
    print("split {parts}");
    let one = dbus.isSingleType("a\{sv}");
    print("single 'a\{sv}' {one} 'ss' {dbus.isSingleType("ss")}");
}

fn names() {
    for p in ["/", "/org/freedesktop/DBus", "/a_b/C9", "", "a", "//", "/a/", "/a//b", "/a-b"] { print("path '{p}' {dbus.validObjectPath(p)}"); }
    for n in ["org.freedesktop.DBus", "a.b", "a", "a..b", ".a.b", "a.b.", "a.1b", "org.ex-ample.App"] { print("interface '{n}' {dbus.validInterface(n)}"); }
    for n in ["Hello", "_x9", "9x", "a.b", ""] { print("member '{n}' {dbus.validMember(n)}"); }
    for n in [":1.42", ":1.1-a", "org.ex-ample.App", "org.freedesktop.DBus", "a", "1a.b", ":a"] { print("bus name '{n}' {dbus.validBusName(n)}"); }
}

fn bodies() : void ! dbus.DbusError {
    // dbus-send's arguments, built here
    var d = List<dbus.Entry>();
    ref d.push(dbus.entry(dbus.Value.Str("k1"), dbus.Value.Int32(1)));
    ref d.push(dbus.entry(dbus.Value.Str("k2"), dbus.Value.Int32(-2)));
    let List<dbus.Value> vals = [
        dbus.Value.Str("hello"), dbus.Value.Uint32(7), dbus.strs(["a", "bc"]), dbus.dict("s", "i", d),
        dbus.variant(dbus.Value.Int16(-3)), dbus.Value.ObjectPath("/a/b"), dbus.Value.Bool(true),
        dbus.Value.Double(1.5), dbus.Value.Byte(255), dbus.Value.Int64(-9), dbus.Value.Uint64(18446744073709551615),
    ];
    print("libdbus signature {dbus.bodySignature(vals)}");
    let (b1, f1) = dbus.marshal(vals)?;
    let want1 = bodyOf(bytes(LIBDBUS_SIGNAL));
    print("libdbus body: {b1.len} bytes, same {hex.encode(b1) == hex.encode(want1)}");
    let back = dbus.unmarshal(want1, "suasa\{si\}vobdyxt")?;
    print("unmarshalled equal {dbus.listEquals(back, vals)}");
    for v in back { print("  {v.sig()}: {v.str()}"); }

    // gdbus's arguments
    var opts = dbus.VarDict.new();
    ref opts.set("a", dbus.Value.Uint16(5));
    ref opts.set("b", dbus.strs([]));
    let List<u8> raw = [1, 2, 3];
    let List<dbus.Value> vals2 = [
        dbus.Value.Struct([dbus.Value.Int32(1), dbus.Value.Str("x"), dbus.Value.Bytes(raw)]),
        opts.value(), dbus.array("x", []),
    ];
    let (b2, f2) = dbus.marshal(vals2)?;
    let want2 = bodyOf(bytes(GDBUS_SIGNAL));
    print("gdbus body: {dbus.bodySignature(vals2)}, {b2.len} bytes, same {hex.encode(b2) == hex.encode(want2)}");
    let back2 = dbus.unmarshal(want2, "(isay)a\{sv\}ax")?;
    print("unmarshalled equal {dbus.listEquals(back2, vals2)}");
    for v in back2 { print("  {v.sig()}: {v.str()}"); }
    let dv = back2[1];
    print("get a {dv.get("a")?.asU16() ?? 0} asInt {dv.get("a")?.asInt() ?? -1} b {dv.get("b")?.asStrs() ?? ["?"]} missing {dv.get("c") == null}");
    print("struct items {back2[0].items().len} bytes {back2[0].items()[2].asBytes() ?? []}");

    // values the spec describes but the captures don't hold
    let List<dbus.Value> more = [
        dbus.Value.Signature("a\{sv\}"), dbus.Value.Uint16(0x1234), dbus.Value.Bool(false),
        dbus.array("(yv)", [dbus.Value.Struct([dbus.Value.Byte(1), dbus.variant(dbus.variant(dbus.Value.Str("deep")))])]),
        dbus.paths(["/", "/x"]), dbus.Value.Bytes([]),
    ];
    let (b3, f3) = dbus.marshal(more)?;
    print("more: {dbus.bodySignature(more)} {hex.encode(b3)}");
    let back3 = dbus.unmarshal(b3, dbus.bodySignature(more))?;
    print("unmarshalled equal {dbus.listEquals(back3, more)}: {back3.map(v => v.str()).join(", ")}");
}

fn messages() : void ! dbus.DbusError {
    for h in [HELLO, HELLO_REPLY, OWNER_CHANGED, GET_OWNER, GET_OWNER_REPLY, LIBDBUS_SIGNAL, GDBUS_SIGNAL] {
        let raw = bytes(h);
        let m = dbus.decodeMessage(raw)?;
        print("{m}");
        // encoding again gives the same message (field order may differ)
        let again = dbus.decodeMessage(m.encode(m.serial)?)?;
        let same = again.kind == m.kind && again.serial == m.serial && again.replySerial == m.replySerial &&
            again.path == m.path && again.iface == m.iface && again.member == m.member &&
            again.destination == m.destination && again.sender == m.sender && again.signature == m.signature &&
            dbus.listEquals(again.body, m.body);
        print("  round trip {same}, {raw.len} bytes");
    }
    // the daemon wrote NameOwnerChanged's fields in this side's order
    var noc = dbus.signal("/org/freedesktop/DBus", "org.freedesktop.DBus", "NameOwnerChanged",
        [dbus.Value.Str(":1.1"), dbus.Value.Str(""), dbus.Value.Str(":1.1")]);
    noc.sender = "org.freedesktop.DBus";
    noc.flags = 1;
    print("NameOwnerChanged byte for byte: {hex.encode(noc.encode(5)?) == OWNER_CHANGED}");

    let be = dbus.decodeMessage(bytes(BIG_ENDIAN))?;
    let le = dbus.decodeMessage(bytes(LIBDBUS_SIGNAL))?;
    print("big-endian: {be.member} {be.signature} same body {dbus.listEquals(be.body, le.body)}");
    print("  {be.body[10].str()} {be.body[3].str()}");

    // builders
    let call = dbus.methodCall("org.example.App", "/org/example/App", "org.example.App", "Echo", [dbus.Value.Str("hi")]);
    var c2 = dbus.decodeMessage(call.encode(9)?)?;
    c2.sender = ":1.7";
    let ret = dbus.methodReturn(c2, [dbus.Value.Str("hi")]);
    let err = dbus.errorReply(c2, "org.example.Error.Nope", "no such thing");
    print("{dbus.decodeMessage(ret.encode(10)?)?}");
    let e2 = dbus.decodeMessage(err.encode(11)?)?;
    print("{e2} text '{e2.errorText()}'");
}

fn fds() : void ! dbus.DbusError {
    var m = dbus.signal("/a", "a.b", "C", [dbus.Value.Fd(7), dbus.array("h", [dbus.Value.Fd(9), dbus.Value.Fd(7)])]);
    let (raw, fds) = m.encodeWithFds(3)?;
    print("fds sent {fds}, signature {dbus.bodySignature(m.body)}");
    let back = dbus.decodeMessage(raw, [40, 41, 42])?;
    print("received fds {back.fds} body {back.body.map(v => v.str()).join(", ")}");
    match dbus.decodeMessage(raw, [40]) {
        Ok(x) => print("unexpected ok"),
        Err(e) => print("too few fds: {e}"),
    }
}

fn bad(str what, view List<u8> raw) {
    match dbus.decodeMessage(raw) {
        Ok(m) => print("{what}: unexpected ok"),
        Err(e) => print("{what}: {e}"),
    }
}

fn errors() {
    let good = bytes(GET_OWNER_REPLY);
    bad("truncated", good.asSlice().sub(0, good.len - 1).toList());
    var extra = good.clone();
    ref extra.push(0);
    bad("extra byte", extra);
    var order = good.clone();
    order[0] = 120;
    bad("byte order", order);
    var version = good.clone();
    version[3] = 2;
    bad("version", version);
    var str1 = good.clone();
    str1[good.len - 1] = 65; // the reply string's NUL
    bad("no NUL", str1);
    var utf = good.clone();
    utf[good.len - 5] = 0xff;
    bad("not UTF-8", utf);
    var pad = good.clone();
    pad[30] = 1; // padding after the destination field
    bad("padding", pad);
    var serial = good.clone();
    serial[8] = 0;
    serial[9] = 0;
    bad("serial 0", serial);
    // a body of 'b' holding 2
    let List<u8> b2 = [2, 0, 0, 0];
    match dbus.unmarshal(b2, "b") {
        Ok(v) => print("bool 2: unexpected ok"),
        Err(e) => print("bool 2: {e}"),
    }
    // an array whose length cuts its last element
    let List<u8> arr = [6, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0];
    match dbus.unmarshal(arr, "ai") {
        Ok(v) => print("array: unexpected ok"),
        Err(e) => print("array: {e}"),
    }
    let List<u8> fdIx = [0, 0, 0, 0];
    match dbus.unmarshal(fdIx, "h") {
        Ok(v) => print("fd: unexpected ok"),
        Err(e) => print("fd: {e}"),
    }
    // a variant of a variant of ... 70 deep, then a byte
    var deep = List<u8>();
    for i in 0..70 { ref deep.append([1, 118, 0]); }
    ref deep.append([1, 121, 0, 5]);
    match dbus.unmarshal(deep, "v") {
        Ok(v) => print("variants: unexpected ok"),
        Err(e) => print("variants: {e}"),
    }
    match dbus.unmarshal(deep.asSlice().sub(deep.len - 7, deep.len).toList(), "v") {
        Ok(v) => print("two variants: {v[0].str()} {v[0].asByte() ?? 0}"),
        Err(e) => print("two variants: {e}"),
    }
    match dbus.marshal([dbus.array("s", [dbus.Value.Int32(1)])]) {
        Ok(v) => print("marshal: unexpected ok"),
        Err(e) => print("marshal: {e}"),
    }
    match dbus.marshal([dbus.Value.ObjectPath("no/slash")]) {
        Ok(v) => print("marshal: unexpected ok"),
        Err(e) => print("marshal: {e}"),
    }
    match dbus.signal("/a", "noDots", "X").encode(1) {
        Ok(v) => print("encode: unexpected ok"),
        Err(e) => print("encode: {e}"),
    }
    match dbus.methodCall("", "/a", "", "").encode(1) {
        Ok(v) => print("encode: unexpected ok"),
        Err(e) => print("encode: {e}"),
    }
}

fn addresses() {
    for a in ["unix:path=/run/user/1000/bus", "unix:abstract=/tmp/dbus-AbC,guid=0123abcd", "tcp:host=localhost,port=1234;unix:path=/tmp/a%20b%3bc", "nocolon", "unix:path", "unix:path=%zz", "unix:path=a,path=b"] {
        match dbus.parseAddresses(a) {
            Ok(xs) => {
                var parts = List<str>();
                for x in xs { ref parts.push("{x.transport} path={x.get("path") ?? "-"} abstract={x.get("abstract") ?? "-"} [{x}]"); }
                print("{a} -> {parts.join(" ; ")}");
            },
            Err(e) => print("{a} -> {e}"),
        }
    }
    print("system default {dbus.systemAddress().startsWith("unix:path=")}");
}

fn matches() {
    let m = dbus.Match { iface: "org.example.Iface", member: "Changed", path: "/org/example/Obj", args: ["hello"] };
    print("rule {m.rule()}");
    let q = dbus.Match { sender: "org.example.It's", pathNamespace: "/org/example" };
    print("rule {q.rule()}");
    let s = dbus.decodeMessage(bytes(LIBDBUS_SIGNAL)).expect("decode");
    print("matches {m.matches(s)} {q.matches(s)} {dbus.Match { iface: "org.example.Other" }.matches(s)} {dbus.Match { pathNamespace: "/org/ex" }.matches(s)} {dbus.Match { kind: "method_call" }.matches(s)} {dbus.Match { args: ["bye"] }.matches(s)}");
}

fn main() {
    signatures();
    names();
    bodies().expect("bodies");
    messages().expect("messages");
    fds().expect("fds");
    errors();
    addresses();
    matches();
}
