// std.ui windows placed by the program (#564): setNextWindowPos and
// setNextWindowSize with each Cond, a window without its title bar or
// grip, setWindowRect, panels at a rectangle given every frame that a
// click doesn't raise, a splitter dragged and clamped, and a tab bar.
import std.ui;
import std.window;

fn click(ui.Ui gui, f32 x, f32 y) {
    gui.mouseMove(x, y);
    gui.mouseDown(window.MouseButton.Left);
}

fn release(ui.Ui gui) { gui.mouseUp(window.MouseButton.Left); }

fn main() {
    let gui = ui.new();
    // Always: dragging the title bar does nothing, the program decides
    var r = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    for f in 0..4 {
        if f == 1 { click(gui, 120.0, 25.0); }
        if f == 2 { gui.mouseMove(220.0, 125.0); }
        if f == 3 { release(gui); }
        gui.beginFrame(640, 480);
        gui.setNextWindowPos(50.0, 20.0);
        gui.setNextWindowSize(200.0, 150.0);
        if gui.beginWindow("Fixed", ui.Rect.new(0.0, 0.0, 10.0, 10.0)) { gui.endWindow(); }
        gui.endFrame();
    }
    print("Always: {gui.windowRect("Fixed")}");

    // Once: the first time only, then the user's drag stays
    for f in 0..4 {
        if f == 1 { click(gui, 360.0, 25.0); }
        if f == 2 { gui.mouseMove(380.0, 45.0); }
        if f == 3 { release(gui); }
        gui.beginFrame(640, 480);
        gui.setNextWindowPos(300.0, 20.0, ui.Cond.Once);
        if gui.beginWindow("Once", ui.Rect.new(0.0, 0.0, 120.0, 100.0)) { gui.endWindow(); }
        gui.endFrame();
    }
    print("Once, then dragged: {gui.windowRect("Once")}");

    // Appearing: again when it shows after a frame it didn't
    for f in 0..3 {
        gui.beginFrame(640, 480);
        if f != 1 {
            gui.setNextWindowPos(f32(100 * f), 300.0, ui.Cond.Appearing);
            if gui.beginWindow("Popup", ui.Rect.new(0.0, 0.0, 100.0, 60.0)) { gui.endWindow(); }
        }
        gui.endFrame();
        if f == 0 { gui.setWindowRect("Popup", ui.Rect.new(5.0, 5.0, 100.0, 60.0)); }
    }
    print("Appearing: {gui.windowRect("Popup")}");

    // no title bar: the content starts at the top; no grip to resize
    gui.beginFrame(640, 480);
    if gui.beginWindow("Bare", ui.Rect.new(400.0, 200.0, 150.0, 100.0), ui.WindowOptions { titleBar: false, resize: false }) {
        gui.button("in");
        print("bare window's first item: {gui.itemRect()}");
        gui.endWindow();
    }
    gui.endFrame();

    // panels: a click on one doesn't raise it over a window that overlaps it
    var leftW = 200.0;
    var floatHot = false;
    for f in 0..9 {
        if f == 2 { click(gui, 201.0, 240.0); }   // the splitter's handle
        if f == 3 { gui.mouseMove(260.0, 240.0); }
        if f == 4 { release(gui); }
        if f == 5 { click(gui, 20.0, 400.0); }    // in the left panel, not under Float
        if f == 6 { release(gui); }
        if f == 7 { gui.mouseMove(100.0, 120.0); }  // where Float covers the panel
        gui.beginFrame(640, 480);
        let (left, right) = gui.split("main", ui.Rect.new(0.0, 0.0, 640.0, 480.0), ref leftW, true, 64.0);
        if gui.beginPanel("Scene", left) {
            gui.label("scene");
            gui.endWindow();
        }
        if gui.beginPanel("Inspector", right) {
            gui.beginTabBar("tabs");
            if gui.tabItem("Object") { gui.label("object page"); }
            if gui.tabItem("World") { gui.label("world page"); }
            gui.endTabBar();
            gui.endWindow();
        }
        if gui.beginWindow("Float", ui.Rect.new(80.0, 80.0, 150.0, 100.0)) {
            gui.button("Float button");
            if f == 8 { floatHot = gui.itemHovered(); }
            gui.endWindow();
        }
        if f == 8 {
            print("split at {leftW}: left {left}, right {right}");
            print("Scene panel: {gui.windowRect("Scene")}");
        }
        gui.endFrame();
    }
    print("Float still above the clicked panel: {floatHot}");
    // the splitter clamps: dragged past the right edge
    click(gui, leftW + 1.0, 240.0);
    for f in 0..3 {
        if f == 1 { gui.mouseMove(700.0, 240.0); }
        if f == 2 { release(gui); }
        gui.beginFrame(640, 480);
        gui.split("main", ui.Rect.new(0.0, 0.0, 640.0, 480.0), ref leftW, true, 64.0);
        gui.endFrame();
    }
    print("dragged past the edge: {leftW}");

    // tabs: World is clicked (shown from the next frame), then goes away
    // and Object shows again
    var List<bool> shown = List<bool>();
    var List<bool> shownW = List<bool>();
    for f in 0..6 {
        if f == 1 { gui.mouseDown(window.MouseButton.Left); }
        gui.beginFrame(640, 480);
        if gui.beginPanel("Tabs", ui.Rect.new(0.0, 0.0, 300.0, 200.0)) {
            gui.beginTabBar("t");
            let a = gui.tabItem("Object");
            let w = f < 4 ? gui.tabItem("World") : false;
            if f == 0 {
                let t = gui.itemRect();
                print("World tab at {t}");
                gui.mouseMove(t.x + 2.0, t.y + 2.0);
            }
            ref shown.push(a);
            ref shownW.push(w);
            gui.endTabBar();
            gui.endWindow();
        }
        gui.endFrame();
        if f == 1 { release(gui); }
    }
    print("Object shown per frame: {shown}");
    print("World shown per frame:  {shownW}");
}
