// std.crypto's ChaCha20, Poly1305 and (X)ChaCha20-Poly1305 at every length
// from 0 to 1100 bytes (the 4-block SIMD path, the leftover blocks and the
// partial block each in every position), each output hashed into one
// SHA-256 digest per primitive: the digests are those of the one-block
// scalar code the SIMD code replaced (and, for ChaCha20, Poly1305 and the
// AEAD, of OpenSSL's). Then the in-place calls, unaligned buffers, a
// stream cut at every awkward size and a counter that wraps.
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

fn main() : void ! crypto.CryptoError unsafe {
    let data = pattern(1500, 3);
    var hc = crypto.Hasher.new(crypto.Hash.Sha256);
    var hp = crypto.Hasher.new(crypto.Hash.Sha256);
    var ha = crypto.Hasher.new(crypto.Hash.Sha256);
    var hx = crypto.Hasher.new(crypto.Hash.Sha256);
    var same = true;
    for n in 0..1101 {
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
    print("chacha20 {hc.finish():hex}");
    print("poly1305 {hp.finish():hex}");
    print("chacha20-poly1305 {ha.finish():hex}");
    print("xchacha20-poly1305 {hx.finish():hex}");
    print("open and in place match {same}");

    // a tampered packet fails to open in place and stays as it was
    let a = crypto.ChaCha20Poly1305.new(pattern(32, 1))?;
    let nonce = pattern(12, 2);
    var pkt = data.asSlice().sub(0, 1400).toList();
    a.sealInPlace(nonce, ref pkt, List<u8>())?;
    pkt[700] = pkt[700] ^ 4;
    let before = pkt.clone();
    print("tampered {a.openInPlace(nonce, ref pkt, List<u8>()).isErr()} unchanged {crypto.constantTimeEqual(pkt, before)}");
    var short = List<u8>();
    for i in 0..15 { ref short.push(u8.wrap(i)); }
    print("short {a.openInPlace(nonce, ref short, List<u8>()).isErr()} {short.len}");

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
    print("unaligned match {aligned}");

    // a stream cut at sizes around the 64- and 256-byte steps
    let cuts = [1, 63, 64, 65, 127, 128, 129, 191, 192, 193, 255, 256, 257, 300, 511, 512, 513, 700];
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
    print("stream pieces match {crypto.constantTimeEqual(whole, pieces)}");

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
    print("counter wrap matches {wrapOk}");
}
