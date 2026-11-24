// AT-SPI: a std.ui window's accessibility tree read and driven over D-Bus
// as a screen reader would. Run under Xvfb inside dbus-run-session by
// tools/ci/check-gui.sh (output in access_linux.out): the session bus
// stands in for the accessibility bus (AT_SPI_BUS_ADDRESS), so no
// at-spi2-core is needed, and the registry's Embed goes unanswered. A
// task plays the screen reader on its own connection while the main
// thread runs the GUI's frames: it finds the application object, walks
// the tree (roles, names, states, values, extents), then clicks a check
// box (Action.DoAction), sets a slider (Value.CurrentValue), types into a
// field (EditableText.SetTextContents), focuses it (Component.GrabFocus)
// and hears the focus event, and opens a tree node (DoAction "expand"),
// each time reading back what the GUI did in its next frames.
import std.os;
import std.os.dbus;
import std.window;
import std.ui;
import std.time;

const ROOT = "/org/a11y/atspi/accessible/root";
const ACC = "org.a11y.atspi.Accessible";

struct Reader {
    dbus.Conn bus;
    str app;            // the GUI's unique name
    List<str> log;
}

fn say(ref Reader r, str line) { ref r.log.push(line); }

async fn call(view Reader r, str path, str iface, str member, List<dbus.Value> args = []) : List<dbus.Value> ! dbus.DbusError {
    await r.bus.callMethod(r.app, path, iface, member, args, 2.s)
}

async fn prop(view Reader r, str path, str iface, str name) : dbus.Value ! dbus.DbusError {
    await r.bus.getProperty(r.app, path, iface, name)
}

fn pathOf(view dbus.Value ref2) : str {
    let f = ref2.items();
    f.len() >= 2 ? f[1].asStr() ?? "" : ""
}

async fn states(view Reader r, str path) : u64 ! dbus.DbusError {
    let s = await call(r, path, ACC, "GetState")?;
    let w = s[0].items();
    u64(w[0].asU32() ?? 0) | (u64(w[1].asU32() ?? 0) << 32)
}

fn has(u64 bits, int k) : bool { (bits & (u64(1) << u64(k))) != 0 }

// walk prints the tree under path: role, name, value and a few states.
async fn walk(ref Reader r, str path, int depth) : List<str> ! dbus.DbusError {
    let role = (await call(r, path, ACC, "GetRoleName")?)[0].asStr() ?? "";
    let name = (await prop(r, path, ACC, "Name")?).asStr() ?? "";
    let ifaces = (await call(r, path, ACC, "GetInterfaces")?)[0].asStrs() ?? List<str>();
    let st = await states(r, path)?;
    var line = "{"  ".repeat(depth)}{role} {name:?}";
    if ifaces.contains("org.a11y.atspi.Value") {
        let v = (await prop(r, path, "org.a11y.atspi.Value", "CurrentValue")?).asF64() ?? -1.0;
        let hi = (await prop(r, path, "org.a11y.atspi.Value", "MaximumValue")?).asF64() ?? -1.0;
        line = "{line} value {v} of {hi}";
    }
    if ifaces.contains("org.a11y.atspi.Text") && role == "entry" {
        let t = (await call(r, path, "org.a11y.atspi.Text", "GetText", [dbus.Value.Int32(0), dbus.Value.Int32(-1)])?)[0].asStr() ?? "";
        line = "{line} text {t:?}";
    }
    if ifaces.contains("org.a11y.atspi.Action") {
        let acts = (await call(r, path, "org.a11y.atspi.Action", "GetActions")?)[0].items();
        var List<str> names = List<str>();
        for a in acts { ref names.push(a.items()[0].asStr() ?? ""); }
        line = "{line} actions {names}";
    }
    if has(st, 41) { line = "{line} checked={has(st, 4)}"; }
    if has(st, 9) { line = "{line} expanded={has(st, 10)}"; }
    if has(st, 7) { line = "{line} editable"; }
    say(ref r, line);
    var List<str> found = [path];
    let kids = (await call(r, path, ACC, "GetChildren")?)[0].items();
    for k in kids {
        let more = await walk(ref r, pathOf(k), depth + 1)?;
        for p in more { ref found.push(p); }
    }
    found
}

// find is the first path under the tree whose name is name.
async fn find(view Reader r, view List<str> paths, str name) : str ! dbus.DbusError {
    for p in paths {
        if ((await prop(r, p, ACC, "Name")?).asStr() ?? "") == name { return p; }
    }
    ""
}

// until asks check every 20 ms, two seconds at most, while the GUI runs
// its frames.
async fn until(fn() : bool ! dbus.DbusError check) : bool ! dbus.DbusError {
    for i in 0..100 {
        if check()? { return true; }
        sleep(20.ms);
    }
    false
}

