// x11 on Linux: libxcb with libxcb-shm (MIT-SHM), libxcb-xtest (XTEST)
// and libxcb-xfixes (XFIXES), loaded at run time; shared memory from
// System V shmget and shmat. Struct offsets are xcb's (xproto.h, shm.h,
// xtest.h, xfixes.h), the same on every 64-bit Linux.

import std.interop.dl;

@cname("shmget") extern c fn c_shmget(i32 key, u64 size, i32 flags) : i32;
@cname("shmat") extern c fn c_shmat(i32 id, *u8 addr, i32 flags) : *u8;
@cname("shmdt") extern c fn c_shmdt(*u8 addr) : i32;
@cname("shmctl") extern c fn c_shmctl(i32 id, i32 cmd, *u8 buf) : i32;

const IPC_PRIVATE = 0;
const IPC_CREAT_0600 = 896;     // IPC_CREAT | 0600
const IPC_RMID = 0;
const Z_PIXMAP = 2;
const TRUE_COLOR = 4;
const DIRECT_COLOR = 5;

type FnConnect = extern c fn(*u8, *i32) : *u8;
type FnConnInt = extern c fn(*u8) : i32;
type FnConnVoid = extern c fn(*u8);
type FnConnPtr = extern c fn(*u8) : *u8;
type FnRootsIter = extern c fn(*u8) : ScreenIter;
type FnScreenNext = extern c fn(*ScreenIter);
type FnGenId = extern c fn(*u8) : u32;
type FnExtData = extern c fn(*u8, *u8) : *u8;
type FnCheck = extern c fn(*u8, u32) : *u8;
type FnReply = extern c fn(*u8, u32, **u8) : *u8;
type FnCookie = extern c fn(*u8) : u32;
type FnCookieId = extern c fn(*u8, u32) : u32;
type FnGetImage = extern c fn(*u8, u8, u32, i16, i16, u16, u16, u32) : u32;
type FnKeyboardMap = extern c fn(*u8, u8, u8) : u32;
type FnShmAttach = extern c fn(*u8, u32, u32, u8) : u32;
type FnShmGetImage = extern c fn(*u8, u32, i16, i16, u16, u16, u32, u8, u32, u32) : u32;
type FnFakeInput = extern c fn(*u8, u8, u8, u32, u32, i16, i16, u8) : u32;
type FnVersion = extern c fn(*u8, u32, u32) : u32;

// xcb_screen_iterator_t
struct ScreenIter {
    *u8 data;
    i32 rem;
    i32 index;
}

// Xcb holds the functions this uses.
struct Xcb {
    FnConnVoid disconnect;
    FnConnInt flush;
    FnConnInt hasError;
    FnGenId generateId;
    FnCheck requestCheck;
    FnGetImage getImage;
    FnReply getImageReply;
    FnConnPtr getImageData;
    FnConnInt getImageDataLength;
    FnKeyboardMap keyboardMapping;
    FnReply keyboardMappingReply;
    FnCookieId queryPointer;
    FnReply queryPointerReply;
    FnCookie queryKeymap;
    FnReply queryKeymapReply;
    FnCookieId getGeometry;
    FnReply getGeometryReply;
    FnCookie getInputFocus;
    FnReply getInputFocusReply;
    FnShmAttach shmAttach;
    FnCookieId shmDetach;
    FnShmGetImage shmGetImage;
    FnReply shmGetImageReply;
    FnFakeInput fakeInput;
    FnCookie cursorImage;
    FnReply cursorImageReply;
    FnConnPtr cursorImageData;
}

// XState is the state behind a Display.
struct XState {
    int rc;
    *u8 conn;               // null once closed
    Xcb x;
    u32 root;
    int width;
    int height;
    int depth;
    Pixels px;
    bool shmOk;
    bool testOk;
    bool fixesOk;
    u32 shmSeg;
    i32 shmId;
    *u8 shmAddr;
    int shmSize;
    int minKeycode;
    int maxKeycode;
    int perKeycode;         // keysyms per keycode in keysyms
    List<u32> keysyms;      // the keyboard map, read on first use
    List<*u8> libs;
}

fn sym<T>(view dl.Lib lib, str name) : T unsafe { core.bitcast<T>(lib.sym(name)) }

fn nullFn<T>() : T unsafe { core.bitcast<T>(mem.null<u8>()) }

