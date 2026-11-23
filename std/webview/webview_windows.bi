// webview on Windows: a Win32 window hosting WebView2 (the Chromium-based
// Edge web view), through its COM interfaces. WebView2Loader.dll is not
// needed: the installed Evergreen runtime is found in the registry
// (EdgeUpdate's ClientState or Clients key for the WebView2 runtime, the
// machine's and then the user's), and its EmbeddedBrowserWebView.dll's
// CreateWebViewEnvironmentWithOptionsInternal makes the environment, as
// the loader itself does. WEBVIEW2_BROWSER_EXECUTABLE_FOLDER names a
// fixed-version runtime instead, and a WebView2Loader.dll beside the
// program is the last resort.
//
// WebView2 is asynchronous: open() pumps the message loop until the
// environment and controller exist and the initialization scripts are
// in, so it returns a ready window. The main thread joins a
// single-threaded COM apartment (WebView2 needs one). The page's channel
// is window.chrome.webview.postMessage, wrapped as window.ipc.postMessage.
// Proxies wake the loop with a message to a message-only window.
//
// The process is per-monitor DPI aware; positions and sizes are scaled to
// 96 DPI. A window without decorations keeps its left, right and bottom
// resize borders (invisible on Windows 10 and 11) and drops the title bar.

import std.interop.com;
import std.interop.dl;
import std.os;
import std.os.windows;

@link("user32") @cname("RegisterClassExW") extern c fn wvRegisterClassExW(*WvClass wc) : u16;
@link("user32") @cname("CreateWindowExW") extern c fn wvCreateWindowExW(u32 exStyle, *u16 cls, *u16 title, u32 style, i32 x, i32 y, i32 w, i32 h, *u8 parent, *u8 menu, *u8 inst, *u8 param) : *u8;
@link("user32") @cname("DefWindowProcW") extern c fn wvDefWindowProcW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i64;
@link("user32") @cname("DestroyWindow") extern c fn wvDestroyWindow(*u8 hwnd) : i32;
@link("user32") @cname("ShowWindow") extern c fn wvShowWindow(*u8 hwnd, i32 cmd) : i32;
@link("user32") @cname("GetMessageW") extern c fn wvGetMessageW(*WvMsg msg, *u8 hwnd, u32 lo, u32 hi) : i32;
@link("user32") @cname("TranslateMessage") extern c fn wvTranslateMessage(*WvMsg msg) : i32;
@link("user32") @cname("DispatchMessageW") extern c fn wvDispatchMessageW(*WvMsg msg) : i64;
@link("user32") @cname("PostMessageW") extern c fn wvPostMessageW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i32;
@link("user32") @cname("PostQuitMessage") extern c fn wvPostQuitMessage(i32 code);
@link("user32") @cname("SetWindowLongPtrW") extern c fn wvSetWindowLongPtrW(*u8 hwnd, i32 index, *u8 v) : *u8;
@link("user32") @cname("GetWindowLongPtrW") extern c fn wvGetWindowLongPtrW(*u8 hwnd, i32 index) : *u8;
@link("user32") @cname("LoadCursorW") extern c fn wvLoadCursorW(*u8 inst, *u16 name) : *u8;
@link("user32") @cname("LoadIconW") extern c fn wvLoadIconW(*u8 inst, *u16 name) : *u8;
@link("user32") @cname("AdjustWindowRectEx") extern c fn wvAdjustWindowRectEx(*WvRect r, u32 style, i32 menu, u32 exStyle) : i32;
@link("user32") @cname("GetClientRect") extern c fn wvGetClientRect(*u8 hwnd, *WvRect r) : i32;
@link("user32") @cname("GetWindowRect") extern c fn wvGetWindowRect(*u8 hwnd, *WvRect r) : i32;
@link("user32") @cname("SetWindowTextW") extern c fn wvSetWindowTextW(*u8 hwnd, *u16 text) : i32;
@link("user32") @cname("ReleaseCapture") extern c fn wvReleaseCapture() : i32;
@link("user32") @cname("SetForegroundWindow") extern c fn wvSetForegroundWindow(*u8 hwnd) : i32;
@link("user32") @cname("IsZoomed") extern c fn wvIsZoomed(*u8 hwnd) : i32;
@link("user32") @cname("IsIconic") extern c fn wvIsIconic(*u8 hwnd) : i32;
@link("user32") @cname("IsWindowVisible") extern c fn wvIsWindowVisible(*u8 hwnd) : i32;
@link("user32") @cname("SetWindowPos") extern c fn wvSetWindowPos(*u8 hwnd, *u8 after, i32 x, i32 y, i32 cx, i32 cy, u32 flags) : i32;
@link("user32") @cname("GetCursorPos") extern c fn wvGetCursorPos(*WvPoint p) : i32;
@link("user32") @cname("GetSystemMetrics") extern c fn wvGetSystemMetrics(i32 index) : i32;
@link("user32") @cname("MonitorFromWindow") extern c fn wvMonitorFromWindow(*u8 hwnd, u32 flags) : *u8;
@link("user32") @cname("GetMonitorInfoW") extern c fn wvGetMonitorInfoW(*u8 monitor, *WvMonitorInfo info) : i32;
@link("kernel32") @cname("GetModuleHandleW") extern c fn wvGetModuleHandleW(*u16 name) : *u8;
@link("kernel32") @cname("GetModuleFileNameW") extern c fn wvGetModuleFileNameW(*u8 module, *u16 buf, u32 size) : u32;
@link("kernel32") @cname("LoadLibraryW") extern c fn wvLoadLibraryW(*u16 name) : *u8;
@link("kernel32") @cname("GetFileAttributesW") extern c fn wvGetFileAttributesW(*u16 name) : u32;

struct WvClass {
    u32  size;
    u32  style;
    *u8  wndProc;
    i32  clsExtra;
    i32  wndExtra;
    *u8  instance;
    *u8  icon;
    *u8  cursor;
    *u8  background;
    *u8  menuName;
    *u16 className;
    *u8  iconSm;
}

struct WvMsg {
    *u8 hwnd;
    u32 message;
    u64 wParam;
    i64 lParam;
    u32 time;
    i32 x;
    i32 y;
    u32 priv;
}

struct WvRect {
    i32 left;
    i32 top;
    i32 right;
    i32 bottom;
}

