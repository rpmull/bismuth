// sha256.bi in the self-hosted subset: SHA-256 written out over 32-bit
// values held in ints, since there is no std.crypto (or u32) there. The
// same work: 64 MB (a 1 MB buffer, 64 times), then a chain of 100000
// hashes, each of the digest before it.

const M = 0xFFFFFFFF;

fn ror(int x, int n) : int { ((x >> n) | (x << (32 - n))) & M }

struct Sha {
    List<int> st;
    List<int> w;
    List<int> k;
}

fn newSha() : Sha {
    Sha {
        st: [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19],
        w: List<int>.withCapacity(64),
        k: [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
        ],
    }
}

// blocks compresses count 64-byte blocks of p starting at off.
fn blocks(ref Sha s, view List<u8> p, int off0, int count) {
    if s.w.len() == 0 {
        var z = 0;
        while z < 64 {
            ref s.w.push(0);
            z += 1;
        }
    }
    var off = off0;
    var c = 0;
    while c < count {
        var i = 0;
        while i < 16 {
            let q = off + 4 * i;
            s.w[i] = (int(p[q]) << 24) | (int(p[q + 1]) << 16) | (int(p[q + 2]) << 8) | int(p[q + 3]);
            i += 1;
        }
        while i < 64 {
            let w15 = s.w[i - 15];
            let w2 = s.w[i - 2];
            let s0 = ror(w15, 7) ^ ror(w15, 18) ^ (w15 >> 3);
            let s1 = ror(w2, 17) ^ ror(w2, 19) ^ (w2 >> 10);
            s.w[i] = (s.w[i - 16] + s0 + s.w[i - 7] + s1) & M;
            i += 1;
        }
        var a = s.st[0];
        var b = s.st[1];
        var cc = s.st[2];
        var d = s.st[3];
        var e = s.st[4];
        var f = s.st[5];
        var g = s.st[6];
        var h = s.st[7];
        i = 0;
        while i < 64 {
            let t1 = (h + (ror(e, 6) ^ ror(e, 11) ^ ror(e, 25)) + ((e & f) ^ ((e ^ M) & g)) + s.k[i] + s.w[i]) & M;
            let t2 = ((ror(a, 2) ^ ror(a, 13) ^ ror(a, 22)) + ((a & b) ^ (a & cc) ^ (b & cc))) & M;
            h = g;
            g = f;
            f = e;
            e = (d + t1) & M;
            d = cc;
            cc = b;
            b = a;
            a = (t1 + t2) & M;
            i += 1;
        }
        s.st[0] = (s.st[0] + a) & M;
        s.st[1] = (s.st[1] + b) & M;
        s.st[2] = (s.st[2] + cc) & M;
        s.st[3] = (s.st[3] + d) & M;
        s.st[4] = (s.st[4] + e) & M;
        s.st[5] = (s.st[5] + f) & M;
        s.st[6] = (s.st[6] + g) & M;
        s.st[7] = (s.st[7] + h) & M;
        off += 64;
        c += 1;
    }
}

// finish hashes the tail (fewer than 64 bytes) of a message of total
// bytes and returns the digest.
fn finish(ref Sha s, view List<u8> tail, int total) : List<u8> {
    var pad = List<u8>();
    for x in tail { ref pad.push(x); }
    ref pad.push(128);
    while pad.len() % 64 != 56 { ref pad.push(0); }
    let bits = total * 8;
    var k = 7;
    while k >= 0 {
        ref pad.push(u8((bits >> (k * 8)) & 255));
        k -= 1;
    }
    blocks(ref s, pad, 0, pad.len() / 64);
    var out = List<u8>.withCapacity(32);
    for v in s.st {
        ref out.push(u8((v >> 24) & 255));
        ref out.push(u8((v >> 16) & 255));
        ref out.push(u8((v >> 8) & 255));
        ref out.push(u8(v & 255));
    }
    out
}

fn hex(view List<u8> d) : str {
    let digits = "0123456789abcdef";
    var sb = StrBuf.new();
    for b in d {
        ref sb.writeByte(digits.byteAt(int(b) >> 4));
        ref sb.writeByte(digits.byteAt(int(b) & 15));
    }
    sb.str()
}

fn main() {
    let n = 1 << 20;
    var buf = List<u8>.withCapacity(n);
    for i in 0..n { ref buf.push(u8((i * 31 + 7) & 255)); }
    var s = newSha();
    for r in 0..64 { blocks(ref s, buf, 0, n / 64); }
    let empty = List<u8>();
    var d = finish(ref s, empty, n * 64);
    print(hex(d));
    for i in 0..100000 {
        var t = newSha();
        d = finish(ref t, d, 32);
    }
    print(hex(d));
}
