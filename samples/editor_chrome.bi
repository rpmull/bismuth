// Editor chrome made from std.ui's parts: the mode tabs, tool strip,
// panel headers, status bar, dropdown, toggle switch and tooltip of an
// editor like Claymore, each a plain function over gui.reserve,
// gui.interact and gui's drawing (rounded rectangles, gradients, circles,
// lines, shadows), with dropdowns and tooltips in overlays above the
// windows. A Look, this program's own struct, says how they are drawn,
// and sets ui.Theme for std.ui's own widgets: three looks draw the same
// interface, rounded and dark, pixel stickers on cream, and soft pills.
//
// The mouse is scripted and each frame is drawn on the CPU; add
// `img.savePng("{k.name}.png")?;` after render to look at them.
//
//   bic run editor_chrome.bi
import std.ui;
import std.gfx.image;
import std.window;

const W = 720;
const H = 440;

struct Look {
    str name;
    ui.Theme theme;          // std.ui's own widgets
    Rgba8 desk;              // behind everything
    Rgba8 bar;               // the top bar and strips
    Rgba8 barTop;            // the top bar's gradient starts here
    Rgba8 panel;
    Rgba8 heading;
    Rgba8 headingText;
    Rgba8 text;
    Rgba8 dim;
    Rgba8 hover;
    Rgba8 accent;
    Rgba8 accentText;
    Rgba8 line;
    Rgba8 shadow;
    f32 radius = 6.0;        // corners of cards and buttons
    f32 tabRadius = 6.0;     // corners of a mode tab: half its height for pills
    bool underline = false;  // the selected mode tab is underlined, not filled
    bool sticker = false;    // pixel stickers: notched corners, outlines, hard shadows
    f32 shadowBlur = 10.0;
    f32 shadowY = 3.0;
}

// ---------------------------------------------------------------- three looks

// modern: rounded and dark, soft shadows, an underlined mode tab.
fn modern() : Look {
    let accent = ui.hex(0x6f8fe6);
    var t = ui.Theme {
        windowRounding: 8.0, frameRounding: 5.0, grabRounding: 4.0, scrollbarRounding: 4.0,
        windowShadowSize: 18.0, windowShadowY: 6.0, windowShadow: ui.hex(0x000000, 0.55),
        text: ui.hex(0xe4e7f5), textDim: ui.hex(0x8f96b8), titleText: ui.hex(0xa9b8ff),
        windowBg: ui.hex(0x1c2030), windowBorder: ui.hex(0x2b3248), titleBg: ui.hex(0x1f2436), titleBgActive: ui.hex(0x1f2436),
        frameBg: ui.hex(0x12141e), frameBgHover: ui.hex(0x181c2c), frameBgActive: ui.hex(0x1c2136),
        button: ui.hex(0x2b3248), buttonHover: ui.hex(0x363e58), buttonActive: ui.mixColor(ui.hex(0x2b3248), accent, 0.4),
        check: accent, grabColor: accent, grabActive: ui.hex(0x9aaff0),
        header: ui.hex(0x262c42), headerHover: ui.hex(0x2b3248), headerActive: ui.hex(0x323b5a),
        separator: ui.hex(0x2b3248), selection: ui.withAlpha(accent, 0.35), caret: ui.hex(0xe4e7f5),
    };
    Look {
        name: "modern", theme: t,
        desk: ui.hex(0x0f111a), bar: ui.hex(0x141724), barTop: ui.hex(0x1c2030), panel: ui.hex(0x1c2030),
        heading: ui.hex(0x262c42), headingText: ui.hex(0xa9b8ff), text: ui.hex(0xe4e7f5), dim: ui.hex(0x8f96b8),
        hover: ui.hex(0x2b3248), accent: accent, accentText: ui.hex(0xffffff), line: ui.hex(0x06070c),
        shadow: ui.hex(0x000000, 0.5), underline: true,
    }
}

