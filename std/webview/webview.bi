// webview: the system's web view in a native window, for desktop apps
// whose interface is a web page: WebKitGTK 4.1 on Linux (loaded at run
// time), WebView2 on Windows (the installed Evergreen runtime, found and
// started without WebView2Loader.dll), WKWebView on macOS (through the
// Objective-C runtime), and OSMX's own browser engine on OSMX (its
// chromium package, started for the window). Nothing is linked at build time.
//
//     let app = webview.app()?;
//     let w = app.open({ title: "demo", url: "http://127.0.0.1:8080/" })?;
//     app.run(e => match e {
//         Message(w, text) => w.eval("reply({json.encode(text)})"),
//         CloseRequested(w) => w.destroy(),
//         _ => {},
//     });
//
// The page talks to the host with window.ipc.postMessage(text), on every
// OS (an initialization script defines it before the page's own scripts);
// each call is a Message event. The host answers with w.eval(script).
//
// run() owns the thread it is called on, which must be the main thread,
// and blocks it in the OS's event loop until quit() or until the last
// window is destroyed. Tasks keep running on the scheduler's worker
// threads meanwhile (an HTTP server serving the page, say), and reach the
// UI thread through a Proxy: proxy.post(data) delivers Event.User(data)
// there. Events are delivered one at a time on the UI thread; one that a
// handler causes (destroying a window, say) waits until the handler
// returns. Handlers should be quick: the windows do not repaint while one
// runs.
//
// A window never closes by itself: closing it (its close button, Alt+F4,
// Cmd+Q) is a CloseRequested event, and the host calls destroy() when it
// agrees, so a veto is not calling it.
//
// Positions and sizes are in logical pixels (points on macOS, pixels at
// 96 DPI on Windows, GTK's application pixels on Linux): the position is
// the outer frame's top-left corner on the screen, the size the content
// area's. Wayland compositors do not tell windows where they are, so
// position() is 0, 0 there and setPosition does nothing.
//
// The OS halves are webview_linux.bi, webview_windows.bi and
// webview_darwin.bi.

enum WebviewError {
    NoRuntime(str why),     // no web view on this system (WebKitGTK or WebView2 missing), or no display
    Failed(str why),
}

// Color is an sRGB color; the window's background before the page draws,
// and where the page is transparent.
struct Color {
    u8 r;
    u8 g;
    u8 b;
    u8 a = 255;
}

struct Options {
    str title = "bismuth";
    int width = 1024;           // content size
    int height = 768;
    int minWidth = 0;           // 0: no minimum
    int minHeight = 0;
    bool resizable = true;
    bool decorations = true;    // false: no title bar or border (the page draws its own, see startDrag)
    bool visible = true;        // false: hidden until show()
    bool center = true;         // centred on the screen at first
    Color? background = null;   // null: the web view's default (white)
    // where the web view keeps cookies, storage and caches. "" is the
    // default: on Linux WebKitGTK's own (~/.local/share/<program>), on
    // Windows %LOCALAPPDATA%\<program>\WebView2, on macOS the default
    // data store. On macOS another folder needs macOS 14 (a data store
    // per folder, by an identifier made from the path; the folder itself
    // is chosen by WebKit).
    str dataDir = "";
    str url = "";               // the page to load at first
    str html = "";              // or a document to show, when url is ""
    str initScript = "";        // run in each new document before its own scripts (top frame)
    bool devtools = false;      // the browser's developer tools (right click, Inspect)
    // asked before the top frame navigates to a URL (links, location,
    // redirects, navigate()); false cancels the navigation. On Linux it is
    // also asked for iframes' navigations.
    fn(str) : bool allowNavigation = allowAll;
}

// allowAll is Options.allowNavigation's default.
fn allowAll(str url) : bool { true }

