// ui: an immediate-mode GUI in the style of Dear ImGui. The interface is
// ordinary code run every frame; a widget draws itself and reports what
// happened to it in the same call, and no widget objects persist.
//
//     let gui = ui.new();
//     gui.bindWindow(w);                                   // clipboard, text input and IME, cursor shapes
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
// rectangle, all sampling one font atlas: gpu() (gpu.bi) draws it through
// std.gfx with gfx.uiVs and gfx.uiFs in one alpha-blended pipeline (see
// docs/graphics.md §5), and render() draws it on the CPU (cpu.bi), to the
// same pixels.
//
// Text is TrueType, rasterized here (font.bi, raster.bi) into the atlas
// (atlas.bi); the built-in font is a Latin subset of Instrument Sans
// (fontdata.bi, SIL Open Font License). More faces, pixel fonts among
// them, share that atlas (fonts.bi).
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
// file's bytes); pixel for a pixel font (see addFont).
fn withFont(List<u8> ttf, Theme theme = Theme {}, f32 scale = 1.0, bool pixel = false) : Ui ! FontError {
    let f = Font.parse(ttf)?;
    Ui { s: Shared<State>.new(newState(f, theme, scale, pixel)) }
}

impl Ui {
    // ---------------------------------------------------------------- frames

    // beginFrame starts a frame for a width x height pixel display, dt
    // seconds after the last one (what hover delays count).
    fn beginFrame(view self, int width, int height, f32 dt = 0.016666668) { ref self.s.beginFrame(width, height, dt); }

    // endFrame ends the frame and returns what to draw. The input given
    // since the last frame is used up.
    fn endFrame(view self) : DrawData { ref self.s.endFrame() }

    // render draws a frame over img on the CPU (see cpu.bi).
    fn render(view self, view DrawData d, ref image.Image img) { renderFrame(d, self.s.face.atlas, ref img); }

    // renderWith draws a frame with images (image, drawImage) over img on
    // the CPU: textures maps their ids to images.
    fn renderWith(view self, view DrawData d, view Map<int, image.Image> textures, ref image.Image img) {
        renderFrameWith(d, self.s.face.atlas, textures, ref img);
    }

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

    // cursor is the pointer shape the last frame asked for: IBeam over a
    // text field, a resize arrow over a window's grip, else Arrow. A bound
    // window gets it; else pass it on: w.setCursor(gui.cursor()).
    fn cursor(view self) : window.Cursor { self.s.cursorShown }

    // wantsTextInput is whether a text field is being edited, and
    // textInputRect where its caret is: a window bound with bindWindow
    // gets them at each endFrame (w.textInput, w.setTextInputRect), so the
    // input method composes beside the field and Preedit events show in it.
    fn wantsTextInput(view self) : bool { self.s.focus != 0 }
    fn textInputRect(view self) : Rect { self.s.caretRect }

    // preedit is the composition shown in the field being edited.
    fn preedit(view self) : str { self.s.preedit }

    // setCursor asks for a pointer shape this frame, as an item of your own
    // does while hovered (see reserve and interact); the last call wins.
    fn setCursor(view self, window.Cursor c) { ref self.s.setCursorWant(c); }

    // bindWindow connects the context to the window it draws in: text
    // fields then cut, copy and paste (Ctrl+X, Ctrl+C, Ctrl+V; Command on
    // macOS) through the system clipboard, and each endFrame turns the
    // window's text input on while a field is edited (and off after),
    // tells its input method where the caret is, and sets the pointer's
    // shape (cursor()). Without one, text fields use a clipboard of the
    // context's own, and the program does those itself.
    fn bindWindow(view self, window.Window w) { ref self.s.bindWindow(w); }

    // setClipboard and clipboard are the clipboard text fields use.
    fn setClipboard(view self, str text) { ref self.s.setClipboard(text); }
    fn clipboard(view self) : str { ref self.s.clipboardText() }

    // ---------------------------------------------------------------- accessibility

    // accessTree is the last frame's accessibility tree (see access.bi):
    // a node per widget, inside the window, scrolling region, table or
    // tree node it is in, under a root for the whole display. A window
    // bound with bindWindow gets it at each endFrame (w.setAccessTree), and
    // screen readers' requests come back through feed as Event.Access: a
    // Press clicks the item, Focus starts editing a text field, SetValue
    // sets a field's text or a slider's value, Increment and Decrement
    // step a slider, Expand and Collapse open and close headers, tree
    // nodes and windows. Requests take effect in the next frame.
    fn accessTree(view self) : window.AccessTree { self.s.atree }

    // setAccessName names the tree's root: the window's title, as a screen
    // reader says it.
    fn setAccessName(view self, str name) { ref self.s.setAccessName(name); }

    // accessItem adds a node for an item of your own (see reserve and
    // interact) at r, with the id of an item labelled label, so a screen
    // reader's Press reaches interact(label, r) as a click. It returns the
    // node's id; the node takes Press unless actions says otherwise.
    fn accessItem(view self, str label, window.AccessRole role, Rect r, str value = "", List<window.AccessAction> actions = [window.AccessAction.Press]) : u64 {
        let id = self.s.id(label);
        ref self.s.accessCustom(id, role, shown(label), r, value, actions);
        u64(id)
    }

    // ---------------------------------------------------------------- windows and regions

    // beginWindow starts a window titled title, placed at initial the first
    // time; afterwards it stays where the user drags and sizes it. It
    // returns false while the window is collapsed: then skip its contents
    // and don't call endWindow.
    // opts leaves out parts of the window (see WindowOptions in panels.bi).
    fn beginWindow(view self, str title, Rect initial, WindowOptions opts = WindowOptions {}) : bool { ref self.s.beginWindow(title, initial, opts) }

