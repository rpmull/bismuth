// window: native windows and their input events, on Linux (Wayland through
// xdg-shell, or X11 through xcb; both loaded at run time), Windows (Win32)
// and macOS (Cocoa through the Objective-C runtime).
//
//     let w = window.open({ title: "game", width: 1280, height: 720 })?;
//     defer w.close();
//     var running = true;
//     while running {
//         for e in w {                  // pumps the OS queue, never blocks
//             match e {
//                 Close => { running = false; },
//                 KeyDown(k, repeat) => if k == Key.Escape { running = false; },
//                 _ => {},
//             }
//         }
//         // draw a frame (see gfx)
//     }
//
// The OS halves are window_linux.bi (which picks wayland_linux.bi or
// x11_linux.bi), window_windows.bi, window_darwin.bi and, on the web
// (--target web), window_web.bi: the page's canvas. Sizes are in
// framebuffer pixels; mouse positions in pixels from the top-left corner of
// the drawable area. Keys are physical positions (Key.A is the key left of
// S on any layout), as games want them, with the scancode beside them (the
// evdev code, the same on every OS). w.scale() is the content scale (DPI /
// 96), a Scale event when it changes; w.state(), minimize(), maximize(),
// restore() and setFullscreen() (display_*.bi) the window's state, a State
// event when it changes; w.monitors() the displays and their video modes;
// w.setPointerLock(true) mouse look (MouseDelta events: pointer_*.bi).
// Typed text is separate: after
// w.textInput(true), Text events carry what the keyboard layout and input
// method produce, and Preedit events the text an input method (IME) is
// still composing, to show at the caret, whose place
// w.setTextInputRect(x, y, w, h) tells the input method for its candidate
// list. w.setCursor(window.Cursor.IBeam)
// changes the pointer's shape over the window. The clipboard holds text:
// w.setClipboard(text), w.clipboard().
//
// A client-drawn title bar (Options.clientTitleBar): the program draws the
// title bar, its caption and its window buttons in the top of the
// drawable area, as editors and browsers do, and tells the window every
// frame where they are with w.setTitleBar; the window answers the OS's
// hit test from it (titlebar_*.bi), so the caption drags the window (with
// snapping), a double click on it maximizes or restores, the edges resize,
// and on Windows the maximize button is the one Snap Layouts opens from.
// w.hasClientTitleBar() says whether the OS took it (Windows, X11 and
// Wayland; macOS keeps its own title bar, and the program draws no window
// buttons there).

enum WindowError {
    NoDisplay(str why),
    Failed(str why),
}

struct Options {
    str  title = "bismuth";
    int  width = 1280;
    int  height = 720;
    bool resizable = true;
    // where the drawable area's top-left corner goes on the desktop (see
    // w.setPosition); null: where the OS puts it
    int? x = null;
    int? y = null;
    bool center = false;             // centered on its monitor's work area (x and y win)
    Fullscreen fullscreen = .Off;    // opens fullscreen (w.setFullscreen)
    // opens maximized; on Windows its restored size (where the maximize
    // button goes back to) is fitted to the monitor's work area and put at
    // its top-left corner, unless x, y or center say where
    bool maximized = false;
    // the program draws the title bar itself (see w.setTitleBar): no
    // system caption on Windows (the resize border and the shadow stay),
    // no window manager decorations on X11 (_MOTIF_WM_HINTS) and none
    // asked of the compositor on Wayland; ignored on macOS
    bool clientTitleBar = false;
}

// HitRect is a rectangle of the drawable area, in pixels like mouse
// positions; an empty one (width or height 0) holds nothing.
struct HitRect {
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;

    fn contains(view self, int px, int py) : bool {
        self.width > 0 && self.height > 0 && px >= self.x && py >= self.y && px < self.x + self.width && py < self.y + self.height
    }
}

// TitleBar is where a client-drawn title bar's parts are this frame
// (w.setTitleBar).
struct TitleBar {
    // the bar: a press there drags the window, a double click maximizes or
    // restores it, a right click opens the window menu (Windows, Wayland)
    HitRect caption = HitRect {};
    // the program's window buttons (empty: none). The program draws them
    // and acts on their clicks (w.minimize(), w.maximize() or w.restore(),
    // w.requestClose()); on Windows the hit test names them to the OS
    // (HTMINBUTTON, HTMAXBUTTON, HTCLOSE), which shows Snap Layouts over
    // the maximize button, and their mouse messages still come to the
    // program as MouseMove, MouseDown and MouseUp
    HitRect minimize = HitRect {};
    HitRect maximize = HitRect {};
    HitRect close = HitRect {};
    // parts of the caption that are the program's controls (menus, tabs,
    // anything over the bar): clicks there reach the program
    List<HitRect> exclude = List<HitRect>();
}

