// Accessibility on macOS: NSAccessibility, which VoiceOver reads. The
// window's BismuthView (text_darwin.bi) is the tree's root to AppKit: its
// accessibilityChildren are the root node's children, and every node is a
// BismuthAccessElement, an NSAccessibilityElement subclass made at run
// time whose methods answer from the last tree (role, label, value,
// frame, parent, children, focus) and turn presses, steps, values and
// focus into Event.Access. Elements are kept by node id while their node
// is in the tree, so VoiceOver sees the same object from frame to frame.
// Focus and value changes are posted as notifications.
//
// Type-checked here; it has not run on a Mac.

import std.interop.dl;

struct AccessSys {
    Map<u64, *u8> elems;        // node id: its element (retained)
}

fn accessSysZero() : AccessSys { AccessSys { elems: Map<u64, *u8>() } }

fn accessActive(*State s) : bool unsafe { s[0].access.sys.elems.len() > 0 }

fn accessPump(*State s) unsafe {}

fn elemIdKey() : *u8 unsafe { mem.cast<u8>(core.static<[1]int>("window.access.idkey")) }

fn accessClose(*State s) unsafe {
    for k, e in s[0].access.sys.elems {
        objc.setTag(e, stateKey(), mem.null<u8>());
        objc.call(e, "release");
    }
    ref s[0].access.sys.elems.clear();
}

// accessUpdate lets go of the elements of nodes that went away, and posts
// what VoiceOver should hear about.
fn accessUpdate(*State s, view AccessIndex old, bool was) unsafe {
    if s[0].access.sys.elems.len() == 0 { return; }
    let x = s[0].access.index;
    var gone = List<u64>();
    for k, e in s[0].access.sys.elems {
        if !x.has(k) { ref gone.push(k); }
    }
    for k in gone {
        let e = s[0].access.sys.elems.get(k);
        if e != null {
            objc.setTag(e, stateKey(), mem.null<u8>());
            objc.call(e, "release");
        }
        ref s[0].access.sys.elems.remove(k);
    }
    if !was { return; }
    let now = x.focused();
    if old.focused() != now { macPost(s, now, "NSAccessibilityFocusedUIElementChangedNotification"); }
    for n in x.tree.nodes {
        let o = old.node(n.id);
        if o == null || !s[0].access.sys.elems.has(n.id) { continue; }
        if o.value != n.value || o.checked != n.checked { macPost(s, n.id, "NSAccessibilityValueChangedNotification"); }
        if o.name != n.name { macPost(s, n.id, "NSAccessibilityTitleChangedNotification"); }
        if o.children != n.children { macPost(s, n.id, "NSAccessibilityLayoutChangedNotification"); }
    }
}

// macPost posts an AppKit accessibility notification (a constant's name)
// for node id's element.
fn macPost(*State s, u64 id, str note) unsafe {
    let kit = objc.framework("AppKit");
    if kit == null { return; }
    let post = kit.sym("NSAccessibilityPostNotification");
    let name = kit.sym(note);
    if mem.isNull(post) || mem.isNull(name) { return; }
    let target = id == s[0].access.index.tree.root ? s[0].sys.content : macElement(s, id);
    if mem.isNull(target) { return; }
    core.bitcast<extern c fn(*u8, *u8)>(post)(target, mem.cast<*u8>(name)[0]);
}

// macElement is node id's element, made the first time it is asked for.
fn macElement(*State s, u64 id) : *u8 unsafe {
    let have = s[0].access.sys.elems.get(id);
    if have != null { return have; }
    if !s[0].access.index.has(id) { return mem.null<u8>(); }
    var ms = List<(str, *u8, str)>();
    ref ms.push(("accessibilityRole", core.fnAddr(bicAxRole), "@@:"));
    ref ms.push(("accessibilityLabel", core.fnAddr(bicAxLabel), "@@:"));
    ref ms.push(("accessibilityValue", core.fnAddr(bicAxValue), "@@:"));
    ref ms.push(("accessibilityIdentifier", core.fnAddr(bicAxIdentifier), "@@:"));
    ref ms.push(("accessibilityFrame", core.fnAddr(bicAxFrame), r"{CGRect={CGPoint=dd}{CGSize=dd}}@:"));
    ref ms.push(("accessibilityParent", core.fnAddr(bicAxParent), "@@:"));
    ref ms.push(("accessibilityChildren", core.fnAddr(bicAxChildren), "@@:"));
    ref ms.push(("isAccessibilityElement", core.fnAddr(bicAxIsElement), "c@:"));
    ref ms.push(("isAccessibilityEnabled", core.fnAddr(bicAxEnabled), "c@:"));
    ref ms.push(("isAccessibilityFocused", core.fnAddr(bicAxFocused), "c@:"));
    ref ms.push(("isAccessibilityExpanded", core.fnAddr(bicAxExpanded), "c@:"));
    ref ms.push(("isAccessibilitySelected", core.fnAddr(bicAxSelected), "c@:"));
    ref ms.push(("setAccessibilityFocused:", core.fnAddr(bicAxSetFocused), "v@:c"));
    ref ms.push(("setAccessibilityValue:", core.fnAddr(bicAxSetValue), "v@:@"));
    ref ms.push(("setAccessibilityExpanded:", core.fnAddr(bicAxSetExpanded), "v@:c"));
    ref ms.push(("accessibilityPerformPress", core.fnAddr(bicAxPress), "c@:"));
    ref ms.push(("accessibilityPerformIncrement", core.fnAddr(bicAxIncrement), "c@:"));
    ref ms.push(("accessibilityPerformDecrement", core.fnAddr(bicAxDecrement), "c@:"));
    let cls = objc.subclass("BismuthAccessElement", "NSAccessibilityElement", ms);
    let e = objc.call(objc.call(cls, "alloc"), "init");
    objc.setTag(e, stateKey(), mem.cast<u8>(s));
    objc.setTag(e, elemIdKey(), core.bitcast<*u8>(u64.wrap(id)));
    ref s[0].access.sys.elems.set(id, e);
    e
}

