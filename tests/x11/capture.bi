// std.window.x11 on Xvfb: capture through MIT-SHM and through GetImage,
// RGBA and BGRA, a 16-bit screen, input through XTEST (pointer motion,
// buttons, keys) checked with the server's own view of the devices, and
// the cursor image through XFIXES. Prints "skip: no Xvfb" where there is
// none.
import std.window.x11;
import std.interop.dl;
import std.os.process;

type FnCreateWindow = extern c fn(*u8, u8, u32, u32, i16, i16, u16, u16, u16, u16, u32, u32, *u32) : u32;
type FnWin = extern c fn(*u8, u32) : u32;
type FnGenId = extern c fn(*u8) : u32;
type FnChangeAttrs = extern c fn(*u8, u32, u32, *u32) : u32;
type FnClearArea = extern c fn(*u8, u8, u32, i16, i16, u16, u16) : u32;
type FnFlush = extern c fn(*u8) : i32;

// startXvfb starts Xvfb on a free display with one screen of the given
// size and depth, and returns the server and its display name.
fn startXvfb(str screen) : (process.Child, str)? {
    let started = process.start(["Xvfb", "-displayfd", "1", "-screen", "0", screen, "-nolisten", "tcp"], { stdout: .pipe, stderr: .discard });
    let c = match started {
        Ok(c) => c,
        Err(e) => { return null; },
    };
    // Xvfb writes the display number once it accepts clients
    var out = List<u8>();
    while !out.contains(10) {
        let n = c.readStdout(ref out).or(0);
        if n == 0 { break; }
    }
    let num = unsafe { core.strFromBytes(mem.cast<u8>(out.asSlice().data()), out.len) }.trim();
    if num == "" { return null; }
    (c, ":{num}")
}

// paint sets the root window's background to root and maps a w by h
// window at (x, y) filled with color (both 0xRRGGBB).
fn paint(view x11.Display d, u32 root, int x, int y, int w, int h, u32 color) unsafe {
    let lib = dl.open("libxcb.so.1") ?? panic("no libxcb");
    let conn = d.connection();
    let genId = core.bitcast<FnGenId>(lib.sym("xcb_generate_id"));
    let create = core.bitcast<FnCreateWindow>(lib.sym("xcb_create_window"));
    let map = core.bitcast<FnWin>(lib.sym("xcb_map_window"));
    let change = core.bitcast<FnChangeAttrs>(lib.sym("xcb_change_window_attributes"));
    let clear = core.bitcast<FnClearArea>(lib.sym("xcb_clear_area"));
    let flush = core.bitcast<FnFlush>(lib.sym("xcb_flush"));
    var px = root;
    change(conn, d.root(), 2, mem.addr(px)); // XCB_CW_BACK_PIXEL
    clear(conn, 0, d.root(), 0, 0, 0, 0);
    var List<u32> vals = [color, 1]; // back pixel, override redirect
    let win = genId(conn);
    create(conn, 0, win, d.root(), i16.wrap(x), i16.wrap(y), u16.wrap(w), u16.wrap(h), 0, 1, 0, 2 | 512, vals.asSlice().data());
    map(conn, win);
    flush(conn);
}

fn countPixels(view x11.Frame f, u32 want) : int {
    var n = 0;
    for y in 0..f.height {
        for x in 0..f.width { if f.pixel(x, y) == want { n += 1; } }
    }
    n
}

fn sameBytes(view List<u8> a, view List<u8> b) : bool unsafe {
    a.len == b.len && core.memcmp(mem.cast<u8>(a.asSlice().data()), mem.cast<u8>(b.asSlice().data()), a.len) == 0
}

