// std.ui SVG (svg.bi, icons.bi): the subset of SVG icons use, parsed and
// rasterized with exact area coverage, and icons drawn by a GUI from the
// atlas. Shapes on whole pixels give exact values; curves are checked
// against their true areas. tests/run/ui_svg_icons.bi rasterizes every
// Claymore icon.
import std.ui;
import std.gfx.image;

fn px(view List<u8> p, int w, int x, int y) : str {
    let k = (y * w + x) * 4;
    "{p[k]},{p[k + 1]},{p[k + 2]},{p[k + 3]}"
}

fn alphas(view List<u8> p, int w, int y) : str {
    var b = StrBuf.new();
    for x in 0..w {
        if x > 0 { ref b.write(" "); }
        ref b.write("{p[(y * w + x) * 4 + 3]}");
    }
    ref b.take()
}

fn area(view List<u8> p) : f32 {
    var f32 s = 0.0;
    for k in 0..p.len() / 4 { s += f32(p[k * 4 + 3]) / 255.0; }
    s
}

fn raster(str text, int w, int h) : List<u8> { ui.Svg.parse(text).expect("parse").rasterizeRgba(w, h) }

fn rgbaStr(Rgba8? c) : str {
    if c == null { return "none"; }
    "{c.r},{c.g},{c.b},{c.a}"
}

fn imgPx(view image.Image img, int x, int y) : str {
    let c = img[x, y];
    "{c.r},{c.g},{c.b}"
}

fn errorOf(str text) : str {
    match ui.Svg.parse(text) {
        Ok(s) => "parsed",
        Err(e) => match e {
            NotSvg => "not svg",
            BadXml(at) => "bad xml at {at}",
            Io(m) => m,
        },
    }
}

const GRADIENT = "<svg viewBox=\"0 0 8 2\"><defs><linearGradient id=\"g\" gradientUnits=\"userSpaceOnUse\" x1=\"0\" y1=\"0\" x2=\"8\" y2=\"0\"><stop offset=\"0\" stop-color=\"#ff0000\"/><stop offset=\"100%\" stop-color=\"blue\"/></linearGradient></defs><rect width=\"8\" height=\"2\" fill=\"url(#g)\"/></svg>";