    // setNextWindowPos places the next window begun at (x, y), and
    // setNextWindowSize sizes it: every frame (Cond.Always, the default),
    // the first time it is begun (Once) or when it shows again after a
    // frame it didn't (Appearing). Between them the user moves and sizes it.
    fn setNextWindowPos(view self, f32 x, f32 y, Cond cond = Cond.Always) { ref self.s.setNextWindowPos(x, y, cond); }
    fn setNextWindowSize(view self, f32 w, f32 h, Cond cond = Cond.Always) { ref self.s.setNextWindowSize(w, h, cond); }

    // setWindowRect moves and sizes a window that has shown, now.
    fn setWindowRect(view self, str title, Rect r) { ref self.s.setWindowRect(title, r); }

    // beginPanel begins a window at r every frame, with no title bar, grip
    // or collapsing, that a click doesn't raise: a docked panel, in a
    // slot that split or your own layout gives. End it with endWindow;
    // false means it is not shown.
    fn beginPanel(view self, str label, Rect r) : bool { ref self.s.beginPanel(label, r) }

    // split divides area in two, left and right (vertical) or top and
    // bottom, at a handle the user drags: at is the first side's width or
    // height in pixels, kept between least and the area's size less least.
    fn split(view self, str label, Rect area, ref f32 at, bool vertical = true, f32 least = 32.0) : (Rect, Rect) {
        ref self.s.split(label, area, ref at, vertical, least)
    }

    // beginTabBar starts a row of tabs; tabItem is one, reporting whether
    // it is the one shown (the first until another is clicked); end it with
    // endTabBar. What the shown tab holds follows the bar:
    //     gui.beginTabBar("tabs");
    //     if gui.tabItem("Object") { gui.label("..."); }
    //     if gui.tabItem("World") { gui.label("..."); }
    //     gui.endTabBar();
    fn beginTabBar(view self, str label) { ref self.s.beginTabBar(label); }
    fn tabItem(view self, str label, bool select = false) : bool { ref self.s.tabItem(label, select) }
    fn endTabBar(view self) { ref self.s.endTabBar(); }

    fn endWindow(view self) { ref self.s.endWindow(); }

    // beginScroll starts a region as wide as the line and h pixels tall
    // whose contents scroll (wheel, scrollbar); end it with endScroll.
    fn beginScroll(view self, str label, f32 h) { ref self.s.beginScroll(label, h); }

    fn endScroll(view self) { ref self.s.endScroll(); }

    // beginChild starts a child region (child.bi): a box w x h pixels in
    // the layout (0: the rest of the line, or of the region in view below
    // it; negative: that less -w or -h) with its own scroll and clip,
    // childBg behind it, and opts' outline, padding, sideways scrolling or
    // height fitted to its content. It reports whether any of it shows;
    // call endChild either way.
    fn beginChild(view self, str label, f32 w = 0.0, f32 h = 0.0, ChildOptions opts = ChildOptions {}) : bool {
        ref self.s.beginChild(label, w, h, opts)
    }
    fn endChild(view self) { ref self.s.endChild(); }

    // childScroll is how far the child region label (here) is scrolled,
    // sideways and down; setChildScroll scrolls it.
    fn childScroll(view self, str label) : vec2 { self.s.childScroll(self.s.id(label)) }
    fn setChildScroll(view self, str label, vec2 at) { ref self.s.setChildScroll(self.s.id(label), at); }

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

    // endTable ends a table begun by beginTable or beginTableWith.
    fn endTable(view self) { ref self.s.endTable(); }

    // ---------------------------------------------------------------- tables (table.bi)

    // beginTableWith starts a table of columns columns, Dear ImGui's: set
    // its columns up with tableSetupColumn, then fill rows a cell at a
    // time with tableNextColumn, up to endTable. opts make it resizable,
    // sortable, striped, bordered, or scrolled under a header row that
    // stays put. It reports whether it shows (a scrolled table out of view
    // doesn't; then skip it, endTable too).
    fn beginTableWith(view self, str label, int columns, TableOptions opts = TableOptions {}) : bool {
        ref self.s.beginTableWith(label, columns, opts)
    }

    // tableSetupColumn names the next column and sizes it: a fixed width
    // in pixels, or stretched to share (by weight) what fixed ones leave.
    // Call it for each column before the first row.
    fn tableSetupColumn(view self, str label, ColumnOptions opts = ColumnOptions {}) { ref self.s.tableSetupColumn(label, opts); }

    // tableHeadersRow is a row of the columns' headers: a click on one
    // sorts a sortable table by its column.
    fn tableHeadersRow(view self) { ref self.s.tableHeadersRow(); }

    // tableHeader is one header in the current cell, for a header row of
    // your own (tableNextRow, then tableNextColumn and tableHeader for each).
    fn tableHeader(view self, str label) { ref self.s.tableHeader(label); }

    // tableNextRow starts a row at least minH pixels tall.
    fn tableNextRow(view self, f32 minH = 0.0) { ref self.s.tableNextRow(minH); }

    // tableNextColumn moves to the next cell (the first of a new row when
    // the row is full, or none is begun): the items until the next are
    // laid out in it, clipped to its column. tableSetColumnIndex moves to
    // cell c of the row. Both report whether the column shows.
    fn tableNextColumn(view self) : bool { ref self.s.tableNextColumn() }
    fn tableSetColumnIndex(view self, int c) : bool { ref self.s.tableSetColumnIndex(c) }

    // tableSetBgColor colours the current row's background.
    fn tableSetBgColor(view self, Rgba8 c) { ref self.s.tableSetBgColor(c); }

