// The context's state: input for the frame, the ID stack, hot, active and
// focused items, windows and their layers, and the layout cursor. Widgets
// (widgets.bi) are methods on it; ui.bi wraps it in the Ui handle.

// InEvent is a key or typed text, kept in arrival order so that a text
// field applies "type, backspace, type" as typed within one frame.
enum InEvent {
    Key(window.Key key, bool shift, bool ctrl, bool cmd),
    Text(str text),
}

// Win is a window's state, kept between frames.
struct Win {
    u32 id;
    str title;
    Rect rect;
    bool collapsed;
    f32 scroll;
    f32 contentH;
    int lastFrame;
    DrawList list;
    bool overlay = false;        // beginOverlay's: above every window, no chrome
    bool input = true;           // whether it takes the mouse
    WindowOptions opts = WindowOptions {};
    f32 contentW = 0.0;          // a popup's: its content's natural width last frame
    bool hidden = false;         // a popup sizing itself: laid out, not drawn
    bool modal = false;          // a modal popup: what is under it takes no input
}

// ScrollState is a scrolling region's offset and the height its content
// had last frame.
struct ScrollState {
    f32 scroll;
    f32 contentH;
    f32 scrollX = 0.0;      // a child region's sideways scroll and content width
    f32 contentW = 0.0;
}

// Region is a box items are laid out in: the screen, a window's content,
// a scrolling region. Lines stack downwards from the cursor.
struct Region {
    u32 id;
    int layer;          // the window whose list it draws into, -1 for the background
    Rect clip;          // what is visible: items outside are not drawn or clickable
    f32 left;
    f32 right;
    f32 top;            // where content starts, scrolled
    f32 cursorY;        // the next line
    f32 indent = 0.0;
    f32 lineX = 0.0;    // after the last item on the current line
    f32 lineY = 0.0;
    f32 lineH = 0.0;
    bool sameLine = false;
    f32 maxY = 0.0;     // the lowest item's bottom
    // columns and tables: items fill cols cells a row
    int cols = 0;
    int col = 0;
    int row = 0;
    f32 colW = 0.0;
    f32 cellX = 0.0;    // padding inside a cell
    f32 cellY = 0.0;
    f32 rowY = 0.0;
    f32 rowH = 0.0;
    bool table = false;
    f32 tableTop = 0.0;
    Rect outer = Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 };    // a scrolling region's box
    f32 maxX = 0.0;     // the right edge of the widest item at its natural width (popups size to it)
    bool bar = false;   // a menu bar: items go left to right
    bool child = false; // a child region (beginChild)
    f32 scrollX = 0.0;  // a child region's horizontal scroll
    f32 maxRight = 0.0; // the right edge of the widest item, for horizontal scrolling
    f32 padBottom = 0.0;   // the padding under its content (what a child region's height leaves)
}

// EditState is the text field being edited: its own copy of the text,
// the caret and the selection's other end (byte offsets on code point
// boundaries), and how far the text is scrolled left.
struct EditState {
    u32 id = 0;
    str text = "";
    str original = "";
    int caret = 0;
    int anchor = 0;
    f32 scrollX = 0.0;
    f32 wantX = -1.0;       // a text area's column for Up and Down, in pixels (-1: the caret's)
    bool moved = false;     // the caret moved or the text changed this frame: scroll to it
}

// Interaction is what the mouse did to an item this frame.
struct Interaction {
    bool hovered = false;
    bool pressed = false;   // the button went down on it
    bool held = false;      // it is down, and went down on it
    bool clicked = false;   // released over it after going down on it
}

struct State {
    Theme base;
    Theme theme;
    f32 scale;
    Typeface face;
    int frame = 0;
    int width = 0;
    int height = 0;

    // input
    vec2 mouse = vec2(-1.0, -1.0);
    [3]bool down = [false, false, false];
    [3]bool pressed = [false, false, false];
    [3]bool released = [false, false, false];
    f32 wheel = 0.0;
    f32 wheelX = 0.0;            // sideways, positive to the left
    bool shift = false;
    bool ctrl = false;
    bool cmd = false;            // Super (Command on macOS) is down
    bool alt = false;
    List<InEvent> events;

    // the platform: the window bindWindow gave, whose clipboard text
    // fields use, else a clipboard of the context's own
    window.Window? win = null;
    str clip = "";

