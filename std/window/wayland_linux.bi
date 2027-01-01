// window on Linux, Wayland: xdg-shell through libwayland-client, loaded at
// run time (window_linux.bi falls back to X11 when it is missing or no
// compositor answers). Requests go through wl_proxy_marshal_flags, a
// variadic C function, so through a variadic `extern c fn` type; events
// come to listeners, which are tables of `export c fn` addresses, with the
// window's State as their data. The xdg-shell, xdg-decoration and
// text-input tables are in wlproto_linux.bi.
//
// - Decorations: server-side through zxdg_decoration_manager_v1 where the
//   compositor has it (KDE, wlroots); otherwise libdecor-0.so.0, loaded at
//   run time, draws them (GNOME, weston); otherwise none.
//   BISMUTH_LIBDECOR=0 turns libdecor off.
// - Presentation: a surface shows nothing until a buffer is attached, so
//   the window attaches a black shared-memory (wl_shm) buffer on each
//   configure, until native() hands the surface to a renderer (std gfx's
//   Vulkan swapchain, through VK_KHR_wayland_surface).
// - Keys: wl_keyboard.key gives evdev codes, which keyFromEvdev takes.
//   Wayland sends no auto-repeat; the window repeats a held key itself, at
//   the compositor's rate (wl_keyboard.repeat_info). Text (w.textInput)
//   comes from libxkbcommon (the keymap the compositor sends) and from the
//   compositor's input method through zwp_text_input_v3, whose
//   preedit_string is Preedit; dead keys and compose sequences, when no
//   input method takes the keys, through libxkbcommon's compose table
//   (compose_linux.bi).
// - The pointer: a cursor from libwayland-cursor's default theme when that
//   library is there; scrolling in wheel notches (axis_discrete), or in
//   10-pixel steps for touchpads. Pointer lock: pointer_wayland_linux.bi.
// - Scale: the window draws at the compositor's preferred buffer scale
//   (wl_surface.preferred_buffer_scale, else the largest scale of the
//   outputs the surface is on), so sizes and positions are framebuffer
//   pixels, the surface's logical size times the scale. Integer scales
//   only (no wp_fractional_scale_v1 yet).

import std.interop.dl;
import std.os;

type WlConnect = extern c fn(*u8) : *u8;
type WlDisplayFn = extern c fn(*u8) : i32;
type WlVoidFn = extern c fn(*u8);
// wl_proxy_marshal_flags(proxy, opcode, interface, version, flags, ...)
type WlMarshal = extern c fn(*u8, u32, *WlInterface, u32, u32, ...) : *u8;
type WlAddListener = extern c fn(*u8, *u8, *u8) : i32;
type WlGetVersion = extern c fn(*u8) : u32;

type XkbContextNew = extern c fn(i32) : *u8;
type XkbKeymapNew = extern c fn(*u8, *u8, i32, i32) : *u8;
type XkbStateNew = extern c fn(*u8) : *u8;
type XkbGetUtf8 = extern c fn(*u8, u32, *u8, u64) : i32;
type XkbGetOneSym = extern c fn(*u8, u32) : u32;
type XkbUpdateMask = extern c fn(*u8, u32, u32, u32, u32, u32, u32) : i32;
type XkbKeyRepeats = extern c fn(*u8, u32) : i32;

type DecorNew = extern c fn(*u8, *u8) : *u8;
type DecorDispatch = extern c fn(*u8, i32) : i32;
type DecorDecorate = extern c fn(*u8, *u8, *u8, *u8) : *u8;
type DecorSetStr = extern c fn(*u8, *u8);
type DecorSetCaps = extern c fn(*u8, i32);
type DecorSetSize = extern c fn(*u8, i32, i32);
type DecorCommit = extern c fn(*u8, *u8, *u8);
type DecorStateNew = extern c fn(i32, i32) : *u8;
type DecorContentSize = extern c fn(*u8, *u8, *i32, *i32) : u8;
type DecorWindowState = extern c fn(*u8, *i32) : u8;
type DecorSetFull = extern c fn(*u8, *u8);

type CursorThemeLoad = extern c fn(*u8, i32, *u8) : *u8;
type CursorThemeGet = extern c fn(*u8, *u8) : *u8;
type CursorImageBuffer = extern c fn(*u8) : *u8;

@cname("poll") extern c fn wlcPoll(*u64 fds, u64 n, i32 timeout) : i32;
@cname("mmap") extern c fn wlcMmap(*u8 addr, u64 len, i32 prot, i32 flags, i32 fd, i64 off) : *u8;
@cname("munmap") extern c fn wlcMunmap(*u8 addr, u64 len) : i32;
@cname("close") extern c fn wlcClose(i32 fd) : i32;
@cname("memfd_create") extern c fn wlcMemfd(*u8 name, u32 flags) : i32;
@cname("ftruncate") extern c fn wlcFtruncate(i32 fd, i64 len) : i32;

// Wl is the Wayland half of a window's state, calloc'd so it starts zeroed.
struct Wl {
    *u8 lib;
    WlMarshal marshal;
    WlAddListener addListener;
    WlGetVersion getVersion;
    WlVoidFn proxyDestroy;
    WlDisplayFn flush;
    WlDisplayFn dispatchPending;
    WlDisplayFn prepareRead;
    WlDisplayFn readEvents;
    WlVoidFn cancelRead;
    WlDisplayFn roundtrip;
    WlDisplayFn getFd;
    WlDisplayFn getError;
    WlVoidFn disconnect;

    // the core interfaces libwayland-client exports, and ours
    *WlInterface ifRegistry;
    *WlInterface ifCompositor;
    *WlInterface ifSurface;
    *WlInterface ifShm;
    *WlInterface ifShmPool;
    *WlInterface ifBuffer;
    *WlInterface ifSeat;
    *WlInterface ifPointer;
    *WlInterface ifKeyboard;
    *WlProto proto;

    *u8 display;
    *u8 registry;
    *u8 compositor;
    *u8 shm;
    *u8 wmBase;
    *u8 seat;
    *u8 pointer;
    *u8 keyboard;
    *u8 decoManager;
    *u8 textInputManager;
    *u8 relativeManager;   // pointer lock: pointer_wayland_linux.bi
    *u8 constraints;
    *u8 relativePointer;
    *u8 lockedPointer;
    bool locked;           // the compositor said locked
    *u8 surface;
    *u8 xdgSurface;
    *u8 toplevel;
    *u8 decoration;
    *u8 textInput;
    *u8 buffer;
    [8]WlOut outs;         // the outputs (wl_output globals), in no order

    int logW;              // the surface's size in logical pixels
    int logH;
    int bufScale;          // the buffer scale the window draws at
    int preferredScale;    // wl_surface.preferred_buffer_scale's (0: none came)
    int pendingW;          // from the last xdg_toplevel.configure (0: ours to pick)
    int pendingH;
    bool pendingActive;
    WindowState pendingState;   // from the configure's states
    bool alwaysMaxed;      // Hyprland: every window is told that it is maximized
    MaxGuess maxGuess;     // so what it is comes from here
    int winW;              // the logical size the window has when not maximized or fullscreen
    int winH;
    bool fixed;            // not resizable
    bool configured;
    bool focused;
    bool handedOff;        // native() was asked for: a renderer presents
    bool lost;             // the connection broke; Close was reported

    // pointer
    bool pointerIn;
    u32 pointerVersion;
    f32 scrollX;           // axis values since the last wl_pointer.frame
    f32 scrollY;
    int discreteX;
    int discreteY;
    bool discrete;
    *u8 cursorLib;
    *u8 cursorTheme;
    *u8 cursorSurface;
    int cursorHotX;
    int cursorHotY;
    CursorThemeGet cursorGet;
    CursorImageBuffer cursorBuffer;
    u32 pointerSerial;     // the last wl_pointer.enter's, for set_cursor

