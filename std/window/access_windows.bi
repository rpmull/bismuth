// Accessibility on Windows: UI Automation, which Narrator, NVDA, JAWS and
// Accessibility Insights read. When a client asks the window for its
// root (WM_GETOBJECT with UiaRootObjectId), the window answers with a
// provider for the tree's root, and every node is an element object made
// here in COM's shape: IRawElementProviderSimple (properties, patterns),
// IRawElementProviderFragment (navigation, runtime id, bounds, focus),
// IRawElementProviderFragmentRoot (on the root: hit testing, the focused
// element), and the patterns its node takes: Invoke (Press), Value (a text
// field: SetValue), RangeValue (sliders, progress bars), Toggle (check
// boxes) and ExpandCollapse. One object holds them all, a vtable pointer
// per interface; QueryInterface hands out the one asked for.
//
// UI Automation may call from its own threads, so what the elements read
// is a copy of the tree in a box of its own, behind a lock: setAccessTree
// replaces it, and what a client asks for is queued there and becomes
// Event.Access at the next pump. When the window closes the box is marked
// gone and elements still held answer UIA_E_ELEMENTNOTAVAILABLE. Events
// (focus changes, values, toggles, expansion, children) are raised only
// while a client listens (UiaClientsAreListening).

import std.interop.com;
import std.interop.dl;
import std.os.windows;

type UiaReturnProvider = extern c fn(*u8, u64, i64, *u8) : i64;
type UiaHostFromHwnd = extern c fn(*u8, **u8) : i32;
type UiaRaiseEvent = extern c fn(*u8, i32) : i32;
type UiaRaiseStructure = extern c fn(*u8, i32, *i32, i32) : i32;
type UiaRaiseProperty = extern c fn(*u8, i32, com.Variant, com.Variant) : i32;
type UiaListening = extern c fn() : i32;
type UiaDisconnect = extern c fn(*u8) : i32;
type SafeArrayCreateVector = extern c fn(u16, i32, u32) : *u8;
type SafeArrayPutElement = extern c fn(*u8, *i32, *u8) : i32;

@link("user32") extern c fn ClientToScreen(*u8 hwnd, *[2]i32 pt) : i32;

const UIA_ELEMENT_NOT_AVAILABLE = -2147220991;  // 0x80040201
const UIA_ROOT_OBJECT_ID = -25;
const UIA_SLOTS = 8;

// The interfaces, in the order of an element's vtable pointers.
const UIA_SIMPLE = 0;
const UIA_FRAGMENT = 1;
const UIA_ROOT = 2;
const UIA_INVOKE = 3;
const UIA_VALUE = 4;
const UIA_RANGE = 5;
const UIA_TOGGLE = 6;
const UIA_EXPAND = 7;

// UiaAsk is a client's request, for the window's next pump.
struct UiaAsk {
    u64 node;
    AccessAction action;
    str value;
}

// UiaShared is what elements read: the tree, the window, the requests.
struct UiaShared {
    int refs;           // the window's one, and one per element
    int lock;
    bool alive;
    *u8 hwnd;
    AccessIndex index;
    List<UiaAsk> asks;
}

// UiaElem is one element: its vtable pointers first, where COM looks.
struct UiaElem {
    [8]*u8 vt;
    int refs;
    u64 id;
    *UiaShared sh;
}

struct AccessSys {
    *UiaShared sh;      // null until a client asks
    *u8 lib;            // UIAutomationCore.dll
    *u8 root;           // the root's element, held while the window is open
}

fn accessSysZero() : AccessSys unsafe { AccessSys { sh: mem.null<UiaShared>(), lib: mem.null<u8>(), root: mem.null<u8>() } }

fn accessActive(*State s) : bool unsafe { !mem.isNull(s[0].access.sys.sh) && uiaListening(s) }