    // an input method's composition (Preedit events) for the field being
    // edited, and where that field's caret was last drawn
    str preedit = "";
    int preeditCaret = 0;
    Rect caretRect = Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 };

    // items
    List<u32> ids;
    u32 hot = 0;
    u32 active = 0;
    bool activeSeen = false;
    vec2 dragOffset = vec2(0.0, 0.0);
    u32 focus = 0;
    bool focusSeen = false;
    bool focusClaimed = false;
    bool tabPending = false;
    bool focusNext = false;      // setKeyboardFocusHere: the next text field or area takes focus
    u32 focusWant = 0;           // focusItem: the field with this id does
    int focusWantFrame = 0;      // the frame either was asked in
    int areaPage = 1;            // the focused text area's lines in view, for PageUp and PageDown
    // code areas (textarea.bi): each one's caret, selection, undo history
    // and highlighting, kept between frames; the commands waiting for them;
    // what each reported when last laid out; and, while one is laid out,
    // its index in areaKeeps, its settings and the text before an edit
    List<AreaKeep> areaKeeps = List<AreaKeep>();
    List<AreaOrder> areaOrders = List<AreaOrder>();
    Map<u32, AreaInfo> areaInfos = Map<u32, AreaInfo>();
    int areaAt = -1;
    bool areaUndo = false;
    bool areaReadOnly = false;
    str areaBefore = "";
    int areaBeforeCaret = 0;
    int areaBeforeAnchor = 0;
    EditState edit;
    Rect lastItem = Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 };
    u32 lastId = 0;
    bool lastHovered = false;
    f32 nextWidth = 0.0;         // nextItemWidth's, for the next slider or text field
    window.Cursor cursorWant = window.Cursor.Arrow;   // the pointer shape items ask for this frame
    window.Cursor cursorShown = window.Cursor.Arrow;  // the last frame's, for cursor()

    // layers
    List<Win> windows;
    List<int> order;             // indices into windows, back to front
    u32 hoveredWin = 0;          // the window under the mouse (0: none, the background)
    bool wheelUsed = false;
    DrawList root;
    List<Region> regions;
    Map<u32, bool> open;         // tree nodes and collapsing headers
    Map<u32, ScrollState> scrolls;
    List<Theme> themes;          // pushTheme's stack of the themes it replaced

    // placement for the next beginWindow (setNextWindowPos, ...Size), and
    // the tab bars being laid out (panels.bi)
    Placement nextPos = Placement {};
    Placement nextSize = Placement {};
    List<TabBar> tabBars;
    Map<u32, u32> tabsShown;     // a tab bar's id: its selected tab's id

    // time, for hover delays: beginFrame's dt adds up; when the mouse last
    // moved, and the item hovered (with an id) since when
    f64 time = 0.0;
    f32 dt = 0.0;
    vec2 prevMouse = vec2(-1.0, -1.0);    // the mouse in the frame before
    f64 mouseMoved = 0.0;
    u32 hoverId = 0;
    f64 hoverStart = 0.0;
    bool hoverSeen = false;
    // the keyboard's activation of an item (Enter in a menu), from the
    // frame before: behave reports it as a click
    u32 navPress = 0;
    u32 navPressNext = 0;
    // double clicks: the left button went down twice within 0.3 s, a few pixels apart
    bool doubleClicked = false;
    f64 lastPressTime = -10.0;
    vec2 lastPressPos = vec2(-100.0, -100.0);

    // popups, menus and tooltips (popup.bi): open, bottom to top; the
    // ones begun this frame; the bottom one a click closed this frame
    List<PopupRef> popups = List<PopupRef>();
    List<PopupFrame> popupBegun = List<PopupFrame>();
    u32 clickClosed = 0;
    int tooltips = 0;
    // number fields (number.bi): the drag being made, the field typed
    // into, and the rectangles of the last multi-component field's parts
    NumberDrag numDrag = NumberDrag {};
    u32 numInput = 0;
    List<Rect> parts = List<Rect>();
    Map<u32, vec3> hues = Map<u32, vec3>();   // colour pickers' hue, saturation and value, kept between frames
    List<SavedItem> savedItems = List<SavedItem>();
    vec2 menuBarAt = vec2(0.0, 0.0);      // a menu bar's next item
    // tables (table.bi): those being laid out, inner last; each one's
    // column widths, sorting and scroll, kept between frames; the list
    // clippers open, and the item heights they measured
    List<TableFrame> tableStack = List<TableFrame>();
    Map<u32, TableState> tables = Map<u32, TableState>();
    List<ClipperFrame> clippers = List<ClipperFrame>();
    Map<u32, f32> clipPitch = Map<u32, f32>();
    List<ChildFrame> childStack = List<ChildFrame>();   // child regions being laid out (child.bi)
    DragDrop dnd = DragDrop {};          // the drag and drop being made (dragdrop.bi)
    // fonts (fonts.bi): every face, by number (0: the context's own) and
    // its size at scale 1 (0: the theme's); face above is the current one
    // and holds the atlas they share, while its slot here stands empty;
    // pushFont's stack of the faces it replaced
    List<Typeface> fonts;
    List<f32> fontSizes;
    int fontCur = 0;
    List<int> fontStack = List<int>();
    // icons (icons.bi): the SVGs added, by Icon id - 1, and where each
    // size of each is baked in the atlas
    List<Svg> icons = List<Svg>();
    Map<IconKey, IconBake> iconBakes = Map<IconKey, IconBake>();

    // accessibility (access.bi): this frame's nodes, the containers open
    // (indices into anodes) with how many unnamed nodes each has, the ids
    // used, the last frame's tree, and the requests for this frame
    List<window.AccessNode> anodes;
    List<int> aopen;
    List<int> acount;
    Map<u64, bool> aseen;
    window.AccessTree atree;
    str accessName = "";
    List<AccessAsk> asks;
}

const FNV_OFFSET = 2166136261;
const FNV_PRIME = 16777619;

priv fn hashStr(u32 seed, view str s) : u32 {
    var h = seed;
    for i in 0..s.len() { h = u32.wrap(u64(h ^ u32(s.byteAt(i))) * FNV_PRIME); }
    h == 0 ? 1 : h
}

// shown is a label as displayed: text from "##" on only makes the id unique.
priv fn shown(view str label) : str {
    let at = label.find("##");
    at == null ? label : label.sub(0, at)
}

priv fn newState(Font font, Theme theme, f32 scale, bool pixel = false) : State {
    let t = theme.scaled(scale);
    let size = faceSizeFor(theme.fontSize, scale, pixel);
    State {
        base: theme, theme: t, scale: scale, face: Typeface.new(font, size, pixel),
        fonts: [Typeface.bare(font, size, pixel, Atlas.blank())], fontSizes: [0.0],
        events: List<InEvent>(), ids: List<u32>(), edit: EditState {},
        windows: List<Win>(), order: List<int>(), root: DrawList.new(), regions: List<Region>(),
        open: Map<u32, bool>(), scrolls: Map<u32, ScrollState>(), themes: List<Theme>(),
        tabBars: List<TabBar>(), tabsShown: Map<u32, u32>(),
        anodes: List<window.AccessNode>(), aopen: List<int>(), acount: List<int>(), aseen: Map<u64, bool>(),
        atree: window.AccessTree { nodes: List<window.AccessNode>() }, asks: List<AccessAsk>(),
    }
}

impl State {
    // ---------------------------------------------------------------- input

    fn mouseMove(ref self, f32 x, f32 y) { self.mouse = vec2(x, y); }

    fn mouseButton(ref self, int b, bool isDown) {
        if b < 0 || b > 2 { return; }
        if isDown && !self.down[b] { self.pressed[b] = true; }
        if !isDown && self.down[b] { self.released[b] = true; }
        self.down[b] = isDown;
    }

    fn keyDown(ref self, window.Key k) {
        match k {
            LeftShift => { self.shift = true; },
            RightShift => { self.shift = true; },
            LeftControl => { self.ctrl = true; },
            RightControl => { self.ctrl = true; },
            LeftSuper => { self.cmd = true; },
            RightSuper => { self.cmd = true; },
            LeftAlt => { self.alt = true; },
            RightAlt => { self.alt = true; },
            _ => {},
        }
        ref self.events.push(InEvent.Key(k, self.shift, self.ctrl, self.cmd));
    }

    fn keyUp(ref self, window.Key k) {
        match k {
            LeftShift => { self.shift = false; },
            RightShift => { self.shift = false; },
            LeftControl => { self.ctrl = false; },
            RightControl => { self.ctrl = false; },
            LeftSuper => { self.cmd = false; },
            RightSuper => { self.cmd = false; },
            LeftAlt => { self.alt = false; },
            RightAlt => { self.alt = false; },
            _ => {},
        }
    }

    fn typeText(ref self, str t) { ref self.events.push(InEvent.Text(t)); }

    fn setCursorWant(ref self, window.Cursor c) { self.cursorWant = c; }

    fn bindWindow(ref self, window.Window w) { self.win = w; }

    // setClipboard and clipboardText go through the bound window, if any.
    fn setClipboard(ref self, str t) {
        self.clip = t;
        let w = self.win;
        if w != null { w.setClipboard(t); }
    }