// TitleBarHit is what a point of a window with a client-drawn title bar
// is to the OS (w.titleBarHit, hitTitleBar).
enum TitleBarHit {
    Client,         // the program's: its own events
    Caption,        // drags the window
    Minimize,
    Maximize,
    Close,
    Top, Bottom, Left, Right, TopLeft, TopRight, BottomLeft, BottomRight,    // resize edges
}

// BorderColor is the colour of the thin border Windows 11 draws around a
// window (w.setBorderColor).
enum BorderColor {
    Default,                    // the system's: grey, or the accent colour where the user asks for it
    None,                       // no border
    Rgb(u8 r, u8 g, u8 b),
}

// WindowState is what the window manager shows the window as (w.state(),
// Event.State).
enum WindowState { Normal, Minimized, Maximized, Fullscreen }

// VideoMode is a monitor's resolution in pixels and refresh rate in hertz
// (0 when the OS doesn't say).
struct VideoMode {
    int width;
    int height;
    f32 refresh;
}

// Fullscreen is w.setFullscreen's choice: Borderless covers the monitor
// the window is on at its current mode (what games call windowed
// fullscreen); Exclusive switches that monitor to mode first (one of
// monitor.modes), and back when the window leaves fullscreen or closes.
enum Fullscreen {
    Off,
    Borderless,
    Exclusive(VideoMode mode),
}

// Monitor is a display (w.monitors(), w.monitor()). Its rectangle and work
// area (the part panels and docks leave free) are in desktop coordinates:
// pixels on X11 and Windows, points on macOS, the compositor's logical
// space on Wayland (which tells no client where its windows are).
struct Monitor {
    str name;
    int x;
    int y;
    int width;
    int height;
    int workX;
    int workY;
    int workWidth;
    int workHeight;
    f32 scale;                  // its content scale (see w.scale)
    bool primary;
    VideoMode mode;             // the current one
    List<VideoMode> modes;      // all it offers, largest first
}

enum MouseButton { Left, Right, Middle, Other }

// Cursor is the mouse pointer's shape over a window (w.setCursor), from the
// system's cursor theme.
enum Cursor {
    Arrow,          // the default
    IBeam,          // over text
    Hand,           // over a link
    Crosshair,
    ResizeEW,       // left-right
    ResizeNS,       // up-down
    ResizeNWSE,     // top-left to bottom-right
    ResizeNESW,     // top-right to bottom-left
    ResizeAll,      // move
    NotAllowed,
    Wait,
    Hidden,         // no pointer shown over the window
}

enum Key {
    Unknown,
    A, B, C, D, E, F, G, H, I, J, K, L, M, N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
    Num0, Num1, Num2, Num3, Num4, Num5, Num6, Num7, Num8, Num9,
    Escape, Enter, Tab, Backspace, Space, Minus, Equal, LeftBracket, RightBracket,
    Backslash, Semicolon, Apostrophe, Grave, Comma, Period, Slash, CapsLock,
    F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
    PrintScreen, ScrollLock, Pause, Insert, Delete, Home, End, PageUp, PageDown,
    Left, Right, Up, Down,
    LeftShift, RightShift, LeftControl, RightControl, LeftAlt, RightAlt, LeftSuper, RightSuper, Menu,
    Kp0, Kp1, Kp2, Kp3, Kp4, Kp5, Kp6, Kp7, Kp8, Kp9,
    KpDecimal, KpDivide, KpMultiply, KpSubtract, KpAdd, KpEnter, NumLock,
}

