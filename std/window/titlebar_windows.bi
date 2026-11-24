// window on Windows: a client-drawn title bar (Options.clientTitleBar).
//
// WM_NCCALCSIZE gives the caption back to the client area: the default
// calculation takes the frame off every side and the caption off the top,
// and the top is put back, so the left, right and bottom keep the system
// frame (on Windows 10 and 11 invisible but for a one-pixel edge: it is
// the resize border, the drop shadow and Snap). A maximized window hangs
// its frame off the monitor, so its top is inset by the frame's thickness,
// less a sliver where an auto-hide taskbar must stay reachable.
//
// WM_NCHITTEST asks the system frame first; inside the client area it
// answers from the program's TitleBar (hitTitleBar): a resize band along
// the top edge (thinner than the frame, so it does not eat into the menus
// under it), HTMINBUTTON, HTMAXBUTTON and HTCLOSE for the program's
// buttons (HTMAXBUTTON is what Windows 11 shows Snap Layouts from),
// HTCLIENT for the controls on the bar, HTCAPTION for the rest of it.
// The caption's dragging, double click and window menu are the system's.
// The buttons' mouse messages are non-client ones: they are passed on as
// MouseMove, MouseDown and MouseUp at client positions (DefWindowProc
// would draw the classic caption buttons for a press), so the program
// draws their hover and press and acts on the click as for any of its
// buttons.

@link("user32") extern c fn TrackMouseEvent(*u8 tme) : i32;
@link("shell32") extern c fn SHAppBarMessage(u32 msg, *u8 data) : u64;

const WS_CAPTION = 12582912;           // 0x00C00000
const WS_THICKFRAME = 262144;          // 0x00040000
const HT_CLIENT = 1;

// WinBar is the client-drawn title bar's half of a window's Win32 state.
struct WinBar {
    bool tracking;      // TrackMouseEvent asked for WM_NCMOUSELEAVE
    bool pressed;       // a button took a press (the capture is the window's)
}

fn winBarZero() : WinBar { WinBar { tracking: false, pressed: false } }

// winMetric is GetSystemMetricsForDpi at the window's DPI (Windows 10
// 1607 and later), else GetSystemMetrics.
fn winMetric(*u8 hwnd, int index) : int unsafe {
    let u = dl.open("user32.dll");
    if u != null {
        let f = u.sym("GetSystemMetricsForDpi");
        let g = u.sym("GetDpiForWindow");
        if !mem.isNull(f) && !mem.isNull(g) {
            let dpi = core.bitcast<extern c fn(*u8) : u32>(g)(hwnd);
            return int(core.bitcast<extern c fn(i32, u32) : i32>(f)(i32.wrap(index), dpi == 0 ? 96 : dpi));
        }
    }
    int(GetSystemMetrics(i32.wrap(index)))
}

// the sizing frame's thickness: what a maximized window hangs off the
// monitor (SM_CXFRAME / SM_CYFRAME plus SM_CXPADDEDBORDER)
fn winFrameX(*u8 hwnd) : int unsafe { winMetric(hwnd, 32) + winMetric(hwnd, 92) }
fn winFrameY(*u8 hwnd) : int unsafe { winMetric(hwnd, 33) + winMetric(hwnd, 92) }

// winCustomFrame: the client area covers the caption now (not while
// fullscreen, which takes the caption style off)
fn winCustomFrame(*State s, *u8 hwnd) : bool unsafe {
    if !s[0].clientBar { return false; }
    let style = core.bitcast<i64>(GetWindowLongPtrW(hwnd, i32(GWL_STYLE)));
    (style & i64(WS_CAPTION)) == i64(WS_CAPTION)
}

