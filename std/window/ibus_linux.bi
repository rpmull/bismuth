// Input methods on X11: an IBus client over D-Bus (std.os.dbus), the way
// GTK's and Qt's IBus modules talk to it, so X11 windows get Preedit and
// composed Text as Wayland, Windows and macOS do. Fcitx 5 answers the
// same protocol. While text input is on, each key goes to the input
// context (ProcessKeyEvent, its keysym, evdev code and modifier state);
// a key it takes types nothing itself, and the input method's
// UpdatePreeditText, HidePreeditText and CommitText signals become
// Preedit and Text. setTextInputRect is SetCursorLocation, in screen
// pixels. Keys it doesn't take type as before (with compose sequences,
// compose_linux.bi).
//
// The bus: IBUS_ADDRESS, else the address ibus-daemon writes under
// $XDG_CONFIG_HOME/ibus/bus/ for this machine and display, else the
// session bus's org.freedesktop.portal.IBus while it has an owner
// (ibus-portal, Fcitx 5).
// BISMUTH_IM=none turns it off. Without any, X11 has no input method.

import std.os;
import std.os.dbus;
import std.io.fs;

const IBUS_NAME = "org.freedesktop.IBus";
const IBUS_PATH = "/org/freedesktop/IBus";
const IBUS_IC = "org.freedesktop.IBus.InputContext";
const IBUS_CAP_PREEDIT = 1;
const IBUS_CAP_FOCUS = 8;
const IBUS_RELEASE = 1073741824;     // 1 << 30

// XIbus is an X11 window's IBus input context. phase: 0 not tried, 1 on,
// -1 none.
struct XIbus {
    int phase;
    dbus.Conn? bus;
    str dest;           // the input context's bus name
    str ic;             // its object path
    bool focused;
}

fn xibusZero() : XIbus { XIbus { phase: 0, bus: null, dest: "", ic: "", focused: false } }

// ibusAddress is ibus-daemon's bus: IBUS_ADDRESS, or its address file for
// this machine and DISPLAY.
fn ibusAddress() : str {
    let env = os.env("IBUS_ADDRESS") ?? "";
    if env != "" { return env; }
    let machine = (fs.readText("/etc/machine-id").or(fs.readText("/var/lib/dbus/machine-id").or(""))).trim();
    if machine == "" { return ""; }
    // DISPLAY is [host]:number[.screen]; the file is <machine>-<host or unix>-<number>
    let display = os.env("DISPLAY") ?? "";
    let colon = display.rfind(":");
    if colon == null { return ""; }
    var host = display.sub(0, colon);
    if host == "" { host = "unix"; }
    var num = display.sub(colon + 1, display.len());
    let dot = num.find(".");
    if dot != null { num = num.sub(0, dot); }
    var dir = os.env("XDG_CONFIG_HOME") ?? "";
    if dir == "" { dir = "{os.env("HOME") ?? ""}/.config"; }
    let text = fs.readText("{dir}/ibus/bus/{machine}-{host}-{num}").or("");
    for line in text.lines() {
        if line.startsWith("IBUS_ADDRESS=") { return line.sub(13, line.len()).trim(); }
    }
    ""
}

// ibusStart connects and makes the input context, the first time text
// input is turned on.
fn ibusStart(*State s) unsafe {
    let ib = mem.addr(s[0].sys.x.ibus);
    if ib[0].phase != 0 { return; }
    ib[0].phase = -1;
    if (os.env("BISMUTH_IM") ?? "") == "none" { return; }
    let addr = ibusAddress();
    var dbus.Conn? conn = null;
    var dest = IBUS_NAME;
    var iface = IBUS_NAME;
    if addr != "" {
        match await dbus.connect(addr, dbus.Options { timeout: 1.s }) {
            Ok(c) => { conn = c; },
            Err(e) => {},
        }
    }
    if conn == null {
        // the portal on the session bus, when something already serves it
        // (asking it by name could start an input method nobody runs)
        let se = match await dbus.session(dbus.Options { timeout: 1.s }) {
            Ok(c) => c,
            Err(e) => { return; },
        };
        if (await se.nameOwner("org.freedesktop.portal.IBus")).isErr() {
            se.close();
            return;
        }
        conn = se;
        dest = "org.freedesktop.portal.IBus";
        iface = "org.freedesktop.IBus.Portal";
    }
    let c = conn ?? panic("unreachable");
    let r = match await c.callMethod(dest, IBUS_PATH, iface, "CreateInputContext", [dbus.Value.Str("bismuth")], 1.s) {
        Ok(r) => r,
        Err(e) => {
            c.close();
            return;
        },
    };
    let path = r.len() > 0 ? r[0].asStr() ?? "" : "";
    if path == "" {
        c.close();
        return;
    }
    // the input context's signals come from its owner, to this connection
    if (await c.addMatch(dbus.Match { iface: IBUS_IC, path: path })).isErr() {}
    if (await c.callMethod(dest, path, IBUS_IC, "SetCapabilities", [dbus.Value.Uint32(u32(IBUS_CAP_PREEDIT | IBUS_CAP_FOCUS))], 1.s)).isErr() {}
    ib[0].bus = c;
    ib[0].dest = dest;
    ib[0].ic = path;
    ib[0].phase = 1;
}