fn uiaSym(*State s, str name) : *u8 unsafe {
    if mem.isNull(s[0].access.sys.lib) {
        let l = dl.open("UIAutomationCore.dll");
        if l == null { return mem.null<u8>(); }
        s[0].access.sys.lib = l.handle;
    }
    dl.Lib { handle: s[0].access.sys.lib }.sym(name)
}

fn uiaListening(*State s) : bool unsafe {
    let f = uiaSym(s, "UiaClientsAreListening");
    !mem.isNull(f) && core.bitcast<UiaListening>(f)() != 0
}

// ---------------------------------------------------------------- the lock

fn uiaLock(*UiaShared sh) unsafe {
    while !core.atomicCas(mem.addr(sh[0].lock), 0, 1) { yieldNow(); }
}

fn uiaUnlock(*UiaShared sh) unsafe { core.atomicXchg(mem.addr(sh[0].lock), 0); }

fn uiaRelease(*UiaShared sh) unsafe {
    if core.atomicAdd(mem.addr(sh[0].refs), -1) == 1 {
        mem.drop(sh, 0);
        mem.free(sh);
    }
}

// ---------------------------------------------------------------- the window's side

fn accessUpdate(*State s, view AccessIndex old, bool was) unsafe {
    let sh = s[0].access.sys.sh;
    if mem.isNull(sh) { return; }
    uiaLock(sh);
    sh[0].index = s[0].access.index;
    uiaUnlock(sh);
    if was && uiaListening(s) { uiaChanges(s, old); }
}

// accessPump turns the clients' requests into events.
fn accessPump(*State s) unsafe {
    let sh = s[0].access.sys.sh;
    if mem.isNull(sh) { return; }
    uiaLock(sh);
    let asks = sh[0].asks;
    ref sh[0].asks.clear();
    uiaUnlock(sh);
    for a in asks { pushAccess(s, a.node, a.action, a.value); }
}

fn accessClose(*State s) unsafe {
    let sh = s[0].access.sys.sh;
    if mem.isNull(sh) { return; }
    uiaLock(sh);
    sh[0].alive = false;
    uiaUnlock(sh);
    let hwnd = s[0].sys.hwnd;
    let ret = uiaSym(s, "UiaReturnRawElementProvider");
    if !mem.isNull(ret) { core.bitcast<UiaReturnProvider>(ret)(hwnd, 0, 0, mem.null<u8>()); }
    let root = s[0].access.sys.root;
    if !mem.isNull(root) {
        let d = uiaSym(s, "UiaDisconnectProvider");
        if !mem.isNull(d) { core.bitcast<UiaDisconnect>(d)(root); }
        com.release(root);
    }
    s[0].access.sys.root = mem.null<u8>();
    s[0].access.sys.sh = mem.null<UiaShared>();
    uiaRelease(sh);
}

// accessGetObject answers WM_GETOBJECT for UI Automation's root, once the
// window has a tree; null leaves the message to DefWindowProc.
fn accessGetObject(*State s, *u8 hwnd, u64 wp, i64 lp) : i64? unsafe {
    if !s[0].access.on || i32.wrap(lp) != i32(UIA_ROOT_OBJECT_ID) { return null; }
    let ret = uiaSym(s, "UiaReturnRawElementProvider");
    if mem.isNull(ret) { return null; }
    if mem.isNull(s[0].access.sys.sh) {
        let sh = mem.alloc<UiaShared>(1);
        mem.write(sh, 0, UiaShared { refs: 1, lock: 0, alive: true, hwnd: hwnd, index: s[0].access.index, asks: List<UiaAsk>() });
        s[0].access.sys.sh = sh;
        s[0].access.sys.root = uiaElement(sh, s[0].access.index.tree.root);
    }
    core.bitcast<UiaReturnProvider>(ret)(hwnd, wp, lp, s[0].access.sys.root)
}