// pixel: Pyxra's cozy cream, square stickers with notched corners, 1px
// outlines and hard shadows.
fn pixel() : Look {
    let line = ui.hex(0x56657c);
    var t = ui.Theme {
        frameBorderSize: 1.0, frameBorder: line, windowBorder: line,
        windowShadowX: 4.0, windowShadowY: 4.0, windowShadow: ui.hex(0xaaa0a4),
        buttonShadowX: 2.0, buttonShadowY: 2.0, buttonShadow: ui.hex(0xaba0a5),
        text: ui.hex(0x333b4c), textDim: ui.hex(0x686c78), titleText: ui.hex(0x62495e),
        windowBg: ui.hex(0xfffaf0), titleBg: ui.hex(0xffe9b0), titleBgActive: ui.hex(0xffe9b0),
        frameBg: ui.hex(0xfffdf5), frameBgHover: ui.hex(0xfff3e6), frameBgActive: ui.hex(0xffeede),
        button: ui.hex(0xfff3da), buttonHover: ui.hex(0xfff0cf), buttonActive: ui.hex(0xf5d8de),
        check: ui.hex(0xde839c), grabColor: ui.hex(0xde839c), grabActive: ui.hex(0xa84e71),
        header: ui.hex(0xffe9b0), headerHover: ui.hex(0xfff0cf), headerActive: ui.hex(0xf5d8de),
        separator: ui.withAlpha(line, 0.45), selection: ui.hex(0xde839c, 0.35), caret: ui.hex(0x333b4c),
        scrollbarBg: ui.hex(0xfffdf5), scrollbarGrab: ui.hex(0xb9b0a8),
        tableRowAlt: ui.hex(0x333b4c, 0.03), tableBorder: line, resizeGrip: ui.hex(0x56657c, 0.25),
    };
    Look {
        name: "pixel", theme: t,
        desk: ui.hex(0xe7e4df), bar: ui.hex(0xf1ebe0), barTop: ui.hex(0xf1ebe0), panel: ui.hex(0xfffaf0),
        heading: ui.hex(0xffe9b0), headingText: ui.hex(0x62495e), text: ui.hex(0x333b4c), dim: ui.hex(0x686c78),
        hover: ui.hex(0xfff0cf), accent: ui.hex(0xde839c), accentText: ui.hex(0x333b4c), line: line,
        shadow: ui.hex(0xaba0a5), radius: 0.0, tabRadius: 0.0, sticker: true,
    }
}

// soft: light, big radii, pill tabs, gentle shadows and gradients.
fn soft() : Look {
    let accent = ui.hex(0x2a9d8f);
    var t = ui.Theme {
        padY: 5.0, spacingY: 7.0,
        windowRounding: 14.0, frameRounding: 9.0, grabRounding: 9.0, scrollbarRounding: 6.0,
        frameBorderSize: 1.0, frameBorder: ui.hex(0xc8d4e2), windowBorder: ui.hex(0xd5dfea),
        windowShadowSize: 26.0, windowShadowY: 8.0, windowShadow: ui.hex(0x2b3a50, 0.22),
        buttonShadowSize: 4.0, buttonShadowY: 1.0, buttonShadow: ui.hex(0x2b3a50, 0.14),
        text: ui.hex(0x243349), textDim: ui.hex(0x5d6d82), titleText: ui.hex(0x2f4c78),
        windowBg: ui.hex(0xf8fafd), titleBg: ui.hex(0xf8fafd), titleBgActive: ui.hex(0xf8fafd),
        frameBg: ui.hex(0xffffff), frameBgHover: ui.hex(0xf3f8fb), frameBgActive: ui.hex(0xeaf6f4),
        button: ui.hex(0xffffff), buttonHover: ui.hex(0xeef4fa), buttonActive: ui.hex(0xd8efec),
        check: accent, grabColor: accent, grabActive: ui.hex(0x1f6e66),
        header: ui.hex(0xe6eef7), headerHover: ui.hex(0xdde8f4), headerActive: ui.hex(0xd2e1f0),
        separator: ui.hex(0xdbe4ee), selection: ui.withAlpha(accent, 0.25), caret: ui.hex(0x243349),
        scrollbarBg: ui.rgba(0, 0, 0, 0), scrollbarGrab: ui.hex(0x243349, 0.2), resizeGrip: ui.rgba(0, 0, 0, 0),
    };
    Look {
        name: "soft", theme: t,
        desk: ui.hex(0xdfe7f0), bar: ui.hex(0xe9eff6), barTop: ui.hex(0xfbfdff), panel: ui.hex(0xf8fafd),
        heading: ui.hex(0xe6eef7), headingText: ui.hex(0x2f4c78), text: ui.hex(0x243349), dim: ui.hex(0x5d6d82),
        hover: ui.hex(0xe3eefa), accent: accent, accentText: ui.hex(0xffffff), line: ui.hex(0xc8d4e2),
        shadow: ui.hex(0x2b3a50, 0.18), radius: 10.0, tabRadius: 15.0, shadowBlur: 14.0, shadowY: 4.0,
    }
}

