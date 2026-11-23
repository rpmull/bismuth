// webview on Linux: a GtkWindow holding a WebKitWebView, from GTK 3 and
// WebKitGTK 4.1 (libwebkit2gtk-4.1.so.0, which brings libgtk-3, GLib and
// JavaScriptCore with it), loaded at run time: a program that imports
// webview starts anywhere and app() reports NoRuntime where WebKitGTK is
// not installed (Debian and Ubuntu: libwebkit2gtk-4.1-0) or there is no
// display. GTK picks Wayland or X11 itself.
//
// The page's channel is a script message handler named "ipc"
// (window.webkit.messageHandlers.ipc), wrapped as window.ipc.postMessage.
// run() is gtk_main(); proxies wake it with g_idle_add, which may be
// called from any thread. A data folder gets its own
// WebKitWebsiteDataManager (data and caches under it) and WebKitWebContext.

import std.interop.dl;

type FnV = extern c fn();
type FnP = extern c fn(*u8);
type FnPI = extern c fn(*u8, i32);
type FnPP = extern c fn(*u8, *u8);
type FnPPP = extern c fn(*u8, *u8, *u8);
type FnPII = extern c fn(*u8, i32, i32);
type FnPpIpI = extern c fn(*u8, *i32, *i32);
type FnRP = extern c fn() : *u8;
type FnRI = extern c fn() : i32;
type FnIRI = extern c fn(i32) : i32;
type FnRT = extern c fn() : u64;
type FnPRP = extern c fn(*u8) : *u8;
type FnPRI = extern c fn(*u8) : i32;
type FnPRU = extern c fn(*u8) : u32;
type FnPPRI = extern c fn(*u8, *u8) : i32;
type FnInitCheck = extern c fn(*u8, *u8) : i32;
type FnConnect = extern c fn(*u8, *u8, *u8, *u8, *u8, i32) : u64;
type FnIdleAdd = extern c fn(*u8, *u8) : u32;
type FnNewProps = extern c fn(u64, u32, **u8, *GValue) : *u8;
type FnValueInit = extern c fn(*GValue, u64) : *GValue;
type FnValueSet = extern c fn(*GValue, *u8);
type FnValueUnset = extern c fn(*GValue);
type FnGeometryHints = extern c fn(*u8, *u8, *GdkGeometry, u32);
type FnBeginDrag = extern c fn(*u8, i32, i32, i32, u32);
type FnDevicePos = extern c fn(*u8, **u8, *i32, *i32);
type FnUserScript = extern c fn(*u8, i32, i32, *u8, *u8) : *u8;
type FnEvaluate = extern c fn(*u8, *u8, i64, *u8, *u8, *u8, *u8, *u8);
type FnRunJs = extern c fn(*u8, *u8, *u8, *u8, *u8);
type FnSetBg = extern c fn(*u8, *GdkRGBA);
type FnTime = extern c fn() : u32;

// GValue, as g_value_init fills it
struct GValue {
    u64 gtype;
    u64 d0;
    u64 d1;
}

struct GdkGeometry {
    i32 minWidth;
    i32 minHeight;
    i32 maxWidth;
    i32 maxHeight;
    i32 baseWidth;
    i32 baseHeight;
    i32 widthInc;
    i32 heightInc;
    f64 minAspect;
    f64 maxAspect;
    i32 winGravity;
    i32 pad;
}

struct GdkRGBA {
    f64 r;
    f64 g;
    f64 b;
    f64 a;
}

// GdkEventButton's start, up to the root coordinates
struct GdkEventButton {
    i32 kind;
    *u8 window;
    i8 sendEvent;
    u32 time;
    f64 x;
    f64 y;
    *u8 axes;
    u32 state;
    u32 button;
    *u8 device;
    f64 xRoot;
    f64 yRoot;
}

const GDK_HINT_MIN_SIZE = 2;
const GDK_WINDOW_STATE_ICONIFIED = 2;
const GDK_WINDOW_STATE_MAXIMIZED = 4;
const GDK_BUTTON_PRESS = 4;
const WEBKIT_LOAD_FINISHED = 3;
const WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION = 0;
const WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION = 1;

