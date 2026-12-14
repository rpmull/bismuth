// window on macOS: an NSWindow through the Objective-C runtime (std objc),
// with a delegate class made at run time whose methods are `export c fn`s.
// The requested size is in points; sizes reported are framebuffer pixels
// (points times the backing scale). Events are read with
// nextEventMatchingMask on the main thread, which is where main runs.

import std.interop.objc;

struct NSPoint { f64 x; f64 y; }
struct NSSize { f64 w; f64 h; }
struct NSRect { f64 x; f64 y; f64 w; f64 h; }

struct Sys {
    *u8 app;
    *u8 win;
    *u8 content;
    *u8 delegate;
    *u8 runLoopMode;
    bool cursorHidden;   // cursor_darwin.bi
    u64 markedLen;       // the input method's marked text, in UTF-16 units: text_darwin.bi
    str marked;
    bool modeChanged;    // exclusive fullscreen changed the screen's mode: display_darwin.bi
    bool pointerHeld;    // the pointer is locked now: pointer_darwin.bi
}

fn sysZero() : Sys unsafe {
    let n = mem.null<u8>();
    Sys { app: n, win: n, content: n, delegate: n, runLoopMode: n, cursorHidden: false, markedLen: 0, marked: "", modeChanged: false, pointerHeld: false }
}

// the associated-object key: any stable address
fn stateKey() : *u8 unsafe { mem.cast<u8>(core.static<[1]int>("window.statekey")) }

fn stateOf(*u8 delegate) : *State unsafe { mem.cast<State>(objc.tag(delegate, stateKey())) }

export c fn bicWindowShouldClose(*u8 obj, *u8 cmd, *u8 sender) : i8 unsafe {
    let s = stateOf(obj);
    if !mem.isNull(mem.cast<u8>(s)) { push(s, Event.Close); }
    0
}

export c fn bicWindowDidResize(*u8 obj, *u8 cmd, *u8 note) unsafe {
    let s = stateOf(obj);
    if !mem.isNull(mem.cast<u8>(s)) {
        updateSize(s);
        macState(s);     // zoomed or not
    }
}

export c fn bicWindowDidBecomeKey(*u8 obj, *u8 cmd, *u8 note) unsafe {
    let s = stateOf(obj);
    if !mem.isNull(mem.cast<u8>(s)) {
        pushFocus(s, true);
        macPointerApply(s);
    }
}

export c fn bicWindowDidResignKey(*u8 obj, *u8 cmd, *u8 note) unsafe {
    let s = stateOf(obj);
    if !mem.isNull(mem.cast<u8>(s)) {
        pushFocus(s, false);
        macPointerApply(s);
    }
}

// the window moved to a screen with another backing scale
export c fn bicWindowDidChangeBacking(*u8 obj, *u8 cmd, *u8 note) unsafe {
    let s = stateOf(obj);
    if mem.isNull(mem.cast<u8>(s)) { return; }
    pushScale(s, f32(scale(s)));
    updateSize(s);
}

fn contentRect(*State s) : NSRect unsafe {
    let f = objc.sendStret<extern c fn(*u8, *u8) : NSRect>();
    f(s[0].sys.content, objc.sel("frame"))
}

fn scale(*State s) : f64 unsafe { objc.msgRetF(s[0].sys.win, objc.sel("backingScaleFactor")) }

fn updateSize(*State s) unsafe {
    let r = contentRect(s);
    let k = scale(s);
    pushResize(s, int((r.w * k).round()), int((r.h * k).round()));
}

