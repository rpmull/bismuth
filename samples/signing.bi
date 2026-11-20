// Hashing and signing with std.crypto: a checksum, the same checksum fed
// in pieces, a key derived from a password, signed tokens that reject
// tampering, and a random session id.
//
//   bic run signing.bi

import std.crypto;
import std.encoding.base64;
import std.encoding.hex;
import std.uuid;

// Signer makes tokens of the form "payload.tag": the payload in the clear,
// then its HMAC-SHA256 in URL-safe base64.
struct Signer {
    List<u8> key;

    fn tag(view self, str payload) : List<u8> { crypto.hmac(crypto.Hash.Sha256, self.key, payload.bytes()) }

    fn sign(view self, str payload) : str { "{payload}.{base64.encodeUrlRaw(self.tag(payload))}" }

    // verify returns the payload if the tag matches it.
    fn verify(view self, str token) : str? {
        let dot = token.rfind(".");
        if dot == null { return null; }
        let payload = token.sub(0, dot);
        let tag = base64.decode(token.sub(dot + 1, token.len())).ok();
        if tag == null { return null; }
        // compare in constant time, so the time taken says nothing about the right tag
        crypto.constantTimeEqual(tag, self.tag(payload)) ? payload : null
    }
}

fn main() {
    let text = "The quick brown fox jumps over the lazy dog";
    print("sha256 {crypto.sha256(text.bytes()):hex}");
    print("sha1   {hex.encode(crypto.sha1(text.bytes()))}");

    var h = crypto.Hasher.new(crypto.Hash.Sha256);
    for word in text.split(" ") {
        ref h.updateStr(word);
        ref h.updateStr(" ");
    }
    print("in pieces, one space too many: {h.finish():hex}");

    // A real application salts each password with crypto.randomBytes(16)
    // and stores the salt beside the hash; a fixed one keeps this output
    // the same on every run.
    let key = crypto.pbkdf2(crypto.Hash.Sha256, "correct horse battery staple".bytes(), "bismuth sample".bytes(), 10000, 32).expect("valid parameters");
    print("key    {hex.encode(key)}");

    let signer = Signer { key: key };
    let token = signer.sign("user=ryan;role=player");
    print("token  {token}");
    print("verify {signer.verify(token) ?? "rejected"}");
    print("forged {signer.verify(token.replace("role=player", "role=admin")) ?? "rejected"}");
    print("junk   {signer.verify("no tag here") ?? "rejected"}");

    let session = uuid.v4();
    print("session id: {session.str().len()} characters, version {session.version()}");
}
