// Dead keys and compose sequences on Linux, for X11 and Wayland windows
// with no input method taking the keys: libxkbcommon's compose tables
// (the locale's Compose file, as Xlib and GTK read it). Each key press's
// keysym is fed to the compose state; a dead key or a Multi_key sequence
// in progress types nothing (and shows as Preedit, the sequence so far),
// a finished one types its result, and a key that breaks the sequence is
// dropped with it. Loaded at run time with libxkbcommon; without it, or
// without a Compose file for the locale, keys type as they are.

import std.os;
import std.interop.dl;

type XkbComposeContextNew = extern c fn(i32) : *u8;
type XkbComposeTableNew = extern c fn(*u8, *u8, i32) : *u8;
type XkbComposeStateNew = extern c fn(*u8, i32) : *u8;
type XkbComposeFeed = extern c fn(*u8, u32) : i32;
type XkbComposeStatus = extern c fn(*u8) : i32;
type XkbComposeUtf8 = extern c fn(*u8, *u8, u64) : i32;
type XkbComposeReset = extern c fn(*u8);
type XkbComposeUnref = extern c fn(*u8);

// Compose is one window's compose state (calloc'd parts, so copies of the
// window state stay cheap). tried: the table was looked for.
struct Compose {
    bool tried;
    *u8 ctx;
    *u8 table;
    *u8 state;
    XkbComposeFeed feed;
    XkbComposeStatus status;
    XkbComposeUtf8 utf8;
    XkbComposeReset reset;
    XkbComposeUnref stateUnref;
    XkbComposeUnref tableUnref;
    XkbComposeUnref ctxUnref;
    str pending;        // what the sequence so far shows as (Preedit)
}

fn composeZero() : Compose unsafe {
    let n = mem.null<u8>();
    Compose {
        tried: false, ctx: n, table: n, state: n,
        feed: core.bitcast<XkbComposeFeed>(n), status: core.bitcast<XkbComposeStatus>(n),
        utf8: core.bitcast<XkbComposeUtf8>(n), reset: core.bitcast<XkbComposeReset>(n),
        stateUnref: core.bitcast<XkbComposeUnref>(n), tableUnref: core.bitcast<XkbComposeUnref>(n),
        ctxUnref: core.bitcast<XkbComposeUnref>(n), pending: "",
    }
}

// composeLocale is the locale whose Compose file applies: LC_ALL, else
// LC_CTYPE, else LANG, else C (which libxkbcommon reads as en_US.UTF-8).
fn composeLocale() : str {
    for name in ["LC_ALL", "LC_CTYPE", "LANG"] {
        let v = os.env(name) ?? "";
        if v != "" { return v; }
    }
    "C"
}

// composeLoad finds the compose table, once.
fn composeLoad(*Compose c) unsafe {
    if c[0].tried { return; }
    c[0].tried = true;
    let maybe = dl.open("libxkbcommon.so.0");
    if maybe == null { return; }
    let lib = maybe;
    if !lib.has("xkb_compose_table_new_from_locale") { return; }
    let ctxNew = core.bitcast<XkbComposeContextNew>(lib.sym("xkb_context_new"));
    let tableNew = core.bitcast<XkbComposeTableNew>(lib.sym("xkb_compose_table_new_from_locale"));
    let stateNew = core.bitcast<XkbComposeStateNew>(lib.sym("xkb_compose_state_new"));
    c[0].feed = core.bitcast<XkbComposeFeed>(lib.sym("xkb_compose_state_feed"));
    c[0].status = core.bitcast<XkbComposeStatus>(lib.sym("xkb_compose_state_get_status"));
    c[0].utf8 = core.bitcast<XkbComposeUtf8>(lib.sym("xkb_compose_state_get_utf8"));
    c[0].reset = core.bitcast<XkbComposeReset>(lib.sym("xkb_compose_state_reset"));
    c[0].stateUnref = core.bitcast<XkbComposeUnref>(lib.sym("xkb_compose_state_unref"));
    c[0].tableUnref = core.bitcast<XkbComposeUnref>(lib.sym("xkb_compose_table_unref"));
    c[0].ctxUnref = core.bitcast<XkbComposeUnref>(lib.sym("xkb_context_unref"));
    let ctx = ctxNew(0);
    if mem.isNull(ctx) { return; }
    let table = tableNew(ctx, composeLocale().cstr(), 0);
    if mem.isNull(table) {
        c[0].ctxUnref(ctx);
        return;
    }
    let state = stateNew(table, 0);
    if mem.isNull(state) {
        c[0].tableUnref(table);
        c[0].ctxUnref(ctx);
        return;
    }
    c[0].ctx = ctx;
    c[0].table = table;
    c[0].state = state;
}

