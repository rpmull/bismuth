// std.crypto hashes against FIPS 180-4's examples (one block, empty, two
// blocks, a million 'a's) and against each other: one-shot, incremental
// in uneven pieces, finish without spending the hasher.
import std.crypto;

fn repeat(str s, int n) : List<u8> {
    var out = List<u8>.withCapacity(s.len() * n);
    for i in 0..n {
        for j in 0..s.len() { ref out.push(s.byteAt(j)); }
    }
    out
}

fn same(view List<u8> a, view List<u8> b) : bool { crypto.constantTimeEqual(a, b) }

fn main() {
    let algos = [crypto.Hash.Sha1, crypto.Hash.Sha224, crypto.Hash.Sha256, crypto.Hash.Sha384, crypto.Hash.Sha512, crypto.Hash.Sha512t256];
    let abc = "abc".bytes();
    let empty = List<u8>();
    let two = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".bytes();
    let four = "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu".bytes();
    let million = repeat("a", 1000000);
    for a in algos {
        print("{a.name()} size {a.size()} block {a.blockSize()}");
        print("  abc     {crypto.hash(a, abc):hex}");
        print("  empty   {crypto.hash(a, empty):hex}");
        print("  448     {crypto.hash(a, two):hex}");
        print("  896     {crypto.hash(a, four):hex}");
        print("  million {crypto.hash(a, million):hex}");
    }
    print("sha256 {crypto.sha256(abc):hex}");
    print("sha1 {crypto.sha1(abc):hex} sha224 {crypto.sha224(abc).len} sha384 {crypto.sha384(abc).len} sha512 {crypto.sha512(abc).len} sha512/256 {crypto.sha512t256(abc).len}");

    // 0..999 as bytes, fed in pieces of 1, 2, 3, ... bytes; every length
    // from 0 to 1000 crosses the block and padding boundaries
    var data = List<u8>();
    for i in 0..1000 { ref data.push(u8.wrap(i * 7 + 3)); }
    var mismatches = 0;
    for a in algos {
        var h = crypto.Hasher.new(a);
        var at = 0;
        var piece = 1;
        while at < data.len {
            let n = min(piece, data.len - at);
            var part = List<u8>();
            for i in at..at + n { ref part.push(data[i]); }
            ref h.update(part);
            at += n;
            piece += 1;
        }
        if !same(h.finish(), crypto.hash(a, data)) { mismatches += 1; }
        var g = crypto.Hasher.new(a);
        var prefix = List<u8>();
        for n in 0..=300 {
            if !same(g.finish(), crypto.hash(a, prefix)) { mismatches += 1; }
            if n < 300 {
                ref g.update(data.asSlice().sub(n, n + 1).toList());
                ref prefix.push(data[n]);
            }
        }
        ref g.reset();
        ref g.updateStr("abc");
        if !same(g.finish(), crypto.hash(a, abc)) { mismatches += 1; }
        ref g.reset();
        ref g.updateSlice(abc.asSlice());
        if g.algo() != a || !same(g.finish(), crypto.hash(a, abc)) { mismatches += 1; }
    }
    print("incremental mismatches {mismatches}");
}