struct AppSys {
    *u8 lib;
    FnConnect signalConnect;
    FnIdleAdd idleAdd;
    FnP objectUnref;
    FnP gFree;
    FnNewProps objectNewWithProperties;
    FnValueInit valueInit;
    FnValueSet valueSetObject;
    FnValueSet valueSetString;
    FnValueUnset valueUnset;
    FnV main;
    FnV mainQuit;
    FnRI eventsPending;
    FnIRI mainIterationDo;
    FnTime currentEventTime;
    FnPRP windowNew;
    FnPP windowSetTitle;
    FnPII windowSetDefaultSize;
    FnPII windowResize;
    FnPII windowMove;
    FnPpIpI windowGetPosition;
    FnPpIpI windowGetSize;
    FnGeometryHints windowSetGeometryHints;
    FnPI windowSetDecorated;
    FnPI windowSetResizable;
    FnPI windowSetPosition;
    FnP windowIconify;
    FnP windowDeiconify;
    FnP windowMaximize;
    FnP windowUnmaximize;
    FnP windowPresent;
    FnBeginDrag windowBeginMoveDrag;
    FnPP containerAdd;
    FnP widgetShow;
    FnP widgetShowAll;
    FnP widgetHide;
    FnP widgetDestroy;
    FnP widgetGrabFocus;
    FnPRI widgetGetVisible;
    FnPRP widgetGetWindow;
    FnPRU gdkWindowGetState;
    FnRP gdkDisplayGetDefault;
    FnPRP gdkDisplayGetDefaultSeat;
    FnPRP gdkSeatGetPointer;
    FnDevicePos gdkDeviceGetPosition;
    FnRT webViewGetType;
    FnRT contentManagerGetType;
    FnRT webContextGetType;
    FnRT dataManagerGetType;
    FnRP contentManagerNew;
    FnPPRI registerScriptMessageHandler;
    FnUserScript userScriptNew;
    FnPP contentManagerAddScript;
    FnP userScriptUnref;
    FnPRP webContextNewWithDataManager;
    FnPP loadUri;
    FnPPP loadHtml;
    FnPRP getUri;
    FnEvaluate evaluateJavascript;
    FnRunJs runJavascript;
    FnSetBg setBackgroundColor;
    FnPRP getSettings;
    FnPI setDeveloperExtras;
    FnPRP decisionGetNavigationAction;
    FnPRP navigationActionGetRequest;
    FnPRP uriRequestGetUri;
    FnP policyDecisionIgnore;
    FnPRP jsResultGetValue;
    FnPRP jscValueToString;
}

struct WinSys {
    *u8 window;     // GtkWindow
    *u8 webview;       // WebKitWebView
    *u8 ucm;        // WebKitUserContentManager
    bool noteQueued;
    // the last button press in the page, for startDrag
    u32 pressButton;
    u32 pressTime;
    int pressX;
    int pressY;
}

fn appSysZero() : AppSys unsafe { mem.read(mem.cast<AppSys>(core.static<AppSys>("webview.gtk.zero")), 0) }

fn winSysZero() : WinSys unsafe {
    let n = mem.null<u8>();
    WinSys { window: n, webview: n, ucm: n, noteQueued: false, pressButton: 0, pressTime: 0, pressX: 0, pressY: 0 }
}

fn gtk(*WinState w) : *AppSys unsafe { mem.addr(w[0].app[0].sys) }

fn sym<T>(dl.Lib l, str name, ref str missing) : T unsafe {
    let p = l.sym(name);
    if mem.isNull(p) && missing.isEmpty() { missing = name; }
    core.bitcast<T>(p)
}

