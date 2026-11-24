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
