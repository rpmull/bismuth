// window on Windows: a Win32 window class whose WndProc is an
// `export c fn`, and a PeekMessage loop. The window is per-monitor DPI
// aware (sizes are physical pixels). Keys come from the scancode in each
// key message, converted to evdev numbering.
//
// Build with `bic build --gui` for a program with no console window.

import std.interop.dl;

@link("user32") extern c fn RegisterClassExW(*WndClassEx wc) : u16;
@link("user32") extern c fn CreateWindowExW(u32 exStyle, *u16 cls, *u16 title, u32 style, i32 x, i32 y, i32 w, i32 h, *u8 parent, *u8 menu, *u8 inst, *u8 param) : *u8;
@link("user32") extern c fn DefWindowProcW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i64;
@link("user32") extern c fn DestroyWindow(*u8 hwnd) : i32;
@link("user32") extern c fn ShowWindow(*u8 hwnd, i32 cmd) : i32;
@link("user32") extern c fn PeekMessageW(*Msg msg, *u8 hwnd, u32 lo, u32 hi, u32 remove) : i32;
@link("user32") extern c fn TranslateMessage(*Msg msg) : i32;
@link("user32") extern c fn DispatchMessageW(*Msg msg) : i64;
@link("user32") extern c fn SetWindowLongPtrW(*u8 hwnd, i32 index, *u8 v) : *u8;
@link("user32") extern c fn GetWindowLongPtrW(*u8 hwnd, i32 index) : *u8;
@link("user32") extern c fn LoadCursorW(*u8 inst, *u16 name) : *u8;
@link("user32") extern c fn LoadIconW(*u8 inst, *u16 name) : *u8;
@link("user32") extern c fn AdjustWindowRectEx(*Rect r, u32 style, i32 menu, u32 exStyle) : i32;
@link("user32") extern c fn GetClientRect(*u8 hwnd, *Rect r) : i32;
@link("user32") extern c fn SetWindowTextW(*u8 hwnd, *u16 text) : i32;
@link("user32") extern c fn SetCapture(*u8 hwnd) : *u8;
@link("user32") extern c fn ReleaseCapture() : i32;
@link("user32") extern c fn SetForegroundWindow(*u8 hwnd) : i32;
@link("user32") extern c fn SetWindowPos(*u8 hwnd, *u8 after, i32 x, i32 y, i32 w, i32 h, u32 flags) : i32;
@link("kernel32") extern c fn GetModuleHandleW(*u16 name) : *u8;
@link("kernel32") extern c fn MultiByteToWideChar(u32 cp, u32 flags, *u8 s, i32 n, *u16 out, i32 cap) : i32;

