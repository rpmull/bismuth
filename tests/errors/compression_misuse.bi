// Decoding can fail, so its result must be handled before use, and the
// coders keep their state private.
// error: type mismatch: expected List<u8>, got List<u8> ! DecodeError
// error: field stage of Inflater is private
// error: Image ! PngError has no field or property w
import std.io.compression.gzip;
import std.io.compression.deflate;
import std.gfx.image;

fn main() {
    let packed = gzip.compress("text".bytes());
    let List<u8> back = gzip.decompress(packed);
    var inf = deflate.Inflater.new();
    print("{inf.stage}");
    let img = image.Image.decodePng(packed);
    print("{img.w}");
}
