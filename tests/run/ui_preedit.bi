// std.ui's text fields and an input method: Preedit events show at the
// caret without changing the value, keys pressed while composing are the
// input method's, the commit (a Text event) goes in at the caret, and the
// context reports when text input is wanted and where the caret is.
import std.ui;
import std.window;

fn frame(ui.Ui gui, ref str name) : ui.Rect {
    gui.beginFrame(300, 200);
    gui.textField("Name", ref name);
    let r = gui.itemRect();
    gui.endFrame();
    r
}

fn main() {
    let gui = ui.new();
    var name = "ab";
    let f = frame(gui, ref name);
    print("before: wants text input {gui.wantsTextInput()}");
    gui.mouseMove(f.x + 150.0, f.y + 5.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    frame(gui, ref name);
    let r0 = gui.textInputRect();
    print("editing: wants text input {gui.wantsTextInput()}, caret rect height {r0.h > 0.0}");
    gui.key(window.Key.Left);
    frame(gui, ref name);
    let rl = gui.textInputRect();
    // composing between "a" and "b": the value stays, the caret moves on
    gui.feed(window.Event.Preedit("にほ", 6));
    gui.key(window.Key.Backspace);          // the input method's
    frame(gui, ref name);
    let r1 = gui.textInputRect();
    print("composing: value {name:?}, preedit {gui.preedit():?}, caret {gui.caret()}, the caret drawn after it {r1.x > rl.x}");
    gui.feed(window.Event.Preedit("日本", 3));
    frame(gui, ref name);
    print("converted: value {name:?}, preedit {gui.preedit():?}");
    // the commit ends the composition
    gui.feed(window.Event.Preedit("", 0));
    gui.feed(window.Event.Text("日本"));
    gui.key(window.Key.Backspace);
    frame(gui, ref name);
    print("committed, then Backspace: value {name:?}, preedit {gui.preedit():?}, caret {gui.caret()}");
    gui.key(window.Key.Enter);
    frame(gui, ref name);
    print("after Enter: wants text input {gui.wantsTextInput()}");
}