fn sysAppInit(*AppState a) : void ! WebviewError unsafe {
    let lm = dl.open("libwebkit2gtk-4.1.so.0");
    if lm == null { return WebviewError.NoRuntime("libwebkit2gtk-4.1.so.0 is not installed (WebKitGTK 4.1)"); }
    let l = lm;
    var missing = "";
    let s = mem.addr(a[0].sys);
    s[0].lib = l.handle;
    s[0].signalConnect = sym<FnConnect>(l, "g_signal_connect_data", ref missing);
    s[0].idleAdd = sym<FnIdleAdd>(l, "g_idle_add", ref missing);
    s[0].objectUnref = sym<FnP>(l, "g_object_unref", ref missing);
    s[0].gFree = sym<FnP>(l, "g_free", ref missing);
    s[0].objectNewWithProperties = sym<FnNewProps>(l, "g_object_new_with_properties", ref missing);
    s[0].valueInit = sym<FnValueInit>(l, "g_value_init", ref missing);
    s[0].valueSetObject = sym<FnValueSet>(l, "g_value_set_object", ref missing);
    s[0].valueSetString = sym<FnValueSet>(l, "g_value_set_string", ref missing);
    s[0].valueUnset = sym<FnValueUnset>(l, "g_value_unset", ref missing);
    s[0].main = sym<FnV>(l, "gtk_main", ref missing);
    s[0].mainQuit = sym<FnV>(l, "gtk_main_quit", ref missing);
    s[0].eventsPending = sym<FnRI>(l, "gtk_events_pending", ref missing);
    s[0].mainIterationDo = sym<FnIRI>(l, "gtk_main_iteration_do", ref missing);
    s[0].currentEventTime = sym<FnTime>(l, "gtk_get_current_event_time", ref missing);
    s[0].windowNew = sym<FnPRP>(l, "gtk_window_new", ref missing);
    s[0].windowSetTitle = sym<FnPP>(l, "gtk_window_set_title", ref missing);
    s[0].windowSetDefaultSize = sym<FnPII>(l, "gtk_window_set_default_size", ref missing);
    s[0].windowResize = sym<FnPII>(l, "gtk_window_resize", ref missing);
    s[0].windowMove = sym<FnPII>(l, "gtk_window_move", ref missing);
    s[0].windowGetPosition = sym<FnPpIpI>(l, "gtk_window_get_position", ref missing);
    s[0].windowGetSize = sym<FnPpIpI>(l, "gtk_window_get_size", ref missing);
    s[0].windowSetGeometryHints = sym<FnGeometryHints>(l, "gtk_window_set_geometry_hints", ref missing);
    s[0].windowSetDecorated = sym<FnPI>(l, "gtk_window_set_decorated", ref missing);
    s[0].windowSetResizable = sym<FnPI>(l, "gtk_window_set_resizable", ref missing);
    s[0].windowSetPosition = sym<FnPI>(l, "gtk_window_set_position", ref missing);
    s[0].windowIconify = sym<FnP>(l, "gtk_window_iconify", ref missing);
    s[0].windowDeiconify = sym<FnP>(l, "gtk_window_deiconify", ref missing);
    s[0].windowMaximize = sym<FnP>(l, "gtk_window_maximize", ref missing);
    s[0].windowUnmaximize = sym<FnP>(l, "gtk_window_unmaximize", ref missing);
    s[0].windowPresent = sym<FnP>(l, "gtk_window_present", ref missing);
    s[0].windowBeginMoveDrag = sym<FnBeginDrag>(l, "gtk_window_begin_move_drag", ref missing);
    s[0].containerAdd = sym<FnPP>(l, "gtk_container_add", ref missing);
    s[0].widgetShow = sym<FnP>(l, "gtk_widget_show", ref missing);
    s[0].widgetShowAll = sym<FnP>(l, "gtk_widget_show_all", ref missing);
    s[0].widgetHide = sym<FnP>(l, "gtk_widget_hide", ref missing);
    s[0].widgetDestroy = sym<FnP>(l, "gtk_widget_destroy", ref missing);
    s[0].widgetGrabFocus = sym<FnP>(l, "gtk_widget_grab_focus", ref missing);
    s[0].widgetGetVisible = sym<FnPRI>(l, "gtk_widget_get_visible", ref missing);
    s[0].widgetGetWindow = sym<FnPRP>(l, "gtk_widget_get_window", ref missing);
    s[0].gdkWindowGetState = sym<FnPRU>(l, "gdk_window_get_state", ref missing);
    s[0].gdkDisplayGetDefault = sym<FnRP>(l, "gdk_display_get_default", ref missing);
    s[0].gdkDisplayGetDefaultSeat = sym<FnPRP>(l, "gdk_display_get_default_seat", ref missing);
    s[0].gdkSeatGetPointer = sym<FnPRP>(l, "gdk_seat_get_pointer", ref missing);
    s[0].gdkDeviceGetPosition = sym<FnDevicePos>(l, "gdk_device_get_position", ref missing);
    s[0].webViewGetType = sym<FnRT>(l, "webkit_web_view_get_type", ref missing);
    s[0].contentManagerGetType = sym<FnRT>(l, "webkit_user_content_manager_get_type", ref missing);
    s[0].webContextGetType = sym<FnRT>(l, "webkit_web_context_get_type", ref missing);
    s[0].dataManagerGetType = sym<FnRT>(l, "webkit_website_data_manager_get_type", ref missing);
    s[0].contentManagerNew = sym<FnRP>(l, "webkit_user_content_manager_new", ref missing);
    s[0].registerScriptMessageHandler = sym<FnPPRI>(l, "webkit_user_content_manager_register_script_message_handler", ref missing);
    s[0].userScriptNew = sym<FnUserScript>(l, "webkit_user_script_new", ref missing);
    s[0].contentManagerAddScript = sym<FnPP>(l, "webkit_user_content_manager_add_script", ref missing);
    s[0].userScriptUnref = sym<FnP>(l, "webkit_user_script_unref", ref missing);
    s[0].webContextNewWithDataManager = sym<FnPRP>(l, "webkit_web_context_new_with_website_data_manager", ref missing);
    s[0].loadUri = sym<FnPP>(l, "webkit_web_view_load_uri", ref missing);
    s[0].loadHtml = sym<FnPPP>(l, "webkit_web_view_load_html", ref missing);
    s[0].getUri = sym<FnPRP>(l, "webkit_web_view_get_uri", ref missing);
    s[0].setBackgroundColor = sym<FnSetBg>(l, "webkit_web_view_set_background_color", ref missing);
    s[0].getSettings = sym<FnPRP>(l, "webkit_web_view_get_settings", ref missing);
    s[0].setDeveloperExtras = sym<FnPI>(l, "webkit_settings_set_enable_developer_extras", ref missing);
    s[0].decisionGetNavigationAction = sym<FnPRP>(l, "webkit_navigation_policy_decision_get_navigation_action", ref missing);
    s[0].navigationActionGetRequest = sym<FnPRP>(l, "webkit_navigation_action_get_request", ref missing);
    s[0].uriRequestGetUri = sym<FnPRP>(l, "webkit_uri_request_get_uri", ref missing);
    s[0].policyDecisionIgnore = sym<FnP>(l, "webkit_policy_decision_ignore", ref missing);
    s[0].jsResultGetValue = sym<FnPRP>(l, "webkit_javascript_result_get_js_value", ref missing);
    s[0].jscValueToString = sym<FnPRP>(l, "jsc_value_to_string", ref missing);
    // evaluate_javascript is WebKitGTK 2.40's; run_javascript the older one
    var none = "";
    s[0].evaluateJavascript = sym<FnEvaluate>(l, "webkit_web_view_evaluate_javascript", ref none);
    s[0].runJavascript = sym<FnRunJs>(l, "webkit_web_view_run_javascript", ref none);
    if !missing.isEmpty() { return WebviewError.NoRuntime("WebKitGTK lacks {missing}"); }
    if mem.isNull(core.bitcast<*u8>(s[0].evaluateJavascript)) && mem.isNull(core.bitcast<*u8>(s[0].runJavascript)) {
        return WebviewError.NoRuntime("WebKitGTK lacks webkit_web_view_evaluate_javascript");
    }
    let init = sym<FnInitCheck>(l, "gtk_init_check", ref missing);
    if !missing.isEmpty() { return WebviewError.NoRuntime("GTK lacks gtk_init_check"); }
    if init(mem.null<u8>(), mem.null<u8>()) == 0 { return WebviewError.NoRuntime("GTK found no display"); }
}

