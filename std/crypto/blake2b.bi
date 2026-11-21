// BLAKE2b (RFC 7693): a hash with any digest length from 1 to 64 bytes and
// an optional key of up to 64 bytes, which makes it a MAC. Faster than
// SHA-512 in software; minisign and Argon2 build on it.
//
//   let d = crypto.blake2b(data);                         // 64 bytes
//   var h = crypto.Blake2b.newKeyed(key, 32)?;            // a keyed 32-byte MAC
//   ref h.update(part1);
//   ref h.update(part2);
//   let tag = h.finish();

// Blake2b hashes data given in pieces, like Hasher: update as often as
// needed, then finish. finish works on a copy, so a hasher can go on.
struct Blake2b {
    priv [8]u64 st;
    priv [128]u8 buf;   // the last block seen, held back until more data or finish
    priv int n;         // bytes in buf
    priv u64 t;         // bytes compressed, low and high words
    priv u64 tHigh;
    priv int size;      // digest length
    priv [64]u8 key;    // kept for reset
    priv int keyLen;

    // new starts an unkeyed hash with a size-byte digest (1 to 64).
    fn new(int size = 64) : Blake2b ! CryptoError { Blake2b.newKeyed(List<u8>(), size) }

    // newKeyed starts a keyed hash (a MAC) with a key of up to 64 bytes;
    // an empty key is the unkeyed hash.
    fn newKeyed(view List<u8> key, int size = 64) : Blake2b ! CryptoError unsafe {
        if size < 1 || size > 64 { return CryptoError.Invalid("blake2b: digest size {size} is outside 1..=64"); }
        if key.len > 64 { return CryptoError.Invalid("blake2b: key is {key.len} bytes, more than 64"); }
        var [8]u64 st;
        var [128]u8 buf;
        var [64]u8 k;
        if key.len > 0 { core.memcpy(mem.cast<u8>(mem.addr(k)), dataOf(key), key.len); }
        var b = Blake2b { st: st, buf: buf, n: 0, t: 0, tHigh: 0, size: size, key: k, keyLen: key.len };
        ref b.reset();
        b
    }

    fn size(view self) : int { self.size }

    // reset starts over with the same size and key.
    fn reset(ref self) unsafe {
        self.st[0] = 0x6a09e667f3bcc908 ^ 0x01010000 ^ (u64(self.keyLen) << 8) ^ u64(self.size);
        self.st[1] = 0xbb67ae8584caa73b;
        self.st[2] = 0x3c6ef372fe94f82b;
        self.st[3] = 0xa54ff53a5f1d36f1;
        self.st[4] = 0x510e527fade682d1;
        self.st[5] = 0x9b05688c2b3e6c1f;
        self.st[6] = 0x1f83d9abfb41bd6b;
        self.st[7] = 0x5be0cd19137e2179;
        self.t = 0;
        self.tHigh = 0;
        let buf = mem.cast<u8>(mem.addr(self.buf));
        core.memset(buf, 0, 128);
        self.n = 0;
        if self.keyLen > 0 {
            core.memcpy(buf, mem.cast<u8>(mem.addr(self.key)), self.keyLen);
            self.n = 128;
        }
    }

    fn update(ref self, view List<u8> data) unsafe { ref self.updateRaw(dataOf(data), data.len); }

    fn updateStr(ref self, view str s) unsafe { ref self.updateRaw(s.cstr(), s.len()); }

    fn updateSlice(ref self, view Slice<u8> data) unsafe { ref self.updateRaw(data.data(), data.len()); }

    // updateRaw hashes the n bytes at p.
    unsafe fn updateRaw(ref self, *u8 p, int n) {
        if n <= 0 { return; }
        let buf = mem.cast<u8>(mem.addr(self.buf));
        let st = mem.cast<u64>(mem.addr(self.st));
        var at = p;
        var left = n;
        let fill = 128 - self.n;
        if left > fill {
            // the held block is not the last: complete and compress it
            if fill > 0 { core.memcpy(mem.offset(buf, self.n), at, fill); }
            blake2bBlocks(st, buf, 1, self.t, self.tHigh, false, 0);
            ref self.count(128);
            self.n = 0;
            at = mem.offset(at, fill);
            left -= fill;
            if left > 128 {
                let whole = (left - 1) >> 7;   // keep at least one byte back
                blake2bBlocks(st, at, whole, self.t, self.tHigh, false, 0);
                ref self.count(whole * 128);
                at = mem.offset(at, whole * 128);
                left -= whole * 128;
            }
        }
        core.memcpy(mem.offset(buf, self.n), at, left);
        self.n += left;
    }

    priv fn count(ref self, int bytes) {
        let before = self.t;
        self.t += u64(bytes);
        if self.t < before { self.tHigh += 1; }
    }

    // finish returns the digest of everything hashed so far.
    fn finish(self) : List<u8> unsafe {
        let out = mem.alloc<u8>(self.size);
        ref self.finishInto(out);
        List<u8>.fromRaw(out, self.size, self.size)
    }

    // finishInto writes the digest (size() bytes) to out. The hasher is
    // spent: reset it to use it again.
    unsafe fn finishInto(ref self, *u8 out) {
        let buf = mem.cast<u8>(mem.addr(self.buf));
        if self.n < 128 { core.memset(mem.offset(buf, self.n), 0, 128 - self.n); }
        blake2bBlocks(mem.cast<u64>(mem.addr(self.st)), buf, 1, self.t, self.tHigh, true, self.n);
        var [64]u8 full;
        let fp = mem.cast<u8>(mem.addr(full));
        for i in 0..8 { putLe64(fp, i * 8, self.st[i]); }
        core.memcpy(out, fp, self.size);
        self.n = 0;
    }
}

// blake2b returns the size-byte BLAKE2b digest of data (1 to 64 bytes; it
// panics on another size).
fn blake2b(view List<u8> data, int size = 64) : List<u8> {
    var h = Blake2b.new(size).expect("blake2b");
    ref h.update(data);
    h.finish()
}

// blake2bKeyed returns the size-byte keyed BLAKE2b (a MAC) of data under
// a key of up to 64 bytes.
fn blake2bKeyed(view List<u8> key, view List<u8> data, int size = 64) : List<u8> ! CryptoError {
    var h = Blake2b.newKeyed(key, size)?;
    ref h.update(data);
    h.finish()
}
