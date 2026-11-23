// dialog: the system's file and folder pickers and message boxes, as
// Tauri's dialog plugin gives them.
//
//     let files = dialog.openFile({ title: "Open", filters: [{ name: "Images", extensions: ["png", "jpg"] }], multiple: true, parent: w })?;
//     if files.isEmpty() { return; }                  // cancelled
//     let dir = dialog.openFolder({ directory: home })?;
//     let to = dialog.saveFile({ fileName: "report.pdf" })?;   // str? (null: cancelled)
//     dialog.message("Saved", "The report is saved.", .Info)?;
//     if dialog.confirm("Delete", "Delete 3 files?", .Warning)? { ... }   // OK or Cancel
//     if dialog.ask("Update", "Install the update now?", .Info, w)? { ... }   // Yes or No, over w
//
// Every call blocks until the user answers. Call them on the UI thread
// (in a webview.App's event handler, or main before run()): the dialog
// is modal to its parent, a webview.Window (Options.parent, or the
// message boxes' last argument), or with none to the active window of
// that thread, and the windows keep repainting while it is up on Windows
// and macOS. From a task, wrap the call in blocking(() => ...) so a
// scheduler worker thread is not held.
//
// Per OS:
// - Windows: IFileOpenDialog and IFileSaveDialog (FOS_PICKFOLDERS for
//   folders) with the thread in a single-threaded COM apartment, and
//   MessageBoxW; owned by the parent's HWND, else the thread's active
//   window.
// - macOS: NSOpenPanel, NSSavePanel and NSAlert, run modally; with a
//   parent, as a sheet on its NSWindow.
// - Linux: the xdg-desktop-portal FileChooser (OpenFile, SaveFile) over
//   the session bus, which works in Flatpak and Snap sandboxes and shows
//   the desktop's own chooser; else zenity, else kdialog, else GTK 3's
//   GtkFileChooserNative when libgtk-3 can be loaded. Message boxes use
//   zenity, kdialog or a GtkMessageDialog, and are printed to stderr when
//   none is there (confirm and ask then answer false). A parent on X11
//   is the portal's parent_window ("x11:<id>"), zenity's and kdialog's
//   --attach, and the GTK dialog's transient parent; on Wayland only the
//   GTK dialog has one (exporting a surface for the portal is not done).
//
// Filters are a name and extensions without the dot ("png"); "*" matches
// every file.

import std.io.fs;
import std.os;
import std.os.dbus;
import std.desktop;
import std.webview;

enum DialogError {
    Unavailable(str why),   // no way to show a dialog here (no portal, helper or GUI library; no display)
    Failed(str why),
}

enum Level { Info, Warning, Error }

struct Filter {
    str name;
    List<str> extensions;   // without the dot; "*" for any
}

struct Options {
    str title = "";
    str directory = "";         // the folder it opens in; "": the system's choice
    str fileName = "";          // saveFile: the name it suggests
    List<Filter> filters = [];
    bool multiple = false;      // openFile: more than one file
    webview.Window? parent = null;  // the window the dialog belongs to; null: the thread's active one
}

enum Mode { OpenFile, OpenFolder, SaveFile }

// openFile asks for files to open: their paths, or none when cancelled.
fn openFile(Options o = {}) : List<str> ! DialogError { sysPick(Mode.OpenFile, o) }

// openFolder asks for a folder (several with o.multiple where the
// system allows it): their paths, or none when cancelled.
fn openFolder(Options o = {}) : List<str> ! DialogError { sysPick(Mode.OpenFolder, o) }

// saveFile asks where to save a file: its path, or null when cancelled.
// The dialog asks before an existing file is replaced.
fn saveFile(Options o = {}) : str? ! DialogError {
    let got = sysPick(Mode.SaveFile, o)?;
    got.isEmpty() ? null : got[0]
}

// message shows text with an OK button, over parent when given.
fn message(str title, str text, Level level = .Info, webview.Window? parent = null) : void ! DialogError {
    sysMessage(title, text, level, 0, handleOf(parent))?;
}

// confirm shows text with OK and Cancel buttons: true for OK.
fn confirm(str title, str text, Level level = .Info, webview.Window? parent = null) : bool ! DialogError {
    sysMessage(title, text, level, 1, handleOf(parent))
}

