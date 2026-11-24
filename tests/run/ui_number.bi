// std.ui's number fields (#615): the printf-style formats; a drag field
// dragged past its threshold, faster with Shift, held at its maximum and
// moving back at once; Ctrl+click and a double click typing a number,
// Enter keeping it and Escape putting it back; a 3-part field changing
// one part, marked with axis colours; a whole-number drag; an input field
// stepped by its buttons (Ctrl: the fast step) and typed into.
// Behaviour is asserted; the frames' checksums are printed.
import std.ui;
import std.window;

struct App {
    f32 speed = 1.0;
    vec3 pos = vec3(1.0, 2.0, 3.0);
    int count = 5;
    int lives = 3;
    f32 gain = 0.5;
    Map<str, ui.Rect> at = Map<str, ui.Rect>();
    List<ui.Rect> parts = List<ui.Rect>();
}

fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(480, 300);
    if gui.beginWindow("Main", ui.Rect.new(10.0, 10.0, 360.0, 280.0)) {
        gui.dragFloat("Speed", ref app.speed, 0.1, 0.0, 10.0);
        ref app.at.set("Speed", gui.itemRect());
        gui.dragFloat3("Position", ref app.pos, 0.5, colors: [ui.hex(0xd94c4c), ui.hex(0x4db34d), ui.hex(0x4c7fd9)]);
        app.parts = gui.partRects();
        gui.dragInt("Count", ref app.count, 0.25, 0, 100);
        ref app.at.set("Count", gui.itemRect());
        gui.inputInt("Lives", ref app.lives);
        ref app.at.set("Lives", gui.itemRect());
        gui.inputFloat("Gain", ref app.gain, 0.25, 1.0, "%.2f");
        ref app.at.set("Gain", gui.itemRect());
        gui.endWindow();
    }
    gui.endFrame()
}

fn rect(view App app, str name) : ui.Rect { app.at.get(name) ?? panic("no rect for {name}") }

fn summary(view ui.DrawData d) : str { "{d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}" }

fn near(f32 a, f32 b) : bool { (a - b).abs() < 0.0001 }

