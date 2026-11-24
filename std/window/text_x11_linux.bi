// window on Linux, X11: Text events from the core keyboard mapping, with
// compose sequences (compose_linux.bi) and an input method over IBus's
// D-Bus protocol when one runs (ibus_linux.bi; no Xlib, so no XIM). A key
// press's keysym is picked from the mapping by the event's modifiers (Shift
// and Caps Lock, AltGr as Mod5 for the third and fourth levels, Num Lock
// for the keypad) and becomes UTF-8 through libxkbcommon's
// xkb_keysym_to_utf32 when that library is there, else for Latin-1,
// Unicode keysyms and the keypad. Ctrl and Alt combinations type nothing.

import std.interop.dl;
import std.os.dbus;

type XcbKbMap = extern c fn(*u8, u8, u8) : u32;
type XcbSetupOf = extern c fn(*u8) : *u8;
type XkbKeysymToUtf32 = extern c fn(u32) : u32;

// XText is the typed-text half of an X11 window's state. The mapping is
// kept in C memory so copies of the X11 state stay cheap.
struct XText {
    bool ready;
    XcbKbMap getMap;
    XcbInternAtomReply getMapReply;
    XkbKeysymToUtf32 toUtf32;      // null without libxkbcommon
    int minKeycode;
    int maxKeycode;
    int per;                       // keysyms per keycode
    *u32 keysyms;                  // (max - min + 1) * per, read on first use
}

fn xtextZero() : XText unsafe {
    let n = mem.null<u8>();
    XText {
        ready: false,
        getMap: core.bitcast<XcbKbMap>(n),
        getMapReply: core.bitcast<XcbInternAtomReply>(n),
        toUtf32: core.bitcast<XkbKeysymToUtf32>(n),
        minKeycode: 0, maxKeycode: 0, per: 0, keysyms: mem.null<u32>(),
    }
}

fn xtext(*State s) : *XText unsafe {
    let t = mem.addr(s[0].sys.x.text);
    if t[0].ready { return t; }
    let x = s[0].sys.x;
    let lib = dl.Lib { handle: x.lib };
    t[0].getMap = core.bitcast<XcbKbMap>(lib.sym("xcb_get_keyboard_mapping"));
    t[0].getMapReply = core.bitcast<XcbInternAtomReply>(lib.sym("xcb_get_keyboard_mapping_reply"));
    let setup = core.bitcast<XcbSetupOf>(lib.sym("xcb_get_setup"))(x.conn);
    // xcb_setup_t: min_keycode and max_keycode at bytes 34 and 35
    t[0].minKeycode = int(setup[34]);
    t[0].maxKeycode = int(setup[35]);
    let xkb = dl.open("libxkbcommon.so.0");
    if xkb != null {
        let k = xkb;
        t[0].toUtf32 = core.bitcast<XkbKeysymToUtf32>(k.sym("xkb_keysym_to_utf32"));
    }
    t[0].ready = true;
    t
}

// x11Keymap reads the keyboard mapping, if it isn't read yet.
fn x11Keymap(*State s) : *XText unsafe {
    let t = xtext(s);
    if !mem.isNull(mem.cast<u8>(t[0].keysyms)) { return t; }
    let conn = s[0].sys.x.conn;
    let first = t[0].minKeycode;
    let count = t[0].maxKeycode - first + 1;
    if count <= 0 { return t; }
    let r = t[0].getMapReply(conn, t[0].getMap(conn, u8.wrap(first), u8.wrap(count)), mem.null<u8>());
    if mem.isNull(r) { return t; }
    // xcb_get_keyboard_mapping_reply_t: keysyms_per_keycode at byte 1, the
    // reply's length in 4-byte words (the keysyms) at 4, the keysyms at 32
    let per = int(r[1]);
    let n = int(mem.cast<u32>(r)[1]);
    let ks = mem.cast<u32>(cMalloc(max(n, 1) * 4));
    memcpy(mem.cast<u8>(ks), mem.offset(r, 32), n * 4);
    cFree(r);
    t[0].per = per;
    t[0].keysyms = ks;
    t
}

// x11KeymapChanged drops the mapping after a MappingNotify; the next key
// reads it again.
fn x11KeymapChanged(*State s) unsafe {
    let t = mem.addr(s[0].sys.x.text);
    if !mem.isNull(mem.cast<u8>(t[0].keysyms)) {
        cFree(mem.cast<u8>(t[0].keysyms));
        t[0].keysyms = mem.null<u32>();
    }
}

fn isKeypadKeysym(u32 k) : bool { k >= 65408 && k <= 65469 }   // XK_KP_Space .. XK_KP_Equal