fn main() {
    // ---- parsing
    let s = ui.Svg.parse("<svg width=\"24\" height=\"24\" viewBox=\"0 0 512 512\"><path d=\"M0 0h1\"/></svg>").expect("sized");
    let t = ui.Svg.parse("<svg viewBox=\"0 0 64 32\"/>").expect("viewBox only");
    print("size: {int(s.width)}x{int(s.height)} viewBox {int(s.viewBox.z)}; {int(t.width)}x{int(t.height)}");
    let ops = ui.parsePath("m1 1 2 0 0 2z");
    print("path: {ops.len()} ops, ({int(ops[1].p.x)},{int(ops[1].p.y)}) ({int(ops[2].p.x)},{int(ops[2].p.y)}), closed {ops[3].kind == ui.PathKind.Close}");
    let nums = ui.parsePath("M.5-.5l1e1,0");
    print("numbers: {nums[0].p.x:.1},{nums[0].p.y:.1} then {nums[1].p.x:.1},{nums[1].p.y:.1}");
    let arc = ui.parsePath("M2 5A3 3 0 0 1 8 5");
    print("arc: {arc.len()} ops, through {arc[1].p.x:.2},{arc[1].p.y:.2} to {arc[2].p.x:.2},{arc[2].p.y:.2}");
    let tr = ui.parseTransform("translate(10 20) scale(2)").apply(vec2(1.0, 1.0));
    let rot = ui.parseTransform("rotate(90 5 5)").apply(vec2(10.0, 5.0));
    print("transforms: {tr.x:.2},{tr.y:.2} {rot.x:.2},{rot.y:.2}");
    print("colours: {rgbaStr(ui.parseColor("#f80"))} {rgbaStr(ui.parseColor("#12345678"))} {rgbaStr(ui.parseColor("rgba(0, 128, 255, 0.5)"))} {rgbaStr(ui.parseColor("teal"))} {rgbaStr(ui.parseColor("nope"))}");
    print("errors: {errorOf("<html></html>")}, {errorOf("<svg viewBox=\"0 0 1 1\"><rect")}");

    // ---- fills on whole pixels: exact
    let sq = raster("<svg viewBox=\"0 0 10 10\"><rect x=\"2\" y=\"3\" width=\"4\" height=\"5\" fill=\"#ff8000\"/></svg>", 10, 10);
    print("rect: {px(sq, 10, 2, 3)} {px(sq, 10, 5, 7)}, outside {px(sq, 10, 6, 3)} {px(sq, 10, 2, 8)}, area {int(area(sq).round())}");
    let half = raster("<svg viewBox=\"0 0 4 1\"><rect x=\"0.5\" width=\"2\" height=\"1\"/></svg>", 4, 1);
    print("half pixels: {alphas(half, 4, 0)}, black {px(half, 4, 1, 0)}");
    let eo = raster("<svg viewBox=\"0 0 8 8\"><path fill-rule=\"evenodd\" d=\"M0 0H8V8H0Z M2 2H6V6H2Z\"/></svg>", 8, 8);
    let nz = raster("<svg viewBox=\"0 0 8 8\"><path d=\"M0 0H8V8H0Z M2 2H6V6H2Z\"/></svg>", 8, 8);
    let nzHole = raster("<svg viewBox=\"0 0 8 8\"><path d=\"M0 0H8V8H0Z M2 2V6H6V2Z\"/></svg>", 8, 8);
    print("evenodd: hole {eo[(4 * 8 + 4) * 4 + 3]}, ring {eo[(1 * 8 + 1) * 4 + 3]}; nonzero: {nz[(4 * 8 + 4) * 4 + 3]}, wound back {nzHole[(4 * 8 + 4) * 4 + 3]}");
    let big = raster("<svg viewBox=\"0 0 4 4\"><rect x=\"-10\" y=\"-10\" width=\"30\" height=\"30\" fill=\"#fff\"/></svg>", 4, 4);
    print("larger than the image: area {int(area(big).round())}");
    let fit = raster("<svg viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\" fill=\"#fff\"/></svg>", 20, 10);
    print("fitted into 20x10: {alphas(fit, 20, 5)}");
    let moved = raster("<svg viewBox=\"0 0 8 4\"><g transform=\"translate(2 1) scale(2)\"><rect width=\"2\" height=\"1\" fill=\"#fff\"/></g></svg>", 8, 4);
    print("group transform: rows {alphas(moved, 8, 0)} / {alphas(moved, 8, 1)}, area {int(area(moved).round())}");

    // ---- curves: within the flattening's error of their true area
    let circle = raster("<svg viewBox=\"0 0 20 20\"><circle cx=\"10\" cy=\"10\" r=\"8\"/></svg>", 20, 20);
    let ca = area(circle);
    assert((ca - 201.06194).abs() < 1.5, "circle area {ca}");
    let ell = raster("<svg viewBox=\"0 0 20 20\"><ellipse cx=\"10\" cy=\"10\" rx=\"8\" ry=\"4\"/></svg>", 20, 20);
    let ea = area(ell);
    assert((ea - 100.53097).abs() < 1.0, "ellipse area {ea}");
    let rr = raster("<svg viewBox=\"0 0 20 20\"><rect x=\"2\" y=\"2\" width=\"16\" height=\"16\" rx=\"4\"/></svg>", 20, 20);
    let ra = area(rr);
    assert((ra - (256.0 - (16.0 - PI * 4.0) * 4.0)).abs() < 1.0, "rounded rect area {ra}");
    let ring = raster("<svg viewBox=\"0 0 20 20\"><path d=\"M10 2a8 8 0 1 1 0 16a8 8 0 1 1 0-16\"/></svg>", 20, 20);
    let ga = area(ring);
    assert((ga - 201.06194).abs() < 1.5, "arc circle area {ga}");
    print("curves: circle, ellipse, rounded rect and arcs within a pixel or so of their areas");

    // ---- strokes
    let butt = raster("<svg viewBox=\"0 0 10 10\"><path d=\"M1 5H9\" stroke=\"#fff\" stroke-width=\"2\" fill=\"none\"/></svg>", 10, 10);
    print("butt: {alphas(butt, 10, 4)} / {alphas(butt, 10, 5)}, above {alphas(butt, 10, 3)}");
    let square = raster("<svg viewBox=\"0 0 10 10\"><path d=\"M1 5H9\" stroke=\"#fff\" stroke-width=\"2\" stroke-linecap=\"square\"/></svg>", 10, 10);
    print("square: {alphas(square, 10, 4)}");
    let round = raster("<svg viewBox=\"0 0 10 10\"><path d=\"M1 5H9\" stroke=\"#fff\" stroke-width=\"2\" stroke-linecap=\"round\" fill=\"none\"/></svg>", 10, 10);
    let capA = int(round[(4 * 10 + 0) * 4 + 3]);
    assert(capA > 150 && capA < 215, "round cap {capA}");
    print("round: the pixel past each end partly covered, {int(round[(4 * 10 + 5) * 4 + 3])} inside");
    let rect = raster("<svg viewBox=\"0 0 10 10\"><rect x=\"2\" y=\"2\" width=\"6\" height=\"6\" stroke=\"#fff\" stroke-width=\"2\" fill=\"none\"/></svg>", 10, 10);
    print("outlined rect: {alphas(rect, 10, 1)} / {alphas(rect, 10, 4)}");
    var List<f32> tops = List<f32>();
    for j in ["miter", "round", "bevel"] {
        let p = raster("<svg viewBox=\"0 0 10 10\"><path d=\"M2 8L5 2L8 8\" stroke=\"#fff\" fill=\"none\" stroke-linejoin=\"{j}\"/></svg>", 10, 10);
        var f32 above = 0.0;
        for y in 0..2 {
            for x in 0..10 { above += f32(p[(y * 10 + x) * 4 + 3]); }
        }
        ref tops.push(above);
    }
    assert(tops[0] > tops[1] && tops[1] > tops[2], "joins above the corner: {tops}");
    print("joins: miter reaches past round, round past bevel");

    // ---- paint
    let g = raster(GRADIENT, 8, 2);
    print("gradient: {px(g, 8, 0, 0)} {px(g, 8, 7, 1)}");
    let bb = raster("<svg viewBox=\"0 0 8 2\"><linearGradient id=\"g\"><stop offset=\"0\" stop-color=\"#ff0000\"/><stop offset=\"1\" stop-color=\"#0000ff\"/></linearGradient><rect width=\"8\" height=\"2\" fill=\"url(#g)\"/></svg>", 8, 2);
    print("objectBoundingBox: {px(bb, 8, 0, 0)} {px(bb, 8, 7, 1)}");
    let gt = raster(GRADIENT.replace("y2=\"0\"", "y2=\"0\" gradientTransform=\"scale(0.5)\""), 8, 2);
    print("gradientTransform: {px(gt, 8, 1, 0)} {px(gt, 8, 5, 0)}");
    let cc = ui.Svg.parse("<svg viewBox=\"0 0 4 4\"><rect width=\"4\" height=\"4\" fill=\"currentColor\"/><rect width=\"2\" height=\"2\" color=\"#00ff00\" fill=\"currentColor\"/></svg>").expect("current");
    let ccp = cc.rasterizeRgba(4, 4, ui.rgba(0, 128, 255, 255));
    print("currentColor: {px(ccp, 4, 3, 3)}, with color set {px(ccp, 4, 0, 0)}");
    let op = raster("<svg viewBox=\"0 0 4 4\"><g opacity=\"0.5\"><rect width=\"4\" height=\"4\" fill=\"#fff\" fill-opacity=\"0.5\"/></g></svg>", 4, 4);
    print("opacity: {px(op, 4, 1, 1)}");
    let st = raster("<svg viewBox=\"0 0 4 4\"><rect width=\"4\" height=\"4\" fill=\"red\" style=\"fill: #0000ff ; stroke:none\"/><rect width=\"4\" height=\"4\" fill=\"#fff\" display=\"none\"/></svg>", 4, 4);
    print("style attribute over fill, display none: {px(st, 4, 2, 2)}");
    let xml = raster("<?xml version=\"1.0\"?>\n<!DOCTYPE svg>\n<!-- a comment <svg> -->\n<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 2 2\"><title>a &amp; b</title><defs><rect width=\"2\" height=\"2\"/></defs><rect width=\"2\" height=\"2\" fill='#ffffff'/></svg>", 2, 2);
    print("markup: {px(xml, 2, 1, 1)}");

    // ---- damaged files: numbers no pixel can hold, and lines that round past their shape's edge
    let List<str> bad = [
        "<svg viewBox=\"0 0 16 16\"><path d=\"M1 1C1e30 2 3e38 4 5 6Q-1e38 1e38 3 3L1e20 -1e20Z\" stroke=\"red\" stroke-width=\"1e25\"/></svg>",
        "<svg viewBox=\"0 0 16 16\"><path transform=\"rotate(44E446)\" d=\"M1 1L5 5L1 9z\"/></svg>",
        "<svg viewBox=\"0 0 16 16\"><path d=\"M3e38 0l3e38 0a1 1 4e40 0 1 5 5a1 1 0 1 0 -9e38 5z\"/></svg>",
        "<svg viewBox=\"0 0 16 16\"><path transform=\"scale(1e38)\" d=\"M1 1C10 2 30 4 5 6zM-1e9 -1e9L5 5 1e9 3z\" stroke=\"red\" stroke-linejoin=\"round\"/></svg>",
        "<svg viewBox=\"0 0 1e-30 1e-30\"><circle cx=\"8\" cy=\"8\" r=\"7\" stroke=\"red\"/><path d=\"m15 .0000002h-14c-.552284 0-1 .447715-1 1v13.9999998z\"/></svg>",
    ];
    var drawn = 0;
    for b in bad { drawn += raster(b, 16, 16).len(); }
    print("damaged: {drawn} bytes");
    // a small shape of a large image is the shape of a small one
    let far = raster("<svg viewBox=\"0 0 200 100\"><path d=\"M97 91c5 0 5 5 0 5z\" stroke=\"red\" stroke-width=\".7\"/></svg>", 200, 100);
    let near = raster("<svg viewBox=\"0 0 8 8\"><path d=\"M1 1c5 0 5 5 0 5z\" stroke=\"red\" stroke-width=\".7\"/></svg>", 8, 8);
    var most = 0;
    for y in 0..8 {
        for x in 0..8 { most = max(most, (int(far[((y + 90) * 200 + x + 96) * 4 + 3]) - int(near[(y * 8 + x) * 4 + 3])).abs()); }
    }
    print("a corner of a large image: coverage at most 1 apart {most <= 1}, nothing outside it {(area(far) - area(near)).abs() < 0.05}");

    // ---- style sheets: a tag, classes, an id; comments, @-rules and other selectors left out
    let css = raster("<svg viewBox=\"0 0 8 1\"><style type=\"text/css\"><![CDATA[ /* .a \{ fill: red \} */ @import url(x.css); @media print \{ .a \{ fill: #111111 \} rect \{ fill: #222222 \} \} rect \{ fill: #0000ff \} .a, .none \{ fill: #00ff00 \} #c.a \{ fill: #ff0000 !important; \} g .a \{ fill: #333333 \} .t \{ color: #800080 \}]]></style><rect width=\"1\" height=\"1\" fill=\"#fff\"/><rect class=\" b  a \" x=\"1\" width=\"1\" height=\"1\"/><rect id=\"c\" class=\"a\" x=\"2\" width=\"1\" height=\"1\"/><rect id=\"c\" x=\"3\" width=\"1\" height=\"1\"/><rect class=\"a\" style=\"fill: #ffffff\" x=\"4\" width=\"1\" height=\"1\"/><path d=\"M5 0h1v1h-1z\"/><g class=\"t\"><rect class=\"cur\" x=\"6\" width=\"1\" height=\"1\" style=\"fill:currentColor\"/></g></svg>", 8, 1);
    print("style element: tag {px(css, 8, 0, 0)}, class {px(css, 8, 1, 0)}, id and class {px(css, 8, 2, 0)}, id alone {px(css, 8, 3, 0)}");
    print("  style attribute {px(css, 8, 4, 0)}, no rule {px(css, 8, 5, 0)}, inherited colour {px(css, 8, 6, 0)}");
    let broken = raster("<svg viewBox=\"0 0 2 2\"><rect class=\"a\" width=\"2\" height=\"2\"/><style>.a\{fill:#ff0000", 2, 2);
    print("  a sheet that never ends: {px(broken, 2, 1, 1)}");

    // ---- dashes
    print("dashes: {alphas(raster("<svg viewBox=\"0 0 12 1\"><path d=\"M0 .5H12\" stroke=\"#fff\" stroke-dasharray=\"3 1\"/></svg>", 12, 1), 12, 0)}");
    print("  odd list, offset: {alphas(raster("<svg viewBox=\"0 0 12 1\"><path d=\"M0 .5H12\" stroke=\"#fff\" stroke-dasharray=\"2\" stroke-dashoffset=\"1\"/></svg>", 12, 1), 12, 0)}");
    print("  along a corner: {alphas(raster("<svg viewBox=\"0 0 4 4\"><path d=\"M0 .5H3.5V4\" fill=\"none\" stroke=\"#fff\" stroke-dasharray=\"2,3\"/></svg>", 4, 4), 4, 0)} / {alphas(raster("<svg viewBox=\"0 0 4 4\"><path d=\"M0 .5H3.5V4\" fill=\"none\" stroke=\"#fff\" stroke-dasharray=\"2,3\"/></svg>", 4, 4), 4, 3)}");
    print("  none, all 0, negative, too many: {alphas(raster("<svg viewBox=\"0 0 12 1\"><path d=\"M0 .5H12\" stroke=\"#fff\" stroke-dasharray=\"none\"/></svg>", 12, 1), 12, 0)}, {alphas(raster("<svg viewBox=\"0 0 12 1\"><path d=\"M0 .5H12\" stroke=\"#fff\" stroke-dasharray=\"0 0\"/></svg>", 12, 1), 12, 0)}, {alphas(raster("<svg viewBox=\"0 0 12 1\"><path d=\"M0 .5H12\" stroke=\"#fff\" stroke-dasharray=\"3 -1\"/></svg>", 12, 1), 12, 0)}, {alphas(raster("<svg viewBox=\"0 0 12 1\"><path d=\"M0 .5H12\" stroke=\"#fff\" stroke-dasharray=\"1e-9 1e-9\"/></svg>", 12, 1), 12, 0)}");

    // ---- icons in a GUI: baked into the atlas once per size, drawn texel for texel
    let gui = ui.new();
    let white = gui.loadIcon("<svg viewBox=\"0 0 8 8\"><rect width=\"8\" height=\"8\" fill=\"#ffffff\"/></svg>").expect("white");
    let grad = gui.loadIcon(GRADIENT.replace("0 0 8 2", "0 0 8 8").replace("height=\"2\"", "height=\"8\"")).expect("gradient");
    print("atlas colours before: {gui.atlas().colors.len()}");
    var d = ui.DrawData.new(1, 1);
    var List<ui.Rect> items = List<ui.Rect>();
    for k in 0..2 {
        gui.beginFrame(100, 60);
        gui.drawIcon(white, ui.Rect.new(10.0, 10.0, 16.0, 16.0), ui.rgba(255, 0, 0, 255));
        gui.drawIcon(grad, ui.Rect.new(40.2, 9.8, 16.0, 16.0));
        gui.icon(white, 8.0, ui.rgba(0, 255, 0, 255));
        ref items.push(gui.itemRect());
        d = gui.endFrame();
        if k == 0 { print("atlas colours after: {gui.atlas().colors.len() == gui.atlas().pixels.len() * 3}, version {gui.atlas().version > 1}"); }
    }
    let v = gui.atlas().version;
    var List<int> texs = List<int>();
    for c in d.cmds { ref texs.push(c.texture); }
    print("commands' textures: {texs}");
    var img = image.Image.new(100, 60);
    gui.render(d, ref img);
    print("tinted: {imgPx(img, 20, 20)} {imgPx(img, 25, 25)}, outside {imgPx(img, 26, 26)}");
    print("own colours, on whole pixels: {imgPx(img, 40, 10)} {imgPx(img, 55, 25)}");
    print("icon item: {items[1]}, {imgPx(img, int(items[1].x) + 1, int(items[1].y) + 1)}");
    gui.beginFrame(100, 60);
    gui.drawIcon(white, ui.Rect.new(10.0, 10.0, 16.0, 16.0), ui.rgba(0, 0, 255, 255));
    gui.endFrame();
    print("the same size again bakes nothing: {gui.atlas().version == v}");
    gui.setScale(2.0);
    gui.beginFrame(100, 60);
    gui.icon(white, 8.0);
    let r2 = gui.itemRect();
    var clicks = 0;
    if gui.iconButton("go", grad, 8.0, ui.rgba(255, 255, 255, 255)) { clicks += 1; }
    let b2 = gui.itemRect();
    gui.endFrame();
    print("scale 2: icon {int(r2.w)}x{int(r2.h)}, button {b2.w == 16.0 + 2.0 * gui.theme().padY.round()}");
}