    // keyboard
    *u8 xkbLib;
    XkbKeymapNew keymapNew;
    XkbStateNew stateNew;
    XkbGetUtf8 getUtf8;
    XkbGetOneSym getSym;
    XkbUpdateMask updateMask;
    XkbKeyRepeats keyRepeats;
    WlVoidFn keymapUnref;
    WlVoidFn stateUnref;
    WlVoidFn contextUnref;
    *u8 xkbContext;
    *u8 keymap;
    *u8 xkbState;
    int repeatRate;        // keys a second; 0: no repeat
    int repeatDelay;       // ms
    int repeatCode;        // the evdev code repeating, or -1
    int repeatNext;        // when, in core.nowNanos() time

    // text input (zwp_text_input_v3)
    bool textFocus;
    bool textOn;
    // what the events before the next done carry (C heap copies)
    *u8 preeditText;
    int preeditCaret;
    *u8 commitText;

    // libdecor
    *u8 decorLib;
    *u8 decor;
    *u8 frame;
    DecorDispatch decorDispatch;
    DecorSetStr frameSetTitle;
    DecorCommit frameCommit;
    DecorStateNew stateNewDecor;
    WlVoidFn stateFree;
    DecorContentSize contentSize;
    DecorWindowState windowState;
    WlVoidFn frameUnref;
    WlVoidFn decorUnref;
    WlVoidFn frameSetMax;
    WlVoidFn frameUnsetMax;
    WlVoidFn frameSetMin;
    DecorSetFull frameSetFull;
    WlVoidFn frameUnsetFull;
    DecorSetSize frameSetMinSize;
    DecorSetSize frameSetMaxSize;

    WlClip clip;           // clipboard_wayland_linux.bi
    WlBar bar;             // a client-drawn title bar: titlebar_wayland_linux.bi
}

const WL_MARSHAL_FLAG_DESTROY = 1;
const WL_OUTPUTS = 8;

// WlOut is an output (a monitor) the compositor announced.
struct WlOut {
    *u8 proxy;             // the bound wl_output (null: a free slot)
    u32 global;            // its registry name
    int scale;
    bool entered;          // the window's surface is on it
    int x;                 // wl_output.geometry: where, in the compositor's space
    int y;
    int transform;
    [64]u8 name;           // wl_output.name (version 4), else make and model; NUL-ended
    bool named;            // name came from wl_output.name
    int curW;              // the current mode, in pixels, and its refresh in mHz
    int curH;
    int curR;
    [16]int modeW;         // the modes it announced
    [16]int modeH;
    [16]int modeR;
    int modeCount;
}

fn wlOf(*State s) : *Wl unsafe { s[0].sys.wl }
fn wlState(*u8 data) : *State unsafe { mem.cast<State>(data) }
fn wlNone() : *WlInterface unsafe { mem.null<WlInterface>() }
fn wlV(*Wl w, *u8 proxy) : u32 unsafe { w[0].getVersion(proxy) }

// wlDestroy sends an object's destructor request (opcode 0 for every
// interface used here) and frees the proxy.
fn wlDestroy(*Wl w, *u8 proxy) unsafe {
    if mem.isNull(proxy) { return; }
    w[0].marshal(proxy, 0, wlNone(), wlV(w, proxy), u32(WL_MARSHAL_FLAG_DESTROY));
}

fn wlFree(*State s) unsafe {
    let w = wlOf(s);
    if mem.isNull(w) { return; }
    if !mem.isNull(w[0].display) {
        w[0].disconnect(w[0].display);
    }
    free(mem.cast<u8>(w));
    s[0].sys.wl = mem.null<Wl>();
}

fn wlIface(dl.Lib lib, str name, ref str missing) : *WlInterface unsafe {
    let p = lib.sym(name);
    if mem.isNull(p) && missing == "" { missing = name; }
    mem.cast<WlInterface>(p)
}

fn wlFn<T>(dl.Lib lib, str name, ref str missing) : T unsafe {
    let p = lib.sym(name);
    if mem.isNull(p) && missing == "" { missing = name; }
    core.bitcast<T>(p)
}

fn wlOpen(*State s, Options o) : void ! WindowError unsafe {
    let w = mem.cast<Wl>(calloc(1, sizeof(Wl)));
    s[0].sys.wl = w;
    w[0].repeatCode = -1;
    w[0].repeatRate = 25;
    w[0].repeatDelay = 600;
    w[0].logW = o.width;
    w[0].logH = o.height;
    w[0].bufScale = 1;
    s[0].focused = false;
    let maybe = dl.open("libwayland-client.so.0");
    if maybe == null { return WindowError.NoDisplay("libwayland-client.so.0 is not installed"); }
    let lib = maybe;
    w[0].lib = lib.handle;
    var missing = "";
    let connect = wlFn<WlConnect>(lib, "wl_display_connect", ref missing);
    w[0].marshal = wlFn(lib, "wl_proxy_marshal_flags", ref missing);
    w[0].addListener = wlFn(lib, "wl_proxy_add_listener", ref missing);
    w[0].getVersion = wlFn(lib, "wl_proxy_get_version", ref missing);
    w[0].proxyDestroy = wlFn(lib, "wl_proxy_destroy", ref missing);
    w[0].flush = wlFn(lib, "wl_display_flush", ref missing);
    w[0].dispatchPending = wlFn(lib, "wl_display_dispatch_pending", ref missing);
    w[0].prepareRead = wlFn(lib, "wl_display_prepare_read", ref missing);
    w[0].readEvents = wlFn(lib, "wl_display_read_events", ref missing);
    w[0].cancelRead = wlFn(lib, "wl_display_cancel_read", ref missing);
    w[0].roundtrip = wlFn(lib, "wl_display_roundtrip", ref missing);
    w[0].getFd = wlFn(lib, "wl_display_get_fd", ref missing);
    w[0].getError = wlFn(lib, "wl_display_get_error", ref missing);
    let disconnect = wlFn<WlVoidFn>(lib, "wl_display_disconnect", ref missing);
    w[0].ifRegistry = wlIface(lib, "wl_registry_interface", ref missing);
    w[0].ifCompositor = wlIface(lib, "wl_compositor_interface", ref missing);
    w[0].ifSurface = wlIface(lib, "wl_surface_interface", ref missing);
    w[0].ifShm = wlIface(lib, "wl_shm_interface", ref missing);
    w[0].ifShmPool = wlIface(lib, "wl_shm_pool_interface", ref missing);
    w[0].ifBuffer = wlIface(lib, "wl_buffer_interface", ref missing);
    w[0].ifSeat = wlIface(lib, "wl_seat_interface", ref missing);
    w[0].ifPointer = wlIface(lib, "wl_pointer_interface", ref missing);
    w[0].ifKeyboard = wlIface(lib, "wl_keyboard_interface", ref missing);
    let ifOutput = wlIface(lib, "wl_output_interface", ref missing);
    let ifRegion = wlIface(lib, "wl_region_interface", ref missing);
    if missing != "" {
        // wl_proxy_marshal_flags came with libwayland 1.20 (2021)
        return WindowError.NoDisplay("libwayland-client.so.0 lacks {missing}");
    }
    let display = connect(mem.null<u8>());
    if mem.isNull(display) {
        return WindowError.NoDisplay("cannot connect to a Wayland compositor (WAYLAND_DISPLAY={os.env("WAYLAND_DISPLAY") ?? ""})");
    }
    w[0].display = display;
    w[0].disconnect = disconnect;
    w[0].proto = wlProto(w[0].ifSurface, w[0].ifSeat, ifOutput, w[0].ifPointer, ifRegion);

    // the globals: wl_display.get_registry, then a roundtrip for the
    // registry's events and one more for the seat's
    w[0].registry = w[0].marshal(display, 1, w[0].ifRegistry, wlV(w, display), 0, mem.null<u8>());
    let rl = core.static<[2]*u8>("window.wl.registry");
    rl[0][0] = core.fnAddr(bicWlGlobal);
    rl[0][1] = core.fnAddr(bicWlGlobalRemove);
    w[0].addListener(w[0].registry, mem.cast<u8>(rl), mem.cast<u8>(s));
    w[0].roundtrip(display);
    w[0].roundtrip(display);
    if mem.isNull(w[0].compositor) || mem.isNull(w[0].wmBase) {
        return WindowError.Failed("the Wayland compositor has no wl_compositor or xdg_wm_base");
    }
    wlLoadXkb(w);
    wlLoadCursor(w);
    wlClipDevice(s);

    let m = w[0].marshal;
    w[0].surface = m(w[0].compositor, 0, w[0].ifSurface, wlV(w, w[0].compositor), 0, mem.null<u8>());
    let sl = core.static<[4]*u8>("window.wl.surface");
    sl[0][0] = core.fnAddr(bicWlSurfaceEnter);
    sl[0][1] = core.fnAddr(bicWlSurfaceLeave);
    sl[0][2] = core.fnAddr(bicWlSurfacePreferredScale);
    sl[0][3] = core.fnAddr(bicWlSurfacePreferredTransform);
    w[0].addListener(w[0].surface, mem.cast<u8>(sl), mem.cast<u8>(s));
    let appId = wlAppId();
    // a client-drawn title bar (titlebar_wayland_linux.bi) wants no decorations
    s[0].clientBar = o.clientTitleBar;
    if !o.clientTitleBar && mem.isNull(w[0].decoManager) && (os.env("BISMUTH_LIBDECOR") ?? "") != "0" && wlLibdecor(s, o, appId) {
        // libdecor made the xdg_surface and toplevel, and configures them
    } else {
        wlToplevel(s, o, appId);
    }
    if !mem.isNull(w[0].textInputManager) && !mem.isNull(w[0].seat) {
        let p = w[0].proto;
        w[0].textInput = m(w[0].textInputManager, 1, p[0].textInput, wlV(w, w[0].textInputManager), 0, mem.null<u8>(), w[0].seat);
        let tl = core.static<[6]*u8>("window.wl.textinput");
        tl[0][0] = core.fnAddr(bicWlTextEnter);
        tl[0][1] = core.fnAddr(bicWlTextLeave);
        tl[0][2] = core.fnAddr(bicWlTextPreedit);
        tl[0][3] = core.fnAddr(bicWlTextCommit);
        tl[0][4] = core.fnAddr(bicWlTextDelete);
        tl[0][5] = core.fnAddr(bicWlTextDone);
        w[0].addListener(w[0].textInput, mem.cast<u8>(tl), mem.cast<u8>(s));
    }

    // wait for the first configure, which says the size, then show
    var tries = 0;
    while !w[0].configured && tries < 50 {
        if !mem.isNull(w[0].decor) {
            if w[0].decorDispatch(w[0].decor, 100) < 0 { break; }
        } else if w[0].roundtrip(display) < 0 {
            break;
        }
        tries += 1;
    }
    if !w[0].configured {
        return WindowError.Failed("the Wayland compositor did not configure the window");
    }
    // the first configure's size, reported as a Resize if it differs from
    // the one asked for, is the window's size from here on
    w[0].flush(display);
}

