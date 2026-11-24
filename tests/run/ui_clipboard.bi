// std.ui's text fields cut, copy and paste with Ctrl (or Super, Command
// on macOS) + X, C, V; with no window bound, through the context's own
// clipboard. Pasted line breaks and tabs become spaces.
import std.ui;
import std.window;

fn frame(ui.Ui gui, ref str a, ref str b) : ui.Rect {
    gui.beginFrame(300, 200);
    gui.textField("A", ref a);
    let r = gui.itemRect();
    gui.textField("B", ref b);
    gui.endFrame();
    r
}

fn chord(ui.Ui gui, window.Key mod, window.Key k) {
    gui.keyDown(mod);
    gui.key(k);
    gui.keyUp(mod);
}

fn main() {
    let gui = ui.new();
    var a = "hello world";
    var b = "";
    let r = frame(gui, ref a, ref b);
    // click into A, select "world" (shift+End from after "hello ")
    gui.mouseMove(r.x + 4.0, r.y + 5.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    frame(gui, ref a, ref b);
    gui.key(window.Key.Home);
    for i in 0..6 { gui.key(window.Key.Right); }
    gui.keyDown(window.Key.LeftShift);
    gui.key(window.Key.End);
    gui.keyUp(window.Key.LeftShift);
    chord(gui, window.Key.LeftControl, window.Key.C);
    frame(gui, ref a, ref b);
    print("copied: {gui.clipboard():?}, a {a:?}");
    chord(gui, window.Key.LeftControl, window.Key.X);
    frame(gui, ref a, ref b);
    print("cut: {gui.clipboard():?}, a {a:?}");
    // Tab to B, paste twice with Ctrl then Super
    gui.key(window.Key.Tab);
    frame(gui, ref a, ref b);
    chord(gui, window.Key.LeftControl, window.Key.V);
    chord(gui, window.Key.LeftSuper, window.Key.V);
    frame(gui, ref a, ref b);
    print("pasted: b {b:?}");
    gui.setClipboard("two\r\nlines\tand tab");
    chord(gui, window.Key.RightControl, window.Key.V);
    frame(gui, ref a, ref b);
    print("pasted lines: b {b:?}");
    // without a selection, copy keeps the clipboard as it was
    chord(gui, window.Key.LeftControl, window.Key.C);
    frame(gui, ref a, ref b);
    print("copy with nothing selected: {gui.clipboard():?}");
}
