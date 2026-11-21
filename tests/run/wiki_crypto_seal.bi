// The encryption and signature example of wiki/Hashing-and-Random.md.
import std.crypto;
import std.encoding.hex;

const SIGNING_KEY = "-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VwBCIEINTuctv5E1hK1bbY8fdp+K06/nwoy/HU++CXqI9EdVhC\n-----END PRIVATE KEY-----\n";

fn main() : void ! crypto.CryptoError {
    // two parties agree on a key: each sends its public key to the other
    let alice = crypto.X25519Key.generate()?;
    let bob = crypto.X25519Key.generate()?;
    let shared = alice.sharedSecret(bob.publicKey())?;
    print("same secret on both sides: {crypto.constantTimeEqual(shared, bob.sharedSecret(alice.publicKey())?)}");
    let key = crypto.hkdf(crypto.Hash.Sha256, shared, List<u8>(), "chat v1".bytes(), 32)?;

    // seal a message; the nonce must never repeat under one key
    let aead = crypto.ChaCha20Poly1305.new(key)?;
    var nonce = List<u8>();
    for i in 0..12 { ref nonce.push(0); }
    let sealed = aead.seal(nonce, "meet at noon".bytes(), "header".bytes())?;
    print("sealed: {sealed.len()} bytes (12 of text, 16 of tag)");
    let opened = aead.open(nonce, sealed, "header".bytes())?;
    print("opened: {crypto.constantTimeEqual(opened, "meet at noon".bytes())}");
    var tampered = sealed;
    tampered[0] = tampered[0] ^ 1;
    match aead.open(nonce, tampered, "header".bytes()) {
        Ok(p) => print("tampered message accepted?!"),
        Err(e) => print("tampered: {e}"),
    }

    // sign with a key loaded from PEM, verify with the public key alone
    let signer = crypto.PrivateKey.parsePem(SIGNING_KEY)?;
    match signer {
        Ed25519(k) => {
            let release = "bismuth-0.2.tar.gz".bytes();
            let sig = k.sign(release);
            print("signature: {hex.encode(sig).sub(0, 32)}...");
            print("verified: {crypto.ed25519Verify(k.publicKey(), release, sig)}");
            print("other file: {crypto.ed25519Verify(k.publicKey(), "other".bytes(), sig)}");
            print(signer.publicKey().encodePem().trimEnd());
        },
        _ => print("not an Ed25519 key"),
    }
}