// wlAppId names the program (the executable's file name) for the
// compositor, which matches it with a .desktop file.
fn wlAppId() : str {
    let args = os.args();
    if args.len() == 0 { return "bismuth"; }
    let a = args[0];
    var i = a.len() - 1;
    while i >= 0 && a.byteAt(i) != 47 { i -= 1; }
    let name = a.sub(i + 1, a.len());
    name == "" ? "bismuth" : name
}

// wlToplevel makes the xdg_surface and xdg_toplevel without libdecor,
// with server-side decorations when the compositor offers them.
fn wlToplevel(*State s, Options o, str appId) unsafe {
    let w = wlOf(s);
    let m = w[0].marshal;
    let p = w[0].proto;
    let none = mem.null<u8>();
    w[0].xdgSurface = m(w[0].wmBase, 2, p[0].xdgSurface, wlV(w, w[0].wmBase), 0, none, w[0].surface);
    let sl = core.static<[1]*u8>("window.wl.xdgsurface");
    sl[0][0] = core.fnAddr(bicWlXdgConfigure);
    w[0].addListener(w[0].xdgSurface, mem.cast<u8>(sl), mem.cast<u8>(s));
    w[0].toplevel = m(w[0].xdgSurface, 1, p[0].toplevel, wlV(w, w[0].xdgSurface), 0, none);
    let tl = core.static<[4]*u8>("window.wl.toplevel");
    tl[0][0] = core.fnAddr(bicWlToplevelConfigure);
    tl[0][1] = core.fnAddr(bicWlToplevelClose);
    tl[0][2] = core.fnAddr(bicWlToplevelBounds);
    tl[0][3] = core.fnAddr(bicWlToplevelCapabilities);
    w[0].addListener(w[0].toplevel, mem.cast<u8>(tl), mem.cast<u8>(s));
    let tv = wlV(w, w[0].toplevel);
    m(w[0].toplevel, 2, wlNone(), tv, 0, o.title);
    m(w[0].toplevel, 3, wlNone(), tv, 0, appId);
    if !o.resizable {
        w[0].fixed = true;
        m(w[0].toplevel, 7, wlNone(), tv, 0, i32.wrap(o.width), i32.wrap(o.height));   // set_max_size
        m(w[0].toplevel, 8, wlNone(), tv, 0, i32.wrap(o.width), i32.wrap(o.height));   // set_min_size
    }
    if !mem.isNull(w[0].decoManager) && !o.clientTitleBar {
        w[0].decoration = m(w[0].decoManager, 1, p[0].decoration, wlV(w, w[0].decoManager), 0, none, w[0].toplevel);
        let dl = core.static<[1]*u8>("window.wl.decoration");
        dl[0][0] = core.fnAddr(bicWlDecorationConfigure);
        w[0].addListener(w[0].decoration, mem.cast<u8>(dl), mem.cast<u8>(s));
        m(w[0].decoration, 1, wlNone(), wlV(w, w[0].decoration), 0, u32(2));   // set_mode(server_side)
    }
    // the first commit, with no buffer, asks for the first configure
    m(w[0].surface, 6, wlNone(), wlV(w, w[0].surface), 0);
}

// wlLibdecor decorates the surface through libdecor, when it loads.
fn wlLibdecor(*State s, Options o, str appId) : bool unsafe {
    let w = wlOf(s);
    let maybe = dl.open("libdecor-0.so.0");
    if maybe == null { return false; }
    let lib = maybe;
    var missing = "";
    let decorNew = wlFn<DecorNew>(lib, "libdecor_new", ref missing);
    let decorate = wlFn<DecorDecorate>(lib, "libdecor_decorate", ref missing);
    let setAppId = wlFn<DecorSetStr>(lib, "libdecor_frame_set_app_id", ref missing);
    let unsetCaps = wlFn<DecorSetCaps>(lib, "libdecor_frame_unset_capabilities", ref missing);
    let setMin = wlFn<DecorSetSize>(lib, "libdecor_frame_set_min_content_size", ref missing);
    let setMax = wlFn<DecorSetSize>(lib, "libdecor_frame_set_max_content_size", ref missing);
    let frameMap = wlFn<WlVoidFn>(lib, "libdecor_frame_map", ref missing);
    w[0].decorDispatch = wlFn(lib, "libdecor_dispatch", ref missing);
    w[0].frameSetTitle = wlFn(lib, "libdecor_frame_set_title", ref missing);
    w[0].frameCommit = wlFn(lib, "libdecor_frame_commit", ref missing);
    w[0].stateNewDecor = wlFn(lib, "libdecor_state_new", ref missing);
    w[0].stateFree = wlFn(lib, "libdecor_state_free", ref missing);
    w[0].contentSize = wlFn(lib, "libdecor_configuration_get_content_size", ref missing);
    w[0].windowState = wlFn(lib, "libdecor_configuration_get_window_state", ref missing);
    w[0].frameUnref = wlFn(lib, "libdecor_frame_unref", ref missing);
    w[0].frameSetMax = wlFn(lib, "libdecor_frame_set_maximized", ref missing);
    w[0].frameUnsetMax = wlFn(lib, "libdecor_frame_unset_maximized", ref missing);
    w[0].frameSetMin = wlFn(lib, "libdecor_frame_set_minimized", ref missing);
    w[0].frameSetFull = wlFn(lib, "libdecor_frame_set_fullscreen", ref missing);
    w[0].frameUnsetFull = wlFn(lib, "libdecor_frame_unset_fullscreen", ref missing);
    w[0].frameSetMinSize = setMin;
    w[0].frameSetMaxSize = setMax;
    w[0].decorUnref = wlFn(lib, "libdecor_unref", ref missing);
    if missing != "" { return false; }
    // struct libdecor_interface: error, then 10 reserved
    let ci = core.static<[11]*u8>("window.wl.decor");
    ci[0][0] = core.fnAddr(bicWlDecorError);
    let decor = decorNew(w[0].display, mem.cast<u8>(ci));
    if mem.isNull(decor) { return false; }
    // struct libdecor_frame_interface: configure, close, commit,
    // dismiss_popup, then 10 reserved
    let fi = core.static<[14]*u8>("window.wl.frame");
    fi[0][0] = core.fnAddr(bicWlFrameConfigure);
    fi[0][1] = core.fnAddr(bicWlFrameClose);
    fi[0][2] = core.fnAddr(bicWlFrameCommit);
    fi[0][3] = core.fnAddr(bicWlFrameDismissPopup);
    let frame = decorate(decor, w[0].surface, mem.cast<u8>(fi), mem.cast<u8>(s));
    if mem.isNull(frame) {
        w[0].decorUnref(decor);
        return false;
    }
    w[0].decorLib = lib.handle;
    w[0].decor = decor;
    w[0].frame = frame;
    w[0].frameSetTitle(frame, o.title.cstr());
    setAppId(frame, appId.cstr());
    if !o.resizable {
        w[0].fixed = true;
        unsetCaps(frame, 2);       // LIBDECOR_ACTION_RESIZE
        setMin(frame, i32.wrap(o.width), i32.wrap(o.height));
        setMax(frame, i32.wrap(o.width), i32.wrap(o.height));
    }
    frameMap(frame);
    true
}

