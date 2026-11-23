// dialog on macOS: NSOpenPanel, NSSavePanel and NSAlert from AppKit,
// through the Objective-C runtime, run modally on the calling thread
// (which must be the main thread). With a parent window each is a sheet
// on it, waited for in a modal session the sheet's completion handler
// stops.

import std.interop.dl;
import std.interop.objc;

const NS_MODAL_OK = 1;                  // NSModalResponseOK
const NS_ALERT_FIRST_BUTTON = 1000;     // NSAlertFirstButtonReturn

fn sel(str s) : *u8 { objc.sel(s) }
fn ns(str s) : *u8 unsafe { objc.nsString(s) }

// appKit loads AppKit and makes sure the shared NSApplication exists
// (a program without a web view has none yet).
fn appKit() : void ! DialogError unsafe {
    if !objc.load() { return DialogError.Unavailable("no Objective-C runtime"); }
    if objc.framework("AppKit") == null { return DialogError.Unavailable("AppKit is missing"); }
    let app = objc.call(objc.cls("NSApplication"), "sharedApplication");
    if mem.isNull(app) { return DialogError.Unavailable("no NSApplication"); }
}

// Block_layout, for a global block made here: no captures, never copied
// or released
struct Block {
    *u8 isa;
    i32 flags;
    i32 reserved;
    *u8 invoke;
    *BlockDescriptor descriptor;
}

struct BlockDescriptor {
    u64 reserved;
    u64 size;
}

const BLOCK_IS_GLOBAL = 268435456;     // 1 << 28

// sheetDone is the block void (^)(NSModalResponse) that ends the modal
// session with the sheet's answer, made once; null without the blocks
// runtime.
fn sheetDone() : *u8 unsafe {
    let cell = mem.cast<*u8>(core.static<[1]int>("dialog.sheetDone"));
    if !mem.isNull(cell[0]) { return cell[0]; }
    let isa = dl.c().sym("_NSConcreteGlobalBlock");
    if mem.isNull(isa) { return mem.null<u8>(); }
    let desc = mem.alloc<BlockDescriptor>(1);
    mem.write(desc, 0, BlockDescriptor { reserved: 0, size: u64(mem.size<Block>()) });
    let b = mem.alloc<Block>(1);
    mem.write(b, 0, Block { isa: isa, flags: i32(BLOCK_IS_GLOBAL), reserved: 0, invoke: core.fnAddr(bicDialogMacSheetDone), descriptor: desc });
    cell[0] = mem.cast<u8>(b);
    cell[0]
}

export c fn bicDialogMacSheetDone(*u8 block, i64 response) unsafe {
    let app = objc.call(objc.cls("NSApplication"), "sharedApplication");
    objc.send<extern c fn(*u8, *u8, i64)>()(app, sel("stopModalWithCode:"), response);
}

// parentWindow is the parent's NSWindow when it can hold a sheet (it is
// on screen), else null.
fn parentWindow(view webview.NativeHandle h) : *u8 unsafe {
    if h.kind != webview.NATIVE_COCOA || mem.isNull(h.window) { return mem.null<u8>(); }
    if objc.send<extern c fn(*u8, *u8) : i8>()(h.window, sel("isVisible")) == 0 { return mem.null<u8>(); }
    h.window
}

// runModal runs a panel or an alert (target) and returns its response:
// as a sheet on parent (window is the window the sheet shows: the panel,
// or the alert's), or on its own when parent is null.
fn runModal(*u8 target, *u8 window, *u8 parent) : int unsafe {
    let done = mem.isNull(parent) ? mem.null<u8>() : sheetDone();
    if mem.isNull(done) { return int(objc.send<extern c fn(*u8, *u8) : i64>()(target, sel("runModal"))); }
    objc.send<extern c fn(*u8, *u8, *u8, *u8)>()(target, sel("beginSheetModalForWindow:completionHandler:"), parent, done);
    let app = objc.call(objc.cls("NSApplication"), "sharedApplication");
    int(objc.send<extern c fn(*u8, *u8, *u8) : i64>()(app, sel("runModalForWindow:"), window))
}

// nsArray is an NSArray of NSStrings.
fn nsArray(view List<str> xs) : *u8 unsafe {
    let a = objc.call(objc.cls("NSMutableArray"), "array");
    for x in xs { objc.msg1(a, sel("addObject:"), ns(x)); }
    a
}

