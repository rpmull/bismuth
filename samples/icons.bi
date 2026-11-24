// SVG icons with std.ui: an editor's play controls drawn from SVG (the
// subset icon sets use: paths, shapes, strokes, gradients), rasterized
// into the GUI's atlas once per pixel size and drawn from there like text,
// so they stay crisp at any DPI scale. A tint draws an icon as a
// silhouette in that colour; with none it shows in its own colours.
// Here a click is scripted and the frame is drawn on the CPU; the play
// icon is printed as text at two sizes.
//
//   bic run icons.bi
import std.ui;
import std.gfx.image;
import std.window;

const PLAY = "<svg viewBox=\"0 0 512 512\"><path fill=\"currentColor\" d=\"M133 440a35.37 35.37 0 0 1-17.5-4.67c-12-6.8-19.46-20-19.46-34.33V111c0-14.37 7.46-27.53 19.46-34.33a35.13 35.13 0 0 1 35.77.45l247.85 148.36a36 36 0 0 1 0 61l-247.89 148.4A35.5 35.5 0 0 1 133 440\"/></svg>";
const STOP = "<svg viewBox=\"0 0 64 64\"><rect x=\"12\" y=\"12\" width=\"40\" height=\"40\" rx=\"6\" fill=\"#FFFFFF\"/></svg>";
const STEP = "<svg viewBox=\"0 0 24 24\"><g fill=\"#ffffff\"><path d=\"M5 4.5 15.5 12 5 19.5z\"/><rect x=\"17\" y=\"4.5\" width=\"2.5\" height=\"15\" rx=\"1\"/></g></svg>";
const GRID = "<svg viewBox=\"0 0 24 24\"><g fill=\"none\" stroke=\"#ffffff\" stroke-linecap=\"round\" stroke-linejoin=\"round\" stroke-width=\"1.5\"><rect x=\"3.25\" y=\"3.25\" width=\"17.5\" height=\"17.5\" rx=\"1.6\"/><path d=\"M9.08 3.25v17.5M14.92 3.25v17.5M3.25 9.08h17.5M3.25 14.92h17.5\"/></g></svg>";
const LOGO = "<svg viewBox=\"0 0 24 24\"><defs><linearGradient id=\"g\" x1=\"0\" y1=\"0\" x2=\"1\" y2=\"1\"><stop offset=\"0\" stop-color=\"#29BFE0\"/><stop offset=\"1\" stop-color=\"#1262AE\"/></linearGradient></defs><circle cx=\"12\" cy=\"12\" r=\"10\" fill=\"url(#g)\"/></svg>";

// show prints an icon's pixels as text, darker characters for more cover.
fn show(view ui.Svg svg, int size) {
    let px = svg.rasterizeRgba(size, size);
    for y in 0..size {
        var b = StrBuf.new();
        for x in 0..size {
            let a = int(px[(y * size + x) * 4 + 3]);
            ref b.write(a >= 192 ? "#" : (a >= 96 ? "+" : (a > 0 ? "." : " ")));
        }
        print((ref b.take()).trimEnd());
    }
}

fn main() {
    let gui = ui.new(ui.Theme.dark());
    let names = ["Play", "Stop", "Step", "Grid"];
    let icons = [
        gui.loadIcon(PLAY).expect("play"), gui.loadIcon(STOP).expect("stop"),
        gui.loadIcon(STEP).expect("step"), gui.loadIcon(GRID).expect("grid"),
    ];
    let logo = gui.loadIcon(LOGO).expect("logo");
    var gridOn = true;
    var clicked = "";
    var at = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    var d = ui.DrawData.new(1, 1);
    for f in 0..3 {
        if f == 1 {
            // click Stop
            gui.mouseMove(at.x + 4.0, at.y + 4.0);
            gui.mouseDown(window.MouseButton.Left);
            gui.mouseUp(window.MouseButton.Left);
        }
        gui.beginFrame(200, 48);
        let text = gui.theme().text;
        gui.drawIcon(logo, ui.Rect.new(168.0, 12.0, 24.0, 24.0));
        for i in 0..4 {
            if i > 0 { gui.sameLine(); }
            if gui.iconButton(names[i], icons[i], 16.0, text, i == 3 && gridOn) {
                clicked = names[i];
                if i == 3 { gridOn = !gridOn; }
            }
            if i == 1 { at = gui.itemRect(); }
        }
        d = gui.endFrame();
    }
    print("clicked {clicked}; the frame: {d.cmds.len()} draw command(s), all from the atlas: {d.cmds.all(c => c.texture == 0)}");
    let a = gui.atlas();
    print("atlas {a.width}x{a.height}, with colours for the logo: {!a.colors.isEmpty()}");
    var img = image.Image.new(200, 48);
    gui.render(d, ref img);
    print("image checksum {ui.imageChecksum(img):x}");
    let play = ui.Svg.parse(PLAY).expect("play");
    print("play at 12 px:");
    show(play, 12);
    print("play at 24 px:");
    show(play, 24);
}