fn wlLoadXkb(*Wl w) unsafe {
    let maybe = dl.open("libxkbcommon.so.0");
    if maybe == null { return; }
    let lib = maybe;
    var missing = "";
    let contextNew = wlFn<XkbContextNew>(lib, "xkb_context_new", ref missing);
    w[0].keymapNew = wlFn(lib, "xkb_keymap_new_from_string", ref missing);
    w[0].stateNew = wlFn(lib, "xkb_state_new", ref missing);
    w[0].getUtf8 = wlFn(lib, "xkb_state_key_get_utf8", ref missing);
    w[0].getSym = wlFn(lib, "xkb_state_key_get_one_sym", ref missing);
    w[0].updateMask = wlFn(lib, "xkb_state_update_mask", ref missing);
    w[0].keyRepeats = wlFn(lib, "xkb_keymap_key_repeats", ref missing);
    w[0].keymapUnref = wlFn(lib, "xkb_keymap_unref", ref missing);
    w[0].stateUnref = wlFn(lib, "xkb_state_unref", ref missing);
    w[0].contextUnref = wlFn(lib, "xkb_context_unref", ref missing);
    if missing != "" { return; }
    let ctx = contextNew(0);
    if mem.isNull(ctx) { return; }
    w[0].xkbLib = lib.handle;
    w[0].xkbContext = ctx;
}

// wlLoadCursor loads the default cursor theme and its arrow, shown while
// the pointer is over the window (w.setCursor picks others:
// cursor_wayland_linux.bi).
fn wlLoadCursor(*Wl w) unsafe {
    if mem.isNull(w[0].shm) { return; }
    let maybe = dl.open("libwayland-cursor.so.0");
    if maybe == null { return; }
    let lib = maybe;
    var missing = "";
    let themeLoad = wlFn<CursorThemeLoad>(lib, "wl_cursor_theme_load", ref missing);
    let themeGet = wlFn<CursorThemeGet>(lib, "wl_cursor_theme_get_cursor", ref missing);
    let imageBuffer = wlFn<CursorImageBuffer>(lib, "wl_cursor_image_get_buffer", ref missing);
    if missing != "" { return; }
    var size = (os.env("XCURSOR_SIZE") ?? "24").parseInt().or(24);
    if size <= 0 || size > 256 { size = 24; }
    let theme = themeLoad(mem.null<u8>(), i32.wrap(size), w[0].shm);
    if mem.isNull(theme) { return; }
    w[0].cursorLib = lib.handle;
    w[0].cursorTheme = theme;
    w[0].cursorGet = themeGet;
    w[0].cursorBuffer = imageBuffer;
    let cs = w[0].marshal(w[0].compositor, 0, w[0].ifSurface, wlV(w, w[0].compositor), 0, mem.null<u8>());
    w[0].cursorSurface = cs;
    if !wlCursorAttach(w, Cursor.Arrow) {
        wlDestroy(w, cs);
        w[0].cursorSurface = mem.null<u8>();
    }
}

// wlShowBuffer attaches a black shared-memory buffer of the window's size
// and commits, so the surface shows (until a renderer takes it over).
fn wlShowBuffer(*State s) unsafe {
    let w = wlOf(s);
    let width = s[0].width;
    let height = s[0].height;
    if mem.isNull(w[0].shm) || width <= 0 || height <= 0 { return; }
    let stride = width * 4;
    let size = stride * height;
    let fd = wlcMemfd("bismuth-window".cstr(), 1);     // MFD_CLOEXEC; zero-filled, so black
    if fd < 0 { return; }
    if wlcFtruncate(fd, size) != 0 {
        wlcClose(fd);
        return;
    }
    let m = w[0].marshal;
    let none = mem.null<u8>();
    let pool = m(w[0].shm, 0, w[0].ifShmPool, wlV(w, w[0].shm), 0, none, fd, i32.wrap(size));
    // XRGB8888 (format 1)
    let buffer = m(pool, 0, w[0].ifBuffer, wlV(w, pool), 0, none, i32(0), i32.wrap(width), i32.wrap(height), i32.wrap(stride), u32(1));
    m(pool, 1, wlNone(), wlV(w, pool), u32(WL_MARSHAL_FLAG_DESTROY));
    wlcClose(fd);
    let sv = wlV(w, w[0].surface);
    m(w[0].surface, 1, wlNone(), sv, 0, buffer, i32(0), i32(0));                      // attach
    m(w[0].surface, 2, wlNone(), sv, 0, i32(0), i32(0), i32.wrap(width), i32.wrap(height));   // damage
    m(w[0].surface, 6, wlNone(), sv, 0);                                               // commit
    wlDestroy(w, w[0].buffer);
    w[0].buffer = buffer;
}

// wlApply takes a configured size (logical pixels) and activation state:
// Resize and Focus events, and a new buffer when the window still draws
// its own.
fn wlApply(*State s, int width, int height, bool active) unsafe {
    let w = wlOf(s);
    let st = w[0].pendingState;
    let windowed = st == WindowState.Normal;
    // a windowed configure without a size: the size it had before it was
    // maximized or fullscreen
    if windowed && width <= 0 && w[0].winW > 0 {
        w[0].logW = w[0].winW;
        w[0].logH = w[0].winH;
    }
    if width > 0 { w[0].logW = width; }
    if height > 0 { w[0].logH = height; }
    if windowed {
        w[0].winW = w[0].logW;
        w[0].winH = w[0].logH;
    }
    let nw = w[0].logW * w[0].bufScale;
    let nh = w[0].logH * w[0].bufScale;
    let first = !w[0].configured;
    w[0].configured = true;
    let changed = nw != s[0].width || nh != s[0].height;
    pushState(s, st);
    pushResize(s, nw, nh);
    if active != w[0].focused {
        w[0].focused = active;
        pushFocus(s, active);
    }
    if !w[0].handedOff && (first || changed) { wlShowBuffer(s); }
}

// ---------------------------------------------------------------- listeners

