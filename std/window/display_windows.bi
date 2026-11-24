// window on Windows: window state, fullscreen, position and monitors.
// Minimize, maximize and restore are ShowWindow's; WM_SIZE says which the
// window is in. Fullscreen takes the window's frame off (WS_POPUP) and
// covers its monitor (MonitorFromWindow), keeping the style and
// WINDOWPLACEMENT it had, which put back the position, size and maximized
// state; exclusive fullscreen first switches the monitor's mode
// (ChangeDisplaySettingsExW with CDS_FULLSCREEN), gives it back while the
// window is minimized (which it is when it loses the focus) and for good
// when it leaves fullscreen. Monitors come from EnumDisplayMonitors and
// GetMonitorInfoW, their names from EnumDisplayDevicesW, their modes from
// EnumDisplaySettingsW, their scale from GetDpiForMonitor (shcore.dll,
// Windows 8.1 and later).

import std.interop.dl;

@link("user32") extern c fn GetWindowRect(*u8 hwnd, *Rect r) : i32;
@link("user32") extern c fn GetWindowPlacement(*u8 hwnd, *u8 wp) : i32;
@link("user32") extern c fn SetWindowPlacement(*u8 hwnd, *u8 wp) : i32;
@link("user32") extern c fn MonitorFromWindow(*u8 hwnd, u32 flags) : *u8;
@link("user32") extern c fn MonitorFromPoint(i64 pt, u32 flags) : *u8;
@link("user32") extern c fn GetMonitorInfoW(*u8 mon, *u8 info) : i32;
@link("user32") extern c fn EnumDisplayMonitors(*u8 dc, *Rect clip, *u8 proc, i64 data) : i32;
@link("user32") extern c fn EnumDisplaySettingsW(*u16 device, u32 mode, *u8 dm) : i32;
@link("user32") extern c fn EnumDisplayDevicesW(*u16 device, u32 i, *u8 dd, u32 flags) : i32;
@link("user32") extern c fn ChangeDisplaySettingsExW(*u16 device, *u8 dm, *u8 hwnd, u32 flags, *u8 param) : i32;
@link("user32") extern c fn IsIconic(*u8 hwnd) : i32;
@link("user32") extern c fn IsZoomed(*u8 hwnd) : i32;

const GWL_STYLE = -16;
const WS_POPUP_VISIBLE = 2415919104;      // WS_POPUP | WS_VISIBLE
const SW_MINIMIZE = 6;
const SW_MAXIMIZE = 3;
const SW_RESTORE = 9;
const MONITOR_DEFAULTTONEAREST = 2;
const MONITOR_DEFAULTTOPRIMARY = 1;
const ENUM_CURRENT_SETTINGS = 4294967295;

// WinDisp is the display half of a window's Win32 state.
struct WinDisp {
    bool full;            // fullscreen, by setFullscreen
    i64 style;            // the style before it
    [11]u32 placement;    // and the WINDOWPLACEMENT
    bool exclusive;       // a mode change to undo
    str device;           // on this monitor (\\.\DISPLAYn)
    VideoMode mode;
    bool modeAway;        // minimized: the desktop's mode is back for now
    bool quiet;           // between fullscreen and windowed: no events until it's done
}

fn winDispZero() : WinDisp {
    WinDisp {
        full: false, style: 0, placement: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        exclusive: false, device: "", mode: VideoMode { width: 0, height: 0, refresh: 0.0 }, modeAway: false, quiet: false,
    }
}

// winSized takes WM_SIZE: the State, and Resize unless minimized (its
// size then is 0 x 0). An exclusive mode steps aside while minimized.
fn winSized(*State s, u64 kind, i64 lp) unsafe {
    let d = mem.addr(s[0].sys.disp);
    if d[0].quiet { return; }
    if kind == 1 {                // SIZE_MINIMIZED
        if d[0].exclusive && !d[0].modeAway {
            d[0].modeAway = true;
            winModeBack(d[0].device);
        }
        pushState(s, WindowState.Minimized);
        return;
    }
    if d[0].exclusive && d[0].modeAway {
        d[0].modeAway = false;
        if winModeSet(d[0].device, d[0].mode) { winCover(s); }
    }
    if d[0].full {
        pushState(s, WindowState.Fullscreen);
    } else {
        pushState(s, kind == 2 ? WindowState.Maximized : WindowState.Normal);     // SIZE_MAXIMIZED
    }
    pushResize(s, loWord(lp), hiWord(lp));
}

