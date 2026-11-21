// std.crypto's P-256 against RFC 6979 A.2.5 (key pair and deterministic
// ECDSA-SHA-256 signatures of "sample" and "test") and NIST's ECC CDH
// primitive test vectors (KAS ECC CDH, COUNT 0); SEC1 encodings, and
// rejected points and signatures.
import std.crypto;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn main() : void ! crypto.CryptoError {
    let key = crypto.P256Key.fromBytes(h("c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721"))?;
    let pub = key.publicKey();
    print("public     {pub.encode():hex}");
    print("compressed {pub.encodeCompressed():hex}");
    for m in ["sample", "test"] {
        let sig = key.sign(m.bytes());
        print("{m}: r {sig.asSlice().sub(0, 32).toList():hex}");
        print("{m}: s {sig.asSlice().sub(32, 64).toList():hex}");
        print("  verify {pub.verify(m.bytes(), sig)} other message {pub.verify("other".bytes(), sig)}");
        print("  digest {crypto.constantTimeEqual(key.signDigest(crypto.sha256(m.bytes())), sig)} {pub.verifyDigest(crypto.sha256(m.bytes()), sig)}");
    }

    // ECDH
    let iut = crypto.P256Key.fromBytes(h("7d7dc5f71eb29ddaf80d6214632eeae03d9058af1fb6d22ed80badb62bc1a534"))?;
    let cavs = crypto.P256PublicKey.decode(h("04700c48f77f56584c5cc632ca65640db91b6bacce3a4df6b42ce7cc838833d287db71e509e3fd9b060ddb20ba5c51dcc5948d46fbf640dfe0441782cab85fa4ac"))?;
    print("iut public {iut.publicKey().encode():hex}");
    print("shared     {iut.sharedSecret(cavs)?:hex}");
    let a = crypto.P256Key.generate()?;
    let b = crypto.P256Key.generate()?;
    print("agree {crypto.constantTimeEqual(a.sharedSecret(b.publicKey())?, b.sharedSecret(a.publicKey())?)}");
    let fresh = a.sign("message".bytes());
    print("fresh verify {a.publicKey().verify("message".bytes(), fresh)} by another key {b.publicKey().verify("message".bytes(), fresh)}");
    let again = crypto.P256Key.fromBytes(a.bytes())?;
    print("bytes roundtrip {crypto.constantTimeEqual(again.bytes(), a.bytes())}");

    // SEC1: compressed and uncompressed decode to the same key
    let c = crypto.P256PublicKey.decode(pub.encodeCompressed())?;
    print("compressed decodes {crypto.constantTimeEqual(c.encode(), pub.encode())}");
    let c2 = crypto.P256PublicKey.decode(cavs.encodeCompressed())?;
    print("odd y decodes {crypto.constantTimeEqual(c2.encode(), cavs.encode())}");
    var off = pub.encode();
    off[64] = off[64] ^ 1;
    print("off the curve {crypto.P256PublicKey.decode(off).isErr()}");
    print("x = p {crypto.P256PublicKey.decode(h("02ffffffff00000001000000000000000000000000ffffffffffffffffffffffff")).isErr()}");
    print("bad prefix {crypto.P256PublicKey.decode(h("05{"00".repeat(64)}")).isErr()} short {crypto.P256PublicKey.decode(h("04")).isErr()}");
    // a compressed x with no square root
    print("no root {crypto.P256PublicKey.decode(h("02{"00".repeat(31)}01")).isErr()}");

    // private keys out of range
    print("zero key {crypto.P256Key.fromBytes(h("00".repeat(32))).isErr()} n {crypto.P256Key.fromBytes(h("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551")).isErr()} n-1 {crypto.P256Key.fromBytes(h("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632550")).isOk()}");

    // signatures with r or s out of range
    let sig = key.sign("sample".bytes());
    let n = "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551";
    let r = hex.encode(sig.asSlice().sub(0, 32).toList());
    let s = hex.encode(sig.asSlice().sub(32, 64).toList());
    print("r = 0 {pub.verify("sample".bytes(), h("{"00".repeat(32)}{s}"))} s = 0 {pub.verify("sample".bytes(), h("{r}{"00".repeat(32)}"))} s = n {pub.verify("sample".bytes(), h("{r}{n}"))} short {pub.verify("sample".bytes(), h(r))}");
}