export c fn bicWlGlobal(*u8 data, *u8 registry, u32 name, *u8 iface, u32 version) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    let p = w[0].proto;
    let n = core.strFromBytes(iface, core.strlen(iface));
    let bind = (*WlInterface it, u32 v) => wlBind(w, registry, name, it, v);
    if n.startsWith("hyprland_") { w[0].alwaysMaxed = true; }
    match n {
        "wl_compositor" => {
            // version 6 has preferred_buffer_scale, if this libwayland knows it
            let most = min(6, int(w[0].ifCompositor[0].version));
            w[0].compositor = bind(w[0].ifCompositor, u32(min(int(version), most)));
        },
        "wl_output" => wlOutputBind(s, registry, name, version),
        "wl_shm" => { w[0].shm = bind(w[0].ifShm, 1); },
        "xdg_wm_base" => {
            w[0].wmBase = bind(p[0].wmBase, version < 6 ? version : 6);     // 6: the suspended state
            let l = core.static<[1]*u8>("window.wl.wmbase");
            l[0][0] = core.fnAddr(bicWlPing);
            w[0].addListener(w[0].wmBase, mem.cast<u8>(l), data);
        },
        "wl_seat" => if mem.isNull(w[0].seat) {
            w[0].seat = bind(w[0].ifSeat, version < 5 ? version : 5);
            let l = core.static<[2]*u8>("window.wl.seat");
            l[0][0] = core.fnAddr(bicWlSeatCapabilities);
            l[0][1] = core.fnAddr(bicWlSeatName);
            w[0].addListener(w[0].seat, mem.cast<u8>(l), data);
        },
        "zxdg_decoration_manager_v1" => { w[0].decoManager = bind(p[0].decoManager, 1); },
        "zwp_text_input_manager_v3" => { w[0].textInputManager = bind(p[0].textInputManager, 1); },
        "zwp_relative_pointer_manager_v1" => { w[0].relativeManager = bind(p[0].relativeManager, 1); },
        "zwp_pointer_constraints_v1" => { w[0].constraints = bind(p[0].constraints, 1); },
        "wl_data_device_manager" => wlClipBind(s, registry, name, version),
        _ => {},
    }
}

// wlBind is wl_registry.bind(name, interface name, version, new_id).
fn wlBind(*Wl w, *u8 registry, u32 name, *WlInterface it, u32 v) : *u8 unsafe {
    w[0].marshal(registry, 0, it, v, 0, name, it[0].name, v, mem.null<u8>())
}

export c fn bicWlGlobalRemove(*u8 data, *u8 registry, u32 name) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    for i in 0..WL_OUTPUTS {
        let o = w[0].outs[i];
        if mem.isNull(o.proxy) || o.global != name { continue; }
        if wlV(w, o.proxy) >= 3 {
            w[0].marshal(o.proxy, 0, wlNone(), wlV(w, o.proxy), u32(WL_MARSHAL_FLAG_DESTROY));    // release
        } else {
            w[0].proxyDestroy(o.proxy);
        }
        w[0].outs[i].proxy = mem.null<u8>();
        w[0].outs[i].entered = false;
        wlRescale(s);
    }
}

// ---------------------------------------------------------------- outputs and the scale

fn wlOutputBind(*State s, *u8 registry, u32 name, u32 version) unsafe {
    let w = wlOf(s);
    var slot = -1;
    for i in 0..WL_OUTPUTS {
        if slot < 0 && mem.isNull(w[0].outs[i].proxy) { slot = i; }
    }
    if slot < 0 { return; }
    let ifOutput = w[0].proto[0].output;
    let most = min(4, int(ifOutput[0].version));
    let proxy = wlBind(w, registry, name, ifOutput, u32(min(int(version), most)));
    // the slot starts over (calloc'd memory, or a removed output's)
    memset(mem.cast<u8>(mem.addr(w[0].outs[slot])), 0, sizeof(WlOut));
    w[0].outs[slot].proxy = proxy;
    w[0].outs[slot].global = name;
    w[0].outs[slot].scale = 1;
    let l = core.static<[6]*u8>("window.wl.output");
    l[0][0] = core.fnAddr(bicWlOutputGeometry);
    l[0][1] = core.fnAddr(bicWlOutputMode);
    l[0][2] = core.fnAddr(bicWlOutputDone);
    l[0][3] = core.fnAddr(bicWlOutputScale);
    l[0][4] = core.fnAddr(bicWlOutputName);
    l[0][5] = core.fnAddr(bicWlOutputDescription);
    w[0].addListener(proxy, mem.cast<u8>(l), mem.cast<u8>(s));
}

// wlOut finds an output's slot by its proxy (-1: not one of ours).
fn wlOut(*Wl w, *u8 proxy) : int unsafe {
    for i in 0..WL_OUTPUTS {
        if !mem.isNull(proxy) && w[0].outs[i].proxy == proxy { return i; }
    }
    -1
}

export c fn bicWlOutputGeometry(*u8 data, *u8 out, i32 x, i32 y, i32 pw, i32 ph, i32 subpixel, *u8 make, *u8 model, i32 transform) unsafe {
    let w = wlOf(wlState(data));
    let i = wlOut(w, out);
    if i < 0 { return; }
    w[0].outs[i].x = int(x);
    w[0].outs[i].y = int(y);
    w[0].outs[i].transform = int(transform);
    if !w[0].outs[i].named {
        let mk = core.strFromBytes(make, core.strlen(make));
        let md = core.strFromBytes(model, core.strlen(model));
        wlOutName(w, i, "{mk} {md}".trim());
    }
}

export c fn bicWlOutputMode(*u8 data, *u8 out, u32 flags, i32 width, i32 height, i32 refresh) unsafe {
    let w = wlOf(wlState(data));
    let i = wlOut(w, out);
    if i < 0 { return; }
    let o = mem.addr(w[0].outs[i]);
    if (flags & 1) != 0 {          // WL_OUTPUT_MODE_CURRENT
        o[0].curW = int(width);
        o[0].curH = int(height);
        o[0].curR = int(refresh);
    }
    for k in 0..o[0].modeCount {
        if o[0].modeW[k] == int(width) && o[0].modeH[k] == int(height) && o[0].modeR[k] == int(refresh) { return; }
    }
    if o[0].modeCount >= 16 { return; }
    let k = o[0].modeCount;
    o[0].modeW[k] = int(width);
    o[0].modeH[k] = int(height);
    o[0].modeR[k] = int(refresh);
    o[0].modeCount = k + 1;
}

export c fn bicWlOutputDone(*u8 data, *u8 out) unsafe { wlRescale(wlState(data)); }

export c fn bicWlOutputName(*u8 data, *u8 out, *u8 name) unsafe {
    let w = wlOf(wlState(data));
    let i = wlOut(w, out);
    if i < 0 { return; }
    wlOutName(w, i, core.strFromBytes(name, core.strlen(name)));
    w[0].outs[i].named = true;
}

export c fn bicWlOutputDescription(*u8 data, *u8 out, *u8 text) {}

fn wlOutName(*Wl w, int i, str name) unsafe {
    let n = min(name.len(), 63);
    let buf = mem.cast<u8>(mem.addr(w[0].outs[i].name));
    memcpy(buf, name.cstr(), n);
    buf[n] = 0;
}

export c fn bicWlOutputScale(*u8 data, *u8 out, i32 factor) unsafe {
    let w = wlOf(wlState(data));
    let i = wlOut(w, out);
    if i >= 0 { w[0].outs[i].scale = max(int(factor), 1); }
}

export c fn bicWlSurfaceEnter(*u8 data, *u8 surface, *u8 out) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    let i = wlOut(w, out);
    if i < 0 { return; }
    w[0].outs[i].entered = true;
    wlRescale(s);
}

export c fn bicWlSurfaceLeave(*u8 data, *u8 surface, *u8 out) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    let i = wlOut(w, out);
    if i < 0 { return; }
    w[0].outs[i].entered = false;
    wlRescale(s);
}

export c fn bicWlSurfacePreferredScale(*u8 data, *u8 surface, i32 factor) unsafe {
    let s = wlState(data);
    wlOf(s)[0].preferredScale = max(int(factor), 1);
    wlRescale(s);
}

export c fn bicWlSurfacePreferredTransform(*u8 data, *u8 surface, u32 transform) {}

