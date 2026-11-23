// webview on macOS: an NSWindow whose content view is a WKWebView,
// through the Objective-C runtime (std objc), with a delegate class made
// at run time whose methods are `export c fn`s: NSWindowDelegate,
// WKNavigationDelegate (the navigation filter) and WKScriptMessageHandler
// (window.webkit.messageHandlers.ipc, wrapped as window.ipc.postMessage).
//
// run() is [NSApp run]; proxies wake it with dispatch_async_f on the main
// queue. The app gets a main menu with Quit (Cmd+Q: a CloseRequested for
// each window) and the Edit commands, which text fields in the page need
// for Cmd+C, Cmd+V and the rest. A window without decorations is
// borderless and still resizable, from a window class that may become
// key. A data folder (Options.dataDir) needs macOS 14
// (WKWebsiteDataStore dataStoreForIdentifier:, with an identifier made
// from the path); before that the default store is used.
//
// Not yet run on a Mac: this backend type-checks (bic check --target
// macos), and follows window_darwin.bi's calling conventions.

import std.interop.dl;
import std.interop.objc;

struct NSPoint { f64 x; f64 y; }
struct NSSize { f64 w; f64 h; }
struct NSRect { f64 x; f64 y; f64 w; f64 h; }

struct AppSys {
    *u8 app;
    *u8 delegateClass;
    *u8 windowClass;
    *u8 appDelegate;        // the menu's target, for Quit
    *u8 mainQueue;          // &_dispatch_main_q
    *u8 dispatchAsyncF;
}

struct WinSys {
    *u8 win;
    *u8 webview;
    *u8 ucm;
    *u8 delegate;
}

fn appSysZero() : AppSys unsafe {
    let n = mem.null<u8>();
    AppSys { app: n, delegateClass: n, windowClass: n, appDelegate: n, mainQueue: n, dispatchAsyncF: n }
}

fn winSysZero() : WinSys unsafe {
    let n = mem.null<u8>();
    WinSys { win: n, webview: n, ucm: n, delegate: n }
}

fn sel(str s) : *u8 { objc.sel(s) }
fn ns(str s) : *u8 unsafe { objc.nsString(s) }
fn msgBool(*u8 o, str s) : bool unsafe { objc.send<extern c fn(*u8, *u8) : i8>()(o, objc.sel(s)) != 0 }
fn msg2(*u8 o, str s, *u8 a, *u8 b) : *u8 unsafe { objc.send<extern c fn(*u8, *u8, *u8, *u8) : *u8>()(o, objc.sel(s), a, b) }
fn responds(*u8 o, str s) : bool unsafe { objc.send<extern c fn(*u8, *u8, *u8) : i8>()(o, objc.sel("respondsToSelector:"), objc.sel(s)) != 0 }
fn nsBool(bool b) : *u8 unsafe { objc.send<extern c fn(*u8, *u8, i8) : *u8>()(objc.cls("NSNumber"), objc.sel("numberWithBool:"), b ? 1 : 0) }

// the associated-object key: any stable address
fn stateKey() : *u8 unsafe { mem.cast<u8>(core.static<[1]int>("webview.statekey")) }

fn stateOf(*u8 delegate) : *WinState unsafe { mem.cast<WinState>(objc.tag(delegate, stateKey())) }

fn live(*WinState w) : bool unsafe { !mem.isNull(mem.cast<u8>(w)) && !w[0].closed }