fn connect(*AppSys g, *u8 obj, str signal, *u8 cb, *u8 data) unsafe {
    g[0].signalConnect(obj, signal.cstr(), cb, data, mem.null<u8>(), 0);
}

// newObject is g_object_new with object- and string-valued construct
// properties (g_object_new_with_properties, which is not variadic).
fn newObject(*AppSys g, u64 gtype, view List<(str, u64, *u8)> props) : *u8 unsafe {
    let n = props.len();
    let names = mem.alloc<*u8>(max(n, 1));
    let values = mem.alloc<GValue>(max(n, 1));
    mem.zero(mem.cast<u8>(values), max(n, 1) * mem.size<GValue>());
    for i, p in props {
        let (name, vtype, v) = p;
        names[i] = name.cstr();
        g[0].valueInit(mem.offset(values, i), vtype);
        if vtype == 64 {
            g[0].valueSetString(mem.offset(values, i), v);
        } else {
            g[0].valueSetObject(mem.offset(values, i), v);
        }
    }
    let obj = g[0].objectNewWithProperties(gtype, u32(n), names, values);
    for i in 0..n { g[0].valueUnset(mem.offset(values, i)); }
    mem.free(names);
    mem.free(values);
    obj
}

const G_TYPE_STRING = 64;

fn sysOpen(*AppState a, *WinState w, Options o) : void ! WebviewError unsafe {
    let g = mem.addr(a[0].sys);
    let wp = mem.cast<u8>(w);
    let ucm = g[0].contentManagerNew();
    if mem.isNull(ucm) { return WebviewError.Failed("webkit_user_content_manager_new failed"); }
    g[0].registerScriptMessageHandler(ucm, "ipc".cstr());
    connect(g, ucm, "script-message-received::ipc", core.fnAddr(bicWebviewGtkMessage), wp);
    addScript(g, ucm, ipcScript("window.webkit.messageHandlers.ipc.postMessage(s)"));
    if !o.initScript.isEmpty() { addScript(g, ucm, o.initScript); }

    var List<(str, u64, *u8)> props = [("user-content-manager", g[0].contentManagerGetType(), ucm)];
    var ctx = mem.null<u8>();
    if !o.dataDir.isEmpty() {
        let cache = "{o.dataDir}/cache";
        let List<(str, u64, *u8)> dprops = [
            ("base-data-directory", u64(G_TYPE_STRING), o.dataDir.cstr()),
            ("base-cache-directory", u64(G_TYPE_STRING), cache.cstr()),
        ];
        let dm = newObject(g, g[0].dataManagerGetType(), dprops);
        if mem.isNull(dm) { return WebviewError.Failed("WebKitWebsiteDataManager for {o.dataDir} failed"); }
        ctx = g[0].webContextNewWithDataManager(dm);
        g[0].objectUnref(dm);
        if mem.isNull(ctx) { return WebviewError.Failed("webkit_web_context_new_with_website_data_manager failed"); }
        ref props.push(("web-context", g[0].webContextGetType(), ctx));
    }
    let webview = newObject(g, g[0].webViewGetType(), props);
    if !mem.isNull(ctx) { g[0].objectUnref(ctx); }
    g[0].objectUnref(ucm);
    if mem.isNull(webview) { return WebviewError.Failed("WebKitWebView could not be made"); }

    let win = g[0].windowNew(mem.null<u8>());   // GTK_WINDOW_TOPLEVEL
    w[0].sys.window = win;
    w[0].sys.webview = webview;
    w[0].sys.ucm = ucm;
    g[0].windowSetTitle(win, o.title.cstr());
    g[0].windowSetDefaultSize(win, i32.wrap(o.width), i32.wrap(o.height));
    g[0].windowSetResizable(win, o.resizable ? 1 : 0);
    g[0].windowSetDecorated(win, o.decorations ? 1 : 0);
    if o.center { g[0].windowSetPosition(win, 1); }    // GTK_WIN_POS_CENTER
    if o.minWidth > 0 || o.minHeight > 0 { sysSetMinSize(w, o.minWidth, o.minHeight); }
    if o.background != null {
        let c = o.background;
        var rgba = GdkRGBA { r: f64(c.r) / 255.0, g: f64(c.g) / 255.0, b: f64(c.b) / 255.0, a: f64(c.a) / 255.0 };
        g[0].setBackgroundColor(webview, mem.addr(rgba));
    }
    if o.devtools { g[0].setDeveloperExtras(g[0].getSettings(webview), 1); }
    g[0].containerAdd(win, webview);

    connect(g, win, "delete-event", core.fnAddr(bicWebviewGtkDelete), wp);
    connect(g, win, "destroy", core.fnAddr(bicWebviewGtkDestroy), wp);
    connect(g, win, "configure-event", core.fnAddr(bicWebviewGtkConfigure), wp);
    connect(g, win, "window-state-event", core.fnAddr(bicWebviewGtkConfigure), wp);
    connect(g, win, "focus-in-event", core.fnAddr(bicWebviewGtkFocusIn), wp);
    connect(g, win, "focus-out-event", core.fnAddr(bicWebviewGtkFocusOut), wp);
    connect(g, webview, "button-press-event", core.fnAddr(bicWebviewGtkPress), wp);
    connect(g, webview, "decide-policy", core.fnAddr(bicWebviewGtkDecidePolicy), wp);
    connect(g, webview, "load-changed", core.fnAddr(bicWebviewGtkLoadChanged), wp);

    if !o.url.isEmpty() {
        g[0].loadUri(webview, o.url.cstr());
    } else if !o.html.isEmpty() {
        g[0].loadHtml(webview, o.html.cstr(), mem.null<u8>());
    }
    g[0].widgetShow(webview);
    if o.visible {
        g[0].widgetShow(win);
        g[0].widgetGrabFocus(webview);
    }
}