    fn clipboardText(ref self) : str {
        let w = self.win;
        if w != null { return w.clipboard() ?? ""; }
        self.clip
    }

    fn feed(ref self, window.Event e) {
        match e {
            MouseMove(x, y) => ref self.mouseMove(x, y),
            MouseDown(b) => ref self.mouseButton(buttonIndex(b), true),
            MouseUp(b) => ref self.mouseButton(buttonIndex(b), false),
            Scroll(dx, dy) => {
                self.wheel += dy;
                self.wheelX += dx;
            },
            KeyDown(k, repeat, _) => ref self.keyDown(k),
            KeyUp(k, _) => ref self.keyUp(k),
            Text(t) => ref self.typeText(t),
            Preedit(t, c) => {
                self.preedit = t;
                self.preeditCaret = c;
            },
            Resize(w, h) => {
                self.width = w;
                self.height = h;
            },
            Focus(f) => {
                if !f {
                    self.shift = false;
                    self.ctrl = false;
                    self.cmd = false;
                    self.alt = false;
                }
            },
            Access(node, action, value) => ref self.feedAccess(node, action, value),
            _ => {},        // Close, Scale and the rest: the program's
        }
    }

    // ---------------------------------------------------------------- metrics

    fn lineH(view self) : f32 { f32(self.face.lineHeight) }

    // frameH is the height of a framed item: a line of text and padding.
    fn frameH(view self) : f32 { self.lineH() + 2.0 * self.theme.padY }

    fn textW(ref self, view str s) : f32 { (ref self.face.measure(s)).ceil() }

    // ---------------------------------------------------------------- ids

    fn id(view self, view str label) : u32 { hashStr(self.ids[self.ids.len() - 1], label) }

    fn pushId(ref self, view str s) {
        let h = self.id(s);
        ref self.ids.push(h);
    }

    fn popId(ref self) {
        if self.ids.len() <= 1 { panic("ui: popId without pushId"); }
        ref self.ids.pop();
    }

    // ---------------------------------------------------------------- frames

    fn beginFrame(ref self, int width, int height, f32 dt = 0.016666668) {
        if self.regions.len() > 0 { panic("ui: beginFrame twice, or a frame not ended"); }
        self.frame += 1;
        self.dt = dt;
        self.time += f64(dt);
        if self.mouse != self.prevMouse { self.mouseMoved = self.time; }
        self.doubleClicked = false;
        if self.pressed[0] {
            let near = (self.mouse - self.lastPressPos).length <= 6.0 * self.scale;
            self.doubleClicked = self.time - self.lastPressTime <= 0.3 + 0.0001 && near;
            self.lastPressTime = self.doubleClicked ? -10.0 : self.time;
            self.lastPressPos = self.mouse;
        }
        self.width = width;
        self.height = height;
        let screen = Rect.new(0.0, 0.0, f32(width), f32(height));
        // the window under the mouse, from where windows were last frame
        // (overlays first: they are on top)
        self.hoveredWin = 0;
        for pass in 0..2 {
            var k = self.order.len() - 1;
            while k >= 0 && self.hoveredWin == 0 {
                let w = self.windows[self.order[k]];
                if w.overlay == (pass == 0) && w.input && w.lastFrame == self.frame - 1 && self.winHitRect(w).contains(self.mouse) {
                    self.hoveredWin = w.id;
                }
                k -= 1;
            }
        }
        ref self.popupsNewFrame();
        self.navPress = self.navPressNext;
        self.navPressNext = 0;
        self.hoverSeen = false;
        self.tooltips = 0;
        self.hot = 0;
        self.cursorWant = window.Cursor.Arrow;
        self.activeSeen = false;
        self.focusSeen = false;
        self.focusClaimed = false;
        self.wheelUsed = false;
        ref self.ids.clear();
        ref self.ids.push(FNV_OFFSET);
        ref self.accessBegin();
        ref self.root.reset(screen);
        let pad = self.theme.windowPad;
        ref self.regions.push(Region {
            id: 0, layer: -1, clip: screen, left: pad, right: f32(width) - pad,
            top: pad, cursorY: pad, padBottom: pad,
        });
    }

    fn endFrame(ref self) : DrawData {
        if self.regions.len() != 1 {
            panic("ui: endFrame inside a window or region: a beginWindow, beginScroll, columns or beginTable was not ended");
        }
        ref self.regions.pop();
        if self.ids.len() != 1 { panic("ui: endFrame with ids pushed: a pushId or treeNode was not popped"); }
        if self.tabBars.len() != 0 { panic("ui: endFrame inside a tab bar: a beginTabBar was not ended"); }
        if self.popupBegun.len() != 0 { panic("ui: endFrame inside a popup: a beginPopup, beginMenu, beginCombo or beginTooltip was not ended"); }
        ref self.popupsEndFrame();
        ref self.dragDropEndFrame();
        if !self.hoverSeen { self.hoverId = 0; }
        self.prevMouse = self.mouse;
        if self.active != 0 && !self.activeSeen { self.active = 0; }
        if self.pressed[0] && !self.focusClaimed { ref self.unfocus(); }
        if self.focus != 0 && !self.focusSeen { ref self.unfocus(); }
        // a focus request no field took in the frame after the one it came in lapses
        if self.frame > self.focusWantFrame {
            self.focusNext = false;
            self.focusWant = 0;
        }
        self.cursorShown = self.cursorWant;
        ref self.accessEnd();
        let w = self.win;
        if w != null {
            // what a bound window does for the GUI: text input (and its
            // input method) while a field is edited, placed at the caret,
            // and the pointer's shape
            w.textInput(self.focus != 0);
            if self.focus != 0 {
                let r = self.caretRect;
                w.setTextInputRect(int(r.x), int(r.y), max(int(r.w.ceil()), 1), int(r.h.ceil()));
            }
            w.setCursor(self.cursorShown);
            w.setAccessTree(self.atree);
        }
        var d = DrawData.new(self.width, self.height);
        d.atlasWidth = self.face.atlas.width;
        d.atlasHeight = self.face.atlas.height;
        d.atlasVersion = self.face.atlas.version;
        if self.themes.len() != 0 { panic("ui: endFrame with a theme pushed: a pushTheme was not popped"); }
        if self.fontStack.len() != 0 { panic("ui: endFrame with a font pushed: a pushFont was not popped"); }
        ref d.append(self.root);
        for pass in 0..2 {
            for i in self.order {
                let w = self.windows[i];
                if w.overlay == (pass == 1) && w.lastFrame == self.frame { ref d.append(w.list); }
            }
        }
        // input is used up
        self.pressed = [false, false, false];
        self.released = [false, false, false];
        self.wheel = 0.0;
        self.wheelX = 0.0;
        ref self.events.clear();
        ref self.asks.clear();
        d
    }

