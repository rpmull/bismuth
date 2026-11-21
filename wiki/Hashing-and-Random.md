# Hashing, random numbers and UUIDs

`std.crypto` hashes, authenticates and derives keys, and reads secure
random bytes from the operating system. `std.encoding.hex` and
`std.encoding.base64` turn bytes into text and back, and `std.uuid`
makes unique ids. All of it is written in Bismuth, works the same on Linux,
Windows and macOS, and is tested against the published test vectors
(FIPS 180-4, RFC 4231, RFC 5869, RFC 6070). There are no ciphers yet.

```bismuth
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
```

```
sha256 853ff93762a06ddbf722c4ebe9ddd66d8f63ddaea97f521c3ecc20da7c976020
right password true, wrong one false
X-Signature: sha256=0b9da0b67fbbe3e6e9211d62d79db005869ba3dfefbeccff0bda1c75277a70c1
encryption key V+cNwffXGRgTrT6O4rg9526NMp6Wr0HVaZS+hxC5Q4o=
auth key       RKTwb7zAr+r/7hE5PQY3A0N8d9lEHFiwuZsNZUp+tT8=
session token: 43 characters
v7 ids sort by time: true, version 7
0192f0c4-5c1e-7a3b-8f00-1234567890ab was made at 1730616253470 ms
```

(The `.out` of this program in `tests/run/wiki_crypto.bi` is checked on
every CI run; the random parts print only their lengths.)

## Hashes

| | |
|---|---|
| `crypto.sha256(bytes) : List<u8>` | also `sha1`, `sha224`, `sha384`, `sha512` |
| `crypto.hash(crypto.Hash.Sha512, bytes)` | the same, with the function as a value |
| `crypto.Hasher.new(algo)` | hash data that arrives in pieces: `update(bytes)`, `updateStr(s)`, `updateSlice(slice)`, then `finish()`; `algo()` |
| `algo.size()`, `algo.blockSize()`, `algo.name()` | 32, 64 and `"SHA-256"` for `Hash.Sha256` |

`finish` works on a copy, so a `Hasher` can report the digest so far and
keep going; `reset()` starts it over.

```bismuth
var h = crypto.Hasher.new(crypto.Hash.Sha256);
var f = fs.open("big.iso")?;
defer ref f.close();
var buf = List<u8>();
loop {
    ref buf.clear();                         // read appends to buf
    if ref f.read(ref buf, 4096)? == 0 { break; }
    ref h.update(buf);
}
print("{h.finish():hex}");
```

A digest is a `List<u8>`: print it with `{d:hex}` or `hex.encode(d)`.
Don't compare two of them with `==`, which compares the lists' storage
like it does for any `List`; use `crypto.constantTimeEqual(a, b)`.

SHA-256 and SHA-512 have every round written out, with the state in
registers, and `bench/sha256` keeps them level with a portable C
implementation. SHA-1 is only for protocols that require it (the WebSocket
handshake, TOTP codes): collisions for it can be computed, so don't use it
to check that data wasn't tampered with.

## MACs, key derivation, comparing secrets

| | |
|---|---|
| `crypto.hmac(algo, key, data)` | HMAC (RFC 2104) over any of the hashes; `crypto.Hmac.new(algo, key)` for data in pieces |
| `crypto.hkdf(algo, secret, salt, info, length)` | HKDF (RFC 5869): keys for different purposes from one secret; `hkdfExtract` and `hkdfExpand` are its two steps |
| `crypto.pbkdf2(algo, password, salt, iterations, length)` | PBKDF2 (RFC 8018), for storing passwords; OWASP suggests 600000 iterations of SHA-256 |
| `crypto.constantTimeEqual(a, b)` | compares MACs, tokens and keys in time that depends only on their length |

Comparing a MAC with an ordinary loop that stops at the first difference
tells an attacker, through the time it takes, how many leading bytes of
their guess were right. `constantTimeEqual` always looks at every byte.

Calls that check their arguments return `T ! crypto.CryptoError`:
`Invalid(why)` for an HKDF length over 255 hash lengths or fewer than one
PBKDF2 iteration. The random calls below return the same type, with
`Random(why)` if the OS gives no random bytes.

## Secure random numbers

| | |
|---|---|
| `crypto.randomBytes(n) : List<u8> ! CryptoError` | n bytes for keys, salts, nonces and tokens |
| `crypto.randomFill(ref buf) : void ! CryptoError` | overwrite a list you have |
| `crypto.randomU64() : u64 ! CryptoError`, `crypto.randomRange(lo, hi) : int ! CryptoError` | numbers; `randomRange` has no modulo bias |

They read the OS's generator: the `getrandom` system call on Linux,
`getentropy` on macOS and `ProcessPrng` on Windows (what
`BCryptGenRandom` uses), so they can't be seeded or replayed. That is what
keys and session tokens need, and the opposite of what a game wants for
procedural content or lockstep simulation: use [`std.rand`](System-Modules.md#rand)
there, which is also much faster.

## Hex and base64

| | |
|---|---|
| `hex.encode(bytes)`, `hex.encodeUpper(bytes)` | two digits per byte |
| `hex.decode(text) : List<u8> ! ParseError` | either case; an odd count or another character is an error |
| `base64.encode(bytes)` | standard alphabet (`+` `/`) with `=` padding, as in MIME and PEM |
| `base64.encodeUrl(bytes)`, `base64.encodeUrlRaw(bytes)` | URL-safe alphabet (`-` `_`), with or without padding; JWTs use the raw form |
| `base64.encodeRaw(bytes)` | standard alphabet without padding |
| `base64.decode(text) : List<u8> ! ParseError` | any of the four forms; whitespace and line breaks are skipped |
| `base64.encodedLen(n, pad = true)` | the length of the text for n bytes |

## UUIDs

| | |
|---|---|
| `uuid.v4()` | 122 random bits |
| `uuid.v7()` | the Unix time in milliseconds, then a counter, then random bits: ids that sort in the order they were made, which keeps database indexes compact |
| `uuid.parse(text) : Uuid ! ParseError` | `f81d4fae-7dec-11d0-a765-00a0c91e6bf6`, the same in uppercase, without hyphens, in `{braces}` or after `urn:uuid:` |
| `id.str()`, `"{id}"`, `"{id:X}"` | the 36-character form, lowercase or uppercase |
| `id.version()`, `id.unixMillis()` (`int?`, null unless v7), `id.bytes()`, `Uuid.fromBytes(bytes)`, `uuid.nil()`, `uuid.max()`, `id.isNil()` | |

A `Uuid` is 16 bytes compared with `==` and `<`, so it works as a `Map`
key and sorts. Within one process each `v7()` is greater than the one
before, even when two land in the same millisecond or the clock steps
back.

## Not here yet

Ciphers (AES-GCM, ChaCha20-Poly1305), signatures and key exchange
(Ed25519, X25519), password hashes built to resist GPUs (Argon2, scrypt,
bcrypt), and SHA-3 and BLAKE2 are left for later; until then
[`std.net.tls`](Networking.md) covers encrypted connections through
OpenSSL. SHA-256 doesn't use the CPU's SHA instructions yet.