// uiaChanges raises the events for what differs from the last tree.
fn uiaChanges(*State s, view AccessIndex old) unsafe {
    let sh = s[0].access.sys.sh;
    let x = s[0].access.index;
    let raise = uiaSym(s, "UiaRaiseAutomationEvent");
    let structure = uiaSym(s, "UiaRaiseStructureChangedEvent");
    if mem.isNull(raise) { return; }
    let ev = core.bitcast<UiaRaiseEvent>(raise);
    let was = old.focused();
    let now = x.focused();
    if was != now {
        let e = uiaElement(sh, now);
        ev(e, 20005);       // UIA_AutomationFocusChangedEventId
        com.release(e);
    }
    for n in x.tree.nodes {
        let o = old.node(n.id);
        if o == null { continue; }
        if o.children != n.children && !mem.isNull(structure) {
            // the node's children changed: ChildrenInvalidated, with its runtime id
            var [3]i32 rid = [3, i32.wrap(int(n.id & 4294967295)), i32.wrap(int(n.id >> 32))];
            let e = uiaElement(sh, n.id);
            core.bitcast<UiaRaiseStructure>(structure)(e, 2, mem.cast<i32>(mem.addr(rid)), 3);
            com.release(e);
        }
        if o.name != n.name { uiaProperty(s, sh, n.id, 30005, com.Variant.ofStr(o.name), com.Variant.ofStr(n.name)); }
        if n.role == .TextField && o.value != n.value {
            uiaProperty(s, sh, n.id, 30045, com.Variant.ofStr(o.value), com.Variant.ofStr(n.value));    // Value.Value
        }
        let r = n.range;
        let ro = o.range;
        if r != null && ro != null && ro.value != r.value {
            uiaProperty(s, sh, n.id, 30047, com.Variant.ofF64(ro.value), com.Variant.ofF64(r.value));  // RangeValue.Value
        }
        let c = n.checked;
        let co = o.checked;
        if c != null && co != null && c != co {
            uiaProperty(s, sh, n.id, 30086, com.Variant.ofI4(co ? 1 : 0), com.Variant.ofI4(c ? 1 : 0));  // Toggle.ToggleState
        }
        let x2 = n.expanded;
        let xo = o.expanded;
        if x2 != null && xo != null && x2 != xo {
            uiaProperty(s, sh, n.id, 30070, com.Variant.ofI4(xo ? 1 : 0), com.Variant.ofI4(x2 ? 1 : 0));  // ExpandCollapse.ExpandCollapseState
        }
    }
}

// uiaProperty raises a property-changed event for node id, and frees the
// two values.
fn uiaProperty(*State s, *UiaShared sh, u64 id, int prop, com.Variant was, com.Variant now) unsafe {
    var a = was;
    var b = now;
    let f = uiaSym(s, "UiaRaiseAutomationPropertyChangedEvent");
    if !mem.isNull(f) {
        let e = uiaElement(sh, id);
        core.bitcast<UiaRaiseProperty>(f)(e, i32(prop), a, b);
        com.release(e);
    }
    ref a.clear();
    ref b.clear();
}

// ---------------------------------------------------------------- elements

fn uiaIids() : [8]com.Guid {
    [
        com.Guid { a: 3604834513, b: 34557, c: 17202, d: [134, 102, 154, 190, 222, 162, 210, 76] },    // IRawElementProviderSimple
        com.Guid { a: 4144381352, b: 33625, c: 17308, d: [146, 151, 187, 197, 41, 154, 125, 135] },    // IRawElementProviderFragment
        com.Guid { a: 1645011621, b: 43919, c: 16553, d: [134, 203, 222, 60, 117, 89, 155, 88] },      // IRawElementProviderFragmentRoot
        com.Guid { a: 1425846859, b: 57742, c: 18338, d: [180, 211, 236, 203, 231, 117, 153, 162] },   // IInvokeProvider
        com.Guid { a: 3348320640, b: 28595, c: 16897, d: [177, 116, 125, 247, 58, 219, 246, 74] },     // IValueProvider
        com.Guid { a: 920419055, b: 13286, c: 18065, d: [175, 225, 43, 231, 39, 75, 61, 51] },         // IRangeValueProvider
        com.Guid { a: 1456475088, b: 50420, c: 17212, d: [168, 54, 26, 82, 165, 126, 8, 146] },        // IToggleProvider
        com.Guid { a: 3628585893, b: 51888, c: 19096, d: [140, 50, 236, 180, 92, 89, 173, 36] },       // IExpandCollapseProvider
    ]
}