    fn unfocus(ref self) {
        self.focus = 0;
        self.edit = EditState {};
        self.preedit = "";
    }

    // ---------------------------------------------------------------- drawing into the current layer

    fn layer(view self) : int { self.regions[self.regions.len() - 1].layer }

    fn drawRect(ref self, Rect r, Rgba8 c) {
        let l = self.layer();
        if l < 0 { ref self.root.rect(r, c); } else { ref self.windows[l].list.rect(r, c); }
    }

    fn drawBorder(ref self, Rect r, Rgba8 c, f32 t) {
        let l = self.layer();
        if l < 0 { ref self.root.border(r, c, t); } else { ref self.windows[l].list.border(r, c, t); }
    }

    fn drawTriangle(ref self, vec2 a, vec2 b, vec2 c, Rgba8 col) {
        let l = self.layer();
        if l < 0 { ref self.root.triangle(a, b, c, col); } else { ref self.windows[l].list.triangle(a, b, c, col); }
    }

    // The shapes of shapes.bi, into the current layer.

    fn fillRect(ref self, Rect r, Rgba8 c, f32 rounding = 0.0, Corners corners = Corners {}) {
        let l = self.layer();
        if l < 0 { ref self.root.fillRect(r, c, rounding, corners); } else { ref self.windows[l].list.fillRect(r, c, rounding, corners); }
    }

    fn strokeRect(ref self, Rect r, Rgba8 c, f32 rounding = 0.0, f32 thickness = 1.0, Corners corners = Corners {}) {
        let l = self.layer();
        if l < 0 {
            ref self.root.strokeRect(r, c, rounding, thickness, corners);
        } else {
            ref self.windows[l].list.strokeRect(r, c, rounding, thickness, corners);
        }
    }

    fn fillRectGradient(ref self, Rect r, Rgba8 from, Rgba8 to, bool horizontal, f32 rounding, Corners corners) {
        let l = self.layer();
        if l < 0 {
            ref self.root.fillRectGradient(r, from, to, horizontal, rounding, corners);
        } else {
            ref self.windows[l].list.fillRectGradient(r, from, to, horizontal, rounding, corners);
        }
    }

    fn fillPoly(ref self, view List<vec2> pts, Rgba8 c) {
        let l = self.layer();
        if l < 0 { ref self.root.fillPoly(pts, c); } else { ref self.windows[l].list.fillPoly(pts, c); }
    }

    fn stroke(ref self, view List<vec2> pts, Rgba8 c, f32 thickness, bool closed) {
        let l = self.layer();
        if l < 0 { ref self.root.stroke(pts, c, thickness, closed); } else { ref self.windows[l].list.stroke(pts, c, thickness, closed); }
    }

    fn fillCircle(ref self, vec2 center, f32 radius, Rgba8 c) {
        let l = self.layer();
        if l < 0 { ref self.root.fillCircle(center, radius, c); } else { ref self.windows[l].list.fillCircle(center, radius, c); }
    }

    fn strokeCircle(ref self, vec2 center, f32 radius, Rgba8 c, f32 thickness) {
        let l = self.layer();
        if l < 0 { ref self.root.strokeCircle(center, radius, c, thickness); } else { ref self.windows[l].list.strokeCircle(center, radius, c, thickness); }
    }

    fn shadow(ref self, Rect r, Rgba8 c, f32 blur, f32 dx, f32 dy, f32 rounding, f32 spread, bool hollow) {
        let l = self.layer();
        if l < 0 {
            ref self.root.shadow(r, c, blur, dx, dy, rounding, spread, hollow);
        } else {
            ref self.windows[l].list.shadow(r, c, blur, dx, dy, rounding, spread, hollow);
        }
    }

    // drawFrame draws a widget's frame as the theme says: a shadow under a
    // raised one (a button or header), the fill with frameRounding, and an
    // outline of frameBorderSize. With the default theme it is one rectangle.
    fn drawFrame(ref self, Rect r, Rgba8 fill, bool raised = false) {
        let t = self.theme;
        if raised && t.buttonShadow.a > 0 && (t.buttonShadowSize > 0.0 || t.buttonShadowX != 0.0 || t.buttonShadowY != 0.0) {
            ref self.shadow(r, t.buttonShadow, t.buttonShadowSize, t.buttonShadowX, t.buttonShadowY, t.frameRounding, 0.0, false);
        }
        ref self.fillRect(r, fill, t.frameRounding);
        if t.frameBorderSize > 0.0 { ref self.strokeRect(r, t.frameBorder, t.frameRounding, t.frameBorderSize); }
    }

    // drawText draws a line of text, the theme's text shadow first when it
    // has one.
    fn drawText(ref self, f32 x, f32 y, view str s, Rgba8 c) {
        let sh = self.theme.textShadow;
        let sx = self.theme.textShadowX;
        let sy = self.theme.textShadowY;
        let blur = self.theme.textShadowBlur;
        let alpha = (int(sh.a) * int(c.a) + 127) / 255;
        if alpha > 0 && (sx != 0.0 || sy != 0.0 || blur > 0.0) {
            if blur <= 0.0 {
                ref self.drawGlyphs(x + sx, y + sy, s, Rgba8.new(sh.r, sh.g, sh.b, u8.clamp(alpha)));
            } else {
                // Nine faint copies, at the offset and around it at radius
                // blur: where all nine overlap they reach 90% of the
                // shadow's alpha, and fade towards the edges.
                let each = 1.0 - (1.0 - 0.9 * f32(alpha) / 255.0).pow(1.0 / 9.0);
                let ec = Rgba8.new(sh.r, sh.g, sh.b, u8.clamp(max(int((each * 255.0).round()), 1)));
                let d = blur * 0.7071;
                ref self.drawGlyphs(x + sx, y + sy, s, ec);
                ref self.drawGlyphs(x + sx - blur, y + sy, s, ec);
                ref self.drawGlyphs(x + sx + blur, y + sy, s, ec);
                ref self.drawGlyphs(x + sx, y + sy - blur, s, ec);
                ref self.drawGlyphs(x + sx, y + sy + blur, s, ec);
                ref self.drawGlyphs(x + sx - d, y + sy - d, s, ec);
                ref self.drawGlyphs(x + sx + d, y + sy - d, s, ec);
                ref self.drawGlyphs(x + sx - d, y + sy + d, s, ec);
                ref self.drawGlyphs(x + sx + d, y + sy + d, s, ec);
            }
        }
        ref self.drawGlyphs(x, y, s, c);
    }

