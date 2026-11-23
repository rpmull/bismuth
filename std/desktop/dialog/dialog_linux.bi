// dialog on Linux: the FileChooser portal over D-Bus, then zenity, then
// kdialog, then GTK 3 loaded at run time.

import std.interop.dl;
import std.os.process;

const PORTAL = "org.freedesktop.portal.Desktop";
const PORTAL_PATH = "/org/freedesktop/portal/desktop";
const FILE_CHOOSER = "org.freedesktop.portal.FileChooser";
const REQUEST = "org.freedesktop.portal.Request";

fn sysPick(Mode mode, Options o) : List<str> ! DialogError {
    let parent = handleOf(o.parent);
    // BISMUTH_DIALOG=zenity, kdialog or gtk skips what comes before it
    let only = os.env("BISMUTH_DIALOG") ?? "";
    if only == "" || only == "portal" {
        let got = await portalPick(mode, o, portalParent(parent.xid));
        match got {
            Ok(paths) => { return paths; },
            Err(e) => {},
        }
    }
    if only == "" || only == "zenity" {
        let z = desktop.findProgram("zenity");
        if z != null { return helperPick(zenityArgs(z, mode, o, parent.xid)); }
    }
    if only == "" || only == "kdialog" {
        let k = desktop.findProgram("kdialog");
        if k != null { return helperPick(kdialogArgs(k, mode, o, parent.xid)); }
    }
    unsafe { gtkPick(mode, o, gtkParent(parent)) }
}

// gtkParent is the parent's GtkWindow, or null.
fn gtkParent(view webview.NativeHandle h) : *u8 unsafe { h.kind == webview.NATIVE_GTK ? h.window : mem.null<u8>() }

// portalPick asks xdg-desktop-portal; an error means it is not there (or
// failed), and the next way is tried.
async fn portalPick(Mode mode, Options o, str parent) : List<str> ! dbus.DbusError {
    let bus = await dbus.session()?;
    defer bus.close();
    // a portal without a FileChooser (no backend) answers this with an error
    await bus.getProperty(PORTAL, PORTAL_PATH, FILE_CHOOSER, "version")?;
    let token = "bismuth_dialog_{os.pid()}_{core.nowNanos() % 1000000000}";
    let sender = bus.uniqueName().sub(1, bus.uniqueName().len()).replace(".", "_");
    let path = "{PORTAL_PATH}/request/{sender}/{token}";
    var rule = dbus.Match { iface: REQUEST, member: "Response", path: path };
    await bus.addMatch(rule)?;
    var opts = portalOptions(mode, o);
    ref opts.set("handle_token", dbus.Value.Str(token));
    let member = mode == Mode.SaveFile ? "SaveFile" : "OpenFile";
    let title = o.title.isEmpty() ? (mode == Mode.SaveFile ? "Save" : mode == Mode.OpenFolder ? "Open Folder" : "Open") : o.title;
    let List<dbus.Value> args = [dbus.Value.Str(parent), dbus.Value.Str(title), opts.value()];
    let reply = await bus.callMethod(PORTAL, PORTAL_PATH, FILE_CHOOSER, member, args)?;
    // portals before 0.9 answer on another path
    let got = reply.len() > 0 ? reply[0].asStr() ?? path : path;
    if got != path {
        rule.path = got;
        await bus.addMatch(rule)?;
    }
    let resp = await bus.waitSignal(rule, 0.s)?;
    let code = resp.body.len() > 0 ? resp.body[0].asU32() ?? u32(2) : u32(2);
    if code == 1 { return List<str>(); }    // cancelled
    if code != 0 || resp.body.len() < 2 { return dbus.DbusError.Remote("org.freedesktop.portal.Error", "{member} failed"); }
    var out = List<str>();
    let uris = resp.body[1].get("uris");
    if uris != null {
        for u in uris.asStrs() ?? List<str>() {
            let p = uriToPath(u);
            if p != null { ref out.push(p); }
        }
    }
    out
}