// winActivated takes WM_ACTIVATE: an exclusive fullscreen window minimizes
// when another one takes the focus, so the desktop has its mode back.
fn winActivated(*State s, u64 wp) unsafe {
    let d = s[0].sys.disp;
    if d.exclusive && (wp & 65535) == 0 && IsIconic(s[0].sys.hwnd) == 0 { ShowWindow(s[0].sys.hwnd, i32(SW_MINIMIZE)); }
}

fn sysMinimize(*State s) unsafe { ShowWindow(s[0].sys.hwnd, i32(SW_MINIMIZE)); }

fn sysMaximize(*State s) unsafe {
    if s[0].sys.disp.full { return; }
    ShowWindow(s[0].sys.hwnd, i32(SW_MAXIMIZE));
}

fn sysRestore(*State s) unsafe {
    let h = s[0].sys.hwnd;
    if IsIconic(h) != 0 || IsZoomed(h) != 0 { ShowWindow(h, i32(SW_RESTORE)); }
}

fn winMonitorRect(*u8 mon) : (Rect, Rect, bool, str) unsafe {
    // MONITORINFOEXW: cbSize, rcMonitor, rcWork, dwFlags, szDevice[32]
    var [26]u32 mi;
    for i in 0..26 { mi[i] = 0; }
    mi[0] = 104;
    GetMonitorInfoW(mon, mem.cast<u8>(mem.addr(mi[0])));
    let r = mem.cast<Rect>(mem.addr(mi[1]));
    let dev = mem.cast<u16>(mem.addr(mi[10]));
    var n = 0;
    while n < 32 && dev[n] != 0 { n += 1; }
    (r[0], r[1], (mi[9] & 1) != 0, utf8Of(dev, n))
}

// winCover puts the borderless window over its monitor.
fn winCover(*State s) unsafe {
    let h = s[0].sys.hwnd;
    let (r, work, primary, dev) = winMonitorRect(MonitorFromWindow(h, u32(MONITOR_DEFAULTTONEAREST)));
    // HWND_TOP, SWP_FRAMECHANGED | SWP_NOOWNERZORDER | SWP_SHOWWINDOW
    SetWindowPos(h, mem.null<u8>(), r.left, r.top, r.right - r.left, r.bottom - r.top, 32 | 512 | 64);
}

fn winDevMode(VideoMode m) : [55]u32 {
    // DEVMODEW, 220 bytes: dmSize (68, the low half of word 17), dmFields (72), dmBitsPerPel (168),
    // dmPelsWidth (172), dmPelsHeight (176), dmDisplayFrequency (184)
    var [55]u32 dm;
    for i in 0..55 { dm[i] = 0; }
    dm[17] = 220;
    dm[18] = 524288 | 1048576;                // DM_PELSWIDTH | DM_PELSHEIGHT
    dm[43] = u32.wrap(m.width);
    dm[44] = u32.wrap(m.height);
    if m.refresh > 0.0 {
        dm[18] = dm[18] | 4194304;            // DM_DISPLAYFREQUENCY
        dm[46] = u32.wrap(int(m.refresh.round()));
    }
    dm
}

fn winModeSet(str device, VideoMode m) : bool unsafe {
    var dm = winDevMode(m);
    let dev = utf16z(device);
    let r = ChangeDisplaySettingsExW(dev, mem.cast<u8>(mem.addr(dm[0])), mem.null<u8>(), 4, mem.null<u8>());   // CDS_FULLSCREEN
    free(mem.cast<u8>(dev));
    r == 0
}

fn winModeBack(str device) unsafe {
    let dev = utf16z(device);
    ChangeDisplaySettingsExW(dev, mem.null<u8>(), mem.null<u8>(), 0, mem.null<u8>());
    free(mem.cast<u8>(dev));
}