struct WvPoint {
    i32 x;
    i32 y;
}

struct WvMinMaxInfo {
    WvPoint reserved;
    WvPoint maxSize;
    WvPoint maxPosition;
    WvPoint minTrackSize;
    WvPoint maxTrackSize;
}

struct WvMonitorInfo {
    u32 size;
    WvRect monitor;
    WvRect work;
    u32 flags;
}

// The IIDs below are written as their registry form reads (Data1, Data2,
// Data3 as hex numbers, then Data4's bytes), so each can be checked
// against WebView2.h by eye.

// WebView2's vtable slots (WebView2.h, SDK 1.0.2210)
const ENV_CREATE_CONTROLLER = 3;
const CTL_SET_IS_VISIBLE = 4;
const CTL_SET_BOUNDS = 6;
const CTL_MOVE_FOCUS = 12;
const CTL_NOTIFY_PARENT_MOVED = 23;
const CTL_CLOSE = 24;
const CTL_CORE_WEBVIEW2 = 25;
const CTL2_SET_DEFAULT_BACKGROUND_COLOR = 27;
const WV_SETTINGS = 3;
const WV_SOURCE = 4;
const WV_NAVIGATE = 5;
const WV_NAVIGATE_TO_STRING = 6;
const WV_ADD_NAVIGATION_STARTING = 7;
const WV_ADD_NAVIGATION_COMPLETED = 15;
const WV_ADD_SCRIPT_ON_DOCUMENT_CREATED = 27;
const WV_EXECUTE_SCRIPT = 29;
const WV_ADD_WEB_MESSAGE_RECEIVED = 34;
const WV_ADD_NEW_WINDOW_REQUESTED = 44;
const SET_STATUS_BAR = 10;
const SET_DEV_TOOLS = 12;
const ARGS_MESSAGE_TRY_GET_STRING = 5;
const ARGS_NAV_URI = 3;
const ARGS_NAV_SET_CANCEL = 8;
const ARGS_NEW_WINDOW_SET_HANDLED = 6;

// ICoreWebView2Controller2 {C979903E-D4CA-4228-92EB-47EE3FA96EAB}
const IID_CONTROLLER2 = com.Guid { a: 0xC979903E, b: 0xD4CA, c: 0x4228, d: [0x92, 0xEB, 0x47, 0xEE, 0x3F, 0xA9, 0x6E, 0xAB] };
// ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler {4E8A3389-C9D8-4BD2-B6B5-124FEE6CC14D}
const IID_ENV_COMPLETED = com.Guid { a: 0x4E8A3389, b: 0xC9D8, c: 0x4BD2, d: [0xB6, 0xB5, 0x12, 0x4F, 0xEE, 0x6C, 0xC1, 0x4D] };
// ICoreWebView2CreateCoreWebView2ControllerCompletedHandler {6C4819F3-C9B7-4260-8127-C9F5BDE7F68C}
const IID_CONTROLLER_COMPLETED = com.Guid { a: 0x6C4819F3, b: 0xC9B7, c: 0x4260, d: [0x81, 0x27, 0xC9, 0xF5, 0xBD, 0xE7, 0xF6, 0x8C] };
// ICoreWebView2WebMessageReceivedEventHandler {57213F19-00E6-49FA-8E07-898EA01ECBD2}
const IID_MESSAGE_RECEIVED = com.Guid { a: 0x57213F19, b: 0x00E6, c: 0x49FA, d: [0x8E, 0x07, 0x89, 0x8E, 0xA0, 0x1E, 0xCB, 0xD2] };
// ICoreWebView2NavigationStartingEventHandler {9ADBE429-F36D-432B-9DDC-F8881FBD76E3}
const IID_NAVIGATION_STARTING = com.Guid { a: 0x9ADBE429, b: 0xF36D, c: 0x432B, d: [0x9D, 0xDC, 0xF8, 0x88, 0x1F, 0xBD, 0x76, 0xE3] };
// ICoreWebView2NavigationCompletedEventHandler {D33A35BF-1C49-4F98-93AB-006E0533FE1C}
const IID_NAVIGATION_COMPLETED = com.Guid { a: 0xD33A35BF, b: 0x1C49, c: 0x4F98, d: [0x93, 0xAB, 0x00, 0x6E, 0x05, 0x33, 0xFE, 0x1C] };
// ICoreWebView2NewWindowRequestedEventHandler {D4C185FE-C81C-4989-97AF-2D3FA7AB5651}
const IID_NEW_WINDOW_REQUESTED = com.Guid { a: 0xD4C185FE, b: 0xC81C, c: 0x4989, d: [0x97, 0xAF, 0x2D, 0x3F, 0xA7, 0xAB, 0x56, 0x51] };
// ICoreWebView2ExecuteScriptCompletedHandler {49511172-CC67-4BCA-9923-137112F4C4CC}
const IID_EXECUTE_SCRIPT_COMPLETED = com.Guid { a: 0x49511172, b: 0xCC67, c: 0x4BCA, d: [0x99, 0x23, 0x13, 0x71, 0x12, 0xF4, 0xC4, 0xCC] };
// ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler {B99369F3-9B11-47B5-BC6F-8E7895FCEA17}
const IID_ADD_SCRIPT_COMPLETED = com.Guid { a: 0xB99369F3, b: 0x9B11, c: 0x47B5, d: [0xBC, 0x6F, 0x8E, 0x78, 0x95, 0xFC, 0xEA, 0x17] };

// the WebView2 runtime's channel GUID (stable) in EdgeUpdate's keys
const RUNTIME_GUID = "\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5\}";

type HrP = extern c fn(*u8) : i32;
type HrPP = extern c fn(*u8, *u8) : i32;
type HrPI = extern c fn(*u8, i32) : i32;
type HrPU = extern c fn(*u8, u32) : i32;
type HrPpP = extern c fn(*u8, **u8) : i32;
type HrPpW = extern c fn(*u8, **u16) : i32;
type HrPW = extern c fn(*u8, *u16) : i32;
type HrPWP = extern c fn(*u8, *u16, *u8) : i32;
type HrPPP = extern c fn(*u8, *u8, *u8) : i32;
type HrAddHandler = extern c fn(*u8, *u8, *i64) : i32;
type HrSetBounds = extern c fn(*u8, *WvRect) : i32;
// EmbeddedBrowserWebView.dll's entry: (checkRunningInstance, runtimeType
// 0 installed / 1 fixed, userDataDir, options, completed handler)
type CreateInternalFn = extern c fn(i32, i32, *u16, *u8, *u8) : i32;
// WebView2Loader.dll's CreateCoreWebView2EnvironmentWithOptions
type CreateLoaderFn = extern c fn(*u16, *u16, *u8, *u8) : i32;

