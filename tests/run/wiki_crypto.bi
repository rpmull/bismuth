// The complete program of wiki/Hashing-and-Random.md: keep the two in
// step, so the page's code is known to run as printed.

import std.crypto;
import std.encoding.base64;
import std.encoding.hex;
import std.uuid;

// A stored password: never the password itself, but a slow hash of it
// with a salt of its own.
struct StoredPassword {
    List<u8> salt;
    int iterations;
    List<u8> key;
}

fn storePassword(str password) : StoredPassword ! crypto.CryptoError {
    let salt = crypto.randomBytes(16)?;
    let iterations = 100000;
    let key = crypto.pbkdf2(crypto.Hash.Sha256, password.bytes(), salt, iterations, 32)?;
    StoredPassword { salt: salt, iterations: iterations, key: key }
}

fn checkPassword(view StoredPassword stored, str attempt) : bool {
    let key = crypto.pbkdf2(crypto.Hash.Sha256, attempt.bytes(), stored.salt, stored.iterations, 32).expect("same parameters as before");
    crypto.constantTimeEqual(key, stored.key)
}

fn main() : void ! crypto.CryptoError {
    // a checksum
    let file = "hello, world\n".bytes();
    print("sha256 {hex.encode(crypto.sha256(file))}");

    // passwords
    let stored = storePassword("hunter2")?;
    print("right password {checkPassword(stored, "hunter2")}, wrong one {checkPassword(stored, "hunter3")}");

    // a signed webhook: the receiver recomputes the HMAC with the shared secret
    let secret = "webhook secret".bytes();
    let body = "event=deploy&build=42";
    print("X-Signature: sha256={hex.encode(crypto.hmac(crypto.Hash.Sha256, secret, body.bytes()))}");

    // several keys from one secret, each for its own purpose
    let master = hex.decode("000102030405060708090a0b0c0d0e0f").expect("hex");
    let salt = "app v1".bytes();
    let encKey = crypto.hkdf(crypto.Hash.Sha256, master, salt, "encryption".bytes(), 32)?;
    let macKey = crypto.hkdf(crypto.Hash.Sha256, master, salt, "authentication".bytes(), 32)?;
    print("encryption key {base64.encode(encKey)}");
    print("auth key       {base64.encode(macKey)}");

    // random tokens and ids
    let token = base64.encodeUrlRaw(crypto.randomBytes(32)?);
    print("session token: {token.len()} characters");
    let a = uuid.v7();
    let b = uuid.v7();
    print("v7 ids sort by time: {a < b}, version {b.version()}");
    let parsed = uuid.parse("0192f0c4-5c1e-7a3b-8f00-1234567890ab").expect("valid");
    print("{parsed} was made at {parsed.unixMillis() ?? 0} ms");
}
