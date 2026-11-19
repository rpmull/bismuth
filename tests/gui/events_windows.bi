// Windows: input messages posted to the window must come out of `for e in
// (bic warns about the Win32 names below: they are the C names.)
// w` as events (WndProc, scancode mapping, mouse coordinates, wheel,
// resize, close). Run by tools/ci/check-gui.sh; output in events_windows.out.
import std.window;

@link("user32") extern c fn PostMessageW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i32;
@link("user32") extern c fn SetWindowPos(*u8 hwnd, *u8 after, i32 x, i32 y, i32 w, i32 h, u32 flags) : i32;
@link("user32") extern c fn GetWindowRect(*u8 hwnd, *[4]i32 r) : i32;

fn main() unsafe {
    let w = window.open({ title: "bismuth events", width: 300, height: 200 }).expect("open");
    print("size {w.width()}x{w.height()}");
    for e in w {}       // creation-time messages (focus, activation)
    let h = w.native().window;
    PostMessageW(h, 256, 65, 1 | (30 << 16));               // WM_KEYDOWN A (scancode 0x1E)
    PostMessageW(h, 256, 65, 1 | (30 << 16));               // again: a repeat
    PostMessageW(h, 257, 65, 1 | (30 << 16) | (3 << 30));   // WM_KEYUP A
    PostMessageW(h, 256, 38, 1 | (72 << 16) | (1 << 24));   // WM_KEYDOWN Up (extended 0x48)
    PostMessageW(h, 256, 27, 1 | (1 << 16));                // WM_KEYDOWN Escape
    PostMessageW(h, 512, 0, 40 | (25 << 16));               // WM_MOUSEMOVE (40, 25)
    PostMessageW(h, 513, 1, 40 | (25 << 16));               // WM_LBUTTONDOWN
    PostMessageW(h, 514, 0, 40 | (25 << 16));               // WM_LBUTTONUP
    PostMessageW(h, 516, 2, 0);                             // WM_RBUTTONDOWN
    PostMessageW(h, 522, u64(120) << 16, 0);                // WM_MOUSEWHEEL, one notch up
    PostMessageW(h, 16, 0, 0);                              // WM_CLOSE
    var [4]i32 r;
    GetWindowRect(h, mem.addr(r));
    // 40 px wider and taller outside, so the client area grows by 40 x 40
    SetWindowPos(h, mem.null<u8>(), 0, 0, r[2] - r[0] + 40, r[3] - r[1] + 40, 22);  // NOMOVE | NOZORDER | NOACTIVATE
    var closed = false;
    var n = 0;
    while !closed && n < 1000 {
        for e in w {
            match e {
                Focus(f) => {},
                MouseMove(x, y) => if x == 40.0 && y == 25.0 { print("{e}"); },
                Close => { print("{e}"); closed = true; },
                _ => print("{e}"),
            }
        }
        n += 1;
    }
    w.close();
}
