// std.ui's popups and menus (#615): a window's menu bar with a submenu,
// opened by clicks, by hovering across the bar and down into a submenu,
// and by the keyboard (Down, Right, Enter, Escape); a check item, a
// disabled item; a context menu on a button closed by a click outside;
// a modal popup that blocks the window under it; a tooltip shown after
// the hover delay; the main menu bar. Behaviour is asserted; the frames'
// checksums are printed.
import std.ui;
import std.window;

struct App {
    int news = 0;
    str opened = "";
    bool grid = false;
    int undos = 0;
    int deletes = 0;
    int targets = 0;
    int oks = 0;
    bool fileOpen = false;
    bool editOpen = false;
    bool recentOpen = false;
    bool contextOpen = false;
    bool modalOpen = false;
    Map<str, ui.Rect> at = Map<str, ui.Rect>();
}

fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(480, 320);
    app.fileOpen = false;
    app.editOpen = false;
    app.recentOpen = false;
    app.contextOpen = false;
    app.modalOpen = false;
    if gui.beginWindow("Main", ui.Rect.new(10.0, 10.0, 300.0, 260.0), ui.WindowOptions { menuBar: true }) {
        if gui.beginMenuBar() {
            if gui.beginMenu("File") {
                app.fileOpen = true;
                if gui.menuItem("New", "Ctrl+N") { app.news += 1; }
                ref app.at.set("New", gui.itemRect());
                if gui.beginMenu("Recent") {
                    app.recentOpen = true;
                    if gui.menuItem("a.txt") { app.opened = "a.txt"; }
                    ref app.at.set("a.txt", gui.itemRect());
                    if gui.menuItem("b.txt") { app.opened = "b.txt"; }
                    ref app.at.set("b.txt", gui.itemRect());
                    gui.endMenu();
                }
                ref app.at.set("Recent", gui.itemRect());
                gui.menuItemToggle("Grid", "G", ref app.grid);
                ref app.at.set("Grid", gui.itemRect());
                gui.separator();
                if gui.menuItem("Quit", "Ctrl+Q", enabled: false) { panic("a disabled item was picked"); }
                ref app.at.set("Quit", gui.itemRect());
                gui.endMenu();
            }
            ref app.at.set("File", gui.itemRect());
            if gui.beginMenu("Edit") {
                app.editOpen = true;
                if gui.menuItem("Undo", "Ctrl+Z") { app.undos += 1; }
                gui.endMenu();
            }
            ref app.at.set("Edit", gui.itemRect());
            gui.endMenuBar();
        }
        if gui.button("Target") { app.targets += 1; }
        ref app.at.set("Target", gui.itemRect());
        gui.setItemTooltip("Click to hit the target");
        if gui.beginPopupContextItem() {
            app.contextOpen = true;
            if gui.menuItem("Delete") { app.deletes += 1; }
            ref app.at.set("Delete", gui.itemRect());
            gui.endPopup();
        }
        if gui.button("Ask") { gui.openPopup("Confirm"); }
        ref app.at.set("Ask", gui.itemRect());
        if gui.beginPopupModal("Confirm") {
            app.modalOpen = true;
            gui.label("Really?");
            if gui.button("OK") {
                app.oks += 1;
                gui.closeCurrentPopup();
            }
            ref app.at.set("OK", gui.itemRect());
            gui.endPopup();
        }
        gui.endWindow();
    }
    gui.endFrame()
}

fn center(ui.Rect r) : (f32, f32) { ((r.x + r.w * 0.5).floor(), (r.y + r.h * 0.5).floor()) }

fn rect(view App app, str name) : ui.Rect { app.at.get(name) ?? panic("no rect for {name}") }

fn moveTo(ui.Ui gui, view App app, str name) {
    let (x, y) = center(rect(app, name));
    gui.mouseMove(x, y);
}

fn click(ui.Ui gui, view App app, str name, window.MouseButton b = window.MouseButton.Left) {
    moveTo(gui, app, name);
    gui.mouseDown(b);
    gui.mouseUp(b);
}

fn summary(view ui.DrawData d) : str { "{d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}" }

fn hasRole(ui.Ui gui, window.AccessRole role) : bool {
    for n in gui.accessTree().nodes {
        if n.role == role { return true; }
    }
    false
}