    priv fn drawGlyphs(ref self, f32 x, f32 y, view str s, Rgba8 c) {
        let l = self.layer();
        if l < 0 { ref self.root.text(ref self.face, x, y, s, c); } else { ref self.windows[l].list.text(ref self.face, x, y, s, c); }
    }

    fn drawImage(ref self, int texture, Rect r, vec2 uv0, vec2 uv1, Rgba8 tint) {
        let l = self.layer();
        if l < 0 { ref self.root.image(texture, r, uv0, uv1, tint); } else { ref self.windows[l].list.image(texture, r, uv0, uv1, tint); }
    }

    fn drawImageQuad(ref self, int texture, [4]vec2 p, [4]vec2 uv, Rgba8 tint) {
        let l = self.layer();
        if l < 0 { ref self.root.imageQuad(texture, p, uv, tint); } else { ref self.windows[l].list.imageQuad(texture, p, uv, tint); }
    }

    fn pushClip(ref self, Rect r) {
        let l = self.layer();
        if l < 0 { ref self.root.pushClip(r); } else { ref self.windows[l].list.pushClip(r); }
    }

    fn popClip(ref self) {
        let l = self.layer();
        if l < 0 { ref self.root.popClip(); } else { ref self.windows[l].list.popClip(); }
    }

    // drawTextIn draws text that may not fit in box, clipping it only when
    // it doesn't: a clip rectangle of its own would end the draw command.
    fn drawTextIn(ref self, view Rect box, f32 x, f32 y, view str s, Rgba8 c) {
        let w = ref self.face.measure(s);
        if x >= box.x && x + w <= box.right() && y >= box.y && y + self.lineH() <= box.bottom() {
            ref self.drawText(x, y, s, c);
            return;
        }
        ref self.pushClip(box);
        ref self.drawText(x, y, s, c);
        ref self.popClip();
    }

    // arrow draws a tree node's triangle: pointing right, or down when open.
    fn drawArrow(ref self, f32 x, f32 y, bool open, Rgba8 c) {
        let s = (self.lineH() * 0.25).floor();
        let cx = x + s;
        let cy = y + (self.lineH() * 0.5).floor();
        if open {
            ref self.drawTriangle(vec2(cx - s, cy - s * 0.5), vec2(cx + s, cy - s * 0.5), vec2(cx, cy + s * 0.75), c);
        } else {
            ref self.drawTriangle(vec2(cx - s * 0.5, cy - s), vec2(cx + s * 0.75, cy), vec2(cx - s * 0.5, cy + s), c);
        }
    }

    // ---------------------------------------------------------------- layout

    fn region(view self) : Region { self.regions[self.regions.len() - 1] }

    // nextItemWidth sets the next slider's or text field's width (not
    // counting its label).
    fn nextItemWidth(ref self, f32 w) { self.nextWidth = w; }

    // itemWidth is the width a slider or text field gets: nextItemWidth's,
    // else what is left of the line minus the label.
    fn itemWidth(ref self, f32 labelW, f32 least) : f32 {
        let w = self.nextWidth;
        self.nextWidth = 0.0;
        if w > 0.0 { return w; }
        max(self.avail() - labelW, least)
    }

    // avail is the width left on the current line.
    fn avail(view self) : f32 {
        let r = self.region();
        if r.cols > 0 { return r.colW - 2.0 * r.cellX - (r.table ? 0.0 : self.theme.spacingX); }
        if r.sameLine && r.lineH > 0.0 { return r.right - r.lineX - self.theme.spacingX; }
        r.right - r.left - r.indent
    }

    // place puts the next item, w x h pixels (w <= 0: the rest of the
    // line), and returns where it goes.
    fn place(ref self, f32 width, f32 h) : Rect {
        let sp = self.theme.spacingX;
        let n = self.regions.len() - 1;
        var r = self.regions[n];
        var x = 0.0;
        var y = 0.0;
        var w = width;
        if r.cols > 0 {
            ref self.stripe(r);
            let cell = r.left + r.indent + f32(r.col) * r.colW;
            x = cell + r.cellX;
            y = r.rowY + r.cellY;
            let cw = r.colW - 2.0 * r.cellX - (r.table ? 0.0 : sp);
            if w <= 0.0 || w > cw { w = cw; }
            r.rowH = max(r.rowH, h + 2.0 * r.cellY);
            r.col += 1;
            if r.col == r.cols { finishRow(ref r, self.theme.spacingY); }
        } else if r.sameLine && r.lineH > 0.0 {
            x = r.lineX + sp;
            y = r.lineY;
            if w <= 0.0 { w = r.right - x; }
            r.lineX = x + w;
            r.lineH = max(r.lineH, h);
            r.cursorY = r.lineY + r.lineH + self.theme.spacingY;
        } else {
            x = r.left + r.indent;
            y = r.cursorY;
            if w <= 0.0 { w = r.right - x; }
            r.lineX = x + w;
            r.lineY = y;
            r.lineH = h;
            r.cursorY = y + h + self.theme.spacingY;
        }
        r.sameLine = false;
        r.maxY = max(r.maxY, y + h);
        if width > 0.0 { r.maxX = max(r.maxX, x + w); }
        r.maxRight = max(r.maxRight, x + max(w, 0.0));
        self.regions[n] = r;
        let rect = Rect.new(x, y, max(w, 0.0), h);
        self.lastItem = rect;
        // an item without an id (a label) has none; behave sets them for one that has
        self.lastId = 0;
        self.lastHovered = self.active == 0 && self.hoverable(rect);
        rect
    }

    // placeSpan places an item that fills the rest of the line, as
    // place(0, h), whose natural width (what an auto-sized popup makes
    // room for) is natural.
    fn placeSpan(ref self, f32 natural, f32 h) : Rect {
        let r = ref self.place(0.0, h);
        let n = self.regions.len() - 1;
        self.regions[n].maxX = max(self.regions[n].maxX, r.x + natural);
        r
    }

    fn sameLine(ref self) {
        let n = self.regions.len() - 1;
        self.regions[n].sameLine = true;
    }

    // visible reports whether r shows in the current region at all.
    fn visible(view self, view Rect r) : bool { r.overlaps(self.region().clip) }

    // ---------------------------------------------------------------- interaction

    // hoverable reports whether the mouse is over r, in the window under
    // the mouse and inside the region's visible part.
    fn hoverable(view self, view Rect r) : bool {
        let reg = self.region();
        let layerId = reg.layer < 0 ? 0 : self.windows[reg.layer].id;
        layerId == self.hoveredWin && reg.clip.contains(self.mouse) && r.contains(self.mouse)
    }