// ---------------------------------------------------------------- boxes

// notched fills r with its corners cut n deep: the pixel-art way to round.
fn notched(ui.Ui gui, ui.Rect r, f32 n, Rgba8 c) {
    gui.fillRect(ui.Rect.new(r.x + n, r.y, r.w - 2.0 * n, r.h), c);
    gui.fillRect(ui.Rect.new(r.x, r.y + n, n, r.h - 2.0 * n), c);
    gui.fillRect(ui.Rect.new(r.right() - n, r.y + n, n, r.h - 2.0 * n), c);
}

// notchedOutline is the 1px outline of a notched box, a step in each corner.
fn notchedOutline(ui.Ui gui, ui.Rect r, Rgba8 c) {
    let x1 = r.right();
    let y1 = r.bottom();
    gui.fillRect(ui.Rect.new(r.x + 2.0, r.y, r.w - 4.0, 1.0), c);
    gui.fillRect(ui.Rect.new(r.x + 2.0, y1 - 1.0, r.w - 4.0, 1.0), c);
    gui.fillRect(ui.Rect.new(r.x, r.y + 2.0, 1.0, r.h - 4.0), c);
    gui.fillRect(ui.Rect.new(x1 - 1.0, r.y + 2.0, 1.0, r.h - 4.0), c);
    gui.fillRect(ui.Rect.new(r.x + 1.0, r.y + 1.0, 1.0, 1.0), c);
    gui.fillRect(ui.Rect.new(x1 - 2.0, r.y + 1.0, 1.0, 1.0), c);
    gui.fillRect(ui.Rect.new(r.x + 1.0, y1 - 2.0, 1.0, 1.0), c);
    gui.fillRect(ui.Rect.new(x1 - 2.0, y1 - 2.0, 1.0, 1.0), c);
}

// card draws a box in the look: a sticker, or a rounded card with a soft
// shadow when raised.
fn card(ui.Ui gui, view Look k, ui.Rect r, Rgba8 fill, bool raised, f32 radius, ui.Corners corners = ui.Corners {}) {
    if k.sticker {
        if raised { notched(gui, ui.Rect.new(r.x + 2.0, r.y + 2.0, r.w, r.h), 2.0, k.shadow); }
        notched(gui, r, 2.0, fill);
        notchedOutline(gui, r, k.line);
        return;
    }
    if raised { gui.shadow(r, k.shadow, blur: k.shadowBlur, dy: k.shadowY, rounding: radius); }
    gui.fillRect(r, fill, rounding: radius, corners: corners);
}

// sparkle is a 5 by 5 pixel star, as Pyxra puts on its headers.
fn sparkle(ui.Ui gui, f32 x, f32 y, Rgba8 c) {
    gui.fillRect(ui.Rect.new(x + 2.0, y, 1.0, 5.0), c);
    gui.fillRect(ui.Rect.new(x, y + 2.0, 5.0, 1.0), c);
    gui.fillRect(ui.Rect.new(x + 1.0, y + 1.0, 3.0, 3.0), c);
}

// ---------------------------------------------------------------- icons, as shapes