const WM_DESTROY = 2;
const WM_MOVE = 3;
const WM_SIZE = 5;
const WM_ACTIVATE = 6;
const WM_SETFOCUS = 7;
const WM_CLOSE = 16;
const WM_GETMINMAXINFO = 36;
const WM_NCCREATE = 129;
const WM_NCCALCSIZE = 131;
const WM_NCLBUTTONDOWN = 161;
const WM_DPICHANGED = 736;
const WM_WAKE = 32769;          // WM_APP + 1
const WM_DESTROY_LATER = 32770; // WM_APP + 2
const GWLP_USERDATA = -21;
const WS_OVERLAPPEDWINDOW = 13565952;   // 0x00CF0000
const WS_FIXED = 13238272;              // overlapped, caption, system menu, minimize box: 0x00CA0000
const WS_POPUP = 2147483648;            // 0x80000000
const WS_THICKFRAME = 262144;           // 0x00040000
const WS_SYSMENU = 524288;              // 0x00080000
const WS_MINIMIZEBOX = 131072;          // 0x00020000
const WS_MAXIMIZEBOX = 65536;           // 0x00010000
const WS_CLIPCHILDREN = 33554432;       // 0x02000000
const CW_USEDEFAULT = -2147483648;
const SWP_NOSIZE = 1;
const SWP_NOMOVE = 2;
const SWP_NOZORDER = 4;
const SWP_NOACTIVATE = 16;
const SWP_FRAMECHANGED = 32;
const HTCAPTION = 2;
const SIZE_MINIMIZED = 1;

struct AppSys {
    *u8 instance;
    *u8 msgHwnd;            // message-only window: proxies' wake-ups
    *u16 className;
    *u8 runtime;            // the loaded client or loader DLL
    bool loader;            // runtime is WebView2Loader.dll
    int runtimeType;        // 0 installed, 1 fixed version
    *u8 createEnv;          // its environment-creating entry
    *u8 getDpiForWindow;    // user32's, when there (Windows 10 1607+)
    *u8 getMetricsForDpi;
    *u8 adjustForDpi;
}

struct WinSys {
    *u8 hwnd;
    *u8 env;                // ICoreWebView2Environment
    *u8 controller;         // ICoreWebView2Controller
    *u8 webview;            // ICoreWebView2
    i32 initHr;             // the first failure while starting
    str initWhat;
    bool started;           // controller and scripts are in (or it failed)
    int scriptsPending;
    bool decorations;
    bool resizable;
    int minWidth;
    int minHeight;
    bool destroying;
    Options opts;
}

fn appSysZero() : AppSys unsafe {
    let n = mem.null<u8>();
    AppSys {
        instance: n, msgHwnd: n, className: mem.null<u16>(), runtime: n, loader: false, runtimeType: 0,
        createEnv: n, getDpiForWindow: n, getMetricsForDpi: n, adjustForDpi: n,
    }
}

fn winSysZero() : WinSys unsafe {
    let n = mem.null<u8>();
    WinSys {
        hwnd: n, env: n, controller: n, webview: n, initHr: 0, initWhat: "", started: false, scriptsPending: 0,
        decorations: true, resizable: true, minWidth: 0, minHeight: 0, destroying: false, opts: Options {},
    }
}

fn wsys(*WinState w) : *AppSys unsafe { mem.addr(w[0].app[0].sys) }

fn exists(str path) : bool unsafe {
    let p = windows.wide(path);
    wvGetFileAttributesW(p.asSlice().data()) != u32.max
}

fn loadDll(str path) : *u8 unsafe {
    let p = windows.wide(path);
    wvLoadLibraryW(p.asSlice().data())
}

// clientDll is the runtime's client library under a runtime folder.
fn clientDll(str folder) : str {
    let f = folder.endsWith("\\") ? folder.sub(0, folder.len() - 1) : folder;
    "{f}\\EBWebView\\x64\\EmbeddedBrowserWebView.dll"
}

fn regStr(windows.Root root, str path, str name) : str {
    match windows.openKey(root, path) {
        Ok(k) => {
            let v = k.getStr(name).or("");
            k.close();
            v
        },
        Err(e) => "",
    }
}

// findRuntime loads the WebView2 runtime's client DLL, or the loader.
fn findRuntime(*AppSys s) : void ! WebviewError unsafe {
    var List<(str, int)> tries = [];
    let fixed = os.env("WEBVIEW2_BROWSER_EXECUTABLE_FOLDER") ?? "";
    if !fixed.isEmpty() { ref tries.push((clientDll(fixed), 1)); }
    let List<windows.Root> roots = [windows.Root.LocalMachine, windows.Root.CurrentUser];
    let List<str> bases = ["SOFTWARE\\WOW6432Node\\Microsoft\\EdgeUpdate", "SOFTWARE\\Microsoft\\EdgeUpdate"];
    for root in roots {
        for base in bases {
            // ClientState's EBWebView is the runtime's folder, version included
            let folder = regStr(root, "{base}\\ClientState\\{RUNTIME_GUID}", "EBWebView");
            if !folder.isEmpty() { ref tries.push((clientDll(folder), 0)); }
            // Clients' pv is the version, under the usual install folder
            let pv = regStr(root, "{base}\\Clients\\{RUNTIME_GUID}", "pv");
            if !pv.isEmpty() && pv != "0.0.0.0" {
                let pf = root == windows.Root.LocalMachine ? (os.env("ProgramFiles(x86)") ?? "C:\\Program Files (x86)") : (os.env("LOCALAPPDATA") ?? "");
                if !pf.isEmpty() { ref tries.push((clientDll("{pf}\\Microsoft\\EdgeWebView\\Application\\{pv}"), 0)); }
            }
        }
    }
    for t in tries {
        let (path, kind) = t;
        if !exists(path) { continue; }
        let h = loadDll(path);
        if mem.isNull(h) { continue; }
        let f = dl.Lib { handle: h }.sym("CreateWebViewEnvironmentWithOptionsInternal");
        if mem.isNull(f) { continue; }
        s[0].runtime = h;
        s[0].createEnv = f;
        s[0].loader = false;
        s[0].runtimeType = kind;
        return;
    }
    // last: a WebView2Loader.dll shipped beside the program
    let loaderPath = "{exeDir()}\\WebView2Loader.dll";
    if exists(loaderPath) {
        let h = loadDll(loaderPath);
        if !mem.isNull(h) {
            let f = dl.Lib { handle: h }.sym("CreateCoreWebView2EnvironmentWithOptions");
            if !mem.isNull(f) {
                s[0].runtime = h;
                s[0].createEnv = f;
                s[0].loader = true;
                return;
            }
        }
    }
    WebviewError.NoRuntime("the WebView2 runtime is not installed (https://go.microsoft.com/fwlink/p/?LinkId=2124703)")
}