    // behave is the button logic every clickable item shares: it becomes
    // active when the left button goes down over it, stays active while the
    // button is held (wherever the mouse goes), and is clicked when the
    // button comes up over it.
    fn behave(ref self, u32 id, Rect r) : Interaction {
        var res = Interaction {};
        let over = self.hoverable(r);
        if over && (self.active == 0 || self.active == id) {
            self.hot = id;
            res.hovered = true;
        }
        if over && self.active == 0 && self.pressed[0] {
            self.active = id;
            res.pressed = true;
        }
        if self.active == id {
            self.activeSeen = true;
            if self.released[0] || !self.down[0] {
                res.clicked = over;
                self.active = 0;
            } else {
                res.held = true;
            }
        }
        // a screen reader's Press clicks it, as does the keyboard's (a menu's Enter)
        if self.asked(id, window.AccessAction.Press) != null { res.clicked = true; }
        if self.navPress == id && id != 0 { res.clicked = true; }
        // how long it has been hovered, for tooltips
        if res.hovered {
            if self.hoverId != id {
                self.hoverId = id;
                self.hoverStart = self.time;
            }
            self.hoverSeen = true;
        }
        self.lastId = id;
        self.lastHovered = res.hovered;
        res
    }

    // ---------------------------------------------------------------- windows

    fn titleH(view self) : f32 { self.lineH() + 2.0 * self.theme.padY }

    // winTitleH is a window's title bar's height: 0 without one.
    fn winTitleH(view self, view Win w) : f32 { w.opts.titleBar ? self.titleH() : 0.0 }

    // winTopH is how far a window's content starts below its top: the
    // title bar and the menu bar.
    fn winTopH(view self, view Win w) : f32 { self.winTitleH(w) + (w.opts.menuBar ? self.frameH() : 0.0) }

    // frontWindow is the window drawn on top of the others (overlays aside), or -1.
    fn frontWindow(view self) : int {
        var k = self.order.len() - 1;
        while k >= 0 {
            if !self.windows[self.order[k]].overlay { return self.order[k]; }
            k -= 1;
        }
        -1
    }

    fn winHitRect(view self, view Win w) : Rect {
        w.collapsed ? Rect.new(w.rect.x, w.rect.y, w.rect.w, self.winTitleH(w)) : w.rect
    }

    fn findWindow(view self, u32 id) : int {
        for i in 0..self.windows.len() {
            if self.windows[i].id == id { return i; }
        }
        -1
    }

    fn bringToFront(ref self, int wi) {
        let at = self.order.indexOf(wi);
        if at != null { ref self.order.remove(at); }
        ref self.order.push(wi);
    }

    // beginWindow starts a window. It returns false when the window is
    // collapsed (only its title bar shows): then skip its contents and
    // don't call endWindow.
    fn beginWindow(ref self, view str title, Rect initial, WindowOptions opts = WindowOptions {}) : bool {
        let id = self.id(title);
        var wi = self.findWindow(id);
        let fresh = wi < 0;
        if fresh {
            ref self.windows.push(Win {
                id: id, title: shown(title), rect: initial, collapsed: false, scroll: 0.0, contentH: 0.0,
                lastFrame: 0, list: DrawList.new(),
            });
            wi = self.windows.len() - 1;
            ref self.order.push(wi);
        }
        if self.windows[wi].lastFrame == self.frame { panic("ui: window \"{title}\" begun twice in a frame"); }
        // setNextWindowPos and setNextWindowSize, by their conditions
        let appearing = fresh || self.windows[wi].lastFrame != self.frame - 1;
        if self.nextPos.applies(fresh, appearing) {
            self.windows[wi].rect.x = self.nextPos.v.x;
            self.windows[wi].rect.y = self.nextPos.v.y;
        }
        if self.nextSize.applies(fresh, appearing) {
            self.windows[wi].rect.w = self.nextSize.v.x;
            self.windows[wi].rect.h = self.nextSize.v.y;
        }
        self.nextPos = Placement {};
        self.nextSize = Placement {};
        self.windows[wi].opts = opts;
        if !opts.collapse { self.windows[wi].collapsed = false; }
        self.windows[wi].lastFrame = self.frame;
        let screen = Rect.new(0.0, 0.0, f32(self.width), f32(self.height));
        ref self.windows[wi].list.reset(screen);
        // a click anywhere on it brings it to the front
        if self.pressed[0] && self.hoveredWin == id && opts.bringToFront { ref self.bringToFront(wi); }
        ref self.ids.push(id);
        let th = opts.titleBar ? self.titleH() : 0.0;
        let t = self.theme;
        // a region for the title bar, so its items draw into this window
        ref self.regions.push(Region {
            id: id, layer: wi, clip: screen, left: 0.0, right: 0.0, top: 0.0, cursorY: 0.0,
        });

        // title bar: the collapse arrow, then dragging moves the window
        var rect = self.windows[wi].rect;
        let arrow = Rect.new(rect.x, rect.y, th, th);
        if opts.titleBar && opts.collapse {
            let ai = ref self.behave(self.id("#collapse"), arrow);
            if ai.clicked { self.windows[wi].collapsed = !self.windows[wi].collapsed; }
        }
        if opts.collapse && self.asked(id, window.AccessAction.Expand) != null { self.windows[wi].collapsed = false; }
        if opts.collapse && self.asked(id, window.AccessAction.Collapse) != null { self.windows[wi].collapsed = true; }
        let bar = Rect.new(rect.x, rect.y, rect.w, th);
        let tid = self.id("#title");
        let ti = opts.titleBar ? ref self.behave(tid, bar) : Interaction {};
        if ti.pressed { self.dragOffset = self.mouse - vec2(rect.x, rect.y); }
        if ti.held && opts.move {
            rect.x = (self.mouse.x - self.dragOffset.x).floor();
            rect.y = (self.mouse.y - self.dragOffset.y).floor();
            self.windows[wi].rect = rect;
        }
        let collapsed = self.windows[wi].collapsed;
        let front = self.frontWindow() == wi;
        let box = collapsed ? bar : rect;
        let wr = t.windowRounding;
        if t.windowShadow.a > 0 && (t.windowShadowSize > 0.0 || t.windowShadowX != 0.0 || t.windowShadowY != 0.0) {
            ref self.shadow(box, t.windowShadow, t.windowShadowSize, t.windowShadowX, t.windowShadowY, wr, 0.0, t.windowBg.a < 255);
        }
        if !collapsed {
            ref self.fillRect(Rect.new(rect.x, rect.y + th, rect.w, rect.h - th), t.windowBg, wr, opts.titleBar ? Corners.bottom() : Corners.all());
        }
        if opts.titleBar {
            ref self.fillRect(bar, front ? t.titleBgActive : t.titleBg, wr, collapsed ? Corners.all() : Corners.top());
        }
        ref self.strokeRect(box, t.windowBorder, wr, t.border);
        if opts.titleBar {
            let ax = opts.collapse ? self.lineH() : 0.0;
            if opts.collapse { ref self.drawArrow(rect.x + t.padX, rect.y + t.padY, !collapsed, t.titleText); }
            ref self.drawTextIn(bar, rect.x + t.padX + ax, rect.y + t.padY, self.windows[wi].title, t.titleText);
        }
        ref self.regions.pop();
        // a window with a title bar; a panel is a group
        let an = ref self.accessItem(id, opts.titleBar ? window.AccessRole.Window : window.AccessRole.Group, self.windows[wi].title, box);
        if an >= 0 && opts.titleBar && opts.collapse {
            self.anodes[an].expanded = !collapsed;
            self.anodes[an].actions = [collapsed ? window.AccessAction.Expand : window.AccessAction.Collapse];
        }
        if collapsed {
            ref self.ids.pop();
            return false;
        }
        ref self.accessOpen(an);

        // the menu bar (beginMenuBar fills it)
        let mb = opts.menuBar ? self.frameH() : 0.0;
        if opts.menuBar {
            let mr = Rect.new(rect.x + t.border, rect.y + th, rect.w - 2.0 * t.border, mb);
            ref self.fillRect(mr, t.menuBarBg);
            ref self.drawRect(Rect.new(mr.x, mr.bottom() - t.border, mr.w, t.border), t.separator);
        }
        // the content, scrolled, beside a scrollbar when it was too tall last frame
        let area = Rect.new(rect.x, rect.y + th + mb, rect.w, rect.h - th - mb);
        let bar2 = self.windows[wi].contentH > area.h ? t.scrollbar : 0.0;
        let clip = Rect.new(area.x + t.border, area.y, area.w - 2.0 * t.border - bar2, area.h - t.border);
        ref self.windows[wi].list.pushClip(clip);
        let top = area.y + t.windowPad - self.windows[wi].scroll;
        ref self.regions.push(Region {
            id: id, layer: wi, clip: clip, left: area.x + t.windowPad, right: area.right() - t.windowPad - bar2,
            top: top, cursorY: top, maxY: top, padBottom: t.windowPad,
        });
        true
    }

