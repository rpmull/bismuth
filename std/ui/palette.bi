// Palettes: Claymore's editor colour model (external/imgui/
// imgui_claymore_style.cpp in ryan/claymore). A Palette is a few
// semantic colours; Theme.fromPalette (theme.bi) turns one into every
// colour a widget draws with, the way Clay_ApplyEditorStyle fills ImGui's.
//
// The built-in looks are base themes that share geometry and differ only
// in colour, crossed with accent schemes: PixelTheme.Midnight with
// Accent.Cobalt is Claymore's default. Both persist by id string
// ("midnight", "cobalt"), the same ids Claymore saves, so a setting can
// move between the two.

// hex is a colour written 0xRRGGBB, with an alpha from 0 to 1.
fn hex(int rgb, f32 alpha = 1.0) : Rgba8 {
    rgba((rgb >> 16) & 0xff, (rgb >> 8) & 0xff, rgb & 0xff, int((alpha * 255.0).round()))
}

// mixColor is a + (b - a) * t, alpha included.
fn mixColor(Rgba8 a, Rgba8 b, f32 t) : Rgba8 {
    rgba(mixByte(a.r, b.r, t), mixByte(a.g, b.g, t), mixByte(a.b, b.b, t), mixByte(a.a, b.a, t))
}

priv fn mixByte(u8 a, u8 b, f32 t) : int { int((f32(a) + (f32(b) - f32(a)) * t).round()) }

// withAlpha is c with alpha a, from 0 to 1.
fn withAlpha(Rgba8 c, f32 a) : Rgba8 { rgba(int(c.r), int(c.g), int(c.b), int((a * 255.0).round())) }

// scaleAlpha multiplies c's alpha by k.
fn scaleAlpha(Rgba8 c, f32 k) : Rgba8 { rgba(int(c.r), int(c.g), int(c.b), int((f32(c.a) * k).round())) }

// luma is c's brightness, 0 to 1.
fn luma(Rgba8 c) : f32 { (f32(c.r) * 0.299 + f32(c.g) * 0.587 + f32(c.b) * 0.114) / 255.0 }

// Palette is ClayEditorPalette. The first eleven colours are the core;
// the pixel-chrome colours after them are derived from the core when left
// at zero alpha (see resolved), so a palette can give just the core.
struct Palette {
    Rgba8 accent;           // selection, checks, slider grabs
    Rgba8 accentSoft;       // hovers and active fields lean towards it
    Rgba8 accentMuted;
    Rgba8 bg00;             // the desk, behind everything
    Rgba8 bg0;              // panels and windows
    Rgba8 bg1;              // bars
    Rgba8 bg2;              // raised controls
    Rgba8 bg3;              // muted: scrollbar grabs
    Rgba8 text;
    Rgba8 textDim;
    Rgba8 warning;

    // Pixel chrome, the vocabulary of Pyxra's cozy look: "sticker" frames
    // with a 1px outline, notched corners, an inner top highlight and a
    // hard, unblurred drop shadow.
    Rgba8 sunken = rgba(0, 0, 0, 0);       // inputs, wells, scrollbar tracks
    Rgba8 line = rgba(0, 0, 0, 0);         // the outline of every frame and window
    Rgba8 innerHi = rgba(0, 0, 0, 0);      // 1px inner top highlight on raised controls (alpha 0 = none)
    Rgba8 innerLo = rgba(0, 0, 0, 0);      // 1px inner top shadow in wells and pressed controls (alpha 0 = none)
    Rgba8 shadow = rgba(0, 0, 0, 0);       // hard drop shadow under raised controls (alpha 0 = none)
    Rgba8 popupShadow = rgba(0, 0, 0, 0);  // hard drop shadow under windows (alpha 0 = none)
    Rgba8 heading = rgba(0, 0, 0, 0);      // title bars and headers
    Rgba8 headingText = rgba(0, 0, 0, 0);
    Rgba8 hover = rgba(0, 0, 0, 0);        // hover fill for buttons and rows
    Rgba8 danger = rgba(0, 0, 0, 0);
    f32 shadowOffset = 0.0;         // pixels at scale 1
    f32 popupShadowOffset = 0.0;
}