enum Event {
    Close,                              // the user asked to close the window
    Resize(int width, int height),      // new framebuffer size in pixels
    // scancode: the key's physical code, the same number on every OS: the
    // Linux evdev code (linux/input-event-codes.h), which is the PC set-1
    // scancode for the main block (0x29 is the key left of 1, Key.Grave),
    // also for keys Key has no name for (Unknown); 0 when the OS gave none
    KeyDown(Key key, bool repeat, int scancode),
    KeyUp(Key key, int scancode),
    MouseMove(f32 x, f32 y),
    // the mouse moved by (dx, dy) pixels while the pointer is locked
    // (w.setPointerLock), with no pointer position: for mouse look
    MouseDelta(f32 dx, f32 dy),
    MouseDown(MouseButton button),
    MouseUp(MouseButton button),
    Scroll(f32 dx, f32 dy),             // wheel notches (or trackpad lines)
    Focus(bool focused),
    Text(str text),                     // typed UTF-8 text, after w.textInput(true)
    // the text an input method is composing (not typed yet: a Text event
    // commits it), with the caret's byte offset in it; "" when composing
    // ends or is cancelled
    Preedit(str text, int caret),
    // assistive technology asks node (an AccessTree's) to do action;
    // value is the text for SetValue (see access.bi)
    Access(u64 node, AccessAction action, str value),
    // the content scale changed (the window moved to a monitor with another
    // DPI, or the user changed it): see w.scale()
    Scale(f32 scale),
    // the window was minimized, maximized, made fullscreen or restored
    // (w.state())
    State(WindowState state),
}

// Native names the OS objects a renderer draws into. kind is NATIVE_XCB
// (display: xcb_connection_t*, window: the xcb window id), NATIVE_WAYLAND
// (display: the wl_display*, window: the wl_surface*), NATIVE_WIN32
// (display: the HINSTANCE, window: the HWND) or NATIVE_COCOA (display: the
// NSWindow, window: its content NSView) or NATIVE_WEB (the page's canvas,
// which the runtime holds: both null) or NATIVE_OSMX (below). On Wayland, asking for it hands
// the surface to the caller: the window stops attaching its own
// (shared-memory) buffers, and the renderer's presents show it.
struct Native {
    int kind;
    *u8 display;
    *u8 window;
}

const NATIVE_XCB = 1;
const NATIVE_WIN32 = 2;
const NATIVE_COCOA = 3;
const NATIVE_WAYLAND = 4;
const NATIVE_WEB = 5;      // the page's canvas (--target web): display and window are null
// the window's shared-memory surface on OSMX (--target osmx): display is
// its pixels, width x height 32-bit words with a row stride of width * 4,
// in the screen's byte order (std.os.osmx's screen().bgr); window is null.
// A Resize event gives the window a new surface: read native() again after
// one. w.present() shows what was drawn.
const NATIVE_OSMX = 6;

// State is the heap half of a Window: the OS callbacks (WndProc, Cocoa
// delegates) find it by address, so it never moves.
struct State {
    List<Event> queue;
    int head;
    int width;
    int height;
    bool closed;
    bool textInput;    // Text events wanted (w.textInput)
    Cursor cursor;     // w.setCursor's
    [4]int textRect;   // w.setTextInputRect's: x, y, width, height
    bool composing;    // a Preedit with text was the last one sent
    [4]u64 keysDown;   // a bit per evdev code below 256: which keys are down
    f32 scale;         // the content scale (w.scale)
    bool focused;      // the last Focus event's
    WindowState state; // the last State event's
    bool pointerLock;  // w.setPointerLock's
    Fullscreen fullscreen; // w.setFullscreen's
    AccessState access; // w.setAccessTree's tree and the OS adapter: access.bi
    bool clientBar;    // Options.clientTitleBar, where the OS took it
    TitleBar titleBar; // w.setTitleBar's
    Sys sys;
}

// A Window is a handle; copies name the same window. close() it once.
struct Window {
    priv *State p;
}

fn open(Options o = Options {}) : Window ! WindowError unsafe {
    let p = mem.alloc<State>(1);
    mem.write(p, 0, State {
        queue: List<Event>(),
        head: 0,
        width: o.width,
        height: o.height,
        closed: false,
        textInput: false,
        cursor: Cursor.Arrow,
        textRect: [0, 0, 0, 0],
        composing: false,
        keysDown: [0, 0, 0, 0],
        scale: 1.0,
        focused: true,
        state: WindowState.Normal,
        pointerLock: false,
        fullscreen: Fullscreen.Off,
        access: accessZero(),
        clientBar: false,
        titleBar: TitleBar {},
        sys: sysZero(),
    });
    match sysOpen(p, o) {
        Ok => {
            let w = Window { p: p };
            // Windows opens maximized itself (SW_SHOWMAXIMIZED); the others ask
            if o.maximized && p[0].state != WindowState.Maximized { sysMaximize(p); }
            match o.fullscreen {
                Off => {},
                _ => { w.setFullscreen(o.fullscreen); },
            }
            w
        },
        Err(e) => {
            mem.drop(p, 0);
            mem.free(p);
            return e;
        },
    }
}

