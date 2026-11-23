// minisign: the signature format of the minisign tool (and of rsign, and
// of Tauri's updater), on std.crypto's Ed25519 and BLAKE2b. What the
// minisign-verify and minisign crates do.
//
//   let key = minisign.PublicKey.parse(fs.readText("release.pub")?)?;
//   let sig = minisign.Signature.parse(fs.readText("app.tar.gz.minisig")?)?;
//   key.verify(data, sig)?;                  // or minisign.verify(keyText, data, sigText)
//   print(sig.trustedComment);
//
//   let sk = minisign.SecretKey.generate()?;
//   let made = sk.sign(data, "file:app.tar.gz")?;
//   fs.write("app.tar.gz.minisig", made.encode())?;
//
// A public key is the base64 of "Ed", an 8-byte key id and the 32-byte
// Ed25519 key. A signature file has four lines: an untrusted comment, the
// base64 of the algorithm ("Ed" signs the message itself, "ED" its
// BLAKE2b-512 digest), the key id and the 64-byte signature, then the
// trusted comment and a global signature over the signature and the
// trusted comment's text, so that comment cannot be changed either.
//
// Keys and signatures are read as minisign writes them, as the base64 of
// that whole text (what Tauri's updater keeps in its manifest), or, for a
// public key, as its bare base64 line. Secret keys are read only when not
// encrypted (minisign -W): std has no scrypt for the password-protected ones.

import std.crypto;
import std.encoding.base64;
import std.time;

const UNTRUSTED = "untrusted comment:";
const TRUSTED = "trusted comment: ";

// MinisignError says which part of a key or signature failed.
enum MinisignError {
    Malformed(str why),                  // text that is not a minisign key or signature
    UnsupportedAlgorithm(str alg),       // a signature or key algorithm other than Ed and ED
    KeyIdMismatch(str signedBy, str key),  // signed by another key (the key ids, in hex)
    BadSignature,                        // the signature does not match the message
    BadTrustedComment,                   // the global signature does not match the trusted comment
    LegacyNotAllowed,                    // a legacy (Ed) signature where only prehashed ones are taken
    EncryptedKey,                        // a password-protected secret key, which needs scrypt
    BadChecksum,                         // a secret key whose checksum or public half does not match
    Random(str why),                     // the OS gave no random bytes for a new key
}

impl MinisignError {
    fn message(view self) : str {
        match self {
            Malformed(w) => "minisign: malformed {w}",
            UnsupportedAlgorithm(a) => "minisign: unsupported algorithm {a}",
            KeyIdMismatch(s, k) => "minisign: signed by key {s}, not by key {k}",
            BadSignature => "minisign: bad signature: the message does not match",
            BadTrustedComment => "minisign: bad signature on the trusted comment",
            LegacyNotAllowed => "minisign: legacy signature not allowed",
            EncryptedKey => "minisign: the secret key is encrypted, which this module does not read",
            BadChecksum => "minisign: the secret key does not match its checksum or public key",
            Random(w) => "minisign: {w}",
        }
    }
}

// PublicKey is a minisign public key.
struct PublicKey {
    List<u8> keyId;                 // 8 bytes
    List<u8> key;                   // the 32-byte Ed25519 public key
    str untrustedComment = "";

    // parse reads a public key file ("untrusted comment: ..." and the key
    // line), the base64 of that file, or the bare key line.
    fn parse(view str text) : PublicKey ! MinisignError {
        let lines = textLines(text);
        if lines.len == 0 { return MinisignError.Malformed("public key: empty"); }
        if !lines[0].startsWith(UNTRUSTED) { return PublicKey.fromBase64(lines[0]); }
        if lines.len < 2 { return MinisignError.Malformed("public key: no key line after the comment"); }
        var pk = PublicKey.fromBase64(lines[1])?;
        pk.untrustedComment = commentText(lines[0], UNTRUSTED);
        pk
    }

    // fromBase64 reads the key line: the base64 of "Ed", the key id and the key.
    fn fromBase64(view str line) : PublicKey ! MinisignError {
        let b = decode64(line, "public key")?;
        if b.len != 42 { return MinisignError.Malformed("public key: {b.len} bytes, not 42"); }
        if b[0] != 0x45 || b[1] != 0x64 { return MinisignError.UnsupportedAlgorithm(algName(b)); }
        PublicKey { keyId: part(b, 2, 10), key: part(b, 10, 42) }
    }

    // keyIdHex is the key id as minisign prints it: 16 uppercase hex
    // digits of the id read as a little-endian number.
    fn keyIdHex(view self) : str { idHex(self.keyId) }

