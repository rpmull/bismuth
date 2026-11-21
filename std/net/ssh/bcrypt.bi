// bcrypt_pbkdf, the key derivation of OpenSSH's encrypted private keys
// (OpenBSD's bcrypt_pbkdf.c): PBKDF2's shape with bcrypt's Blowfish key
// schedule as the hash, and the output words spread over the key rather
// than laid end to end. Blowfish's tables are pi's digits
// (blowfish_pi.bi), read once.

import std.crypto;

// Blowfish is a key schedule: the P-array, then the four S-boxes.
struct Blowfish {
    [1042]u32 s;
}

// blowfishInit is the schedule before any key: pi's digits.
fn blowfishInit() : *Blowfish unsafe {
    let cell = core.static<Blowfish>("ssh.blowfish");
    let ready = mem.cast<int>(core.static<[1]int>("ssh.blowfish.ready"));
    if core.atomicLoad(ready) == 2 { return cell; }
    if core.atomicCas(ready, 0, 1) {
        var w = 0;
        for line in blowfishPi() {
            var i = 0;
            while i + 8 <= line.len() {
                var u32 v = 0;
                for k in 0..8 { v = (v << 4) | u32(hexDigit(line.byteAt(i + k))); }
                cell[0].s[w] = v;
                w += 1;
                i += 8;
            }
        }
        core.atomicStore(ready, 2);
    }
    while core.atomicLoad(ready) != 2 { core.sleepRaw(100000); }
    cell
}

fn hexDigit(u8 c) : int { c <= 57 ? int(c) - 48 : int(c) - 87 }

fn bfF(*u32 s, u32 x) : u32 unsafe {
    ((s[18 + int(x >> 24)] + s[274 + int((x >> 16) & 0xff)]) ^ s[530 + int((x >> 8) & 0xff)]) + s[786 + int(x & 0xff)]
}

// bfEncipher encrypts the block (l, r) in place.
fn bfEncipher(*u32 s, ref u32 xl, ref u32 xr) unsafe {
    var l = xl ^ s[0];
    var r = xr;
    var i = 1;
    while i <= 16 {
        r = r ^ bfF(s, l) ^ s[i];
        l = l ^ bfF(s, r) ^ s[i + 1];
        i += 2;
    }
    xl = r ^ s[17];
    xr = l;
}

// streamWord reads the next big-endian word of data, cycling.
fn streamWord(*u8 data, int n, ref int j) : u32 unsafe {
    var u32 t = 0;
    for i in 0..4 {
        if j >= n { j = 0; }
        t = (t << 8) | u32(data[j]);
        j += 1;
    }
    t
}

// bfExpand is Blowfish_expandstate (salted, data non-null) or
// Blowfish_expand0state (data null).
fn bfExpand(*u32 s, *u8 data, int dataLen, *u8 key, int keyLen) unsafe {
    var j = 0;
    for i in 0..18 { s[i] = s[i] ^ streamWord(key, keyLen, ref j); }
    j = 0;
    var u32 l = 0;
    var u32 r = 0;
    let salted = !mem.isNull(data);
    var i = 0;
    while i < 1042 {
        if salted {
            l = l ^ streamWord(data, dataLen, ref j);
            r = r ^ streamWord(data, dataLen, ref j);
        }
        bfEncipher(s, ref l, ref r);
        s[i] = l;
        s[i + 1] = r;
        i += 2;
    }
}

// bcryptHash is bcrypt_pbkdf's inner hash of the SHA-512 digests of the
// passphrase and salt: 32 bytes to out.
fn bcryptHash(*u8 pass, *u8 salt, *u8 out) unsafe {
    var st = blowfishInit()[0];
    let s = mem.cast<u32>(mem.addr(st.s));
    bfExpand(s, salt, 64, pass, 64);
    for i in 0..64 {
        bfExpand(s, mem.null<u8>(), 0, salt, 64);
        bfExpand(s, mem.null<u8>(), 0, pass, 64);
    }
    let magic = "OxychromaticBlowfishSwatDynamite";
    var [8]u32 cdata;
    var j = 0;
    for i in 0..8 { cdata[i] = streamWord(magic.cstr(), 32, ref j); }
    for i in 0..64 {
        var k = 0;
        while k < 8 {
            var l = cdata[k];
            var r = cdata[k + 1];
            bfEncipher(s, ref l, ref r);
            cdata[k] = l;
            cdata[k + 1] = r;
            k += 2;
        }
    }
    for i in 0..8 {
        out[4 * i] = u8.wrap(cdata[i]);
        out[4 * i + 1] = u8.wrap(cdata[i] >> 8);
        out[4 * i + 2] = u8.wrap(cdata[i] >> 16);
        out[4 * i + 3] = u8.wrap(cdata[i] >> 24);
    }
    core.memset(mem.cast<u8>(mem.addr(st.s)), 0, 1042 * 4);
}

// bcryptPbkdf derives keyLen bytes from a passphrase and salt with
// rounds rounds.
fn bcryptPbkdf(view str pass, view List<u8> salt, int keyLen, int rounds) : List<u8> ! SshError unsafe {
    if rounds < 1 || pass.isEmpty() || salt.len() == 0 || keyLen < 1 || keyLen > 1024 { return SshError.Key("bad bcrypt_pbkdf parameters"); }
    let stride = (keyLen + 31) / 32;
    var amt = (keyLen + stride - 1) / stride;
    var hp = crypto.Hasher.new(crypto.Hash.Sha512);
    ref hp.updateStr(pass);
    var [64]u8 sha2pass;
    let pp = mem.cast<u8>(mem.addr(sha2pass));
    ref hp.finishInto(pp);
    var [64]u8 sha2salt;
    let sp = mem.cast<u8>(mem.addr(sha2salt));
    var [32]u8 out;
    var [32]u8 tmp;
    let op = mem.cast<u8>(mem.addr(out));
    let tp = mem.cast<u8>(mem.addr(tmp));
    var key = List<u8>.withCapacity(keyLen);
    for i in 0..keyLen { ref key.push(0); }
    var left = keyLen;
    var count = 1;
    while left > 0 {
        var cs = List<u8>();
        ref cs.push(u8.wrap(count >> 24));
        ref cs.push(u8.wrap(count >> 16));
        ref cs.push(u8.wrap(count >> 8));
        ref cs.push(u8.wrap(count));
        var hs = crypto.Hasher.new(crypto.Hash.Sha512);
        ref hs.update(salt);
        ref hs.update(cs);
        ref hs.finishInto(sp);
        bcryptHash(pp, sp, tp);
        core.memcpy(op, tp, 32);
        for r in 1..rounds {
            var h2 = crypto.Hasher.new(crypto.Hash.Sha512);
            ref h2.updateRaw(tp, 32);
            ref h2.finishInto(sp);
            bcryptHash(pp, sp, tp);
            for k in 0..32 { out[k] = out[k] ^ tmp[k]; }
        }
        amt = min(amt, left);
        var i = 0;
        while i < amt {
            let dest = i * stride + (count - 1);
            if dest >= keyLen { break; }
            key[dest] = out[i];
            i += 1;
        }
        left -= i;
        count += 1;
    }
    core.memset(pp, 0, 64);
    core.memset(op, 0, 32);
    key
}