impl Window {
    // next returns the next pending event, reading the OS queue when the
    // window's own is empty; null when there is nothing more right now.
    fn next(ref self) : Event? unsafe {
        let s = self.p;
        if s[0].head >= s[0].queue.len() {
            ref s[0].queue.clear();
            s[0].head = 0;
            if !s[0].closed {
                sysPump(s);
                accessPump(s);
            }
            if s[0].queue.len() == 0 { return null; }
        }
        let e = s[0].queue[s[0].head];
        s[0].head += 1;
        e
    }

    // waitEvents rests until the OS has an event for the window or timeout
    // passes, without spinning: an idle program's loop sleeps while
    // staying immediately responsive to input. The event is then read by
    // the next `for e in w`. It returns at once when events are already
    // waiting.
    fn waitEvents(view self, Duration timeout) unsafe {
        let s = self.p;
        if s[0].closed || s[0].head < s[0].queue.len() || timeout.nanos <= 0 { return; }
        sysWait(s, max(1, (timeout.nanos + 999999) / 1000000));
    }

    fn width(view self) : int unsafe { self.p[0].width }
    fn height(view self) : int unsafe { self.p[0].height }

    // scale is the window's content scale: framebuffer pixels per
    // 1/96-inch logical pixel, by which a game sizes its text and UI (1.0
    // on a 96-DPI monitor, 2.0 on a Retina or 200% one). From Xft.dpi on X11
    // (one for the whole desktop), the monitor's DPI on Windows (the window
    // is per-monitor DPI aware), the backing scale factor on macOS, and the
    // compositor's preferred buffer scale on Wayland (the buffer scale the
    // window then draws at, so sizes stay framebuffer pixels: options'
    // width and height are logical there, as points are on macOS). A Scale
    // event reports each change.
    fn scale(view self) : f32 unsafe { self.p[0].scale }

    // isFocused is whether the window has the keyboard focus (the last
    // Focus event's).
    fn isFocused(view self) : bool unsafe { self.p[0].focused }

    // state is whether the window is shown normally, minimized, maximized
    // or fullscreen, as the window manager last said (a State event
    // reports each change). Wayland tells no client it is minimized: a
    // compositor may say it is suspended (xdg-shell 6), which counts.
    fn state(view self) : WindowState unsafe { self.p[0].state }

    // minimize, maximize and restore ask the window manager; the State
    // event says when it has. restore undoes a minimize, else a maximize
    // (not fullscreen: setFullscreen(.Off)). Wayland has no request to
    // restore a minimized window. On X11 with no window manager running
    // the window does it itself (unmaps, covers its monitor's work area).
    fn minimize(view self) unsafe { sysMinimize(self.p); }
    fn maximize(view self) unsafe { sysMaximize(self.p); }
    fn restore(view self) unsafe { sysRestore(self.p); }

    // setFullscreen makes the window fullscreen on the monitor it is on, or
    // windowed again (Off), back at the position, size and maximized state
    // it had. Exclusive switches the monitor's video mode, to one of its
    // modes (false, and no change, when it has no such mode); Wayland
    // compositors switch no modes, so it is Borderless there, and macOS
    // shows fullscreen windows in their own space (toggleFullScreen:).
    // false when the window manager can't (or the mode change failed).
    fn setFullscreen(view self, Fullscreen f) : bool unsafe {
        if fullscreenSame(self.p[0].fullscreen, f) { return true; }
        let ok = sysSetFullscreen(self.p, f);
        if ok { self.p[0].fullscreen = f; }
        ok
    }

    // fullscreen is setFullscreen's last choice that worked.
    fn fullscreen(view self) : Fullscreen unsafe { self.p[0].fullscreen }

    // monitors lists the displays, the primary one first.
    fn monitors(view self) : List<Monitor> unsafe {
        let ms = sysMonitors(self.p);
        var out = List<Monitor>();
        for m in ms { if m.primary { ref out.push(m); } }
        for m in ms { if !m.primary { ref out.push(m); } }
        out
    }

    // monitor is the display the window is on (the one with most of it),
    // or null when the OS can't tell yet (Wayland, before the window shows).
    fn monitor(view self) : Monitor? unsafe { sysMonitor(self.p) }

    // position is where the drawable area's top-left corner is on the
    // desktop; null on Wayland, where clients can't know.
    fn position(view self) : (int, int)? unsafe { sysPosition(self.p) }