fn icon(ui.Ui gui, int kind, vec2 c, Rgba8 col) {
    match kind {
        0 => {
            // move: a cross with arrowheads
            gui.line(vec2(c.x - 6.0, c.y), vec2(c.x + 6.0, c.y), col, 1.5);
            gui.line(vec2(c.x, c.y - 6.0), vec2(c.x, c.y + 6.0), col, 1.5);
            gui.fillTriangle(vec2(c.x + 8.0, c.y), vec2(c.x + 4.0, c.y - 3.0), vec2(c.x + 4.0, c.y + 3.0), col);
            gui.fillTriangle(vec2(c.x - 8.0, c.y), vec2(c.x - 4.0, c.y + 3.0), vec2(c.x - 4.0, c.y - 3.0), col);
            gui.fillTriangle(vec2(c.x, c.y - 8.0), vec2(c.x + 3.0, c.y - 4.0), vec2(c.x - 3.0, c.y - 4.0), col);
            gui.fillTriangle(vec2(c.x, c.y + 8.0), vec2(c.x - 3.0, c.y + 4.0), vec2(c.x + 3.0, c.y + 4.0), col);
        },
        1 => {
            // rotate: a ring with an arrowhead
            gui.strokeCircle(c, 6.0, col, 1.5);
            gui.fillTriangle(vec2(c.x + 3.0, c.y - 9.0), vec2(c.x + 8.0, c.y - 6.0), vec2(c.x + 3.0, c.y - 3.0), col);
        },
        2 => {
            // scale: a box and a corner handle
            gui.strokeRect(ui.Rect.new(c.x - 7.0, c.y - 5.0, 11.0, 11.0), col, rounding: 2.0, thickness: 1.5);
            gui.fillRect(ui.Rect.new(c.x + 2.0, c.y - 8.0, 6.0, 6.0), col, rounding: 1.5);
        },
        3 => {
            // snap: a grid of dots
            for i in 0..3 {
                for j in 0..3 { gui.fillCircle(vec2(c.x - 5.0 + 5.0 * f32(i), c.y - 5.0 + 5.0 * f32(j)), 1.4, col); }
            }
        },
        _ => {
            // play
            gui.fillTriangle(vec2(c.x - 4.0, c.y - 6.0), vec2(c.x + 6.0, c.y), vec2(c.x - 4.0, c.y + 6.0), col);
        },
    }
}

// ---------------------------------------------------------------- the chrome

struct App {
    int mode = 0;
    List<bool> tools = [true, false, false, true, false];
    int shading = 0;
    bool shadingOpen = false;
    bool shadows = true;
    bool isStatic = false;
    f32 exposure = 0.6;
    // where things went, for the scripted mouse
    List<ui.Rect> modeRects;
    List<ui.Rect> toolRects;
    List<ui.Rect> menuRows;
    ui.Rect dropdown = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    ui.Rect toggle = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
}

// modeTabs is the centred mode switcher in the top bar.
fn modeTabs(ui.Ui gui, view Look k, ui.Rect bar, view List<str> labels, ref App app) {
    let padX = 14.0;
    let h = f32(gui.lineHeight()) + 10.0;
    var widths = List<f32>();
    var total = -4.0;
    for l in labels {
        let w = gui.measure(l).ceil() + 2.0 * padX;
        ref widths.push(w);
        total += w + 4.0;
    }
    var x = (bar.x + (bar.w - total) * 0.5).floor();
    let y = (bar.y + (bar.h - h) * 0.5).floor();
    ref app.modeRects.clear();
    for i in 0..labels.len() {
        let r = ui.Rect.new(x, y, widths[i], h);
        ref app.modeRects.push(r);
        let it = gui.interact("mode##{i}", r);
        if it.clicked { app.mode = i; }
        let on = app.mode == i;
        if on && !k.underline {
            card(gui, k, r, k.accent, true, k.tabRadius);
        } else if it.hovered {
            gui.fillRect(r, k.hover, rounding: k.tabRadius);
        }
        if on && k.underline {
            gui.fillRect(ui.Rect.new(r.x + padX, r.bottom() - 3.0, r.w - 2.0 * padX, 2.0), k.accent, rounding: 1.0);
        }
        let tc = on ? (k.underline ? k.text : k.accentText) : (it.hovered ? k.text : k.dim);
        gui.drawText(r.x + padX, y + 5.0, labels[i], tc);
        x += widths[i] + 4.0;
    }
}

// toolStrip is a row of toggle tools with drawn icons, a divider and tooltips.
fn toolStrip(ui.Ui gui, view Look k, ui.Rect strip, view List<str> tips, ref App app) {
    card(gui, k, strip, k.bar, true, k.radius);
    let s = strip.h - 8.0;
    var x = strip.x + 4.0;
    ref app.toolRects.clear();
    for i in 0..tips.len() {
        if i == 3 {
            // a divider between the transform tools and the rest
            gui.fillRect(ui.Rect.new(x + 2.0, strip.y + 8.0, 1.0, strip.h - 16.0), k.sticker ? k.line : k.hover);
            x += 7.0;
        }
        let r = ui.Rect.new(x, strip.y + 4.0, s, s);
        ref app.toolRects.push(r);
        let it = gui.interact("tool##{i}", r);
        if it.clicked { app.tools[i] = !app.tools[i]; }
        let on = app.tools[i];
        if on {
            card(gui, k, r, k.sticker ? k.heading : ui.mixColor(k.bar, k.accent, 0.35), false, k.radius - 2.0);
        } else if it.hovered {
            gui.fillRect(r, k.hover, rounding: k.radius - 2.0);
        }
        icon(gui, i, vec2(r.x + s * 0.5, r.y + s * 0.5), on ? k.text : k.dim);
        if it.hovered { tooltip(gui, k, tips[i]); }
        x += s + 2.0;
    }
}

