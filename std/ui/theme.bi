// Theme: colors and metrics. Metrics are in pixels at scale 1; the
// context multiplies them (and the font size) by its DPI scale.

fn rgba(int r, int g, int b, int a) : Rgba8 { Rgba8.new(u8.clamp(r), u8.clamp(g), u8.clamp(b), u8.clamp(a)) }

// pixels scales a hard edge or shadow to whole pixels, at least one unless it is zero.
priv fn pixels(f32 v, f32 s) : f32 { v > 0.0 ? max((v * s).round(), 1.0) : 0.0 }

struct Theme {
    f32 fontSize = 16.0;        // pixels from ascender to descender
    f32 padX = 6.0;             // inside buttons, fields and sliders
    f32 padY = 3.0;
    f32 spacingX = 8.0;         // between items on a line
    f32 spacingY = 4.0;         // between lines
    f32 windowPad = 8.0;
    f32 indent = 18.0;          // a tree level
    f32 scrollbar = 12.0;
    f32 grab = 12.0;            // a slider's handle
    f32 border = 1.0;
    f32 minWindow = 64.0;       // the smallest a window can be resized to

    Rgba8 text = rgba(255, 255, 255, 255);
    Rgba8 textDim = rgba(128, 128, 128, 255);
    Rgba8 windowBg = rgba(15, 15, 15, 240);
    Rgba8 windowBorder = rgba(110, 110, 128, 128);
    Rgba8 titleBg = rgba(10, 10, 10, 255);
    Rgba8 titleBgActive = rgba(41, 74, 122, 255);
    Rgba8 frameBg = rgba(41, 74, 122, 138);
    Rgba8 frameBgHover = rgba(66, 150, 250, 102);
    Rgba8 frameBgActive = rgba(66, 150, 250, 171);
    Rgba8 button = rgba(66, 150, 250, 102);
    Rgba8 buttonHover = rgba(66, 150, 250, 255);
    Rgba8 buttonActive = rgba(15, 135, 250, 255);
    Rgba8 check = rgba(66, 150, 250, 255);
    Rgba8 grabColor = rgba(61, 133, 224, 255);
    Rgba8 grabActive = rgba(66, 150, 250, 255);
    Rgba8 header = rgba(66, 150, 250, 79);
    Rgba8 headerHover = rgba(66, 150, 250, 204);
    Rgba8 headerActive = rgba(66, 150, 250, 255);
    Rgba8 separator = rgba(110, 110, 128, 128);
    Rgba8 scrollbarBg = rgba(5, 5, 5, 135);
    Rgba8 scrollbarGrab = rgba(79, 79, 79, 255);
    Rgba8 scrollbarGrabHover = rgba(105, 105, 105, 255);
    Rgba8 scrollbarGrabActive = rgba(130, 130, 130, 255);
    Rgba8 selection = rgba(66, 150, 250, 89);
    Rgba8 caret = rgba(255, 255, 255, 255);
    Rgba8 tableHeaderBg = rgba(48, 48, 51, 255);
    Rgba8 tableBorder = rgba(79, 79, 89, 255);
    Rgba8 tableRowAlt = rgba(255, 255, 255, 15);
    Rgba8 resizeGrip = rgba(66, 150, 250, 51);
    Rgba8 resizeGripActive = rgba(66, 150, 250, 242);
    Rgba8 titleText = rgba(255, 255, 255, 255);

    // Named colours for your own widgets and labelColored.
    Rgba8 accent = rgba(66, 150, 250, 255);
    Rgba8 warning = rgba(230, 179, 0, 255);
    Rgba8 danger = rgba(214, 97, 97, 255);

    // Frames: buttons, fields, checkboxes, sliders and progress bars
    // (appearance.bi). The defaults draw plain filled rectangles.
    ControlStyle controlStyle = ControlStyle.Soft;
    f32 frameBorder = 0.0;              // outline thickness, 0 for none
    Rgba8 frameBorderColor = rgba(110, 110, 128, 128);  // also an Underlined field's line
    Rgba8 frameInnerHi = rgba(0, 0, 0, 0);      // Pixel: 1px line inside the top of raised frames
    Rgba8 frameInnerLo = rgba(0, 0, 0, 0);      // Pixel: the same in wells and pressed frames
    Rgba8 frameShadow = rgba(0, 0, 0, 0);       // Pixel: hard shadow under raised frames
    f32 frameShadowOffset = 0.0;
    f32 frameNotch = 0.0;                       // Pixel: corners cut this deep

    // Windows. The defaults draw an outline and no shadow.
    WindowStyle windowStyle = WindowStyle.Outline;
    Rgba8 windowShadow = rgba(0, 0, 0, 0);
    f32 windowShadowOffset = 0.0;
}