enum Event {
    Message(Window w, str text),            // the page called window.ipc.postMessage(text)
    CloseRequested(Window w),               // the user asked to close the window
    Moved(Window w, int x, int y),          // the window's new position
    Resized(Window w, int width, int height),   // the content area's new size
    Focused(Window w, bool focused),
    Loaded(Window w, str url),              // a page finished loading
    Destroyed(Window w),                    // the window is gone (after destroy())
    User(str data),                         // a Proxy's post(data)
}

// Geometry is where a window is, for saving and restoring a window's
// place: its position and size when not maximized (or minimized), and
// whether it is maximized.
struct Geometry {
    int x;
    int y;
    int width;
    int height;
    bool maximized = false;
}

// NativeHandle names the OS objects behind a Window, for what std.webview
// leaves out (a dialog parented to the window, taskbar progress, menus).
// kind is NATIVE_WIN32 (window: the HWND; webview: the
// ICoreWebView2Controller, whose CoreWebView2 is the page), NATIVE_COCOA
// (window: the NSWindow; webview: its WKWebView) or NATIVE_GTK (window: the
// GtkWindow; webview: its WebKitWebView; xid: the X11 window id under X11,
// surface: the wl_surface under Wayland). NATIVE_WIN32 and NATIVE_COCOA
// are std.window's numbers for its Native. A destroyed window's handle is
// all null, kind 0. The objects belong to the window: use them on the UI
// thread, and not after destroy().
struct NativeHandle {
    int kind;
    *u8 window;
    *u8 webview;        // the web view: ICoreWebView2Controller, WKWebView or WebKitWebView
    u64 xid;            // GTK on X11, else 0
    *u8 surface;        // GTK on Wayland, else null
}

const NATIVE_WIN32 = 2;
const NATIVE_COCOA = 3;
const NATIVE_GTK = 5;

fn noHandle() : NativeHandle unsafe { NativeHandle { kind: 0, window: mem.null<u8>(), webview: mem.null<u8>(), xid: 0, surface: mem.null<u8>() } }

// AppState is the process's one App: the OS callbacks find it by
// address, so it never moves, and it is never freed (proxies may outlive
// run()).
struct AppState {
    bool ready;
    bool running;
    bool inHandler;
    bool quitting;
    fn(Event) handler;
    List<Event> pending;
    List<*WinState> windows;
    Mutex<List<str>> posted;
    int wakeSent;           // atomic: 1 while a wake-up is on its way to the UI thread
    int quitPosted;         // atomic: a Proxy asked run() to return
    AppSys sys;
}

// WinState is one window's heap half; Window handles point at it. It is
// kept (marked closed) after the window is destroyed, so a stale handle
// is harmless.
struct WinState {
    *AppState app;
    bool closed;
    fn(str) : bool allowNavigation;
    int x;
    int y;
    int width;
    int height;
    Geometry normal;        // the last position and size while not maximized
    WinSys sys;
}

fn noHandler(Event e) {}

// App is the process's web view application: its event loop and windows.
struct App {
    priv *AppState p;
}

// A Window is a handle: copies name the same window, == compares them.
struct Window {
    priv *WinState p;

    fn format(view self, ref StrBuf b, str spec) { ref b.write(unsafe { "webview.Window({core.bitcast<int>(mem.cast<u8>(self.p)):x})" }); }
}

// Proxy reaches the UI thread from any thread or task. Copies are the
// same proxy; it stays valid for the life of the process.
struct Proxy {
    priv *AppState p;
}

fn appCell() : **AppState unsafe { mem.cast<*AppState>(core.static<[1]int>("webview.app")) }