// uiaVtables are the eight vtables, made once: each starts with the
// IUnknown methods, which find the element from any of its pointers.
fn uiaVtables() : *[8]*u8 unsafe {
    let cell = core.static<[8]*u8>("window.uia.vtables");
    if !mem.isNull(cell[0][0]) { return cell; }
    let List<List<*u8>> methods = [
        [core.fnAddr(bicUiaOptions), core.fnAddr(bicUiaPattern), core.fnAddr(bicUiaProperty), core.fnAddr(bicUiaHost)],
        [core.fnAddr(bicUiaNavigate), core.fnAddr(bicUiaRuntimeId), core.fnAddr(bicUiaBounds), core.fnAddr(bicUiaEmbedded),
            core.fnAddr(bicUiaSetFocus), core.fnAddr(bicUiaFragmentRoot)],
        [core.fnAddr(bicUiaFromPoint), core.fnAddr(bicUiaGetFocus)],
        [core.fnAddr(bicUiaInvoke)],
        [core.fnAddr(bicUiaValueSet), core.fnAddr(bicUiaValueGet), core.fnAddr(bicUiaValueReadOnly)],
        [core.fnAddr(bicUiaRangeSet), core.fnAddr(bicUiaRangeGet), core.fnAddr(bicUiaValueReadOnly), core.fnAddr(bicUiaRangeMax),
            core.fnAddr(bicUiaRangeMin), core.fnAddr(bicUiaRangeLarge), core.fnAddr(bicUiaRangeSmall)],
        [core.fnAddr(bicUiaToggle), core.fnAddr(bicUiaToggleState)],
        [core.fnAddr(bicUiaExpand), core.fnAddr(bicUiaCollapse), core.fnAddr(bicUiaExpandState)],
    ];
    for k in 0..UIA_SLOTS {
        let ms = methods[k];
        let vt = mem.alloc<*u8>(3 + ms.len());
        vt[0] = core.fnAddr(bicUiaQueryInterface);
        vt[1] = core.fnAddr(bicUiaAddRef);
        vt[2] = core.fnAddr(bicUiaRelease);
        for i, m in ms { vt[3 + i] = m; }
        cell[0][k] = mem.cast<u8>(vt);
    }
    cell
}

// uiaElement makes an element for node id, with one reference.
fn uiaElement(*UiaShared sh, u64 id) : *u8 unsafe {
    let vts = uiaVtables();
    let e = mem.alloc<UiaElem>(1);
    mem.write(e, 0, UiaElem { vt: vts[0], refs: 1, id: id, sh: sh });
    core.atomicAdd(mem.addr(sh[0].refs), 1);
    mem.cast<u8>(e)
}

// uiaBase is the element a pointer to any of its vtable pointers is in.
fn uiaBase(*u8 this) : *UiaElem unsafe {
    let vts = uiaVtables();
    let vt = mem.cast<*u8>(this)[0];
    for k in 0..UIA_SLOTS {
        if vt == vts[0][k] { return mem.cast<UiaElem>(mem.offset(this, -8 * k)); }
    }
    mem.cast<UiaElem>(this)
}

fn uiaSlot(*UiaElem e, int k) : *u8 unsafe { mem.offset(mem.cast<u8>(e), 8 * k) }

// uiaNode is the element's node, read under the lock, or null when the
// window or the node is gone.
fn uiaNode(*UiaElem e) : AccessNode? unsafe {
    let sh = e[0].sh;
    uiaLock(sh);
    let n = sh[0].alive ? sh[0].index.node(e[0].id) : null;
    uiaUnlock(sh);
    n
}

