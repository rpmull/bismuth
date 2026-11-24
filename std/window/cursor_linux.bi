// window on Linux: cursor shapes by name in the freedesktop cursor themes
// (what libxcb-cursor and libwayland-cursor load): the CSS name current
// themes have, then the X11 core name older themes use.

fn cursorNames(Cursor c) : (str, str) {
    match c {
        Arrow => ("default", "left_ptr"),
        IBeam => ("text", "xterm"),
        Hand => ("pointer", "hand2"),
        Crosshair => ("crosshair", "cross"),
        ResizeEW => ("ew-resize", "sb_h_double_arrow"),
        ResizeNS => ("ns-resize", "sb_v_double_arrow"),
        ResizeNWSE => ("nwse-resize", "bottom_right_corner"),
        ResizeNESW => ("nesw-resize", "bottom_left_corner"),
        ResizeAll => ("move", "fleur"),
        NotAllowed => ("not-allowed", "crossed_circle"),
        Wait => ("wait", "watch"),
        Hidden => ("", ""),
    }
}

// cursorIndex numbers the shapes, for per-window caches.
fn cursorIndex(Cursor c) : int {
    match c {
        Arrow => 0, IBeam => 1, Hand => 2, Crosshair => 3, ResizeEW => 4, ResizeNS => 5,
        ResizeNWSE => 6, ResizeNESW => 7, ResizeAll => 8, NotAllowed => 9, Wait => 10, Hidden => 11,
    }
}

const CURSOR_SHAPES = 12;

// The resize cursors of a client-drawn title bar's edge bands
// (titlebar_x11_linux.bi, titlebar_wayland_linux.bi), one for each edge
// and corner as a window manager's or libdecor's frame shows them: the
// CSS name, then the X11 core name. edgeIndex numbers them (-1: not an
// edge), edgeCursor is the Cursor shown when a theme has neither name.

fn edgeIndex(TitleBarHit t) : int {
    match t {
        Top => 0, Bottom => 1, Left => 2, Right => 3,
        TopLeft => 4, TopRight => 5, BottomLeft => 6, BottomRight => 7,
        _ => -1,
    }
}

const EDGE_CURSORS = 8;

fn edgeCursorNames(int edge) : (str, str) {
    match edge {
        0 => ("n-resize", "top_side"),
        1 => ("s-resize", "bottom_side"),
        2 => ("w-resize", "left_side"),
        3 => ("e-resize", "right_side"),
        4 => ("nw-resize", "top_left_corner"),
        5 => ("ne-resize", "top_right_corner"),
        6 => ("sw-resize", "bottom_left_corner"),
        _ => ("se-resize", "bottom_right_corner"),
    }
}

fn edgeCursor(int edge) : Cursor {
    match edge {
        0 => Cursor.ResizeNS, 1 => Cursor.ResizeNS, 2 => Cursor.ResizeEW, 3 => Cursor.ResizeEW,
        4 => Cursor.ResizeNWSE, 7 => Cursor.ResizeNWSE, _ => Cursor.ResizeNESW,
    }
}
