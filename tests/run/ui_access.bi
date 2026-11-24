// std.ui's accessibility tree (#21): a node per widget, nested in its
// window, tree node, table, tab bar and panel, with stable ids from frame
// to frame; and Event.Access requests acting in the next frame: Press on
// a button, check box and tree node, Increment and SetValue on a slider,
// Focus and SetValue on a text field and a text area, Collapse on a
// window. Also window.AccessTree built by hand, and its index's lookups.
import std.ui;
import std.window;

struct Values {
    bool on = false;
    int volume = 5;
    str name = "ab";
    str notes = "one\ntwo";
    int saves = 0;
}

fn frame(ui.Ui gui, ref Values v) : window.AccessTree {
    gui.beginFrame(500, 400);
    if gui.beginWindow("Settings", ui.Rect.new(10.0, 10.0, 400.0, 380.0)) {
        gui.label("Hello");
        if gui.button("Save") { v.saves += 1; }
        gui.checkbox("On", ref v.on);
        gui.sliderInt("Volume", ref v.volume, 0, 10);
        gui.textField("Name", ref v.name);
        gui.textArea("Notes", ref v.notes, 60.0);
        if gui.treeNode("More") {
            gui.label("inside");
            gui.treePop();
        }
        gui.beginTabBar("tabs");
        if gui.tabItem("First") { gui.progressBar(0.25); }
        gui.tabItem("Second");
        gui.endTabBar();
        gui.image(3, 16.0, 16.0);
        gui.endWindow();
    }
    gui.endFrame();
    gui.accessTree()
}

fn show(view window.AccessIndex x, u64 id, int depth) {
    let n = x.node(id) ?? panic("no node {id}");
    var line = "{"  ".repeat(depth)}{n.role} {n.name:?}";
    if n.value != "" { line = "{line} value {n.value:?}"; }
    if n.checked != null { line = "{line} checked {n.checked}"; }
    if n.expanded != null { line = "{line} expanded {n.expanded}"; }
    if n.selected { line = "{line} selected"; }
    let r = n.range;
    if r != null { line = "{line} range {r.value} of {r.min}..{r.max}"; }
    if n.actions.len() > 0 { line = "{line} {n.actions}"; }
    if n.multiline { line = "{line} multiline"; }
    print(line);
    for c in n.children { show(x, c, depth + 1); }
}

fn find(view window.AccessTree t, str name) : u64 {
    for n in t.nodes {
        if n.name == name { return n.id; }
    }
    panic("no node named {name}")
}

fn main() {
    let gui = ui.new();
    gui.setAccessName("Test window");
    var v = Values {};
    let t0 = frame(gui, ref v);
    let x = window.AccessIndex.of(t0);
    show(x, t0.root, 0);
    let t1 = frame(gui, ref v);
    var same = t0.nodes.len() == t1.nodes.len();
    for i in 0..min(t0.nodes.len(), t1.nodes.len()) { same = same && t0.nodes[i].id == t1.nodes[i].id; }
    print("same ids the next frame: {same}");
    let save = find(t1, "Save");
    print("the button's parent is the window: {(x.parentOf(save) ?? 0) == find(t1, "Settings")}, at index {x.indexInParent(save)}");
    let sn = x.node(save) ?? panic("save");
    print("hit test at the button's middle: {(x.hit(sn.x + sn.width / 2.0, sn.y + sn.height / 2.0) ?? 0) == save}");

    gui.feed(window.Event.Access(save, window.AccessAction.Press, ""));
    gui.feed(window.Event.Access(find(t1, "On"), window.AccessAction.Press, ""));
    gui.feed(window.Event.Access(find(t1, "Volume"), window.AccessAction.Increment, ""));
    gui.feed(window.Event.Access(find(t1, "Name"), window.AccessAction.SetValue, "typed\tin"));
    gui.feed(window.Event.Access(find(t1, "Notes"), window.AccessAction.SetValue, "a\r\nb"));
    gui.feed(window.Event.Access(find(t1, "More"), window.AccessAction.Expand, ""));
    gui.feed(window.Event.Access(find(t1, "Second"), window.AccessAction.Press, ""));
    let t2 = frame(gui, ref v);
    print("after: saves {v.saves}, on {v.on}, volume {v.volume}, name {v.name:?}, notes {v.notes:?}");
    let x2 = window.AccessIndex.of(t2);
    print("More expanded: {(x2.node(find(t2, "More")) ?? panic("")).expanded ?? false}, its child: {(x2.node((x2.node(find(t2, "More")) ?? panic("")).children[0]) ?? panic("")).name}");
    let t3 = frame(gui, ref v);
    print("Second selected after the click shows: {(window.AccessIndex.of(t3).node(find(t3, "Second")) ?? panic("")).selected}");

    gui.feed(window.Event.Access(find(t3, "Volume"), window.AccessAction.SetValue, "42"));
    gui.feed(window.Event.Access(find(t3, "Name"), window.AccessAction.Focus, ""));
    let t4 = frame(gui, ref v);
    print("volume set to 42, clamped: {v.volume}; focus is Name: {t4.focus == find(t4, "Name")}, editing {gui.wantsTextInput()}");
    gui.feed(window.Event.Access(find(t4, "Settings"), window.AccessAction.Collapse, ""));
    let t5 = frame(gui, ref v);
    let w5 = window.AccessIndex.of(t5).node(find(t5, "Settings")) ?? panic("");
    print("collapsed: expanded {w5.expanded ?? true}, children {w5.children.len()}, actions {w5.actions}");
    gui.feed(window.Event.Access(123456789, window.AccessAction.Press, ""));
    frame(gui, ref v);
    print("a request for no node does nothing: saves {v.saves}");

    // a tree by hand
    var t = window.AccessTree.new(1, "Game");
    ref t.add(1, window.AccessNode { id: 2, role: .Group, name: "Menu", x: 0.0, y: 0.0, width: 100.0, height: 100.0 });
    ref t.add(2, window.AccessNode { id: 3, role: .Button, name: "Play", x: 10.0, y: 10.0, width: 80.0, height: 20.0, actions: [.Press] });
    ref t.add(2, window.AccessNode { id: 4, role: .Button, name: "Quit", x: 10.0, y: 40.0, width: 80.0, height: 20.0, actions: [.Press] });
    t.nodes[0].width = 100.0;
    t.nodes[0].height = 100.0;
    let hx = window.AccessIndex.of(t);
    print("by hand: Quit's parent {hx.parentOf(4) ?? 0}, index {hx.indexInParent(4)}, hit (50, 45) is {hx.hit(50.0, 45.0) ?? 0}, focus {hx.focused()}, Play can Press {(hx.node(3) ?? panic("")).can(.Press)}");
}