    // setPosition moves the drawable area's top-left corner to (x, y) on
    // the desktop (Monitor coordinates); false on Wayland, where only the
    // compositor places windows.
    fn setPosition(view self, int x, int y) : bool unsafe { sysSetPosition(self.p, x, y) }

    // center puts the window in the middle of its monitor's work area;
    // false where it can't (Wayland).
    fn center(view self) : bool unsafe {
        let m = sysMonitor(self.p);
        if m == null { return false; }
        let (fw, fh) = sysDesktopSize(self.p);
        sysSetPosition(self.p, m.workX + (m.workWidth - fw) / 2, m.workY + (m.workHeight - fh) / 2)
    }

    // setSize resizes the drawable area to width x height framebuffer
    // pixels (a Resize event follows); a fixed-size window stays fixed at
    // the new size. Not while maximized or fullscreen.
    fn setSize(view self, int width, int height) unsafe {
        if width <= 0 || height <= 0 { return; }
        sysSetSize(self.p, width, height);
    }

    // setPointerLock locks the pointer for mouse look, or frees it: while
    // locked it is hidden and held in the window, MouseMove events stop and
    // MouseDelta events report how far the mouse moves (unaccelerated
    // where the OS has it: raw input on Windows, zwp_relative_pointer on
    // Wayland). The lock lets go while the window has no focus and comes
    // back with it. X11: a pointer grab confined to the window, warped
    // back to its middle after each motion; Wayland: zwp_locked_pointer_v1
    // (false when the compositor has no pointer constraints); Windows:
    // raw input (WM_INPUT) and ClipCursor; macOS:
    // CGAssociateMouseAndMouseCursorPosition. false when the OS refused.
    fn setPointerLock(view self, bool on) : bool unsafe {
        if self.p[0].pointerLock == on { return true; }
        if !on {
            self.p[0].pointerLock = false;
            sysPointerLock(self.p, false);
            return true;
        }
        self.p[0].pointerLock = true;
        let ok = sysPointerLock(self.p, true);
        if !ok { self.p[0].pointerLock = false; }
        ok
    }

    fn isPointerLocked(view self) : bool unsafe { self.p[0].pointerLock }

    // warpPointer moves the pointer to (x, y) in the window, in pixels like
    // mouse positions. While the pointer is locked it is where the pointer
    // shows when the lock ends (on Wayland, the locked pointer's cursor
    // position hint); Wayland lets a client warp only then, so it returns
    // false there otherwise.
    fn warpPointer(view self, f32 x, f32 y) : bool unsafe { sysWarpPointer(self.p, x, y) }

    fn setTitle(view self, str title) unsafe { sysSetTitle(self.p, title); }

    // setBorderColor sets the colour of the one-pixel border Windows 11
    // draws around a window (DWMWA_BORDER_COLOR), so it can match a
    // client-drawn title bar and the program's own colours. It returns
    // whether the OS took it: false before Windows 11 (build 22000), and
    // on Linux and macOS, where it does nothing (their window frames have
    // no such border to colour; a client-drawn title bar window has no
    // frame on X11 and Wayland).
    fn setBorderColor(view self, BorderColor c) : bool unsafe { sysSetBorderColor(self.p, c) }

    // hasClientTitleBar is whether the program draws the title bar: it
    // asked (Options.clientTitleBar) and the OS took it. When false the
    // window has the system's title bar and the program draws no window
    // buttons of its own.
    fn hasClientTitleBar(view self) : bool unsafe { self.p[0].clientBar }

    // setTitleBar says where the client-drawn title bar's caption, window
    // buttons and controls are, for the OS's hit test until the next call:
    // call it every frame the bar is laid out (cheap). Without a client
    // title bar it is kept but changes nothing.
    fn setTitleBar(view self, TitleBar bar) unsafe { self.p[0].titleBar = bar; }

    // titleBarHit is what the point (x, y) of the drawable area is to the
    // OS by the last setTitleBar: the caption, a window button, a resize
    // edge, or the program's (Client, always without a client title bar).
    fn titleBarHit(view self, f32 x, f32 y) : TitleBarHit unsafe {
        if !self.p[0].clientBar { return TitleBarHit.Client; }
        sysTitleBarHit(self.p, int(x.floor()), int(y.floor()))
    }

    // requestClose asks the window to close as its close button, Alt+F4 or
    // the taskbar would: a Close event follows, for the program to answer
    // (it may ask to save first). For a client-drawn close button.
    fn requestClose(view self) unsafe {
        if !self.p[0].closed { push(self.p, Event.Close); }
    }

    fn native(view self) : Native unsafe { sysNative(self.p) }