fn uiaIsRoot(*UiaElem e) : bool unsafe {
    let sh = e[0].sh;
    uiaLock(sh);
    let r = sh[0].index.tree.root == e[0].id;
    uiaUnlock(sh);
    r
}

// uiaHas reports whether the element's node takes interface k.
fn uiaHas(*UiaElem e, view AccessNode n, int k) : bool unsafe {
    match k {
        0 => true,
        1 => true,
        2 => uiaIsRoot(e),
        3 => n.can(.Press),
        4 => n.role == .TextField,
        5 => n.range != null,
        6 => n.checked != null,
        7 => n.expanded != null,
        _ => false,
    }
}

fn uiaAsk(*UiaElem e, AccessAction a, str value) : i32 unsafe {
    let sh = e[0].sh;
    uiaLock(sh);
    let n = sh[0].alive ? sh[0].index.node(e[0].id) : null;
    var ok = n != null && (n.can(a) || (a == .Focus && n.focusable));
    if ok { ref sh[0].asks.push(UiaAsk { node: e[0].id, action: a, value: value }); }
    uiaUnlock(sh);
    if n == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    // UIA_E_ELEMENTNOTENABLED for an action the node doesn't take
    ok ? i32(com.S_OK) : i32(-2147220992)
}

// ---------------------------------------------------------------- IUnknown

export c fn bicUiaQueryInterface(*u8 this, *com.Guid riid, **u8 out) : i32 unsafe {
    if mem.isNull(out) { return i32(com.E_POINTER); }
    out[0] = mem.null<u8>();
    let e = uiaBase(this);
    let want = riid[0];
    var k = -1;
    if want == com.IID_IUNKNOWN { k = 0; }
    let iids = uiaIids();
    for i in 0..UIA_SLOTS {
        if k < 0 && iids[i] == want { k = i; }
    }
    if k < 0 { return i32(com.E_NOINTERFACE); }
    if k > 1 {
        let n = uiaNode(e);
        if n == null || !uiaHas(e, n, k) { return i32(com.E_NOINTERFACE); }
    }
    core.atomicAdd(mem.addr(e[0].refs), 1);
    out[0] = uiaSlot(e, k);
    i32(com.S_OK)
}

export c fn bicUiaAddRef(*u8 this) : u32 unsafe {
    let e = uiaBase(this);
    u32.wrap(core.atomicAdd(mem.addr(e[0].refs), 1) + 1)
}

export c fn bicUiaRelease(*u8 this) : u32 unsafe {
    let e = uiaBase(this);
    let left = core.atomicAdd(mem.addr(e[0].refs), -1) - 1;
    if left == 0 {
        uiaRelease(e[0].sh);
        mem.free(e);
    }
    u32.wrap(left)
}

// ---------------------------------------------------------------- IRawElementProviderSimple

export c fn bicUiaOptions(*u8 this, *i32 out) : i32 unsafe {
    out[0] = 34;    // ServerSideProvider | UseComThreading
    i32(com.S_OK)
}

export c fn bicUiaPattern(*u8 this, i32 pattern, **u8 out) : i32 unsafe {
    out[0] = mem.null<u8>();
    let e = uiaBase(this);
    let n = uiaNode(e);
    if n == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    let k = match int(pattern) {
        10000 => UIA_INVOKE,
        10002 => UIA_VALUE,
        10003 => UIA_RANGE,
        10015 => UIA_TOGGLE,
        10005 => UIA_EXPAND,
        _ => -1,
    };
    if k >= 0 && uiaHas(e, n, k) {
        core.atomicAdd(mem.addr(e[0].refs), 1);
        out[0] = uiaSlot(e, k);
    }
    i32(com.S_OK)
}