// tooltip shows text by the mouse, above everything, without taking the mouse.
fn tooltip(ui.Ui gui, view Look k, str text) {
    let m = gui.mousePos();
    let r = ui.Rect.new((m.x + 12.0).floor(), (m.y + 18.0).floor(), gui.measure(text).ceil() + 16.0, f32(gui.lineHeight()) + 8.0);
    gui.beginOverlay("##tooltip", r, input: false);
    card(gui, k, r, k.sticker ? k.heading : k.panel, true, k.radius);
    if !k.sticker { gui.strokeRect(r, k.sticker ? k.line : k.hover, rounding: k.radius); }
    gui.drawText(r.x + 8.0, r.y + 4.0, text, k.text);
    gui.endOverlay();
}

// panelHeader is a section title across the window.
fn panelHeader(ui.Ui gui, view Look k, str title) {
    let r = gui.reserve(0.0, f32(gui.lineHeight()) + 8.0);
    card(gui, k, r, k.heading, false, k.radius * 0.6);
    if k.sticker {
        sparkle(gui, r.x + 7.0, r.y + (r.h * 0.5).floor() - 2.0, k.headingText);
    } else {
        gui.fillCircle(vec2(r.x + 10.0, r.y + r.h * 0.5), 3.0, k.accent);
    }
    gui.drawText(r.x + 20.0, r.y + 4.0, title, k.headingText);
}

// toggle is a switch: a track with a knob that slides across.
fn toggle(ui.Ui gui, view Look k, str label, ref bool on, ref ui.Rect at) : bool {
    let lh = f32(gui.lineHeight());
    let tw = 2.0 * lh;
    let r = gui.reserve(tw + 8.0 + gui.measure(label).ceil(), lh + 4.0);
    at = r;
    let it = gui.interact(label, r);
    if it.clicked { on = !on; }
    let track = ui.Rect.new(r.x, r.y + 2.0, tw, lh);
    let fill = on ? k.accent : (it.hovered ? k.hover : k.theme.frameBg);
    let knobR = (lh * 0.5 - 3.0).floor();
    let kx = on ? track.right() - lh * 0.5 : track.x + lh * 0.5;
    if k.sticker {
        card(gui, k, track, fill, false, 0.0);
        let knob = ui.Rect.new(kx - knobR, track.y + 3.0, 2.0 * knobR, 2.0 * knobR);
        card(gui, k, knob, k.panel, true, 0.0);
    } else {
        gui.fillRect(track, fill, rounding: lh * 0.5);
        if !on { gui.strokeRect(track, k.theme.frameBorder.a > 0 ? k.theme.frameBorder : k.hover, rounding: lh * 0.5); }
        let c = vec2(kx, track.y + lh * 0.5);
        gui.shadow(ui.Rect.new(c.x - knobR, c.y - knobR, 2.0 * knobR, 2.0 * knobR), ui.hex(0x000000, 0.3), blur: 4.0, dy: 1.0, rounding: knobR);
        gui.fillCircle(c, knobR, ui.hex(0xffffff));
    }
    gui.drawText(track.right() + 8.0, r.y + 2.0, label, k.text);
    it.clicked
}