    // present shows what the program drew into the window's surface where
    // the window owns one (OSMX: NATIVE_OSMX); elsewhere a renderer
    // presents through its own swapchain and this does nothing.
    fn present(view self) unsafe { sysPresent(self.p); }

    // textInput turns Text and Preedit events on or off (off at first, so
    // games that bind keys get no input method in their way). It enables
    // the input method too: zwp_text_input_v3 on Wayland (while the window
    // has focus), the window's IME context on Windows, NSTextInputClient on
    // macOS, an IBus input context on X11 (ibus_linux.bi; Text from the
    // keyboard mapping and compose sequences when no input method runs).
    fn textInput(view self, bool on) unsafe {
        if self.p[0].textInput == on { return; }
        self.p[0].textInput = on;
        self.p[0].composing = false;
        sysTextInput(self.p, on);
    }

    fn isTextInput(view self) : bool unsafe { self.p[0].textInput }

    // setTextInputRect tells the input method where the text being edited
    // is, in pixels like mouse positions (the caret's box), so it puts its
    // candidate window beside it.
    fn setTextInputRect(view self, int x, int y, int width, int height) unsafe {
        let r = self.p[0].textRect;
        if r[0] == x && r[1] == y && r[2] == width && r[3] == height { return; }
        self.p[0].textRect = [x, y, width, height];
        sysTextRect(self.p);
    }

    // setCursor sets the pointer's shape while it is over the window (Arrow
    // at first). Setting the shape it already has costs nothing, so a GUI
    // may set it every frame (std.ui: w.setCursor(gui.cursor())).
    fn setCursor(view self, Cursor c) unsafe {
        if self.p[0].cursor == c { return; }
        self.p[0].cursor = c;
        sysSetCursor(self.p, c);
    }

    fn cursor(view self) : Cursor unsafe { self.p[0].cursor }

    // setClipboard puts text on the system clipboard (on X11, the CLIPBOARD
    // selection, which this window then owns and serves to other programs
    // while it is open).
    fn setClipboard(view self, str text) unsafe { sysSetClipboard(self.p, text); }

    // clipboard returns the system clipboard's text, or null when it holds
    // none (empty, an image, or no owner). On X11 and Wayland another
    // program sends it through the display server: this waits for it, a
    // second at most, and queues the window's events that arrive meanwhile.
    fn clipboard(view self) : str? unsafe { sysClipboard(self.p) }

    // close destroys the window; the handle must not be used after.
    fn close(view self) unsafe {
        let s = self.p;
        if !s[0].closed {
            s[0].closed = true;
            accessClose(s);
            sysClose(s);
        }
        mem.drop(s, 0);
        mem.free(s);
    }
}

// ---------------------------------------------------------------- shared helpers for the OS halves

// MaxGuess tells a maximized window from a windowed one under a compositor
// that calls every window maximized (Hyprland on Wayland does, so that
// programs draw no frame of their own). What is left to go by is the size:
// the one that answers a maximize request is the maximized size, and the
// window is maximized whenever it has it. Hyprland takes a request to
// maximize a maximized window as one to restore it, so an answer smaller
// than the window was says that it had been maximized (by a key, say) and
// now isn't.
struct MaxGuess {
    priv int width = 0;         // the maximized size, 0 while it is not known
    priv int height = 0;
    priv int lastW = 0;         // the last size given
    priv int lastH = 0;
    priv int askedAt = 0;       // milliseconds, 0: no maximize request open

    fn maximizeAsked(ref self, int now) { self.askedAt = now; }

    // configured takes a size the compositor gave, and is whether the
    // window is maximized at it.
    fn configured(ref self, int w, int h, int now) : bool {
        if w <= 0 || h <= 0 { return false; }
        // a new size soon after the request is its answer, the last of them
        // if there are more (a window that opens maximized can get its
        // windowed size first)
        if self.askedAt > 0 && (w != self.lastW || h != self.lastH) {
            if now - self.askedAt <= 500 {
                let shrank = w <= self.lastW && h <= self.lastH;
                self.width = shrank ? self.lastW : w;
                self.height = shrank ? self.lastH : h;
            } else {
                self.askedAt = 0;
            }
        }
        self.lastW = w;
        self.lastH = h;
        w == self.width && h == self.height
    }
}