fn exePath() : str unsafe {
    var [1024]u16 buf;
    let n = int(wvGetModuleFileNameW(mem.null<u8>(), mem.cast<u16>(mem.addr(buf)), 1024));
    windows.fromWide(mem.cast<u16>(mem.addr(buf)), n)
}

fn exeDir() : str {
    let p = unsafe { exePath() };
    let i = p.rfind("\\");
    i == null ? "." : p.sub(0, i)
}

// defaultDataDir is %LOCALAPPDATA%\<program>\WebView2.
fn defaultDataDir() : str {
    let p = unsafe { exePath() };
    let i = p.rfind("\\");
    var name = i == null ? p : p.sub(i + 1, p.len());
    if name.toLower().endsWith(".exe") { name = name.sub(0, name.len() - 4); }
    let base = os.env("LOCALAPPDATA") ?? exeDir();
    "{base}\\{name}\\WebView2"
}

fn sysAppInit(*AppState a) : void ! WebviewError unsafe {
    let s = mem.addr(a[0].sys);
    match com.init(com.COINIT_APARTMENTTHREADED) {
        Ok => {},
        Err(e) => {
            return WebviewError.Failed("this thread is in COM's multithreaded apartment; WebView2 needs the main thread single-threaded ({e})");
        },
    }
    findRuntime(s)?;
    let u = dl.open("user32.dll");
    if u != null {
        let f = u.sym("SetProcessDpiAwarenessContext");
        if !mem.isNull(f) { core.bitcast<extern c fn(int) : i32>(f)(-4); }   // per monitor v2
        s[0].getDpiForWindow = u.sym("GetDpiForWindow");
        s[0].getMetricsForDpi = u.sym("GetSystemMetricsForDpi");
    }
    let inst = wvGetModuleHandleW(mem.null<u16>());
    s[0].instance = inst;
    let name = windows.wide("BismuthWebView");
    let cls = mem.alloc<u16>(name.len());
    for i, c in name { cls[i] = c; }
    var wc = WvClass {
        size: 80,
        style: 3,       // CS_HREDRAW | CS_VREDRAW
        wndProc: core.fnAddr(bicWebviewWndProc),
        clsExtra: 0,
        wndExtra: 0,
        instance: inst,
        icon: wvLoadIconW(inst, core.bitcast<*u16>(1)),   // the executable's icon, else null
        cursor: wvLoadCursorW(mem.null<u8>(), core.bitcast<*u16>(32512)),   // IDC_ARROW
        background: mem.null<u8>(),
        menuName: mem.null<u8>(),
        className: cls,
        iconSm: mem.null<u8>(),
    };
    if wvRegisterClassExW(mem.addr(wc)) == 0 { return WebviewError.Failed("RegisterClassExW failed"); }
    s[0].className = cls;
    // the wake-up window: HWND_MESSAGE (-3) as its parent
    let mw = wvCreateWindowExW(0, cls, cls, 0, 0, 0, 0, 0, core.bitcast<*u8>(-3), mem.null<u8>(), inst, mem.null<u8>());
    if mem.isNull(mw) { return WebviewError.Failed("CreateWindowExW (message window) failed"); }
    s[0].msgHwnd = mw;
}

fn dpiOf(*WinState w) : int unsafe {
    let f = wsys(w)[0].getDpiForWindow;
    if mem.isNull(f) || mem.isNull(w[0].sys.hwnd) { return 96; }
    let d = int(core.bitcast<extern c fn(*u8) : u32>(f)(w[0].sys.hwnd));
    d > 0 ? d : 96
}

fn toPx(*WinState w, int v) : int unsafe { v * dpiOf(w) / 96 }
fn toLogical(*WinState w, int v) : int unsafe { v * 96 / dpiOf(w) }

fn metric(*WinState w, int index) : int unsafe {
    let f = wsys(w)[0].getMetricsForDpi;
    if mem.isNull(f) { return int(wvGetSystemMetrics(i32(index))); }
    int(core.bitcast<extern c fn(i32, u32) : i32>(f)(i32(index), u32(dpiOf(w))))
}

// frameX and frameY are the resize border's thickness, in pixels.
fn frameX(*WinState w) : int unsafe { metric(w, 32) + metric(w, 92) }   // SM_CXFRAME + SM_CXPADDEDBORDER
fn frameY(*WinState w) : int unsafe { metric(w, 33) + metric(w, 92) }   // SM_CYFRAME + SM_CXPADDEDBORDER

fn styleOf(Options o) : u32 {
    if o.decorations { return u32(o.resizable ? WS_OVERLAPPEDWINDOW : WS_FIXED) | u32(WS_CLIPCHILDREN); }
    var s = WS_POPUP | WS_SYSMENU | WS_MINIMIZEBOX | WS_CLIPCHILDREN;
    if o.resizable { s = s | WS_THICKFRAME | WS_MAXIMIZEBOX; }
    u32(s)
}