// wlRescale draws at the scale the compositor prefers, else the largest
// of the outputs the window is on: the surface's buffer scale, a Scale
// event, and a Resize (the logical size stays, the framebuffer grows).
fn wlRescale(*State s) unsafe {
    let w = wlOf(s);
    var n = w[0].preferredScale;
    if n <= 0 {
        n = 1;
        for i in 0..WL_OUTPUTS {
            let o = w[0].outs[i];
            if !mem.isNull(o.proxy) && o.entered && o.scale > n { n = o.scale; }
        }
    }
    if n == w[0].bufScale || mem.isNull(w[0].surface) || wlV(w, w[0].surface) < 3 { return; }
    w[0].bufScale = n;
    w[0].marshal(w[0].surface, 8, wlNone(), wlV(w, w[0].surface), 0, i32.wrap(n));     // set_buffer_scale
    // the input method's rectangle is in surface coordinates: send it
    // again at the new scale (it can be enabled before the first scale)
    wlTextRect(s);
    if !w[0].configured {
        s[0].scale = f32(n);     // the scale it opens with
        return;
    }
    pushScale(s, f32(n));
    pushResize(s, w[0].logW * n, w[0].logH * n);
    if !w[0].handedOff { wlShowBuffer(s); }
}

export c fn bicWlPing(*u8 data, *u8 wm, u32 serial) unsafe {
    let w = wlOf(wlState(data));
    w[0].marshal(wm, 3, wlNone(), wlV(w, wm), 0, serial);     // pong
}

export c fn bicWlXdgConfigure(*u8 data, *u8 xs, u32 serial) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    w[0].marshal(xs, 4, wlNone(), wlV(w, xs), 0, serial);     // ack_configure
    wlApply(s, w[0].pendingW, w[0].pendingH, w[0].pendingActive);
}

export c fn bicWlToplevelConfigure(*u8 data, *u8 tl, i32 width, i32 height, *WlArray states) unsafe {
    let w = wlOf(wlState(data));
    w[0].pendingW = int(width);
    w[0].pendingH = int(height);
    var active = false;
    var maxed = false;
    var full = false;
    var suspended = false;
    let st = mem.cast<u32>(states[0].data);
    var i = 0;
    while i < int(states[0].size / 4) {
        // XDG_TOPLEVEL_STATE_ MAXIMIZED, FULLSCREEN, ACTIVATED, SUSPENDED
        if st[i] == 1 { maxed = true; }
        if st[i] == 2 { full = true; }
        if st[i] == 4 { active = true; }
        if st[i] == 9 { suspended = true; }
        i += 1;
    }
    if maxed && !full && w[0].alwaysMaxed { maxed = ref w[0].maxGuess.configured(int(width), int(height), core.nowNanos() / 1000000); }
    w[0].pendingActive = active;
    w[0].pendingState = wlStateOf(maxed, full, suspended);
}

export c fn bicWlToplevelClose(*u8 data, *u8 tl) unsafe { push(wlState(data), Event.Close); }
export c fn bicWlToplevelBounds(*u8 data, *u8 tl, i32 width, i32 height) {}
export c fn bicWlToplevelCapabilities(*u8 data, *u8 tl, *WlArray caps) {}
export c fn bicWlDecorationConfigure(*u8 data, *u8 deco, u32 mode) {}

export c fn bicWlSeatCapabilities(*u8 data, *u8 seat, u32 caps) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    let m = w[0].marshal;
    let none = mem.null<u8>();
    if (caps & 1) != 0 && mem.isNull(w[0].pointer) {
        w[0].pointer = m(seat, 0, w[0].ifPointer, wlV(w, seat), 0, none);
        w[0].pointerVersion = wlV(w, w[0].pointer);
        let l = core.static<[9]*u8>("window.wl.pointer");
        l[0][0] = core.fnAddr(bicWlPointerEnter);
        l[0][1] = core.fnAddr(bicWlPointerLeave);
        l[0][2] = core.fnAddr(bicWlPointerMotion);
        l[0][3] = core.fnAddr(bicWlPointerButton);
        l[0][4] = core.fnAddr(bicWlPointerAxis);
        l[0][5] = core.fnAddr(bicWlPointerFrame);
        l[0][6] = core.fnAddr(bicWlPointerAxisSource);
        l[0][7] = core.fnAddr(bicWlPointerAxisStop);
        l[0][8] = core.fnAddr(bicWlPointerAxisDiscrete);
        w[0].addListener(w[0].pointer, mem.cast<u8>(l), data);
    }
    if (caps & 2) != 0 && mem.isNull(w[0].keyboard) {
        w[0].keyboard = m(seat, 1, w[0].ifKeyboard, wlV(w, seat), 0, none);
        let l = core.static<[6]*u8>("window.wl.keyboard");
        l[0][0] = core.fnAddr(bicWlKeymap);
        l[0][1] = core.fnAddr(bicWlKeyboardEnter);
        l[0][2] = core.fnAddr(bicWlKeyboardLeave);
        l[0][3] = core.fnAddr(bicWlKey);
        l[0][4] = core.fnAddr(bicWlModifiers);
        l[0][5] = core.fnAddr(bicWlRepeatInfo);
        w[0].addListener(w[0].keyboard, mem.cast<u8>(l), data);
    }
}

export c fn bicWlSeatName(*u8 data, *u8 seat, *u8 name) {}

fn wlFixed(i32 v) : f32 { f32(int(v)) / 256.0 }

export c fn bicWlPointerEnter(*u8 data, *u8 p, u32 serial, *u8 surface, i32 x, i32 y) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    w[0].pointerIn = surface == w[0].surface;
    if !w[0].pointerIn { return; }
    w[0].pointerSerial = serial;
    wlClipSerial(s, serial);
    wlCursorShow(s);
    wlPointerAt(s, x, y);
}

// wlPointerAt reports the pointer at a surface position, in framebuffer
// pixels.
fn wlPointerAt(*State s, i32 x, i32 y) unsafe {
    let k = f32(wlOf(s)[0].bufScale);
    let px = wlFixed(x) * k;
    let py = wlFixed(y) * k;
    wlBarMotion(s, px, py);
    wlBarHover(s);
    pushMove(s, px, py);
}

export c fn bicWlPointerLeave(*u8 data, *u8 p, u32 serial, *u8 surface) unsafe {
    let w = wlOf(wlState(data));
    if surface == w[0].surface { w[0].pointerIn = false; }
}

export c fn bicWlPointerMotion(*u8 data, *u8 p, u32 time, i32 x, i32 y) unsafe {
    let s = wlState(data);
    if wlOf(s)[0].pointerIn { wlPointerAt(s, x, y); }
}

export c fn bicWlPointerButton(*u8 data, *u8 p, u32 serial, u32 time, u32 button, u32 state) unsafe {
    let s = wlState(data);
    if !wlOf(s)[0].pointerIn { return; }
    wlClipSerial(s, serial);
    // linux/input-event-codes.h: BTN_LEFT, BTN_RIGHT, BTN_MIDDLE
    let b = match int(button) {
        272 => MouseButton.Left,
        273 => MouseButton.Right,
        274 => MouseButton.Middle,
        _ => MouseButton.Other,
    };
    // the client-drawn title bar's presses (titlebar_wayland_linux.bi)
    if state == 1 && wlBarPress(s, serial, time, button) { return; }
    if state != 1 && (button == 272 || button == 273) && wlBarRelease(s) { return; }
    push(s, state == 1 ? Event.MouseDown(b) : Event.MouseUp(b));
}

export c fn bicWlPointerAxis(*u8 data, *u8 p, u32 time, u32 axis, i32 value) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    if !w[0].pointerIn { return; }
    if axis == 0 { w[0].scrollY += wlFixed(value); } else { w[0].scrollX += wlFixed(value); }
    if w[0].pointerVersion < 5 { wlScroll(s); }     // no frame events before version 5
}

export c fn bicWlPointerFrame(*u8 data, *u8 p) unsafe { wlScroll(wlState(data)); }
export c fn bicWlPointerAxisSource(*u8 data, *u8 p, u32 source) {}
export c fn bicWlPointerAxisStop(*u8 data, *u8 p, u32 time, u32 axis) {}