fn uiaControlType(view AccessNode n) : int {
    match n.role {
        Unknown => 50025,       // Custom
        Window => 50032,
        Group => 50026,
        Label => 50020,         // Text
        Button => 50000,
        CheckBox => 50002,
        Slider => 50015,
        TextField => 50004,     // Edit
        ProgressBar => 50012,
        Tree => 50023,
        TreeItem => 50024,
        Table => 50036,
        ColumnHeader => 50035,  // HeaderItem
        Cell => 50029,          // DataItem
        ScrollArea => 50033,    // Pane
        Separator => 50038,
        Image => 50006,
        Link => 50005,          // Hyperlink
        TabList => 50018,       // Tab
        Tab => 50019,           // TabItem
        MenuBar => 50010,
        Menu => 50009,
        MenuItem => 50011,
        ComboBox => 50003,
        ListItem => 50007,
        Row => 50029,           // DataItem
        Dialog => 50032,        // Window
        Tooltip => 50022,
        SpinButton => 50016,    // Spinner
        ColorWell => 50025,     // Custom
    }
}

export c fn bicUiaProperty(*u8 this, i32 prop, *com.Variant out) : i32 unsafe {
    out[0] = com.Variant {};
    let e = uiaBase(this);
    let sh = e[0].sh;
    uiaLock(sh);
    let alive = sh[0].alive;
    let n0 = alive ? sh[0].index.node(e[0].id) : null;
    let focused = sh[0].index.focused();
    let root = sh[0].index.tree.root;
    uiaUnlock(sh);
    if n0 == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    let n = n0;
    let v = match int(prop) {
        30003 => com.Variant.ofI4(i32(uiaControlType(n))),                 // ControlType
        30005 => com.Variant.ofStr(n.name),                                // Name
        30008 => com.Variant.ofBool(focused == n.id),                      // HasKeyboardFocus
        30009 => com.Variant.ofBool(n.focusable || n.role == .TextField),  // IsKeyboardFocusable
        30010 => com.Variant.ofBool(!n.disabled),                          // IsEnabled
        30011 => com.Variant.ofStr("{n.id}"),                              // AutomationId
        30013 => n.description != "" ? com.Variant.ofStr(n.description) : com.Variant {},  // HelpText
        30016 => com.Variant.ofBool(true),                                 // IsControlElement
        30017 => com.Variant.ofBool(n.role != .Separator),                 // IsContentElement
        30022 => com.Variant.ofBool(false),                                // IsOffscreen
        30024 => com.Variant.ofStr("Bismuth"),                             // FrameworkId
        30045 => n.role == .TextField || n.range != null ? com.Variant.ofStr(n.value) : com.Variant {},  // Value.Value
        _ => com.Variant {},
    };
    // the root's own name, when it has none, comes from the window (the host)
    if int(prop) == 30005 && n.id == root && n.name == "" { return i32(com.S_OK); }
    out[0] = v;
    i32(com.S_OK)
}

export c fn bicUiaHost(*u8 this, **u8 out) : i32 unsafe {
    out[0] = mem.null<u8>();
    let e = uiaBase(this);
    if !uiaIsRoot(e) { return i32(com.S_OK); }
    let lib = dl.open("UIAutomationCore.dll");
    if lib == null { return i32(com.S_OK); }
    let f = lib.sym("UiaHostProviderFromHwnd");
    if mem.isNull(f) { return i32(com.S_OK); }
    core.bitcast<UiaHostFromHwnd>(f)(e[0].sh[0].hwnd, out)
}

// ---------------------------------------------------------------- IRawElementProviderFragment

// uiaFragment gives node id's element at its fragment pointer, or null.
fn uiaFragment(*UiaShared sh, u64? id, **u8 out) : i32 unsafe {
    if id == null {
        out[0] = mem.null<u8>();
        return i32(com.S_OK);
    }
    out[0] = uiaSlot(mem.cast<UiaElem>(uiaElement(sh, id)), UIA_FRAGMENT);
    i32(com.S_OK)
}