fn sysOpen(*AppState a, *WinState w, Options o) : void ! WebviewError unsafe {
    let s = mem.addr(a[0].sys);
    w[0].sys.decorations = o.decorations;
    w[0].sys.resizable = o.resizable;
    w[0].sys.minWidth = o.minWidth;
    w[0].sys.minHeight = o.minHeight;
    w[0].sys.opts = o;
    let title = windows.wide(o.title);
    let hwnd = wvCreateWindowExW(0, s[0].className, title.asSlice().data(), styleOf(o), i32(CW_USEDEFAULT), i32(CW_USEDEFAULT),
        i32.wrap(o.width), i32.wrap(o.height), mem.null<u8>(), mem.null<u8>(), s[0].instance, mem.cast<u8>(w));
    if mem.isNull(hwnd) { return WebviewError.Failed("CreateWindowExW failed"); }
    w[0].sys.hwnd = hwnd;
    // the frame as WM_NCCALCSIZE has it, then the content size asked for
    wvSetWindowPos(hwnd, mem.null<u8>(), 0, 0, 0, 0, u32(SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE));
    sysSetSize(w, o.width, o.height);
    if o.center { centre(w); }

    // the environment (its data folder), then the controller: both
    // asynchronous, so the loop runs until they are in
    let dir = o.dataDir.isEmpty() ? defaultDataDir() : o.dataDir;
    let wdir = windows.wide(dir);
    let h = handler(IID_ENV_COMPLETED, w, onEnvironment);
    var i32 hr = 0;
    if s[0].loader {
        hr = core.bitcast<CreateLoaderFn>(s[0].createEnv)(mem.null<u16>(), wdir.asSlice().data(), mem.null<u8>(), h);
    } else {
        hr = core.bitcast<CreateInternalFn>(s[0].createEnv)(1, i32.wrap(s[0].runtimeType), wdir.asSlice().data(), mem.null<u8>(), h);
    }
    com.release(h);
    if hr < 0 {
        failInit(w, hr, s[0].loader ? "WebView2Loader.dll CreateCoreWebView2EnvironmentWithOptions returned" : "EmbeddedBrowserWebView.dll CreateWebViewEnvironmentWithOptionsInternal returned");
    }
    pumpUntil(w);
    if w[0].sys.initHr < 0 || mem.isNull(w[0].sys.webview) {
        let why = w[0].sys.initHr < 0 ? "{w[0].sys.initWhat} {com.hrText(w[0].sys.initHr)}{refusedText()}" : "WebView2 did not start{refusedText()}";
        releaseAll(w);
        wvSetWindowLongPtrW(hwnd, i32(GWLP_USERDATA), mem.null<u8>());
        wvDestroyWindow(hwnd);
        return WebviewError.Failed(why);
    }
    // the first page, once the scripts are in
    if !o.url.isEmpty() {
        sysNavigate(w, o.url);
    } else if !o.html.isEmpty() {
        sysLoadHtml(w, o.html);
    }
    if o.visible {
        wvShowWindow(hwnd, 5);     // SW_SHOW
        wvSetForegroundWindow(hwnd);
    }
}

fn failInit(*WinState w, i32 hr, str what) unsafe {
    if w[0].sys.initHr >= 0 {
        w[0].sys.initHr = hr < 0 ? hr : i32(com.E_FAIL);
        w[0].sys.initWhat = what;
    }
    w[0].sys.started = true;
}

// pumpUntil runs the message loop until the web view has started.
fn pumpUntil(*WinState w) unsafe {
    var msg = WvMsg { hwnd: mem.null<u8>(), message: 0, wParam: 0, lParam: 0, time: 0, x: 0, y: 0, priv: 0 };
    while !w[0].sys.started || w[0].sys.scriptsPending > 0 {
        if w[0].sys.initHr < 0 { return; }
        if wvGetMessageW(mem.addr(msg), mem.null<u8>(), 0, 0) <= 0 { return; }
        wvTranslateMessage(mem.addr(msg));
        wvDispatchMessageW(mem.addr(msg));
    }
}

fn centre(*WinState w) unsafe {
    let hwnd = w[0].sys.hwnd;
    var mi = WvMonitorInfo { size: 40, monitor: WvRect { left: 0, top: 0, right: 0, bottom: 0 }, work: WvRect { left: 0, top: 0, right: 0, bottom: 0 }, flags: 0 };
    if wvGetMonitorInfoW(wvMonitorFromWindow(hwnd, 1), mem.addr(mi)) == 0 { return; }    // MONITOR_DEFAULTTOPRIMARY
    var r = WvRect { left: 0, top: 0, right: 0, bottom: 0 };
    wvGetWindowRect(hwnd, mem.addr(r));
    let ww = r.right - r.left;
    let wh = r.bottom - r.top;
    let x = mi.work.left + (mi.work.right - mi.work.left - ww) / 2;
    let y = mi.work.top + (mi.work.bottom - mi.work.top - wh) / 2;
    wvSetWindowPos(hwnd, mem.null<u8>(), max(x, mi.work.left), max(y, mi.work.top), 0, 0, u32(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE));
}

fn hrOf(*u8 p) : i32 unsafe { i32.wrap(core.bitcast<int>(p)) }

// Refused counts the interfaces our handler objects were asked for and
// do not have, for the error a failed start reports (asking for
// IMarshal and the like is normal; a handler's own IID is not).
struct Refused {
    int n;
    [4]com.Guid iids;
}

fn refused() : *Refused unsafe { core.static<Refused>("webview.refused") }

// handler is com.delegate's object (Invoke at slot 3 with two pointer
// arguments) whose QueryInterface also notes what it refuses.
fn handler(com.Guid iid, *WinState w, fn(*WinState, *u8, *u8) : i32 invoke) : *u8 unsafe {
    let obj = com.delegate<*WinState>(iid, w, invoke);
    let vt = mem.cast<*u8>(obj)[0];
    mem.cast<*u8>(vt)[0] = core.fnAddr(bicWebviewQueryInterface);
    obj
}

export c fn bicWebviewQueryInterface(*u8 obj, *com.Guid riid, **u8 out) : i32 unsafe {
    let hr = com.bicComQueryInterface(obj, riid, out);
    if hr == i32(com.E_NOINTERFACE) && !mem.isNull(riid) {
        let r = refused();
        let id = riid[0];
        var seen = false;
        for i in 0..min(r[0].n, 4) { seen = seen || r[0].iids[i] == id; }
        if !seen {
            r[0].iids[r[0].n % 4] = id;
            r[0].n += 1;
        }
    }
    hr
}

// refusedText names the interfaces refused so far, for an error message.
fn refusedText() : str unsafe {
    let r = refused();
    if r[0].n == 0 { return ""; }
    var List<str> ids = [];
    for i in 0..min(r[0].n, 4) { ref ids.push(r[0].iids[i].str()); }
    "; our handlers were asked for and refused {ids.join(", ")}"
}

