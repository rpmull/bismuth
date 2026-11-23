// windowstate: a window's place (position, size, maximized) kept across
// runs, as Tauri's window-state plugin keeps it: a JSON file named
// .window-state.json in the app's config folder (desktop.configDir:
// $XDG_CONFIG_HOME/<appId>, %APPDATA%\<appId>, ~/Library/Application
// Support/<appId>), one member per window label, each with Tauri's fields
// (width, height, x, y, prev_x, prev_y, maximized, visible, decorated,
// fullscreen). An app moving from Tauri keeps its users' saved places,
// and the other labels in the file are kept as they are.
//
//     let w = app.open({ title: "demo", url: url, visible: false })?;
//     var place = windowstate.track(w, "dev.example.demo");   // restores it
//     w.show();
//     app.run(e => {
//         ref place.handle(e);                // saves on CloseRequested, and while moving
//         match e {
//             CloseRequested(w) => w.destroy(),
//             _ => {},
//         }
//     });
//
// Or by hand: load(appId, label) gives the saved webview.Geometry (fitted
// onto the screen with fit), w.setGeometry(g) puts the window there, and
// save(appId, label, w.geometry()) writes it.
//
// Sizes and positions are std.webview's logical pixels. Tauri writes
// physical pixels, so a file Tauri wrote on a display scaled above 100%
// reads back larger by that scale, once (the next save writes logical
// pixels).

import std.encoding.json;
import std.io.fs;
import std.time;
import std.webview;
import std.desktop;

const FILE_NAME = ".window-state.json";

// MIN_WIDTH and MIN_HEIGHT are the smallest size fit restores.
const MIN_WIDTH = 160;
const MIN_HEIGHT = 120;

enum StateError {
    BadAppId(str id),
    Io(str why),
}

// num reads an integer member (0 when missing or not a number).
fn num(view json.Value o, view str key) : int { o.get(key)?.int() ?? 0 }

fn flag(view json.Value o, view str key, bool dflt) : bool { o.get(key)?.bool() ?? dflt }

// stateFile is the file appId's window places are kept in.
fn stateFile(view str appId) : str { "{desktop.configDir(appId)}{desktop.SEP}{FILE_NAME}" }

// load is the geometry saved for the window labelled label, fitted onto
// the screen (fit); null when none was saved, or the file is unreadable.
fn load(str appId, str label = "main") : webview.Geometry? {
    if !desktop.validAppId(appId) { return null; }
    let g = loadFrom(stateFile(appId), label);
    g == null ? null : fit(g)
}

// loadFrom reads label's geometry from a state file as it is (not fitted).
fn loadFrom(str path, str label) : webview.Geometry? {
    let text = fs.readText(path).or("");
    if text.isEmpty() { return null; }
    let doc = json.parse(text).or(json.Value.Null);
    let m = doc.get(label);
    if m == null || !m.isObject() { return null; }
    let width = num(m, "width");
    let height = num(m, "height");
    if width <= 0 || height <= 0 { return null; }
    // Tauri writes the monitor's corner in x, y while maximized; prev_x and
    // prev_y keep where the window was before
    let maximized = flag(m, "maximized", false);
    let x = maximized && m.get("prev_x") != null ? num(m, "prev_x") : num(m, "x");
    let y = maximized && m.get("prev_y") != null ? num(m, "prev_y") : num(m, "y");
    webview.Geometry { x: x, y: y, width: width, height: height, maximized: maximized }
}

// save writes g as label's place in appId's state file (made with its
// folder when missing), keeping the file's other members.
fn save(str appId, str label, webview.Geometry g) : void ! StateError {
    if !desktop.validAppId(appId) { return StateError.BadAppId(appId); }
    let dir = desktop.configDir(appId);
    match fs.makeDirAll(dir) {
        Ok => {},
        Err(e) => { return StateError.Io("{dir}: {e}"); },
    }
    saveTo(stateFile(appId), label, g)
}

