// window on Linux, X11: cursor shapes. The desktop's cursor theme through
// libxcb-cursor (loaded at run time) when it is installed, else the X
// server's core cursor font, whose glyphs every server has; Hidden is a
// cursor made from an empty 1x1 bitmap. Arrow is the window's parent's
// cursor (None), as before any setCursor. Cursors are made on first use
// and kept until the window closes. While the pointer is over a resize
// edge of a client-drawn title bar window, that edge's resize cursor
// shows instead of the program's (x11BarHover).

import std.interop.dl;

type XcbOpenFont = extern c fn(*u8, u32, u16, *u8) : u32;
type XcbMakeCursor = extern c fn(*u8, u32, u32, u32, u16, u16, u16, u16, u16, u16, u16, u16) : u32;
type XcbChangeAttrs = extern c fn(*u8, u32, u32, *u32) : u32;
type XcbCreatePixmap = extern c fn(*u8, u8, u32, u32, u16, u16) : u32;
type XcbCreateGc = extern c fn(*u8, u32, u32, u32, *u32) : u32;
type XcbFillRect = extern c fn(*u8, u32, u32, u32, *u8) : u32;
type XcbFreeId = extern c fn(*u8, u32) : u32;
type XcbCursorContextNew = extern c fn(*u8, *u8, **u8) : i32;
type XcbCursorLoad = extern c fn(*u8, *u8) : u32;
type XcbCursorContextFree = extern c fn(*u8);

// XCur is the cursor half of an X11 window's state.
struct XCur {
    bool ready;
    *u8 ctx;                   // libxcb-cursor's context, or null
    XcbCursorLoad load;
    XcbCursorContextFree ctxFree;
    u32 font;                  // the core "cursor" font, opened on first use
    [12]u32 ids;               // made cursors, by cursorIndex (0: not yet)
    [8]u32 edges;              // made edge cursors, by edgeIndex (0: not yet)
    XcbOpenFont openFont;
    XcbMakeCursor glyphCursor;
    XcbMakeCursor createCursor;
    XcbChangeAttrs changeAttrs;
    XcbCreatePixmap createPixmap;
    XcbCreateGc createGc;
    XcbFillRect fillRect;
    XcbFreeId freePixmap;
    XcbFreeId freeGc;
    XcbFreeId freeCursor;
    XcbFreeId closeFont;
    XcbGenId genId;
}

const XCB_CW_CURSOR = 16384;
const XCB_GC_FOREGROUND = 4;

fn xcurZero() : XCur unsafe {
    let n = mem.null<u8>();
    XCur {
        ready: false, ctx: n,
        load: core.bitcast<XcbCursorLoad>(n),
        ctxFree: core.bitcast<XcbCursorContextFree>(n),
        font: 0, ids: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], edges: [0, 0, 0, 0, 0, 0, 0, 0],
        openFont: core.bitcast<XcbOpenFont>(n),
        glyphCursor: core.bitcast<XcbMakeCursor>(n),
        createCursor: core.bitcast<XcbMakeCursor>(n),
        changeAttrs: core.bitcast<XcbChangeAttrs>(n),
        createPixmap: core.bitcast<XcbCreatePixmap>(n),
        createGc: core.bitcast<XcbCreateGc>(n),
        fillRect: core.bitcast<XcbFillRect>(n),
        freePixmap: core.bitcast<XcbFreeId>(n),
        freeGc: core.bitcast<XcbFreeId>(n),
        freeCursor: core.bitcast<XcbFreeId>(n),
        closeFont: core.bitcast<XcbFreeId>(n),
        genId: core.bitcast<XcbGenId>(n),
    }
}