fn onEnvironment(*WinState w, *u8 hrp, *u8 env) : i32 unsafe {
    let hr = hrOf(hrp);
    if hr < 0 || mem.isNull(env) {
        failInit(w, hr, "the environment-created handler was given");
        return 0;
    }
    if w[0].closed { return 0; }
    com.addRef(env);
    w[0].sys.env = env;
    let h = handler(IID_CONTROLLER_COMPLETED, w, onController);
    let HrPPP f = com.method(env, ENV_CREATE_CONTROLLER);
    let r = f(env, w[0].sys.hwnd, h);
    com.release(h);
    if r < 0 { failInit(w, r, "ICoreWebView2Environment::CreateCoreWebView2Controller returned"); }
    0
}

fn onController(*WinState w, *u8 hrp, *u8 ctl) : i32 unsafe {
    let hr = hrOf(hrp);
    if hr < 0 || mem.isNull(ctl) {
        failInit(w, hr, "the controller-created handler was given");
        return 0;
    }
    if w[0].closed { return 0; }
    com.addRef(ctl);
    w[0].sys.controller = ctl;
    var wv = mem.null<u8>();
    let HrPpP getWv = com.method(ctl, CTL_CORE_WEBVIEW2);
    let r = getWv(ctl, mem.addr(wv));
    if r < 0 || mem.isNull(wv) {
        failInit(w, r, "ICoreWebView2Controller::get_CoreWebView2");
        return 0;
    }
    w[0].sys.webview = wv;
    let o = w[0].sys.opts;

    var settings = mem.null<u8>();
    let HrPpP getSettings = com.method(wv, WV_SETTINGS);
    if getSettings(wv, mem.addr(settings)) >= 0 && !mem.isNull(settings) {
        let HrPI devTools = com.method(settings, SET_DEV_TOOLS);
        devTools(settings, o.devtools ? 1 : 0);
        let HrPI statusBar = com.method(settings, SET_STATUS_BAR);
        statusBar(settings, 0);
        com.release(settings);
    }
    if o.background != null {
        let c2 = com.query(ctl, IID_CONTROLLER2);
        if !mem.isNull(c2) {
            let c = o.background;
            // COREWEBVIEW2_COLOR is A, R, G, B in memory
            let packed = u32(c.a) | (u32(c.r) << 8) | (u32(c.g) << 16) | (u32(c.b) << 24);
            let HrPU setBg = com.method(c2, CTL2_SET_DEFAULT_BACKGROUND_COLOR);
            setBg(c2, packed);
            com.release(c2);
        }
    }
    addHandler(wv, WV_ADD_WEB_MESSAGE_RECEIVED, handler(IID_MESSAGE_RECEIVED, w, onMessage));
    addHandler(wv, WV_ADD_NAVIGATION_STARTING, handler(IID_NAVIGATION_STARTING, w, onNavigationStarting));
    addHandler(wv, WV_ADD_NAVIGATION_COMPLETED, handler(IID_NAVIGATION_COMPLETED, w, onNavigationCompleted));
    addHandler(wv, WV_ADD_NEW_WINDOW_REQUESTED, handler(IID_NEW_WINDOW_REQUESTED, w, onNewWindow));
    addScript(w, ipcScript("window.chrome.webview.postMessage(s)"));
    if !o.initScript.isEmpty() { addScript(w, o.initScript); }
    fitBounds(w);
    let HrPI visible = com.method(ctl, CTL_SET_IS_VISIBLE);
    visible(ctl, 1);
    w[0].sys.started = true;
    0
}

fn addHandler(*u8 wv, int slot, *u8 h) unsafe {
    var i64 token = 0;
    let HrAddHandler f = com.method(wv, slot);
    f(wv, h, mem.addr(token));
    com.release(h);
}

fn addScript(*WinState w, str script) unsafe {
    let wv = w[0].sys.webview;
    let text = windows.wide(script);
    let h = handler(IID_ADD_SCRIPT_COMPLETED, w, onScriptAdded);
    let HrPWP f = com.method(wv, WV_ADD_SCRIPT_ON_DOCUMENT_CREATED);
    w[0].sys.scriptsPending += 1;
    if f(wv, text.asSlice().data(), h) < 0 { w[0].sys.scriptsPending -= 1; }
    com.release(h);
}

fn onScriptAdded(*WinState w, *u8 hr, *u8 id) : i32 unsafe {
    w[0].sys.scriptsPending = max(w[0].sys.scriptsPending - 1, 0);
    0
}

fn onScriptDone(*WinState w, *u8 hr, *u8 json) : i32 { 0 }

fn onMessage(*WinState w, *u8 sender, *u8 args) : i32 unsafe {
    var p = mem.null<u16>();
    let HrPpW f = com.method(args, ARGS_MESSAGE_TRY_GET_STRING);
    if f(args, mem.addr(p)) >= 0 {
        message(w, com.takeString(p));
    }
    0
}

fn onNavigationStarting(*WinState w, *u8 sender, *u8 args) : i32 unsafe {
    var p = mem.null<u16>();
    let HrPpW uri = com.method(args, ARGS_NAV_URI);
    if uri(args, mem.addr(p)) < 0 { return 0; }
    let url = com.takeString(p);
    if !navigationAllowed(w, url) {
        let HrPI cancel = com.method(args, ARGS_NAV_SET_CANCEL);
        cancel(args, 1);
    }
    0
}

fn onNavigationCompleted(*WinState w, *u8 sender, *u8 args) : i32 unsafe {
    if !w[0].closed { loaded(w, sysUrl(w)); }
    0
}

fn onNewWindow(*WinState w, *u8 sender, *u8 args) : i32 unsafe {
    // no new windows: the page asks the host (a message) to open one
    let HrPI handled = com.method(args, ARGS_NEW_WINDOW_SET_HANDLED);
    handled(args, 1);
    0
}

fn fitBounds(*WinState w) unsafe {
    let ctl = w[0].sys.controller;
    if mem.isNull(ctl) { return; }
    var r = WvRect { left: 0, top: 0, right: 0, bottom: 0 };
    wvGetClientRect(w[0].sys.hwnd, mem.addr(r));
    // a RECT (16 bytes) goes by reference in the Windows x64 convention
    let HrSetBounds f = com.method(ctl, CTL_SET_BOUNDS);
    f(ctl, mem.addr(r));
}