struct WndClassEx {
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

struct Msg {
    *u8 hwnd;
    u32 message;
    u64 wParam;
    i64 lParam;
    u32 time;
    i32 x;
    i32 y;
    u32 priv;
}

struct Rect {
    i32 left;
    i32 top;
    i32 right;
    i32 bottom;
}

struct Sys {
    *u8 hwnd;
    *u8 instance;
    *u8 cursor;        // the HCURSOR over the client area (null: hidden): cursor_windows.bi
    int highSurrogate; // a WM_CHAR's first half of a pair: text_windows.bi
    WinDisp disp;      // state, fullscreen, monitors: display_windows.bi
    WinPtr ptr;        // pointer lock: pointer_windows.bi
    WinBar bar;        // a client-drawn title bar: titlebar_windows.bi
}

const GWLP_USERDATA = -21;
const WS_OVERLAPPEDWINDOW = 13565952;   // 0x00CF0000
const WS_FIXED = 13238272;              // overlapped, caption, system menu, minimize box: 0x00CA0000
const CS_OWNDC = 32;
const CS_HREDRAW = 2;
const CS_VREDRAW = 1;
const CW_USEDEFAULT = -2147483648;

fn sysZero() : Sys unsafe { Sys { hwnd: mem.null<u8>(), instance: mem.null<u8>(), cursor: mem.null<u8>(), highSurrogate: 0, disp: winDispZero(), ptr: winPtrZero(), bar: winBarZero() } }

// utf16z converts to a NUL-terminated UTF-16 string the caller frees.
fn utf16z(str s) : *u16 unsafe {
    let n = i32.wrap(s.len());
    let cap = n + 1;
    let out = mem.cast<u16>(calloc(int(cap), 2));
    if n > 0 { MultiByteToWideChar(65001, 0, s.cstr(), n, out, cap); }
    out
}

// classReady: [0] the class atom once registered
fn classCell() : *int unsafe { mem.cast<int>(core.static<[2]int>("window.class")) }

fn ensureClass(*u8 inst) : bool unsafe {
    let cell = classCell();
    if cell[0] != 0 { return true; }
    // per-monitor DPI awareness v2 (Windows 10 1703+), when available
    let u = dl.open("user32.dll");
    if u != null {
        let f = u.sym("SetProcessDpiAwarenessContext");
        if !mem.isNull(f) {
            core.bitcast<extern c fn(int) : i32>(f)(-4);
        }
    }
    let name = utf16z("BismuthWindow");
    var wc = WndClassEx {
        size: 80,
        style: u32(CS_OWNDC | CS_HREDRAW | CS_VREDRAW),
        wndProc: core.fnAddr(bicWndProc),
        clsExtra: 0,
        wndExtra: 0,
        instance: inst,
        icon: LoadIconW(inst, core.bitcast<*u16>(1)),   // the executable's icon (bic --icon), else null
        cursor: LoadCursorW(mem.null<u8>(), core.bitcast<*u16>(32512)),   // IDC_ARROW
        background: mem.null<u8>(),
        menuName: mem.null<u8>(),
        className: name,
        iconSm: mem.null<u8>(),
    };
    let atom = RegisterClassExW(mem.addr(wc));
    if atom == 0 { return false; }
    cell[0] = int(atom);
    cell[1] = core.bitcast<int>(mem.cast<u8>(name));
    true
}

fn sysOpen(*State s, Options o) : void ! WindowError unsafe {
    let inst = GetModuleHandleW(mem.null<u16>());
    if !ensureClass(inst) { return WindowError.Failed("RegisterClassExW failed"); }
    let style = u32(o.resizable ? WS_OVERLAPPEDWINDOW : WS_FIXED);
    var r = Rect { left: 0, top: 0, right: i32.wrap(o.width), bottom: i32.wrap(o.height) };
    AdjustWindowRectEx(mem.addr(r), style, 0, 0);
    let title = utf16z(o.title);
    let cls = mem.cast<u16>(core.bitcast<*u8>(classCell()[1]));
    s[0].sys.instance = inst;
    s[0].sys.cursor = winCursor(Cursor.Arrow);
    s[0].focused = false;      // until WM_SETFOCUS
    // before CreateWindowExW: its first WM_NCCALCSIZE comes from inside it
    s[0].clientBar = o.clientTitleBar;
    let hwnd = CreateWindowExW(0, cls, title, style, i32(CW_USEDEFAULT), i32(CW_USEDEFAULT),
        r.right - r.left, r.bottom - r.top, mem.null<u8>(), mem.null<u8>(), inst, mem.cast<u8>(s));
    free(mem.cast<u8>(title));
    if mem.isNull(hwnd) { return WindowError.Failed("CreateWindowExW failed"); }
    s[0].sys.hwnd = hwnd;
    s[0].scale = winScale(hwnd);
    sysTextInput(s, false);     // no IME until w.textInput(true)
    winBarOpen(s, o);
    if o.x != null || o.y != null {
        let (cx, cy) = sysPosition(s) ?? (0, 0);
        sysSetPosition(s, o.x ?? cx, o.y ?? cy);
    } else if o.center {
        let m = sysMonitor(s);
        if m != null { sysSetPosition(s, m.workX + (m.workWidth - o.width) / 2, m.workY + (m.workHeight - o.height) / 2); }
    }
    if o.maximized {
        winOpenMaximized(s, o);
        ShowWindow(hwnd, 3);    // SW_SHOWMAXIMIZED
    } else {
        ShowWindow(hwnd, 1);    // SW_SHOWNORMAL
    }
    SetForegroundWindow(hwnd);
    var cr = Rect { left: 0, top: 0, right: 0, bottom: 0 };
    GetClientRect(hwnd, mem.addr(cr));
    s[0].width = int(cr.right - cr.left);
    s[0].height = int(cr.bottom - cr.top);
    // the size messages during creation are not news
    ref s[0].queue.clear();
}

// winScale is a window's DPI over 96 (GetDpiForWindow, Windows 10 1607 and
// later; 1 before).
fn winScale(*u8 hwnd) : f32 unsafe {
    let u = dl.open("user32.dll");
    if u == null { return 1.0; }
    let f = u.sym("GetDpiForWindow");
    if mem.isNull(f) { return 1.0; }
    let dpi = core.bitcast<extern c fn(*u8) : u32>(f)(hwnd);
    dpi == 0 ? 1.0 : f32(dpi) / 96.0
}

fn sysPump(*State s) unsafe {
    var msg = Msg { hwnd: mem.null<u8>(), message: 0, wParam: 0, lParam: 0, time: 0, x: 0, y: 0, priv: 0 };
    while PeekMessageW(mem.addr(msg), mem.null<u8>(), 0, 0, 1) != 0 {
        TranslateMessage(mem.addr(msg));
        DispatchMessageW(mem.addr(msg));
    }
}

@link("user32") extern c fn MsgWaitForMultipleObjectsEx(u32 count, *u8 handles, u32 ms, u32 wake, u32 flags) : u32;

// sysWait: MsgWaitForMultipleObjectsEx over every kind of input
// (QS_ALLINPUT); MWMO_INPUTAVAILABLE also returns for input already in
// the thread's queue, which a plain wait would sleep straight through
fn sysWait(*State s, int ms) unsafe {
    MsgWaitForMultipleObjectsEx(0, mem.null<u8>(), u32(min(ms, 0x7FFFFFFF)), 0x04FF, 0x0004);
}

fn sysSetTitle(*State s, str title) unsafe {
    let t = utf16z(title);
    SetWindowTextW(s[0].sys.hwnd, t);
    free(mem.cast<u8>(t));
}

// sysSetBorderColor is DwmSetWindowAttribute(DWMWA_BORDER_COLOR, a
// COLORREF), dwmapi loaded at run time; Windows 10 refuses the attribute.
fn sysSetBorderColor(*State s, BorderColor c) : bool unsafe {
    let hwnd = s[0].sys.hwnd;
    if mem.isNull(hwnd) { return false; }
    let lib = dl.open("dwmapi.dll");
    if lib == null { return false; }
    let f = lib.sym("DwmSetWindowAttribute");
    if mem.isNull(f) { return false; }
    var u32 v = match c {
        Default => 0xFFFFFFFF,          // DWMWA_COLOR_DEFAULT
        None => 0xFFFFFFFE,             // DWMWA_COLOR_NONE
        Rgb(r, g, b) => u32(r) | (u32(g) << 8) | (u32(b) << 16),
    };
    let hr = core.bitcast<extern c fn(*u8, u32, *u8, u32) : i32>(f)(hwnd, 34, mem.cast<u8>(mem.addr(v)), 4);
    hr >= 0
}

fn sysNative(*State s) : Native unsafe {
    Native { kind: NATIVE_WIN32, display: s[0].sys.instance, window: s[0].sys.hwnd }
}

fn sysClose(*State s) unsafe {
    let h = s[0].sys.hwnd;
    let d = s[0].sys.disp;
    if d.exclusive && !d.modeAway { winModeBack(d.device); }
    if s[0].pointerLock {
        winRawMouse(s, false);
        if s[0].sys.ptr.clipped { ClipCursor(mem.null<Rect>()); }
    }
    SetWindowLongPtrW(h, i32(GWLP_USERDATA), mem.null<u8>());
    DestroyWindow(h);
}

fn loWord(i64 v) : int { int(v) & 65535 }
fn hiWord(i64 v) : int { (int(v) >> 16) & 65535 }
fn sx(int v) : int { int(i16.wrap(v)) }

// winKey converts a key message to an evdev code: set-1 scancodes are
// evdev codes for the main block; extended (E0) keys differ.
fn winKey(u64 wp, i64 lp) : int {
    let sc = (int(lp) >> 16) & 255;
    let ext = ((int(lp) >> 24) & 1) == 1;
    if wp == 19 { return 119; }     // VK_PAUSE
    if wp == 144 { return 69; }     // VK_NUMLOCK
    if !ext { return sc; }
    match sc {
        28 => 96, 29 => 97, 53 => 98, 55 => 99, 56 => 100,
        71 => 102, 72 => 103, 73 => 104, 75 => 105, 77 => 106,
        79 => 107, 80 => 108, 81 => 109, 82 => 110, 83 => 111,
        91 => 125, 92 => 126, 93 => 127,
        _ => 0,
    }
}

// bicWndProc receives every message of every Bismuth window; the State
// pointer rides in GWLP_USERDATA, set from CreateWindowExW's parameter.
export c fn bicWndProc(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i64 unsafe {
    if msg == 129 {     // WM_NCCREATE: CREATESTRUCTW starts with lpCreateParams
        let cs = mem.cast<*u8>(core.bitcast<*u8>(lp));
        SetWindowLongPtrW(hwnd, i32(GWLP_USERDATA), cs[0]);
        return DefWindowProcW(hwnd, msg, wp, lp);
    }
    let s = mem.cast<State>(GetWindowLongPtrW(hwnd, i32(GWLP_USERDATA)));
    if mem.isNull(mem.cast<u8>(s)) { return DefWindowProcW(hwnd, msg, wp, lp); }
    if msg == 61 {     // WM_GETOBJECT: UI Automation asking for the window's tree (access_windows.bi)
        let r = accessGetObject(s, hwnd, wp, lp);
        if r != null { return r; }
    }
    let bar = winBarMessage(s, hwnd, msg, wp, lp);
    if bar != null { return bar; }
    let handled = winTextMessage(s, hwnd, msg, wp, lp);
    if handled != null { return handled; }
    match int(msg) {
        16 => { push(s, Event.Close); return 0; },                     // WM_CLOSE
        5 => { winSized(s, wp, lp); winClip(s); return 0; },           // WM_SIZE
        6 => winActivated(s, wp),                                      // WM_ACTIVATE
        20 => { return 1; },                                           // WM_ERASEBKGND
        736 => {                                                       // WM_DPICHANGED: take the size Windows suggests
            let r = mem.cast<Rect>(core.bitcast<*u8>(lp));
            pushScale(s, f32(loWord(i64.wrap(wp))) / 96.0);
            SetWindowPos(hwnd, mem.null<u8>(), r[0].left, r[0].top, r[0].right - r[0].left, r[0].bottom - r[0].top, 20);   // SWP_NOZORDER | SWP_NOACTIVATE
            return 0;
        },
        32 => if loWord(lp) == 1 {                                     // WM_SETCURSOR, in the client area
            SetCursor(s[0].sys.cursor);
            return 1;
        },
        7 => { pushFocus(s, true); winClip(s); },                      // WM_SETFOCUS
        8 => { pushFocus(s, false); winClip(s); },                     // WM_KILLFOCUS
        3 => winClip(s),                                               // WM_MOVE
        255 => winRawInput(s, lp),                                     // WM_INPUT
        256 => if wp != u64(VK_PROCESSKEY) { pushKey(s, winKey(wp, lp), true); },   // WM_KEYDOWN, unless the IME takes it
        260 => pushKey(s, winKey(wp, lp), true),                       // WM_SYSKEYDOWN
        257 => pushKey(s, winKey(wp, lp), false),                      // WM_KEYUP
        261 => pushKey(s, winKey(wp, lp), false),                      // WM_SYSKEYUP
        512 => pushMove(s, f32(sx(loWord(lp))), f32(sx(hiWord(lp)))),
        513 => { SetCapture(hwnd); push(s, Event.MouseDown(MouseButton.Left)); },
        514 => { ReleaseCapture(); push(s, Event.MouseUp(MouseButton.Left)); },
        516 => { SetCapture(hwnd); push(s, Event.MouseDown(MouseButton.Right)); },
        517 => { ReleaseCapture(); push(s, Event.MouseUp(MouseButton.Right)); },
        519 => { SetCapture(hwnd); push(s, Event.MouseDown(MouseButton.Middle)); },
        520 => { ReleaseCapture(); push(s, Event.MouseUp(MouseButton.Middle)); },
        522 => push(s, Event.Scroll(0.0, f32(sx(hiWord(i64.wrap(wp)))) / 120.0)),   // WM_MOUSEWHEEL
        526 => push(s, Event.Scroll(f32(sx(hiWord(i64.wrap(wp)))) / 120.0, 0.0)),   // WM_MOUSEHWHEEL
        _ => {},
    }
    // system keys (Alt+F4, Alt+Space) still need the default handling
    DefWindowProcW(hwnd, msg, wp, lp)
}

// present: the window has no surface of its own here (NATIVE_OSMX's)
fn sysPresent(*State s) {}
