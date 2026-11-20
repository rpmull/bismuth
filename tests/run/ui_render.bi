// std.ui's CPU reference renderer, which draws a frame's DrawData with the
// GPU's rules and gfx.uiVs/uiFs: the fill rule on shared edges, scissor
// rectangles, text texel for texel from the atlas, alpha blending; then
// whole frames as checksums and a coarse picture, in the dark and light
// themes and at scale 2.
import std.ui;
import std.gfx.image;
import std.window;

fn fill(ref image.Image img, image.Color c) {
    for y in 0..img.h {
        for x in 0..img.w { img[x, y] = c; }
    }
}

// picture prints the image at one character per 4 x 8 block, by brightness.
fn picture(view image.Image img) {
    let ramp = " .:-=+*#%@";
    var y = 0;
    while y < img.h {
        var b = StrBuf.new();
        var x = 0;
        while x < img.w {
            var sum = 0;
            for dy in 0..8 {
                for dx in 0..4 {
                    let c = img[x + dx, y + dy];
                    sum += int(c.r) * 3 + int(c.g) * 6 + int(c.b);
                }
            }
            let level = sum * 10 / (32 * 2550);
            ref b.write(ramp.sub(min(level, 9), min(level, 9) + 1));
            x += 4;
        }
        print("|{b.str()}|");
        y += 8;
    }
}

fn px(view image.Image img, int x, int y) : str {
    let c = img[x, y];
    "({c.r}, {c.g}, {c.b}, {c.a})"
}

fn settings(ui.Ui gui, ref bool wire, ref int count, ref str name) : ui.DrawData {
    gui.beginFrame(200, 136);
    if gui.beginWindow("Settings", ui.Rect.new(4.0, 4.0, 192.0, 128.0)) {
        if gui.button("Save") { print("saved"); }
        gui.sameLine();
        gui.checkbox("Wire", ref wire);
        gui.sliderInt("N", ref count, 0, 10);
        gui.textField("Name", ref name);
        gui.endWindow();
    }
    gui.endFrame()
}

