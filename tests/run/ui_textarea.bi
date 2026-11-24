// std.ui text areas and focus from the program (#566): typing lines with
// Enter and Tab, Up and Down keeping the column, Home and End per line,
// ctrl+End, a selection across lines cut and pasted, a paste with CRLF
// lines, scrolling to the caret, the mouse placing the caret on a line,
// Escape keeping the text; setKeyboardFocusHere and focusItem giving a
// field the keyboard with its text selected, and a request lapsing.
import std.ui;
import std.window;
import std.gfx.image;

fn frame(ui.Ui gui, ref str code, ref str name) : (ui.Rect, ui.Rect) {
    gui.beginFrame(400, 300);
    gui.textField("Name", ref name);
    let nf = gui.itemRect();
    gui.textArea("Code", ref code, 100.0, true);
    let a = gui.itemRect();
    gui.endFrame();
    (nf, a)
}

fn keys(ui.Ui gui, List<window.Key> ks) { for k in ks { gui.key(k); } }

fn main() {
    let gui = ui.new();
    var code = "";
    var name = "file.txt";
    let (nf, a) = frame(gui, ref code, ref name);
    // click into the area
    gui.mouseMove(a.x + 60.0, a.y + 10.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    frame(gui, ref code, ref name);
    print("editing the area: {gui.focusId() == gui.id("Code")}");
    gui.typeText("fn main() \{");
    gui.key(window.Key.Enter);
    gui.key(window.Key.Tab);
    gui.typeText("print(1);");
    gui.key(window.Key.Enter);
    gui.typeText("\}");
    frame(gui, ref code, ref name);
    print("typed: {code:?}");
    // Up from the end of "}" (column 1) lands at column 1 of the line above
    // (its tab spans to the stop); Up again keeps the column
    keys(gui, [window.Key.Up]);
    frame(gui, ref code, ref name);
    print("up: caret {gui.caret()}");
    keys(gui, [window.Key.Up]);
    frame(gui, ref code, ref name);
    print("up again: caret {gui.caret()}");
    keys(gui, [window.Key.End]);
    frame(gui, ref code, ref name);
    print("end of line 1: caret {gui.caret()}");
    keys(gui, [window.Key.Home]);
    frame(gui, ref code, ref name);
    print("home: caret {gui.caret()}");
    // select from line 1's start to the middle of line 2, cut, paste at the end
    gui.keyDown(window.Key.LeftShift);
    keys(gui, [window.Key.Down, window.Key.Right]);
    gui.keyUp(window.Key.LeftShift);
    frame(gui, ref code, ref name);
    print("selected across lines: {gui.caret()}");
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.X);
    gui.key(window.Key.End);
    gui.key(window.Key.V);
    gui.keyUp(window.Key.LeftControl);
    frame(gui, ref code, ref name);
    print("cut and pasted at the end: {code:?}");
    gui.setClipboard("a\r\nb\rc");
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.V);
    gui.keyUp(window.Key.LeftControl);
    frame(gui, ref code, ref name);
    print("a CRLF paste: {code:?}");
    // many lines: the area scrolls to keep the caret in view
    for i in 0..20 {
        gui.key(window.Key.Enter);
        gui.typeText("line {i}");
    }
    frame(gui, ref code, ref name);
    let r = gui.textInputRect();
    print("20 lines later the caret is inside the area: {r.y >= a.y && r.bottom() <= a.bottom()}");
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.Home);
    gui.keyUp(window.Key.LeftControl);
    frame(gui, ref code, ref name);
    let r2 = gui.textInputRect();
    print("ctrl+Home: caret {gui.caret()}, at the top: {r2.y < a.y + 10.0}");
    // a click on the second line puts the caret there
    gui.mouseMove(a.x + 200.0, r2.y + r2.h * 1.5);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    frame(gui, ref code, ref name);
    print("clicked past the end of line 2: caret {gui.caret()}, line 2 is {code.lines()[1]:?}");
    gui.key(window.Key.Escape);
    frame(gui, ref code, ref name);
    print("Escape: editing {gui.wantsTextInput()}, lines kept {code.lines().len()}");

    // focus from the program: the next field, with everything selected
    gui.setKeyboardFocusHere();
    frame(gui, ref code, ref name);
    print("setKeyboardFocusHere: the Name field {gui.focusId() == gui.id("Name")}, selection {gui.caret()}");
    gui.typeText("new.txt");
    frame(gui, ref code, ref name);
    print("typed over the selection: {name:?}");
    gui.key(window.Key.Enter);
    gui.focusItem(gui.id("Code"));
    frame(gui, ref code, ref name);
    print("focusItem on the area: {gui.focusId() == gui.id("Code")}, all selected {gui.caret().1 == 0 && gui.caret().0 == code.len()}");
    gui.key(window.Key.Escape);
    frame(gui, ref code, ref name);
    // a request with no field to take it lapses
    gui.focusItem(12345);
    frame(gui, ref code, ref name);
    frame(gui, ref code, ref name);
    gui.setKeyboardFocusHere();
    gui.beginFrame(400, 300);
    gui.endFrame();
    gui.beginFrame(400, 300);
    gui.endFrame();
    frame(gui, ref code, ref name);
    print("lapsed requests: editing {gui.wantsTextInput()}");

    // drawn: line numbers, a tab, a selection over two lines, the caret
    var small = "one\n\ttwo\nthree";
    gui.focusItem(gui.id("Code"));
    frame(gui, ref small, ref name);
    gui.keyDown(window.Key.LeftShift);
    gui.key(window.Key.Up);
    gui.keyUp(window.Key.LeftShift);
    gui.beginFrame(400, 300);
    gui.textField("Name", ref name);
    gui.textArea("Code", ref small, 100.0, true);
    let d = gui.endFrame();
    var img = image.Image.new(400, 300);
    gui.render(d, ref img);
    print("drawn: {d.triangleCount()} triangles, pixels {ui.imageChecksum(img):x}");
}