fn sysOpen(view Options opts) : *XState ! X11Error unsafe {
    let maybe = dl.open("libxcb.so.1");
    if maybe == null { return X11Error.NoDisplay("libxcb.so.1 is not installed"); }
    let xcb = maybe;
    if !xcb.has("xcb_connect") || !xcb.has("xcb_get_image_data") { return X11Error.NoDisplay("libxcb.so.1 lacks xcb_connect"); }
    let connect = sym<FnConnect>(xcb, "xcb_connect");
    let hasError = sym<FnConnInt>(xcb, "xcb_connection_has_error");
    let disconnect = sym<FnConnVoid>(xcb, "xcb_disconnect");
    let getSetup = sym<FnConnPtr>(xcb, "xcb_get_setup");
    let rootsIter = sym<FnRootsIter>(xcb, "xcb_setup_roots_iterator");
    let screenNext = sym<FnScreenNext>(xcb, "xcb_screen_next");
    let extData = sym<FnExtData>(xcb, "xcb_get_extension_data");

    var i32 screenNum = 0;
    let conn = connect(opts.display == "" ? mem.null<u8>() : opts.display.cstr(), mem.addr(screenNum));
    if hasError(conn) != 0 {
        disconnect(conn);
        let which = opts.display == "" ? "$DISPLAY" : opts.display;
        return X11Error.NoDisplay("cannot connect to the X server at {which}");
    }
    var List<*u8> libs = [xcb.handle];
    var Xcb x = Xcb {
        disconnect: disconnect,
        flush: sym<FnConnInt>(xcb, "xcb_flush"),
        hasError: hasError,
        generateId: sym<FnGenId>(xcb, "xcb_generate_id"),
        requestCheck: sym<FnCheck>(xcb, "xcb_request_check"),
        getImage: sym<FnGetImage>(xcb, "xcb_get_image"),
        getImageReply: sym<FnReply>(xcb, "xcb_get_image_reply"),
        getImageData: sym<FnConnPtr>(xcb, "xcb_get_image_data"),
        getImageDataLength: sym<FnConnInt>(xcb, "xcb_get_image_data_length"),
        keyboardMapping: sym<FnKeyboardMap>(xcb, "xcb_get_keyboard_mapping"),
        keyboardMappingReply: sym<FnReply>(xcb, "xcb_get_keyboard_mapping_reply"),
        queryPointer: sym<FnCookieId>(xcb, "xcb_query_pointer"),
        queryPointerReply: sym<FnReply>(xcb, "xcb_query_pointer_reply"),
        queryKeymap: sym<FnCookie>(xcb, "xcb_query_keymap"),
        queryKeymapReply: sym<FnReply>(xcb, "xcb_query_keymap_reply"),
        getGeometry: sym<FnCookieId>(xcb, "xcb_get_geometry"),
        getGeometryReply: sym<FnReply>(xcb, "xcb_get_geometry_reply"),
        getInputFocus: sym<FnCookie>(xcb, "xcb_get_input_focus"),
        getInputFocusReply: sym<FnReply>(xcb, "xcb_get_input_focus_reply"),
        shmAttach: nullFn<FnShmAttach>(),
        shmDetach: nullFn<FnCookieId>(),
        shmGetImage: nullFn<FnShmGetImage>(),
        shmGetImageReply: nullFn<FnReply>(),
        fakeInput: nullFn<FnFakeInput>(),
        cursorImage: nullFn<FnCookie>(),
        cursorImageReply: nullFn<FnReply>(),
        cursorImageData: nullFn<FnConnPtr>(),
    };

    // the screen: root window, size, depth and its visual's channel masks
    let setup = getSetup(conn);
    var it = rootsIter(setup);
    var n = 0;
    while n < int(screenNum) && it.rem > 1 {
        screenNext(mem.addr(it));
        n += 1;
    }
    let scr = it.data;
    let root = mem.cast<u32>(scr)[0];
    let width = int(mem.cast<u16>(scr)[10]);
    let height = int(mem.cast<u16>(scr)[11]);
    let visual = mem.cast<u32>(scr)[8];
    let depth = int(scr[38]);
    var px = Pixels { bpp: 0, rmask: 0, gmask: 0, bmask: 0, swap: setup[30] != 0 };
    // pixmap formats follow the vendor string: depth, bits per pixel
    let vendorLen = int(mem.cast<u16>(setup)[12]);
    let fmts = mem.offset(setup, 40 + ((vendorLen + 3) & -4));
    for i in 0..int(setup[29]) {
        if int(fmts[i * 8]) == depth { px.bpp = int(fmts[i * 8 + 1]); }
    }
    var d = mem.offset(scr, 40);
    var visClass = 0;
    for i in 0..int(scr[39]) {
        let nv = int(mem.cast<u16>(d)[1]);
        var v = mem.offset(d, 8);
        for j in 0..nv {
            if mem.cast<u32>(v)[0] == visual {
                visClass = int(v[4]);
                px.rmask = mem.cast<u32>(v)[2];
                px.gmask = mem.cast<u32>(v)[3];
                px.bmask = mem.cast<u32>(v)[4];
            }
            v = mem.offset(v, 24);
        }
        d = v;
    }

    let st = mem.alloc<XState>(1);
    mem.write(st, 0, XState {
        rc: 1, conn: conn, x: x, root: root, width: width, height: height, depth: depth, px: px,
        shmOk: false, testOk: false, fixesOk: false, shmSeg: 0, shmId: -1, shmAddr: mem.null<u8>(), shmSize: 0,
        minKeycode: int(setup[34]), maxKeycode: int(setup[35]), perKeycode: 0, keysyms: List<u32>(), libs: libs,
    });
    if (visClass != TRUE_COLOR && visClass != DIRECT_COLOR) || (px.bpp != 32 && px.bpp != 16) {
        sysClose(st);
        mem.drop(st, 0);
        mem.free(st);
        return X11Error.Unsupported("a {depth}-bit screen of visual class {visClass} with {px.bpp} bits per pixel");
    }

    // MIT-SHM
    let shm = dl.open("libxcb-shm.so.0");
    if opts.shm && shm != null && shm.has("xcb_shm_id") && shm.has("xcb_shm_get_image_reply") {
        ref st[0].libs.push(shm.handle);
        let ext = extData(conn, shm.sym("xcb_shm_id"));
        if !mem.isNull(ext) && ext[8] != 0 {
            st[0].x.shmAttach = sym<FnShmAttach>(shm, "xcb_shm_attach_checked");
            st[0].x.shmDetach = sym<FnCookieId>(shm, "xcb_shm_detach");
            st[0].x.shmGetImage = sym<FnShmGetImage>(shm, "xcb_shm_get_image");
            st[0].x.shmGetImageReply = sym<FnReply>(shm, "xcb_shm_get_image_reply");
            // a first segment for the whole screen; servers that can't
            // reach it (a remote display) refuse the attach
            st[0].shmOk = shmEnsure(st, width * height * 4);
        }
    }
    // XTEST
    let test = dl.open("libxcb-xtest.so.0");
    if test != null && test.has("xcb_test_id") && test.has("xcb_test_fake_input") {
        ref st[0].libs.push(test.handle);
        let ext = extData(conn, test.sym("xcb_test_id"));
        if !mem.isNull(ext) && ext[8] != 0 {
            st[0].x.fakeInput = sym<FnFakeInput>(test, "xcb_test_fake_input");
            st[0].testOk = true;
        }
    }
    // XFIXES, whose version must be asked before its requests
    let fixes = dl.open("libxcb-xfixes.so.0");
    if fixes != null && fixes.has("xcb_xfixes_id") && fixes.has("xcb_xfixes_get_cursor_image_cursor_image") {
        ref st[0].libs.push(fixes.handle);
        let ext = extData(conn, fixes.sym("xcb_xfixes_id"));
        if !mem.isNull(ext) && ext[8] != 0 {
            let qv = sym<FnVersion>(fixes, "xcb_xfixes_query_version");
            let qvReply = sym<FnReply>(fixes, "xcb_xfixes_query_version_reply");
            let r = qvReply(conn, qv(conn, 4, 0), mem.null<*u8>());
            if !mem.isNull(r) {
                core.free(r);
                st[0].x.cursorImage = sym<FnCookie>(fixes, "xcb_xfixes_get_cursor_image");
                st[0].x.cursorImageReply = sym<FnReply>(fixes, "xcb_xfixes_get_cursor_image_reply");
                st[0].x.cursorImageData = sym<FnConnPtr>(fixes, "xcb_xfixes_get_cursor_image_cursor_image");
                st[0].fixesOk = true;
            }
        }
    }
    st
}