// helperPick runs zenity or kdialog: exit 0 with the paths, 1 when
// cancelled.
fn helperPick(List<str> argv) : List<str> ! DialogError {
    match process.run(argv) {
        Ok(r) => {
            let code = r.status.code ?? -1;
            if code == 0 { return lines(r.stdout); }
            if code == 1 { return List<str>(); }
            DialogError.Failed("{argv[0]} exited with {code}: {r.stderr.trim()}")
        },
        Err(e) => DialogError.Failed("{argv[0]}: {e}"),
    }
}

// ---------------------------------------------------------------- GTK 3

type FnInit = extern c fn(*u8, *u8) : i32;
type FnNativeNew = extern c fn(*u8, *u8, i32, *u8, *u8) : *u8;
type FnPI = extern c fn(*u8, i32);
type FnPP = extern c fn(*u8, *u8);
type FnPPRI = extern c fn(*u8, *u8) : i32;
type FnPRI = extern c fn(*u8) : i32;
type FnPRP = extern c fn(*u8) : *u8;
type FnP = extern c fn(*u8);
type FnRP = extern c fn() : *u8;
type FnRI = extern c fn() : i32;
type FnMsgNew = extern c fn(*u8, i32, i32, i32, *u8) : *u8;
type FnEscape = extern c fn(*u8, i64) : *u8;

// GSList, as gtk_file_chooser_get_filenames returns it
struct GSList {
    *u8 data;
    *GSList next;
}

// gtk is libgtk-3, initialised; null when it can't be loaded or there is
// no display.
fn gtk() : dl.Lib? unsafe {
    let l = dl.open("libgtk-3.so.0");
    if l == null { return null; }
    let p = l.sym("gtk_init_check");
    if mem.isNull(p) { return null; }
    let FnInit init = core.bitcast<FnInit>(p);
    if init(mem.null<u8>(), mem.null<u8>()) == 0 { return null; }
    l
}

fn fnOf<T>(dl.Lib l, str name) : T unsafe {
    let p = l.sym(name);
    if mem.isNull(p) { panic("dialog: GTK has no {name}"); }
    core.bitcast<T>(p)
}

// pump lets GTK finish closing a dialog (its window goes away at once).
fn pump(dl.Lib l) unsafe {
    let FnRI pending = fnOf<FnRI>(l, "gtk_events_pending");
    let FnRI iteration = fnOf<FnRI>(l, "gtk_main_iteration");
    var n = 0;
    while pending() != 0 && n < 1000 {
        iteration();
        n += 1;
    }
}

fn gtkPick(Mode mode, Options o, *u8 parent) : List<str> ! DialogError unsafe {
    let l = gtk();
    if l == null { return DialogError.Unavailable("no file dialog: no xdg-desktop-portal FileChooser, zenity, kdialog or GTK 3 with a display"); }
    let action = match mode {
        OpenFile => 0,
        SaveFile => 1,
        OpenFolder => 2,
    };
    let title = o.title.isEmpty() ? (mode == Mode.SaveFile ? "Save" : "Open") : o.title;
    let accept = mode == Mode.SaveFile ? "_Save" : "_Open";
    let FnNativeNew nativeNew = fnOf<FnNativeNew>(l, "gtk_file_chooser_native_new");
    let d = nativeNew(title.cstr(), parent, i32(action), accept.cstr(), "_Cancel".cstr());
    if mem.isNull(d) { return DialogError.Failed("gtk_file_chooser_native_new failed"); }
    if o.multiple && mode != Mode.SaveFile { fnOf<FnPI>(l, "gtk_file_chooser_set_select_multiple")(d, 1); }
    if mode == Mode.SaveFile {
        fnOf<FnPI>(l, "gtk_file_chooser_set_do_overwrite_confirmation")(d, 1);
        if !o.fileName.isEmpty() { fnOf<FnPP>(l, "gtk_file_chooser_set_current_name")(d, o.fileName.cstr()); }
    }
    if !o.directory.isEmpty() { fnOf<FnPPRI>(l, "gtk_file_chooser_set_current_folder")(d, o.directory.cstr()); }
    if mode != Mode.OpenFolder {
        for f in o.filters {
            let filter = fnOf<FnRP>(l, "gtk_file_filter_new")();
            fnOf<FnPP>(l, "gtk_file_filter_set_name")(filter, f.name.cstr());
            for p in patterns(f) { fnOf<FnPP>(l, "gtk_file_filter_add_pattern")(filter, p.cstr()); }
            fnOf<FnPP>(l, "gtk_file_chooser_add_filter")(d, filter);
        }
    }
    let response = fnOf<FnPRI>(l, "gtk_native_dialog_run")(d);
    var out = List<str>();
    if response == -3 {     // GTK_RESPONSE_ACCEPT
        let gfree = fnOf<FnP>(l, "g_free");
        var node = mem.cast<GSList>(fnOf<FnPRP>(l, "gtk_file_chooser_get_filenames")(d));
        let head = node;
        while !mem.isNull(node) {
            let s = node[0].data;
            if !mem.isNull(s) {
                ref out.push(core.strFromBytes(s, core.strlen(s)));
                gfree(s);
            }
            node = node[0].next;
        }
        fnOf<FnP>(l, "g_slist_free")(mem.cast<u8>(head));
    }
    fnOf<FnP>(l, "g_object_unref")(d);
    pump(l);
    out
}

