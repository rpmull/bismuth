// Accessibility on Linux: AT-SPI 2 over D-Bus, the service screen readers
// (Orca) and inspectors (Accerciser) read, for X11 and Wayland windows
// alike. std.os.dbus is the client; this side is a D-Bus server:
//
// - The first setAccessTree asks the session bus's org.a11y.Bus whether
//   accessibility is on (org.a11y.Status.IsEnabled; a reader turns it on)
//   and, once it is, for the accessibility bus's address (GetAddress).
//   AT_SPI_BUS_ADDRESS names that bus directly, as for GTK. Without
//   org.a11y.Bus (no at-spi2-core), nothing more happens.
// - On the accessibility bus the program is an application object at
//   /org/a11y/atspi/accessible/root, embedded in the desktop by the
//   registry (org.a11y.atspi.Socket.Embed). Its one child is the tree's
//   root; each node is /org/a11y/atspi/accessible/<id>.
// - Each window pump answers the calls that came in, from the last tree:
//   org.a11y.atspi.Accessible, Component, Action, Value, Text and
//   EditableText, through org.freedesktop.DBus.Properties as well.
// - Each new tree is compared with the last and the changes go out as
//   org.a11y.atspi.Event.Object signals: StateChanged (focused, checked,
//   expanded), PropertyChange (accessible-name, accessible-value),
//   ChildrenChanged, TextChanged and TextCaretMoved.
//
// Calls never block the window for long: one second at most while it
// connects, then only what is already on the socket is read.

import std.os;
import std.os.dbus;

const ATSPI_ROOT = "/org/a11y/atspi/accessible/root";
const ATSPI_PREFIX = "/org/a11y/atspi/accessible/";
const ATSPI_NULL = "/org/a11y/atspi/null";
const ATSPI_REGISTRY = "org.a11y.atspi.Registry";
const IFACE_ACCESSIBLE = "org.a11y.atspi.Accessible";
const IFACE_APPLICATION = "org.a11y.atspi.Application";
const IFACE_COMPONENT = "org.a11y.atspi.Component";
const IFACE_ACTION = "org.a11y.atspi.Action";
const IFACE_VALUE = "org.a11y.atspi.Value";
const IFACE_TEXT = "org.a11y.atspi.Text";
const IFACE_EDITABLE = "org.a11y.atspi.EditableText";
const IFACE_EVENT = "org.a11y.atspi.Event.Object";
const IFACE_PROPS = "org.freedesktop.DBus.Properties";

// AccessSys is the AT-SPI side of a window. phase: 0 not tried yet, 1
// waiting for accessibility to be turned on (watching the session bus),
// 2 serving on the accessibility bus, -1 off (no service, or it failed).
struct AccessSys {
    int phase;
    dbus.Conn? session;
    dbus.Conn? bus;
    u32 embedSerial;            // the Embed call, answered with the desktop
    str desktopName;
    str desktopPath;
    int appId;
}

fn accessSysZero() : AccessSys { AccessSys { phase: 0, session: null, bus: null, embedSerial: 0, desktopName: "", desktopPath: ATSPI_NULL, appId: 0 } }

fn accessActive(*State s) : bool unsafe { s[0].access.sys.phase == 2 }

fn accessUpdate(*State s, view AccessIndex old, bool was) unsafe {
    if s[0].access.sys.phase == 0 {
        atspiStart(s);
        return;
    }
    if s[0].access.sys.phase == 2 && was { atspiChanges(s, old); }
}

fn accessPump(*State s) unsafe {
    let ph = s[0].access.sys.phase;
    if ph == 1 { atspiWatch(s); }
    if s[0].access.sys.phase == 2 { atspiServe(s); }
}

fn accessClose(*State s) unsafe { atspiOff(s); }

fn atspiOff(*State s) unsafe {
    let b = s[0].access.sys.bus;
    if b != null { b.close(); }
    let se = s[0].access.sys.session;
    if se != null { se.close(); }
    s[0].access.sys.bus = null;
    s[0].access.sys.session = null;
    s[0].access.sys.phase = -1;
}

// atspiStart finds the accessibility bus and, when accessibility is on,
// joins it; else it watches for it to be turned on.
fn atspiStart(*State s) unsafe {
    s[0].access.sys.phase = -1;
    let direct = os.env("AT_SPI_BUS_ADDRESS") ?? "";
    if direct != "" {
        atspiJoin(s, direct);
        return;
    }
    let se = match await dbus.session(dbus.Options { timeout: 1.s }) {
        Ok(c) => c,
        Err(e) => { return; },
    };
    let enabled = match await se.getProperty("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Status", "IsEnabled") {
        Ok(v) => v.asBool() ?? false,
        Err(e) => {
            se.close();
            return;
        },
    };
    s[0].access.sys.session = se;
    if !enabled {
        let rule = dbus.Match { iface: IFACE_PROPS, member: "PropertiesChanged", path: "/org/a11y/bus" };
        match await se.addMatch(rule) {
            Ok => { s[0].access.sys.phase = 1; },
            Err(e) => atspiOff(s),
        }
        return;
    }
    atspiEnable(s);
}

