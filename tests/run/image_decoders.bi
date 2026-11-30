// The stb_image ports (JPEG, BMP, TGA, PSD, GIF, PNM, Radiance HDR) against
// testdata/images: each file decoded by Image.decode, printed as its size
// and a CRC-32 of its RGBA8 pixels. Every CRC here equals stb_image 2.30's
// stbi_load(..., 4) of the same file: baseline JPEG at 4:4:4, 4:2:2 and
// 4:2:0, odd sizes, grey, progressive, restart markers, CMYK; BMP palettes,
// bit fields and both row orders; TGA raw and RLE, colour-mapped, grey and
// 15-bit; PSD raw, RLE and 16-bit; GIF with transparency, interlacing and a
// background; binary PGM/PPM at 8 and 16 bits; flat and RLE HDR.
import std.io.fs;
import std.gfx.image;
import std.io.compression.deflate;

fn main() : void ! image.ImageError {
    let listed = fs.listDir("testdata/images")?;
    let names = listed.sorted();
    for name in names {
        match image.Image.load("testdata/images/{name}") {
            Ok(img) => print("{name}: {img.w}x{img.h} crc32 {deflate.crc32(img.rgba()):08x}"),
            Err(e) => print("{name}: {e}"),
        }
    }
    // each format's own decoder, and what it refuses
    let jpg = fs.read("testdata/images/q420.jpg")?;
    let decoded = image.Image.decodeJpeg(jpg)?;
    let bmp = fs.read("testdata/images/rgb24.bmp")?;
    print("decodeJpeg: {decoded.w}x{decoded.h}, of a BMP: {image.Image.decodeJpeg(bmp)}");
    print("decodeTga of a JPEG: {image.Image.decodeTga(jpg)}");
    let hdr = image.Image.decodeHdr(fs.read("testdata/images/rle.hdr")?)?;
    print("decodeHdr: {hdr.w}x{hdr.h}, {hdr.rgb.len()} floats, pixel 30 = ({hdr.rgb[90]}, {hdr.rgb[91]}, {hdr.rgb[92]})");
    print("not an image: {image.Image.decode("hello world".bytes())}");
    print("missing file: {image.Image.load("testdata/images/nope.png").isErr()}");
}
