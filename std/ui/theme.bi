// Theme: colors and metrics. Metrics are in pixels at scale 1; the
// context multiplies them (and the font size) by its DPI scale.

fn rgba(int r, int g, int b, int a) : Rgba8 { Rgba8.new(u8.clamp(r), u8.clamp(g), u8.clamp(b), u8.clamp(a)) }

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
    f32 border = 1.0;           // a window's outline, and table borders
    f32 minWindow = 64.0;       // the smallest a window can be resized to
    f32 splitter = 4.0;         // a split's handle

    // Shape, as Dear ImGui's style: corner rounding, outlines and shadows.
    // All zero by default: square, flat, unoutlined frames.
    f32 windowRounding = 0.0;
    f32 frameRounding = 0.0;    // buttons, fields, checkboxes, sliders, bars, headers
    f32 grabRounding = 0.0;     // a slider's handle
    f32 scrollbarRounding = 0.0;
    f32 frameBorderSize = 0.0;  // outline around frames, 0 for none
    f32 windowShadowSize = 0.0; // blur of a window's drop shadow (0 with an offset: a hard shadow)
    f32 windowShadowX = 0.0;
    f32 windowShadowY = 0.0;
    f32 buttonShadowSize = 0.0; // the same under buttons and headers
    f32 buttonShadowX = 0.0;
    f32 buttonShadowY = 0.0;
    // A drop shadow under every text std.ui draws (labels, buttons, menus,
    // tabs, fields, tooltips, drawText), for text over a busy background.
    // Off while textShadow's alpha is 0. The shadow is textShadow, its
    // alpha scaled by the text's own (dim text, a fainter shadow), drawn
    // at the offset just before the glyphs; textShadowBlur above 0 softens
    // it into faint copies up to that many pixels around the offset.
    f32 textShadowX = 1.0;
    f32 textShadowY = 1.0;
    f32 textShadowBlur = 0.0;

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
    Rgba8 frameBorder = rgba(110, 110, 128, 128);
    Rgba8 windowShadow = rgba(0, 0, 0, 0);
    Rgba8 buttonShadow = rgba(0, 0, 0, 0);
    Rgba8 textShadow = rgba(0, 0, 0, 0);
    Rgba8 tab = rgba(46, 89, 148, 220);
    Rgba8 tabHover = rgba(66, 150, 250, 204);
    Rgba8 tabActive = rgba(51, 105, 173, 255);

    // Popups, menus, tooltips, tables, drag and drop (Dear ImGui's colours)
    f32 popupRounding = 0.0;
    f32 childRounding = 0.0;
    f32 hoverDelay = 0.15;      // seconds an item is hovered, the mouse still, before its tooltip shows
    f32 dragThreshold = 6.0;    // pixels the mouse moves while held before a drag starts
    Rgba8 popupBg = rgba(20, 20, 20, 240);
    Rgba8 menuBarBg = rgba(36, 36, 36, 255);
    Rgba8 modalDim = rgba(204, 204, 204, 89);     // over everything under a modal popup
    Rgba8 childBg = rgba(0, 0, 0, 0);
    Rgba8 popupBorder = rgba(110, 110, 128, 128); // popups' and child regions' outlines
    Rgba8 navHighlight = rgba(66, 150, 250, 255);  // the item the keyboard is on
    Rgba8 dragDropTarget = rgba(255, 255, 0, 230);
    Rgba8 tableBorderLight = rgba(59, 59, 64, 255);
    Rgba8 tableRowBg = rgba(0, 0, 0, 0);
    Rgba8 tableHeaderHover = rgba(66, 150, 250, 204);
    f32 cellPadX = 4.0;         // inside a beginTableWith table's cells
    f32 cellPadY = 2.0;
}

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
            popupBg: rgba(255, 255, 255, 250),
            menuBarBg: rgba(219, 219, 219, 255),
            modalDim: rgba(51, 51, 51, 89),
            popupBorder: rgba(0, 0, 0, 77),
            dragDropTarget: rgba(66, 150, 250, 242),
            tableBorderLight: rgba(173, 173, 189, 255),
        }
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
        t.splitter = max((self.splitter * s).round(), 1.0);
        t.windowRounding = self.windowRounding * s;
        t.frameRounding = self.frameRounding * s;
        t.grabRounding = self.grabRounding * s;
        t.scrollbarRounding = self.scrollbarRounding * s;
        t.frameBorderSize = self.frameBorderSize > 0.0 ? max((self.frameBorderSize * s).round(), 1.0) : 0.0;
        t.windowShadowSize = self.windowShadowSize * s;
        t.windowShadowX = (self.windowShadowX * s).round();
        t.windowShadowY = (self.windowShadowY * s).round();
        t.buttonShadowSize = self.buttonShadowSize * s;
        t.buttonShadowX = (self.buttonShadowX * s).round();
        t.buttonShadowY = (self.buttonShadowY * s).round();
        t.textShadowX = (self.textShadowX * s).round();
        t.textShadowY = (self.textShadowY * s).round();
        t.textShadowBlur = self.textShadowBlur * s;
        t.popupRounding = self.popupRounding * s;
        t.childRounding = self.childRounding * s;
        t.dragThreshold = self.dragThreshold * s;
        t.cellPadX = (self.cellPadX * s).round();
        t.cellPadY = (self.cellPadY * s).round();
        t
    }
}
