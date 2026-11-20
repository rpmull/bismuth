// std.ui's widgets driven by synthetic input across frames: clicking a
// button, toggling a checkbox, dragging sliders past their ends, typing
// and editing in text fields (caret, selection, Escape, Tab), opening a
// header and a tree node, and the hot, active and focused ids on the way.
import std.ui;
import std.window;

struct App {
    int saves = 0;
    bool wire = false;
    int count = 10;
    f32 speed = 1.0;
    str name = "ryan";
    str city = "Lyon";
    bool advanced = false;
    bool node = false;
    int changes = 0;
    List<ui.Rect> at;
    u32 saveId = 0;
    u32 countId = 0;
    u32 nameId = 0;
}

fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(400, 400);
    ref app.at.clear();
    if gui.beginWindow("Demo", ui.Rect.new(10.0, 10.0, 300.0, 380.0)) {
        app.saveId = gui.id("Save");
        app.countId = gui.id("Count");
        app.nameId = gui.id("Name");
        if gui.button("Save") { app.saves += 1; }
        ref app.at.push(gui.itemRect());
        if gui.checkbox("Wireframe", ref app.wire) { app.changes += 1; }
        ref app.at.push(gui.itemRect());
        if gui.sliderInt("Count", ref app.count, 0, 20) { app.changes += 1; }
        ref app.at.push(gui.itemRect());
        if gui.sliderFloat("Speed", ref app.speed, 0.0, 2.0) { app.changes += 1; }
        ref app.at.push(gui.itemRect());
        if gui.textField("Name", ref app.name) { app.changes += 1; }
        ref app.at.push(gui.itemRect());
        if gui.textField("City", ref app.city) { app.changes += 1; }
        ref app.at.push(gui.itemRect());
        app.advanced = gui.collapsingHeader("Advanced");
        ref app.at.push(gui.itemRect());
        if app.advanced {
            app.node = gui.treeNode("Details");
            ref app.at.push(gui.itemRect());
            if app.node {
                gui.label("inside the node");
                ref app.at.push(gui.itemRect());
                gui.treePop();
            }
            gui.label("after the node");
            ref app.at.push(gui.itemRect());
        }
        gui.endWindow();
    }
    gui.endFrame()
}

fn center(ui.Rect r) : (f32, f32) { ((r.x + r.w * 0.5).floor(), (r.y + r.h * 0.5).floor()) }

fn show(view App app, str what) {
    print("{what}: saves {app.saves} wire {app.wire} count {app.count} speed {ui.fmtFixed(app.speed, 2)} name \"{app.name}\" city \"{app.city}\" changes {app.changes}");
}

fn summary(view ui.DrawData d) : str { "{d.vertices.len()} vertices, {d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}" }