fn sysConn(*XState s) : *u8 unsafe { s[0].conn }

fn live(*XState s) : *u8 ! X11Error unsafe {
    let c = s[0].conn;
    if mem.isNull(c) { return X11Error.NoDisplay("the display is closed"); }
    if s[0].x.hasError(c) != 0 { return X11Error.NoDisplay("the connection to the X server broke"); }
    c
}

// shmEnsure makes the shared segment at least size bytes: a new segment
// attached by the server, then marked for removal so it goes away with
// the last process that has it.
fn shmEnsure(*XState s, int size) : bool unsafe {
    if s[0].shmSize >= size { return true; }
    shmRelease(s);
    let id = c_shmget(IPC_PRIVATE, u64.wrap(size), IPC_CREAT_0600);
    if id < 0 { return false; }
    let addr = c_shmat(id, mem.null<u8>(), 0);
    if core.bitcast<int>(addr) == -1 {
        c_shmctl(id, IPC_RMID, mem.null<u8>());
        return false;
    }
    let conn = s[0].conn;
    let seg = s[0].x.generateId(conn);
    let err = s[0].x.requestCheck(conn, s[0].x.shmAttach(conn, seg, u32.wrap(int(id)), 0));
    c_shmctl(id, IPC_RMID, mem.null<u8>());
    if !mem.isNull(err) {
        core.free(err);
        c_shmdt(addr);
        return false;
    }
    s[0].shmSeg = seg;
    s[0].shmId = id;
    s[0].shmAddr = addr;
    s[0].shmSize = size;
    true
}

