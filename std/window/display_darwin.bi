// window on macOS: window state, fullscreen, position and monitors.
// Minimize, maximize and restore are miniaturize:, zoom: and
// deminiaturize:, reported back through the delegate. Fullscreen is
// toggleFullScreen: (the window gets its own space, as in other Mac apps),
// which the delegate's windowDidEnterFullScreen: and
// windowDidExitFullScreen: confirm; exclusive fullscreen first switches
// the screen's mode with CGDisplaySetDisplayMode, and
// CGRestorePermanentDisplayConfiguration puts the desktop's back.
// Monitors are NSScreens, in points with the origin at the primary
// screen's top-left corner (Cocoa's is its bottom-left), their modes
// CoreGraphics'. Type-checked; not yet run on a Mac.

import std.interop.dl;

fn cg() : dl.Lib? { objc.framework("CoreGraphics") }

fn cgFn<T>(str name) : T unsafe {
    let lib = cg();
    if lib == null { return core.bitcast<T>(mem.null<u8>()); }
    core.bitcast<T>(lib.sym(name))
}

fn cfFn<T>(str name) : T unsafe {
    let lib = objc.framework("CoreFoundation");
    if lib == null { return core.bitcast<T>(mem.null<u8>()); }
    core.bitcast<T>(lib.sym(name))
}

fn rectOf(*u8 obj, str s) : NSRect unsafe { objc.sendStret<extern c fn(*u8, *u8) : NSRect>()(obj, objc.sel(s)) }

fn isZoomed(*State s) : bool unsafe { objc.msgRetU(s[0].sys.win, objc.sel("isZoomed")) & 255 != 0 }
fn isMiniaturized(*State s) : bool unsafe { objc.msgRetU(s[0].sys.win, objc.sel("isMiniaturized")) & 255 != 0 }
fn isFullScreen(*State s) : bool unsafe { (objc.msgRetU(s[0].sys.win, objc.sel("styleMask")) & 16384) != 0 }    // NSWindowStyleMaskFullScreen

// macState reports the window's state as AppKit has it.
fn macState(*State s) unsafe {
    if isMiniaturized(s) {
        pushState(s, WindowState.Minimized);
    } else if isFullScreen(s) {
        pushState(s, WindowState.Fullscreen);
    } else if isZoomed(s) {
        pushState(s, WindowState.Maximized);
    } else {
        pushState(s, WindowState.Normal);
    }
}

export c fn bicWindowStateChanged(*u8 obj, *u8 cmd, *u8 note) unsafe {
    let s = stateOf(obj);
    if !mem.isNull(mem.cast<u8>(s)) { macState(s); }
}

// the delegate's state methods (window_darwin.bi adds them to its class)
fn macStateMethods(ref List<(str, *u8, str)> ms) {
    for n in ["windowDidMiniaturize:", "windowDidDeminiaturize:", "windowDidEnterFullScreen:", "windowDidExitFullScreen:"] {
        ref ms.push((n, core.fnAddr(bicWindowStateChanged), "v@:@"));
    }
}

fn sysMinimize(*State s) unsafe { objc.msg1(s[0].sys.win, objc.sel("miniaturize:"), mem.null<u8>()); }

fn sysMaximize(*State s) unsafe {
    if isMiniaturized(s) { objc.msg1(s[0].sys.win, objc.sel("deminiaturize:"), mem.null<u8>()); }
    if !isZoomed(s) && !isFullScreen(s) { objc.msg1(s[0].sys.win, objc.sel("zoom:"), mem.null<u8>()); }
}

fn sysRestore(*State s) unsafe {
    if isMiniaturized(s) {
        objc.msg1(s[0].sys.win, objc.sel("deminiaturize:"), mem.null<u8>());
    } else if isZoomed(s) && !isFullScreen(s) {
        objc.msg1(s[0].sys.win, objc.sel("zoom:"), mem.null<u8>());
    }
}

