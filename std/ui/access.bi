// The accessibility tree (std.window's AccessTree): each frame the widgets
// add a node for themselves, inside the window, scrolling region, table,
// overlay or open tree node they are in, and endFrame hands the tree to a
// bound window, whose OS adapter shows it to screen readers. Requests
// from them (Event.Access, through feed) are kept for the next frame,
// where the widget they name acts on them as if clicked or typed into:
// Press clicks a button, checkbox, header or tree node (and an item of
// your own through interact), Focus starts editing a text field,
// SetValue sets a field's text or a slider's number, Increment and
// Decrement step a slider, Expand and Collapse open and close.
//
// Node ids are the widgets' ids (u32, see ui.bi); labels and separators,
// which have none, get one from their container's id and their place in
// it. The root, the window, is ACCESS_ROOT.

// ACCESS_ROOT is the tree's root node's id: above every u32 widget id.
const ACCESS_ROOT = 4294967296;

// AccessAsk is a request for a widget, for the next frame.
struct AccessAsk {
    u32 id;
    window.AccessAction action;
    str value;
}

impl State {
    fn accessBegin(ref self) {
        ref self.anodes.clear();
        ref self.aopen.clear();
        ref self.acount.clear();
        ref self.aseen.clear();
        ref self.anodes.push(window.AccessNode {
            id: u64(ACCESS_ROOT), role: window.AccessRole.Window, name: self.accessName,
            width: f32(self.width), height: f32(self.height),
        });
        ref self.aseen.set(u64(ACCESS_ROOT), true);
        ref self.aopen.push(0);
        ref self.acount.push(0);
    }

    fn accessEnd(ref self) {
        if self.aopen.len() != 1 { panic("ui: accessibility containers not closed (a window, region, table, overlay or tree node not ended)"); }
        self.atree = window.AccessTree {
            nodes: self.anodes, root: u64(ACCESS_ROOT), focus: self.focus != 0 ? u64(self.focus) : u64(ACCESS_ROOT),
        };
    }

    // accessAdd adds a node in the current container and returns its
    // index in anodes, or -1 when its id was already used this frame
    // (a duplicated label).
    fn accessAdd(ref self, window.AccessNode n) : int {
        var node = n;
        let k = self.aopen.len() - 1;
        let parent = self.aopen[k];
        if node.id == 0 {
            // a label or separator: named by its place in the container
            let pid = self.anodes[parent].id;
            node.id = u64(hashStr(u32.wrap(pid ^ (pid >> 32)), "#a{self.acount[k]}"));
            self.acount[k] += 1;
        }
        if self.aseen.has(node.id) { return -1; }
        ref self.aseen.set(node.id, true);
        ref self.anodes[parent].children.push(node.id);
        ref self.anodes.push(node);
        self.anodes.len() - 1
    }

    // accessItem adds the node of a widget placed at r.
    fn accessItem(ref self, u32 id, window.AccessRole role, view str name, Rect r) : int {
        ref self.accessAdd(window.AccessNode { id: u64(id), role: role, name: name, x: r.x, y: r.y, width: r.w, height: r.h })
    }

    fn accessCustom(ref self, u32 id, window.AccessRole role, view str name, Rect r, str value, List<window.AccessAction> actions) {
        let an = ref self.accessItem(id, role, name, r);
        if an >= 0 {
            self.anodes[an].value = value;
            self.anodes[an].actions = actions;
        }
    }

    fn setAccessName(ref self, str name) { self.accessName = name; }

    // accessOpen makes node i (from accessAdd) the container of what
    // follows until accessClose; -1 opens the current one again, so the
    // closes still pair up.
    fn accessOpen(ref self, int i) {
        ref self.aopen.push(i < 0 ? self.aopen[self.aopen.len() - 1] : i);
        ref self.acount.push(0);
    }

    fn accessClose(ref self) {
        if self.aopen.len() <= 1 { panic("ui: accessibility container closed twice"); }
        ref self.aopen.pop();
        ref self.acount.pop();
    }

    // asked is the request for item id with action a this frame, if any.
    fn asked(view self, u32 id, window.AccessAction a) : AccessAsk? {
        for q in self.asks {
            if q.id == id && q.action == a { return q; }
        }
        null
    }

    fn askedAny(view self, u32 id) : bool {
        for q in self.asks {
            if q.id == id { return true; }
        }
        false
    }

    fn feedAccess(ref self, u64 node, window.AccessAction a, str value) {
        if node == 0 || node >= u64(ACCESS_ROOT) { return; }
        ref self.asks.push(AccessAsk { id: u32(node), action: a, value: value });
    }
}