// app starts the platform's web view (once: later calls return the same
// App). Call it, open() and run() on the main thread.
fn app() : App ! WebviewError unsafe {
    let cell = appCell();
    if !mem.isNull(mem.cast<u8>(cell[0])) { return App { p: cell[0] }; }
    let a = mem.alloc<AppState>(1);
    mem.write(a, 0, AppState {
        ready: false,
        running: false,
        inHandler: false,
        quitting: false,
        handler: noHandler,
        pending: List<Event>(),
        windows: List<*WinState>(),
        posted: Mutex<List<str>>(List<str>()),
        wakeSent: 0,
        quitPosted: 0,
        sys: appSysZero(),
    });
    match sysAppInit(a) {
        Ok => {},
        Err(e) => {
            mem.drop(a, 0);
            mem.free(a);
            return e;
        },
    }
    a[0].ready = true;
    cell[0] = a;
    App { p: a }
}

impl App {
    // open makes a window with a web view and starts loading its page.
    // It returns once the web view exists (on Windows that takes a pump
    // of the event loop while WebView2 starts: tens of milliseconds).
    fn open(view self, Options o) : Window ! WebviewError unsafe {
        let a = self.p;
        let w = mem.alloc<WinState>(1);
        mem.write(w, 0, WinState {
            app: a,
            closed: false,
            allowNavigation: o.allowNavigation,
            x: 0,
            y: 0,
            width: o.width,
            height: o.height,
            normal: Geometry { x: 0, y: 0, width: o.width, height: o.height },
            sys: winSysZero(),
        });
        match sysOpen(a, w, o) {
            Ok => {},
            Err(e) => {
                w[0].closed = true;
                return e;
            },
        }
        ref a[0].windows.push(w);
        let (x, y) = sysPosition(w);
        let (cw, ch) = sysSize(w);
        w[0].x = x;
        w[0].y = y;
        w[0].width = cw;
        w[0].height = ch;
        w[0].normal = Geometry { x: x, y: y, width: cw, height: ch };
        Window { p: w }
    }

    // run delivers events to handler until quit() is called or the last
    // window is destroyed. Call it on the main thread.
    fn run(view self, fn(Event) handler) unsafe {
        let a = self.p;
        if a[0].running { panic("webview: run() is already running"); }
        a[0].handler = handler;
        a[0].running = true;
        a[0].quitting = false;
        drain(a);
        drainPosted(a);
        if !a[0].quitting && openCount(a) > 0 { sysRun(a); }
        drain(a);
        a[0].running = false;
        a[0].quitting = false;
        a[0].handler = noHandler;
    }

    // quit makes run() return (after the event being handled).
    fn quit(view self) unsafe { quitApp(self.p); }

    // proxy is a handle other threads and tasks use to reach this App.
    fn proxy(view self) : Proxy { Proxy { p: self.p } }

    // windows are the windows not destroyed yet.
    fn windows(view self) : List<Window> unsafe {
        var out = List<Window>();
        for w in self.p[0].windows {
            if !w[0].closed { ref out.push(Window { p: w }); }
        }
        out
    }
}

impl Proxy {
    // post delivers Event.User(data) on the UI thread, from any thread.
    // Posts arrive in order; ones made while run() is not running wait
    // for it.
    fn post(view self, str data) unsafe {
        let a = self.p;
        a[0].posted.lock(l => { ref l.push(data); });
        wake(a);
    }

    // quit makes run() return, from any thread.
    fn quit(view self) unsafe {
        core.atomicStore(mem.addr(self.p[0].quitPosted), 1);
        wake(self.p);
    }
}

impl Window {
    // navigate loads url in the web view (the navigation filter is asked).
    fn navigate(view self, str url) unsafe { if self.live() { sysNavigate(self.p, url); } }

    // loadHtml shows an HTML document given as text.
    fn loadHtml(view self, str html) unsafe { if self.live() { sysLoadHtml(self.p, html); } }

    // eval runs script in the page's top frame; its result is dropped (to
    // answer, the script can call the page's own functions).
    fn eval(view self, str script) unsafe { if self.live() { sysEval(self.p, script); } }

    // url is the top frame's current URL.
    fn url(view self) : str unsafe { self.live() ? sysUrl(self.p) : "" }

