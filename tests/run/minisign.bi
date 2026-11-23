// std.crypto.minisign against files made by the minisign tool (0.11,
// testdata/minisign: a key pair saved unencrypted with -W, a prehashed and
// a legacy signature of message.txt, and one by another key) and by rsign
// (rsign.pub, rsign-data.bin.minisig): keys and signatures as files, as
// the base64 of the file (Tauri's updater) and as the bare key line; a
// changed message, a changed trusted comment and another key's signature
// fail with their own errors; signing gives minisign's bytes back.
import std.io.fs;
import std.crypto;
import std.crypto.minisign;
import std.encoding.base64;

const DIR = "testdata/minisign";

fn errorOf(view void ! minisign.MinisignError r) : str {
    match r {
        Ok(v) => "ok",
        Err(e) => e.message(),
    }
}

fn main() : void ! fs.IoError {
    let pubText = fs.readText("{DIR}/test.pub")?;
    let message = fs.read("{DIR}/message.txt")?;
    let sigText = fs.readText("{DIR}/message.txt.minisig")?;
    let legacyText = fs.readText("{DIR}/message.txt.legacy.minisig")?;
    let otherText = fs.readText("{DIR}/message.txt.other.minisig")?;

    // the public key, in each form it arrives in
    let pk = minisign.PublicKey.parse(pubText).expect("public key file");
    print("key {pk.keyIdHex()}: {pk.untrustedComment}");
    let fromB64 = minisign.PublicKey.parse(base64.encode(pubText.bytes())).expect("base64 public key file");
    let bare = minisign.PublicKey.parse(pubText.lines()[1]).expect("bare key line");
    assert(fromB64.key == pk.key && bare.key == pk.key && bare.keyId == pk.keyId, "key forms");
    assert(pk.toBase64() == pubText.lines()[1], "key line round trip");
    assert(pk.encode() == pubText, "public key file round trip");

    // prehashed (ED) and legacy (Ed) signatures
    let sig = minisign.Signature.parse(sigText).expect("signature");
    print("signature {sig.keyIdHex()} prehashed {sig.prehashed}: {sig.trustedComment}");
    print("verify prehashed: {errorOf(pk.verify(message, sig))}");
    let legacy = minisign.Signature.parse(legacyText).expect("legacy signature");
    print("signature {legacy.keyIdHex()} prehashed {legacy.prehashed}: {legacy.trustedComment}");
    print("verify legacy: {errorOf(pk.verify(message, legacy))}");
    print("verify legacy, prehashed only: {errorOf(pk.verify(message, legacy, false))}");
    assert(sig.encode() == sigText && legacy.encode() == legacyText, "signature file round trip");

    // Tauri's form: the base64 of the whole signature file and key file
    let tauri = minisign.verify(base64.encode(pubText.bytes()), message, base64.encode(sigText.bytes())).expect("tauri form");
    print("tauri form: {tauri.trustedComment}");
    let crlf = minisign.verify(pubText.replace("\n", "\r\n"), message, sigText.replace("\n", "\r\n")).expect("crlf");
    assert(crlf.trustedComment == sig.trustedComment, "crlf trusted comment");
    // without the untrusted comment line
    let noComment = sigText.sub((sigText.find("\n") ?? 0) + 1, sigText.len());
    print("no untrusted comment: {errorOf(pk.verify(message, minisign.Signature.parse(noComment).expect("3 lines")))}");

    // what must fail
    var changed = message.clone();
    ref changed.push(0x78);
    print("changed message: {errorOf(pk.verify(changed, sig))}");
    print("changed message, legacy: {errorOf(pk.verify(changed, legacy))}");
    let forged = minisign.Signature.parse(sigText.replace("file:message.txt prehashed", "file:other.txt prehashed")).expect("forged");
    print("changed trusted comment: {errorOf(pk.verify(message, forged))}");
    let other = minisign.Signature.parse(otherText).expect("other signature");
    print("other key's signature: {errorOf(pk.verify(message, other))}");
    assert(!other.signedBy(pk) && sig.signedBy(pk), "signedBy");
    var relabeled = other;
    relabeled.keyId = pk.keyId;
    print("other key's signature, relabeled: {errorOf(pk.verify(message, relabeled))}");
    let otherPk = minisign.PublicKey.parse(fs.readText("{DIR}/other.pub")?).expect("other key");
    print("other key's signature, other key: {errorOf(otherPk.verify(message, other))}");

    // malformed input says what is wrong
    match minisign.PublicKey.parse("untrusted comment: nothing\nnot base64!") {
        Ok(k) => print("parsed junk"),
        Err(e) => print("junk key: {e.message()}"),
    }
    match minisign.Signature.parse(sigText.replace("RUQ", "RXQ")) {
        Ok(k) => print("parsed junk"),
        Err(e) => print("junk algorithm: {e.message()}"),
    }
    match minisign.Signature.parse("untrusted comment: x\n{sig.toBase64()}\n") {
        Ok(k) => print("parsed junk"),
        Err(e) => print("short signature: {e.message()}"),
    }

    // rsign's signature, as Sulfur's updater checks it
    let rsign = minisign.verify(fs.readText("{DIR}/rsign.pub")?, fs.read("{DIR}/rsign-data.bin")?, fs.readText("{DIR}/rsign-data.bin.minisig")?);
    match rsign {
        Ok(s) => print("rsign: {s.keyIdHex()} {s.untrustedComment}"),
        Err(e) => print("rsign: {e.message()}"),
    }

    // the secret key signs what minisign signed, byte for byte
    let keyText = fs.readText("{DIR}/test.key")?;
    let sk = minisign.SecretKey.parse(keyText).expect("secret key");
    assert(sk.publicKey().toBase64() == pk.toBase64(), "public half");
    let again = sk.sign(message, "file:message.txt prehashed").expect("sign");
    assert(again.encode() == sigText, "prehashed signature as minisign made it");
    let againLegacy = sk.sign(message, "file:message.txt legacy", false).expect("sign legacy");
    assert(againLegacy.encode() == legacyText, "legacy signature as minisign made it");
    let digest = sk.signDigest(crypto.blake2b(message), "file:message.txt prehashed").expect("sign digest");
    assert(digest.encode() == sigText, "signDigest");
    print("verify digest: {errorOf(pk.verifyPrehashed(crypto.blake2b(message), sig))}");
    print("signed as minisign did: ok");
    let reread = minisign.SecretKey.parse(sk.encode()).expect("secret key round trip");
    assert(reread.keyId == sk.keyId && reread.key.seed() == sk.key.seed(), "secret key round trip");
    // an encrypted key is refused, not misread
    var raw = base64.decode(keyText.lines()[1]).expect("key bytes");
    raw[2] = 0x53;
    raw[3] = 0x63;
    match minisign.SecretKey.parse(base64.encode(raw)) {
        Ok(k) => print("read an encrypted key"),
        Err(e) => print("encrypted key: {e.message()}"),
    }
    raw[2] = 0;
    raw[3] = 0;
    raw[70] = raw[70] ^ 1;
    match minisign.SecretKey.parse(base64.encode(raw)) {
        Ok(k) => print("read a damaged key"),
        Err(e) => print("damaged key: {e.message()}"),
    }

    // a new key round-trips through its files
    let fresh = minisign.SecretKey.generate().expect("generate");
    let made = fresh.sign(message, "made here").expect("sign");
    let freshPk = minisign.PublicKey.parse(fresh.publicKey().encode()).expect("fresh key file");
    let madeBack = minisign.Signature.parse(made.encode()).expect("fresh signature file");
    print("round trip: {errorOf(freshPk.verify(message, madeBack))} {madeBack.trustedComment}");
    let stamped = fresh.sign(message).expect("default comment");
    assert(stamped.trustedComment.startsWith("timestamp:"), "default trusted comment");
    print("round trip, legacy: {errorOf(freshPk.verify(message, fresh.sign(message, "x", false).expect("legacy")))}");
    print("fresh key, minisign's signature: {errorOf(freshPk.verify(message, sig)).startsWith("minisign: signed by key 26FE720CB8B3CC07")}");
    match fresh.sign(message, "two\nlines") {
        Ok(s) => print("signed a two-line comment"),
        Err(e) => print("two-line comment: {e.message()}"),
    }
}
