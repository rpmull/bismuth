// A client-drawn title bar (std.window's Options.clientTitleBar): the
// program draws the bar with std.ui (an icon, its title, menus, and
// minimize, maximize and close buttons that light up under the pointer,
// close in red) and hands the window, every frame, a window.TitleBar
// saying where the caption, the buttons and the menus are. The OS asks
// the window what is under the pointer (WM_NCHITTEST on Windows, the
// presses on X11 and Wayland) and the window answers from it: the caption
// drags the window and maximizes on a double click, the edges resize, and
// on Windows 11 the maximize button opens Snap Layouts.
//
// As a sample it runs headless: the pointer is scripted over the bar,
// each frame is drawn on the CPU, and what the OS would be told is
// printed. With --window it opens a real window (Vulkan, Direct3D or
// Metal) with the bar as its only title bar.
//
//   bic run titlebar.bi
//   bic run titlebar.bi --window
import std.ui;
import std.window;
import std.gfx;
import std.gfx.image;
import std.os;

const W = 640;
const H = 360;
const BAR_H = 32.0;
const BUTTON_W = 46.0;      // Windows' own caption buttons are 46 logical px wide
const MENU_W = 56.0;
const MENUS = ["File", "Edit", "View"];

enum Button { None, Minimize, Maximize, Close }

fn hit(ui.Rect r) : window.HitRect {
    window.HitRect { x: int(r.x), y: int(r.y), width: int(r.w), height: int(r.h) }
}

// windowButton draws one caption button, its glyph drawn here and
// not taken from a font, so it stays crisp at any scale; true when clicked
fn windowButton(ui.Ui gui, str id, ui.Rect r, Button b, bool maximized) : bool {
    let it = gui.interact(id, r);
    var glyph = ui.hex(0xd8dbe6);
    if b == Button.Close && (it.hovered || it.held) {
        gui.fillRect(r, it.held ? ui.rgba(148, 30, 20, 255) : ui.rgba(196, 43, 28, 255));
        glyph = ui.rgba(255, 255, 255, 255);
    } else if it.held {
        gui.fillRect(r, ui.hex(0x3a3f52));
    } else if it.hovered {
        gui.fillRect(r, ui.hex(0x2b3040));
    }
    let cx = (r.x + r.w * 0.5).floor();
    let cy = (r.y + r.h * 0.5).floor();
    let g = 10.0;
    let l = cx - 5.0;
    let t = cy - 5.0;
    match b {
        Minimize => gui.line(vec2(l, cy + 0.5), vec2(l + g, cy + 0.5), glyph),
        Maximize => {
            if maximized {
                gui.strokeRect(ui.Rect.new(l, t + 2.0, g - 2.0, g - 2.0), glyph);
                gui.polyline([vec2(l + 2.0, t + 2.0), vec2(l + 2.0, t), vec2(l + g, t), vec2(l + g, t + g - 2.0), vec2(l + g - 2.0, t + g - 2.0)], glyph);
            } else {
                gui.strokeRect(ui.Rect.new(l, t, g, g), glyph);
            }
        },
        Close => {
            gui.line(vec2(l, t), vec2(l + g, t + g), glyph);
            gui.line(vec2(l + g, t), vec2(l, t + g), glyph);
        },
        None => {},
    }
    it.clicked
}

// One frame: the bar along the top of a w-pixel-wide window and a body
// under it. Returns what the window is told, and the button clicked.
fn frame(ui.Ui gui, int w, int h, bool maximized, ref str status) : (ui.DrawData, window.TitleBar, Button) {
    gui.beginFrame(w, h);
    let fw = f32(w);
    gui.fillRect(ui.Rect.new(0.0, 0.0, fw, f32(h)), ui.hex(0x171a26));
    let bar = ui.Rect.new(0.0, 0.0, fw, BAR_H);
    gui.fillRectGradient(bar, ui.hex(0x1d2133), ui.hex(0x12141e));
    // the icon and the title: part of the caption (they drag the window)
    gui.fillRect(ui.Rect.new(10.0, 8.0, 16.0, 16.0), ui.hex(0x29bfe0), rounding: 4.0);
    gui.drawText(34.0, ((BAR_H - f32(gui.lineHeight())) * 0.5).floor(), "Sample", ui.hex(0xe4e7f5));
    // the menus: the program's controls, excluded from the caption
    let menusX = 110.0;
    var List<window.HitRect> exclude = List<window.HitRect>();
    for i, m in MENUS {
        let r = ui.Rect.new(menusX + f32(i) * MENU_W, 0.0, MENU_W, BAR_H);
        let it = gui.interact("##menu{m}", r);
        if it.hovered { gui.fillRect(r.shrink(4.0), ui.hex(0x2b3248), rounding: 4.0); }
        gui.drawText(r.x + 12.0, ((BAR_H - f32(gui.lineHeight())) * 0.5).floor(), m, ui.hex(0xe4e7f5));
        if it.clicked { status = "{m} menu"; }
    }
    ref exclude.push(hit(ui.Rect.new(menusX, 0.0, MENU_W * f32(MENUS.len), BAR_H)));
    // the window buttons at the right
    let minR = ui.Rect.new(fw - 3.0 * BUTTON_W, 0.0, BUTTON_W, BAR_H);
    let maxR = ui.Rect.new(fw - 2.0 * BUTTON_W, 0.0, BUTTON_W, BAR_H);
    let closeR = ui.Rect.new(fw - BUTTON_W, 0.0, BUTTON_W, BAR_H);
    var clicked = Button.None;
    if windowButton(gui, "##minimize", minR, Button.Minimize, maximized) { clicked = Button.Minimize; }
    if windowButton(gui, "##maximize", maxR, Button.Maximize, maximized) { clicked = Button.Maximize; }
    if windowButton(gui, "##close", closeR, Button.Close, maximized) { clicked = Button.Close; }
    gui.drawText(16.0, BAR_H + 16.0, status, ui.hex(0x8f96b8));
    let tb = window.TitleBar {
        caption: hit(bar),
        minimize: hit(minR),
        maximize: hit(maxR),
        close: hit(closeR),
        exclude: exclude,
    };
    (gui.endFrame(), tb, clicked)
}

