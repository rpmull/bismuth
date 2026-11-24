// X11: w.setCursor changes the pointer's image over the window, read back
// through XFIXES (std.window.x11): each shape shows its own image, Hidden
// a transparent one, and Arrow a visible one again (the parent window's, or
// the cursor theme's arrow when libxcb-cursor is there). Needs an X
// server and XFIXES: tools/ci/check-gui.sh runs it under Xvfb, where the
// window, with no window manager to place it, covers the screen from its
// top-left corner. Output in cursor_x11.out.
import std.window;
import std.window.x11;

// shot is the pointer's image once it has changed (the window's
// requests go through its own connection: wait for the server to apply
// them), or as it is after a second.
fn shot(view x11.Display d, ref u32 serial) : List<u8> ! x11.X11Error {
    var c = d.cursor()?;
    var n = 0;
    while c.serial == serial && n < 200 {
        sleep(5.ms);
        c = d.cursor()?;
        n += 1;
    }
    serial = c.serial;
    c.pixels
}

// visible is whether an RGBA image has a pixel that isn't transparent.
fn visible(view List<u8> px) : bool {
    var i = 3;
    while i < px.len() {
        if px[i] != 0 { return true; }
        i += 4;
    }
    false
}

fn main() : void ! x11.X11Error {
    let d = x11.open()?;
    // the whole screen, so the pointer (in the middle, where Xvfb starts
    // it) is over the window
    let w = window.open({ title: "cursor", width: d.width(), height: d.height() }).expect("open");
    for e in w {}
    var serial = u32(0);
    let base = shot(d, ref serial)?;
    let List<window.Cursor> shapes = [
            .IBeam, .Hand, .Crosshair, .ResizeEW, .ResizeNS, .ResizeNWSE, .ResizeNESW, .ResizeAll, .NotAllowed, .Wait,
    ];
    var seen = List<List<u8>>();
    for c in shapes {
        w.setCursor(c);
        let px = shot(d, ref serial)?;
        var unique = px != base || c == window.Cursor.NotAllowed;    // the core font's X is the root's
        for p in seen {
            if p == px { unique = false; }
        }
        ref seen.push(px);
        print("{c}: {unique ? "its own image" : "the same image as another"}, current {w.cursor()}");
    }
    w.setCursor(window.Cursor.Hidden);
    print("Hidden: transparent {!visible(shot(d, ref serial)?)}");
    w.setCursor(window.Cursor.Arrow);
    print("Arrow: shown again {visible(shot(d, ref serial)?)}");
    w.close();
    d.close();
}
