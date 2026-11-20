// PNG decoding against PngSuite (testdata/pngsuite, see its README):
// every colour type, bit depths 1 to 16, palettes, tRNS, Adam7 and all
// five filters, each printed as a CRC-32 of its RGBA8 pixels. Interlaced
// images must match their plain twins. Then encoding round trips, and the
// errors damaged files give.
import std.io.fs;
import std.gfx.image;
import std.io.compression.deflate;

fn pixelCrc(view image.Image img) : u32 { deflate.crc32(img.rgba()) }

fn main() : void ! image.PngError {
    let names = [
        "basn0g01", "basn0g02", "basn0g04", "basn0g08", "basn0g16",
        "basn2c08", "basn2c16", "basn3p04", "basn4a16", "basn6a08", "basn6a16",
        "basi0g04", "basi2c16", "basi3p08", "basi6a08",
        "s09n3p02", "tbbn1g04", "tbgn3p08", "tbrn2c08", "f02n0g08",
    ];
    for name in names {
        let img = image.Image.loadPng("testdata/pngsuite/{name}.png")?;
        // a translucent pixel count shows tRNS and alpha at work
        var clear = 0;
        let px = img.rgba();
        for i in 0..img.w * img.h { if px[4 * i + 3] != 255 { clear += 1; } }
        let back = image.Image.decodePng(img.encodePng())?;
        print("{name}: {img.w}x{img.h} crc32 {pixelCrc(img):08x}, {clear} translucent, encoded round trip {pixelCrc(back) == pixelCrc(img)}");
    }
    for pair in [("basi0g04", "basn0g04"), ("basi2c16", "basn2c16"), ("basi6a08", "basn6a08")] {
        let a = image.Image.loadPng("testdata/pngsuite/{pair.0}.png")?;
        let b = image.Image.loadPng("testdata/pngsuite/{pair.1}.png")?;
        print("{pair.0} = {pair.1}: {pixelCrc(a) == pixelCrc(b)}");
    }

    // encoding: RGB unless a pixel is translucent, or as asked
    var img = image.Image.new(40, 30);
    for y in 0..30 {
        for x in 0..40 { img[x, y] = image.Color { r: u8(x * 6), g: u8(y * 8), b: u8((x + y) * 3) }; }
    }
    let rgb = img.encodePng();
    let rgba = img.encodePng(image.PngColor.Rgba, 9);
    print("opaque: colour type {rgb[25]}, {rgb.len} bytes; forced RGBA: colour type {rgba[25]}, {rgba.len} bytes");
    img[3, 4] = image.Color { r: 1, g: 2, b: 3, a: 128 };
    let withAlpha = img.encodePng();
    let again = image.Image.decodePng(withAlpha)?;
    print("translucent: colour type {withAlpha[25]}, pixel {again[3, 4]}, same {pixelCrc(again) == pixelCrc(img)}");
    let path = "png_suite_test.png";
    img.savePng(path)?;
    print("saved and loaded: {pixelCrc(image.Image.loadPng(path)?) == pixelCrc(img)}");
    fs.remove(path)?;
    let flat = image.Image.fromRgba(2, 1, [10, 20, 30, 255, 40, 50, 60, 0]);
    print("fromRgba: {flat[1, 0]}");

    // damage
    let good = fs.read("testdata/pngsuite/basn2c08.png")?;
    var crc = good.clone();
    crc[60] = crc[60] ^ 1;
    print("flipped bit: {image.Image.decodePng(crc)}");
    print("not a PNG: {image.Image.decodePng("GIF89a....".bytes())}");
    print("cut short: {image.Image.decodePng(good.asSlice().sub(0, good.len - 20).toList())}");
    print("missing file: {image.Image.loadPng("testdata/pngsuite/nope.png").isErr()}");
}
