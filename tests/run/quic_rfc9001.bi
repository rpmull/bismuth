// QUIC's packet protection against RFC 9001 Appendix A byte for byte:
// the Initial keys from the client's destination connection ID (A.1),
// the client's and the server's protected Initial packets (A.2, A.3),
// the Retry integrity tag (A.4) and a ChaCha20-Poly1305 short header
// packet (A.5), each both sealed and opened; RFC 9000's variable-length
// integer and packet number examples (A.1 to A.3); and transport
// parameters through encoding and decoding.
import std.net.quic;
import std.net.tls;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn hx(view List<str> parts) : List<u8> { h(parts.join("")) }

fn same(view List<u8> got, view List<u8> want) : str { tls.sameBytes(got, want) ? "ok" : "MISMATCH\n  got  {hex.encode(got)}\n  want {hex.encode(want)}" }

fn zeros(int n) : List<u8> {
    var out = List<u8>();
    for i in 0..n { ref out.push(0); }
    out
}

fn cat(view List<u8> a, view List<u8> b) : List<u8> {
    var out = a;
    ref out.append(b);
    out
}

// seal protects header + payload (packet number pn of pnLen bytes at the
// end of the header) and returns the packet.
fn seal(view quic.Keys k, view List<u8> header, view List<u8> payload, int pn) : List<u8> unsafe {
    var p = cat(cat(header, payload), zeros(16));
    let pnLen = int(header[0] & 3) + 1;
    k.seal(p.asSlice().data(), header.len(), pnLen, pn, payload.len());
    p
}

// open removes the protection of a packet whose packet number starts at
// pnOff, given the largest packet number received before; it returns
// the header and the payload.
fn open(view quic.Keys k, view List<u8> packet, int pnOff, int largest) : (List<u8>, List<u8>, int) unsafe {
    var p = packet;
    let d = p.asSlice().data();
    let pnLen = k.unprotectHeader(d, p.len(), pnOff);
    var trunc = 0;
    for i in 0..pnLen { trunc = (trunc << 8) | int(d[pnOff + i]); }
    let pn = quic.decodePn(largest, trunc, pnLen);
    let hdrLen = pnOff + pnLen;
    if !k.open(d, hdrLen, pn, p.len() - hdrLen) { return (List<u8>(), List<u8>(), -1); }
    (p.asSlice().sub(0, hdrLen).toList(), p.asSlice().sub(hdrLen, p.len() - 16).toList(), pn)
}

