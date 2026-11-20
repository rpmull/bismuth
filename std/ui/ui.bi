// ui: an immediate-mode GUI in the style of Dear ImGui. The interface is
// ordinary code run every frame; a widget draws itself and reports what
// happened to it in the same call, and no widget objects persist.
//
//     let gui = ui.new();
//     var volume = 50;
//     var name = "ryan";
//     while running {
//         for e in w { gui.feed(e); ... }                  // std.window events
//         gui.beginFrame(w.width(), w.height());
//         if gui.beginWindow("Settings", ui.Rect.new(20.0, 20.0, 300.0, 200.0)) {
//             gui.sliderInt("Volume", ref volume, 0, 100);
//             gui.textField("Name", ref name);
//             if gui.button("Save") { save(volume, name); }
//             gui.endWindow();
//         }
//         let frame = gui.endFrame();                      // vertices, indices, draw commands
//         gui.render(frame, ref img);                      // on the CPU, or draw it on the GPU
//     }
//
// A frame becomes a DrawData (draw.bi): gfx.UiVertex vertices, 32-bit
// indices and a few commands, each a run of indices with a scissor
// rectangle, all sampling one font atlas: what gfx.uiVs and gfx.uiFs draw
// with one alpha-blended pipeline once the renderer draws (#16, see
// docs/graphics.md). Until then render() draws it on the CPU (cpu.bi).
//
// Text is TrueType, rasterized here (font.bi, raster.bi) into the atlas
// (atlas.bi); the built-in font is a Latin subset of Instrument Sans
// (fontdata.bi, SIL Open Font License).
//
// Ids: each widget's id hashes its label with the ids pushed around it
// (the window, tree nodes, pushId), so labels must be unique within one
// window or tree node; "Delete##3" shows "Delete" and is told apart by the
// rest. The context remembers only what must outlive a frame: which item
// is hot (under the mouse), active (held down) and focused (edited), window
// positions, open tree nodes and scroll offsets.

import std.window;
import std.gfx;
import std.gfx.image;

// Ui is a handle to a GUI context; copies name the same context.
struct Ui {
    priv Shared<State> s;
}

// new makes a context with the built-in font.
fn new(Theme theme = Theme {}, f32 scale = 1.0) : Ui {
    let f = Font.parse(defaultFontData()).expect("ui: the built-in font");
    Ui { s: Shared<State>.new(newState(f, theme, scale)) }
}

// withFont makes a context drawing text with a TrueType font (a .ttf
// file's bytes).
fn withFont(List<u8> ttf, Theme theme = Theme {}, f32 scale = 1.0) : Ui ! FontError {
    let f = Font.parse(ttf)?;
    Ui { s: Shared<State>.new(newState(f, theme, scale)) }
}

impl Ui {
    // ---------------------------------------------------------------- frames

    // beginFrame starts a frame for a width x height pixel display.
    fn beginFrame(view self, int width, int height) { ref self.s.beginFrame(width, height); }

    // endFrame ends the frame and returns what to draw. The input given
    // since the last frame is used up.
    fn endFrame(view self) : DrawData { ref self.s.endFrame() }

    // render draws a frame over img on the CPU (see cpu.bi).
    fn render(view self, view DrawData d, ref image.Image img) { renderFrame(d, self.s.face.atlas, ref img); }

    // ---------------------------------------------------------------- input

    // feed passes on a std.window event: mouse, keys, text, the size.
    fn feed(view self, window.Event e) { ref self.s.feed(e); }

    fn mouseMove(view self, f32 x, f32 y) { ref self.s.mouseMove(x, y); }
    fn mouseDown(view self, window.MouseButton b) { ref self.s.mouseButton(buttonIndex(b), true); }
    fn mouseUp(view self, window.MouseButton b) { ref self.s.mouseButton(buttonIndex(b), false); }

    // wheel scrolls by notches: positive is up, away from the user.
    fn wheel(view self, f32 dy) { ref self.s.feed(window.Event.Scroll(0.0, dy)); }

    fn keyDown(view self, window.Key k) { ref self.s.keyDown(k); }
    fn keyUp(view self, window.Key k) { ref self.s.keyUp(k); }

    // key presses and releases a key.
    fn key(view self, window.Key k) {
        ref self.s.keyDown(k);
        ref self.s.keyUp(k);
    }

    // typeText enters text, as a window's Text events do.
    fn typeText(view self, str text) { ref self.s.typeText(text); }

    // ---------------------------------------------------------------- windows and regions

    // beginWindow starts a window titled title, placed at initial the first
    // time; afterwards it stays where the user drags and sizes it. It
    // returns false while the window is collapsed: then skip its contents
    // and don't call endWindow.
    fn beginWindow(view self, str title, Rect initial) : bool { ref self.s.beginWindow(title, initial) }

    fn endWindow(view self) { ref self.s.endWindow(); }

    // beginScroll starts a region as wide as the line and h pixels tall
    // whose contents scroll (wheel, scrollbar); end it with endScroll.
    fn beginScroll(view self, str label, f32 h) { ref self.s.beginScroll(label, h); }

    fn endScroll(view self) { ref self.s.endScroll(); }

    // ---------------------------------------------------------------- layout

    // nextItemWidth sets how wide the next slider or text field is,
    // without its label; by default it takes the rest of the line.
    fn nextItemWidth(view self, f32 w) { ref self.s.nextItemWidth(w); }

    // sameLine puts the next item to the right of the last one.
    fn sameLine(view self) { ref self.s.sameLine(); }

    fn separator(view self) { ref self.s.separator(); }
    fn spacing(view self) { ref self.s.spacing(); }

