// CRC-32 (gzip, PNG) and Adler-32 (zlib) checksums.

// crc32 is the CRC-32 (IEEE 802.3, as gzip, zip and PNG use it) of data.
fn crc32(view List<u8> data) : u32 { crc32Update(0, data) }

// crc32Update continues a CRC-32: crc32Update(crc32(a), b) == crc32(a + b).
fn crc32Update(u32 crc, view List<u8> data) : u32 unsafe { crc32Raw(crc, data.asSlice().data(), data.len) }

// adler32 is the Adler-32 checksum (zlib's) of data.
fn adler32(view List<u8> data) : u32 { adler32Update(1, data) }

// adler32Update continues an Adler-32; start from 1.
fn adler32Update(u32 adler, view List<u8> data) : u32 unsafe { adler32Raw(adler, data.asSlice().data(), data.len) }

// crcTables is slicing-by-8: table k maps a byte to its CRC after k more
// zero bytes, so eight table lookups consume eight bytes. Built on first use;
// two threads racing here both write the same values.
fn crcTables() : *u32 unsafe {
    let t = mem.cast<u32>(core.static<[2048]u32>("deflate.crc"));
    let ready = mem.cast<int>(core.static<[1]int>("deflate.crcReady"));
    if core.atomicLoad(ready) != 0 { return t; }
    for n in 0..256 {
        var c = u32(n);
        for k in 0..8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1; }
        t[n] = c;
    }
    for n in 0..256 {
        var c = t[n];
        for k in 1..8 {
            c = t[int(c & 255)] ^ (c >> 8);
            t[k * 256 + n] = c;
        }
    }
    core.atomicStore(ready, 1);
    t
}

fn load16le(*u8 p, int i) : u16 unsafe { mem.cast<u16>(mem.offset(p, i))[0] }
fn load32le(*u8 p, int i) : u32 unsafe { mem.cast<u32>(mem.offset(p, i))[0] }
fn load64le(*u8 p, int i) : u64 unsafe { mem.cast<u64>(mem.offset(p, i))[0] }
fn store64le(*u8 p, int i, u64 v) unsafe { mem.cast<u64>(mem.offset(p, i))[0] = v; }

// crc32Raw continues CRC-32 crc over the n bytes at p: runs of 64 bytes
// or more by carry-less multiplication where the CPU has it (crc32Fold,
// crc32hw*.bi), the rest (and everything elsewhere) by slicing-by-8.
fn crc32Raw(u32 crc, *u8 p, int n) : u32 unsafe {
    if n >= CRC_FOLD_MIN && crcFoldOn() {
        let m = n & ~15;
        return crc32Tables(crc32Fold(crc, p, m), mem.offset(p, m), n - m);
    }
    crc32Tables(crc, p, n)
}

// crc32Tables is crc32Raw by slicing-by-8.
fn crc32Tables(u32 crc, *u8 p, int n) : u32 unsafe {
    let t = crcTables();
    var c = ~crc;
    var i = 0;
    while i + 8 <= n {
        let lo = load32le(p, i) ^ c;
        let hi = load32le(p, i + 4);
        c = t[1792 + int(lo & 255)] ^ t[1536 + int((lo >> 8) & 255)] ^ t[1280 + int((lo >> 16) & 255)] ^ t[1024 + int(lo >> 24)]
            ^ t[768 + int(hi & 255)] ^ t[512 + int((hi >> 8) & 255)] ^ t[256 + int((hi >> 16) & 255)] ^ t[int(hi >> 24)];
        i += 8;
    }
    while i < n {
        c = t[int((c ^ u32(p[i])) & 255)] ^ (c >> 8);
        i += 1;
    }
    ~c
}

// adler32Raw sums in 64-bit integers, which can go 2^20 bytes between
// reductions instead of zlib's 5552.
fn adler32Raw(u32 adler, *u8 p, int n) : u32 unsafe {
    var a = int(adler & 0xFFFF);
    var b = int(adler >> 16);
    var i = 0;
    while i < n {
        var end = i + 1048576;
        if end > n { end = n; }
        while i + 4 <= end {
            a += int(p[i]);
            b += a;
            a += int(p[i + 1]);
            b += a;
            a += int(p[i + 2]);
            b += a;
            a += int(p[i + 3]);
            b += a;
            i += 4;
        }
        while i < end {
            a += int(p[i]);
            b += a;
            i += 1;
        }
        a %= 65521;
        b %= 65521;
    }
    u32.wrap((b << 16) | a)
}
