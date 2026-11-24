// window on Linux: native Wayland (wayland_linux.bi: xdg-shell through
// libwayland-client) where the session has a Wayland compositor, else X11
// (x11_linux.bi: libxcb). Both libraries are loaded at run time, so a
// program that imports window starts anywhere and reports NoDisplay when
// there is neither.
//
// Choice: Wayland when WAYLAND_DISPLAY is set and libwayland-client loads
// and connects; X11 otherwise. BISMUTH_WINDOW=x11 or BISMUTH_WINDOW=wayland
// forces one (as SDL_VIDEODRIVER does).

import std.os;

struct Sys {
    bool wayland;
    X11 x;
    *Wl wl;          // the Wayland state, calloc'd (null on X11)
    Compose compose; // dead keys and compose sequences: compose_linux.bi
}

fn sysZero() : Sys unsafe { Sys { wayland: false, x: x11Zero(), wl: mem.null<Wl>(), compose: composeZero() } }

fn sysOpen(*State s, Options o) : void ! WindowError unsafe {
    let want = os.env("BISMUTH_WINDOW") ?? "";
    if want == "x11" { return x11Open(s, o); }
    if want == "wayland" || (os.env("WAYLAND_DISPLAY") ?? "") != "" {
        match wlOpen(s, o) {
            Ok => {
                s[0].sys.wayland = true;
                return;
            },
            Err(e) => {
                wlFree(s);
                // no compositor or no libwayland: X11 (XWayland) may still
                // be there, unless Wayland was asked for
                if want == "wayland" { return e; }
                match e {
                    NoDisplay(why) => {},
                    Failed(why) => { return e; },
                }
            },
        }
    }
    x11Open(s, o)
}

fn sysPump(*State s) unsafe {
    if s[0].sys.wayland { wlPump(s); } else { x11Pump(s); }
}

fn sysSetTitle(*State s, str title) unsafe {
    if s[0].sys.wayland { wlSetTitle(s, title); } else { x11SetTitle(s, title); }
}

fn sysSetCursor(*State s, Cursor c) unsafe {
    if s[0].sys.wayland { wlSetCursor(s, c); } else { x11SetCursor(s, c); }
}

fn sysSetClipboard(*State s, str text) unsafe {
    if s[0].sys.wayland { wlSetClipboard(s, text); } else { x11SetClipboard(s, text); }
}

fn sysClipboard(*State s) : str? unsafe {
    if s[0].sys.wayland { return wlClipboard(s); }
    x11Clipboard(s)
}

// sysTextInput: Wayland enables its input method from the pump
// (wlTextSync); X11 tells IBus (ibus_linux.bi). A compose sequence in
// progress ends when text input does.
fn sysTextInput(*State s, bool on) unsafe {
    if !on { composeResetState(s, mem.addr(s[0].sys.compose)); }
    if !s[0].sys.wayland { ibusFocus(s, on && s[0].sys.x.focused); }
}

fn sysTextRect(*State s) unsafe {
    if s[0].sys.wayland { wlTextRect(s); } else { ibusRect(s); }
}

fn sysNative(*State s) : Native unsafe {
    if s[0].sys.wayland { return wlNative(s); }
    x11Native(s)
}

fn sysClose(*State s) unsafe {
    if s[0].sys.wayland {
        wlClose(s);
        wlFree(s);
    } else {
        x11Close(s);
    }
    composeFree(mem.addr(s[0].sys.compose));
}