// atspiWatch reads the session bus for IsEnabled turning on.
fn atspiWatch(*State s) unsafe {
    let se = s[0].access.sys.session;
    if se == null { return; }
    loop {
        let m = match await se.receive(1.ns) {
            Ok(m) => m,
            Err(e) => {
                match e {
                    Timeout => {},
                    _ => atspiOff(s),
                }
                return;
            },
        };
        if m.is(IFACE_PROPS, "PropertiesChanged") && m.body.len >= 2 && (m.body[0].asStr() ?? "") == "org.a11y.Status" {
            let on = m.body[1].get("IsEnabled");
            if on != null && (on.asBool() ?? false) {
                atspiEnable(s);
                return;
            }
        }
    }
}

fn atspiEnable(*State s) unsafe {
    let se = s[0].access.sys.session;
    if se == null { return; }
    let r = match await se.callMethod("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress", [], 1.s) {
        Ok(r) => r,
        Err(e) => {
            atspiOff(s);
            return;
        },
    };
    se.close();
    s[0].access.sys.session = null;
    atspiJoin(s, r.len > 0 ? r[0].asStr() ?? "" : "");
}

// atspiJoin connects to the accessibility bus and asks the registry to
// embed the application (answered later, in atspiServe).
fn atspiJoin(*State s, str address) unsafe {
    s[0].access.sys.phase = -1;
    if address == "" { return; }
    let b = match await dbus.connect(address, dbus.Options { timeout: 1.s }) {
        Ok(c) => c,
        Err(e) => { return; },
    };
    let me = dbus.Value.Struct([dbus.Value.Str(b.uniqueName()), dbus.Value.ObjectPath(ATSPI_ROOT)]);
    match await b.send(dbus.methodCall(ATSPI_REGISTRY, ATSPI_ROOT, "org.a11y.atspi.Socket", "Embed", [me])) {
        Ok(serial) => { s[0].access.sys.embedSerial = serial; },
        Err(e) => {
            b.close();
            return;
        },
    }
    s[0].access.sys.bus = b;
    s[0].access.sys.phase = 2;
}

// atspiServe answers what came in on the accessibility bus.
fn atspiServe(*State s) unsafe {
    let b = s[0].access.sys.bus;
    if b == null { return; }
    loop {
        let m = match await b.receive(1.ns) {
            Ok(m) => m,
            Err(e) => {
                match e {
                    Timeout => {},
                    _ => atspiOff(s),
                }
                return;
            },
        };
        if m.isReturn() && m.replySerial == s[0].access.sys.embedSerial && m.replySerial != 0 {
            if m.body.len > 0 {
                let f = m.body[0].items();
                if f.len() >= 2 {
                    s[0].access.sys.desktopName = f[0].asStr() ?? "";
                    s[0].access.sys.desktopPath = f[1].asStr() ?? ATSPI_NULL;
                }
            }
            continue;
        }
        if !m.isCall() { continue; }
        match atspiCall(s, b, m) {
            Ok(body) => { if (await b.reply(m, body)).isErr() {} },
            Err(why) => {
                let name = why.startsWith("!") ? "org.freedesktop.DBus.Error.UnknownObject" : "org.freedesktop.DBus.Error.UnknownMethod";
                if (await b.replyError(m, name, why.startsWith("!") ? why.sub(1, why.len()) : why)).isErr() {}
            },
        }
    }
}

// ---------------------------------------------------------------- references and nodes

fn atspiRef(view dbus.Conn b, str path) : dbus.Value { dbus.Value.Struct([dbus.Value.Str(b.uniqueName()), dbus.Value.ObjectPath(path)]) }

fn atspiPath(u64 id) : str { "{ATSPI_PREFIX}{id}" }

// atspiNodeRef is a node's reference; the tree's root's parent is the
// application.
fn atspiNodeRef(view dbus.Conn b, u64 id) : dbus.Value { atspiRef(b, atspiPath(id)) }

fn atspiNullRef(view dbus.Conn b) : dbus.Value { atspiRef(b, ATSPI_NULL) }

