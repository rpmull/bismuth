// window on Linux, X11: the clipboard, which is the CLIPBOARD selection
// (ICCCM). Setting it makes the window the selection's owner; the window
// then answers other clients' SelectionRequest events from its pump, with
// TARGETS, UTF8_STRING, STRING or TEXT. Reading it asks the owner to
// convert the selection to UTF8_STRING into a property on the window and
// waits (a second at most, pumping the window's other events meanwhile)
// for the SelectionNotify; large texts sent INCR, in pieces, are read too.
// While the window owns the selection, reading it returns the window's
// own text without a round trip. The selection goes with the window: X has
// no clipboard that outlives its owner unless a clipboard manager runs.

import std.interop.dl;

type XcbSetOwner = extern c fn(*u8, u32, u32, u32) : u32;
type XcbConvert = extern c fn(*u8, u32, u32, u32, u32, u32) : u32;
type XcbGetProperty = extern c fn(*u8, u8, u32, u32, u32, u32, u32) : u32;
type XcbSendEvent = extern c fn(*u8, u8, u32, u32, *u8) : u32;
type XcbGetFd = extern c fn(*u8) : i32;
type XcbGetOwner = extern c fn(*u8, u32) : u32;

// XClip is the clipboard half of an X11 window's state.
struct XClip {
    bool ready;             // the atoms and functions below are loaded
    u32 atomClipboard;
    u32 atomTargets;
    u32 atomText;
    u32 atomIncr;
    u32 atomProperty;       // where conversions to this window land
    XcbSetOwner setOwner;
    XcbConvert convert;
    XcbGetProperty getProperty;
    XcbInternAtomReply getPropertyReply;
    XcbSendEvent sendEvent;
    XcbGetFd getFd;
    XcbGetOwner getOwner;
    XcbInternAtomReply getOwnerReply;
    bool owned;             // the window owns CLIPBOARD
    str text;               // what it holds then
}

fn xclipZero() : XClip unsafe {
    let n = mem.null<u8>();
    XClip {
        ready: false, atomClipboard: 0, atomTargets: 0, atomText: 0, atomIncr: 0, atomProperty: 0,
        setOwner: core.bitcast<XcbSetOwner>(n),
        convert: core.bitcast<XcbConvert>(n),
        getProperty: core.bitcast<XcbGetProperty>(n),
        getPropertyReply: core.bitcast<XcbInternAtomReply>(n),
        sendEvent: core.bitcast<XcbSendEvent>(n),
        getFd: core.bitcast<XcbGetFd>(n),
        getOwner: core.bitcast<XcbGetOwner>(n),
        getOwnerReply: core.bitcast<XcbInternAtomReply>(n),
        owned: false, text: "",
    }
}

// xclip loads the clipboard's atoms and functions on first use.
fn xclip(*State s) : *XClip unsafe {
    let c = mem.addr(s[0].sys.x.clip);
    if c[0].ready { return c; }
    let x = s[0].sys.x;
    let lib = dl.Lib { handle: x.lib };
    let intern = core.bitcast<XcbInternAtom>(lib.sym("xcb_intern_atom"));
    let reply = core.bitcast<XcbInternAtomReply>(lib.sym("xcb_intern_atom_reply"));
    c[0].atomClipboard = atom(x.conn, intern, reply, "CLIPBOARD");
    c[0].atomTargets = atom(x.conn, intern, reply, "TARGETS");
    c[0].atomText = atom(x.conn, intern, reply, "TEXT");
    c[0].atomIncr = atom(x.conn, intern, reply, "INCR");
    c[0].atomProperty = atom(x.conn, intern, reply, "BISMUTH_CLIPBOARD");
    c[0].setOwner = core.bitcast<XcbSetOwner>(lib.sym("xcb_set_selection_owner"));
    c[0].convert = core.bitcast<XcbConvert>(lib.sym("xcb_convert_selection"));
    c[0].getProperty = core.bitcast<XcbGetProperty>(lib.sym("xcb_get_property"));
    c[0].getPropertyReply = core.bitcast<XcbInternAtomReply>(lib.sym("xcb_get_property_reply"));
    c[0].sendEvent = core.bitcast<XcbSendEvent>(lib.sym("xcb_send_event"));
    c[0].getFd = core.bitcast<XcbGetFd>(lib.sym("xcb_get_file_descriptor"));
    c[0].getOwner = core.bitcast<XcbGetOwner>(lib.sym("xcb_get_selection_owner"));
    c[0].getOwnerReply = core.bitcast<XcbInternAtomReply>(lib.sym("xcb_get_selection_owner_reply"));
    c[0].ready = true;
    c
}

fn x11SetClipboard(*State s, str text) unsafe {
    let c = xclip(s);
    let x = s[0].sys.x;
    c[0].text = text;
    c[0].owned = true;
    c[0].setOwner(x.conn, x.win, c[0].atomClipboard, x.lastTime);
    x.flush(x.conn);
}