export c fn bicWlPointerAxisDiscrete(*u8 data, *u8 p, u32 axis, i32 steps) unsafe {
    let w = wlOf(wlState(data));
    if !w[0].pointerIn { return; }
    w[0].discrete = true;
    if axis == 0 { w[0].discreteY += int(steps); } else { w[0].discreteX += int(steps); }
}

// wlScroll reports a frame's scrolling as wheel notches, positive up and
// right (Wayland's vertical axis grows downwards).
fn wlScroll(*State s) unsafe {
    let w = wlOf(s);
    var dx = w[0].scrollX / 10.0;
    var dy = w[0].scrollY / 10.0;
    if w[0].discrete {
        dx = f32(w[0].discreteX);
        dy = f32(w[0].discreteY);
    }
    if dx != 0.0 || dy != 0.0 { push(s, Event.Scroll(dx, 0.0 - dy)); }
    w[0].scrollX = 0.0;
    w[0].scrollY = 0.0;
    w[0].discreteX = 0;
    w[0].discreteY = 0;
    w[0].discrete = false;
}

export c fn bicWlKeymap(*u8 data, *u8 kb, u32 format, i32 fd, u32 size) unsafe {
    let w = wlOf(wlState(data));
    if format != 1 || mem.isNull(w[0].xkbContext) {     // XKB_V1
        wlcClose(fd);
        return;
    }
    let text = wlcMmap(mem.null<u8>(), u64(size), 1, 2, fd, 0);    // PROT_READ, MAP_PRIVATE
    wlcClose(fd);
    if core.bitcast<int>(text) == -1 { return; }
    let keymap = w[0].keymapNew(w[0].xkbContext, text, 1, 0);     // XKB_KEYMAP_FORMAT_TEXT_V1
    wlcMunmap(text, u64(size));
    if mem.isNull(keymap) { return; }
    let state = w[0].stateNew(keymap);
    if mem.isNull(state) {
        w[0].keymapUnref(keymap);
        return;
    }
    if !mem.isNull(w[0].xkbState) { w[0].stateUnref(w[0].xkbState); }
    if !mem.isNull(w[0].keymap) { w[0].keymapUnref(w[0].keymap); }
    w[0].keymap = keymap;
    w[0].xkbState = state;
}

export c fn bicWlKeyboardEnter(*u8 data, *u8 kb, u32 serial, *u8 surface, *WlArray keys) unsafe {
    wlClipSerial(wlState(data), serial);
}

export c fn bicWlKeyboardLeave(*u8 data, *u8 kb, u32 serial, *u8 surface) unsafe {
    let s = wlState(data);
    wlOf(s)[0].repeatCode = -1;
    composeResetState(s, mem.addr(s[0].sys.compose));
}

export c fn bicWlKey(*u8 data, *u8 kb, u32 serial, u32 time, u32 key, u32 state) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    let code = int(key);
    wlClipSerial(s, serial);
    if state == 0 {
        pushKey(s, code, false);
        if w[0].repeatCode == code { w[0].repeatCode = -1; }
        return;
    }
    pushKey(s, code, true);
    wlText(s, code);
    var repeats = keyFromEvdev(code) != Key.Unknown && !wlModifierKey(code);
    if !mem.isNull(w[0].keymap) { repeats = w[0].keyRepeats(w[0].keymap, key + 8) != 0; }
    if repeats && w[0].repeatRate > 0 {
        w[0].repeatCode = code;
        w[0].repeatNext = core.nowNanos() + w[0].repeatDelay * 1000000;
    } else {
        w[0].repeatCode = -1;
    }
}

fn wlModifierKey(int code) : bool {
    code == 29 || code == 42 || code == 54 || code == 56 || code == 58 || code == 97 || code == 100 || code == 125 || code == 126
}

export c fn bicWlModifiers(*u8 data, *u8 kb, u32 serial, u32 depressed, u32 latched, u32 locked, u32 group) unsafe {
    let w = wlOf(wlState(data));
    if !mem.isNull(w[0].xkbState) { w[0].updateMask(w[0].xkbState, depressed, latched, locked, 0, 0, group); }
}

export c fn bicWlRepeatInfo(*u8 data, *u8 kb, i32 rate, i32 delay) unsafe {
    let w = wlOf(wlState(data));
    w[0].repeatRate = int(rate);
    w[0].repeatDelay = int(delay);
}

// wlText reports the text a key types, through the keymap and compose
// sequences (dead keys, Multi_key: compose_linux.bi), when Text events are
// on; control characters (Enter, Backspace, Escape) come only as keys.
// (With an input method the compositor sends it the keys instead, and
// its text comes through zwp_text_input_v3.)
fn wlText(*State s, int code) unsafe {
    let w = wlOf(s);
    if !s[0].textInput || mem.isNull(w[0].xkbState) { return; }
    var [64]u8 buf;
    let n = int(w[0].getUtf8(w[0].xkbState, u32.wrap(code + 8), mem.cast<u8>(mem.addr(buf)), 64));
    var alone = "";
    if n > 0 && n < 64 && !(n == 1 && (buf[0] < 32 || buf[0] == 127)) { alone = core.strFromBytes(mem.cast<u8>(mem.addr(buf)), n); }
    let ks = w[0].getSym(w[0].xkbState, u32.wrap(code + 8));
    match composeFeed(s, mem.addr(s[0].sys.compose), ks, alone) {
        Done(text) => pushText(s, text),
        Pass => if alone != "" { pushText(s, alone); },
        _ => {},
    }
}

// wlRepeat sends the held key's auto-repeats that are due.
fn wlRepeat(*State s) unsafe {
    let w = wlOf(s);
    let code = w[0].repeatCode;
    if code < 0 || w[0].repeatRate <= 0 { return; }
    let now = core.nowNanos();
    let step = 1000000000 / w[0].repeatRate;
    var n = 0;
    while now >= w[0].repeatNext && n < 32 {
        pushKey(s, code, true);
        wlText(s, code);
        w[0].repeatNext += step;
        n += 1;
    }
    if now >= w[0].repeatNext { w[0].repeatNext = now + step; }   // fell far behind: skip
}

export c fn bicWlTextEnter(*u8 data, *u8 ti, *u8 surface) unsafe {
    let w = wlOf(wlState(data));
    w[0].textFocus = surface == w[0].surface;
}

export c fn bicWlTextLeave(*u8 data, *u8 ti, *u8 surface) unsafe {
    let w = wlOf(wlState(data));
    w[0].textFocus = false;
    w[0].textOn = false;        // leaving disables it
    pushPreedit(wlState(data), "", 0);
}

// wlCopyC copies a C string to the C heap (null stays null).
fn wlCopyC(*u8 text) : *u8 unsafe {
    if mem.isNull(text) { return text; }
    let n = core.strlen(text);
    let p = cMalloc(n + 1);
    memcpy(p, text, n + 1);
    p
}

fn wlTakeC(ref *u8 p) : str unsafe {
    if mem.isNull(p) { return ""; }
    let t = core.strFromBytes(p, core.strlen(p));
    cFree(p);
    p = mem.null<u8>();
    t
}

// preedit_string and commit_string wait for done, which applies them
// together: the commit first, then the new preedit (none if none came)
export c fn bicWlTextPreedit(*u8 data, *u8 ti, *u8 text, i32 begin, i32 end) unsafe {
    let w = wlOf(wlState(data));
    if !mem.isNull(w[0].preeditText) { cFree(w[0].preeditText); }
    w[0].preeditText = wlCopyC(text);
    w[0].preeditCaret = int(begin);       // -1: the caret is hidden
}

export c fn bicWlTextCommit(*u8 data, *u8 ti, *u8 text) unsafe {
    let w = wlOf(wlState(data));
    if !mem.isNull(w[0].commitText) { cFree(w[0].commitText); }
    w[0].commitText = wlCopyC(text);
}

export c fn bicWlTextDelete(*u8 data, *u8 ti, u32 before, u32 after) {}

