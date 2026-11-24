// Accessibility: a window can describe what it shows as a tree of nodes
// (AccessKit-style) for screen readers and other assistive technology:
//
//     var t = window.AccessTree.new(1, "Settings");             // the root: the window
//     ref t.add(1, window.AccessNode { id: 2, role: .Button, name: "Save", x: 10.0, y: 40.0, width: 80.0, height: 24.0, actions: [.Press] });
//     w.setAccessTree(t);                                        // each frame, or when it changes
//     for e in w {
//         match e {
//             Access(node, action, value) => if node == 2 && action == .Press { save(); },
//             _ => {},
//         }
//     }
//
// The window hands the latest tree to the OS's accessibility service and
// answers its questions from it, and what a reader asks for (press a
// button, focus a field, set a value) comes back as Event.Access. std.ui
// builds the tree from its widgets each frame (gui.bindWindow(w) gives it
// to the window). Node ids are the program's, stable from one tree to the
// next: they name the same item while it shows.
//
// The services: AT-SPI over D-Bus on Linux (X11 and Wayland;
// access_linux.bi), UI Automation on Windows (access_windows.bi) and
// NSAccessibility on macOS (access_darwin.bi). Each is only woken when
// something asks: until then setAccessTree keeps the tree and nothing more.

// AccessRole is what a node is.
enum AccessRole {
    Unknown,
    Window,         // the window itself (the root), or a window inside it
    Group,          // a box of other nodes
    Label,          // static text
    Button,
    CheckBox,
    Slider,
    TextField,      // one line of editable text
    ProgressBar,
    Tree,
    TreeItem,       // a node of a tree: its children are what it opens
    Table,
    ColumnHeader,
    Cell,
    ScrollArea,
    Separator,
    Image,
    Link,
    TabList,        // a row of tabs
    Tab,            // one tab: selected when its page shows
    MenuBar,        // a row of menus
    Menu,           // a menu's list of items (a popup), or a submenu's item
    MenuItem,       // an item of a menu: checked when it shows a check mark
    ComboBox,       // a field that opens a list to pick from
    ListItem,       // a selectable item of a list: selected when it is
    Row,            // a table's row
    Dialog,         // a modal popup
    Tooltip,
    SpinButton,     // a number field dragged or typed into, stepped up and down
    ColorWell,      // a colour swatch or editor
}

// AccessAction is what assistive technology may ask a node to do.
enum AccessAction {
    Press,          // click it
    Focus,          // put the keyboard focus there
    SetValue,       // replace its value (Event.Access carries the text)
    Increment,      // a slider's step up
    Decrement,
    Expand,         // open a tree item or header
    Collapse,
}

// AccessRange is a slider's or progress bar's number.
struct AccessRange {
    f64 value;
    f64 min;
    f64 max;
    f64 step = 0.0;     // 0: none
}

// AccessNode is one item: bounds are in window pixels, as mouse positions
// are. children lists its children's ids in order.
struct AccessNode {
    u64 id;
    AccessRole role;
    str name = "";              // what it is called: a button's text, a field's label
    str value = "";             // a text field's text, a slider's value as shown
    str description = "";
    f32 x = 0.0;
    f32 y = 0.0;
    f32 width = 0.0;
    f32 height = 0.0;
    List<u64> children = List<u64>();
    List<AccessAction> actions = List<AccessAction>();
    bool focusable = false;
    bool disabled = false;
    bool? checked = null;       // a check box's state
    bool? expanded = null;      // a tree item's or header's, when it opens and closes
    bool selected = false;      // a tab whose page shows
    AccessRange? range = null;
    int caret = -1;             // a text field's caret, a byte offset in value (-1: none)
    bool multiline = false;     // a text field of many lines

    // can reports whether the node takes action a.
    fn can(view self, AccessAction a) : bool { self.actions.contains(a) }
}

// AccessTree is a window's accessible content: its nodes (in any order)
// and which is the root and which has the keyboard focus.
struct AccessTree {
    List<AccessNode> nodes;
    u64 root = 0;
    u64 focus = 0;              // 0: the root

    // new makes a tree with only its root, a Window node.
    fn new(u64 root, str name) : AccessTree {
        var t = AccessTree { nodes: List<AccessNode>(), root: root };
        ref t.nodes.push(AccessNode { id: root, role: AccessRole.Window, name: name });
        t
    }

    // add adds node as the last child of parent (a node already added).
    fn add(ref self, u64 parent, AccessNode node) {
        let i = self.indexOf(parent);
        if i < 0 { panic("window: AccessTree.add under a node it doesn't have ({parent})"); }
        ref self.nodes[i].children.push(node.id);
        ref self.nodes.push(node);
    }

    // indexOf is where node id is in nodes, or -1.
    fn indexOf(view self, u64 id) : int {
        for i in 0..self.nodes.len() {
            if self.nodes[i].id == id { return i; }
        }
        -1
    }

    // get is node id, or null.
    fn get(view self, u64 id) : AccessNode? {
        let i = self.indexOf(id);
        i < 0 ? null : self.nodes[i]
    }
}