impl Palette {
    // resolved fills the pixel-chrome colours left unset from the core
    // ones, as Claymore's ResolvePalette does.
    fn resolved(view self) : Palette {
        var p = self;
        if p.sunken.a == 0 { p.sunken = mixColor(p.bg1, p.bg2, 0.68); }
        if p.line.a == 0 { p.line = withAlpha(mixColor(p.bg3, p.text, 0.12), 0.78); }
        if p.heading.a == 0 { p.heading = mixColor(p.bg00, p.bg1, 0.36); }
        if p.headingText.a == 0 { p.headingText = mixColor(p.textDim, p.text, 0.70); }
        if p.hover.a == 0 { p.hover = mixColor(p.bg2, p.accentSoft, 0.10); }
        if p.danger.a == 0 { p.danger = rgba(214, 97, 97, 255); }
        p
    }

    // isDark is whether the text is light, so the panels are dark.
    fn isDark(view self) : bool { int(self.text.r) + int(self.text.g) + int(self.text.b) >= 383 }

    // pixel is a built-in theme with an accent: Clay_PixelEditorPalette.
    fn pixel(PixelTheme theme, Accent accent) : Palette {
        let t = theme.def();
        let a = accent.def();
        Palette {
            accent: hex(a.accent), accentSoft: hex(a.mid), accentMuted: hex(a.deep),
            bg00: hex(t.desk), bg0: hex(t.panel), bg1: hex(t.bars), bg2: hex(t.raised), bg3: hex(t.muted),
            sunken: hex(t.sunken), line: hex(t.line),
            text: hex(t.text), textDim: hex(t.textDim), warning: hex(t.warning), danger: hex(t.danger),
            heading: hex(t.heading), headingText: hex(t.headingText), hover: hex(t.hover),
            shadow: hex(t.shadow, t.shadowAlpha), popupShadow: hex(t.popupShadow, t.popupShadowAlpha),
            // light paper gets a white top highlight; dark themes a faint one
            // in their own ink, so cool themes are not lit warm
            innerHi: t.dark ? hex(t.text, 0.10) : hex(0xffffff),
            innerLo: t.dark ? hex(0x000000, 0.28) : hex(t.line, 0.16),
            shadowOffset: 2.0, popupShadowOffset: 4.0,
        }
    }

    // claymore is Claymore's out-of-the-box palette: Midnight with Cobalt.
    fn claymore() : Palette { Palette.pixel(PixelTheme.Midnight, Accent.Cobalt) }

    // graphite is the neutral palette Claymore shipped before the pixel look.
    fn graphite() : Palette {
        Palette {
            accent: rgba(92, 120, 153, 255), accentSoft: rgba(112, 135, 166, 255), accentMuted: rgba(74, 79, 87, 255),
            bg00: rgba(38, 38, 41, 255), bg0: rgba(46, 46, 48, 255), bg1: rgba(54, 55, 56, 255),
            bg2: rgba(61, 62, 64, 255), bg3: rgba(77, 78, 80, 255),
            text: rgba(230, 230, 232, 255), textDim: rgba(156, 161, 168, 255), warning: rgba(230, 153, 74, 255),
        }
    }

    // solarized is Claymore's legacy blue-toned look.
    fn solarized() : Palette {
        Palette {
            accent: rgba(77, 148, 250, 255), accentSoft: rgba(56, 115, 209, 255), accentMuted: rgba(41, 79, 140, 255),
            bg00: rgba(20, 23, 28, 255), bg0: rgba(26, 28, 33, 255), bg1: rgba(33, 36, 43, 255),
            bg2: rgba(43, 46, 56, 255), bg3: rgba(61, 64, 77, 255),
            text: rgba(237, 240, 245, 255), textDim: rgba(153, 163, 179, 255), warning: rgba(245, 189, 89, 255),
        }
    }

    // medieval is worn papyrus with brown ink.
    fn medieval() : Palette {
        Palette {
            accent: rgba(120, 87, 43, 255), accentSoft: rgba(153, 122, 77, 255), accentMuted: rgba(105, 77, 46, 255),
            bg00: rgba(204, 186, 148, 255), bg0: rgba(230, 214, 179, 255), bg1: rgba(240, 227, 194, 255),
            bg2: rgba(219, 201, 163, 255), bg3: rgba(194, 176, 138, 255),
            text: rgba(56, 43, 26, 255), textDim: rgba(99, 79, 54, 255), warning: rgba(153, 51, 33, 255),
        }
    }
}

