// Windows: w.scale() is the window's DPI over 96 (GetDpiForWindow), and
// WM_DPICHANGED (as Windows sends when the window moves to a monitor with
// another DPI) gives a Scale event and resizes the window to the
// rectangle it suggests. Run by tools/ci/check-gui.sh; output in
// scale_windows.out.
// (bic warns about the Win32 names below: they are the C names.)
import std.window;

@link("user32") extern c fn SendMessageW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i64;
@link("user32") extern c fn GetDpiForWindow(*u8 hwnd) : u32;
@link("user32") extern c fn GetWindowRect(*u8 hwnd, *[4]i32 r) : i32;

fn main() unsafe {
    let w = window.open({ title: "bismuth scale", width: 300, height: 200 }).expect("open");
    for e in w {}
    let h = w.native().window;
    print("scale is the window's DPI / 96: {w.scale() == f32(GetDpiForWindow(h)) / 96.0}");
    let before = w.scale();
    let dpi = before == 1.5 ? 192 : 144;
    var [4]i32 r;
    GetWindowRect(h, mem.addr(r));
    // the suggested rectangle: 100 pixels wider and taller
    r[2] += 100;
    r[3] += 100;
    SendMessageW(h, 736, u64(dpi) | (u64(dpi) << 16), core.bitcast<i64>(mem.cast<u8>(mem.addr(r))));
    for e in w {
        match e {
            Scale(k) => print("Scale {k == f32(dpi) / 96.0}, scale() {w.scale() == f32(dpi) / 96.0}"),
            Resize(width, height) => print("Resize {width - 300}x{height - 200} bigger"),
            _ => {},
        }
    }
    w.close();
}
