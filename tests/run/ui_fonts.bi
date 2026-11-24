// std.ui's faces (#615): faces added at sizes of their own and pushed
// around items, which take their line height; the default face's output
// unchanged around them; every face baking into the one atlas; a pixel
// face's advances and metrics on whole pixels, its size a whole multiple
// at DPI scale 1.5; faces baked again at a new scale; a missing file.
// Behaviour is asserted; the frames' checksums are printed.
import std.ui;

struct Seen {
    Map<str, ui.Rect> at = Map<str, ui.Rect>();
    f32 bigW = 0.0;
    f32 pixelSize = 0.0;
}

fn frame(ui.Ui gui, ref Seen s, int big, int px, bool fonts) : ui.DrawData {
    gui.beginFrame(400, 300);
    if gui.beginWindow("Fonts", ui.Rect.new(10.0, 10.0, 360.0, 280.0)) {
        gui.label("default");
        ref s.at.set("default", gui.itemRect());
        if fonts {
            gui.pushFont(big);
            gui.label("big");
            ref s.at.set("big", gui.itemRect());
            gui.button("Big button");
            ref s.at.set("Big button", gui.itemRect());
            s.bigW = gui.measure("big");
            gui.popFont();
        }
        gui.label("after");
        ref s.at.set("after", gui.itemRect());
        if fonts {
            gui.pushFont(px);
            s.pixelSize = gui.fontSize();
            gui.label("pixel 0123");
            ref s.at.set("pixel", gui.itemRect());
            gui.popFont();
        }
        gui.endWindow();
    }
    gui.endFrame()
}

fn rect(view Seen s, str name) : ui.Rect { s.at.get(name) ?? panic("no rect for {name}") }

fn summary(view ui.DrawData d) : str { "{d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}" }

fn main() {
    // the default face alone, for comparison
    let plain = ui.new();
    var s0 = Seen {};
    let d0 = frame(plain, ref s0, 0, 0, false);
    print("plain: {summary(d0)}");

    let gui = ui.new();
    let big = gui.addFont(ui.defaultFontData(), 28.0).expect("the built-in font at 28");
    let px = gui.addFont(ui.defaultFontData(), 13.0, pixel: true).expect("the built-in font as a pixel face");
    assert(big == 1 && px == 2 && gui.font() == ui.DEFAULT_FONT, "faces numbered as added");
    let atlasBefore = gui.atlas();
    var s = Seen {};
    var d = frame(gui, ref s, big, px, true);
    print("with faces: {summary(d)}");
    let lh = f32(gui.lineHeight());
    let dr = rect(s, "default");
    let br = rect(s, "big");
    print("default {dr}, big {br}, Big button {rect(s, "Big button")}, after {rect(s, "after")}, pixel {rect(s, "pixel")}");
    assert(br.h > dr.h + 8.0, "a 28-pixel face's label is taller ({br.h} against {dr.h})");
    assert(rect(s, "Big button").h == br.h, "a button in it too");
    assert(s.bigW > plain.measure("big") * 1.5, "measured in the big face");
    assert(rect(s, "after").h == dr.h && gui.lineHeight() == plain.lineHeight(), "the default face is back after popFont");
    assert(rect(s, "default") == rect(s0, "default"), "the default face's items are where they were");
    assert(d.atlasWidth == atlasBefore.width && gui.atlas().version > atlasBefore.version, "the faces baked into the one atlas");
    assert(s.pixelSize == 13.0, "the pixel face is 13 pixels");

    // the pixel face's glyphs: whole-pixel advances and quads
    gui.pushFont(px);
    var tf = gui.typeface();
    gui.popFont();
    assert(tf.pixel && tf.size == 13.0, "the pixel face");
    for cp in 32..127 {
        let g = ref tf.glyph(cp);
        assert(g.advance == g.advance.round(), "'{cp}' advances a whole number of pixels ({g.advance})");
    }
    let pr = rect(s, "pixel");
    var quads = 0;
    for v in d.vertices {
        if pr.contains(v.pos) {
            quads += 1;
            assert(v.pos.x == v.pos.x.round() && v.pos.y == v.pos.y.round(), "the pixel face's glyphs on whole pixels");
        }
    }
    assert(quads > 0, "the pixel label drew");

    // at DPI scale 1.5: faces baked again; the pixel face at twice its size
    gui.setScale(1.5);
    d = frame(gui, ref s, big, px, true);
    print("scale 1.5: {summary(d)}; big {rect(s, "big")}, pixel {s.pixelSize}");
    assert(s.pixelSize == 26.0, "the pixel face scales by a whole multiple ({s.pixelSize})");
    gui.pushFont(big);
    assert(gui.fontSize() == 42.0, "the big face at 1.5 ({gui.fontSize()})");
    gui.popFont();
    assert(gui.fontSize() == 24.0, "the default at 1.5");

    // a file that isn't there
    assert(gui.addFontFile("/nonexistent/face.ttf").isErr(), "a missing file is an error");
    assert(gui.addFont([1, 2, 3]).isErr(), "so is a file that isn't a font");
}