// macRef is node id's object: the view for the root, else its element.
fn macRef(*State s, u64 id) : *u8 unsafe { id == s[0].access.index.tree.root ? s[0].sys.content : macElement(s, id) }

fn macArray(*State s, view List<u64> ids) : *u8 unsafe {
    let arr = objc.call(objc.cls("NSMutableArray"), "array");
    for c in ids {
        let e = macRef(s, c);
        if !mem.isNull(e) { objc.msg1(arr, objc.sel("addObject:"), e); }
    }
    arr
}

// axNode is the node an element stands for, with the window's state.
fn axNode(*u8 obj) : (*State, AccessNode?) unsafe {
    let s = mem.cast<State>(objc.tag(obj, stateKey()));
    if mem.isNull(mem.cast<u8>(s)) { return (s, null); }
    let id = core.bitcast<u64>(objc.tag(obj, elemIdKey()));
    (s, s[0].access.index.node(id))
}

fn axRoleName(view AccessNode n) : str {
    match n.role {
        Unknown => "AXUnknown",
        Window => "AXGroup",
        Group => "AXGroup",
        Label => "AXStaticText",
        Button => "AXButton",
        CheckBox => "AXCheckBox",
        Slider => "AXSlider",
        TextField => "AXTextField",
        ProgressBar => "AXProgressIndicator",
        Tree => "AXOutline",
        TreeItem => "AXDisclosureTriangle",
        Table => "AXTable",
        ColumnHeader => "AXCell",
        Cell => "AXCell",
        ScrollArea => "AXScrollArea",
        Separator => "AXSplitter",
        Image => "AXImage",
        Link => "AXLink",
        TabList => "AXTabGroup",
        Tab => "AXRadioButton",
        MenuBar => "AXMenuBar",
        Menu => "AXMenu",
        MenuItem => "AXMenuItem",
        ComboBox => "AXPopUpButton",
        ListItem => "AXRow",
        Row => "AXRow",
        Dialog => "AXGroup",
        Tooltip => "AXHelpTag",
        SpinButton => "AXIncrementor",
        ColorWell => "AXColorWell",
    }
}

export c fn bicAxRole(*u8 obj, *u8 cmd) : *u8 unsafe {
    let (s, n) = axNode(obj);
    objc.nsString(n == null ? "AXUnknown" : axRoleName(n))
}

export c fn bicAxLabel(*u8 obj, *u8 cmd) : *u8 unsafe {
    let (s, n) = axNode(obj);
    objc.nsString(n?.name ?? "")
}

export c fn bicAxIdentifier(*u8 obj, *u8 cmd) : *u8 unsafe {
    let (s, n) = axNode(obj);
    objc.nsString(n == null ? "" : "{n.id}")
}

export c fn bicAxValue(*u8 obj, *u8 cmd) : *u8 unsafe {
    let (s, n) = axNode(obj);
    if n == null { return mem.null<u8>(); }
    let num = objc.send<extern c fn(*u8, *u8, f64) : *u8>();
    let c = n.checked;
    if c != null { return num(objc.cls("NSNumber"), objc.sel("numberWithDouble:"), c ? 1.0 : 0.0); }
    let r = n.range;
    if r != null { return num(objc.cls("NSNumber"), objc.sel("numberWithDouble:"), r.value); }
    objc.nsString(n.value)
}

// bicAxFrame is the node's box in screen points, origin at the bottom left.
export c fn bicAxFrame(*u8 obj, *u8 cmd) : NSRect unsafe {
    let (s, n) = axNode(obj);
    if n == null { return NSRect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 }; }
    let k = scale(s);
    let c = contentRect(s);
    let inView = NSRect {
        x: f64(n.x) / k, y: c.h - f64(n.y + n.height) / k,
        w: f64(n.width) / k, h: f64(n.height) / k,
    };
    let toScreen = objc.sendStret<extern c fn(*u8, *u8, NSRect) : NSRect>();
    toScreen(s[0].sys.win, objc.sel("convertRectToScreen:"), inView)
}