// FrameKind tells drawFrame what a frame is: Raised (a button), Sunken
// (a field, checkbox, slider or bar: a well) or Pressed (a held button).
enum FrameKind { Raised, Sunken, Pressed }

impl Theme {
    // dark is the default theme, Dear ImGui's dark colors.
    fn dark() : Theme { Theme {} }

    // light swaps in light backgrounds and dark text.
    fn light() : Theme {
        Theme {
            text: rgba(0, 0, 0, 255),
            titleText: rgba(0, 0, 0, 255),
            textDim: rgba(153, 153, 153, 255),
            windowBg: rgba(240, 240, 240, 255),
            windowBorder: rgba(0, 0, 0, 77),
            titleBg: rgba(245, 245, 245, 255),
            titleBgActive: rgba(209, 209, 209, 255),
            frameBg: rgba(255, 255, 255, 255),
            scrollbarBg: rgba(250, 250, 250, 135),
            scrollbarGrab: rgba(176, 176, 176, 204),
            caret: rgba(0, 0, 0, 255),
            tableHeaderBg: rgba(199, 222, 250, 255),
            tableBorder: rgba(145, 145, 163, 255),
            tableRowAlt: rgba(77, 77, 77, 23),
        }
    }

    // claymore is Claymore's editor look: a base theme and accent from
    // its table (palette.bi), drawn with an appearance (appearance.bi).
    // ui.Theme.claymore() is Midnight with Cobalt, as Claymore starts;
    // ui.Theme.claymore(ui.PixelTheme.Cream, ui.Accent.Rose,
    // ui.Appearance.fromPreset(ui.Preset.Pixel)) is Pyxra's cozy look.
    fn claymore(PixelTheme theme = PixelTheme.Midnight, Accent accent = Accent.Cobalt, Appearance look = Appearance {}) : Theme {
        Theme.fromPalette(Palette.pixel(theme, accent), look)
    }