fn main() {
    let gui = ui.new();
    var app = App {};
    var d = frame(gui, ref app);
    print("closed: {summary(d)}");
    print("File at {rect(app, "File")}, Edit at {rect(app, "Edit")}, Target at {rect(app, "Target")}");

    // a click on File opens it: laid out unseen the first frame, shown the next
    click(gui, app, "File");
    d = frame(gui, ref app);
    assert(app.fileOpen, "File opens on the click");
    d = frame(gui, ref app);
    assert(app.fileOpen, "File stays open");
    print("File open: {summary(d)}");
    print("  New at {rect(app, "New")}, Recent at {rect(app, "Recent")}, Quit at {rect(app, "Quit")}");
    assert(rect(app, "New").y > rect(app, "File").y, "the menu opens under the bar");

    // hovering Edit while File is open switches to Edit
    moveTo(gui, app, "Edit");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.editOpen && !app.fileOpen, "hovering Edit switches menus");
    // a click on the open menu's item closes it
    click(gui, app, "Edit");
    d = frame(gui, ref app);
    assert(!app.editOpen && !app.fileOpen, "a click on the open menu closes it");

    // File, then hover Recent: its submenu opens beside it; pick b.txt
    click(gui, app, "File");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    moveTo(gui, app, "Recent");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.recentOpen, "hovering Recent opens the submenu");
    print("Recent open: {summary(d)}");
    print("  a.txt at {rect(app, "a.txt")}, b.txt at {rect(app, "b.txt")}");
    assert(rect(app, "a.txt").x > rect(app, "Recent").x, "the submenu opens to the right");
    // the mouse goes straight right onto b.txt: picked, and every menu closes
    click(gui, app, "b.txt");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.opened == "b.txt", "b.txt was picked");
    assert(!app.fileOpen && !app.recentOpen, "picking closes the menus it is in");

    // the disabled item can't be picked, and hovering it keeps the menu open
    click(gui, app, "File");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    click(gui, app, "Quit");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.fileOpen, "a click on a disabled item leaves the menu open");
    // the toggle flips
    click(gui, app, "Grid");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.grid && !app.fileOpen, "Grid toggled on, menu closed");

    // the keyboard: Down to New, Down to Recent, Right opens it on a.txt, Enter picks it
    click(gui, app, "File");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    gui.mouseMove(470.0, 310.0);
    gui.key(window.Key.Down);
    d = frame(gui, ref app);
    gui.key(window.Key.Down);
    d = frame(gui, ref app);
    print("keyboard on Recent: {summary(d)}");
    gui.key(window.Key.Right);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.recentOpen, "Right opens the submenu");
    // Left closes the submenu only; Right again, then Enter on its first item
    gui.key(window.Key.Left);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.fileOpen && !app.recentOpen, "Left closes the submenu");
    gui.key(window.Key.Right);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    gui.key(window.Key.Enter);
    // read when the menu ends, pressed on the next frame, closed on the one after
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.opened == "a.txt" && !app.fileOpen, "Enter picks a.txt and closes the menus");
    // Escape closes an open menu
    click(gui, app, "File");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    gui.key(window.Key.Escape);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(!app.fileOpen, "Escape closes the menu");

    // a right-click on Target opens its context menu at the mouse
    click(gui, app, "Target", window.MouseButton.Right);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.contextOpen, "a right-click opens the context menu");
    print("context menu: {summary(d)}, Delete at {rect(app, "Delete")}");
    // a click outside closes it, and doesn't press what it lands on
    gui.mouseMove(400.0, 300.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(!app.contextOpen, "a click outside closes the context menu");
    click(gui, app, "Target", window.MouseButton.Right);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    click(gui, app, "Delete");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.deletes == 1 && !app.contextOpen, "Delete picked, menu closed");

    // the modal: in the middle, dims, blocks Target under it; Escape doesn't close it
    click(gui, app, "Ask");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.modalOpen, "Ask opens the modal");
    print("modal: {summary(d)}, OK at {rect(app, "OK")}, dialog node {hasRole(gui, window.AccessRole.Dialog)}");
    let before = app.targets;
    click(gui, app, "Target");
    d = frame(gui, ref app);
    gui.key(window.Key.Escape);
    d = frame(gui, ref app);
    assert(app.modalOpen && app.targets == before, "the modal stays and blocks Target");
    click(gui, app, "OK");
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.oks == 1 && !app.modalOpen, "OK closes the modal");

    // the tooltip shows once Target has been hovered, the mouse still, for the delay
    moveTo(gui, app, "Target");
    d = frame(gui, ref app);
    var shownAt = -1;
    for k in 0..20 {
        d = frame(gui, ref app);
        if shownAt < 0 && hasRole(gui, window.AccessRole.Tooltip) { shownAt = k; }
    }
    assert(shownAt > 3, "the tooltip waits for the hover delay");
    print("tooltip: {summary(d)}");
    gui.mouseMove(400.0, 300.0);
    d = frame(gui, ref app);
    assert(!hasRole(gui, window.AccessRole.Tooltip), "the tooltip goes with the mouse");

    // the main menu bar across the display; the background's items go under it
    let g2 = ui.new();
    var picked = false;
    var labelAt = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    var viewAt = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    for f in 0..4 {
        if f == 1 {
            g2.mouseMove(viewAt.x + 5.0, viewAt.y + 5.0);
            g2.mouseDown(window.MouseButton.Left);
            g2.mouseUp(window.MouseButton.Left);
        }
        g2.beginFrame(320, 200);
        if g2.beginMainMenuBar() {
            if g2.beginMenu("View") {
                if g2.menuItem("Reset") { picked = true; }
                g2.endMenu();
            }
            viewAt = g2.itemRect();
            g2.endMainMenuBar();
        }
        g2.label("under the bar");
        labelAt = g2.itemRect();
        d = g2.endFrame();
    }
    assert(labelAt.y >= viewAt.bottom(), "the background's items start under the main menu bar");
    print("main menu bar: View at {viewAt}, label at {labelAt}, {summary(d)}");
}