    // toBase64 is the key line.
    fn toBase64(view self) : str {
        var b = List<u8>.withCapacity(42);
        ref b.push(0x45);
        ref b.push(0x64);
        ref b.append(self.keyId);
        ref b.append(self.key);
        base64.encode(b)
    }

    // encode is the public key file, as minisign writes it.
    fn encode(view self) : str {
        let c = self.untrustedComment.isEmpty() ? "minisign public key {self.keyIdHex()}" : self.untrustedComment;
        "{UNTRUSTED} {c}\n{self.toBase64()}\n"
    }

    // verify checks sig against message: the key id, the signature of the
    // message (or of its BLAKE2b-512 digest for a prehashed one) and the
    // global signature over the trusted comment. Legacy signatures pass
    // unless allowLegacy is false.
    fn verify(view self, view List<u8> message, view Signature sig, bool allowLegacy = true) : void ! MinisignError {
        if !sig.prehashed && !allowLegacy { return MinisignError.LegacyNotAllowed; }
        self.verifyDigest(sig.prehashed ? crypto.blake2b(message) : message, sig)
    }

    // verifyPrehashed checks a prehashed (ED) signature given the
    // BLAKE2b-512 digest of the message, for a message hashed as it streams
    // in (crypto.Blake2b).
    fn verifyPrehashed(view self, view List<u8> digest, view Signature sig) : void ! MinisignError {
        if !sig.prehashed { return MinisignError.UnsupportedAlgorithm("Ed (legacy) where a digest was given"); }
        if digest.len != 64 { return MinisignError.Malformed("digest: {digest.len} bytes, not 64"); }
        self.verifyDigest(digest, sig)
    }

    priv fn verifyDigest(view self, view List<u8> signed, view Signature sig) : void ! MinisignError {
        if !crypto.constantTimeEqual(self.keyId, sig.keyId) {
            return MinisignError.KeyIdMismatch(idHex(sig.keyId), self.keyIdHex());
        }
        if !crypto.ed25519Verify(self.key, signed, sig.signature) { return MinisignError.BadSignature; }
        if !crypto.ed25519Verify(self.key, globalMessage(sig.signature, sig.trustedComment), sig.globalSignature) {
            return MinisignError.BadTrustedComment;
        }
    }
}

// Signature is a minisign signature file.
struct Signature {
    str untrustedComment = "";
    bool prehashed = true;          // ED: signs the BLAKE2b-512 digest; Ed (legacy): the message
    List<u8> keyId;                 // 8 bytes
    List<u8> signature;             // 64 bytes
    str trustedComment = "";
    List<u8> globalSignature;       // 64 bytes, over signature and trustedComment

    // parse reads a signature file or the base64 of one (as Tauri keeps
    // them). The untrusted comment line may be missing.
    fn parse(view str text) : Signature ! MinisignError {
        var lines = textLines(text);
        var untrusted = "";
        if lines.len > 0 && lines[0].startsWith(UNTRUSTED) {
            untrusted = commentText(lines[0], UNTRUSTED);
            ref lines.remove(0);
        }
        if lines.len < 3 { return MinisignError.Malformed("signature: needs 3 lines after the untrusted comment, has {lines.len}"); }
        let b = decode64(lines[0], "signature")?;
        if b.len != 74 { return MinisignError.Malformed("signature: {b.len} bytes, not 74"); }
        var prehashed = false;
        if b[0] == 0x45 && b[1] == 0x44 {
            prehashed = true;
        } else if b[0] != 0x45 || b[1] != 0x64 {
            return MinisignError.UnsupportedAlgorithm(algName(b));
        }
        if !lines[1].startsWith(TRUSTED) { return MinisignError.Malformed("signature: no \"trusted comment:\" line"); }
        let g = decode64(lines[2], "global signature")?;
        if g.len != 64 { return MinisignError.Malformed("global signature: {g.len} bytes, not 64"); }
        Signature {
            untrustedComment: untrusted,
            prehashed: prehashed,
            keyId: part(b, 2, 10),
            signature: part(b, 10, 74),
            trustedComment: lines[1].sub(TRUSTED.len(), lines[1].len()),
            globalSignature: g,
        }
    }

    // keyIdHex is the id of the key that made the signature.
    fn keyIdHex(view self) : str { idHex(self.keyId) }

    // signedBy reports whether the signature names key's id (it says
    // nothing about whether it verifies).
    fn signedBy(view self, view PublicKey key) : bool { self.keyId == key.keyId }