fn click(ui.Ui gui, f32 x, f32 y) {
    gui.mouseMove(x, y);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn main() {
    // formats
    assert(ui.formatNumber(1.0, "%.3f") == "1.000", "%.3f");
    assert(ui.formatNumber(3.6, "%d") == "4", "%d rounds");
    assert(ui.formatNumber(-0.25, "%.1f deg") == "-0.3 deg", "text around the number");
    assert(ui.formatNumber(2.5, "x=%5.2f%%") == "x=2.50%", "width ignored, %% kept");
    assert(ui.formatNumber(7.0, "%f") == "7.000000", "%f has six decimals");
    assert(ui.formatDecimals("%.2f") == 2 && ui.formatDecimals("%d") == 0 && ui.formatDecimals("none") == -1, "decimals");
    assert((ui.parseNumber("3 deg", "%.1f deg") ?? -1.0) == 3.0, "parse without the suffix's space");
    assert((ui.parseNumber("  -1.5  ", "%.3f") ?? 0.0) == -1.5, "parse trimmed");
    assert(ui.parseNumber("abc", "%.3f") == null, "not a number");

    let gui = ui.new();
    var app = App {};
    var d = frame(gui, ref app);
    print("first: {summary(d)}");
    let s = rect(app, "Speed");
    print("Speed at {s}, Position parts {app.parts}, Lives at {rect(app, "Lives")}");
    assert(app.parts.len() == 3 && app.parts[1].x > app.parts[0].right() && app.parts[2].x > app.parts[1].right(), "three parts side by side");

    // drag Speed: nothing until past the threshold, then 0.1 a pixel
    let cx = (s.x + s.w * 0.5).floor();
    let cy = (s.y + s.h * 0.5).floor();
    gui.mouseMove(cx, cy);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(cx + 2.0, cy);
    d = frame(gui, ref app);
    assert(near(app.speed, 1.0), "within the threshold nothing changes");
    gui.mouseMove(cx + 12.0, cy);
    d = frame(gui, ref app);
    assert(near(app.speed, 2.0), "10 pixels at 0.1: +1");
    print("dragging: {summary(d)}");
    gui.keyDown(window.Key.LeftShift);
    gui.mouseMove(cx + 13.0, cy);
    d = frame(gui, ref app);
    gui.keyUp(window.Key.LeftShift);
    assert(near(app.speed, 3.0), "Shift: ten times faster");
    gui.mouseMove(cx + 113.0, cy);
    d = frame(gui, ref app);
    assert(near(app.speed, 10.0), "held at the maximum");
    gui.mouseMove(cx + 103.0, cy);
    d = frame(gui, ref app);
    assert(near(app.speed, 9.0), "dragging back moves off the maximum at once");
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);

    // Ctrl+click types: the text comes selected, typing replaces it, Enter keeps it
    gui.keyDown(window.Key.LeftControl);
    click(gui, cx, cy);
    d = frame(gui, ref app);
    gui.keyUp(window.Key.LeftControl);
    assert(gui.focusId() != 0, "Ctrl+click types into it");
    gui.typeText("4.5");
    d = frame(gui, ref app);
    assert(near(app.speed, 4.5), "applied as typed");
    print("typing: {summary(d)}");
    gui.key(window.Key.Enter);
    d = frame(gui, ref app);
    assert(gui.focusId() == 0 && near(app.speed, 4.5), "Enter keeps it");
    // a double click types too (well after the last click); Escape puts the value back
    gui.mouseMove(470.0, 290.0);
    for k in 0..20 { d = frame(gui, ref app); }
    click(gui, cx, cy);
    d = frame(gui, ref app);
    click(gui, cx, cy);
    d = frame(gui, ref app);
    assert(gui.focusId() != 0, "a double click types into it");
    gui.typeText("7");
    d = frame(gui, ref app);
    assert(near(app.speed, 7.0), "7 typed");
    gui.key(window.Key.Escape);
    d = frame(gui, ref app);
    assert(gui.focusId() == 0 && near(app.speed, 4.5), "Escape puts the value back");

    // the Y part of Position alone
    let py = app.parts[1];
    let yx = (py.x + py.w * 0.5).floor();
    let yy = (py.y + py.h * 0.5).floor();
    gui.mouseMove(yx, yy);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(yx + 10.0, yy);
    d = frame(gui, ref app);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    assert(near(app.pos.x, 1.0) && near(app.pos.y, 7.0) && near(app.pos.z, 3.0), "only Y changed, by 10 x 0.5");
    print("position {app.pos}: {summary(d)}");

    // Count: whole numbers, a quarter a pixel
    let c = rect(app, "Count");
    gui.mouseMove(c.x + 30.0, c.y + 5.0);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(c.x + 50.0, c.y + 5.0);
    d = frame(gui, ref app);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    assert(app.count == 10, "20 pixels at 0.25: +5");

    // Lives: + steps by 1, Ctrl+ by 100, - back; typed into
    let l = rect(app, "Lives");
    let bw = f32(gui.lineHeight()) + 2.0 * gui.theme().padY;
    let inner = (gui.theme().spacingX * 0.5).floor();
    let labelW = (gui.measure("Lives")).ceil() + gui.theme().spacingX;
    let fieldRight = l.right() - labelW - 2.0 * (bw + inner);
    let minusX = fieldRight + inner + bw * 0.5;
    let plusX = fieldRight + 2.0 * inner + bw * 1.5;
    click(gui, plusX, l.y + 5.0);
    d = frame(gui, ref app);
    assert(app.lives == 4, "+ steps");
    gui.keyDown(window.Key.LeftControl);
    click(gui, plusX, l.y + 5.0);
    d = frame(gui, ref app);
    gui.keyUp(window.Key.LeftControl);
    assert(app.lives == 104, "Ctrl and + steps fast");
    click(gui, minusX, l.y + 5.0);
    d = frame(gui, ref app);
    assert(app.lives == 103, "- steps back");
    click(gui, l.x + 10.0, l.y + 5.0);
    d = frame(gui, ref app);
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.A);
    gui.keyUp(window.Key.LeftControl);
    gui.typeText("42");
    gui.key(window.Key.Enter);
    d = frame(gui, ref app);
    assert(app.lives == 42 && gui.focusId() == 0, "typed 42");
    // Gain: letters don't change it, a number does
    let g = rect(app, "Gain");
    click(gui, g.x + 10.0, g.y + 5.0);
    d = frame(gui, ref app);
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.A);
    gui.keyUp(window.Key.LeftControl);
    gui.typeText("abc");
    d = frame(gui, ref app);
    assert(near(app.gain, 0.5), "letters are not a number");
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.A);
    gui.keyUp(window.Key.LeftControl);
    gui.typeText("0.75");
    gui.key(window.Key.Enter);
    d = frame(gui, ref app);
    assert(near(app.gain, 0.75), "0.75 typed");
    print("last: lives {app.lives}, gain {ui.fmtFixed(app.gain, 2)}: {summary(d)}");
}