    fn setTitle(view self, str title) unsafe { if self.live() { sysSetTitle(self.p, title); } }

    fn show(view self) unsafe { if self.live() { sysShow(self.p); } }
    fn hide(view self) unsafe { if self.live() { sysHide(self.p); } }
    fn isVisible(view self) : bool unsafe { self.live() && sysIsVisible(self.p) }

    // focus brings the window to the front and gives it the keyboard
    // (un-minimizing it).
    fn focus(view self) unsafe { if self.live() { sysFocus(self.p); } }

    fn minimize(view self) unsafe { if self.live() { sysMinimize(self.p); } }
    fn isMinimized(view self) : bool unsafe { self.live() && sysIsMinimized(self.p) }
    fn maximize(view self) unsafe { if self.live() { sysMaximize(self.p, true); } }
    fn unmaximize(view self) unsafe { if self.live() { sysMaximize(self.p, false); } }
    fn isMaximized(view self) : bool unsafe { self.live() && sysIsMaximized(self.p) }

    fn toggleMaximize(view self) unsafe {
        if self.live() { sysMaximize(self.p, !sysIsMaximized(self.p)); }
    }

    // startDrag moves the window with the pointer while the mouse button
    // that is down stays down: call it from a page's mousedown on its own
    // title bar (through a message) for a window without decorations.
    fn startDrag(view self) unsafe { if self.live() { sysStartDrag(self.p); } }

    // position is the outer frame's top-left corner on the screen.
    fn position(view self) : (int, int) unsafe { self.live() ? sysPosition(self.p) : (0, 0) }

    // size is the content area's size.
    fn size(view self) : (int, int) unsafe { self.live() ? sysSize(self.p) : (0, 0) }

    fn setPosition(view self, int x, int y) unsafe { if self.live() { sysSetPosition(self.p, x, y); } }
    fn setSize(view self, int width, int height) unsafe { if self.live() { sysSetSize(self.p, width, height); } }
    fn setMinSize(view self, int width, int height) unsafe { if self.live() { sysSetMinSize(self.p, width, height); } }

    // geometry is the window's place to save: where it is when not
    // maximized, and whether it is.
    fn geometry(view self) : Geometry unsafe {
        if !self.live() { return self.p[0].normal; }
        noteGeometry(self.p, false);
        var g = self.p[0].normal;
        g.maximized = sysIsMaximized(self.p);
        g
    }

    // setGeometry puts the window where geometry() said it was.
    fn setGeometry(view self, Geometry g) unsafe {
        if !self.live() { return; }
        if sysIsMaximized(self.p) { sysMaximize(self.p, false); }
        sysSetSize(self.p, g.width, g.height);
        sysSetPosition(self.p, g.x, g.y);
        self.p[0].normal = Geometry { x: g.x, y: g.y, width: g.width, height: g.height };
        if g.maximized { sysMaximize(self.p, true); }
    }

    // destroy closes the window for good (a Destroyed event follows); the
    // handle stays safe to use, and does nothing.
    fn destroy(view self) unsafe {
        if !self.live() { return; }
        sysDestroy(self.p);
        closed(self.p);
    }

    fn isDestroyed(view self) : bool unsafe { self.p[0].closed }

    // nativeHandle is the window's OS objects (see NativeHandle). On GTK
    // it realizes a window not shown yet, so its X11 window or Wayland
    // surface exists.
    fn nativeHandle(view self) : NativeHandle unsafe { self.live() ? sysNativeHandle(self.p) : noHandle() }

    priv fn live(view self) : bool unsafe { !self.p[0].closed }
}

// ---------------------------------------------------------------- shared helpers for the OS halves

// deliver queues an event and runs the handler on what is queued, unless
// it is running already (then the outer call delivers it next).
fn deliver(*AppState a, Event e) unsafe {
    ref a[0].pending.push(e);
    drain(a);
}