fn addScript(*AppSys g, *u8 ucm, str source) unsafe {
    // all frames: 0, top frame: 1; at document start: 0
    let s = g[0].userScriptNew(source.cstr(), 1, 0, mem.null<u8>(), mem.null<u8>());
    g[0].contentManagerAddScript(ucm, s);
    g[0].userScriptUnref(s);
}

// queueNote runs noteGeometry once the main loop is idle: GTK's sizes
// are current after the configure event has been handled.
fn queueNote(*WinState w) unsafe {
    if w[0].sys.noteQueued { return; }
    w[0].sys.noteQueued = true;
    gtk(w)[0].idleAdd(core.fnAddr(bicWebviewGtkNote), mem.cast<u8>(w));
}

export c fn bicWebviewGtkNote(*u8 data) : i32 unsafe {
    let w = mem.cast<WinState>(data);
    w[0].sys.noteQueued = false;
    noteGeometry(w, true);
    0
}

export c fn bicWebviewGtkWake(*u8 data) : i32 unsafe {
    drainPosted(mem.cast<AppState>(data));
    0
}

export c fn bicWebviewGtkMessage(*u8 ucm, *u8 result, *u8 data) unsafe {
    let w = mem.cast<WinState>(data);
    let g = gtk(w);
    let v = g[0].jsResultGetValue(result);
    if mem.isNull(v) { return; }
    let p = g[0].jscValueToString(v);
    if mem.isNull(p) { return; }
    let text = core.strFromBytes(p, core.strlen(p));
    g[0].gFree(p);
    message(w, text);
}

