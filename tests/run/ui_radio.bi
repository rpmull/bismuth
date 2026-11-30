// std.ui radio buttons: radioButton reports a click and draws the active
// choice filled; radioInt moves an int to the clicked choice. Also
// tabItem's select, which picks a tab as a click does.
import std.ui;
import std.window;

fn frame(ui.Ui gui, ref int mode, ref List<ui.Rect> at) {
    gui.beginFrame(300, 120);
    ref at.clear();
    gui.radioInt("Setup", ref mode, 0);
    ref at.push(gui.itemRect());
    gui.sameLine();
    gui.radioInt("Select", ref mode, 1);
    ref at.push(gui.itemRect());
    gui.sameLine();
    if gui.radioButton("Paint", mode == 2) { mode = 2; }
    ref at.push(gui.itemRect());
    gui.endFrame();
}

fn click(ui.Ui gui, ui.Rect r) {
    gui.mouseMove(r.x + 4.0, r.y + 4.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn main() {
    let gui = ui.new();
    var mode = 1;
    var List<ui.Rect> at = List<ui.Rect>();
    frame(gui, ref mode, ref at);
    print("start: mode {mode}, three in a row {at[0].y == at[1].y && at[1].y == at[2].y}");
    click(gui, at[2]);
    frame(gui, ref mode, ref at);
    print("clicked Paint: mode {mode}");
    click(gui, at[0]);
    frame(gui, ref mode, ref at);
    print("clicked Setup: mode {mode}");
    click(gui, at[0]);
    frame(gui, ref mode, ref at);
    print("clicked Setup again: mode {mode}");
    // tabItem(select: true) shows that tab from the next frame
    var List<str> shownTabs = List<str>();
    for k in 0..3 {
        gui.beginFrame(300, 120);
        gui.beginTabBar("tabs");
        if gui.tabItem("TileSet") { ref shownTabs.push("TileSet"); }
        if gui.tabItem("TileMap", k == 0) { ref shownTabs.push("TileMap"); }
        gui.endTabBar();
        gui.endFrame();
    }
    print("tabs shown: {shownTabs}");
}
