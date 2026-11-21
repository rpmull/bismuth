// std.crypto's ChaCha20, Poly1305, ChaCha20-Poly1305 and XChaCha20-Poly1305
// against RFC 8439's examples (2.4.2, 2.5.2, 2.8.2, A.3 and A.5), and
// HChaCha20 and XChaCha20-Poly1305 against draft-irtf-cfrg-xchacha-03.
import std.crypto;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn range(int lo, int n) : List<u8> {
    var out = List<u8>();
    for i in 0..n { ref out.push(u8.wrap(lo + i)); }
    out
}

const SUNSCREEN = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";

fn main() : void ! crypto.CryptoError {
    // 2.4.2
    let ct = crypto.chacha20(range(0, 32), h("000000000000004a00000000"), 1, SUNSCREEN.bytes())?;
    print("chacha20 {ct:hex}");
    let back = crypto.chacha20(range(0, 32), h("000000000000004a00000000"), 1, ct)?;
    print("roundtrip {crypto.constantTimeEqual(back, SUNSCREEN.bytes())}");

    // the stream in uneven pieces matches the one-shot call
    var data = List<u8>();
    for i in 0..1000 { ref data.push(u8.wrap(i * 13 + 5)); }
    let whole = crypto.chacha20(range(7, 32), range(3, 12), 9, data)?;
    var s = crypto.ChaCha20.new(range(7, 32), range(3, 12), 9)?;
    var pieces = List<u8>();
    var at = 0;
    var piece = 1;
    while at < data.len {
        let n = min(piece, data.len - at);
        ref pieces.append(ref s.xor(data.asSlice().sub(at, at + n).toList()));
        at += n;
        piece = piece * 3 % 97 + 1;
    }
    print("stream pieces match {crypto.constantTimeEqual(whole, pieces)}");

    // 2.5.2 and A.3's edge cases
    print("poly1305 {crypto.poly1305(h("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b"), "Cryptographic Forum Research Group".bytes())?:hex}");
    let m10 = "e33594d7505e43b900000000000000003394d7505e4379cd01000000000000000000000000000000000000000000000001000000000000000000000000000000";
    let polys = [
        ["0200000000000000000000000000000000000000000000000000000000000000", "ffffffffffffffffffffffffffffffff"],
        ["02000000000000000000000000000000ffffffffffffffffffffffffffffffff", "02000000000000000000000000000000"],
        ["0100000000000000000000000000000000000000000000000000000000000000", "fffffffffffffffffffffffffffffffff0ffffffffffffffffffffffffffffff11000000000000000000000000000000"],
        ["0100000000000000000000000000000000000000000000000000000000000000", "fffffffffffffffffffffffffffffffffbfefefefefefefefefefefefefefefe01010101010101010101010101010101"],
        ["0200000000000000000000000000000000000000000000000000000000000000", "fdffffffffffffffffffffffffffffff"],
        ["0100000000000000040000000000000000000000000000000000000000000000", m10],
        ["0100000000000000040000000000000000000000000000000000000000000000", m10.sub(0, 96)],
    ];
    for v in polys { print("  {crypto.poly1305(h(v[0]), h(v[1]))?:hex}"); }
    var p = crypto.Poly1305.new(range(1, 32))?;
    for i in 0..data.len { ref p.update(data.asSlice().sub(i, i + 1).toList()); }
    print("poly1305 bytewise matches {crypto.constantTimeEqual(p.finish(), crypto.poly1305(range(1, 32), data)?)}");

    // 2.8.2
    let aead = crypto.ChaCha20Poly1305.new(range(0x80, 32))?;
    let aad = h("50515253c0c1c2c3c4c5c6c7");
    let sealed = aead.seal(h("070000004041424344454647"), SUNSCREEN.bytes(), aad)?;
    print("aead {sealed:hex}");
    let opened = aead.open(h("070000004041424344454647"), sealed, aad)?;
    print("open {crypto.constantTimeEqual(opened, SUNSCREEN.bytes())}");
    var bad = sealed;
    bad[5] = bad[5] ^ 1;
    print("tampered ciphertext {aead.open(h("070000004041424344454647"), bad, aad).isErr()}");
    var badTag = sealed;
    badTag[sealed.len - 1] = badTag[sealed.len - 1] ^ 0x80;
    print("tampered tag {aead.open(h("070000004041424344454647"), badTag, aad).isErr()}");
    print("other aad {aead.open(h("070000004041424344454647"), sealed, h("50")).isErr()}");
    print("short {aead.open(h("070000004041424344454647"), h("0011"), aad).isErr()}");
    let empty = aead.seal(h("070000004041424344454647"), List<u8>(), List<u8>())?;
    let emptyOpen = aead.open(h("070000004041424344454647"), empty, List<u8>())?;
    print("empty {empty.len} {emptyOpen.len}");

    // A.5
    let a5 = crypto.ChaCha20Poly1305.new(h("1c9240a5eb55d38af333888604f6b5f0473917c1402b80099dca5cbc207075c0"))?;
    let a5ct = h("64a0861575861af460f062c79be643bd5e805cfd345cf389f108670ac76c8cb24c6cfc18755d43eea09ee94e382d26b0bdb7b73c321b0100d4f03b7f355894cf332f830e710b97ce98c8a84abd0b948114ad176e008d33bd60f982b1ff37c8559797a06ef4f0ef61c186324e2b3506383606907b6a7c02b0f9f6157b53c867e4b9166c767b804d46a59b5216cde7a4e99040c5a40433225ee282a1b0a06c523eaf4534d7f83fa1155b0047718cbc546a0d072b04b3564eea1b422273f548271a0bb2316053fa76991955ebd63159434ecebb4e466dae5a1073a6727627097a1049e617d91d361094fa68f0ff77987130305beaba2eda04df997b714d6c6f2c29a6ad5cb4022b02709beead9d67890cbb22392336fea1851f38");
    let a5pt = a5.open(h("000000000102030405060708"), a5ct, h("f33388860000000000004e91"))?;
    let text = unsafe { strFromBytes(a5pt.asSlice().data(), a5pt.len) };
    print("a.5 {text}");

    // XChaCha
    print("hchacha20 {crypto.hchacha20(range(0, 32), h("000000090000004a0000000031415927"))?:hex}");
    let x = crypto.XChaCha20Poly1305.new(range(0x80, 32))?;
    let xs = x.seal(range(0x40, 24), SUNSCREEN.bytes(), aad)?;
    print("xchacha20-poly1305 {xs:hex}");
    print("xopen {crypto.constantTimeEqual(x.open(range(0x40, 24), xs, aad)?, SUNSCREEN.bytes())}");
    print("xtampered {x.open(range(0x41, 24), xs, aad).isErr()}");
    let xstream = crypto.chacha20(range(0x80, 32), range(0x40, 24), 1, SUNSCREEN.bytes())?;
    print("xchacha20 matches the aead's ciphertext {crypto.constantTimeEqual(xstream, xs.asSlice().sub(0, xstream.len).toList())}");
    print("bad key {crypto.ChaCha20Poly1305.new(range(0, 31)).isErr()} bad nonce {aead.seal(range(0, 8), data, aad).isErr()}");
}