// ask shows text with Yes and No buttons: true for Yes.
fn ask(str title, str text, Level level = .Info, webview.Window? parent = null) : bool ! DialogError {
    sysMessage(title, text, level, 2, handleOf(parent))
}

// handleOf is a parent's native handle; kind 0 (no parent) for none or
// a destroyed window.
fn handleOf(webview.Window? parent) : webview.NativeHandle unsafe {
    if parent == null { return webview.noHandle(); }
    parent.nativeHandle()
}

// ---------------------------------------------------------------- shared helpers (pure; tested)

// patterns are a filter's glob patterns: "*.png", or "*" for "*".
fn patterns(view Filter f) : List<str> {
    var out = List<str>();
    for e in f.extensions {
        let x = e.startsWith(".") ? e.sub(1, e.len()) : e;
        ref out.push(x == "*" || x.isEmpty() ? "*" : "*.{x}");
    }
    out
}

// uriToPath turns a file:// URI (a portal's answer) into a path:
// percent-escapes decoded, a "localhost" host allowed; null for other
// schemes and hosts.
fn uriToPath(view str uri) : str? {
    if !uri.startsWith("file://") { return null; }
    var rest = uri.sub(7, uri.len());
    if rest.startsWith("localhost/") { rest = rest.sub(9, rest.len()); }
    if !rest.startsWith("/") { return null; }
    var b = StrBuf.withCapacity(rest.len());
    var i = 0;
    while i < rest.len() {
        let c = rest.byteAt(i);
        if c == 37 && i + 2 < rest.len() && hexVal(rest.byteAt(i + 1)) >= 0 && hexVal(rest.byteAt(i + 2)) >= 0 {
            ref b.writeByte(u8(hexVal(rest.byteAt(i + 1)) * 16 + hexVal(rest.byteAt(i + 2))));
            i += 3;
            continue;
        }
        if c == 63 || c == 35 { break; }     // a query or fragment is not part of the path
        ref b.writeByte(c);
        i += 1;
    }
    ref b.take()
}

fn hexVal(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}

// portalFilters are filters as the FileChooser portal takes them,
// a(sa(us)): each name with its patterns, type 0 (glob).
fn portalFilters(view List<Filter> filters) : dbus.Value {
    var items = List<dbus.Value>();
    for f in filters {
        var pats = List<dbus.Value>();
        for p in patterns(f) {
            let List<dbus.Value> pair = [dbus.Value.Uint32(0), dbus.Value.Str(p)];
            ref pats.push(dbus.Value.Struct(pair));
        }
        let List<dbus.Value> entry = [dbus.Value.Str(f.name), dbus.Value.Array("(us)", pats)];
        ref items.push(dbus.Value.Struct(entry));
    }
    dbus.Value.Array("(sa(us))", items)
}

// portalOptions are the FileChooser options for o (handle_token aside).
fn portalOptions(Mode mode, view Options o) : dbus.VarDict {
    var d = dbus.VarDict.new();
    ref d.set("modal", dbus.Value.Bool(true));
    if mode == Mode.OpenFile && o.multiple { ref d.set("multiple", dbus.Value.Bool(true)); }
    if mode == Mode.OpenFolder {
        ref d.set("directory", dbus.Value.Bool(true));
        if o.multiple { ref d.set("multiple", dbus.Value.Bool(true)); }
    }
    if !o.filters.isEmpty() && mode != Mode.OpenFolder { ref d.set("filters", portalFilters(o.filters)); }
    if !o.directory.isEmpty() {
        // a byte string with its NUL
        var b = o.directory.bytes();
        ref b.push(0);
        ref d.set("current_folder", dbus.Value.Bytes(b));
    }
    if mode == Mode.SaveFile && !o.fileName.isEmpty() { ref d.set("current_name", dbus.Value.Str(o.fileName)); }
    d
}

// portalParent is the portal's parent_window for an X11 window id:
// "x11:" and the id in hex; "" for none.
fn portalParent(u64 xid) : str { xid == 0 ? "" : "x11:{xid:x}" }

