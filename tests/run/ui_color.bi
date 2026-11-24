// std.ui's colour editing (#615): HSV and hex conversions; colorEdit3's
// R part dragged, its swatch opening a picker in a popup, a click in the
// picker's square; colorPicker4's hue and alpha bars, the hue kept while
// the value is 0; a screen reader setting a colour by its hex code.
// Behaviour is asserted; the frames' checksums are printed.
import std.ui;
import std.window;

struct App {
    vec3 tint = vec3(1.0, 0.5, 0.0);
    vec4 glow = vec4(1.0, 0.0, 0.0, 1.0);
    ui.Rect tintAt = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
}

fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(520, 420);
    if gui.beginWindow("Main", ui.Rect.new(10.0, 10.0, 340.0, 400.0)) {
        gui.colorEdit3("Tint", ref app.tint);
        app.tintAt = gui.itemRect();
        gui.nextItemWidth(200.0);
        gui.colorPicker4("Glow", ref app.glow);
        gui.endWindow();
    }
    gui.endFrame()
}

fn near(f32 a, f32 b, f32 eps = 0.002) : bool { (a - b).abs() < eps }

fn summary(view ui.DrawData d) : str { "{d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}" }

// picker finds a picker's node (a ColorWell taking SetValue) named name.
fn picker(ui.Ui gui, str name) : window.AccessNode {
    for n in gui.accessTree().nodes {
        if n.role == window.AccessRole.ColorWell && n.name == name && n.can(window.AccessAction.SetValue) { return n; }
    }
    panic("no picker {name}")
}

fn swatch(ui.Ui gui, str name) : window.AccessNode {
    for n in gui.accessTree().nodes {
        if n.role == window.AccessRole.ColorWell && n.name == name && n.can(window.AccessAction.Press) { return n; }
    }
    panic("no swatch {name}")
}

fn click(ui.Ui gui, f32 x, f32 y) {
    gui.mouseMove(x, y);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn main() {
    let red = ui.rgbToHsv(vec3(1.0, 0.0, 0.0));
    assert(near(red.x, 0.0) && near(red.y, 1.0) && near(red.z, 1.0), "red's HSV");
    let green = ui.hsvToRgb(vec3(1.0 / 3.0, 1.0, 1.0));
    assert(near(green.x, 0.0) && near(green.y, 1.0) && near(green.z, 0.0), "hue a third round is green");
    let grey = ui.rgbToHsv(vec3(0.5, 0.5, 0.5));
    assert(near(grey.y, 0.0) && near(grey.z, 0.5), "grey has no saturation");
    assert(ui.colorHex(vec4(1.0, 0.5, 0.0, 1.0), false) == "#FF8000", "hex");
    assert(ui.colorHex(vec4(0.0, 0.0, 1.0, 0.5), true) == "#0000FF80", "hex with alpha");
    let p = ui.parseColorHex("ff800080") ?? vec4(-1.0, 0.0, 0.0, 0.0);
    assert(near(p.x, 1.0) && near(p.y, 128.0 / 255.0) && near(p.w, 128.0 / 255.0), "parse hex");
    assert(ui.parseColorHex("#12345") == null && ui.parseColorHex("#gg0000") == null, "bad hex");

    let gui = ui.new();
    var app = App {};
    var d = frame(gui, ref app);
    print("first: {summary(d)}");
    let pk = picker(gui, "Glow");
    print("Tint at {app.tintAt}, Glow picker at {pk.x},{pk.y} {pk.width}x{pk.height} value {pk.value}");

    // drag Tint's R part left 55 pixels (past the threshold at 5): 255 to 200
    let r = app.tintAt;
    let rx = r.x + 20.0;
    let ry = (r.y + r.h * 0.5).floor();
    gui.mouseMove(rx, ry);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(rx - 5.0, ry);
    d = frame(gui, ref app);
    gui.mouseMove(rx - 55.0, ry);
    d = frame(gui, ref app);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    assert(near(app.tint.x, 200.0 / 255.0), "R dragged from 255 by 55 pixels");

    // the swatch opens the picker under the field; a click at its square's top-right corner: full saturation and value
    let sw = swatch(gui, "Tint");
    click(gui, sw.x + sw.width * 0.5, sw.y + sw.height * 0.5);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    let tp = picker(gui, "Tint");
    assert(tp.y > r.bottom(), "the picker opens under the field");
    print("Tint's picker: {summary(d)}");
    click(gui, tp.x + tp.height - 1.0, tp.y);
    d = frame(gui, ref app);
    assert(near(app.tint.x, 1.0) && app.tint.y > 0.3 && app.tint.y < 0.8 && near(app.tint.z, 0.0), "the hue at full saturation and value");
    // a click outside closes it
    click(gui, 510.0, 410.0);
    d = frame(gui, ref app);
    d = frame(gui, ref app);

    // Glow's hue bar in the middle: red turns cyan; the alpha bar's bottom: see-through
    let inner = (gui.theme().spacingX * 0.5).floor();
    let barW = f32(gui.lineHeight()) + 2.0 * gui.theme().padY;
    let hueX = pk.x + pk.height + inner + barW * 0.5;
    click(gui, hueX, pk.y + (pk.height * 0.5).floor());
    d = frame(gui, ref app);
    assert(app.glow.x < 0.05 && app.glow.y > 0.9 && app.glow.z > 0.9, "the middle of the hue bar is cyan");
    let alphaX = hueX + barW + inner;
    click(gui, alphaX, pk.y + pk.height - 1.0);
    d = frame(gui, ref app);
    assert(near(app.glow.w, 0.0) && app.glow.y > 0.9, "the alpha bar's bottom is transparent, the colour kept");
    print("Glow {ui.colorHex(app.glow, true)}: {summary(d)}");
    // value 0 makes it black; the hue stays, so full value brings cyan back
    click(gui, pk.x + pk.height - 1.0, pk.y + pk.height - 1.0);
    d = frame(gui, ref app);
    assert(app.glow.x < 0.01 && app.glow.y < 0.01 && app.glow.z < 0.01, "black");
    click(gui, pk.x + pk.height - 1.0, pk.y);
    d = frame(gui, ref app);
    assert(app.glow.x < 0.05 && app.glow.y > 0.9 && app.glow.z > 0.9, "the hue was kept through black");

    // a screen reader sets Tint to green by its code
    gui.feed(window.Event.Access(sw.id, window.AccessAction.SetValue, "#00FF00"));
    d = frame(gui, ref app);
    assert(near(app.tint.x, 0.0) && near(app.tint.y, 1.0) && near(app.tint.z, 0.0), "set by hex");
    d = frame(gui, ref app);
    print("last: tint {ui.colorHex(vec4(app.tint.x, app.tint.y, app.tint.z, 1.0), false)}: {summary(d)}");
}
