import std.crypto;
import std.os;

// ChaCha20-Poly1305 (RFC 8439) on 1400-byte packets, as a WireGuard
// device seals and opens them: 200000 packets, each sealed in place with
// a counter nonce and no associated data, then opened in place. Prints a
// checksum of the tags; with an argument, also the rate (MB/s of seal
// plus open, packets/s).
fn main() : void ! crypto.CryptoError {
    let packets = 200000;
    let size = 1400;
    var key = List<u8>();
    for i in 0..32 { ref key.push(u8.wrap(i * 7 + 1)); }
    let aead = crypto.ChaCha20Poly1305.new(key)?;
    var buf = List<u8>.withCapacity(size + 16);
    for i in 0..size { ref buf.push(u8.wrap(i * 31 + 7)); }
    var nonce = List<u8>();
    for i in 0..12 { ref nonce.push(0); }
    var u64 sum = 0;
    let t0 = core.nowNanos();
    for i in 0..packets {
        for k in 0..8 { nonce[4 + k] = u8.wrap(i >> (8 * k)); }
        aead.sealInPlace(nonce, ref buf, List<u8>())?;
        var u64 tag = 0;
        for k in 0..8 { tag = tag | (u64(buf[size + k]) << u64(8 * k)); }
        sum = ((sum << 1) | (sum >> 63)) ^ tag;
        aead.openInPlace(nonce, ref buf, List<u8>())?;
    }
    let dt = float(core.nowNanos() - t0) / 1e9;
    print("{sum:x} {buf.len} {buf[0]} {buf[size - 1]}");
    if os.args().len() > 1 {
        print("seal+open {float(packets) * float(size) * 2.0 / dt / 1e6} MB/s, {float(packets) / dt} packets/s");
    }
}
