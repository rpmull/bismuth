// std.ui's child regions (#615): one as tall as its content; one
// scrolled sideways by Shift+wheel and its bottom scrollbar; one leaving
// 40 pixels under it for a button, outlined and padded, scrolled by the
// wheel (and not the window around it); and at DPI scale 2. Behaviour is asserted; the frames' checksums are printed.
import std.ui;
import std.window;

struct App {
    Map<str, ui.Rect> at = Map<str, ui.Rect>();
    bool shown = false;
    vec2 listScroll = vec2(0.0, 0.0);
    vec2 wideScroll = vec2(0.0, 0.0);
}

fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(500, 400);
    if gui.beginWindow("Main", ui.Rect.new(10.0, 10.0, 460.0, 380.0)) {
        // one as tall as its content
        gui.beginChild("fit", 0.0, 0.0, ui.ChildOptions { autoHeight: true, border: true });
        for i in 0..3 { gui.label("fit {i}"); }
        ref app.at.set("fit 2", gui.itemRect());
        gui.endChild();
        ref app.at.set("fit", gui.itemRect());
        // wide content, scrolled sideways
        gui.beginChild("wide", 0.0, 120.0, ui.ChildOptions { horizontal: true, padding: true });
        gui.reserve(600.0, 24.0);
        ref app.at.set("wide item", gui.itemRect());
        gui.label("under it");
        gui.endChild();
        app.wideScroll = gui.childScroll("wide");
        ref app.at.set("wide", gui.itemRect());
        // a list down to 40 pixels from the bottom, a button under it
        app.shown = gui.beginChild("list", 0.0, -40.0, ui.ChildOptions { border: true });
        for i in 0..40 {
            gui.label("item {i}");
            ref app.at.set("item {i}", gui.itemRect());
        }
        gui.endChild();
        app.listScroll = gui.childScroll("list");
        ref app.at.set("list", gui.itemRect());
        gui.button("Clear");
        ref app.at.set("Clear", gui.itemRect());
        gui.endWindow();
    }
    gui.endFrame()
}

fn rect(view App app, str name) : ui.Rect { app.at.get(name) ?? panic("no rect for {name}") }

fn summary(view ui.DrawData d) : str { "{d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}" }

fn main() {
    let gui = ui.new();
    var app = App {};
    var d = frame(gui, ref app);
    d = frame(gui, ref app);
    print("first: {summary(d)}");
    let list = rect(app, "list");
    let clear = rect(app, "Clear");
    let win = gui.windowRect("Main") ?? panic("no window");
    print("list at {list}, Clear at {clear}, wide at {rect(app, "wide")}, fit at {rect(app, "fit")}");
    assert(app.shown, "the child shows");
    assert(clear.y == list.bottom() + gui.theme().spacingY, "the button goes under the child");
    assert(clear.bottom() <= win.bottom() - gui.theme().windowPad, "the child leaves room for it");
    assert(gui.windowScroll("Main") == 0.0, "the window doesn't scroll");
    let fit = rect(app, "fit");
    assert(fit.bottom() >= rect(app, "fit 2").bottom() && fit.bottom() <= rect(app, "fit 2").bottom() + 2.0 * gui.theme().windowPad + 2.0, "autoHeight fits the content");
    let i0 = rect(app, "item 0");
    assert(i0.y == list.y + gui.theme().windowPad, "padded inside the outline");

    // the wheel over the list scrolls it, not the window
    gui.mouseMove(list.x + 20.0, list.y + 40.0);
    gui.wheel(-1.0);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    let moved = i0.y - rect(app, "item 0").y;
    print("list scrolled by {moved}: {summary(d)}");
    assert(moved > 0.0 && app.listScroll.y == moved, "the list scrolled");
    assert(gui.windowScroll("Main") == 0.0, "the window didn't");

    // Shift+wheel over the wide child scrolls it sideways
    let wb = rect(app, "wide item");
    let wide = rect(app, "wide");
    gui.mouseMove(wide.x + 20.0, wide.y + 20.0);
    gui.keyDown(window.Key.LeftShift);
    gui.wheel(-1.0);
    d = frame(gui, ref app);
    gui.keyUp(window.Key.LeftShift);
    d = frame(gui, ref app);
    let sx = wb.x - rect(app, "wide item").x;
    print("wide scrolled by {sx}: {summary(d)}");
    assert(sx > 0.0 && app.wideScroll.x == sx, "the wide child scrolled sideways");
    // dragged right to the end by its bottom scrollbar
    let barY = wide.bottom() - 6.0;
    gui.mouseMove(wide.x + 10.0, barY);
    d = frame(gui, ref app);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(wide.right() + 100.0, barY);
    d = frame(gui, ref app);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    let end = rect(app, "wide item");
    print("wide at its end: item at {end}: {summary(d)}");
    assert(end.right() <= wide.right() && end.right() > wide.right() - 40.0, "scrolled to the end, the item's right edge shows");

    // at scale 2
    let big = ui.new(scale: 2.0);
    var app2 = App {};
    d = frame(big, ref app2);
    d = frame(big, ref app2);
    print("scale 2: list at {rect(app2, "list")}: {summary(d)}");
    assert(rect(app2, "item 0").y == rect(app2, "list").y + big.theme().windowPad, "padding scales");
}