// hitTitleBar is the hit test of a client-drawn title bar at (x, y) in a
// width x height drawable area: a resize band `band` pixels deep along the
// top edge (and the other three when allSides: X11 and Wayland, where the
// window has no system frame; Windows keeps its own on those), whose
// corners take `corner` pixels, then the window buttons, the excluded
// controls (Client), the caption, and Client elsewhere. band is 0 for a
// maximized, fullscreen or fixed-size window.
fn hitTitleBar(view TitleBar bar, int x, int y, int width, int height, int band, int corner, bool allSides) : TitleBarHit {
    if x < 0 || y < 0 || x >= width || y >= height { return TitleBarHit.Client; }
    if band > 0 {
        let c = max(corner, band);
        let left = x < c;
        let right = x >= width - c;
        if y < band {
            if left { return TitleBarHit.TopLeft; }
            if right { return TitleBarHit.TopRight; }
            return TitleBarHit.Top;
        }
        if allSides {
            let top = y < c;
            let bottom = y >= height - c;
            if y >= height - band {
                if left { return TitleBarHit.BottomLeft; }
                if right { return TitleBarHit.BottomRight; }
                return TitleBarHit.Bottom;
            }
            if x < band {
                if top { return TitleBarHit.TopLeft; }
                if bottom { return TitleBarHit.BottomLeft; }
                return TitleBarHit.Left;
            }
            if x >= width - band {
                if top { return TitleBarHit.TopRight; }
                if bottom { return TitleBarHit.BottomRight; }
                return TitleBarHit.Right;
            }
        }
    }
    if bar.close.contains(x, y) { return TitleBarHit.Close; }
    if bar.maximize.contains(x, y) { return TitleBarHit.Maximize; }
    if bar.minimize.contains(x, y) { return TitleBarHit.Minimize; }
    for r in bar.exclude {
        if r.contains(x, y) { return TitleBarHit.Client; }
    }
    if bar.caption.contains(x, y) { return TitleBarHit.Caption; }
    TitleBarHit.Client
}

fn push(*State s, Event e) unsafe { ref s[0].queue.push(e); }

// pushText reports committed text when Text events are on; an input
// method's commit also ends its composition.
fn pushText(*State s, str t) unsafe {
    if !s[0].textInput { return; }
    if t != "" { push(s, Event.Text(t)); }
}

// pushPreedit reports the composition, skipping a repeat of "" (nothing
// being composed).
fn pushPreedit(*State s, str t, int caret) unsafe {
    if !s[0].textInput { return; }
    if t == "" && !s[0].composing { return; }
    s[0].composing = t != "";
    push(s, Event.Preedit(t, t == "" ? 0 : caret.clampTo(0, t.len())));
}

// pushMove reports the pointer's position, unless it is locked.
fn pushMove(*State s, f32 x, f32 y) unsafe {
    if !s[0].pointerLock { push(s, Event.MouseMove(x, y)); }
}

fn pushFocus(*State s, bool focused) unsafe {
    s[0].focused = focused;
    push(s, Event.Focus(focused));
}

fn pushState(*State s, WindowState st) unsafe {
    if st == s[0].state { return; }
    s[0].state = st;
    push(s, Event.State(st));
}

fn fullscreenSame(Fullscreen a, Fullscreen b) : bool {
    match a {
        Off => match b { Off => true, _ => false },
        Borderless => match b { Borderless => true, _ => false },
        Exclusive(m) => match b { Exclusive(n) => m == n, _ => false },
    }
}

// sortModes orders video modes largest first, then by refresh rate, without
// repeats.
fn sortModes(List<VideoMode> ms) : List<VideoMode> {
    var out = List<VideoMode>();
    for m in ms.sortBy((a, b) => a.width * a.height > b.width * b.height || (a.width * a.height == b.width * b.height && (a.width > b.width || (a.width == b.width && a.refresh > b.refresh)))) {
        if !out.contains(m) { ref out.push(m); }
    }
    out
}

// overlap is how much of a rectangle another covers, in pixels.
fn overlap(int ax, int ay, int aw, int ah, int bx, int by, int bw, int bh) : int {
    let w = min(ax + aw, bx + bw) - max(ax, bx);
    let h = min(ay + ah, by + bh) - max(ay, by);
    w > 0 && h > 0 ? w * h : 0
}

// monitorAt picks the monitor with the most of a rectangle, else the
// primary one.
fn monitorAt(List<Monitor> ms, int x, int y, int w, int h) : Monitor? {
    var Monitor? best = null;
    var most = 0;
    for m in ms {
        let o = overlap(x, y, max(w, 1), max(h, 1), m.x, m.y, m.width, m.height);
        if o > most {
            most = o;
            best = m;
        }
    }
    if best != null { return best; }
    for m in ms { if m.primary { return m; } }
    ms.len() > 0 ? ms[0] : null
}

