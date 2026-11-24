// std.ui SVG (svg.bi): every Claymore editor icon (testdata/svg, the
// SVG subset svg.bi was written for) parsed and rasterized at 16, 24 and
// 32 pixels, each image's pixels checksummed (alpha included). With
// SVG_DUMP=dir set, the images are also written there as PNGs to look at.
import std.ui;
import std.io.fs;
import std.os;
import std.gfx.image;

fn main() {
    var names = fs.listDir("testdata/svg").expect("testdata/svg");
    ref names.sort();
    let dump = os.env("SVG_DUMP");
    for n in names {
        if !n.endsWith(".svg") { continue; }
        let text = fs.readText("testdata/svg/{n}").expect(n);
        let svg = ui.Svg.parse(text).expect(n);
        var line = StrBuf.new();
        ref line.write("{n}: {svg.shapes.len()} shapes");
        for size in [16, 24, 32] {
            let img = svg.rasterize(size, size);
            ref line.write(", {size} {ui.imageChecksum(img):x}");
            if dump != null { img.savePng("{dump}/{n.replace(".svg", "")}_{size}.png").expect("SVG_DUMP"); }
        }
        print(ref line.take());
    }
}
