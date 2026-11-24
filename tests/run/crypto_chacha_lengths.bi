// std.crypto's ChaCha20, Poly1305 and (X)ChaCha20-Poly1305 at every length
// from 0 to 1100 bytes and every 13th to 2600 (the 4- and 8-block SIMD
// paths, the leftover blocks and the partial block each in every
// position, the AEAD's MAC stitched into one group or several), each
// output hashed into one SHA-256 digest per primitive: the digests are
// those of the one-block scalar code the SIMD code replaced and of
// OpenSSL's. Then the in-place calls, tampered packets, unaligned
// buffers, a stream cut at every awkward size and a counter that wraps.
// All of it runs three times, with ChaCha20's SSE2 code
// (crypto.useAvx2(false), crypto.useSsse3(false)), with its SSSE3 byte
// rotates where the CPU has SSSE3 and with its AVX2 code where it has AVX2
// (the interpreter's does), which must agree.
import std.crypto;

fn pattern(int n, int seed) : List<u8> {
    var out = List<u8>();
    var x = seed * 2654435761 + 12345;
    for i in 0..n {
        x = (x * 6364136223846793005 + 1442695040888963407) & 0x7fffffffffffffff;
        ref out.push(u8.wrap(x >> 33));
    }
    out
}

fn lengths() : List<int> {
    var List<int> ns = [];
    for n in 0..1101 { ref ns.push(n); }
    var n = 1101;
    while n <= 2600 {
        ref ns.push(n);
        n += 13;
    }
    ns
}

fn main() : void ! crypto.CryptoError {
    let sse2 = checks(false, false)?;
    let ssse3 = checks(false, true)?;
    let avx2 = checks(true, true)?;
    for l in sse2 { print(l); }
    print("the SSSE3 code agrees {ssse3 == sse2}");
    print("the AVX2 code agrees {avx2 == sse2}");
}