fn pushScale(*State s, f32 scale) unsafe {
    if scale <= 0.0 || scale == s[0].scale { return; }
    s[0].scale = scale;
    push(s, Event.Scale(scale));
}

fn pushResize(*State s, int w, int h) unsafe {
    if w == s[0].width && h == s[0].height { return; }
    s[0].width = w;
    s[0].height = h;
    push(s, Event.Resize(w, h));
}

// pushKey reports a key by its Linux evdev code (the scancode numbering the
// OS halves convert to, and the events' scancode), marking auto-repeats.
fn pushKey(*State s, int code, bool down) unsafe {
    let k = keyFromEvdev(code);
    let slot = code >= 0 && code < 256 ? code : 0;
    let bit = u64(1) << u64(slot % 64);
    let word = s[0].keysDown[slot / 64];
    if down {
        s[0].keysDown[slot / 64] = word | bit;
        push(s, Event.KeyDown(k, (word & bit) != 0, max(code, 0)));
    } else {
        s[0].keysDown[slot / 64] = word & ~bit;
        push(s, Event.KeyUp(k, max(code, 0)));
    }
}

// keyFromEvdev maps a Linux input event code (linux/input-event-codes.h,
// which are PC set-1 scancodes for the main block: the scancode of key
// events) to a Key.
fn keyFromEvdev(int c) : Key {
    match c {
        1 => Key.Escape,
        2 => Key.Num1, 3 => Key.Num2, 4 => Key.Num3, 5 => Key.Num4, 6 => Key.Num5,
        7 => Key.Num6, 8 => Key.Num7, 9 => Key.Num8, 10 => Key.Num9, 11 => Key.Num0,
        12 => Key.Minus, 13 => Key.Equal, 14 => Key.Backspace, 15 => Key.Tab,
        16 => Key.Q, 17 => Key.W, 18 => Key.E, 19 => Key.R, 20 => Key.T, 21 => Key.Y,
        22 => Key.U, 23 => Key.I, 24 => Key.O, 25 => Key.P,
        26 => Key.LeftBracket, 27 => Key.RightBracket, 28 => Key.Enter, 29 => Key.LeftControl,
        30 => Key.A, 31 => Key.S, 32 => Key.D, 33 => Key.F, 34 => Key.G, 35 => Key.H,
        36 => Key.J, 37 => Key.K, 38 => Key.L, 39 => Key.Semicolon, 40 => Key.Apostrophe,
        41 => Key.Grave, 42 => Key.LeftShift, 43 => Key.Backslash,
        44 => Key.Z, 45 => Key.X, 46 => Key.C, 47 => Key.V, 48 => Key.B, 49 => Key.N, 50 => Key.M,
        51 => Key.Comma, 52 => Key.Period, 53 => Key.Slash, 54 => Key.RightShift,
        55 => Key.KpMultiply, 56 => Key.LeftAlt, 57 => Key.Space, 58 => Key.CapsLock,
        59 => Key.F1, 60 => Key.F2, 61 => Key.F3, 62 => Key.F4, 63 => Key.F5,
        64 => Key.F6, 65 => Key.F7, 66 => Key.F8, 67 => Key.F9, 68 => Key.F10,
        69 => Key.NumLock, 70 => Key.ScrollLock,
        71 => Key.Kp7, 72 => Key.Kp8, 73 => Key.Kp9, 74 => Key.KpSubtract,
        75 => Key.Kp4, 76 => Key.Kp5, 77 => Key.Kp6, 78 => Key.KpAdd,
        79 => Key.Kp1, 80 => Key.Kp2, 81 => Key.Kp3, 82 => Key.Kp0, 83 => Key.KpDecimal,
        87 => Key.F11, 88 => Key.F12,
        96 => Key.KpEnter, 97 => Key.RightControl, 98 => Key.KpDivide, 99 => Key.PrintScreen,
        100 => Key.RightAlt, 102 => Key.Home, 103 => Key.Up, 104 => Key.PageUp,
        105 => Key.Left, 106 => Key.Right, 107 => Key.End, 108 => Key.Down,
        109 => Key.PageDown, 110 => Key.Insert, 111 => Key.Delete, 119 => Key.Pause,
        125 => Key.LeftSuper, 126 => Key.RightSuper, 127 => Key.Menu,
        _ => Key.Unknown,
    }
}