// atspiIdOf is the node a path names, or null (the root path, or not a
// node of the tree).
fn atspiIdOf(*State s, view str path) : u64? unsafe {
    if !path.startsWith(ATSPI_PREFIX) { return null; }
    let rest = path.sub(ATSPI_PREFIX.len(), path.len());
    let n = match rest.parseInt() {
        Ok(v) => v,
        Err(e) => { return null; },
    };
    let id = u64.wrap(n);
    s[0].access.index.has(id) ? id : null
}

fn atspiRole(view AccessIndex x, view AccessNode n) : u32 {
    match n.role {
        Unknown => 67,
        Window => n.id == x.tree.root ? 23 : 28,    // frame, internal frame
        Group => 39,            // panel
        Label => 29,
        Button => 43,           // push button
        CheckBox => 7,
        Slider => 51,
        TextField => 79,        // entry
        ProgressBar => 42,
        Tree => 65,
        TreeItem => 91,
        Table => 55,
        ColumnHeader => 57,     // table column header
        Cell => 56,
        ScrollArea => 49,       // scroll pane
        Separator => 50,
        Image => 27,
        Link => 88,
        TabList => 38,          // page tab list
        Tab => 37,              // page tab
        MenuBar => 34,
        Menu => 33,
        MenuItem => 35,
        ComboBox => 11,
        ListItem => 32,
        Row => 90,              // table row
        Dialog => 16,
        Tooltip => 64,
        SpinButton => 52,
        ColorWell => 9,         // color chooser
    }
}

fn atspiRoleName(view AccessIndex x, view AccessNode n) : str {
    if n.role == .Window && n.id != x.tree.root { return "internal frame"; }
    if n.role == .ColumnHeader { return "table column header"; }
    accessRoleName(n.role)
}

// atspiStates is the node's AtspiStateType bits, as GetState's two words.
fn atspiStates(view AccessIndex x, view AccessNode n) : (u32, u32) {
    var u64 bits = 0;
    let set = (int k) => { bits = bits | (u64(1) << u64(k)); };
    if !n.disabled {
        set(8);     // enabled
        set(24);    // sensitive
    }
    set(30);        // visible
    set(25);        // showing
    if n.id == x.tree.root { set(1); }      // active
    if n.focusable { set(11); }
    if x.focused() == n.id && n.id != x.tree.root { set(12); }
    let c = n.checked;
    if c != null {
        set(41);    // checkable
        if c { set(4); }
    }
    let e = n.expanded;
    if e != null {
        set(9);     // expandable
        if e { set(10); } else { set(5); }
    }
    if n.role == .TextField {
        set(7);     // editable
        set(n.multiline ? 17 : 26);     // multi line, single line
        set(11);
    }
    if n.role == .Slider { set(14); }       // horizontal
    if n.role == .Tab || n.role == .ListItem {
        set(22);    // selectable
        if n.selected { set(23); }
    }
    (u32.wrap(int(bits & 4294967295)), u32.wrap(int(bits >> 32)))
}

fn atspiInterfaces(view AccessNode n) : List<str> {
    var List<str> out = [IFACE_ACCESSIBLE, IFACE_COMPONENT];
    if atspiActions(n).len() > 0 { ref out.push(IFACE_ACTION); }
    if n.range != null { ref out.push(IFACE_VALUE); }
    if n.role == .TextField || n.role == .Label {
        ref out.push(IFACE_TEXT);
    }
    if n.role == .TextField && n.can(.SetValue) { ref out.push(IFACE_EDITABLE); }
    out
}

// atspiActions are the node's actions the Action interface lists (values
// go through Value and EditableText, focus through Component).
fn atspiActions(view AccessNode n) : List<AccessAction> {
    var out = List<AccessAction>();
    for a in n.actions {
        match a {
            SetValue => {},
            Focus => {},
            _ => { ref out.push(a); },
        }
    }
    out
}

fn atspiActionName(AccessAction a) : str {
    match a {
        Press => "click",
        Focus => "focus",
        SetValue => "set value",
        Increment => "increment",
        Decrement => "decrement",
        Expand => "expand",
        Collapse => "collapse",
    }
}

// ---------------------------------------------------------------- calls