// checks runs everything with the AVX2 code and the SSSE3 rotates on
// (where the CPU has them) or off, and returns what it found, line by
// line.
fn checks(bool wide, bool bytes) : List<str> ! crypto.CryptoError unsafe {
    crypto.useAvx2(wide);
    crypto.useSsse3(bytes);
    var List<str> out = [];
    let data = pattern(3000, 3);
    var hc = crypto.Hasher.new(crypto.Hash.Sha256);
    var hp = crypto.Hasher.new(crypto.Hash.Sha256);
    var ha = crypto.Hasher.new(crypto.Hash.Sha256);
    var hx = crypto.Hasher.new(crypto.Hash.Sha256);
    var same = true;
    for n in lengths() {
        let key = pattern(32, n);
        let nonce = pattern(12, n * 5 + 1);
        let msg = data.asSlice().sub(0, n).toList();
        ref hc.update(crypto.chacha20(key, nonce, u32.wrap(n * 977), msg)?);
        ref hp.update(crypto.poly1305(key, msg)?);
        let aad = pattern(n % 37, n + 9);
        let a = crypto.ChaCha20Poly1305.new(key)?;
        let sealed = a.seal(nonce, msg, aad)?;
        ref ha.update(sealed);
        let opened = a.open(nonce, sealed, aad)?;
        if !crypto.constantTimeEqual(opened, msg) { same = false; }
        var buf = msg.clone();
        a.sealInPlace(nonce, ref buf, aad)?;
        if !crypto.constantTimeEqual(buf, sealed) { same = false; }
        a.openInPlace(nonce, ref buf, aad)?;
        if !crypto.constantTimeEqual(buf, msg) { same = false; }
        if n % 7 == 0 {
            let x = crypto.XChaCha20Poly1305.new(key)?;
            let xn = pattern(24, n + 77);
            let xs = x.seal(xn, msg, aad)?;
            ref hx.update(xs);
            var xb = msg.clone();
            x.sealInPlace(xn, ref xb, aad)?;
            if !crypto.constantTimeEqual(xb, xs) { same = false; }
            x.openInPlace(xn, ref xb, aad)?;
            if !crypto.constantTimeEqual(xb, msg) { same = false; }
        }
    }
    ref out.push("chacha20 {hc.finish():hex}");
    ref out.push("poly1305 {hp.finish():hex}");
    ref out.push("chacha20-poly1305 {ha.finish():hex}");
    ref out.push("xchacha20-poly1305 {hx.finish():hex}");
    ref out.push("open and in place match {same}");

    // a tampered packet fails to open in place and stays as it was
    let a = crypto.ChaCha20Poly1305.new(pattern(32, 1))?;
    let nonce = pattern(12, 2);
    var pkt = data.asSlice().sub(0, 1400).toList();
    a.sealInPlace(nonce, ref pkt, List<u8>())?;
    pkt[700] = pkt[700] ^ 4;
    let before = pkt.clone();
    ref out.push("tampered {a.openInPlace(nonce, ref pkt, List<u8>()).isErr()} unchanged {crypto.constantTimeEqual(pkt, before)}");
    // and in the last bytes, past several groups, and in the first bytes
    let List<(int, int)> spots = [(1400, 1399), (3000, 2100), (3000, 5)];
    for spot in spots {
        let (size, at) = spot;
        var p = data.asSlice().sub(0, size).toList();
        a.sealInPlace(nonce, ref p, List<u8>())?;
        p[at] = p[at] ^ 0x80;
        let b = p.clone();
        let bad = a.openInPlace(nonce, ref p, List<u8>()).isErr();
        let q = a.open(nonce, b, List<u8>()).isErr();
        ref out.push("tampered at {at} of {size} {bad} {q} unchanged {crypto.constantTimeEqual(p, b)}");
    }
    var short = List<u8>();
    for i in 0..15 { ref short.push(u8.wrap(i)); }
    ref out.push("short {a.openInPlace(nonce, ref short, List<u8>()).isErr()} {short.len}");

    // the raw calls in place and out of place at every alignment
    let key = pattern(32, 5);
    let want = crypto.chacha20(key, nonce, 7, data.asSlice().sub(0, 1200).toList())?;
    var aligned = true;
    for off in 0..16 {
        let p = mem.alloc<u8>(1200 + 32);
        core.memcpy(mem.offset(p, off), data.asSlice().data(), 1200);
        crypto.chachaXorRaw(key.asSlice().data(), nonce.asSlice().data(), 7, mem.offset(p, off), mem.offset(p, off), 1200);
        let q = mem.alloc<u8>(1200 + 32);
        crypto.chachaXorRaw(key.asSlice().data(), nonce.asSlice().data(), 7, data.asSlice().data(), mem.offset(q, 15 - off), 1200);
        for i in 0..1200 {
            if p[off + i] != want[i] || q[15 - off + i] != want[i] { aligned = false; }
        }
        mem.free(p);
        mem.free(q);
    }
    ref out.push("unaligned match {aligned}");

    // a stream cut at sizes around the 64-, 256- and 512-byte steps
    let cuts = [1, 63, 64, 65, 127, 128, 129, 191, 192, 193, 255, 256, 257, 300, 447, 448, 449, 511, 512, 513, 700, 1023, 1024, 1025];
    let long = pattern(8000, 11);
    let whole = crypto.chacha20(key, nonce, 3, long)?;
    var s = crypto.ChaCha20.new(key, nonce, 3)?;
    var pieces = List<u8>();
    var at = 0;
    var k = 0;
    while at < long.len {
        let n = min(cuts[k % cuts.len], long.len - at);
        ref pieces.append(ref s.xor(long.asSlice().sub(at, at + n).toList()));
        at += n;
        k += 1;
    }
    ref out.push("stream pieces match {crypto.constantTimeEqual(whole, pieces)}");

    // the raw counter wraps from 2^32 - 1 to 0 within a call, as block by
    // block
    let wrapped = mem.alloc<u8>(1000);
    core.memcpy(wrapped, data.asSlice().data(), 1000);
    crypto.chachaXorRaw(key.asSlice().data(), nonce.asSlice().data(), 0xfffffffe, wrapped, wrapped, 1000);
    var wrapOk = true;
    var blk = 0;
    while blk * 64 < 1000 {
        let m = min(64, 1000 - blk * 64);
        let one = mem.alloc<u8>(64);
        core.memcpy(one, mem.offset(data.asSlice().data(), blk * 64), m);
        crypto.chachaXorRaw(key.asSlice().data(), nonce.asSlice().data(), u32.wrap(0xfffffffe + blk), one, one, m);
        for i in 0..m {
            if one[i] != wrapped[blk * 64 + i] { wrapOk = false; }
        }
        mem.free(one);
        blk += 1;
    }
    mem.free(wrapped);
    ref out.push("counter wrap matches {wrapOk}");
    out
}