fn xcur(*State s) : *XCur unsafe {
    let k = mem.addr(s[0].sys.x.cur);
    if k[0].ready { return k; }
    let x = s[0].sys.x;
    let lib = dl.Lib { handle: x.lib };
    k[0].openFont = core.bitcast<XcbOpenFont>(lib.sym("xcb_open_font"));
    k[0].glyphCursor = core.bitcast<XcbMakeCursor>(lib.sym("xcb_create_glyph_cursor"));
    k[0].createCursor = core.bitcast<XcbMakeCursor>(lib.sym("xcb_create_cursor"));
    k[0].changeAttrs = core.bitcast<XcbChangeAttrs>(lib.sym("xcb_change_window_attributes"));
    k[0].createPixmap = core.bitcast<XcbCreatePixmap>(lib.sym("xcb_create_pixmap"));
    k[0].createGc = core.bitcast<XcbCreateGc>(lib.sym("xcb_create_gc"));
    k[0].fillRect = core.bitcast<XcbFillRect>(lib.sym("xcb_poly_fill_rectangle"));
    k[0].freePixmap = core.bitcast<XcbFreeId>(lib.sym("xcb_free_pixmap"));
    k[0].freeGc = core.bitcast<XcbFreeId>(lib.sym("xcb_free_gc"));
    k[0].freeCursor = core.bitcast<XcbFreeId>(lib.sym("xcb_free_cursor"));
    k[0].closeFont = core.bitcast<XcbFreeId>(lib.sym("xcb_close_font"));
    k[0].genId = core.bitcast<XcbGenId>(lib.sym("xcb_generate_id"));
    let cl = dl.open("libxcb-cursor.so.0");
    if cl != null && !mem.isNull(x.screen) {
        let cursorLib = cl;
        let ctxNew = core.bitcast<XcbCursorContextNew>(cursorLib.sym("xcb_cursor_context_new"));
        k[0].load = core.bitcast<XcbCursorLoad>(cursorLib.sym("xcb_cursor_load_cursor"));
        k[0].ctxFree = core.bitcast<XcbCursorContextFree>(cursorLib.sym("xcb_cursor_context_free"));
        var ctx = mem.null<u8>();
        let ok = !mem.isNull(core.bitcast<*u8>(ctxNew)) && !mem.isNull(core.bitcast<*u8>(k[0].load)) && !mem.isNull(core.bitcast<*u8>(k[0].ctxFree));
        if ok && ctxNew(x.conn, x.screen, mem.addr(ctx)) >= 0 { k[0].ctx = ctx; }
    }
    k[0].ready = true;
    k
}

// coreGlyph is a shape's glyph in the core cursor font (X11/cursorfont.h).
fn coreGlyph(Cursor c) : int {
    match c {
        Arrow => 68,            // XC_left_ptr
        IBeam => 152,           // XC_xterm
        Hand => 60,             // XC_hand2
        Crosshair => 34,        // XC_crosshair
        ResizeEW => 108,        // XC_sb_h_double_arrow
        ResizeNS => 116,        // XC_sb_v_double_arrow
        ResizeNWSE => 14,       // XC_bottom_right_corner
        ResizeNESW => 12,       // XC_bottom_left_corner
        ResizeAll => 52,        // XC_fleur
        NotAllowed => 0,        // XC_X_cursor
        Wait => 150,            // XC_watch
        Hidden => 0,
    }
}

// x11LoadCursor makes a cursor from the theme by its names, else from the
// core cursor font's glyph.
fn x11LoadCursor(*State s, str name, str legacy, int glyph) : u32 unsafe {
    let k = xcur(s);
    let x = s[0].sys.x;
    var u32 id = 0;
    if !mem.isNull(k[0].ctx) {
        id = k[0].load(k[0].ctx, name.cstr());
        if id == 0 { id = k[0].load(k[0].ctx, legacy.cstr()); }
    }
    if id == 0 {
        if k[0].font == 0 {
            k[0].font = k[0].genId(x.conn);
            k[0].openFont(x.conn, k[0].font, 6, "cursor".cstr());
        }
        let g = u16.wrap(glyph);
        id = k[0].genId(x.conn);
        // black on white, the mask is the next glyph
        k[0].glyphCursor(x.conn, id, k[0].font, k[0].font, g, g + 1, 0, 0, 0, 65535, 65535, 65535);
    }
    id
}