export c fn bicWebviewGtkDelete(*u8 widget, *u8 event, *u8 data) : i32 unsafe {
    closeRequested(mem.cast<WinState>(data));
    1
}

export c fn bicWebviewGtkDestroy(*u8 widget, *u8 data) unsafe {
    let w = mem.cast<WinState>(data);
    if !w[0].closed { closed(w); }
}

export c fn bicWebviewGtkConfigure(*u8 widget, *u8 event, *u8 data) : i32 unsafe {
    let w = mem.cast<WinState>(data);
    if !w[0].closed { queueNote(w); }
    0
}

export c fn bicWebviewGtkFocusIn(*u8 widget, *u8 event, *u8 data) : i32 unsafe {
    focused(mem.cast<WinState>(data), true);
    0
}

export c fn bicWebviewGtkFocusOut(*u8 widget, *u8 event, *u8 data) : i32 unsafe {
    focused(mem.cast<WinState>(data), false);
    0
}

export c fn bicWebviewGtkPress(*u8 widget, *GdkEventButton event, *u8 data) : i32 unsafe {
    let w = mem.cast<WinState>(data);
    if event[0].kind == i32(GDK_BUTTON_PRESS) {
        w[0].sys.pressButton = event[0].button;
        w[0].sys.pressTime = event[0].time;
        w[0].sys.pressX = int(event[0].xRoot);
        w[0].sys.pressY = int(event[0].yRoot);
    }
    0
}

export c fn bicWebviewGtkDecidePolicy(*u8 webview, *u8 decision, i32 kind, *u8 data) : i32 unsafe {
    let w = mem.cast<WinState>(data);
    let k = int(kind);
    if k != WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION && k != WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION { return 0; }
    let g = gtk(w);
    if k == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION {
        // no new windows: the page asks the host (a message) to open one
        g[0].policyDecisionIgnore(decision);
        return 1;
    }
    let action = g[0].decisionGetNavigationAction(decision);
    if mem.isNull(action) { return 0; }
    let req = g[0].navigationActionGetRequest(action);
    if mem.isNull(req) { return 0; }
    let p = g[0].uriRequestGetUri(req);
    let url = mem.isNull(p) ? "" : core.strFromBytes(p, core.strlen(p));
    if navigationAllowed(w, url) { return 0; }
    g[0].policyDecisionIgnore(decision);
    1
}