    // tableSortSpecs is how a sortable table is sorted (null for one that
    // isn't): its columns, the first sorting first. dirty is whether it
    // changed since the last call (and on the first): sort your rows then.
    // Call it after tableSetupColumn.
    fn tableSortSpecs(view self) : TableSortSpecs? { ref self.s.tableSortSpecs() }

    // beginClipper says which of count items, each itemH pixels tall (0:
    // as tall as those shown last frame measured), are in view in the
    // current window, region or table: lay out first to last (exclusive),
    // then endClipper stands in for the rest. In a table each item is a row.
    //     let (first, last) = gui.beginClipper(lines.len());
    //     for i in first..last { gui.label(lines[i]); }
    //     gui.endClipper();
    fn beginClipper(view self, int count, f32 itemH = 0.0) : (int, int) { ref self.s.beginClipper(count, itemH) }
    fn endClipper(view self) { ref self.s.endClipper(); }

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

    // radioButton shows one choice of several, filled while active, and
    // reports a click; radioInt sets value to choice when clicked.
    fn radioButton(view self, str label, bool active) : bool { ref self.s.radioButton(label, active) }
    fn radioInt(view self, str label, ref int value, int choice) : bool {
        let clicked = ref self.s.radioButton(label, value == choice);
        if clicked { value = choice; }
        clicked
    }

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

    // textArea edits text of many lines in a box height pixels tall (0:
    // eight lines), scrolled by the wheel, its scrollbar and the caret:
    // textField's keys, and Enter and Tab type, Up and Down (PageUp,
    // PageDown) move by lines, Home and End go to the line's ends (with
    // ctrl, the text's), a paste keeps its lines, and Escape or a click
    // elsewhere ends editing (keeping the text). lineNumbers shows them in
    // a gutter. It reports whether value changed.
    fn textArea(view self, str label, ref str value, f32 height = 0.0, bool lineNumbers = false) : bool {
        ref self.s.textArea(label, ref value, height, lineNumbers)
    }

    // codeArea is a text area for source code (textArea's keys): opts
    // gives its colours (spans), squiggles under a compiler's diagnostics
    // with their messages in a tooltip (marks, and hoverInfo for the place
    // the mouse rests on), line numbers, its own undo (ctrl+Z, ctrl+Y),
    // read-only, and the keys it leaves to the program (passKeys).
    // ctrl+Space types nothing. It keeps its caret and selection while not
    // focused, takes value when the program changes it while it is edited
    // (the caret kept in place, an undo step), and a right click puts the
    // caret there unless it was on the selection. After it, areaInfo(id)
    // says where its caret is and what the mouse is on; areaCommand(id,
    // cmd) drives it. It reports whether value changed.
    fn codeArea(view self, str label, ref str value, f32 height = 0.0, CodeOptions opts = CodeOptions {}) : bool {
        ref self.s.codeArea(label, ref value, height, opts, false, noSpans)
    }

    // codeAreaWith is codeArea coloured by highlight, called with the text
    // shown whenever it changes; its spans are byte ranges of that text.
    fn codeAreaWith(view self, str label, ref str value, f32 height, CodeOptions opts, fn(view str) : List<TextSpan> highlight) : bool {
        ref self.s.codeArea(label, ref value, height, opts, true, highlight)
    }

    // areaInfo is what the code area with id (see id(label)) reported when
    // it was last laid out: its caret, selection and their line and column,
    // where its caret is drawn, the character under the mouse.
    fn areaInfo(view self, u32 id) : AreaInfo? { self.s.areaInfos.get(id) }

    // areaCommand has the code area with id do cmd (cut, copy, paste,
    // select all, undo, redo, go to a line, select, replace) when it is
    // next laid out, within 30 frames; it then has the keyboard.
    fn areaCommand(view self, u32 id, AreaCommand cmd) { ref self.s.areaCommand(id, cmd); }

    // setKeyboardFocusHere gives the keyboard to the next text field or
    // area laid out (this frame or the next), with its text selected: a
    // command palette opening, a rename on F2.
    fn setKeyboardFocusHere(view self) { ref self.s.setKeyboardFocusHere(); }

    // focusItem gives the keyboard to the text field or area with id (see
    // id(label)) when it is next laid out, within a frame.
    fn focusItem(view self, u32 id) { ref self.s.focusItem(id); }

    // image shows a w x h pixel picture: texture is an id of yours (1 or
    // more) that the renderer maps to an image (Gpu.setTexture for a gfx
    // texture or render target, renderWith's map on the CPU). uv0 and uv1
    // are the texture coordinates at its top-left and bottom-right corners
    // (0 to 1 across the image), tint multiplies its colors, and a border
    // color that isn't transparent outlines it.
    fn image(view self, int texture, f32 w, f32 h, vec2 uv0 = vec2(0.0, 0.0), vec2 uv1 = vec2(1.0, 1.0),
        Rgba8 tint = rgba(255, 255, 255, 255), Rgba8 border = rgba(0, 0, 0, 0)) {
        ref self.s.image(texture, w, h, uv0, uv1, tint, border);
    }

    // imageButton is a button showing a picture (as image) instead of text;
    // it reports whether it was clicked.
    fn imageButton(view self, str label, int texture, f32 w, f32 h, vec2 uv0 = vec2(0.0, 0.0), vec2 uv1 = vec2(1.0, 1.0),
        Rgba8 tint = rgba(255, 255, 255, 255)) : bool {
        ref self.s.imageButton(label, texture, w, h, uv0, uv1, tint)
    }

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

    // ---------------------------------------------------------------- fonts (fonts.bi)