fn headless() {
    let gui = ui.new();
    var status = "";
    let (d0, tb, b0) = frame(gui, W, H, false, ref status);
    let c = tb.caption;
    print("caption {c.x},{c.y} {c.width}x{c.height}");
    print("buttons {tb.minimize.x} {tb.maximize.x} {tb.close.x}, {tb.close.width}x{tb.close.height}; menus {tb.exclude[0].x}..{tb.exclude[0].x + tb.exclude[0].width}");
    // what the OS hears at each point (a 4 pixel top band, as on Windows)
    let probes = [(20, 16, "icon"), (300, 16, "caption"), (140, 16, "File"), (520, 16, "minimize"),
        (560, 16, "maximize"), (620, 16, "close"), (300, 1, "top edge"), (300, 200, "body")];
    for p in probes {
        print("  {p.2:<9} {window.hitTitleBar(tb, p.0, p.1, W, H, 4, 8, false)}");
    }
    // the pointer over the close button, then a click on maximize
    gui.mouseMove(620.0, 16.0);
    let (d, tb1, b1) = frame(gui, W, H, false, ref status);
    var img = image.Image.new(W, H);
    gui.render(d, ref img);
    let px = unsafe { img.slot(630, 4)[0] };
    print("close under the pointer is red: {px.r > 150 && px.g < 80}");
    gui.mouseMove(560.0, 16.0);
    frame(gui, W, H, false, ref status);
    gui.mouseDown(window.MouseButton.Left);
    frame(gui, W, H, false, ref status);
    gui.mouseUp(window.MouseButton.Left);
    let (d2, tb2, b) = frame(gui, W, H, false, ref status);
    print("clicked: {b}");
}

fn windowed() {
    let w = match window.open({ title: "bismuth: title bar", width: 960, height: 600, clientTitleBar: true }) {
        Ok(w) => w,
        Err(e) => {
            eprint("window: {e}");
            os.exit(1);
        },
    };
    let dev = match gfx.open(w, {}) {
        Ok(d) => d,
        Err(e) => {
            eprint("gfx: {e}");
            w.close();
            os.exit(1);
        },
    };
    let gui = ui.new(scale: w.scale());
    gui.bindWindow(w);
    // Windows 11's window border in the bar's colour (nothing elsewhere)
    w.setBorderColor(window.BorderColor.Rgb(0x1d, 0x21, 0x33));
    var g = ui.gpu(dev).expect("ui.gpu");
    var status = w.hasClientTitleBar() ? "drag the bar, double-click it, try the buttons" : "this OS keeps its own title bar";
    var running = true;
    while running {
        for e in w {
            match e {
                Close => { running = false; },
                Resize(width, height) => dev.resize(width, height),
                Scale(s) => gui.setScale(s),
                _ => {},
            }
            gui.feed(e);
        }
        if w.state() == window.WindowState.Minimized {
            if !sleep(16.ms) { break; }
            continue;
        }
        let maximized = w.state() == window.WindowState.Maximized;
        let (d, tb, b) = frame(gui, dev.width(), dev.height(), maximized, ref status);
        if w.hasClientTitleBar() {
            w.setTitleBar(tb);
            match b {
                Minimize => w.minimize(),
                Maximize => { if maximized { w.restore(); } else { w.maximize(); } },
                Close => w.requestClose(),
                None => {},
            }
        }
        (ref g.upload(gui, d)).expect("upload");
        if dev.beginPass({ clear: gfx.rgb(0.09, 0.1, 0.15) }) {
            var enc = dev.encoder();
            g.draw(ref enc, d);
            dev.endPass();
        }
        dev.commit();
    }
    ref g.destroy();
    dev.close();
    w.close();
}

fn main() {
    if os.args().contains("--window") { windowed(); } else { headless(); }
}