fn sysAppInit(*AppState a) : void ! WebviewError unsafe {
    if !objc.load() { return WebviewError.NoRuntime("no Objective-C runtime"); }
    if objc.framework("AppKit") == null { return WebviewError.NoRuntime("AppKit is not there"); }
    if objc.framework("WebKit") == null { return WebviewError.NoRuntime("WebKit is not there"); }
    let s = mem.addr(a[0].sys);
    let libc = dl.c();
    s[0].dispatchAsyncF = libc.sym("dispatch_async_f");
    s[0].mainQueue = libc.sym("_dispatch_main_q");
    if mem.isNull(s[0].dispatchAsyncF) || mem.isNull(s[0].mainQueue) { return WebviewError.NoRuntime("libdispatch is not there"); }

    let app = objc.call(objc.cls("NSApplication"), "sharedApplication");
    objc.msgU(app, sel("setActivationPolicy:"), 0);   // regular: a Dock icon and a menu bar
    s[0].app = app;

    var ms = List<(str, *u8, str)>();
    ref ms.push(("windowShouldClose:", core.fnAddr(bicWebviewMacShouldClose), "c@:@"));
    ref ms.push(("windowDidMove:", core.fnAddr(bicWebviewMacGeometry), "v@:@"));
    ref ms.push(("windowDidResize:", core.fnAddr(bicWebviewMacGeometry), "v@:@"));
    ref ms.push(("windowDidBecomeKey:", core.fnAddr(bicWebviewMacBecomeKey), "v@:@"));
    ref ms.push(("windowDidResignKey:", core.fnAddr(bicWebviewMacResignKey), "v@:@"));
    ref ms.push(("userContentController:didReceiveScriptMessage:", core.fnAddr(bicWebviewMacMessage), "v@:@@"));
    ref ms.push(("webView:decidePolicyForNavigationAction:decisionHandler:", core.fnAddr(bicWebviewMacDecide), "v@:@@@?"));
    ref ms.push(("webView:didFinishNavigation:", core.fnAddr(bicWebviewMacFinished), "v@:@@"));
    ref ms.push(("bismuthQuit:", core.fnAddr(bicWebviewMacQuit), "v@:@"));
    let dcls = objc.subclass("BismuthWebViewDelegate", "NSObject", ms);
    addProtocols(dcls, ["NSWindowDelegate", "WKNavigationDelegate", "WKScriptMessageHandler"]);
    s[0].delegateClass = dcls;
    var wm = List<(str, *u8, str)>();
    ref wm.push(("canBecomeKeyWindow", core.fnAddr(bicWebviewMacYes), "c@:"));
    ref wm.push(("canBecomeMainWindow", core.fnAddr(bicWebviewMacYes), "c@:"));
    s[0].windowClass = objc.subclass("BismuthWebViewWindow", "NSWindow", wm);
    s[0].appDelegate = objc.call(objc.call(dcls, "alloc"), "init");
    buildMenu(s);
}

// addProtocols declares the delegate class's protocols (class_addProtocol),
// for the frameworks that look.
fn addProtocols(*u8 cls, List<str> names) unsafe {
    let lm = dl.open("/usr/lib/libobjc.A.dylib");
    if lm == null { return; }
    let l = lm;
    let get = l.sym("objc_getProtocol");
    let add = l.sym("class_addProtocol");
    if mem.isNull(get) || mem.isNull(add) { return; }
    for n in names {
        let p = core.bitcast<extern c fn(*u8) : *u8>(get)(n.cstr());
        if !mem.isNull(p) { core.bitcast<extern c fn(*u8, *u8) : i8>(add)(cls, p); }
    }
}

fn menuItem(str title, str action, str key, *u8 target) : *u8 unsafe {
    let init = objc.send<extern c fn(*u8, *u8, *u8, *u8, *u8) : *u8>();
    let item = init(objc.call(objc.cls("NSMenuItem"), "alloc"), sel("initWithTitle:action:keyEquivalent:"), ns(title), sel(action), ns(key));
    if !mem.isNull(target) { objc.msg1(item, sel("setTarget:"), target); }
    item
}

fn buildMenu(*AppSys s) unsafe {
    let pool = objc.poolPush();
    let bar = objc.call(objc.call(objc.cls("NSMenu"), "alloc"), "init");
    let appItem = objc.call(objc.call(objc.cls("NSMenuItem"), "alloc"), "init");
    objc.msg1(bar, sel("addItem:"), appItem);
    let appMenu = objc.call(objc.call(objc.cls("NSMenu"), "alloc"), "init");
    objc.msg1(appMenu, sel("addItem:"), menuItem("Quit", "bismuthQuit:", "q", s[0].appDelegate));
    objc.msg1(appItem, sel("setSubmenu:"), appMenu);

    let editItem = objc.call(objc.call(objc.cls("NSMenuItem"), "alloc"), "init");
    objc.msg1(bar, sel("addItem:"), editItem);
    let editMenu = objc.msg1(objc.call(objc.cls("NSMenu"), "alloc"), sel("initWithTitle:"), ns("Edit"));
    let none = mem.null<u8>();
    objc.msg1(editMenu, sel("addItem:"), menuItem("Undo", "undo:", "z", none));
    objc.msg1(editMenu, sel("addItem:"), menuItem("Redo", "redo:", "Z", none));
    objc.msg1(editMenu, sel("addItem:"), objc.call(objc.cls("NSMenuItem"), "separatorItem"));
    objc.msg1(editMenu, sel("addItem:"), menuItem("Cut", "cut:", "x", none));
    objc.msg1(editMenu, sel("addItem:"), menuItem("Copy", "copy:", "c", none));
    objc.msg1(editMenu, sel("addItem:"), menuItem("Paste", "paste:", "v", none));
    objc.msg1(editMenu, sel("addItem:"), menuItem("Select All", "selectAll:", "a", none));
    objc.msg1(editItem, sel("setSubmenu:"), editMenu);
    objc.msg1(s[0].app, sel("setMainMenu:"), bar);
    objc.poolPop(pool);
}