    // toBase64 is the signature line.
    fn toBase64(view self) : str {
        var b = List<u8>.withCapacity(74);
        ref b.push(0x45);
        ref b.push(self.prehashed ? u8(0x44) : u8(0x64));
        ref b.append(self.keyId);
        ref b.append(self.signature);
        base64.encode(b)
    }

    // encode is the signature file, as minisign writes it.
    fn encode(view self) : str {
        let c = self.untrustedComment.isEmpty() ? "signature from minisign secret key" : self.untrustedComment;
        "{UNTRUSTED} {c}\n{self.toBase64()}\n{TRUSTED}{self.trustedComment}\n{base64.encode(self.globalSignature)}\n"
    }
}

// SecretKey is a minisign key pair: an Ed25519 key and its key id.
struct SecretKey {
    List<u8> keyId;                 // 8 bytes
    crypto.Ed25519Key key;

    // generate makes a new key with a random key id.
    fn generate() : SecretKey ! MinisignError {
        let key = match crypto.Ed25519Key.generate() {
            Ok(k) => k,
            Err(e) => { return MinisignError.Random("{e}"); },
        };
        let id = match crypto.randomBytes(8) {
            Ok(b) => b,
            Err(e) => { return MinisignError.Random("{e}"); },
        };
        SecretKey { keyId: id, key: key }
    }

    // fromEd25519 makes a minisign key of an Ed25519 key and an 8-byte key id.
    fn fromEd25519(view crypto.Ed25519Key key, view List<u8> keyId) : SecretKey ! MinisignError {
        if keyId.len != 8 { return MinisignError.Malformed("key id: {keyId.len} bytes, not 8"); }
        SecretKey { keyId: keyId, key: key }
    }

    // parse reads an unencrypted secret key file (minisign -G -W), or the
    // base64 of one. An encrypted one is MinisignError.EncryptedKey.
    fn parse(view str text) : SecretKey ! MinisignError {
        let lines = textLines(text);
        var at = 0;
        if lines.len > 0 && lines[0].startsWith(UNTRUSTED) { at = 1; }
        if lines.len <= at { return MinisignError.Malformed("secret key: no key line"); }
        let b = decode64(lines[at], "secret key")?;
        if b.len != 158 { return MinisignError.Malformed("secret key: {b.len} bytes, not 158"); }
        if b[0] != 0x45 || b[1] != 0x64 { return MinisignError.UnsupportedAlgorithm(algName(b)); }
        if b[2] == 0x53 && b[3] == 0x63 { return MinisignError.EncryptedKey; }
        if b[2] != 0 || b[3] != 0 { return MinisignError.UnsupportedAlgorithm("key derivation {algName(part(b, 2, 4))}"); }
        if b[4] != 0x42 || b[5] != 0x32 { return MinisignError.UnsupportedAlgorithm("checksum {algName(part(b, 4, 6))}"); }
        // minisign leaves the checksum of an unencrypted key zero
        let sum = part(b, 126, 158);
        if !sum.all(x => x == 0) && !crypto.constantTimeEqual(sum, secretChecksum(b)) {
            return MinisignError.BadChecksum;
        }
        let key = match crypto.Ed25519Key.fromSeed(part(b, 62, 94)) {
            Ok(k) => k,
            Err(e) => { return MinisignError.Malformed("secret key: {e}"); },
        };
        if !crypto.constantTimeEqual(key.publicKey(), part(b, 94, 126)) { return MinisignError.BadChecksum; }
        SecretKey { keyId: part(b, 54, 62), key: key }
    }

    // keyIdHex is the key id as minisign prints it.
    fn keyIdHex(view self) : str { idHex(self.keyId) }

    // publicKey is the public half.
    fn publicKey(view self) : PublicKey { PublicKey { keyId: self.keyId, key: self.key.publicKey() } }

    // encode is an unencrypted secret key file, which minisign -W reads.
    // It holds the key in the clear: keep it private.
    fn encode(view self) : str {
        var b = List<u8>.withCapacity(158);
        ref b.push(0x45);
        ref b.push(0x64);
        ref b.push(0);
        ref b.push(0);
        ref b.push(0x42);
        ref b.push(0x32);
        for i in 0..48 { ref b.push(0); }     // no salt, no scrypt limits
        ref b.append(self.keyId);
        ref b.append(self.key.seed());
        ref b.append(self.key.publicKey());
        ref b.append(secretChecksum(b));
        "{UNTRUSTED} minisign secret key\n{base64.encode(b)}\n"
    }

