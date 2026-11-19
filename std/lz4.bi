// lz4: the LZ4 block format (fast compression, as `compress: .lz4` uses
// for net messages).
//
//   let packed = lz4.compress(data);
//   let back = lz4.decompress(packed, data.len)?;
//
// A block holds no length: keep the original size beside it, as net does.
// Blocks are interchangeable with other LZ4 implementations' raw blocks
// (LZ4_compress_default / LZ4_decompress_safe).

const MIN_MATCH = 4;
const LAST_LITERALS = 5;    // a block ends with at least this many literals
const MF_LIMIT = 12;        // and its last match starts at least this far from the end
const HASH_BITS = 12;

// compress compresses data into one LZ4 block.
fn compress(view List<u8> data) : List<u8> unsafe { compressRaw(mem.cast<u8>(data.asSlice().data()), data.len) }

// decompress decompresses one block whose original size was size.
fn decompress(view List<u8> block, int size) : List<u8> ! DecodeError unsafe {
    decompressRaw(mem.cast<u8>(block.asSlice().data()), block.len, size)
}

// maxCompressedSize bounds the size of a compressed block for n bytes.
fn maxCompressedSize(int n) : int { n + n / 255 + 16 }

fn read32(*u8 p, int i) : u32 unsafe {
    u32(p[i]) | (u32(p[i + 1]) << 8) | (u32(p[i + 2]) << 16) | (u32(p[i + 3]) << 24)
}

fn putLength(ref List<u8> out, int n) {
    var left = n;
    while left >= 255 {
        ref out.push(255);
        left -= 255;
    }
    ref out.push(u8.wrap(left));
}

fn putSequence(ref List<u8> out, *u8 src, int litFrom, int litLen, int offset, int matchLen) unsafe {
    let ml = matchLen - MIN_MATCH;
    let litTok = litLen >= 15 ? 15 : litLen;
    let mlTok = ml >= 15 ? 15 : ml;
    ref out.push(u8.wrap((litTok << 4) | mlTok));
    if litLen >= 15 { putLength(ref out, litLen - 15); }
    var k = 0;
    while k < litLen {
        ref out.push(src[litFrom + k]);
        k += 1;
    }
    ref out.push(u8.wrap(offset));
    ref out.push(u8.wrap(offset >> 8));
    if ml >= 15 { putLength(ref out, ml - 15); }
}

fn putLastLiterals(ref List<u8> out, *u8 src, int from, int n) unsafe {
    let litLen = n - from;
    ref out.push(u8.wrap((litLen >= 15 ? 15 : litLen) << 4));
    if litLen >= 15 { putLength(ref out, litLen - 15); }
    var k = from;
    while k < n {
        ref out.push(src[k]);
        k += 1;
    }
}

// compressRaw is compress over n bytes at src: greedy matching through a
// hash table of 4-byte sequences.
fn compressRaw(*u8 src, int n) : List<u8> unsafe {
    var out = List<u8>.withCapacity(maxCompressedSize(n));
    if n < MF_LIMIT + 1 {
        putLastLiterals(ref out, src, 0, n);
        return out;
    }
    var [4096]int table;
    for k in 0..4096 { table[k] = -1; }
    let matchLimit = n - LAST_LITERALS;   // matches end before this
    let lastStart = n - MF_LIMIT;         // and start before this
    var anchor = 0;
    var i = 0;
    while i < lastStart {
        let seq = read32(src, i);
        let h = int((seq * 2654435761) >> (32 - HASH_BITS));
        let cand = table[h];
        table[h] = i;
        if cand < 0 || i - cand > 65535 || read32(src, cand) != seq {
            i += 1;
            continue;
        }
        var len = MIN_MATCH;
        while i + len < matchLimit && src[cand + len] == src[i + len] { len += 1; }
        // extend backwards over equal literals
        var start = i;
        var from = cand;
        while start > anchor && from > 0 && src[start - 1] == src[from - 1] {
            start -= 1;
            from -= 1;
            len += 1;
        }
        putSequence(ref out, src, anchor, start - anchor, start - from, len);
        i = start + len;
        anchor = i;
        if i < lastStart {
            // index a position inside the match for later ones
            let p = i - 2;
            table[int((read32(src, p) * 2654435761) >> (32 - HASH_BITS))] = p;
        }
    }
    putLastLiterals(ref out, src, anchor, n);
    out
}

// decompressRaw decodes an n-byte block at src that holds size bytes,
// checking every length and offset against the input and output.
fn decompressRaw(*u8 src, int n, int size) : List<u8> ! DecodeError unsafe {
    if size < 0 { return DecodeError.BadData; }
    var out = List<u8>.withCapacity(size);
    var i = 0;
    loop {
        if i >= n { return DecodeError.TooShort; }
        let token = int(src[i]);
        i += 1;
        var lit = token >> 4;
        if lit == 15 {
            loop {
                if i >= n { return DecodeError.TooShort; }
                let b = int(src[i]);
                i += 1;
                lit += b;
                if b != 255 { break; }
            }
        }
        if i + lit > n || out.len + lit > size { return DecodeError.BadData; }
        var k = 0;
        while k < lit {
            ref out.push(src[i + k]);
            k += 1;
        }
        i += lit;
        if i == n { break; }
        if i + 2 > n { return DecodeError.TooShort; }
        let off = int(src[i]) | (int(src[i + 1]) << 8);
        i += 2;
        if off == 0 || off > out.len { return DecodeError.BadData; }
        var ml = token & 15;
        if ml == 15 {
            loop {
                if i >= n { return DecodeError.TooShort; }
                let b = int(src[i]);
                i += 1;
                ml += b;
                if b != 255 { break; }
            }
        }
        ml += MIN_MATCH;
        if out.len + ml > size { return DecodeError.BadData; }
        var from = out.len - off;
        var m = 0;
        while m < ml {
            ref out.push(out[from + m]);
            m += 1;
        }
    }
    if out.len != size { return DecodeError.BadData; }
    out
}
