// std.ui's shapes and the parts custom widgets are made of: rounded,
// anti-aliased rectangles and their outlines, gradients, circles, lines,
// soft and hard shadows, pixel by pixel; the theme's rounding, outlines
// and shadows on the built-in widgets; pushTheme; reserve and interact;
// overlays taking the mouse ahead of windows.
import std.ui;
import std.gfx.image;
import std.window;

fn px(view image.Image img, int x, int y) : str {
    let c = img[x, y];
    "({c.r}, {c.g}, {c.b})"
}

fn grey(view image.Image img, int x, int y) : int { int(img[x, y].r) }

fn canvas(view ui.DrawData d, ui.Ui gui, int w, int h) : image.Image {
    var img = image.Image.new(w, h);
    for y in 0..h {
        for x in 0..w { img[x, y] = image.Color.new(0, 0, 0); }
    }
    gui.render(d, ref img);
    img
}

fn click(ui.Ui gui, ui.Rect r) {
    gui.mouseMove(r.x + r.w * 0.5, r.y + r.h * 0.5);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn main() {
    let white = ui.rgba(255, 255, 255, 255);
    let gui = ui.new();

    // shapes on the background, white on black
    gui.beginFrame(120, 80);
    gui.fillRect(ui.Rect.new(10.0, 10.0, 40.0, 30.0), white, rounding: 10.0);
    gui.fillRect(ui.Rect.new(60.0, 10.0, 40.0, 30.0), white, rounding: 10.0, corners: ui.Corners.top());
    gui.strokeRect(ui.Rect.new(10.0, 45.0, 30.0, 30.0), white, rounding: 6.0, thickness: 2.0);
    gui.fillCircle(vec2(70.0, 60.0), 10.0, white);
    gui.line(vec2(90.0, 50.0), vec2(110.0, 50.0), white, 1.0);
    let d = gui.endFrame();
    let img = canvas(d, gui, 120, 80);
    print("rounded box: inside {grey(img, 30, 25)}, edge middle {grey(img, 30, 10)}/{grey(img, 30, 9)}, corner pixel {grey(img, 10, 10)}, across the curve {grey(img, 11, 13)} {grey(img, 11, 14)} {grey(img, 11, 15)} {grey(img, 11, 16)}");
    print("top corners only: top-left {grey(img, 60, 10)}, bottom-left {grey(img, 60, 39)}");
    print("outline: on it {grey(img, 25, 45)} {grey(img, 25, 46)}, inside {grey(img, 25, 60)}, corner {grey(img, 10, 45)}");
    print("circle: centre {grey(img, 70, 60)}, edge {grey(img, 78, 60)} {grey(img, 79, 60)} {grey(img, 80, 60)}, diagonal out {grey(img, 78, 52)}");
    print("1px line: on it {grey(img, 100, 49)}/{grey(img, 100, 50)}, beside {grey(img, 100, 48)}");

    // shadows
    gui.beginFrame(120, 60);
    gui.shadow(ui.Rect.new(20.0, 20.0, 30.0, 20.0), white, blur: 10.0);
    gui.shadow(ui.Rect.new(70.0, 20.0, 30.0, 20.0), white, blur: 0.0, dx: 3.0, dy: 3.0);
    let ds = gui.endFrame();
    let sh = canvas(ds, gui, 120, 60);
    var fall = StrBuf.new();
    for x in [25, 20, 18, 16, 14, 12, 10] { ref fall.write("{grey(sh, x, 30)} "); }
    print("soft shadow across its left edge: {fall.str()}");
    print("hard shadow: moved {grey(sh, 75, 25)}, its old corner {grey(sh, 70, 20)}, new corner {grey(sh, 102, 42)}");

    // a gradient keeps its end colours
    gui.beginFrame(40, 40);
    gui.fillRectGradient(ui.Rect.new(0.0, 0.0, 40.0, 40.0), ui.rgba(255, 0, 0, 255), ui.rgba(0, 0, 255, 255));
    gui.fillRectGradient(ui.Rect.new(0.0, 0.0, 40.0, 10.0), ui.rgba(0, 255, 0, 255), ui.rgba(0, 0, 0, 255), horizontal: true, rounding: 4.0);
    let g = canvas(gui.endFrame(), gui, 40, 40);
    print("gradient: below the strip {px(g, 20, 10)}, bottom {px(g, 20, 39)}; across: left {px(g, 2, 5)}, right {px(g, 38, 5)}");

    // the theme's shape on the built-in widgets
    let round = ui.Theme {
        frameRounding: 6.0, frameBorderSize: 1.0, frameBorder: ui.rgba(255, 0, 0, 255), windowRounding: 10.0,
        windowShadowSize: 12.0, windowShadowY: 4.0, windowShadow: ui.rgba(255, 255, 255, 200),
        buttonShadowX: 2.0, buttonShadowY: 2.0, buttonShadow: ui.rgba(0, 255, 0, 255),
    };
    let rg = ui.new(theme: round);
    var on = true;
    var b = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    for i in 0..2 {
        rg.beginFrame(200, 120);
        if rg.beginWindow("W", ui.Rect.new(20.0, 10.0, 160.0, 90.0)) {
            rg.button("Button");
            b = rg.itemRect();
            rg.checkbox("Box", ref on);
            rg.endWindow();
        }
        let rd = rg.endFrame();
        if i == 1 {
            let wi = canvas(rd, rg, 200, 120);
            let bx = int(b.x);
            let by = int(b.y);
            let bw = int(b.w);
            let bh = int(b.h);
            print("button {b}: outline {px(wi, bx + bw / 2, by)}, corner cut {px(wi, bx, by)}, hard shadow {px(wi, bx + bw + 1, by + bh / 2)}");
            print("window: rounded corner {px(wi, 20, 10)}, shadow under it {grey(wi, 100, 100)} {grey(wi, 100, 104)} {grey(wi, 100, 108)} {grey(wi, 100, 112)}, inside {px(wi, 25, 60)}");
        }
    }
    let scaled = ui.new(theme: round, scale: 2.0).theme();
    print("at scale 2: frameRounding {scaled.frameRounding}, frameBorderSize {scaled.frameBorderSize}, windowShadowY {scaled.windowShadowY}");

    // pushTheme for some widgets, then back
    gui.beginFrame(100, 60);
    var red = gui.theme();
    red.button = ui.rgba(200, 0, 0, 255);
    gui.pushTheme(red);
    gui.button("Red");
    let redAt = gui.itemRect();
    gui.popTheme();
    gui.button("Plain");
    let plainAt = gui.itemRect();
    let pt = canvas(gui.endFrame(), gui, 100, 60);
    print("pushTheme: pushed {px(pt, int(redAt.x) + 2, int(redAt.y) + 2)}, after pop {px(pt, int(plainAt.x) + 2, int(plainAt.y) + 2)}");

    // a custom widget: reserve a place, interact with it, draw it
    var count = 0;
    var spot = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    var seen = StrBuf.new();
    var shows = false;
    for step in 0..3 {
        gui.beginFrame(100, 60);
        spot = gui.reserve(40.0, 20.0);
        let it = gui.interact("knob", spot);
        if it.clicked { count += 1; }
        ref seen.write("[{it.hovered ? "h" : ""}{it.clicked ? "c" : ""}]");
        gui.fillRect(spot, it.hovered ? ui.rgba(0, 0, 255, 255) : ui.rgba(80, 80, 80, 255), rounding: 10.0);
        shows = gui.isVisible(spot) && !gui.isVisible(ui.Rect.new(200.0, 0.0, 10.0, 10.0));
        gui.endFrame();
        if step == 0 { click(gui, spot); }
    }
    print("custom widget at {spot}: {seen.str()} clicked {count}, visible {shows}");

    // an overlay over a window takes the mouse; a tooltip one doesn't
    let ov = ui.new();
    var under = StrBuf.new();
    for step in 0..4 {
        ov.beginFrame(200, 120);
        var hit = "";
        if ov.beginWindow("Back", ui.Rect.new(0.0, 0.0, 200.0, 120.0)) {
            let r = ov.reserve(0.0, 60.0);
            if ov.interact("area", r).hovered { hit = "window"; }
            ov.endWindow();
        }
        let menu = ui.Rect.new(40.0, 40.0, 80.0, 40.0);
        ov.beginOverlay("menu", menu, input: step < 2);
        if ov.interact("item", menu).hovered { hit = "overlay"; }
        ov.endOverlay();
        ref under.write("{hit} ");
        ov.endFrame();
        ov.mouseMove(60.0, 50.0);
    }
    print("over both (input off from the third frame, in effect the next): {under.str()}");
}