export c fn bicUiaNavigate(*u8 this, i32 dir, **u8 out) : i32 unsafe {
    let e = uiaBase(this);
    let sh = e[0].sh;
    uiaLock(sh);
    let x = sh[0].index;
    let alive = sh[0].alive;
    uiaUnlock(sh);
    let n = alive ? x.node(e[0].id) : null;
    if n == null {
        out[0] = mem.null<u8>();
        return i32(UIA_ELEMENT_NOT_AVAILABLE);
    }
    let parent = x.parentOf(n.id);
    var u64? to = null;
    match int(dir) {
        0 => { to = parent; },
        1 => {
            let i = x.indexInParent(n.id);
            let pn = parent == null ? null : x.node(parent);
            if pn != null && i >= 0 && i + 1 < pn.children.len() { to = pn.children[i + 1]; }
        },
        2 => {
            let i = x.indexInParent(n.id);
            let pn = parent == null ? null : x.node(parent);
            if pn != null && i > 0 { to = pn.children[i - 1]; }
        },
        3 => if n.children.len() > 0 { to = n.children[0]; },
        4 => if n.children.len() > 0 { to = n.children[n.children.len() - 1]; },
        _ => {},
    }
    uiaFragment(sh, to, out)
}

export c fn bicUiaRuntimeId(*u8 this, **u8 out) : i32 unsafe {
    out[0] = mem.null<u8>();
    let e = uiaBase(this);
    if uiaIsRoot(e) { return i32(com.S_OK); }     // the host window's
    let lib = dl.open("oleaut32.dll");
    if lib == null { return i32(com.E_FAIL); }
    let create = core.bitcast<SafeArrayCreateVector>(lib.sym("SafeArrayCreateVector"));
    let put = core.bitcast<SafeArrayPutElement>(lib.sym("SafeArrayPutElement"));
    let sa = create(u16(com.VT_I4), 0, 3);
    if mem.isNull(sa) { return i32(com.E_OUTOFMEMORY); }
    var [3]i32 vals = [3, i32.wrap(int(e[0].id & 4294967295)), i32.wrap(int(e[0].id >> 32))];   // UiaAppendRuntimeId, then the id
    for i in 0..3 {
        var i32 at = i32(i);
        put(sa, mem.addr(at), mem.cast<u8>(mem.addr(vals[i])));
    }
    out[0] = sa;
    i32(com.S_OK)
}

// uiaOrigin is the window's client area's top-left corner on the screen.
fn uiaOrigin(*u8 hwnd) : (f64, f64) unsafe {
    var [2]i32 pt = [0, 0];
    ClientToScreen(hwnd, mem.addr(pt));
    (f64(pt[0]), f64(pt[1]))
}

export c fn bicUiaBounds(*u8 this, *[4]f64 out) : i32 unsafe {
    out[0] = [0.0, 0.0, 0.0, 0.0];
    let e = uiaBase(this);
    let n = uiaNode(e);
    if n == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    let (ox, oy) = uiaOrigin(e[0].sh[0].hwnd);
    out[0] = [ox + f64(n.x), oy + f64(n.y), f64(n.width), f64(n.height)];
    i32(com.S_OK)
}

export c fn bicUiaEmbedded(*u8 this, **u8 out) : i32 unsafe {
    out[0] = mem.null<u8>();
    i32(com.S_OK)
}

export c fn bicUiaSetFocus(*u8 this) : i32 unsafe { uiaAsk(uiaBase(this), AccessAction.Focus, "") }

export c fn bicUiaFragmentRoot(*u8 this, **u8 out) : i32 unsafe {
    let e = uiaBase(this);
    let sh = e[0].sh;
    uiaLock(sh);
    let root = sh[0].index.tree.root;
    uiaUnlock(sh);
    out[0] = uiaSlot(mem.cast<UiaElem>(uiaElement(sh, root)), UIA_ROOT);
    i32(com.S_OK)
}

// ---------------------------------------------------------------- IRawElementProviderFragmentRoot

export c fn bicUiaFromPoint(*u8 this, f64 x, f64 y, **u8 out) : i32 unsafe {
    let e = uiaBase(this);
    let sh = e[0].sh;
    let (ox, oy) = uiaOrigin(sh[0].hwnd);
    uiaLock(sh);
    let x2 = sh[0].index;
    uiaUnlock(sh);
    uiaFragment(sh, x2.hit(f32(x - ox), f32(y - oy)), out)
}

