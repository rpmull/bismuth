// Icons: SVG images (svg.bi) a context holds, drawn at any size. Each is
// rasterized into the font atlas once per pixel size (and colour) it is
// drawn at, and drawn from there texel for texel as text is, so it is
// crisp at every DPI scale and batches with the text and shapes around it.
//
//     let play = gui.loadIconFile("assets/icons/play.svg")?;
//     if gui.iconButton("Play", play, 16.0, gui.theme().text) { start(); }
//     gui.drawIcon(play, ui.Rect.new(8.0, 8.0, 32.0, 32.0));     // in its own colours
//
// With a tint an icon is a silhouette in that colour: its coverage,
// whatever its colours, as a toolbar's monochrome icons want. With none
// it shows in its own colours, currentColor being the theme's text
// colour. Sizes given to icon and iconButton are at DPI scale 1, as font
// sizes are; drawIcon's rectangle is in pixels, as drawImage's is.

import std.io.fs;

// Icon names an image addIcon or loadIcon gave a context.
struct Icon {
    int id = 0;         // 1 and up, in the order they were added; 0 is none
}

// IconKey is one rasterization of an icon: w x h pixels, as a silhouette
// (mask) or in its colours with currentColor as color.
struct IconKey {
    int icon;
    int w;
    int h;
    bool mask;
    u32 color;
}

// IconBake is where a rasterization is in the atlas.
struct IconBake {
    int ax;
    int ay;
    int w;
    int h;
}

priv fn packColor(Rgba8 c) : u32 { (u32(c.r) << 24) | (u32(c.g) << 16) | (u32(c.b) << 8) | u32(c.a) }

impl State {
    fn addIcon(ref self, Svg svg) : Icon {
        ref self.icons.push(svg);
        Icon { id: self.icons.len() }
    }

    fn checkIcon(view self, Icon icon) {
        if icon.id < 1 || icon.id > self.icons.len() { panic("ui: no icon {icon.id}: addIcon and loadIcon number them"); }
    }

    // bakeIcon rasterizes an icon at w x h pixels into the atlas, unless
    // that is done already, and says where it went.
    fn bakeIcon(ref self, Icon icon, int w, int h, bool mask, Rgba8 color) : IconBake {
        self.checkIcon(icon);
        let key = IconKey { icon: icon.id, w: w, h: h, mask: mask, color: mask ? 0 : packColor(color) };
        let have = self.iconBakes.get(key);
        if have != null { return have; }
        let white = rgba(255, 255, 255, 255);
        let px = self.icons[icon.id - 1].rasterizeRgba(w, h, mask ? white : color);
        let at = ref self.face.atlas.alloc(w, h);
        let ax = int(at.x);
        let ay = int(at.y);
        if mask {
            // the coverage alone, white as glyphs are
            var cov = List<u8>.withCapacity(w * h);
            for k in 0..w * h { ref cov.push(px[k * 4 + 3]); }
            ref self.face.atlas.blit(ax, ay, GlyphBitmap { x0: 0, y0: 0, w: w, h: h, pixels: cov });
        } else {
            ref self.face.atlas.blitRgba(ax, ay, w, h, px);
        }
        let b = IconBake { ax: ax, ay: ay, w: w, h: h };
        ref self.iconBakes.set(key, b);
        b
    }

    // drawIcon draws an icon fitted into r (its aspect ratio kept, centred),
    // on whole pixels.
    fn drawIcon(ref self, Icon icon, Rect r, Rgba8? tint) {
        let x = r.x.round();
        let y = r.y.round();
        let w = int(r.w.round());
        let h = int(r.h.round());
        if w <= 0 || h <= 0 { return; }
        let b = ref self.bakeIcon(icon, w, h, tint != null, self.theme.text);
        let c = tint ?? rgba(255, 255, 255, 255);
        let l = self.layer();
        if l < 0 {
            ref self.root.sprite(x, y, b.ax, b.ay, w, h, c);
        } else {
            ref self.windows[l].list.sprite(x, y, b.ax, b.ay, w, h, c);
        }
    }

    // iconImage places an icon size x size (at scale 1) as an item.
    fn iconImage(ref self, Icon icon, f32 size, Rgba8? tint) {
        let px = (size * self.scale).round();
        let r = ref self.place(px, px);
        ref self.accessItem(0, window.AccessRole.Image, "", r);
        if self.visible(r) { ref self.drawIcon(icon, r, tint); }
    }

    // iconButton is a button showing an icon size x size (at scale 1),
    // drawn pressed while selected (a tool that is on).
    fn iconButton(ref self, view str label, Icon icon, f32 size, Rgba8? tint, bool selected) : bool {
        let id = self.id(label);
        let t = self.theme;
        let px = (size * self.scale).round();
        let pad = t.padY.round();
        let r = ref self.place(px + 2.0 * pad, px + 2.0 * pad);
        let i = ref self.behave(id, r);
        let an = ref self.accessItem(id, window.AccessRole.Button, shown(label), r);
        if an >= 0 {
            self.anodes[an].actions = [window.AccessAction.Press];
            self.anodes[an].selected = selected;
        }
        if self.visible(r) {
            let bg = (i.held && i.hovered) || selected ? t.buttonActive : (i.hovered ? t.buttonHover : t.button);
            ref self.drawFrame(r, bg, true);
            ref self.drawIcon(icon, Rect.new(r.x + pad, r.y + pad, px, px), tint);
        }
        i.clicked
    }
}

impl Ui {
    // addIcon gives a parsed SVG to the context to draw (icon, iconButton,
    // drawIcon).
    fn addIcon(view self, Svg svg) : Icon { ref self.s.addIcon(svg) }

    // loadIcon parses SVG text and adds it.
    fn loadIcon(view self, str svgText) : Icon ! SvgError {
        let svg = Svg.parse(svgText)?;
        ref self.s.addIcon(svg)
    }

    // loadIconFile reads an .svg file and adds it.
    fn loadIconFile(view self, str path) : Icon ! SvgError {
        let r = fs.readText(path);
        if r.isErr() { return SvgError.Io("{path}: {r.err()}"); }
        let svg = Svg.parse(r.or(""))?;
        ref self.s.addIcon(svg)
    }

    // iconSvg is a copy of the SVG an icon draws.
    fn iconSvg(view self, Icon icon) : Svg {
        self.s.checkIcon(icon);
        self.s.icons[icon.id - 1]
    }

    // icon shows an icon size x size pixels at DPI scale 1 (size times
    // scale() in fact), as a silhouette in tint, or in its own colours
    // without one.
    fn icon(view self, Icon icon, f32 size = 16.0, Rgba8? tint = null) { ref self.s.iconImage(icon, size, tint); }

    // iconButton is a button showing an icon (as icon) inside its frame,
    // drawn pressed while selected; it reports whether it was clicked.
    fn iconButton(view self, str label, Icon icon, f32 size = 16.0, Rgba8? tint = null, bool selected = false) : bool {
        ref self.s.iconButton(label, icon, size, tint, selected)
    }

    // drawIcon draws an icon fitted into r, in pixels (as large as fits,
    // centred), on whole pixels: a silhouette in tint, or in its own
    // colours without one.
    fn drawIcon(view self, Icon icon, Rect r, Rgba8? tint = null) { ref self.s.drawIcon(icon, r, tint); }
}
