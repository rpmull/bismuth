// std.ui images (#565): image, imageButton and drawImage put a program's
// texture in a window with uvs and a tint, in commands of their own (the
// font atlas is texture 0); the CPU renderer draws them from the
// image.Image each id names, bilinear, and skips ids it doesn't have.
import std.ui;
import std.window;
import std.gfx.image;

fn checker() : image.Image {
    // 2x2: red, green / blue, white
    var img = image.Image.new(2, 2);
    img[0, 0] = image.Color { r: 255, g: 0, b: 0, a: 255 };
    img[1, 0] = image.Color { r: 0, g: 255, b: 0, a: 255 };
    img[0, 1] = image.Color { r: 0, g: 0, b: 255, a: 255 };
    img[1, 1] = image.Color { r: 255, g: 255, b: 255, a: 255 };
    img
}

fn px(view image.Image img, int x, int y) : str {
    let c = img[x, y];
    "{c.r},{c.g},{c.b}"
}

fn frame(ui.Ui gui, ref int clicks) : (ui.DrawData, ui.Rect, ui.Rect) {
    gui.beginFrame(200, 120);
    gui.image(7, 40.0, 40.0);
    let a = gui.itemRect();
    gui.sameLine();
    // the right half only, tinted to half brightness
    gui.image(7, 40.0, 40.0, vec2(0.5, 0.0), vec2(1.0, 1.0), ui.rgba(128, 128, 128, 255));
    gui.sameLine();
    if gui.imageButton("icon", 7, 16.0, 16.0) { clicks += 1; }
    let b = gui.itemRect();
    gui.drawImage(9, ui.Rect.new(150.0, 80.0, 20.0, 20.0));      // an id the renderer lacks
    gui.label("text");
    (gui.endFrame(), a, b)
}

fn main() {
    let gui = ui.new();
    var clicks = 0;
    let (d, a, b) = frame(gui, ref clicks);
    var List<int> texs = List<int>();
    for c in d.cmds { ref texs.push(c.texture); }
    print("commands' textures: {texs}");
    print("first image at {a}, its uvs {d.vertices[0].uv} to {d.vertices[2].uv}");
    var img = image.Image.new(200, 120);
    var m = Map<int, image.Image>();
    ref m.set(7, checker());
    gui.renderWith(d, m, ref img);
    // corners of the 40x40 image: the texels, bilinear in between
    let x0 = int(a.x);
    let y0 = int(a.y);
    print("image corners: {px(img, x0, y0)} {px(img, x0 + 39, y0)} {px(img, x0, y0 + 39)} {px(img, x0 + 39, y0 + 39)}");
    print("image middle: {px(img, x0 + 20, y0 + 20)}");
    let x1 = x0 + 40 + 8;
    print("right half, tinted: {px(img, x1, y0)} {px(img, x1 + 39, y0 + 39)}");
    print("missing texture 9 left the background: {px(img, 160, 90)}");
    // the image button clicks
    gui.mouseMove(b.x + 4.0, b.y + 4.0);
    frame(gui, ref clicks);
    gui.mouseDown(window.MouseButton.Left);
    frame(gui, ref clicks);
    gui.mouseUp(window.MouseButton.Left);
    frame(gui, ref clicks);
    print("image button clicks: {clicks}");
    // without textures render draws the rest
    var plain = image.Image.new(200, 120);
    gui.render(d, ref plain);
    print("render without the map: image area {px(plain, x0 + 20, y0 + 20)}");
    // drawImageQuad: corner k shows uv[k], here the checker mirrored left to right
    gui.beginFrame(200, 120);
    gui.drawImageQuad(7, [vec2(10.0, 10.0), vec2(50.0, 10.0), vec2(50.0, 50.0), vec2(10.0, 50.0)],
        [vec2(1.0, 0.0), vec2(0.0, 0.0), vec2(0.0, 1.0), vec2(1.0, 1.0)]);
    let dq = gui.endFrame();
    var quad = image.Image.new(200, 120);
    gui.renderWith(dq, m, ref quad);
    print("mirrored quad corners: {px(quad, 10, 10)} {px(quad, 49, 10)} {px(quad, 10, 49)} {px(quad, 49, 49)}");
}