fn drain(*AppState a) unsafe {
    if !a[0].running || a[0].inHandler { return; }
    a[0].inHandler = true;
    var i = 0;
    while i < a[0].pending.len() {
        let e = a[0].pending[i];
        i += 1;
        let h = a[0].handler;
        h(e);
    }
    ref a[0].pending.clear();
    a[0].inHandler = false;
}

// drainPosted delivers what proxies posted; the OS halves call it on the
// UI thread when woken.
fn drainPosted(*AppState a) unsafe {
    core.atomicStore(mem.addr(a[0].wakeSent), 0);
    var List<str> got = [];
    a[0].posted.lock(l => {
        got = l.clone();
        ref l.clear();
    });
    for d in got { ref a[0].pending.push(Event.User(d)); }
    drain(a);
    if a[0].running && core.atomicXchg(mem.addr(a[0].quitPosted), 0) != 0 { quitApp(a); }
}

fn wake(*AppState a) unsafe {
    if core.atomicCas(mem.addr(a[0].wakeSent), 0, 1) { sysWake(a); }
}

fn quitApp(*AppState a) unsafe {
    if !a[0].running || a[0].quitting { return; }
    a[0].quitting = true;
    sysQuit(a);
}

fn openCount(*AppState a) : int unsafe {
    var n = 0;
    for w in a[0].windows {
        if !w[0].closed { n += 1; }
    }
    n
}

// closed marks a window gone (from destroy() or the OS), tells the
// handler, and ends run() after the last one.
fn closed(*WinState w) unsafe {
    if w[0].closed { return; }
    w[0].closed = true;
    let a = w[0].app;
    deliver(a, Event.Destroyed(Window { p: w }));
    if openCount(a) == 0 { quitApp(a); }
}

// noteGeometry reads the window's position and size, reports changes
// (when report), and keeps the normal geometry current.
fn noteGeometry(*WinState w, bool report) unsafe {
    if w[0].closed { return; }
    let (x, y) = sysPosition(w);
    let (cw, ch) = sysSize(w);
    let moved = x != w[0].x || y != w[0].y;
    let resized = cw != w[0].width || ch != w[0].height;
    w[0].x = x;
    w[0].y = y;
    w[0].width = cw;
    w[0].height = ch;
    if !sysIsMaximized(w) && !sysIsMinimized(w) {
        w[0].normal = Geometry { x: x, y: y, width: cw, height: ch };
    }
    // changes before run() (while a window opens) are not news
    if !report || !w[0].app[0].running { return; }
    if moved { deliver(w[0].app, Event.Moved(Window { p: w }, x, y)); }
    if resized { deliver(w[0].app, Event.Resized(Window { p: w }, cw, ch)); }
}

fn message(*WinState w, str text) unsafe {
    if !w[0].closed { deliver(w[0].app, Event.Message(Window { p: w }, text)); }
}

fn closeRequested(*WinState w) unsafe {
    if !w[0].closed { deliver(w[0].app, Event.CloseRequested(Window { p: w })); }
}

fn focused(*WinState w, bool on) unsafe {
    if !w[0].closed { deliver(w[0].app, Event.Focused(Window { p: w }, on)); }
}

fn loaded(*WinState w, str url) unsafe {
    if !w[0].closed { deliver(w[0].app, Event.Loaded(Window { p: w }, url)); }
}

// navigationAllowed asks the window's filter.
fn navigationAllowed(*WinState w, str url) : bool unsafe {
    let f = w[0].allowNavigation;
    f(url)
}

// ipcScript defines window.ipc.postMessage on top of the OS's own
// channel (post is that channel's expression for one string s).
fn ipcScript(str post) : str {
    "(function()\{if(window.ipc&&window.ipc.__bismuth)return;var p=function(s)\{{post};\};Object.defineProperty(window,'ipc',\{value:Object.freeze(\{postMessage:function(m)\{p(String(m));\},__bismuth:true\}),writable:false,configurable:false\});\})();"
}