export c fn bicAxParent(*u8 obj, *u8 cmd) : *u8 unsafe {
    let (s, n) = axNode(obj);
    if n == null { return mem.null<u8>(); }
    let p = s[0].access.index.parentOf(n.id);
    p == null ? s[0].sys.content : macRef(s, p)
}

export c fn bicAxChildren(*u8 obj, *u8 cmd) : *u8 unsafe {
    let (s, n) = axNode(obj);
    if n == null { return objc.call(objc.cls("NSArray"), "array"); }
    macArray(s, n.children)
}

export c fn bicAxIsElement(*u8 obj, *u8 cmd) : i8 { 1 }

export c fn bicAxEnabled(*u8 obj, *u8 cmd) : i8 unsafe {
    let (s, n) = axNode(obj);
    n != null && !n.disabled ? 1 : 0
}

export c fn bicAxFocused(*u8 obj, *u8 cmd) : i8 unsafe {
    let (s, n) = axNode(obj);
    n != null && s[0].access.index.focused() == n.id ? 1 : 0
}

export c fn bicAxExpanded(*u8 obj, *u8 cmd) : i8 unsafe {
    let (s, n) = axNode(obj);
    n != null && (n.expanded ?? false) ? 1 : 0
}

export c fn bicAxSelected(*u8 obj, *u8 cmd) : i8 unsafe {
    let (s, n) = axNode(obj);
    n != null && n.selected ? 1 : 0
}

fn axDo(*u8 obj, AccessAction a, str value) : i8 unsafe {
    let (s, n) = axNode(obj);
    if n == null { return 0; }
    pushAccess(s, n.id, a, value) ? 1 : 0
}

export c fn bicAxSetFocused(*u8 obj, *u8 cmd, i8 on) unsafe {
    if on != 0 { axDo(obj, AccessAction.Focus, ""); }
}

export c fn bicAxSetValue(*u8 obj, *u8 cmd, *u8 value) unsafe {
    if mem.isNull(value) { return; }
    let isKind = objc.send<extern c fn(*u8, *u8, *u8) : i8>();
    var text = "";
    if isKind(value, objc.sel("isKindOfClass:"), objc.cls("NSNumber")) != 0 {
        text = "{objc.msgRetF(value, objc.sel("doubleValue"))}";
    } else {
        text = objc.toStr(objc.call(value, "description"));
    }
    axDo(obj, AccessAction.SetValue, text);
}

export c fn bicAxSetExpanded(*u8 obj, *u8 cmd, i8 on) unsafe { axDo(obj, on != 0 ? AccessAction.Expand : AccessAction.Collapse, ""); }

export c fn bicAxPress(*u8 obj, *u8 cmd) : i8 unsafe { axDo(obj, AccessAction.Press, "") }
export c fn bicAxIncrement(*u8 obj, *u8 cmd) : i8 unsafe { axDo(obj, AccessAction.Increment, "") }
export c fn bicAxDecrement(*u8 obj, *u8 cmd) : i8 unsafe { axDo(obj, AccessAction.Decrement, "") }

// ---------------------------------------------------------------- the view's part

// accessViewMethods are BismuthView's: the root's children, the focused
// element, and the view as the root's group, named after it.
fn accessViewMethods(ref List<(str, *u8, str)> ms) unsafe {
    ref ms.push(("accessibilityChildren", core.fnAddr(bicAxViewChildren), "@@:"));
    ref ms.push(("accessibilityFocusedUIElement", core.fnAddr(bicAxViewFocused), "@@:"));
    ref ms.push(("accessibilityLabel", core.fnAddr(bicAxViewLabel), "@@:"));
    ref ms.push(("accessibilityRole", core.fnAddr(bicAxViewRole), "@@:"));
    ref ms.push(("isAccessibilityElement", core.fnAddr(bicAxViewIsElement), "c@:"));
}

export c fn bicAxViewChildren(*u8 obj, *u8 cmd) : *u8 unsafe {
    let s = viewState(obj);
    if !hasState(s) || !s[0].access.on { return objc.call(objc.cls("NSArray"), "array"); }
    let x = s[0].access.index;
    let r = x.node(x.tree.root);
    if r == null { return objc.call(objc.cls("NSArray"), "array"); }
    macArray(s, r.children)
}

export c fn bicAxViewFocused(*u8 obj, *u8 cmd) : *u8 unsafe {
    let s = viewState(obj);
    if !hasState(s) || !s[0].access.on { return obj; }
    let f = s[0].access.index.focused();
    macRef(s, f)
}

export c fn bicAxViewLabel(*u8 obj, *u8 cmd) : *u8 unsafe {
    let s = viewState(obj);
    if !hasState(s) || !s[0].access.on { return objc.nsString(""); }
    let x = s[0].access.index;
    objc.nsString(x.node(x.tree.root)?.name ?? "")
}

export c fn bicAxViewRole(*u8 obj, *u8 cmd) : *u8 unsafe { objc.nsString("AXGroup") }

export c fn bicAxViewIsElement(*u8 obj, *u8 cmd) : i8 unsafe {
    let s = viewState(obj);
    hasState(s) && s[0].access.on ? 1 : 0
}