// zenityArgs is zenity's command line for a file dialog (the program
// name first), attached to the X11 window xid when it is not 0. It
// answers with one path a line.
fn zenityArgs(view str program, Mode mode, view Options o, u64 xid = 0) : List<str> {
    var a = List<str>();
    ref a.push(program);
    ref a.push("--file-selection");
    if xid != 0 { ref a.push("--attach={xid}"); }
    ref a.push("--separator=\n");
    if !o.title.isEmpty() { ref a.push("--title={o.title}"); }
    if mode == Mode.OpenFolder { ref a.push("--directory"); }
    if mode == Mode.SaveFile { ref a.push("--save"); }
    if o.multiple && mode != Mode.SaveFile { ref a.push("--multiple"); }
    let start = startPath(mode, o);
    if !start.isEmpty() { ref a.push("--filename={start}"); }
    if mode != Mode.OpenFolder {
        for f in o.filters { ref a.push("--file-filter={f.name} | {patterns(f).join(" ")}"); }
    }
    a
}

// kdialogArgs is kdialog's command line for a file dialog, attached to
// the X11 window xid when it is not 0.
fn kdialogArgs(view str program, Mode mode, view Options o, u64 xid = 0) : List<str> {
    var a = List<str>();
    ref a.push(program);
    if xid != 0 {
        ref a.push("--attach");
        ref a.push("{xid}");
    }
    if !o.title.isEmpty() {
        ref a.push("--title");
        ref a.push(o.title);
    }
    let start = startPath(mode, o);
    match mode {
        OpenFile => ref a.push("--getopenfilename"),
        OpenFolder => ref a.push("--getexistingdirectory"),
        SaveFile => ref a.push("--getsavefilename"),
    }
    ref a.push(start.isEmpty() ? "." : start);
    if mode != Mode.OpenFolder && !o.filters.isEmpty() {
        var specs = List<str>();
        for f in o.filters { ref specs.push("{patterns(f).join(" ")}|{f.name}"); }
        ref a.push(specs.join("\n"));
    }
    if o.multiple && mode == Mode.OpenFile {
        ref a.push("--multiple");
        ref a.push("--separate-output");
    }
    a
}

// zenityMessage is zenity's command line for a message box, attached to
// the X11 window xid when it is not 0.
fn zenityMessage(view str program, view str title, view str text, Level level, int kind, u64 xid = 0) : List<str> {
    var a = List<str>();
    ref a.push(program);
    if kind == 0 {
        ref a.push(match level {
            Info => "--info",
            Warning => "--warning",
            Error => "--error",
        });
    } else {
        ref a.push("--question");
        if kind == 1 {
            ref a.push("--ok-label=OK");
            ref a.push("--cancel-label=Cancel");
        }
    }
    ref a.push("--no-markup");
    if xid != 0 { ref a.push("--attach={xid}"); }
    if !title.isEmpty() { ref a.push("--title={title}"); }
    ref a.push("--text={text}");
    a
}

// kdialogMessage is kdialog's command line for a message box, attached
// to the X11 window xid when it is not 0.
fn kdialogMessage(view str program, view str title, view str text, Level level, int kind, u64 xid = 0) : List<str> {
    var a = List<str>();
    ref a.push(program);
    if xid != 0 {
        ref a.push("--attach");
        ref a.push("{xid}");
    }
    if !title.isEmpty() {
        ref a.push("--title");
        ref a.push(title);
    }
    if kind == 0 {
        ref a.push(match level {
            Info => "--msgbox",
            Warning => "--sorry",
            Error => "--error",
        });
        ref a.push(text);
    } else {
        ref a.push(level == Level.Info ? "--yesno" : "--warningyesno");
        ref a.push(text);
        if kind == 1 {
            ref a.push("--yes-label");
            ref a.push("OK");
            ref a.push("--no-label");
            ref a.push("Cancel");
        }
    }
    a
}

// startPath is where a helper's dialog starts: the folder (with a /
// after it, which zenity needs to read it as a folder), or the folder
// and the suggested name.
fn startPath(Mode mode, view Options o) : str {
    if mode == Mode.SaveFile && !o.fileName.isEmpty() {
        return o.directory.isEmpty() ? o.fileName : "{o.directory}/{o.fileName}";
    }
    if o.directory.isEmpty() { return ""; }
    o.directory.endsWith("/") ? o.directory : "{o.directory}/"
}

// lines are a helper's answer, one path a line.
fn lines(view str out) : List<str> {
    var r = List<str>();
    for l in out.split("\n") {
        let t = l.trimEnd();
        if !t.isEmpty() { ref r.push(t); }
    }
    r
}
