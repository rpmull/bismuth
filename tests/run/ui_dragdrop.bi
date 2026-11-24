// std.ui's drag and drop (#615): a selectable dragged only past the
// threshold, its preview at the mouse, a button taking its text payload
// (outlined while it is over it) and a target of another type refusing
// it; a label (no id) dragged carrying a value; nested targets, the
// smaller taking the drop; a drop on nothing. Behaviour is asserted; the
// frames' checksums are printed.
import std.ui;
import std.window;

struct EntityRef {
    int id;
    str name;
}

struct App {
    str slot = "";
    int numbers = 0;
    EntityRef? dropped = null;
    int rowDrops = 0;
    int panelDrops = 0;
    bool previewing = false;
    bool sourceSeen = false;
    Map<str, ui.Rect> at = Map<str, ui.Rect>();
}

fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(480, 360);
    app.previewing = false;
    app.sourceSeen = false;
    if gui.beginWindow("Main", ui.Rect.new(10.0, 10.0, 400.0, 340.0)) {
        for i in 0..3 {
            gui.selectable("asset {i}");
            ref app.at.set("asset {i}", gui.itemRect());
            if gui.beginDragDropSource() {
                app.sourceSeen = true;
                gui.setDragDropPayloadText("asset", "path/{i}");
                gui.label("dragging asset {i}");
                gui.endDragDropSource();
            }
        }
        gui.label("entity 7");
        ref app.at.set("entity", gui.itemRect());
        if gui.beginDragDropSource(noPreview: true) {
            gui.setDragDropPayloadValue("entity", EntityRef { id: 7, name: "lamp" });
            gui.endDragDropSource();
        }
        gui.button("Slot");
        ref app.at.set("Slot", gui.itemRect());
        if gui.beginDragDropTarget() {
            let p = gui.acceptDragDropPayload("asset", beforeDelivery: true);
            if p != null && p.preview { app.previewing = true; }
            if p != null && p.delivery { app.slot = p.text(); }
            let e = gui.acceptDragDropPayload("entity");
            if e != null { app.dropped = e.value<EntityRef>(); }
            gui.endDragDropTarget();
        }
        gui.button("Numbers");
        ref app.at.set("Numbers", gui.itemRect());
        if gui.beginDragDropTarget() {
            if gui.acceptDragDropPayload("int") != null { app.numbers += 1; }
            gui.endDragDropTarget();
        }
        // a panel taking drops anywhere, with a row in it that takes them too
        let panel = gui.reserve(0.0, 80.0);
        ref app.at.set("panel", panel);
        gui.fillRect(panel, ui.hex(0x202830));
        let row = ui.Rect.new(panel.x + 10.0, panel.y + 10.0, 120.0, 24.0);
        ref app.at.set("row", row);
        if gui.beginDragDropTargetRect("row", row) {
            if gui.acceptDragDropPayload("asset") != null { app.rowDrops += 1; }
            gui.endDragDropTarget();
        }
        if gui.beginDragDropTargetRect("panel", panel) {
            if gui.acceptDragDropPayload("asset") != null { app.panelDrops += 1; }
            gui.endDragDropTarget();
        }
        gui.endWindow();
    }
    gui.endFrame()
}

fn rect(view App app, str name) : ui.Rect { app.at.get(name) ?? panic("no rect for {name}") }

fn centre(ui.Rect r) : vec2 { vec2((r.x + r.w * 0.5).floor(), (r.y + r.h * 0.5).floor()) }

fn summary(view ui.DrawData d) : str { "{d.triangleCount()} triangles, {d.cmds.len()} commands, {d.checksum():x}" }

// drag presses at from, moves in steps to to (a frame each) and releases there.
fn drag(ui.Ui gui, ref App app, vec2 from, vec2 to) : ui.DrawData {
    gui.mouseMove(from.x, from.y);
    var d = frame(gui, ref app);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    for k in 1..=4 {
        let p = from + (to - from) * (f32(k) / 4.0);
        gui.mouseMove(p.x.floor(), p.y.floor());
        d = frame(gui, ref app);
    }
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    d
}

fn main() {
    let gui = ui.new();
    var app = App {};
    var d = frame(gui, ref app);
    print("first: {summary(d)}");

    // under the threshold, no drag
    let a1 = centre(rect(app, "asset 1"));
    gui.mouseMove(a1.x, a1.y);
    d = frame(gui, ref app);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(a1.x + 3.0, a1.y);
    d = frame(gui, ref app);
    assert(!gui.isDragDropActive() && !app.sourceSeen, "3 pixels is not a drag");
    // past it, a drag with its preview
    gui.mouseMove(a1.x + 12.0, a1.y + 4.0);
    d = frame(gui, ref app);
    assert(gui.isDragDropActive() && app.sourceSeen, "12 pixels is");
    let carried = gui.dragDropPayload() ?? panic("no payload");
    assert(carried.kind == "asset" && carried.text() == "path/1", "the payload is the asset's");
    print("dragging: {summary(d)}");
    // over the slot: outlined from the next frame, previewed
    let slot = centre(rect(app, "Slot"));
    gui.mouseMove(slot.x, slot.y);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.previewing && app.slot == "", "previewed over the slot, not yet dropped");
    print("over the slot: {summary(d)}");
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    assert(app.slot == "path/1", "dropped on the slot ({app.slot})");
    d = frame(gui, ref app);
    assert(!gui.isDragDropActive(), "the drag is over");

    // an asset on the Numbers button: it takes ints only
    d = drag(gui, ref app, centre(rect(app, "asset 2")), centre(rect(app, "Numbers")));
    assert(app.numbers == 0 && app.slot == "path/1", "Numbers refuses an asset");

    // the label carrying a value
    d = drag(gui, ref app, centre(rect(app, "entity")), centre(rect(app, "Slot")));
    let e = app.dropped ?? panic("no entity dropped");
    assert(e.id == 7 && e.name == "lamp", "the value arrives");

    // nested targets: the row inside the panel takes it
    d = drag(gui, ref app, centre(rect(app, "asset 0")), centre(rect(app, "row")));
    assert(app.rowDrops == 1 && app.panelDrops == 0, "the smaller target takes the drop");
    let p = rect(app, "panel");
    d = drag(gui, ref app, centre(rect(app, "asset 0")), vec2(p.right() - 20.0, p.y + 40.0));
    assert(app.rowDrops == 1 && app.panelDrops == 1, "the panel takes it outside the row");

    // dropped on nothing
    d = drag(gui, ref app, centre(rect(app, "asset 0")), vec2(470.0, 350.0));
    d = frame(gui, ref app);
    assert(!gui.isDragDropActive() && app.rowDrops == 1 && app.panelDrops == 1 && app.slot == "path/1", "nothing takes it");
    print("after: {summary(d)}");
}