// atspiCall answers one method call: the reply's body, or an error's text
// ("!" first for an object that isn't there).
fn atspiCall(*State s, view dbus.Conn b, view dbus.Message m) : List<dbus.Value> ! str unsafe {
    if m.iface == "org.freedesktop.DBus.Introspectable" && m.member == "Introspect" {
        return [dbus.Value.Str("<node/>")];
    }
    if m.iface == "org.freedesktop.DBus.Peer" && m.member == "Ping" { return List<dbus.Value>(); }
    if m.path == "/org/a11y/atspi/cache" && m.iface == "org.a11y.atspi.Cache" && m.member == "GetItems" {
        // no cache: readers ask each object (an empty list says so)
        return [dbus.array("((so)(so)(so)iiassusau)", List<dbus.Value>())];
    }
    if m.path == ATSPI_ROOT { return atspiAppCall(s, b, m); }
    let found = atspiIdOf(s, m.path);
    if found == null { return "!no accessible object at {m.path}"; }
    let id = found;
    let x = s[0].access.index;
    let n = x.node(id) ?? AccessNode { id: 0, role: AccessRole.Unknown };
    if m.iface == IFACE_PROPS { return atspiProps(s, b, m, x, n); }
    if m.iface == IFACE_ACCESSIBLE || m.iface == "" {
        match m.member {
            "GetChildAtIndex" => {
                let i = m.body.len() > 0 ? m.body[0].asInt() ?? -1 : -1;
                if i < 0 || i >= n.children.len() { return [atspiNullRef(b)]; }
                return [atspiNodeRef(b, n.children[i])];
            },
            "GetChildren" => {
                var List<dbus.Value> refs = List<dbus.Value>();
                for c in n.children { ref refs.push(atspiNodeRef(b, c)); }
                return [dbus.array("(so)", refs)];
            },
            "GetIndexInParent" => { return [dbus.Value.Int32(i32.wrap(id == x.tree.root ? 0 : x.indexInParent(id)))]; },
            "GetRelationSet" => { return [dbus.array("(ua(so))", List<dbus.Value>())]; },
            "GetRole" => { return [dbus.Value.Uint32(atspiRole(x, n))]; },
            "GetRoleName" => { return [dbus.Value.Str(atspiRoleName(x, n))]; },
            "GetLocalizedRoleName" => { return [dbus.Value.Str(atspiRoleName(x, n))]; },
            "GetState" => {
                let (lo, hi) = atspiStates(x, n);
                return [dbus.array("u", [dbus.Value.Uint32(lo), dbus.Value.Uint32(hi)])];
            },
            "GetAttributes" => { return [dbus.dict("s", "s", List<dbus.Entry>())]; },
            "GetApplication" => { return [atspiRef(b, ATSPI_ROOT)]; },
            "GetInterfaces" => { return [dbus.strs(atspiInterfaces(n))]; },
            _ => {},
        }
    }
    if m.iface == IFACE_COMPONENT { return atspiComponent(s, b, m, x, n); }
    if m.iface == IFACE_ACTION {
        let acts = atspiActions(n);
        let i = m.body.len() > 0 ? m.body[0].asInt() ?? -1 : -1;
        match m.member {
            "GetActions" => {
                var List<dbus.Value> out = List<dbus.Value>();
                for a in acts {
                    ref out.push(dbus.Value.Struct([dbus.Value.Str(atspiActionName(a)), dbus.Value.Str(""), dbus.Value.Str("")]));
                }
                return [dbus.array("(sss)", out)];
            },
            "GetName" => { return [dbus.Value.Str(i >= 0 && i < acts.len() ? atspiActionName(acts[i]) : "")]; },
            "GetLocalizedName" => { return [dbus.Value.Str(i >= 0 && i < acts.len() ? atspiActionName(acts[i]) : "")]; },
            "GetDescription" => { return [dbus.Value.Str("")]; },
            "GetKeyBinding" => { return [dbus.Value.Str("")]; },
            "DoAction" => {
                let ok = i >= 0 && i < acts.len() && pushAccess(s, id, acts[i], "");
                return [dbus.Value.Bool(ok)];
            },
            _ => {},
        }
    }
    if m.iface == IFACE_TEXT { return atspiText(s, m, n); }
    if m.iface == IFACE_EDITABLE {
        let t = n.value;
        var str next = t;
        match m.member {
            "SetTextContents" => { next = m.body.len() > 0 ? m.body[0].asStr() ?? "" : ""; },
            "InsertText" => {
                if m.body.len() < 2 { return "InsertText takes (isi)"; }
                let at = byteOfChar(t, m.body[0].asInt() ?? 0);
                next = "{t.sub(0, at)}{m.body[1].asStr() ?? ""}{t.sub(at, t.len())}";
            },
            "DeleteText" => {
                if m.body.len() < 2 { return "DeleteText takes (ii)"; }
                let a = byteOfChar(t, m.body[0].asInt() ?? 0);
                let e = byteOfChar(t, m.body[1].asInt() ?? 0);
                next = "{t.sub(0, a)}{t.sub(max(a, e), t.len())}";
            },
            _ => { return "no method {m.iface}.{m.member}"; },
        }
        return [dbus.Value.Bool(pushAccess(s, id, AccessAction.SetValue, next))];
    }
    "no method {m.iface}.{m.member}"
}