    // columns lays the next items out in n equal columns, row by row,
    // until endColumns.
    fn columns(view self, int n) { ref self.s.columns(n); }
    fn endColumns(view self) { ref self.s.endColumns(); }

    // beginTable starts a table with these column headers; the next items
    // fill its cells row by row until endTable.
    fn beginTable(view self, str label, view List<str> headers) { ref self.s.beginTable(label, headers); }
    fn endTable(view self) { ref self.s.endTable(); }

    // pushId makes the ids of the items until popId unique to s, for
    // widgets made in a loop with the same labels.
    fn pushId(view self, str s) { ref self.s.pushId(s); }
    fn popId(view self) { ref self.s.popId(); }

    // ---------------------------------------------------------------- widgets

    fn label(view self, str text) { ref self.s.label(text); }
    fn labelColored(view self, str text, Rgba8 c) { ref self.s.labelColored(text, c); }

    // button reports whether it was clicked this frame.
    fn button(view self, str label) : bool { ref self.s.button(label) }

    // checkbox flips value when clicked, and reports whether it did.
    fn checkbox(view self, str label, ref bool value) : bool { ref self.s.checkbox(label, ref value) }

    // sliderInt sets value from lo to hi while dragged, and reports
    // whether it changed this frame.
    fn sliderInt(view self, str label, ref int value, int lo, int hi) : bool { ref self.s.sliderInt(label, ref value, lo, hi) }

    // sliderFloat is sliderInt for floats, kept to the shown decimals.
    fn sliderFloat(view self, str label, ref f32 value, f32 lo, f32 hi, int decimals = 2) : bool {
        ref self.s.sliderFloat(label, ref value, lo, hi, decimals)
    }

    // textField edits one line of text: click to focus (and place the
    // caret), drag or shift to select, arrows (ctrl: by word), Home, End,
    // Backspace, Delete, ctrl+A; Enter or a click elsewhere ends editing,
    // Escape restores the text from before, Tab moves to the next field.
    // value changes as it is typed, and it reports whether it changed.
    fn textField(view self, str label, ref str value) : bool { ref self.s.textField(label, ref value) }

    // progressBar shows a fraction from 0 to 1, with a percentage or overlay.
    fn progressBar(view self, f32 fraction, str overlay = "") { ref self.s.progressBar(fraction, overlay); }

    // collapsingHeader is a full-width bar that shows or hides what
    // follows; it reports whether it is open.
    fn collapsingHeader(view self, str label, bool defaultOpen = false) : bool { ref self.s.collapsingHeader(label, defaultOpen) }

    // treeNode reports whether the node is open; then its items follow,
    // indented, up to a treePop.
    fn treeNode(view self, str label, bool defaultOpen = false) : bool { ref self.s.treeNode(label, defaultOpen) }
    fn treePop(view self) { ref self.s.treePop(); }

    // ---------------------------------------------------------------- state

    // id is the id an item labelled label would have here.
    fn id(view self, str label) : u32 { self.s.id(label) }

    // hotId is the item under the mouse (0 for none), activeId the one
    // being held down, focusId the text field being edited.
    fn hotId(view self) : u32 { self.s.hot }
    fn activeId(view self) : u32 { self.s.active }
    fn focusId(view self) : u32 { self.s.focus }

    // itemRect is where the last item went; itemHovered whether the mouse
    // is over it.
    fn itemRect(view self) : Rect { self.s.lastItem }
    fn itemHovered(view self) : bool { self.s.lastHovered }

    // windowRect is a window's rectangle, or null before it first shows.
    fn windowRect(view self, str title) : Rect? {
        let i = self.s.findWindow(hashStr(FNV_OFFSET, title));
        i < 0 ? null : self.s.windows[i].rect
    }

    // windowScroll is how far a window's content is scrolled.
    fn windowScroll(view self, str title) : f32 {
        let i = self.s.findWindow(hashStr(FNV_OFFSET, title));
        i < 0 ? 0.0 : self.s.windows[i].scroll
    }

    // caret is the text field being edited's caret and selection start,
    // as byte offsets.
    fn caret(view self) : (int, int) { (self.s.edit.caret, self.s.edit.anchor) }

    // ---------------------------------------------------------------- look

    fn theme(view self) : Theme { self.s.theme }

    // setTheme changes the colors and metrics (at scale 1).
    fn setTheme(view self, Theme t) { ref self.s.restyle(t, self.s.scale); }

    fn scale(view self) : f32 { self.s.scale }

    // setScale sets the DPI scale: 2.0 for a display with twice the
    // pixels per inch. Text is rasterized again at the new size.
    fn setScale(view self, f32 s) { ref self.s.restyle(self.s.base, s); }

    // measure is the width of a line of text in pixels.
    fn measure(view self, str text) : f32 { ref self.s.measureText(text) }

    fn lineHeight(view self) : int { self.s.face.lineHeight }

    // atlas is a copy of the font atlas: what a renderer uploads as a
    // texture when its version changes.
    fn atlas(view self) : Atlas { self.s.face.atlas }

    // typeface is a copy of the font at its current size, glyphs and atlas.
    fn typeface(view self) : Typeface { self.s.face }
}

impl State {
    fn measureText(ref self, view str text) : f32 { ref self.face.measure(text) }

    // restyle sets the theme and scale, baking the font again when its
    // pixel size changes.
    fn restyle(ref self, Theme t, f32 s) {
        let scaled = t.scaled(s);
        if scaled.fontSize != self.theme.fontSize {
            let v = self.face.atlas.version;
            self.face = Typeface.new(self.face.font, scaled.fontSize);
            self.face.atlas.version = v + 1;
        }
        self.base = t;
        self.theme = scaled;
        self.scale = s;
    }
}