// PixelTheme is ClayPixelTheme: a base theme, light or dark.
enum PixelTheme { Frost, Cream, Pastel, Steel, Cobalt, Cocoa, Fjord, Slate, DeepSea, Midnight, Obsidian }

// Accent is ClayPixelAccent: an accent scheme for any base theme.
enum Accent { Cobalt, Blue, Mint, Rose, Violet, Peach, Ice, Teal, Seafoam, Indigo }

// PixelThemeDef is one row of Claymore's kThemes table, colours as 0xRRGGBB.
struct PixelThemeDef {
    str id;
    str name;
    bool dark;
    int desk; int panel; int bars; int raised; int muted; int sunken; int line;
    int text; int textDim; int warning; int danger;
    int heading; int headingText; int hover;
    int shadow; f32 shadowAlpha;
    int popupShadow; f32 popupShadowAlpha;
}

// AccentDef is a bright accent, a mid and a deep (Pyxra's accent,
// accent-2 and accent-deep), as 0xRRGGBB.
struct AccentDef {
    str id;
    str name;
    int accent; int mid; int deep;
}

impl PixelTheme {
    fn all() : List<PixelTheme> {
        [PixelTheme.Frost, PixelTheme.Cream, PixelTheme.Pastel, PixelTheme.Steel, PixelTheme.Cobalt, PixelTheme.Cocoa,
         PixelTheme.Fjord, PixelTheme.Slate, PixelTheme.DeepSea, PixelTheme.Midnight, PixelTheme.Obsidian]
    }

    fn id(view self) : str { self.def().id }          // "frost", "deepsea", ...
    fn name(view self) : str { self.def().name }      // "Frost", "Deep Sea", ...
    fn isDark(view self) : bool { self.def().dark }
    fn swatch(view self) : Rgba8 { hex(self.def().panel) }   // the panel colour

    // fromId is the theme saved as id, or null.
    fn fromId(view str id) : PixelTheme? {
        for t in PixelTheme.all() {
            if t.id() == id { return t; }
        }
        null
    }