// uuidOf makes a data store identifier from a folder's path (two FNV-1a
// hashes, as an RFC 4122 version 8 UUID).
fn uuidOf(str path) : [16]u8 {
    var u64 h1 = 14695981039346656037;
    var u64 h2 = 9650029242287828579;
    for i in 0..path.len() {
        let b = u64(path.byteAt(i));
        h1 = (h1 ^ b) * 1099511628211;
        h2 = (h2 ^ b) * 1099511628211;
        h2 = h2 ^ (h2 >> 29);
    }
    var [16]u8 out;
    for i in 0..8 {
        out[i] = u8((h1 >> u64(i * 8)) & 255);
        out[8 + i] = u8((h2 >> u64(i * 8)) & 255);
    }
    out[6] = (out[6] & 15) | 128;
    out[8] = (out[8] & 63) | 128;
    out
}

fn sysOpen(*AppState a, *WinState w, Options o) : void ! WebviewError unsafe {
    let s = mem.addr(a[0].sys);
    let pool = objc.poolPush();
    defer objc.poolPop(pool);
    let delegate = objc.call(objc.call(s[0].delegateClass, "alloc"), "init");
    objc.setTag(delegate, stateKey(), mem.cast<u8>(w));
    w[0].sys.delegate = delegate;

    let config = objc.call(objc.call(objc.cls("WKWebViewConfiguration"), "alloc"), "init");
    let ucm = objc.call(config, "userContentController");
    w[0].sys.ucm = ucm;
    addScript(ucm, ipcScript("window.webkit.messageHandlers.ipc.postMessage(s)"));
    if !o.initScript.isEmpty() { addScript(ucm, o.initScript); }
    msg2(ucm, "addScriptMessageHandler:name:", delegate, ns("ipc"));
    if !o.dataDir.isEmpty() {
        let storeCls = objc.cls("WKWebsiteDataStore");
        if responds(storeCls, "dataStoreForIdentifier:") {
            var id = uuidOf(o.dataDir);
            let uuid = objc.msg1(objc.call(objc.cls("NSUUID"), "alloc"), sel("initWithUUIDBytes:"), mem.cast<u8>(mem.addr(id)));
            let store = objc.msg1(storeCls, sel("dataStoreForIdentifier:"), uuid);
            if !mem.isNull(store) { objc.msg1(config, sel("setWebsiteDataStore:"), store); }
            objc.call(uuid, "release");
        }
    }
    if o.devtools {
        msg2(objc.call(config, "preferences"), "setValue:forKey:", nsBool(true), ns("developerExtrasEnabled"));
    }

    var mask = o.decorations ? 7 : 4;     // titled | closable | miniaturizable; or borderless | miniaturizable
    if o.resizable { mask = mask | 8; }
    let rect = NSRect { x: 0.0, y: 0.0, w: f64(o.width), h: f64(o.height) };
    let initWin = objc.send<extern c fn(*u8, *u8, NSRect, u64, u64, i8) : *u8>();
    let win = initWin(objc.call(s[0].windowClass, "alloc"), sel("initWithContentRect:styleMask:backing:defer:"),
        rect, u64(mask), 2, 0);      // NSBackingStoreBuffered
    if mem.isNull(win) {
        objc.call(config, "release");
        return WebviewError.Failed("NSWindow initWithContentRect failed");
    }
    objc.msgB(win, sel("setReleasedWhenClosed:"), false);
    objc.msg1(win, sel("setTitle:"), ns(o.title));
    let initView = objc.send<extern c fn(*u8, *u8, NSRect, *u8) : *u8>();
    let webview = initView(objc.call(objc.cls("WKWebView"), "alloc"), sel("initWithFrame:configuration:"), rect, config);
    objc.call(config, "release");
    if mem.isNull(webview) {
        objc.call(win, "release");
        return WebviewError.Failed("WKWebView initWithFrame failed");
    }
    w[0].sys.win = win;
    w[0].sys.webview = webview;
    if o.devtools && responds(webview, "setInspectable:") { objc.msgB(webview, sel("setInspectable:"), true); }
    objc.msg1(webview, sel("setNavigationDelegate:"), delegate);
    objc.msg1(win, sel("setContentView:"), webview);
    objc.msg1(win, sel("setDelegate:"), delegate);
    if o.minWidth > 0 || o.minHeight > 0 { sysSetMinSize(w, o.minWidth, o.minHeight); }
    if o.background != null {
        let c = o.background;
        msg2(webview, "setValue:forKey:", nsBool(false), ns("drawsBackground"));
        let color = objc.send<extern c fn(*u8, *u8, f64, f64, f64, f64) : *u8>()(objc.cls("NSColor"),
            sel("colorWithSRGBRed:green:blue:alpha:"), f64(c.r) / 255.0, f64(c.g) / 255.0, f64(c.b) / 255.0, f64(c.a) / 255.0);
        objc.msg1(win, sel("setBackgroundColor:"), color);
        if c.a < 255 { objc.msgB(win, sel("setOpaque:"), false); }
    }
    if o.center { objc.call(win, "center"); }
    if !o.url.isEmpty() {
        sysNavigate(w, o.url);
    } else if !o.html.isEmpty() {
        sysLoadHtml(w, o.html);
    }
    if o.visible { sysShow(w); }
}

