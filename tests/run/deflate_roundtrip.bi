// deflate, zlib and gzip: round trips at every level over several kinds
// of data, one-shot and streamed in uneven chunks, the checksums, and
// errors on damaged input.
import std.io.compression.deflate;
import std.io.compression.zlib;
import std.io.compression.gzip;
import std.rand;

fn same(view List<u8> a, view List<u8> b) : bool {
    if a.len != b.len { return false; }
    for i in 0..a.len { if a[i] != b[i] { return false; } }
    true
}

// inputs is one of each kind of data: empty, tiny, text, runs, noise.
fn inputs() : List<List<u8>> {
    var rng = rand.Rng.new(7);
    var text = StrBuf.new();
    let words = ["window", "match", "literal", "huffman", "block", "stream", "the", "a", "of"];
    for i in 0..6000 { ref text.write("{words[ref rng.range(0, words.len - 1)]} "); }
    var runs = List<u8>();
    for i in 0..400 {
        let b = u8.wrap(ref rng.range(0, 3) * 70);
        for k in 0..ref rng.range(1, 300) { ref runs.push(b); }
    }
    var noise = List<u8>();
    for i in 0..20000 { ref noise.push(u8.wrap(ref rng.next())); }
    var high = List<u8>();
    for i in 0..3000 { ref high.push(u8.wrap(200 + i % 7 * (i % 3))); }
    [List<u8>(), "a".bytes(), (ref text.take()).bytes(), runs, noise, high]
}

fn pieces(view List<u8> data, ref rand.Rng rng) : List<List<u8>> {
    var out = List<List<u8>>();
    var i = 0;
    while i < data.len {
        var k = ref rng.range(0, 1500);
        if i + k > data.len { k = data.len - i; }
        var c = List<u8>.withCapacity(k);
        for j in 0..k { ref c.push(data[i + j]); }
        ref out.push(c);
        i += k;
    }
    out
}

fn main() {
    let hello = "hello, world".bytes();
    print("crc32 {deflate.crc32(hello):08x} adler32 {deflate.adler32(hello):08x}");
    let split = deflate.crc32Update(deflate.crc32("hello, ".bytes()), "world".bytes());
    print("crc32 in two parts {split == deflate.crc32(hello)}, of nothing {deflate.crc32(List<u8>()):08x}");

    let names = ["empty", "one byte", "text", "runs", "noise", "high bytes"];
    let all = inputs();
    var rng = rand.Rng.new(3);
    for k in 0..all.len {
        let data = all[k];
        var sizes = StrBuf.new();
        var ok = true;
        for level in 0..10 {
            let c = deflate.compress(data, level);
            ref sizes.write(" {c.len}");
            ok = ok && same(deflate.decompress(c).expect("raw"), data);
        }
        let z = zlib.compress(data);
        let g = gzip.compress(data, 9);
        ok = ok && same(zlib.decompress(z).expect("zlib"), data) && same(gzip.decompress(g).expect("gzip"), data);

        // streams in uneven pieces, both ways
        var def = deflate.Deflater.new(deflate.Format.Gzip, 5);
        var packed = List<u8>();
        for p in pieces(data, ref rng) { ref packed.append(ref def.write(p)); }
        ref packed.append(ref def.finish());
        var inf = deflate.Inflater.new(deflate.Format.Gzip);
        var back = List<u8>();
        for p in pieces(packed, ref rng) { ref back.append((ref inf.write(p)).expect("stream")); }
        let fin = ref inf.finish();
        ok = ok && fin.isOk() && same(back, data) && same(gzip.decompress(packed).expect("gzip"), data);
        print("{names[k]} ({data.len} bytes): levels 0-9 to{sizes.str()}; zlib {z.len}, gzip {g.len}; round trips {ok}");
    }

    // damage: a flipped bit fails the check, a cut stream is too short,
    // and a second member of a zlib stream is not allowed
    let text = all[2];
    var z = zlib.compress(text);
    z[z.len / 2] = z[z.len / 2] ^ 16;
    print("flipped bit: {zlib.decompress(z).isErr()}");
    var g = gzip.compress(text);
    ref g.truncate(g.len - 3);
    print("cut gzip: {gzip.decompress(g)}");
    var two = zlib.compress(hello);
    ref two.append(zlib.compress(hello));
    print("two zlib streams: {zlib.decompress(two)}");
    var gz2 = gzip.compress(hello);
    ref gz2.append(gzip.compress(hello));
    print("two gzip members: {gzip.decompress(gz2).expect("members").len}");
    print("not deflate: {deflate.decompress([255, 255, 255])}, not gzip: {gzip.decompress("plain text".bytes())}");
    var cut = deflate.Inflater.new(deflate.Format.Zlib);
    let part = zlib.compress(text);
    let first = (ref cut.write(part.asSlice().sub(0, part.len / 2).toList())).expect("half");
    print("half a stream: output so far {first.len > 0}, finish {ref cut.finish()}");

    // bytes after a final block: an error by default, kept with keepRest
    // (RFC 7692's 00 00 ff ff after a BFINAL block)
    var tail = deflate.compress(hello);
    for b in [0, 0, 255, 255] { ref tail.push(u8(b)); }
    var strict = deflate.Inflater.new(deflate.Format.Raw);
    print("trailer, strict: {(ref strict.write(tail)).isErr()}");
    var keep = deflate.Inflater.new(deflate.Format.Raw, true);
    let kout = (ref keep.write(tail)).expect("keepRest");
    print("trailer, kept: {same(kout, hello)} done {keep.done()} finish {ref keep.finish()} rest {ref keep.rest()}");
    // the same a byte at a time, and more input after the end
    var slow = deflate.Inflater.new(deflate.Format.Raw, true);
    var sout = List<u8>();
    for b in tail { ref sout.append((ref slow.write([b])).expect("byte")); }
    (ref slow.write([7])).expect("after end");
    print("trailer, byte by byte: {same(sout, hello)} rest {ref slow.rest()} then {ref slow.rest()}");
    var zk = deflate.Inflater.new(deflate.Format.Zlib, true);
    let zout = (ref zk.write(two)).expect("two zlib, keepRest");
    print("two zlib streams, keepRest: first {same(zout, hello)} rest {(ref zk.rest()).len * 2 == two.len}");
}