fn main() {
    let gui = ui.new();
    let atlas = gui.atlas();
    let rgba = atlas.rgba();
    let wt = (atlas.width + 1) * 4;
    print("atlas {atlas.width}x{atlas.height}: {rgba.len()} RGBA bytes, the white texel {rgba[wt]} {rgba[wt + 1]} {rgba[wt + 2]} {rgba[wt + 3]}");

    // two triangles sharing a diagonal, half transparent: the fill rule
    // draws each pixel once, so the square has one shade, no seam
    var d = ui.DrawData.new(8, 8);
    d.atlasWidth = atlas.width;
    d.atlasHeight = atlas.height;
    var l = ui.DrawList.new();
    ref l.reset(ui.Rect.new(0.0, 0.0, 8.0, 8.0));
    ref l.rect(ui.Rect.new(1.0, 1.0, 6.0, 6.0), Rgba8.new(255, 255, 255, 128));
    ref d.append(l);
    var img = image.Image.new(8, 8);
    ui.renderFrame(d, atlas, ref img);
    var shades = List<int>();
    for y in 0..8 {
        for x in 0..8 {
            let v = int(img[x, y].r);
            if !shades.contains(v) { ref shades.push(v); }
        }
    }
    print("square: {shades}, corner {px(img, 1, 1)}, outside {px(img, 0, 0)} and {px(img, 7, 7)}");

    // a scissor rectangle cuts a shape off on whole pixels
    ref l.reset(ui.Rect.new(0.0, 0.0, 8.0, 8.0));
    ref l.pushClip(ui.Rect.new(2.0, 0.0, 3.0, 8.0));
    ref l.rect(ui.Rect.new(0.0, 0.0, 8.0, 8.0), Rgba8.new(255, 0, 0, 255));
    ref l.popClip();
    ref l.triangle(vec2(0.0, 8.0), vec2(8.0, 8.0), vec2(8.0, 0.0), Rgba8.new(0, 0, 255, 255));
    var d2 = ui.DrawData.new(8, 8);
    d2.atlasWidth = atlas.width;
    d2.atlasHeight = atlas.height;
    ref d2.append(l);
    var img2 = image.Image.new(8, 8);
    ui.renderFrame(d2, atlas, ref img2);
    print("clipped: {d2.cmds.len()} commands");
    for y in 0..8 {
        var b = StrBuf.new();
        for x in 0..8 {
            let c = img2[x, y];
            ref b.write(c.b == 255 ? "B" : (c.r == 255 ? "R" : "."));
        }
        print("  {b.str()}");
    }

    // text comes out texel for texel: white text on black is its coverage
    var face = gui.typeface();
    var l3 = ui.DrawList.new();
    ref l3.reset(ui.Rect.new(0.0, 0.0, 40.0, 20.0));
    let end = ref l3.text(ref face, 2.0, 1.0, "Hi!", Rgba8.new(255, 255, 255, 255));
    var d3 = ui.DrawData.new(40, 20);
    d3.atlasWidth = face.atlas.width;
    d3.atlasHeight = face.atlas.height;
    ref d3.append(l3);
    var img3 = image.Image.new(40, 20);
    ui.renderFrame(d3, face.atlas, ref img3);
    var worst = 0;
    var inked = 0;
    var pen = 2.0;
    for ch in [72, 105, 33] {
        let g = ref face.glyph(ch);
        let gx = int((pen + 0.5).floor()) + g.x0;
        let gy = int((1.0 + f32(face.ascent)).floor()) + g.y0;
        for y in 0..g.h {
            for x in 0..g.w {
                let want = int(face.atlas.pixels[(g.ay + y) * face.atlas.width + g.ax + x]);
                let got = int(img3[gx + x, gy + y].r);
                worst = max(worst, (want - got).abs());
                if got > 0 { inked += 1; }
            }
        }
        pen += g.advance;
    }
    print("text \"Hi!\": pen ends at {int(end)}, {inked} pixels inked, largest difference from the atlas {worst}");

    // whole frames
    var wire = true;
    var count = 7;
    var name = "ryan";
    settings(gui, ref wire, ref count, ref name);
    let f = settings(gui, ref wire, ref count, ref name);
    var frame = image.Image.new(200, 136);
    fill(ref frame, image.Color.new(40, 44, 52));
    gui.render(f, ref frame);
    print("dark: {f.vertices.len()} vertices, {f.triangleCount()} triangles, {f.cmds.len()} commands, image {ui.imageChecksum(frame):x}");
    print("  background {px(frame, 1, 1)}, title {px(frame, 100, 6)}, window {px(frame, 100, 120)}");
    picture(frame);

    let light = ui.new(theme: ui.Theme.light());
    settings(light, ref wire, ref count, ref name);
    let fl = settings(light, ref wire, ref count, ref name);
    var lframe = image.Image.new(200, 136);
    fill(ref lframe, image.Color.new(200, 200, 200));
    light.render(fl, ref lframe);
    print("light: {fl.triangleCount()} triangles, image {ui.imageChecksum(lframe):x}, window {px(lframe, 100, 120)}");

    // focused text field with a selection and the caret
    gui.mouseMove(30.0, 100.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    settings(gui, ref wire, ref count, ref name);
    gui.keyDown(window.Key.LeftShift);
    gui.key(window.Key.End);
    gui.keyUp(window.Key.LeftShift);
    let fe = settings(gui, ref wire, ref count, ref name);
    var eframe = image.Image.new(200, 136);
    fill(ref eframe, image.Color.new(40, 44, 52));
    gui.render(fe, ref eframe);
    let (c, a) = gui.caret();
    print("editing: caret {c} anchor {a}, image {ui.imageChecksum(eframe):x}");

    let big = ui.new(scale: 2.0);
    big.beginFrame(400, 272);
    if big.beginWindow("Settings", ui.Rect.new(8.0, 8.0, 384.0, 256.0)) {
        big.button("Save");
        big.sameLine();
        big.checkbox("Wire", ref wire);
        big.sliderInt("N", ref count, 0, 10);
        big.textField("Name", ref name);
        big.endWindow();
    }
    let fb = big.endFrame();
    var bframe = image.Image.new(400, 272);
    fill(ref bframe, image.Color.new(40, 44, 52));
    big.render(fb, ref bframe);
    print("scale 2: {fb.triangleCount()} triangles, image {ui.imageChecksum(bframe):x}");
}