fn addScript(*u8 ucm, str source) unsafe {
    let init = objc.send<extern c fn(*u8, *u8, *u8, i64, i8) : *u8>();
    // WKUserScriptInjectionTimeAtDocumentStart, top frame only
    let script = init(objc.call(objc.cls("WKUserScript"), "alloc"), sel("initWithSource:injectionTime:forMainFrameOnly:"), ns(source), 0, 1);
    objc.msg1(ucm, sel("addUserScript:"), script);
    objc.call(script, "release");
}

export c fn bicWebviewMacYes(*u8 obj, *u8 cmd) : i8 { 1 }

export c fn bicWebviewMacShouldClose(*u8 obj, *u8 cmd, *u8 sender) : i8 unsafe {
    let w = stateOf(obj);
    if live(w) { closeRequested(w); }
    0
}

export c fn bicWebviewMacGeometry(*u8 obj, *u8 cmd, *u8 note) unsafe {
    let w = stateOf(obj);
    if live(w) { noteGeometry(w, true); }
}

export c fn bicWebviewMacBecomeKey(*u8 obj, *u8 cmd, *u8 note) unsafe {
    let w = stateOf(obj);
    if live(w) { focused(w, true); }
}

export c fn bicWebviewMacResignKey(*u8 obj, *u8 cmd, *u8 note) unsafe {
    let w = stateOf(obj);
    if live(w) { focused(w, false); }
}

export c fn bicWebviewMacMessage(*u8 obj, *u8 cmd, *u8 ucm, *u8 msg) unsafe {
    let w = stateOf(obj);
    if !live(w) { return; }
    let body = objc.call(msg, "body");
    if mem.isNull(body) { return; }
    let isStr = objc.send<extern c fn(*u8, *u8, *u8) : i8>()(body, sel("isKindOfClass:"), objc.cls("NSString")) != 0;
    message(w, objc.toStr(isStr ? body : objc.call(body, "description")));
}

// a block's invoke function is at offset 16 (after isa, flags, reserved)
fn callBlock(*u8 block, i64 arg) unsafe {
    let invoke = mem.cast<*u8>(block)[2];
    core.bitcast<extern c fn(*u8, i64)>(invoke)(block, arg);
}

export c fn bicWebviewMacDecide(*u8 obj, *u8 cmd, *u8 webview, *u8 action, *u8 handler) unsafe {
    let w = stateOf(obj);
    var allow = true;
    if live(w) {
        let frame = objc.call(action, "targetFrame");
        if mem.isNull(frame) {
            // a new window: none; the page asks the host (a message) to open one
            allow = false;
        } else if msgBool(frame, "isMainFrame") {
            let url = objc.toStr(objc.call(objc.call(objc.call(action, "request"), "URL"), "absoluteString"));
            allow = navigationAllowed(w, url);
        }
    }
    callBlock(handler, allow ? 1 : 0);     // WKNavigationActionPolicyAllow, Cancel
}

