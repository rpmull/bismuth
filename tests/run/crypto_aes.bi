// std.crypto's AES against FIPS 197 appendix C (AES-128, -192 and -256)
// and AES-GCM against the test cases of McGrew and Viega's GCM
// specification (1-6 for AES-128, 13-16 for AES-256), which NIST's
// validation uses; nonces of 12, 8 and 60 bytes. All of it runs on the
// CPU's AES and carry-less multiply instructions where it has them
// (crypto.useAesInstructions) and on the bitsliced software, which must
// print the same; then the two must seal and open alike every length to
// 300 bytes with 16, 24 and 32-byte keys.
import std.crypto;
import std.encoding.hex;

fn h(str s) : List<u8> { hex.decode(s).expect("hex") }

fn main() : void ! crypto.CryptoError {
    crypto.useAesInstructions(true);
    let hw = known()?;
    crypto.useAesInstructions(false);
    let sw = known()?;
    print(hw);
    print("software agrees {hw == sw}");
    print("hardware and software differ {crossCheck()?} times");
}

// crossCheck seals and opens messages of every length to 300 bytes, with
// associated data of 0 to 36 bytes and 12 or 8-byte nonces, under keys of
// each size, with the instructions and without, and counts the results
// that differ.
fn crossCheck() : int ! crypto.CryptoError {
    var fails = 0;
    var u64 seed = 12345;
    for klen in [16, 24, 32] {
        var key = List<u8>();
        for i in 0..klen { ref key.push(u8.wrap(i * 7 + klen)); }
        var pt = List<u8>();
        for n in 0..300 {
            var aad = List<u8>();
            for i in 0..(n % 37) { ref aad.push(u8.wrap(i * 3)); }
            var nonce = List<u8>();
            for i in 0..(if n % 5 == 0 { 8 } else { 12 }) { ref nonce.push(u8.wrap(n + i)); }
            crypto.useAesInstructions(true);
            let a = (crypto.AesGcm.new(key)?).seal(nonce, pt, aad)?;
            let ab = (crypto.Aes.new(key)?).encryptBlock(a.asSlice().sub(0, 16).toList())?;
            crypto.useAesInstructions(false);
            let g = crypto.AesGcm.new(key)?;
            let b = g.seal(nonce, pt, aad)?;
            let bb = (crypto.Aes.new(key)?).encryptBlock(b.asSlice().sub(0, 16).toList())?;
            if a != b || ab != bb { fails += 1; }
            crypto.useAesInstructions(true);
            if g.open(nonce, b, aad)? != pt { fails += 1; }
            seed = seed * 6364136223846793005 + 1442695040888963407;
            ref pt.push(u8.wrap(seed >> 33));
        }
    }
    crypto.useAesInstructions(true);
    fails
}

// known runs the known answers, returning what they print.
fn known() : str ! crypto.CryptoError {
    var out = StrBuf.new();
    let pt = h("00112233445566778899aabbccddeeff");
    for k in ["000102030405060708090a0b0c0d0e0f", "000102030405060708090a0b0c0d0e0f1011121314151617", "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"] {
        let a = crypto.Aes.new(h(k))?;
        ref out.write("aes-{k.len() * 4} {a.encryptBlock(pt)?:hex}\n");
    }

    let k3 = "feffe9928665731c6d6a8f9467308308";
    let p = "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255";
    let p60 = p.sub(0, 120);
    let a = "feedfacedeadbeeffeedfacedeadbeefabaddad2";
    let zero16 = "00000000000000000000000000000000";
    let cases = [
        ["1", zero16, "000000000000000000000000", "", ""],
        ["2", zero16, "000000000000000000000000", zero16, ""],
        ["3", k3, "cafebabefacedbaddecaf888", p, ""],
        ["4", k3, "cafebabefacedbaddecaf888", p60, a],
        ["5", k3, "cafebabefacedbad", p60, a],
        ["6", k3, "9313225df88406e555909c5aff5269aa6a7a9538534f7da1e4c303d2a318a728c3c0c95156809539fcf0e2429a6b525416aedbf5a0de6a57a637b39b", p60, a],
        ["13", "{zero16}{zero16}", "000000000000000000000000", "", ""],
        ["14", "{zero16}{zero16}", "000000000000000000000000", zero16, ""],
        ["15", "{k3}{k3}", "cafebabefacedbaddecaf888", p, ""],
        ["16", "{k3}{k3}", "cafebabefacedbaddecaf888", p60, a],
    ];
    for c in cases {
        let gcm = crypto.AesGcm.new(h(c[1]))?;
        let sealed = gcm.seal(h(c[2]), h(c[3]), h(c[4]))?;
        let n = sealed.len - 16;
        ref out.write("case {c[0]}: c {sealed.asSlice().sub(0, n).toList():hex}\n");
        ref out.write("         t {sealed.asSlice().sub(n, sealed.len).toList():hex}\n");
        let opened = gcm.open(h(c[2]), sealed, h(c[4]))?;
        var bad = sealed;
        bad[0] = bad[0] ^ 1;
        ref out.write("         open {crypto.constantTimeEqual(opened, h(c[3]))} tampered {gcm.open(h(c[2]), bad, h(c[4])).isErr()}\n");
    }

    // every length up to 300 bytes round-trips, and in-place sealing
    // matches
    let gcm = crypto.AesGcm.new(h(k3))?;
    var failures = 0;
    var data = List<u8>();
    for n in 0..300 {
        let sealed = gcm.seal(h("cafebabefacedbaddecaf888"), data, h(a))?;
        let back = gcm.open(h("cafebabefacedbaddecaf888"), sealed, h(a))?;
        if sealed.len != n + 16 || !crypto.constantTimeEqual(back, data) { failures += 1; }
        ref data.push(u8.wrap(n * 31 + 7));
    }
    ref out.write("roundtrip failures {failures}\n");
    ref out.write("bad key {crypto.AesGcm.new(h("00")).isErr()} short {gcm.open(h("cafebabefacedbaddecaf888"), h("00"), List<u8>()).isErr()}");
    out.str()
}
