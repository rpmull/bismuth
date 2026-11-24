// X11, no window manager (Xvfb): a client-drawn title bar window shows the
// resize cursors a window manager's frame would over its edge bands (the
// edge's own: top, left, the top-left corner), whatever the program set,
// and the program's cursor again once the pointer leaves them, read back
// through XFIXES as in cursor_x11.bi. Run under Xvfb (-screen 0
// 1024x768x24) by tools/ci/check-gui.sh; output in titlebar_cursor_x11.out.
import std.window;
import std.window.x11;

fn r(int x, int y, int w, int h) : window.HitRect { window.HitRect { x: x, y: y, width: w, height: h } }

// shot is the pointer's image once it has changed, or as it is after a
// second; the window's events are read meanwhile, so it sees the motion.
fn shot(view x11.Display d, window.Window w, ref u32 serial) : List<u8> ! x11.X11Error {
    var c = d.cursor()?;
    var n = 0;
    while c.serial == serial && n < 200 {
        for e in w {}
        sleep(5.ms);
        c = d.cursor()?;
        n += 1;
    }
    serial = c.serial;
    c.pixels
}

// moveTo warps the pointer and returns the image it shows there.
fn moveTo(view x11.Display d, window.Window w, ref u32 serial, f32 x, f32 y) : List<u8> ! x11.X11Error {
    w.warpPointer(x, y);
    shot(d, w, ref serial)
}

fn main() : void ! x11.X11Error {
    let d = x11.open()?;
    let w = window.open({ title: "edges", width: 400, height: 300, x: 0, y: 0, clientTitleBar: true }).expect("open");
    for e in w {}
    w.setTitleBar(window.TitleBar { caption: r(0, 0, 400, 32), close: r(354, 0, 46, 32) });
    w.setCursor(window.Cursor.IBeam);
    var serial = u32(0);
    let body = moveTo(d, w, ref serial, 200.0, 150.0)?;
    let top = moveTo(d, w, ref serial, 200.0, 1.0)?;
    let left = moveTo(d, w, ref serial, 1.0, 150.0)?;
    let corner = moveTo(d, w, ref serial, 1.0, 1.0)?;
    print("top edge: its own image {top != body}");
    print("left edge: its own image {left != body && left != top}");
    print("top-left corner: its own image {corner != body && corner != top && corner != left}");
    w.setCursor(window.Cursor.Hand);
    let still = shot(d, w, ref serial)?;
    print("setCursor(Hand) over the corner: the corner's stays {still == corner}, current {w.cursor()}");
    let back = moveTo(d, w, ref serial, 200.0, 150.0)?;
    print("back over the body: the program's Hand {back != corner && back != body}");
    print("border colour: none to set on X11 {!w.setBorderColor(window.BorderColor.Rgb(36, 36, 36))}");
    w.close();
    d.close();
}