export c fn bicWebviewMacFinished(*u8 obj, *u8 cmd, *u8 webview, *u8 nav) unsafe {
    let w = stateOf(obj);
    if live(w) { loaded(w, sysUrl(w)); }
}

export c fn bicWebviewMacQuit(*u8 obj, *u8 cmd, *u8 sender) unsafe {
    let a = appCell()[0];
    if mem.isNull(mem.cast<u8>(a)) { return; }
    let ws = a[0].windows.clone();
    for w in ws {
        if !w[0].closed { closeRequested(w); }
    }
}

export c fn bicWebviewMacWake(*u8 ctx) unsafe { drainPosted(mem.cast<AppState>(ctx)); }

fn sysRun(*AppState a) unsafe { objc.call(a[0].sys.app, "run"); }

fn sysQuit(*AppState a) unsafe {
    let app = a[0].sys.app;
    objc.msg1(app, sel("stop:"), mem.null<u8>());
    // stop: takes effect after the next event: post one
    let make = objc.send<extern c fn(*u8, *u8, u64, NSPoint, u64, f64, i64, *u8, i16, i64, i64) : *u8>();
    let ev = make(objc.cls("NSEvent"), sel("otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:"),
        15, NSPoint { x: 0.0, y: 0.0 }, 0, 0.0, 0, mem.null<u8>(), 0, 0, 0);   // NSEventTypeApplicationDefined
    if !mem.isNull(ev) { objc.send<extern c fn(*u8, *u8, *u8, i8)>()(app, sel("postEvent:atStart:"), ev, 1); }
}

fn sysWake(*AppState a) unsafe {
    let f = core.bitcast<extern c fn(*u8, *u8, *u8)>(a[0].sys.dispatchAsyncF);
    f(a[0].sys.mainQueue, mem.cast<u8>(a), core.fnAddr(bicWebviewMacWake));
}

fn sysNavigate(*WinState w, str url) unsafe {
    let pool = objc.poolPush();
    let u = objc.msg1(objc.cls("NSURL"), sel("URLWithString:"), ns(url));
    if !mem.isNull(u) {
        let req = objc.msg1(objc.cls("NSURLRequest"), sel("requestWithURL:"), u);
        objc.msg1(w[0].sys.webview, sel("loadRequest:"), req);
    }
    objc.poolPop(pool);
}

fn sysLoadHtml(*WinState w, str html) unsafe {
    let pool = objc.poolPush();
    msg2(w[0].sys.webview, "loadHTMLString:baseURL:", ns(html), mem.null<u8>());
    objc.poolPop(pool);
}

fn sysEval(*WinState w, str script) unsafe {
    let pool = objc.poolPush();
    msg2(w[0].sys.webview, "evaluateJavaScript:completionHandler:", ns(script), mem.null<u8>());
    objc.poolPop(pool);
}

fn sysUrl(*WinState w) : str unsafe {
    let u = objc.call(w[0].sys.webview, "URL");
    mem.isNull(u) ? "" : objc.toStr(objc.call(u, "absoluteString"))
}

fn sysSetTitle(*WinState w, str title) unsafe {
    let pool = objc.poolPush();
    objc.msg1(w[0].sys.win, sel("setTitle:"), ns(title));
    objc.poolPop(pool);
}

fn sysShow(*WinState w) unsafe {
    objc.msg1(w[0].sys.win, sel("makeKeyAndOrderFront:"), mem.null<u8>());
    objc.msgB(w[0].app[0].sys.app, sel("activateIgnoringOtherApps:"), true);
}

fn sysHide(*WinState w) unsafe { objc.msg1(w[0].sys.win, sel("orderOut:"), mem.null<u8>()); }

fn sysIsVisible(*WinState w) : bool unsafe { msgBool(w[0].sys.win, "isVisible") }

fn sysNativeHandle(*WinState w) : NativeHandle unsafe {
    NativeHandle { kind: NATIVE_COCOA, window: w[0].sys.win, webview: w[0].sys.webview, xid: 0, surface: mem.null<u8>() }
}