export c fn bicWebviewGtkLoadChanged(*u8 webview, i32 event, *u8 data) unsafe {
    let w = mem.cast<WinState>(data);
    if int(event) == WEBKIT_LOAD_FINISHED { loaded(w, sysUrl(w)); }
}

fn sysRun(*AppState a) unsafe {
    a[0].sys.main();
    // what was queued before the loop ended (windows being destroyed)
    var n = 0;
    while n < 1000 && a[0].sys.eventsPending() != 0 {
        a[0].sys.mainIterationDo(0);
        n += 1;
    }
}

fn sysQuit(*AppState a) unsafe { a[0].sys.mainQuit(); }

fn sysWake(*AppState a) unsafe { a[0].sys.idleAdd(core.fnAddr(bicWebviewGtkWake), mem.cast<u8>(a)); }

fn sysNavigate(*WinState w, str url) unsafe { gtk(w)[0].loadUri(w[0].sys.webview, url.cstr()); }

fn sysLoadHtml(*WinState w, str html) unsafe { gtk(w)[0].loadHtml(w[0].sys.webview, html.cstr(), mem.null<u8>()); }

fn sysEval(*WinState w, str script) unsafe {
    let g = gtk(w);
    let n = mem.null<u8>();
    if !mem.isNull(core.bitcast<*u8>(g[0].evaluateJavascript)) {
        g[0].evaluateJavascript(w[0].sys.webview, script.cstr(), i64(script.len()), n, n, n, n, n);
    } else {
        g[0].runJavascript(w[0].sys.webview, script.cstr(), n, n, n);
    }
}

fn sysUrl(*WinState w) : str unsafe {
    let p = gtk(w)[0].getUri(w[0].sys.webview);
    mem.isNull(p) ? "" : core.strFromBytes(p, core.strlen(p))
}

fn sysSetTitle(*WinState w, str title) unsafe { gtk(w)[0].windowSetTitle(w[0].sys.window, title.cstr()); }

fn sysShow(*WinState w) unsafe {
    let g = gtk(w);
    g[0].widgetShow(w[0].sys.window);
    g[0].windowPresent(w[0].sys.window);
}

fn sysHide(*WinState w) unsafe { gtk(w)[0].widgetHide(w[0].sys.window); }

fn sysIsVisible(*WinState w) : bool unsafe { gtk(w)[0].widgetGetVisible(w[0].sys.window) != 0 }

type FnInstanceIsA = extern c fn(*u8, u64) : i32;
type FnPRT = extern c fn(*u8) : u64;

// sysNativeHandle finds the GdkWindow's X11 id or Wayland surface through
// GDK's backend calls, looked up now (the backend GDK was built without
// has none): the GdkWindow's type says which backend it is.
fn sysNativeHandle(*WinState w) : NativeHandle unsafe {
    let g = gtk(w);
    var h = NativeHandle { kind: NATIVE_GTK, window: w[0].sys.window, webview: w[0].sys.webview, xid: 0, surface: mem.null<u8>() };
    var gw = g[0].widgetGetWindow(w[0].sys.window);
    if mem.isNull(gw) {
        let realize = dl.Lib { handle: g[0].lib }.sym("gtk_widget_realize");
        if !mem.isNull(realize) {
            core.bitcast<FnP>(realize)(w[0].sys.window);
            gw = g[0].widgetGetWindow(w[0].sys.window);
        }
    }
    if mem.isNull(gw) { return h; }
    let l = dl.Lib { handle: g[0].lib };
    let isA = l.sym("g_type_check_instance_is_a");
    if mem.isNull(isA) { return h; }
    let FnInstanceIsA is = core.bitcast<FnInstanceIsA>(isA);
    let x11Type = l.sym("gdk_x11_window_get_type");
    let xid = l.sym("gdk_x11_window_get_xid");
    if !mem.isNull(x11Type) && !mem.isNull(xid) && is(gw, core.bitcast<FnRT>(x11Type)()) != 0 {
        h.xid = core.bitcast<FnPRT>(xid)(gw);
        return h;
    }
    let wlType = l.sym("gdk_wayland_window_get_type");
    let surface = l.sym("gdk_wayland_window_get_wl_surface");
    if !mem.isNull(wlType) && !mem.isNull(surface) && is(gw, core.bitcast<FnRT>(wlType)()) != 0 {
        h.surface = core.bitcast<FnPRP>(surface)(gw);
    }
    h
}