// atspiAppCall answers for the application object, the tree's parent.
fn atspiAppCall(*State s, view dbus.Conn b, view dbus.Message m) : List<dbus.Value> ! str unsafe {
    let x = s[0].access.index;
    let has = x.has(x.tree.root);
    if m.iface == IFACE_PROPS {
        if m.member == "Set" {
            if m.body.len() >= 3 && (m.body[1].asStr() ?? "") == "Id" { s[0].access.sys.appId = m.body[2].asInt() ?? 0; }
            return List<dbus.Value>();
        }
        let props = atspiAppProps(s, b);
        if m.member == "GetAll" { return [props.value()]; }
        if m.member == "Get" && m.body.len() >= 2 {
            let name = m.body[1].asStr() ?? "";
            for e in props.entries {
                if (e.key.asStr() ?? "") == name { return [e.value]; }
            }
            return "no property {name}";
        }
        return "no method {m.iface}.{m.member}";
    }
    match m.member {
        "GetChildAtIndex" => {
            let i = m.body.len() > 0 ? m.body[0].asInt() ?? -1 : -1;
            return [i == 0 && has ? atspiNodeRef(b, x.tree.root) : atspiNullRef(b)];
        },
        "GetChildren" => {
            var List<dbus.Value> refs = List<dbus.Value>();
            if has { ref refs.push(atspiNodeRef(b, x.tree.root)); }
            return [dbus.array("(so)", refs)];
        },
        "GetIndexInParent" => { return [dbus.Value.Int32(-1)]; },
        "GetRelationSet" => { return [dbus.array("(ua(so))", List<dbus.Value>())]; },
        "GetRole" => { return [dbus.Value.Uint32(75)]; },
        "GetRoleName" => { return [dbus.Value.Str("application")]; },
        "GetLocalizedRoleName" => { return [dbus.Value.Str("application")]; },
        "GetState" => { return [dbus.array("u", [dbus.Value.Uint32(0), dbus.Value.Uint32(0)])]; },
        "GetAttributes" => { return [dbus.dict("s", "s", List<dbus.Entry>())]; },
        "GetApplication" => { return [atspiNullRef(b)]; },
        "GetInterfaces" => { return [dbus.strs([IFACE_ACCESSIBLE, IFACE_APPLICATION])]; },
        "GetLocale" => { return [dbus.Value.Str(os.env("LANG") ?? "C")]; },
        _ => {},
    }
    "no method {m.iface}.{m.member}"
}

fn atspiAppName() : str {
    let a = os.args();
    if a.len() == 0 { return "bismuth"; }
    let p = a[0];
    let slash = p.rfind("/");
    slash == null ? p : p.sub(slash + 1, p.len())
}

fn atspiAppProps(*State s, view dbus.Conn b) : dbus.VarDict unsafe {
    let x = s[0].access.index;
    var d = dbus.VarDict.new();
    ref d.set("Name", dbus.Value.Str(atspiAppName()));
    ref d.set("Description", dbus.Value.Str(""));
    let dn = s[0].access.sys.desktopName;
    ref d.set("Parent", dbus.Value.Struct([dbus.Value.Str(dn == "" ? b.uniqueName() : dn), dbus.Value.ObjectPath(s[0].access.sys.desktopPath)]));
    ref d.set("ChildCount", dbus.Value.Int32(x.has(x.tree.root) ? 1 : 0));
    ref d.set("Locale", dbus.Value.Str(""));
    ref d.set("AccessibleId", dbus.Value.Str(""));
    ref d.set("HelpText", dbus.Value.Str(""));
    ref d.set("ToolkitName", dbus.Value.Str("Bismuth"));
    ref d.set("Version", dbus.Value.Str("1"));
    ref d.set("AtspiVersion", dbus.Value.Str("2.1"));
    ref d.set("Id", dbus.Value.Int32(i32.wrap(s[0].access.sys.appId)));
    d
}