    // sign signs message: prehashed (ED, the BLAKE2b-512 digest, as
    // minisign does by default) or legacy (Ed). An empty trustedComment
    // becomes "timestamp:<Unix seconds>"; a comment must be one line.
    fn sign(view self, view List<u8> message, str trustedComment = "", bool prehash = true, str untrustedComment = "signature from minisign secret key") : Signature ! MinisignError {
        if prehash { return self.signDigest(crypto.blake2b(message), trustedComment, untrustedComment); }
        self.signRaw(message, false, trustedComment, untrustedComment)
    }

    // signDigest makes a prehashed signature from the BLAKE2b-512 digest of
    // the message, for one hashed as it streams (crypto.Blake2b).
    fn signDigest(view self, view List<u8> digest, str trustedComment = "", str untrustedComment = "signature from minisign secret key") : Signature ! MinisignError {
        if digest.len != 64 { return MinisignError.Malformed("digest: {digest.len} bytes, not 64"); }
        self.signRaw(digest, true, trustedComment, untrustedComment)
    }

    priv fn signRaw(view self, view List<u8> signed, bool prehashed, str trustedComment, str untrustedComment) : Signature ! MinisignError {
        var tc = trustedComment;
        if tc.isEmpty() { tc = "timestamp:{time.unixMillis() / 1000}"; }
        if tc.contains("\n") || tc.contains("\r") { return MinisignError.Malformed("trusted comment: a line break"); }
        if untrustedComment.contains("\n") || untrustedComment.contains("\r") { return MinisignError.Malformed("untrusted comment: a line break"); }
        let sig = self.key.sign(signed);
        let global = self.key.sign(globalMessage(sig, tc));
        Signature {
            untrustedComment: untrustedComment,
            prehashed: prehashed,
            keyId: self.keyId,
            signature: sig,
            trustedComment: tc,
            globalSignature: global,
        }
    }
}

// verify checks message against signature text with public key text, in
// any form PublicKey.parse and Signature.parse read, and returns the
// signature (its trustedComment is now trusted).
fn verify(view str publicKey, view List<u8> message, view str signature) : Signature ! MinisignError {
    let pk = PublicKey.parse(publicKey)?;
    let sig = Signature.parse(signature)?;
    pk.verify(message, sig)?;
    sig
}

// textLines is the lines of a key or signature, given as text or as the
// base64 of that text, without blank lines at either end.
fn textLines(view str text) : List<str> {
    var s = text.trim();
    if !s.startsWith(UNTRUSTED) {
        match base64.decode(s) {
            Ok(b) => {
                let t = bytesText(b);
                if t.startsWith(UNTRUSTED) { s = t.trim(); }
            },
            Err(e) => {},
        }
    }
    s.lines()
}

fn bytesText(view List<u8> b) : str unsafe { core.strFromBytes(b.asSlice().data(), b.len) }

fn commentText(view str line, view str prefix) : str { line.sub(prefix.len(), line.len()).trim() }

fn decode64(view str line, str what) : List<u8> ! MinisignError {
    match base64.decode(line.trim()) {
        Ok(b) => b,
        Err(e) => MinisignError.Malformed("{what}: not base64"),
    }
}

fn part(view List<u8> b, int a, int z) : List<u8> { b.asSlice().sub(a, z).toList() }

fn algName(view List<u8> b) : str {
    var s = StrBuf.new();
    for i in 0..min(b.len, 2) {
        let c = b[i];
        if c >= 32 && c < 127 { ref s.writeByte(c); } else { ref s.write("\\x{c:02x}"); }
    }
    s.str()
}

fn idHex(view List<u8> id) : str {
    var s = StrBuf.new();
    var i = id.len - 1;
    while i >= 0 {
        ref s.write("{id[i]:02X}");
        i -= 1;
    }
    s.str()
}

// globalMessage is what the global signature signs: the signature, then
// the trusted comment's text.
fn globalMessage(view List<u8> sig, view str trustedComment) : List<u8> {
    var m = List<u8>.withCapacity(sig.len + trustedComment.len());
    ref m.append(sig);
    ref m.append(trustedComment.bytes());
    m
}

// secretChecksum is BLAKE2b-256 of the algorithm, the key id and the
// 64-byte secret key of a secret key file's bytes b.
fn secretChecksum(view List<u8> b) : List<u8> {
    var h = crypto.Blake2b.new(32).expect("blake2b-256");
    ref h.update(part(b, 0, 2));
    ref h.update(part(b, 54, 126));
    h.finish()
}