fn sysPick(Mode mode, Options o) : List<str> ! DialogError unsafe {
    appKit()?;
    let pool = objc.poolPush();
    defer objc.poolPop(pool);
    let save = mode == Mode.SaveFile;
    let panel = objc.call(objc.cls(save ? "NSSavePanel" : "NSOpenPanel"), save ? "savePanel" : "openPanel");
    if mem.isNull(panel) { return DialogError.Failed("no {save ? "NSSavePanel" : "NSOpenPanel"}"); }
    if !save {
        objc.msgB(panel, sel("setCanChooseFiles:"), mode == Mode.OpenFile);
        objc.msgB(panel, sel("setCanChooseDirectories:"), mode == Mode.OpenFolder);
        objc.msgB(panel, sel("setAllowsMultipleSelection:"), o.multiple);
        objc.msgB(panel, sel("setResolvesAliases:"), true);
    }
    objc.msgB(panel, sel("setCanCreateDirectories:"), true);
    if !o.title.isEmpty() {
        objc.msg1(panel, sel("setTitle:"), ns(o.title));
        objc.msg1(panel, sel("setMessage:"), ns(o.title));
    }
    if save && !o.fileName.isEmpty() { objc.msg1(panel, sel("setNameFieldStringValue:"), ns(o.fileName)); }
    if !o.directory.isEmpty() {
        let url = objc.msg1(objc.cls("NSURL"), sel("fileURLWithPath:"), ns(o.directory));
        objc.msg1(panel, sel("setDirectoryURL:"), url);
    }
    if mode != Mode.OpenFolder && !o.filters.isEmpty() {
        var exts = List<str>();
        var any = false;
        for f in o.filters {
            for e in f.extensions {
                let x = e.startsWith(".") ? e.sub(1, e.len()) : e;
                if x == "*" || x.isEmpty() { any = true; } else { ref exts.push(x); }
            }
        }
        // allowedFileTypes takes extensions (deprecated in macOS 12 for
        // allowedContentTypes, but still honoured)
        if !any && !exts.isEmpty() { objc.msg1(panel, sel("setAllowedFileTypes:"), nsArray(exts)); }
    }
    let r = runModal(panel, panel, parentWindow(handleOf(o.parent)));
    var out = List<str>();
    if r != NS_MODAL_OK { return out; }
    if save {
        let url = objc.call(panel, "URL");
        if !mem.isNull(url) { ref out.push(objc.toStr(objc.call(url, "path"))); }
        return out;
    }
    let urls = objc.call(panel, "URLs");
    let n = int(objc.msgRetU(urls, sel("count")));
    for i in 0..n {
        let url = objc.msgU(urls, sel("objectAtIndex:"), u64(i));
        ref out.push(objc.toStr(objc.call(url, "path")));
    }
    out
}

fn sysMessage(str title, str text, Level level, int kind, webview.NativeHandle parent) : bool ! DialogError unsafe {
    appKit()?;
    let pool = objc.poolPush();
    defer objc.poolPop(pool);
    let alert = objc.call(objc.call(objc.cls("NSAlert"), "alloc"), "init");
    if mem.isNull(alert) { return DialogError.Failed("no NSAlert"); }
    defer objc.call(alert, "release");
    // NSAlertStyle: warning 0, informational 1, critical 2
    let style = match level {
        Info => 1,
        Warning => 0,
        Error => 2,
    };
    objc.msgU(alert, sel("setAlertStyle:"), u64(style));
    objc.msg1(alert, sel("setMessageText:"), ns(title.isEmpty() ? text : title));
    if !title.isEmpty() { objc.msg1(alert, sel("setInformativeText:"), ns(text)); }
    let first = kind == 2 ? "Yes" : "OK";
    objc.msg1(alert, sel("addButtonWithTitle:"), ns(first));
    if kind == 1 { objc.msg1(alert, sel("addButtonWithTitle:"), ns("Cancel")); }
    if kind == 2 { objc.msg1(alert, sel("addButtonWithTitle:"), ns("No")); }
    let r = runModal(alert, objc.call(alert, "window"), parentWindow(parent));
    r == NS_ALERT_FIRST_BUTTON
}
