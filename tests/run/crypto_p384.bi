// P-384 ECDSA verification: signatures of "sample" made by OpenSSL 3 with
// SHA-384 and SHA-256, the key as SubjectPublicKeyInfo (uncompressed, and
// compressed in a hand-made SEC1 point), and tampered inputs.
import std.crypto;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

const PUB = "-----BEGIN PUBLIC KEY-----\nMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEW7z/SnxGOw5y/AvgkXLzYQASFHn2g2YW\nWCA1kbs65D4HOfG7+Gr2BdfTHC4X0JqZZXmKxuHIyBtOuQhz6aBcd0s8n7EoQM3y\nyMscFC5poU0vDMxCLtQ0EgXNMtjRETZv\n-----END PUBLIC KEY-----\n";
const SIG384 = "30660231009c6320acb6bf05e1c5225e45fee8ceaf9a67b6462c18bbcb6d809ccd233ab970795af4405717abff3af3883563243bf30231009b8e780c9383fdce004c65db8d19373b2b2c9a139c95198935b7d40021389b2ba0adc6a7d263e056b5fb794034f34da0";
const SIG256 = "3066023100fb3c70b07a14647465cdc8ad31f699d06246967909847abf30103633b071c089b475517e02ad6db27778de05f4bdeac402310099ac12dbbf54a8d0cef2199bb1e1cc25df7e9a10066324f4989191d7da8351f09e79f553c9c6a6a3a8a618169cd83369";

fn main() : void ! crypto.CryptoError {
    let pub = crypto.PublicKey.parsePem(PUB)?;
    let msg = "sample".bytes();
    match pub {
        P384(k) => {
            print("sha384 {k.verifyDer(crypto.Hash.Sha384, msg, h(SIG384))}");
            print("sha256 {k.verifyDer(crypto.Hash.Sha256, msg, h(SIG256))}");
            print("wrong hash {k.verifyDer(crypto.Hash.Sha256, msg, h(SIG384))}");
            print("other message {k.verifyDer(crypto.Hash.Sha384, "other".bytes(), h(SIG384))}");
            var bad = h(SIG384);
            bad[20] = bad[20] ^ 1;
            print("flipped bit {k.verifyDer(crypto.Hash.Sha384, msg, bad)}");
            let point = k.encode();
            print("point {point.len} bytes, starts {point[0]}");
            var comp = List<u8>();
            ref comp.push(u8.wrap(2 + (point[96] & 1)));
            for i in 1..49 { ref comp.push(point[i]); }
            let k2 = crypto.P384PublicKey.decode(comp)?;
            print("compressed round trip {k2.encode() == point || hex.encode(k2.encode()) == hex.encode(point)}");
            print("spki round trip {crypto.PublicKey.P384(k).encodePem() == PUB}");
            var off = point;
            off[96] = off[96] ^ 1;
            print("off the curve {crypto.P384PublicKey.decode(off).isErr()}");
        },
        _ => print("not a P-384 key"),
    }
}