    fn def(view self) : PixelThemeDef {
        match self {
            // Off-white blue paper, slate ink, cool blue shadows.
            Frost => PixelThemeDef { id: "frost", name: "Frost", dark: false,
                desk: 0xd5dfea, panel: 0xf3f7fb, bars: 0xe5edf6, raised: 0xfbfdff, muted: 0xa8b8ca, sunken: 0xffffff, line: 0x53667e,
                text: 0x243349, textDim: 0x5d6d82, warning: 0x9b6734, danger: 0xc24f5e,
                heading: 0xdce8f5, headingText: 0x2f4c78, hover: 0xe3eefa,
                shadow: 0xb6c4d4, shadowAlpha: 1.00, popupShadow: 0x2b3a50, popupShadowAlpha: 0.28 },
            // Pyxra's cozy theme: cream paper and butter headers.
            Cream => PixelThemeDef { id: "cream", name: "Cream", dark: false,
                desk: 0xe7e4df, panel: 0xfffaf0, bars: 0xf1ebe0, raised: 0xfff3da, muted: 0xb9b0a8, sunken: 0xfffdf5, line: 0x56657c,
                text: 0x333b4c, textDim: 0x686c78, warning: 0x9b6734, danger: 0xb6586c,
                heading: 0xffe9b0, headingText: 0x62495e, hover: 0xfff0cf,
                shadow: 0xaba0a5, shadowAlpha: 1.00, popupShadow: 0xaaa0a4, popupShadowAlpha: 1.00 },
            // Lavender paper with mint headers and pink hovers.
            Pastel => PixelThemeDef { id: "pastel", name: "Pastel", dark: false,
                desk: 0xe8e2ef, panel: 0xfcf9fd, bars: 0xf2ecf7, raised: 0xfff7fb, muted: 0xc2b6cf, sunken: 0xffffff, line: 0x6b5f82,
                text: 0x3a3350, textDim: 0x766c89, warning: 0x9b6734, danger: 0xc05672,
                heading: 0xdff3e8, headingText: 0x3d6b58, hover: 0xfbeaf3,
                shadow: 0xcfc2dc, shadowAlpha: 1.00, popupShadow: 0x3a3350, popupShadowAlpha: 0.25 },
            // Mid blue-grey: dark enough to rest the eyes, light enough not to loom.
            Steel => PixelThemeDef { id: "steel", name: "Steel", dark: true,
                desk: 0x39424e, panel: 0x47515d, bars: 0x505b68, raised: 0x5b6776, muted: 0x74818f, sunken: 0x3e4753, line: 0x1f252d,
                text: 0xeef2f6, textDim: 0xb3bec9, warning: 0xf0c070, danger: 0xf08a8a,
                heading: 0x55616e, headingText: 0xd6e6f5, hover: 0x65727f,
                shadow: 0x161b21, shadowAlpha: 0.50, popupShadow: 0x161b21, popupShadowAlpha: 0.45 },
            // Deep blue night with butter headings.
            Cobalt => PixelThemeDef { id: "cobalt", name: "Cobalt", dark: true,
                desk: 0x1a2440, panel: 0x243259, bars: 0x2b3a66, raised: 0x344676, muted: 0x4d6196, sunken: 0x1e2a4b, line: 0x0d1428,
                text: 0xeaf0ff, textDim: 0xa7b5d8, warning: 0xffc56a, danger: 0xff8a95,
                heading: 0x2f3f6e, headingText: 0xffdca0, hover: 0x3b4e84,
                shadow: 0x080c18, shadowAlpha: 0.55, popupShadow: 0x080c18, popupShadowAlpha: 0.50 },
            // Warm cocoa greys with butter headings.
            Cocoa => PixelThemeDef { id: "cocoa", name: "Cocoa", dark: true,
                desk: 0x262124, panel: 0x342d31, bars: 0x3e363b, raised: 0x4c4247, muted: 0x62575d, sunken: 0x2a2428, line: 0x161214,
                text: 0xf4eadf, textDim: 0xb5a8a6, warning: 0xf2b35c, danger: 0xee7a83,
                heading: 0x473c42, headingText: 0xffdfa0, hover: 0x5a4e54,
                shadow: 0x0c080a, shadowAlpha: 0.55, popupShadow: 0x0c080a, popupShadowAlpha: 0.50 },
            // Polar blue-grey with icy headings: the lightest of the dark themes.
            Fjord => PixelThemeDef { id: "fjord", name: "Fjord", dark: true,
                desk: 0x2b313c, panel: 0x333a47, bars: 0x3a4250, raised: 0x434c5c, muted: 0x5d6779, sunken: 0x2e3440, line: 0x1a1e25,
                text: 0xeceff4, textDim: 0xaeb7c6, warning: 0xebcb8b, danger: 0xe08a92,
                heading: 0x3b4454, headingText: 0x9fd3e0, hover: 0x4c566a,
                shadow: 0x12151a, shadowAlpha: 0.50, popupShadow: 0x12151a, popupShadowAlpha: 0.45 },
            // Cool charcoal: Steel, a few steps darker.
            Slate => PixelThemeDef { id: "slate", name: "Slate", dark: true,
                desk: 0x1c2128, panel: 0x252b33, bars: 0x2c333c, raised: 0x353d48, muted: 0x4d5866, sunken: 0x1f242b, line: 0x0f1216,
                text: 0xe6ecf2, textDim: 0x9aa6b3, warning: 0xe8b86a, danger: 0xe8808a,
                heading: 0x2f3741, headingText: 0xbcd6f0, hover: 0x3d4652,
                shadow: 0x08090c, shadowAlpha: 0.55, popupShadow: 0x08090c, popupShadowAlpha: 0.50 },
            // Dark teal water with seafoam headings.
            DeepSea => PixelThemeDef { id: "deepsea", name: "Deep Sea", dark: true,
                desk: 0x0f1e22, panel: 0x16292e, bars: 0x1b3137, raised: 0x223b42, muted: 0x3a5a62, sunken: 0x122327, line: 0x061012,
                text: 0xdff2f0, textDim: 0x8fb3b2, warning: 0xf0c070, danger: 0xf08a8a,
                heading: 0x1e363c, headingText: 0x9fe6d8, hover: 0x2a4850,
                shadow: 0x020809, shadowAlpha: 0.60, popupShadow: 0x020809, popupShadowAlpha: 0.55 },
            // Near-black indigo with periwinkle headings. Claymore's default.
            Midnight => PixelThemeDef { id: "midnight", name: "Midnight", dark: true,
                desk: 0x0f111a, panel: 0x171a26, bars: 0x1c2030, raised: 0x242a3d, muted: 0x3a4260, sunken: 0x12141e, line: 0x06070c,
                text: 0xe4e7f5, textDim: 0x8f96b8, warning: 0xf0c078, danger: 0xf28b9b,
                heading: 0x1f2436, headingText: 0xa9b8ff, hover: 0x2b3248,
                shadow: 0x020306, shadowAlpha: 0.60, popupShadow: 0x020306, popupShadowAlpha: 0.55 },
            // Near-black, barely cool: the darkest theme, for dim rooms.
            Obsidian => PixelThemeDef { id: "obsidian", name: "Obsidian", dark: true,
                desk: 0x121315, panel: 0x1a1c1f, bars: 0x202226, raised: 0x282b30, muted: 0x41454c, sunken: 0x151619, line: 0x08090a,
                text: 0xe8eaed, textDim: 0x9a9fa8, warning: 0xe9b766, danger: 0xec7f86,
                heading: 0x23262a, headingText: 0xc9d4e3, hover: 0x30343a,
                shadow: 0x000000, shadowAlpha: 0.60, popupShadow: 0x000000, popupShadowAlpha: 0.55 },
        }
    }
}