fn releaseAll(*WinState w) unsafe {
    let ctl = w[0].sys.controller;
    if !mem.isNull(ctl) {
        let HrP close = com.method(ctl, CTL_CLOSE);
        close(ctl);
    }
    com.release(w[0].sys.webview);
    com.release(ctl);
    com.release(w[0].sys.env);
    w[0].sys.webview = mem.null<u8>();
    w[0].sys.controller = mem.null<u8>();
    w[0].sys.env = mem.null<u8>();
}

fn loWord(i64 v) : int { int(v) & 65535 }
fn hiWord(i64 v) : int { (int(v) >> 16) & 65535 }

export c fn bicWebviewWndProc(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i64 unsafe {
    if msg == u32(WM_NCCREATE) {
        // CREATESTRUCTW starts with lpCreateParams
        let cs = mem.cast<*u8>(core.bitcast<*u8>(lp));
        wvSetWindowLongPtrW(hwnd, i32(GWLP_USERDATA), cs[0]);
        return wvDefWindowProcW(hwnd, msg, wp, lp);
    }
    let a = appCell()[0];
    if !mem.isNull(mem.cast<u8>(a)) && hwnd == a[0].sys.msgHwnd {
        // the message-only window: proxies' wake-ups
        if msg == u32(WM_WAKE) {
            drainPosted(a);
            return 0;
        }
        return wvDefWindowProcW(hwnd, msg, wp, lp);
    }
    let ud = wvGetWindowLongPtrW(hwnd, i32(GWLP_USERDATA));
    if mem.isNull(ud) { return wvDefWindowProcW(hwnd, msg, wp, lp); }
    let w = mem.cast<WinState>(ud);
    match int(msg) {
        WM_DESTROY_LATER => {
            releaseAll(w);
            wvDestroyWindow(hwnd);
            return 0;
        },
        WM_CLOSE => {
            closeRequested(w);
            return 0;
        },
        WM_DESTROY => {
            wvSetWindowLongPtrW(hwnd, i32(GWLP_USERDATA), mem.null<u8>());
            if !w[0].sys.destroying {
                releaseAll(w);
                closed(w);
            }
            return 0;
        },
        WM_SIZE => {
            fitBounds(w);
            if wp != u64(SIZE_MINIMIZED) { noteGeometry(w, true); }
            return 0;
        },
        WM_MOVE => {
            let ctl = w[0].sys.controller;
            if !mem.isNull(ctl) {
                let HrP f = com.method(ctl, CTL_NOTIFY_PARENT_MOVED);
                f(ctl);
            }
            if wvIsIconic(hwnd) == 0 { noteGeometry(w, true); }
            return 0;
        },
        WM_ACTIVATE => focused(w, loWord(i64.wrap(wp)) != 0),
        WM_SETFOCUS => {
            let ctl = w[0].sys.controller;
            if !mem.isNull(ctl) {
                let HrPI f = com.method(ctl, CTL_MOVE_FOCUS);
                f(ctl, 0);      // COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC
            }
            return 0;
        },
        WM_GETMINMAXINFO => {
            minMaxInfo(w, mem.cast<WvMinMaxInfo>(core.bitcast<*u8>(lp)));
            return 0;
        },
        WM_NCCALCSIZE => {
            if wp != 0 && !w[0].sys.decorations {
                // keep the side and bottom resize borders, drop the title bar
                let r = mem.cast<WvRect>(core.bitcast<*u8>(lp));
                if w[0].sys.resizable && wvIsZoomed(hwnd) == 0 {
                    let fx = i32.wrap(frameX(w));
                    let fy = i32.wrap(frameY(w));
                    r[0].left = r[0].left + fx;
                    r[0].right = r[0].right - fx;
                    r[0].bottom = r[0].bottom - fy;
                }
                return 0;
            }
        },
        WM_DPICHANGED => {
            let r = mem.cast<WvRect>(core.bitcast<*u8>(lp));
            wvSetWindowPos(hwnd, mem.null<u8>(), r[0].left, r[0].top, r[0].right - r[0].left, r[0].bottom - r[0].top, u32(SWP_NOZORDER | SWP_NOACTIVATE));
            return 0;
        },
        _ => {},
    }
    wvDefWindowProcW(hwnd, msg, wp, lp)
}

// minMaxInfo sets the minimum size and, without decorations, keeps a
// maximized window to the monitor's work area (not over the taskbar).
fn minMaxInfo(*WinState w, *WvMinMaxInfo mm) unsafe {
    let hwnd = w[0].sys.hwnd;
    if mem.isNull(hwnd) { return; }
    if w[0].sys.minWidth > 0 || w[0].sys.minHeight > 0 {
        let (dx, dy) = frameSize(w);
        mm[0].minTrackSize = WvPoint {
            x: i32.wrap(toPx(w, w[0].sys.minWidth) + dx),
            y: i32.wrap(toPx(w, w[0].sys.minHeight) + dy),
        };
    }
    if !w[0].sys.decorations {
        var mi = WvMonitorInfo { size: 40, monitor: WvRect { left: 0, top: 0, right: 0, bottom: 0 }, work: WvRect { left: 0, top: 0, right: 0, bottom: 0 }, flags: 0 };
        if wvGetMonitorInfoW(wvMonitorFromWindow(hwnd, 2), mem.addr(mi)) != 0 {    // MONITOR_DEFAULTTONEAREST
            mm[0].maxPosition = WvPoint { x: mi.work.left - mi.monitor.left, y: mi.work.top - mi.monitor.top };
            mm[0].maxSize = WvPoint { x: mi.work.right - mi.work.left, y: mi.work.bottom - mi.work.top };
        }
    }
}

// frameSize is how much larger the window is than its content, in pixels.
fn frameSize(*WinState w) : (int, int) unsafe {
    var wr = WvRect { left: 0, top: 0, right: 0, bottom: 0 };
    var cr = WvRect { left: 0, top: 0, right: 0, bottom: 0 };
    wvGetWindowRect(w[0].sys.hwnd, mem.addr(wr));
    wvGetClientRect(w[0].sys.hwnd, mem.addr(cr));
    (int((wr.right - wr.left) - (cr.right - cr.left)), int((wr.bottom - wr.top) - (cr.bottom - cr.top)))
}

fn sysRun(*AppState a) unsafe {
    var msg = WvMsg { hwnd: mem.null<u8>(), message: 0, wParam: 0, lParam: 0, time: 0, x: 0, y: 0, priv: 0 };
    while wvGetMessageW(mem.addr(msg), mem.null<u8>(), 0, 0) > 0 {
        wvTranslateMessage(mem.addr(msg));
        wvDispatchMessageW(mem.addr(msg));
    }
}

fn sysQuit(*AppState a) unsafe { wvPostQuitMessage(0); }

fn sysWake(*AppState a) unsafe { wvPostMessageW(a[0].sys.msgHwnd, u32(WM_WAKE), 0, 0); }

fn sysNavigate(*WinState w, str url) unsafe {
    let wv = w[0].sys.webview;
    if mem.isNull(wv) { return; }
    let u = windows.wide(url);
    let HrPW f = com.method(wv, WV_NAVIGATE);
    f(wv, u.asSlice().data());
}

fn sysLoadHtml(*WinState w, str html) unsafe {
    let wv = w[0].sys.webview;
    if mem.isNull(wv) { return; }
    let t = windows.wide(html);
    let HrPW f = com.method(wv, WV_NAVIGATE_TO_STRING);
    f(wv, t.asSlice().data());
}

fn sysEval(*WinState w, str script) unsafe {
    let wv = w[0].sys.webview;
    if mem.isNull(wv) { return; }
    let t = windows.wide(script);
    let h = handler(IID_EXECUTE_SCRIPT_COMPLETED, w, onScriptDone);
    let HrPWP f = com.method(wv, WV_EXECUTE_SCRIPT);
    f(wv, t.asSlice().data(), h);
    com.release(h);
}

fn sysUrl(*WinState w) : str unsafe {
    let wv = w[0].sys.webview;
    if mem.isNull(wv) { return ""; }
    var p = mem.null<u16>();
    let HrPpW f = com.method(wv, WV_SOURCE);
    if f(wv, mem.addr(p)) < 0 { return ""; }
    com.takeString(p)
}

fn sysSetTitle(*WinState w, str title) unsafe {
    let t = windows.wide(title);
    wvSetWindowTextW(w[0].sys.hwnd, t.asSlice().data());
}

fn sysShow(*WinState w) unsafe {
    let h = w[0].sys.hwnd;
    wvShowWindow(h, wvIsIconic(h) != 0 ? 9 : 5);     // SW_RESTORE, SW_SHOW
    wvSetForegroundWindow(h);
}

fn sysHide(*WinState w) unsafe { wvShowWindow(w[0].sys.hwnd, 0); }

fn sysIsVisible(*WinState w) : bool unsafe { wvIsWindowVisible(w[0].sys.hwnd) != 0 }

fn sysNativeHandle(*WinState w) : NativeHandle unsafe {
    NativeHandle { kind: NATIVE_WIN32, window: w[0].sys.hwnd, webview: w[0].sys.controller, xid: 0, surface: mem.null<u8>() }
}

fn sysFocus(*WinState w) unsafe {
    let h = w[0].sys.hwnd;
    if wvIsIconic(h) != 0 {
        wvShowWindow(h, 9);
    } else if wvIsWindowVisible(h) == 0 {
        wvShowWindow(h, 5);
    }
    wvSetForegroundWindow(h);
}

fn sysMinimize(*WinState w) unsafe { wvShowWindow(w[0].sys.hwnd, 6); }     // SW_MINIMIZE

fn sysIsMinimized(*WinState w) : bool unsafe { wvIsIconic(w[0].sys.hwnd) != 0 }

fn sysMaximize(*WinState w, bool on) unsafe { wvShowWindow(w[0].sys.hwnd, on ? 3 : 9); }    // SW_MAXIMIZE, SW_RESTORE

fn sysIsMaximized(*WinState w) : bool unsafe { wvIsZoomed(w[0].sys.hwnd) != 0 }

fn sysStartDrag(*WinState w) unsafe {
    var p = WvPoint { x: 0, y: 0 };
    wvGetCursorPos(mem.addr(p));
    wvReleaseCapture();
    let lp = (int(p.x) & 65535) | ((int(p.y) & 65535) << 16);
    wvPostMessageW(w[0].sys.hwnd, u32(WM_NCLBUTTONDOWN), u64(HTCAPTION), i64(lp));
}

fn sysPosition(*WinState w) : (int, int) unsafe {
    var r = WvRect { left: 0, top: 0, right: 0, bottom: 0 };
    wvGetWindowRect(w[0].sys.hwnd, mem.addr(r));
    (toLogical(w, int(r.left)), toLogical(w, int(r.top)))
}

fn sysSize(*WinState w) : (int, int) unsafe {
    var r = WvRect { left: 0, top: 0, right: 0, bottom: 0 };
    wvGetClientRect(w[0].sys.hwnd, mem.addr(r));
    (toLogical(w, int(r.right - r.left)), toLogical(w, int(r.bottom - r.top)))
}

fn sysSetPosition(*WinState w, int x, int y) unsafe {
    wvSetWindowPos(w[0].sys.hwnd, mem.null<u8>(), i32.wrap(toPx(w, x)), i32.wrap(toPx(w, y)), 0, 0, u32(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE));
}

fn sysSetSize(*WinState w, int width, int height) unsafe {
    let (dx, dy) = frameSize(w);
    let cx = toPx(w, max(width, 1)) + dx;
    let cy = toPx(w, max(height, 1)) + dy;
    wvSetWindowPos(w[0].sys.hwnd, mem.null<u8>(), 0, 0, i32.wrap(cx), i32.wrap(cy), u32(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE));
}

fn sysSetMinSize(*WinState w, int width, int height) unsafe {
    w[0].sys.minWidth = width;
    w[0].sys.minHeight = height;
    let (cw, ch) = sysSize(w);
    if cw < width || ch < height { sysSetSize(w, max(cw, width), max(ch, height)); }
}

fn sysDestroy(*WinState w) unsafe {
    // hidden now, torn down once the callback being handled (a web
    // message, say) is over
    w[0].sys.destroying = true;
    wvShowWindow(w[0].sys.hwnd, 0);
    wvPostMessageW(w[0].sys.hwnd, u32(WM_DESTROY_LATER), 0, 0);
}