fn shmRelease(*XState s) unsafe {
    if s[0].shmSize == 0 { return; }
    if !mem.isNull(s[0].conn) { s[0].x.shmDetach(s[0].conn, s[0].shmSeg); }
    c_shmdt(s[0].shmAddr);
    s[0].shmSize = 0;
    s[0].shmAddr = mem.null<u8>();
}

// errorText describes an xcb_generic_error_t and frees it.
fn errorText(*u8 err, str what) : str unsafe {
    if mem.isNull(err) { return "{what} failed"; }
    let code = int(err[1]);
    core.free(err);
    let name = match code {
        2 => "BadValue",
        3 => "BadWindow",
        8 => "BadMatch",
        9 => "BadDrawable",
        10 => "BadAccess",
        11 => "BadAlloc",
        _ => "error {code}",
    };
    "{what}: {name}"
}

fn sysCapture(*XState s, int x, int y, int w, int h, *u8 dst, bool bgra) : void ! X11Error unsafe {
    let conn = live(s)?;
    let px = s[0].px;
    let bytesPP = px.bpp / 8;
    // ZPixmap rows are padded to 32 bits
    let stride = ((w * bytesPP) + 3) & -4;
    var err = mem.null<u8>();
    if s[0].shmOk && shmEnsure(s, stride * h) {
        let cookie = s[0].x.shmGetImage(conn, s[0].root, i16.wrap(x), i16.wrap(y), u16.wrap(w), u16.wrap(h), 0xffffffff, u8(Z_PIXMAP), s[0].shmSeg, 0);
        let r = s[0].x.shmGetImageReply(conn, cookie, mem.addr(err));
        if mem.isNull(r) { return X11Error.Request(errorText(err, "ShmGetImage")); }
        core.free(r);
        convertRows(px, s[0].shmAddr, stride, dst, w, h, bgra);
        return;
    }
    let cookie = s[0].x.getImage(conn, u8(Z_PIXMAP), s[0].root, i16.wrap(x), i16.wrap(y), u16.wrap(w), u16.wrap(h), 0xffffffff);
    let r = s[0].x.getImageReply(conn, cookie, mem.addr(err));
    if mem.isNull(r) { return X11Error.Request(errorText(err, "GetImage")); }
    defer core.free(r);
    if int(s[0].x.getImageDataLength(r)) < stride * h { return X11Error.Request("GetImage returned too few bytes"); }
    convertRows(px, s[0].x.getImageData(r), stride, dst, w, h, bgra);
}

fn convertRows(view Pixels px, *u8 src, int stride, *u8 dst, int w, int h, bool bgra) unsafe {
    if stride == w * 4 {
        convertRow(px, src, dst, w * h, bgra);
        return;
    }
    for row in 0..h { convertRow(px, mem.offset(src, row * stride), mem.offset(dst, row * w * 4), w, bgra); }
}

fn sysFake(*XState s, int kind, int detail, int x, int y) : void ! X11Error unsafe {
    let conn = live(s)?;
    if !s[0].testOk { return X11Error.NoExtension("XTEST"); }
    // relative motion is sent with no root window, absolute on this screen's
    let root = kind == FAKE_MOTION && detail == 0 ? s[0].root : u32(0);
    s[0].x.fakeInput(conn, u8.wrap(kind), u8.wrap(detail), 0, root, i16.wrap(x), i16.wrap(y), 0);
    s[0].x.flush(conn);
}

