// std.ui's text shadow: off by default; a hard shadow at the theme's
// offset or a soft one of faint copies, drawn just before its glyphs, its
// alpha following the text's; on the built-in widgets' text, through
// pushTheme, and scaled with the theme.
import std.ui;
import std.gfx.image;

// counts the vertices of colour c in d (a glyph is four)
fn count(view ui.DrawData d, Rgba8 c) : int {
    var n = 0;
    for v in d.vertices {
        if v.color == c { n += 1; }
    }
    n
}

fn canvas(view ui.DrawData d, ui.Ui gui, int w, int h) : image.Image {
    var img = image.Image.new(w, h);
    for y in 0..h {
        for x in 0..w { img[x, y] = image.Color.new(0, 0, 0); }
    }
    gui.render(d, ref img);
    img
}

// counts pixels that are pure red-ish (shadow) and white-ish (text)
fn tally(view image.Image img, int w, int h) : (int, int) {
    var red = 0;
    var white = 0;
    for y in 0..h {
        for x in 0..w {
            let c = img[x, y];
            if c.r > 128 && c.g < 64 && c.b < 64 { red += 1; }
            if c.r > 200 && c.g > 200 && c.b > 200 { white += 1; }
        }
    }
    (red, white)
}

fn main() {
    let white = ui.rgba(255, 255, 255, 255);
    let red = ui.rgba(255, 0, 0, 255);
    let def = ui.Theme {};
    print("default: textShadow alpha {def.textShadow.a}, offset {def.textShadowX},{def.textShadowY}, blur {def.textShadowBlur}");

    // off by default: one quad per glyph
    let plain = ui.new();
    plain.beginFrame(80, 40);
    plain.drawText(4.0, 4.0, "HI", white);
    let pd = plain.endFrame();
    print("off: {pd.vertices.len()} vertices, {count(pd, white)} white");

    // hard shadow: a copy of each glyph, before it, at the offset
    let hard = ui.new(theme: ui.Theme { textShadow: red });
    hard.beginFrame(80, 40);
    hard.drawText(4.0, 4.0, "HI", white);
    let hd = hard.endFrame();
    print("hard: {hd.vertices.len()} vertices, {count(hd, red)} shadow, {count(hd, white)} white");
    print("shadow first: {hd.vertices[0].color == red}, last is text: {hd.vertices[hd.vertices.len() - 1].color == white}");
    let dx = hd.vertices[0].pos.x - hd.vertices[8].pos.x;
    let dy = hd.vertices[0].pos.y - hd.vertices[8].pos.y;
    print("shadow's offset from its glyph: {dx},{dy}");
    let (r1, w1) = tally(canvas(hd, hard, 80, 40), 80, 40);
    let (r0, w0) = tally(canvas(pd, plain, 80, 40), 80, 40);
    print("pixels: off red {r0} white {w0}; on red {r1 > 0} white {w1 == w0}");

    // the shadow's alpha follows the text's
    hard.beginFrame(80, 40);
    hard.drawText(4.0, 4.0, "H", ui.rgba(255, 255, 255, 128));
    hard.drawText(4.0, 20.0, "H", ui.rgba(255, 255, 255, 0));
    let ad = hard.endFrame();
    print("half-alpha text: shadow alpha {ad.vertices[0].color.a}; invisible text: {ad.vertices.len()} vertices");
    var half = ui.Theme { textShadow: ui.rgba(0, 0, 0, 128) };
    let hs = ui.new(theme: half);
    hs.beginFrame(80, 40);
    hs.drawText(4.0, 4.0, "H", ui.rgba(255, 255, 255, 128));
    print("half-alpha shadow under half-alpha text: {hs.endFrame().vertices[0].color.a}");

    // soft: nine faint copies, together nearly as dark as the hard one
    let soft = ui.new(theme: ui.Theme { textShadow: red, textShadowBlur: 1.0 });
    soft.beginFrame(80, 40);
    soft.drawText(4.0, 4.0, "H", white);
    let sd = soft.endFrame();
    let faint = sd.vertices[0].color;
    print("soft: {sd.vertices.len()} vertices, copies alpha {faint.a}, {count(sd, faint)} faint");

    // a zero offset without blur draws none
    let none = ui.new(theme: ui.Theme { textShadow: red, textShadowX: 0.0, textShadowY: 0.0 });
    none.beginFrame(80, 40);
    none.drawText(4.0, 4.0, "H", white);
    print("zero offset: {none.endFrame().vertices.len()} vertices");

    // drawTextIn, clipped or not, shadows too
    hard.beginFrame(80, 40);
    hard.drawTextIn(ui.Rect.new(0.0, 0.0, 12.0, 30.0), 4.0, 4.0, "HI", white);
    let cd = hard.endFrame();
    print("drawTextIn: {count(cd, red) > 0} shadow, {count(cd, white) > 0} text");

    // the built-in widgets' text
    let w = ui.new(theme: ui.Theme { textShadow: red });
    var on = true;
    var name = "ab";
    w.beginFrame(300, 200);
    if w.beginWindow("Win", ui.Rect.new(0.0, 0.0, 300.0, 200.0)) {
        w.label("L");
        w.button("B");
        w.checkbox("C", ref on);
        w.textField("F", ref name);
        w.endWindow();
    }
    let wd = w.endFrame();
    print("widgets: shadow glyphs {count(wd, red) / 4}, text glyphs {count(wd, white) / 4}");

    // pushTheme turns it on for some text only
    let p = ui.new();
    p.beginFrame(100, 60);
    var t = p.theme();
    t.textShadow = red;
    p.pushTheme(t);
    p.drawText(0.0, 0.0, "AB", white);
    p.popTheme();
    p.drawText(0.0, 20.0, "CD", white);
    let ptd = p.endFrame();
    print("pushTheme: shadow glyphs {count(ptd, red) / 4}, text glyphs {count(ptd, white) / 4}");

    // scaled with the theme
    let big = ui.new(theme: ui.Theme { textShadow: red, textShadowBlur: 1.5 }, scale: 2.0).theme();
    print("at scale 2: offset {big.textShadowX},{big.textShadowY}, blur {big.textShadowBlur}");
}