export c fn bicUiaGetFocus(*u8 this, **u8 out) : i32 unsafe {
    let e = uiaBase(this);
    let sh = e[0].sh;
    uiaLock(sh);
    let f = sh[0].index.focused();
    let root = sh[0].index.tree.root;
    uiaUnlock(sh);
    // the root itself having the focus is answered with null
    uiaFragment(sh, f == root ? null : f, out)
}

// ---------------------------------------------------------------- patterns

export c fn bicUiaInvoke(*u8 this) : i32 unsafe { uiaAsk(uiaBase(this), AccessAction.Press, "") }

export c fn bicUiaValueSet(*u8 this, *u16 text) : i32 unsafe {
    var n = 0;
    while text[n] != 0 { n += 1; }
    uiaAsk(uiaBase(this), AccessAction.SetValue, windows.fromWide(text, n))
}

export c fn bicUiaValueGet(*u8 this, **u16 out) : i32 unsafe {
    out[0] = mem.null<u16>();
    let n = uiaNode(uiaBase(this));
    if n == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    out[0] = com.bstr(n.value);
    i32(com.S_OK)
}

export c fn bicUiaValueReadOnly(*u8 this, *i32 out) : i32 unsafe {
    let n = uiaNode(uiaBase(this));
    if n == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    out[0] = n.can(.SetValue) && !n.disabled ? 0 : 1;
    i32(com.S_OK)
}

fn uiaRange(*u8 this, *f64 out, int which) : i32 unsafe {
    out[0] = 0.0;
    let n = uiaNode(uiaBase(this));
    if n == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    let r = n.range;
    if r == null { return i32(com.S_OK); }
    out[0] = match which {
        0 => r.value,
        1 => r.max,
        2 => r.min,
        3 => r.step > 0.0 ? r.step * 10.0 : (r.max - r.min) / 10.0,
        _ => r.step,
    };
    i32(com.S_OK)
}

export c fn bicUiaRangeSet(*u8 this, f64 v) : i32 unsafe { uiaAsk(uiaBase(this), AccessAction.SetValue, "{v}") }
export c fn bicUiaRangeGet(*u8 this, *f64 out) : i32 unsafe { uiaRange(this, out, 0) }
export c fn bicUiaRangeMax(*u8 this, *f64 out) : i32 unsafe { uiaRange(this, out, 1) }
export c fn bicUiaRangeMin(*u8 this, *f64 out) : i32 unsafe { uiaRange(this, out, 2) }
export c fn bicUiaRangeLarge(*u8 this, *f64 out) : i32 unsafe { uiaRange(this, out, 3) }
export c fn bicUiaRangeSmall(*u8 this, *f64 out) : i32 unsafe { uiaRange(this, out, 4) }

export c fn bicUiaToggle(*u8 this) : i32 unsafe { uiaAsk(uiaBase(this), AccessAction.Press, "") }

export c fn bicUiaToggleState(*u8 this, *i32 out) : i32 unsafe {
    let n = uiaNode(uiaBase(this));
    if n == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    out[0] = n.checked ?? false ? 1 : 0;
    i32(com.S_OK)
}

export c fn bicUiaExpand(*u8 this) : i32 unsafe { uiaAsk(uiaBase(this), AccessAction.Expand, "") }
export c fn bicUiaCollapse(*u8 this) : i32 unsafe { uiaAsk(uiaBase(this), AccessAction.Collapse, "") }

export c fn bicUiaExpandState(*u8 this, *i32 out) : i32 unsafe {
    let n = uiaNode(uiaBase(this));
    if n == null { return i32(UIA_ELEMENT_NOT_AVAILABLE); }
    let x = n.expanded;
    out[0] = x == null ? 3 : (x ? 1 : 0);
    i32(com.S_OK)
}