fn sysKeycodeOf(*XState s, u32 keysym) : int? unsafe {
    if mem.isNull(s[0].conn) { return null; }
    if s[0].keysyms.len == 0 {
        let conn = s[0].conn;
        let first = s[0].minKeycode;
        let count = s[0].maxKeycode - first + 1;
        var err = mem.null<u8>();
        let r = s[0].x.keyboardMappingReply(conn, s[0].x.keyboardMapping(conn, u8.wrap(first), u8.wrap(count)), mem.addr(err));
        if mem.isNull(r) {
            if !mem.isNull(err) { core.free(err); }
            return null;
        }
        let per = int(r[1]);
        let n = int(mem.cast<u32>(r)[1]); // reply length in 4-byte words: the keysyms
        let ks = mem.cast<u32>(mem.offset(r, 32));
        var list = List<u32>.withCapacity(n);
        for i in 0..n { ref list.push(ks[i]); }
        core.free(r);
        s[0].perKeycode = per;
        s[0].keysyms = list;
    }
    let per = s[0].perKeycode;
    if per == 0 { return null; }
    // prefer a key that has the keysym unshifted, then any column
    for col in 0..per {
        var i = col;
        while i < s[0].keysyms.len {
            if s[0].keysyms[i] == keysym { return s[0].minKeycode + i / per; }
            i += per;
        }
    }
    null
}

fn sysRefreshKeymap(*XState s) unsafe { ref s[0].keysyms.clear(); }

fn sysPointer(*XState s) : (int, int, int) ! X11Error unsafe {
    let conn = live(s)?;
    var err = mem.null<u8>();
    let r = s[0].x.queryPointerReply(conn, s[0].x.queryPointer(conn, s[0].root), mem.addr(err));
    if mem.isNull(r) { return X11Error.Request(errorText(err, "QueryPointer")); }
    let x = int(mem.cast<i16>(r)[8]);
    let y = int(mem.cast<i16>(r)[9]);
    let mask = int(mem.cast<u16>(r)[12]);
    core.free(r);
    (x, y, mask)
}

fn sysKeyDown(*XState s, int keycode) : bool ! X11Error unsafe {
    let conn = live(s)?;
    if keycode < 0 || keycode > 255 { return false; }
    var err = mem.null<u8>();
    let r = s[0].x.queryKeymapReply(conn, s[0].x.queryKeymap(conn), mem.addr(err));
    if mem.isNull(r) { return X11Error.Request(errorText(err, "QueryKeymap")); }
    let down = (int(r[8 + keycode / 8]) >> (keycode % 8)) & 1;
    core.free(r);
    down == 1
}

fn sysRefreshSize(*XState s) : void ! X11Error unsafe {
    let conn = live(s)?;
    var err = mem.null<u8>();
    let r = s[0].x.getGeometryReply(conn, s[0].x.getGeometry(conn, s[0].root), mem.addr(err));
    if mem.isNull(r) { return X11Error.Request(errorText(err, "GetGeometry")); }
    s[0].width = int(mem.cast<u16>(r)[8]);
    s[0].height = int(mem.cast<u16>(r)[9]);
    core.free(r);
}

fn sysCursor(*XState s) : Cursor ! X11Error unsafe {
    let conn = live(s)?;
    if !s[0].fixesOk { return X11Error.NoExtension("XFIXES"); }
    var err = mem.null<u8>();
    let r = s[0].x.cursorImageReply(conn, s[0].x.cursorImage(conn), mem.addr(err));
    if mem.isNull(r) { return X11Error.Request(errorText(err, "XFixesGetCursorImage")); }
    defer core.free(r);
    let h16 = mem.cast<i16>(r);
    let u16s = mem.cast<u16>(r);
    let w = int(u16s[6]);
    let h = int(u16s[7]);
    let n = w * h;
    var pixels = List<u8>();
    if n > 0 {
        pixels = List<u8>.fromRaw(mem.alloc<u8>(n * 4), n * 4, n * 4);
        unpremultiply(mem.cast<u32>(s[0].x.cursorImageData(r)), mem.cast<u8>(pixels.asSlice().data()), n);
    }
    Cursor {
        x: int(h16[4]), y: int(h16[5]), width: w, height: h, xhot: int(u16s[8]), yhot: int(u16s[9]),
        serial: mem.cast<u32>(r)[5], pixels: pixels,
    }
}

fn sysSync(*XState s) : void ! X11Error unsafe {
    let conn = live(s)?;
    var err = mem.null<u8>();
    let r = s[0].x.getInputFocusReply(conn, s[0].x.getInputFocus(conn), mem.addr(err));
    if mem.isNull(r) { return X11Error.Request(errorText(err, "GetInputFocus")); }
    core.free(r);
}

fn sysClose(*XState s) unsafe {
    let conn = s[0].conn;
    if mem.isNull(conn) { return; }
    shmRelease(s);
    s[0].x.flush(conn);
    s[0].x.disconnect(conn);
    s[0].conn = mem.null<u8>();
}