// winAutoHideSliver leaves two pixels on each edge of the monitor that has
// an auto-hide taskbar: a maximized window covering the whole monitor
// reads as fullscreen and keeps the taskbar from sliding out.
fn winAutoHideSliver(*Rect client, *u8 hwnd) unsafe {
    let (mon, work, primary, dev) = winMonitorRect(MonitorFromWindow(hwnd, u32(MONITOR_DEFAULTTONEAREST)));
    // APPBARDATA: cbSize, hWnd (8), uCallbackMessage (16), uEdge (20), rc (24), lParam (40)
    var [12]u32 st = [48, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    if (SHAppBarMessage(4, mem.cast<u8>(mem.addr(st[0]))) & 1) == 0 { return; }   // ABM_GETSTATE: ABS_AUTOHIDE
    for edge in 0..4 {          // ABE_LEFT, ABE_TOP, ABE_RIGHT, ABE_BOTTOM
        var [12]u32 bar = [48, 0, 0, 0, 0, u32(edge), u32.wrap(int(mon.left)), u32.wrap(int(mon.top)), u32.wrap(int(mon.right)), u32.wrap(int(mon.bottom)), 0, 0];
        if SHAppBarMessage(11, mem.cast<u8>(mem.addr(bar[0]))) == 0 { continue; }   // ABM_GETAUTOHIDEBAREX
        match edge {
            0 => { client[0].left += 2; },
            1 => { client[0].top += 2; },
            2 => { client[0].right -= 2; },
            _ => { client[0].bottom -= 2; },
        }
    }
}

// winBarCalcSize answers WM_NCCALCSIZE (wParam TRUE) for a custom frame.
fn winBarCalcSize(*State s, *u8 hwnd, u64 wp, i64 lp) : i64? unsafe {
    if wp == 0 || !winCustomFrame(s, hwnd) { return null; }
    let rc = mem.cast<Rect>(core.bitcast<*u8>(lp));     // NCCALCSIZE_PARAMS.rgrc[0]
    let top = rc[0].top;
    let r = DefWindowProcW(hwnd, 131, wp, lp);
    if r != 0 { return r; }
    rc[0].top = top;
    if IsZoomed(hwnd) != 0 {
        rc[0].top += i32.wrap(winFrameY(hwnd));
        winAutoHideSliver(rc, hwnd);
    }
    0
}

// sysTitleBarHit: the top edge's resize band (half the frame, at least two
// pixels, corners as wide as the frame), then the program's title bar.
fn sysTitleBarHit(*State s, int x, int y) : TitleBarHit unsafe {
    let h = s[0].sys.hwnd;
    let style = core.bitcast<i64>(GetWindowLongPtrW(h, i32(GWL_STYLE)));
    let sizable = (style & i64(WS_THICKFRAME)) != 0 && IsZoomed(h) == 0 && !s[0].sys.disp.full;
    let band = sizable ? max(2, winFrameY(h) / 2) : 0;
    hitTitleBar(s[0].titleBar, x, y, s[0].width, s[0].height, band, winFrameX(h), false)
}

fn winHitCode(TitleBarHit t) : i64 {
    match t {
        Client => 1, Caption => 2, Minimize => 8, Maximize => 9, Close => 20,
        Left => 10, Right => 11, Top => 12, TopLeft => 13, TopRight => 14,
        Bottom => 15, BottomLeft => 16, BottomRight => 17,
    }
}

fn winIsButtonHit(u64 ht) : bool { ht == 8 || ht == 9 || ht == 20 }

// winScreenToClient converts a screen position (a non-client message's
// lParam, or GetCursorPos) to the client area's.
fn winClientPoint(*u8 hwnd, int sx0, int sy0) : (f32, f32) unsafe {
    var [2]i32 p = [i32.wrap(sx0), i32.wrap(sy0)];
    ScreenToClient(hwnd, mem.addr(p));
    (f32(int(p[0])), f32(int(p[1])))
}

// TRACKMOUSEEVENT
struct TrackMouse {
    u32 size;
    u32 flags;
    *u8 hwnd;
    u32 hoverTime;
    u32 pad;
}

// winBarTrack asks for WM_NCMOUSELEAVE (TME_LEAVE | TME_NONCLIENT).
fn winBarTrack(*State s, *u8 hwnd) unsafe {
    if s[0].sys.bar.tracking { return; }
    var t = TrackMouse { size: 24, flags: 2 | 16, hwnd: hwnd, hoverTime: 0, pad: 0 };
    if TrackMouseEvent(mem.cast<u8>(mem.addr(t))) != 0 { s[0].sys.bar.tracking = true; }
}

// winBarMessage handles a client-drawn title bar's messages; null for the
// rest (and for every message without one).
fn winBarMessage(*State s, *u8 hwnd, u32 msg, u64 wp, i64 lp) : i64? unsafe {
    if !s[0].clientBar { return null; }
    match int(msg) {
        131 => { return winBarCalcSize(s, hwnd, wp, lp); },               // WM_NCCALCSIZE
        132 => {                                                          // WM_NCHITTEST
            if !winCustomFrame(s, hwnd) { return null; }
            // the system frame on the left, right and bottom answers for itself
            let hit = DefWindowProcW(hwnd, msg, wp, lp);
            if hit != i64(HT_CLIENT) { return hit; }
            let (cx, cy) = winClientPoint(hwnd, sx(loWord(lp)), sx(hiWord(lp)));
            return winHitCode(sysTitleBarHit(s, int(cx), int(cy)));
        },
        134 => {                                                          // WM_NCACTIVATE
            // no caption to repaint (which flashes the old frame's top)
            if winCustomFrame(s, hwnd) { return DefWindowProcW(hwnd, msg, wp, -1); }
            return null;
        },
        160 => {                                                          // WM_NCMOUSEMOVE
            if !winIsButtonHit(wp) { return null; }
            winBarTrack(s, hwnd);
            let (cx, cy) = winClientPoint(hwnd, sx(loWord(lp)), sx(hiWord(lp)));
            pushMove(s, cx, cy);
            // still the system's: it shows Snap Layouts over HTMAXBUTTON
            return DefWindowProcW(hwnd, msg, wp, lp);
        },
        161 | 163 => {                                                     // WM_NCLBUTTONDOWN, WM_NCLBUTTONDBLCLK
            if !winIsButtonHit(wp) { return null; }
            let (cx, cy) = winClientPoint(hwnd, sx(loWord(lp)), sx(hiWord(lp)));
            pushMove(s, cx, cy);
            // the release comes back as WM_LBUTTONUP, the client's
            SetCapture(hwnd);
            s[0].sys.bar.pressed = true;
            push(s, Event.MouseDown(MouseButton.Left));
            return 0;
        },
        162 => {                                                          // WM_NCLBUTTONUP
            if !winIsButtonHit(wp) { return null; }
            if s[0].sys.bar.pressed {
                s[0].sys.bar.pressed = false;
                push(s, Event.MouseUp(MouseButton.Left));
            }
            return 0;
        },
        514 => {                                                          // WM_LBUTTONUP after a button's press
            s[0].sys.bar.pressed = false;
            return null;
        },
        674 => {                                                          // WM_NCMOUSELEAVE
            s[0].sys.bar.tracking = false;
            var [2]i32 p = [0, 0];
            if GetCursorPos(mem.addr(p)) != 0 {
                // where the pointer went (a client WM_MOUSEMOVE may also
                // come, in either order: this one is right either way)
                let (cx, cy) = winClientPoint(hwnd, int(p[0]), int(p[1]));
                pushMove(s, cx, cy);
            }
            return 0;
        },
        _ => {},
    }
    null
}

// winBarOpen makes the window's frame the custom one once it exists, and
// its client area the size asked for (CreateWindowExW sized the window for
// a caption it no longer has).
fn winBarOpen(*State s, Options o) unsafe {
    if !s[0].clientBar { return; }
    let h = s[0].sys.hwnd;
    // SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
    SetWindowPos(h, mem.null<u8>(), 0, 0, 0, 0, 32 | 2 | 1 | 4 | 16);
    sysSetSize(s, o.width, o.height);
}

// winOpenMaximized fits the restored size to the monitor's work area and
// puts it at the work area's top-left corner (unless the program placed
// the window), as the maximize button's restore goes back to.
fn winOpenMaximized(*State s, Options o) unsafe {
    let h = s[0].sys.hwnd;
    let m = sysMonitor(s);
    if m == null || o.x != null || o.y != null || o.center { return; }
    var wr = Rect { left: 0, top: 0, right: 0, bottom: 0 };
    GetWindowRect(h, mem.addr(wr));
    let ww = min(int(wr.right - wr.left), m.workWidth);
    let wh = min(int(wr.bottom - wr.top), m.workHeight);
    // SWP_NOZORDER | SWP_NOACTIVATE
    SetWindowPos(h, mem.null<u8>(), i32.wrap(m.workX), i32.wrap(m.workY), i32.wrap(ww), i32.wrap(wh), 4 | 16);
}