// saveTo writes label's geometry into the state file at path, through a
// temporary file renamed over it, so a crash never leaves half a file.
fn saveTo(str path, str label, webview.Geometry g) : void ! StateError {
    if g.width <= 0 || g.height <= 0 { return; }
    var doc = json.parse(fs.readText(path).or("")).or(json.object());
    if !doc.isObject() { doc = json.object(); }
    // the member keeps fields it has that Tauri has (visible, decorated,
    // fullscreen) and others it may have; Tauri needs every one of its own
    var v = doc.get(label) ?? json.object();
    if !v.isObject() { v = json.object(); }
    ref v.set("width", json.Value.Int(g.width));
    ref v.set("height", json.Value.Int(g.height));
    ref v.set("x", json.Value.Int(g.x));
    ref v.set("y", json.Value.Int(g.y));
    ref v.set("prev_x", json.Value.Int(g.x));
    ref v.set("prev_y", json.Value.Int(g.y));
    ref v.set("maximized", json.Value.Bool(g.maximized));
    ref v.set("visible", json.Value.Bool(flag(v, "visible", true)));
    ref v.set("decorated", json.Value.Bool(flag(v, "decorated", true)));
    ref v.set("fullscreen", json.Value.Bool(flag(v, "fullscreen", false)));
    ref doc.set(label, v);
    let tmp = "{path}.tmp";
    match fs.write(tmp, json.stringify(doc)) {
        Ok => {},
        Err(e) => { return StateError.Io("{tmp}: {e}"); },
    }
    match fs.rename(tmp, path) {
        Ok => {},
        Err(e) => {
            fs.remove(tmp).or({});
            return StateError.Io("{path}: {e}");
        },
    }
}

// fit keeps a restored geometry usable: at least MIN_WIDTH by MIN_HEIGHT,
// and, where the OS says where its screens are (Windows: the virtual
// screen), no larger than them and with the window's top-left corner on
// them; on Linux a negative position becomes 0 (macOS, whose screens
// left of or above the main one have negative coordinates, and which
// keeps a window on a screen itself, leaves it).
fn fit(webview.Geometry g) : webview.Geometry {
    var r = g;
    r.width = max(r.width, MIN_WIDTH);
    r.height = max(r.height, MIN_HEIGHT);
    let b = screenBounds();
    if b == null {
        if CLAMP_NEGATIVE {
            r.x = max(r.x, 0);
            r.y = max(r.y, 0);
        }
        return r;
    }
    let (bx, by, bw, bh) = b;
    r.width = min(r.width, max(bw, MIN_WIDTH));
    r.height = min(r.height, max(bh, MIN_HEIGHT));
    // keep the title bar's first 100 by 40 pixels on the screens
    r.x = clamp(r.x, bx, max(bx, bx + bw - 100));
    r.y = clamp(r.y, by, max(by, by + bh - 40));
    r
}

// Tracker keeps one window's place saved: track restores it, handle saves
// it when the window is asked to close and, at most every two seconds,
// while it moves or resizes.
struct Tracker {
    str appId;
    str label;
    webview.Window window;
    priv int lastSave = 0;
    priv bool dirty = false;

    // handle takes each event of the App's run loop.
    fn handle(ref self, view webview.Event e) {
        match e {
            Moved(w, x, y) => if w == self.window { ref self.changed(); },
            Resized(w, width, height) => if w == self.window { ref self.changed(); },
            CloseRequested(w) => if w == self.window { ref self.save(); },
            _ => {},
        }
    }

    // save writes the window's place now (a failure is dropped: a lost
    // place is not worth stopping the app for).
    fn save(ref self) {
        if self.window.isDestroyed() { return; }
        save(self.appId, self.label, self.window.geometry()).or({});
        self.lastSave = time.unixMillis();
        self.dirty = false;
    }

    // flush saves if a change is not saved yet.
    fn flush(ref self) { if self.dirty { ref self.save(); } }

    priv fn changed(ref self) {
        self.dirty = true;
        if time.unixMillis() - self.lastSave >= 2000 { ref self.save(); }
    }
}

// track restores the window's saved place (if any) and returns a Tracker
// that keeps it saved.
fn track(webview.Window w, str appId, str label = "main") : Tracker {
    let g = load(appId, label);
    if g != null { w.setGeometry(g); }
    Tracker { appId: appId, label: label, window: w, lastSave: time.unixMillis() }
}
