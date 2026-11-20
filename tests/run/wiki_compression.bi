// The complete program of wiki/Compression-and-Images.md: keep the two in
// step, so the page's code is known to run as printed.
import std.io.fs;
import std.io.compression.deflate;
import std.io.compression.gzip;
import std.gfx.image;

fn main() : void ! image.PngError {
    // one shot: a whole buffer in, a whole buffer out
    var log = StrBuf.new();
    for i in 0..500 { ref log.write("frame {i}: 16.6 ms, 1200 draws\n"); }
    let text = (ref log.take()).bytes();
    let packed = gzip.compress(text);
    print("log: {text.len} bytes, gzipped {packed.len}");
    let back = gzip.decompress(packed).expect("our own gzip");
    print("same after the round trip: {deflate.crc32(back) == deflate.crc32(text)}");

    // a stream: feed pieces as they arrive, take output as it is ready
    var inf = deflate.Inflater.new(deflate.Format.Gzip);
    var got = 0;
    var i = 0;
    while i < packed.len {
        let end = min(i + 100, packed.len);
        let piece = packed.asSlice().sub(i, end).toList();
        got += (ref inf.write(piece)).expect("valid gzip").len;
        i = end;
    }
    print("streamed: {got} bytes, complete {(ref inf.finish()).isOk()}");

    // a PNG: draw, save, load
    var img = image.Image.new(64, 64);
    for y in 0..64 {
        for x in 0..64 {
            let dark = (x / 8 + y / 8) % 2 == 0;
            img[x, y] = dark ? image.Color.new(40, 40, 60) : image.Color.new(230, 200, 90);
        }
    }
    img.savePng("checker.png")?;
    let loaded = image.Image.loadPng("checker.png")?;
    let file = fs.read("checker.png")?;
    print("checker.png: {file.len} bytes, {loaded.w}x{loaded.h}, corner {loaded[0, 0]}");
    fs.remove("checker.png")?;
}
