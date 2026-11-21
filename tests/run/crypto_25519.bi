// std.crypto's X25519 against RFC 7748 (5.2's two examples, 1 and 1000
// iterations of the ladder, 6.1's Diffie-Hellman), and Ed25519 against
// RFC 8032 (7.1's tests 1, 2, 3 and SHA(abc), 7.2's Ed25519ctx and 7.3's
// Ed25519ph), with strict verification's rejections.
import std.crypto;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn main() : void ! crypto.CryptoError {
    print("x25519 {crypto.x25519(h("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4"), h("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c"))?:hex}");
    print("x25519 {crypto.x25519(h("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d"), h("e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493"))?:hex}");
    var k = h("0900000000000000000000000000000000000000000000000000000000000000");
    var u = k;
    for i in 0..1000 {
        let r = crypto.x25519(k, u)?;
        u = k;
        k = r;
        if i == 0 { print("after 1    {k:hex}"); }
    }
    print("after 1000 {k:hex}");
    let alice = crypto.X25519Key.fromBytes(h("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"))?;
    let bob = crypto.X25519Key.fromBytes(h("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb"))?;
    print("alice public {alice.publicKey():hex}");
    print("bob public   {bob.publicKey():hex}");
    print("alice shared {alice.sharedSecret(bob.publicKey())?:hex}");
    print("bob shared   {bob.sharedSecret(alice.publicKey())?:hex}");
    print("base matches {crypto.constantTimeEqual(crypto.x25519Base(alice.bytes())?, alice.publicKey())}");
    // u = 0 and u = 1 are of small order: the result is zero
    print("small order rejected {alice.sharedSecret(h("0000000000000000000000000000000000000000000000000000000000000000")).isErr()} {alice.sharedSecret(h("0100000000000000000000000000000000000000000000000000000000000000")).isErr()}");
    let fresh = crypto.X25519Key.generate()?;
    print("fresh agree {crypto.constantTimeEqual(fresh.sharedSecret(bob.publicKey())?, bob.sharedSecret(fresh.publicKey())?)}");

    let tests = [
        ["9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60", ""],
        ["4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb", "72"],
        ["c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7", "af82"],
        ["833fe62409237b9d62ec77587520911e9a759cec1d19755b7da901b96dca3d42", "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"],
    ];
    for t in tests {
        let key = crypto.Ed25519Key.fromSeed(h(t[0]))?;
        let msg = h(t[1]);
        let sig = key.sign(msg);
        print("ed25519 public {key.publicKey():hex}");
        print("        sig    {sig:hex}");
        print("        verify {crypto.ed25519Verify(key.publicKey(), msg, sig)} seed {crypto.constantTimeEqual(key.seed(), h(t[0]))}");
    }

    let ctxKey = crypto.Ed25519Key.fromSeed(h("0305334e381af78f141cb666f6199f57bc3495335a256a95bd2a55bf546663f6"))?;
    let ctxMsg = h("f726936d19c800494e3fdaff20b276a8");
    let ctxSig = ctxKey.signWithContext(ctxMsg, "foo".bytes())?;
    print("ed25519ctx {ctxKey.publicKey():hex}");
    print("           {ctxSig:hex}");
    print("           verify {crypto.ed25519VerifyWithContext(ctxKey.publicKey(), ctxMsg, ctxSig, "foo".bytes())} other context {crypto.ed25519VerifyWithContext(ctxKey.publicKey(), ctxMsg, ctxSig, "bar".bytes())} plain {crypto.ed25519Verify(ctxKey.publicKey(), ctxMsg, ctxSig)}");

    let phKey = crypto.Ed25519Key.fromSeed(h("833fe62409237b9d62ec77587520911e9a759cec1d19755b7da901b96dca3d42"))?;
    let phSig = phKey.signPrehashed("abc".bytes(), List<u8>())?;
    print("ed25519ph {phSig:hex}");
    print("          verify {crypto.ed25519VerifyPrehashed(phKey.publicKey(), "abc".bytes(), phSig, List<u8>())} plain {crypto.ed25519Verify(phKey.publicKey(), "abc".bytes(), phSig)}");

    // rejections
    let key = crypto.Ed25519Key.fromSeed(h("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb"))?;
    let msg = h("72");
    let sig = key.sign(msg);
    var flipped = sig;
    flipped[0] = flipped[0] ^ 1;
    var flippedS = sig;
    flippedS[40] = flippedS[40] ^ 1;
    print("flipped R {crypto.ed25519Verify(key.publicKey(), msg, flipped)} flipped S {crypto.ed25519Verify(key.publicKey(), msg, flippedS)} other message {crypto.ed25519Verify(key.publicKey(), h("73"), sig)}");
    // S + L: the same point equation, but not canonical
    var big = sig;
    let lBytes = h("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010");
    var carry = 0;
    for i in 0..32 {
        let x = int(big[32 + i]) + int(lBytes[i]) + carry;
        big[32 + i] = u8.wrap(x);
        carry = x >> 8;
    }
    print("S + L {crypto.ed25519Verify(key.publicKey(), msg, big)}");
    // the identity and a point of order 8 as public keys, and y = p + 1
    print("small-order keys {crypto.ed25519Verify(h("0100000000000000000000000000000000000000000000000000000000000000"), msg, sig)} {crypto.ed25519Verify(h("c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a"), msg, sig)}");
    print("non-canonical y {crypto.ed25519Verify(h("eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"), msg, sig)}");
    print("short {crypto.ed25519Verify(key.publicKey(), msg, h("00"))} bad seed {crypto.Ed25519Key.fromSeed(h("00")).isErr()}");
    let gen = crypto.Ed25519Key.generate()?;
    let gs = gen.sign("hello".bytes());
    print("generated {crypto.ed25519Verify(gen.publicKey(), "hello".bytes(), gs)} {crypto.constantTimeEqual(crypto.ed25519PublicKey(gen.seed())?, gen.publicKey())}");
}
