// std.ui's combo boxes and selectables (#615): a combo opened by a click,
// its popup under the field and as wide, a pick closing it; the keyboard
// moving from the selected row and picking with Enter; a click on the
// open field closing it; a long list scrolling past eight rows;
// selectables with Ctrl and Shift multi-selection and the keyboard's
// multiSelectKeys; a selectable spanning a table's columns. Behaviour is
// asserted; the frames' checksums are printed.
import std.ui;
import std.window;

struct App {
    int shading = 1;
    int fruit = 0;
    int changes = 0;
    ui.Selection sel = ui.Selection {};
    int selChanges = 0;
    int rowClicks = 0;
    int doubles = 0;
    Map<str, ui.Rect> at = Map<str, ui.Rect>();
    bool comboOpen = false;
}

fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(480, 360);
    app.comboOpen = false;
    if gui.beginWindow("Main", ui.Rect.new(10.0, 10.0, 320.0, 340.0)) {
        let List<str> modes = ["Lit", "Unlit", "Wireframe"];
        if gui.beginCombo("Shading", modes[app.shading]) {
            app.comboOpen = true;
            for i, m in modes {
                if gui.selectable(m, i == app.shading) {
                    app.shading = i;
                    app.changes += 1;
                }
                ref app.at.set(m, gui.itemRect());
            }
            gui.endCombo();
        }
        ref app.at.set("Shading", gui.itemRect());
        var List<str> fruits = List<str>();
        for k in 0..20 { ref fruits.push("fruit {k}"); }
        if gui.combo("Fruit", ref app.fruit, fruits) { app.changes += 1; }
        ref app.at.set("Fruit", gui.itemRect());
        for i in 0..6 {
            if gui.selectableMulti("Entity {i}", i, ref app.sel) { app.selChanges += 1; }
            ref app.at.set("Entity {i}", gui.itemRect());
        }
        gui.multiSelectKeys(ref app.sel, 6);
        gui.columns(3);
        for r in 0..2 {
            if gui.selectable("Row {r}", false, ui.SelectableOptions { spanColumns: true, allowDoubleClick: true }) {
                app.rowClicks += 1;
                if gui.isMouseDoubleClicked() { app.doubles += 1; }
            }
            ref app.at.set("Row {r}", gui.itemRect());
            gui.label("b{r}");
            gui.label("c{r}");
        }
        gui.endColumns();
        gui.endWindow();
    }
    gui.endFrame()
}

fn rect(view App app, str name) : ui.Rect { app.at.get(name) ?? panic("no rect for {name}") }

fn click(ui.Ui gui, ui.Rect r, f32 dx = -1.0) {
    let x = dx < 0.0 ? (r.x + r.w * 0.5).floor() : r.x + dx;
    gui.mouseMove(x, (r.y + r.h * 0.5).floor());
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn summary(view ui.DrawData d) : str { "{d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}" }

fn main() {
    let gui = ui.new();
    var app = App {};
    var d = frame(gui, ref app);
    print("closed: {summary(d)}");
    print("Shading at {rect(app, "Shading")}, Fruit at {rect(app, "Fruit")}, Entity 0 at {rect(app, "Entity 0")}, Row 0 at {rect(app, "Row 0")}");

    click(gui, rect(app, "Shading"));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.comboOpen, "a click opens the combo");
    print("combo open: {summary(d)}; Lit at {rect(app, "Lit")}, Wireframe at {rect(app, "Wireframe")}");
    assert(rect(app, "Lit").y >= rect(app, "Shading").bottom(), "the popup opens under the field");
    click(gui, rect(app, "Wireframe"));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.shading == 2 && app.changes == 1 && !app.comboOpen, "Wireframe picked, popup closed");

    // the keyboard starts on the selected row: Up goes to Unlit, Enter picks it
    click(gui, rect(app, "Shading"));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    gui.mouseMove(470.0, 350.0);
    gui.key(window.Key.Up);
    d = frame(gui, ref app);
    gui.key(window.Key.Enter);
    // read when the popup ends, pressed on the next frame, closed on the one after
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.shading == 1 && !app.comboOpen, "Up and Enter pick Unlit");

    // a click on the open combo's field closes it
    click(gui, rect(app, "Shading"));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    click(gui, rect(app, "Shading"));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(!app.comboOpen, "a second click closes the combo");

    // the long list: eight rows show, the wheel scrolls to the rest
    click(gui, rect(app, "Fruit"));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    print("fruit list: {summary(d)}");
    let f = rect(app, "Fruit");
    gui.mouseMove(f.x + 20.0, f.bottom() + 40.0);
    gui.wheel(-3.0);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    print("fruit list scrolled: {summary(d)}");
    gui.key(window.Key.Escape);
    d = frame(gui, ref app);
    d = frame(gui, ref app);

    // multi-selection: click 1, ctrl+click 3, shift+click 5 (adds 3..5 to 1? no: replaces with 3..5)
    click(gui, rect(app, "Entity 1"));
    d = frame(gui, ref app);
    assert("{app.sel.list()}" == "[1]", "a click selects one");
    gui.keyDown(window.Key.LeftControl);
    click(gui, rect(app, "Entity 3"));
    d = frame(gui, ref app);
    gui.keyUp(window.Key.LeftControl);
    assert("{app.sel.list()}" == "[1, 3]", "ctrl+click adds");
    gui.keyDown(window.Key.LeftShift);
    click(gui, rect(app, "Entity 5"));
    d = frame(gui, ref app);
    gui.keyUp(window.Key.LeftShift);
    assert("{app.sel.list()}" == "[3, 4, 5]", "shift+click selects from the anchor");
    gui.keyDown(window.Key.LeftControl);
    click(gui, rect(app, "Entity 4"));
    d = frame(gui, ref app);
    gui.keyUp(window.Key.LeftControl);
    assert("{app.sel.list()}" == "[3, 5]", "ctrl+click toggles off");
    print("selection {app.sel.list()}: {summary(d)}");
    // the keyboard with the mouse over the window: Down from 4 with shift, ctrl+A, Escape
    gui.mouseMove(300.0, 300.0);
    gui.keyDown(window.Key.LeftShift);
    gui.key(window.Key.Down);
    gui.keyUp(window.Key.LeftShift);
    d = frame(gui, ref app);
    assert("{app.sel.list()}" == "[4, 5]", "shift+Down selects from the anchor to the next");
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.A);
    gui.keyUp(window.Key.LeftControl);
    d = frame(gui, ref app);
    assert(app.sel.count() == 6, "ctrl+A selects all");
    gui.key(window.Key.Escape);
    d = frame(gui, ref app);
    assert(app.sel.count() == 0, "Escape clears");

    // a row spanning the columns: clicked at its third cell; a double click
    let row = rect(app, "Row 1");
    click(gui, row, 200.0);
    d = frame(gui, ref app);
    assert(app.rowClicks == 1, "the spanning row is clicked in another column");
    click(gui, row, 200.0);
    d = frame(gui, ref app);
    print("rows: clicks {app.rowClicks}, double {app.doubles}: {summary(d)}");
    assert(app.doubles == 1, "the second click is a double click");
}
