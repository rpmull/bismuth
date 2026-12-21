// Windows on the OSMX desktop, as std makes them. Run in an OSMX guest
// (built with --target osmx) while the desktop runs (`desktop &`). Since
// OSMX #277 the desktop maps a window's surface only when the program has
// granted the memory to it, and refuses the window or the new surface
// otherwise (#904). So std.window's open, and std.os.osmx's openWindow
// and attach, each grant the surface to the desktop first. The test opens
// a std.window window and draws in it, then opens one with openWindow and
// gives it a new surface with attach. Prints WINDOW PASS at the end.
import std.window;
import std.os;
import std.os.osmx;

fn check(bool ok, str what) : bool {
    print("{ok ? "ok" : "FAIL"} {what}");
    ok
}

// fill writes colour c into the n 32-bit pixels at px
fn fill(*u8 px, int n, u32 c) unsafe {
    let p = core.bitcast<*u32>(px);
    for i in 0..n { p[i] = c; }
}

fn main() {
    unsafe {
        if osmx.desktop() < 0 {
            print("skip: no OSMX desktop (start it with `desktop &`)");
            os.exit(0);
        }
        var pass = true;
        match window.open({ title: "std window test", width: 200, height: 150, resizable: false }) {
            Ok(w) => {
                let n = w.native();
                let ok = n.kind == window.NATIVE_OSMX && !mem.isNull(n.display);
                pass = check(ok, "std.window.open: a 200x150 window on the desktop") && pass;
                if ok {
                    fill(n.display, 200 * 150, 0x00336699u32);
                    w.present();
                    let p = core.bitcast<*u32>(n.display);
                    pass = check(p[200 * 75 + 100] == 0x00336699u32, "the window's pixels are written and presented") && pass;
                }
                w.close();
            },
            Err(e) => { pass = check(false, "std.window.open: {e}") && pass; },
        }
        match osmx.openWindow("std openWindow test", 160, 120, 0, 0) {
            null => { pass = check(false, "osmx.openWindow: the desktop refused a 160x120 window") && pass; },
            dw => {
                var d = dw;
                pass = check(d.id >= 0, "osmx.openWindow: window {d.id}") && pass;
                fill(core.bitcast<*u8>(d.pixels()), 160 * 120, 0x00993366u32);
                d.present();
                pass = check(ref d.attach(240, 180), "attach: the desktop took a new 240x180 surface") && pass;
                pass = check(d.w == 240 && d.h == 180, "attach: the window is {d.w}x{d.h}") && pass;
                fill(core.bitcast<*u8>(d.pixels()), 240 * 180, 0x00669933u32);
                d.present();
                ref d.close();
            },
        }
        print(pass ? "WINDOW PASS" : "WINDOW FAIL");
        os.exit(pass ? 0 : 1);
    }
}