// dropdown is a combo box: a field showing the choice, and a menu in an
// overlay when open. A click outside closes it.
fn dropdown(ui.Ui gui, view Look k, str label, view List<str> items, ref App app) {
    let t = gui.theme();
    let lh = f32(gui.lineHeight());
    let r = gui.reserve(0.0, lh + 2.0 * t.padY);
    app.dropdown = r;
    let it = gui.interact(label, r);
    if it.clicked { app.shadingOpen = !app.shadingOpen; }
    card(gui, k, r, it.hovered ? t.frameBgHover : t.frameBg, false, t.frameRounding);
    if !k.sticker && t.frameBorderSize > 0.0 { gui.strokeRect(r, t.frameBorder, rounding: t.frameRounding); }
    gui.drawText(r.x + t.padX, r.y + t.padY, "{label}: {items[app.shading]}", k.text);
    let cx = r.right() - 12.0;
    let cy = r.y + r.h * 0.5;
    if app.shadingOpen {
        gui.fillTriangle(vec2(cx - 4.0, cy + 2.0), vec2(cx + 4.0, cy + 2.0), vec2(cx, cy - 3.0), k.dim);
    } else {
        gui.fillTriangle(vec2(cx - 4.0, cy - 2.0), vec2(cx, cy + 3.0), vec2(cx + 4.0, cy - 2.0), k.dim);
    }
    ref app.menuRows.clear();
    if !app.shadingOpen { return; }
    let rowH = lh + 6.0;
    let menu = ui.Rect.new(r.x, r.bottom() + 4.0, r.w, rowH * f32(items.len()) + 8.0);
    gui.beginOverlay("{label}##menu", menu);
    card(gui, k, menu, k.panel, true, k.radius);
    if !k.sticker { gui.strokeRect(menu, k.hover, rounding: k.radius); }
    for i in 0..items.len() {
        let row = ui.Rect.new(menu.x + 4.0, menu.y + 4.0 + rowH * f32(i), menu.w - 8.0, rowH);
        ref app.menuRows.push(row);
        let ri = gui.interact("item##{i}", row);
        if ri.hovered { gui.fillRect(row, k.sticker ? k.heading : k.hover, rounding: k.radius - 2.0); }
        if i == app.shading { gui.fillCircle(vec2(row.x + 10.0, row.y + rowH * 0.5), 3.0, k.accent); }
        gui.drawText(row.x + 20.0, row.y + 3.0, items[i], k.text);
        if ri.clicked {
            app.shading = i;
            app.shadingOpen = false;
        }
    }
    gui.endOverlay();
    if gui.isMousePressed(window.MouseButton.Left) && !menu.contains(gui.mousePos()) && !r.contains(gui.mousePos()) {
        app.shadingOpen = false;
    }
}

// statusBar is the line along the bottom.
fn statusBar(ui.Ui gui, view Look k, ui.Rect r, str left, str right) {
    gui.fillRect(r, k.bar);
    gui.fillRect(ui.Rect.new(r.x, r.y, r.w, 1.0), k.sticker ? k.line : k.hover);
    gui.fillCircle(vec2(r.x + 14.0, r.y + r.h * 0.5), 4.0, k.accent);
    gui.drawText(r.x + 24.0, r.y + 5.0, left, k.text);
    gui.drawText(r.right() - gui.measure(right).ceil() - 12.0, r.y + 5.0, right, k.dim);
}

// viewport stands in for the scene: a gradient card with a grid and a gizmo.
fn viewport(ui.Ui gui, view Look k, ui.Rect r) {
    card(gui, k, r, k.panel, true, k.radius * 1.5);
    let inner = r.shrink(6.0);
    gui.fillRectGradient(inner, ui.mixColor(k.panel, k.accent, 0.10), ui.mixColor(k.panel, k.desk, 0.6), rounding: k.radius);
    gui.pushClip(inner);
    var x = inner.x + 20.0;
    while x < inner.right() {
        gui.line(vec2(x, inner.y), vec2(x, inner.bottom()), ui.withAlpha(k.dim, 0.18), 1.0);
        x += 32.0;
    }
    var y = inner.y + 20.0;
    while y < inner.bottom() {
        gui.line(vec2(inner.x, y), vec2(inner.right(), y), ui.withAlpha(k.dim, 0.18), 1.0);
        y += 32.0;
    }
    let c = vec2(inner.x + inner.w * 0.5, inner.y + inner.h * 0.55);
    gui.shadow(ui.Rect.new(c.x - 40.0, c.y - 40.0, 80.0, 80.0), k.shadow, blur: 24.0, dy: 10.0, rounding: 40.0);
    gui.fillCircle(c, 40.0, ui.mixColor(k.panel, k.accent, 0.55));
    gui.strokeCircle(c, 40.0, k.accent, 2.0);
    gui.line(c, vec2(c.x + 60.0, c.y), ui.hex(0xe0605a), 2.5);
    gui.line(c, vec2(c.x, c.y - 60.0), ui.hex(0x78c468), 2.5);
    gui.line(c, vec2(c.x - 42.0, c.y + 42.0), ui.hex(0x6690eb), 2.5);
    gui.popClip();
}