impl Accent {
    fn all() : List<Accent> {
        [Accent.Cobalt, Accent.Blue, Accent.Mint, Accent.Rose, Accent.Violet,
         Accent.Peach, Accent.Ice, Accent.Teal, Accent.Seafoam, Accent.Indigo]
    }

    fn id(view self) : str { self.def().id }          // "cobalt", "rose", ...
    fn name(view self) : str { self.def().name }      // "Cobalt", "Rose", ...
    fn swatch(view self) : Rgba8 { hex(self.def().mid) }

    fn fromId(view str id) : Accent? {
        for a in Accent.all() {
            if a.id() == id { return a; }
        }
        null
    }

    fn def(view self) : AccentDef {
        match self {
            Cobalt => AccentDef { id: "cobalt", name: "Cobalt", accent: 0x6f8fe6, mid: 0x3d5fc4, deep: 0x2b438a },
            Blue => AccentDef { id: "blue", name: "Blue", accent: 0x729bd1, mid: 0x426d9d, deep: 0x345373 },
            Mint => AccentDef { id: "mint", name: "Mint", accent: 0x74b9a5, mid: 0x397c70, deep: 0x315c58 },
            Rose => AccentDef { id: "rose", name: "Rose", accent: 0xde839c, mid: 0xa84e71, deep: 0x773c5c },
            Violet => AccentDef { id: "violet", name: "Violet", accent: 0xad95ce, mid: 0x755b9e, deep: 0x51446d },
            Peach => AccentDef { id: "peach", name: "Peach", accent: 0xe4a47c, mid: 0xa86747, deep: 0x754d3d },
            Ice => AccentDef { id: "ice", name: "Ice", accent: 0x8fd3f4, mid: 0x4a9cc9, deep: 0x2f6a8e },
            Teal => AccentDef { id: "teal", name: "Teal", accent: 0x5fcfc0, mid: 0x2a9d8f, deep: 0x1f6e66 },
            Seafoam => AccentDef { id: "seafoam", name: "Seafoam", accent: 0x8fe0b8, mid: 0x46a57c, deep: 0x2f7255 },
            Indigo => AccentDef { id: "indigo", name: "Indigo", accent: 0x9a9af2, mid: 0x5b5bcc, deep: 0x3c3c8f },
        }
    }
}