// macDisplay is the CGDirectDisplayID of an NSScreen.
fn macDisplay(*u8 screen) : u32 unsafe {
    let desc = objc.call(screen, "deviceDescription");
    let n = objc.msg1(desc, objc.sel("objectForKey:"), objc.nsString("NSScreenNumber"));
    if mem.isNull(n) { return 0; }
    u32.wrap(int(objc.msgRetU(n, objc.sel("unsignedIntValue"))))
}

fn macModeOf(*u8 mode) : VideoMode unsafe {
    let w = cgFn<extern c fn(*u8) : u64>("CGDisplayModeGetPixelWidth")(mode);
    let h = cgFn<extern c fn(*u8) : u64>("CGDisplayModeGetPixelHeight")(mode);
    let r = cgFn<extern c fn(*u8) : f64>("CGDisplayModeGetRefreshRate")(mode);
    VideoMode { width: int(w), height: int(h), refresh: f32(r) }
}

// macModes lists a display's modes, with the CGDisplayModeRefs (retained
// by the array, which the caller releases).
fn macModes(u32 display) : (List<(VideoMode, *u8)>, *u8) unsafe {
    var out = List<(VideoMode, *u8)>();
    if cg() == null { return (out, mem.null<u8>()); }
    let arr = cgFn<extern c fn(u32, *u8) : *u8>("CGDisplayCopyAllDisplayModes")(display, mem.null<u8>());
    if mem.isNull(arr) { return (out, arr); }
    let n = cfFn<extern c fn(*u8) : i64>("CFArrayGetCount")(arr);
    for i in 0..int(n) {
        let m = cfFn<extern c fn(*u8, i64) : *u8>("CFArrayGetValueAtIndex")(arr, i64(i));
        ref out.push((macModeOf(m), m));
    }
    (out, arr)
}

fn primaryHeight() : f64 unsafe {
    let screens = objc.call(objc.cls("NSScreen"), "screens");
    if objc.msgRetU(screens, objc.sel("count")) == 0 { return 0.0; }
    rectOf(objc.msgU(screens, objc.sel("objectAtIndex:"), 0), "frame").h
}

fn macMonitorOf(*u8 screen, bool primary, f64 h0) : Monitor unsafe {
    let f = rectOf(screen, "frame");
    let v = rectOf(screen, "visibleFrame");
    let display = macDisplay(screen);
    var cur = VideoMode { width: int(f.w), height: int(f.h), refresh: 0.0 };
    var modes = List<VideoMode>();
    if cg() != null {
        let m = cgFn<extern c fn(u32) : *u8>("CGDisplayCopyDisplayMode")(display);
        if !mem.isNull(m) {
            cur = macModeOf(m);
            cgFn<extern c fn(*u8)>("CGDisplayModeRelease")(m);
        }
        let (all, arr) = macModes(display);
        for p in all { ref modes.push(p.0); }
        if !mem.isNull(arr) { cfFn<extern c fn(*u8)>("CFRelease")(arr); }
    }
    if modes.len() == 0 { ref modes.push(cur); }
    var name = "";
    let responds = objc.send<extern c fn(*u8, *u8, *u8) : i8>();
    if responds(screen, objc.sel("respondsToSelector:"), objc.sel("localizedName")) != 0 { name = objc.toStr(objc.call(screen, "localizedName")); }
    Monitor {
        name: name,
        x: int(f.x), y: int(h0 - (f.y + f.h)), width: int(f.w), height: int(f.h),
        workX: int(v.x), workY: int(h0 - (v.y + v.h)), workWidth: int(v.w), workHeight: int(v.h),
        scale: f32(objc.msgRetF(screen, objc.sel("backingScaleFactor"))),
        primary: primary, mode: cur, modes: sortModes(modes),
    }
}

fn sysMonitors(*State s) : List<Monitor> unsafe {
    let pool = objc.poolPush();
    let screens = objc.call(objc.cls("NSScreen"), "screens");
    let n = int(objc.msgRetU(screens, objc.sel("count")));
    let h0 = primaryHeight();
    var ms = List<Monitor>();
    for i in 0..n { ref ms.push(macMonitorOf(objc.msgU(screens, objc.sel("objectAtIndex:"), u64(i)), i == 0, h0)); }
    objc.poolPop(pool);
    ms
}

