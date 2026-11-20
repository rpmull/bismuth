// std.ui's layout and windows: lines, sameLine, columns, a table, a
// scrolling region, the background layer; windows dragged by the title,
// resized by the grip, collapsed, raised by a click, blocking the mouse
// from what is under them, scrolled by the wheel and the scrollbar; ids
// pushed in a loop; and the layout at DPI scale 2.
import std.ui;
import std.window;

struct Seen {
    List<str> names;
    List<ui.Rect> rects;
    int clicks = 0;
    int behind = 0;
    str last = "";
}

fn note(ui.Ui gui, ref Seen s, str name) {
    ref s.names.push(name);
    ref s.rects.push(gui.itemRect());
}

fn layout(ui.Ui gui, ref Seen s) : ui.DrawData {
    gui.beginFrame(640, 480);
    ref s.names.clear();
    ref s.rects.clear();
    // the background layer: items with no window
    if gui.button("Behind") { s.behind += 1; }
    note(gui, ref s, "Behind");
    if gui.beginWindow("Layout", ui.Rect.new(20.0, 20.0, 360.0, 300.0)) {
        gui.label("one");
        note(gui, ref s, "one");
        gui.sameLine();
        gui.button("two");
        note(gui, ref s, "two");
        gui.sameLine();
        gui.label("three");
        note(gui, ref s, "three");
        gui.separator();
        note(gui, ref s, "separator");
        gui.columns(3);
        for i in 0..5 {
            gui.pushId("{i}");
            if gui.button("Go") {
                s.clicks += 1;
                s.last = "Go {i}";
            }
            note(gui, ref s, "Go {i}");
            gui.popId();
        }
        gui.endColumns();
        gui.beginTable("scores", ["Name", "Score"]);
        note(gui, ref s, "header Score");
        for row in [("ryan", 70), ("alex", 0), ("sam", 100)] {
            gui.label(row.0);
            gui.label("{row.1}");
        }
        note(gui, ref s, "last cell");
        gui.endTable();
        gui.beginScroll("log", 60.0);
        for i in 0..12 {
            gui.label("log line {i}");
            if i == 0 || i == 11 { note(gui, ref s, "log line {i}"); }
        }
        gui.endScroll();
        note(gui, ref s, "log");
        gui.spacing();
        for i in 0..6 {
            gui.label("tail {i}");
        }
        note(gui, ref s, "tail 5");
        gui.endWindow();
    }
    if gui.beginWindow("Small", ui.Rect.new(300.0, 200.0, 200.0, 120.0)) {
        gui.label("on top");
        note(gui, ref s, "on top");
        gui.endWindow();
    }
    gui.endFrame()
}

fn find(view Seen s, str name) : ui.Rect {
    for i in 0..s.names.len() {
        if s.names[i] == name { return s.rects[i]; }
    }
    panic("no item {name}")
}

fn show(view Seen s) {
    for i in 0..s.names.len() { print("  {s.names[i]}: {s.rects[i]}"); }
}