    // addFont adds a face from a TrueType file's bytes, size pixels tall
    // at scale 1 (0: the theme's fontSize), and returns its number for
    // pushFont. pixel is for a pixel font (a bitmap-style face such as
    // ProggyClean at its size): snapped to whole pixels and scaled by
    // whole multiples, so it stays crisp. Every face bakes its glyphs into
    // the one atlas, as text first uses them.
    fn addFont(view self, List<u8> ttf, f32 size = 0.0, bool pixel = false) : int ! FontError { ref self.s.addFont(ttf, size, pixel) }

    // addFontFile is addFont with the .ttf file at path.
    fn addFontFile(view self, str path, f32 size = 0.0, bool pixel = false) : int ! FontError { ref self.s.addFontFile(path, size, pixel) }

    // pushFont draws and measures what follows with face font (its line
    // height sizes the items) until popFont; pushes must be popped by
    // endFrame. font is the current face, fontSize its size in pixels.
    fn pushFont(view self, int font) { ref self.s.pushFont(font); }
    fn popFont(view self) { ref self.s.popFont(); }
    fn font(view self) : int { self.s.fontCur }
    fn fontSize(view self) : f32 { self.s.face.size }

    // atlas is a copy of the font atlas: what a renderer uploads as a
    // texture when its version changes.
    fn atlas(view self) : Atlas { self.s.face.atlas }

    // typeface is a copy of the current face at its size, glyphs and atlas.
    fn typeface(view self) : Typeface { self.s.face }

    // pushTheme draws everything up to popTheme with t, a theme in this
    // context's scale: start from theme() and change what you need,
    //     var t = gui.theme();
    //     t.button = ui.hex(0xa84e71);
    //     gui.pushTheme(t);
    //     gui.button("Delete");
    //     gui.popTheme();
    // The font size stays as it is. Pushes must be popped by endFrame.
    fn pushTheme(view self, Theme t) { ref self.s.pushTheme(t); }
    fn popTheme(view self) { ref self.s.popTheme(); }

    // ---------------------------------------------------------------- overlays

    // beginOverlay starts a layer drawn above every window, for tooltips,
    // dropdowns, menus and popups. It has no chrome: draw it yourself, and
    // place items in r from its top-left corner. With input it takes the
    // mouse over r ahead of the windows under it (from the next frame, as
    // windows do); a tooltip passes false so the mouse still reaches what
    // is under it. Begin it every frame it shows; end it with endOverlay.
    fn beginOverlay(view self, str label, Rect r, bool input = true) { ref self.s.beginOverlay(label, r, input); }
    fn endOverlay(view self) { ref self.s.endOverlay(); }

    // ---------------------------------------------------------------- popups (popup.bi)

    // openPopup opens the popup with this id (shown by beginPopup with the
    // same id, here or in a later frame), at the mouse.
    fn openPopup(view self, str id) { ref self.s.openPopup(id); }

    // openPopupAt opens popup id under anchor, or above it when there is
    // no room below, rather than at the mouse: a completion list at a code
    // area's caret (areaInfo(id).caretRect). Called again while it is open,
    // it follows anchor. keyboard starts the arrow keys on its first item.
    fn openPopupAt(view self, str id, Rect anchor, bool keyboard = true) { ref self.s.openPopupAt(id, anchor, keyboard); }

    // beginPopup lays out the popup id while it is open: it reports
    // whether it is, and then its items follow, up to endPopup. It sizes
    // itself to them (laid out unseen the first frame), stays inside the
    // display, and closes on a click outside it or Escape.
    fn beginPopup(view self, str id) : bool { ref self.s.beginPopup(id) }

    // beginPopupModal is a popup with a title bar, in the middle of the
    // display, that dims what is under it and takes all the mouse: only
    // closeCurrentPopup (or its close button, with closable) closes it.
    // Open it with openPopup(name).
    fn beginPopupModal(view self, str name, bool closable = false) : bool { ref self.s.beginPopupModal(name, closable) }

    fn endPopup(view self) { ref self.s.endPopup(); }

    // closeCurrentPopup closes the popup being laid out, and those above
    // it; in a menu, the menus it is in too.
    fn closeCurrentPopup(view self) { ref self.s.closeCurrentPopup(); }

    fn isPopupOpen(view self, str id) : bool { self.s.isPopupOpen(self.s.id(id)) }

    // beginPopupContextItem opens a popup when button (the right by
    // default) is released over the last item, and begins it: a context
    // menu. id names it; "" uses the item's own id.
    fn beginPopupContextItem(view self, str id = "", window.MouseButton button = window.MouseButton.Right) : bool {
        ref self.s.beginPopupContextItem(id, buttonIndex(button))
    }

    // beginPopupContextWindow is the same over the window being laid out
    // (overItems false: only where no item is hovered), and
    // beginPopupContextVoid over no window.
    fn beginPopupContextWindow(view self, str id = "", window.MouseButton button = window.MouseButton.Right, bool overItems = true) : bool {
        ref self.s.beginPopupContextWindow(id, buttonIndex(button), overItems)
    }
    fn beginPopupContextVoid(view self, str id = "", window.MouseButton button = window.MouseButton.Right) : bool {
        ref self.s.beginPopupContextVoid(id, buttonIndex(button))
    }

    // beginTooltip starts a tooltip beside the mouse, above everything,
    // sized to its items, up to endTooltip; setTooltip(text) is one with a
    // line of text. Call them each frame the tooltip shows.
    fn beginTooltip(view self) { ref self.s.beginTooltip(); }
    fn endTooltip(view self) { ref self.s.endTooltip(); }
    fn setTooltip(view self, str text) { ref self.s.setTooltip(text); }

    // beginTooltipAt starts a tooltip beside anchor rather than the mouse:
    // under it, or over it where there is no room below, so it never covers
    // it (the word a hover is about). End it with endTooltip.
    fn beginTooltipAt(view self, Rect anchor) { ref self.s.beginTooltipAt(anchor); }