fn sysSetFullscreen(*State s, Fullscreen f) : bool unsafe {
    let h = s[0].sys.hwnd;
    let d = mem.addr(s[0].sys.disp);
    var on = true;
    var VideoMode? want = null;
    match f {
        Off => { on = false; },
        Borderless => {},
        Exclusive(m) => { want = m; },
    }
    // the mode: back to the desktop's, then the one asked for
    if d[0].exclusive && (want == null || want != d[0].mode) {
        d[0].exclusive = false;
        if !d[0].modeAway { winModeBack(d[0].device); }
        d[0].modeAway = false;
    }
    if want != null && !d[0].exclusive {
        let (r, work, primary, dev) = winMonitorRect(MonitorFromWindow(h, u32(MONITOR_DEFAULTTONEAREST)));
        var known = false;
        for m in winModes(dev) {
            if m.width == want.width && m.height == want.height && (want.refresh <= 0.0 || (m.refresh - want.refresh).abs() < 0.5) { known = true; }
        }
        if !known || !winModeSet(dev, want) { return false; }
        d[0].exclusive = true;
        d[0].device = dev;
        d[0].mode = want;
    }
    if on && !d[0].full {
        if IsIconic(h) != 0 { ShowWindow(h, i32(SW_RESTORE)); }
        d[0].style = core.bitcast<i64>(GetWindowLongPtrW(h, i32(GWL_STYLE)));
        d[0].placement[0] = 44;
        GetWindowPlacement(h, mem.cast<u8>(mem.addr(d[0].placement[0])));
        d[0].full = true;
        // a maximized window keeps its maximized place through a style
        // change: un-maximize it first (the placement kept says it was)
        d[0].quiet = true;
        if IsZoomed(h) != 0 { ShowWindow(h, i32(SW_RESTORE)); }
        SetWindowLongPtrW(h, i32(GWL_STYLE), core.bitcast<*u8>(WS_POPUP_VISIBLE));
    }
    d[0].quiet = true;
    if on {
        winCover(s);
    } else if d[0].full {
        d[0].full = false;
        SetWindowLongPtrW(h, i32(GWL_STYLE), core.bitcast<*u8>(d[0].style));
        // the frame first (SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE |
        // SWP_NOZORDER | SWP_NOOWNERZORDER), then the placement's normal
        // rectangle, then maximized again if it was, so the maximized
        // size takes the frame into account
        SetWindowPos(h, mem.null<u8>(), 0, 0, 0, 0, 32 | 2 | 1 | 4 | 512);
        let maxed = d[0].placement[2] == 3;       // showCmd SW_SHOWMAXIMIZED
        d[0].placement[2] = 1;                    // SW_SHOWNORMAL
        SetWindowPlacement(h, mem.cast<u8>(mem.addr(d[0].placement[0])));
        if maxed { ShowWindow(h, i32(SW_MAXIMIZE)); }
    }
    d[0].quiet = false;
    // what it is now
    if on {
        pushState(s, WindowState.Fullscreen);
    } else {
        pushState(s, IsZoomed(h) != 0 ? WindowState.Maximized : WindowState.Normal);
    }
    var cr = Rect { left: 0, top: 0, right: 0, bottom: 0 };
    GetClientRect(h, mem.addr(cr));
    pushResize(s, int(cr.right - cr.left), int(cr.bottom - cr.top));
    true
}

// winModes lists a display device's modes (EnumDisplaySettingsW), largest
// first.
fn winModes(str device) : List<VideoMode> unsafe {
    var out = List<VideoMode>();
    let dev = utf16z(device);
    var [55]u32 dm;
    var i = 0;
    loop {
        for k in 0..55 { dm[k] = 0; }
        dm[17] = 220;
        if EnumDisplaySettingsW(dev, u32.wrap(i), mem.cast<u8>(mem.addr(dm[0]))) == 0 { break; }
        // 32 bits a pixel, and no fixed-output (stretched or centered) variants
        if dm[42] == 32 && dm[22] == 0 {
            ref out.push(VideoMode { width: int(dm[43]), height: int(dm[44]), refresh: f32(dm[46]) });
        }
        i += 1;
    }
    free(mem.cast<u8>(dev));
    sortModes(out)
}

fn winCurrentMode(str device) : VideoMode unsafe {
    let dev = utf16z(device);
    var [55]u32 dm;
    for k in 0..55 { dm[k] = 0; }
    dm[17] = 220;
    var m = VideoMode { width: 0, height: 0, refresh: 0.0 };
    if EnumDisplaySettingsW(dev, u32(ENUM_CURRENT_SETTINGS), mem.cast<u8>(mem.addr(dm[0]))) != 0 {
        m = VideoMode { width: int(dm[43]), height: int(dm[44]), refresh: f32(dm[46]) };
    }
    free(mem.cast<u8>(dev));
    m
}

// winMonitorName is the monitor's name (DISPLAY_DEVICEW's DeviceString,
// 128 UTF-16 units at byte 68, of the device's first monitor).
fn winMonitorName(str device) : str unsafe {
    let dev = utf16z(device);
    let dd = mem.cast<u16>(calloc(420, 2));
    mem.cast<u32>(mem.cast<u8>(dd))[0] = 840;
    var name = device;
    if EnumDisplayDevicesW(dev, 0, mem.cast<u8>(dd), 0) != 0 {
        let p = mem.offset(dd, 34);
        var n = 0;
        while n < 128 && p[n] != 0 { n += 1; }
        if n > 0 { name = utf8Of(p, n); }
    }
    free(mem.cast<u8>(dd));
    free(mem.cast<u8>(dev));
    name
}

