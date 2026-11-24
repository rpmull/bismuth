// std.ui's beginTableWith tables and list clippers (#615): columns set up
// fixed and stretched; a header row sorting by a click (again: the other
// way; Shift with sortMulti: a second column); a border dragged to resize
// a fixed column and double-clicked to fit it; a scrolled table whose
// header row stays put while the wheel scrolls its rows, made through a
// clipper; a selectable spanning a row clicked in another column; row
// backgrounds; a clipper in a scrolling region. Behaviour is asserted;
// the frames' checksums are printed.
import std.ui;
import std.window;

struct App {
    List<str> names;
    ui.TableSortSpecs specs = ui.TableSortSpecs { specs: List<ui.ColumnSort>(), dirty: false };
    int sortCalls = 0;
    int selected = -1;
    int made = 0;           // table rows laid out
    int lines = 0;          // clipped labels laid out
    int firstLine = 0;
    int firstRow = 0;
    Map<str, ui.Rect> at = Map<str, ui.Rect>();
}

fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(520, 420);
    app.made = 0;
    app.lines = 0;
    if gui.beginWindow("Main", ui.Rect.new(10.0, 10.0, 420.0, 400.0)) {
        let opts = ui.TableOptions { resizable: true, sortable: true, sortMulti: true, rowBg: true, borders: true, scrollY: true, height: 150.0 };
        if gui.beginTableWith("files", 3, opts) {
            gui.tableSetupColumn("Name");
            gui.tableSetupColumn("Size", ui.ColumnOptions { width: 80.0 });
            gui.tableSetupColumn("Kind", ui.ColumnOptions { width: 60.0, preferDescending: true });
            let s = gui.tableSortSpecs();
            if s != null && s.dirty {
                app.specs = s;
                app.sortCalls += 1;
            }
            gui.tableHeadersRow();
            ref app.at.set("header", gui.itemRect());
            let (first, last) = gui.beginClipper(app.names.len());
            app.firstRow = first;
            for i in first..last {
                app.made += 1;
                gui.tableNextColumn();
                if gui.selectable(app.names[i], app.selected == i, ui.SelectableOptions { spanColumns: true }) { app.selected = i; }
                ref app.at.set("row {i}", gui.itemRect());
                gui.tableNextColumn();
                gui.label("{i * 10} kB");
                ref app.at.set("size {i}", gui.itemRect());
                gui.tableNextColumn();
                gui.label(i % 2 == 0 ? "text" : "image");
                ref app.at.set("kind {i}", gui.itemRect());
            }
            gui.endClipper();
            gui.endTable();
        }
        ref app.at.set("table", gui.itemRect());
        // a plain table: fixed and weighted columns, its height from its rows
        if gui.beginTableWith("plain", 2, ui.TableOptions { bordersInnerV: true }) {
            gui.tableSetupColumn("a", ui.ColumnOptions { weight: 1.0 });
            gui.tableSetupColumn("b", ui.ColumnOptions { weight: 3.0 });
            for r in 0..2 {
                gui.tableNextRow();
                gui.tableSetColumnIndex(1);
                gui.label("b{r}");
                ref app.at.set("b{r}", gui.itemRect());
                gui.tableSetColumnIndex(0);
                gui.button("a{r}");
                ref app.at.set("a{r}", gui.itemRect());
                if r == 1 { gui.tableSetBgColor(ui.hex(0x335533)); }
            }
            gui.endTable();
        }
        ref app.at.set("plain", gui.itemRect());
        // a clipper in a scrolling region
        gui.beginScroll("log", 80.0);
        let (first, last) = gui.beginClipper(1000);
        app.firstLine = first;
        for i in first..last {
            app.lines += 1;
            gui.label("line {i}");
        }
        gui.endClipper();
        gui.endScroll();
        ref app.at.set("log", gui.itemRect());
        gui.label("after");
        ref app.at.set("after", gui.itemRect());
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

fn sortText(view ui.TableSortSpecs s) : str {
    var b = StrBuf.new();
    for c in s.specs { ref b.write("{c.column}{c.descending ? "v" : "^"} "); }
    ref b.take()
}

fn main() {
    let gui = ui.new();
    var app = App { names: List<str>() };
    for i in 0..50 { ref app.names.push("file {i}"); }
    var d = frame(gui, ref app);
    print("first: {summary(d)}");
    print("table at {rect(app, "table")}, plain at {rect(app, "plain")}, log at {rect(app, "log")}, after at {rect(app, "after")}");
    assert(app.sortCalls == 1 && sortText(app.specs) == "0^ ", "sorted by the first column at first");
    assert(app.made < 12, "the clipper makes only the rows in view ({app.made})");
    assert(app.lines < 10 && app.firstLine == 0, "the scrolling region's clipper makes only the lines in view ({app.lines})");
    let t = rect(app, "table");
    assert(t.h == 150.0, "the scrolled table is as tall as asked");
    let s0 = rect(app, "size 0");
    let k0 = rect(app, "kind 0");
    print("size 0 at {s0}, kind 0 at {k0}");
    assert(k0.x - s0.x == 80.0, "Size is 80 pixels wide");
    let b0 = rect(app, "b0");
    let a0 = rect(app, "a0");
    assert(b0.x > a0.x + 2.0 * a0.w, "a weight of 3 to 1");
    assert(rect(app, "b1").y > b0.y && rect(app, "plain").bottom() <= rect(app, "log").y, "the plain table is as tall as its rows");

    // sorting: Size, then Size the other way, then Shift adds Kind
    // (descending first); the specs change in the frame after the click
    let hy = rect(app, "header").y + 2.0;
    d = frame(gui, ref app);
    let s1 = rect(app, "size 0");
    let k1 = rect(app, "kind 0");
    print("with the scrollbar: size 0 at {s1}, kind 0 at {k1}");
    click(gui, ui.Rect.new(s1.x, hy, 40.0, 4.0));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(sortText(app.specs) == "1^ ", "a click on Size sorts by it ({sortText(app.specs)})");
    click(gui, ui.Rect.new(s1.x, hy, 40.0, 4.0));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(sortText(app.specs) == "1v ", "a second click turns it round");
    gui.keyDown(window.Key.LeftShift);
    click(gui, ui.Rect.new(k1.x, hy, 30.0, 4.0));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    gui.keyUp(window.Key.LeftShift);
    assert(sortText(app.specs) == "1v 2v ", "Shift+click adds Kind, descending as it prefers ({sortText(app.specs)})");
    print("sorted {sortText(app.specs)}: {summary(d)}");

    // resizing: drag the border between Size and Kind 20 pixels right
    let bx = k1.x - 4.0;    // the cell's padding is 4
    gui.mouseMove(bx, hy);
    d = frame(gui, ref app);
    gui.mouseDown(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseMove(bx + 20.0, hy);
    d = frame(gui, ref app);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    let k2 = rect(app, "kind 0");
    assert(k2.x - rect(app, "size 0").x == 100.0, "Size dragged to 100 pixels ({k2.x - rect(app, "size 0").x})");
    print("resized: {summary(d)}");
    // a double click on that border fits Size to its widest item
    gui.mouseMove(k2.x - 4.0, hy);
    d = frame(gui, ref app);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    let fitted = rect(app, "kind 0").x - rect(app, "size 0").x;
    print("fitted Size: {fitted}");
    assert(fitted < 100.0 && fitted >= rect(app, "size 0").w, "a double click fits Size to its content");

    // scrolling: the wheel over the rows; the header stays where it was
    let header = rect(app, "header");
    gui.mouseMove(t.x + 40.0, t.y + 80.0);
    gui.wheel(-3.0);
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(rect(app, "header") == header, "the header row stays put");
    assert(app.firstRow > 3, "the rows scrolled ({app.firstRow})");
    print("scrolled, {app.made} rows made: {summary(d)}");

    // a selectable spanning its row, clicked in the Kind column
    ref app.at.clear();
    d = frame(gui, ref app);
    var shownRow = -1;
    for i in 0..50 {
        let r = app.at.get("kind {i}");
        if shownRow < 0 && r != null && r.y > header.bottom() + 4.0 { shownRow = i; }
    }
    assert(shownRow >= 0, "a row shows");
    click(gui, rect(app, "kind {shownRow}"));
    d = frame(gui, ref app);
    d = frame(gui, ref app);
    assert(app.selected == shownRow, "the row is selected from its Kind cell");
    print("row {shownRow} selected: {summary(d)}");

    // the scrolling region's clipper: scrolled to the middle of 1000 lines
    let log = rect(app, "log");
    gui.mouseMove(log.x + 20.0, log.y + 20.0);
    for n in 0..40 {
        gui.wheel(-10.0);
        d = frame(gui, ref app);
    }
    print("log scrolled to line {app.firstLine}, {app.lines} made: {summary(d)}");
    assert(app.firstLine > 100 && app.lines < 10, "the clipper follows the scroll");
}