fn screen24(str display) : void ! x11.X11Error {
    let d = x11.open({ display: display })?;
    print("screen {d.width()}x{d.height()} depth {d.depth()}, shm {d.hasShm()} xtest {d.hasXtest()} xfixes {d.hasXfixes()}");
    paint(d, 0x204060, 100, 50, 40, 30, 0xff8000);
    d.sync()?;

    var full = x11.Frame {};
    d.capture(0, 0, d.width(), d.height(), ref full)?;
    print("full {full.width}x{full.height} {full.pixels.len} bytes: root {full.pixel(0, 0):x} window {full.pixel(110, 60):x} corner {full.pixel(139, 79):x} outside {full.pixel(140, 80):x}");
    print("window pixels {countPixels(full, 0xff0080ff)}, root pixels {countPixels(full, 0xff604020)}");
    let before = unsafe { mem.cast<u8>(full.pixels.asSlice().data()) };
    d.capture(0, 0, d.width(), d.height(), ref full)?;
    let after = unsafe { mem.cast<u8>(full.pixels.asSlice().data()) };
    print("same size reuses the buffer {before == after}");

    let part = d.captureFrame(100, 50, 40, 30)?;
    print("part {part.width}x{part.height}: all window {countPixels(part, 0xff0080ff) == 1200}");
    let bgra = d.captureFrame(98, 48, 4, 4, .Bgra)?;
    print("bgra: {bgra.pixel(0, 0):x} {bgra.pixel(3, 3):x}");

    let plain = x11.open({ display: display, shm: false })?;
    print("without shm: shm {plain.hasShm()}");
    let viaSocket = plain.captureFrame(0, 0, d.width(), d.height())?;
    print("GetImage gives the same bytes {sameBytes(viaSocket.pixels, full.pixels)}");
    let odd = plain.captureFrame(1, 1, 3, 5)?;
    let oddShm = d.captureFrame(1, 1, 3, 5)?;
    print("3x5: same {sameBytes(odd.pixels, oddShm.pixels)}");
    plain.close();

    match d.capture(300, 200, 40, 50, ref full) {
        Ok(x) => print("bad rect: unexpected ok"),
        Err(e) => print("bad rect: {e}"),
    }

    // input
    d.moveTo(50, 60)?;
    let (x1, y1, m1) = d.pointer()?;
    print("moved to ({x1}, {y1}) buttons {m1:x}");
    d.moveBy(5, -10)?;
    let (x2, y2, m2) = d.pointer()?;
    print("moved by (5, -10) to ({x2}, {y2})");
    d.button(x11.BUTTON_LEFT, true)?;
    let (x3, y3, m3) = d.pointer()?;
    d.button(x11.BUTTON_LEFT, false)?;
    let (x4, y4, m4) = d.pointer()?;
    print("button 1 down {m3 & 0x100 != 0}, up {m4 & 0x100 == 0}");
    d.click(x11.BUTTON_RIGHT)?;
    d.scroll(1, -2)?;
    let ret = d.keycodeOf(u32(x11.XK_RETURN));
    let a = d.keycodeOf(x11.keysymOf('a'));
    let shiftA = d.keycodeOf(x11.keysymOf('A'));
    d.refreshKeymap();
    print("keycodes: Return {ret ?? -1} a {a ?? -1} A on the same key {a == shiftA} none {d.keycodeOf(0x0fffffff) == null}");
    let k = ret ?? 36;
    d.key(k, true)?;
    let down = d.isKeyDown(k)?;
    d.key(k, false)?;
    print("Return down {down}, then up {!d.isKeyDown(k)?}");
    d.typeKeysym(x11.keysymOf('a'))?;
    match d.key(3, true) {
        Ok(x) => print("keycode 3: unexpected ok"),
        Err(e) => print("keycode 3: {e}"),
    }

    let c = d.cursor()?;
    let hotInside = c.xhot < c.width && c.yhot < c.height;
    print("cursor at ({c.x}, {c.y}), has an image {c.width > 0 && c.height > 0 && c.pixels.len == c.width * c.height * 4}, hot spot inside {hotInside}");
    d.close();
    match d.pointer() {
        Ok(x) => print("closed: unexpected ok"),
        Err(e) => print("closed: {e}"),
    }
}

fn screen16(str display) : void ! x11.X11Error {
    let d = x11.open({ display: display })?;
    print("screen {d.width()}x{d.height()} depth {d.depth()}");
    paint(d, 0x1f << 11, 8, 8, 16, 16, (0x3f << 5) | 0x1f); // red root, cyan window (5-6-5)
    d.sync()?;
    let f = d.captureFrame(0, 0, d.width(), d.height())?;
    print("16-bit: root {f.pixel(0, 0):x} window {f.pixel(10, 10):x}");
}

fn missingExtensions(str display) : str {
    match x11.open({ display: display }) {
        Ok(d) => {
            var miss = List<str>();
            if !d.hasXtest() { ref miss.push("XTEST"); }
            if !d.hasXfixes() { ref miss.push("XFIXES"); }
            miss.join(" or ")
        },
        Err(e) => "",
    }
}

fn main() {
    let first = startXvfb("320x240x24");
    if first == null {
        print("skip: no Xvfb");
        return;
    }
    let (server, display) = first;
    // the runner skips a machine without the XTEST or XFIXES client
    // libraries (libxcb-xtest0, libxcb-xfixes0), as one without Xvfb
    let missing = missingExtensions(display);
    if !missing.isEmpty() {
        server.kill().expect("kill");
        server.wait().expect("wait");
        print("skip: no {missing}");
        return;
    }
    match screen24(display) {
        Ok(x) => {},
        Err(e) => print("failed: {e}"),
    }
    server.kill().expect("kill");
    server.wait().expect("wait");

    let second = startXvfb("64x48x16");
    if second != null {
        let (s2, d2) = second;
        match screen16(d2) {
            Ok(x) => {},
            Err(e) => print("failed: {e}"),
        }
        s2.kill().expect("kill");
        s2.wait().expect("wait");
    }
}