    fn endWindow(ref self) {
        let reg = self.region();
        if reg.layer < 0 || reg.id != self.windows[reg.layer].id || reg.cols > 0 {
            panic("ui: endWindow without beginWindow, or inside a scrolling region, columns or table");
        }
        ref self.regions.pop();
        let wi = reg.layer;
        let t = self.theme;
        let rect = self.windows[wi].rect;
        let opts = self.windows[wi].opts;
        let th = self.winTopH(self.windows[wi]);
        let area = Rect.new(rect.x, rect.y + th, rect.w, rect.h - th);
        // content height, from the top padding to the bottom padding
        let contentH = reg.maxY - reg.top + 2.0 * t.windowPad;
        self.windows[wi].contentH = contentH;
        ref self.windows[wi].list.popClip();
        // back in the window's own region for the scrollbar and grip
        ref self.regions.push(Region { id: reg.id, layer: wi, clip: rect, left: 0.0, right: 0.0, top: 0.0, cursorY: 0.0 });
        // the resize grip at the bottom right, then the scrollbar above it
        let g = opts.resize ? (self.lineH() * 0.75).floor() : 0.0;
        let grip = Rect.new(rect.right() - g, rect.bottom() - g, g, g);
        let gi = opts.resize ? ref self.behave(self.id("#resize"), grip) : Interaction {};
        if gi.hovered || gi.held { self.cursorWant = window.Cursor.ResizeNWSE; }
        let sc = ref self.scrollbar(self.id("#scroll"), area, contentH, self.windows[wi].scroll, self.hoveredWin == reg.id, g);
        self.windows[wi].scroll = sc;
        if gi.pressed { self.dragOffset = vec2(rect.right(), rect.bottom()) - self.mouse; }
        if gi.held {
            var nr = rect;
            nr.w = max((self.mouse.x + self.dragOffset.x - rect.x).floor(), t.minWindow);
            nr.h = max((self.mouse.y + self.dragOffset.y - rect.y).floor(), t.minWindow);
            self.windows[wi].rect = nr;
        }
        let gc = gi.held ? t.resizeGripActive : (gi.hovered ? t.buttonHover : t.resizeGrip);
        // inside a rounded corner: its corner on the arc's middle
        let k = (t.windowRounding * 0.29).floor();
        if opts.resize {
            ref self.drawTriangle(vec2(grip.right() - k, grip.y - k), vec2(grip.right() - k, grip.bottom() - k), vec2(grip.x - k, grip.bottom() - k), gc);
        }
        ref self.regions.pop();
        ref self.ids.pop();
        ref self.accessClose();
    }

    // beginOverlay starts a layer above every window, for a tooltip, a
    // dropdown, a popup or a drag preview: no title, background or border,
    // just what you draw and place in it. Items are laid out in r from its
    // top-left corner. With input, it takes the mouse over r ahead of the
    // windows under it; a tooltip passes false. End it with endOverlay.
    fn beginOverlay(ref self, view str label, Rect r, bool input = true) {
        let id = self.id(label);
        var wi = self.findWindow(id);
        if wi < 0 {
            ref self.windows.push(Win {
                id: id, title: shown(label), rect: r, collapsed: false, scroll: 0.0, contentH: 0.0,
                lastFrame: 0, list: DrawList.new(), overlay: true,
            });
            wi = self.windows.len() - 1;
            ref self.order.push(wi);
        }
        if self.windows[wi].lastFrame == self.frame { panic("ui: overlay \"{label}\" begun twice in a frame"); }
        self.windows[wi].lastFrame = self.frame;
        self.windows[wi].rect = r;
        self.windows[wi].input = input;
        // the latest overlay begun is on top
        ref self.bringToFront(wi);
        let screen = Rect.new(0.0, 0.0, f32(self.width), f32(self.height));
        ref self.windows[wi].list.reset(screen);
        ref self.ids.push(id);
        ref self.regions.push(Region {
            id: id, layer: wi, clip: screen, left: r.x, right: r.right(), top: r.y, cursorY: r.y, maxY: r.y,
        });
        let an = ref self.accessItem(id, window.AccessRole.Group, shown(label), r);
        ref self.accessOpen(an);
    }

    fn endOverlay(ref self) {
        let reg = self.region();
        if reg.layer < 0 || reg.id != self.windows[reg.layer].id || !self.windows[reg.layer].overlay || reg.cols > 0 {
            panic("ui: endOverlay without beginOverlay, or inside a window, scrolling region, columns or table");
        }
        ref self.regions.pop();
        ref self.ids.pop();
        ref self.accessClose();
    }