fn sysFocus(*WinState w) unsafe {
    let g = gtk(w);
    g[0].windowDeiconify(w[0].sys.window);
    g[0].widgetShow(w[0].sys.window);
    g[0].windowPresent(w[0].sys.window);
    g[0].widgetGrabFocus(w[0].sys.webview);
}

fn gdkState(*WinState w) : int unsafe {
    let g = gtk(w);
    let gw = g[0].widgetGetWindow(w[0].sys.window);
    mem.isNull(gw) ? 0 : int(g[0].gdkWindowGetState(gw))
}

fn sysMinimize(*WinState w) unsafe { gtk(w)[0].windowIconify(w[0].sys.window); }

fn sysIsMinimized(*WinState w) : bool unsafe { (gdkState(w) & GDK_WINDOW_STATE_ICONIFIED) != 0 }

fn sysMaximize(*WinState w, bool on) unsafe {
    if on {
        gtk(w)[0].windowMaximize(w[0].sys.window);
    } else {
        gtk(w)[0].windowUnmaximize(w[0].sys.window);
    }
}

fn sysIsMaximized(*WinState w) : bool unsafe { (gdkState(w) & GDK_WINDOW_STATE_MAXIMIZED) != 0 }

fn sysStartDrag(*WinState w) unsafe {
    let g = gtk(w);
    var button = int(w[0].sys.pressButton);
    var x = w[0].sys.pressX;
    var y = w[0].sys.pressY;
    var time = w[0].sys.pressTime;
    if button == 0 {
        // no press seen: where the pointer is now (X11 accepts time 0)
        button = 1;
        time = g[0].currentEventTime();
        let d = g[0].gdkDisplayGetDefault();
        if !mem.isNull(d) {
            let seat = g[0].gdkDisplayGetDefaultSeat(d);
            let ptr = mem.isNull(seat) ? mem.null<u8>() : g[0].gdkSeatGetPointer(seat);
            if !mem.isNull(ptr) {
                var i32 px = 0;
                var i32 py = 0;
                g[0].gdkDeviceGetPosition(ptr, mem.null<*u8>(), mem.addr(px), mem.addr(py));
                x = int(px);
                y = int(py);
            }
        }
    }
    g[0].windowBeginMoveDrag(w[0].sys.window, i32.wrap(button), i32.wrap(x), i32.wrap(y), time);
}

fn sysPosition(*WinState w) : (int, int) unsafe {
    var i32 x = 0;
    var i32 y = 0;
    gtk(w)[0].windowGetPosition(w[0].sys.window, mem.addr(x), mem.addr(y));
    (int(x), int(y))
}

fn sysSize(*WinState w) : (int, int) unsafe {
    var i32 cw = 0;
    var i32 ch = 0;
    gtk(w)[0].windowGetSize(w[0].sys.window, mem.addr(cw), mem.addr(ch));
    (int(cw), int(ch))
}

fn sysSetPosition(*WinState w, int x, int y) unsafe { gtk(w)[0].windowMove(w[0].sys.window, i32.wrap(x), i32.wrap(y)); }

fn sysSetSize(*WinState w, int width, int height) unsafe { gtk(w)[0].windowResize(w[0].sys.window, i32.wrap(max(width, 1)), i32.wrap(max(height, 1))); }

fn sysSetMinSize(*WinState w, int width, int height) unsafe {
    var geo = GdkGeometry {
        minWidth: i32.wrap(width), minHeight: i32.wrap(height), maxWidth: 0, maxHeight: 0,
        baseWidth: 0, baseHeight: 0, widthInc: 0, heightInc: 0, minAspect: 0.0, maxAspect: 0.0, winGravity: 0, pad: 0,
    };
    gtk(w)[0].windowSetGeometryHints(w[0].sys.window, mem.null<u8>(), mem.addr(geo), u32(GDK_HINT_MIN_SIZE));
}

fn sysDestroy(*WinState w) unsafe {
    // hidden now, destroyed once the signal being handled (a script
    // message, say) is over
    let g = gtk(w);
    g[0].widgetHide(w[0].sys.window);
    g[0].idleAdd(core.fnAddr(bicWebviewGtkDestroyLater), mem.cast<u8>(w));
}

export c fn bicWebviewGtkDestroyLater(*u8 data) : i32 unsafe {
    let w = mem.cast<WinState>(data);
    w[0].closed = true;
    gtk(w)[0].widgetDestroy(w[0].sys.window);
    0
}
