// HMAC against RFC 4231 (SHA-224/256/384/512) and RFC 2202 (SHA-1), HKDF
// against RFC 5869, PBKDF2 against RFC 6070 (SHA-1) and RFC 7914 (SHA-256),
// the constant-time compare, and the argument errors.
import std.crypto;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("test vector") }

fn bytesOf(int n, u8 b) : List<u8> {
    var out = List<u8>();
    for i in 0..n { ref out.push(b); }
    out
}

fn macs(str name, view List<u8> key, view List<u8> data) {
    print("{name}");
    print("  224 {crypto.hmac(crypto.Hash.Sha224, key, data):hex}");
    print("  256 {crypto.hmac(crypto.Hash.Sha256, key, data):hex}");
    print("  384 {crypto.hmac(crypto.Hash.Sha384, key, data):hex}");
    print("  512 {crypto.hmac(crypto.Hash.Sha512, key, data):hex}");
}

fn main() : void ! crypto.CryptoError {
    // RFC 4231 test cases 1-4, 6 and 7 (5 truncates the output)
    macs("rfc4231 1", bytesOf(20, 0x0b), "Hi There".bytes());
    macs("rfc4231 2", "Jefe".bytes(), "what do ya want for nothing?".bytes());
    macs("rfc4231 3", bytesOf(20, 0xaa), bytesOf(50, 0xdd));
    macs("rfc4231 4", h("0102030405060708090a0b0c0d0e0f10111213141516171819"), bytesOf(50, 0xcd));
    macs("rfc4231 6", bytesOf(131, 0xaa), "Test Using Larger Than Block-Size Key - Hash Key First".bytes());
    macs("rfc4231 7", bytesOf(131, 0xaa), "This is a test using a larger than block-size key and a larger than block-size data. The key needs to be hashed before being used by the HMAC algorithm.".bytes());
    let t5 = crypto.hmac(crypto.Hash.Sha256, bytesOf(20, 0x0c), "Test With Truncation".bytes());
    print("rfc4231 5 256/128 {t5.asSlice().sub(0, 16).toList():hex}");
    print("rfc2202 1 sha1 {crypto.hmac(crypto.Hash.Sha1, bytesOf(20, 0x0b), "Hi There".bytes()):hex}");
    print("rfc2202 2 sha1 {crypto.hmac(crypto.Hash.Sha1, "Jefe".bytes(), "what do ya want for nothing?".bytes()):hex}");

    // incremental HMAC, and finish without spending it
    var m = crypto.Hmac.new(crypto.Hash.Sha512, "Jefe".bytes());
    ref m.updateStr("what do ya want ");
    let partial = m.finish();
    ref m.update("for nothing?".bytes());
    let whole = m.finish();
    let want = crypto.hmac(crypto.Hash.Sha512, "Jefe".bytes(), "what do ya want for nothing?".bytes());
    print("incremental {crypto.constantTimeEqual(whole, want)} partial differs {!crypto.constantTimeEqual(partial, want)} algo {m.algo().name()}");

    // RFC 5869: cases 1-3 with SHA-256, 4-7 with SHA-1
    let ikm22 = bytesOf(22, 0x0b);
    var long = List<u8>();
    for i in 0..80 { ref long.push(u8.wrap(i)); }
    var longSalt = List<u8>();
    for i in 0x60..0xb0 { ref longSalt.push(u8.wrap(i)); }
    var longInfo = List<u8>();
    for i in 0xb0..0x100 { ref longInfo.push(u8.wrap(i)); }
    let salt13 = h("000102030405060708090a0b0c");
    let info10 = h("f0f1f2f3f4f5f6f7f8f9");
    let none = List<u8>();
    let prk1 = crypto.hkdfExtract(crypto.Hash.Sha256, ikm22, salt13);
    print("rfc5869 1 prk {prk1:hex}");
    print("rfc5869 1 okm {crypto.hkdfExpand(crypto.Hash.Sha256, prk1, info10, 42)?:hex}");
    print("rfc5869 2 okm {crypto.hkdf(crypto.Hash.Sha256, long, longSalt, longInfo, 82)?:hex}");
    print("rfc5869 3 okm {crypto.hkdf(crypto.Hash.Sha256, ikm22, none, none, 42)?:hex}");
    print("rfc5869 4 okm {crypto.hkdf(crypto.Hash.Sha1, bytesOf(11, 0x0b), salt13, info10, 42)?:hex}");
    print("rfc5869 5 okm {crypto.hkdf(crypto.Hash.Sha1, long, longSalt, longInfo, 82)?:hex}");
    print("rfc5869 6 okm {crypto.hkdf(crypto.Hash.Sha1, ikm22, none, none, 42)?:hex}");
    print("rfc5869 7 okm {crypto.hkdf(crypto.Hash.Sha1, bytesOf(22, 0x0c), none, none, 42)?:hex}");

    // RFC 6070 (the 16777216-iteration case is left out for time)
    let sha1 = crypto.Hash.Sha1;
    print("rfc6070 1 {crypto.pbkdf2(sha1, "password".bytes(), "salt".bytes(), 1, 20)?:hex}");
    print("rfc6070 2 {crypto.pbkdf2(sha1, "password".bytes(), "salt".bytes(), 2, 20)?:hex}");
    print("rfc6070 3 {crypto.pbkdf2(sha1, "password".bytes(), "salt".bytes(), 4096, 20)?:hex}");
    print("rfc6070 5 {crypto.pbkdf2(sha1, "passwordPASSWORDpassword".bytes(), "saltSALTsaltSALTsaltSALTsaltSALTsalt".bytes(), 4096, 25)?:hex}");
    print("rfc6070 6 {crypto.pbkdf2(sha1, h("7061737300776f7264"), h("7361006c74"), 4096, 16)?:hex}");
    // RFC 7914 section 11
    print("rfc7914 1 {crypto.pbkdf2(crypto.Hash.Sha256, "passwd".bytes(), "salt".bytes(), 1, 64)?:hex}");
    print("rfc7914 2 {crypto.pbkdf2(crypto.Hash.Sha256, "Password".bytes(), "NaCl".bytes(), 80000, 64)?:hex}");
    print("sha512 {crypto.pbkdf2(crypto.Hash.Sha512, "password".bytes(), "salt".bytes(), 2, 70)?:hex}");

    let a = h("00112233");
    print("equal {crypto.constantTimeEqual(a, h("00112233"))} {crypto.constantTimeEqual(a, h("00112234"))} {crypto.constantTimeEqual(a, h("001122"))} {crypto.constantTimeEqual(none, List<u8>())}");

    print("{crypto.hkdfExpand(crypto.Hash.Sha256, prk1, none, 255 * 32 + 1).err()}");
    let full = crypto.hkdfExpand(crypto.Hash.Sha256, prk1, none, 255 * 32)?;
    print("{full.len} {crypto.hkdfExpand(crypto.Hash.Sha256, prk1, none, 0)?:hex}.");
    print("{crypto.pbkdf2(sha1, a, a, 0, 20).err()}");
    print("{crypto.pbkdf2(sha1, a, a, 1, -1).err()}");
}