fn winMonitorScale(*u8 mon) : f32 unsafe {
    let lib = dl.open("shcore.dll");
    if lib == null { return 1.0; }
    let f = lib.sym("GetDpiForMonitor");
    if mem.isNull(f) { return 1.0; }
    var u32 dx = 96;
    var u32 dy = 96;
    if core.bitcast<extern c fn(*u8, i32, *u32, *u32) : i32>(f)(mon, 0, mem.addr(dx), mem.addr(dy)) != 0 { return 1.0; }   // MDT_EFFECTIVE_DPI
    f32(dx) / 96.0
}

fn winMonitorOf(*u8 mon) : Monitor unsafe {
    let (r, work, primary, dev) = winMonitorRect(mon);
    let cur = winCurrentMode(dev);
    var modes = winModes(dev);
    if modes.len() == 0 { ref modes.push(cur); }
    Monitor {
        name: winMonitorName(dev),
        x: int(r.left), y: int(r.top), width: int(r.right - r.left), height: int(r.bottom - r.top),
        workX: int(work.left), workY: int(work.top), workWidth: int(work.right - work.left), workHeight: int(work.bottom - work.top),
        scale: winMonitorScale(mon), primary: primary, mode: cur, modes: modes,
    }
}

// the HMONITORs EnumDisplayMonitors finds: [0] the count, then up to 32
fn monitorCells() : *int unsafe { mem.cast<int>(core.static<[33]int>("window.monitors")) }

export c fn bicMonitorEnum(*u8 mon, *u8 dc, *u8 rect, i64 data) : i32 unsafe {
    let c = monitorCells();
    if c[0] < 32 {
        c[0] += 1;
        c[c[0]] = core.bitcast<int>(mon);
    }
    1
}

fn sysMonitors(*State s) : List<Monitor> unsafe {
    let c = monitorCells();
    c[0] = 0;
    EnumDisplayMonitors(mem.null<u8>(), mem.null<Rect>(), core.fnAddr(bicMonitorEnum), 0);
    var ms = List<Monitor>();
    for i in 1..=c[0] { ref ms.push(winMonitorOf(core.bitcast<*u8>(c[i]))); }
    ms
}

fn sysMonitor(*State s) : Monitor? unsafe { winMonitorOf(MonitorFromWindow(s[0].sys.hwnd, u32(MONITOR_DEFAULTTONEAREST))) }

fn sysPosition(*State s) : (int, int)? unsafe {
    var [2]i32 p = [0, 0];
    ClientToScreen(s[0].sys.hwnd, mem.addr(p));
    (int(p[0]), int(p[1]))
}

// winFrame is how far the window's outer rectangle starts above and left
// of its client area, and how much larger it is.
fn winFrame(*u8 h) : (int, int, int, int) unsafe {
    var wr = Rect { left: 0, top: 0, right: 0, bottom: 0 };
    GetWindowRect(h, mem.addr(wr));
    var cr = Rect { left: 0, top: 0, right: 0, bottom: 0 };
    GetClientRect(h, mem.addr(cr));
    var [2]i32 p = [0, 0];
    ClientToScreen(h, mem.addr(p));
    let dx = int(p[0] - wr.left);
    let dy = int(p[1] - wr.top);
    (dx, dy, int((wr.right - wr.left) - (cr.right - cr.left)), int((wr.bottom - wr.top) - (cr.bottom - cr.top)))
}

fn sysSetPosition(*State s, int x, int y) : bool unsafe {
    let h = s[0].sys.hwnd;
    if s[0].sys.disp.full { return false; }
    let (dx, dy, ew, eh) = winFrame(h);
    // SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
    SetWindowPos(h, mem.null<u8>(), i32.wrap(x - dx), i32.wrap(y - dy), 0, 0, 1 | 4 | 16) != 0
}

fn sysDesktopSize(*State s) : (int, int) unsafe { (s[0].width, s[0].height) }

fn sysSetSize(*State s, int w, int h) unsafe {
    let hw = s[0].sys.hwnd;
    if s[0].sys.disp.full || IsZoomed(hw) != 0 || IsIconic(hw) != 0 { return; }
    let (dx, dy, ew, eh) = winFrame(hw);
    // SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE
    SetWindowPos(hw, mem.null<u8>(), 0, 0, i32.wrap(w + ew), i32.wrap(h + eh), 2 | 4 | 16);
}