fn x11CursorId(*State s, Cursor c) : u32 unsafe {
    let k = xcur(s);
    let i = cursorIndex(c);
    if k[0].ids[i] != 0 { return k[0].ids[i]; }
    let x = s[0].sys.x;
    var u32 id = 0;
    if c == Cursor.Hidden {
        // an empty 1x1 bitmap as both the image and its mask
        let pix = k[0].genId(x.conn);
        k[0].createPixmap(x.conn, 1, pix, x.win, 1, 1);
        let gc = k[0].genId(x.conn);
        var u32 zero = 0;
        k[0].createGc(x.conn, gc, pix, u32(XCB_GC_FOREGROUND), mem.addr(zero));
        var [2]u32 rect = [0, 65537];        // xcb_rectangle_t: x 0, y 0, width 1, height 1
        k[0].fillRect(x.conn, pix, gc, 1, mem.cast<u8>(mem.addr(rect)));
        id = k[0].genId(x.conn);
        k[0].createCursor(x.conn, id, pix, pix, 0, 0, 0, 0, 0, 0, 0, 0);
        k[0].freeGc(x.conn, gc);
        k[0].freePixmap(x.conn, pix);
    } else {
        let (name, legacy) = cursorNames(c);
        id = x11LoadCursor(s, name, legacy, coreGlyph(c));
    }
    k[0].ids[i] = id;
    id
}

// edgeGlyph is an edge's glyph in the core cursor font (XC_top_side and
// the rest).
fn edgeGlyph(int edge) : int {
    match edge {
        0 => 138, 1 => 16, 2 => 70, 3 => 96, 4 => 134, 5 => 136, 6 => 12, _ => 14,
    }
}

fn x11EdgeCursorId(*State s, int edge) : u32 unsafe {
    let k = xcur(s);
    if k[0].edges[edge] != 0 { return k[0].edges[edge]; }
    let (name, legacy) = edgeCursorNames(edge);
    let id = x11LoadCursor(s, name, legacy, edgeGlyph(edge));
    k[0].edges[edge] = id;
    id
}

// x11ApplyCursor shows the cursor the window should have: a resize edge's
// under the pointer, else the program's.
fn x11ApplyCursor(*State s) unsafe {
    let k = xcur(s);
    let x = s[0].sys.x;
    let edge = x.bar.edge;
    var u32 id = 0;
    if edge >= 0 {
        id = x11EdgeCursorId(s, edge);
    } else {
        // Arrow is the parent's cursor (None), unless a theme has one
        let c = s[0].cursor;
        if c != Cursor.Arrow || !mem.isNull(k[0].ctx) { id = x11CursorId(s, c); }
    }
    k[0].changeAttrs(x.conn, x.win, u32(XCB_CW_CURSOR), mem.addr(id));
    x.flush(x.conn);
}

fn x11SetCursor(*State s, Cursor c) unsafe {
    // over a resize edge the edge's cursor stays until the pointer leaves it
    if s[0].sys.x.bar.edge >= 0 { return; }
    x11ApplyCursor(s);
}

fn x11CursorClose(*State s) unsafe {
    let k = mem.addr(s[0].sys.x.cur);
    if !k[0].ready { return; }
    let conn = s[0].sys.x.conn;
    for i in 0..CURSOR_SHAPES {
        if k[0].ids[i] != 0 { k[0].freeCursor(conn, k[0].ids[i]); }
    }
    for i in 0..EDGE_CURSORS {
        if k[0].edges[i] != 0 { k[0].freeCursor(conn, k[0].edges[i]); }
    }
    if k[0].font != 0 { k[0].closeFont(conn, k[0].font); }
    if !mem.isNull(k[0].ctx) { k[0].ctxFree(k[0].ctx); }
}
