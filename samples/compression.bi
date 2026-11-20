// std data formats: gzip a text and read it back, and encode a small
// picture as PNG in memory, checking both with CRC-32.
import std.io.compression.deflate;
import std.io.compression.gzip;
import std.gfx.image;

fn main() {
    var b = StrBuf.new();
    for i in 1..=200 { ref b.write("{i % 15 == 0 ? "FizzBuzz" : i % 5 == 0 ? "Buzz" : i % 3 == 0 ? "Fizz" : "{i}"}\n"); }
    let text = (ref b.take()).bytes();
    for level in [1, 6, 9] {
        print("gzip level {level}: {text.len} bytes -> {gzip.compress(text, level).len}");
    }
    let back = gzip.decompress(gzip.compress(text)).expect("round trip");
    print("crc32 before {deflate.crc32(text):08x}, after {deflate.crc32(back):08x}");

    // a 16x16 sprite: a ring with a see-through middle
    var sprite = image.Image.new(16, 16);
    for y in 0..16 {
        for x in 0..16 {
            let d = (x - 8) * (x - 8) + (y - 8) * (y - 8);
            sprite[x, y] = d < 20 ? image.Color.new(0, 0, 0, 0) : d < 50 ? image.Color.new(250, 120, 30) : image.Color.new(20, 20, 40);
        }
    }
    let png = sprite.encodePng();
    let decoded = image.Image.decodePng(png).expect("our own PNG");
    print("png: {png.len} bytes, colour type {png[25]} (RGBA), pixels match {deflate.crc32(decoded.rgba()) == deflate.crc32(sprite.rgba())}");
    match gzip.decompress(png) {
        Ok(x) => print("a PNG is not gzip?"),
        Err(e) => print("gunzip a PNG: {e}"),
    }
}