// AccessIndex is a tree with its lookups: node by id, and each node's
// parent. The adapters answer from it.
struct AccessIndex {
    AccessTree tree;
    Map<u64, int> at;           // id: index in tree.nodes
    Map<u64, u64> parent;       // id: its parent's id (the root has none)

    fn of(AccessTree t) : AccessIndex {
        var x = AccessIndex { tree: t, at: Map<u64, int>(), parent: Map<u64, u64>() };
        for i, n in t.nodes { ref x.at.set(n.id, i); }
        for n in t.nodes {
            for c in n.children { ref x.parent.set(c, n.id); }
        }
        x
    }

    fn has(view self, u64 id) : bool { self.at.has(id) }

    fn node(view self, u64 id) : AccessNode? {
        let i = self.at.get(id);
        i == null ? null : self.tree.nodes[i]
    }

    fn parentOf(view self, u64 id) : u64? { self.parent.get(id) }

    // focused is the node with the keyboard focus: tree.focus when it is
    // in the tree, else the root.
    fn focused(view self) : u64 { self.has(self.tree.focus) ? self.tree.focus : self.tree.root }

    // indexInParent is where id is among its parent's children, or -1.
    fn indexInParent(view self, u64 id) : int {
        let p = self.parent.get(id);
        if p == null { return -1; }
        let pn = self.node(p);
        if pn == null { return -1; }
        pn.children.indexOf(id) ?? -1
    }

    // hit is the deepest node at (x, y) in window pixels, or null.
    fn hit(view self, f32 x, f32 y) : u64? {
        var at = self.tree.root;
        let r = self.node(at);
        if r == null || !contains(r, x, y) { return null; }
        loop {
            let n = self.node(at) ?? AccessNode { id: 0, role: AccessRole.Unknown };
            var next = u64(0);
            // the last child drawn is on top
            var k = n.children.len() - 1;
            while k >= 0 {
                let c = self.node(n.children[k]);
                if c != null && contains(c, x, y) {
                    next = c.id;
                    break;
                }
                k -= 1;
            }
            if next == 0 { return at; }
            at = next;
        }
    }
}

fn contains(view AccessNode n, f32 x, f32 y) : bool {
    x >= n.x && y >= n.y && x < n.x + n.width && y < n.y + n.height
}

// AccessState is a window's accessibility state: the last tree and the OS
// adapter's (AccessSys, in access_<os>.bi).
struct AccessState {
    bool on = false;            // setAccessTree was called
    AccessIndex index;
    AccessSys sys;
}

fn accessZero() : AccessState unsafe {
    AccessState { index: AccessIndex.of(AccessTree { nodes: List<AccessNode>() }), sys: accessSysZero() }
}

impl Window {
    // setAccessTree gives the window what it shows as accessible nodes,
    // replacing the last tree: call it each frame, or whenever something
    // changes. The OS's accessibility service reads it when it asks, and
    // hears of what changed (focus, values, names, nodes added or gone).
    fn setAccessTree(view self, AccessTree t) unsafe {
        let s = self.p;
        if s[0].closed { return; }
        let old = s[0].access.index;
        let was = s[0].access.on;
        s[0].access.index = AccessIndex.of(t);
        s[0].access.on = true;
        accessUpdate(s, old, was);
    }

    // accessTree is the last tree given to setAccessTree.
    fn accessTree(view self) : AccessTree unsafe { self.p[0].access.index.tree }

    // accessActive reports whether an accessibility service is reading
    // the window's tree (a screen reader, an inspector).
    fn accessActive(view self) : bool unsafe { accessActive(self.p) }
}

// pushAccess reports a request from assistive technology, for a node the
// tree has and that takes the action (Focus is always allowed on a
// focusable node).
fn pushAccess(*State s, u64 node, AccessAction a, str value) : bool unsafe {
    let n = s[0].access.index.node(node);
    if n == null { return false; }
    if !n.can(a) && !(a == .Focus && n.focusable) { return false; }
    push(s, Event.Access(node, a, value));
    true
}

// roleName is a role's name in AT-SPI's words, which macOS and tests
// share.
fn accessRoleName(AccessRole r) : str {
    match r {
        Unknown => "unknown",
        Window => "frame",
        Group => "panel",
        Label => "label",
        Button => "push button",
        CheckBox => "check box",
        Slider => "slider",
        TextField => "entry",
        ProgressBar => "progress bar",
        Tree => "tree",
        TreeItem => "tree item",
        Table => "table",
        ColumnHeader => "column header",
        Cell => "table cell",
        ScrollArea => "scroll pane",
        Separator => "separator",
        Image => "image",
        Link => "link",
        TabList => "page tab list",
        Tab => "page tab",
        MenuBar => "menu bar",
        Menu => "menu",
        MenuItem => "menu item",
        ComboBox => "combo box",
        ListItem => "list item",
        Row => "table row",
        Dialog => "dialog",
        Tooltip => "tool tip",
        SpinButton => "spin button",
        ColorWell => "color chooser",
    }
}
