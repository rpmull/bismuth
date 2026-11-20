import std.crypto;

// SHA-256 over 64 MB (a 1 MB buffer, 64 times), then a chain of 100000
// hashes, each of the digest before it.
fn main() {
    let n = 1 << 20;
    var buf = List<u8>.withCapacity(n);
    for i in 0..n { ref buf.push(u8.wrap(i * 31 + 7)); }
    var h = crypto.Hasher.new(crypto.Hash.Sha256);
    for r in 0..64 { ref h.update(buf); }
    var d = h.finish();
    print("{d:hex}");
    for i in 0..100000 { d = crypto.sha256(d); }
    print("{d:hex}");
}