    // pushTheme draws what follows with t until popTheme: a whole theme,
    // in this context's scale (start from theme() and change fields). The
    // font stays as it is.
    fn pushTheme(ref self, Theme t) {
        ref self.themes.push(self.theme);
        self.theme = t;
    }

    fn popTheme(ref self) {
        if self.themes.len() == 0 { panic("ui: popTheme without pushTheme"); }
        self.theme = self.themes[self.themes.len() - 1];
        ref self.themes.pop();
    }

    // scrollbar draws a vertical scrollbar at the right of area when the
    // content is taller, handles dragging it and the mouse wheel, and
    // returns the scroll offset (kept within range). The bottom pixels of
    // area are left to a resize grip.
    fn scrollbar(ref self, u32 id, Rect area, f32 contentH, f32 scroll, bool hovered, f32 bottom) : f32 {
        let t = self.theme;
        let maxScroll = max(contentH - area.h, 0.0);
        var s = scroll;
        if hovered && self.wheel != 0.0 && !self.wheelUsed && maxScroll > 0.0 && area.contains(self.mouse) {
            s -= self.wheel * self.lineH() * 3.0;
            self.wheelUsed = true;
        }
        s = s.clampTo(0.0, maxScroll).floor();
        if maxScroll <= 0.0 { return 0.0; }
        let track = Rect.new(area.right() - t.scrollbar - t.border, area.y, t.scrollbar, area.h - max(t.border, bottom));
        let grabH = max((track.h * track.h / contentH).floor(), t.grab);
        let room = track.h - grabH;
        let grabY = track.y + (room * s / maxScroll).floor();
        let i = ref self.behave(id, track);
        if i.pressed {
            let onGrab = self.mouse.y >= grabY && self.mouse.y < grabY + grabH;
            self.dragOffset = vec2(0.0, onGrab ? self.mouse.y - grabY : (grabH * 0.5).floor());
        }
        if i.held && room > 0.0 {
            let p = (self.mouse.y - self.dragOffset.y - track.y) / room;
            s = (p.clampTo(0.0, 1.0) * maxScroll).floor();
        }
        let gy = track.y + (room * s / maxScroll).floor();
        ref self.fillRect(track, t.scrollbarBg, t.scrollbarRounding);
        let gc = i.held ? t.scrollbarGrabActive : (i.hovered ? t.scrollbarGrabHover : t.scrollbarGrab);
        ref self.fillRect(Rect.new(track.x + 2.0, gy + 2.0, track.w - 4.0, grabH - 4.0), gc, t.scrollbarRounding);
        s
    }

    // ---------------------------------------------------------------- scrolling regions

    // beginScroll starts a region h pixels tall, as wide as the line, whose
    // content scrolls. Always pair it with endScroll.
    fn beginScroll(ref self, view str label, f32 h) {
        let id = self.id(label);
        let outer = ref self.place(0.0, h);
        let parent = self.region();
        let st = self.scrolls.get(id) ?? ScrollState { scroll: 0.0, contentH: 0.0 };
        let t = self.theme;
        ref self.fillRect(outer, t.frameBg, t.frameRounding);
        ref self.ids.push(id);
        let an = ref self.accessItem(id, window.AccessRole.ScrollArea, shown(label), outer);
        ref self.accessOpen(an);
        let bar = st.contentH > outer.h ? t.scrollbar : 0.0;
        let clip = parent.clip.intersect(Rect.new(outer.x, outer.y, outer.w - bar, outer.h));
        ref self.pushClip(clip);
        let top = outer.y + t.padY - st.scroll;
        ref self.regions.push(Region {
            id: id, layer: parent.layer, clip: clip, left: outer.x + t.padX, right: outer.right() - t.padX - bar,
            top: top, cursorY: top, maxY: top, outer: outer, padBottom: t.padY,
        });
    }

    fn endScroll(ref self) {
        let reg = self.region();
        if self.regions.len() < 2 || reg.cols > 0 || reg.child || (reg.layer >= 0 && reg.id == self.windows[reg.layer].id) {
            panic("ui: endScroll without beginScroll");
        }
        ref self.regions.pop();
        ref self.popClip();
        let t = self.theme;
        let outer = reg.outer;
        let contentH = reg.maxY - reg.top + 2.0 * t.padY;
        let st = self.scrolls.get(reg.id) ?? ScrollState { scroll: 0.0, contentH: 0.0 };
        let layerId = reg.layer < 0 ? 0 : self.windows[reg.layer].id;
        let over = layerId == self.hoveredWin && self.region().clip.contains(self.mouse);
        let s = ref self.scrollbar(hashStr(reg.id, "#scroll"), outer, contentH, st.scroll, over, 0.0);
        ref self.scrolls.set(reg.id, ScrollState { scroll: s, contentH: contentH });
        self.lastItem = outer;
        ref self.ids.pop();
        ref self.accessClose();
    }

    // ---------------------------------------------------------------- columns and tables

    fn beginCells(ref self, int n, bool table, f32 cellX, f32 cellY) {
        if n < 1 { panic("ui: columns need at least one column"); }
        let k = self.regions.len() - 1;
        var r = self.regions[k];
        if r.cols > 0 { panic("ui: columns or a table inside columns or a table"); }
        let width = r.right - r.left - r.indent;
        r.cols = n;
        r.col = 0;
        r.row = 0;
        r.table = table;
        r.cellX = cellX;
        r.cellY = cellY;
        r.colW = table ? (width / f32(n)).floor() : ((width + self.theme.spacingX) / f32(n)).floor();
        r.rowY = r.cursorY;
        r.rowH = 0.0;
        r.tableTop = r.rowY;
        r.sameLine = false;
        self.regions[k] = r;
    }

    fn endCells(ref self) : Region {
        let k = self.regions.len() - 1;
        var r = self.regions[k];
        if r.cols == 0 { panic("ui: endColumns or endTable without columns or beginTable"); }
        if r.col > 0 { finishRow(ref r, self.theme.spacingY); }
        let ended = r;
        r.cols = 0;
        r.table = false;
        r.cursorY = r.rowY + (ended.table ? self.theme.spacingY : 0.0);
        r.lineH = 0.0;
        r.maxY = max(r.maxY, r.rowY);
        self.regions[k] = r;
        ended
    }
}

// finishRow moves a region's cells down to the next row.
priv fn finishRow(ref Region r, f32 spacingY) {
    r.rowY += r.rowH + (r.table ? 0.0 : spacingY);
    r.maxY = max(r.maxY, r.rowY);
    r.rowH = 0.0;
    r.col = 0;
    r.row += 1;
}

priv fn buttonIndex(window.MouseButton b) : int {
    match b {
        Left => 0,
        Right => 1,
        Middle => 2,
        Other => -1,
    }
}