// ---------------------------------------------------------------- message boxes

// sysMessage shows a message box; kind 0 is OK, 1 OK and Cancel, 2 Yes
// and No. True for OK or Yes.
fn sysMessage(str title, str text, Level level, int kind, webview.NativeHandle parent) : bool ! DialogError {
    let only = os.env("BISMUTH_DIALOG") ?? "";
    if only == "" || only == "zenity" {
        let z = desktop.findProgram("zenity");
        if z != null { return helperAnswer(zenityMessage(z, title, text, level, kind, parent.xid)); }
    }
    if only == "" || only == "kdialog" {
        let k = desktop.findProgram("kdialog");
        if k != null { return helperAnswer(kdialogMessage(k, title, text, level, kind, parent.xid)); }
    }
    let shown = unsafe { gtkMessage(title, text, level, kind, gtkParent(parent)) };
    if shown != null { return shown; }
    let tag = match level {
        Info => "",
        Warning => "warning: ",
        Error => "error: ",
    };
    eprint("{tag}{title.isEmpty() ? "" : "{title}: "}{text}");
    false
}

fn helperAnswer(List<str> argv) : bool ! DialogError {
    match process.run(argv) {
        Ok(r) => (r.status.code ?? -1) == 0,
        Err(e) => DialogError.Failed("{argv[0]}: {e}"),
    }
}

// gtkMessage shows a GtkMessageDialog, transient for parent when it is
// not null; null when GTK is not there.
fn gtkMessage(view str title, view str text, Level level, int kind, *u8 parent) : bool? unsafe {
    let l = gtk();
    if l == null { return null; }
    let kindCode = kind == 0 ? 1 : kind == 1 ? 5 : 4;  // GTK_BUTTONS_OK, OK_CANCEL, YES_NO
    let typeCode = kind != 0 && level == Level.Info ? 2 : match level {   // GTK_MESSAGE_QUESTION
        Info => 0,
        Warning => 1,
        Error => 3,
    };
    let FnMsgNew msgNew = fnOf<FnMsgNew>(l, "gtk_message_dialog_new");
    let d = msgNew(parent, 1, i32(typeCode), i32(kindCode), mem.null<u8>());   // GTK_DIALOG_MODAL
    if mem.isNull(d) { return null; }
    if !title.isEmpty() { fnOf<FnPP>(l, "gtk_window_set_title")(d, title.cstr()); }
    let FnEscape escape = fnOf<FnEscape>(l, "g_markup_escape_text");
    let markup = escape(text.cstr(), -1);
    fnOf<FnPP>(l, "gtk_message_dialog_set_markup")(d, markup);
    fnOf<FnP>(l, "g_free")(markup);
    let r = fnOf<FnPRI>(l, "gtk_dialog_run")(d);
    fnOf<FnP>(l, "gtk_widget_destroy")(d);
    pump(l);
    r == -5 || r == -8      // GTK_RESPONSE_OK, GTK_RESPONSE_YES
}
