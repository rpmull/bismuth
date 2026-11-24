// window on Linux, Wayland: the clipboard, through the core protocol's
// wl_data_device_manager (whose interface tables libwayland-client
// exports). Setting it makes a wl_data_source offering UTF-8 text and
// sets it as the seat's selection with the serial of the last input event
// (the compositor ignores a selection set without input); the window
// writes the text to the pipe each `send` event hands it, from its pump.
// The selection from other clients arrives as a wl_data_offer while the
// window has keyboard focus; reading it asks that offer for the best text
// type into a pipe and reads it (a second at most). While the window owns
// the selection, reading returns its own text.

import std.interop.dl;

@cname("pipe2") extern c fn wlcPipe2(*i32 fds, i32 flags) : i32;
@cname("read") extern c fn wlcRead(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn wlcWrite(i32 fd, *u8 buf, int n) : int;
@cname("signal") extern c fn wlcSignal(i32 sig, *u8 handler) : *u8;

// WlClip is the clipboard half of a Wayland window's state (zeroed with
// the rest of Wl).
struct WlClip {
    *WlInterface ifManager;
    *WlInterface ifDevice;
    *WlInterface ifSource;
    *WlInterface ifOffer;
    *u8 manager;
    *u8 device;
    *u8 source;          // ours, while it is the selection
    *u8 text;            // its bytes (C heap)
    int textLen;
    bool owned;
    *u8 offer;           // the selection, from another client (or null)
    int offerMime;       // the best text type it has: an index into wlClipMimes, + 1
    *u8 newOffer;        // the offer being announced (data_offer, then offer events)
    int newOfferMime;
    u32 serial;          // the last input event's serial
}

// the text types, best first
fn wlClipMime(int i) : str {
    match i {
        1 => "text/plain;charset=utf-8",
        2 => "UTF8_STRING",
        3 => "text/plain",
        4 => "STRING",
        5 => "TEXT",
        _ => "",
    }
}

const WL_CLIP_MIMES = 5;

// wlClipBind binds the data device manager from the registry.
fn wlClipBind(*State s, *u8 registry, u32 name, u32 version) unsafe {
    let w = wlOf(s);
    let c = mem.addr(w[0].clip);
    let lib = dl.Lib { handle: w[0].lib };
    c[0].ifManager = mem.cast<WlInterface>(lib.sym("wl_data_device_manager_interface"));
    c[0].ifDevice = mem.cast<WlInterface>(lib.sym("wl_data_device_interface"));
    c[0].ifSource = mem.cast<WlInterface>(lib.sym("wl_data_source_interface"));
    c[0].ifOffer = mem.cast<WlInterface>(lib.sym("wl_data_offer_interface"));
    if mem.isNull(c[0].ifManager) || mem.isNull(c[0].ifDevice) || mem.isNull(c[0].ifSource) || mem.isNull(c[0].ifOffer) { return; }
    c[0].manager = wlBind(w, registry, name, c[0].ifManager, version < 3 ? version : 3);
}

// wlClipDevice gets the seat's data device, once the seat and the manager
// are bound.
fn wlClipDevice(*State s) unsafe {
    let w = wlOf(s);
    let c = mem.addr(w[0].clip);
    if mem.isNull(c[0].manager) || mem.isNull(w[0].seat) || !mem.isNull(c[0].device) { return; }
    c[0].device = w[0].marshal(c[0].manager, 1, c[0].ifDevice, wlV(w, c[0].manager), 0, mem.null<u8>(), w[0].seat);
    let l = core.static<[6]*u8>("window.wl.datadevice");
    l[0][0] = core.fnAddr(bicWlDataOffer);
    l[0][1] = core.fnAddr(bicWlDataEnter);
    l[0][2] = core.fnAddr(bicWlDataLeave);
    l[0][3] = core.fnAddr(bicWlDataMotion);
    l[0][4] = core.fnAddr(bicWlDataDrop);
    l[0][5] = core.fnAddr(bicWlDataSelection);
    w[0].addListener(c[0].device, mem.cast<u8>(l), mem.cast<u8>(s));
}

// wlClipSerial notes an input event's serial, which set_selection needs.
fn wlClipSerial(*State s, u32 serial) unsafe { wlOf(s)[0].clip.serial = serial; }

fn wlOfferDestroy(*Wl w, *u8 offer) unsafe {
    if mem.isNull(offer) { return; }
    w[0].marshal(offer, 2, wlNone(), wlV(w, offer), u32(WL_MARSHAL_FLAG_DESTROY));   // wl_data_offer.destroy
}

export c fn bicWlDataOffer(*u8 data, *u8 dev, *u8 offer) unsafe {
    let w = wlOf(wlState(data));
    let c = mem.addr(w[0].clip);
    // an offer announced and never made the selection (a drag) goes
    if !mem.isNull(c[0].newOffer) && c[0].newOffer != c[0].offer { wlOfferDestroy(w, c[0].newOffer); }
    c[0].newOffer = offer;
    c[0].newOfferMime = 0;
    let l = core.static<[3]*u8>("window.wl.dataoffer");
    l[0][0] = core.fnAddr(bicWlOfferMime);
    l[0][1] = core.fnAddr(bicWlOfferSourceActions);
    l[0][2] = core.fnAddr(bicWlOfferAction);
    w[0].addListener(offer, mem.cast<u8>(l), data);
}

export c fn bicWlOfferMime(*u8 data, *u8 offer, *u8 mime) unsafe {
    let w = wlOf(wlState(data));
    let c = mem.addr(w[0].clip);
    if offer != c[0].newOffer { return; }
    let m = core.strFromBytes(mime, core.strlen(mime));
    for i in 1..=WL_CLIP_MIMES {
        if m == wlClipMime(i) && (c[0].newOfferMime == 0 || i < c[0].newOfferMime) { c[0].newOfferMime = i; }
    }
}

export c fn bicWlOfferSourceActions(*u8 data, *u8 offer, u32 actions) {}
export c fn bicWlOfferAction(*u8 data, *u8 offer, u32 action) {}

// drags aren't taken: their offers are dropped as they come
export c fn bicWlDataEnter(*u8 data, *u8 dev, u32 serial, *u8 surface, i32 x, i32 y, *u8 offer) unsafe {
    let w = wlOf(wlState(data));
    let c = mem.addr(w[0].clip);
    if !mem.isNull(offer) && offer != c[0].offer {
        if offer == c[0].newOffer { c[0].newOffer = mem.null<u8>(); }
        wlOfferDestroy(w, offer);
    }
}

export c fn bicWlDataLeave(*u8 data, *u8 dev) {}
export c fn bicWlDataMotion(*u8 data, *u8 dev, u32 time, i32 x, i32 y) {}
export c fn bicWlDataDrop(*u8 data, *u8 dev) {}

export c fn bicWlDataSelection(*u8 data, *u8 dev, *u8 offer) unsafe {
    let w = wlOf(wlState(data));
    let c = mem.addr(w[0].clip);
    if !mem.isNull(c[0].offer) && c[0].offer != offer { wlOfferDestroy(w, c[0].offer); }
    c[0].offer = offer;
    c[0].offerMime = 0;
    if !mem.isNull(offer) && offer == c[0].newOffer {
        c[0].offerMime = c[0].newOfferMime;
        c[0].newOffer = mem.null<u8>();
    }
}

// the data source's events: target, send, cancelled, then three for drags
export c fn bicWlSourceTarget(*u8 data, *u8 src, *u8 mime) {}

export c fn bicWlSourceSend(*u8 data, *u8 src, *u8 mime, i32 fd) unsafe {
    let w = wlOf(wlState(data));
    let c = mem.addr(w[0].clip);
    if src == c[0].source && c[0].textLen > 0 {
        // a reader that goes away early must not raise SIGPIPE: ignore it
        // (SIG_IGN) meanwhile, keeping a handler someone installed
        let old = wlcSignal(13, mem.offset(mem.null<u8>(), 1));
        var off = 0;
        while off < c[0].textLen {
            let n = wlcWrite(fd, mem.offset(c[0].text, off), c[0].textLen - off);
            if n <= 0 { break; }
            off += n;
        }
        wlcSignal(13, old);
    }
    wlcClose(fd);
}

export c fn bicWlSourceCancelled(*u8 data, *u8 src) unsafe {
    let w = wlOf(wlState(data));
    let c = mem.addr(w[0].clip);
    if src == c[0].source {
        c[0].source = mem.null<u8>();
        c[0].owned = false;
    }
    w[0].marshal(src, 1, wlNone(), wlV(w, src), u32(WL_MARSHAL_FLAG_DESTROY));   // wl_data_source.destroy
}

export c fn bicWlSourceDndDrop(*u8 data, *u8 src) {}
export c fn bicWlSourceDndFinished(*u8 data, *u8 src) {}
export c fn bicWlSourceAction(*u8 data, *u8 src, u32 action) {}

fn wlSetClipboard(*State s, str text) unsafe {
    let w = wlOf(s);
    let c = mem.addr(w[0].clip);
    if !mem.isNull(c[0].text) { cFree(c[0].text); }
    c[0].text = cMalloc(max(text.len(), 1));
    memcpy(c[0].text, text.cstr(), text.len());
    c[0].textLen = text.len();
    c[0].owned = true;
    if mem.isNull(c[0].device) { return; }      // no data device: the text stays in this window
    let m = w[0].marshal;
    if !mem.isNull(c[0].source) {
        m(c[0].source, 1, wlNone(), wlV(w, c[0].source), u32(WL_MARSHAL_FLAG_DESTROY));
    }
    let src = m(c[0].manager, 0, c[0].ifSource, wlV(w, c[0].manager), 0, mem.null<u8>());
    let l = core.static<[6]*u8>("window.wl.datasource");
    l[0][0] = core.fnAddr(bicWlSourceTarget);
    l[0][1] = core.fnAddr(bicWlSourceSend);
    l[0][2] = core.fnAddr(bicWlSourceCancelled);
    l[0][3] = core.fnAddr(bicWlSourceDndDrop);
    l[0][4] = core.fnAddr(bicWlSourceDndFinished);
    l[0][5] = core.fnAddr(bicWlSourceAction);
    w[0].addListener(src, mem.cast<u8>(l), mem.cast<u8>(s));
    let v = wlV(w, src);
    for i in 1..=WL_CLIP_MIMES { m(src, 0, wlNone(), v, 0, wlClipMime(i)); }    // offer
    c[0].source = src;
    m(c[0].device, 1, wlNone(), wlV(w, c[0].device), 0, src, c[0].serial);    // set_selection
    w[0].flush(w[0].display);
}

fn wlClipboard(*State s) : str? unsafe {
    let w = wlOf(s);
    let c = mem.addr(w[0].clip);
    if c[0].owned {
        if c[0].textLen == 0 { return ""; }
        return core.strFromBytes(c[0].text, c[0].textLen);
    }
    // take in what the compositor sent since the last pump: a newer selection
    wlPump(s);
    if mem.isNull(c[0].offer) || c[0].offerMime == 0 { return null; }
    var [2]i32 fds = [0, 0];
    if wlcPipe2(mem.cast<i32>(mem.addr(fds)), 524288) != 0 { return null; }    // O_CLOEXEC
    let offer = c[0].offer;
    w[0].marshal(offer, 1, wlNone(), wlV(w, offer), 0, wlClipMime(c[0].offerMime), fds[1]);   // receive
    w[0].flush(w[0].display);
    wlcClose(fds[1]);
    // the source writes into the pipe and closes it
    var buf = StrBuf.new();
    var [4096]u8 chunk;
    let deadline = core.nowNanos() + 1000000000;
    var ok = false;
    while true {
        let left = (deadline - core.nowNanos()) / 1000000;
        if left <= 0 { break; }
        var u64 pfd = u64.wrap(int(fds[0])) | (u64(1) << 32);
        if wlcPoll(mem.addr(pfd), 1, i32(min(left, 100))) <= 0 { continue; }
        let n = wlcRead(fds[0], mem.cast<u8>(mem.addr(chunk)), 4096);
        if n == 0 {
            ok = true;
            break;
        }
        if n < 0 { break; }
        ref buf.write(core.strFromBytes(mem.cast<u8>(mem.addr(chunk)), n));
    }
    wlcClose(fds[0]);
    if !ok { return null; }
    ref buf.take()
}

fn wlClipClose(*State s) unsafe {
    let w = wlOf(s);
    let c = mem.addr(w[0].clip);
    let m = w[0].marshal;
    if !mem.isNull(c[0].source) { m(c[0].source, 1, wlNone(), wlV(w, c[0].source), u32(WL_MARSHAL_FLAG_DESTROY)); }
    if !mem.isNull(c[0].newOffer) && c[0].newOffer != c[0].offer { wlOfferDestroy(w, c[0].newOffer); }
    wlOfferDestroy(w, c[0].offer);
    if !mem.isNull(c[0].device) {
        if wlV(w, c[0].device) >= 2 {
            m(c[0].device, 2, wlNone(), wlV(w, c[0].device), u32(WL_MARSHAL_FLAG_DESTROY));   // release
        } else {
            w[0].proxyDestroy(c[0].device);
        }
    }
    if !mem.isNull(c[0].manager) { w[0].proxyDestroy(c[0].manager); }
    if !mem.isNull(c[0].text) { cFree(c[0].text); }
    w[0].clip = WlClip {
        ifManager: c[0].ifManager, ifDevice: c[0].ifDevice, ifSource: c[0].ifSource, ifOffer: c[0].ifOffer,
        manager: mem.null<u8>(), device: mem.null<u8>(), source: mem.null<u8>(), text: mem.null<u8>(), textLen: 0,
        owned: false, offer: mem.null<u8>(), offerMime: 0, newOffer: mem.null<u8>(), newOfferMime: 0, serial: 0,
    };
}
