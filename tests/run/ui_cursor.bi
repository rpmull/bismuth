// std.ui's cursor(): the pointer shape the last frame asked for, IBeam over
// a text field (and while selecting in it), a resize arrow over a window's
// grip, what setCursor asked for over an item of your own, else Arrow.
import std.ui;
import std.window;

fn frame(ui.Ui gui, ref str text, bool custom) : ui.Rect {
    gui.beginFrame(400, 300);
    var r = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    if gui.beginWindow("W", ui.Rect.new(10.0, 10.0, 300.0, 200.0)) {
        gui.textField("Name", ref text);
        r = gui.itemRect();
        let box = gui.reserve(100.0, 20.0);
        if custom && gui.interact("link", box).hovered { gui.setCursor(window.Cursor.Hand); }
        gui.endWindow();
    }
    gui.endFrame();
    r
}

fn main() {
    let gui = ui.new();
    var text = "hello";
    let f = frame(gui, ref text, false);
    print("nothing under the mouse: {gui.cursor()}");
    gui.mouseMove(f.x + 5.0, f.y + 5.0);
    frame(gui, ref text, false);
    print("over the text field: {gui.cursor()}");
    gui.mouseDown(window.MouseButton.Left);
    frame(gui, ref text, false);
    gui.mouseMove(f.x + 5.0, f.y + 80.0);
    frame(gui, ref text, false);
    print("selecting, dragged off the field: {gui.cursor()}");
    gui.mouseUp(window.MouseButton.Left);
    frame(gui, ref text, false);
    print("released there: {gui.cursor()}");
    gui.mouseMove(307.0, 207.0);
    frame(gui, ref text, false);
    print("over the window's grip: {gui.cursor()}");
    gui.mouseMove(f.x + 5.0, f.bottom() + 10.0);
    frame(gui, ref text, true);
    print("over an item that asks for one: {gui.cursor()}");
}