fn sysMonitor(*State s) : Monitor? unsafe {
    let pool = objc.poolPush();
    let screen = objc.call(s[0].sys.win, "screen");
    var Monitor? m = null;
    if !mem.isNull(screen) {
        let screens = objc.call(objc.cls("NSScreen"), "screens");
        let first = objc.msgU(screens, objc.sel("objectAtIndex:"), 0);
        m = macMonitorOf(screen, screen == first, primaryHeight());
    }
    objc.poolPop(pool);
    m
}

// macSetMode switches the window's screen to a mode it has.
fn macSetMode(*State s, VideoMode want) : bool unsafe {
    if cg() == null { return false; }
    let screen = objc.call(s[0].sys.win, "screen");
    if mem.isNull(screen) { return false; }
    let display = macDisplay(screen);
    let (all, arr) = macModes(display);
    var ok = false;
    for p in all {
        let m = p.0;
        if !ok && m.width == want.width && m.height == want.height && (want.refresh <= 0.0 || (m.refresh - want.refresh).abs() < 0.5) {
            ok = cgFn<extern c fn(u32, *u8, *u8) : i32>("CGDisplaySetDisplayMode")(display, p.1, mem.null<u8>()) == 0;
        }
    }
    if !mem.isNull(arr) { cfFn<extern c fn(*u8)>("CFRelease")(arr); }
    if ok { s[0].sys.modeChanged = true; }
    ok
}

fn macModeBack(*State s) unsafe {
    if !s[0].sys.modeChanged { return; }
    s[0].sys.modeChanged = false;
    cgFn<extern c fn()>("CGRestorePermanentDisplayConfiguration")();
}

fn sysSetFullscreen(*State s, Fullscreen f) : bool unsafe {
    var on = true;
    match f {
        Off => {
            on = false;
            macModeBack(s);
        },
        Borderless => macModeBack(s),
        Exclusive(m) => {
            macModeBack(s);
            if !macSetMode(s, m) { return false; }
        },
    }
    if on != isFullScreen(s) { objc.msg1(s[0].sys.win, objc.sel("toggleFullScreen:"), mem.null<u8>()); }
    true
}

// the content area in Cocoa's screen coordinates (points, from the
// primary screen's bottom-left corner)
fn contentScreenRect(*State s) : NSRect unsafe {
    let f = rectOf(s[0].sys.win, "frame");
    objc.sendStret<extern c fn(*u8, *u8, NSRect) : NSRect>()(s[0].sys.win, objc.sel("contentRectForFrameRect:"), f)
}

fn sysPosition(*State s) : (int, int)? unsafe {
    let c = contentScreenRect(s);
    (int(c.x), int(primaryHeight() - (c.y + c.h)))
}

fn sysSetPosition(*State s, int x, int y) : bool unsafe {
    if isFullScreen(s) { return false; }
    let f = rectOf(s[0].sys.win, "frame");
    let c = contentScreenRect(s);
    let cy = primaryHeight() - f64(y) - c.h;
    let origin = NSPoint { x: f64(x) + (f.x - c.x), y: cy + (f.y - c.y) };
    objc.send<extern c fn(*u8, *u8, NSPoint)>()(s[0].sys.win, objc.sel("setFrameOrigin:"), origin);
    true
}

fn sysDesktopSize(*State s) : (int, int) unsafe {
    let c = contentScreenRect(s);
    (int(c.w), int(c.h))
}

fn sysSetSize(*State s, int w, int h) unsafe {
    if isFullScreen(s) || isZoomed(s) { return; }
    let k = scale(s);
    let size = NSSize { w: f64(w) / k, h: f64(h) / k };
    objc.send<extern c fn(*u8, *u8, NSSize)>()(s[0].sys.win, objc.sel("setContentSize:"), size);
}