export c fn bicWlTextDone(*u8 data, *u8 ti, u32 serial) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    let commit = wlTakeC(ref w[0].commitText);
    let caret = w[0].preeditCaret;
    let pre = wlTakeC(ref w[0].preeditText);
    w[0].preeditCaret = 0;
    pushText(s, commit);
    pushPreedit(s, pre, caret < 0 ? pre.len() : caret);
}

// wlTextSync enables the input method while Text events are wanted and the
// window has keyboard focus, and disables it otherwise.
fn wlTextSync(*State s) unsafe {
    let w = wlOf(s);
    let ti = w[0].textInput;
    if mem.isNull(ti) { return; }
    let want = s[0].textInput && w[0].textFocus;
    if want == w[0].textOn { return; }
    w[0].textOn = want;
    let m = w[0].marshal;
    let v = wlV(w, ti);
    if want {
        m(ti, 1, wlNone(), v, 0);                       // enable
        m(ti, 5, wlNone(), v, 0, u32(0), u32(0));       // set_content_type(none, normal)
        wlTextRectRequest(s);
    } else {
        m(ti, 2, wlNone(), v, 0);                       // disable
        pushPreedit(s, "", 0);
    }
    m(ti, 7, wlNone(), v, 0);                           // commit
}

fn wlTextRectRequest(*State s) unsafe {
    let w = wlOf(s);
    let r = s[0].textRect;
    if r[2] <= 0 && r[3] <= 0 { return; }
    // set_cursor_rectangle, in surface (logical) coordinates
    let k = w[0].bufScale;
    w[0].marshal(w[0].textInput, 6, wlNone(), wlV(w, w[0].textInput), 0,
        i32.wrap(r[0] / k), i32.wrap(r[1] / k), i32.wrap(max(r[2] / k, 1)), i32.wrap(max(r[3] / k, 1)));
}

// wlTextRect sends w.setTextInputRect's box to the input method while it
// is enabled.
fn wlTextRect(*State s) unsafe {
    let w = wlOf(s);
    if mem.isNull(w[0].textInput) || !w[0].textOn { return; }
    wlTextRectRequest(s);
    w[0].marshal(w[0].textInput, 7, wlNone(), wlV(w, w[0].textInput), 0);     // commit
    w[0].flush(w[0].display);
}

// libdecor's callbacks

export c fn bicWlDecorError(*u8 decor, i32 error, *u8 message) unsafe {
    eprint("window: libdecor: {core.strFromBytes(message, core.strlen(message))}");
}

export c fn bicWlFrameConfigure(*u8 frame, *u8 config, *u8 data) unsafe {
    let s = wlState(data);
    let w = wlOf(s);
    var i32 ws = 0;
    var active = w[0].focused;
    if w[0].windowState(config, mem.addr(ws)) != 0 {
        // LIBDECOR_WINDOW_STATE_ ACTIVE, MAXIMIZED, FULLSCREEN, SUSPENDED
        active = (ws & 1) != 0;
        w[0].pendingState = wlStateOf((ws & 2) != 0, (ws & 4) != 0, (ws & 128) != 0);
    }
    var i32 width = 0;
    var i32 height = 0;
    if w[0].contentSize(config, frame, mem.addr(width), mem.addr(height)) == 0 {
        // ours to pick: the windowed size back, or the size it has
        let back = w[0].pendingState == WindowState.Normal && w[0].winW > 0;
        width = i32.wrap(back ? w[0].winW : w[0].logW);
        height = i32.wrap(back ? w[0].winH : w[0].logH);
    }
    let st = w[0].stateNewDecor(width, height);
    w[0].frameCommit(frame, st, config);
    w[0].stateFree(st);
    wlApply(s, int(width), int(height), active);
}

export c fn bicWlFrameClose(*u8 frame, *u8 data) unsafe { push(wlState(data), Event.Close); }

export c fn bicWlFrameCommit(*u8 frame, *u8 data) unsafe {
    let w = wlOf(wlState(data));
    w[0].marshal(w[0].surface, 6, wlNone(), wlV(w, w[0].surface), 0);
}

export c fn bicWlFrameDismissPopup(*u8 frame, *u8 seat, *u8 data) {}

// ---------------------------------------------------------------- the window's operations

// wlWait: as wlPump, but poll waits up to ms for the compositor; what
// arrives is dispatched into the window's queue for the next read
fn wlWait(*State s, int ms) unsafe {
    let w = wlOf(s);
    let d = w[0].display;
    if w[0].lost { return; }
    let wait = i32(min(ms, 0x7FFFFFFF));
    if !mem.isNull(w[0].decor) {
        w[0].decorDispatch(w[0].decor, wait);
        return;
    }
    while w[0].prepareRead(d) != 0 { w[0].dispatchPending(d); }
    // events libwayland had queued already: nothing to wait for
    if s[0].head < s[0].queue.len() {
        w[0].cancelRead(d);
        return;
    }
    w[0].flush(d);
    // struct pollfd { int fd; short events (POLLIN); short revents; }
    var u64 pfd = u64.wrap(int(w[0].getFd(d))) | (u64(1) << 32);
    if wlcPoll(mem.addr(pfd), 1, wait) > 0 {
        w[0].readEvents(d);
    } else {
        w[0].cancelRead(d);
    }
    w[0].dispatchPending(d);
}

fn wlPump(*State s) unsafe {
    let w = wlOf(s);
    let d = w[0].display;
    if w[0].lost { return; }
    if !mem.isNull(w[0].decor) {
        w[0].decorDispatch(w[0].decor, 0);
    } else {
        while w[0].prepareRead(d) != 0 { w[0].dispatchPending(d); }
        w[0].flush(d);
        // struct pollfd { int fd; short events (POLLIN); short revents; }
        var u64 pfd = u64.wrap(int(w[0].getFd(d))) | (u64(1) << 32);
        if wlcPoll(mem.addr(pfd), 1, 0) > 0 {
            w[0].readEvents(d);
        } else {
            w[0].cancelRead(d);
        }
        w[0].dispatchPending(d);
    }
    wlTextSync(s);
    wlRepeat(s);
    w[0].flush(d);
    if w[0].getError(d) != 0 {
        // the compositor went away or dropped the connection
        w[0].lost = true;
        push(s, Event.Close);
    }
}

fn wlSetTitle(*State s, str title) unsafe {
    let w = wlOf(s);
    if !mem.isNull(w[0].frame) {
        w[0].frameSetTitle(w[0].frame, title.cstr());
    } else {
        w[0].marshal(w[0].toplevel, 2, wlNone(), wlV(w, w[0].toplevel), 0, title);
    }
    w[0].flush(w[0].display);
}

fn wlNative(*State s) : Native unsafe {
    let w = wlOf(s);
    w[0].handedOff = true;
    Native { kind: NATIVE_WAYLAND, display: w[0].display, window: w[0].surface }
}

fn wlClose(*State s) unsafe {
    let w = wlOf(s);
    if mem.isNull(w[0].display) { return; }
    wlClipClose(s);
    wlDestroy(w, w[0].lockedPointer);
    wlDestroy(w, w[0].relativePointer);
    wlTakeC(ref w[0].preeditText);
    wlTakeC(ref w[0].commitText);
    wlDestroy(w, w[0].textInput);
    if !mem.isNull(w[0].frame) {
        w[0].frameUnref(w[0].frame);
        w[0].decorUnref(w[0].decor);
    }
    wlDestroy(w, w[0].decoration);
    wlDestroy(w, w[0].toplevel);
    wlDestroy(w, w[0].xdgSurface);
    wlDestroy(w, w[0].surface);
    wlDestroy(w, w[0].buffer);
    wlDestroy(w, w[0].cursorSurface);
    if !mem.isNull(w[0].xkbState) { w[0].stateUnref(w[0].xkbState); }
    if !mem.isNull(w[0].keymap) { w[0].keymapUnref(w[0].keymap); }
    if !mem.isNull(w[0].xkbContext) { w[0].contextUnref(w[0].xkbContext); }
    w[0].flush(w[0].display);
    // the connection's end frees the rest (seat, pointer, globals) on the
    // compositor's side; wlFree disconnects
}
