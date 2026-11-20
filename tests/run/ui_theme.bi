// std.ui's Claymore themes: the palette tables and their ids, palettes
// resolved from the core colours, Theme.fromPalette under each appearance,
// the Pixel sticker frame pixel by pixel, the window shadows, and whole
// frames as checksums.
import std.ui;
import std.gfx.image;

fn fill(ref image.Image img, image.Color c) {
    for y in 0..img.h {
        for x in 0..img.w { img[x, y] = c; }
    }
}

fn col(Rgba8 c) : str { "({c.r}, {c.g}, {c.b}, {c.a})" }

fn px(view image.Image img, int x, int y) : str {
    let c = img[x, y];
    "({c.r}, {c.g}, {c.b})"
}

fn panel(ui.Ui gui) : ui.DrawData {
    var wire = true;
    var count = 7;
    var name = "ryan";
    gui.beginFrame(200, 136);
    if gui.beginWindow("Settings", ui.Rect.new(8.0, 8.0, 180.0, 116.0)) {
        gui.button("Save");
        gui.sameLine();
        gui.checkbox("Wire", ref wire);
        gui.sliderInt("N", ref count, 0, 10);
        gui.textField("Name", ref name);
        gui.progressBar(0.5);
        gui.endWindow();
    }
    gui.endFrame()
}

fn render(view ui.Theme t) : image.Image {
    let gui = ui.new(theme: t);
    panel(gui);
    let d = panel(gui);
    var img = image.Image.new(200, 136);
    fill(ref img, image.Color.new(0, 0, 0));
    gui.render(d, ref img);
    img
}

fn main() {
    // the tables
    var ids = StrBuf.new();
    for t in ui.PixelTheme.all() { ref ids.write("{t.id()}{t.isDark() ? "*" : ""} "); }
    print("themes: {ids.str()}");
    var accents = StrBuf.new();
    for a in ui.Accent.all() { ref accents.write("{a.id()} "); }
    print("accents: {accents.str()}");
    for t in ui.PixelTheme.all() {
        if (ui.PixelTheme.fromId(t.id())?.name() ?? "") != t.name() { print("{t.name()} does not round-trip"); }
    }
    print("deepsea is {ui.PixelTheme.fromId("deepsea")?.name() ?? "?"}, rose swatch {col(ui.Accent.Rose.swatch())}, \"nope\" is {ui.Accent.fromId("nope") == null ? "null" : "?"}");

    let m = ui.Palette.claymore();
    print("midnight+cobalt: accent {col(m.accent)}, bg0 {col(m.bg0)}, innerHi {col(m.innerHi)}, shadow {col(m.shadow)}, dark {m.isDark()}");
    let cream = ui.Palette.pixel(ui.PixelTheme.Cream, ui.Accent.Rose);
    print("cream+rose: innerHi {col(cream.innerHi)}, innerLo {col(cream.innerLo)}, dark {cream.isDark()}");

    // a palette of only the core colours gets the rest derived
    let g = ui.Palette.graphite().resolved();
    print("graphite resolved: sunken {col(g.sunken)}, line {col(g.line)}, heading {col(g.heading)}, hover {col(g.hover)}, danger {col(g.danger)}");

    // appearances and presets
    for p in ui.Preset.all() {
        let a = ui.Appearance.fromPreset(p);
        print("{p.id()}: {a.controls.id()} controls, {a.windows.id()} windows, {a.density.id()} -> {a.preset()?.id() ?? "custom"}");
    }
    let custom = ui.Appearance { controls: ui.ControlStyle.Pixel, density: ui.Density.Spacious };
    print("pixel + spacious is {custom.preset()?.id() ?? "custom"}; ids back: {ui.WindowStyle.fromId("hard")?.name() ?? "?"}, {ui.Density.fromId("compact")?.name() ?? "?"}");

    // fromPalette's metrics and colours per appearance
    for p in ui.Preset.all() {
        let t = ui.Theme.claymore(look: ui.Appearance.fromPreset(p));
        print("{p.id()}: pad {t.padX}x{t.padY}, spacing {t.spacingY}, border {t.frameBorder}, notch {t.frameNotch}, button {col(t.button)}, field {col(t.frameBg)}, window {col(t.windowBg)}, shadow {col(t.windowShadow)}+{t.windowShadowOffset}");
    }
    let lightSoft = ui.Theme.claymore(ui.PixelTheme.Frost, ui.Accent.Teal);
    print("frost soft: border {lightSoft.frameBorder} (light themes outline filled controls)");
    let scaled = ui.Theme.claymore(look: ui.Appearance.fromPreset(ui.Preset.Pixel)).scaled(1.5);
    print("pixel at 1.5: border {scaled.frameBorder}, notch {scaled.frameNotch}, shadow {scaled.frameShadowOffset}, window shadow {scaled.windowShadowOffset}");

    // the default theme draws as before: no outlines, no shadows
    let def = ui.Theme {};
    print("default: border {def.frameBorder}, {def.controlStyle.id()} controls, {def.windowStyle.id()} windows");

    // the Pixel sticker, pixel by pixel. Save is the first item: its box
    // starts at the window's content corner.
    let pt = ui.Theme.claymore(ui.PixelTheme.Cream, ui.Accent.Rose, ui.Appearance.fromPreset(ui.Preset.Pixel));
    let img = render(pt);
    let gui = ui.new(theme: pt);
    panel(gui);
    panel(gui);
    let x0 = 8 + int(pt.windowPad);
    let y0 = 8 + int(gui.lineHeight()) + 2 * int(pt.padY) + int(pt.windowPad);
    print("sticker at ({x0}, {y0}): outline {col(pt.frameBorderColor)}, shadow {col(pt.frameShadow)}");
    print("  corner {px(img, x0, y0)} (the window), notch {px(img, x0 + 1, y0)}, top {px(img, x0 + 2, y0)}, step {px(img, x0 + 1, y0 + 1)}");
    print("  inner highlight {px(img, x0 + 4, y0 + 1)}, fill {px(img, x0 + 4, y0 + 4)}");
    print("window shadow (hard, 4px): inside the window {px(img, 8 + 3, 60)}, outline {px(img, 8 + 179, 60)}, shadow {px(img, 8 + 182, 60)}, past it {px(img, 8 + 186, 60)}");
    print("pixel: image {ui.imageChecksum(img):x}");

    // whole frames in the other looks
    for p in [ui.Preset.Modern, ui.Preset.Studio, ui.Preset.Minimal, ui.Preset.Soft, ui.Preset.Blueprint] {
        let t = ui.Theme.claymore(ui.PixelTheme.Steel, ui.Accent.Mint, ui.Appearance.fromPreset(p));
        print("steel {p.id()}: image {ui.imageChecksum(render(t)):x}");
    }
    print("medieval: image {ui.imageChecksum(render(ui.Theme.fromPalette(ui.Palette.medieval()))):x}");
}