    // hoverCard draws a code area's hover card where it is laid out (in a
    // tooltip): each note once, beside a bar of its colour (a leading
    // `error:`-like word in that colour), then markdown, the Markdown a
    // language server's hover sends (code blocks, `inline code`, **strong**,
    // [links](target), --- rules, - lists, # headings), wrapped to a
    // readable width. hoverCardWith colours its code blocks with highlight.
    fn hoverCard(view self, List<HoverNote> notes, str markdown) {
        let card = ref self.s.hoverCard(notes, markdown, noSpans);
        ref self.s.drawCard(card);
    }
    fn hoverCardWith(view self, List<HoverNote> notes, str markdown, fn(view str) : List<TextSpan> highlight) {
        let card = ref self.s.hoverCard(notes, markdown, highlight);
        ref self.s.drawCard(card);
    }

    // setItemTooltip shows text in a tooltip once the last item has been
    // hovered, the mouse still, for the theme's hoverDelay; beginItemTooltip
    // begins one then (end it with endTooltip) and reports whether it did.
    fn setItemTooltip(view self, str text) {
        if self.s.itemHoveredFor(self.s.theme.hoverDelay) { ref self.s.setTooltip(text); }
    }
    fn beginItemTooltip(view self) : bool {
        if !self.s.itemHoveredFor(self.s.theme.hoverDelay) { return false; }
        ref self.s.beginTooltip();
        true
    }

    // isItemHoveredFor is whether the last item has been hovered, with the
    // mouse still, for seconds.
    fn isItemHoveredFor(view self, f32 seconds) : bool { self.s.itemHoveredFor(seconds) }

    // ---------------------------------------------------------------- menus (popup.bi)

    // beginMenuBar fills the menu bar of the window being laid out, one
    // begun with WindowOptions { menuBar: true }, up to endMenuBar.
    fn beginMenuBar(view self) : bool { ref self.s.beginMenuBar() }
    fn endMenuBar(view self) { ref self.s.endMenuBar(); }

    // beginMainMenuBar is a menu bar across the top of the display, above
    // the windows, up to endMainMenuBar; the background's items start
    // under it.
    fn beginMainMenuBar(view self) : bool { ref self.s.beginMainMenuBar() }
    fn endMainMenuBar(view self) { ref self.s.endMainMenuBar(); }

    // beginMenu is a menu in a menu bar (opened by a click, or by hovering
    // once another of the bar's is open) or a submenu in a menu (opened by
    // hovering it, or Right): it reports whether it is open, and then its
    // items follow, up to endMenu. Disabled, it shows dimmed and doesn't open.
    fn beginMenu(view self, str label, bool enabled = true) : bool { ref self.s.beginMenu(label, enabled) }
    fn endMenu(view self) { ref self.s.endMenu(); }

    // menuItem is an item of a menu (or a menu bar): it reports whether it
    // was picked, by a click or Enter, which closes the menus. shortcut
    // shows dimmed on its right; checked shows a check mark; disabled, it
    // is dimmed and can't be picked.
    fn menuItem(view self, str label, str shortcut = "", bool checked = false, bool enabled = true) : bool {
        ref self.s.menuItem(label, shortcut, checked, enabled)
    }

    // menuItemToggle is a menu item that flips checked when picked.
    fn menuItemToggle(view self, str label, str shortcut, ref bool checked, bool enabled = true) : bool {
        let picked = ref self.s.menuItem(label, shortcut, checked, enabled, true);
        if picked { checked = !checked; }
        picked
    }

    // ---------------------------------------------------------------- combo boxes and selectables (combo.bi)

    // beginCombo is a combo box showing preview: a click opens a popup
    // under it, as wide as it and heightItems rows tall at most (scrolling
    // past that), and it reports whether the popup is open: then its
    // items follow (selectables, usually), up to endCombo. Picking a
    // selectable closes it; so do a click outside and Escape, and the
    // arrow keys and Enter pick from the keyboard.
    fn beginCombo(view self, str label, str preview, int heightItems = 8) : bool { ref self.s.beginCombo(label, preview, heightItems) }
    fn endCombo(view self) { ref self.s.endCombo(); }

    // combo chooses one of items: current is the chosen index (-1: none).
    // It reports whether it changed.
    fn combo(view self, str label, ref int current, view List<str> items, int heightItems = 8) : bool {
        ref self.s.combo(label, ref current, items, heightItems)
    }

    // selectable is a row of text, highlighted when hovered and when
    // selected; it reports whether it was clicked (or picked by the
    // keyboard in a popup, which it then closes). w and h size it (0: the
    // rest of the line, one line tall); opts spans a table's columns,
    // allows double clicks, keeps the popup open or disables it.
    fn selectable(view self, str label, bool selected = false, SelectableOptions opts = SelectableOptions {}, f32 w = 0.0, f32 h = 0.0) : bool {
        ref self.s.selectable(label, selected, opts, w, h)
    }

    // selectableMulti is item index of a list selected through sel: a
    // click selects it alone, Ctrl+click (Command on macOS) toggles it,
    // Shift+click selects the range from the last click. It reports
    // whether the selection changed.
    fn selectableMulti(view self, str label, int index, ref Selection sel, SelectableOptions opts = SelectableOptions {}) : bool {
        ref self.s.selectableMulti(label, index, ref sel, opts)
    }

    // multiSelectKeys lets the keyboard change sel, a list of count items,
    // while the mouse is over its window and no field is edited: Up, Down,
    // Home, End move (with Shift, selecting the range; with Ctrl, only
    // moving), Ctrl+A selects all, Escape clears. Call it once a frame
    // after the list's items; it reports whether the selection changed.
    fn multiSelectKeys(view self, ref Selection sel, int count) : bool { ref self.s.multiSelectKeys(ref sel, count) }