fn click(ui.Ui gui, f32 x, f32 y) {
    gui.mouseMove(x, y);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn drag(ui.Ui gui, ref Seen s, f32 x0, f32 y0, f32 x1, f32 y1) {
    gui.mouseMove(x0, y0);
    gui.mouseDown(window.MouseButton.Left);
    layout(gui, ref s);
    gui.mouseMove(x1, y1);
    layout(gui, ref s);
    gui.mouseUp(window.MouseButton.Left);
    layout(gui, ref s);
}

fn windows(ui.Ui gui) : str {
    "Layout {gui.windowRect("Layout") ?? ui.Rect.new(0.0, 0.0, 0.0, 0.0)} scroll {gui.windowScroll("Layout")}, Small {gui.windowRect("Small") ?? ui.Rect.new(0.0, 0.0, 0.0, 0.0)}"
}

fn main() {
    let gui = ui.new();
    var s = Seen { names: List<str>(), rects: List<ui.Rect>() };
    var d = layout(gui, ref s);
    d = layout(gui, ref s);
    print("frame: {d.vertices.len()} vertices, {d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}");
    for c in d.cmds { print("  clip {c.clip}: {c.indexCount} indices from {c.indexOffset}"); }
    show(s);

    // buttons made in a loop, told apart by pushId
    let go3 = find(s, "Go 3");
    click(gui, go3.x + 4.0, go3.y + 4.0);
    layout(gui, ref s);
    print("clicked {s.last}, {s.clicks} clicks");

    // the small window covers part of the big one: clicks there go to it
    let behind = find(s, "Behind");
    click(gui, behind.x + 4.0, behind.y + 4.0);
    layout(gui, ref s);
    print("background button: {s.behind}");
    // a click where Small covers Layout goes to Small
    let tail = find(s, "tail 5");
    print("tail 5 at {tail}, under Small: {ui.Rect.new(300.0, 200.0, 200.0, 120.0).overlaps(tail)}");

    // the wheel scrolls the window under the mouse (here over its
    // scrollbar, so that the scrolling region never comes under it)
    gui.mouseMove(372.0, 140.0);
    gui.wheel(-1.0);
    layout(gui, ref s);
    print("wheel down: {windows(gui)}");
    gui.wheel(-5.0);
    layout(gui, ref s);
    print("wheel down 5: {windows(gui)}");
    gui.wheel(2.0);
    layout(gui, ref s);
    print("wheel up 2: {windows(gui)}");
    // the scrolling region takes the wheel when it is under the mouse (a
    // frame first, as scrolling moves things on the frame after)
    layout(gui, ref s);
    let log = find(s, "log");
    gui.mouseMove(log.x + 20.0, log.y + 20.0);
    gui.wheel(-1.0);
    layout(gui, ref s);
    layout(gui, ref s);
    print("log scrolled: first line at {find(s, "log line 0")}, window scroll {gui.windowScroll("Layout")}");
    // the window's scrollbar, dragged to the top
    let lw = gui.windowRect("Layout") ?? ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    drag(gui, ref s, lw.right() - 6.0, lw.y + 200.0, lw.right() - 6.0, lw.y - 100.0);
    print("scrollbar dragged up: {windows(gui)}");

    // drag Layout by its title: it comes to the front
    drag(gui, ref s, 120.0, 30.0, 170.0, 60.0);
    print("title dragged: {windows(gui)}");
    d = layout(gui, ref s);
    print("  drawn last: {d.cmds[d.cmds.len() - 2].clip}");
    // Layout now covers Small's arrow: a click there goes to Layout
    let sm = gui.windowRect("Small") ?? ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    click(gui, sm.x + 8.0, sm.y + 8.0);
    d = layout(gui, ref s);
    print("Small's arrow under Layout: {s.names.contains("on top") ? "contents shown" : "contents hidden"}");
    // a click on the part of Small that shows raises it; then the arrow collapses it
    click(gui, sm.right() - 8.0, sm.bottom() - 30.0);
    d = layout(gui, ref s);
    click(gui, sm.x + 8.0, sm.y + 8.0);
    d = layout(gui, ref s);
    print("Small raised and collapsed: {s.names.contains("on top") ? "contents shown" : "contents hidden"}, {d.cmds.len()} commands");
    click(gui, sm.x + 8.0, sm.y + 8.0);
    layout(gui, ref s);
    print("Small open again: {s.names.contains("on top") ? "contents shown" : "contents hidden"}");

    // resize it by the grip at its bottom-right corner
    let r = gui.windowRect("Layout") ?? ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    drag(gui, ref s, r.right() - 3.0, r.bottom() - 3.0, r.right() - 103.0, r.bottom() + 47.0);
    print("resized: {windows(gui)}");
    drag(gui, ref s, r.right() - 103.0, r.bottom() + 47.0, 0.0, 0.0);
    print("resized to the minimum: {windows(gui)}");
    // twice the pixels per inch: everything scales, the text is baked again
    let big = ui.new(scale: 2.0);
    var s2 = Seen { names: List<str>(), rects: List<ui.Rect>() };
    d = layout(big, ref s2);
    print("scale 2: line height {big.lineHeight()} (1: {gui.lineHeight()}), font {int(big.theme().fontSize)} px, atlas {big.atlas().width}x{big.atlas().height}");
    for name in ["one", "two", "three", "Go 4", "header Score"] { print("  {name}: {find(s2, name)}"); }
    gui.setScale(1.5);
    d = layout(gui, ref s);
    print("scale 1.5: line height {gui.lineHeight()}, two at {find(s, "two")}, atlas version {d.atlasVersion}");
}
