// Windows: w.setCursor's shape is the one WM_SETCURSOR sets over the
// client area (the system cursors, IDC_*), none for Hidden, and the arrow
// again for Arrow. Run by tools/ci/check-gui.sh; output in
// cursor_windows.out. (bic warns about the Win32 names below: they are
// the C names.)
import std.window;

@link("user32") extern c fn SendMessageW(*u8 hwnd, u32 msg, u64 wp, i64 lp) : i64;
@link("user32") extern c fn GetCursor() : *u8;
@link("user32") extern c fn LoadCursorW(*u8 inst, *u16 name) : *u8;

fn main() unsafe {
    let w = window.open({ title: "bismuth cursor", width: 300, height: 200 }).expect("open");
    for e in w {}
    let h = w.native().window;
    let List<(window.Cursor, int)> shapes = [
        (.IBeam, 32513), (.Hand, 32649), (.Crosshair, 32515), (.ResizeEW, 32644), (.ResizeNS, 32645),
        (.ResizeNWSE, 32642), (.ResizeNESW, 32643), (.ResizeAll, 32646), (.NotAllowed, 32648),
        (.Wait, 32514), (.Hidden, 0), (.Arrow, 32512),
    ];
    for (c, id) in shapes {
        w.setCursor(c);
        // what Windows sends as the pointer moves over the client area
        // (HTCLIENT, WM_MOUSEMOVE)
        SendMessageW(h, 32, core.bitcast<u64>(h), 1 | (512 << 16));
        let want = id == 0 ? mem.null<u8>() : LoadCursorW(mem.null<u8>(), core.bitcast<*u16>(id));
        print("{c}: {GetCursor() == want}");
    }
    w.close();
}