fn sysOpen(*State s, Options o) : void ! WindowError unsafe {
    if !objc.load() { return WindowError.NoDisplay("no Objective-C runtime"); }
    s[0].focused = false;      // until windowDidBecomeKey
    if objc.framework("AppKit") == null { return WindowError.NoDisplay("AppKit is not there"); }
    let sel = (str n) => objc.sel(n);
    let app = objc.call(objc.cls("NSApplication"), "sharedApplication");
    // NSApplicationActivationPolicyRegular: a Dock icon and a menu bar
    objc.msgU(app, sel("setActivationPolicy:"), 0);
    objc.call(app, "finishLaunching");

    var ms = List<(str, *u8, str)>();
    ref ms.push(("windowShouldClose:", core.fnAddr(bicWindowShouldClose), "c@:@"));
    ref ms.push(("windowDidResize:", core.fnAddr(bicWindowDidResize), "v@:@"));
    ref ms.push(("windowDidBecomeKey:", core.fnAddr(bicWindowDidBecomeKey), "v@:@"));
    ref ms.push(("windowDidResignKey:", core.fnAddr(bicWindowDidResignKey), "v@:@"));
    ref ms.push(("windowDidChangeBackingProperties:", core.fnAddr(bicWindowDidChangeBacking), "v@:@"));
    macStateMethods(ref ms);
    let dcls = objc.subclass("BismuthWindowDelegate", "NSObject", ms);
    let delegate = objc.call(objc.call(dcls, "alloc"), "init");
    objc.setTag(delegate, stateKey(), mem.cast<u8>(s));

    // titled | closable | miniaturizable (| resizable)
    let mask = o.resizable ? 15 : 7;
    let rect = NSRect { x: 0.0, y: 0.0, w: f64(o.width), h: f64(o.height) };
    let initWin = objc.send<extern c fn(*u8, *u8, NSRect, u64, u64, i8) : *u8>();
    let win = initWin(objc.call(objc.cls("NSWindow"), "alloc"), sel("initWithContentRect:styleMask:backing:defer:"),
        rect, u64(mask), 2, 0);      // NSBackingStoreBuffered
    if mem.isNull(win) { return WindowError.Failed("NSWindow initWithContentRect failed"); }
    objc.msgB(win, sel("setReleasedWhenClosed:"), false);
    objc.msg1(win, sel("setDelegate:"), delegate);
    objc.msgB(win, sel("setAcceptsMouseMovedEvents:"), true);
    objc.msgU(win, sel("setCollectionBehavior:"), 128);     // NSWindowCollectionBehaviorFullScreenPrimary
    s[0].sys.app = app;
    s[0].sys.win = win;
    // the content view takes typed text (text_darwin.bi)
    let tv = textView(s, rect);
    objc.msg1(win, sel("setContentView:"), tv);
    objc.msg1(win, sel("makeFirstResponder:"), tv);
    objc.call(tv, "release");
    s[0].sys.content = objc.call(win, "contentView");
    s[0].sys.delegate = delegate;
    let fm = objc.framework("Foundation");
    if fm != null {
        let mode = fm.sym("NSDefaultRunLoopMode");
        if !mem.isNull(mode) { s[0].sys.runLoopMode = mem.cast<*u8>(mode)[0]; }
    }
    sysSetTitle(s, o.title);
    objc.call(win, "center");
    if o.x != null || o.y != null {
        let (cx, cy) = sysPosition(s) ?? (0, 0);
        sysSetPosition(s, o.x ?? cx, o.y ?? cy);
    }
    objc.msg1(win, sel("makeKeyAndOrderFront:"), mem.null<u8>());
    objc.msgB(app, sel("activateIgnoringOtherApps:"), true);
    let r = contentRect(s);
    let k = scale(s);
    s[0].scale = f32(k);
    s[0].width = int((r.w * k).round());
    s[0].height = int((r.h * k).round());
}

// macKey maps a macOS virtual key code (kVK_*, physical positions) to an
// evdev code.
fn macKey(int k) : int {
    match k {
        0 => 30, 1 => 31, 2 => 32, 3 => 33, 4 => 35, 5 => 34, 6 => 44, 7 => 45, 8 => 46, 9 => 47,
        11 => 48, 12 => 16, 13 => 17, 14 => 18, 15 => 19, 16 => 21, 17 => 20,
        18 => 2, 19 => 3, 20 => 4, 21 => 5, 22 => 7, 23 => 6, 24 => 13, 25 => 10, 26 => 8,
        27 => 12, 28 => 9, 29 => 11, 30 => 27, 31 => 24, 32 => 22, 33 => 26, 34 => 23, 35 => 25,
        36 => 28, 37 => 38, 38 => 36, 39 => 40, 40 => 37, 41 => 39, 42 => 43, 43 => 51, 44 => 53,
        45 => 49, 46 => 50, 47 => 52, 48 => 15, 49 => 57, 50 => 41, 51 => 14, 53 => 1,
        54 => 126, 55 => 125, 56 => 42, 57 => 58, 58 => 56, 59 => 29, 60 => 54, 61 => 100, 62 => 97,
        65 => 83, 67 => 55, 69 => 78, 71 => 69, 75 => 98, 76 => 96, 78 => 74,
        82 => 82, 83 => 79, 84 => 80, 85 => 81, 86 => 75, 87 => 76, 88 => 77, 89 => 71, 91 => 72, 92 => 73,
        96 => 63, 97 => 64, 98 => 65, 99 => 61, 100 => 66, 101 => 67, 103 => 87, 109 => 68, 111 => 88,
        114 => 110, 115 => 102, 116 => 104, 117 => 111, 118 => 62, 119 => 107, 120 => 60, 121 => 109,
        122 => 59, 123 => 105, 124 => 106, 125 => 108, 126 => 103,
        _ => 0,
    }
}

fn keyIsDown(*State s, int code) : bool unsafe {
    let slot = code >= 0 && code < 256 ? code : 0;
    (s[0].keysDown[slot / 64] & (u64(1) << u64(slot % 64))) != 0
}