fn main() unsafe {
    print("== RFC 9000 A.1: variable-length integers");
    for x in ["c2197c5eff14e88c", "9d7f3e7d", "7bbd", "25", "4025"] {
        let b = h(x);
        var r = tls.Rd.over(b);
        let v = quic.getVarint(ref r);
        var w = tls.Buf.new();
        quic.putVarint(ref w, v);
        print("{x} = {v}, shortest {hex.encode(w.toList())}");
    }
    print("== RFC 9000 A.2, A.3: packet numbers");
    print("0xac5c02 after 0xabe8b3: {quic.pnLength(0xac5c02, 0xabe8b3)} bytes");
    print("0xace8fe after 0xabe8b3: {quic.pnLength(0xace8fe, 0xabe8b3)} bytes");
    print("0x9b32 after 0xa82f30ea: 0x{quic.decodePn(0xa82f30ea, 0x9b32, 2):x}");

    print("== A.1: keys");
    let dcid = h("8394c8f03e515708");
    let (cs, ss) = quic.initialSecrets(dcid);
    print("client_initial_secret: {same(cs, h("c00cf151ca5be075ed0ebfb5c80323c42d6b7db67881289af4008f1f6c357aea"))}");
    print("server_initial_secret: {same(ss, h("3c199828fd139efd216c155ad844cc81fb82fa8d7446fa7d78be803acdda951b"))}");
    let (ck, sk) = quic.initialKeys(dcid);
    var [5]u8 m;
    let mp = mem.cast<u8>(mem.addr(m));
    ck.mask(h("d1b1c98dd7689fb8ec11d242b123dc9b").asSlice().data(), mp);
    print("client hp mask: {hex.encode(Slice<u8>.fromRaw(mp, 5).toList())}");
    sk.mask(h("2cd0991cd25b0aac406a5816b6394100").asSlice().data(), mp);
    print("server hp mask: {hex.encode(Slice<u8>.fromRaw(mp, 5).toList())}");

    print("== A.2: client Initial");
    let crypto = hx([
        "060040f1010000ed0303ebf8fa56f12939b9584a3896472ec40bb863cfd3e868",
        "04fe3a47f06a2b69484c00000413011302010000c000000010000e00000b6578",
        "616d706c652e636f6dff01000100000a00080006001d00170018001000070005",
        "04616c706e000500050100000000003300260024001d00209370b2c9caa47fba",
        "baf4559fedba753de171fa71f50f1ce15d43e994ec74d748002b000302030400",
        "0d0010000e0403050306030203080408050806002d00020101001c0002400100",
        "3900320408ffffffffffffffff05048000ffff07048000ffff08011001048000",
        "75300901100f088394c8f03e51570806048000ffff"]);
    let clientPayload = cat(crypto, zeros(917));
    let clientHeader = h("c300000001088394c8f03e5157080000449e00000002");
    let clientPacket = hx([
        "c000000001088394c8f03e5157080000449e7b9aec34d1b1c98dd7689fb8ec11",
        "d242b123dc9bd8bab936b47d92ec356c0bab7df5976d27cd449f63300099f399",
        "1c260ec4c60d17b31f8429157bb35a1282a643a8d2262cad67500cadb8e7378c",
        "8eb7539ec4d4905fed1bee1fc8aafba17c750e2c7ace01e6005f80fcb7df6212",
        "30c83711b39343fa028cea7f7fb5ff89eac2308249a02252155e2347b63d58c5",
        "457afd84d05dfffdb20392844ae812154682e9cf012f9021a6f0be17ddd0c208",
        "4dce25ff9b06cde535d0f920a2db1bf362c23e596d11a4f5a6cf3948838a3aec",
        "4e15daf8500a6ef69ec4e3feb6b1d98e610ac8b7ec3faf6ad760b7bad1db4ba3",
        "485e8a94dc250ae3fdb41ed15fb6a8e5eba0fc3dd60bc8e30c5c4287e53805db",
        "059ae0648db2f64264ed5e39be2e20d82df566da8dd5998ccabdae053060ae6c",
        "7b4378e846d29f37ed7b4ea9ec5d82e7961b7f25a9323851f681d582363aa5f8",
        "9937f5a67258bf63ad6f1a0b1d96dbd4faddfcefc5266ba6611722395c906556",
        "be52afe3f565636ad1b17d508b73d8743eeb524be22b3dcbc2c7468d54119c74",
        "68449a13d8e3b95811a198f3491de3e7fe942b330407abf82a4ed7c1b311663a",
        "c69890f4157015853d91e923037c227a33cdd5ec281ca3f79c44546b9d90ca00",
        "f064c99e3dd97911d39fe9c5d0b23a229a234cb36186c4819e8b9c5927726632",
        "291d6a418211cc2962e20fe47feb3edf330f2c603a9d48c0fcb5699dbfe58964",
        "25c5bac4aee82e57a85aaf4e2513e4f05796b07ba2ee47d80506f8d2c25e50fd",
        "14de71e6c418559302f939b0e1abd576f279c4b2e0feb85c1f28ff18f58891ff",
        "ef132eef2fa09346aee33c28eb130ff28f5b766953334113211996d20011a198",
        "e3fc433f9f2541010ae17c1bf202580f6047472fb36857fe843b19f5984009dd",
        "c324044e847a4f4a0ab34f719595de37252d6235365e9b84392b061085349d73",
        "203a4a13e96f5432ec0fd4a1ee65accdd5e3904df54c1da510b0ff20dcc0c77f",
        "cb2c0e0eb605cb0504db87632cf3d8b4dae6e705769d1de354270123cb11450e",
        "fc60ac47683d7b8d0f811365565fd98c4c8eb936bcab8d069fc33bd801b03ade",
        "a2e1fbc5aa463d08ca19896d2bf59a071b851e6c239052172f296bfb5e724047",
        "90a2181014f3b94a4e97d117b438130368cc39dbb2d198065ae3986547926cd2",
        "162f40a29f0c3c8745c0f50fba3852e566d44575c29d39a03f0cda721984b6f4",
        "40591f355e12d439ff150aab7613499dbd49adabc8676eef023b15b65bfc5ca0",
        "6948109f23f350db82123535eb8a7433bdabcb909271a6ecbcb58b936a88cd4e",
        "8f2e6ff5800175f113253d8fa9ca8885c2f552e657dc603f252e1a8e308f76f0",
        "be79e2fb8f5d5fbbe2e30ecadd220723c8c0aea8078cdfcb3868263ff8f09400",
        "54da48781893a7e49ad5aff4af300cd804a6b6279ab3ff3afb64491c85194aab",
        "760d58a606654f9f4400e8b38591356fbf6425aca26dc85244259ff2b19c41b9",
        "f96f3ca9ec1dde434da7d2d392b905ddf3d1f9af93d1af5950bd493f5aa731b4",
        "056df31bd267b6b90a079831aaf579be0a39013137aac6d404f518cfd4684064",
        "7e78bfe706ca4cf5e9c5453e9f7cfd2b8b4c8d169a44e55c88d4a9a7f9474241",
        "e221af44860018ab0856972e194cd934"]);
    let sealedC = seal(ck, clientHeader, clientPayload, 2);
    print("sealed ({sealedC.len()} bytes): {same(sealedC, clientPacket)}");
    let (oh, op, opn) = open(ck, clientPacket, 18, -1);
    print("opened: packet {opn}, header {same(oh, clientHeader)}, payload {same(op, clientPayload)}");

    print("== A.3: server Initial");
    let serverHeader = h("c1000000010008f067a5502a4262b50040750001");
    let serverPayload = hx([
        "02000000000600405a020000560303eefce7f7b37ba1d1632e96677825ddf739",
        "88cfc79825df566dc5430b9a045a1200130100002e00330024001d00209d3c94",
        "0d89690b84d08a60993c144eca684d1081287c834d5311bcf32bb9da1a002b00",
        "020304"]);
    let serverPacket = hx([
        "cf000000010008f067a5502a4262b5004075c0d95a482cd0991cd25b0aac406a",
        "5816b6394100f37a1c69797554780bb38cc5a99f5ede4cf73c3ec2493a1839b3",
        "dbcba3f6ea46c5b7684df3548e7ddeb9c3bf9c73cc3f3bded74b562bfb19fb84",
        "022f8ef4cdd93795d77d06edbb7aaf2f58891850abbdca3d20398c276456cbc4",
        "2158407dd074ee"]);
    print("sealed: {same(seal(sk, serverHeader, serverPayload, 1), serverPacket)}");
    let (sh, spay, spn) = open(sk, serverPacket, 18, -1);
    print("opened: packet {spn}, header {same(sh, serverHeader)}, payload {same(spay, serverPayload)}");
    var tampered = serverPacket;
    tampered[40] = tampered[40] ^ 1;
    let (th, tp, tpn) = open(sk, tampered, 18, -1);
    print("one bit flipped: opened {tpn >= 0}");

    print("== A.4: Retry");
    let retry = h("ff000000010008f067a5502a4262b5746f6b656e04a265ba2eff4d829058fb3f0f2496ba");
    let tag = quic.retryTag(dcid, retry.asSlice().data(), retry.len() - 16);
    print("integrity tag: {same(tag, retry.asSlice().sub(retry.len() - 16, retry.len()).toList())}");
    let other = quic.retryTag(h("0000000000000000"), retry.asSlice().data(), retry.len() - 16);
    print("for another original ID: {tls.sameBytes(other, tag) ? "same (bad)" : "differs"}");

    print("== A.5: ChaCha20-Poly1305 short header");
    let secret = h("9ac312a7f877468ebe69422748ad00a15443f18203a07d6060f688f30f21632b");
    let ch = quic.packetKeys(tls.TLS_CHACHA20_POLY1305_SHA256, secret);
    let ku = quic.nextKeys(ch);
    print("key update secret: {same(ku.secret, h("1223504755036d556342ee9361d253421a826c9ecdf3c7148684b36b714881f9"))}");
    let shortPacket = h("4cfe4189655e5cd55c41f69080575d7999c25a5bfb");
    print("sealed: {same(seal(ch, h("4200bff4"), h("01"), 654360564), shortPacket)}");
    let (ch2, cp, cpn) = open(ch, shortPacket, 1, 654360563);
    print("opened: packet {cpn}, header {hex.encode(ch2)}, payload {hex.encode(cp)}");

    print("== transport parameters");
    var p = quic.Params {
        originalDcid: dcid, maxIdleTimeout: 30000, statelessResetToken: zeros(16), initialMaxData: 1048576,
        initialMaxStreamDataBidiLocal: 65536, initialMaxStreamsBidi: 100, activeConnectionIdLimit: 4,
        initialScid: h("f067a5502a4262b5"), maxDatagramFrameSize: 65535, disableActiveMigration: true,
    };
    let enc = p.encode();
    match quic.decodeParams(enc, true) {
        Ok(q) => print("round trip: idle {q.maxIdleTimeout} data {q.initialMaxData} bidi {q.initialMaxStreamsBidi} cids {q.activeConnectionIdLimit} datagrams {q.maxDatagramFrameSize} migration off {q.disableActiveMigration} odcid {hex.encode(q.originalDcid ?? List<u8>())}"),
        Err(e) => print("round trip failed: {e}"),
    }
    match quic.decodeParams(enc, false) {
        Ok(q) => print("from a client: accepted (bad)"),
        Err(e) => print("from a client: {e}"),
    }
    match quic.decodeParams(h("0301ff"), true) {
        Ok(q) => print("truncated: accepted (bad)"),
        Err(e) => print("truncated: {e}"),
    }
    match quic.decodeParams(h("03024000"), true) {
        Ok(q) => print("max_udp_payload_size 0: accepted (bad)"),
        Err(e) => print("max_udp_payload_size 0: {e}"),
    }
    match quic.decodeParams(h("0e01020e0102"), true) {
        Ok(q) => print("twice: accepted (bad)"),
        Err(e) => print("twice: {e}"),
    }
}