    // fromPalette turns a palette's few colours into every colour and
    // metric the widgets draw with, as Clay_ApplyEditorStyle does for
    // ImGui. Metrics follow Claymore's 16px design, so they are at scale 1.
    fn fromPalette(Palette palette, Appearance look = Appearance {}) : Theme {
        let p = palette.resolved();
        let pixel = look.controls == ControlStyle.Pixel;
        let light = !p.isDark();
        let d = look.density.factor();
        // The hard near-black outline is part of the sticker look; every
        // other style gets an outline that only just separates a surface
        // from its neighbour.
        let softLine = mixColor(p.bg0, p.text, light ? 0.20 : 0.13);
        let border = pixel ? p.line : softLine;

        var t = Theme {
            fontSize: 16.0,
            padX: 8.0, padY: (4.0 * d).round(),
            spacingX: 6.0, spacingY: (5.0 * d).round(),
            windowPad: 8.0, indent: 24.0,
            scrollbar: pixel ? 11.0 : 9.0, grab: 10.0, border: 1.0,

            text: p.text, textDim: p.textDim,
            windowBorder: border,
            frameBg: p.sunken,
            frameBgHover: mixColor(p.sunken, p.accentSoft, 0.10),
            frameBgActive: mixColor(p.sunken, p.accentSoft, 0.16),
            button: p.bg2, buttonHover: p.hover, buttonActive: mixColor(p.bg2, p.bg00, 0.40),
            check: p.accent, grabColor: p.accent, grabActive: mixColor(p.accent, p.text, 0.25),
            selection: withAlpha(p.accent, 0.35), caret: p.text,
            tableBorder: border,
            accent: p.accent, warning: p.warning, danger: p.danger,

            controlStyle: look.controls,
            frameBorder: pixel || look.controls == ControlStyle.Outlined || (look.controls == ControlStyle.Soft && light) ? 1.0 : 0.0,
            frameBorderColor: border,
            windowStyle: look.windows,
        };

        match look.controls {
            Soft => {
                t.buttonHover = mixColor(p.bg2, p.text, 0.09);
                t.buttonActive = mixColor(p.bg2, p.accent, 0.32);
            },
            Outlined => {
                t.button = withAlpha(p.bg2, 0.35);
                t.buttonActive = mixColor(p.bg2, p.accent, 0.32);
                t.frameBg = withAlpha(p.sunken, 0.55);
            },
            Flat => {
                t.button = withAlpha(p.text, 0.045);
                t.buttonHover = withAlpha(p.text, 0.11);
                t.buttonActive = withAlpha(p.accent, 0.38);
                t.frameBg = withAlpha(p.text, 0.05);
                t.frameBgHover = withAlpha(p.text, 0.09);
                t.frameBgActive = withAlpha(p.text, 0.07);
            },
            Underlined => {
                t.button = withAlpha(p.bg2, 0.70);
                t.buttonActive = mixColor(p.bg2, p.accent, 0.32);
                t.frameBg = rgba(0, 0, 0, 0);
                t.frameBgHover = withAlpha(p.text, 0.06);
                t.frameBgActive = withAlpha(p.text, 0.04);
            },
            Pixel => {
                t.frameInnerHi = p.innerHi;
                t.frameInnerLo = p.innerLo;
                t.frameShadow = p.shadow;
                t.frameShadowOffset = p.shadowOffset;
                t.frameNotch = 2.0;
            },
        }

        if pixel {
            t.header = mixColor(p.bg1, p.accent, 0.30);
            t.headerHover = p.hover;
            t.headerActive = mixColor(p.bg1, p.accent, 0.45);
            t.separator = withAlpha(p.line, 0.45);
            t.scrollbarBg = p.sunken;
            t.scrollbarGrab = p.bg3;
            t.scrollbarGrabHover = mixColor(p.bg3, p.text, 0.12);
            t.scrollbarGrabActive = mixColor(p.bg3, p.accent, 0.40);
            t.tableHeaderBg = p.bg1;
            t.tableRowAlt = withAlpha(p.text, 0.025);
            t.titleBgActive = p.heading;
            t.titleText = p.headingText;
        } else {
            t.header = mixColor(p.bg0, p.accent, 0.26);
            t.headerHover = p.hover;
            t.headerActive = mixColor(p.bg0, p.accent, 0.38);
            t.separator = softLine;
            t.scrollbarBg = rgba(0, 0, 0, 0);
            t.scrollbarGrab = withAlpha(p.text, light ? 0.26 : 0.20);
            t.scrollbarGrabHover = withAlpha(p.text, 0.34);
            t.scrollbarGrabActive = withAlpha(p.accent, 0.85);
            t.tableHeaderBg = mixColor(p.bg0, p.bg1, 0.70);
            t.tableRowAlt = withAlpha(p.text, 0.018);
            t.titleBgActive = mixColor(p.bg0, p.bg1, 0.60);
            t.titleText = mixColor(p.textDim, p.text, 0.70);
        }
        t.titleBg = mixColor(t.titleBgActive, p.bg00, 0.35);

        // Windows float over the app, so they take Claymore's popup look.
        match look.windows {
            Soft => {
                t.windowBg = mixColor(p.bg0, p.bg2, 0.35);
                t.windowShadow = rgba(0, 0, 0, light ? 46 : 89);
                t.windowShadowOffset = 4.0;
            },
            Glass => {
                t.windowBg = withAlpha(mixColor(p.bg0, p.bg2, 0.35), 0.93);
                t.windowShadow = rgba(0, 0, 0, light ? 46 : 89);
                t.windowShadowOffset = 4.0;
            },
            Outline => { t.windowBg = p.bg0; },
            Flat => {
                t.windowBg = mixColor(p.bg1, p.bg2, 0.60);
                t.windowBorder = rgba(0, 0, 0, 0);
            },
            HardShadow => {
                t.windowBg = p.bg0;
                t.windowShadow = p.popupShadow.a > 0 ? p.popupShadow : rgba(0, 0, 0, 115);
                t.windowShadowOffset = p.popupShadowOffset > 0.0 ? p.popupShadowOffset : 4.0;
            },
        }

        // Resize grips that only just show, as Claymore's subtle grips.
        t.resizeGrip = scaleAlpha(mixColor(p.bg0, border, 0.14), 0.22);
        t.resizeGripActive = scaleAlpha(mixColor(p.bg0, border, 0.32), 0.50);
        t
    }

    // scaled multiplies the metrics by s (a display's DPI scale).
    fn scaled(view self, f32 s) : Theme {
        var t = self;
        t.fontSize = (self.fontSize * s).round();
        t.padX = (self.padX * s).round();
        t.padY = (self.padY * s).round();
        t.spacingX = (self.spacingX * s).round();
        t.spacingY = (self.spacingY * s).round();
        t.windowPad = (self.windowPad * s).round();
        t.indent = (self.indent * s).round();
        t.scrollbar = (self.scrollbar * s).round();
        t.grab = (self.grab * s).round();
        t.border = max((self.border * s).round(), 1.0);
        t.minWindow = (self.minWindow * s).round();
        // Edges in whole lines, one pixel per whole step of scale (so 1.5
        // keeps 1px edges, as in Claymore); shadows in whole pixels.
        let line = max((s + 0.25).floor(), 1.0);
        t.frameBorder = self.frameBorder * line;
        t.frameNotch = self.frameNotch * line;
        t.frameShadowOffset = pixels(self.frameShadowOffset, s);
        t.windowShadowOffset = pixels(self.windowShadowOffset, s);
        t
    }
}
