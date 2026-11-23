// std.desktop.windowstate: save and load a window's place under a
// config folder of the test's own (XDG_CONFIG_HOME, APPDATA and HOME all
// point into a temporary folder), the file in Tauri's .window-state.json
// shape, other labels and members kept, a file Tauri wrote while the
// window was maximized, fit's minimum size, and bad app ids.
import std.desktop;
import std.desktop.windowstate;
import std.encoding.json;
import std.io.fs;
import std.os;
import std.webview;

const APP = "dev.bismuth.test-windowstate";

fn same(view webview.Geometry? a, view webview.Geometry b) : bool {
    if a == null { return false; }
    a.x == b.x && a.y == b.y && a.width == b.width && a.height == b.height && a.maximized == b.maximized
}

fn main() {
    let tmp = "{os.currentDir().expect("currentDir")}{desktop.SEP}desktop_windowstate.tmp";
    fs.removeAll(tmp).or({});
    fs.makeDirAll(tmp).expect("temp folder");
    os.setEnv("XDG_CONFIG_HOME", tmp);
    os.setEnv("APPDATA", tmp);
    os.setEnv("HOME", tmp);
    assert(desktop.configDir(APP).startsWith(tmp), "the config folder is under the temporary one: {desktop.configDir(APP)}");
    print("state file: {desktop.baseName(windowstate.stateFile(APP))}");

    // nothing saved yet
    assert(windowstate.load(APP) == null, "nothing saved yet");
    print("before saving: nothing");

    // a round trip, and a second label beside it
    let main = webview.Geometry { x: 40, y: 30, width: 640, height: 480 };
    let tools = webview.Geometry { x: 60, y: 50, width: 320, height: 240, maximized: true };
    windowstate.save(APP, "main", main).expect("save main");
    windowstate.save(APP, "tools", tools).expect("save tools");
    assert(same(windowstate.load(APP), main), "main loads back");
    assert(same(windowstate.load(APP, "tools"), tools), "tools loads back");
    assert(windowstate.load(APP, "missing") == null, "a label never saved");
    print("round trip: main and tools load back");

    // the file is Tauri's shape: one object per label, every field Tauri reads
    let doc = json.parse(fs.readText(windowstate.stateFile(APP)).expect("read the state file")).expect("the state file is JSON");
    print("labels: {doc.keys()}");
    print("main's fields: {doc.get("main")?.keys() ?? []}");
    assert((doc.get("tools")?.get("maximized")?.bool() ?? false), "tools is maximized");
    assert((doc.get("main")?.get("prev_x")?.int() ?? 0) == 40, "prev_x");

    // saving again replaces main and keeps everything else (a member of
    // another program's label, and fields unknown here)
    var d2 = doc;
    var extra = json.object();
    ref extra.set("width", json.Value.Int(100));
    ref extra.set("height", json.Value.Int(100));
    ref extra.set("x", json.Value.Int(0));
    ref extra.set("y", json.Value.Int(0));
    ref extra.set("foo", json.Value.Str("kept"));
    ref d2.set("other", extra);
    fs.write(windowstate.stateFile(APP), json.stringify(d2)).expect("write the state file");
    let moved = webview.Geometry { x: 41, y: 31, width: 641, height: 481 };
    windowstate.save(APP, "main", moved).expect("save main again");
    let doc2 = json.parse(fs.readText(windowstate.stateFile(APP)).expect("read again")).expect("JSON again");
    print("labels after saving main again: {doc2.keys()}");
    assert((doc2.get("other")?.get("foo")?.str() ?? "") == "kept", "another label's members are kept");
    assert(same(windowstate.load(APP), moved), "main moved");
    assert(!fs.exists("{windowstate.stateFile(APP)}.tmp"), "no temporary file left");

    // a file Tauri wrote while the window was maximized: x and y are the
    // monitor's corner, prev_x and prev_y where the window was
    let tauri = "{tmp}{desktop.SEP}tauri.json";
    fs.write(tauri, "\{\"main\":\{\"width\":1320,\"height\":860,\"x\":-8,\"y\":-8,\"prev_x\":200,\"prev_y\":120,\"maximized\":true,\"visible\":true,\"decorated\":false,\"fullscreen\":false\}\}").expect("write tauri.json");
    let fromTauri = windowstate.loadFrom(tauri, "main");
    assert(same(fromTauri, webview.Geometry { x: 200, y: 120, width: 1320, height: 860, maximized: true }), "Tauri's maximized window: {fromTauri}");
    windowstate.saveTo(tauri, "main", webview.Geometry { x: 10, y: 20, width: 800, height: 600 }).expect("save into tauri.json");
    let t2 = json.parse(fs.readText(tauri).expect("read tauri.json")).expect("tauri.json is JSON");
    assert((t2.get("main")?.get("decorated")?.bool() ?? true) == false, "decorated is kept");
    print("Tauri's file: read with prev_x and prev_y, decorated kept");

    // a broken file is no saved state, and saving replaces it
    fs.write(windowstate.stateFile(APP), "\{ not json").expect("break the file");
    assert(windowstate.load(APP) == null, "a broken file");
    windowstate.save(APP, "main", main).expect("save over a broken file");
    assert(same(windowstate.load(APP), main), "saved over a broken file");
    print("broken file: replaced");

    // fit keeps a restored window usable
    let tiny = windowstate.fit(webview.Geometry { x: 5, y: 5, width: 10, height: 0 });
    print("fit 10x0: {tiny.width}x{tiny.height}");

    // bad app ids
    assert(windowstate.load("../escape") == null, "a bad app id loads nothing");
    assert(windowstate.save("../escape", "main", main).isErr(), "a bad app id saves nothing");
    assert(!desktop.validAppId("") && !desktop.validAppId("a/b") && !desktop.validAppId(".hidden") && desktop.validAppId("dev.phosphorus.sulfur"), "validAppId");
    print("bad app ids refused");

    fs.removeAll(tmp).expect("remove the temporary folder");
}