// upperKeysym is a lowercase Latin-1 letter's capital, for keys that list
// only the lowercase one.
fn upperKeysym(u32 k) : u32 {
    if k >= 97 && k <= 122 { return k - 32; }
    if k >= 224 && k <= 254 && k != 247 { return k - 32; }
    k
}

fn isLetterKeysym(u32 k) : bool { upperKeysym(k) != k || (k >= 65 && k <= 90) || (k >= 192 && k <= 222 && k != 215) }

// keysymFor picks the keysym a key press types under its modifiers.
fn keysymFor(*XText t, int keycode, int state) : u32 unsafe {
    let per = t[0].per;
    if per == 0 || keycode < t[0].minKeycode || keycode > t[0].maxKeycode { return 0; }
    let row = mem.offset(t[0].keysyms, (keycode - t[0].minKeycode) * per);
    let col = (int i) => i < per ? row[i] : u32(0);
    var base = 0;
    if (state & 128) != 0 && col(4) != 0 { base = 4; }     // Mod5: AltGr, the third level
    var lo = col(base);
    var hi = col(base + 1);
    if hi == 0 { hi = upperKeysym(lo); }
    let shift = (state & 1) != 0;
    let lock = (state & 2) != 0;
    let numLock = (state & 16) != 0;
    if numLock && isKeypadKeysym(hi) { return shift ? lo : hi; }
    var upper = shift;
    if lock && isLetterKeysym(lo) { upper = !upper; }
    upper ? hi : lo
}

// keysymChar is a keysym's code point, or 0.
fn keysymChar(*XText t, u32 k) : int unsafe {
    if !mem.isNull(core.bitcast<*u8>(t[0].toUtf32)) { return int(t[0].toUtf32(k)); }
    if (k >= 32 && k <= 126) || (k >= 160 && k <= 255) { return int(k); }
    if k >= 16777216 && k <= 17891327 { return int(k - 16777216); }   // 0x01000000 + code point
    if k >= 65456 && k <= 65465 { return 48 + int(k - 65456); }        // KP_0 .. KP_9
    match int(k) {
        65408 => 32,            // KP_Space
        65450 => 42,            // KP_Multiply
        65451 => 43,            // KP_Add
        65452 => 44,            // KP_Separator
        65453 => 45,            // KP_Subtract
        65454 => 46,            // KP_Decimal
        65455 => 47,            // KP_Divide
        65469 => 61,            // KP_Equal
        _ => 0,
    }
}

// x11KeyPress reports a key press (xcb_key_press_event_t): while text
// input is on, the input method has it first, and a key it takes is its
// own (no KeyDown, as Windows' VK_PROCESSKEY); else KeyDown (a repeat
// when repeat) and the text it types.
fn x11KeyPress(*State s, *u8 e, bool repeat) unsafe {
    let code = int(e[1]);
    if s[0].textInput {
        let state = u16At(e, 28);
        let t = x11Keymap(s);
        if ibusKey(s, keysymFor(t, code, state), code, state, true) { return; }
    }
    if repeat {
        push(s, Event.KeyDown(keyFromEvdev(code - 8), true, max(code - 8, 0)));
    } else {
        pushKey(s, code - 8, true);
    }
    x11Text(s, e);
}

// x11KeyRelease tells the input method of a key release, without waiting.
fn x11KeyRelease(*State s, *u8 e) unsafe {
    let ib = s[0].sys.x.ibus;
    if !s[0].textInput || ib.phase != 1 || !ib.focused { return; }
    let state = u16At(e, 28);
    let t = x11Keymap(s);
    let code = int(e[1]);
    ibusCall(s, "ProcessKeyEvent", [dbus.Value.Uint32(keysymFor(t, code, state)), dbus.Value.Uint32(u32.wrap(code - 8)), dbus.Value.Uint32(u32.wrap(state | IBUS_RELEASE))]);
}

// x11Text reports the text a key press types, through compose sequences
// (dead keys, Multi_key: compose_linux.bi).
fn x11Text(*State s, *u8 e) unsafe {
    if !s[0].textInput { return; }
    let state = u16At(e, 28);
    if (state & 12) != 0 { return; }       // Ctrl or Alt (Mod1): a shortcut, not text
    let t = x11Keymap(s);
    let ks = keysymFor(t, int(e[1]), state);
    let cp = keysymChar(t, ks);
    var alone = "";
    if cp >= 32 && cp != 127 && !(cp >= 128 && cp < 160) {
        var b = StrBuf.new();
        ref b.writeChar(char(u32(cp)));
        alone = ref b.take();
    }
    match composeFeed(s, mem.addr(s[0].sys.compose), ks, alone) {
        Done(text) => pushText(s, text),
        Pass => if alone != "" { pushText(s, alone); },
        _ => {},
    }
}

fn x11TextClose(*State s) unsafe { x11KeymapChanged(s); }