fn click(ui.Ui gui, ui.Rect r) {
    let (x, y) = center(r);
    gui.mouseMove(x, y);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn main() {
    let gui = ui.new();
    var app = App { at: List<ui.Rect>() };
    var d = frame(gui, ref app);
    print("frame 1: {summary(d)}");
    for r in app.at { print("  item {r}"); }

    // a button: hot under the mouse, active while held, clicked on release
    let (sx, sy) = center(app.at[0]);
    gui.mouseMove(sx, sy);
    d = frame(gui, ref app);
    print("over Save: hot {gui.hotId() == app.saveId}, active {gui.activeId() == app.saveId}");
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    print("held: hot {gui.hotId() == app.saveId}, active {gui.activeId() == app.saveId}, saves {app.saves}");
    print("  {summary(d)}");
    gui.mouseMove(sx + 200.0, sy);
    d = frame(gui, ref app);
    print("dragged off: hot {gui.hotId() == app.saveId}, active {gui.activeId() == app.saveId}");
    gui.mouseMove(sx, sy);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    show(app, "released over it");
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(sx + 200.0, sy);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    show(app, "released off it");

    // a click within one frame toggles the checkbox; so does its label
    click(gui, app.at[1]);
    d = frame(gui, ref app);
    show(app, "checkbox");
    let lbl = app.at[1];
    gui.mouseMove(lbl.right() - 4.0, lbl.y + 4.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    show(app, "checkbox label");

    // drag the int slider from its left end past its right end
    let s = app.at[2];
    gui.mouseMove(s.x + 2.0, s.y + 5.0);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    print("slider: active {gui.activeId() == app.countId}, count {app.count}");
    for k in 1..6 {
        gui.mouseMove(s.x + f32(k) * 50.0, s.y + 60.0);
        d = frame(gui, ref app);
        print("  drag to x {int(s.x) + k * 50}: count {app.count}");
    }
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    print("  released: active {gui.activeId()}, changes {app.changes}");
    // a click on the float slider
    let fs = app.at[3];
    gui.mouseMove(fs.x + 60.0, fs.y + 5.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    show(app, "speed slider clicked");

    // type into Name: click after the text, type, delete, retype
    let n = app.at[4];
    gui.mouseMove(n.x + 150.0, n.y + 5.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    let (c0, a0) = gui.caret();
    print("Name focused {gui.focusId() == app.nameId}, caret {c0} anchor {a0}");
    gui.typeText("abc");
    gui.key(window.Key.Backspace);
    gui.typeText("é");
    d = frame(gui, ref app);
    show(app, "typed");
    gui.key(window.Key.Left);
    gui.key(window.Key.Left);
    gui.typeText("X");
    gui.keyDown(window.Key.LeftShift);
    gui.key(window.Key.Home);
    gui.keyUp(window.Key.LeftShift);
    d = frame(gui, ref app);
    let (c1, a1) = gui.caret();
    show(app, "edited");
    print("  caret {c1} anchor {a1} (selected)");
    gui.typeText("Z");
    d = frame(gui, ref app);
    show(app, "typed over the selection");
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.A);
    gui.keyUp(window.Key.LeftControl);
    gui.key(window.Key.Delete);
    gui.typeText("new name");
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.Left);
    gui.key(window.Key.Backspace);
    gui.keyUp(window.Key.LeftControl);
    d = frame(gui, ref app);
    let (c2, a2) = gui.caret();
    show(app, "ctrl+A, Delete, typed, ctrl+Left, ctrl+Backspace");
    print("  caret {c2} anchor {a2}");
    gui.key(window.Key.Escape);
    d = frame(gui, ref app);
    show(app, "Escape restores");
    print("  focused {gui.focusId() != 0}");

    // drag-select with the mouse, then type over it
    gui.mouseMove(n.x + 8.0, n.y + 5.0);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(n.x + 25.0, n.y + 5.0);
    d = frame(gui, ref app);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    let (c3, a3) = gui.caret();
    print("drag-selected: caret {c3} anchor {a3}");
    gui.typeText("Br");
    d = frame(gui, ref app);
    show(app, "typed over it");

    // Tab to City, which comes selected; Enter ends the editing
    gui.typeText("!");
    gui.key(window.Key.Tab);
    gui.typeText("Paris");
    d = frame(gui, ref app);
    show(app, "Tab");
    gui.key(window.Key.Enter);
    d = frame(gui, ref app);
    print("after Enter: focused {gui.focusId() != 0}");
    // a click elsewhere ends editing too
    click(gui, app.at[5]);
    d = frame(gui, ref app);
    print("City clicked: focused {gui.focusId() != 0}");
    gui.mouseMove(380.0, 380.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    print("clicked outside: focused {gui.focusId() != 0}");

    // the header opens, then the tree node in it
    click(gui, app.at[6]);
    d = frame(gui, ref app);
    print("header open {app.advanced}, node open {app.node}, {app.at.len()} items");
    click(gui, app.at[7]);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    print("node open {app.node}, {app.at.len()} items");
    for r in app.at { print("  item {r}"); }
    click(gui, app.at[6]);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    print("header closed: {app.advanced}, {app.at.len()} items");
    print("last frame: {summary(d)}");
}