fn sysPump(*State s) unsafe {
    let pool = objc.poolPush();
    let app = s[0].sys.app;
    let next = objc.send<extern c fn(*u8, *u8, u64, *u8, *u8, i8) : *u8>();
    let distantPast = objc.call(objc.cls("NSDate"), "distantPast");
    let nextSel = objc.sel("nextEventMatchingMask:untilDate:inMode:dequeue:");
    while true {
        let e = next(app, nextSel, 18446744073709551615, distantPast, s[0].sys.runLoopMode, 1);
        if mem.isNull(e) { break; }
        let kind = int(objc.msgRetU(e, objc.sel("type")));
        var forward = true;
        match kind {
            10 => { macKeyDown(s, e, macKey(int(objc.msgRetU(e, objc.sel("keyCode"))) & 65535)); forward = false; },
            11 => { pushKey(s, macKey(int(objc.msgRetU(e, objc.sel("keyCode"))) & 65535), false); forward = false; },
            12 => {
                // modifiers: flagsChanged toggles the key it names
                let code = macKey(int(objc.msgRetU(e, objc.sel("keyCode"))) & 65535);
                pushKey(s, code, !keyIsDown(s, code));
            },
            1 => push(s, Event.MouseDown(MouseButton.Left)),
            2 => push(s, Event.MouseUp(MouseButton.Left)),
            3 => push(s, Event.MouseDown(MouseButton.Right)),
            4 => push(s, Event.MouseUp(MouseButton.Right)),
            25 => push(s, Event.MouseDown(objc.msgRetU(e, objc.sel("buttonNumber")) == 2 ? MouseButton.Middle : MouseButton.Other)),
            26 => push(s, Event.MouseUp(objc.msgRetU(e, objc.sel("buttonNumber")) == 2 ? MouseButton.Middle : MouseButton.Other)),
            22 => {
                var dx = objc.msgRetF(e, objc.sel("scrollingDeltaX"));
                var dy = objc.msgRetF(e, objc.sel("scrollingDeltaY"));
                if objc.msgRetU(e, objc.sel("hasPreciseScrollingDeltas")) & 255 != 0 {
                    dx = dx / 10.0;
                    dy = dy / 10.0;
                }
                push(s, Event.Scroll(f32(dx), f32(dy)));
            },
            _ => {},
        }
        if kind == 5 || kind == 6 || kind == 7 || kind == 27 {
            if objc.msg0(e, objc.sel("window")) == s[0].sys.win && !macDelta(s, e) {
                let loc = objc.send<extern c fn(*u8, *u8) : NSPoint>()(e, objc.sel("locationInWindow"));
                let r = contentRect(s);
                let k = scale(s);
                pushMove(s, f32(loc.x * k), f32((r.h - loc.y) * k));
                macCursorMoved(s);
            }
        }
        if forward { objc.msg1(app, objc.sel("sendEvent:"), e); }
    }
    objc.call(app, "updateWindows");
    objc.poolPop(pool);
}

// sysWait: nextEventMatchingMask until [NSDate dateWithTimeIntervalSinceNow:]
// without dequeuing it, so the next pump reads it as usual
fn sysWait(*State s, int ms) unsafe {
    let pool = objc.poolPush();
    let next = objc.send<extern c fn(*u8, *u8, u64, *u8, *u8, i8) : *u8>();
    let since = objc.send<extern c fn(*u8, *u8, f64) : *u8>();
    let until = since(objc.cls("NSDate"), objc.sel("dateWithTimeIntervalSinceNow:"), f64(ms) / 1000.0);
    next(s[0].sys.app, objc.sel("nextEventMatchingMask:untilDate:inMode:dequeue:"), 18446744073709551615, until,
        s[0].sys.runLoopMode, 0);
    objc.poolPop(pool);
}

// sysSetBorderColor: a macOS window's frame has no border colour to set.
fn sysSetBorderColor(*State s, BorderColor c) : bool { false }

fn sysSetTitle(*State s, str title) unsafe {
    let pool = objc.poolPush();
    objc.msg1(s[0].sys.win, objc.sel("setTitle:"), objc.nsString(title));
    objc.poolPop(pool);
}

// sysTitleBarHit: macOS keeps its own title bar (Options.clientTitleBar is
// not taken: w.hasClientTitleBar() is false), so every point is the
// program's
fn sysTitleBarHit(*State s, int x, int y) : TitleBarHit { TitleBarHit.Client }

fn sysNative(*State s) : Native unsafe {
    Native { kind: NATIVE_COCOA, display: s[0].sys.win, window: s[0].sys.content }
}

fn sysClose(*State s) unsafe {
    macModeBack(s);
    if s[0].sys.pointerHeld { cgAssociate(true); }
    if s[0].sys.cursorHidden { objc.call(objc.cls("NSCursor"), "unhide"); }
    let w = s[0].sys.win;
    objc.msg1(w, objc.sel("setDelegate:"), mem.null<u8>());
    objc.setTag(s[0].sys.delegate, stateKey(), mem.null<u8>());
    objc.setTag(s[0].sys.content, stateKey(), mem.null<u8>());
    objc.call(w, "close");
    objc.call(w, "release");
    objc.call(s[0].sys.delegate, "release");
}

// present: the window has no surface of its own here (NATIVE_OSMX's)
fn sysPresent(*State s) {}
