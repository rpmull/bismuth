// Streams made by other tools decode to the right bytes: GNU gzip
// (testdata/compression/*.gz, one with a file name and time in its header,
// one of two members, one of noise in stored blocks) and zlib (*.zz, *.def:
// best, stored and fixed-Huffman). text.txt is the text most were made from.
import std.io.fs;
import std.io.compression.deflate;
import std.io.compression.zlib;
import std.io.compression.gzip;

fn show(str name, view List<u8> ! DecodeError r) {
    match r {
        Ok(d) => print("{name}: {d.len} bytes, crc32 {deflate.crc32(d):08x}"),
        Err(e) => print("{name}: {e}"),
    }
}

fn main() : void ! fs.IoError {
    let dir = "testdata/compression";
    let text = fs.read("{dir}/text.txt")?;
    print("text.txt: {text.len} bytes, crc32 {deflate.crc32(text):08x}");
    for name in ["text.gz", "named.gz", "two-members.gz", "noise.gz"] {
        show(name, gzip.decompress(fs.read("{dir}/{name}")?));
    }
    for name in ["text.zz", "text-stored.zz"] {
        show(name, zlib.decompress(fs.read("{dir}/{name}")?));
    }
    show("text-fixed.def", deflate.decompress(fs.read("{dir}/text-fixed.def")?));

    // the same streams a few bytes at a time
    for name in ["text.gz", "named.gz", "two-members.gz"] {
        let data = fs.read("{dir}/{name}")?;
        var inf = deflate.Inflater.new(deflate.Format.Gzip);
        var out = List<u8>();
        var i = 0;
        while i < data.len {
            let end = i + 7 < data.len ? i + 7 : data.len;
            ref out.append((ref inf.write(data.asSlice().sub(i, end).toList())).expect("stream"));
            i = end;
        }
        print("{name} in 7-byte pieces: crc32 {deflate.crc32(out):08x}, finished {(ref inf.finish()).isOk()}");
    }

    // and ours, at the same level
    let g = gzip.compress(text, 9);
    let theirs = fs.read("{dir}/text.gz")?;
    print("ours: gzip {g.len} bytes (GNU gzip -9: {theirs.len}), back {deflate.crc32(gzip.decompress(g).expect("gz")):08x}");
}
