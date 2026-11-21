// std.crypto's BLAKE2b against RFC 7693: the "abc" example (appendix A)
// and the self-test of appendix E, which hashes the unkeyed and keyed
// digests of every input length in {0, 3, 128, 129, 255, 1024} at every
// digest length in {20, 32, 48, 64}; and incremental hashing against
// one-shot.
import std.crypto;

// seq is appendix E's selftest_seq: len bytes from a Fibonacci generator.
fn seq(int len, u32 seed) : List<u8> {
    var a = 0xdead4bad * seed;
    var u32 b = 1;
    var out = List<u8>();
    for i in 0..len {
        let t = a + b;
        a = b;
        b = t;
        ref out.push(u8.wrap(t >> 24));
    }
    out
}

fn main() : void ! crypto.CryptoError {
    print("abc   {crypto.blake2b("abc".bytes()):hex}");
    print("empty {crypto.blake2b(List<u8>()):hex}");
    print("abc/32 {crypto.blake2b("abc".bytes(), 32):hex}");

    var grand = crypto.Blake2b.new(32)?;
    for outlen in [20, 32, 48, 64] {
        for inlen in [0, 3, 128, 129, 255, 1024] {
            let input = seq(inlen, u32(inlen));
            ref grand.update(crypto.blake2b(input, outlen));
            ref grand.update(crypto.blake2bKeyed(seq(outlen, u32(outlen)), input, outlen)?);
        }
    }
    print("rfc 7693 self-test {grand.finish():hex}");

    // pieces of 1, 2, 3, ... bytes against one-shot, keyed and not
    var data = List<u8>();
    for i in 0..1000 { ref data.push(u8.wrap(i * 7 + 3)); }
    var mismatches = 0;
    for keyLen in [0, 1, 32, 64] {
        let key = seq(keyLen, 9);
        var h = crypto.Blake2b.newKeyed(key, 48)?;
        var at = 0;
        var piece = 1;
        while at < data.len {
            let n = min(piece, data.len - at);
            ref h.update(data.asSlice().sub(at, at + n).toList());
            at += n;
            piece += 1;
        }
        if !crypto.constantTimeEqual(h.finish(), crypto.blake2bKeyed(key, data, 48)?) { mismatches += 1; }
        var g = crypto.Blake2b.newKeyed(key)?;
        var prefix = List<u8>();
        for n in 0..=300 {
            if !crypto.constantTimeEqual(g.finish(), crypto.blake2bKeyed(key, prefix)?) { mismatches += 1; }
            if n < 300 {
                ref g.updateSlice(data.asSlice().sub(n, n + 1));
                ref prefix.push(data[n]);
            }
        }
        ref g.reset();
        ref g.updateStr("abc");
        if !crypto.constantTimeEqual(g.finish(), crypto.blake2bKeyed(key, "abc".bytes())?) { mismatches += 1; }
    }
    print("incremental mismatches {mismatches}");
    print("size 0 {crypto.Blake2b.new(0).isErr()} size 65 {crypto.Blake2b.new(65).isErr()} key 65 {crypto.Blake2b.newKeyed(seq(65, 1)).isErr()}");
}