fn sysFocus(*WinState w) unsafe {
    if msgBool(w[0].sys.win, "isMiniaturized") { objc.msg1(w[0].sys.win, sel("deminiaturize:"), mem.null<u8>()); }
    sysShow(w);
}

fn sysMinimize(*WinState w) unsafe { objc.msg1(w[0].sys.win, sel("miniaturize:"), mem.null<u8>()); }

fn sysIsMinimized(*WinState w) : bool unsafe { msgBool(w[0].sys.win, "isMiniaturized") }

fn sysMaximize(*WinState w, bool on) unsafe {
    if msgBool(w[0].sys.win, "isZoomed") != on { objc.msg1(w[0].sys.win, sel("zoom:"), mem.null<u8>()); }
}

fn sysIsMaximized(*WinState w) : bool unsafe { msgBool(w[0].sys.win, "isZoomed") }

fn sysStartDrag(*WinState w) unsafe {
    let ev = objc.call(w[0].app[0].sys.app, "currentEvent");
    if !mem.isNull(ev) { objc.msg1(w[0].sys.win, sel("performWindowDragWithEvent:"), ev); }
}

fn frameOf(*u8 obj) : NSRect unsafe { objc.sendStret<extern c fn(*u8, *u8) : NSRect>()(obj, sel("frame")) }

// primaryHeight is the main screen's height: Cocoa's y grows upward from
// its bottom edge.
fn primaryHeight() : f64 unsafe {
    let screens = objc.call(objc.cls("NSScreen"), "screens");
    if mem.isNull(screens) || objc.msgRetU(screens, sel("count")) == 0 { return 0.0; }
    frameOf(objc.msgU(screens, sel("objectAtIndex:"), 0)).h
}

fn sysPosition(*WinState w) : (int, int) unsafe {
    let f = frameOf(w[0].sys.win);
    (int(f.x.round()), int((primaryHeight() - (f.y + f.h)).round()))
}

fn sysSize(*WinState w) : (int, int) unsafe {
    let f = frameOf(w[0].sys.webview);
    (int(f.w.round()), int(f.h.round()))
}

fn sysSetPosition(*WinState w, int x, int y) unsafe {
    let p = NSPoint { x: f64(x), y: primaryHeight() - f64(y) };
    objc.send<extern c fn(*u8, *u8, NSPoint)>()(w[0].sys.win, sel("setFrameTopLeftPoint:"), p);
}

fn sysSetSize(*WinState w, int width, int height) unsafe {
    let sz = NSSize { w: f64(max(width, 1)), h: f64(max(height, 1)) };
    objc.send<extern c fn(*u8, *u8, NSSize)>()(w[0].sys.win, sel("setContentSize:"), sz);
}

fn sysSetMinSize(*WinState w, int width, int height) unsafe {
    let sz = NSSize { w: f64(width), h: f64(height) };
    objc.send<extern c fn(*u8, *u8, NSSize)>()(w[0].sys.win, sel("setContentMinSize:"), sz);
}

fn sysDestroy(*WinState w) unsafe {
    // hidden and cut off now, closed and released once the callback being
    // handled (a script message, say) is over
    let pool = objc.poolPush();
    objc.msg1(w[0].sys.win, sel("orderOut:"), mem.null<u8>());
    objc.msg1(w[0].sys.ucm, sel("removeScriptMessageHandlerForName:"), ns("ipc"));
    objc.msg1(w[0].sys.webview, sel("setNavigationDelegate:"), mem.null<u8>());
    objc.msg1(w[0].sys.win, sel("setDelegate:"), mem.null<u8>());
    objc.setTag(w[0].sys.delegate, stateKey(), mem.null<u8>());
    objc.poolPop(pool);
    let s = mem.addr(w[0].app[0].sys);
    let f = core.bitcast<extern c fn(*u8, *u8, *u8)>(s[0].dispatchAsyncF);
    f(s[0].mainQueue, mem.cast<u8>(w), core.fnAddr(bicWebviewMacDestroyLater));
}

export c fn bicWebviewMacDestroyLater(*u8 ctx) unsafe {
    let w = mem.cast<WinState>(ctx);
    let pool = objc.poolPush();
    objc.call(w[0].sys.win, "close");
    objc.call(w[0].sys.webview, "release");
    objc.call(w[0].sys.win, "release");
    objc.call(w[0].sys.delegate, "release");
    objc.poolPop(pool);
}