// ComposeResult is what a key press's keysym does to the sequence.
enum ComposeResult {
    Pass,               // not part of one: the key types as usual
    Composing,          // a sequence goes on: nothing typed yet
    Done(str text),     // a sequence finished: its text
    Cancelled,          // the key broke a sequence: nothing typed
}

// composeFeed feeds a key press's keysym (and the text it would type
// alone, for the Preedit) to the compose state.
fn composeFeed(*State s, *Compose c, u32 keysym, str alone) : ComposeResult unsafe {
    composeLoad(c);
    if mem.isNull(c[0].state) { return ComposeResult.Pass; }
    if c[0].feed(c[0].state, keysym) == 0 { return ComposeResult.Pass; }    // XKB_COMPOSE_FEED_IGNORED: a modifier
    match int(c[0].status(c[0].state)) {
        1 => {                  // XKB_COMPOSE_COMPOSING
            c[0].pending = "{c[0].pending}{composeShown(keysym, alone)}";
            pushPreedit(s, c[0].pending, c[0].pending.len());
            ComposeResult.Composing
        },
        2 => {                  // XKB_COMPOSE_COMPOSED
            var [64]u8 buf;
            let n = int(c[0].utf8(c[0].state, mem.cast<u8>(mem.addr(buf)), 64));
            c[0].reset(c[0].state);
            composeEnd(s, c);
            if n <= 0 || n >= 64 { return ComposeResult.Cancelled; }
            ComposeResult.Done(core.strFromBytes(mem.cast<u8>(mem.addr(buf)), n))
        },
        3 => {                  // XKB_COMPOSE_CANCELLED
            c[0].reset(c[0].state);
            composeEnd(s, c);
            ComposeResult.Cancelled
        },
        _ => ComposeResult.Pass,
    }
}

fn composeEnd(*State s, *Compose c) unsafe {
    if c[0].pending != "" {
        c[0].pending = "";
        pushPreedit(s, "", 0);
    }
}

// composeShown is how a key of a sequence shows in the Preedit: its text,
// or for a dead key the accent it puts on, or · for Multi_key.
fn composeShown(u32 keysym, str alone) : str {
    if alone != "" { return alone; }
    match int(keysym) {
        65104 => "`",           // dead_grave
        65105 => "´",           // dead_acute
        65106 => "^",           // dead_circumflex
        65107 => "~",           // dead_tilde
        65108 => "¯",           // dead_macron
        65109 => "˘",           // dead_breve
        65110 => "˙",           // dead_abovedot
        65111 => "¨",           // dead_diaeresis
        65112 => "˚",           // dead_abovering
        65113 => "˝",           // dead_doubleacute
        65114 => "ˇ",           // dead_caron
        65115 => "¸",           // dead_cedilla
        65116 => "˛",           // dead_ogonek
        65312 => "·",           // Multi_key
        _ => "·",
    }
}

// composeResetState forgets a sequence in progress (text input off, focus lost).
fn composeResetState(*State s, *Compose c) unsafe {
    if mem.isNull(c[0].state) { return; }
    c[0].reset(c[0].state);
    composeEnd(s, c);
}

fn composeFree(*Compose c) unsafe {
    if !mem.isNull(c[0].state) { c[0].stateUnref(c[0].state); }
    if !mem.isNull(c[0].table) { c[0].tableUnref(c[0].table); }
    if !mem.isNull(c[0].ctx) { c[0].ctxUnref(c[0].ctx); }
    c[0].state = mem.null<u8>();
    c[0].table = mem.null<u8>();
    c[0].ctx = mem.null<u8>();
}