// atspiProps answers org.freedesktop.DBus.Properties for a node.
fn atspiProps(*State s, view dbus.Conn b, view dbus.Message m, view AccessIndex x, view AccessNode n) : List<dbus.Value> ! str unsafe {
    let iface = m.body.len() > 0 ? m.body[0].asStr() ?? "" : "";
    if m.member == "Set" {
        let name = m.body.len() > 1 ? m.body[1].asStr() ?? "" : "";
        if iface == IFACE_VALUE && name == "CurrentValue" && m.body.len() > 2 {
            let v = m.body[2].asF64() ?? 0.0;
            pushAccess(s, n.id, AccessAction.SetValue, "{v}");
            return List<dbus.Value>();
        }
        return "property {iface}.{name} is read-only";
    }
    var d = dbus.VarDict.new();
    if iface == IFACE_ACCESSIBLE || iface == "" {
        let p = x.parentOf(n.id);
        ref d.set("Name", dbus.Value.Str(n.name));
        ref d.set("Description", dbus.Value.Str(n.description));
        ref d.set("Parent", p == null ? atspiRef(b, ATSPI_ROOT) : atspiNodeRef(b, p));
        ref d.set("ChildCount", dbus.Value.Int32(i32.wrap(n.children.len())));
        ref d.set("Locale", dbus.Value.Str(""));
        ref d.set("AccessibleId", dbus.Value.Str("{n.id}"));
        ref d.set("HelpText", dbus.Value.Str(""));
    }
    if iface == IFACE_ACTION || iface == "" { ref d.set("NActions", dbus.Value.Int32(i32.wrap(atspiActions(n).len()))); }
    let r = n.range;
    if (iface == IFACE_VALUE || iface == "") && r != null {
        ref d.set("MinimumValue", dbus.Value.Double(r.min));
        ref d.set("MaximumValue", dbus.Value.Double(r.max));
        ref d.set("MinimumIncrement", dbus.Value.Double(r.step));
        ref d.set("CurrentValue", dbus.Value.Double(r.value));
        ref d.set("Text", dbus.Value.Str(n.value));
    }
    if iface == IFACE_TEXT || iface == "" {
        let t = atspiTextOf(n);
        ref d.set("CharacterCount", dbus.Value.Int32(i32.wrap(t.charCount())));
        ref d.set("CaretOffset", dbus.Value.Int32(i32.wrap(n.caret < 0 ? -1 : charOfByte(t, n.caret))));
    }
    if m.member == "GetAll" { return [d.value()]; }
    if m.member == "Get" {
        let name = m.body.len() > 1 ? m.body[1].asStr() ?? "" : "";
        for e in d.entries {
            if (e.key.asStr() ?? "") == name { return [e.value]; }
        }
        return "no property {iface}.{name}";
    }
    "no method {m.iface}.{m.member}"
}

// ---------------------------------------------------------------- Component

// atspiOrigin is where the window's drawable area is on the screen, for
// screen coordinates (X11; a Wayland window can't know, so 0, 0).
fn atspiOrigin(*State s) : (int, int) unsafe {
    if s[0].sys.wayland { return (0, 0); }
    x11Origin(s)
}

fn atspiExtents(*State s, view AccessIndex x, view AccessNode n, u32 coords) : (int, int, int, int) unsafe {
    var px = int(n.x.floor());
    var py = int(n.y.floor());
    let w = int(n.width.ceil());
    let h = int(n.height.ceil());
    if coords == 0 {
        let (ox, oy) = atspiOrigin(s);
        px += ox;
        py += oy;
    } else if coords == 2 {
        let p = x.parentOf(n.id);
        if p != null {
            let pn = x.node(p);
            if pn != null {
                px -= int(pn.x.floor());
                py -= int(pn.y.floor());
            }
        }
    }
    (px, py, w, h)
}

// atspiPoint turns a point in coords into window pixels.
fn atspiPoint(*State s, view AccessIndex x, view AccessNode n, int px, int py, u32 coords) : (f32, f32) unsafe {
    if coords == 0 {
        let (ox, oy) = atspiOrigin(s);
        return (f32(px - ox), f32(py - oy));
    }
    if coords == 2 {
        let p = x.parentOf(n.id);
        let pn = p == null ? null : x.node(p);
        if pn != null { return (f32(px) + pn.x.floor(), f32(py) + pn.y.floor()); }
    }
    (f32(px), f32(py))
}