async fn read() : List<str> ! dbus.DbusError {
    let bus = await dbus.session()?;
    var r = Reader { bus: bus, app: "", log: List<str>() };
    // the application: the one connection with an AT-SPI root
    for i in 0..100 {
        for n in await bus.listNames()? {
            if !n.startsWith(":") || n == bus.uniqueName() { continue; }
            let ok = await bus.callMethod(n, ROOT, ACC, "GetChildren", [], 1.s);
            if ok.isOk() && (ok.or(List<dbus.Value>()))[0].items().len() > 0 { r.app = n; }
        }
        if r.app != "" { break; }
        sleep(20.ms);
    }
    if r.app == "" { return ["no application on the bus"]; }
    say(ref r, "application role {(await call(r, ROOT, ACC, "GetRoleName")?)[0].asStr() ?? ""}, toolkit {(await prop(r, ROOT, "org.a11y.atspi.Application", "ToolkitName")?).asStr() ?? ""}, children {(await prop(r, ROOT, ACC, "ChildCount")?).asInt() ?? -1}");
    let frame = pathOf((await call(r, ROOT, ACC, "GetChildAtIndex", [dbus.Value.Int32(0)])?)[0]);
    let paths = await walk(ref r, frame, 0)?;

    let parent = pathOf(await prop(r, frame, ACC, "Parent")?);
    say(ref r, "frame's parent is the application: {parent == ROOT}");
    let save = await find(r, paths, "Save")?;
    let ext = (await call(r, save, "org.a11y.atspi.Component", "GetExtents", [dbus.Value.Uint32(1)])?)[0].items();
    let (bx, by) = ((ext[0].asInt() ?? 0) + 2, (ext[1].asInt() ?? 0) + 2);
    let at = (await call(r, frame, "org.a11y.atspi.Component", "GetAccessibleAtPoint", [dbus.Value.Int32(i32.wrap(bx)), dbus.Value.Int32(i32.wrap(by)), dbus.Value.Uint32(1)])?)[0];
    say(ref r, "Save is {(ext[2].asInt() ?? 0) > 0}x{(ext[3].asInt() ?? 0) > 0} pixels, and the node at its corner: {pathOf(at) == save}");

    let check = await find(r, paths, "Sound")?;
    say(ref r, "DoAction click on Sound: {(await call(r, check, "org.a11y.atspi.Action", "DoAction", [dbus.Value.Int32(0)])?)[0].asBool() ?? false}");
    say(ref r, "Sound checked after: {await until(() => { let s = await states(r, check)?; has(s, 4) })?}");

    let slider = await find(r, paths, "Volume")?;
    await r.bus.setProperty(r.app, slider, "org.a11y.atspi.Value", "CurrentValue", dbus.Value.Double(7.0))?;
    say(ref r, "Volume set to 7: {await until(() => ((await prop(r, slider, "org.a11y.atspi.Value", "CurrentValue")?).asF64() ?? 0.0) == 7.0)?}");

    let field = await find(r, paths, "Name")?;
    await r.bus.addMatch(dbus.Match { iface: "org.a11y.atspi.Event.Object", sender: r.app })?;
    let typed = (await call(r, field, "org.a11y.atspi.EditableText", "SetTextContents", [dbus.Value.Str("hello")])?)[0].asBool() ?? false;
    say(ref r, "SetTextContents: {typed}, text after: {await until(() => ((await call(r, field, "org.a11y.atspi.Text", "GetText", [dbus.Value.Int32(0), dbus.Value.Int32(-1)])?)[0].asStr() ?? "") == "hello")?}");
    let ev = await r.bus.waitSignal(dbus.Match { iface: "org.a11y.atspi.Event.Object", member: "TextChanged", path: field }, 2.s)?;
    say(ref r, "TextChanged {ev.body[0].asStr() ?? ""} at {ev.body[1].asInt() ?? -1}, {ev.body[2].asInt() ?? -1} characters");
    say(ref r, "GrabFocus: {(await call(r, field, "org.a11y.atspi.Component", "GrabFocus")?)[0].asBool() ?? false}");
    let fe = await r.bus.waitSignal(dbus.Match { iface: "org.a11y.atspi.Event.Object", member: "StateChanged", path: field }, 2.s)?;
    say(ref r, "StateChanged {fe.body[0].asStr() ?? ""} {fe.body[1].asInt() ?? -1}, focused state: {has(await states(r, field)?, 12)}");

    let node = await find(r, paths, "Details")?;
    say(ref r, "DoAction expand on Details: {(await call(r, node, "org.a11y.atspi.Action", "DoAction", [dbus.Value.Int32(1)])?)[0].asBool() ?? false}");
    say(ref r, "Details has a child after: {await until(() => ((await prop(r, node, ACC, "ChildCount")?).asInt() ?? 0) == 1)?}");
    let kid = pathOf((await call(r, node, ACC, "GetChildAtIndex", [dbus.Value.Int32(0)])?)[0]);
    say(ref r, "its child: {(await prop(r, kid, ACC, "Name")?).asStr() ?? ""}");
    say(ref r, "unknown object: {(await r.bus.callMethod(r.app, "/org/a11y/atspi/accessible/12345", ACC, "GetRole", [], 2.s)).isErr()}");
    r.log
}

fn main() {
    let addr = os.env("DBUS_SESSION_BUS_ADDRESS") ?? "";
    if addr == "" {
        print("skip: no session bus (run under dbus-run-session)");
        return;
    }
    os.setEnv("AT_SPI_BUS_ADDRESS", addr);
    let w = window.open({ title: "Bismuth access test", width: 400, height: 300 }).expect("open");
    let gui = ui.new();
    gui.bindWindow(w);
    gui.setAccessName("Bismuth access test");
    var sound = false;
    var volume = 3;
    var name = "ab";
    var saves = 0;
    let reader = spawn read();
    while !reader.done() {
        for e in w { gui.feed(e); }
        gui.beginFrame(w.width(), w.height());
        if gui.beginWindow("Settings", ui.Rect.new(10.0, 10.0, 360.0, 260.0)) {
            gui.label("Audio");
            if gui.button("Save") { saves += 1; }
            gui.checkbox("Sound", ref sound);
            gui.sliderInt("Volume", ref volume, 0, 10);
            gui.textField("Name", ref name);
            if gui.treeNode("Details") {
                gui.label("Version 1");
                gui.treePop();
            }
            gui.endWindow();
        }
        gui.endFrame();
        time.sleep(5.ms);
    }
    match await reader {
        Ok(lines) => { for l in lines { print(l); } },
        Err(e) => print("reader failed: {e}"),
    }
    print("the GUI's values: sound {sound}, volume {volume}, name {name:?}, editing {gui.wantsTextInput()}");
    w.close();
}