    // ---------------------------------------------------------------- number fields (number.bi)

    // dragFloat changes value as the mouse drags across the field, speed
    // per pixel (Shift: ten times faster, Alt: ten times slower), kept
    // from lo to hi when they differ, shown through format ("%.3f",
    // "%.1f deg"). Ctrl+click or a double click types a number into it
    // (applied as typed; Enter, Tab or a click elsewhere end, Escape puts
    // it back). It reports whether value changed.
    fn dragFloat(view self, str label, ref f32 value, f32 speed = 1.0, f32 lo = 0.0, f32 hi = 0.0, str format = "%.3f") : bool {
        var List<f64> vs = [f64(value)];
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, false, List<Rgba8>()) { return false; }
        value = f32(vs[0]);
        true
    }

    // dragFloat2, 3 and 4 are fields of two to four parts side by side,
    // each dragged or typed into alone; colors marks each part with a bar
    // of its colour on its left (axis colours, say), and partRects gives
    // where the parts went.
    fn dragFloat2(view self, str label, ref vec2 value, f32 speed = 1.0, f32 lo = 0.0, f32 hi = 0.0, str format = "%.3f", List<Rgba8> colors = List<Rgba8>()) : bool {
        var List<f64> vs = [f64(value.x), f64(value.y)];
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, false, colors) { return false; }
        value = vec2(f32(vs[0]), f32(vs[1]));
        true
    }
    fn dragFloat3(view self, str label, ref vec3 value, f32 speed = 1.0, f32 lo = 0.0, f32 hi = 0.0, str format = "%.3f", List<Rgba8> colors = List<Rgba8>()) : bool {
        var List<f64> vs = [f64(value.x), f64(value.y), f64(value.z)];
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, false, colors) { return false; }
        value = vec3(f32(vs[0]), f32(vs[1]), f32(vs[2]));
        true
    }
    fn dragFloat4(view self, str label, ref vec4 value, f32 speed = 1.0, f32 lo = 0.0, f32 hi = 0.0, str format = "%.3f", List<Rgba8> colors = List<Rgba8>()) : bool {
        var List<f64> vs = [f64(value.x), f64(value.y), f64(value.z), f64(value.w)];
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, false, colors) { return false; }
        value = vec4(f32(vs[0]), f32(vs[1]), f32(vs[2]), f32(vs[3]));
        true
    }

    // dragFloatN is the same over any number of floats (1 to 4).
    fn dragFloatN(view self, str label, MutSlice<f32> values, f32 speed = 1.0, f32 lo = 0.0, f32 hi = 0.0, str format = "%.3f", List<Rgba8> colors = List<Rgba8>()) : bool {
        var List<f64> vs = List<f64>();
        for x in values { ref vs.push(f64(x)); }
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, false, colors) { return false; }
        for k in 0..values.len() { values[k] = f32(vs[k]); }
        true
    }

    // dragInt is dragFloat for whole numbers ("%d").
    fn dragInt(view self, str label, ref int value, f32 speed = 1.0, int lo = 0, int hi = 0, str format = "%d") : bool {
        var List<f64> vs = [f64(value)];
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, true, List<Rgba8>()) { return false; }
        value = int(vs[0]);
        true
    }
    fn dragInt2(view self, str label, ref ivec2 value, f32 speed = 1.0, int lo = 0, int hi = 0, str format = "%d", List<Rgba8> colors = List<Rgba8>()) : bool {
        var List<f64> vs = [f64(value.x), f64(value.y)];
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, true, colors) { return false; }
        value = ivec2(i32(int(vs[0])), i32(int(vs[1])));
        true
    }
    fn dragInt3(view self, str label, ref ivec3 value, f32 speed = 1.0, int lo = 0, int hi = 0, str format = "%d", List<Rgba8> colors = List<Rgba8>()) : bool {
        var List<f64> vs = [f64(value.x), f64(value.y), f64(value.z)];
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, true, colors) { return false; }
        value = ivec3(i32(int(vs[0])), i32(int(vs[1])), i32(int(vs[2])));
        true
    }
    fn dragIntN(view self, str label, MutSlice<int> values, f32 speed = 1.0, int lo = 0, int hi = 0, str format = "%d", List<Rgba8> colors = List<Rgba8>()) : bool {
        var List<f64> vs = List<f64>();
        for x in values { ref vs.push(f64(x)); }
        if !ref self.s.dragN(label, vs.asMutSlice(), f64(speed), f64(lo), f64(hi), format, true, colors) { return false; }
        for k in 0..values.len() { values[k] = int(vs[k]); }
        true
    }

    // partRects is where the parts of the last number field went.
    fn partRects(view self) : List<Rect> { self.s.parts }

    // inputFloat is a text field holding a number (applied as typed), with
    // - and + buttons stepping it by step (Ctrl: stepFast) when step isn't 0.
    fn inputFloat(view self, str label, ref f32 value, f32 step = 0.0, f32 stepFast = 0.0, str format = "%.3f") : bool {
        var v = f64(value);
        if !ref self.s.inputNumber(label, ref v, f64(step), f64(stepFast), format, false) { return false; }
        value = f32(v);
        true
    }

    // inputInt is inputFloat for whole numbers, stepping by 1 (Ctrl: 100).
    fn inputInt(view self, str label, ref int value, int step = 1, int stepFast = 100) : bool {
        var v = f64(value);
        if !ref self.s.inputNumber(label, ref v, f64(step), f64(stepFast), "%d", true) { return false; }
        value = int(v);
        true
    }

    // ---------------------------------------------------------------- colours (color.bi)

    // colorEdit3 edits a colour (0 to 1 each) as R, G and B parts dragged
    // from 0 to 255 (opts.floats: 0 to 1) and a swatch; a click on the
    // swatch opens a picker under it. It reports whether value changed.
    fn colorEdit3(view self, str label, ref vec3 value, ColorOptions opts = ColorOptions {}) : bool {
        var List<f32> c = [value.x, value.y, value.z];
        if !ref self.s.colorEdit(label, c.asMutSlice(), opts) { return false; }
        value = vec3(c[0], c[1], c[2]);
        true
    }

    // colorEdit4 is colorEdit3 with alpha: an A part, and the swatch's
    // right half over a checkerboard.
    fn colorEdit4(view self, str label, ref vec4 value, ColorOptions opts = ColorOptions {}) : bool {
        var List<f32> c = [value.x, value.y, value.z, value.w];
        if !ref self.s.colorEdit(label, c.asMutSlice(), opts) { return false; }
        value = vec4(c[0], c[1], c[2], c[3]);
        true
    }

    // colorPicker3 is a picker under its label: a square of saturation
    // (across) and value (down) in the hue, which the bar beside it picks,
    // and the colour's swatch and hex code under them. nextItemWidth sets
    // its width.
    fn colorPicker3(view self, str label, ref vec3 value, ColorOptions opts = ColorOptions {}) : bool {
        var List<f32> c = [value.x, value.y, value.z];
        if !ref self.s.colorPicker(label, c.asMutSlice(), opts) { return false; }
        value = vec3(c[0], c[1], c[2]);
        true
    }

    // colorPicker4 adds an alpha bar (unless opts.noAlphaBar).
    fn colorPicker4(view self, str label, ref vec4 value, ColorOptions opts = ColorOptions {}) : bool {
        var List<f32> c = [value.x, value.y, value.z, value.w];
        if !ref self.s.colorPicker(label, c.asMutSlice(), opts) { return false; }
        value = vec4(c[0], c[1], c[2], c[3]);
        true
    }

    // colorButton is a w x h swatch of value (w, h 0: a line tall) that
    // reports a click.
    fn colorButton(view self, str label, vec4 value, f32 w = 0.0, f32 h = 0.0) : bool {
        let fh = self.s.frameH();
        let r = ref self.s.place(w > 0.0 ? w : fh, h > 0.0 ? h : fh);
        ref self.s.colorButton(self.s.id(label), shown(label), r, value, true)
    }

    // ---------------------------------------------------------------- drag and drop (dragdrop.bi)

    // beginDragDropSource, after an item, reports whether it is being
    // dragged (held and moved past the theme's dragThreshold; an item
    // without an id, a label or image, can be too): then give the payload
    // and lay out what shows at the mouse (in a tooltip, unless noPreview),
    // up to endDragDropSource.
    fn beginDragDropSource(view self, bool noPreview = false) : bool { ref self.s.beginDragDropSource(noPreview) }
    fn endDragDropSource(view self) { ref self.s.endDragDropSource(); }

    // setDragDropPayload sets what the drag carries: a kind (a name of
    // your own), which targets ask for, and bytes; setDragDropPayloadText
    // carries text, and setDragDropPayloadValue any value (as JSON:
    // Payload.value<T>() reads it).
    fn setDragDropPayload(view self, str kind, List<u8> data) { ref self.s.setDragDropPayload(kind, data); }
    fn setDragDropPayloadText(view self, str kind, str text) { ref self.s.setDragDropPayload(kind, text.bytes()); }

    // beginDragDropTarget, after an item, reports whether a drag (not its
    // own) is over it: then acceptDragDropPayload, up to endDragDropTarget.
    // beginDragDropTargetRect is the same over a rectangle of your own (a
    // panel's empty part), with label's id.
    fn beginDragDropTarget(view self) : bool { ref self.s.beginDragDropTarget() }
    fn beginDragDropTargetRect(view self, str label, Rect r) : bool { ref self.s.beginDragDropTargetAt(self.s.id(label), r) }
    fn endDragDropTarget(view self) { ref self.s.endDragDropTarget(); }

    // acceptDragDropPayload takes a payload of kind: it returns it in the
    // frame it is dropped on the target (delivery), or with beforeDelivery
    // every frame it is over it (preview first), and outlines the target
    // in the theme's dragDropTarget while it is (unless noHighlight). Of
    // nested targets the smallest takes it.
    fn acceptDragDropPayload(view self, str kind, bool beforeDelivery = false, bool noHighlight = false) : Payload? {
        ref self.s.acceptDragDropPayload(kind, beforeDelivery, noHighlight)
    }

    // dragDropPayload is what is being dragged, if anything; isDragDropActive
    // whether a drag is being made.
    fn dragDropPayload(view self) : Payload? { self.s.dragDropPayload() }
    fn isDragDropActive(view self) : bool { self.s.dnd.active }

    // ---------------------------------------------------------------- custom widgets

    // reserve places an item w by h pixels in the layout, as a widget
    // does (w <= 0: the rest of the line), and returns where it went.
    // With interact and the drawing calls below, it is how widgets of your
    // own are made:
    //     let r = gui.reserve(120.0, 24.0);
    //     let i = gui.interact("tab##scene", r);
    //     gui.fillRect(r, i.hovered ? hover : bg, rounding: 6.0, corners: ui.Corners.top());
    //     if i.clicked { selected = 0; }
    fn reserve(view self, f32 w, f32 h) : Rect { ref self.s.place(w, h) }

    // interact is what the mouse did to the area r this frame, as an item
    // with this label: hovered, pressed, held, clicked. Only the topmost
    // window's or overlay's items under the mouse are hovered.
    fn interact(view self, str label, Rect r) : Interaction { ref self.s.behave(self.s.id(label), r) }

    // isVisible is whether any of r shows in the current window or region.
    fn isVisible(view self, Rect r) : bool { self.s.visible(r) }

    // isHovered is whether the mouse is over r, in the window under it.
    fn isHovered(view self, Rect r) : bool { self.s.hoverable(r) }

    // contentRect is the area items are laid out in: the current window's
    // or region's, from the left edge to the right, top to the cursor's line.
    fn contentRect(view self) : Rect {
        let r = self.s.region();
        Rect.new(r.left + r.indent, r.cursorY, r.right - r.left - r.indent, r.clip.bottom() - r.cursorY)
    }

    // mousePos is where the mouse is; isMouseDown, isMousePressed (went down
    // this frame) and isMouseReleased (went up) report a button.
    fn mousePos(view self) : vec2 { self.s.mouse }
    fn isMouseDown(view self, window.MouseButton b) : bool { self.s.down[buttonIndex(b)] }
    fn isMousePressed(view self, window.MouseButton b) : bool { self.s.pressed[buttonIndex(b)] }
    fn isMouseReleased(view self, window.MouseButton b) : bool { self.s.released[buttonIndex(b)] }

    // isMouseDoubleClicked is whether the left button went down a second
    // time this frame, within 0.3 seconds and a few pixels of the first.
    fn isMouseDoubleClicked(view self) : bool { self.s.doubleClicked }

    // ---------------------------------------------------------------- drawing

    // These draw into the current window (or overlay, or the background)
    // on top of what it has drawn so far, clipped to it, anti-aliased.
    // Rounding is a corner radius in pixels; corners picks which.

    fn fillRect(view self, Rect r, Rgba8 c, f32 rounding = 0.0, Corners corners = Corners {}) { ref self.s.fillRect(r, c, rounding, corners); }

    // strokeRect outlines r inside its edge.
    fn strokeRect(view self, Rect r, Rgba8 c, f32 rounding = 0.0, f32 thickness = 1.0, Corners corners = Corners {}) {
        ref self.s.strokeRect(r, c, rounding, thickness, corners);
    }

    // fillRectGradient goes from one colour to the other, top to bottom
    // or (horizontal) left to right.
    fn fillRectGradient(view self, Rect r, Rgba8 from, Rgba8 to, bool horizontal = false, f32 rounding = 0.0, Corners corners = Corners {}) {
        ref self.s.fillRectGradient(r, from, to, horizontal, rounding, corners);
    }

    fn fillCircle(view self, vec2 center, f32 radius, Rgba8 c) { ref self.s.fillCircle(center, radius, c); }
    fn strokeCircle(view self, vec2 center, f32 radius, Rgba8 c, f32 thickness = 1.0) { ref self.s.strokeCircle(center, radius, c, thickness); }

    fn line(view self, vec2 a, vec2 b, Rgba8 c, f32 thickness = 1.0) { ref self.s.stroke([a, b], c, thickness, false); }

    // polyline joins the points with lines (and the last to the first if closed).
    fn polyline(view self, view List<vec2> points, Rgba8 c, f32 thickness = 1.0, bool closed = false) {
        ref self.s.stroke(points, c, thickness, closed);
    }

    // fillConvex fills a convex polygon (either winding).
    fn fillConvex(view self, view List<vec2> points, Rgba8 c) { ref self.s.fillPoly(points, c); }

    fn fillTriangle(view self, vec2 a, vec2 b, vec2 c, Rgba8 col) { ref self.s.fillPoly([a, b, c], col); }

    // shadow draws a drop shadow for a box r: moved by (dx, dy), grown by
    // spread, blurred over blur pixels (0: a hard shadow), with the box's
    // rounding. Draw it before the box. hollow leaves out the shadow's
    // solid middle, for a see-through box: only its blurred edge shows.
    fn shadow(view self, Rect r, Rgba8 c, f32 blur = 8.0, f32 dx = 0.0, f32 dy = 0.0, f32 rounding = 0.0, f32 spread = 0.0, bool hollow = false) {
        ref self.s.shadow(r, c, blur, dx, dy, rounding, spread, hollow);
    }

    // drawImage draws texture (see image) over r, with uvs uv0 at its
    // top-left corner and uv1 at its bottom-right, tinted.
    fn drawImage(view self, int texture, Rect r, vec2 uv0 = vec2(0.0, 0.0), vec2 uv1 = vec2(1.0, 1.0), Rgba8 tint = rgba(255, 255, 255, 255)) {
        ref self.s.drawImage(texture, r, uv0, uv1, tint);
    }

    // drawImageQuad draws texture over the four corners p (in order around
    // the quad), corner k showing uv[k]: a turned or mirrored picture.
    fn drawImageQuad(view self, int texture, [4]vec2 p, [4]vec2 uv, Rgba8 tint = rgba(255, 255, 255, 255)) {
        ref self.s.drawImageQuad(texture, p, uv, tint);
    }

    // drawText draws a line of text with its top-left corner at (x, y).
    fn drawText(view self, f32 x, f32 y, str text, Rgba8 c) { ref self.s.drawText(x, y, text, c); }

    // drawTextIn draws text like drawText, clipped to box where it doesn't
    // fit in it.
    fn drawTextIn(view self, Rect box, f32 x, f32 y, str text, Rgba8 c) { ref self.s.drawTextIn(box, x, y, text, c); }

    // pushClip limits drawing to r (within the current clip) until popClip.
    fn pushClip(view self, Rect r) { ref self.s.pushClip(r); }
    fn popClip(view self) { ref self.s.popClip(); }
}

impl State {
    fn measureText(ref self, view str text) : f32 { ref self.face.measure(text) }

}