fn atspiComponent(*State s, view dbus.Conn b, view dbus.Message m, view AccessIndex x, view AccessNode n) : List<dbus.Value> ! str unsafe {
    let arg = (int i) => m.body.len() > i ? m.body[i].asInt() ?? 0 : 0;
    match m.member {
        "GetExtents" => {
            let (px, py, w, h) = atspiExtents(s, x, n, u32.wrap(arg(0)));
            return [dbus.Value.Struct([dbus.Value.Int32(i32.wrap(px)), dbus.Value.Int32(i32.wrap(py)), dbus.Value.Int32(i32.wrap(w)), dbus.Value.Int32(i32.wrap(h))])];
        },
        "GetPosition" => {
            let (px, py, w, h) = atspiExtents(s, x, n, u32.wrap(arg(0)));
            return [dbus.Value.Int32(i32.wrap(px)), dbus.Value.Int32(i32.wrap(py))];
        },
        "GetSize" => { return [dbus.Value.Int32(i32.wrap(int(n.width.ceil()))), dbus.Value.Int32(i32.wrap(int(n.height.ceil())))]; },
        "Contains" => {
            let (px, py) = atspiPoint(s, x, n, arg(0), arg(1), u32.wrap(arg(2)));
            return [dbus.Value.Bool(contains(n, px, py))];
        },
        "GetAccessibleAtPoint" => {
            let (px, py) = atspiPoint(s, x, n, arg(0), arg(1), u32.wrap(arg(2)));
            let found = x.hit(px, py);
            // only nodes inside this one
            var at = found;
            while at != null && at != n.id { at = x.parentOf(at); }
            if found == null || at == null || found == n.id { return [atspiNullRef(b)]; }
            return [atspiNodeRef(b, found)];
        },
        "GetLayer" => { return [dbus.Value.Uint32(n.id == x.tree.root ? 7 : 3)]; },
        "GetMDIZOrder" => { return [dbus.Value.Int16(0)]; },
        "GrabFocus" => { return [dbus.Value.Bool(pushAccess(s, n.id, AccessAction.Focus, ""))]; },
        "GetAlpha" => { return [dbus.Value.Double(1.0)]; },
        _ => { return [dbus.Value.Bool(false)]; },     // ScrollTo, SetExtents and the rest
    }
}

// ---------------------------------------------------------------- Text

fn atspiTextOf(view AccessNode n) : str { n.role == .TextField ? n.value : n.name }

// charOfByte is the code point index of byte offset b in t; byteOfChar
// the other way (clamped to the text).
fn charOfByte(view str t, int b) : int {
    var c = 0;
    var i = 0;
    while i < b && i < t.len() {
        let x = t.byteAt(i);
        if (x & 192) != 128 { c += 1; }
        i += 1;
    }
    c
}

fn byteOfChar(view str t, int c) : int {
    if c < 0 { return t.len(); }
    var n = 0;
    var i = 0;
    while i < t.len() {
        if (t.byteAt(i) & 192) != 128 {
            if n == c { return i; }
            n += 1;
        }
        i += 1;
    }
    t.len()
}

// codePointAt decodes the UTF-8 sequence at byte i of t.
fn codePointAt(view str t, int i) : int {
    let b = int(t.byteAt(i));
    var n = 0;
    var cp = b;
    if b >= 240 { n = 3; cp = b & 7; } else if b >= 224 { n = 2; cp = b & 15; } else if b >= 192 { n = 1; cp = b & 31; }
    for k in 1..=n {
        if i + k < t.len() { cp = (cp << 6) | (int(t.byteAt(i + k)) & 63); }
    }
    cp
}

fn atspiText(*State s, view dbus.Message m, view AccessNode n) : List<dbus.Value> ! str unsafe {
    let t = atspiTextOf(n);
    let arg = (int i) => m.body.len() > i ? m.body[i].asInt() ?? 0 : 0;
    match m.member {
        "GetText" => {
            let a = byteOfChar(t, arg(0));
            let e = byteOfChar(t, arg(1));
            return [dbus.Value.Str(e > a ? t.sub(a, e) : "")];
        },
        "GetCharacterAtOffset" => {
            let a = byteOfChar(t, arg(0));
            if a >= t.len() { return [dbus.Value.Int32(0)]; }
            return [dbus.Value.Int32(i32.wrap(codePointAt(t, a)))];
        },
        "GetStringAtOffset" => {
            // a character (granularity 0), else the line holding the offset
            let at = byteOfChar(t, arg(0));
            if m.body.len() > 1 && (m.body[1].asInt() ?? 3) == 0 {
                let e = byteOfChar(t, arg(0) + 1);
                return [dbus.Value.Str(t.sub(at, e)), dbus.Value.Int32(i32.wrap(arg(0))), dbus.Value.Int32(i32.wrap(charOfByte(t, e)))];
            }
            var a = at;
            while a > 0 && t.byteAt(a - 1) != 10 { a -= 1; }
            var e = at;
            while e < t.len() && t.byteAt(e) != 10 { e += 1; }
            if e < t.len() { e += 1; }
            return [dbus.Value.Str(t.sub(a, e)), dbus.Value.Int32(i32.wrap(charOfByte(t, a))), dbus.Value.Int32(i32.wrap(charOfByte(t, e)))];
        },
        "SetCaretOffset" => { return [dbus.Value.Bool(false)]; },
        "GetNSelections" => { return [dbus.Value.Int32(0)]; },
        "GetAttributeRun" => { return [dbus.dict("s", "s", List<dbus.Entry>()), dbus.Value.Int32(0), dbus.Value.Int32(i32.wrap(t.charCount()))]; },
        "GetDefaultAttributes" => { return [dbus.dict("s", "s", List<dbus.Entry>())]; },
        "GetDefaultAttributeSet" => { return [dbus.dict("s", "s", List<dbus.Entry>())]; },
        _ => {},
    }
    "no method {m.iface}.{m.member}"
}