fn ibusCall(*State s, str member, List<dbus.Value> args = []) unsafe {
    let ib = mem.addr(s[0].sys.x.ibus);
    let b = ib[0].bus;
    if ib[0].phase != 1 || b == null { return; }
    var m = dbus.methodCall(ib[0].dest, ib[0].ic, IBUS_IC, member, args);
    m.flags = u8(dbus.NO_REPLY_EXPECTED);
    if (await b.send(m)).isErr() { ibusOff(s); }
}

fn ibusOff(*State s) unsafe {
    let ib = mem.addr(s[0].sys.x.ibus);
    let b = ib[0].bus;
    if b != null { b.close(); }
    ib[0].bus = null;
    ib[0].phase = -1;
}

// ibusFocus tells the input method whether the window takes text now:
// text input on and the window focused.
fn ibusFocus(*State s, bool on) unsafe {
    if on { ibusStart(s); }
    let ib = mem.addr(s[0].sys.x.ibus);
    if ib[0].phase != 1 || ib[0].focused == on { return; }
    ib[0].focused = on;
    if on {
        ibusCall(s, "FocusIn");
        ibusRect(s);
    } else {
        ibusCall(s, "Reset");
        ibusCall(s, "FocusOut");
    }
}

// ibusRect places the candidate window at w.setTextInputRect's box.
fn ibusRect(*State s) unsafe {
    let ib = mem.addr(s[0].sys.x.ibus);
    if ib[0].phase != 1 || !ib[0].focused { return; }
    let (ox, oy) = x11Origin(s);
    let r = s[0].textRect;
    ibusCall(s, "SetCursorLocation", [dbus.Value.Int32(i32.wrap(ox + r[0])), dbus.Value.Int32(i32.wrap(oy + r[1])),
        dbus.Value.Int32(i32.wrap(r[2])), dbus.Value.Int32(i32.wrap(r[3]))]);
}

// ibusKey offers a key event to the input method, which reports whether
// it took it; what it does about it arrives as signals (ibusPump).
fn ibusKey(*State s, u32 keysym, int keycode, int state, bool press) : bool unsafe {
    let ib = mem.addr(s[0].sys.x.ibus);
    let b = ib[0].bus;
    if ib[0].phase != 1 || !ib[0].focused || b == null { return false; }
    let mods = u32.wrap(state | (press ? 0 : IBUS_RELEASE));
    let List<dbus.Value> args = [dbus.Value.Uint32(keysym), dbus.Value.Uint32(u32.wrap(keycode - 8)), dbus.Value.Uint32(mods)];
    let handled = match await b.callMethod(ib[0].dest, ib[0].ic, IBUS_IC, "ProcessKeyEvent", args, 500.ms) {
        Ok(r) => r.len() > 0 && (r[0].asBool() ?? false),
        Err(e) => {
            match e {
                Timeout => {},
                _ => ibusOff(s),
            }
            false
        },
    };
    ibusPump(s);
    handled
}

// ibusText is an IBusText's string: the struct ("IBusText", a{sv}, s, v).
fn ibusText(view dbus.Value v) : str {
    let f = v.inner().items();
    f.len() >= 3 ? f[2].asStr() ?? "" : ""
}

// ibusPump turns the input context's signals into events.
fn ibusPump(*State s) unsafe {
    let ib = mem.addr(s[0].sys.x.ibus);
    let b0 = ib[0].bus;
    if ib[0].phase != 1 || b0 == null { return; }
    let b = b0;
    loop {
        let m = match await b.receive(1.ns) {
            Ok(m) => m,
            Err(e) => {
                match e {
                    Timeout => {},
                    _ => ibusOff(s),
                }
                return;
            },
        };
        if !m.isSignal() || m.iface != IBUS_IC { continue; }
        match m.member {
            "CommitText" => {
                if m.body.len() > 0 {
                    pushPreedit(s, "", 0);
                    pushText(s, ibusText(m.body[0]));
                }
            },
            "UpdatePreeditText" => {
                if m.body.len() >= 3 {
                    let t = ibusText(m.body[0]);
                    let visible = m.body[2].asBool() ?? true;
                    // the cursor is in characters; Preedit's caret in bytes
                    let cur = m.body[1].asInt() ?? 0;
                    var at = 0;
                    var k = 0;
                    while at < t.len() && k < cur {
                        at += 1;
                        while at < t.len() && (t.byteAt(at) & 192) == 128 { at += 1; }
                        k += 1;
                    }
                    pushPreedit(s, visible ? t : "", at);
                }
            },
            "HidePreeditText" => pushPreedit(s, "", 0),
            "ForwardKeyEvent" => {
                // a key the input method gives back: type it as it is
                if m.body.len() >= 3 && ((m.body[2].asU32() ?? 0) & u32(IBUS_RELEASE)) == 0 {
                    let t = x11Keymap(s);
                    let cp = keysymChar(t, m.body[0].asU32() ?? 0);
                    if cp >= 32 && cp != 127 && !(cp >= 128 && cp < 160) {
                        var sb = StrBuf.new();
                        ref sb.writeChar(char(u32(cp)));
                        pushText(s, ref sb.take());
                    }
                }
            },
            _ => {},
        }
    }
}

fn ibusClose(*State s) unsafe {
    let ib = mem.addr(s[0].sys.x.ibus);
    if ib[0].phase == 1 {
        let b = ib[0].bus;
        if b != null {
            if (await b.callMethod(ib[0].dest, ib[0].ic, IBUS_IC, "Destroy", [], 200.ms)).isErr() {}
        }
    }
    ibusOff(s);
}