fn frame(ui.Ui gui, view Look k, ref App app) : ui.DrawData {
    gui.beginFrame(W, H);
    gui.fillRect(ui.Rect.new(0.0, 0.0, f32(W), f32(H)), k.desk);
    let top = ui.Rect.new(0.0, 0.0, f32(W), 40.0);
    gui.fillRectGradient(top, k.barTop, k.bar);
    gui.fillRect(ui.Rect.new(0.0, 39.0, f32(W), 1.0), k.sticker ? k.line : k.hover);
    gui.drawText(14.0, 11.0, "claymore", k.headingText);
    modeTabs(gui, k, top, ["Scene", "Script", "Assets", "Play"], ref app);
    viewport(gui, k, ui.Rect.new(12.0, 96.0, f32(W) - 340.0, f32(H) - 96.0 - 40.0));
    toolStrip(gui, k, ui.Rect.new(12.0, 50.0, 182.0, 36.0), ["Move", "Rotate", "Scale", "Snap to grid", "Play"], ref app);
    if gui.beginWindow("Inspector", ui.Rect.new(f32(W) - 314.0, 50.0, 300.0, f32(H) - 50.0 - 40.0)) {
        panelHeader(gui, k, "Transform");
        gui.sliderFloat("Exposure", ref app.exposure, 0.0, 1.0);
        if gui.button("Reset") { app.exposure = 0.5; }
        gui.sameLine();
        // a button of its own colour for just this one: push a theme
        var danger = gui.theme();
        danger.button = ui.mixColor(danger.button, ui.hex(0xe0605a), 0.35);
        danger.buttonHover = ui.mixColor(danger.button, ui.hex(0xe0605a), 0.5);
        gui.pushTheme(danger);
        gui.button("Delete");
        gui.popTheme();
        panelHeader(gui, k, "Rendering");
        dropdown(gui, k, "Shading", ["Lit", "Unlit", "Wireframe", "Normals"], ref app);
        toggle(gui, k, "Cast shadows", ref app.shadows, ref app.toggle);
        var r = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
        toggle(gui, k, "Static", ref app.isStatic, ref r);
        gui.progressBar(0.7, "Baking lights 70%");
        gui.endWindow();
    }
    let shading = ["Lit", "Unlit", "Wireframe", "Normals"];
    statusBar(gui, k, ui.Rect.new(0.0, f32(H) - 28.0, f32(W), 28.0), "Ready", "{shading[app.shading]} · 60 fps");
    gui.endFrame()
}

fn click(ui.Ui gui, ui.Rect r) {
    gui.mouseMove(r.x + r.w * 0.5, r.y + r.h * 0.5);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn main() {
    for k in [modern(), pixel(), soft()] {
        let gui = ui.new(theme: k.theme);
        var app = App { modeRects: [], toolRects: [], menuRows: [] };
        frame(gui, k, ref app);                      // the first frame places everything
        click(gui, app.modeRects[1]);                // the Script mode
        frame(gui, k, ref app);
        click(gui, app.toolRects[1]);                // rotate on
        frame(gui, k, ref app);
        click(gui, app.toggle);                      // shadows off
        frame(gui, k, ref app);
        click(gui, app.dropdown);                    // open the menu
        frame(gui, k, ref app);
        let row = app.menuRows[2];
        gui.mouseMove(row.x + 30.0, row.y + row.h * 0.5);
        frame(gui, k, ref app);                      // the overlay takes the mouse
        let d = frame(gui, k, ref app);              // Wireframe under the mouse
        var img = image.Image.new(W, H);
        gui.render(d, ref img);
        print("{k.name}: {d.triangleCount()} triangles in {d.cmds.len()} commands, image {ui.imageChecksum(img):x}");

        click(gui, row);                             // pick Wireframe
        frame(gui, k, ref app);
        gui.mouseMove(app.toolRects[3].x + 4.0, app.toolRects[3].y + 4.0);
        frame(gui, k, ref app);                      // the Snap tooltip
        let tip = frame(gui, k, ref app);
        var img2 = image.Image.new(W, H);
        gui.render(tip, ref img2);
        print("  mode {app.mode}, tools {app.tools}, shading {app.shading}, menu open {app.shadingOpen}, shadows {app.shadows}; tooltip frame {ui.imageChecksum(img2):x}");
    }
}