// ---------------------------------------------------------------- events

fn atspiEmit(view dbus.Conn b, u64 id, str member, str detail, int d1, int d2, dbus.Value data) {
    let List<dbus.Value> body = [dbus.Value.Str(detail), dbus.Value.Int32(i32.wrap(d1)), dbus.Value.Int32(i32.wrap(d2)), dbus.variant(data), dbus.dict("s", "v", List<dbus.Entry>())];
    if (await b.emit(atspiPath(id), IFACE_EVENT, member, body)).isErr() {}
}

// atspiChanges tells the bus what differs between the last tree and this one.
fn atspiChanges(*State s, view AccessIndex old) unsafe {
    let b0 = s[0].access.sys.bus;
    if b0 == null { return; }
    let b = b0;
    let x = s[0].access.index;
    let none = dbus.Value.Int32(0);
    for n in x.tree.nodes {
        let o = old.node(n.id);
        if o == null { continue; }
        if o.name != n.name { atspiEmit(b, n.id, "PropertyChange", "accessible-name", 0, 0, dbus.Value.Str(n.name)); }
        let r = n.range;
        let ro = o.range;
        if r != null && (ro == null || ro.value != r.value) {
            atspiEmit(b, n.id, "PropertyChange", "accessible-value", 0, 0, dbus.Value.Double(r.value));
        }
        let c = n.checked;
        if c != null && (o.checked ?? !c) != c { atspiEmit(b, n.id, "StateChanged", "checked", c ? 1 : 0, 0, none); }
        let e = n.expanded;
        if e != null && (o.expanded ?? !e) != e { atspiEmit(b, n.id, "StateChanged", "expanded", e ? 1 : 0, 0, none); }
        if n.role == .TextField && o.value != n.value { atspiTextChanged(b, n.id, o.value, n.value); }
        if n.role == .TextField && n.caret >= 0 && (o.caret != n.caret || o.value != n.value) {
            atspiEmit(b, n.id, "TextCaretMoved", "", charOfByte(n.value, n.caret), 0, none);
        }
        if o.children != n.children {
            for i, c2 in o.children {
                if !n.children.contains(c2) { atspiEmit(b, n.id, "ChildrenChanged", "remove", i, 0, atspiNodeRef(b, c2)); }
            }
            for i, c2 in n.children {
                if !o.children.contains(c2) { atspiEmit(b, n.id, "ChildrenChanged", "add", i, 0, atspiNodeRef(b, c2)); }
            }
        }
    }
    let was = old.focused();
    let now = x.focused();
    if was != now {
        if old.has(was) && x.has(was) && was != x.tree.root { atspiEmit(b, was, "StateChanged", "focused", 0, 0, none); }
        if now != x.tree.root { atspiEmit(b, now, "StateChanged", "focused", 1, 0, none); }
    }
}

// atspiTextChanged reports an edit as the text deleted and inserted
// between what the two versions share at the start and the end.
fn atspiTextChanged(view dbus.Conn b, u64 id, view str a, view str t) {
    var p = 0;
    while p < a.len() && p < t.len() && a.byteAt(p) == t.byteAt(p) { p += 1; }
    while p > 0 && p < a.len() && (a.byteAt(p) & 192) == 128 { p -= 1; }
    var q = 0;
    while q < a.len() - p && q < t.len() - p && a.byteAt(a.len() - 1 - q) == t.byteAt(t.len() - 1 - q) { q += 1; }
    while q > 0 && (a.byteAt(a.len() - q) & 192) == 128 { q -= 1; }
    let at = charOfByte(a, p);
    let gone = a.sub(p, a.len() - q);
    let added = t.sub(p, t.len() - q);
    if gone != "" { atspiEmit(b, id, "TextChanged", "delete", at, gone.charCount(), dbus.Value.Str(gone)); }
    if added != "" { atspiEmit(b, id, "TextChanged", "insert", at, added.charCount(), dbus.Value.Str(added)); }
}