fn x11Clipboard(*State s) : str? unsafe {
    let c = xclip(s);
    let x = s[0].sys.x;
    if c[0].atomClipboard == 0 || x.atomUtf8 == 0 { return null; }
    // who owns it now (a SelectionClear may not have been read yet)
    let r = c[0].getOwnerReply(x.conn, c[0].getOwner(x.conn, c[0].atomClipboard), mem.null<u8>());
    if mem.isNull(r) { return null; }
    let owner = u32At(r, 8);
    cFree(r);
    if owner == 0 {
        c[0].owned = false;
        return null;
    }
    if owner == x.win && c[0].owned { return c[0].text; }
    c[0].owned = false;
    c[0].convert(x.conn, x.win, c[0].atomClipboard, x.atomUtf8, c[0].atomProperty, x.lastTime);
    x.flush(x.conn);
    // the SelectionNotify, then the property (or, for INCR, its pieces)
    let deadline = core.nowNanos() + 1000000000;
    var incr = false;
    var buf = List<u8>();
    while core.nowNanos() < deadline {
        let e = nextXEvent(s);
        if mem.isNull(e) {
            x11ClipWait(s, deadline);
            continue;
        }
        let kind = int(e[0]) & 127;
        if kind == 31 && u32At(e, 8) == x.win && u32At(e, 12) == c[0].atomClipboard {
            let prop = u32At(e, 20);
            cFree(e);
            if prop == 0 { return null; }    // the owner can't give text
            let (typ, done) = x11ClipRead(s, ref buf);
            if typ == c[0].atomIncr {
                // the pieces follow as PropertyNotify(NewValue) events; the
                // delete above asked for the first
                incr = true;
                buf = List<u8>();
                continue;
            }
            return utf8Text(buf);
        }
        if kind == 28 && incr && u32At(e, 4) == x.win && u32At(e, 8) == c[0].atomProperty && e[16] == 0 {
            cFree(e);
            let before = buf.len();
            x11ClipRead(s, ref buf);
            if buf.len() == before { return utf8Text(buf); }   // an empty piece ends it
            continue;
        }
        handleXEvent(s, e);
        cFree(e);
    }
    null
}

// x11ClipWait waits until the connection has something to read, 50 ms
// at most, or until the deadline.
fn x11ClipWait(*State s, int deadline) unsafe {
    let left = (deadline - core.nowNanos()) / 1000000;
    if left <= 0 { return; }
    let fd = s[0].sys.x.clip.getFd(s[0].sys.x.conn);
    // struct pollfd { int fd; short events (POLLIN); short revents; }
    var u64 pfd = u64.wrap(int(fd)) | (u64(1) << 32);
    wlcPoll(mem.addr(pfd), 1, i32(min(left, 50)));
}

// x11ClipRead reads and deletes the conversion property, adding its bytes
// to buf; it returns the property's type and whether it was there.
fn x11ClipRead(*State s, ref List<u8> buf) : (u32, bool) unsafe {
    let x = s[0].sys.x;
    let c = x.clip;
    // delete = 1, any type, up to 64 MB
    let cookie = c.getProperty(x.conn, 1, x.win, c.atomProperty, 0, 0, 16777216);
    let r = c.getPropertyReply(x.conn, cookie, mem.null<u8>());
    if mem.isNull(r) { return (0, false); }
    let format = int(r[1]);
    let typ = u32At(r, 8);
    let n = int(u32At(r, 16)) * (format / 8);
    // xcb_get_property_reply_t is 32 bytes; the value follows
    let v = mem.offset(r, 32);
    var i = 0;
    while i < n {
        ref buf.push(v[i]);
        i += 1;
    }
    cFree(r);
    x.flush(x.conn);
    (typ, true)
}

fn utf8Text(view List<u8> b) : str unsafe {
    if b.len() == 0 { return ""; }
    core.strFromBytes(mem.cast<u8>(b.asSlice().data()), b.len())
}

// x11ClipRequest answers another client's SelectionRequest for the
// selection the window owns.
fn x11ClipRequest(*State s, *u8 e) unsafe {
    let c = xclip(s);
    let x = s[0].sys.x;
    let time = u32At(e, 4);
    let requestor = u32At(e, 12);
    let selection = u32At(e, 16);
    let target = u32At(e, 20);
    var prop = u32At(e, 24);
    if prop == 0 { prop = target; }       // an obsolete client: the target names the property
    let text = c[0].text;
    if !c[0].owned || selection != c[0].atomClipboard {
        prop = 0;
    } else if target == c[0].atomTargets {
        var [5]u32 targets = [c[0].atomTargets, x.atomUtf8, u32(XCB_ATOM_STRING), c[0].atomText, 0];
        x.changeProperty(x.conn, 0, requestor, prop, u32(XCB_ATOM_ATOM), 32, 4, mem.cast<u8>(mem.addr(targets)));
    } else if target == x.atomUtf8 || target == c[0].atomText || target == u32(XCB_ATOM_STRING) {
        let typ = target == c[0].atomText ? x.atomUtf8 : target;
        x.changeProperty(x.conn, 0, requestor, prop, typ, 8, u32.wrap(text.len()), text.cstr());
    } else {
        prop = 0;                         // a target this doesn't convert to
    }
    // xcb_selection_notify_event_t, sent to the requestor
    var [8]u32 ev = [0, 0, 0, 0, 0, 0, 0, 0];
    let p = mem.cast<u8>(mem.addr(ev));
    p[0] = 31;
    let w = mem.cast<u32>(p);
    w[1] = time;
    w[2] = requestor;
    w[3] = selection;
    w[4] = target;
    w[5] = prop;
    c[0].sendEvent(x.conn, 0, requestor, 0, p);
    x.flush(x.conn);
}

// x11ClipClear: another client took the selection.
fn x11ClipClear(*State s, *u8 e) unsafe {
    let c = mem.addr(s[0].sys.x.clip);
    if c[0].ready && u32At(e, 12) == c[0].atomClipboard {
        c[0].owned = false;
        c[0].text = "";
    }
}
